import AppKit
import CoreImage
import AVFoundation
import QuartzCore

// MARK: - Geometría y dibujo del fondo

/// El fondo a pantalla completa (portada fija + video + degradados) se dibuja con Core Animation
/// en tres ventanas que rodean la zona de la foto de usuario y la contraseña de macOS:
///
///     ┌──────────────────────────────┐
///     │           ventana            │
///     │          principal           │
///     ├─────────┬────────┬───────────┤
///     │izquierda│ hueco  │  derecha  │   ← el hueco nunca se tapa: ahí están la foto
///     └─────────┴────────┴───────────┘     y la contraseña, encima del fondo de pantalla
///
/// En el hueco se ve el fondo de pantalla, que la app cambia por la misma imagen fija
/// (`composite`). Las ventanas se desvanecen al acercarse al hueco, así que el video se mueve
/// en toda la pantalla y solo se queda quieto justo detrás de la contraseña.
enum Backdrop {
    /// Zona que se deja libre para la foto, el nombre y la contraseña. Medida sobre una captura
    /// real de la pantalla de bloqueo: la foto llega a ~195 pt desde abajo y el campo con el botón
    /// "?" va de −80 a +113 pt del centro. Se deja margen para "Desbloqueando con Apple Watch",
    /// "Touch ID o contraseña" y los avisos de contraseña incorrecta.
    ///
    /// macOS dibuja el fondo y la contraseña en una misma ventana: lo que se ponga debajo queda
    /// oculto y lo que se ponga encima tapa la contraseña (comprobado con una prueba en la pantalla
    /// bloqueada). Por eso este hueco no puede llevar video; se hace lo más pequeño posible.
    static let holeSize = CGSize(width: 300, height: 215)
    /// Distancia en la que el video se funde con el fondo de pantalla alrededor del hueco.
    static let feather: CGFloat = 45

    /// Franja inferior desenfocada (como en iOS): el video se ve en movimiento pero suave,
    /// así la zona fija del hueco no se distingue del resto.
    static let bandHeight: CGFloat = 360
    /// Hasta aquí (desde abajo) el desenfoque es completo; luego se desvanece hasta `bandHeight`.
    static let bandSolid: CGFloat = 255
    /// La franja se calcula a 1/4 de resolución (es un desenfoque: no se nota).
    static let bandScale: CGFloat = 0.25
    /// Desenfoque, en píxeles de la franja reducida (≈ 7 × 4 = 28 pt).
    static let bandSigma: Double = 7

    /// Hueco en coordenadas de la pantalla (origen abajo a la izquierda).
    static func holeRect(in screen: CGSize) -> CGRect {
        CGRect(x: ((screen.width - holeSize.width) / 2).rounded(), y: 0,
               width: holeSize.width, height: holeSize.height)
    }

    /// Las tres ventanas, en coordenadas de la pantalla (origen abajo a la izquierda).
    static func regions(in screen: CGSize) -> (main: CGRect, left: CGRect, right: CGRect) {
        let hole = holeRect(in: screen)
        return (CGRect(x: 0, y: hole.maxY, width: screen.width, height: screen.height - hole.maxY),
                CGRect(x: 0, y: 0, width: hole.minX, height: hole.maxY),
                CGRect(x: hole.maxX, y: 0, width: screen.width - hole.maxX, height: hole.maxY))
    }

    /// Sombras arriba (para la hora) y abajo (para los controles): (posición desde arriba, opacidad).
    static let shadeStops: [(CGFloat, CGFloat)] = [(0, 0.5), (0.3, 0), (0.55, 0), (1, 0.62)]

    // MARK: Imágenes

    /// Portada a toda pantalla + franja desenfocada + sombras. Es el fondo de pantalla (lo que se
    /// ve en el hueco); las ventanas dibujan lo mismo con capas, así que coinciden.
    nonisolated static func composite(still: CGImage?, band: CGImage?, background: CGColor, screen: CGSize, scale: CGFloat) -> CGImage? {
        let w = Int(screen.width * scale), h = Int(screen.height * scale)
        guard let ctx = context(w, h) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.setFillColor(background)
        ctx.fill(bounds)
        if let still {
            ctx.interpolationQuality = .high
            ctx.draw(still, in: aspectFill(CGSize(width: still.width, height: still.height), in: bounds))
        }
        if let band, let mask = bandMask() {
            let r = CGRect(x: 0, y: 0, width: CGFloat(w), height: bandHeight * scale)
            ctx.saveGState()
            ctx.clip(to: r, mask: mask)
            ctx.interpolationQuality = .medium
            ctx.draw(band, in: r)
            ctx.restoreGState()
        }
        drawShade(in: ctx, bounds: bounds)
        return ctx.makeImage()
    }

    // MARK: Franja desenfocada

    /// Contexto de Core Image (GPU) compartido para los desenfoques.
    nonisolated(unsafe) static let ciContext = CIContext(options: [.cacheIntermediates: false, .name: "notchwidgets.band"])

    /// Franja inferior desenfocada de una imagen (la portada fija o un cuadro del video), con el
    /// mismo encuadre "aspect fill" que se usa en pantalla. Mide `screen.width × bandHeight`
    /// puntos, a `bandScale` de resolución.
    nonisolated static func blurBand(_ image: CIImage, screen: CGSize) -> CGImage? {
        guard let (blurred, band) = bandImage(image, screen: screen) else { return nil }
        return ciContext.createCGImage(blurred, from: band, format: .RGBA8,
                                       colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    /// La franja sin dibujar todavía (receta de Core Image) y su rectángulo.
    /// - fast: escala simple (para cada cuadro del video; con un desenfoque tan grande no se
    ///   nota la diferencia y cuesta mucho menos). La portada fija usa la de alta calidad.
    nonisolated static func bandImage(_ image: CIImage, screen: CGSize, fast: Bool = false) -> (CIImage, CGRect)? {
        let size = image.extent.size
        guard size.width > 0, size.height > 0 else { return nil }
        let target = CGSize(width: (screen.width * bandScale).rounded(), height: (screen.height * bandScale).rounded())
        let s = max(target.width / size.width, target.height / size.height)
        let origin = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        let scaled = fast
            ? origin.transformed(by: CGAffineTransform(scaleX: s, y: s), highQualityDownsample: false)
            : origin.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: s, kCIInputAspectRatioKey: 1])
        let placed = scaled.transformed(by: CGAffineTransform(
            translationX: (target.width - size.width * s) / 2, y: (target.height - size.height * s) / 2))
        let band = CGRect(x: 0, y: 0, width: target.width, height: (bandHeight * bandScale).rounded())
        let blurred = placed.clampedToExtent().applyingGaussianBlur(sigma: bandSigma).cropped(to: band)
        return (blurred, band)
    }

    nonisolated static func blurBand(_ image: CGImage, screen: CGSize) -> CGImage? {
        blurBand(CIImage(cgImage: image), screen: screen)
    }

    /// Opacidad de la franja: completa abajo, se desvanece entre `bandSolid` y `bandHeight`.
    nonisolated static func bandMask() -> CGImage? {
        let h = Int(bandHeight)
        var pixels = [UInt8](repeating: 0, count: h * 4)
        for row in 0..<h {
            let y = bandHeight - (CGFloat(row) + 0.5)          // fila 0 = arriba de la franja
            let t = min(max((bandHeight - y) / (bandHeight - bandSolid), 0), 1)
            let v = UInt8((t * t * (3 - 2 * t) * 255).rounded())
            for c in 0..<4 { pixels[row * 4 + c] = v }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: 1, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Solo las sombras (van encima del video).
    nonisolated static func shade(screen: CGSize) -> CGImage? {
        // Un degradado vertical: basta con 1 px de ancho.
        let h = Int(screen.height)
        guard let ctx = context(1, h) else { return nil }
        drawShade(in: ctx, bounds: CGRect(x: 0, y: 0, width: 1, height: h))
        return ctx.makeImage()
    }

    /// Oscurecido para leer la letra: fuerte arriba y en el centro, nada cerca del hueco
    /// (ahí el fondo de pantalla no se oscurece y no se notaría la unión).
    nonisolated static func dim(screen: CGSize) -> CGImage? {
        let h = Int(screen.height)
        guard let ctx = context(1, h) else { return nil }
        let hole = holeSize.height
        let fadeEnd = hole + feather * 0.4                 // desde abajo: aquí ya no oscurece
        let fadeStart = min(screen.height, hole + feather + 190)
        let stops: [(CGFloat, CGFloat)] = [
            (0, 0.58),
            (1 - fadeStart / screen.height, 0.58),
            (1 - fadeEnd / screen.height, 0),
            (1, 0),
        ]
        drawGradient(stops, in: ctx, bounds: CGRect(x: 0, y: 0, width: 1, height: h))
        return ctx.makeImage()
    }

    /// Máscara de las ventanas: opaca en todas partes y transparente al llegar al hueco,
    /// con un borde suave. Se calcula a 1/4 de resolución (es un degradado suave).
    nonisolated static func mask(screen: CGSize) -> CGImage? {
        let k: CGFloat = 4
        let w = Int(screen.width / k), h = Int(screen.height / k)
        let hole = holeRect(in: screen)
        let radius: CGFloat = 36
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            // Fila 0 de la imagen = arriba de la pantalla.
            let py = (CGFloat(h - 1 - y) + 0.5) * k
            for x in 0..<w {
                let px = (CGFloat(x) + 0.5) * k
                let d = distanceOutside(px, py, hole: hole, radius: radius)
                let t = min(max(d / feather, 0), 1)
                let a = t * t * (3 - 2 * t)                // suavizado
                let v = UInt8((a * 255).rounded())
                let i = (y * w + x) * 4
                pixels[i] = v; pixels[i + 1] = v; pixels[i + 2] = v; pixels[i + 3] = v
            }
        }
        let data = Data(pixels) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Distancia desde un punto hasta el hueco (rectángulo redondeado arriba, abierto hacia abajo).
    private nonisolated static func distanceOutside(_ x: CGFloat, _ y: CGFloat, hole: CGRect, radius: CGFloat) -> CGFloat {
        // Se alarga hacia abajo para que no tenga esquinas redondeadas en el borde de la pantalla.
        let r = CGRect(x: hole.minX, y: hole.minY - 400, width: hole.width, height: hole.height + 400)
        let cx = r.midX, cy = r.midY
        let qx = abs(x - cx) - (r.width / 2 - radius)
        let qy = abs(y - cy) - (r.height / 2 - radius)
        let outside = hypot(max(qx, 0), max(qy, 0))
        let inside = min(max(qx, qy), 0)
        return outside + inside - radius
    }

    nonisolated static func aspectFill(_ size: CGSize, in bounds: CGRect) -> CGRect {
        let s = max(bounds.width / size.width, bounds.height / size.height)
        let w = size.width * s, h = size.height * s
        return CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }

    private nonisolated static func context(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: max(w, 1), height: max(h, 1), bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private nonisolated static func drawShade(in ctx: CGContext, bounds: CGRect) {
        drawGradient(shadeStops, in: ctx, bounds: bounds)
    }

    /// Degradado negro vertical; `stops` van de arriba (0) a abajo (1).
    private nonisolated static func drawGradient(_ stops: [(CGFloat, CGFloat)], in ctx: CGContext, bounds: CGRect) {
        let colors = stops.map { CGColor(gray: 0, alpha: $0.1) } as CFArray
        let locations = stops.map { $0.0 }
        guard let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(), colors: colors, locations: locations) else { return }
        // En CoreGraphics el origen está abajo: "arriba" es maxY.
        ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: bounds.maxY), end: CGPoint(x: 0, y: bounds.minY), options: [])
    }
}

// MARK: - Franja del video, cuadro a cuadro

/// Dibuja la franja desenfocada de cada cuadro del video directamente en superficies de la GPU
/// (IOSurface) que se reutilizan, y la capa las muestra tal cual. Antes cada cuadro se copiaba
/// de la GPU a una imagen nueva en memoria y de vuelta a la pantalla (~13 % de CPU).
/// Solo se usa desde una cola (la de MotionPlayer).
final class BandRenderer: @unchecked Sendable {
    /// Tres superficies que se turnan: mientras la pantalla muestra una, se dibuja otra.
    private var pool: [CVPixelBuffer] = []
    private var next = 0
    private let space = CGColorSpace(name: CGColorSpace.sRGB)!

    func render(_ frame: CVPixelBuffer, screen: CGSize) -> IOSurface? {
        guard let (blurred, rect) = Backdrop.bandImage(CIImage(cvPixelBuffer: frame), screen: screen, fast: true) else { return nil }
        let w = Int(rect.width), h = Int(rect.height)
        if pool.first.map({ CVPixelBufferGetWidth($0) != w || CVPixelBufferGetHeight($0) != h }) ?? true {
            pool = (0..<3).compactMap { _ in
                var pb: CVPixelBuffer?
                CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [
                    kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
                    kCVPixelBufferMetalCompatibilityKey as String: true,
                ] as CFDictionary, &pb)
                return pb
            }
        }
        guard !pool.isEmpty else { return nil }
        let pb = pool[next % pool.count]
        next &+= 1
        Backdrop.ciContext.render(blurred, to: pb, bounds: rect, colorSpace: space)
        return CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue()
    }
}

// MARK: - Vista con capas

/// Dibuja su parte del fondo (`region`) con Core Animation: rápido y sin pasar por SwiftUI.
@MainActor
final class BackdropView: NSView {
    private let content = CALayer()
    private let stillLayer = CALayer()
    private let videoLayer: AVPlayerLayer
    private let blurLayer = CALayer()
    private let blurMask = CALayer()
    private let shadeLayer = CALayer()
    private let dimLayer = CALayer()
    private let maskLayer = CALayer()
    /// La franja de la portada fija; mientras se ve el video, la franja sale de sus cuadros.
    private var stillBand: CGImage?
    private var showingVideoBand = false

    init(region: CGRect, screen: CGSize, scale: CGFloat, player: AVPlayer,
         mask: CGImage?, shade: CGImage?, dim: CGImage?) {
        videoLayer = AVPlayerLayer(player: player)
        super.init(frame: CGRect(origin: .zero, size: region.size))
        let root = CALayer()
        layer = root
        wantsLayer = true
        root.masksToBounds = true

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // La capa "content" mide toda la pantalla y se desplaza: cada ventana muestra su parte.
        content.frame = CGRect(x: -region.minX, y: -region.minY, width: screen.width, height: screen.height)
        content.opacity = 0
        content.backgroundColor = .black
        root.addSublayer(content)

        for l in [stillLayer, shadeLayer, dimLayer, maskLayer] {
            l.frame = content.bounds
            l.contentsGravity = .resize
            l.contentsScale = scale
        }
        stillLayer.contentsGravity = .resizeAspectFill
        videoLayer.frame = content.bounds
        videoLayer.videoGravity = .resizeAspectFill
        videoLayer.opacity = 0
        blurLayer.frame = CGRect(x: 0, y: 0, width: screen.width, height: Backdrop.bandHeight)
        blurLayer.contentsGravity = .resize
        blurLayer.minificationFilter = .linear
        blurLayer.magnificationFilter = .linear
        blurMask.frame = blurLayer.bounds
        blurMask.contentsGravity = .resize
        blurMask.contents = Backdrop.bandMask()
        blurLayer.mask = blurMask
        shadeLayer.contents = shade
        dimLayer.contents = dim
        dimLayer.opacity = 0
        maskLayer.contents = mask

        content.addSublayer(stillLayer)
        content.addSublayer(videoLayer)
        content.addSublayer(blurLayer)
        content.addSublayer(shadeLayer)
        content.addSublayer(dimLayer)
        content.mask = maskLayer
        CATransaction.commit()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Portada fija (debajo del video) y su franja desenfocada. Las sombras van siempre encima.
    func setStill(_ image: CGImage?, band: CGImage?, background: CGColor, animated: Bool) {
        stillBand = band
        if animated {
            for l in [stillLayer] + (showingVideoBand ? [] : [blurLayer]) {
                let t = CATransition()
                t.type = .fade
                t.duration = 0.55
                t.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                l.add(t, forKey: "contents")
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stillLayer.contents = image
        if !showingVideoBand { blurLayer.contents = band }
        content.backgroundColor = background
        CATransaction.commit()
    }

    /// Un cuadro nuevo de la franja desenfocada del video (unas 30 veces por segundo): una
    /// IOSurface (cuadro del video) o un CGImage (portada fija).
    func setVideoBand(_ band: Any?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let band {
            showingVideoBand = true
            blurLayer.contents = band
        } else if showingVideoBand {
            showingVideoBand = false
            blurLayer.contents = stillBand
        }
        CATransaction.commit()
    }

    func setVideoVisible(_ on: Bool) {
        fade(videoLayer, to: on ? 1 : 0, duration: on ? 0.7 : 0.45)
    }

    func setDimmed(_ on: Bool) { fade(dimLayer, to: on ? 1 : 0, duration: 0.45) }

    func setVisible(_ on: Bool) { fade(content, to: on ? 1 : 0, duration: on ? 0.5 : 0.4) }

    private func fade(_ layer: CALayer, to value: Float, duration: CFTimeInterval) {
        let from = layer.presentation()?.opacity ?? layer.opacity
        guard from != value || layer.opacity != value else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = value
        CATransaction.commit()
        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = from
        anim.toValue = value
        anim.duration = duration
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(anim, forKey: "opacity")
    }
}

// MARK: - Imágenes del fondo, preparadas una vez

/// La máscara y los degradados solo dependen del tamaño de la pantalla: se calculan una vez
/// (en segundo plano al abrir la app) y se reutilizan cada vez que se bloquea el Mac.
enum BackdropAssets {
    struct Set: @unchecked Sendable {
        let mask: CGImage?
        let shade: CGImage?
        let dim: CGImage?
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var cache: [String: Set] = [:]

    private static func key(_ size: CGSize) -> String { "\(Int(size.width))x\(Int(size.height))" }

    static func get(_ size: CGSize) -> Set {
        lock.lock(); defer { lock.unlock() }
        if let hit = cache[key(size)] { return hit }
        let made = Set(mask: Backdrop.mask(screen: size), shade: Backdrop.shade(screen: size), dim: Backdrop.dim(screen: size))
        cache[key(size)] = made
        return made
    }

    static func prewarm(_ size: CGSize) {
        DispatchQueue.global(qos: .utility).async { _ = get(size) }
    }
}
