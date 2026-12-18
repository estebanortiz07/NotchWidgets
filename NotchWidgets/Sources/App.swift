import AppKit
import SwiftUI
import ServiceManagement

@main
struct NotchWidgetsMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        // Modo de prueba: `NotchWidgets --snapshot salida.png` dibuja el notch abierto y sale.
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
            snapshot(to: CommandLine.arguments[i + 1])
            return
        }
        // `NotchWidgets --enable-login` activa el inicio automático y sale.
        if CommandLine.arguments.contains("--enable-login") {
            do {
                try SMAppService.mainApp.register()
                print("Inicio automático: \(SMAppService.mainApp.status == .enabled ? "activado" : "pendiente de aprobación")")
            } catch {
                print("Error: \(error.localizedDescription)")
            }
            return
        }
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory) // sin icono en el Dock
        app.run()
    }
}

/// Panel sin bordes que puede recibir teclado (para la nota) sin activar la app.
final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var panel: NotchPanel!
    private var statusItem: NSStatusItem!
    private let model = NotchModel()
    private let musicModel = MusicModel()
    private var lockScreen: LockScreenController!
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var pendingWork: DispatchWorkItem?
    private var previousApp: NSRunningApplication?

    func applicationDidFinishLaunching(_ notification: Notification) {
        createPanel()
        createStatusItem()
        layout()
        musicModel.refresh()
        lockScreen = LockScreenController(music: musicModel)

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.layout() }
        }

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateHover() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            MainActor.assumeIsolated { self?.updateHover() }
            return event
        }
    }

    // MARK: - Ventana

    private func createPanel() {
        panel = NotchPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isMovable = false
        panel.acceptsMouseMovedEvents = true
        panel.ignoresMouseEvents = true

        let host = NSHostingView(rootView: NotchRootView(model: model, music: musicModel))
        host.sizingOptions = []
        panel.contentView = host
        panel.orderFrontRegardless()
    }

    /// Busca la pantalla con notch (o la principal) y coloca el panel arriba al centro.
    private func layout() {
        let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main ?? NSScreen.screens[0]
        model.screen = screen

        if screen.safeAreaInsets.top > 0,
           let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea {
            model.hasNotch = true
            model.notchSize = CGSize(
                width: screen.frame.width - left.width - right.width,
                height: screen.safeAreaInsets.top
            )
        } else {
            model.hasNotch = false
            model.notchSize = CGSize(width: 190, height: NSStatusBar.system.thickness)
        }

        let size = model.windowSize
        let frame = CGRect(
            x: screen.frame.midX - size.width / 2,
            y: screen.frame.maxY - size.height,
            width: size.width, height: size.height
        )
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
    }

    // MARK: - Hover

    private func updateHover() {
        guard let screen = model.screen else { return }
        let p = NSEvent.mouseLocation
        let midX = screen.frame.midX, top = screen.frame.maxY + 2

        if !model.isExpanded {
            let w = model.notchSize.width + 24, h = model.notchSize.height + 6
            let hot = CGRect(x: midX - w / 2, y: top - h, width: w, height: h)
            schedule(hot.contains(p), delay: 0.12) { [weak self] in
                guard let self, hot.contains(NSEvent.mouseLocation) else { return }
                self.setExpanded(true)
            }
        } else {
            let s = model.expandedSize
            let w = s.width + 40, h = s.height + 24
            let area = CGRect(x: midX - w / 2, y: top - h, width: w, height: h)
            schedule(!area.contains(p), delay: 0.3) { [weak self] in
                guard let self, !area.contains(NSEvent.mouseLocation) else { return }
                self.setExpanded(false)
            }
        }
    }

    private func schedule(_ condition: Bool, delay: Double, _ block: @escaping () -> Void) {
        guard condition else { pendingWork?.cancel(); pendingWork = nil; return }
        guard pendingWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.pendingWork = nil
            block()
        }
        pendingWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func setExpanded(_ expanded: Bool) {
        guard model.isExpanded != expanded else { return }
        if expanded {
            previousApp = NSWorkspace.shared.frontmostApplication
        } else if panel.isKeyWindow {
            // Devuelve el teclado a la app que estabas usando.
            panel.makeFirstResponder(nil)
            previousApp?.activate()
        }
        if expanded {
            model.battery = BatteryInfo.read()
            musicModel.refresh()
        }
        if !expanded { model.calendarMonthOffset = 0 } // al cerrar vuelve al mes actual
        model.isExpanded = expanded
        panel.ignoresMouseEvents = !expanded
    }

    // MARK: - Menú de la barra

    private func createStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "rectangle.topthird.inset.filled",
                                           accessibilityDescription: "NotchWidgets")
        let menu = NSMenu()
        menu.delegate = self
        let login = NSMenuItem(title: "Abrir al iniciar sesión", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.tag = 1
        menu.addItem(login)
        let lock = NSMenuItem(title: "Música en la pantalla de bloqueo", action: #selector(toggleLockScreen), keyEquivalent: "")
        lock.target = self
        lock.tag = 2
        menu.addItem(lock)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Salir", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    @objc private func toggleLockScreen() {
        LockScreenController.isEnabled.toggle()
        lockScreen.update()
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
        } catch {
            let alert = NSAlert()
            alert.messageText = "No se pudo cambiar el inicio automático"
            alert.informativeText = "Mueve la app a la carpeta Aplicaciones y vuelve a intentarlo.\n\n\(error.localizedDescription)"
            alert.runModal()
        }
    }
}

extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.item(withTag: 1)?.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.item(withTag: 2)?.state = LockScreenController.isEnabled ? .on : .off
    }
}

@MainActor
private func snapshot(to path: String) {
    let model = NotchModel()
    model.notchSize = CGSize(width: 185, height: 32)
    model.isExpanded = true
    model.calendarMonthOffset = Int(ProcessInfo.processInfo.environment["NOTCH_MONTH"] ?? "") ?? 0
    let size = model.windowSize
    let music = MusicModel()
    music.title = "Canción de prueba"; music.artist = "Artista"; music.album = "Álbum"
    music.duration = 214; music.isPlaying = false
    let lockMode = ProcessInfo.processInfo.environment["NOTCH_LOCK"] != nil
    if lockMode {
        // Portada de prueba: un degradado.
        music.isPlaying = true
        music.artwork = NSImage(size: NSSize(width: 300, height: 300), flipped: false) { r in
            NSGradient(colors: [.systemIndigo, .systemPink, .systemOrange])?.draw(in: r, angle: 45)
            return true
        }
    }
    let root: AnyView = lockMode
        ? AnyView(LockMusicView(music: music).padding(40).background(
            LinearGradient(colors: [Color(red: 0.2, green: 0.3, blue: 0.4), Color(red: 0.35, green: 0.45, blue: 0.5)],
                           startPoint: .top, endPoint: .bottom)))
        : AnyView(NotchRootView(model: model, music: music).background(Color(white: 0.55)))
    let host = NSHostingView(rootView: root)
    host.frame = CGRect(origin: .zero, size: lockMode
        ? CGSize(width: LockMusicView.size.width + 80, height: LockMusicView.size.height + 80) : size)
    let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.6))
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
    host.cacheDisplay(in: host.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
}
