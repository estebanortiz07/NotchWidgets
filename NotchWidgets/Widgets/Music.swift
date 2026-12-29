import AppIntents
import AppKit
import SwiftUI
import WidgetKit

struct MusicCommandIntent: AppIntent {
    static let title: LocalizedStringResource = "Controlar Música"
    static let isDiscoverable = false

    @Parameter(title: "Orden") var command: String

    init() { command = Shared.Command.playPause.rawValue }
    init(_ c: Shared.Command) { command = c.rawValue }

    func perform() async throws -> some IntentResult {
        guard let c = Shared.Command(rawValue: command) else { return .result() }
        let before = Shared.readTrack()
        DistributedNotificationCenter.default().postNotificationName(c.notification, object: nil, userInfo: nil, deliverImmediately: true)
        // Espera a que la app escriba el estado nuevo: al terminar, macOS redibuja el widget.
        for _ in 0..<15 {
            try? await Task.sleep(for: .milliseconds(80))
            if Shared.readTrack() != before { break }
        }
        return .result()
    }
}

struct MusicEntry: TimelineEntry {
    var date: Date
    var track: Shared.Track?
    var art: NSImage?
}

struct MusicProvider: TimelineProvider {
    static let sample = Shared.Track(title: "Tu canción", artist: "Artista", album: "Álbum", isPlaying: false, duration: 210, position: 70)

    private func current(_ date: Date = .now) -> MusicEntry {
        var t = Shared.readTrack()
        if t?.title.isEmpty == true { t = nil }
        let art = (t?.artID ?? 0) != 0 ? Shared.artURL.flatMap { NSImage(contentsOf: $0) } : nil
        return MusicEntry(date: date, track: t, art: art)
    }
    func placeholder(in context: Context) -> MusicEntry { MusicEntry(date: .now, track: Self.sample) }
    func getSnapshot(in context: Context, completion: @escaping (MusicEntry) -> Void) {
        let c = current()
        completion(context.isPreview && c.track == nil ? placeholder(in: context) : c)
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<MusicEntry>) -> Void) {
        // La app avisa con cada cambio; no hace falta refrescar por tiempo.
        let e = current()
        Shared.log.notice("widget de música: carpeta \(Shared.folder != nil), canción \(e.track != nil), portada \(e.art != nil)")
        var entries = [e]
        // La barra avanza por pasos que se entregan de una vez (no gastan refrescos): la barra de
        // tiempo de macOS no sirve aquí, porque en «Transparente» pinta igual la parte llena y la vacía.
        if let t = e.track, t.isPlaying, t.duration > 0 {
            let step = max(3, t.duration / 60), left = t.duration - t.position(at: e.date)
            var s = step
            while s < left { entries.append(MusicEntry(date: e.date.addingTimeInterval(s), track: t, art: e.art)); s += step }
        }
        completion(Timeline(entries: entries, policy: .never))
    }
}

struct MusicWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKind.music, provider: MusicProvider()) { MusicWidgetView(entry: $0) }
            .configurationDisplayName("Música")
            .description("La canción que suena en Música, con sus controles.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct MusicWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: MusicEntry

    var body: some View {
        Group {
            if let t = entry.track {
                if family == .systemSmall { small(t) } else { medium(t) }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "music.note").font(.system(size: 30, weight: .medium))
                    Text("No suena nada").font(.system(size: 13, weight: .semibold)).opacity(0.7)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .widgetURL(URL(string: "notchwidgets://musica"))
        .glassWidget()
    }

    @ViewBuilder private func cover(_ side: CGFloat) -> some View {
        Group {
            if let art = entry.art {
                Image(nsImage: art).resizable()
                    .widgetAccentedRenderingMode(.fullColor)   // la portada conserva su color
                    .aspectRatio(contentMode: .fill)
            } else {
                ZStack { Color.white.opacity(0.15); Image(systemName: "music.note").font(.system(size: side * 0.4)) }
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side * 0.17, style: .continuous))
    }

    private func names(_ t: Shared.Track, _ size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(t.title).font(.system(size: size, weight: .bold)).lineLimit(1)
            Text(t.artist).font(.system(size: size - 2, weight: .medium)).opacity(0.7).lineLimit(1)
        }
    }

    private func button(_ c: Shared.Command, _ symbol: String, _ size: CGFloat, _ w: CGFloat, _ h: CGFloat, fill: Double = 0.12) -> some View {
        Button(intent: MusicCommandIntent(c)) {
            Image(systemName: symbol).font(.system(size: size, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(maxWidth: w).frame(height: h)
                .background(Capsule().fill(.white.opacity(fill)))
        }
        .buttonStyle(.plain)
    }

    private func small(_ t: Shared.Track) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            cover(56)
            Spacer(minLength: 0)
            names(t, 13)
            if t.duration > 0 { Bar(value: t.position(at: entry.date) / t.duration, height: 3) }
            HStack(spacing: 6) {
                button(.playPause, t.isPlaying ? "pause.fill" : "play.fill", 13, .infinity, 26, fill: 0.2)
                button(.next, "forward.fill", 12, .infinity, 26)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func medium(_ t: Shared.Track) -> some View {
        HStack(spacing: 14) {
            cover(118)
            VStack(alignment: .leading, spacing: 7) {
                names(t, 16)
                progress(t)
                HStack(spacing: 8) {
                    button(.previous, "backward.fill", 14, .infinity, 30)
                    button(.playPause, t.isPlaying ? "pause.fill" : "play.fill", 17, .infinity, 30, fill: 0.2)
                    button(.next, "forward.fill", 14, .infinity, 30)
                }
            }
        }
    }

    /// La barra y, debajo, lo que va y lo que falta (los segundos los cuenta macOS solo).
    @ViewBuilder private func progress(_ t: Shared.Track) -> some View {
        if t.duration > 0 {
            let start = t.date.addingTimeInterval(-t.position), end = start.addingTimeInterval(t.duration)
            VStack(spacing: 3) {
                Bar(value: t.position(at: entry.date) / t.duration, height: 4)
                HStack(spacing: 0) {
                    if t.isPlaying, end > entry.date {
                        Text(timerInterval: start...end, countsDown: false)
                            .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                        (Text("-") + Text(timerInterval: start...end, countsDown: true))
                            .multilineTextAlignment(.trailing).frame(maxWidth: .infinity, alignment: .trailing)
                    } else {
                        Text(Self.time(t.position(at: entry.date)))
                        Spacer(minLength: 0)
                        Text("-" + Self.time(t.duration - t.position(at: entry.date)))
                    }
                }
                .font(.system(size: 10, weight: .semibold)).monospacedDigit().opacity(0.65)
                .lineLimit(1)
            }
        }
    }

    private static func time(_ s: Double) -> String {
        let n = Int(max(s, 0))
        return String(format: "%d:%02d", n / 60, n % 60)
    }
}
