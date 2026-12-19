import AppKit
import UniformTypeIdentifiers

/// Pone temporalmente una imagen como fondo de pantalla y luego devuelve el original.
///
/// macOS dibuja la foto de usuario y la contraseña de la pantalla de bloqueo encima del
/// fondo de pantalla, y ninguna ventana puede taparlas sin ocultarlas. Poniendo de fondo la
/// misma imagen que dibuja la app, la portada llega también detrás de la contraseña.
///
/// Todo el trabajo (codificar la imagen, hablar con el sistema) va en una cola aparte para no
/// frenar las animaciones. El fondo original se guarda en UserDefaults antes de cambiarlo, así
/// que si la app se cierra de golpe, al volver a abrirse lo restaura (`restoreIfNeeded`).
enum WallpaperSwap {
    private static let savedKey = "savedWallpaper"
    static let enabledKey = "lockScreenCoverWallpaper"
    private static let queue = DispatchQueue(label: "notchwidgets.wallpaper", qos: .userInitiated)

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    private static var folder: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NotchWidgets/LockCover", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var isApplied: Bool { UserDefaults.standard.dictionary(forKey: savedKey) != nil }

    /// Guarda la imagen en disco (en segundo plano) y devuelve su archivo.
    static func prepare(_ image: CGImage, completion: @escaping @Sendable (URL?) -> Void) {
        nonisolated(unsafe) let img = image
        queue.async {
            // Nombre nuevo cada vez: macOS guarda en caché el fondo por URL.
            // JPEG de alta calidad: se codifica varias veces más rápido que PNG, así el fondo
            // cambia casi a la vez que las ventanas al pasar de canción.
            let url = folder.appendingPathComponent("cover-\(UUID().uuidString).jpg")
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
                completion(nil); return
            }
            CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
            completion(CGImageDestinationFinalize(dest) ? url : nil)
        }
    }

    /// Pone `url` como fondo de la pantalla `screenID`.
    static func apply(_ url: URL, screenID: String) {
        guard isEnabled else { return }
        queue.async {
            let ws = NSWorkspace.shared
            guard let screen = screen(for: screenID) else { return }
            // Guarda el original solo la primera vez (al cambiar de canción no se pisa).
            if !isApplied, let original = ws.desktopImageURL(for: screen) {
                let opts = ws.desktopImageOptions(for: screen) ?? [:]
                var saved: [String: Any] = ["url": original.absoluteString, "screen": screenID]
                if let scaling = opts[.imageScaling] as? Int { saved["scaling"] = scaling }
                if let clip = opts[.allowClipping] as? Bool { saved["clip"] = clip }
                if let color = opts[.fillColor] as? NSColor,
                   let data = try? NSKeyedArchiver.archivedData(withRootObject: color, requiringSecureCoding: true) {
                    saved["fill"] = data
                }
                UserDefaults.standard.set(saved, forKey: savedKey)
            }
            do {
                try ws.setDesktopImageURL(url, for: screen, options: [
                    .imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue,
                    .allowClipping: true,
                ])
            } catch {
                NSLog("NotchWidgets: no se pudo cambiar el fondo: \(error)")
            }
        }
    }

    /// Devuelve el fondo original, si lo habíamos cambiado. `wait` lo hace antes de volver
    /// (al cerrar la app). `keeping`: imágenes preparadas que no se deben borrar.
    static func restoreIfNeeded(wait: Bool = false, keeping: [URL] = []) {
        let work = { restoreNow(keeping: keeping) }
        if wait { queue.sync(execute: work) } else { queue.async(execute: work) }
    }

    private static func restoreNow(keeping: [URL]) {
        defer { cleanup(keeping: keeping) }
        guard let saved = UserDefaults.standard.dictionary(forKey: savedKey),
              let urlString = saved["url"] as? String,
              let url = URL(string: urlString) else { return }
        let ws = NSWorkspace.shared
        var opts: [NSWorkspace.DesktopImageOptionKey: Any] = [:]
        if let s = saved["scaling"] as? Int { opts[.imageScaling] = s }
        if let c = saved["clip"] as? Bool { opts[.allowClipping] = c }
        if let data = saved["fill"] as? Data,
           let color = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data) {
            opts[.fillColor] = color
        }
        if let screen = screen(for: saved["screen"] as? String ?? "") {
            do {
                try ws.setDesktopImageURL(url, for: screen, options: opts)
            } catch {
                NSLog("NotchWidgets: no se pudo restaurar el fondo: \(error)")
                return  // conserva lo guardado para intentarlo de nuevo
            }
        }
        UserDefaults.standard.removeObject(forKey: savedKey)
    }

    private static func cleanup(keeping keep: [URL]) {
        // Nunca borra el archivo que sigue puesto de fondo.
        var names = Set(keep.map(\.lastPathComponent))
        for s in NSScreen.screens {
            if let u = NSWorkspace.shared.desktopImageURL(for: s) { names.insert(u.lastPathComponent) }
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for f in files where !names.contains(f.lastPathComponent) {
            try? FileManager.default.removeItem(at: f)
        }
    }

    static func screenID(_ screen: NSScreen) -> String {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.stringValue ?? "main"
    }

    private static func screen(for id: String) -> NSScreen? {
        NSScreen.screens.first { screenID($0) == id }
            ?? NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main
    }
}
