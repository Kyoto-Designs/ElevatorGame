import SwiftUI
import Charts
import UserNotifications
import LocalAuthentication
import UIKit

// [ Sonha ] 1.0 — sonhos, precos ao vivo, IA de texto, financas.
// Tudo local (UserDefaults JSON). Sem conta, sem servidor.

let pink = Color(red: 1, green: 0.435, blue: 0.682)
let mint = Color(red: 0.45, green: 0.92, blue: 0.75)
let sky = Color(red: 0.45, green: 0.75, blue: 1)
let lav = Color(red: 0.75, green: 0.65, blue: 1)
let peach = Color(red: 1, green: 0.75, blue: 0.55)
let palette: [Color] = [pink, mint, sky, lav, peach, .yellow]
let paletteNames = ["Rosa", "Menta", "Ceu", "Lavanda", "Pessego", "Sol"]
func palColor(_ i: Int) -> Color { palette[max(0, min(palette.count - 1, i))] }

// MARK: - Modelos
struct PricePoint: Codable, Identifiable { var id = UUID(); var date: Date; var price: Double }
struct Dream: Codable, Identifiable {
    var id = UUID(); var name: String; var emoji: String = "✨"; var color: Int = 0
    var price: Double = 0; var saved: Double = 0; var link: String = ""
    var priority: Int = 1; var deadline: Date? = nil; var done: Bool = false
    var archived: Bool = false; var history: [PricePoint] = []; var lastCheck: Date? = nil
    var note: String = ""
}
struct Tx: Codable, Identifiable {
    var id = UUID(); var title: String; var amount: Double // negativo = gasto
    var category: String = "Outros"; var date: Date = Date(); var dreamId: UUID? = nil
    var raw: String = ""
}
struct Sub: Codable, Identifiable {
    var id = UUID(); var name: String; var amount: Double; var monthly: Bool = true
}
struct Settings: Codable {
    var symbol: String = "€"; var roundMode: Int = 0 // 0 nao,1 euro,2 cinco,3 dez,4 cima euro
    var budget: Double = 300; var dailyGoal: Double = 5; var roundUp: Bool = false
    var lock: Bool = false; var reminderHour: Int = 20; var fxBRL: Double = 6.0; var fxUSD: Double = 1.08
}

// MARK: - Store
final class Store: ObservableObject {
    @Published var dreams: [Dream] = [] { didSet { save() } }
    @Published var txs: [Tx] = [] { didSet { save() } }
    @Published var subs: [Sub] = [] { didSet { save() } }
    @Published var cfg = Settings() { didSet { save() } }
    private var loading = false
    init() { load() }
    func save() {
        if loading { return }
        let e = JSONEncoder(); let d = UserDefaults.standard
        if let v = try? e.encode(dreams) { d.set(v, forKey: "dreams") }
        if let v = try? e.encode(txs) { d.set(v, forKey: "txs") }
        if let v = try? e.encode(subs) { d.set(v, forKey: "subs") }
        if let v = try? e.encode(cfg) { d.set(v, forKey: "cfg") }
    }
    func load() {
        loading = true; let d = UserDefaults.standard; let dec = JSONDecoder()
        if let v = d.data(forKey: "dreams"), let x = try? dec.decode([Dream].self, from: v) { dreams = x }
        if let v = d.data(forKey: "txs"), let x = try? dec.decode([Tx].self, from: v) { txs = x }
        if let v = d.data(forKey: "subs"), let x = try? dec.decode([Sub].self, from: v) { subs = x }
        if let v = d.data(forKey: "cfg"), let x = try? dec.decode(Settings.self, from: v) { cfg = x }
        if dreams.isEmpty && txs.isEmpty {
            dreams = [Dream(name: "iPad dos sonhos", emoji: "🖤", color: 0, price: 899, saved: 120, priority: 2),
                      Dream(name: "Viagem ao Japao", emoji: "🌸", color: 3, price: 1800, saved: 240, priority: 1)]
        }
        loading = false
    }
    func money(_ v: Double) -> String {
        let f = NumberFormatter(); f.numberStyle = .decimal
        f.minimumFractionDigits = 2; f.maximumFractionDigits = 2
        return (f.string(from: NSNumber(value: v)) ?? "\(v)") + " " + cfg.symbol
    }
    func rounded(_ v: Double) -> Double {
        switch cfg.roundMode {
        case 1: return (v).rounded()
        case 2: return (v / 5).rounded() * 5
        case 3: return (v / 10).rounded() * 10
        case 4: return ceil(v)
        default: return v
        }
    }
    var activeDreams: [Dream] { dreams.filter { !$0.archived } }
    var totalSaved: Double { activeDreams.reduce(0) { $0 + $1.saved } }
    var totalPrice: Double { activeDreams.filter { !$0.done }.reduce(0) { $0 + rounded($1.price) } }
    var monthTxs: [Tx] { txs.filter { Calendar.current.isDate($0.date, equalTo: Date(), toGranularity: .month) } }
    var monthSpent: Double { -monthTxs.filter { $0.amount < 0 }.reduce(0) { $0 + $1.amount } }
    var monthIncome: Double { monthTxs.filter { $0.amount > 0 }.reduce(0) { $0 + $1.amount } }
    func deposit(_ dream: Dream, _ amount: Double) {
        guard let i = dreams.firstIndex(where: { $0.id == dream.id }) else { return }
        dreams[i].saved = max(0, dreams[i].saved + amount)
        if dreams[i].saved >= rounded(dreams[i].price), dreams[i].price > 0 { dreams[i].done = true }
        txs.insert(Tx(title: "Cofrinho: " + dream.name, amount: -amount, category: "Sonho", dreamId: dream.id), at: 0)
    }
}

// MARK: - IA de texto (parser inteligente on-device)
struct Parsed { var title: String; var total: Double; var qty: Double; var unit: Double
    var income: Bool; var category: String; var date: Date; var explain: String }
enum Brain {
    static func numbers(_ s: String) -> [Double] {
        let pat = "[0-9]+(?:[.,][0-9]{1,2})?"
        guard let re = try? NSRegularExpression(pattern: pat) else { return [] }
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).compactMap {
            Double(ns.substring(with: $0.range).replacingOccurrences(of: ",", with: "."))
        }
    }
    static func parse(_ raw: String) -> Parsed? {
        let s = raw.lowercased()
        let nums = numbers(s)
        guard !nums.isEmpty else { return nil }
        var qty = 1.0; var unit = nums.last ?? 0; var total = unit
        var explain = ""
        // "2 cafes cada um por 5" / "2 cafes a 5 cada" / "3 x 4,50"
        let eachWords = ["cada", "each", "je ", "por unidade", "a unidade"]
        if nums.count >= 2, eachWords.contains(where: { s.contains($0) }) || s.contains(" x ") || s.contains("×") {
            qty = nums[0]; unit = nums[1]; total = qty * unit
            explain = "\(fmt(qty)) × \(fmt(unit)) = \(fmt(total))"
        } else if nums.count >= 2, let first = nums.first, first == floor(first), first <= 50,
                  s.range(of: "^[^0-9]*\(Int(first))\\s", options: .regularExpression) != nil {
            qty = first; unit = nums[1]; total = qty * unit
            explain = "\(fmt(qty)) × \(fmt(unit)) = \(fmt(total))"
        } else {
            explain = "total \(fmt(total))"
        }
        let incomeWords = ["recebi", "ganhei", "salario", "salário", "mesada", "vendi", "entrou", "got paid", "received", "bekommen"]
        let income = incomeWords.contains { s.contains($0) }
        let cats: [(String, [String])] = [
            ("Cafe", ["cafe", "café", "coffee", "kaffee", "cappuccino"]),
            ("Comida", ["pizza", "lanche", "almoco", "almoço", "janta", "mercado", "comida", "burger", "sushi", "essen"]),
            ("Transporte", ["onibus", "ônibus", "trem", "bus", "zug", "uber", "gasolina", "ticket"]),
            ("Jogo", ["jogo", "game", "steam", "fortnite", "robux", "vbucks", "skin"]),
            ("Escola", ["escola", "caderno", "livro", "schule", "material"]),
            ("Roupa", ["roupa", "tenis", "tênis", "camisa", "kleidung"]),
            ("Assinatura", ["assinatura", "spotify", "netflix", "youtube premium", "abo"]),
            ("Presente", ["presente", "gift", "geschenk"])]
        var cat = income ? "Receita" : "Outros"
        for (name, words) in cats where words.contains(where: { s.contains($0) }) { cat = name; break }
        var date = Date()
        if s.contains("ontem") || s.contains("yesterday") || s.contains("gestern") {
            date = Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()
        }
        var title = raw
        for w in ["hoje eu comprei", "hoje comprei", "eu comprei", "comprei", "hoje eu", "hoje", "paguei", "gastei", "recebi", "ganhei"] {
            if title.lowercased().hasPrefix(w) { title = String(title.dropFirst(w.count)).trimmingCharacters(in: .whitespaces) }
        }
        if title.isEmpty { title = cat }
        title = title.prefix(1).uppercased() + title.dropFirst()
        return Parsed(title: String(title.prefix(60)), total: total, qty: qty, unit: unit,
                      income: income, category: cat, date: date, explain: explain)
    }
    static func fmt(_ v: Double) -> String {
        v == floor(v) ? String(Int(v)) : String(format: "%.2f", v).replacingOccurrences(of: ".", with: ",")
    }
}

// MARK: - Preco ao vivo pelo link
enum PriceFetcher {
    static func fetch(_ link: String) async -> (title: String?, price: Double?) {
        var s = link.trimmingCharacters(in: .whitespaces)
        if !s.hasPrefix("http") { s = "https://" + s }
        guard let url = URL(string: s) else { return (nil, nil) }
        var req = URLRequest(url: url); req.timeoutInterval = 15
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        req.setValue("pt-BR,pt;q=0.9,de;q=0.8,en;q=0.7", forHTTPHeaderField: "Accept-Language")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let html = String(data: data, encoding: .utf8) else { return (nil, nil) }
        return (title(html), price(html))
    }
    static func title(_ html: String) -> String? {
        for pat in ["property=\"og:title\"[^>]*content=\"([^\"]+)\"",
                    "content=\"([^\"]+)\"[^>]*property=\"og:title\"",
                    "<title[^>]*>([^<]+)</title>"] {
            if let m = first(pat, html) {
                return m.replacingOccurrences(of: "&amp;", with: "&")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }
    static func price(_ html: String) -> Double? {
        let pats = ["product:price:amount\"[^>]*content=\"([0-9.,]+)\"",
                    "\"price\"\\s*:\\s*\"?([0-9]+(?:[.,][0-9]{1,2})?)",
                    "itemprop=\"price\"[^>]*content=\"([0-9.,]+)\"",
                    "class=\"[^\"]*price[^\"]*\"[^>]*>\\s*(?:€|R\\$|\\$)?\\s*([0-9]+[.,][0-9]{2})",
                    "(?:€|EUR)\\s*([0-9]+[.,][0-9]{2})",
                    "([0-9]+[.,][0-9]{2})\\s*(?:€|EUR)"]
        for pat in pats {
            if let m = first(pat, html), let v = parseNum(m), v > 0, v < 1000000 { return v }
        }
        return nil
    }
    static func parseNum(_ s: String) -> Double? {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.contains(",") && t.contains(".") {
            if (t.lastIndex(of: ",") ?? t.startIndex) > (t.lastIndex(of: ".") ?? t.startIndex) {
                t = t.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
            } else { t = t.replacingOccurrences(of: ",", with: "") }
        } else if t.contains(",") { t = t.replacingOccurrences(of: ",", with: ".") }
        return Double(t)
    }
    static func first(_ pat: String, _ s: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]) else { return nil }
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: min(ns.length, 800000))),
              m.numberOfRanges > 1 else { return nil }
        return ns.substring(with: m.range(at: 1))
    }
}

// MARK: - Glass + fundo
struct GlassCard: ViewModifier {
    var radius: CGFloat = 26
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: .rect(cornerRadius: radius))
        } else {
            content.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius))
                .overlay(RoundedRectangle(cornerRadius: radius).stroke(.white.opacity(0.18), lineWidth: 1))
        }
    }
}
extension View { func glass(_ r: CGFloat = 26) -> some View { modifier(GlassCard(radius: r)) } }

struct Backdrop: View {
    @State private var drift = false
    var body: some View {
        ZStack {
            Color(red: 0.043, green: 0.055, blue: 0.102).ignoresSafeArea()
            Circle().fill(pink.opacity(0.35)).frame(width: 340).blur(radius: 90)
                .offset(x: drift ? 130 : 90, y: drift ? -300 : -260)
            Circle().fill(sky.opacity(0.28)).frame(width: 300).blur(radius: 100)
                .offset(x: drift ? -150 : -110, y: drift ? 320 : 280)
            Circle().fill(lav.opacity(0.22)).frame(width: 220).blur(radius: 90)
                .offset(x: 40, y: drift ? 60 : 110)
        }
        .onAppear { withAnimation(.easeInOut(duration: 9).repeatForever(autoreverses: true)) { drift = true } }
    }
}

struct Ring: View {
    var frac: Double; var color: Color; var size: CGFloat = 64
    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.12), lineWidth: 7)
            Circle().trim(from: 0, to: max(0.001, min(1, frac)))
                .stroke(color, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.spring(response: 0.9, dampingFraction: 0.8), value: frac)
            Text("\(Int(min(1, frac) * 100))%").font(.system(size: 13, weight: .bold, design: .rounded))
        }.frame(width: size, height: size)
    }
}

struct Confetti: View {
    @State private var go = false
    var body: some View {
        ZStack {
            ForEach(0..<36, id: \.self) { i in
                Circle().fill(palColor(i % palette.count)).frame(width: 7, height: 7)
                    .offset(x: go ? CGFloat((i * 53) % 340 - 170) : 0,
                            y: go ? CGFloat((i * 97) % 520 - 260) : 0)
                    .opacity(go ? 0 : 1)
            }
        }.onAppear { withAnimation(.easeOut(duration: 1.4)) { go = true } }
        .allowsHitTesting(false)
    }
}

// MARK: - App principal
struct ContentView: View {
    @StateObject var store = Store()
    @State private var tab = 0
    @State private var showQuick = false
    @State private var quickSeed = ""
    @State private var locked = false
    @State private var checkedLock = false
    var body: some View {
        ZStack {
            Backdrop()
            TabView(selection: $tab) {
                DreamsView(store: store).tabItem { Label("Sonhos", systemImage: "sparkles") }.tag(0)
                TodayView(store: store, quick: { showQuick = true })
                    .tabItem { Label("Hoje", systemImage: "bolt.fill") }.tag(1)
                InsightsView(store: store).tabItem { Label("Insights", systemImage: "chart.bar.fill") }.tag(2)
                SettingsView(store: store).tabItem { Label("Ajustes", systemImage: "gearshape.fill") }.tag(3)
            }
            .tint(pink)
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    Button { showQuick = true } label: {
                        Image(systemName: "plus").font(.system(size: 24, weight: .bold))
                            .foregroundStyle(.white).frame(width: 62, height: 62)
                            .background(pink.gradient, in: Circle())
                            .shadow(color: pink.opacity(0.55), radius: 16, y: 6)
                    }.padding(.trailing, 20).padding(.bottom, 84)
                }
            }
            if locked {
                ZStack {
                    Color.black.opacity(0.92).ignoresSafeArea()
                    VStack(spacing: 18) {
                        Text("[ Sonha ]").font(.system(size: 34, weight: .bold, design: .rounded))
                        Button("Desbloquear") { unlock() }
                            .padding(.horizontal, 26).padding(.vertical, 14).glass(99)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showQuick) { QuickAddView(store: store, seed: quickSeed) }
        .onOpenURL { url in
            if let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let t = c.queryItems?.first(where: { $0.name == "text" })?.value {
                quickSeed = t; tab = 1; showQuick = true
            }
        }
        .onAppear {
            if !checkedLock { checkedLock = true; if store.cfg.lock { locked = true; unlock() } }
            Task { await refreshAllPrices() }
        }
    }
    func unlock() {
        let ctx = LAContext(); var err: NSError?
        if ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) {
            ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Abrir o Sonha") { ok, _ in
                DispatchQueue.main.async { if ok { withAnimation { locked = false } } }
            }
        } else { locked = false }
    }
    func refreshAllPrices() async {
        for d in store.dreams where !d.link.isEmpty && !d.done {
            let r = await PriceFetcher.fetch(d.link)
            if let p = r.price, let i = store.dreams.firstIndex(where: { $0.id == d.id }) {
                let old = store.dreams[i].price
                store.dreams[i].price = p; store.dreams[i].lastCheck = Date()
                store.dreams[i].history.append(PricePoint(date: Date(), price: p))
                if old > 0, p < old { notify(title: "Preco caiu! 🖤", body: "\(d.name): \(store.money(old)) → \(store.money(p))") }
            }
        }
    }
}
func notify(title: String, body: String) {
    let c = UNMutableNotificationContent(); c.title = title; c.body = body; c.sound = .default
    UNUserNotificationCenter.current().add(
        UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
}

// MARK: - Sonhos
struct DreamsView: View {
    @ObservedObject var store: Store
    @State private var showNew = false
    @State private var query = ""
    @State private var sortMode = 0
    var list: [Dream] {
        var l = store.activeDreams.filter { query.isEmpty || $0.name.lowercased().contains(query.lowercased()) }
        switch sortMode {
        case 1: l.sort { $0.price > $1.price }
        case 2: l.sort { ($0.saved / max(1, $0.price)) > ($1.saved / max(1, $1.price)) }
        default: l.sort { $0.priority > $1.priority }
        }
        return l
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    summary
                    if list.isEmpty {
                        Text("Nenhum sonho ainda. Toca no + e cria o primeiro 🖤")
                            .foregroundStyle(.secondary).padding(.top, 40)
                    }
                    ForEach(list) { d in
                        NavigationLink { DreamDetail(store: store, dreamId: d.id) } label: {
                            DreamCard(store: store, dream: d)
                        }.buttonStyle(.plain)
                    }
                    Color.clear.frame(height: 90)
                }.padding(.horizontal, 20)
            }
            .navigationTitle("[ Sonha ]")
            .searchable(text: $query, prompt: "Buscar sonho")
            .toolbar {
                Menu {
                    Button("Prioridade") { sortMode = 0 }
                    Button("Mais caro") { sortMode = 1 }
                    Button("Mais perto") { sortMode = 2 }
                } label: { Image(systemName: "arrow.up.arrow.down") }
                Button { showNew = true } label: { Image(systemName: "plus.circle.fill") }
            }
            .sheet(isPresented: $showNew) { DreamEditor(store: store, dream: nil) }
        }
    }
    var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Os teus sonhos").font(.system(size: 30, weight: .bold, design: .rounded))
            Text("\(store.activeDreams.count) sonhos · \(store.money(store.totalSaved)) guardados")
                .foregroundStyle(.secondary)
        }.padding(.top, 8)
    }
    var summary: some View {
        let frac = store.totalPrice > 0 ? store.totalSaved / store.totalPrice : 0
        return HStack(spacing: 18) {
            Ring(frac: frac, color: pink, size: 76)
            VStack(alignment: .leading, spacing: 5) {
                Text("Faltam \(store.money(max(0, store.totalPrice - store.totalSaved)))")
                    .font(.headline)
                Text("Guardando \(store.money(store.cfg.dailyGoal))/dia: \(daysLeft) dias")
                    .font(.subheadline).foregroundStyle(.secondary)
                Text(etaText).font(.caption).foregroundStyle(mint)
            }
            Spacer()
        }.padding(20).glass()
    }
    var daysLeft: Int {
        let left = max(0, store.totalPrice - store.totalSaved)
        return store.cfg.dailyGoal > 0 ? Int(ceil(left / store.cfg.dailyGoal)) : 0
    }
    var etaText: String {
        guard daysLeft > 0 else { return "Tudo alcancavel ja ✨" }
        let d = Calendar.current.date(byAdding: .day, value: daysLeft, to: Date()) ?? Date()
        let f = DateFormatter(); f.dateStyle = .medium
        return "Chegas la em " + f.string(from: d)
    }
}

struct DreamCard: View {
    @ObservedObject var store: Store; var dream: Dream
    var body: some View {
        let target = store.rounded(dream.price)
        let frac = target > 0 ? dream.saved / target : 0
        HStack(spacing: 16) {
            Text(dream.emoji).font(.system(size: 34))
                .frame(width: 62, height: 62)
                .background(palColor(dream.color).opacity(0.22), in: RoundedRectangle(cornerRadius: 20))
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(dream.name).font(.headline).lineLimit(1)
                    if dream.done { Text("CONQUISTADO ✨").font(.caption2.bold()).foregroundStyle(mint) }
                    Spacer()
                    Text(store.money(target)).font(.subheadline.bold())
                }
                if store.cfg.roundMode != 0, abs(target - dream.price) > 0.001 {
                    Text("preco real \(store.money(dream.price)) · arredondado")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.12))
                        Capsule().fill(palColor(dream.color).gradient)
                            .frame(width: g.size.width * min(1, frac))
                            .animation(.spring(response: 0.8, dampingFraction: 0.85), value: frac)
                    }
                }.frame(height: 9)
                HStack {
                    Text("\(store.money(dream.saved)) guardados").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if !dream.link.isEmpty {
                        Label(dream.lastCheck == nil ? "link" : "preco ao vivo", systemImage: "link")
                            .font(.caption2).foregroundStyle(sky)
                    }
                    Text(String(repeating: "★", count: dream.priority)).font(.caption2).foregroundStyle(.yellow)
                }
            }
        }.padding(18).glass()
    }
}

// MARK: - Editor de sonho (preco ou link)
struct DreamEditor: View {
    @ObservedObject var store: Store; var dream: Dream?
    @Environment(\.dismiss) var dismiss
    @State private var name = ""; @State private var emoji = "✨"; @State private var color = 0
    @State private var priceText = ""; @State private var link = ""; @State private var priority = 1
    @State private var useDeadline = false; @State private var deadline = Date()
    @State private var fetching = false; @State private var fetchMsg = ""
    let emojis = ["✨", "🖤", "🎮", "📱", "💻", "🌸", "✈️", "🏠", "🚗", "🎧", "👟", "🎸", "📷", "⌚", "🎓", "💎"]
    var body: some View {
        NavigationStack {
            Form {
                Section("Sonho") {
                    TextField("Nome (ex: iPad Pro)", text: $name)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack { ForEach(emojis, id: \.self) { e in
                            Button(e) { emoji = e }.font(.system(size: 28))
                                .padding(8).background(emoji == e ? pink.opacity(0.35) : .clear, in: Circle())
                        } }
                    }
                    HStack { ForEach(0..<palette.count, id: \.self) { i in
                        Circle().fill(palColor(i)).frame(width: 30, height: 30)
                            .overlay(Circle().stroke(.white, lineWidth: color == i ? 3 : 0))
                            .onTapGesture { color = i }
                    } }
                    Stepper("Prioridade \(String(repeating: "★", count: priority))", value: $priority, in: 1...3)
                    Toggle("Tem prazo", isOn: $useDeadline)
                    if useDeadline { DatePicker("Ate", selection: $deadline, displayedComponents: .date) }
                }
                Section("Preco") {
                    TextField("Preco (ex: 899,99)", text: $priceText).keyboardType(.decimalPad)
                    if let p = PriceFetcher.parseNum(priceText), p > 0, store.cfg.roundMode != 0 {
                        Text("Com arredondamento: \(store.money(store.rounded(p)))").foregroundStyle(mint)
                    }
                }
                Section("Ou cola o link do produto") {
                    TextField("https://loja.com/produto", text: $link)
                        .keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
                    Button { Task { await fetch() } } label: {
                        HStack {
                            if fetching { ProgressView() }
                            Text(fetching ? "A ver o preco..." : "Ver preco em tempo real")
                        }
                    }.disabled(link.isEmpty || fetching)
                    if !fetchMsg.isEmpty { Text(fetchMsg).font(.caption).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle(dream == nil ? "Novo sonho" : "Editar sonho")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") { save() }.disabled(name.isEmpty)
                }
            }
            .onAppear { load() }
        }
    }
    func load() {
        guard let d = dream else { return }
        name = d.name; emoji = d.emoji; color = d.color; link = d.link; priority = d.priority
        priceText = d.price > 0 ? String(format: "%.2f", d.price) : ""
        if let dl = d.deadline { useDeadline = true; deadline = dl }
    }
    func fetch() async {
        fetching = true; fetchMsg = ""
        let r = await PriceFetcher.fetch(link)
        fetching = false
        if let t = r.title, name.isEmpty { name = String(t.prefix(50)) }
        if let p = r.price {
            priceText = String(format: "%.2f", p)
            fetchMsg = "Preco encontrado: \(store.money(p))" +
                (store.cfg.roundMode != 0 ? " → arredondado \(store.money(store.rounded(p)))" : "")
        } else {
            fetchMsg = "Nao consegui ler o preco dessa loja (algumas bloqueiam). Escreve o preco a mao — o link fica guardado e eu tento outra vez ao abrir o app."
        }
    }
    func save() {
        let price = PriceFetcher.parseNum(priceText) ?? 0
        if let d = dream, let i = store.dreams.firstIndex(where: { $0.id == d.id }) {
            store.dreams[i].name = name; store.dreams[i].emoji = emoji; store.dreams[i].color = color
            store.dreams[i].price = price; store.dreams[i].link = link; store.dreams[i].priority = priority
            store.dreams[i].deadline = useDeadline ? deadline : nil
            store.dreams[i].history.append(PricePoint(date: Date(), price: price))
        } else {
            var d = Dream(name: name, emoji: emoji, color: color, price: price, link: link, priority: priority)
            d.deadline = useDeadline ? deadline : nil
            if price > 0 { d.history = [PricePoint(date: Date(), price: price)] }
            withAnimation(.spring()) { store.dreams.insert(d, at: 0) }
        }
        dismiss()
    }
}

// MARK: - Detalhe do sonho
struct DreamDetail: View {
    @ObservedObject var store: Store; var dreamId: UUID
    @State private var amountText = ""; @State private var showEdit = false
    @State private var fetching = false; @State private var celebrate = false
    @State private var simDaily = 5.0
    var dream: Dream? { store.dreams.first { $0.id == dreamId } }
    var body: some View {
        ScrollView {
            if let d = dream {
                VStack(spacing: 18) {
                    Text(d.emoji).font(.system(size: 72))
                    Text(d.name).font(.system(size: 28, weight: .bold, design: .rounded))
                        .multilineTextAlignment(.center)
                    let target = store.rounded(d.price)
                    Ring(frac: target > 0 ? d.saved / target : 0, color: palColor(d.color), size: 130)
                    Text("\(store.money(d.saved)) de \(store.money(target))").font(.headline)
                    if store.cfg.roundMode != 0, abs(target - d.price) > 0.001 {
                        Text("preco real \(store.money(d.price))").font(.caption).foregroundStyle(.secondary)
                    }
                    if let dl = d.deadline {
                        let days = max(0, Calendar.current.dateComponents([.day], from: Date(), to: dl).day ?? 0)
                        Text("Prazo em \(days) dias · precisas de \(store.money(days > 0 ? max(0, target - d.saved) / Double(days) : 0))/dia")
                            .font(.subheadline).foregroundStyle(peach)
                    }
                    depositBox(d)
                    simulator(d, target)
                    if !d.link.isEmpty { linkBox(d) }
                    if d.history.count > 1 { historyChart(d) }
                    actions(d)
                    Color.clear.frame(height: 80)
                }.padding(20)
                .overlay { if celebrate { Confetti() } }
            }
        }
        .navigationTitle("Sonho")
        .toolbar { Button("Editar") { showEdit = true } }
        .sheet(isPresented: $showEdit) { if let d = dream { DreamEditor(store: store, dream: d) } }
    }
    func depositBox(_ d: Dream) -> some View {
        VStack(spacing: 12) {
            Text("Cofrinho").font(.headline)
            HStack(spacing: 10) {
                ForEach([1.0, 5.0, 10.0, 20.0], id: \.self) { v in
                    Button("+\(Int(v))") { add(d, v) }
                        .padding(.horizontal, 16).padding(.vertical, 10).glass(99)
                }
            }
            HStack {
                TextField("Valor", text: $amountText).keyboardType(.decimalPad)
                    .padding(12).glass(16)
                Button("Guardar") {
                    if let v = PriceFetcher.parseNum(amountText), v > 0 { add(d, v); amountText = "" }
                }.padding(.horizontal, 18).padding(.vertical, 12)
                    .background(pink.gradient, in: Capsule()).foregroundStyle(.white).bold()
                Button("Tirar") {
                    if let v = PriceFetcher.parseNum(amountText), v > 0 { add(d, -v); amountText = "" }
                }.padding(.horizontal, 14).padding(.vertical, 12).glass(99)
            }
        }.padding(18).glass()
    }
    func add(_ d: Dream, _ v: Double) {
        withAnimation(.spring(response: 0.7, dampingFraction: 0.8)) { store.deposit(d, v) }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if let nd = dream, nd.done, v > 0 { celebrate = true }
    }
    func simulator(_ d: Dream, _ target: Double) -> some View {
        let left = max(0, target - d.saved)
        let days = simDaily > 0 ? Int(ceil(left / simDaily)) : 0
        let date = Calendar.current.date(byAdding: .day, value: days, to: Date()) ?? Date()
        let f = DateFormatter(); f.dateStyle = .medium
        return VStack(alignment: .leading, spacing: 8) {
            Text("Simulador: e se guardares...").font(.headline)
            Slider(value: $simDaily, in: 1...50, step: 1).tint(pink)
            Text("\(store.money(simDaily))/dia → \(days) dias (\(f.string(from: date)))")
                .foregroundStyle(mint)
            Text("Equivale a \(Int(left / 5)) cafes de \(store.money(5)) ☕").font(.caption)
                .foregroundStyle(.secondary)
        }.padding(18).glass()
    }
    func linkBox(_ d: Dream) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Preco ao vivo").font(.headline)
            if let c = d.lastCheck {
                Text("Ultima verificacao: \(c.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button { Task { await refresh(d) } } label: {
                    HStack { if fetching { ProgressView() }; Text("Atualizar preco") }
                }.padding(.horizontal, 16).padding(.vertical, 10).glass(99)
                if let url = URL(string: d.link.hasPrefix("http") ? d.link : "https://" + d.link) {
                    Link("Abrir loja", destination: url)
                        .padding(.horizontal, 16).padding(.vertical, 10).glass(99)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(18).glass()
    }
    func refresh(_ d: Dream) async {
        fetching = true
        let r = await PriceFetcher.fetch(d.link)
        fetching = false
        if let p = r.price, let i = store.dreams.firstIndex(where: { $0.id == d.id }) {
            store.dreams[i].price = p; store.dreams[i].lastCheck = Date()
            store.dreams[i].history.append(PricePoint(date: Date(), price: p))
        }
    }
    func historyChart(_ d: Dream) -> some View {
        VStack(alignment: .leading) {
            Text("Historico de preco").font(.headline)
            Chart(d.history) { p in
                LineMark(x: .value("Data", p.date), y: .value("Preco", p.price))
                    .foregroundStyle(sky).interpolationMethod(.catmullRom)
                AreaMark(x: .value("Data", p.date), y: .value("Preco", p.price))
                    .foregroundStyle(sky.opacity(0.2)).interpolationMethod(.catmullRom)
            }.frame(height: 140)
        }.padding(18).glass()
    }
    func actions(_ d: Dream) -> some View {
        HStack(spacing: 12) {
            Button(d.done ? "Reabrir" : "Conquistado ✨") {
                if let i = store.dreams.firstIndex(where: { $0.id == d.id }) {
                    store.dreams[i].done.toggle(); if store.dreams[i].done { celebrate = true }
                }
            }.padding(.horizontal, 16).padding(.vertical, 12).glass(99)
            Button("Arquivar") {
                if let i = store.dreams.firstIndex(where: { $0.id == d.id }) { store.dreams[i].archived = true }
            }.padding(.horizontal, 16).padding(.vertical, 12).glass(99)
            Button(role: .destructive) {
                store.dreams.removeAll { $0.id == d.id }
            } label: { Image(systemName: "trash") }
                .padding(.horizontal, 16).padding(.vertical, 12).glass(99)
        }
    }
}

// MARK: - Entrada natural com IA
struct QuickAddView: View {
    @ObservedObject var store: Store; var seed: String = ""
    @Environment(\.dismiss) var dismiss
    @State private var text = ""; @State private var savedMsg = ""
    var parsed: Parsed? { Brain.parse(text) }
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                Text("Conta-me como falas 🖤").font(.system(size: 26, weight: .bold, design: .rounded))
                Text("Ex: “Hoje eu comprei 2 cafes cada um por 5€” · “recebi 50 de mesada” · “pizza 12,50”")
                    .font(.subheadline).foregroundStyle(.secondary)
                TextField("Hoje eu comprei...", text: $text, axis: .vertical)
                    .lineLimit(2...4).padding(16).glass(20)
                    .onAppear { if text.isEmpty { text = seed } }
                if let p = parsed {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: "sparkles").foregroundStyle(pink)
                            Text("A IA entendeu:").bold()
                        }
                        Text("\(p.title) · \(p.category) · \(p.income ? "receita" : "gasto")")
                        Text(p.explain + " " + store.cfg.symbol)
                            .font(.system(size: 30, weight: .bold, design: .rounded))
                            .foregroundStyle(p.income ? mint : pink)
                        if store.cfg.roundUp, !p.income {
                            let diff = ceil(p.total) - p.total
                            if diff > 0.001 {
                                Text("Troco virtual: +\(store.money(diff)) pro sonho prioritario")
                                    .font(.caption).foregroundStyle(mint)
                            }
                        }
                    }.padding(18).glass()
                    .transition(.scale(scale: 0.95).combined(with: .opacity))
                    Button { save(p) } label: {
                        Text("Guardar \(store.money(p.total))").bold()
                            .frame(maxWidth: .infinity).padding(.vertical, 16)
                            .background(pink.gradient, in: Capsule()).foregroundStyle(.white)
                    }
                }
                if !savedMsg.isEmpty { Text(savedMsg).foregroundStyle(mint) }
                Spacer()
            }.padding(20)
            .animation(.spring(response: 0.5, dampingFraction: 0.85), value: text)
            .navigationTitle("Entrada magica")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } }
        }
    }
    func save(_ p: Parsed) {
        store.txs.insert(Tx(title: p.title, amount: p.income ? p.total : -p.total,
                            category: p.category, date: p.date, raw: text), at: 0)
        if store.cfg.roundUp, !p.income {
            let diff = ceil(p.total) - p.total
            if diff > 0.001, let top = store.activeDreams.filter({ !$0.done })
                .sorted(by: { $0.priority > $1.priority }).first {
                store.deposit(top, diff)
            }
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        savedMsg = "Guardado: \(p.title) \(store.money(p.total)) 🖤"
        text = ""
    }
}

// MARK: - Hoje / transacoes
struct TodayView: View {
    @ObservedObject var store: Store; var quick: () -> Void
    @State private var filter = "Tudo"
    let cats = ["Tudo", "Cafe", "Comida", "Transporte", "Jogo", "Escola", "Roupa", "Assinatura", "Sonho", "Receita", "Outros"]
    var list: [Tx] { store.txs.filter { filter == "Tudo" || $0.category == filter } }
    var body: some View {
        NavigationStack {
            List {
                Section { budgetCard.listRowBackground(Color.clear) }
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack { ForEach(cats, id: \.self) { c in
                            Button(c) { filter = c }.font(.caption.bold())
                                .padding(.horizontal, 13).padding(.vertical, 8)
                                .background(filter == c ? pink : .white.opacity(0.1), in: Capsule())
                                .foregroundStyle(.white)
                        } }
                    }.listRowBackground(Color.clear)
                }
                Section("Movimentos") {
                    if list.isEmpty { Text("Nada ainda. Toca no + e conta-me 🖤").foregroundStyle(.secondary) }
                    ForEach(list) { t in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.title).lineLimit(1)
                                Text("\(t.category) · \(t.date.formatted(date: .abbreviated, time: .omitted))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text((t.amount >= 0 ? "+" : "−") + store.money(abs(t.amount)))
                                .bold().foregroundStyle(t.amount >= 0 ? mint : .primary)
                        }
                    }.onDelete { idx in
                        let ids = idx.map { list[$0].id }
                        store.txs.removeAll { ids.contains($0.id) }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Hoje")
            .toolbar { Button { quick() } label: { Image(systemName: "sparkles") } }
        }
    }
    var budgetCard: some View {
        let left = store.cfg.budget - store.monthSpent
        let daysInMonth = Calendar.current.range(of: .day, in: .month, for: Date())?.count ?? 30
        let day = Calendar.current.component(.day, from: Date())
        let perDay = max(0, left) / Double(max(1, daysInMonth - day + 1))
        let streak = savingStreak
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading) {
                    Text("Orcamento do mes").font(.caption).foregroundStyle(.secondary)
                    Text(store.money(max(0, left)) + " livres").font(.title2.bold())
                }
                Spacer()
                VStack(alignment: .trailing) {
                    Text("🔥 \(streak) dias").bold().foregroundStyle(peach)
                    Text("a guardar").font(.caption2).foregroundStyle(.secondary)
                }
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.12))
                    Capsule().fill((left >= 0 ? mint : pink).gradient)
                        .frame(width: g.size.width * min(1, store.cfg.budget > 0 ? store.monthSpent / store.cfg.budget : 0))
                }
            }.frame(height: 10)
            Text("Gastaste \(store.money(store.monthSpent)) · recebeste \(store.money(store.monthIncome)) · podes gastar \(store.money(perDay))/dia")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(18).glass()
    }
    var savingStreak: Int {
        var streak = 0; let cal = Calendar.current
        for back in 0..<60 {
            guard let day = cal.date(byAdding: .day, value: -back, to: Date()) else { break }
            let savedThatDay = store.txs.contains {
                $0.category == "Sonho" && cal.isDate($0.date, inSameDayAs: day)
            }
            if savedThatDay { streak += 1 } else if back > 0 { break }
        }
        return streak
    }
}

// MARK: - Insights
struct InsightsView: View {
    @ObservedObject var store: Store
    @State private var showSubs = false
    var byCat: [(String, Double)] {
        var m: [String: Double] = [:]
        for t in store.monthTxs where t.amount < 0 { m[t.category, default: 0] += -t.amount }
        return m.sorted { $0.value > $1.value }.map { ($0.key, $0.value) }
    }
    var last7: [(Date, Double)] {
        let cal = Calendar.current
        return (0..<7).reversed().map { back in
            let day = cal.date(byAdding: .day, value: -back, to: Date()) ?? Date()
            let spent = -store.txs.filter { $0.amount < 0 && cal.isDate($0.date, inSameDayAs: day) }
                .reduce(0) { $0 + $1.amount }
            return (day, spent)
        }
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Insights").font(.system(size: 30, weight: .bold, design: .rounded))
                    insightCard
                    VStack(alignment: .leading) {
                        Text("Gastos por categoria (mes)").font(.headline)
                        if byCat.isEmpty { Text("Sem gastos este mes ainda.").foregroundStyle(.secondary) }
                        Chart(byCat, id: \.0) { item in
                            BarMark(x: .value("Valor", item.1), y: .value("Categoria", item.0))
                                .foregroundStyle(pink.gradient).cornerRadius(6)
                        }.frame(height: CGFloat(max(90, byCat.count * 38)))
                    }.padding(18).glass()
                    VStack(alignment: .leading) {
                        Text("Ultimos 7 dias").font(.headline)
                        Chart(last7, id: \.0) { item in
                            BarMark(x: .value("Dia", item.0, unit: .day), y: .value("Gasto", item.1))
                                .foregroundStyle(sky.gradient).cornerRadius(6)
                        }.frame(height: 150)
                    }.padding(18).glass()
                    subsCard
                    fxCard
                    Color.clear.frame(height: 90)
                }.padding(.horizontal, 20)
            }
            .navigationTitle("Insights")
            .sheet(isPresented: $showSubs) { SubsView(store: store) }
        }
    }
    var insightCard: some View {
        let top = byCat.first
        let dream = store.activeDreams.filter { !$0.done }.sorted { $0.priority > $1.priority }.first
        return VStack(alignment: .leading, spacing: 8) {
            Label("A IA reparou", systemImage: "sparkles").bold().foregroundStyle(pink)
            if let top {
                Text("Maior gasto do mes: \(top.0) com \(store.money(top.1)).")
                if let dream, dream.price > 0 {
                    Text("Isso e \(Int(top.1 / store.rounded(dream.price) * 100))% do sonho “\(dream.name)” 👀")
                        .foregroundStyle(.secondary)
                }
            } else { Text("Regista gastos com o + e eu comeco a reparar em padroes 🖤") }
            let coffee = store.monthTxs.filter { $0.category == "Cafe" }.reduce(0) { $0 - $1.amount }
            if coffee > 0 { Text("Cafes este mes: \(store.money(coffee)) ☕").font(.caption) }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(18).glass()
    }
    var subsCard: some View {
        let monthly = store.subs.reduce(0) { $0 + ($1.monthly ? $1.amount : $1.amount / 12) }
        return VStack(alignment: .leading, spacing: 8) {
            HStack { Text("Assinaturas").font(.headline); Spacer()
                Button("Gerir") { showSubs = true } }
            Text("\(store.subs.count) assinaturas · \(store.money(monthly))/mes · \(store.money(monthly * 12))/ano")
                .foregroundStyle(.secondary)
            ForEach(store.subs) { s in
                HStack { Text(s.name); Spacer()
                    Text(store.money(s.amount) + (s.monthly ? "/mes" : "/ano")).foregroundStyle(.secondary) }
            }
        }.padding(18).glass()
    }
    var fxCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Os teus sonhos noutras moedas").font(.headline)
            Text("Total guardado \(store.money(store.totalSaved)) ≈ R$ \(Brain.fmt(store.totalSaved * store.cfg.fxBRL)) · $ \(Brain.fmt(store.totalSaved * store.cfg.fxUSD))")
                .foregroundStyle(.secondary)
            Text("Taxas editaveis nos Ajustes.").font(.caption2).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(18).glass()
    }
}

struct SubsView: View {
    @ObservedObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State private var name = ""; @State private var amount = ""; @State private var monthly = true
    var body: some View {
        NavigationStack {
            Form {
                Section("Nova assinatura") {
                    TextField("Nome (Spotify, Netflix...)", text: $name)
                    TextField("Valor", text: $amount).keyboardType(.decimalPad)
                    Picker("Periodo", selection: $monthly) {
                        Text("Mensal").tag(true); Text("Anual").tag(false)
                    }.pickerStyle(.segmented)
                    Button("Adicionar") {
                        if let v = PriceFetcher.parseNum(amount), !name.isEmpty {
                            store.subs.append(Sub(name: name, amount: v, monthly: monthly))
                            name = ""; amount = ""
                        }
                    }
                }
                Section("As tuas") {
                    ForEach(store.subs) { s in
                        HStack { Text(s.name); Spacer()
                            Text(store.money(s.amount) + (s.monthly ? "/mes" : "/ano")) }
                    }.onDelete { store.subs.remove(atOffsets: $0) }
                }
            }.navigationTitle("Assinaturas")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Feito") { dismiss() } } }
        }
    }
}

// MARK: - Ajustes
struct SettingsView: View {
    @ObservedObject var store: Store
    @State private var backupText = ""; @State private var msg = ""
    var csv: String {
        var s = "data,titulo,categoria,valor\n"
        for t in store.txs {
            s += "\(t.date.formatted(date: .numeric, time: .omitted)),\"\(t.title)\",\(t.category),\(t.amount)\n"
        }
        return s
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("Precos dos sonhos") {
                    Picker("Arredondar preco", selection: $store.cfg.roundMode) {
                        Text("Nao arredondar").tag(0)
                        Text("Euro mais perto").tag(1)
                        Text("Multiplo de 5").tag(2)
                        Text("Multiplo de 10").tag(3)
                        Text("Sempre para cima").tag(4)
                    }
                    Text("Ex: 899,99 → \(store.money(store.rounded(899.99)))")
                        .font(.caption).foregroundStyle(.secondary)
                    Picker("Moeda", selection: $store.cfg.symbol) {
                        Text("€ Euro").tag("€"); Text("R$ Real").tag("R$"); Text("$ Dolar").tag("$")
                    }
                }
                Section("Metas") {
                    HStack { Text("Orcamento mensal"); Spacer()
                        TextField("300", value: $store.cfg.budget, format: .number)
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 90) }
                    HStack { Text("Guardar por dia"); Spacer()
                        TextField("5", value: $store.cfg.dailyGoal, format: .number)
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 90) }
                    Toggle("Troco virtual (round-up)", isOn: $store.cfg.roundUp)
                    Text("Cada gasto arredonda para cima e a diferenca vai pro sonho prioritario.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Lembrete diario") {
                    Stepper("As \(store.cfg.reminderHour):00", value: $store.cfg.reminderHour, in: 6...23)
                    Button("Ativar lembrete") { scheduleReminder() }
                }
                Section("Seguranca") {
                    Toggle("Bloquear com Face ID", isOn: $store.cfg.lock)
                }
                Section("Conversao (taxas manuais)") {
                    HStack { Text("1 € = R$"); Spacer()
                        TextField("6", value: $store.cfg.fxBRL, format: .number)
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 90) }
                    HStack { Text("1 € = $"); Spacer()
                        TextField("1.08", value: $store.cfg.fxUSD, format: .number)
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 90) }
                }
                Section("Dados") {
                    ShareLink(item: csv) { Label("Exportar movimentos (CSV)", systemImage: "square.and.arrow.up") }
                    Button("Copiar backup completo") {
                        backupText = makeBackup(); UIPasteboard.general.string = backupText
                        msg = "Backup copiado 🖤"
                    }
                    TextField("Cola um backup para restaurar", text: $backupText, axis: .vertical)
                        .lineLimit(2...4)
                    Button("Restaurar backup colado") { restore() }
                    if !msg.isEmpty { Text(msg).font(.caption).foregroundStyle(mint) }
                    Text("Tudo fica so no teu iPhone. Sem conta, sem servidor. Atalho: sonha://add?text=2%20cafes%20cada%205")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Arquivados") {
                    ForEach(store.dreams.filter { $0.archived }) { d in
                        HStack { Text(d.emoji + " " + d.name); Spacer()
                            Button("Voltar") {
                                if let i = store.dreams.firstIndex(where: { $0.id == d.id }) {
                                    store.dreams[i].archived = false
                                }
                            } }
                    }
                    if store.dreams.filter({ $0.archived }).isEmpty {
                        Text("Nada arquivado.").foregroundStyle(.secondary)
                    }
                }
            }.navigationTitle("Ajustes")
        }
    }
    func scheduleReminder() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { ok, _ in
            guard ok else { return }
            var dc = DateComponents(); dc.hour = store.cfg.reminderHour; dc.minute = 0
            let c = UNMutableNotificationContent()
            c.title = "[ Sonha ]"; c.body = "Guardaste alguma coisa hoje pros teus sonhos? 🖤"; c.sound = .default
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: ["sonha-daily"])
            center.add(UNNotificationRequest(identifier: "sonha-daily", content: c,
                       trigger: UNCalendarNotificationTrigger(dateMatching: dc, repeats: true)))
            DispatchQueue.main.async { msg = "Lembrete diario ativado as \(store.cfg.reminderHour):00" }
        }
    }
    func makeBackup() -> String {
        let e = JSONEncoder()
        let parts = [try? e.encode(store.dreams), try? e.encode(store.txs),
                     try? e.encode(store.subs), try? e.encode(store.cfg)]
        return parts.map { $0?.base64EncodedString() ?? "" }.joined(separator: ".")
    }
    func restore() {
        let parts = backupText.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".")
        guard parts.count == 4 else { msg = "Backup invalido."; return }
        let dec = JSONDecoder()
        if let d = Data(base64Encoded: String(parts[0])),
           let v = try? dec.decode([Dream].self, from: d) { store.dreams = v }
        if let d = Data(base64Encoded: String(parts[1])),
           let v = try? dec.decode([Tx].self, from: d) { store.txs = v }
        if let d = Data(base64Encoded: String(parts[2])),
           let v = try? dec.decode([Sub].self, from: d) { store.subs = v }
        if let d = Data(base64Encoded: String(parts[3])),
           let v = try? dec.decode(Settings.self, from: d) { store.cfg = v }
        msg = "Backup restaurado 🖤"
    }
}
