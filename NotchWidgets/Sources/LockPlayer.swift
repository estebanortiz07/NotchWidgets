import AppKit
import SwiftUI
import Combine
import IOKit.pwr_mgt

// MARK: - Estado de la interfaz

@MainActor
final class LockUIState: ObservableObject {
    /// Lo que eligió el usuario la última vez (pantalla completa o pequeño). Sin elegir: completa.
    static let prefersFullKey = "lockPlayerFullScreen"
    static var prefersFull: Bool { UserDefaults.standard.object(forKey: prefersFullKey) as? Bool ?? true }

    @Published var isFull = LockUIState.prefersFull   // reproductor a pantalla completa
    @Published var showLyrics = false                  // letra junto a la portada (solo en pantalla completa)
    /// Menú «•••» abierto (dibujado aquí: los menús de macOS no salen en la pantalla de bloqueo).
    enum Menu { case main, playlists, airplay }
    @Published var menu: Menu?

    /// El usuario minimiza: se recuerda para la próxima vez que se bloquee.
    func collapse() { menu = nil; showLyrics = false; isFull = false; UserDefaults.standard.set(false, forKey: Self.prefersFullKey) }
    /// El usuario agranda: se recuerda.
    func expand() { isFull = true; UserDefaults.standard.set(true, forKey: Self.prefersFullKey) }
    /// Al quitar el reproductor (desbloqueo): sin letra y como lo dejó el usuario.
    func reset() { menu = nil; showLyrics = false; isFull = Self.prefersFull }
}

enum LockLayout {
    /// Altura de la zona que dejamos libre para la foto de usuario y la contraseña de macOS.
    static var bottomInset: CGFloat { Backdrop.holeSize.height }
}

// MARK: - Ventanas y controlador

final class LockScreenWindow: NSWindow {
    var acceptsKey = true
    override var canBecomeKey: Bool { acceptsKey }
    override var canBecomeMain: Bool { acceptsKey }
}

/// Un solo clic basta siempre, aunque la ventana activa sea la de la contraseña.
final class LockHost<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Muestra el reproductor de Música cuando el Mac está bloqueado y suena algo.
@MainActor
final class LockScreenController {
    static let enabledKey = "lockScreenMusicEnabled"

    private let music: MusicModel
    private let lyrics = LyricsModel()
    private let art = AlbumArtModel()
    private let ui = LockUIState()
    private let motion = MotionPlayer()

    /// La principal (con los controles) y las dos de abajo, a los lados de la contraseña.
    private var windows: [LockScreenWindow] = []
    private var backdrops: [BackdropView] = []
    private var screen: NSScreen?
    private var isLocked = false
    private var cancellables = Set<AnyCancellable>()
    private var awakeAssertion: IOPMAssertionID = 0
    private var syncTimer: Timer?
    private var observers: [ImmediateObserver] = []
    /// Mientras está bloqueado, mira cada poco si ya se desbloqueó (por si el aviso tarda).
    private var unlockPoll: Timer?
    private var sawLockedSession = false
    private var displayAsleep = false
    private var activity: NSObjectProtocol?

    /// Portada fija actual (la de la animación, la grande o la de Música) y su fondo de pantalla.
    private var still: CGImage?
    private var stillBand: CGImage?
    private var wallpaperURL: URL?
    /// Álbum que se pidió a AlbumArtModel (ver AlbumArtModel.key).
    private var artKey = ""
    private var renderGeneration = 0

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    init(music: MusicModel) {
        self.music = music
        // Entrega inmediata (si no, macOS retrasa el aviso de desbloqueo a esta app en segundo plano).
        observers.append(ImmediateObserver("com.apple.screenIsLocked") { [weak self] _ in self?.locked() })
        observers.append(ImmediateObserver("com.apple.screenIsUnlocked") { [weak self] _ in self?.unlocked() })
        for (name, asleep) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false)] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.displayChanged(asleep: asleep) }
            }
        }
        // Si la app se abre con el Mac ya bloqueado (p. ej. al actualizarla), no llega el aviso:
        // se mira el estado de la sesión al arrancar.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                let dict = CGSessionCopyCurrentDictionary() as? [String: Any]
                if (dict?["CGSSessionScreenIsLocked"] as? Bool) == true { self?.locked() }
            }
        }
        // Las imágenes del fondo se preparan una sola vez, en segundo plano, para que al
        // bloquear el reproductor aparezca sin esperar.
        if let screen = Self.targetScreen() { BackdropAssets.prewarm(screen.frame.size) }

        // @Published avisa antes de cambiar: por eso se lee el valor nuevo en el siguiente ciclo.
        func later(_ f: @escaping @MainActor (LockScreenController) -> Void) -> (Any) -> Void {
            { [weak self] _ in DispatchQueue.main.async { MainActor.assumeIsolated { if let self { f(self) } } } }
        }

        // Si empieza o termina la música con el Mac bloqueado, aparece o desaparece.
        music.$title.map { !$0.isEmpty }.removeDuplicates()
            .sink(receiveValue: later { $0.update() }).store(in: &cancellables)
        // Cambio de canción: nueva portada y nueva letra.
        music.$title.removeDuplicates()
            .sink(receiveValue: later { $0.loadArt(); $0.loadLyricsIfNeeded(); if $0.isLocked { $0.music.extras.trackChanged() } }).store(in: &cancellables)

        music.$artwork.sink(receiveValue: later { $0.refreshStill() }).store(in: &cancellables)
        music.$artworkTrack.sink(receiveValue: later { $0.refreshStill() }).store(in: &cancellables)
        art.$resultKey.sink(receiveValue: later { $0.refreshStill() }).store(in: &cancellables)
        art.$hiRes.sink(receiveValue: later { $0.refreshStill() }).store(in: &cancellables)
        art.$motionStill.sink(receiveValue: later { $0.refreshStill() }).store(in: &cancellables)
        art.$motion.sink(receiveValue: later { c in
            c.motion.set(url: c.isLocked ? c.art.motion : nil)
        }).store(in: &cancellables)
        motion.$isReady.sink(receiveValue: later { c in
            let ready = c.motion.isReady
            c.backdrops.forEach { $0.setVideoVisible(ready) }
            if !ready {
                // Cuando el video ya se desvaneció, la franja vuelve a la de la portada fija.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.47) {
                    if !c.motion.isReady { c.backdrops.forEach { $0.setVideoBand(nil) } }
                }
            }
        }).store(in: &cancellables)
        motion.onBand = { [weak self] band in self?.backdrops.forEach { $0.setVideoBand(band) } }

        ui.$showLyrics.removeDuplicates().sink(receiveValue: later { c in
            c.loadLyricsIfNeeded()
            c.backdrops.forEach { $0.setDimmed(c.ui.showLyrics) }
            if c.ui.showLyrics, c.fullScreenActive { c.music.refresh() }
            c.updateSyncTimer()
        }).store(in: &cancellables)

        ui.$isFull.removeDuplicates().sink(receiveValue: later { $0.fullScreenChanged() }).store(in: &cancellables)
    }

    private static func targetScreen() -> NSScreen? {
        NSScreen.widgetScreen
    }

    private func locked() {
        guard !isLocked else { return }
        isLocked = true
        // Sin App Nap mientras está bloqueado: los avisos y temporizadores llegan a tiempo.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical], reason: "Reproductor en la pantalla de bloqueo")
        music.refresh()
        music.extras.refresh()
        loadArt()
        still = nil          // vuelve a preparar portada, franja y fondo para esta pantalla
        refreshStill()
        motion.set(url: art.motion)   // se prepara antes de abrir la pantalla completa
        update()
    }

    private func unlocked() {
        guard isLocked else { return }
        isLocked = false
        update()
        motion.set(url: nil)
        // Suelta las imágenes grandes del bloqueo (se vuelven a abrir del disco al bloquear).
        art.purge(); artKey = ""
        still = nil; stillBand = nil
        unlockPoll?.invalidate(); unlockPoll = nil
        Backdrop.ciContext.clearCaches()
        Memory.giveBack(after: 3)
        if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
    }

    /// Con la pantalla apagada no hay nada que ver: se paran el video, las consultas y el
    /// temporizador. Al encenderse, todo sigue donde debe.
    private func displayChanged(asleep: Bool) {
        guard displayAsleep != asleep else { return }
        displayAsleep = asleep
        guard isLocked, !windows.isEmpty else { return }
        if asleep {
            unlockPoll?.invalidate(); unlockPoll = nil
        } else {
            startUnlockPoll()
            music.refresh(); music.extras.refresh()
        }
        motion.setPlaying(!asleep && ui.isFull)
        updateSyncTimer()
    }

    /// El aviso "screenIsUnlocked" puede llegar un instante después de que macOS ya quitó la
    /// pantalla de bloqueo. El estado de la sesión cambia antes: se consulta 12 veces por segundo
    /// (es una lectura barata) y en cuanto deja de estar bloqueada se quita el reproductor.
    private func startUnlockPoll() {
        unlockPoll?.invalidate()
        let t = Timer(timeInterval: 1.0 / 12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let dict = CGSessionCopyCurrentDictionary() as? [String: Any]
                let lockedNow = (dict?["CGSSessionScreenIsLocked"] as? Bool) ?? false
                if lockedNow { self.sawLockedSession = true }
                else if self.sawLockedSession { self.unlocked() }
            }
        }
        t.tolerance = 0.02
        RunLoop.main.add(t, forMode: .common)
        unlockPoll = t
    }

    func update() {
        let shouldShow = isLocked && Self.isEnabled && music.hasTrack && SkyLightSpace.shared.isAvailable
        if shouldShow, windows.isEmpty {
            show()
            sawLockedSession = false
            if !displayAsleep { startUnlockPoll() }
        } else if !shouldShow, !windows.isEmpty {
            unlockPoll?.invalidate(); unlockPoll = nil
            // Primero se quitan de la pantalla, sin animación y en esta misma pasada;
            // el resto (limpiar la interfaz, devolver el fondo) va después.
            let closing = windows
            NSAnimationContext.beginGrouping()
            NSAnimationContext.current.duration = 0
            for w in closing { w.alphaValue = 0; w.orderOut(nil) }
            NSAnimationContext.endGrouping()
            CATransaction.flush()
            windows = []
            backdrops = []
            setFullScreenActive(false)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    for w in closing { w.contentView = nil; w.close() }
                    guard let self else { return }
                    self.ui.reset()
                    WallpaperSwap.restoreIfNeeded(keeping: [self.wallpaperURL].compactMap { $0 })
                }
            }
        }
    }

    /// Llamar al cerrar la app.
    func shutdown() {
        WallpaperSwap.restoreIfNeeded(wait: true)
    }

    private func show() {
        guard let screen = Self.targetScreen() else { return }
        self.screen = screen
        let size = screen.frame.size
        let scale = screen.backingScaleFactor
        let assets = BackdropAssets.get(size)
        let (mask, shade, dim) = (assets.mask, assets.shade, assets.dim)
        let regions = Backdrop.regions(in: size)
        motion.screenSize = size
        if let still, stillBand == nil { stillBand = Backdrop.blurBand(still, screen: size) }

        func makeWindow(_ region: CGRect, interactive: Bool) -> (LockScreenWindow, BackdropView) {
            let frame = region.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
            let w = LockScreenWindow(contentRect: frame, styleMask: [.borderless, .fullSizeContentView],
                                     backing: .buffered, defer: false)
            w.acceptsKey = interactive
            w.isReleasedWhenClosed = false
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.isMovable = false
            w.animationBehavior = .none          // aparece y se va al instante, sin el fundido de macOS
            w.ignoresMouseEvents = !interactive
            w.canBecomeVisibleWithoutLogin = true
            w.collectionBehavior = [.fullScreenAuxiliary, .stationary, .canJoinAllSpaces, .ignoresCycle]
            w.level = NSWindow.Level(rawValue: Int(Int32.max - 2))
            let backdrop = BackdropView(region: region, screen: size, scale: scale, player: motion.player,
                                        mask: mask, shade: shade, dim: dim)
            backdrop.setStill(still, band: stillBand, background: .black, animated: false)
            backdrop.setVideoVisible(motion.isReady)
            backdrop.setDimmed(ui.showLyrics)
            return (w, backdrop)
        }

        // Principal: el fondo y, encima, la interfaz en SwiftUI.
        let (main, mainBackdrop) = makeWindow(regions.main, interactive: true)
        let container = NSView(frame: CGRect(origin: .zero, size: regions.main.size))
        mainBackdrop.frame = container.bounds
        mainBackdrop.autoresizingMask = [.width, .height]
        container.addSubview(mainBackdrop)
        let host = LockHost(rootView: LockRootView(
            music: music, lyrics: lyrics, art: art, ui: ui, motion: motion, screenSize: size
        ))
        host.sizingOptions = []
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        main.contentView = container

        // Las de abajo: solo fondo, y los clics las atraviesan.
        let (left, leftBackdrop) = makeWindow(regions.left, interactive: false)
        left.contentView = leftBackdrop
        let (right, rightBackdrop) = makeWindow(regions.right, interactive: false)
        right.contentView = rightBackdrop

        windows = [main, left, right]
        backdrops = [mainBackdrop, leftBackdrop, rightBackdrop]
        // Pantalla completa es la vista por defecto (o la pequeña, si el usuario la dejó así):
        // el fondo, el video y el fondo de pantalla se ponen ya, sin esperar a un cambio.
        fullScreenChanged()
        for w in windows {
            w.setFrame(w.frame, display: true)
            SkyLightSpace.shared.adopt(w)
            w.orderFrontRegardless()
        }
        refreshStill()
    }

    private func loadArt() {
        guard isLocked, music.hasTrack else { return }
        let artist = music.albumArtist.isEmpty ? music.artist : music.albumArtist
        artKey = AlbumArtModel.key(artist: artist, album: music.album, title: music.title)
        art.load(artist: artist, album: music.album, title: music.title)
    }

    private func loadLyricsIfNeeded() {
        guard ui.showLyrics, music.hasTrack else { return }
        lyrics.load(title: music.title, artist: music.artist, album: music.album,
                    duration: music.duration) { [music] in music.embeddedLyrics() }
    }

    // MARK: Portada fija y fondo de pantalla

    /// Elige la mejor portada fija de la canción actual: la de la animación, la grande o la de
    /// Música. Mientras no hay ninguna de la canción nueva se queda la anterior (nunca negro).
    ///
    /// La imagen nueva, su franja desenfocada y el fondo de pantalla se preparan juntos en segundo
    /// plano, y las ventanas cambian en el mismo momento en que se pone el fondo: así la zona de la
    /// contraseña y el resto de la pantalla pasan a la canción nueva a la vez.
    private func refreshStill() {
        var source: CGImage?
        var known = false
        if !artKey.isEmpty, art.resultKey == artKey,
           let best = art.motionStill ?? art.hiRes?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            source = best; known = true
        }
        if !known, music.hasTrack, music.artworkTrack == music.trackKey {
            source = music.artwork?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            known = true
        }
        guard known, source !== still else { return }
        still = source

        renderGeneration += 1
        let generation = renderGeneration
        guard let source else {
            stillBand = nil
            backdrops.forEach { $0.setStill(nil, band: nil, background: .black, animated: ui.isFull) }
            wallpaperURL = nil
            return
        }
        // Desbloqueado no hace falta preparar nada (se prepara al bloquear).
        guard isLocked, let screen = screen ?? Self.targetScreen() else { stillBand = nil; wallpaperURL = nil; return }
        self.screen = screen
        let size = screen.frame.size, scale = screen.backingScaleFactor
        let wantsWallpaper = WallpaperSwap.isEnabled
        nonisolated(unsafe) let img = source
        DispatchQueue.global(qos: .userInitiated).async {
            let band = Backdrop.blurBand(img, screen: size)
            nonisolated(unsafe) let b = band
            let commit: @Sendable (URL?) -> Void = { url in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { [weak self] in
                        guard let self, generation == self.renderGeneration else { return }
                        self.stillBand = b
                        self.backdrops.forEach { $0.setStill(img, band: b, background: .black, animated: self.ui.isFull) }
                        self.wallpaperURL = url
                        if self.ui.isFull, self.isLocked { self.applyWallpaper() }
                    }
                }
            }
            guard wantsWallpaper,
                  let composite = Backdrop.composite(still: img, band: band, background: .black, screen: size, scale: scale) else {
                commit(nil); return
            }
            WallpaperSwap.prepare(composite, completion: commit)
        }
    }

    private func applyWallpaper() {
        guard let wallpaperURL, let screen else { return }
        WallpaperSwap.apply(wallpaperURL, screenID: WallpaperSwap.screenID(screen))
    }

    // MARK: Pantalla completa

    private func fullScreenChanged() {
        let full = ui.isFull && !windows.isEmpty
        setFullScreenActive(full)
        backdrops.forEach { $0.setVisible(full) }
        motion.setPlaying(full && !displayAsleep)
        if full {
            applyWallpaper()
        } else {
            WallpaperSwap.restoreIfNeeded(keeping: [wallpaperURL].compactMap { $0 })
        }
    }

    private func setFullScreenActive(_ active: Bool) {
        if active {
            if awakeAssertion == 0 {
                IOPMAssertionCreateWithName(
                    kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                    IOPMAssertionLevel(kIOPMAssertionLevelOn),
                    "NotchWidgets: reproductor en pantalla completa" as CFString,
                    &awakeAssertion)
            }
        } else {
            if awakeAssertion != 0 {
                IOPMAssertionRelease(awakeAssertion)
                awakeAssertion = 0
            }
        }
        fullScreenActive = active
        updateSyncTimer()
    }
    private var fullScreenActive = false

    /// Corrige el avance cada pocos segundos para que la letra no se desfase; sin letra a la vista
    /// basta con menos (Música avisa sola de los cambios de canción y las pausas).
    private func updateSyncTimer() {
        let interval: Double? = fullScreenActive && !displayAsleep ? (ui.showLyrics ? 4 : 12) : nil
        guard interval != syncTimer?.timeInterval else { return }
        syncTimer?.invalidate(); syncTimer = nil
        guard let interval else { return }
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.music.refresh(); self?.music.extras.refresh() }
        }
        t.tolerance = interval * 0.1
        RunLoop.main.add(t, forMode: .common)
        syncTimer = t
    }
}

// MARK: - Vista raíz

struct LockRootView: View {
    @ObservedObject var music: MusicModel
    @ObservedObject var lyrics: LyricsModel
    @ObservedObject var art: AlbumArtModel
    @ObservedObject var ui: LockUIState
    let motion: MotionPlayer
    /// Tamaño de la pantalla completa (la ventana es más baja: le falta la franja de la contraseña).
    let screenSize: CGSize

    static let spring = Animation.spring(response: 0.45, dampingFraction: 0.9)

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                if ui.isFull {
                    // El fondo lo dibujan las capas de debajo. Tocar la portada lleva al reproductor
                    // pequeño (un toque suelto en el fondo no cambia la preferencia).
                    FullPlayerView(music: music, lyrics: lyrics, art: art, ui: ui, motion: motion, size: geo.size)
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                } else {
                    // Mismo lugar que antes: centrado, un poco por debajo de la mitad de la pantalla.
                    LockMusicView(music: music, ui: ui)
                        .padding(.top, max(0, screenSize.height / 2 + 30 - LockMusicView.size.height / 2))
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            .clipped()
        }
        .animation(Self.spring, value: ui.isFull)
        .animation(Self.spring, value: ui.showLyrics)
        .animation(.spring(response: 0.28, dampingFraction: 0.88), value: ui.menu)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
    }
}

// MARK: - Piezas comunes

struct ArtworkView: View {
    @ObservedObject var music: MusicModel
    var cornerRadius: CGFloat = 18

    var body: some View {
        GeometryReader { geo in
            CoverImage(music: music) { ArtPlaceholder(symbolSize: geo.size.width * 0.32) }
                .frame(width: geo.size.width, height: geo.size.height)
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

struct TransportButtons: View {
    @ObservedObject var music: MusicModel
    var spacing: CGFloat = 34
    var playSize: CGFloat = 34
    var sideSize: CGFloat = 22

    var body: some View {
        HStack(spacing: spacing) {
            Button { music.previous() } label: { Image(systemName: "backward.fill").font(.system(size: sideSize)) }
                .help("Anterior")
            Button { music.playPause() } label: {
                Image(systemName: music.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: playSize))
                    .contentTransition(.symbolEffect(.replace.downUp))
                    .frame(width: playSize + 6)
            }
            .help(music.isPlaying ? "Pausar" : "Reproducir")
            Button { music.next() } label: { Image(systemName: "forward.fill").font(.system(size: sideSize)) }
                .help("Siguiente")
        }
        .buttonStyle(PressStyle())
        .contentShape(Rectangle())
    }
}

// MARK: - Tarjeta compacta

/// Reproductor pequeño: la portada llena el lado izquierdo, de borde a borde, y se funde con el
/// color de la canción. Tocarla abre el reproductor grande.
struct LockMusicView: View {
    static let size = CGSize(width: 470, height: 208)
    @ObservedObject var music: MusicModel
    @ObservedObject var ui: LockUIState

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
        HStack(spacing: 0) {
            Button { ui.expand() } label: {
                ArtworkView(music: music, cornerRadius: 0)
                    .frame(width: Self.size.height, height: Self.size.height)
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0.86), .init(color: .clear, location: 1)],
                                         startPoint: .leading, endPoint: .trailing))
            }
            .buttonStyle(.plain)
            .help("Abrir en pantalla completa")

            VStack(alignment: .leading, spacing: 0) {
                Text(music.title)
                    .font(.system(size: 21, weight: .bold))
                Text(music.artist)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.top, 3)
                Text(music.album)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(.top, 2)
                Spacer(minLength: 0)
                SeekBar(music: music, barHeight: 7, trackOpacity: 0.28, labelSize: 12, labelOpacity: 0.75, inline: true)
                Spacer(minLength: 0)
                TransportButtons(music: music, spacing: 38, playSize: 29, sideSize: 22)
                    .frame(maxWidth: .infinity)
            }
            .lineLimit(1)
            .padding(.vertical, 22)
            .padding(.leading, 6)
            .padding(.trailing, 24)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background { backdrop }
        .clipShape(shape)
        .liquidGlass(in: shape, clear: false, dim: 0.1)
    }

    /// El color de la portada, algo translúcido para que se note el cristal.
    private var backdrop: some View {
        ZStack {
            if let blur = music.artworkBlur {
                // Desenfocada de antemano (ver MusicModel.artworkBlur): no cuesta GPU.
                Image(nsImage: blur).resizable().interpolation(.medium).aspectRatio(contentMode: .fill)
                    .scaleEffect(1.6)
                    .overlay(Color.black.opacity(0.3))
                    .opacity(0.72)
                    .id(music.artworkID)
                    .transition(.opacity)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipped()
        .animation(.easeInOut(duration: 0.35), value: music.artworkID)
    }
}

// MARK: - Pantalla completa (estilo iOS 26)

struct FullPlayerView: View {
    @ObservedObject var music: MusicModel
    @ObservedObject var lyrics: LyricsModel
    @ObservedObject var art: AlbumArtModel
    @ObservedObject var ui: LockUIState
    let motion: MotionPlayer
    let size: CGSize

    private let headerHeight: CGFloat = 146
    private let panelHeight: CGFloat = 208

    private var available: CGFloat { max(160, size.height - headerHeight - panelHeight - 34) }
    /// La portada: la misma vista sola (centrada sobre los controles) y con la letra (a la izquierda),
    /// así al abrir o cerrar la letra se desliza en vez de cambiar de golpe.
    private var cover: CGFloat { min(available, 340) }
    /// Sin letra, el panel es un poco más ancho que la portada (como en el iPad).
    private var panelWidth: CGFloat { ui.showLyrics ? 600 : min(600, max(490, cover * 1.32)) }

    var body: some View {
        VStack(spacing: 0) {
            ClockHeader()
                .frame(height: headerHeight)
                .allowsHitTesting(false)

            HStack(alignment: .center, spacing: ui.showLyrics ? 56 : 0) {
                Button { ui.collapse() } label: {
                    SmallCover(music: music, art: art, motion: motion)
                        .frame(width: cover, height: cover)
                        .shadow(color: .black.opacity(0.45), radius: 26, y: 12)
                }
                .buttonStyle(.plain)
                .help("Hacer pequeño")

                if ui.showLyrics {
                    LyricsColumn(music: music, lyrics: lyrics)
                        .frame(width: min(560, size.width * 0.42), height: available)
                        .transition(.opacity.combined(with: .offset(x: 40)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            ControlsPanel(music: music, extras: music.extras, ui: ui)
                .frame(width: panelWidth)
                .overlay(alignment: .topTrailing) {
                    // Un punto en la esquina del panel: el menú crece hacia arriba desde ahí.
                    Color.clear.frame(width: 1, height: 1)
                        .overlay(alignment: .bottomTrailing) {
                            if ui.menu != nil {
                                PlayerMenu(music: music, extras: music.extras, ui: ui)
                                    .fixedSize()
                                    .padding(.bottom, 8)
                                    .transition(.scale(scale: 0.9, anchor: .bottomTrailing).combined(with: .opacity))
                            }
                        }
                }
                .padding(.bottom, 14)
        }
        .frame(width: size.width, height: size.height)
        .background {
            // Tocar fuera del menú lo cierra.
            if ui.menu != nil { Color.black.opacity(0.001).onTapGesture { ui.menu = nil } }
        }
    }
}

/// Portada pequeña junto a la letra: la imagen fija y, encima, el mismo video del fondo.
struct SmallCover: View {
    @ObservedObject var music: MusicModel
    @ObservedObject var art: AlbumArtModel
    let motion: MotionPlayer

    var body: some View {
        ZStack {
            Group {
                if let still = art.motionStill {
                    Image(decorative: still, scale: 1).resizable().aspectRatio(contentMode: .fill)
                } else if let hi = art.hiRes {
                    Image(nsImage: hi).resizable().aspectRatio(contentMode: .fill)
                } else {
                    ArtworkView(music: music, cornerRadius: 0)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            if art.motion != nil {
                MotionArtworkView(motion: motion, cornerRadius: 22)
            }
        }
    }
}

/// Fecha y hora grandes (tapamos el reloj del sistema, así que dibujamos el nuestro).
struct ClockHeader: View {
    var body: some View {
        TimelineView(.everyMinute) { ctx in
            VStack(spacing: 0) {
                Text(ctx.date, format: .dateTime.weekday(.wide).day().month(.wide))
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                Text(ctx.date, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
                    .font(.system(size: 92, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.92))
            }
            .padding(.top, 22)
            .shadow(color: .black.opacity(0.25), radius: 10)
        }
    }
}

/// Controles en Liquid Glass, todos dentro del mismo panel: la canción con letra, favorita y más
/// opciones; el avance; aleatorio, anterior, pausa, siguiente y repetir; y el volumen.
struct ControlsPanel: View {
    @ObservedObject var music: MusicModel
    @ObservedObject var extras: MusicExtras
    @ObservedObject var ui: LockUIState

    var body: some View {
        VStack(spacing: 11) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(music.title)
                        .font(.system(size: 18, weight: .bold))
                    Text(extras.message ?? (music.album.isEmpty ? music.artist : "\(music.artist) — \(music.album)"))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                        .contentTransition(.opacity)
                        .animation(.easeInOut(duration: 0.2), value: extras.message)
                }
                .lineLimit(1)
                Spacer(minLength: 8)
                RoundIcon(symbol: ui.showLyrics ? "quote.bubble.fill" : "quote.bubble", on: ui.showLyrics, help: "Letra") {
                    ui.menu = nil; ui.showLyrics.toggle()
                }
                RoundIcon(symbol: extras.favorited ? "star.fill" : "star", on: extras.favorited,
                          help: extras.favorited ? "Quitar de Favoritos" : "Agregar a Favoritos") { extras.toggleFavorite() }
                RoundIcon(symbol: "ellipsis", on: ui.menu != nil, help: "Más opciones") {
                    ui.menu = ui.menu == nil ? .main : nil
                }
            }
            SeekBar(music: music, barHeight: 6)
            HStack(spacing: 0) {
                mode("shuffle", on: extras.shuffle, help: "Aleatorio") { extras.toggleShuffle() }
                Spacer()
                TransportButtons(music: music, spacing: 44, playSize: 32, sideSize: 24)
                Spacer()
                mode(extras.repeatMode == .one ? "repeat.1" : "repeat", on: extras.repeatMode != .off,
                     help: extras.repeatMode == .off ? "Repetir" : extras.repeatMode == .all ? "Repitiendo todo" : "Repitiendo esta canción") {
                    extras.cycleRepeat()
                }
            }
            .frame(height: 38)
            HStack(spacing: 10) {
                Image(systemName: "speaker.fill")
                VolumeSlider(extras: extras)
                Image(systemName: "speaker.wave.3.fill")
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.white.opacity(0.6))
        }
        .shadow(color: .black.opacity(0.25), radius: 6)
        .padding(.horizontal, 24)
        .padding(.vertical, 17)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 34, style: .continuous), dim: 0.22)
    }

    private func mode(_ symbol: String, on: Bool, help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(.white.opacity(on ? 1 : 0.5))
                .frame(width: 34, height: 34)
                // Un punto debajo cuando está activo, como en Música.
                .overlay(alignment: .bottom) { Circle().frame(width: 4, height: 4).opacity(on ? 1 : 0) }
        }
        .buttonStyle(PressStyle(scale: 0.88))
        .help(help)
    }
}

/// Botón redondo pequeño dentro del panel.
struct RoundIcon: View {
    let symbol: String
    let on: Bool
    let help: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 32, height: 32)
                .background(Circle().fill(.white.opacity(on ? 0.3 : 0.12)))
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle(scale: 0.9))
        .help(help)
    }
}

struct VolumeSlider: View {
    @ObservedObject var extras: MusicExtras
    @GestureState private var dragging = false
    var body: some View {
        GeometryReader { g in
            let w = max(g.size.width, 1)
            Capsule().fill(.white.opacity(0.25))
                .overlay(alignment: .leading) {
                    Rectangle().fill(.white.opacity(0.9)).frame(width: w * extras.volume)
                }
                .clipShape(Capsule())
                .frame(height: dragging ? 9 : 5)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .updating($dragging) { _, s, _ in s = true }
                    .onChanged { extras.setVolume($0.location.x / w) }
                    .onEnded { extras.setVolume($0.location.x / w) })
                .animation(.easeOut(duration: 0.15), value: dragging)
        }
        .frame(height: 16)
        .help("Volumen de Música")
    }
}

/// Menú «•••» con lo que Apple Music permite a otras apps.
struct PlayerMenu: View {
    @ObservedObject var music: MusicModel
    @ObservedObject var extras: MusicExtras
    @ObservedObject var ui: LockUIState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch ui.menu {
            case .playlists:
                back("Agregar a playlist")
                if extras.playlists.isEmpty {
                    Text("No encontré playlists").foregroundStyle(.white.opacity(0.6)).padding(.horizontal, 14).frame(height: 30)
                } else {
                    let rows = CGFloat(min(extras.playlists.count, 7))
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(extras.playlists.enumerated()), id: \.offset) { _, name in
                                row(name, "music.note.list") { extras.add(toPlaylist: name); ui.menu = nil }
                            }
                        }
                    }
                    .frame(height: rows * 30)
                }
            case .airplay:
                back("Reproducir en")
                ForEach(Array(extras.airplay.enumerated()), id: \.offset) { _, d in
                    row(d.name, d.on ? "checkmark" : "hifispeaker") { extras.play(on: d.name); ui.menu = nil }
                }
            default:
                row("Agregar a la biblioteca", "plus") { extras.addToLibrary(); ui.menu = nil }
                row("Agregar a playlist", "music.note.list", more: true) { extras.loadPlaylists(); ui.menu = .playlists }
                line
                row(extras.favorited ? "Quitar de Favoritos" : "Agregar a Favoritos", extras.favorited ? "star.slash" : "star") {
                    extras.toggleFavorite(); ui.menu = nil
                }
                row(extras.disliked ? "Dejar de sugerir menos" : "Sugerir menos", "hand.thumbsdown") {
                    extras.toggleDislike(); ui.menu = nil
                }
                line
                row("Reproducir en", "airplayaudio", more: true) { extras.loadAirPlay(); ui.menu = .airplay }
                row("Ir al álbum al desbloquear", "square.stack") { music.openInMusic(); ui.menu = nil }
            }
        }
        .font(.system(size: 13, weight: .medium))
        .padding(.vertical, 7)
        .frame(width: 250)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous), clear: false, dim: 0.35)
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
    }

    private var line: some View {
        Rectangle().fill(.white.opacity(0.14)).frame(height: 1).padding(.horizontal, 14).padding(.vertical, 5)
    }

    private func back(_ title: String) -> some View {
        VStack(spacing: 0) {
            Button { ui.menu = .main } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.left").font(.system(size: 11, weight: .bold))
                    Text(title).fontWeight(.bold)
                    Spacer()
                }
                .padding(.horizontal, 14).frame(height: 30).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            line
        }
    }

    private func row(_ text: String, _ symbol: String, more: Bool = false, _ action: @escaping () -> Void) -> some View {
        MenuRow(text: text, symbol: symbol, more: more, action: action)
    }
}

private struct MenuRow: View {
    let text: String, symbol: String, more: Bool
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).frame(width: 18)
                Text(text).lineLimit(1)
                Spacer(minLength: 0)
                if more { Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).opacity(0.6) }
            }
            .padding(.horizontal, 8).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(hover ? 0.16 : 0)))
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

// MARK: - Letra

struct LyricsColumn: View {
    @ObservedObject var music: MusicModel
    @ObservedObject var lyrics: LyricsModel

    var body: some View {
        Group {
            switch lyrics.status {
            case .idle, .loading:
                message(icon: "text.quote", text: "Buscando la letra…")
            case .notFound:
                message(icon: "text.badge.xmark", text: "No encontré la letra de esta canción")
            case .loaded:
                TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
                    LyricsScroller(music: music, lyrics: lyrics,
                                   current: lyrics.currentIndex(at: music.position(at: ctx.date)))
                }
            }
        }
        .mask(
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.12),
                .init(color: .black, location: 0.88),
                .init(color: .clear, location: 1),
            ], startPoint: .top, endPoint: .bottom)
        )
    }

    private func message(icon: String, text: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 30))
            Text(text).font(.system(size: 18, weight: .semibold))
        }
        .foregroundStyle(.white.opacity(0.6))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct LyricsScroller: View {
    @ObservedObject var music: MusicModel
    @ObservedObject var lyrics: LyricsModel
    let current: Int?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(lyrics.lines) { line in
                        Text(line.text.isEmpty ? "♪" : line.text)
                            .font(.system(size: 28, weight: .bold))
                            .foregroundStyle(.white.opacity(opacity(for: line)))
                            .scaleEffect(line.id == current ? 1.0 : 0.97, anchor: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture { if let t = line.time { music.seek(to: t) } }
                            .id(line.id)
                    }
                }
                .padding(.vertical, 140)
                .animation(.easeOut(duration: 0.3), value: current)
            }
            .onAppear { if let current { proxy.scrollTo(current, anchor: .center) } }
            .onChange(of: current) { _, new in
                guard let new else { return }
                withAnimation(.easeInOut(duration: 0.5)) { proxy.scrollTo(new, anchor: .center) }
            }
        }
    }

    private func opacity(for line: LyricLine) -> Double {
        guard lyrics.isSynced, let current else { return lyrics.isSynced ? 0.4 : 0.85 }
        return line.id == current ? 1 : 0.38
    }
}
