import AppKit
import CryptoKit
import ImageIO
import os

/// Estado de la app Música (Apple Music).
/// - La info de la canción llega gratis por la notificación "com.apple.Music.playerInfo".
/// - La portada, la posición y los controles usan AppleScript (macOS pide permiso una vez).
@MainActor
final class MusicModel: ObservableObject {
    @Published var title = ""
    @Published var artist = ""
    @Published var album = ""
    /// Artista del álbum (en colaboraciones, "artist" puede ser "Bad Bunny & Jhayco").
    @Published var albumArtist = ""
    @Published var isPlaying = false
    @Published var artwork: NSImage?
    /// La misma portada, pequeña y ya desenfocada (fondo del widget de bloqueo, sin blur en vivo).
    @Published private(set) var artworkBlur: NSImage?
    /// Color principal de la portada (vivo y legible sobre negro), para teñir el notch y la barra.
    @Published private(set) var artworkAccent: NSColor?
    /// Cambia con cada portada nueva (para el fundido entre portadas).
    @Published private(set) var artworkID = 0
    /// Canción (título|artista|álbum) a la que corresponde `artwork`. Si coincide con la actual y
    /// `artwork` es nil, es que esa canción de verdad no tiene portada.
    @Published private(set) var artworkTrack = ""
    var trackKey: String { "\(title)|\(artist)|\(album)" }
    @Published var duration: Double = 0
    @Published var needsPermission = false

    /// Posición conocida y cuándo se midió, para calcular el avance sin preguntar cada segundo.
    private var basePosition: Double = 0
    private var baseDate = Date()
    private var artworkKey = ""
    /// Álbum de la portada que se ve.
    private var shownArtAlbum = ""
    private var artRetry: DispatchWorkItem?
    private var artGuard: DispatchWorkItem?
    private var observers: [ImmediateObserver] = []
    /// Sube con cada aviso de Música: una lectura por AppleScript pedida antes de un aviso
    /// llega con datos viejos (p. ej. la canción anterior) y se descarta.
    private var infoGeneration = 0
    /// Último salto: una lectura de Música pedida antes de él traería la posición vieja.
    private var lastSeek = Date.distantPast

    static let bundleID = "com.apple.Music"

    var hasTrack: Bool { !title.isEmpty }
    var isMusicRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty
    }

    func position(at date: Date = Date()) -> Double {
        let p = basePosition + (isPlaying ? date.timeIntervalSince(baseDate) : 0)
        return duration > 0 ? min(p, duration) : p
    }

    init() {
        // Entrega inmediata: por defecto macOS retrasa estos avisos a las apps en segundo plano.
        observers.append(ImmediateObserver("com.apple.Music.playerInfo") { [weak self] info in
            self?.handle(info)
        })
        Self.queue.async { Self.warmUp() }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == MusicModel.bundleID else { return }
            MainActor.assumeIsolated { self?.clear() }
        }
    }

    // MARK: - Notificación de Música

    private func handle(_ info: [AnyHashable: Any]) {
        infoGeneration &+= 1
        let state = info["Player State"] as? String ?? ""
        if state == "Stopped" { clear(); return }
        let wasPlaying = isPlaying
        let newTitle = info["Name"] as? String ?? title
        let trackChanged = newTitle != title
        title = newTitle
        artist = info["Artist"] as? String ?? ""
        album = info["Album"] as? String ?? ""
        if let aa = info["Album Artist"] as? String { albumArtist = aa }
        if let ms = info["Total Time"] as? Double { duration = ms / 1000 }
        else if let ms = info["Total Time"] as? Int { duration = Double(ms) / 1000 }
        isPlaying = state == "Playing"

        if trackChanged {
            basePosition = 0; baseDate = Date()
            loadArtworkIfNeeded()
        } else if wasPlaying != isPlaying {
            // Congela o reanuda el avance local en el punto actual.
            basePosition = position(); baseDate = Date()
        }
        refresh()
    }

    private func clear() {
        title = ""; artist = ""; album = ""; albumArtist = ""
        isPlaying = false; duration = 0
        basePosition = 0; artworkKey = ""
        artRetry?.cancel(); artGuard?.cancel()
        setArtwork(nil, album: "", track: "")
    }

    // MARK: - AppleScript

    private nonisolated static let refreshScript = """
    tell application "Music"
        if player state is stopped then return "stopped"
        set t to current track
        return (player state as text) & linefeed & (name of t) & linefeed & (artist of t) & linefeed & (album of t) & linefeed & ((duration of t) as text) & linefeed & ((player position) as text) & linefeed & (album artist of t)
    end tell
    """

    /// Lee el estado completo. Solo si Música ya está abierta (para no abrirla).
    /// AppleScript corre en una cola aparte: así nunca frena las animaciones.
    func refresh() {
        guard isMusicRunning else { clear(); return }
        let asked = Date()
        let generation = infoGeneration
        runAsync(Self.refreshScript) { [weak self] desc in
            guard let self, let result = desc?.stringValue else { return }
            // Llegó un aviso mientras se leía: estos datos pueden ser de la canción anterior
            // (el aviso ya pidió otra lectura).
            guard generation == self.infoGeneration else { return }
            if result == "stopped" { self.clear(); return }
            let parts = result.components(separatedBy: "\n")
            guard parts.count >= 6 else { return }
            let playing = parts[0] == "playing"
            // Solo publica lo que cambió (cada publicación redibuja las vistas).
            if self.isPlaying != playing { self.isPlaying = playing }
            if self.title != parts[1] { self.title = parts[1] }
            if self.artist != parts[2] { self.artist = parts[2] }
            if self.album != parts[3] { self.album = parts[3] }
            let d = Self.number(parts[4])
            if abs(self.duration - d) > 0.01 { self.duration = d }
            // La posición se midió cuando se hizo la pregunta.
            if asked > self.lastSeek {
                self.basePosition = Self.number(parts[5]); self.baseDate = asked
            }
            let aa = parts.count > 6 ? parts[6] : ""
            if self.albumArtist != aa { self.albumArtist = aa }
            self.loadArtworkIfNeeded()
        }
    }

    private var albumID: String { AlbumArtModel.normalize(albumArtist.isEmpty ? artist : albumArtist) + "|" + AlbumArtModel.normalize(album) }

    /// Pide la portada de la canción actual. Hay dos fuentes:
    /// - Canciones propias (archivos): la portada que trae el archivo, que siempre es la buena.
    /// - Canciones de Apple Music: Música a veces no da portada o da la de otra canción ya
    ///   escuchada, así que se usa el catálogo de Apple (el mismo álbum, sin dudas) y solo si
    ///   no está ahí, la de Música, comprobando que no sea de otro álbum.
    /// Cada portada se guarda por álbum: volver a una canción o seguir en el mismo álbum es
    /// instantáneo, y la pantalla de bloqueo reutiliza la misma búsqueda.
    private func loadArtworkIfNeeded() {
        guard !title.isEmpty else { return }
        let key = trackKey
        guard key != artworkKey else { return }
        artworkKey = key
        trackStart = Date()
        artRetry?.cancel(); artGuard?.cancel()
        let album = albumID
        if let cached = artCache[album] {
            touchCache(album)
            setArtwork(cached, album: album, track: key, source: "caché")
            return
        }
        if let packed = packedArt[album] {
            // Álbum de hace un rato: su portada está guardada comprimida; abrirla tarda ~10 ms.
            MusicEvents.artwork.async {
                let art = Self.prepareArtwork(packed.data, hash: packed.hash)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { [weak self] in
                        guard let self, self.artworkKey == key else { return }
                        if let art {
                            self.remember(art, album: album)
                            self.setArtwork(art, album: album, track: key, source: "caché comprimida")
                        }
                    }
                }
            }
            return
        }
        if album == shownArtAlbum, artwork != nil {
            // Otra canción del mismo álbum: misma portada, nada que buscar.
            setArtwork(currentArt, album: album, track: key, source: "mismo álbum")
            return
        }
        if artwork != nil {
            // Mientras llega la nueva, la anterior solo se queda un instante (para que un cambio
            // rápido no parpadee); después, la tarjeta neutra. Nunca una portada equivocada.
            let g = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.artworkKey == key, self.shownArtAlbum != album else { return }
                    self.setArtwork(nil, album: "", track: "", keepGuard: true)
                }
            }
            artGuard = g
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: g)
        }
        let q = CatalogQuery(artist: albumArtist.isEmpty ? artist : albumArtist, album: self.album, title: title)
        // Las dos fuentes a la vez: en pleno cambio de canción Música puede tardar ~1 s en
        // responder, y el catálogo suele tenerla en ~250 ms. La del catálogo (mismo álbum) se
        // muestra en cuanto llega; si la canción resulta ser un archivo propio, su portada manda.
        fileArtShown = false
        loadCatalogArtwork(key: key, album: album, query: q)
        readMusicArtwork(key: key, album: album, query: q, attempt: 0, catalogTried: false)
    }

    private struct CatalogQuery { let artist, album, title: String }
    /// Esperas entre intentos cuando Música todavía no tiene la portada.
    private static let retryDelays: [Double] = [0.15, 0.3, 0.5, 0.8, 1.2, 2]

    private func readMusicArtwork(key: String, album: String, query: CatalogQuery, attempt: Int, catalogTried: Bool) {
        let title = self.title
        MusicEvents.artwork.async {
            let r = MusicEvents.currentArtwork()
            let sameTrack = r.name == title
            // La imagen se prepara aquí, fuera del hilo principal.
            let art = sameTrack && (r.isLocalFile || catalogTried) ? r.data.flatMap { Self.prepareArtwork($0) } : nil
            let seenHash = sameTrack ? (art?.hash ?? r.data.map(Self.sha)) : nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self, self.artworkKey == key else { return }
                    // La primera vez que se ve una imagen queda asociada a su álbum; si después
                    // llega con otro álbum, es una portada vieja.
                    if let seenHash, self.hashAlbum[seenHash] == nil { self.hashAlbum[seenHash] = album }
                    if sameTrack, !r.isLocalFile, !catalogTried {
                        // Apple Music: la pone el catálogo (que ya está buscando).
                        return
                    }
                    if let art, !self.isOtherAlbums(art.hash, album: album) {
                        if r.isLocalFile { self.fileArtShown = true }
                        self.remember(art, album: album)
                        self.setArtwork(art, album: album, track: key, source: "Música (intento \(attempt))")
                        return
                    }
                    if attempt < Self.retryDelays.count {
                        let w = DispatchWorkItem { [weak self] in
                            MainActor.assumeIsolated {
                                self?.readMusicArtwork(key: key, album: album, query: query,
                                                       attempt: attempt + 1, catalogTried: catalogTried)
                            }
                        }
                        self.artRetry = w
                        DispatchQueue.main.asyncAfter(deadline: .now() + Self.retryDelays[attempt], execute: w)
                    } else if let art, r.isLocalFile {
                        // Un archivo que de verdad comparte portada con otro álbum.
                        self.fileArtShown = true
                        self.remember(art, album: album)
                        self.setArtwork(art, album: album, track: key, source: "Música (compartida)")
                    } else if catalogTried {
                        // No hay portada en ningún lado: definitivo (tarjeta neutra).
                        self.setArtwork(nil, album: album, track: key, source: "sin portada")
                    }
                    // Si no, el catálogo decide (si falla, vuelve aquí con catalogTried).
                }
            }
        }
    }

    /// La portada del álbum en el catálogo de Apple (640 px). Si no está, se vuelve a Música.
    private func loadCatalogArtwork(key: String, album: String, query q: CatalogQuery) {
        Task.detached(priority: .userInitiated) { [weak self] in
            var art: PreparedArt?
            let t0 = Date()
            let item = await CatalogCache.shared.album(artist: q.artist, album: q.album, title: q.title)
            if let item, let url = Self.catalogImageURL(item) {
                let t1 = Date()
                if let (data, _) = try? await Self.session.data(from: url) {
                    art = Self.prepareArtwork(data)
                }
                Self.log.debug("catálogo: búsqueda \(Int(t1.timeIntervalSince(t0) * 1000)) ms, imagen \(Int(Date().timeIntervalSince(t1) * 1000)) ms")
            }
            let found = art
            await MainActor.run { [weak self] in
                guard let self else { return }
                if let item { self.catalogItems[album] = item }
                guard self.artworkKey == key else { return }
                if self.fileArtShown { return }   // ya está la del archivo
                if let found {
                    self.remember(found, album: album)
                    self.setArtwork(found, album: album, track: key, source: "catálogo")
                } else {
                    self.readMusicArtwork(key: key, album: album, query: q, attempt: 0, catalogTried: true)
                }
            }
        }
    }

    private nonisolated static func catalogImageURL(_ item: AlbumArtModel.Item) -> URL? {
        item.artworkUrl100.flatMap { URL(string: $0.replacingOccurrences(of: "100x100bb", with: "640x640bb")) }
    }

    private nonisolated static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.urlCache = URLCache(memoryCapacity: 8 << 20, diskCapacity: 80 << 20)
        c.requestCachePolicy = .returnCacheDataElseLoad
        c.timeoutIntervalForRequest = 8
        return URLSession(configuration: c)
    }()

    // MARK: Abrir en Música

    /// Álbum del catálogo de cada álbum que sonó (para abrirlo en Apple Music).
    private var catalogItems: [String: AlbumArtModel.Item] = [:]
    /// Enlace de Apple Music de cada canción (título|artista|álbum).
    private var trackLinks: [String: String] = [:]

    /// Busca el enlace de la canción dentro de su álbum (una consulta por álbum). Se llama al abrir
    /// el notch: mientras llevas el puntero a la portada ya está listo, y no se gastan consultas
    /// al catálogo con cada canción que pasa (el catálogo limita las consultas por minuto).
    func prepareLink() {
        let key = trackKey, album = albumID
        guard hasTrack, trackLinks[key] == nil, let id = catalogItems[album]?.collectionId else { return }
        let title = self.title
        Task { [weak self] in
            guard let self, self.artworkKey == key else { return }
            if let url = await CatalogCache.shared.trackURL(collectionId: id, title: title) {
                if self.trackLinks.count > 200 { self.trackLinks.removeAll() }
                self.trackLinks[key] = url
            }
        }
    }

    /// Abre en Música lo que está sonando: la canción dentro de su álbum en Apple Music, o en tu
    /// biblioteca si es un archivo propio (o si no está en el catálogo).
    func openInMusic() {
        guard hasTrack, isMusicRunning,
              let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID) else {
            openMusic(); return
        }
        let link = (trackLinks[trackKey] ?? catalogItems[albumID]?.collectionViewUrl).flatMap(Self.musicURL)
        // Saber si es un archivo propio cuesta una pregunta rápida a Música (~10 ms).
        MusicEvents.controls.async {
            let local = MusicEvents.currentIsLocalFile()
            if local || link == nil { MusicEvents.revealCurrentTrack() }
            Self.log.notice("abrir en Música: \(local ? "archivo propio" : (link?.absoluteString ?? "sin enlace"), privacy: .public)")
            DispatchQueue.main.async {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                if !local, let link {
                    NSWorkspace.shared.open([link], withApplicationAt: app, configuration: config)
                } else {
                    NSWorkspace.shared.openApplication(at: app, configuration: config)
                }
            }
        }
    }

    /// "https://music.apple.com/…?i=1&uo=4" → "music://music.apple.com/…?i=1" (lo abre Música).
    private static func musicURL(_ link: String) -> URL? {
        guard var c = URLComponents(string: link) else { return nil }
        c.scheme = "music"
        c.queryItems = c.queryItems?.filter { $0.name != "uo" }
        if c.queryItems?.isEmpty == true { c.queryItems = nil }
        return c.url
    }

    // MARK: Caché de portadas por álbum

    private var artCache: [String: PreparedArt] = [:]
    private var artOrder: [String] = []
    /// Huella → álbum de cada portada vista: si Música entrega una que ya es de otro álbum, es vieja.
    private var hashAlbum: [String: String] = [:]
    private var currentArt: PreparedArt?
    /// Ya se puso la portada que trae el archivo (manda sobre la del catálogo).
    private var fileArtShown = false

    private func isOtherAlbums(_ hash: String, album: String) -> Bool {
        if let owner = hashAlbum[hash], owner != album { return true }
        return false
    }

    /// Portadas de álbumes más viejos, comprimidas (JPEG de ~100 KB en vez de ~2 MB abiertas).
    private var packedArt: [String: (data: Data, hash: String)] = [:]
    private var packedOrder: [String] = []

    private func remember(_ art: PreparedArt, album: String) {
        artCache[album] = art
        if hashAlbum[art.hash] == nil { hashAlbum[art.hash] = album }
        touchCache(album)
        // Abiertas solo las 4 últimas (volver a la anterior es instantáneo); las demás se guardan
        // comprimidas, hasta 40 álbumes.
        while artOrder.count > 4 { artCache[artOrder.removeFirst()] = nil }
        if packedArt[album] == nil, let cg = art.image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            nonisolated(unsafe) let image = cg
            let hash = art.hash
            DispatchQueue.global(qos: .utility).async {
                guard let data = Self.jpeg(image) else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { [weak self] in
                        guard let self else { return }
                        self.packedArt[album] = (data, hash)
                        self.packedOrder.removeAll { $0 == album }
                        self.packedOrder.append(album)
                        while self.packedOrder.count > 40 { self.packedArt[self.packedOrder.removeFirst()] = nil }
                    }
                }
            }
        }
        if hashAlbum.count > 400 { hashAlbum.removeAll(); hashAlbum[art.hash] = album }
    }

    private func touchCache(_ album: String) {
        artOrder.removeAll { $0 == album }
        artOrder.append(album)
    }

    /// Registro del sistema: `log stream --predicate 'subsystem == "local.notchwidgets"'`.
    nonisolated static let log = Logger(subsystem: "local.notchwidgets", category: "portada")
    private var trackStart = Date()

    private func setArtwork(_ art: PreparedArt?, album: String, track: String, keepGuard: Bool = false,
                            source: String = "") {
        if !keepGuard { artGuard?.cancel() }
        if !track.isEmpty, !source.isEmpty {
            let ms = Int(Date().timeIntervalSince(trackStart) * 1000)
            Self.log.notice("\(track, privacy: .public) → \(source, privacy: .public) en \(ms) ms")
        }
        shownArtAlbum = album
        if artworkTrack != track { artworkTrack = track }
        guard art?.image !== artwork else { return }
        currentArt = art
        artwork = art?.image
        artworkBlur = art?.blur
        artworkAccent = art?.accent
        artworkID &+= 1
    }

    struct PreparedArt: @unchecked Sendable {
        let image: NSImage
        let blur: NSImage?
        let accent: NSColor?
        let hash: String
    }

    /// Decodifica la portada a un tamaño razonable (≤720 px) y prepara la versión desenfocada.
    /// Así el hilo principal nunca decodifica imágenes grandes mientras anima.
    nonisolated static func prepareArtwork(_ data: Data, hash knownHash: String? = nil) -> PreparedArt? {
        guard !data.isEmpty, let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 720,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let hash = knownHash ?? sha(data)
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        let blur = blurred(cg)
        return PreparedArt(image: image, blur: blur.map { NSImage(cgImage: $0, size: NSSize(width: 48, height: 48)) },
                           accent: accent(cg), hash: hash)
    }

    private nonisolated static func jpeg(_ image: CGImage) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    nonisolated static func sha(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// El color más vivo de la portada (no el promedio, que suele salir gris o café): se mira
    /// la versión diminuta y se elige el píxel con más saturación, aclarado si es muy oscuro.
    private nonisolated static func accent(_ image: CGImage) -> NSColor? {
        let w = 24, h = 24
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var best: (score: CGFloat, h: CGFloat, s: CGFloat, b: CGFloat)?
        for i in stride(from: 0, to: px.count, by: 4) {
            let c = NSColor(srgbRed: CGFloat(px[i]) / 255, green: CGFloat(px[i + 1]) / 255,
                            blue: CGFloat(px[i + 2]) / 255, alpha: 1)
            var hh: CGFloat = 0, ss: CGFloat = 0, bb: CGFloat = 0
            c.getHue(&hh, saturation: &ss, brightness: &bb, alpha: nil)
            let score = ss * (0.35 + bb)
            if bb > 0.2, score > (best?.score ?? 0) { best = (score, hh, ss, bb) }
        }
        guard let b = best, b.s > 0.18 else {
            // Portada casi sin color (blanco y negro): un gris claro neutro.
            return NSColor(white: 0.85, alpha: 1)
        }
        return NSColor(hue: b.h, saturation: min(b.s, 0.75), brightness: max(b.b, 0.82), alpha: 1)
    }

    /// Versión diminuta y desenfocada: se ve igual que un blur grande y no cuesta nada dibujarla.
    private nonisolated static func blurred(_ cg: CGImage) -> CGImage? {
        let side = 48
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let small = ctx.makeImage() else { return nil }
        let ci = CIImage(cgImage: small).clampedToExtent()
            .applyingGaussianBlur(sigma: 3.5)
            .cropped(to: CGRect(x: 0, y: 0, width: side, height: side))
        return ciContext.createCGImage(ci, from: ci.extent)
    }

    private nonisolated static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    func playPause() { control(.playPause); isPlayingToggledLocally() }
    func next() { control(.next); restartLocally() }
    func previous() { control(.previous); restartLocally() }

    /// Siguiente o anterior (que, pasados unos segundos, vuelve al inicio): la barra vuelve a
    /// cero al instante, sin esperar a que Música avise.
    private func restartLocally() {
        guard isMusicRunning else { return }
        lastSeek = Date()
        objectWillChange.send()
        basePosition = 0; baseDate = Date()
    }

    /// Solo para el modo de prueba (--snapshot).
    func setPreviewArtwork(_ image: NSImage) {
        guard let data = image.tiffRepresentation, let p = Self.prepareArtwork(data) else { return }
        setArtwork(p, album: "", track: trackKey)
    }

    /// Solo para el modo de prueba (--snapshot).
    func setPreviewPosition(_ seconds: Double) { basePosition = seconds; baseDate = Date() }

    /// Salta a un segundo de la canción (al tocar una línea de la letra).
    func seek(to seconds: Double) {
        guard isMusicRunning else { return }
        let target = min(max(seconds, 0), max(duration - 0.5, 0))
        MusicEvents.controls.async { MusicEvents.setPosition(target) }
        lastSeek = Date()
        objectWillChange.send()          // redibuja ya la barra y la letra
        basePosition = target; baseDate = Date()
    }

    /// Letra guardada dentro de la canción en Música (si la tiene).
    /// Se llama desde fuera del hilo principal (ver LyricsModel).
    nonisolated func embeddedLyrics() -> String? {
        Self.queue.sync { Self.execute("""
        tell application "Music"
            try
                return lyrics of current track
            end try
        end tell
        """).0?.stringValue }
    }

    func openMusic() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    private func isPlayingToggledLocally() {
        basePosition = position(); baseDate = Date()
        isPlaying.toggle()
    }

    /// Las órdenes van directas por Apple Events (ver MusicEvents): no esperan a nada.
    private func control(_ command: MusicEvents.Command) {
        guard isMusicRunning else { openMusic(); return }
        MusicEvents.controls.async {
            let code = MusicEvents.send(command)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self else { return }
                    let needs = code == -1743
                    if self.needsPermission != needs { self.needsPermission = needs }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.refresh() }
                }
            }
        }
    }

    // MARK: - Cola de AppleScript

    /// Todas las llamadas de AppleScript pasan por esta única cola, una a la vez.
    private nonisolated static let queue = DispatchQueue(label: "notchwidgets.applescript", qos: .userInitiated)

    /// Scripts ya compilados (solo se usan desde `queue`): compilar cuesta más que ejecutar.
    private nonisolated(unsafe) static var compiled: [String: NSAppleScript] = [:]

    /// Devuelve el resultado y, si hubo error, su código. Solo desde `queue`.
    private nonisolated static func execute(_ source: String, cache: Bool = true) -> (NSAppleEventDescriptor?, Int?) {
        var error: NSDictionary?
        let script: NSAppleScript?
        if cache, let hit = compiled[source] {
            script = hit
        } else {
            script = NSAppleScript(source: source)
            if cache, let script, script.compileAndReturnError(nil) { compiled[source] = script }
        }
        let result = script?.executeAndReturnError(&error)
        if let code = error?[NSAppleScript.errorNumber] as? Int { return (nil, code) }
        return (result, nil)
    }

    /// Compila de antemano los scripts que más se usan, para que el primer toque ya sea rápido.
    private nonisolated static func warmUp() {
        for source in [refreshScript] {
            if compiled[source] == nil, let s = NSAppleScript(source: source), s.compileAndReturnError(nil) {
                compiled[source] = s
            }
        }
    }

    private func runAsync(_ source: String, cache: Bool = true, then done: @escaping @MainActor (NSAppleEventDescriptor?) -> Void) {
        Self.queue.async {
            let (result, code) = Self.execute(source, cache: cache)
            nonisolated(unsafe) let r = result
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // -1743: el usuario no ha dado permiso de Automatización.
                    let needs = code == -1743
                    if self.needsPermission != needs { self.needsPermission = needs }
                    done(r)
                }
            }
        }
    }

    /// AppleScript usa la coma decimal del idioma del sistema ("245,3").
    private static func number(_ s: String) -> Double {
        Double(s.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)) ?? 0
    }
}

/// Escucha un aviso distribuido de macOS con entrega inmediata. Con la forma habitual
/// (`addObserver(forName:…)`) macOS retiene los avisos mientras la app no está al frente,
/// y esta app nunca lo está: por eso a veces llegaban tarde.
final class ImmediateObserver: NSObject {
    private let block: @MainActor ([AnyHashable: Any]) -> Void

    init(_ name: String, _ block: @escaping @MainActor ([AnyHashable: Any]) -> Void) {
        self.block = block
        super.init()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(fire(_:)), name: Notification.Name(name), object: nil,
            suspensionBehavior: .deliverImmediately)
    }

    deinit { DistributedNotificationCenter.default().removeObserver(self) }

    @objc private func fire(_ note: Notification) {
        nonisolated(unsafe) let info = note.userInfo ?? [:]
        if Thread.isMainThread {
            MainActor.assumeIsolated { block(info) }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { self.block(info) } }
        }
    }
}
