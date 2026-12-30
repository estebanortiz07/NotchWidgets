import AppKit
import Combine
import Network

/// Deja que el iPad (la app Ambient) vea y controle la música de este Mac por el wifi.
///
/// Apagado de fábrica: se activa en el menú de la barra. La conexión va cifrada y solo entra quien
/// tenga el código. Desde el iPad solo se pueden dar las órdenes de música de `Orden`.
@MainActor
final class ControlRemoto {
    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: "controlRemoto") }
        set { UserDefaults.standard.set(newValue, forKey: "controlRemoto") }
    }
    private static var codigo: String {
        if let c = UserDefaults.standard.string(forKey: "controlRemotoCodigo") { return c }
        let c = Enlace.codigoNuevo()
        UserDefaults.standard.set(c, forKey: "controlRemotoCodigo")
        return c
    }

    private let music: MusicModel
    private var puerta: NWListener?
    private var clientes: [ObjectIdentifier: NWConnection] = [:]
    private var avisos: Set<AnyCancellable> = []
    private var ultimo: EstadoMac?
    private var medido = Date()
    private var ultimaPortada = -1
    private var cancion = ""

    init(music: MusicModel) {
        self.music = music
        if Self.isEnabled { abrir() }
    }

    // MARK: - Menú

    var titulo: String { Self.isEnabled ? "Control desde el iPad: \(Enlace.legible(Self.codigo))" : "Control desde el iPad" }

    func alternar() {
        if !Self.isEnabled { Self.isEnabled = true; abrir() }
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Código: \(Enlace.legible(Self.codigo))"
        a.informativeText = clientes.isEmpty
            ? "Escríbelo en Ambient, en Ajustes. El iPad y el Mac deben estar en el mismo wifi."
            : "Hay un iPad conectado."
        a.addButton(withTitle: "Listo"); a.addButton(withTitle: "Desactivar"); a.addButton(withTitle: "Cambiar código")
        switch a.runModal() {
        case .alertSecondButtonReturn: Self.isEnabled = false; cerrar()
        case .alertThirdButtonReturn:
            UserDefaults.standard.removeObject(forKey: "controlRemotoCodigo")
            cerrar(); abrir(); alternar()
        default: break
        }
    }

    // MARK: - Conexión

    private func abrir() {
        guard puerta == nil, let l = try? NWListener(using: Enlace.parametros(codigo: Self.codigo)) else { return }
        l.service = NWListener.Service(name: Host.current().localizedName, type: Enlace.servicio)
        l.newConnectionHandler = { [weak self] c in MainActor.assumeIsolated { self?.llego(c) } }
        l.stateUpdateHandler = { [weak self] s in
            MainActor.assumeIsolated {
                guard let self, self.puerta === l, case .failed = s else { return }
                self.cerrar()
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                    MainActor.assumeIsolated { if Self.isEnabled { self.abrir() } }
                }
            }
        }
        l.start(queue: .main)
        puerta = l
        // Cualquier cambio de la música, agrupado: así una canción nueva es un solo mensaje.
        music.objectWillChange.merge(with: music.extras.objectWillChange)
            .debounce(for: .milliseconds(120), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.avisar() } }
            .store(in: &avisos)
    }

    private func cerrar() {
        avisos.removeAll()
        puerta?.cancel(); puerta = nil
        clientes.values.forEach { $0.cancel() }
        clientes.removeAll()
    }

    private func llego(_ c: NWConnection) {
        guard clientes.count < 4 else { c.cancel(); return }
        let id = ObjectIdentifier(c)
        clientes[id] = c
        c.stateUpdateHandler = { [weak self] s in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch s {
                case .ready:
                    Enlace.enviar(.estado(self.estado()), por: c)
                    Enlace.enviar(self.portada(), por: c)
                    Enlace.recibir(de: c) { m in
                        DispatchQueue.main.async { MainActor.assumeIsolated { if case .orden(let o) = m { self.cumplir(o) } } }
                    }
                    self.music.refresh(); self.music.extras.refresh(); self.music.extras.loadPlaylists()
                case .failed, .cancelled:
                    self.clientes[id] = nil
                    c.cancel()
                default: break
                }
            }
        }
        c.start(queue: .main)
    }

    private func avisar() {
        guard !clientes.isEmpty else { return }
        if music.trackKey != cancion {
            cancion = music.trackKey
            music.extras.refresh()
            if music.extras.playlists.isEmpty { music.extras.loadPlaylists() }
        }
        let e = estado()
        // El avance lo calcula el iPad: solo se manda si algo cambió o si hubo un salto.
        var igual = e; igual.posicion = ultimo?.posicion ?? 0
        if igual != ultimo || abs(e.posicion - esperada()) > 1.5 {
            ultimo = e; medido = Date()
            clientes.values.forEach { Enlace.enviar(.estado(e), por: $0) }
        }
        if music.artworkID != ultimaPortada {
            ultimaPortada = music.artworkID
            let p = portada()
            clientes.values.forEach { Enlace.enviar(p, por: $0) }
        }
    }

    private func esperada() -> Double {
        guard let u = ultimo else { return -100 }
        return u.posicion + (u.sonando ? Date().timeIntervalSince(medido) : 0)
    }

    private func estado() -> EstadoMac {
        EstadoMac(titulo: music.title, artista: music.artist, album: music.album, sonando: music.isPlaying,
                  posicion: music.position(), duracion: music.duration, volumen: music.extras.volume,
                  favorita: music.extras.favorited, aleatorio: music.extras.shuffle,
                  repetir: music.extras.repeatMode == .off ? "off" : music.extras.repeatMode == .all ? "all" : "one",
                  portada: music.artworkID, playlists: music.extras.playlists,
                  musicaAbierta: music.isMusicRunning, faltaPermiso: music.needsPermission)
    }

    private func portada() -> Mensaje {
        var jpeg: Data?
        if let cg = music.artwork?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            jpeg = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.85])
        }
        return .portada(id: music.artworkID, jpeg: jpeg)
    }

    // MARK: - Órdenes del iPad

    private func cumplir(_ o: Orden) {
        switch o {
        case .reproducirPausar: music.playPause()
        case .siguiente: music.next()
        case .anterior: music.previous()
        case .saltar(let s): if s.isFinite { music.seek(to: s) }
        case .volumen(let v): if v.isFinite { music.extras.setVolume(v) }
        case .favorita: music.extras.toggleFavorite()
        case .aleatorio: music.extras.toggleShuffle()
        case .repetir: music.extras.cycleRepeat()
        case .playlist(let n): music.extras.play(playlist: n)
        case .abrirMusica:
            music.openMusic()
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.music.refresh(); self.music.extras.refresh(); self.music.extras.loadPlaylists()
                    self.avisar()
                }
            }
        }
    }
}
