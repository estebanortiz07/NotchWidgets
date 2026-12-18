import AppKit

/// Estado de la app Música (Apple Music).
/// - La info de la canción llega gratis por la notificación "com.apple.Music.playerInfo".
/// - La portada, la posición y los controles usan AppleScript (macOS pide permiso una vez).
@MainActor
final class MusicModel: ObservableObject {
    @Published var title = ""
    @Published var artist = ""
    @Published var album = ""
    @Published var isPlaying = false
    @Published var artwork: NSImage?
    @Published var duration: Double = 0
    @Published var needsPermission = false

    /// Posición conocida y cuándo se midió, para calcular el avance sin preguntar cada segundo.
    private var basePosition: Double = 0
    private var baseDate = Date()
    private var artworkKey = ""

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
        title = ""; artist = ""; album = ""
        isPlaying = false; artwork = nil; duration = 0
        basePosition = 0; artworkKey = ""
    }

    // MARK: - AppleScript

    /// Lee el estado completo. Solo si Música ya está abierta (para no abrirla).
    func refresh() {
        guard isMusicRunning else { clear(); return }
        let script = """
        tell application "Music"
            if player state is stopped then return "stopped"
            set t to current track
            return (player state as text) & linefeed & (name of t) & linefeed & (artist of t) & linefeed & (album of t) & linefeed & ((duration of t) as text) & linefeed & ((player position) as text)
        end tell
        """
        guard let result = run(script)?.stringValue else { return }
        if result == "stopped" { clear(); return }
        let parts = result.components(separatedBy: "\n")
        guard parts.count >= 6 else { return }
        isPlaying = parts[0] == "playing"
        title = parts[1]; artist = parts[2]; album = parts[3]
        duration = Self.number(parts[4])
        basePosition = Self.number(parts[5]); baseDate = Date()
        loadArtworkIfNeeded()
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
        if let data = run(script)?.data, let image = NSImage(data: data) {
            artwork = image
        } else {
            artwork = nil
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
        run("tell application \"Music\" to set player position to \(String(format: "%.2f", seconds))")
        basePosition = seconds; baseDate = Date()
    }

    /// Letra guardada dentro de la canción en Música (si la tiene).
    func embeddedLyrics() -> String? {
        guard isMusicRunning else { return nil }
        return run("""
        tell application "Music"
            try
                return lyrics of current track
            end try
        end tell
        """)?.stringValue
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
        run("tell application \"Music\" to \(command)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.refresh() }
    }

    @discardableResult
    private func run(_ source: String) -> NSAppleEventDescriptor? {
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let code = error?[NSAppleScript.errorNumber] as? Int {
            // -1743: el usuario no ha dado permiso de Automatización.
            needsPermission = code == -1743
            return nil
        }
        needsPermission = false
        return result
    }

    /// AppleScript usa la coma decimal del idioma del sistema ("245,3").
    private static func number(_ s: String) -> Double {
        Double(s.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)) ?? 0
    }
}
