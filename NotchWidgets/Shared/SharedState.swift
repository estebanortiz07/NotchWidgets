import Foundation
import os

/// Lo que la app comparte con los widgets de escritorio (que corren aparte y en un entorno
/// aislado), a través de una carpeta de grupo. Sin grupo (compilación sin firma) no hace nada.
enum Shared {
    /// "<equipo>.local.notchwidgets": lo escribe build.sh en el Info.plist de los dos lados.
    static let groupID = Bundle.main.object(forInfoDictionaryKey: "NWAppGroup") as? String ?? ""

    static let log = Logger(subsystem: "local.notchwidgets", category: "widgets")

    static let folder: URL? = {
        guard !groupID.isEmpty,
              let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) else { return nil }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    struct Track: Codable, Equatable {
        var title = "", artist = "", album = ""
        var isPlaying = false
        var duration = 0.0
        var position = 0.0
        /// Cuándo se midió `position`.
        var date = Date()
        /// Cambia con cada portada; 0 = sin portada.
        var artID = 0

        func position(at d: Date) -> Double {
            let p = position + (isPlaying ? d.timeIntervalSince(date) : 0)
            return duration > 0 ? min(max(p, 0), duration) : max(p, 0)
        }
    }

    static func readTrack() -> Track? {
        guard let folder, let d = try? Data(contentsOf: folder.appendingPathComponent("musica.json")) else { return nil }
        return try? JSONDecoder().decode(Track.self, from: d)
    }
    static func write(_ t: Track) {
        guard let folder, let d = try? JSONEncoder().encode(t) else { return }
        try? d.write(to: folder.appendingPathComponent("musica.json"), options: .atomic)
    }

    static var artURL: URL? { folder?.appendingPathComponent("portada.jpg") }

    static func readNote() -> String {
        guard let folder else { return "" }
        return (try? String(contentsOf: folder.appendingPathComponent("nota.txt"), encoding: .utf8)) ?? ""
    }
    static func write(note: String) {
        guard let folder else { return }
        try? note.write(to: folder.appendingPathComponent("nota.txt"), atomically: true, encoding: .utf8)
    }

    /// Botones del widget de música: el widget avisa y la app da la orden a Música.
    enum Command: String, CaseIterable {
        case playPause, next, previous
        var notification: Notification.Name { .init("local.notchwidgets.command.\(rawValue)") }
    }
}

enum WidgetKind {
    static let music = "musica", calendar = "calendario", note = "nota"
    static let system = "sistema", countdown = "cuenta", progress = "progreso"
}
