import AppKit
import SwiftUI

// Lo que se guarda de cada widget transparente: qué es, con qué diseño, su estilo y dónde está.

enum DeskCategory: String, CaseIterable, Identifiable {
    case conjuntos = "Conjuntos", todos = "Todos", hora = "Hora y fecha", clima = "Clima", musica = "Música"
    case dia = "Tu día", mac = "Tu Mac", texto = "Texto"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .conjuntos: "square.grid.2x2"
        case .todos: "sparkles"
        case .hora: "clock"
        case .clima: "cloud.sun"
        case .musica: "music.note"
        case .dia: "checklist"
        case .mac: "laptopcomputer"
        case .texto: "textformat"
        }
    }
}

enum DeskOption { case hours, name, city, symbol, title, text, date }

enum DeskKind: String, Codable, CaseIterable, Identifiable {
    case reloj, fecha, saludo, clima, musica, calendario, agenda, nota, progreso, cuenta, texto, bateria, sistema, apps, discos, internet, bolsa
    var id: String { rawValue }

    struct Design: Identifiable, Hashable { let id: String, name: String }

    private var info: (title: String, category: DeskCategory, designs: [(String, String)], options: [DeskOption]) {
        switch self {
        case .reloj: ("Reloj", .hora, [("cifras", "Cifras"), ("apilado", "Apilado"), ("palabras", "En palabras"), ("agujas", "Agujas")], [.hours])
        case .fecha: ("Fecha", .hora, [("dia", "Día grande"), ("linea", "Una línea"), ("semana", "Nombre del día")], [])
        case .saludo: ("Saludo", .texto, [("grande", "Grande"), ("linea", "Una línea")], [.name])
        case .clima: ("Clima", .clima, [("ahora", "Ahora"), ("semana", "Semana"), ("linea", "Una línea")], [.city])
        case .musica: ("Música", .musica, [("titulo", "Título"), ("portada", "Con portada"), ("linea", "Una línea")], [])
        case .calendario: ("Calendario", .hora, [("mes", "Mes"), ("semana", "Semana")], [])
        case .agenda: ("Agenda", .dia, [("lista", "Lista"), ("proximo", "Lo próximo")], [])
        case .nota: ("Nota", .dia, [("nota", "Nota")], [])
        case .progreso: ("Progreso", .dia, [("puntos", "Año en puntos"), ("lineas", "Líneas"), ("numero", "Número")], [])
        case .cuenta: ("Cuenta regresiva", .dia, [("dias", "Días"), ("linea", "Una línea")], [.title, .date])
        case .texto: ("Tu texto", .texto, [("frase", "Frase"), ("titular", "Titular")], [.text])
        case .bateria: ("Batería", .mac, [("numero", "Número"), ("anillo", "Anillo"), ("linea", "Una línea")], [])
        case .sistema: ("RAM y CPU", .mac, [("anillos", "Anillos"), ("lineas", "Líneas")], [])
        case .apps: ("Apps que más usan", .mac, [("lista", "Lista")], [])
        case .discos: ("Discos", .mac, [("lineas", "Líneas")], [])
        case .internet: ("Internet", .mac, [("linea", "Una línea")], [])
        case .bolsa: ("Bolsa", .dia, [("grafico", "Gráfico"), ("linea", "Una línea")], [.symbol])
        }
    }
    var title: String { info.title }
    var category: DeskCategory { info.category }
    var designs: [Design] { info.designs.map { Design(id: $0.0, name: $0.1) } }
    var options: [DeskOption] { info.options }
}

struct DeskStyle: Codable, Equatable {
    /// Una de `systemFonts` o el nombre de una familia instalada.
    var font = "system"
    var weight = 600.0             // 100 (fina) … 900 (negra): el texto principal
    var size = 1.0                 // todo el widget
    var small = 1.0                // solo el texto secundario
    var color = "FFFFFF"
    var accent = "FFFFFF"          // líneas, anillos y lo destacado
    var opacity = 1.0
    var spacing = 0.0              // espacio entre letras
    var upper = false
    var align = Align.left
    var shadow = Shadow.soft
    var line = 1.0                 // grosor de las líneas

    enum Align: String, Codable, CaseIterable { case left, center, right }
    enum Shadow: String, Codable, CaseIterable { case none, soft, strong }

    static let systemFonts: [(id: String, name: String)] =
        [("system", "Normal"), ("rounded", "Redonda"), ("serif", "Serif"), ("mono", "Técnica"), ("condensed", "Estrecha"), ("expanded", "Ancha")]
}

/// Estilos listos: se elige uno en la tienda y todos los widgets se ven con él.
struct DeskTheme: Identifiable {
    let id: String, style: DeskStyle
    static let all: [DeskTheme] = [
        .init(id: "Limpia", style: DeskStyle()),
        .init(id: "Fina", style: DeskStyle(weight: 200, spacing: 0.3, line: 0.5)),
        .init(id: "Editorial", style: DeskStyle(font: "serif", weight: 400, line: 0.5)),
        .init(id: "Redonda", style: DeskStyle(font: "rounded", weight: 700, line: 1.6)),
        .init(id: "Técnica", style: DeskStyle(font: "mono", weight: 400, small: 0.95, line: 0.6)),
        .init(id: "Cartel", style: DeskStyle(font: "condensed", weight: 900, spacing: 0.4, upper: true, line: 1.4)),
        .init(id: "Didot", style: DeskStyle(font: "Didot", weight: 400, spacing: 0.4, line: 0.4)),
        .init(id: "Neón", style: DeskStyle(font: "rounded", weight: 500, accent: "7CF5D6", line: 1)),
    ]
}

struct DeskItem: Codable, Equatable, Identifiable {
    /// Bordes izquierdo, centro y derecho, y borde de arriba, como fracción de la pantalla: al
    /// cambiar el tamaño del texto se queda quieto el lado de la alineación.
    struct Place: Codable, Equatable { var l, m, r, top: Double; var screen: String }

    var id = UUID().uuidString
    var kind: DeskKind
    var design: String
    var style = DeskStyle()
    var place: Place?

    var hours24: Bool?             // nil: como el Mac
    var name = ""
    var city = ""                  // vacío: la de la zona horaria
    var symbol = ""
    var title = "Vacaciones"
    var text = "Hoy también cuenta."
    var date = Calendar.current.date(byAdding: .day, value: 30, to: Calendar.current.startOfDay(for: .now)) ?? .now

    var label: String {
        let d = kind.designs.count > 1 ? kind.designs.first { $0.id == design }?.name : nil
        return d.map { "\(kind.title) · \($0)" } ?? kind.title
    }
}

/// Un escritorio completo ya armado (posiciones en una pantalla útil de 1408 × 819).
struct DeskSet: Identifiable {
    let id: String, note: String, theme: String
    let parts: [(kind: DeskKind, design: String, x: CGFloat, y: CGFloat, align: DeskStyle.Align, size: Double)]

    static let all: [DeskSet] = [
        .init(id: "Aire", note: "Poco y ligero, al centro", theme: "Fina", parts: [
            (.reloj, "cifras", 704, 110, .center, 1.35), (.fecha, "linea", 704, 262, .center, 1.05),
            (.clima, "linea", 704, 300, .center, 1), (.musica, "titulo", 704, 610, .center, 1)]),
        .init(id: "Editorial", note: "Como la portada de una revista", theme: "Editorial", parts: [
            (.reloj, "palabras", 70, 300, .left, 1.25), (.fecha, "linea", 74, 505, .left, 1),
            (.progreso, "puntos", 1338, 80, .right, 1), (.clima, "ahora", 74, 600, .left, 0.9), (.musica, "portada", 1338, 620, .right, 1)]),
        .init(id: "Taller", note: "Tu Mac de un vistazo", theme: "Técnica", parts: [
            (.reloj, "cifras", 1338, 70, .right, 0.9), (.fecha, "linea", 1338, 180, .right, 0.95), (.sistema, "lineas", 1338, 260, .right, 1),
            (.apps, "lista", 1338, 390, .right, 1), (.internet, "linea", 1338, 570, .right, 1), (.bateria, "linea", 1338, 620, .right, 1)]),
        .init(id: "Cartel", note: "Grande y con carácter", theme: "Cartel", parts: [
            (.fecha, "semana", 70, 380, .left, 1.5), (.reloj, "cifras", 70, 560, .left, 1), (.clima, "semana", 1338, 620, .right, 1)]),
    ]

    var items: [DeskItem] {
        let base = DeskTheme.all.first { $0.id == theme }?.style ?? DeskStyle()
        return parts.map { p in
            var i = DeskItem(kind: p.kind, design: p.design, style: base)
            i.style.align = p.align; i.style.size = p.size
            let x = Double(p.x / 1408)
            i.place = .init(l: x, m: x, r: x, top: Double(p.y / 819), screen: "")
            return i
        }
    }
}

// MARK: - Lo que está puesto

@MainActor
final class DeskStore: ObservableObject {
    private static let key = "deskItems", enabledKey = "deskWidgets"
    @Published var items: [DeskItem] { didSet { if items != oldValue { saveSoon() } } }
    @Published var enabled: Bool { didSet { if persists { UserDefaults.standard.set(enabled, forKey: Self.enabledKey) } } }
    /// El que se está editando en la tienda.
    @Published var selected: String?
    let persists: Bool
    /// Primera vez con la tienda: se abre sola para elegir.
    let isNew: Bool
    private var pending: DispatchWorkItem?

    init(preview: [DeskItem]? = nil) {
        persists = preview == nil
        let d = UserDefaults.standard
        enabled = preview != nil || d.object(forKey: Self.enabledKey) as? Bool ?? true
        let saved = d.data(forKey: Self.key)
        isNew = preview == nil && saved == nil
        // Uno a uno: si algún día un widget deja de existir, los demás se conservan.
        struct Loose: Decodable { var item: DeskItem?; init(from d: Decoder) throws { item = try? DeskItem(from: d) } }
        items = preview ?? saved.flatMap { try? JSONDecoder().decode([Loose].self, from: $0) }?.compactMap(\.item) ?? []
    }

    private func saveSoon() {
        guard persists else { return }
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.save() } }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }
    func save() {
        pending?.cancel(); pending = nil
        guard persists, let d = try? JSONEncoder().encode(items) else { return }
        UserDefaults.standard.set(d, forKey: Self.key)
    }

    func item(_ id: String?) -> DeskItem? { items.first { $0.id == id } }
    func update(_ id: String, _ change: (inout DeskItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        var x = items[i]; change(&x)
        if x != items[i] { items[i] = x }
    }
    @discardableResult func add(_ item: DeskItem) -> String {
        if !enabled { enabled = true }
        items.append(item); return item.id
    }
    func duplicate(_ id: String) {
        guard var x = item(id) else { return }
        x.id = UUID().uuidString; x.place = nil
        items.append(x)
        if selected != nil { selected = x.id }
    }
    func remove(_ id: String) {
        if selected == id { selected = nil }
        items.removeAll { $0.id == id }
    }
    func apply(_ set: DeskSet) {
        selected = nil
        if !enabled { enabled = true }
        items = set.items
    }
}

// MARK: - Color

extension Color {
    init(hex: String) {
        let v = UInt32(hex, radix: 16) ?? 0xFFFFFF
        self.init(.sRGB, red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }
    var hex: String {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return "FFFFFF" }
        func b(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "%02X%02X%02X", b(c.redComponent), b(c.greenComponent), b(c.blueComponent))
    }
}
