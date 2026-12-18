import AppKit
import SwiftUI
import Combine

// MARK: - SkyLight (API privada)

/// Puente mínimo a SkyLight, el framework privado del servidor de ventanas de macOS.
/// Crea un "espacio" con nivel 400 (el que usa el Centro de notificaciones sobre la
/// pantalla bloqueada) para que nuestras ventanas se vean encima de la pantalla de bloqueo.
/// Técnica tomada de github.com/Lakr233/SkyLightWindow (MIT). Al ser API privada,
/// una actualización de macOS puede romperla; en ese caso simplemente no se ve nada.
@MainActor
final class SkyLightSpace {
    static let shared = SkyLightSpace()

    private typealias MainConnectionID = @convention(c) () -> Int32
    private typealias SpaceCreate = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias SpaceSetAbsoluteLevel = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias ShowSpaces = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddWindows = @convention(c) (Int32, Int32, CFArray, Int32) -> Int32

    private var connection: Int32 = 0
    private var space: Int32 = 0
    private var addWindows: AddWindows?

    var isAvailable: Bool { addWindows != nil && space != 0 }

    private init() {
        guard let lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight", RTLD_NOW),
              let pMain = dlsym(lib, "SLSMainConnectionID"),
              let pCreate = dlsym(lib, "SLSSpaceCreate"),
              let pLevel = dlsym(lib, "SLSSpaceSetAbsoluteLevel"),
              let pShow = dlsym(lib, "SLSShowSpaces"),
              let pAdd = dlsym(lib, "SLSSpaceAddWindowsAndRemoveFromSpaces") else { return }

        connection = unsafeBitCast(pMain, to: MainConnectionID.self)()
        space = unsafeBitCast(pCreate, to: SpaceCreate.self)(connection, 1, 0)
        _ = unsafeBitCast(pLevel, to: SpaceSetAbsoluteLevel.self)(connection, space, 400)
        _ = unsafeBitCast(pShow, to: ShowSpaces.self)(connection, [space] as CFArray)
        addWindows = unsafeBitCast(pAdd, to: AddWindows.self)
    }

    func adopt(_ window: NSWindow) {
        _ = addWindows?(connection, space, [window.windowNumber] as CFArray, 7)
    }
}

// MARK: - Ventana en la pantalla de bloqueo

final class LockScreenWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Muestra el reproductor de Música cuando el Mac está bloqueado y suena algo.
@MainActor
final class LockScreenController {
    static let enabledKey = "lockScreenMusicEnabled"

    private let music: MusicModel
    private var window: LockScreenWindow?
    private var isLocked = false
    private var cancellables = Set<AnyCancellable>()

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    init(music: MusicModel) {
        self.music = music
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isLocked = true
                self?.music.refresh()
                self?.update()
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
    }

    func update() {
        let shouldShow = isLocked && Self.isEnabled && music.hasTrack && SkyLightSpace.shared.isAvailable
        if shouldShow, window == nil {
            show()
        } else if !shouldShow, let w = window {
            w.orderOut(nil)
            w.close()
            window = nil
        }
    }

    private func show() {
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else { return }
        let size = LockMusicView.size
        let frame = CGRect(
            x: screen.frame.midX - size.width / 2,
            y: screen.frame.midY - size.height / 2 - 30,
            width: size.width, height: size.height
        )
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
        let host = NSHostingView(rootView: LockMusicView(music: music))
        host.sizingOptions = []
        w.contentView = host
        w.setFrame(frame, display: true)
        SkyLightSpace.shared.adopt(w)
        w.orderFrontRegardless()
        window = w
    }
}

// MARK: - Vista del reproductor en la pantalla de bloqueo

struct LockMusicView: View {
    static let size = CGSize(width: 600, height: 230)
    @ObservedObject var music: MusicModel

    var body: some View {
        ZStack {
            backdrop
            HStack(spacing: 22) {
                artwork
                    .frame(width: 170, height: 170)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .shadow(color: .black.opacity(0.45), radius: 14, y: 6)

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

                    progress

                    HStack(spacing: 34) {
                        Button { music.previous() } label: { Image(systemName: "backward.fill") }
                        Button { music.playPause() } label: {
                            Image(systemName: music.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 34))
                                .frame(width: 40)
                        }
                        Button { music.next() } label: { Image(systemName: "forward.fill") }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 22))
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(22)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(.white.opacity(0.15)))
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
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

    @ViewBuilder private var artwork: some View {
        if let art = music.artwork {
            Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
        } else {
            ZStack {
                Color.white.opacity(0.12)
                Image(systemName: "music.note").font(.system(size: 54)).foregroundStyle(.white.opacity(0.8))
            }
        }
    }

    private var progress: some View {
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
                .frame(height: 5)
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

    private static func time(_ s: Double) -> String {
        let t = Int(s)
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}
