import AppKit
import EventKit
import IOKit.ps

// Datos de los widgets sin caja (ver DeskWidgets). Cada modelo solo trabaja mientras su widget
// está puesto y se ve: con ventanas encima, el escritorio no gasta nada.

@MainActor
class DeskModel: ObservableObject {
    /// Cada cuánto se actualiza, en segundos.
    var interval: Double { 60 }
    private var timer: Timer?
    private var last = Date.distantPast

    final func setActive(_ on: Bool) {
        if on, timer == nil {
            if Date().timeIntervalSince(last) >= interval * 0.9 { tick() }
            let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
            t.tolerance = interval * 0.1
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else if !on {
            timer?.invalidate(); timer = nil
        }
    }
    final func tick() { last = Date(); update() }
    func update() {}

    /// Falló una descarga: otro intento en un minuto, sin esperar al siguiente turno.
    final func retrySoon(_ what: String) {
        Shared.log.notice("widget sin caja: no se pudo leer \(what, privacy: .public)")
        last = .distantPast
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
            MainActor.assumeIsolated { if let self, self.timer != nil, self.last == .distantPast { self.tick() } }
        }
    }
}

// MARK: - Sistema

final class DeskStats: DeskModel {
    override var interval: Double { 5 }
    @Published private(set) var cores: [Double] = []
    @Published private(set) var cpu = 0.0
    @Published private(set) var usedMemory = 0.0       // bytes
    let totalMemory = Double(ProcessInfo.processInfo.physicalMemory)
    @Published private(set) var thermal = ProcessInfo.processInfo.thermalState
    @Published private(set) var down = 0.0             // bytes por segundo
    @Published private(set) var up = 0.0
    private var lastTicks: [[UInt32]] = []
    private var lastNet: (down: UInt64, up: UInt64, at: Date)?

    override func update() {
        readCPU(); readMemory(); readNet()
        let t = ProcessInfo.processInfo.thermalState
        if thermal != t { thermal = t }
    }

    private func readCPU() {
        var n: natural_t = 0, info: processor_info_array_t?, count: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &n, &info, &count) == KERN_SUCCESS, let info else { return }
        defer { vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)), vm_size_t(Int(count) * MemoryLayout<integer_t>.stride)) }
        let ticks = (0..<Int(n)).map { c in (0..<Int(CPU_STATE_MAX)).map { UInt32(bitPattern: info[c * Int(CPU_STATE_MAX) + $0]) } }
        if lastTicks.count == ticks.count {
            let new: [Double] = zip(ticks, lastTicks).map { now, old in
                let d = zip(now, old).map { Double($0 &- $1) }, total = d.reduce(0, +)
                return total > 0 ? 1 - d[Int(CPU_STATE_IDLE)] / total : 0
            }
            // Redondeado a lo que se alcanza a ver: si no cambió, no se redibuja nada.
            let seen = new.map { ($0 * 12).rounded() / 12 }, total = (new.reduce(0, +) / Double(max(new.count, 1)) * 100).rounded() / 100
            if cores != seen { cores = seen }
            if cpu != total { cpu = total }
        } else {
            cores = ticks.map { _ in 0 }
        }
        lastTicks = ticks
    }

    /// Como la cuenta Monitor de Actividad: de apps + fija + comprimida.
    private func readMemory() {
        var vm = vm_statistics64()
        var n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let ok = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &n) }
        }
        guard ok == KERN_SUCCESS else { return }
        let pages = Int64(vm.internal_page_count) - Int64(vm.purgeable_count) + Int64(vm.wire_count) + Int64(vm.compressor_page_count)
        let used = (Double(pages) * Double(getpagesize()) / 107_374_182.4).rounded() * 107_374_182.4      // a 0,1 GB
        if usedMemory != used { usedMemory = used }
    }

    private func readNet() {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return }
        defer { freeifaddrs(list) }
        var d: UInt64 = 0, u: UInt64 = 0
        var p = list
        while let i = p {
            // en0, en1…: Wi-Fi y Ethernet (sin contar dos veces lo que pasa por una VPN).
            if i.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), String(cString: i.pointee.ifa_name).hasPrefix("en"),
               let data = i.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) {
                d += UInt64(data.pointee.ifi_ibytes); u += UInt64(data.pointee.ifi_obytes)
            }
            p = i.pointee.ifa_next
        }
        let now = Date()
        if let l = lastNet {
            let t = max(now.timeIntervalSince(l.at), 0.5)
            // Los contadores son de 32 bits: si dan la vuelta, se salta esa lectura.
            func seen(_ v: Double) -> Double { v >= 1_000_000 ? (v / 100_000).rounded() * 100_000 : (v / 1000).rounded() * 1000 }
            if d >= l.down { let v = seen(Double(d - l.down) / t); if v != down { down = v } }
            if u >= l.up { let v = seen(Double(u - l.up) / t); if v != up { up = v } }
        }
        lastNet = (d, u, now)
    }

    func setPreview() {
        cores = [0.32, 0.18, 0.74, 0.52, 0.2, 0.41]; cpu = 0.4; usedMemory = totalMemory * 0.68; down = 2_400_000; up = 180_000
    }
}

// MARK: - Apps que más usan

final class DeskApps: DeskModel {
    struct Item: Identifiable, Equatable { var id: String { name }; var name: String; var memory: Double; var cpu: Double }
    override var interval: Double { 10 }
    @Published private(set) var items: [Item] = []
    private let queue = DispatchQueue(label: "notchwidgets.apps", qos: .utility)
    private nonisolated(unsafe) var paths: [pid_t: String] = [:]
    private nonisolated(unsafe) var names: [String: String] = [:]
    private nonisolated(unsafe) var lastTimes: [String: UInt64] = [:]
    private nonisolated(unsafe) var lastAt = Date.distantPast

    override func update() {
        queue.async { [weak self] in
            guard let self else { return }
            let r = self.read()
            DispatchQueue.main.async { MainActor.assumeIsolated { if self.items != r { self.items = r } } }
        }
    }

    /// Suma cada app con sus procesos ayudantes (están dentro del mismo .app). Solo desde `queue`.
    private nonisolated func read() -> [Item] {
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let n = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride)))
        var memory: [String: UInt64] = [:], times: [String: UInt64] = [:], alive: [pid_t: String] = [:]
        var buf = [CChar](repeating: 0, count: 4096)
        for pid in pids.prefix(max(n, 0)) where pid > 0 {
            let app: String
            if let known = paths[pid] { app = known } else {
                let path = proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : ""
                app = path.range(of: ".app/").map { String(path[..<$0.lowerBound]) } ?? ""
            }
            alive[pid] = app
            guard !app.isEmpty else { continue }
            var r = rusage_info_v4()
            let ok = withUnsafeMutablePointer(to: &r) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            guard ok == 0 else { continue }
            memory[app, default: 0] += r.ri_phys_footprint
            times[app, default: 0] += r.ri_user_time + r.ri_system_time
        }
        paths = alive
        let now = Date(), dt = now.timeIntervalSince(lastAt)
        var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)
        let total = Double(ProcessInfo.processInfo.physicalMemory), cores = Double(ProcessInfo.processInfo.activeProcessorCount)
        let items = memory.sorted { $0.value > $1.value }.prefix(5).map { app, bytes in
            let d = times[app]!.subtractingReportingOverflow(lastTimes[app] ?? times[app]!)
            let secs = d.overflow ? 0 : Double(d.partialValue) * Double(tb.numer) / Double(tb.denom) / 1e9
            let name = names[app] ?? FileManager.default.displayName(atPath: app + ".app").replacingOccurrences(of: ".app", with: "")
            names[app] = name
            func pct(_ v: Double) -> Double { (v * 100).rounded() / 100 }
            return Item(name: name, memory: pct(Double(bytes) / total), cpu: pct(min(secs / max(dt, 0.5) / cores, 1)))
        }
        lastTimes = times; lastAt = now
        return items
    }

    func setPreview() {
        items = [("Safari", 0.22, 0.13), ("Slack", 0.11, 0.05), ("Música", 0.06, 0.04), ("Mail", 0.05, 0.02), ("Notas", 0.03, 0.01)]
            .map { Item(name: $0.0, memory: $0.1, cpu: $0.2) }
    }
}

// MARK: - Batería y discos

final class DeskPower: DeskModel {
    struct Disk: Identifiable, Equatable { var id: String { name }; var name: String; var free: Int64; var total: Int64 }
    override var interval: Double { 60 }
    @Published private(set) var battery = BatteryInfo.read()
    @Published private(set) var minutesLeft: Int?
    @Published private(set) var disks: [Disk] = []

    override func update() {
        battery = BatteryInfo.read()
        let t = IOPSGetTimeRemainingEstimate()          // negativo: calculando o con cargador
        minutesLeft = t > 0 ? Int(t / 60) : nil
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
            let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: .skipHiddenVolumes) ?? []
            let d: [Disk] = urls.compactMap {
                guard let v = try? $0.resourceValues(forKeys: Set(keys)), let total = v.volumeTotalCapacity, total > 0 else { return nil }
                let important = v.volumeAvailableCapacityForImportantUsage ?? 0
                return Disk(name: v.volumeName ?? "Disco", free: important > 0 ? important : Int64(v.volumeAvailableCapacity ?? 0), total: Int64(total))
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { if let self, self.disks != d { self.disks = d } } }
        }
    }
    func setPreview() {
        battery = BatteryInfo(percent: 55, isCharging: false, onAC: false); minutesLeft = 200
        disks = [Disk(name: "Macintosh HD", free: 96_000_000_000, total: 256_000_000_000), Disk(name: "Copia", free: 90_000_000_000, total: 500_000_000_000)]
    }
}

// MARK: - Clima (Open-Meteo, gratis y sin cuenta)

final class DeskWeather: DeskModel {
    struct Day: Identifiable, Equatable { var id: Date { date }; var date: Date; var code: Int; var max: Double; var min: Double }
    override var interval: Double { 30 * 60 }
    @Published private(set) var place = ""
    @Published private(set) var now: Double?
    @Published private(set) var days: [Day] = []
    @Published private(set) var code = 3
    private var isPreview = false
    let city: String
    init(city: String) { self.city = city }

    /// La ciudad que eligió el usuario o, si no, la de la zona horaria del Mac (no usa la ubicación).
    static func city(_ c: String) -> String {
        c.isEmpty ? (TimeZone.current.identifier.split(separator: "/").last.map(String.init) ?? "Bogota").replacingOccurrences(of: "_", with: " ") : c
    }

    private struct Geo: Decodable { struct R: Decodable { var name: String; var latitude, longitude: Double }; var results: [R]? }
    private struct Forecast: Decodable {
        struct C: Decodable { var temperature_2m: Double; var weather_code: Int? }
        struct D: Decodable { var time: [String]; var weather_code: [Int?]; var temperature_2m_max: [Double?]; var temperature_2m_min: [Double?] }
        var current: C; var daily: D
    }

    override func update() {
        guard !isPreview else { return }
        let city = self.city
        let fahrenheit = Locale.current.measurementSystem == .us
        Task {
            var g = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
            g.queryItems = [.init(name: "name", value: city), .init(name: "count", value: "1"), .init(name: "language", value: "es")]
            guard let (gd, _) = try? await URLSession.shared.data(from: g.url!),
                  let r = (try? JSONDecoder().decode(Geo.self, from: gd))?.results?.first else { self.retrySoon("la ciudad del clima"); return }
            var f = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
            f.queryItems = [.init(name: "latitude", value: "\(r.latitude)"), .init(name: "longitude", value: "\(r.longitude)"),
                            .init(name: "current", value: "temperature_2m,weather_code"), .init(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min"),
                            .init(name: "timezone", value: "auto"), .init(name: "temperature_unit", value: fahrenheit ? "fahrenheit" : "celsius")]
            guard let (fd, _) = try? await URLSession.shared.data(from: f.url!),
                  let w = try? JSONDecoder().decode(Forecast.self, from: fd) else { self.retrySoon("el clima"); return }
            let parse = DateFormatter(); parse.locale = Locale(identifier: "en_US_POSIX"); parse.dateFormat = "yyyy-MM-dd"
            self.place = r.name
            self.now = w.current.temperature_2m
            self.code = w.current.weather_code ?? w.daily.weather_code.first.flatMap { $0 } ?? 3
            let d = w.daily, n = min(d.time.count, d.weather_code.count, d.temperature_2m_max.count, d.temperature_2m_min.count)
            self.days = (0..<n).compactMap { i in
                guard let t = parse.date(from: d.time[i]), let c = d.weather_code[i], let hi = d.temperature_2m_max[i], let lo = d.temperature_2m_min[i] else { return nil }
                return Day(date: t, code: c, max: hi, min: lo)
            }
        }
    }

    /// Código del tiempo (OMM) → en palabras.
    static func words(_ code: Int) -> String {
        switch code {
        case 0: return "Despejado"
        case 1, 2: return "Algo nublado"
        case 3: return "Nublado"
        case 45, 48: return "Niebla"
        case 51...57: return "Llovizna"
        case 61...67, 80...82: return "Lluvia"
        case 71...77, 85, 86: return "Nieve"
        case 95...99: return "Tormenta"
        default: return "Nublado"
        }
    }
    /// Código del tiempo (OMM) → símbolo.
    static func symbol(_ code: Int) -> String {
        switch code {
        case 0: return "sun.max.fill"
        case 1, 2: return "cloud.sun.fill"
        case 3: return "cloud.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51...57: return "cloud.drizzle.fill"
        case 61...67, 80...82: return "cloud.rain.fill"
        case 71...77, 85, 86: return "cloud.snow.fill"
        case 95...99: return "cloud.bolt.rain.fill"
        default: return "cloud.fill"
        }
    }
    func setPreview() {
        isPreview = true; place = "Bogotá"; now = 19; code = 2
        let c = [0, 2, 3, 61, 0, 95, 1], t: [Double] = [21, 22, 20, 18, 23, 19, 21]
        days = c.indices.map { Day(date: Calendar.current.date(byAdding: .day, value: $0, to: .now)!, code: c[$0], max: t[$0], min: t[$0] - 9) }
    }
}

// MARK: - Bolsa (gráfico público de Yahoo Finanzas)

final class DeskStock: DeskModel {
    override var interval: Double { 5 * 60 }
    @Published private(set) var symbol = ""
    @Published private(set) var name = ""
    @Published private(set) var price: Double?
    @Published private(set) var previous: Double?
    @Published private(set) var points: [Double] = []
    private var isPreview = false

    let chosen: String
    init(symbol: String) { chosen = symbol.isEmpty ? "AAPL" : symbol.uppercased() }
    private struct Reply: Decodable {
        struct Chart: Decodable { var result: [R]? }
        struct R: Decodable { var meta: Meta; var indicators: Ind }
        struct Meta: Decodable { var symbol: String; var shortName: String?; var regularMarketPrice: Double?; var chartPreviousClose: Double? }
        struct Ind: Decodable { var quote: [Q] }
        struct Q: Decodable { var close: [Double?]? }
        var chart: Chart
    }
    override func update() {
        guard !isPreview else { return }
        let s = chosen
        guard let path = s.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: ".-"))),
              let url = URL(string: "https://query1.finance.yahoo.com/v8/finance/chart/\(path)?range=1d&interval=15m") else { return }
        var req = URLRequest(url: url); req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        Task {
            guard let (d, _) = try? await URLSession.shared.data(for: req),
                  let r = (try? JSONDecoder().decode(Reply.self, from: d))?.chart.result?.first else {
                if self.symbol != s { self.symbol = s; self.name = "Sin datos"; self.price = nil; self.points = [] }
                self.retrySoon("la bolsa")
                return
            }
            self.symbol = r.meta.symbol; self.name = r.meta.shortName ?? ""
            self.price = r.meta.regularMarketPrice; self.previous = r.meta.chartPreviousClose
            self.points = r.indicators.quote.first?.close?.compactMap { $0 } ?? []
        }
    }
    func setPreview() {
        isPreview = true; symbol = "AAPL"; name = "Apple Inc."; price = 343.76; previous = 341.2
        points = (0..<26).map { (i: Int) -> Double in
            let x = Double(i), bump: Double = i % 3 == 0 ? 0.7 : 0
            return 341 + 2.4 * sin(x / 4) + x * 0.06 + bump
        }
    }
}

// MARK: - Agenda (Calendario y Recordatorios)

final class DeskAgenda: DeskModel {
    struct Item: Identifiable, Equatable { var id: String; var title: String; var detail: String; var color: NSColor; var date: Date }
    override var interval: Double { 5 * 60 }
    @Published private(set) var items: [Item] = []
    @Published private(set) var title = "Hoy"
    @Published private(set) var allowed = DeskAgenda.hasAccess
    /// Solo si hay un widget de agenda: abrirlo conecta con el Calendario.
    private lazy var store = EKEventStore()
    private var observer: NSObjectProtocol?
    private var isPreview = false

    private static var hasAccess: Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess || EKEventStore.authorizationStatus(for: .reminder) == .fullAccess
    }

    /// Solo cuando el usuario toca el botón: macOS pregunta y él decide.
    func requestAccess() {
        if EKEventStore.authorizationStatus(for: .event) == .denied,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url); return
        }
        Task {
            _ = try? await store.requestFullAccessToEvents()
            _ = try? await store.requestFullAccessToReminders()
            self.update()
        }
    }

    override func update() {
        guard !isPreview else { return }
        if allowed != Self.hasAccess { allowed = Self.hasAccess }
        guard allowed else { return }
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            }
        }
        let cal = Calendar.current, now = Date()
        let today = cal.startOfDay(for: now), tomorrow = cal.date(byAdding: .day, value: 1, to: today)!
        var found: [Item] = []
        func events(_ from: Date, _ to: Date) -> [Item] {
            guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
            return store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: nil))
                .filter { $0.endDate > now }
                .map { Item(id: $0.eventIdentifier ?? UUID().uuidString, title: $0.title ?? "Sin título",
                            detail: $0.isAllDay ? "Todo el día" : $0.startDate.formatted(date: .omitted, time: .shortened),
                            color: $0.calendar?.color ?? .systemBlue, date: $0.startDate) }
        }
        found = events(today, tomorrow)
        let nextDay = events(tomorrow, cal.date(byAdding: .day, value: 1, to: tomorrow)!)
        guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else { publish(found, nextDay); return }
        let p = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: tomorrow, calendars: nil)
        let base = found
        store.fetchReminders(matching: p) { [weak self] list in
            let r = (list ?? []).map { x -> Item in
                let due = x.dueDateComponents.flatMap { Calendar.current.date(from: $0) } ?? now
                let hasTime = x.dueDateComponents?.hour != nil
                return Item(id: x.calendarItemIdentifier, title: x.title ?? "Recordatorio",
                            detail: due < today ? "Pendiente" : hasTime ? "Recordatorio, " + due.formatted(date: .omitted, time: .shortened) : "Recordatorio",
                            color: x.calendar?.color ?? .systemOrange, date: due)
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.publish(base + r, nextDay) } }
        }
    }

    private func publish(_ today: [Item], _ next: [Item]) {
        let useNext = today.isEmpty && !next.isEmpty
        title = useNext ? "Mañana" : "Hoy"
        let r = Array((useNext ? next : today).sorted { $0.date < $1.date }.prefix(6))
        if r != items { items = r }
    }
    func setPreview() {
        isPreview = true; allowed = true
        let samples: [(String, String, NSColor)] = [
            ("Reunión con Juliana", "9:00", .systemBlue), ("Entregar el informe", "Recordatorio, 11:30", .systemPink),
            ("Almuerzo con Tomás", "12:30", .systemGreen), ("Llamar al electricista", "Recordatorio, 16:00", .systemOrange)]
        items = samples.map { Item(id: $0.0, title: $0.0, detail: $0.1, color: $0.2, date: .now) }
    }
}
