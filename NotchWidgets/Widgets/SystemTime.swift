import AppIntents
import IOKit.ps
import SwiftUI
import WidgetKit

// MARK: - Sistema

struct SystemInfo {
    var battery: Double?, charging = false
    var memory = 0.0
    var disk = 0.0, freeBytes: Int64 = 0
    var boot = Date()

    static func read() -> SystemInfo {
        var s = SystemInfo()
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for src in list {
                guard let d = IOPSGetPowerSourceDescription(info, src)?.takeUnretainedValue() as? [String: Any],
                      d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                      let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
                s.battery = Double(cur) / Double(max)
                s.charging = d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            }
        }
        // Memoria usada como la cuenta Monitor de Actividad: de apps + fija + comprimida.
        var vm = vm_statistics64()
        var n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let ok = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &n) }
        }
        if ok == KERN_SUCCESS {
            let pages = Int64(vm.internal_page_count) - Int64(vm.purgeable_count) + Int64(vm.wire_count) + Int64(vm.compressor_page_count)
            s.memory = Double(pages) * Double(getpagesize()) / Double(ProcessInfo.processInfo.physicalMemory)
        }
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        if let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys),
           let total = v.volumeTotalCapacity, let free = v.volumeAvailableCapacityForImportantUsage, total > 0 {
            s.freeBytes = free
            s.disk = 1 - Double(free) / Double(total)
        }
        var tv = timeval(), size = MemoryLayout<timeval>.size
        if sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0 { s.boot = Date(timeIntervalSince1970: Double(tv.tv_sec)) }
        return s
    }
}

struct SystemEntry: TimelineEntry { var date: Date; var info: SystemInfo }

struct SystemProvider: TimelineProvider {
    func placeholder(in context: Context) -> SystemEntry { .init(date: .now, info: .read()) }
    func getSnapshot(in context: Context, completion: @escaping (SystemEntry) -> Void) { completion(placeholder(in: context)) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<SystemEntry>) -> Void) {
        completion(Timeline(entries: [placeholder(in: context)], policy: .after(.now.addingTimeInterval(15 * 60))))
    }
}

struct SystemWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKind.system, provider: SystemProvider()) { SystemWidgetView(info: $0.info, date: $0.date) }
            .configurationDisplayName("Mi Mac")
            .description("Batería, memoria, disco y tiempo encendido.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct SystemWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let info: SystemInfo
    let date: Date

    private var free: String { ByteCountFormatter.string(fromByteCount: info.freeBytes, countStyle: .file) }
    private var uptime: String {
        let h = Int(date.timeIntervalSince(info.boot) / 3600)
        return h >= 24 ? "\(h / 24) d \(h % 24) h" : "\(h) h"
    }

    var body: some View {
        Group {
            if family == .systemSmall {
                Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                    GridRow {
                        gauge(info.battery ?? 0, info.charging ? "bolt.fill" : "battery.75percent", 5)
                        gauge(info.memory, "memorychip", 5)
                    }
                    GridRow {
                        gauge(info.disk, "internaldrive", 5)
                        VStack(spacing: 2) {
                            Image(systemName: "power").font(.system(size: 13, weight: .semibold))
                            Text(uptime).font(.system(size: 11, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
                        }
                    }
                }
            } else {
                HStack(spacing: 16) {
                    column(info.battery ?? 0, info.charging ? "bolt.fill" : "battery.75percent", "Batería", info.charging ? "Con cargador" : "Sin cargador")
                    column(info.memory, "memorychip", "Memoria", "en uso")
                    column(info.disk, "internaldrive", "Disco", "\(free) libres")
                }
                .frame(maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    Text("Encendido hace \(uptime)").font(.system(size: 10, weight: .medium)).opacity(0.55)
                }
            }
        }
        .widgetURL(URL(string: "notchwidgets://sistema"))
        .glassWidget()
    }

    private func gauge(_ v: Double, _ symbol: String, _ line: CGFloat) -> some View {
        Ring(value: v, lineWidth: line) {
            VStack(spacing: 0) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                Text("\(Int((v * 100).rounded()))").font(.system(size: 13, weight: .bold)).monospacedDigit()
            }
        }
    }

    private func column(_ v: Double, _ symbol: String, _ name: String, _ detail: String) -> some View {
        VStack(spacing: 5) {
            gauge(v, symbol, 6).frame(width: 62, height: 62)
            VStack(spacing: 0) {
                Text(name).font(.system(size: 12, weight: .bold))
                Text(detail).font(.system(size: 10, weight: .medium)).opacity(0.65).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 14)
    }
}

// MARK: - Cuenta regresiva

struct CountdownConfig: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Cuenta regresiva"
    static let description = IntentDescription("Cuántos días faltan para una fecha.")
    @Parameter(title: "Nombre", default: "Año nuevo") var name: String
    @Parameter(title: "Fecha", kind: .date) var target: Date?
}

struct CountdownEntry: TimelineEntry { var date: Date; var name: String; var target: Date }

struct CountdownProvider: AppIntentTimelineProvider {
    private func entry(_ c: CountdownConfig, _ date: Date = .now) -> CountdownEntry {
        let cal = Calendar.current
        let newYear = cal.date(from: DateComponents(year: cal.component(.year, from: date) + 1, month: 1, day: 1))!
        return .init(date: date, name: c.name, target: cal.startOfDay(for: c.target ?? newYear))
    }
    func placeholder(in context: Context) -> CountdownEntry { entry(CountdownConfig()) }
    func snapshot(for c: CountdownConfig, in context: Context) async -> CountdownEntry { entry(c) }
    func timeline(for c: CountdownConfig, in context: Context) async -> Timeline<CountdownEntry> {
        let cal = Calendar.current
        return Timeline(entries: [entry(c)], policy: .after(cal.startOfDay(for: cal.date(byAdding: .day, value: 1, to: .now)!)))
    }
}

struct CountdownWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetKind.countdown, intent: CountdownConfig.self, provider: CountdownProvider()) { e in
            CountdownWidgetView(entry: e)
        }
        .configurationDisplayName("Cuenta regresiva")
        .description("Días que faltan para una fecha. Clic derecho › Editar para elegirla.")
        .supportedFamilies([.systemSmall])
    }
}

// MARK: - Progreso del tiempo

struct ProgressProvider: TimelineProvider {
    func placeholder(in context: Context) -> SimpleEntry { .init(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (SimpleEntry) -> Void) { completion(.init(date: .now)) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<SimpleEntry>) -> Void) {
        // Todo se calcula con la hora: se entregan 12 horas de una vez, sin gastar refrescos.
        let e = (0..<48).map { SimpleEntry(date: .now.addingTimeInterval(Double($0) * 900)) }
        completion(Timeline(entries: e, policy: .atEnd))
    }
}

struct ProgressWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKind.progress, provider: ProgressProvider()) { e in
            ProgressWidgetView(date: e.date)
        }
        .configurationDisplayName("Progreso")
        .description("Cuánto va del día, la semana, el mes y el año.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct CountdownWidgetView: View {
    let entry: CountdownEntry
    var body: some View {
        let cal = Calendar.current
        let e = entry
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: e.date), to: e.target).day ?? 0
        return VStack(alignment: .leading, spacing: 0) {
            WidgetTitle(text: e.name)
            Spacer(minLength: 0)
            Text(days == 0 ? "Hoy" : "\(abs(days))")
                .font(.system(size: 60, weight: .light)).minimumScaleFactor(0.5).lineLimit(1)
                .contentTransition(.numericText())
                .widgetAccentable()
            Text(days == 0 ? "¡Es el día!" : days > 0 ? (days == 1 ? "día para llegar" : "días para llegar") : (days == -1 ? "día desde entonces" : "días desde entonces"))
                .font(.system(size: 13, weight: .semibold)).opacity(0.8)
            Text(e.target, format: .dateTime.day().month(.wide).year())
                .font(.system(size: 11, weight: .medium)).opacity(0.55).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .glassWidget()
    }
}

struct ProgressWidgetView: View {
    let date: Date
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WidgetTitle(text: "Progreso")
            Spacer(minLength: 6)
            VStack(spacing: 9) {
                line("Día", .day, date)
                line("Semana", .weekOfYear, date)
                line("Mes", .month, date)
                line("Año", .year, date)
            }
        }
        .glassWidget()
    }

    private func line(_ name: String, _ unit: Calendar.Component, _ date: Date) -> some View {
        let i = Calendar.current.dateInterval(of: unit, for: date)
        let v = i.map { date.timeIntervalSince($0.start) / $0.duration } ?? 0
        return VStack(spacing: 3) {
            HStack {
                Text(name).font(.system(size: 11, weight: .semibold))
                Spacer()
                Text("\(Int(v * 100)) %").font(.system(size: 11, weight: .bold)).monospacedDigit().opacity(0.8)
            }
            Bar(value: v, height: 4)
        }
    }
}
