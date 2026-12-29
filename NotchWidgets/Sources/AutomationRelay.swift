import AppKit
import Carbon

/// Se recupera sola cuando macOS le niega Música a esta copia de la app aunque el permiso esté dado.
///
/// Al iniciar sesión, el servicio de permisos de macOS puede fallar al comprobar la firma de una app
/// (error 100024: demasiados archivos abiertos). Ese "no" queda pegado al proceso hasta que se cierra:
/// ni siquiera cambiar el interruptor en Configuración lo arregla. Una copia nueva sí lo consigue,
/// así que se abre una que comprueba el permiso y, solo si lo tiene, ocupa el lugar de esta.
@MainActor
enum AutomationRelay {
    private static let flag = "--relevo"
    /// Relevos seguidos permitidos, para no reiniciarse sin fin.
    private static let maxRelays = 3
    /// Solo en la app normal (no en los modos de prueba).
    static var isEnabled = false
    private static var lastTry = Date.distantPast
    /// Cuántos relevos llevan a esta copia (0 si se abrió normalmente).
    private static var relays = 0

    // MARK: Copia nueva

    /// Al arrancar. Devuelve false si esta copia solo venía a comprobar y no tiene el permiso.
    static func startIfRelay() -> Bool {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: flag), i + 2 < args.count,
              let pid = pid_t(args[i + 1]), let n = Int(args[i + 2]) else { return true }
        relays = n
        let status = permission()
        Shared.log.notice("relevo \(n): permiso de Música \(status)")
        // -1744: aún no se ha preguntado; esta copia sí puede mostrar la pregunta de macOS.
        guard status == noErr || status == OSStatus(errAEEventWouldRequireUserConsent) else { return false }
        guard let old = NSRunningApplication(processIdentifier: pid) else { return true }
        guard old.bundleIdentifier == Bundle.main.bundleIdentifier else { return false }
        old.terminate()
        let limit = Date().addingTimeInterval(5)
        while kill(pid, 0) == 0, Date() < limit { usleep(50_000) }
        // Mejor seguir con la de antes que dejar dos notch a la vez.
        return kill(pid, 0) != 0
    }

    /// Permiso para controlar Música, sin preguntar al usuario ni enviarle nada a Música.
    private static func permission() -> OSStatus {
        let target = NSAppleEventDescriptor(bundleIdentifier: MusicModelID.bundleID)
        guard let desc = target.aeDesc else { return OSStatus(errAEEventNotPermitted) }
        return AEDeterminePermissionToAutomateTarget(desc, AEEventClass(typeWildCard), AEEventID(typeWildCard), false)
    }

    // MARK: Copia rechazada

    /// macOS acaba de negar el permiso: reintenta enseguida y, si falla, un poco más tarde.
    static func denied(_ music: MusicModel) {
        for delay in [3.0, 20, 60] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak music] in
                MainActor.assumeIsolated { if let music { tryNow(music) } }
            }
        }
    }

    /// Prueba con una copia nueva si esta sigue rechazada (como mucho cada 10 s).
    static func tryNow(_ music: MusicModel) {
        guard isEnabled, music.needsPermission, relays < maxRelays, Date().timeIntervalSince(lastTry) > 10 else { return }
        lastTry = Date()
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = false
        config.addsToRecentItems = false
        config.arguments = [flag, "\(ProcessInfo.processInfo.processIdentifier)", "\(relays + 1)"]
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config)
    }
}
