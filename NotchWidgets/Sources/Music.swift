import AppKit
import CryptoKit
import ImageIO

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
    /// Huella y álbum de la portada que se ve, para detectar cuando Música entrega la anterior.
    private var shownArtHash = ""
    private var shownArtAlbum = ""
    private var artRetry: DispatchWorkItem?
    private var artGuard: DispatchWorkItem?
    private var observers: [ImmediateObserver] = []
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
        setArtwork(nil, blur: nil, hash: "", album: "", track: "")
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
        runAsync(Self.refreshScript) { [weak self] desc in
            guard let self, let result = desc?.stringValue else { return }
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

    /// Pide la portada de la canción actual. Música a veces entrega todavía la de la canción
    /// anterior (sobre todo con canciones de Apple Music que se están descargando): si llega la
    /// misma imagen con otro álbum, se vuelve a pedir unas veces; mientras tanto no se deja
    /// la portada vieja puesta, y si Música no la tiene, se busca en el catálogo de Apple.
    private func loadArtworkIfNeeded() {
        guard !title.isEmpty else { return }
        let key = trackKey
        guard key != artworkKey else { return }
        artworkKey = key
        artRetry?.cancel(); artGuard?.cancel()
        let album = albumID
        if album != shownArtAlbum, artwork != nil {
            // Si en un momento no llega la portada nueva, mejor sin portada que con la equivocada.
            let g = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.artworkKey == key, self.shownArtAlbum != album else { return }
                    // Se quita la imagen pero se recuerda su huella, para seguir reconociéndola si Música la repite.
                    self.artwork = nil; self.artworkBlur = nil; self.artworkID &+= 1
                }
            }
            artGuard = g
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: g)
        }
        fetchArtwork(key: key, album: album, attempt: 0)
    }

    private static let retryDelays: [Double] = [0.25, 0.5, 0.8, 1.2, 2, 3]

    private func fetchArtwork(key: String, album: String, attempt: Int) {
        let title = self.title
        MusicEvents.artwork.async {
            // Comprueba que sigue sonando la misma canción y prepara la imagen aquí, fuera del hilo principal.
            let (name, data) = MusicEvents.currentArtwork()
            let art = (name == title ? data : nil).flatMap(Self.prepareArtwork)
            let prepared = art
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self, self.artworkKey == key else { return }
                    let stale = prepared.map { $0.hash == self.shownArtHash && album != self.shownArtAlbum } ?? true
                    if let prepared, !stale {
                        self.setArtwork(prepared.image, blur: prepared.blur, hash: prepared.hash, album: album, track: key)
                        return
                    }
                    if attempt < Self.retryDelays.count {
                        let w = DispatchWorkItem { [weak self] in
                            MainActor.assumeIsolated { self?.fetchArtwork(key: key, album: album, attempt: attempt + 1) }
                        }
                        self.artRetry = w
                        DispatchQueue.main.asyncAfter(deadline: .now() + Self.retryDelays[attempt], execute: w)
                    } else if let prepared {
                        // Siempre la misma imagen: será que de verdad comparten portada.
                        self.setArtwork(prepared.image, blur: prepared.blur, hash: prepared.hash, album: album, track: key)
                    } else {
                        self.loadCatalogArtwork(key: key, album: album)
                    }
                }
            }
        }
    }

    /// Último recurso: la portada del álbum en el catálogo de Apple (600×600).
    private func loadCatalogArtwork(key: String, album: String) {
        let artist = albumArtist.isEmpty ? self.artist : albumArtist, albumName = self.album, title = self.title
        let country = (Locale.current.region?.identifier ?? "US").lowercased()
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let item = await AlbumArtModel.findAlbum(artist: artist, album: albumName, title: title, country: country),
                  let small = item.artworkUrl100,
                  let url = URL(string: small.replacingOccurrences(of: "100x100bb", with: "600x600bb")),
                  let (data, _) = try? await URLSession.shared.data(from: url),
                  let prepared = Self.prepareArtwork(data) else {
                // No hay portada en ningún lado: se dice que es definitivo (sin portada).
                await MainActor.run { [weak self] in
                    guard let self, self.artworkKey == key else { return }
                    self.setArtwork(nil, blur: nil, hash: "", album: album, track: key)
                }
                return
            }
            let p = prepared
            await MainActor.run { [weak self] in
                guard let self, self.artworkKey == key else { return }
                self.setArtwork(p.image, blur: p.blur, hash: p.hash, album: album, track: key)
            }
        }
    }

    private func setArtwork(_ image: NSImage?, blur: NSImage?, hash: String, album: String, track: String) {
        artGuard?.cancel()
        shownArtHash = hash; shownArtAlbum = album
        if artworkTrack != track { artworkTrack = track }
        guard image !== artwork else { return }
        artwork = image
        artworkBlur = blur
        artworkID &+= 1
    }

    struct PreparedArt: @unchecked Sendable {
        let image: NSImage
        let blur: NSImage?
        let hash: String
    }

    /// Decodifica la portada a un tamaño razonable (≤1000 px) y prepara la versión desenfocada.
    /// Así el hilo principal nunca decodifica imágenes grandes mientras anima.
    nonisolated static func prepareArtwork(_ data: Data) -> PreparedArt? {
        guard !data.isEmpty, let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 1000,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        return PreparedArt(image: image, blur: blurred(cg), hash: hash)
    }

    /// Versión diminuta y desenfocada: se ve igual que un blur grande y no cuesta nada dibujarla.
    private nonisolated static func blurred(_ cg: CGImage) -> NSImage? {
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
        guard let out = ciContext.createCGImage(ci, from: ci.extent) else { return nil }
        return NSImage(cgImage: out, size: NSSize(width: side, height: side))
    }

    private nonisolated static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    func playPause() { control(.playPause); isPlayingToggledLocally() }
    func next() { control(.next) }
    func previous() { control(.previous) }

    /// Solo para el modo de prueba (--snapshot).
    func setPreviewArtwork(_ image: NSImage) {
        guard let data = image.tiffRepresentation, let p = Self.prepareArtwork(data) else { return }
        setArtwork(p.image, blur: p.blur, hash: p.hash, album: "", track: trackKey)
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
