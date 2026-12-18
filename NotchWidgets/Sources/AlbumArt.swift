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
    /// Video de la portada animada (HLS) y un cuadro fijo del mismo video, con el mismo encuadre.
    @Published private(set) var motion: URL?
    @Published private(set) var motionStill: CGImage?

    private var currentKey = ""
    private var cache: [String: Result] = [:]
    private var task: Task<Void, Never>?

    struct Result: @unchecked Sendable {
        var hiRes: NSImage?
        var motion: URL?
        var motionStill: CGImage?
    }

    func load(artist: String, album: String, title: String) {
        let key = "\(artist)|\(album)|\(title)"
        guard !title.isEmpty, key != currentKey else { return }
        currentKey = key
        task?.cancel()
        if let hit = cache[key] { apply(hit); return }
        apply(Result())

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
        apply(Result())
    }

    private func apply(_ r: Result) {
        if hiRes !== r.hiRes { hiRes = r.hiRes }
        if motion != r.motion { motion = r.motion }
        if motionStill !== r.motionStill { motionStill = r.motionStill }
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
                // En una pantalla horizontal encaja mejor el video cuadrado que el vertical.
                if let m = motionInfo(in: html, key: "motionDetailSquare") ?? motionInfo(in: html, key: "motionDetailTall") {
                    result.motion = m.video
                    if let stillURL = m.still,
                       let (data, _) = try? await URLSession.shared.data(from: stillURL),
                       let src = CGImageSourceCreateWithData(data as CFData, nil) {
                        result.motionStill = CGImageSourceCreateImageAtIndex(src, 0, nil)
                    }
                }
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

    /// Lee el bloque `"motionDetailSquare": { "previewFrame": {...}, "video": "...m3u8" }` de la página.
    nonisolated static func motionInfo(in html: String, key: String) -> (video: URL, still: URL?)? {
        guard let keyRange = html.range(of: "\"\(key)\":") else { return nil }
        // Recorre llaves (saltando las que estén dentro de textos) hasta cerrar el objeto.
        var depth = 0, inString = false, escaped = false
        var start: String.Index?
        var end: String.Index?
        var i = keyRange.upperBound
        var steps = 0
        while i < html.endIndex, steps < 20_000 {
            let c = html[i]
            if inString {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
            } else if c == "\"" {
                inString = true
            } else if c == "{" {
                if depth == 0 { start = i }
                depth += 1
            } else if c == "}" {
                depth -= 1
                if depth == 0 { end = html.index(after: i); break }
            }
            i = html.index(after: i); steps += 1
        }
        guard let start, let end,
              let obj = try? JSONSerialization.jsonObject(with: Data(html[start..<end].utf8)) as? [String: Any],
              let videoString = obj["video"] as? String, let video = URL(string: videoString) else { return nil }
        var still: URL?
        if let frame = obj["previewFrame"] as? [String: Any], let template = frame["url"] as? String {
            // Mismo encuadre que el video, a máximo 3000 px de ancho.
            let fw = frame["width"] as? Int ?? 3000, fh = frame["height"] as? Int ?? 3000
            let w = min(fw, 3000), h = fh * w / max(fw, 1)
            still = URL(string: template
                .replacingOccurrences(of: "{w}", with: "\(w)")
                .replacingOccurrences(of: "{h}", with: "\(h)")
                .replacingOccurrences(of: "{f}", with: "jpg"))
        }
        return (video, still)
    }
}

// MARK: - Video en bucle

/// Un solo reproductor para la portada animada. Varias capas (las ventanas del fondo y la
/// portada pequeña junto a la letra) lo muestran a la vez, así que siempre van sincronizadas
/// y abrir o cerrar la letra no vuelve a cargar el video.
@MainActor
final class MotionPlayer: ObservableObject {
    let player = AVQueuePlayer()
    /// true cuando ya hay imagen del video para mostrar.
    @Published private(set) var isReady = false
    private(set) var url: URL?
    private var looper: AVPlayerLooper?
    private var statusObservation: NSKeyValueObservation?
    private var wantsPlay = false

    init() {
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.automaticallyWaitsToMinimizeStalling = true
    }

    func set(url newURL: URL?) {
        guard newURL != url else { return }
        url = newURL
        isReady = false
        statusObservation = nil
        looper?.disableLooping()
        looper = nil
        player.removeAllItems()
        guard let newURL else { return }

        let item = AVPlayerItem(url: newURL)
        item.preferredForwardBufferDuration = 4
        looper = AVPlayerLooper(player: player, templateItem: item)
        statusObservation = player.observe(\.currentItem?.status, options: [.initial, .new]) { [weak self] p, _ in
            let ready = p.currentItem?.status == .readyToPlay
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.url == newURL, ready, !self.isReady else { return }
                    // Un instante extra para que la primera imagen ya esté decodificada.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        if self.url == newURL { self.isReady = true }
                    }
                }
            }
        }
        if wantsPlay { player.play() }
    }

    func setPlaying(_ on: Bool) {
        wantsPlay = on
        if on { player.play() } else { player.pause() }
    }
}

/// La portada animada dentro de SwiftUI (la pequeña, junto a la letra).
struct MotionArtworkView: NSViewRepresentable {
    @ObservedObject var motion: MotionPlayer
    var cornerRadius: CGFloat = 22

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        let layer = AVPlayerLayer(player: motion.player)
        layer.videoGravity = .resizeAspectFill
        layer.cornerRadius = cornerRadius
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
        layer.opacity = motion.isReady ? 1 : 0
        v.layer = layer          // primero la capa y luego wantsLayer: la vista "hospeda" la capa
        v.wantsLayer = true
        return v
    }

    func updateNSView(_ v: NSView, context: Context) {
        guard let layer = v.layer as? AVPlayerLayer else { return }
        let target: Float = motion.isReady ? 1 : 0
        if layer.opacity != target {
            let anim = CABasicAnimation(keyPath: "opacity")
            anim.fromValue = layer.opacity; anim.toValue = target; anim.duration = 0.5
            layer.add(anim, forKey: "fade")
            layer.opacity = target
        }
    }
}
