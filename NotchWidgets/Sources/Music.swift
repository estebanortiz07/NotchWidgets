import AppKit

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
    @Published var duration: Double = 0
    @Published var needsPermission = false

    /// Posición conocida y cuándo se midió, para calcular el avance sin preguntar cada segundo.
    private var basePosition: Double = 0
    private var baseDate = Date()
    private var artworkKey = ""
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
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.Music.playerInfo"), object: nil, queue: .main
        ) { [weak self] note in
            let info = note.userInfo ?? [:]
            MainActor.assumeIsolated { self?.handle(info) }
        }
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
        } else if wasPlaying != isPlaying {
            // Congela o reanuda el avance local en el punto actual.
            basePosition = position(); baseDate = Date()
        }
        refresh()
    }

    private func clear() {
        title = ""; artist = ""; album = ""; albumArtist = ""
        isPlaying = false; artwork = nil; duration = 0
        basePosition = 0; artworkKey = ""
    }

    // MARK: - AppleScript

    /// Lee el estado completo. Solo si Música ya está abierta (para no abrirla).
    /// AppleScript corre en una cola aparte: así nunca frena las animaciones.
    func refresh() {
        guard isMusicRunning else { clear(); return }
        let script = """
        tell application "Music"
            if player state is stopped then return "stopped"
            set t to current track
            return (player state as text) & linefeed & (name of t) & linefeed & (artist of t) & linefeed & (album of t) & linefeed & ((duration of t) as text) & linefeed & ((player position) as text) & linefeed & (album artist of t)
        end tell
        """
        let asked = Date()
        runAsync(script) { [weak self] desc in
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

    private func loadArtworkIfNeeded() {
        let key = "\(title)|\(artist)|\(album)"
        guard key != artworkKey else { return }
        artworkKey = key
        let script = """
        tell application "Music"
            try
                return raw data of artwork 1 of current track
            end try
        end tell
        """
        runAsync(script) { [weak self] desc in
            guard let self, self.artworkKey == key else { return }
            self.artwork = (desc?.data).flatMap { NSImage(data: $0) }
        }
    }

    func playPause() { control("playpause"); isPlayingToggledLocally() }
    func next() { control("next track") }
    func previous() { control("previous track") }

    /// Solo para el modo de prueba (--snapshot).
    func setPreviewPosition(_ seconds: Double) { basePosition = seconds; baseDate = Date() }

    /// Salta a un segundo de la canción (al tocar una línea de la letra).
    func seek(to seconds: Double) {
        guard isMusicRunning else { return }
        let target = min(max(seconds, 0), max(duration - 0.5, 0))
        // AppleScript necesita punto decimal, sea cual sea el idioma del sistema.
        let value = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), target)
        runAsync("tell application \"Music\" to set player position to \(value)") { _ in }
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

    private func control(_ command: String) {
        guard isMusicRunning else { openMusic(); return }
        runAsync("tell application \"Music\" to \(command)") { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.refresh() }
        }
    }

    // MARK: - Cola de AppleScript

    /// Todas las llamadas de AppleScript pasan por esta única cola, una a la vez.
    private nonisolated static let queue = DispatchQueue(label: "notchwidgets.applescript", qos: .userInitiated)

    /// Devuelve el resultado y, si hubo error, su código.
    private nonisolated static func execute(_ source: String) -> (NSAppleEventDescriptor?, Int?) {
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let code = error?[NSAppleScript.errorNumber] as? Int { return (nil, code) }
        return (result, nil)
    }

    private func runAsync(_ source: String, then done: @escaping @MainActor (NSAppleEventDescriptor?) -> Void) {
        Self.queue.async {
            let (result, code) = Self.execute(source)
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
