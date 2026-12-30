import AppKit

/// Lo demás que Música deja hacer a otras apps: favorita, «Sugerir menos», aleatorio, repetir,
/// volumen, playlists y AirPlay. (Crear estación, compartir y obtener información no están
/// disponibles para otras apps.)
///
/// Tras cada orden se vuelve a leer el estado: los botones muestran lo que Música aceptó de verdad.
@MainActor
final class MusicExtras: ObservableObject {
    enum Repeat: String { case off = "kRpO", one = "kRp1", all = "kAll" }

    @Published private(set) var favorited = false
    @Published private(set) var disliked = false
    @Published private(set) var shuffle = false
    @Published private(set) var repeatMode = Repeat.off
    /// Volumen de Música (0…1).
    @Published private(set) var volume = 0.5
    @Published private(set) var playlists: [String] = []
    @Published private(set) var airplay: [(name: String, on: Bool)] = []
    /// Resultado de la última acción del menú («Agregada a …»), unos segundos.
    @Published private(set) var message: String?

    var isPreview = false
    /// Última orden: una lectura pedida antes traería el estado viejo.
    private var lastOrder = Date.distantPast
    private var volumeWork: DispatchWorkItem?

    private var canAsk: Bool {
        !isPreview && !NSRunningApplication.runningApplications(withBundleIdentifier: MusicModelID.bundleID).isEmpty
    }

    func refresh() {
        guard canAsk else { return }
        let asked = Date()
        MusicEvents.extras.async {
            let s = MusicEvents.state()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard asked > self.lastOrder else { return }
                    self.apply(s)
                }
            }
        }
    }

    private func apply(_ s: MusicEvents.State) {
        // Solo publica lo que cambió (cada publicación redibuja).
        if let v = s.favorited, v != favorited { favorited = v }
        if let v = s.disliked, v != disliked { disliked = v }
        if let v = s.shuffle, v != shuffle { shuffle = v }
        if let v = s.repeatCode.flatMap(Repeat.init), v != repeatMode { repeatMode = v }
        if let v = s.volume, abs(v - volume) > 0.004 { volume = v }
    }

    /// Cambio de canción: la estrella no debe quedarse con la de la anterior.
    func trackChanged() {
        if favorited { favorited = false }
        if disliked { disliked = false }
        refresh()
    }

    private func order(_ f: @escaping @Sendable () -> Void) {
        guard canAsk else { return }
        lastOrder = Date()
        MusicEvents.extras.async {
            f()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { MainActor.assumeIsolated { self.refresh() } }
        }
    }

    func toggleFavorite() {
        favorited.toggle(); if favorited { disliked = false }
        let v = favorited
        order { MusicEvents.set("pLov", ofTrack: true, .init(boolean: v)) }
    }
    func toggleDislike() {
        disliked.toggle(); if disliked { favorited = false }
        let v = disliked
        order { MusicEvents.set("pHat", ofTrack: true, .init(boolean: v)) }
    }
    func toggleShuffle() {
        shuffle.toggle()
        let v = shuffle
        order { MusicEvents.set("pShE", ofTrack: false, .init(boolean: v)) }
    }
    func cycleRepeat() {
        repeatMode = repeatMode == .off ? .all : repeatMode == .all ? .one : .off
        let v = repeatMode.rawValue
        order { MusicEvents.set("pRpt", ofTrack: false, .init(enumCode: MusicEvents.code(v))) }
    }
    /// Mientras se arrastra se envía como mucho cada 60 ms.
    func setVolume(_ v: Double) {
        volume = min(max(v, 0), 1)
        guard volumeWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.volumeWork = nil
                let n = Int32((self.volume * 100).rounded())
                self.order { MusicEvents.set("pVol", ofTrack: false, .init(int32: n)) }
            }
        }
        volumeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
    }

    // MARK: Menú

    func addToLibrary() {
        run("""
        tell application "Music"
            try
                duplicate current track to source 1
            on error
                duplicate current track to library playlist 1
            end try
        end tell
        """, ok: "Agregada a tu biblioteca")
    }

    /// Una canción de Apple Music tiene que estar en la biblioteca antes de ir a una playlist, y
    /// Música tarda un poco en añadirla: por eso va por pasos (sin bloquear lo demás mientras tanto).
    func add(toPlaylist name: String) {
        guard canAsk else { return }
        let p = Self.quoted(name)
        say("Agregando a \(name)…", for: 12)
        MusicModel.script("""
        tell application "Music"
            set t to current track
            set info to (name of t) & linefeed & (artist of t)
            try
                duplicate t to user playlist \(p)
                return "listo"
            end try
            try
                duplicate t to source 1
            on error
                duplicate t to library playlist 1
            end try
            return info
        end tell
        """, cache: false) { r, error in
            if r == "listo" { self.say("Agregada a \(name)"); return }
            let parts = (r ?? "").components(separatedBy: "\n")
            guard error == nil, parts.count >= 2 else { self.failed("playlist, paso 1", error); return }
            self.copyFromLibrary(parts[0], parts[1], p, name, left: 8)
        }
    }

    private func copyFromLibrary(_ title: String, _ artist: String, _ playlist: String, _ name: String, left: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            MusicModel.script("""
            tell application "Music"
                set t to first track of library playlist 1 whose name is \(Self.quoted(title)) and artist is \(Self.quoted(artist))
                duplicate t to user playlist \(playlist)
                return "listo"
            end tell
            """, cache: false) { r, error in
                if r == "listo" { self.say("Agregada a \(name)") }
                else if left > 1 { self.copyFromLibrary(title, artist, playlist, name, left: left - 1) }
                else { self.failed("playlist, paso 2", error) }
            }
        }
    }

    private func failed(_ what: String, _ error: Int?) {
        Shared.log.notice("acción de Música (\(what, privacy: .public)): error \(error ?? 0)")
        say("Música no lo permitió con esta canción")
    }

    func loadPlaylists() {
        guard canAsk else { return }
        MusicModel.script("""
        tell application "Music"
            set AppleScript's text item delimiters to linefeed
            return (name of every user playlist whose smart is false and special kind is none) as text
        end tell
        """) { r, _ in
            let list = (r ?? "").components(separatedBy: "\n").filter { !$0.isEmpty }
            if list != self.playlists { self.playlists = list }
        }
    }

    func play(playlist name: String) {
        run("tell application \"Music\" to play user playlist \(Self.quoted(name))", ok: "Suena \(name)")
    }

    func loadAirPlay() {
        guard canAsk else { return }
        MusicModel.script("""
        tell application "Music"
            set out to ""
            repeat with d in (get AirPlay devices)
                set out to out & (selected of d as text) & tab & (name of d) & linefeed
            end repeat
            return out
        end tell
        """) { r, _ in
            self.airplay = (r ?? "").components(separatedBy: "\n").compactMap {
                let p = $0.components(separatedBy: "\t")
                return p.count == 2 ? (p[1], p[0] == "true") : nil
            }
        }
    }

    func play(on device: String) {
        run("tell application \"Music\" to set current AirPlay devices to {AirPlay device \(Self.quoted(device))}",
            ok: "Suena en \(device)") { self.loadAirPlay() }
    }

    private func run(_ source: String, ok: String, then: (@MainActor () -> Void)? = nil) {
        guard canAsk else { return }
        MusicModel.script(source, cache: false) { _, error in
            if let error { self.failed(ok, error) } else { self.say(ok) }
            self.refresh()
            then?()
        }
    }

    private func say(_ text: String, for seconds: Double = 2.5) {
        message = text
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            MainActor.assumeIsolated { if self.message == text { self.message = nil } }
        }
    }

    /// Texto seguro dentro de AppleScript.
    private static func quoted(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    func setPreview() {
        isPreview = true
        favorited = true; shuffle = false; repeatMode = .all; volume = 0.6
        playlists = ["Favoritas", "Para trabajar", "Viaje", "Entrenar", "Domingo"]
        airplay = [("MacBook", true), ("Sala", false)]
    }
}
