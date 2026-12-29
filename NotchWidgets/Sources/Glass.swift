import SwiftUI

// MARK: - Liquid Glass
//
// Un solo lugar para el cristal de toda la app. En macOS 26 o posterior es el Liquid Glass del
// sistema (refracta y desenfoca lo que hay detrás y respeta el ajuste de transparencia del
// usuario); en versiones anteriores, un relleno translúcido parecido.

extension View {
    /// Cristal flotante: paneles y botones sueltos.
    /// - dim: cuánto se oscurece, para que el texto blanco se lea sobre fondos claros.
    @ViewBuilder
    func liquidGlass<S: InsettableShape>(in shape: S, clear: Bool = true, dim: Double = 0.25) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect((clear ? Glass.clear : Glass.regular).tint(.black.opacity(dim)).interactive(), in: shape)
                .glassRim(shape, strength: 0.8)
        } else {
            background(shape.fill(.ultraThinMaterial))
                .background(shape.fill(.black.opacity(dim)))
                .overlay(shape.strokeBorder(.white.opacity(0.16)))
        }
    }

    /// Pieza dentro de un panel de cristal. No es otro cristal (el cristal no puede refractar
    /// cristal): es un relleno casi transparente con el borde iluminado desde arriba.
    func glassInset<S: InsettableShape>(in shape: S, fill: Double = 0.07) -> some View {
        background(shape.fill(.white.opacity(fill))).glassRim(shape)
    }

    /// Borde de luz: brilla arriba a la izquierda, se apaga en medio y vuelve un poco abajo.
    func glassRim<S: InsettableShape>(_ shape: S, strength: Double = 1) -> some View {
        overlay {
            shape.strokeBorder(
                LinearGradient(stops: [
                    .init(color: .white.opacity(0.42 * strength), location: 0),
                    .init(color: .white.opacity(0.10 * strength), location: 0.4),
                    .init(color: .white.opacity(0.06 * strength), location: 0.65),
                    .init(color: .white.opacity(0.24 * strength), location: 1),
                ], startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: 0.75)
            .allowsHitTesting(false)
        }
    }
}

/// Fondo del notch: negro cuando está cerrado (se confunde con el notch físico). Al abrirse es
/// cristal con un degradado: negro arriba, pegado al notch, y cada vez más transparente al bajar.
struct NotchBackground: View {
    var open: Bool
    var size: CGSize
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    var notchSize: CGSize
    var hasNotch: Bool

    /// Cuánto negro hay a cada altura con el notch abierto.
    private static let fade: [(at: CGFloat, black: Double)] =
        [(0, 1), (0.14, 0.94), (0.32, 0.76), (0.52, 0.50), (0.74, 0.26), (1, 0.08)]

    var body: some View {
        let shape = NotchShape(topRadius: topRadius, bottomRadius: bottomRadius)
        ZStack(alignment: .top) {
            Group {
                glass(shape)
                // Mismos puntos abierto y cerrado (todo negro): así el degradado aparece con la
                // misma animación con la que crece el notch.
                shape.fill(LinearGradient(stops: Self.fade.map { .init(color: .black.opacity(open ? $0.black : 1), location: $0.at) },
                                          startPoint: .top, endPoint: .bottom))
                // Borde de luz: nace en los lados y brilla en las esquinas de abajo.
                shape.stroke(LinearGradient(stops: [.init(color: .clear, location: 0.15),
                                                    .init(color: .white.opacity(0.12), location: 0.5),
                                                    .init(color: .white.opacity(0.38), location: 1)],
                                            startPoint: .top, endPoint: .bottom), lineWidth: 0.75)
                    .opacity(open ? 1 : 0)
            }
            .frame(width: size.width + topRadius * 2, height: size.height)
            if hasNotch {
                NotchShape(topRadius: 6, bottomRadius: 10)
                    .fill(.black)
                    .frame(width: notchSize.width + 12, height: notchSize.height)
            }
        }
    }

    @ViewBuilder private func glass(_ shape: NotchShape) -> some View {
        if #available(macOS 26.0, *) {
            // Siempre presente (sin efecto al estar cerrado) para que crezca con la misma animación.
            Color.clear.glassEffect(open ? .regular : .identity, in: shape)
        } else {
            shape.fill(.ultraThinMaterial).opacity(open ? 1 : 0)
        }
    }
}
