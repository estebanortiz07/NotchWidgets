import CryptoKit
import Foundation
import Network

// Lo que se dicen el iPad (Ambient) y el Mac (NotchWidgets).
// Este archivo es idéntico en los dos proyectos: si cambias uno, copia el otro.

/// Lo que suena en el Mac.
struct EstadoMac: Codable, Equatable, Sendable {
    var titulo = "", artista = "", album = ""
    var sonando = false
    var posicion = 0.0, duracion = 0.0
    var volumen = 0.5
    var favorita = false, aleatorio = false
    var repetir = "off"            // off, all, one
    var portada = 0                // cambia con cada portada
    var playlists: [String] = []
    var musicaAbierta = false
    var faltaPermiso = false
}

enum Orden: Codable, Equatable, Sendable {
    case reproducirPausar, siguiente, anterior
    case saltar(Double), volumen(Double)
    case favorita, aleatorio, repetir
    case playlist(String)
    case abrirMusica
}

enum Mensaje: Codable, Sendable {
    case estado(EstadoMac)
    case portada(id: Int, jpeg: Data?)
    case orden(Orden)
}

enum Enlace {
    static let servicio = "_notchcontrol._tcp"
    private static let maximo = 4_000_000

    /// Conexión cifrada con el código que muestra el Mac: sin él, nadie más en el wifi puede entrar.
    static func parametros(codigo: String) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let secreto = SymmetricKey(data: Data(limpiar(codigo).utf8))
        let clave = Data(HMAC<SHA256>.authenticationCode(for: Data("notchcontrol-v1".utf8), using: secreto))
        sec_protocol_options_add_pre_shared_key(tls.securityProtocolOptions, dispatch(clave), dispatch(Data("notchcontrol".utf8)))
        sec_protocol_options_append_tls_ciphersuite(
            tls.securityProtocolOptions, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.noDelay = true
        return NWParameters(tls: tls, tcp: tcp)
    }

    private static func dispatch(_ d: Data) -> dispatch_data_t {
        d.withUnsafeBytes { DispatchData(bytes: $0) } as dispatch_data_t
    }

    /// Sin letras que se confunden (0/O, 1/I/L).
    static func codigoNuevo() -> String {
        let letras = Array("23456789ABCDEFGHJKMNPQRSTUVWXYZ")
        return String((0..<8).map { _ in letras.randomElement()! })
    }
    static func limpiar(_ s: String) -> String { s.uppercased().filter { $0.isLetter || $0.isNumber } }
    static func legible(_ s: String) -> String { s.prefix(4) + "-" + s.dropFirst(4) }

    // Cada mensaje va precedido de su tamaño (4 bytes).
    static func enviar(_ m: Mensaje, por c: NWConnection) {
        guard let cuerpo = try? JSONEncoder().encode(m) else { return }
        var largo = UInt32(cuerpo.count).bigEndian
        c.send(content: Data(bytes: &largo, count: 4) + cuerpo, completion: .contentProcessed { _ in })
    }

    static func recibir(de c: NWConnection, _ llego: @escaping @Sendable (Mensaje) -> Void) {
        c.receive(minimumIncompleteLength: 4, maximumLength: 4) { cabeza, _, _, error in
            guard error == nil, let cabeza, cabeza.count == 4 else { c.cancel(); return }
            let largo = cabeza.reduce(0) { $0 << 8 | Int($1) }
            guard largo > 0, largo <= maximo else { c.cancel(); return }
            c.receive(minimumIncompleteLength: largo, maximumLength: largo) { cuerpo, _, _, error in
                guard error == nil, let cuerpo, cuerpo.count == largo else { c.cancel(); return }
                if let m = try? JSONDecoder().decode(Mensaje.self, from: cuerpo) { llego(m) }
                recibir(de: c, llego)
            }
        }
    }
}
