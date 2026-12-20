import Foundation
import Carbon

/// Órdenes directas a Música con Apple Events, sin pasar por AppleScript.
///
/// Son mucho más rápidas (no hay que compilar ni interpretar nada) y van por su propia cola:
/// mientras Música tarda en entregar una portada, reproducir/pausar o cambiar de canción
/// responden igual al instante.
enum MusicEvents {
    /// Botones y saltos.
    static let controls = DispatchQueue(label: "notchwidgets.controls", qos: .userInteractive)
    /// Portadas (pueden tardar si Música la está descargando).
    static let artwork = DispatchQueue(label: "notchwidgets.artwork", qos: .userInitiated)

    enum Command: String { case playPause = "PlPs", next = "Next", previous = "Prev" }

    static func code(_ s: String) -> FourCharCode { s.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) } }

    /// Envía una orden de reproducción. Devuelve el código de error (-1743: falta el permiso).
    @discardableResult
    static func send(_ command: Command) -> Int? {
        perform(event("hook", command.rawValue), wait: false).1
    }

    /// Salta a un segundo de la canción actual.
    @discardableResult
    static func setPosition(_ seconds: Double) -> Int? {
        let e = event("core", "setd")
        e.setParam(property("pPos", of: .null()), forKeyword: AEKeyword(keyDirectObject))
        e.setParam(NSAppleEventDescriptor(double: seconds), forKeyword: code("data"))
        return perform(e, wait: false).1
    }

    /// Nombre de la canción actual, si es un archivo propio (no de Apple Music) y los datos de su
    /// primera portada. En canciones de Apple Music ("URL track") Música a veces entrega la
    /// portada de otra canción anterior, así que para esas la portada se toma del catálogo.
    static func currentArtwork() -> (name: String?, isLocalFile: Bool, data: Data?) {
        let track = property("pTrk", of: .null())
        let name = get(property("pnam", of: track))?.stringValue
        let cls = get(property("pcls", of: track))?.typeCodeValue
        let isLocal = cls == code("cFlT") || cls == code("cShT")
        let art = NSAppleEventDescriptor.record().coerce(toDescriptorType: DescType(typeObjectSpecifier))!
        art.setDescriptor(NSAppleEventDescriptor(typeCode: code("cArt")), forKeyword: AEKeyword(keyAEDesiredClass))
        art.setDescriptor(NSAppleEventDescriptor(enumCode: DescType(formAbsolutePosition)), forKeyword: AEKeyword(keyAEKeyForm))
        art.setDescriptor(NSAppleEventDescriptor(int32: 1), forKeyword: AEKeyword(keyAEKeyData))
        art.setDescriptor(track, forKeyword: AEKeyword(keyAEContainer))
        let data = get(property("pRaw", of: art))?.data
        return (name, isLocal, data?.isEmpty == false ? data : nil)
    }

    /// La canción que suena es un archivo propio o compartido (no de Apple Music).
    static func currentIsLocalFile() -> Bool {
        let cls = get(property("pcls", of: property("pTrk", of: .null())))?.typeCodeValue
        return cls == code("cFlT") || cls == code("cShT")
    }

    /// Muestra y selecciona en Música la canción que suena (en la biblioteca o en la cola).
    @discardableResult
    static func revealCurrentTrack() -> Int? {
        let e = event("hook", "Revl")
        e.setParam(property("pTrk", of: .null()), forKeyword: AEKeyword(keyDirectObject))
        return perform(e, wait: true).1
    }

    // MARK: - Piezas

    private static func get(_ spec: NSAppleEventDescriptor) -> NSAppleEventDescriptor? {
        let e = event("core", "getd")
        e.setParam(spec, forKeyword: AEKeyword(keyDirectObject))
        return perform(e, wait: true).0?.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))
    }

    private static func property(_ prop: String, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        let spec = NSAppleEventDescriptor.record().coerce(toDescriptorType: DescType(typeObjectSpecifier))!
        spec.setDescriptor(NSAppleEventDescriptor(typeCode: DescType(cProperty)), forKeyword: AEKeyword(keyAEDesiredClass))
        spec.setDescriptor(NSAppleEventDescriptor(enumCode: DescType(formPropertyID)), forKeyword: AEKeyword(keyAEKeyForm))
        spec.setDescriptor(NSAppleEventDescriptor(typeCode: code(prop)), forKeyword: AEKeyword(keyAEKeyData))
        spec.setDescriptor(container, forKeyword: AEKeyword(keyAEContainer))
        return spec
    }

    private static func event(_ cls: String, _ id: String) -> NSAppleEventDescriptor {
        NSAppleEventDescriptor(eventClass: code(cls), eventID: code(id),
                               targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: MusicModelID.bundleID),
                               returnID: AEReturnID(kAutoGenerateReturnID),
                               transactionID: AETransactionID(kAnyTransactionID))
    }

    private static func perform(_ e: NSAppleEventDescriptor, wait: Bool) -> (NSAppleEventDescriptor?, Int?) {
        do {
            let reply = try e.sendEvent(options: wait ? [.waitForReply] : [.noReply], timeout: wait ? 6 : 2)
            if let err = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber)), err.int32Value != 0 {
                return (nil, Int(err.int32Value))
            }
            return (reply, nil)
        } catch {
            return (nil, (error as NSError).code)
        }
    }
}

/// Identificador de Música sin depender del actor principal.
enum MusicModelID { static let bundleID = "com.apple.Music" }
