import Foundation

struct LyricLine: Identifiable {
    let id: Int
    let time: Double?   // segundo en que empieza la línea (nil si la letra no está sincronizada)
    let text: String
}

/// Busca la letra de la canción que suena.
/// 1. LRCLIB (lrclib.net): servicio gratuito y abierto con letras sincronizadas.
/// 2. Si no la tiene, la letra guardada dentro de la canción en Música (sin sincronizar).
@MainActor
final class LyricsModel: ObservableObject {
    enum Status { case idle, loading, loaded, notFound }

    @Published private(set) var lines: [LyricLine] = []
    @Published private(set) var isSynced = false
    @Published private(set) var status: Status = .idle

    private var currentKey = ""
    private var cache: [String: (lines: [LyricLine], synced: Bool)] = [:]
    private var task: Task<Void, Never>?

    func load(title: String, artist: String, album: String, duration: Double,
              embedded: @escaping @Sendable () -> String?) {
        let key = "\(title)|\(artist)"
        guard !title.isEmpty, key != currentKey else { return }
        currentKey = key
        task?.cancel()

        if let hit = cache[key] {
            apply(hit.lines, synced: hit.synced)
            return
        }
        lines = []; isSynced = false; status = .loading

        task = Task { [weak self] in
            let found = await Self.fetchLRCLIB(title: title, artist: artist, album: album, duration: duration)
            guard let self, !Task.isCancelled, self.currentKey == key else { return }
            if let found {
                self.cache[key] = found
                self.apply(found.lines, synced: found.synced)
            } else if let text = await Task.detached(operation: { embedded() }).value,
                      !Task.isCancelled, self.currentKey == key, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let plain = Self.plainLines(text)
                self.cache[key] = (plain, false)
                self.apply(plain, synced: false)
            } else {
                self.status = .notFound
            }
        }
    }

    /// Índice de la línea que suena en `position` (solo con letra sincronizada).
    func currentIndex(at position: Double) -> Int? {
        guard isSynced else { return nil }
        var result: Int?
        for line in lines {
            guard let t = line.time else { continue }
            if t <= position + 0.25 { result = line.id } else { break }
        }
        return result
    }

    /// Solo para el modo de prueba (--snapshot).
    func setPreview(_ text: String) {
        let parsed = Self.parseLRC(text)
        apply(parsed, synced: true)
    }

    private func apply(_ newLines: [LyricLine], synced: Bool) {
        lines = newLines
        isSynced = synced
        status = newLines.isEmpty ? .notFound : .loaded
    }

    // MARK: - LRCLIB

    private struct LRCResponse: Decodable {
        let syncedLyrics: String?
        let plainLyrics: String?
        let instrumental: Bool?
    }

    private nonisolated static func fetchLRCLIB(title: String, artist: String, album: String,
                                                duration: Double) async -> (lines: [LyricLine], synced: Bool)? {
        // Coincidencia exacta primero; si no, la búsqueda general.
        var get = URLComponents(string: "https://lrclib.net/api/get")!
        get.queryItems = [
            .init(name: "track_name", value: title),
            .init(name: "artist_name", value: artist),
        ]
        if !album.isEmpty { get.queryItems?.append(.init(name: "album_name", value: album)) }
        if duration > 0 { get.queryItems?.append(.init(name: "duration", value: String(Int(duration.rounded())))) }

        if let r: LRCResponse = await request(get.url!), let parsed = parse(r) { return parsed }

        var search = URLComponents(string: "https://lrclib.net/api/search")!
        search.queryItems = [.init(name: "track_name", value: title), .init(name: "artist_name", value: artist)]
        if let results: [LRCResponse] = await request(search.url!) {
            // Prefiere un resultado con letra sincronizada.
            let best = results.first(where: { !($0.syncedLyrics ?? "").isEmpty }) ?? results.first
            if let best, let parsed = parse(best) { return parsed }
        }
        return nil
    }

    private nonisolated static func request<T: Decodable>(_ url: URL) async -> T? {
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue("NotchWidgets/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private nonisolated static func parse(_ r: LRCResponse) -> (lines: [LyricLine], synced: Bool)? {
        if r.instrumental == true {
            return ([LyricLine(id: 0, time: nil, text: "♪ Instrumental ♪")], false)
        }
        if let lrc = r.syncedLyrics, !lrc.isEmpty {
            let lines = parseLRC(lrc)
            if !lines.isEmpty { return (lines, true) }
        }
        if let plain = r.plainLyrics, !plain.isEmpty { return (plainLines(plain), false) }
        return nil
    }

    /// "[01:23.45] texto" → (83.45, "texto")
    private nonisolated static func parseLRC(_ lrc: String) -> [LyricLine] {
        var out: [(Double, String)] = []
        for raw in lrc.components(separatedBy: .newlines) {
            var rest = Substring(raw)
            var times: [Double] = []
            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close]
                let parts = tag.split(separator: ":")
                if parts.count == 2, let m = Double(parts[0]), let s = Double(parts[1]) {
                    times.append(m * 60 + s)
                }
                rest = rest[rest.index(after: close)...]
            }
            let text = rest.trimmingCharacters(in: .whitespaces)
            for t in times { out.append((t, text)) }
        }
        return out.sorted { $0.0 < $1.0 }
            .enumerated()
            .map { LyricLine(id: $0.offset, time: $0.element.0, text: $0.element.1) }
    }

    private nonisolated static func plainLines(_ text: String) -> [LyricLine] {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .enumerated()
            .map { LyricLine(id: $0.offset, time: nil, text: $0.element) }
    }
}
