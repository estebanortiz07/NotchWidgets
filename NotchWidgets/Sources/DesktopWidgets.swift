import AppKit
import Combine
import WidgetKit

/// Enlace con los widgets de escritorio: les deja la canción, la portada y la nota en la carpeta
/// compartida, les avisa cuando algo cambia y ejecuta lo que piden sus botones.
@MainActor
final class DesktopWidgets {
    private let music: MusicModel
    private var cancellables = Set<AnyCancellable>()
    private var observers: [ImmediateObserver] = []
    private var sent: Shared.Track?
    private var sentNote: String?
    /// Los números de portada empiezan de cero en cada arranque: esto los hace únicos.
    private let artBase = Int(Date().timeIntervalSince1970) * 1000
    private var writtenArt = -1

    init(music: MusicModel) {
        self.music = music
        guard Shared.folder != nil else { Shared.log.notice("app: sin carpeta compartida"); return }

        // Avisa antes de cambiar: se lee un instante después, y varios cambios seguidos cuentan como uno.
        music.objectWillChange
            .debounce(for: .milliseconds(120), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.publishTrack() } }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .debounce(for: .milliseconds(700), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.publishNote() } }
            .store(in: &cancellables)

        for c in Shared.Command.allCases {
            observers.append(ImmediateObserver(c.notification.rawValue) { [weak self] _ in
                Shared.log.notice("app: orden del widget: \(c.rawValue, privacy: .public)")
                guard let music = self?.music else { return }
                AutomationRelay.tryNow(music)
                switch c {
                case .playPause: music.playPause()
                case .next: music.next()
                case .previous: music.previous()
                }
            })
        }
        sentNote = Shared.readNote()
        publishNote()
        publishTrack()
        // Datos nuevos tras actualizar la app.
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func publishTrack() {
        var t = Shared.Track()
        if music.hasTrack {
            t.title = music.title; t.artist = music.artist; t.album = music.album
            t.isPlaying = music.isPlaying; t.duration = music.duration
            t.date = Date(); t.position = music.position(at: t.date)
            t.artID = music.artwork == nil ? 0 : artBase + music.artworkID
        }
        if let s = sent {
            // Solo si se ve distinto: otra canción, pausa, portada o un salto en la barra.
            let expected = s.position + (s.isPlaying ? t.date.timeIntervalSince(s.date) : 0)
            if s.title == t.title, s.artist == t.artist, s.isPlaying == t.isPlaying, s.artID == t.artID,
               abs(s.duration - t.duration) < 1, abs(expected - t.position) < 2.5 { return }
        }
        sent = t
        let image = t.artID != 0 && writtenArt != t.artID ? music.artwork?.cgImage(forProposedRect: nil, context: nil, hints: nil) : nil
        if image != nil { writtenArt = t.artID }
        nonisolated(unsafe) let img = image
        Self.queue.async {
            if let img { Self.writeArt(img) }
            Shared.write(t)
            Shared.log.notice("app: estado de música enviado")
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetKind.music)
        }
    }

    private nonisolated static let queue = DispatchQueue(label: "notchwidgets.widgets", qos: .userInitiated)

    /// Portada a 240 px: lo que mide como mucho en el widget (macOS limita su memoria).
    private nonisolated static func writeArt(_ image: CGImage) {
        let n = 240
        guard let url = Shared.artURL,
              let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
        ctx.interpolationQuality = .high
        let w = CGFloat(image.width), h = CGFloat(image.height), k = CGFloat(n) / min(w, h)
        ctx.draw(image, in: CGRect(x: (CGFloat(n) - w * k) / 2, y: (CGFloat(n) - h * k) / 2, width: w * k, height: h * k))
        guard let out = ctx.makeImage(),
              let data = NSBitmapImageRep(cgImage: out).representation(using: .jpeg, properties: [.compressionFactor: 0.9]) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private func publishNote() {
        let note = UserDefaults.standard.string(forKey: "quickNote") ?? ""
        guard note != sentNote else { return }
        sentNote = note
        Shared.write(note: note)
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetKind.note)
    }
}
