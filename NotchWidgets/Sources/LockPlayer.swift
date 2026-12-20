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

    /// El usuario minimiza: se recuerda para la próxima vez que se bloquee.
    func collapse() { showLyrics = false; isFull = false; UserDefaults.standard.set(false, forKey: Self.prefersFullKey) }
    /// El usuario agranda: se recuerda.
    func expand() { isFull = true; UserDefaults.standard.set(true, forKey: Self.prefersFullKey) }
    /// Al quitar el reproductor (desbloqueo): sin letra y como lo dejó el usuario.
    func reset() { showLyrics = false; isFull = Self.prefersFull }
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
            .sink(receiveValue: later { $0.loadArt(); $0.loadLyricsIfNeeded() }).store(in: &cancellables)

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
        }).store(in: &cancellables)

        ui.$isFull.removeDuplicates().sink(receiveValue: later { $0.fullScreenChanged() }).store(in: &cancellables)
    }

    private static func targetScreen() -> NSScreen? {
        NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main
    }

    private func locked() {
        guard !isLocked else { return }
        isLocked = true
        // Sin App Nap mientras está bloqueado: los avisos y temporizadores llegan a tiempo.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical], reason: "Reproductor en la pantalla de bloqueo")
        music.refresh()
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
        if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
    }

    /// El aviso "screenIsUnlocked" puede llegar un instante después de que macOS ya quitó la
    /// pantalla de bloqueo. El estado de la sesión cambia antes: se consulta 12 veces por segundo
    /// (es una lectura barata) y en cuanto deja de estar bloqueada se quita el reproductor.
    private func startUnlockPoll() {
        unlockPoll?.invalidate()
        sawLockedSession = false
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
            startUnlockPoll()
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
        let host = NSHostingView(rootView: LockRootView(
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
        motion.setPlaying(full)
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
            // Corrige el avance cada pocos segundos para que la letra no se desfase.
            if syncTimer == nil {
                let t = Timer(timeInterval: 4, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.music.refresh() }
                }
                RunLoop.main.add(t, forMode: .common)
                syncTimer = t
            }
        } else {
            if awakeAssertion != 0 {
                IOPMAssertionRelease(awakeAssertion)
                awakeAssertion = 0
            }
            syncTimer?.invalidate()
            syncTimer = nil
        }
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
                    // El fondo lo dibujan las capas de debajo. Solo el botón de minimizar lleva al
                    // reproductor pequeño (un toque suelto en el fondo no cambia la preferencia).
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

struct ProgressRow: View {
    @ObservedObject var music: MusicModel
    var barHeight: CGFloat = 5

    var body: some View {
        SeekBar(music: music, barHeight: barHeight)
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
            Button { music.playPause() } label: {
                Image(systemName: music.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: playSize))
                    .contentTransition(.symbolEffect(.replace.downUp))
                    .frame(width: playSize + 6)
            }
            Button { music.next() } label: { Image(systemName: "forward.fill").font(.system(size: sideSize)) }
        }
        .buttonStyle(PressStyle())
        .contentShape(Rectangle())
    }
}

// MARK: - Tarjeta compacta

struct LockMusicView: View {
    static let size = CGSize(width: 600, height: 230)
    @ObservedObject var music: MusicModel
    @ObservedObject var ui: LockUIState

    var body: some View {
        ZStack {
            backdrop
            HStack(spacing: 22) {
                Button { ui.expand() } label: {
                    ArtworkView(music: music)
                        .frame(width: 170, height: 170)
                        .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
                }
                .buttonStyle(.plain)
                .help("Abrir en pantalla completa")

                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(music.title)
                            .font(.system(size: 21, weight: .bold))
                            .lineLimit(1)
                        Text(music.artist)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(1)
                        Text(music.album)
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.5))
                            .lineLimit(1)
                    }
                    ProgressRow(music: music)
                    TransportButtons(music: music)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(22)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(.white.opacity(0.15)))
    }

    /// Fondo: la portada muy desenfocada, como en el reproductor del iPhone.
    @ViewBuilder private var backdrop: some View {
        ZStack {
            Color.black.opacity(0.55)
            // Desenfocada de antemano (ver MusicModel.artworkBlur): un blur en vivo de este
            // tamaño costaba GPU en cada fotograma.
            Group {
                if let blur = music.artworkBlur {
                    ZStack {
                        Image(nsImage: blur)
                            .resizable()
                            .interpolation(.medium)
                            .aspectRatio(contentMode: .fill)
                            .opacity(0.8)
                        Color.black.opacity(0.3)
                    }
                } else {
                    Color(white: 0.16).opacity(0.6)
                }
            }
            .id(music.artworkID)
            .transition(.opacity)
        }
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

    private let headerHeight: CGFloat = 150
    private let panelHeight: CGFloat = 170

    private var available: CGFloat { max(160, size.height - headerHeight - panelHeight - 40) }
    /// La portada: la misma vista sola (centrada sobre los controles) y con la letra (a la izquierda),
    /// así al abrir o cerrar la letra se desliza en vez de cambiar de golpe.
    private var cover: CGFloat { min(available, 340) }
    /// Sin letra, el panel es un poco más ancho que la portada (como en el iPad).
    private var panelWidth: CGFloat { ui.showLyrics ? 600 : min(600, max(470, cover * 1.32)) }

    var body: some View {
        VStack(spacing: 0) {
            ClockHeader()
                .frame(height: headerHeight)
                .allowsHitTesting(false)

            HStack(alignment: .center, spacing: ui.showLyrics ? 56 : 0) {
                Button { ui.showLyrics.toggle() } label: {
                    SmallCover(music: music, art: art, motion: motion)
                        .frame(width: cover, height: cover)
                        .shadow(color: .black.opacity(0.45), radius: 26, y: 12)
                }
                .buttonStyle(.plain)
                .help(ui.showLyrics ? "Ocultar la letra" : "Mostrar la letra")

                if ui.showLyrics {
                    LyricsColumn(music: music, lyrics: lyrics)
                        .frame(width: min(560, size.width * 0.42), height: available)
                        .transition(.opacity.combined(with: .offset(x: 40)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            ControlsPanel(music: music, ui: ui)
                .frame(width: panelWidth)
                .padding(.bottom, 14)
        }
        .frame(width: size.width, height: size.height)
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

/// Panel de cristal con la canción, el progreso y los botones.
struct ControlsPanel: View {
    @ObservedObject var music: MusicModel
    @ObservedObject var ui: LockUIState

    var body: some View {
        VStack(spacing: 10) {
            VStack(spacing: 2) {
                Text(music.title)
                    .font(.system(size: 17, weight: .bold))
                    .lineLimit(1)
                Text(music.album.isEmpty ? music.artist : "\(music.artist) — \(music.album)")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
            }
            ProgressRow(music: music)
            HStack {
                Button { ui.showLyrics.toggle() } label: {
                    Image(systemName: ui.showLyrics ? "quote.bubble.fill" : "quote.bubble")
                        .font(.system(size: 19))
                        .frame(width: 36, height: 30)
                        .background(Circle().fill(.white.opacity(ui.showLyrics ? 0.22 : 0)))
                }
                .buttonStyle(.plain)
                .help("Letra")

                Spacer()
                TransportButtons(music: music, spacing: 44, playSize: 32, sideSize: 22)
                Spacer()

                Button { ui.collapse() } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 36, height: 30)
                }
                .buttonStyle(.plain)
                .help("Reproductor pequeño")
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(.black.opacity(0.28)))
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(.white.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(.white.opacity(0.16)))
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
