import AppKit
import SwiftUI

/// La tienda de widgets transparentes: catálogo con diseños y estilos, escritorios completos y
/// editor. Todo lo que se cambia en el editor se ve al momento en el escritorio.
struct DeskStoreView: View {
    @ObservedObject var store: DeskStore
    let live: DeskSources
    let sample: DeskSources
    @State private var category = DeskCategory(rawValue: ProcessInfo.processInfo.environment["NOTCH_CAT"] ?? "") ?? .todos
    @State private var theme = ProcessInfo.processInfo.environment["NOTCH_THEME"] ?? DeskTheme.all[0].id
    @State private var added: String?
    @State private var wallpaper = Wall.image

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 216)
            Rectangle().fill(.white.opacity(0.07)).frame(width: 1)
            Group {
                if let id = store.selected, let item = store.item(id) {
                    DeskEditor(store: store, item: item, live: live, wallpaper: wallpaper)
                } else {
                    gallery
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(white: 0.09))
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .ignoresSafeArea()
    }

    // MARK: Lado izquierdo

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Tienda").font(.system(size: 22, weight: .bold)).padding(.horizontal, 10).padding(.top, 46).padding(.bottom, 8)
            ForEach(DeskCategory.allCases) { c in
                SideRow(text: c.rawValue, symbol: c.symbol, on: store.selected == nil && category == c) { store.selected = nil; category = c }
            }
            Text("En tu escritorio").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.5))
                .padding(.horizontal, 10).padding(.top, 18).padding(.bottom, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(store.items) { i in
                        SideRow(text: i.label, symbol: i.kind.category.symbol, on: store.selected == i.id) { store.selected = i.id }
                    }
                    if store.items.isEmpty {
                        Text("Todavía no hay ninguno. Agrega uno del catálogo.").font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)).padding(.horizontal, 10)
                    }
                }
            }
            .scrollIndicators(.never)
            Toggle("Mostrar en el escritorio", isOn: $store.enabled).toggleStyle(.switch).controlSize(.mini)
                .font(.system(size: 12)).padding(.horizontal, 10).padding(.vertical, 14)
        }
        .padding(.horizontal, 10)
        .background(Color(white: 0.12))
    }

    // MARK: Catálogo

    private func catalog(_ style: DeskStyle) -> [DeskItem] {
        DeskKind.allCases.filter { category == .todos || $0.category == category }.flatMap { k in
            k.designs.map { DeskItem(id: "\(k.rawValue).\($0.id)", kind: k, design: $0.id, style: style) }
        }
    }

    private var gallery: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                Text(category == .todos ? "Todos los widgets" : category.rawValue).font(.system(size: 22, weight: .bold))
                if category == .conjuntos {
                    Text("Escritorios completos ya armados. Después puedes mover y editar cada pieza.").font(.system(size: 13)).foregroundStyle(.white.opacity(0.65))
                } else {
                    ThemeRow(current: theme) { theme = $0.id }
                }
            }
            .padding(.horizontal, 26).padding(.top, 46).padding(.bottom, 16)
            ScrollView {
                if category == .conjuntos {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 18)], spacing: 22) {
                        ForEach(DeskSet.all) { SetCard(set: $0, store: store, src: sample, wallpaper: wallpaper) }
                    }
                    .padding(.horizontal, 26).padding(.bottom, 26)
                } else {
                    let style = DeskTheme.all.first { $0.id == theme }?.style ?? DeskStyle()
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 232), spacing: 18)], spacing: 20) {
                        ForEach(catalog(style)) { item in
                            DeskCard(item: item, src: sample, wallpaper: wallpaper) {
                                var x = item; x.id = UUID().uuidString
                                added = store.add(x)
                            }
                        }
                    }
                    .padding(.horizontal, 26).padding(.bottom, 70)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let id = added, let i = store.item(id) {
                HStack(spacing: 14) {
                    Label("\(i.label) ya está en tu escritorio", systemImage: "checkmark")
                    Button("Editar") { store.selected = id; added = nil }.buttonStyle(Pill(strong: true))
                }
                .font(.system(size: 13, weight: .medium))
                .padding(.leading, 18).padding(.trailing, 8).padding(.vertical, 8)
                .liquidGlass(in: Capsule(), clear: false, dim: 0.35)
                .padding(.bottom, 18)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: id) { try? await Task.sleep(for: .seconds(5)); if added == id { added = nil } }
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: added)
    }
}

// MARK: - Piezas

/// El fondo de pantalla del usuario (reducido), para ver los widgets sobre él.
@MainActor
enum Wall {
    static var image: NSImage? {
        let test = ProcessInfo.processInfo.environment["NOTCH_BG"].map { URL(fileURLWithPath: $0) }
        guard let url = test ?? NSWorkspace.shared.desktopImageURL(for: .widgetScreen) else { return nil }
        // Fuera de estas carpetas macOS no pregunta nada; por un fondo no vale la pena molestar.
        let home = NSHomeDirectory()
        if test == nil, ["Desktop", "Documents", "Downloads"].contains(where: { url.path.hasPrefix("\(home)/\($0)/") }) { return nil }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1400,
                                                                     kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return nil }
        return NSImage(cgImage: img, size: .zero)
    }
}

private struct WallView: View {
    let image: NSImage?
    var body: some View {
        // Un color de base que no crece con la imagen: así el recorte es el de la tarjeta.
        LinearGradient(colors: [Color(hex: "2B3A4F"), Color(hex: "11161F")], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay { if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fill) } }
            .clipped()
    }
}

/// Encoge el widget lo necesario para que quepa.
private struct Fit: View {
    let item: DeskItem, src: DeskSources
    var most: CGFloat = 1
    @State private var size = CGSize.zero
    var body: some View {
        GeometryReader { g in
            let s = size == .zero ? 1 : min(g.size.width / size.width, g.size.height / size.height, most)
            DeskWidget(item: item, src: src)
                .shadow(color: .black.opacity(item.style.shadow == .none ? 0 : item.style.shadow == .soft ? 0.5 : 0.95), radius: item.style.shadow == .soft ? 5 : 3, y: 1)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
                .scaleEffect(s)
                .position(x: g.size.width / 2, y: g.size.height / 2)
                .opacity(size == .zero ? 0 : 1)
        }
    }
}

private struct SideRow: View {
    let text: String, symbol: String, on: Bool, action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(width: 18)
                Text(text).font(.system(size: 13, weight: on ? .semibold : .regular)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).frame(height: 29)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(on ? 0.16 : hover ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }
    }
}

private struct Pill: ButtonStyle {
    var strong = false
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 12, weight: .semibold)).padding(.horizontal, 13).frame(height: 27)
            .foregroundStyle(strong ? .black : .white)
            .background(Capsule().fill(.white.opacity(strong ? 0.95 : 0.13)))
            .contentShape(Capsule()).opacity(c.isPressed ? 0.7 : 1)
    }
}

private struct ThemeRow: View {
    var current: String?
    let pick: (DeskTheme) -> Void
    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(DeskTheme.all) { t in
                    Button { pick(t) } label: {
                        Text(t.id).font(DeskLook.font(t.style.font, 14, t.style.weight)).textCase(t.style.upper ? .uppercase : nil)
                            .foregroundStyle(current == t.id ? .black : .white)
                            .padding(.horizontal, 14).frame(height: 31)
                            .background(Capsule().fill(.white.opacity(current == t.id ? 0.95 : 0.1)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .scrollIndicators(.never)
    }
}

private struct DeskCard: View {
    let item: DeskItem, src: DeskSources, wallpaper: NSImage?
    let add: () -> Void
    @State private var hover = false
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Fit(item: item, src: src).padding(18).allowsHitTesting(false)
                .frame(height: 158).frame(maxWidth: .infinity)
                .background { WallView(image: wallpaper).overlay(.black.opacity(0.28)) }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(hover ? 0.35 : 0.08)))
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.kind.title).font(.system(size: 13, weight: .semibold))
                    Text(item.kind.designs.first { $0.id == item.design }?.name ?? "").font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                }
                Spacer()
                Button("Agregar", action: add).buttonStyle(Pill())
            }
            .padding(.horizontal, 4)
        }
        .onHover { hover = $0 }
    }
}

private struct SetCard: View {
    let set: DeskSet
    @ObservedObject var store: DeskStore
    let src: DeskSources, wallpaper: NSImage?
    @State private var asking = false
    @State private var items: [DeskItem] = []
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            GeometryReader { g in
                let k = g.size.width / 1408
                ZStack {
                    ForEach(items) { i in
                        // El punto guardado es el lado de la alineación y el borde de arriba.
                        Color.clear.overlay(alignment: .topLeading) {
                            DeskWidget(item: i, src: src).shadow(color: .black.opacity(0.5), radius: 5)
                                .alignmentGuide(.leading) { d in -(i.place!.l * 1408) + (i.style.align == .left ? 0 : i.style.align == .right ? d.width : d.width / 2) }
                                .alignmentGuide(.top) { _ in -(i.place!.top * 819) }
                        }
                    }
                }
                .frame(width: 1408, height: 819)
                .scaleEffect(k, anchor: .topLeading)
            }
            .aspectRatio(1408 / 819, contentMode: .fit)
            .allowsHitTesting(false)
            .background { WallView(image: wallpaper).overlay(.black.opacity(0.2)) }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(set.id).font(.system(size: 14, weight: .semibold))
                    Text(set.note).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                }
                Spacer()
                Button("Usar") { if store.items.isEmpty { store.apply(set) } else { asking = true } }.buttonStyle(Pill())
            }
            .padding(.horizontal, 4)
        }
        .onAppear { if items.isEmpty { items = set.items } }
        .confirmationDialog("¿Cambiar tu escritorio por «\(set.id)»?", isPresented: $asking) {
            Button("Cambiar") { store.apply(set) }
            Button("Cancelar", role: .cancel) {}
        } message: { Text("Se quitan los \(store.items.count) widgets que tienes ahora y se pierden sus ajustes.") }
    }
}

// MARK: - Editor

private struct DeskEditor: View {
    @ObservedObject var store: DeskStore
    let item: DeskItem
    let live: DeskSources, wallpaper: NSImage?
    @State private var everyone = false

    private func bind<T>(_ path: WritableKeyPath<DeskItem, T>) -> Binding<T> {
        let id = item.id, now = item[keyPath: path]
        return Binding(get: { store.item(id)?[keyPath: path] ?? now }, set: { v in store.update(id) { $0[keyPath: path] = v } })
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text(item.kind.title).font(.system(size: 22, weight: .bold))
                    Spacer()
                    Button("Duplicar") { store.duplicate(item.id) }.buttonStyle(Pill())
                    Button("Quitar") { store.remove(item.id) }.buttonStyle(Pill())
                }
                .padding(.top, 42).padding(.bottom, 14)
                Fit(item: item, src: live, most: 1.6).padding(34).allowsHitTesting(false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background { WallView(image: wallpaper) }
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                if item.kind.designs.count > 1 {
                    HStack(spacing: 12) {
                        ForEach(item.kind.designs) { d in
                            let on = d.id == item.design
                            Button { store.update(item.id) { $0.design = d.id } } label: {
                                VStack(spacing: 6) {
                                    Fit(item: with(d.id), src: live).padding(10).frame(height: 84).frame(maxWidth: .infinity)
                                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.07)))
                                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(on ? 0.9 : 0), lineWidth: 1.5))
                                        .allowsHitTesting(false)
                                    Text(d.name).font(.system(size: 12, weight: on ? .semibold : .regular)).opacity(on ? 1 : 0.7)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 16)
                }
            }
            .padding(.horizontal, 24).padding(.bottom, 20)
            Rectangle().fill(.white.opacity(0.07)).frame(width: 1)
            ScrollView { controls.padding(18).padding(.top, 26) }.frame(width: 296).scrollIndicators(.never)
        }
        .id(item.id)
    }
    private func with(_ design: String) -> DeskItem { var x = item; x.design = design; return x }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 20) {
            if !item.kind.options.isEmpty { group("Contenido") { ForEach(item.kind.options, id: \.self) { option($0) } } }
            group("Estilo rápido") {
                ThemeRow(current: nil) { t in store.update(item.id) { let (s, a) = ($0.style.size, $0.style.align); $0.style = t.style; $0.style.size = s; $0.style.align = a } }
            }
            group("Letra") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(DeskStyle.systemFonts, id: \.id) { f in
                        let on = item.style.font == f.id
                        Button { store.update(item.id) { $0.style.font = f.id } } label: {
                            VStack(spacing: 2) {
                                Text("Aa").font(DeskLook.font(f.id, 20, item.style.weight))
                                Text(f.name).font(.system(size: 10)).opacity(0.7)
                            }
                            .frame(maxWidth: .infinity).frame(height: 52)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(on ? 0.2 : 0.07)))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(on ? 0.8 : 0)))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                Picker("Más letras", selection: bind(\.style.font)) {
                    let own = DeskStyle.systemFonts.contains { $0.id == item.style.font }
                    if own { Text("Elegir…").tag(item.style.font) } else if families.isEmpty { Text(item.style.font).tag(item.style.font) }
                    ForEach(families, id: \.self) { Text($0).tag($0) }
                }
                .fullWidth()
                slider("Grosor", \.style.weight, 100...900, step: 100) { ["Ultrafina", "Fina", "Ligera", "Normal", "Media", "Seminegra", "Negrita", "Gruesa", "Negra"][min(max(Int($0 / 100) - 1, 0), 8)] }
                slider("Espacio entre letras", \.style.spacing, -2...12) { String(format: "%.1f", locale: .current, $0) }
                Toggle("Todo en mayúsculas", isOn: bind(\.style.upper)).toggleStyle(.switch).controlSize(.mini)
            }
            .onHover { if $0 { loadFamilies() } }
            .onAppear { if NSApp.isFullKeyboardAccessEnabled || NSWorkspace.shared.isVoiceOverEnabled { loadFamilies() } }
            group("Tamaño") {
                slider("Todo el widget", \.style.size, 0.5...3) { "\(Int(($0 * 100).rounded())) %" }
                slider("Texto pequeño", \.style.small, 0.7...1.8) { "\(Int(($0 * 100).rounded())) %" }
                slider("Grosor de las líneas", \.style.line, 0.3...4) { "\(Int(($0 * 100).rounded())) %" }
            }
            group("Color") {
                swatches("Texto", \.style.color)
                swatches("Detalles", \.style.accent)
                slider("Opacidad", \.style.opacity, 0.2...1) { "\(Int(($0 * 100).rounded())) %" }
            }
            group("Posición y sombra") {
                Picker("Alineación", selection: bind(\.style.align)) {
                    Image(systemName: "text.alignleft").tag(DeskStyle.Align.left)
                    Image(systemName: "text.aligncenter").tag(DeskStyle.Align.center)
                    Image(systemName: "text.alignright").tag(DeskStyle.Align.right)
                }
                .pickerStyle(.segmented)
                Picker("Sombra", selection: bind(\.style.shadow)) {
                    Text("No").tag(DeskStyle.Shadow.none); Text("Suave").tag(DeskStyle.Shadow.soft); Text("Fuerte").tag(DeskStyle.Shadow.strong)
                }
                .pickerStyle(.segmented)
            }
            if store.items.count > 1 {
                Button(everyone ? "Listo: todos combinan" : "Usar este estilo en todos") {
                    let s = item.style
                    var all = store.items
                    // Cada uno conserva su tamaño y su alineación.
                    for i in all.indices { let (z, a) = (all[i].style.size, all[i].style.align); all[i].style = s; all[i].style.size = z; all[i].style.align = a }
                    store.items = all
                    everyone = true
                }
                .buttonStyle(Pill(strong: true))
                .onChange(of: item.style) { everyone = false }
            }
            Text("Arrástralo en el escritorio para moverlo.").font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
        }
        .font(.system(size: 12))
    }

    /// Las letras instaladas, al acercar el puntero: tener siempre listos cientos de nombres en el
    /// menú costaba 6 MB.
    @State private var families: [String] = []
    private func loadFamilies() {
        if families.isEmpty { families = NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") } }
    }

    private func group<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 11) { Text(title).font(.system(size: 13, weight: .bold)); c() }
    }

    private func slider(_ name: String, _ path: WritableKeyPath<DeskItem, Double>, _ range: ClosedRange<Double>, step: Double? = nil, _ show: (Double) -> String) -> some View {
        VStack(spacing: 3) {
            HStack { Text(name); Spacer(); Text(show(item[keyPath: path])).foregroundStyle(.white.opacity(0.6)).monospacedDigit() }
            // (sin marcas: los pasos se redondean aquí)
            let b = bind(path)
            Slider(value: Binding(get: { b.wrappedValue }, set: { v in b.wrappedValue = step.map { (v / $0).rounded() * $0 } ?? v }), in: range).controlSize(.small)
        }
    }

    private static let colors = ["FFFFFF", "D8DEE9", "111111", "FFD9A8", "FFC857", "FF9F8A", "FF7EB6", "B9A2FF", "8AC7FF", "7CF5D6", "B8F28A"]
    private func swatches(_ name: String, _ path: WritableKeyPath<DeskItem, String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(name); Spacer()
                ColorPicker("", selection: Binding(get: { Color(hex: item[keyPath: path]) }, set: { bind(path).wrappedValue = $0.hex }), supportsOpacity: false).labelsHidden()
            }
            HStack(spacing: 0) {
                ForEach(Self.colors, id: \.self) { c in
                    Button { bind(path).wrappedValue = c } label: {
                        Circle().fill(Color(hex: c)).frame(width: 18, height: 18).overlay(Circle().strokeBorder(.white.opacity(0.3)))
                            .padding(3).overlay(Circle().strokeBorder(.white, lineWidth: 1.5).opacity(item[keyPath: path] == c ? 1 : 0))
                    }
                    .buttonStyle(.plain)
                    if c != Self.colors.last { Spacer(minLength: 0) }
                }
            }
        }
    }

    @ViewBuilder private func option(_ o: DeskOption) -> some View {
        switch o {
        case .hours:
            Picker("Formato", selection: bind(\.hours24)) { Text("Como el Mac").tag(Bool?.none); Text("12 h").tag(Bool?.some(false)); Text("24 h").tag(Bool?.some(true)) }
        case .name: Draft(label: "Tu nombre", hint: "Opcional", value: bind(\.name), live: true)
        case .title: Draft(label: "¿Para qué?", hint: "Vacaciones", value: bind(\.title), live: true)
        case .text: Draft(label: "Texto", hint: "Escribe algo", value: bind(\.text), live: true, lines: true)
        case .city: Draft(label: "Ciudad (Intro para buscar)", hint: DeskWeather.city(""), value: bind(\.city), live: false)
        case .symbol: Draft(label: "Acción: AAPL, TSLA, EC… (Intro para buscar)", hint: "AAPL", value: bind(\.symbol), live: false)
        case .date: DatePicker("Fecha", selection: bind(\.date), displayedComponents: .date)
        }
    }
}

private extension View {
    /// El menú ocupa todo el ancho aunque sus opciones sean cortas.
    @ViewBuilder func fullWidth() -> some View {
        if #available(macOS 26.0, *) { buttonSizing(.flexible) } else { self }
    }
}

/// Campo de texto. `live`: se aplica al escribir; si no, al pulsar Intro (busca en internet).
private struct Draft: View {
    let label: String, hint: String
    @Binding var value: String
    let live: Bool
    var lines = false
    @State private var text = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
            TextField(hint, text: $text, axis: lines ? .vertical : .horizontal).lineLimit(lines ? 2...5 : 1...1)
                .textFieldStyle(.plain).font(.system(size: 13)).padding(.horizontal, 10).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(0.09)))
                .onAppear { text = value }
                .onChange(of: text) { if live { value = text } }
                .onSubmit { value = text.trimmingCharacters(in: .whitespaces) }
        }
    }
}

/// Solo para revisar: todos los diseños en una hoja.
struct DeskSheet: View {
    let src: DeskSources, style: DeskStyle
    var body: some View {
        let all = DeskKind.allCases.flatMap { k in k.designs.map { DeskItem(id: "\(k.rawValue).\($0.id)", kind: k, design: $0.id, style: style) } }
        VStack(spacing: 6) {
            ForEach(0..<6, id: \.self) { r in
                HStack(spacing: 6) {
                    ForEach(0..<7, id: \.self) { c in
                        Color(hex: "33415A").overlay { if r * 7 + c < all.count { Fit(item: all[r * 7 + c], src: src).padding(10) } }
                    }
                }
            }
        }
        .padding(.top, 34).background(Color.black).foregroundStyle(.white)
    }
}
