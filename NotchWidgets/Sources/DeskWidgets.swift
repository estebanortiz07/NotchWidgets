import AppKit
import Combine
import SwiftUI

/// Widgets transparentes del escritorio: ventanas de la propia app, justo encima del fondo de
/// pantalla. (A los widgets normales macOS siempre les pone su cristal detrás en el modo
/// «Transparente»; por eso estos no son de WidgetKit.)
///
/// Se eligen y se editan en la tienda (DeskStoreView); en el escritorio se arrastran, y con clic
/// derecho se editan, se duplican o se quitan.
private final class DeskWindow: NSPanel {
    // Nunca toma el teclado ni activa la app: es parte del escritorio.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class DeskHost<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Lo que comparten todas las vistas.
@MainActor
final class DeskState: ObservableObject {
    /// Se ve el widget de música (si no, su barra se detiene).
    @Published var isVisible = true
}

/// Lo que dibuja una ventana. Cada una tiene el suyo: al editar un widget solo se redibuja ese.
@MainActor
private final class DeskBox: ObservableObject {
    @Published var item: DeskItem
    init(_ i: DeskItem) { item = i }
}

@MainActor
final class DeskController: NSObject, NSWindowDelegate {
    private struct Entry { let window: NSWindow; let box: DeskBox; var size = CGSize.zero }

    let store: DeskStore
    let sources: DeskSources
    private var entries: [String: Entry] = [:]
    private var bag = Set<AnyCancellable>()
    private var placing = false
    private var shop: NSWindow?
    private static let margin: CGFloat = 16

    init(music: MusicModel, preview: [DeskItem]? = nil) {
        store = DeskStore(preview: preview)
        sources = DeskSources(music: music, sample: preview != nil)
        super.init()
        store.$items.combineLatest(store.$enabled, store.$selected)
            // @Published avisa antes de cambiar: se lee en el siguiente ciclo.
            .sink { [weak self] _ in DispatchQueue.main.async { MainActor.assumeIsolated { self?.sync() } } }
            .store(in: &bag)
        sync()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self.map { c in c.entries.keys.forEach(c.place) } }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshActivity() }
        }
        if store.isNew { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { self.store.save(); self.openShop() } } }
    }

    // MARK: Ventanas

    private func sync() {
        let items = store.enabled ? store.items : []
        let alive = Set(items.map(\.id))
        for (id, e) in entries where !alive.contains(id) {
            entries[id] = nil
            e.window.delegate = nil; e.window.orderOut(nil); e.window.contentView = nil
        }
        for i in items {
            if let e = entries[i.id] {
                let old = e.box.item
                guard old != i else { continue }
                // Mientras se arrastra solo cambia el lugar: no hay nada que redibujar.
                if NSEvent.pressedMouseButtons & 1 != 0, { var o = old; o.place = i.place; return o == i }() { continue }
                e.box.item = i
                if old.style.shadow != i.style.shadow { shade(e.window, i.style.shadow) }
                if old.style.align != i.style.align || (old.place != i.place && NSEvent.pressedMouseButtons & 1 == 0) { place(i.id) }
            } else {
                let w = make(i)
                w.window.orderFrontRegardless()
            }
        }
        sources.keep(cities: Set(store.items.filter { $0.kind == .clima }.map { sources.isSample ? "" : DeskWeather.city($0.city) }),
                     symbols: Set(store.items.filter { $0.kind == .bolsa }.map { sources.isSample ? "" : $0.symbol.uppercased() }))
        refreshActivity()
    }

    private func make(_ item: DeskItem) -> Entry {
        let w = DeskWindow(contentRect: CGRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.hidesOnDeactivate = false
        w.animationBehavior = .none
        w.alphaValue = 0                    // hasta saber su tamaño y su sitio
        w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        if #unavailable(macOS 15.0) { w.isMovableByWindowBackground = true }
        let box = DeskBox(item), id = item.id
        let host = DeskHost(rootView: DeskFrame(box: box, src: sources, margin: Self.margin,
            resized: { [weak self] in self?.resized(id, $0) },
            edit: { [weak self] in self?.openShop(editing: id) },
            duplicate: { [weak self] in self?.store.duplicate(id) },
            remove: { [weak self] in self?.store.remove(id) }))
        host.sizingOptions = []
        host.wantsLayer = true
        w.contentView = host
        w.delegate = self
        let e = Entry(window: w, box: box)
        entries[id] = e
        shade(w, item.style.shadow)
        return e
    }

    /// Sombra para que la letra se lea sobre cualquier fondo. La dibuja Core Animation: con la de
    /// SwiftUI, cada cambio de un número la recalculaba la app. (Con `shadow` de la vista: AppKit
    /// pisa la que se pone directamente en la capa.)
    private func shade(_ w: NSWindow, _ s: DeskStyle.Shadow) {
        guard s != .none else { w.contentView?.shadow = nil; return }
        let shade = NSShadow()
        shade.shadowColor = NSColor.black.withAlphaComponent(s == .strong ? 1 : 0.6)
        shade.shadowBlurRadius = s == .strong ? 5 : 7
        shade.shadowOffset = NSSize(width: 0, height: -1)
        w.contentView?.shadow = shade
    }

    /// Solo para el modo de prueba.
    func raise(above w: NSWindow) {
        for e in entries.values { e.window.level = NSWindow.Level(rawValue: w.level.rawValue + 1); e.window.orderFrontRegardless() }
    }

    /// Prueba (`--preview tienda-prueba`): agrega, cambia, duplica y quita, y dice qué pasó.
    func selfTest() async {
        func wait() async { try? await Task.sleep(for: .milliseconds(450)) }
        func frame(_ id: String) -> CGRect { entries[id]?.window.frame ?? .zero }
        func say(_ what: String, _ ok: Bool) { print(ok ? "bien:" : "MAL:", what) }
        await wait()
        let before = entries.count
        var ids: [String] = []
        for k in DeskKind.allCases { ids += k.designs.map { store.add(DeskItem(kind: k, design: $0.id)) } }
        await wait(); await wait()
        say("\(ids.count) diseños agregados, todos con ventana y tamaño", ids.allSatisfy { frame($0).width > 50 } && entries.count == before + ids.count)
        for id in ids { store.remove(id) }
        await wait()
        say("quitar", entries.count == before)
        let a = store.add(DeskItem(kind: .reloj, design: "cifras")), b = store.add(DeskItem(kind: .sistema, design: "lineas"))
        await wait()
        say("no se pisan al agregarlos", entries.filter { $0.key != a }.allSatisfy { !$0.value.window.frame.intersects(frame(a)) })
        for (align, edge) in [(DeskStyle.Align.right, \CGRect.maxX), (.center, \.midX), (.left, \.minX)] {
            store.update(a) { $0.style.align = align }
            await wait()
            let f = frame(a)
            store.update(a) { $0.style.size = align == .center ? 0.8 : 1.5 }
            await wait()
            say("al cambiar el tamaño (\(align.rawValue)) crece y se queda en su sitio", frame(a).width != f.width && abs(frame(a)[keyPath: edge] - f[keyPath: edge]) < 2 && abs(frame(a).maxY - f.maxY) < 2)
            store.update(a) { $0.style.size = 1 }
            await wait()
        }
        for f in ["Didot", "mono", "expanded"] {
            let w = frame(b).width; store.update(b) { $0.style.font = f; $0.style.small = f == "mono" ? 1.6 : 1 }; await wait()
            say("letra \(f): ancho \(Int(w)) → \(Int(frame(b).width))", f == "Didot" || frame(b).width != w)
        }
        store.duplicate(a); await wait()
        say("duplicar", entries.count == before + 3)
        store.enabled = false; await wait(); say("ocultar todo", entries.isEmpty)
        store.enabled = true; await wait(); say("volver a mostrar", entries.count == before + 3)
        let copy = store.items.map { try? JSONDecoder().decode(DeskItem.self, from: JSONEncoder().encode($0)) }
        say("guardar y leer", copy == store.items.map(Optional.some))
    }

    // MARK: Lugar

    private func resized(_ id: String, _ size: CGSize) {
        guard entries[id] != nil, entries[id]?.size != size, size.width > 1 else { return }
        entries[id]?.size = size
        place(id)
    }

    private static func id(_ s: NSScreen) -> String {
        guard let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let u = CGDisplayCreateUUIDFromDisplayID(n.uint32Value)?.takeRetainedValue() else { return "" }
        return CFUUIDCreateString(nil, u) as String
    }

    /// El lugar va como fracción de la pantalla: aguanta cambios de resolución, y si se desconecta
    /// un monitor sus widgets pasan a la pantalla del MacBook hasta que vuelva.
    private func place(_ id: String) {
        guard let e = entries[id], e.size != .zero, let item = store.item(id) else { return }
        let size = CGSize(width: ceil(e.size.width), height: ceil(e.size.height)), m = Self.margin
        guard let p = item.place else {
            let f = freeSpot(size, except: id)
            set(e.window, f)
            remember(id, e.window)
            return
        }
        let v = (NSScreen.screens.first { Self.id($0) == p.screen } ?? .widgetScreen).visibleFrame
        let x: CGFloat
        switch item.style.align {
        case .left: x = v.minX + v.width * p.l - m
        case .center: x = v.minX + v.width * p.m - size.width / 2
        case .right: x = v.minX + v.width * p.r - size.width + m
        }
        set(e.window, CGRect(x: x.rounded(), y: (v.maxY - v.height * p.top - size.height + m).rounded(), width: size.width, height: size.height))
    }

    private func set(_ w: NSWindow, _ f: CGRect) {
        placing = true
        w.setFrame(f, display: true)
        w.alphaValue = 1
        placing = false
    }

    private func remember(_ id: String, _ w: NSWindow) {
        guard let screen = w.screen ?? NSScreen.screens.first(where: { $0.frame.intersects(w.frame) }) else { return }
        let v = screen.visibleFrame, f = w.frame.insetBy(dx: Self.margin, dy: Self.margin)
        store.update(id) {
            $0.place = .init(l: (f.minX - v.minX) / v.width, m: (f.midX - v.minX) / v.width, r: (f.maxX - v.minX) / v.width,
                             top: (v.maxY - f.maxY) / v.height, screen: Self.id(screen))
        }
    }

    /// El hueco libre más cercano al centro, sin pisar otros widgets (tampoco los de macOS).
    private func freeSpot(_ size: CGSize, except id: String) -> CGRect {
        let screen = NSScreen.widgetScreen, v = screen.visibleFrame.insetBy(dx: 24, dy: 24)
        var busy = entries.filter { $0.key != id && $0.value.size != .zero }.map { $0.value.window.frame }
        let top = NSScreen.screens.first?.frame.maxY ?? 0, pid = ProcessInfo.processInfo.processIdentifier
        for w in CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? [] {
            guard let layer = w[kCGWindowLayer as String] as? Int, layer < 0, w[kCGWindowOwnerPID as String] as? Int32 != pid,
                  let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b),
                  r.width < screen.frame.width * 0.7, r.width > 40 else { continue }
            busy.append(CGRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height))
        }
        var best = CGRect(x: v.midX - size.width / 2, y: v.midY - size.height / 2, width: size.width, height: size.height), distance = CGFloat.infinity
        for y in stride(from: v.minY, through: max(v.minY, v.maxY - size.height), by: 20) {
            for x in stride(from: v.minX, through: max(v.minX, v.maxX - size.width), by: 20) {
                let r = CGRect(x: x, y: y, width: size.width, height: size.height), d = hypot(r.midX - v.midX, r.midY - v.midY)
                if d < distance, !busy.contains(where: { $0.intersects(r) }) { best = r; distance = d }
            }
        }
        return best
    }

    func windowDidMove(_ n: Notification) {
        guard !placing, let w = n.object as? NSWindow, w !== shop, let id = entries.first(where: { $0.value.window === w })?.key,
              NSEvent.pressedMouseButtons & 1 != 0 else { return }       // solo si lo arrastra el usuario
        remember(id, w)
    }

    // MARK: Solo trabaja lo que se ve

    func windowDidChangeOcclusionState(_ n: Notification) { refreshActivity() }

    private func refreshActivity() {
        guard !sources.isSample else { return }
        // Lo que se ve en el escritorio, y lo que se está editando aunque lo tape la tienda.
        let seen = store.items.filter { entries[$0.id]?.window.occlusionState.contains(.visible) == true || (shop != nil && store.selected == $0.id) }
        func on(_ k: DeskKind...) -> Bool { seen.contains { k.contains($0.kind) } }
        sources.stats.setActive(on(.sistema, .internet))
        sources.apps.setActive(on(.apps))
        sources.power.setActive(on(.bateria, .discos))
        sources.agenda.setActive(on(.agenda))
        let cities = Set(seen.filter { $0.kind == .clima }.map { DeskWeather.city($0.city) })
        let symbols = Set(seen.filter { $0.kind == .bolsa }.map { $0.symbol.uppercased() })
        for (c, w) in sources.weathers { w.setActive(cities.contains(c)) }
        for (s, w) in sources.stocks { w.setActive(symbols.contains(s)) }
        let m = on(.musica)
        if sources.state.isVisible != m { sources.state.isVisible = m }
    }

    // MARK: Tienda

    @objc func openShop() { openShop(editing: nil) }

    func openShop(editing id: String?) {
        store.selected = id
        if shop == nil {
            let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1060, height: 700),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "Tienda de widgets"
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isReleasedWhenClosed = false
            w.minSize = CGSize(width: 900, height: 560)
            w.appearance = NSAppearance(named: .darkAqua)
            w.backgroundColor = NSColor(white: 0.09, alpha: 1)
            w.delegate = self
            let host = NSHostingView(rootView: DeskStoreView(store: store, live: sources, sample: DeskSources(music: sources.music, sample: true)))
            host.sizingOptions = []
            w.contentView = host
            w.center()
            w.setFrameAutosaveName("tiendaDeWidgets")
            shop = w
        }
        // Mientras está abierta, la app sale en el Dock y en ⌘Tab como cualquier otra.
        if !sources.isSample { NSApp.setActivationPolicy(.regular); Self.installMainMenu() }
        shop?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    var shopWindow: NSWindow? { shop }

    func windowWillClose(_ n: Notification) {
        guard n.object as? NSWindow === shop else { return }
        shop?.delegate = nil
        shop?.contentView = nil             // suelta el catálogo y sus imágenes
        shop = nil
        store.selected = nil
        store.save()
        NSColorPanel.shared.orderOut(nil)
        NSApp.setActivationPolicy(.accessory)
        Memory.giveBack()
    }

    /// Para que en los campos de texto funcionen copiar, pegar y deshacer, y ⌘W cierre la ventana.
    private static func installMainMenu() {
        guard NSApp.mainMenu == nil else { return }
        let main = NSMenu()
        func sub(_ title: String, _ items: [(String, Selector, String)]) {
            let i = NSMenuItem(), m = NSMenu(title: title)
            for (t, a, k) in items { m.addItem(NSMenuItem(title: t, action: a, keyEquivalent: k)) }
            i.submenu = m; main.addItem(i)
        }
        sub("NotchWidgets", [("Cerrar ventana", #selector(NSWindow.performClose(_:)), "w")])
        sub("Edición", [("Deshacer", Selector(("undo:")), "z"), ("Cortar", #selector(NSText.cut(_:)), "x"), ("Copiar", #selector(NSText.copy(_:)), "c"),
                        ("Pegar", #selector(NSText.paste(_:)), "v"), ("Seleccionar todo", #selector(NSText.selectAll(_:)), "a")])
        NSApp.mainMenu = main
    }

    // MARK: Menú de la barra

    func menuItems() -> [NSMenuItem] {
        let open = NSMenuItem(title: "Tienda de widgets…", action: #selector(openShop as () -> Void), keyEquivalent: "")
        let show = NSMenuItem(title: "Widgets en el escritorio", action: #selector(toggleAll), keyEquivalent: "")
        open.target = self; show.target = self
        show.state = store.enabled ? .on : .off
        return [open, show]
    }
    @objc private func toggleAll() { store.enabled.toggle() }
}

/// Lo común de cada ventana: arrastrar, el menú del clic derecho y avisar de su tamaño.
private struct DeskFrame: View {
    @ObservedObject var box: DeskBox
    let src: DeskSources
    let margin: CGFloat
    let resized: (CGSize) -> Void
    let edit: () -> Void, duplicate: () -> Void, remove: () -> Void

    var body: some View {
        DeskWidget(item: box.item, src: src)
            .padding(margin)
            .background { dragArea }
            .contextMenu {
                Button("Editar…", action: edit)
                Button("Duplicar", action: duplicate)
                Divider()
                Button("Quitar", action: remove)
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { resized($0) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: DeskLook(box.item.style).frame)
    }

    /// Casi invisible: hace falta para que macOS le entregue los clics a la ventana transparente.
    @ViewBuilder private var dragArea: some View {
        let area = Color.black.opacity(0.012).contentShape(Rectangle())
        if #available(macOS 15.0, *) { area.gesture(WindowDragGesture()) } else { area }
    }
}
