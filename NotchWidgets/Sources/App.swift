import AppKit
import ScreenCaptureKit
import SwiftUI
import AVFoundation
import CoreImage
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
        // Prueba: `NotchWidgets --backdrop-test portada.jpg salida.png` dibuja las tres ventanas del fondo.
        if let i = CommandLine.arguments.firstIndex(of: "--backdrop-test"), i + 2 < CommandLine.arguments.count {
            backdropTest(still: CommandLine.arguments[i + 1], out: CommandLine.arguments[i + 2])
            return
        }
        // Prueba: `NotchWidgets --motion-test URL salida.png` reproduce el video y guarda un cuadro.
        if let i = CommandLine.arguments.firstIndex(of: "--motion-test"), i + 2 < CommandLine.arguments.count {
            motionTest(url: CommandLine.arguments[i + 1], out: CommandLine.arguments[i + 2])
            return
        }
        // Prueba: `NotchWidgets --art-test "Artista" "Álbum" "Canción"` busca la portada y sale.
        if let i = CommandLine.arguments.firstIndex(of: "--art-test"), i + 3 < CommandLine.arguments.count {
            let args = CommandLine.arguments
            let model = AlbumArtModel()
            let country = (Locale.current.region?.identifier ?? "US").lowercased()
            var albumName = "…"
            Task { albumName = await AlbumArtModel.findAlbum(artist: args[i + 1], album: args[i + 2], title: args[i + 3], country: country)?.collectionName ?? "ninguno (se usa la portada de Música)" }
            model.load(artist: args[i + 1], album: args[i + 2], title: args[i + 3])
            let deadline = Date().addingTimeInterval(20)
            while Date() < deadline, model.hiRes == nil {
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            }
            RunLoop.main.run(until: Date().addingTimeInterval(4))
            print("álbum encontrado:", albumName)
            print("portada:", model.hiRes.map { "\(Int($0.size.width))x\(Int($0.size.height))" } ?? "no")
            print("animada:", model.motion?.absoluteString ?? "no")
            print("cuadro fijo de la animada:", model.motionStill.map { "\($0.width)x\($0.height)" } ?? "no")
            if let out = ProcessInfo.processInfo.environment["ART_OUT"], let still = model.motionStill,
               let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out + ".still.jpg") as CFURL, "public.jpeg" as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, still, nil)
                CGImageDestinationFinalize(dest)
            }
            if let out = ProcessInfo.processInfo.environment["ART_OUT"], let img = model.hiRes,
               let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                try? rep.representation(using: .jpeg, properties: [:])?.write(to: URL(fileURLWithPath: out))
            }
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
        // Si la app se cerró con la portada puesta de fondo, devuelve el fondo original.
        WallpaperSwap.restoreIfNeeded()
        createPanel()
        model.collapse = { [weak self] in self?.setExpanded(false, restoreFocus: false) }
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

        if let i = CommandLine.arguments.firstIndex(of: "--notch-anim-test"), i + 1 < CommandLine.arguments.count {
            notchAnimTest(dir: CommandLine.arguments[i + 1])
            return
        }

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateHover() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            MainActor.assumeIsolated { self?.updateHover() }
            return event
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        WallpaperSwap.restoreIfNeeded(wait: true)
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
            schedule(hot.contains(p), delay: 0.1) { [weak self] in
                guard let self, hot.contains(NSEvent.mouseLocation) else { return }
                self.setExpanded(true)
            }
        } else {
            let s = model.expandedSize
            let w = s.width + 40, h = s.height + 24
            let area = CGRect(x: midX - w / 2, y: top - h, width: w, height: h)
            schedule(!area.contains(p), delay: 0.18) { [weak self] in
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

    /// - restoreFocus: al cerrar, devolver el teclado a la app de antes (no si se acaba de abrir
    ///   otra, p. ej. Música desde la tarjeta).
    private func setExpanded(_ expanded: Bool, restoreFocus: Bool = true) {
        guard model.isExpanded != expanded else { return }
        if expanded {
            previousApp = NSWorkspace.shared.frontmostApplication
        } else if panel.isKeyWindow {
            panel.makeFirstResponder(nil)
            if restoreFocus { previousApp?.activate() }
        }
        if expanded {
            // La batería se lee fuera del hilo principal y solo se publica si cambió: así no se
            // redibuja nada a mitad de la animación de apertura.
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let b = BatteryInfo.read()
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.model.battery != b else { return }
                        self.model.battery = b
                    }
                }
            }
            musicModel.refresh()
            musicModel.prepareLink()
        }
        if !expanded { model.calendarMonthOffset = 0 } // al cerrar vuelve al mes actual
        model.isExpanded = expanded
        panel.ignoresMouseEvents = !expanded
    }

    /// Prueba: abre y cierra el notch solo y guarda capturas de la zona del notch cada ~16 ms.
    private func notchAnimTest(dir: String) {
        guard let screen = model.screen else { return }
        let size = model.windowSize
        let region = CGRect(x: screen.frame.midX - size.width / 2, y: 0, width: size.width, height: size.height)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            self.setExpanded(true)
            try? await Task.sleep(for: .seconds(1.2))
            let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content?.displays.first(where: { $0.displayID == (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value }) else {
                print("sin pantalla"); NSApp.terminate(nil); return
            }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let cfg = SCStreamConfiguration()
            cfg.sourceRect = region
            cfg.width = Int(region.width); cfg.height = Int(region.height)
            cfg.showsCursor = false
            _ = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)   // calienta
            _ = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            self.setExpanded(false)
            let start = Date()
            var n = 0
            while Date().timeIntervalSince(start) < 0.5 {
                let t = Date().timeIntervalSince(start)
                if let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg),
                   let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: String(format: "%@/f%02d-%03dms.png", dir, n, Int(t * 1000))) as CFURL, "public.png" as CFString, 1, nil) {
                    CGImageDestinationAddImage(dest, img, nil); CGImageDestinationFinalize(dest)
                    n += 1
                }
            }
            print("capturas:", n)
            NSApp.terminate(nil)
        }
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
        let cover = NSMenuItem(title: "Portada también detrás de la contraseña", action: #selector(toggleCoverWallpaper), keyEquivalent: "")
        cover.target = self
        cover.tag = 3
        menu.addItem(cover)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Salir", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    @objc private func toggleCoverWallpaper() {
        WallpaperSwap.isEnabled.toggle()
        if !WallpaperSwap.isEnabled { WallpaperSwap.restoreIfNeeded() }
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
        menu.item(withTag: 3)?.state = WallpaperSwap.isEnabled ? .on : .off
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
    // NOTCH_LOCK = compact | full | lyrics → dibuja el reproductor de la pantalla de bloqueo.
    let lockMode = ProcessInfo.processInfo.environment["NOTCH_LOCK"]
    if lockMode == nil, let path = ProcessInfo.processInfo.environment["NOTCH_ART"], let img = NSImage(contentsOfFile: path) {
        music.isPlaying = true
        let env = ProcessInfo.processInfo.environment
        music.title = env["NOTCH_TITLE"] ?? "ALMAS GEMELAS"; music.artist = env["NOTCH_ARTIST"] ?? "Myke Towers"
        music.album = env["NOTCH_ALBUM"] ?? "ALMAS GEMELAS - Single"
        music.setPreviewPosition(11)
        music.setPreviewArtwork(img)
    }
    var root = AnyView(NotchRootView(model: model, music: music).background(Color(white: 0.55)))
    var frameSize = size
    if let lockMode {
        music.isPlaying = true
        music.title = "Changes"; music.artist = "2Pac"; music.album = "Greatest Hits"; music.duration = 269
        music.setPreviewPosition(41)
        music.setPreviewArtwork(NSImage(size: NSSize(width: 600, height: 600), flipped: false) { r in
            NSGradient(colors: [.systemIndigo, .systemPink, .systemOrange])?.draw(in: r, angle: 45)
            return true
        })
        let ui = LockUIState()
        ui.isFull = lockMode != "compact" && lockMode != "1"
        ui.showLyrics = lockMode == "lyrics"
        let art = AlbumArtModel()
        if let path = ProcessInfo.processInfo.environment["NOTCH_ART"], let img = NSImage(contentsOfFile: path) {
            music.setPreviewArtwork(img)
            art.setPreview(img)
        }
        let lyrics = LyricsModel()
        lyrics.setPreview("""
        [00:24.00] Come on, come on
        [00:27.00] I see no changes, wake up in the morning and I ask myself
        [00:31.00] Is life worth living, should I blast myself?
        [00:35.00] I'm tired of bein' poor, and even worse I'm black
        [00:39.00] My stomach hurts, so I'm lookin' for a purse to snatch
        [00:43.00] Cops give a damn about a negro
        [00:46.00] Pull the trigger, kill a—, he's a hero
        [00:49.00] Give the crack to the kids, who the hell cares?
        [00:52.00] One less hungry mouth on the welfare
        """)
        let screen = CGSize(width: 1470, height: 956)
        frameSize = screen
        // Simula lo que se ve: el fondo de pantalla (la portada fija) y, encima, las ventanas
        // con la misma imagen; con letra, el oscurecido solo donde hay ventanas (máscara).
        let still = art.hiRes?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            ?? music.artwork?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let wall = Backdrop.composite(still: still, band: still.flatMap { Backdrop.blurBand($0, screen: screen) },
                                      background: .black, screen: screen, scale: 1)
        var scene = wall
        if ui.isFull, ui.showLyrics, let wall, let dim = Backdrop.dim(screen: screen), let mask = Backdrop.mask(screen: screen),
           let ctx = CGContext(data: nil, width: wall.width, height: wall.height, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            let r = CGRect(x: 0, y: 0, width: wall.width, height: wall.height)
            ctx.draw(wall, in: r)
            ctx.saveGState(); ctx.clip(to: r, mask: mask); ctx.draw(dim, in: r); ctx.restoreGState()
            scene = ctx.makeImage()
        }
        // NOTCH_DEBUG_HOLE=1 tiñe de rojo lo que tapan las ventanas, para ver el hueco.
        if ProcessInfo.processInfo.environment["NOTCH_DEBUG_HOLE"] != nil, let base = scene, let mask = Backdrop.mask(screen: screen),
           let ctx = CGContext(data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            let r = CGRect(x: 0, y: 0, width: base.width, height: base.height)
            ctx.draw(base, in: r)
            ctx.saveGState(); ctx.clip(to: r, mask: mask); ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 0.35)); ctx.fill(r); ctx.restoreGState()
            scene = ctx.makeImage()
        }
        root = AnyView(
            ZStack(alignment: .top) {
                if ui.isFull, let scene {
                    Image(decorative: scene, scale: 1).resizable()
                } else {
                    LinearGradient(colors: [Color(red: 0.2, green: 0.3, blue: 0.4), Color(red: 0.4, green: 0.5, blue: 0.55)],
                                   startPoint: .top, endPoint: .bottom)
                }
                // Imitación de la zona de contraseña de macOS.
                VStack(spacing: 8) {
                    Spacer()
                    Circle().fill(.white.opacity(0.35)).frame(width: 64, height: 64)
                    Text("Usuario").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    Capsule().fill(.white.opacity(0.25)).frame(width: 190, height: 30)
                        .overlay(Text("Contraseña").font(.system(size: 12)).foregroundStyle(.white.opacity(0.7)))
                    Spacer().frame(height: 60)
                }
                LockRootView(music: music, lyrics: lyrics, art: art, ui: ui, motion: MotionPlayer(), screenSize: screen)
                    .frame(width: screen.width, height: screen.height - LockLayout.bottomInset)
            }
            .frame(width: screen.width, height: screen.height, alignment: .top)
        )
    }
    let host = NSHostingView(rootView: root)
    host.frame = CGRect(origin: .zero, size: frameSize)
    let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.6))
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
    host.cacheDisplay(in: host.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
}

// MARK: - Pruebas del fondo

@MainActor
private func backdropTest(still path: String, out: String) {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let still = CGImageSourceCreateImageAtIndex(src, 0, nil) else { print("sin imagen"); return }
    let screen = CGSize(width: 1470, height: 956)
    let dimmed = ProcessInfo.processInfo.environment["DIM"] != nil
    let player = AVPlayer()
    let mask = Backdrop.mask(screen: screen), shade = Backdrop.shade(screen: screen), dim = Backdrop.dim(screen: screen)
    let regions = Backdrop.regions(in: screen)
    let band = Backdrop.blurBand(still, screen: screen)
    guard let wall = Backdrop.composite(still: still, band: band, background: .black, screen: screen, scale: 1),
          let ctx = CGContext(data: nil, width: Int(screen.width), height: Int(screen.height), bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return }
    // Fondo de pantalla (lo que se ve en el hueco)…
    ctx.draw(wall, in: CGRect(origin: .zero, size: screen))
    // …y encima, cada ventana en su sitio. Con TINT=1 las ventanas usan una imagen roja para ver los bordes.
    let tint = ProcessInfo.processInfo.environment["TINT"] != nil
    let red: CGImage? = {
        let c = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        return c.makeImage()
    }()
    for region in [regions.main, regions.left, regions.right] {
        let v = BackdropView(region: region, screen: screen, scale: 1, player: player, mask: mask, shade: shade, dim: dim)
        v.setStill(tint ? red : still, band: tint ? nil : band, background: .black, animated: false)
        v.setVisible(true)
        v.setDimmed(dimmed)
        v.layer?.sublayers?.first?.removeAllAnimations()
        v.layer?.sublayers?.first?.sublayers?.forEach { $0.removeAllAnimations() }
        ctx.saveGState()
        ctx.translateBy(x: region.minX, y: region.minY)
        v.layer?.render(in: ctx)
        ctx.restoreGState()
    }
    guard let img = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, "public.png" as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
    print("listo")
}

@MainActor
private func motionTest(url: String, out: String) {
    guard let u = URL(string: url) else { return }
    let motion = MotionPlayer()
    var bands = 0
    var lastBand: CGImage?
    motion.screenSize = CGSize(width: 1470, height: 956)
    motion.onBand = { s in
        bands += 1
        let ci = CIImage(ioSurface: s)
        lastBand = Backdrop.ciContext.createCGImage(ci, from: ci.extent)
    }
    motion.set(url: u)
    motion.setPlaying(true)
    let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    var attached: AVPlayerItem?
    let start = Date()
    var readyAt: Double?
    while Date().timeIntervalSince(start) < 25 {
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        if let item = motion.player.currentItem, item !== attached { item.add(output); attached = item }
        if readyAt == nil, motion.isReady { readyAt = Date().timeIntervalSince(start) }
        if motion.player.currentTime().seconds > 3 { break }
    }
    print("listo para mostrar en:", readyAt.map { String(format: "%.1f s", $0) } ?? "nunca")
    print("tiempo reproducido:", String(format: "%.1f s", motion.player.currentTime().seconds))
    print("tamaño del video:", motion.player.currentItem?.presentationSize ?? .zero)
    print("franjas desenfocadas recibidas:", bands)
    if let lastBand, let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out + ".franja.png") as CFURL, "public.png" as CFString, 1, nil) {
        CGImageDestinationAddImage(dest, lastBand, nil)
        CGImageDestinationFinalize(dest)
    }
    let t = output.itemTime(forHostTime: CACurrentMediaTime())
    if let buf = output.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) {
        let ci = CIImage(cvPixelBuffer: buf)
        if let cg = CIContext().createCGImage(ci, from: ci.extent),
           let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, "public.png" as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, cg, nil)
            CGImageDestinationFinalize(dest)
            print("cuadro guardado")
        }
    } else {
        print("no se pudo leer un cuadro")
    }
}
