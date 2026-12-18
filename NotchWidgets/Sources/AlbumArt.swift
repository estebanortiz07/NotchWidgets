import AppKit
import SwiftUI
import AVFoundation

/// Portada en alta resolución y portada animada ("motion artwork") del álbum que suena.
///
/// - Busca el álbum en la API pública de búsqueda de iTunes (sin clave).
/// - La portada grande sale de la misma URL de la miniatura, pidiendo 2000×2000.
/// - La animada: la página pública del álbum en music.apple.com incluye los videos
///   `motionDetailSquare` / `motionDetailTall` (HLS .m3u8). No es una API oficial;
///   si Apple cambia la página, simplemente no habrá animación.
@MainActor
final class AlbumArtModel: ObservableObject {
    @Published private(set) var hiRes: NSImage?
    @Published private(set) var motionSquare: URL?
    @Published private(set) var motionTall: URL?

    private var currentKey = ""
    private var cache: [String: Result] = [:]
    private var task: Task<Void, Never>?

    struct Result {
        var hiRes: NSImage?
        var square: URL?
        var tall: URL?
    }

    func load(artist: String, album: String, title: String) {
        let key = "\(artist)|\(album)|\(title)"
        guard !title.isEmpty, key != currentKey else { return }
        currentKey = key
        task?.cancel()
        if let hit = cache[key] { apply(hit); return }
        hiRes = nil; motionSquare = nil; motionTall = nil

        task = Task { [weak self] in
            let result = await Self.fetch(artist: artist, album: album, title: title)
            guard let self, !Task.isCancelled, self.currentKey == key else { return }
            self.cache[key] = result
            self.apply(result)
        }
    }

    /// Solo para el modo de prueba (--snapshot).
    func setPreview(_ image: NSImage?) { hiRes = image }

    func clear() {
        currentKey = ""; task?.cancel()
        hiRes = nil; motionSquare = nil; motionTall = nil
    }

    private func apply(_ r: Result) {
        hiRes = r.hiRes; motionSquare = r.square; motionTall = r.tall
    }

    // MARK: - Red

    private struct SearchResponse: Decodable { let results: [Item] }
    private struct Item: Decodable {
        let collectionName: String?
        let artistName: String?
        let collectionViewUrl: String?
        let artworkUrl100: String?
    }

    private nonisolated static func fetch(artist: String, album: String, title: String) async -> Result {
        let country = (Locale.current.region?.identifier ?? "US").lowercased()
        guard let item = await findAlbum(artist: artist, album: album, title: title, country: country) else {
            return Result()
        }
        var result = Result()

        if let small = item.artworkUrl100,
           let url = URL(string: small.replacingOccurrences(of: "100x100bb", with: "2000x2000bb")),
           let (data, _) = try? await URLSession.shared.data(from: url) {
            result.hiRes = NSImage(data: data)
        }

        if let page = item.collectionViewUrl.flatMap(URL.init(string:)) {
            var req = URLRequest(url: page, timeoutInterval: 12)
            req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
                         forHTTPHeaderField: "User-Agent")
            if let (data, _) = try? await URLSession.shared.data(for: req),
               let html = String(data: data, encoding: .utf8) {
                result.square = motionURL(in: html, key: "motionDetailSquare")
                result.tall = motionURL(in: html, key: "motionDetailTall")
            }
        }
        return result
    }

    private nonisolated static func findAlbum(artist: String, album: String, title: String,
                                              country: String) async -> Item? {
        func clean(_ s: String) -> String {
            s.lowercased()
                .replacingOccurrences(of: " - single", with: "")
                .replacingOccurrences(of: " - ep", with: "")
                .folding(options: .diacriticInsensitive, locale: nil)
                .trimmingCharacters(in: .whitespaces)
        }
        let wantAlbum = clean(album)
        let wantArtist = clean(artist)

        // 1) Por álbum.  2) Por canción (da el álbum al que pertenece).
        let attempts: [(String, String)] = [("\(artist) \(album)", "album"), ("\(artist) \(title)", "song")]
        for (term, entity) in attempts where !term.trimmingCharacters(in: .whitespaces).isEmpty {
            var c = URLComponents(string: "https://itunes.apple.com/search")!
            c.queryItems = [.init(name: "term", value: term), .init(name: "entity", value: entity),
                            .init(name: "limit", value: "15"), .init(name: "country", value: country)]
            guard let url = c.url,
                  let (data, _) = try? await URLSession.shared.data(from: url),
                  let items = try? JSONDecoder().decode(SearchResponse.self, from: data).results,
                  !items.isEmpty else { continue }

            let sameArtist = items.filter { clean($0.artistName ?? "").contains(wantArtist) || wantArtist.contains(clean($0.artistName ?? "")) }
            if let exact = sameArtist.first(where: { clean($0.collectionName ?? "") == wantAlbum }) { return exact }
            if entity == "song", let first = sameArtist.first { return first }
        }
        return nil
    }

    /// Primera URL .m3u8 que aparece después de la clave en la página.
    private nonisolated static func motionURL(in html: String, key: String) -> URL? {
        guard let start = html.range(of: "\"\(key)\"") else { return nil }
        let rest = html[start.upperBound...]
        guard let end = rest.range(of: ".m3u8") else { return nil }
        // Retrocede hasta el inicio de la URL.
        let head = rest[..<end.upperBound]
        guard let http = head.range(of: "https://", options: .backwards) else { return nil }
        let raw = String(head[http.lowerBound...]).replacingOccurrences(of: "\\u002F", with: "/")
        // Evita tomar una URL de otro bloque muy lejano.
        guard head.distance(from: head.startIndex, to: http.lowerBound) < 4000 else { return nil }
        return URL(string: raw)
    }
}

// MARK: - Video en bucle

/// Reproduce la portada animada: sin sonido, en bucle, llenando su marco.
struct LoopingVideoView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> PlayerContainer {
        let v = PlayerContainer()
        v.play(url)
        return v
    }

    func updateNSView(_ v: PlayerContainer, context: Context) {
        if v.currentURL != url { v.play(url) }
    }

    static func dismantleNSView(_ v: PlayerContainer, coordinator: ()) { v.stop() }

    final class PlayerContainer: NSView {
        private let playerLayer = AVPlayerLayer()
        private var player: AVQueuePlayer?
        private var looper: AVPlayerLooper?
        private(set) var currentURL: URL?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer = CALayer()
            playerLayer.videoGravity = .resizeAspectFill
            layer?.addSublayer(playerLayer)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }

        func play(_ url: URL) {
            stop()
            currentURL = url
            let item = AVPlayerItem(url: url)
            let p = AVQueuePlayer()
            p.isMuted = true
            p.preventsDisplaySleepDuringVideoPlayback = false
            looper = AVPlayerLooper(player: p, templateItem: item)
            playerLayer.player = p
            player = p
            p.play()
        }

        func stop() {
            player?.pause()
            looper = nil
            player = nil
            playerLayer.player = nil
            currentURL = nil
        }
    }
}
