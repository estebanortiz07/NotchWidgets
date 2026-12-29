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
    /// Solo los últimos álbumes (cada uno lleva imágenes de 2000-3000 px ya abiertas, 6-13 MB).
    /// Antes no tenía límite y crecía con cada álbum que sonaba con el Mac bloqueado.
    private var cache: [String: Result] = [:]
    private var cacheOrder: [String] = []
    private static let cacheLimit = 2
    private var task: Task<Void, Never>?

    struct Result: @unchecked Sendable {
        var hiRes: NSImage?
        var motion: URL?
        var motionStill: CGImage?
    }

    /// Para qué álbum son los valores publicados ("" mientras se busca el nuevo).
    @Published private(set) var resultKey = ""

    /// La clave es el álbum, no la canción: al pasar a otra canción del mismo álbum no se vuelve
    /// a buscar nada ni se cambia el video (sigue en bucle sin cortes).
    nonisolated static func key(artist: String, album: String, title: String) -> String {
        album.isEmpty ? "\(artist)||\(title)" : "\(artist)|\(album)"
    }

    func load(artist: String, album: String, title: String) {
        let key = Self.key(artist: artist, album: album, title: title)
        guard !title.isEmpty, key != currentKey else { return }
        currentKey = key
        task?.cancel()
        if let hit = cache[key] { apply(hit, key: key); return }
        apply(Result(), key: "")

        task = Task { [weak self] in
            let result = await Self.fetch(artist: artist, album: album, title: title)
            guard let self, !Task.isCancelled, self.currentKey == key else { return }
            self.remember(result, key: key)
            self.apply(result, key: key)
        }
    }

    /// Solo para el modo de prueba (--snapshot).
    func setPreviewMotion() { motion = URL(string: "file:///dev/null") }
    func setPreview(_ image: NSImage?) { hiRes = image }

    func clear() {
        currentKey = ""; task?.cancel()
        apply(Result(), key: "")
    }

    /// Al desbloquear: suelta las imágenes grandes. Las descargas quedan en la caché del disco,
    /// así que al volver a bloquear se abren en milisegundos sin ir a internet.
    func purge() {
        clear()
        cache.removeAll(); cacheOrder.removeAll()
    }

    private func remember(_ r: Result, key: String) {
        cache[key] = r
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        while cacheOrder.count > Self.cacheLimit { cache[cacheOrder.removeFirst()] = nil }
    }

    /// Descargas con caché en disco (portadas, página del álbum y cuadro de la animación).
    nonisolated static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.urlCache = URLCache(memoryCapacity: 0, diskCapacity: 150 << 20,
                              directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
                                .appendingPathComponent("local.notchwidgets/hires"))
        c.timeoutIntervalForRequest = 12
        return URLSession(configuration: c)
    }()

    /// Abre una imagen ya decodificada (fuera del hilo principal), para que mostrarla no frene nada.
    nonisolated static func decode(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    private func apply(_ r: Result, key: String) {
        if resultKey != key { resultKey = key }
        if hiRes !== r.hiRes { hiRes = r.hiRes }
        if motion != r.motion { motion = r.motion }
        if motionStill !== r.motionStill { motionStill = r.motionStill }
    }

    // MARK: - Red

    struct Item: Sendable {
        let collectionName: String?
        let artistName: String?
        let collectionViewUrl: String?
        let artworkUrl100: String?
        var collectionId: Int? = nil
    }

    private nonisolated static func fetch(artist: String, album: String, title: String) async -> Result {
        guard let item = await CatalogCache.shared.album(artist: artist, album: album, title: title) else {
            return Result()
        }
        var result = Result()

        if let small = item.artworkUrl100,
           let url = URL(string: small.replacingOccurrences(of: "100x100bb", with: "2000x2000bb")),
           let (data, _) = try? await session.data(for: URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad)),
           let cg = decode(data) {
            result.hiRes = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }

        if let page = item.collectionViewUrl.flatMap(URL.init(string:)) {
            var req = URLRequest(url: page, timeoutInterval: 12)
            req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
                         forHTTPHeaderField: "User-Agent")
            if let (data, _) = try? await session.data(for: req),
               let html = String(data: data, encoding: .utf8) {
                // En una pantalla horizontal encaja mejor el video cuadrado que el vertical.
                if let m = motionInfo(in: html, key: "motionDetailSquare") ?? motionInfo(in: html, key: "motionDetailTall") {
                    result.motion = m.video
                    if let stillURL = m.still,
                       let (data, _) = try? await session.data(for: URLRequest(url: stillURL, cachePolicy: .returnCacheDataElseLoad)) {
                        result.motionStill = decode(data)
                    }
                }
            }
        }
        return result
    }

    /// Normaliza un nombre para compararlo: minúsculas, sin tildes ni signos, sin "- Single".
    nonisolated static func normalize(_ s: String, dropParentheses: Bool = false) -> String {
        var t = s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).lowercased()
        for suffix in [" - single", " - ep"] where t.hasSuffix(suffix) { t.removeLast(suffix.count) }
        if dropParentheses {
            t = t.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
        }
        return t.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    /// Mismo álbum: igual tras normalizar, o igual quitando "(Deluxe)", "[Remastered]", etc.
    nonisolated static func sameAlbum(_ a: String, _ b: String) -> Bool {
        let x = normalize(a), y = normalize(b)
        if !x.isEmpty, x == y { return true }
        let x2 = normalize(a, dropParentheses: true), y2 = normalize(b, dropParentheses: true)
        return !x2.isEmpty && x2 == y2
    }

    /// Artistas por separado: "Bad Bunny & Jhayco" → ["badbunny", "jhayco"].
    nonisolated static func artistNames(_ s: String) -> [String] {
        let parts = s.replacingOccurrences(of: #"(?i)\s+(feat\.?|ft\.?|featuring|con|with|y|and|x)\s+|\s*[&,/]\s*"#,
                                           with: "|", options: .regularExpression)
            .split(separator: "|").map { normalize(String($0)) }.filter { !$0.isEmpty }
        return parts.isEmpty ? [normalize(s)] : parts
    }

    nonisolated static func sameArtist(_ wanted: String, _ found: String) -> Bool {
        let w = Set(artistNames(wanted)), f = Set(artistNames(found))
        return !w.isDisjoint(with: f) || normalize(wanted) == normalize(found)
    }

    private nonisolated static func search(_ params: [String: String]) async -> [[String: Any]] {
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        return await get(c.url)
    }

    private nonisolated static func lookup(_ params: [String: String]) async -> [[String: Any]] {
        var c = URLComponents(string: "https://itunes.apple.com/lookup")!
        c.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        return await get(c.url)
    }

    private nonisolated static func get(_ url: URL?) async -> [[String: Any]] {
        guard let url, let (data, _) = try? await URLSession.shared.data(from: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return obj["results"] as? [[String: Any]] ?? []
    }

    private nonisolated static func item(_ d: [String: Any]) -> Item {
        Item(collectionName: d["collectionName"] as? String, artistName: d["artistName"] as? String,
             collectionViewUrl: d["collectionViewUrl"] as? String, artworkUrl100: d["artworkUrl100"] as? String,
             collectionId: d["collectionId"] as? Int)
    }

    /// Canciones de un álbum del catálogo: (nombre normalizado, enlace a la canción).
    nonisolated static func albumTracks(collectionId: Int, country: String) async -> [(name: String, url: String)] {
        let list = await lookup(["id": "\(collectionId)", "entity": "song", "limit": "200", "country": country])
        return list.compactMap { d in
            guard (d["wrapperType"] as? String) == "track", let name = d["trackName"] as? String,
                  let url = d["trackViewUrl"] as? String else { return nil }
            return (normalize(name), url)
        }
    }

    /// Busca el álbum exacto. Si no lo encuentra con certeza, no devuelve nada: es mejor quedarse
    /// con la portada de la app Música que mostrar la de otro álbum.
    nonisolated static func findAlbum(artist: String, album: String, title: String,
                                      country: String) async -> Item? {
        guard !album.isEmpty else { return nil }
        func matches(_ d: [String: Any]) -> Bool {
            sameAlbum(d["collectionName"] as? String ?? "", album) && sameArtist(artist, d["artistName"] as? String ?? "")
        }
        /// De los que coinciden, el mejor: nombre idéntico antes que "(Deluxe)", y nunca una
        /// versión instrumental/karaoke/acelerada si no es la que suena.
        func best(_ list: [[String: Any]]) -> (hit: [String: Any], score: Int)? {
            list.filter(matches)
                .map { ($0, albumScore($0["collectionName"] as? String ?? "", album)) }
                .max { $0.1 < $1.1 }
        }
        var fallback: [String: Any]?

        let mainArtist = artist.replacingOccurrences(of: #"(?i)\s+(feat\.?|ft\.?|featuring)\s+.*$|\s*[&,].*$"#,
                                                     with: "", options: .regularExpression)

        // 1) Búsqueda de álbumes por nombre: casi siempre basta (una sola consulta).
        // 2) y 3) arrancan solas si la 1 no responde en 0,35 s, en paralelo con ella (antes iban
        //    una tras otra: hasta ~2 s). Si la 1 acierta, se cancelan, para no gastar el límite
        //    de consultas por minuto de la API al pasar canciones rápido.
        //    2) Todos los álbumes del artista (el buscador a veces no encuentra álbumes conocidos,
        //       p. ej. "nadie sabe lo que va a pasar mañana" de Bad Bunny o "YHLQMDLG").
        //    3) Por la canción, pero solo si es de ese mismo álbum.
        let backup = Task { () -> (albums: [[String: Any]], songs: [[String: Any]]) in
            try? await Task.sleep(for: .milliseconds(350))
            if Task.isCancelled { return ([], []) }
            async let list = artistAlbums(mainArtist, country: country)
            async let songs = search(["term": "\(mainArtist) \(title)", "entity": "song", "limit": "25", "country": country])
            return (await list, await songs)
        }
        let albums = await search(["term": "\(mainArtist) \(album)", "entity": "album", "limit": "25", "country": country])
        if let b = best(albums) {
            if b.score >= 2 { backup.cancel(); return item(b.hit) }
            fallback = b.hit
        }
        let more = await backup.value
        if let b = best(more.albums) {
            if b.score >= 2 { return item(b.hit) }
            fallback = fallback ?? b.hit
        }
        let songs = more.songs
        if let hit = songs.first(where: { matches($0) && normalize($0["trackName"] as? String ?? "", dropParentheses: true) == normalize(title, dropParentheses: true) }) {
            return item(hit)
        }
        return fallback.map(item)
    }

    private nonisolated static func artistAlbums(_ name: String, country: String) async -> [[String: Any]] {
        let artists = await search(["term": name, "entity": "musicArtist", "limit": "5", "country": country])
        for a in artists where sameArtist(name, a["artistName"] as? String ?? "") {
            guard let id = a["artistId"] as? Int else { continue }
            let list = await lookup(["id": "\(id)", "entity": "album", "limit": "200", "country": country])
            return list.filter { ($0["wrapperType"] as? String) == "collection" }
        }
        return []
    }

    private nonisolated static let variantWords = ["instrumental", "karaoke", "sped up", "slowed", "acapella",
                                                   "a cappella", "8d audio", "remix", "en vivo", "live"]

    /// 3 = mismo nombre; 2 = mismo nombre quitando paréntesis; 1 = es una variante (instrumental…).
    nonisolated static func albumScore(_ found: String, _ wanted: String) -> Int {
        let f = normalize(found), w = normalize(wanted)
        if !f.isEmpty, f == w { return 3 }
        guard sameAlbum(found, wanted) else { return 0 }
        let lf = found.lowercased(), lw = wanted.lowercased()
        return variantWords.contains { lf.contains($0) && !lw.contains($0) } ? 1 : 2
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
    /// Se crea al bloquear por primera vez: hasta entonces no se carga nada de video.
    private(set) lazy var player: AVQueuePlayer = {
        let p = AVQueuePlayer()
        p.isMuted = true
        p.preventsDisplaySleepDuringVideoPlayback = false
        p.automaticallyWaitsToMinimizeStalling = true
        hasPlayer = true
        return p
    }()
    private var hasPlayer = false
    /// true cuando ya hay imagen del video para mostrar.
    @Published private(set) var isReady = false
    private(set) var url: URL?
    private var looper: AVPlayerLooper?
    private var statusObservation: NSKeyValueObservation?
    private var wantsPlay = false
    /// Cambio de video pendiente (primero se desvanece el que se ve).
    private var swapWork: DispatchWorkItem?

    /// Franja desenfocada sacada de los cuadros del video (ver Backdrop.blurBand).
    /// La franja llega como IOSurface (se pone directamente como contenido de una capa).
    var onBand: ((IOSurface) -> Void)?
    private nonisolated let bandRenderer = BandRenderer()
    var screenSize: CGSize = .zero
    private var outputs: [ObjectIdentifier: AVPlayerItemVideoOutput] = [:]
    /// Vistas que muestran los cuadros del video en una capa normal (la portada pequeña). Una
    /// AVPlayerLayer se dibuja aparte y macOS no le recorta las esquinas; una capa con el cuadro
    /// como contenido sí se recorta, y el cuadro se comparte sin copiarlo (IOSurface).
    private var frameSinks: [ObjectIdentifier: (CVPixelBuffer) -> Void] = [:]

    func addFrameSink(_ owner: AnyObject, _ sink: @escaping (CVPixelBuffer) -> Void) {
        frameSinks[ObjectIdentifier(owner)] = sink
        updateBandTimer()
    }

    func removeFrameSink(_ owner: AnyObject) {
        frameSinks[ObjectIdentifier(owner)] = nil
        updateBandTimer()
    }
    private var bandTimer: Timer?
    private var bandBusy = false
    private nonisolated static let bandQueue = DispatchQueue(label: "notchwidgets.band", qos: .userInteractive)

    /// Cambia de video. Si ya se ve uno, primero se desvanece (0,45 s) y luego se cambia:
    /// así nunca se corta de golpe a negro.
    func set(url newURL: URL?) {
        guard newURL != url else { return }
        url = newURL
        swapWork?.cancel()
        if isReady {
            isReady = false
            let w = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.load(newURL) }
            }
            swapWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.47, execute: w)
        } else {
            load(newURL)
        }
    }

    private func load(_ newURL: URL?) {
        guard newURL == url else { return }
        isReady = false
        statusObservation = nil
        looper?.disableLooping()
        looper = nil
        if hasPlayer { player.removeAllItems() }
        outputs = [:]
        updateBandTimer()
        guard let newURL else { return }

        let item = AVPlayerItem(url: newURL)
        item.preferredForwardBufferDuration = 4
        let looper = AVPlayerLooper(player: player, templateItem: item)
        self.looper = looper
        statusObservation = player.observe(\.currentItem?.status, options: [.initial, .new]) { [weak self] p, _ in
            let ready = p.currentItem?.status == .readyToPlay
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.url == newURL, ready, !self.isReady else { return }
                    // Un instante extra para que la primera imagen ya esté decodificada.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        if self.url == newURL { self.isReady = true; self.updateBandTimer() }
                    }
                }
            }
        }
        if wantsPlay { player.play() }
    }

    func setPlaying(_ on: Bool) {
        wantsPlay = on
        if on { player.play() } else if hasPlayer { player.pause() }
        updateBandTimer()
    }

    // MARK: Franja desenfocada en vivo

    private func updateBandTimer() {
        let active = wantsPlay && isReady && ((onBand != nil && screenSize != .zero) || !frameSinks.isEmpty)
        if active, bandTimer == nil {
            let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.pullBand() }
            }
            t.tolerance = 0.005
            RunLoop.main.add(t, forMode: .common)
            bandTimer = t
        } else if !active, let t = bandTimer {
            t.invalidate()
            bandTimer = nil
        }
    }

    /// Lado mayor de los cuadros que se sacan del video.
    private static let frameMaxPixels: CGFloat = 720

    /// Toma el cuadro nuevo del video (si lo hay) y calcula su franja desenfocada en otra cola.
    private func pullBand() {
        guard let item = player.currentItem else { return }
        // Cada copia del bucle (AVPlayerLooper las crea al cargar) necesita su propia salida.
        guard let out = outputs[ObjectIdentifier(item)] else {
            // Los cuadros se piden ya reducidos al tamaño en que se usan (la portada pequeña mide
            // como mucho 340 pt = 680 px; la franja es un desenfoque a 1/4): convertir cada cuadro
            // del video a 2000-3000 px costaba mucha CPU y memoria y no se veía mejor.
            let video = item.presentationSize
            guard video.width > 0, video.height > 0 else { return }
            let k = min(1, Self.frameMaxPixels / max(video.width, video.height))
            let out = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int((video.width * k).rounded()),
                kCVPixelBufferHeightKey as String: Int((video.height * k).rounded()),
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            ])
            item.add(out)
            outputs[ObjectIdentifier(item)] = out
            return
        }
        let time = out.itemTime(forHostTime: CACurrentMediaTime())
        guard out.hasNewPixelBuffer(forItemTime: time),
              let buffer = out.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return }
        for sink in frameSinks.values { sink(buffer) }
        guard !bandBusy, onBand != nil, screenSize != .zero else { return }
        bandBusy = true
        let screen = screenSize
        nonisolated(unsafe) let pb = buffer
        let renderer = bandRenderer
        Self.bandQueue.async {
            let band = renderer.render(pb, screen: screen)
            nonisolated(unsafe) let b = band
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self else { return }
                    self.bandBusy = false
                    if self.isReady, let b { self.onBand?(b) }
                }
            }
        }
    }
}

/// La portada animada dentro de SwiftUI (la pequeña, junto a la letra).
struct MotionArtworkView: NSViewRepresentable {
    @ObservedObject var motion: MotionPlayer
    var cornerRadius: CGFloat = 22

    /// Capa normal con el cuadro actual del video como contenido: se recorta con esquinas
    /// redondeadas como cualquier otra (una AVPlayerLayer no, en macOS).
    final class FrameView: NSView {
        /// Subcapa propia: en la capa principal de la vista, AppKit pisa el redondeo.
        let content = CALayer()

        init(cornerRadius: CGFloat) {
            super.init(frame: .zero)
            wantsLayer = true
            content.cornerRadius = cornerRadius
            content.cornerCurve = .continuous
            content.masksToBounds = true
            content.contentsGravity = .resizeAspectFill
            content.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
            layer?.addSublayer(content)
        }
        required init?(coder: NSCoder) { fatalError() }

        /// Solo dibuja: el clic es del botón que la contiene. Si lo recibiera esta vista, macOS
        /// gastaría el primero en activar la ventana y harían falta dos.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            content.frame = bounds
            content.contentsScale = window?.backingScaleFactor ?? 2
        }

        func show(_ buffer: CVPixelBuffer) {
            guard let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() else { return }
            content.contents = surface
        }
    }

    func makeNSView(context: Context) -> FrameView {
        let v = FrameView(cornerRadius: cornerRadius)
        v.content.opacity = motion.isReady ? 1 : 0
        motion.addFrameSink(v) { [weak v] buffer in v?.show(buffer) }
        return v
    }

    func updateNSView(_ v: FrameView, context: Context) {
        let layer = v.content
        let target: Float = motion.isReady ? 1 : 0
        if layer.opacity != target {
            let anim = CABasicAnimation(keyPath: "opacity")
            anim.fromValue = layer.opacity; anim.toValue = target; anim.duration = 0.5
            layer.add(anim, forKey: "fade")
            layer.opacity = target
        }
    }

    func makeCoordinator() -> MotionPlayer { motion }

    /// La vista se va: deja de recibir cuadros (y, si no queda ninguna, se para el temporizador).
    static func dismantleNSView(_ v: FrameView, coordinator: MotionPlayer) {
        coordinator.removeFrameSink(v)
    }
}


/// Resultados del catálogo de Apple por álbum, compartidos por el notch, la tarjeta de bloqueo y
/// la pantalla completa. Si dos piden el mismo álbum a la vez, se hace una sola búsqueda.
actor CatalogCache {
    static let shared = CatalogCache()
    private var done: [String: AlbumArtModel.Item?] = [:]
    private var running: [String: Task<AlbumArtModel.Item?, Never>] = [:]

    func album(artist: String, album: String, title: String) async -> AlbumArtModel.Item? {
        let key = AlbumArtModel.key(artist: artist, album: album, title: title)
        if let hit = done[key] { return hit }
        if let task = running[key] { return await task.value }
        let country = (Locale.current.region?.identifier ?? "US").lowercased()
        let task = Task.detached(priority: .userInitiated) {
            await AlbumArtModel.findAlbum(artist: artist, album: album, title: title, country: country)
        }
        running[key] = task
        let item = await task.value
        running[key] = nil
        // Solo se guarda lo encontrado: si falló (o no había red), se vuelve a intentar otra vez.
        if let item { done[key] = item }
        if done.count > 300 { done.removeAll() }
        return item
    }

    /// Ya encontrado (sin buscar nada nuevo).
    func cachedAlbum(artist: String, album: String, title: String) -> AlbumArtModel.Item? {
        done[AlbumArtModel.key(artist: artist, album: album, title: title)] ?? nil
    }

    private var tracks: [Int: [(name: String, url: String)]] = [:]

    /// Enlace de Apple Music a la canción dentro de su álbum. Una sola consulta por álbum.
    func trackURL(collectionId: Int, title: String) async -> String? {
        let list: [(name: String, url: String)]
        if let hit = tracks[collectionId] {
            list = hit
        } else {
            let country = (Locale.current.region?.identifier ?? "US").lowercased()
            list = await AlbumArtModel.albumTracks(collectionId: collectionId, country: country)
            if !list.isEmpty { tracks[collectionId] = list }
            if tracks.count > 100 { tracks.removeAll() }
        }
        let t = AlbumArtModel.normalize(title)
        let bare = AlbumArtModel.normalize(title, dropParentheses: true)
        return list.first { $0.name == t }?.url
            ?? list.first { AlbumArtModel.normalize($0.name, dropParentheses: true) == bare }?.url
    }
}
