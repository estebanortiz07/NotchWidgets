import AppKit

/// Pone temporalmente una imagen como fondo de pantalla y luego devuelve el original.
///
/// macOS dibuja la pantalla de bloqueo con el fondo de pantalla, incluida la zona de la
/// foto de usuario y la contraseña, que ninguna ventana puede tapar sin ocultarlas.
/// Cambiando el fondo, la portada llega también detrás de la contraseña.
///
/// El fondo original se guarda en UserDefaults antes de cambiarlo, así que si la app
/// se cierra de golpe, al volver a abrirse lo restaura (`restoreIfNeeded`).
@MainActor
enum WallpaperSwap {
    private static let savedKey = "savedWallpaper"
    static let enabledKey = "lockScreenCoverWallpaper"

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

    static var isApplied: Bool { UserDefaults.standard.dictionary(forKey: savedKey) != nil }

    /// Pone `image` como fondo de `screen`. La imagen ya debe tener el tamaño de la pantalla.
    static func apply(_ image: NSImage, on screen: NSScreen) {
        guard isEnabled, let png = pngData(image) else { return }
        let ws = NSWorkspace.shared

        // Guarda el original solo la primera vez (al cambiar de canción no se pisa).
        if !isApplied, let original = ws.desktopImageURL(for: screen) {
            let opts = ws.desktopImageOptions(for: screen) ?? [:]
            var saved: [String: Any] = ["url": original.absoluteString, "screen": screenID(screen)]
            if let scaling = opts[.imageScaling] as? Int { saved["scaling"] = scaling }
            if let clip = opts[.allowClipping] as? Bool { saved["clip"] = clip }
            if let color = opts[.fillColor] as? NSColor,
               let data = try? NSKeyedArchiver.archivedData(withRootObject: color, requiringSecureCoding: true) {
                saved["fill"] = data
            }
            UserDefaults.standard.set(saved, forKey: savedKey)
        }

        // Nombre nuevo cada vez: macOS guarda en caché el fondo por URL.
        let url = folder.appendingPathComponent("cover-\(UUID().uuidString).png")
        do {
            try png.write(to: url)
            try ws.setDesktopImageURL(url, for: screen, options: [
                .imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue,
                .allowClipping: true,
            ])
            cleanup(keeping: url)
        } catch {
            NSLog("NotchWidgets: no se pudo cambiar el fondo: \(error)")
        }
    }

    /// Devuelve el fondo original, si lo habíamos cambiado.
    static func restoreIfNeeded() {
        guard let saved = UserDefaults.standard.dictionary(forKey: savedKey),
              let urlString = saved["url"] as? String,
              let url = URL(string: urlString) else { return }
        let ws = NSWorkspace.shared
        let screen = NSScreen.screens.first { screenID($0) == saved["screen"] as? String }
            ?? NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main

        var opts: [NSWorkspace.DesktopImageOptionKey: Any] = [:]
        if let s = saved["scaling"] as? Int { opts[.imageScaling] = s }
        if let c = saved["clip"] as? Bool { opts[.allowClipping] = c }
        if let data = saved["fill"] as? Data,
           let color = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data) {
            opts[.fillColor] = color
        }
        if let screen {
            do {
                try ws.setDesktopImageURL(url, for: screen, options: opts)
            } catch {
                NSLog("NotchWidgets: no se pudo restaurar el fondo: \(error)")
                return  // conserva lo guardado para intentarlo de nuevo
            }
        }
        UserDefaults.standard.removeObject(forKey: savedKey)
        cleanup(keeping: nil)
    }

    private static func cleanup(keeping keep: URL?) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for f in files where f.lastPathComponent != keep?.lastPathComponent {
            try? FileManager.default.removeItem(at: f)
        }
    }

    private static func screenID(_ screen: NSScreen) -> String {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.stringValue ?? "main"
    }

    private static func pngData(_ image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}
