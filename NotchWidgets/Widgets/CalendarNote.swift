import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Calendario

private let offsetKey = "mesMostrado"

struct ChangeMonthIntent: AppIntent {
    static let title: LocalizedStringResource = "Cambiar de mes"
    static let isDiscoverable = false
    /// Meses a sumar; 0 vuelve al actual.
    @Parameter(title: "Meses") var delta: Int
    init() { delta = 0 }
    init(_ d: Int) { delta = d }
    func perform() async throws -> some IntentResult {
        let d = UserDefaults.standard
        d.set(delta == 0 ? 0 : d.integer(forKey: offsetKey) + delta, forKey: offsetKey)
        d.set(Date(), forKey: offsetKey + ".fecha")
        return .result()
    }
}

struct CalendarEntry: TimelineEntry { var date: Date; var offset: Int }

struct CalendarProvider: TimelineProvider {
    func placeholder(in context: Context) -> CalendarEntry { .init(date: .now, offset: 0) }
    func getSnapshot(in context: Context, completion: @escaping (CalendarEntry) -> Void) { completion(placeholder(in: context)) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<CalendarEntry>) -> Void) {
        let now = Date(), cal = Calendar.current, d = UserDefaults.standard
        let midnight = cal.startOfDay(for: cal.date(byAdding: .day, value: 1, to: now)!)
        var offset = d.integer(forKey: offsetKey)
        let touched = d.object(forKey: offsetKey + ".fecha") as? Date ?? .distantPast
        let back = touched.addingTimeInterval(300)        // a los 5 minutos vuelve solo al mes actual
        if back <= now { offset = 0; d.set(0, forKey: offsetKey) }
        var entries = [CalendarEntry(date: now, offset: offset)]
        if offset != 0, back < midnight { entries.append(.init(date: back, offset: 0)) }
        completion(Timeline(entries: entries, policy: .after(midnight)))
    }
}

struct CalendarWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKind.calendar, provider: CalendarProvider()) { CalendarWidgetView(entry: $0) }
            .configurationDisplayName("Calendario con meses")
            .description("El mes, con flechas para avanzar o retroceder.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct CalendarWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: CalendarEntry
    private let cal = Calendar.current

    private var month: Date {
        let start = cal.dateInterval(of: .month, for: entry.date)!.start
        return cal.date(byAdding: .month, value: entry.offset, to: start)!
    }
    private var symbols: [String] {
        let s = cal.veryShortStandaloneWeekdaySymbols, i = cal.firstWeekday - 1
        return Array(s[i...] + s[..<i])
    }
    private var weeks: [[Int?]] {
        let lead = (cal.component(.weekday, from: month) - cal.firstWeekday + 7) % 7
        var c: [Int?] = Array(repeating: nil, count: lead) + cal.range(of: .day, in: .month, for: month)!.map { $0 }
        while c.count % 7 != 0 { c.append(nil) }
        return stride(from: 0, to: c.count, by: 7).map { Array(c[$0..<$0 + 7]) }
    }

    var body: some View {
        Group {
            if family == .systemSmall {
                grid
            } else {
                HStack(spacing: 18) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(entry.date, format: .dateTime.weekday(.wide)).textCase(.uppercase)
                            .font(.system(size: 12, weight: .bold)).opacity(0.75)
                        Text(entry.date, format: .dateTime.day())
                            .font(.system(size: 58, weight: .light)).widgetAccentable()
                        Spacer(minLength: 0)
                        Text("Semana \(Calendar(identifier: .iso8601).component(.weekOfYear, from: entry.date))")
                            .font(.system(size: 11, weight: .semibold)).opacity(0.65)
                        Text("Día \(cal.ordinality(of: .day, in: .year, for: entry.date) ?? 0) del año")
                            .font(.system(size: 11, weight: .medium)).opacity(0.65)
                    }
                    .frame(width: 100, alignment: .leading)
                    grid
                }
            }
        }
        .widgetURL(URL(string: "notchwidgets://calendario"))
        .glassWidget()
    }

    private var grid: some View {
        let today = entry.offset == 0 ? cal.component(.day, from: entry.date) : -1
        let sameYear = cal.isDate(month, equalTo: entry.date, toGranularity: .year)
        return VStack(spacing: 0) {
            HStack(spacing: 3) {
                Button(intent: ChangeMonthIntent(0)) {
                    Group {
                        if sameYear { Text(month, format: .dateTime.month(.wide)) }
                        else { Text(month, format: .dateTime.month(.abbreviated).year()) }
                    }
                    .textCase(.uppercase).font(.system(size: 11, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
                }
                Spacer(minLength: 0)
                arrow(-1, "chevron.left")
                arrow(1, "chevron.right")
            }
            .buttonStyle(.plain)
            .padding(.bottom, 3)
            row { i in Text(symbols[i]).font(.system(size: 9, weight: .semibold)).opacity(0.6) }
            ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                row { i in
                    let day = week[i], isToday = day != nil && day == today
                    let weekend = [1, 7].contains((cal.firstWeekday - 1 + i) % 7 + 1)
                    // El día de hoy: círculo lleno con el número recortado, así se lee igual
                    // cuando macOS pinta todo el widget en un solo tono.
                    ZStack {
                        if isToday {
                            Circle().fill(.white).frame(width: 18, height: 18)
                                .overlay(Text("\(day!)").font(.system(size: 10.5, weight: .bold)).blendMode(.destinationOut))
                                .compositingGroup()
                        } else {
                            Text(day.map { "\($0)" } ?? "").font(.system(size: 10.5, weight: .semibold)).opacity(weekend ? 0.55 : 1)
                        }
                    }
                    .monospacedDigit()
                }
            }
        }
    }

    private func arrow(_ d: Int, _ symbol: String) -> some View {
        Button(intent: ChangeMonthIntent(d)) {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold))
                .frame(width: 22, height: 17).background(Capsule().fill(.white.opacity(0.14)))
        }
    }

    private func row(@ViewBuilder _ cell: @escaping (Int) -> some View) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<7, id: \.self) { i in cell(i).frame(maxWidth: .infinity) }
        }
        .frame(maxHeight: .infinity)
    }
}

// MARK: - Nota

struct NoteEntry: TimelineEntry { var date: Date; var text: String }

struct NoteProvider: TimelineProvider {
    func placeholder(in context: Context) -> NoteEntry { .init(date: .now, text: "Recoger la ropa\nLlamar a mamá") }
    func getSnapshot(in context: Context, completion: @escaping (NoteEntry) -> Void) {
        let t = Shared.readNote()
        completion(context.isPreview && t.isEmpty ? placeholder(in: context) : .init(date: .now, text: t))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<NoteEntry>) -> Void) {
        let t = Shared.readNote()
        Shared.log.notice("widget de nota: carpeta \(Shared.folder != nil), \(t.count) letras")
        completion(Timeline(entries: [.init(date: .now, text: t)], policy: .never))
    }
}

struct NoteWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKind.note, provider: NoteProvider()) { e in
            NoteWidgetView(text: e.text)
        }
        .configurationDisplayName("Nota rápida")
        .description("La misma nota del notch. Tócala para editarla.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct NoteWidgetView: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                WidgetTitle(text: "Nota")
                Spacer()
                Image(systemName: "square.and.pencil").font(.system(size: 12, weight: .semibold)).opacity(0.7)
            }
            Text(text.isEmpty ? "Toca para escribir" : text)
                .font(.system(size: 13, weight: .medium))
                .opacity(text.isEmpty ? 0.55 : 0.95)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .widgetURL(URL(string: "notchwidgets://nota"))
        .glassWidget()
    }
}
