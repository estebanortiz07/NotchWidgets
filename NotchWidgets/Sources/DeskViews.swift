import SwiftUI

// Los diseños de los widgets transparentes: solo letra y líneas sobre el fondo de pantalla. Todo lo
// que se ve sale del estilo del widget (`DeskLook`), que se cambia en la tienda.

/// El estilo ya convertido en letras, colores y medidas.
struct DeskLook {
    let s: DeskStyle
    init(_ s: DeskStyle) { self.s = s }

    /// Medida general y la del texto secundario.
    var k: CGFloat { s.size }
    var t: CGFloat { s.size * s.small }
    /// Para las filas de ancho fijo: crecen con el texto secundario y con las letras más anchas.
    var w: CGFloat { max(k, t) * (s.font == "mono" ? 1.18 : s.font == "expanded" ? 1.22 : 1) + max(0, s.spacing) * k * 0.05 }
    var color: Color { Color(hex: s.color) }
    var accent: Color { Color(hex: s.accent) }
    var track: Color { color.opacity(0.24) }
    var stroke: CGFloat { max(1, 3 * s.line * k) }

    var h: HorizontalAlignment { s.align == .left ? .leading : s.align == .right ? .trailing : .center }
    var frame: Alignment { s.align == .left ? .leading : s.align == .right ? .trailing : .center }
    var text: TextAlignment { s.align == .left ? .leading : s.align == .right ? .trailing : .center }

    /// Texto principal, con el grosor elegido.
    func big(_ size: CGFloat) -> Font { Self.font(s.font, size * k, s.weight) }
    /// Texto secundario: acompaña al principal sin llegar a los extremos (muy fino no se lee pequeño).
    func body(_ size: CGFloat) -> Font { Self.font(s.font, size * t, min(max(s.weight, 400), 600)) }
    func strong(_ size: CGFloat) -> Font { Self.font(s.font, size * t, min(max(s.weight + 200, 600), 800)) }
    func icon(_ size: CGFloat) -> Font { .system(size: size * t, weight: s.weight < 350 ? .light : s.weight < 650 ? .medium : .bold) }

    static func font(_ name: String, _ size: CGFloat, _ weight: Double) -> Font {
        let w: Font.Weight = weight < 150 ? .ultraLight : weight < 250 ? .thin : weight < 350 ? .light : weight < 450 ? .regular
            : weight < 550 ? .medium : weight < 650 ? .semibold : weight < 750 ? .bold : weight < 850 ? .heavy : .black
        switch name {
        case "system": return .system(size: size, weight: w)
        case "rounded": return .system(size: size, weight: w, design: .rounded)
        case "serif": return .system(size: size, weight: w, design: .serif)
        case "mono": return .system(size: size, weight: w, design: .monospaced)
        case "condensed": return .system(size: size, weight: w).width(.condensed)
        case "expanded": return .system(size: size, weight: w).width(.expanded)
        default:
            // La familia instalada, en la variante más parecida al grosor pedido.
            let n = weight < 150 ? 2 : weight < 250 ? 3 : weight < 350 ? 4 : weight < 450 ? 5 : weight < 550 ? 6 : weight < 650 ? 8 : weight < 750 ? 9 : weight < 850 ? 10 : 12
            if let f = NSFontManager.shared.font(withFamily: name, traits: [], weight: n, size: size) { return Font(f) }
            return .system(size: size, weight: w)
        }
    }
}

/// De dónde leen los widgets.
@MainActor
final class DeskSources {
    let music: MusicModel
    let state = DeskState()
    let stats = DeskStats(), apps = DeskApps(), power = DeskPower(), agenda = DeskAgenda()
    private(set) var weathers: [String: DeskWeather] = [:], stocks: [String: DeskStock] = [:]
    /// Con datos de ejemplo: para el catálogo de la tienda y las pruebas.
    let isSample: Bool

    init(music: MusicModel, sample: Bool = false) {
        self.music = music; isSample = sample
        if sample { stats.setPreview(); apps.setPreview(); power.setPreview(); agenda.setPreview() }
    }
    func weather(_ city: String) -> DeskWeather {
        let c = isSample ? "" : DeskWeather.city(city)
        if let w = weathers[c] { return w }
        let w = DeskWeather(city: c); if isSample { w.setPreview() }
        weathers[c] = w; return w
    }
    func stock(_ symbol: String) -> DeskStock {
        let s = isSample ? "" : symbol.uppercased()
        if let w = stocks[s] { return w }
        let w = DeskStock(symbol: s); if isSample { w.setPreview() }
        stocks[s] = w; return w
    }
    /// Suelta las ciudades y acciones que ya no usa nadie.
    func keep(cities: Set<String>, symbols: Set<String>) {
        for (k, w) in weathers where !cities.contains(k) { w.setActive(false); weathers[k] = nil }
        for (k, s) in stocks where !symbols.contains(k) { s.setActive(false); stocks[k] = nil }
    }
}

/// Un widget completo, a su tamaño natural.
struct DeskWidget: View {
    let item: DeskItem
    let src: DeskSources

    var body: some View {
        let l = DeskLook(item.style)
        content(l)
            .foregroundStyle(l.color)
            .multilineTextAlignment(l.text)
            .textCase(item.style.upper ? .uppercase : nil)
            .tracking(item.style.spacing * item.style.size)
            .opacity(item.style.opacity)
            .fixedSize()
            .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private func content(_ l: DeskLook) -> some View {
        switch item.kind {
        case .reloj: DeskClock(l: l, design: item.design, hours24: item.hours24)
        case .fecha: DeskDate(l: l, design: item.design)
        case .saludo: DeskGreeting(l: l, design: item.design, name: item.name)
        case .clima: DeskWeatherView(weather: src.weather(item.city), l: l, design: item.design)
        case .musica: DeskMusic(music: src.music, state: src.state, l: l, design: item.design)
        case .calendario: DeskCalendar(l: l, design: item.design)
        case .agenda: DeskAgendaView(agenda: src.agenda, l: l, design: item.design)
        case .nota: DeskNote(l: l, sample: src.isSample)
        case .progreso: DeskProgress(l: l, design: item.design)
        case .cuenta: DeskCountdown(l: l, design: item.design, title: item.title, date: item.date)
        case .texto: DeskText(l: l, design: item.design, text: item.text)
        case .bateria: DeskBattery(power: src.power, l: l, design: item.design)
        case .sistema: DeskSystem(stats: src.stats, l: l, design: item.design)
        case .apps: DeskAppsView(apps: src.apps, l: l)
        case .discos: DeskDisks(power: src.power, l: l)
        case .internet: DeskNetwork(stats: src.stats, l: l)
        case .bolsa: DeskStockView(stock: src.stock(item.symbol), l: l, design: item.design)
        }
    }
}

// MARK: - Piezas

private struct Line: View {
    var value: Double, l: DeskLook, width: CGFloat, color: Color?
    init(_ value: Double, _ l: DeskLook, _ width: CGFloat, color: Color? = nil) { self.value = value; self.l = l; self.width = width; self.color = color }
    var body: some View {
        let w = width * l.w, v = min(max(value, 0), 1)
        Capsule().fill(l.track).frame(width: w, height: l.stroke)
            .overlay(alignment: .leading) { Capsule().fill(color ?? l.accent).frame(width: max(l.stroke, w * v)) }
    }
}

private struct Ring: View {
    var value: Double, l: DeskLook, side: CGFloat, text: String, label: String?
    var body: some View {
        VStack(spacing: 8 * l.k) {
            ZStack {
                Circle().stroke(l.track, lineWidth: l.stroke)
                Circle().trim(from: 0, to: min(max(value, 0), 1)).stroke(l.accent, style: StrokeStyle(lineWidth: l.stroke, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(text).font(l.big(side * 0.27)).monospacedDigit()
            }
            .frame(width: side * l.k, height: side * l.k)
            if let label { Text(label).font(l.body(12)).opacity(0.8) }
        }
        .padding(l.stroke / 2)
    }
}

private func cap(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

// MARK: - Hora y fecha

struct DeskClock: View {
    let l: DeskLook, design: String, hours24: Bool?
    private static let system24 = !(DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? "").contains("a")

    var body: some View {
        TimelineView(.everyMinute) { c in
            let h = Calendar.current.component(.hour, from: c.date), m = Calendar.current.component(.minute, from: c.date)
            let shown = hours24 ?? Self.system24 ? h : (h % 12 == 0 ? 12 : h % 12)
            switch design {
            case "apilado":
                VStack(alignment: l.h, spacing: -26 * l.k) {
                    Text(String(format: "%02d", shown)); Text(String(format: "%02d", m)).foregroundStyle(l.accent).opacity(0.62)
                }
                .font(l.big(118)).monospacedDigit().padding(.vertical, -14 * l.k)
            case "palabras":
                let w = Self.words(h, m)
                VStack(alignment: l.h, spacing: -4 * l.k) {
                    Text(w.0).font(l.big(50))
                    Text(w.1).font(l.big(50)).foregroundStyle(l.accent).opacity(0.62)
                }
            case "agujas": hands(h, m)
            default:
                Text("\(shown):\(String(format: "%02d", m))").font(l.big(92)).monospacedDigit().padding(.vertical, -10 * l.k)
            }
        }
    }

    private static func words(_ h: Int, _ m: Int) -> (String, String) {
        let f = NumberFormatter(); f.locale = Locale(identifier: "es"); f.numberStyle = .spellOut
        func say(_ n: Int) -> String { f.string(from: n as NSNumber) ?? "\(n)" }
        let x = h % 12 == 0 ? 12 : h % 12
        return (x == 1 ? "La una" : cap(say(x)), m == 0 ? "en punto" : m == 15 ? "y cuarto" : m == 30 ? "y media" : "y \(say(m))")
    }

    private func hands(_ h: Int, _ m: Int) -> some View {
        Canvas { g, size in
            let r = size.width / 2, c = CGPoint(x: r, y: r)
            func at(_ turn: Double, _ d: Double) -> CGPoint { CGPoint(x: c.x + sin(turn * 2 * .pi) * r * d, y: c.y - cos(turn * 2 * .pi) * r * d) }
            func draw(_ turn: Double, _ a: Double, _ b: Double, _ w: CGFloat, _ color: Color) {
                g.stroke(Path { $0.move(to: at(turn, a)); $0.addLine(to: at(turn, b)) }, with: .color(color), style: StrokeStyle(lineWidth: w, lineCap: .round))
            }
            for i in 0..<60 { draw(Double(i) / 60, i % 5 == 0 ? 0.86 : 0.93, 0.97, l.stroke * (i % 5 == 0 ? 0.7 : 0.35), l.color.opacity(i % 5 == 0 ? 0.9 : 0.4)) }
            draw((Double(h % 12) + Double(m) / 60) / 12, 0, 0.5, l.stroke * 1.7, l.color)
            draw(Double(m) / 60, 0, 0.78, l.stroke * 1.1, l.accent)
            g.fill(Path(ellipseIn: CGRect(x: c.x - l.stroke * 1.4, y: c.y - l.stroke * 1.4, width: l.stroke * 2.8, height: l.stroke * 2.8)), with: .color(l.accent))
        }
        .frame(width: 160 * l.k, height: 160 * l.k)
    }
}

struct DeskDate: View {
    let l: DeskLook, design: String
    var body: some View {
        TimelineView(.everyMinute) { c in
            let day = c.date.formatted(.dateTime.weekday(.wide)), month = c.date.formatted(.dateTime.month(.wide))
            let n = Calendar.current.component(.day, from: c.date)
            switch design {
            case "dia":
                HStack(alignment: .center, spacing: 14 * l.k) {
                    Text("\(n)").font(l.big(104)).monospacedDigit().padding(.vertical, -14 * l.k)
                    VStack(alignment: .leading, spacing: 3 * l.k) {
                        Text(cap(day)).font(l.strong(21))
                        Text(cap(month)).font(l.body(21)).opacity(0.75)
                    }
                    .multilineTextAlignment(.leading)
                }
            case "semana":
                VStack(alignment: l.h, spacing: 0) {
                    Text(cap(day)).font(l.big(72)).padding(.vertical, -6 * l.k)
                    Text("\(n) de \(month)").font(l.body(21)).foregroundStyle(l.accent).opacity(0.85)
                }
            default: Text("\(cap(day)), \(n) de \(month)").font(l.body(22))
            }
        }
    }
}

struct DeskCalendar: View {
    let l: DeskLook, design: String
    @State private var offset = 0
    private let cal = Calendar.current

    var body: some View {
        TimelineView(.everyMinute) { c in if design == "semana" { week(c.date) } else { month(c.date) } }
    }
    private var names: [String] {
        let s = cal.veryShortStandaloneWeekdaySymbols, i = cal.firstWeekday - 1
        return Array(s[i...] + s[..<i])
    }

    private func week(_ now: Date) -> some View {
        let start = cal.dateInterval(of: .weekOfYear, for: now)!.start
        return HStack(spacing: 6 * l.k) {
            ForEach(0..<7, id: \.self) { i in
                let d = cal.date(byAdding: .day, value: i, to: start)!, today = cal.isDate(d, inSameDayAs: now)
                VStack(spacing: 8 * l.k) {
                    Text(names[i]).font(l.body(12)).opacity(today ? 1 : 0.65)
                    Text("\(cal.component(.day, from: d))").font(l.big(20)).monospacedDigit().opacity(today || d > now ? 1 : 0.5)
                    Capsule().fill(l.accent).frame(width: 16 * l.k, height: l.stroke).opacity(today ? 1 : 0)
                }
                .frame(width: 36 * l.k)
            }
        }
    }

    private func month(_ now: Date) -> some View {
        let start = cal.dateInterval(of: .month, for: now)!.start
        let month = cal.date(byAdding: .month, value: offset, to: start)!
        let lead = (cal.component(.weekday, from: month) - cal.firstWeekday + 7) % 7
        let count = cal.range(of: .day, in: .month, for: month)!.count
        let today = offset == 0 ? cal.component(.day, from: now) : -1
        let cell = 28 * l.t
        return VStack(alignment: .leading, spacing: 4 * l.k) {
            HStack(spacing: 0) {
                Button { offset = 0 } label: {
                    Text(cap(month.formatted(.dateTime.month(.wide)))).font(l.big(22))
                }
                Spacer(minLength: 0)
                arrow("chevron.left") { offset -= 1 }
                arrow("chevron.right") { offset += 1 }
            }
            .buttonStyle(PressStyle())
            .padding(.leading, cell * 0.25).padding(.bottom, 4 * l.k)
            HStack(spacing: 0) { ForEach(0..<7, id: \.self) { Text(names[$0]).font(l.body(11)).opacity(0.65).frame(width: cell) } }
            ForEach(0..<((lead + count + 6) / 7), id: \.self) { w in
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { n in
                        let d = w * 7 + n - lead + 1
                        Text(d >= 1 && d <= count ? "\(d)" : " ").font(d == today ? l.strong(13) : l.body(13)).monospacedDigit()
                            .foregroundStyle(d == today ? l.accent : l.color)
                            .frame(width: cell, height: cell * 0.86)
                            .overlay { if d == today { Circle().stroke(l.accent, lineWidth: max(1, l.stroke * 0.5)).frame(width: cell * 0.9, height: cell * 0.9) } }
                    }
                }
            }
        }
        .frame(width: cell * 7)
    }
    private func arrow(_ s: String, _ f: @escaping () -> Void) -> some View {
        Button(action: f) { Image(systemName: s).font(l.icon(12)).frame(width: 24 * l.t, height: 22 * l.t) }
    }
}

// MARK: - Texto

struct DeskGreeting: View {
    let l: DeskLook, design: String, name: String
    var body: some View {
        TimelineView(.everyMinute) { c in
            let h = Calendar.current.component(.hour, from: c.date)
            let t = h >= 5 && h < 12 ? ("Buenos", "días") : h >= 12 && h < 19 ? ("Buenas", "tardes") : ("Buenas", "noches")
            if design == "linea" {
                Text("\(t.0) \(t.1)\(name.isEmpty ? "" : ", \(name)")").font(l.big(30))
            } else {
                VStack(alignment: l.h, spacing: -6 * l.k) {
                    if name.isEmpty {
                        Text(t.0).font(l.big(58)).opacity(0.62); Text(t.1).font(l.big(58)).foregroundStyle(l.accent)
                    } else {
                        Text("\(t.0) \(t.1),").font(l.body(26)).opacity(0.8).padding(.bottom, 4 * l.k); Text(name).font(l.big(58)).foregroundStyle(l.accent)
                    }
                }
            }
        }
    }
}

struct DeskText: View {
    let l: DeskLook, design: String, text: String
    var body: some View {
        Text(text.isEmpty ? "Escribe algo" : text).font(l.big(design == "titular" ? 64 : 26))
            .lineSpacing((design == "titular" ? -4 : 5) * l.k)
            .frame(maxWidth: 520 * l.k, alignment: l.frame)
    }
}

struct DeskNote: View {
    let l: DeskLook
    var sample = false
    @AppStorage("quickNote") private var note = ""
    var body: some View {
        let text = sample ? "Recoger la ropa\nLlamar a mamá\nComprar café" : note
        VStack(alignment: l.h, spacing: 8 * l.k) {
            Text("Nota").font(l.big(20))
            Text(text.isEmpty ? "Toca para escribir" : text).font(l.body(14)).opacity(text.isEmpty ? 0.6 : 0.85).lineSpacing(4 * l.t).lineLimit(12)
                .frame(width: 210 * l.w, alignment: l.frame)
        }
        .contentShape(Rectangle())
        .onTapGesture { NSApp.delegate?.application?(NSApp, open: [URL(string: "notchwidgets://nota")!]) }
    }
}

// MARK: - Clima

struct DeskWeatherView: View {
    @ObservedObject var weather: DeskWeather
    let l: DeskLook, design: String
    private func deg(_ v: Double) -> String { "\(Int(v.rounded()))°" }
    var body: some View {
        if let now = weather.now {
            switch design {
            case "semana":
                HStack(spacing: 4 * l.k) {
                    ForEach(Array(weather.days.prefix(7).enumerated()), id: \.offset) { i, d in
                        VStack(spacing: 9 * l.k) {
                            Text(i == 0 ? "hoy" : d.date.formatted(.dateTime.weekday(.abbreviated)).replacingOccurrences(of: ".", with: "").lowercased()).font(l.body(13)).opacity(i == 0 ? 1 : 0.7)
                            Image(systemName: DeskWeather.symbol(d.code)).font(l.icon(19)).foregroundStyle(l.accent).frame(height: 24 * l.t)
                            Text(deg(d.max)).font(l.big(17)).monospacedDigit()
                            Text(deg(d.min)).font(l.body(13)).monospacedDigit().opacity(0.6)
                        }
                        .frame(width: 46 * max(l.k, l.t))
                    }
                }
            case "linea":
                HStack(spacing: 9 * l.k) {
                    Image(systemName: DeskWeather.symbol(weather.code)).font(l.icon(19)).foregroundStyle(l.accent)
                    Text(deg(now)).font(l.strong(19)).monospacedDigit()
                    Text(weather.place).font(l.body(19)).opacity(0.75)
                }
            default:
                VStack(alignment: l.h, spacing: 2 * l.k) {
                    HStack(alignment: .center, spacing: 14 * l.k) {
                        Text(deg(now)).font(l.big(88)).monospacedDigit().padding(.vertical, -10 * l.k)
                        Image(systemName: DeskWeather.symbol(weather.code)).font(l.icon(38)).foregroundStyle(l.accent)
                    }
                    Text(DeskWeather.words(weather.code)).font(l.strong(18))
                    HStack(spacing: 8 * l.k) {
                        Text(weather.place)
                        if let d = weather.days.first { Text("\(deg(d.min)) – \(deg(d.max))").monospacedDigit() }
                    }
                    .font(l.body(15)).opacity(0.75)
                }
            }
        } else {
            Text("Buscando el clima…").font(l.body(15)).opacity(0.7)
        }
    }
}

// MARK: - Música

struct DeskMusic: View {
    @ObservedObject var music: MusicModel
    @ObservedObject var state: DeskState
    let l: DeskLook, design: String

    var body: some View {
        let title = music.hasTrack ? music.title : "Nada sonando"
        switch design {
        case "linea":
            HStack(spacing: 10 * l.k) {
                Button { music.playPause() } label: { Image(systemName: music.isPlaying ? "pause.fill" : "play.fill").font(l.icon(16)).foregroundStyle(l.accent).frame(width: 22 * l.t, height: 24 * l.t) }
                    .buttonStyle(PressStyle())
                HStack(spacing: 8 * l.k) {
                    Text(title).font(l.strong(18))
                    if music.hasTrack { Text(music.artist).font(l.body(18)).opacity(0.7) }
                }
                .lineLimit(1).frame(maxWidth: 420 * l.w, alignment: .leading)
                .contentShape(Rectangle()).onTapGesture(perform: open)
            }
        case "portada":
            HStack(spacing: 18 * l.k) {
                if music.hasTrack {
                    ArtworkView(music: music, cornerRadius: 10 * l.k).frame(width: 128 * l.k, height: 128 * l.k)
                        .contentShape(Rectangle()).onTapGesture(perform: open)
                }
                VStack(alignment: .leading, spacing: 0) {
                    names(title, 24, 220, .leading)
                    Spacer(minLength: 8 * l.k)
                    progress(220)
                    buttons.padding(.top, 10 * l.k)
                }
                .multilineTextAlignment(.leading)
                .frame(minHeight: 128 * l.k)
            }
        default:
            VStack(alignment: l.h, spacing: 14 * l.k) {
                names(title, 38, 420, l.frame)
                progress(260)
                buttons
            }
        }
    }

    private func open() { music.hasTrack ? music.openInMusic() : music.openMusic() }
    private func names(_ title: String, _ size: CGFloat, _ width: CGFloat, _ a: Alignment) -> some View {
        VStack(alignment: a.horizontal, spacing: 3 * l.k) {
            Text(title).font(l.big(size)).lineLimit(1).minimumScaleFactor(0.6)
            if music.hasTrack { Text(music.artist).font(l.body(17)).opacity(0.75).lineLimit(1) }
        }
        .frame(maxWidth: width * l.w, alignment: a)
        .contentShape(Rectangle()).onTapGesture(perform: open)
    }
    private var buttons: some View {
        HStack(spacing: 24 * l.k) {
            Button { music.previous() } label: { Image(systemName: "backward.fill").font(l.icon(16)) }
            Button { music.playPause() } label: { Image(systemName: music.isPlaying ? "pause.fill" : "play.fill").font(l.icon(23)).frame(width: 26 * l.t, height: 26 * l.t) }
            Button { music.next() } label: { Image(systemName: "forward.fill").font(l.icon(16)) }
        }
        .buttonStyle(PressStyle())
    }
    @ViewBuilder private func progress(_ width: CGFloat) -> some View {
        if music.hasTrack, music.duration > 0 {
            TimelineView(.periodic(from: .now, by: music.isPlaying && state.isVisible ? 1 : 3600)) { c in
                let p = music.position(at: c.date)
                HStack(spacing: 9 * l.k) {
                    Text(SeekBar.time(p))
                    Line(p / music.duration, l, width - 80 * l.s.small)
                        .padding(.vertical, 7).contentShape(Rectangle())
                        .gesture(SpatialTapGesture().onEnded { music.seek(to: min(max($0.location.x / ((width - 80 * l.s.small) * l.w), 0), 1) * music.duration) })
                    Text("-" + SeekBar.time(max(0, music.duration - p)))
                }
                .font(l.body(12)).monospacedDigit()
            }
        }
    }
}

// MARK: - Tu día

struct DeskAgendaView: View {
    @ObservedObject var agenda: DeskAgenda
    let l: DeskLook, design: String
    var body: some View {
        if !agenda.allowed {
            VStack(alignment: l.h, spacing: 10 * l.k) {
                Text("Agenda").font(l.big(20))
                Text("Muestra aquí tus eventos\ny recordatorios.").font(l.body(14)).opacity(0.85)
                Button { agenda.requestAccess() } label: {
                    Text("Permitir acceso").font(l.strong(13)).padding(.horizontal, 13 * l.t).padding(.vertical, 7 * l.t)
                        .overlay(Capsule().stroke(l.accent, lineWidth: 1.2)).contentShape(Capsule())
                }
                .buttonStyle(PressStyle(scale: 0.95))
            }
        } else if design == "proximo" {
            VStack(alignment: l.h, spacing: 3 * l.k) {
                Text(agenda.items.isEmpty ? "Hoy" : agenda.title).font(l.body(15)).opacity(0.7)
                Text(agenda.items.first?.title ?? "Nada pendiente").font(l.big(32)).lineLimit(2).frame(maxWidth: 380 * l.w, alignment: l.frame)
                if let i = agenda.items.first { Text(i.detail).font(l.body(17)).foregroundStyle(l.accent).opacity(0.85) }
            }
        } else {
            VStack(alignment: l.h, spacing: 12 * l.k) {
                Text(agenda.title).font(l.big(24))
                if agenda.items.isEmpty { Text("Nada pendiente").font(l.body(14)).opacity(0.75) }
                ForEach(agenda.items) { i in
                    VStack(alignment: l.h, spacing: 2 * l.k) {
                        Text(i.title).font(l.strong(15)).lineLimit(1)
                        Text(i.detail).font(l.body(13)).opacity(0.7).lineLimit(1)
                    }
                    .frame(maxWidth: 260 * l.w, alignment: l.frame)
                }
            }
        }
    }
}

struct DeskProgress: View {
    let l: DeskLook, design: String
    private let cal = Calendar.current
    private func part(_ u: Calendar.Component, _ d: Date) -> Double { cal.dateInterval(of: u, for: d).map { d.timeIntervalSince($0.start) / $0.duration } ?? 0 }

    var body: some View {
        TimelineView(.everyMinute) { c in
            let year = cal.component(.year, from: c.date), v = part(.year, c.date)
            switch design {
            case "lineas":
                VStack(spacing: 14 * l.k) {
                    ForEach([("Día", part(.day, c.date)), ("Semana", part(.weekOfYear, c.date)), ("Mes", part(.month, c.date)), ("Año", v)], id: \.0) { n, v in
                        VStack(spacing: 6 * l.k) {
                            HStack { Text(n).font(l.strong(14)); Spacer(); Text("\(Int(v * 100)) %").font(l.body(14)).monospacedDigit().opacity(0.8) }.frame(width: 220 * l.w)
                            Line(v, l, 220)
                        }
                    }
                }
            case "numero":
                VStack(alignment: l.h, spacing: 6 * l.k) {
                    Text("\(Int(v * 100)) %").font(l.big(76)).monospacedDigit().padding(.vertical, -8 * l.k)
                    Text("de \(String(year))").font(l.body(18)).opacity(0.75)
                    Line(v, l, 200).padding(.top, 4 * l.k)
                }
            default:
                let days = cal.range(of: .day, in: .year, for: c.date)!.count, today = cal.ordinality(of: .day, in: .year, for: c.date)!
                VStack(alignment: l.h, spacing: 12 * l.k) {
                    dots(days, today)
                    HStack(spacing: 8 * l.k) {
                        Text(String(year)).font(l.strong(15))
                        Text(days == today ? "último día" : days - today == 1 ? "queda 1 día" : "quedan \(days - today) días").font(l.body(15)).opacity(0.75)
                    }
                    .monospacedDigit()
                }
            }
        }
    }

    /// Un punto por día: llenos los que pasaron, el de hoy más grande.
    private func dots(_ days: Int, _ today: Int) -> some View {
        let cols = 27, step = 10.5 * l.k, r = 2.1 * l.k * (0.7 + 0.3 * l.s.line)
        return Canvas { g, _ in
            for i in 0..<days {
                let c = CGPoint(x: step * (CGFloat(i % cols) + 0.5), y: step * (CGFloat(i / cols) + 0.5))
                let q = i + 1 == today ? r * 1.9 : r
                g.fill(Path(ellipseIn: CGRect(x: c.x - q, y: c.y - q, width: q * 2, height: q * 2)),
                       with: .color(i + 1 == today ? l.accent : l.color.opacity(i + 1 < today ? 0.9 : 0.28)))
            }
        }
        .frame(width: step * CGFloat(cols), height: step * CGFloat((days + cols - 1) / cols))
    }
}

struct DeskCountdown: View {
    let l: DeskLook, design: String, title: String, date: Date
    var body: some View {
        TimelineView(.everyMinute) { c in
            let cal = Calendar.current
            let n = cal.dateComponents([.day], from: cal.startOfDay(for: c.date), to: cal.startOfDay(for: date)).day ?? 0
            let left = n == 0 ? "es hoy" : abs(n) == 1 ? (n > 0 ? "falta 1 día" : "pasó hace 1 día") : n > 0 ? "faltan \(n) días" : "pasó hace \(-n) días"
            if design == "linea" {
                HStack(spacing: 8 * l.k) { Text(title).font(l.strong(20)); Text(left).font(l.body(20)).opacity(0.75) }
            } else {
                VStack(alignment: l.h, spacing: 0) {
                    Text(n == 0 ? "Hoy" : "\(abs(n))").font(l.big(104)).monospacedDigit().foregroundStyle(l.accent).padding(.vertical, -12 * l.k)
                    Text(n == 0 ? title : "\(abs(n) == 1 ? "día" : "días") \(n > 0 ? "para" : "desde") \(title)").font(l.body(18)).opacity(0.85)
                }
            }
        }
    }
}

struct DeskStockView: View {
    @ObservedObject var stock: DeskStock
    let l: DeskLook, design: String
    var body: some View {
        let change = stock.price.flatMap { p in stock.previous.map { (p / $0 - 1) * 100 } } ?? 0
        let pct = Text((change >= 0 ? "+" : "") + String(format: "%.2f %%", locale: .current, change)).foregroundStyle(change >= 0 ? Color(hex: "6EE7A0") : Color(hex: "FF8A80"))
        let price = stock.price?.formatted(.number.precision(.fractionLength(2)))
        if design == "linea" {
            HStack(spacing: 9 * l.k) {
                Text(stock.chosen).font(l.strong(19))
                if let price { Text(price).font(l.body(19)); pct.font(l.body(19)) } else { Text(stock.name.isEmpty ? "Buscando…" : stock.name).font(l.body(19)).opacity(0.7) }
            }
            .monospacedDigit()
        } else {
            VStack(alignment: l.h, spacing: 4 * l.k) {
                Text(stock.name.isEmpty ? stock.chosen : stock.name).font(l.body(15)).opacity(0.75).lineLimit(1)
                if let price { Text(price).font(l.big(42)).monospacedDigit(); pct.font(l.strong(15)).monospacedDigit() }
                if stock.points.count > 1 { chart.frame(width: 220 * l.k, height: 54 * l.k).padding(.top, 8 * l.k) }
            }
        }
    }
    private var chart: some View {
        Canvas { g, size in
            guard let lo = stock.points.min(), let hi = stock.points.max(), hi > lo else { return }
            let w = l.stroke * 0.6
            let line = Path { p in
                for (i, v) in stock.points.enumerated() {
                    let q = CGPoint(x: w + (size.width - 2 * w) * CGFloat(i) / CGFloat(stock.points.count - 1), y: w + (size.height - 2 * w) * (1 - (v - lo) / (hi - lo)))
                    i == 0 ? p.move(to: q) : p.addLine(to: q)
                }
            }
            g.stroke(line, with: .color(l.accent), style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round))
        }
    }
}

// MARK: - Tu Mac

struct DeskBattery: View {
    @ObservedObject var power: DeskPower
    let l: DeskLook, design: String
    var body: some View {
        if let b = power.battery {
            let low = b.percent <= 20 && !b.onAC
            let state = b.isCharging ? "Cargando" : b.onAC ? "Con cargador" : power.minutesLeft.map { "Quedan \($0 / 60) h \($0 % 60) min" } ?? "Con batería"
            switch design {
            case "anillo": Ring(value: Double(b.percent) / 100, l: l, side: 104, text: "\(b.percent)", label: "Batería")
            case "linea":
                HStack(spacing: 9 * l.k) {
                    Image(systemName: b.symbol).font(l.icon(19)).foregroundStyle(low ? Color(hex: "FF8A80") : l.accent)
                    Text("\(b.percent) %").font(l.strong(18)).monospacedDigit(); Text(state).font(l.body(18)).opacity(0.7)
                }
            default:
                VStack(alignment: l.h, spacing: 6 * l.k) {
                    Text("\(b.percent) %").font(l.big(64)).monospacedDigit().padding(.vertical, -6 * l.k)
                    Line(Double(b.percent) / 100, l, 180, color: low ? Color(hex: "FF8A80") : nil)
                    Text(state).font(l.body(15)).opacity(0.75)
                }
            }
        } else { Text("Este Mac no tiene batería").font(l.body(15)) }
    }
}

struct DeskSystem: View {
    @ObservedObject var stats: DeskStats
    let l: DeskLook, design: String
    var body: some View {
        let ram = stats.usedMemory / stats.totalMemory
        if design == "anillos" {
            HStack(spacing: 22 * l.k) {
                Ring(value: ram, l: l, side: 84, text: "\(Int((ram * 100).rounded()))", label: "RAM")
                Ring(value: stats.cpu, l: l, side: 84, text: "\(Int((stats.cpu * 100).rounded()))", label: "CPU")
            }
        } else {
            VStack(alignment: .leading, spacing: 13 * l.k) {
                row("RAM", String(format: "%.1f de %.0f GB", locale: .current, stats.usedMemory / 1_073_741_824, stats.totalMemory / 1_073_741_824), ram)
                row("CPU", "\(Int((stats.cpu * 100).rounded())) %", stats.cpu)
                HStack {
                    Text("Temperatura").font(l.strong(14)); Spacer()
                    Text(["Normal", "Tibia", "Alta", "Crítica"][min(max(stats.thermal.rawValue, 0), 3)]).font(l.body(14)).opacity(0.8)
                }
                .frame(width: 230 * l.w)
            }
        }
    }
    private func row(_ a: String, _ b: String, _ v: Double) -> some View {
        VStack(alignment: .leading, spacing: 6 * l.k) {
            HStack { Text(a).font(l.strong(14)); Spacer(); Text(b).font(l.body(14)).monospacedDigit().opacity(0.8) }.frame(width: 230 * l.w)
            Line(v, l, 230)
        }
    }
}

struct DeskAppsView: View {
    @ObservedObject var apps: DeskApps
    let l: DeskLook
    var body: some View {
        VStack(alignment: .leading, spacing: 9 * l.k) {
            ForEach(apps.items) { a in
                HStack {
                    Text(a.name).font(l.strong(14)).lineLimit(1); Spacer(minLength: 8)
                    Text("\(Int((a.memory * 100).rounded())) %").font(l.body(14)).monospacedDigit().opacity(0.8)
                }
                .frame(width: 230 * l.w)
            }
            Text("Memoria que usa cada app").font(l.body(12)).opacity(0.6)
        }
    }
}

struct DeskDisks: View {
    @ObservedObject var power: DeskPower
    let l: DeskLook
    var body: some View {
        VStack(alignment: .leading, spacing: 14 * l.k) {
            ForEach(power.disks.prefix(3)) { d in
                VStack(alignment: .leading, spacing: 6 * l.k) {
                    HStack {
                        Text(d.name).font(l.strong(14)).lineLimit(1); Spacer(minLength: 8)
                        Text("\(ByteCountFormatter.string(fromByteCount: d.free / 1_000_000_000 * 1_000_000_000, countStyle: .file)) libres").font(l.body(14)).opacity(0.8).lineLimit(1)
                    }
                    .frame(width: 240 * l.w)
                    Line(1 - Double(d.free) / Double(d.total), l, 240)
                }
            }
        }
    }
}

struct DeskNetwork: View {
    @ObservedObject var stats: DeskStats
    let l: DeskLook
    private func speed(_ v: Double) -> String { v >= 1_000_000 ? String(format: "%.1f MB/s", locale: .current, v / 1_000_000) : String(format: "%.0f KB/s", v / 1000) }
    var body: some View {
        HStack(spacing: 18 * l.k) {
            HStack(spacing: 6 * l.k) { Image(systemName: "arrow.down").font(l.icon(14)).foregroundStyle(l.accent); Text(speed(stats.down)).font(l.strong(17)) }
            HStack(spacing: 6 * l.k) { Image(systemName: "arrow.up").font(l.icon(14)).foregroundStyle(l.accent); Text(speed(stats.up)).font(l.body(17)).opacity(0.75) }
        }
        .monospacedDigit()
    }
}
