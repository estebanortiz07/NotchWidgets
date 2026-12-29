import AppKit
import IOKit.ps

@MainActor
final class NotchModel: ObservableObject {
    @Published var isExpanded = false
    @Published var notchSize = CGSize(width: 190, height: 32)
    @Published var hasNotch = true
    @Published var battery: BatteryInfo? = BatteryInfo.read()
    /// Meses que avanzaste (+) o retrocediste (-) en el calendario.
    @Published var calendarMonthOffset = 0
    var screen: NSScreen?
    /// Cierra el notch (lo pone la app al arrancar).
    var collapse: (() -> Void)?

    /// Tamaño del notch abierto (sin contar las curvas superiores).
    var expandedSize: CGSize { CGSize(width: 760, height: notchSize.height + 172) }

    /// La ventana es fija y lo bastante grande para el estado abierto.
    var windowSize: CGSize { CGSize(width: expandedSize.width + 80, height: expandedSize.height + 60) }
}

/// Devuelve a macOS la memoria que quedó libre después de soltar algo grande (la tienda, las
/// portadas del bloqueo): si no, el sistema la sigue contando como de la app.
enum Memory {
    static func giveBack(after seconds: Double = 1.5) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) { malloc_zone_pressure_relief(nil, 0) }
    }
}

struct BatteryInfo: Equatable {
    var percent: Int
    var isCharging: Bool
    var onAC: Bool

    static func read() -> BatteryInfo? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let desc = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  (desc[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
                  let current = desc[kIOPSCurrentCapacityKey] as? Int,
                  let max = desc[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            return BatteryInfo(
                percent: Int((Double(current) / Double(max) * 100).rounded()),
                isCharging: desc[kIOPSIsChargingKey] as? Bool ?? false,
                onAC: (desc[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            )
        }
        return nil
    }

    var symbol: String {
        if isCharging { return "battery.100percent.bolt" }
        switch percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}

extension NSScreen {
    /// Dónde va el notch: la pantalla que lo tiene; si no (p. ej. una resolución que deja el notch
    /// fuera), la integrada del MacBook; y si no hay, la principal. Así no salta a un monitor
    /// externo solo porque tenga la ventana activa.
    static var widgetScreen: NSScreen {
        screens.first { $0.safeAreaInsets.top > 0 }
            ?? screens.first {
                guard let id = $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
                return CGDisplayIsBuiltin(id.uint32Value) != 0
            }
            ?? main ?? screens[0]
    }
}
