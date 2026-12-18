import AppKit
import SwiftUI
import Combine
import IOKit.pwr_mgt

// MARK: - Estado de la interfaz

@MainActor
final class LockUIState: ObservableObject {
    @Published var isFull = false       // reproductor a pantalla completa
    @Published var showLyrics = false   // letra junto a la portada (solo en pantalla completa)

    func collapse() { showLyrics = false; isFull = false }
}

enum LockLayout {
    /// Franja inferior que dejamos libre para la foto de usuario y la contraseña de macOS.
    static let bottomInset: CGFloat = 230
}

// MARK: - Ventana y controlador

final class LockScreenWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Muestra el reproductor de Música cuando el Mac está bloqueado y suena algo.
@MainActor
final class LockScreenController {
    static let enabledKey = "lockScreenMusicEnabled"

    private let music: MusicModel
    private let lyrics = LyricsModel()
    private let art = AlbumArtModel()
    private let ui = LockUIState()
    private var window: LockScreenWindow?
    private var screen: NSScreen?
    private var isLocked = false
    private var cancellables = Set<AnyCancellable>()
    private var awakeAssertion: IOPMAssertionID = 0
    private var syncTimer: Timer?
    private var wallpaperWork: DispatchWorkItem?

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    init(music: MusicModel) {
        self.music = music
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isLocked = true
                self.music.refresh()
                self.loadArt()
                self.update()
            }
        }
        dnc.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isLocked = false
                self?.update()
            }
        }
        // Si empieza o termina la música con el Mac bloqueado, aparece o desaparece.
        music.$title
            .map { !$0.isEmpty }
            .removeDuplicates()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.update() } }
            .store(in: &cancellables)

        // Cambio de canción: nueva portada, nueva letra y nuevo fondo.
        music.$title
            .removeDuplicates()
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.loadArt()
                    self?.loadLyricsIfNeeded()
                }
            }
            .store(in: &cancellables)

        ui.$showLyrics
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.loadLyricsIfNeeded()
                    self?.scheduleWallpaper()
                }
            }
            .store(in: &cancellables)

        // Cuando llega la portada grande, actualiza el fondo de pantalla.
        art.$hiRes
            .sink { [weak self] _ in DispatchQueue.main.async { self?.scheduleWallpaper() } }
            .store(in: &cancellables)

        // Pantalla completa: pantalla encendida, posición sincronizada y portada de fondo.
        ui.$isFull
            .removeDuplicates()
            .sink { [weak self] full in
                DispatchQueue.main.async {
                    self?.setFullScreenActive(full)
                    self?.scheduleWallpaper()
                }
            }
            .store(in: &cancellables)
    }

    func update() {
        let shouldShow = isLocked && Self.isEnabled && music.hasTrack && SkyLightSpace.shared.isAvailable
        if shouldShow, window == nil {
            show()
        } else if !shouldShow, let w = window {
            ui.collapse()
            w.orderOut(nil)
            w.close()
            window = nil
            WallpaperSwap.restoreIfNeeded()
        }
    }

    private func show() {
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else { return }
        self.screen = screen
        // Toda la pantalla menos la franja de la contraseña.
        let frame = CGRect(x: screen.frame.minX, y: screen.frame.minY + LockLayout.bottomInset,
                           width: screen.frame.width, height: screen.frame.height - LockLayout.bottomInset)
        let w = LockScreenWindow(contentRect: frame, styleMask: [.borderless, .fullSizeContentView],
                                 backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.isMovable = false
        w.canBecomeVisibleWithoutLogin = true
        w.collectionBehavior = [.fullScreenAuxiliary, .stationary, .canJoinAllSpaces, .ignoresCycle]
        w.level = NSWindow.Level(rawValue: Int(Int32.max - 2))
        let host = NSHostingView(rootView: LockRootView(
            music: music, lyrics: lyrics, art: art, ui: ui,
            screenSize: screen.frame.size
        ))
        host.sizingOptions = []
        w.contentView = host
        w.setFrame(frame, display: true)
        SkyLightSpace.shared.adopt(w)
        w.orderFrontRegardless()
        window = w
    }

    private func loadArt() {
        guard isLocked, music.hasTrack else { return }
        art.load(artist: music.artist, album: music.album, title: music.title)
    }

    private func loadLyricsIfNeeded() {
        guard ui.showLyrics, music.hasTrack else { return }
        lyrics.load(title: music.title, artist: music.artist, album: music.album,
                    duration: music.duration) { [weak self] in self?.music.embeddedLyrics() }
    }

    /// Pone (o quita) la portada como fondo de pantalla, para que llegue detrás de la contraseña.
    private func scheduleWallpaper() {
        wallpaperWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.applyWallpaper() }
        }
        wallpaperWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func applyWallpaper() {
        guard isLocked, ui.isFull, window != nil, WallpaperSwap.isEnabled,
              let screen, let image = art.hiRes ?? music.artwork else {
            if !ui.isFull { WallpaperSwap.restoreIfNeeded() }
            return
        }
        let renderer = ImageRenderer(content:
            CoverBackdrop(image: image, size: screen.frame.size, dimmed: ui.showLyrics)
                .frame(width: screen.frame.width, height: screen.frame.height)
        )
        renderer.scale = screen.backingScaleFactor
        if let rendered = renderer.nsImage {
            WallpaperSwap.apply(rendered, on: screen)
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
            syncTimer?.invalidate()
            let t = Timer(timeInterval: 4, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.music.refresh() }
            }
            RunLoop.main.add(t, forMode: .common)
            syncTimer = t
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
    /// Tamaño de la pantalla completa (la ventana es más baja: le falta la franja de la contraseña).
    let screenSize: CGSize

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                if ui.isFull {
                    FullBackground(music: music, art: art, ui: ui,
                                   screenSize: screenSize, windowHeight: geo.size.height)
                        .transition(.opacity)
                    FullPlayerView(music: music, lyrics: lyrics, art: art, ui: ui, size: geo.size)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                } else {
                    // Mismo lugar que antes: centrado, un poco por debajo de la mitad de la pantalla.
                    LockMusicView(music: music, ui: ui)
                        .padding(.top, max(0, screenSize.height / 2 + 30 - LockMusicView.size.height / 2))
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            .clipped()
        }
        .animation(.spring(response: 0.5, dampingFraction: 0.86), value: ui.isFull)
        .animation(.spring(response: 0.5, dampingFraction: 0.86), value: ui.showLyrics)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
    }
}

// MARK: - Piezas comunes

struct ArtworkView: View {
    @ObservedObject var music: MusicModel
    var cornerRadius: CGFloat = 18

    var body: some View {
        Group {
            if let art = music.artwork {
                Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    LinearGradient(colors: [.pink.opacity(0.6), .purple.opacity(0.5)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note")
                        .resizable().aspectRatio(contentMode: .fit)
                        .padding(40)
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

struct ProgressRow: View {
    @ObservedObject var music: MusicModel
    var barHeight: CGFloat = 5

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let pos = music.position(at: ctx.date)
            VStack(spacing: 4) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.25))
                        Capsule().fill(.white)
                            .frame(width: music.duration > 0 ? geo.size.width * pos / music.duration : 0)
                    }
                }
                .frame(height: barHeight)
                HStack {
                    Text(Self.time(pos))
                    Spacer()
                    Text("-" + Self.time(max(0, music.duration - pos)))
                }
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.6))
            }
        }
    }

    static func time(_ s: Double) -> String {
        let t = Int(s)
        return String(format: "%d:%02d", t / 60, t % 60)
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
                    .frame(width: playSize + 6)
            }
            Button { music.next() } label: { Image(systemName: "forward.fill").font(.system(size: sideSize)) }
        }
        .buttonStyle(.plain)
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
                Button { ui.isFull = true } label: {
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
            if let art = music.artwork {
                Image(nsImage: art)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .blur(radius: 40)
                    .opacity(0.8)
                Color.black.opacity(0.3)
            } else {
                LinearGradient(colors: [.pink.opacity(0.45), .purple.opacity(0.35)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
    }
}

// MARK: - Pantalla completa (estilo iOS 26)

/// La portada a toda pantalla, con degradados oscuros arriba (para la hora) y abajo
/// (para los controles). Se dibuja con el tamaño de la pantalla entera: la misma imagen
/// se usa como fondo de pantalla, así que encaja sin costuras con la zona de la contraseña.
struct CoverBackdrop: View {
    let image: NSImage?
    let size: CGSize
    var dimmed = false

    var body: some View {
        ZStack {
            Color.black
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size.width, height: size.height)
                    .blur(radius: dimmed ? 60 : 0)
                    .scaleEffect(dimmed ? 1.15 : 1)
                    .clipped()
            }
            CoverGradients(dimmed: dimmed)
        }
        .frame(width: size.width, height: size.height)
    }
}

struct CoverGradients: View {
    var dimmed = false

    var body: some View {
        ZStack {
            LinearGradient(stops: [
                .init(color: .black.opacity(0.5), location: 0),
                .init(color: .black.opacity(0), location: 0.32),
                .init(color: .black.opacity(0), location: 0.55),
                .init(color: .black.opacity(0.6), location: 1),
            ], startPoint: .top, endPoint: .bottom)
            if dimmed { Color.black.opacity(0.38) }
        }
    }
}

struct FullBackground: View {
    @ObservedObject var music: MusicModel
    @ObservedObject var art: AlbumArtModel
    @ObservedObject var ui: LockUIState
    let screenSize: CGSize
    let windowHeight: CGFloat

    var body: some View {
        ZStack(alignment: .top) {
            CoverBackdrop(image: art.hiRes ?? music.artwork, size: screenSize, dimmed: ui.showLyrics)

            // Portada animada encima de la fija; se desvanece al llegar a la franja de la
            // contraseña, donde solo está el fondo de pantalla (fijo).
            if !ui.showLyrics, let motion = art.motionSquare ?? art.motionTall {
                LoopingVideoView(url: motion)
                    .frame(width: screenSize.width, height: screenSize.height)
                    .overlay(CoverGradients(dimmed: ui.showLyrics))
                    .mask(
                        VStack(spacing: 0) {
                            Color.black.frame(height: max(0, windowHeight - 160))
                            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                .frame(height: 160)
                            Color.clear
                        }
                    )
                    .transition(.opacity)
            }
        }
        .frame(width: screenSize.width, height: screenSize.height, alignment: .top)
        .mask(
            // Si no cambiamos el fondo de pantalla, que al menos se funda con el original.
            VStack(spacing: 0) {
                Color.black.frame(height: max(0, windowHeight - (WallpaperSwap.isEnabled ? 0 : 140)))
                if !WallpaperSwap.isEnabled {
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 140)
                }
                Color.clear
            }
        )
        .contentShape(Rectangle())
        .onTapGesture { ui.collapse() }   // tocar la portada vuelve al reproductor pequeño
        .animation(.easeInOut(duration: 0.6), value: art.motionSquare)
    }
}

struct FullPlayerView: View {
    @ObservedObject var music: MusicModel
    @ObservedObject var lyrics: LyricsModel
    @ObservedObject var art: AlbumArtModel
    @ObservedObject var ui: LockUIState
    let size: CGSize

    private let headerHeight: CGFloat = 150
    private let panelHeight: CGFloat = 170

    private var available: CGFloat { max(160, size.height - headerHeight - panelHeight - 40) }
    private var lyricsArt: CGFloat { min(available, 330) }

    var body: some View {
        VStack(spacing: 0) {
            ClockHeader()
                .frame(height: headerHeight)
                .allowsHitTesting(false)

            if ui.showLyrics {
                Spacer(minLength: 0)
                HStack(alignment: .center, spacing: 56) {
                    Button { ui.showLyrics = false } label: {
                        Group {
                            if let motion = art.motionSquare {
                                LoopingVideoView(url: motion)
                            } else {
                                ArtworkView(music: music, cornerRadius: 0)
                            }
                        }
                        .frame(width: lyricsArt, height: lyricsArt)
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .shadow(color: .black.opacity(0.5), radius: 30, y: 14)
                    }
                    .buttonStyle(.plain)
                    .help("Ocultar la letra")

                    LyricsColumn(music: music, lyrics: lyrics)
                        .frame(width: min(560, size.width * 0.42), height: available)
                }
                .transition(.opacity)
                Spacer(minLength: 0)
            } else {
                // La portada es el fondo: deja el centro libre (tocarlo vuelve al reproductor pequeño).
                Spacer(minLength: 0).allowsHitTesting(false)
            }

            ControlsPanel(music: music, ui: ui)
                .frame(width: 600)
                .padding(.bottom, 14)
        }
        .frame(width: size.width, height: size.height)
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
