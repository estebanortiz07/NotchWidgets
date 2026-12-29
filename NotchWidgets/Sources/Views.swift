import SwiftUI

// MARK: - Forma del notch

/// Rectángulo negro con curvas "hacia afuera" arriba (para fundirse con la barra de menús)
/// y esquinas redondeadas abajo, como el Dynamic Island.
struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        let t = topRadius, b = bottomRadius
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + t, y: r.minY + t), control: CGPoint(x: r.minX + t, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + t, y: r.maxY - b))
        p.addQuadCurve(to: CGPoint(x: r.minX + t + b, y: r.maxY), control: CGPoint(x: r.minX + t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t - b, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - t, y: r.maxY - b), control: CGPoint(x: r.maxX - t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t, y: r.minY + t))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - t, y: r.minY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Vista raíz

struct NotchRootView: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var music: MusicModel

    private var showMusicEars: Bool { music.isPlaying }

    private let earWidth: CGFloat = 62

    private var size: CGSize {
        if model.isExpanded { return model.expandedSize }
        if showMusicEars {
            return CGSize(width: model.notchSize.width + earWidth * 2, height: model.notchSize.height)
        }
        return model.notchSize
    }

    private var topRadius: CGFloat { model.isExpanded ? 14 : 6 }
    private var bottomRadius: CGFloat { model.isExpanded ? 30 : 10 }

    /// Abrir: un poco de rebote. Cerrar: más rápido y sin rebote, para que se sienta ágil.
    private static let openSpring = Animation.spring(response: 0.36, dampingFraction: 0.8)
    private static let closeSpring = Animation.spring(response: 0.28, dampingFraction: 0.95)

    var body: some View {
        let open = model.isExpanded
        ZStack(alignment: .top) {
            NotchBackground(open: open, size: size, topRadius: topRadius, bottomRadius: bottomRadius,
                            notchSize: model.notchSize, hasNotch: model.hasNotch)

            ZStack(alignment: .top) {
                // El contenido abierto vive siempre (no se crea ni se destruye en cada apertura,
                // que era lo más caro); solo se muestra u oculta.
                ExpandedView(model: model, music: music, isActive: open)
                    .frame(width: model.expandedSize.width, height: model.expandedSize.height, alignment: .top)
                    .compositingGroup()
                    .opacity(open ? 1 : 0)
                    .scaleEffect(open ? 1 : 0.97, anchor: .top)
                    // Al cerrar se apaga enseguida, antes de que el notch se encoja; al abrir
                    // aparece cuando el notch ya está creciendo.
                    .animation(open ? .easeOut(duration: 0.2).delay(0.07) : .easeIn(duration: 0.08), value: open)
                    .allowsHitTesting(open)
                    .accessibilityHidden(!open)

                if showMusicEars && !open {
                    MusicEars(music: music, notchWidth: model.notchSize.width, earWidth: earWidth)
                        .frame(height: model.notchSize.height)
                        .transition(.opacity.animation(.easeInOut(duration: 0.15)))
                }
            }
            // Todo el contenido queda recortado a la forma negra: nada puede asomarse fuera
            // mientras el notch se abre o se cierra.
            .frame(width: size.width, height: size.height, alignment: .top)
            .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: bottomRadius, bottomTrailingRadius: bottomRadius,
                                              style: .continuous))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(open ? Self.openSpring : Self.closeSpring, value: open)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: showMusicEars)
        .preferredColorScheme(.dark)
    }
}

// MARK: - Notch abierto

struct ExpandedView: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var music: MusicModel
    /// false mientras el notch está cerrado: la barra de progreso deja de actualizarse.
    var isActive = true

    var body: some View {
        VStack(spacing: 0) {
            HeaderRow(notchWidth: model.hasNotch ? model.notchSize.width : 0, battery: model.battery)
                .frame(height: model.notchSize.height)
                .padding(.horizontal, 26)

            HStack(spacing: 10) {
                MusicCard(music: music, isActive: isActive) { model.collapse?() }
                    .frame(width: 250)
                CalendarCard(model: model)
                    .frame(width: 240)
                NoteCard()
            }
            .frame(height: 150)
            .padding(.horizontal, 18)
            .padding(.top, 8)

            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
    }
}

struct HeaderRow: View {
    let notchWidth: CGFloat
    let battery: BatteryInfo?

    var body: some View {
        HStack {
            Text(Date.now, format: .dateTime.weekday(.wide).day().month(.wide))
                .textCase(.uppercase)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
            Spacer(minLength: notchWidth)
            if let battery {
                HStack(spacing: 5) {
                    Text("\(battery.percent)%")
                        .font(.system(size: 11, weight: .semibold))
                        .monospacedDigit()
                    Image(systemName: battery.symbol)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(battery.percent <= 20 && !battery.onAC ? .red : (battery.isCharging ? .green : .white))
                }
                .foregroundStyle(.white.opacity(0.8))
            }
        }
    }
}

// MARK: - Widgets

struct Card<Content: View>: View {
    var background: AnyView? = nil
    @ViewBuilder var content: Content
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        content
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { if let background { background.clipShape(shape) } }
            .glassInset(in: shape, fill: background == nil ? 0.07 : 0)
    }
}

/// Fondo de la tarjeta de música: un toque de la portada muy desenfocada, casi transparente
/// arriba, con fundido al cambiar de canción. Sin portada, el gris de siempre.
struct ArtBackdrop: View {
    @ObservedObject var music: MusicModel
    var body: some View {
        ZStack {
            Color.white.opacity(0.07)
            if let blur = music.artworkBlur {
                // Color.clear fija el tamaño a la tarjeta; la imagen la llena sin desbordarla.
                Color.clear
                    .overlay {
                        Image(nsImage: blur).resizable().interpolation(.medium).aspectRatio(contentMode: .fill)
                            .saturation(1.3)
                    }
                    .overlay(Color.black.opacity(0.35))
                    .clipped()
                    // Aparece poco a poco al bajar, para no cortar el degradado del panel.
                    .mask(LinearGradient(colors: [.black.opacity(0.10), .black.opacity(0.42)],
                                         startPoint: .top, endPoint: .bottom))
                .id(music.artworkID)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.35), value: music.artworkID)
    }
}

/// Lo que se ve mientras no hay portada: neutro, como en Música (no un color llamativo).
struct ArtPlaceholder: View {
    var symbolSize: CGFloat
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.28), Color(white: 0.18)], startPoint: .top, endPoint: .bottom)
            Image(systemName: "music.note")
                .font(.system(size: symbolSize, weight: .medium))
                .foregroundStyle(.white.opacity(0.5))
        }
    }
}

extension MusicModel {
    /// Color de la portada para teñir detalles; blanco si aún no hay.
    var accentColor: Color { artworkAccent.map(Color.init(nsColor:)) ?? .white.opacity(0.85) }
}

struct CalendarCard: View {
    @ObservedObject var model: NotchModel
    private let cal = Calendar.current

    /// Primer día del mes que se está viendo (el actual + lo que hayas avanzado o retrocedido).
    private var shownMonth: Date {
        let start = cal.dateInterval(of: .month, for: Date())?.start ?? Date()
        return cal.date(byAdding: .month, value: model.calendarMonthOffset, to: start) ?? start
    }

    private var weekdaySymbols: [String] {
        let s = cal.veryShortStandaloneWeekdaySymbols
        let start = cal.firstWeekday - 1
        return Array(s[start...] + s[..<start])
    }

    /// Celdas del mes: nil para huecos antes del día 1.
    private var cells: [Int?] {
        guard let days = cal.range(of: .day, in: .month, for: shownMonth) else { return [] }
        let firstWeekday = cal.component(.weekday, from: shownMonth)
        let offset = (firstWeekday - cal.firstWeekday + 7) % 7
        return Array(repeating: nil, count: offset) + days.map { Optional($0) }
    }

    var body: some View {
        let isCurrentMonth = model.calendarMonthOffset == 0
        let today = isCurrentMonth ? cal.component(.day, from: Date()) : -1
        let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)
        Card {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Button { model.calendarMonthOffset = 0 } label: {
                        Text(shownMonth, format: .dateTime.month(.wide).year())
                            .textCase(.uppercase)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white.opacity(isCurrentMonth ? 1 : 0.7))
                            .contentTransition(.numericText())
                    }
                    .buttonStyle(.plain)
                    .help("Volver a hoy")
                    Spacer(minLength: 0)
                    if !isCurrentMonth {
                        Button("Hoy") { model.calendarMonthOffset = 0 }
                            .buttonStyle(PillButton(selected: true))
                    }
                    Button { model.calendarMonthOffset -= 1 } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(PillButton(selected: false))
                    Button { model.calendarMonthOffset += 1 } label: { Image(systemName: "chevron.right") }
                        .buttonStyle(PillButton(selected: false))
                }
                .animation(.snappy, value: model.calendarMonthOffset)

                LazyVGrid(columns: columns, spacing: 1) {
                    ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { i, s in
                        Text(s).font(.system(size: 8, weight: .semibold)).foregroundStyle(.white.opacity(0.45))
                            .id("w\(i)")
                    }
                    ForEach(Array(cells.enumerated()).map { (id: $0.offset + 100, day: $0.element) }, id: \.id) { _, day in
                        Text(day.map(String.init) ?? "")
                            .font(.system(size: 9, weight: day == today ? .bold : .regular))
                            .monospacedDigit()
                            .frame(width: 15, height: 13)
                            .foregroundStyle(day == today ? .black : .white)
                            .background(Circle().fill(day == today ? Color.white.opacity(0.92) : .clear).frame(width: 16, height: 16))
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

struct PillButton: ButtonStyle {
    var selected: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 10, weight: .semibold))
            .frame(minWidth: 26, minHeight: 18)
            .padding(.horizontal, 4)
            .glassInset(in: Capsule(), fill: selected ? 0.24 : 0.08)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Capsule())
    }
}

/// Botón que se encoge un poco al pulsarlo, con muelle, como los controles del sistema.
struct PressStyle: ButtonStyle {
    var scale: CGFloat = 0.86
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

struct NoteCard: View {
    @AppStorage("quickNote") private var note = ""

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 4) {
                Label("Nota rápida", systemImage: "note.text")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.85))
                ZStack(alignment: .topLeading) {
                    if note.isEmpty {
                        Text("Escribe algo…")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.35))
                            .padding(.top, 1).padding(.leading, 5)
                    }
                    TextEditor(text: $note)
                        .font(.system(size: 12))
                        .scrollContentBackground(.hidden)
                        .scrollIndicators(.never)
                }
            }
        }
    }
}

// MARK: - Música

/// Portada a la izquierda del notch y ondas animadas a la derecha mientras suena algo.
struct MusicEars: View {
    @ObservedObject var music: MusicModel
    let notchWidth: CGFloat
    let earWidth: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            CoverImage(music: music) { ArtPlaceholder(symbolSize: 9) }
                .frame(width: 22, height: 22)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .frame(width: earWidth)
            Spacer().frame(width: notchWidth)
            // Las ondas con el color de la portada, como en la Dynamic Island.
            // Barras que dibuja macOS por su cuenta (Core Animation): con el efecto de símbolo de
            // SwiftUI la app redibujaba todo el notch en cada fotograma (~20 % de CPU sin tocar nada).
            WaveformBars(color: music.artworkAccent ?? NSColor(white: 1, alpha: 0.85), playing: music.isPlaying)
                .frame(width: 22, height: 14)
                .frame(width: earWidth)
        }
    }
}

/// Barra de progreso dibujada con capas: al sonar, Core Animation la lleva sola hasta el final de
/// la canción a velocidad constante; solo se vuelve a encarrilar si la posición real se aparta
/// (un salto, una pausa, otra canción).
struct ProgressTrack: NSViewRepresentable {
    var fraction: Double
    /// Fracción de la canción por segundo (1 / duración).
    var rate: Double
    var playing: Bool
    var trackOpacity: Double

    func makeNSView(context: Context) -> TrackView { TrackView() }
    func updateNSView(_ v: TrackView, context: Context) {
        v.update(fraction: fraction, rate: rate, playing: playing, trackOpacity: trackOpacity)
    }

    final class TrackView: NSView {
        private let track = CALayer()
        private let fill = CALayer()
        private var anchorFraction = 0.0
        private var anchorTime = CACurrentMediaTime()
        private var rate = 0.0
        private var playing = false
        private var laidOutSize = CGSize.zero

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            fill.backgroundColor = .white
            fill.anchorPoint = CGPoint(x: 0, y: 0.5)
            for l in [track, fill] {
                l.actions = ["bounds": NSNull(), "position": NSNull(), "cornerRadius": NSNull(),
                             "backgroundColor": NSNull()]
                layer?.addSublayer(l)
            }
        }
        required init?(coder: NSCoder) { fatalError() }

        /// Solo dibuja: los clics son de la barra que la contiene (así vale el primero).
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// Dónde debería ir ahora según el último punto de partida.
        private var expected: Double {
            playing ? min(1, anchorFraction + (CACurrentMediaTime() - anchorTime) * rate) : anchorFraction
        }

        func update(fraction: Double, rate: Double, playing: Bool, trackOpacity: Double) {
            track.backgroundColor = NSColor(white: 1, alpha: trackOpacity).cgColor
            // Tolerancia: un tercio de segundo de canción (las lecturas de Música tienen ese margen).
            let tolerance = playing ? max(rate * 0.35, 0.0005) : 0.00005
            // También si macOS quitó la animación (p. ej. al mover la ventana entre pantallas).
            let lost = self.playing && fill.animation(forKey: "progress") == nil && anchorFraction < 1
            if lost || playing != self.playing || abs(rate - self.rate) > 1e-9 || abs(expected - fraction) > tolerance {
                restart(from: fraction, rate: rate, playing: playing)
            }
        }

        override func layout() {
            super.layout()
            guard bounds.size != laidOutSize else { return }
            laidOutSize = bounds.size
            let h = bounds.height
            track.frame = bounds
            track.cornerRadius = h / 2
            fill.cornerRadius = h / 2
            restart(from: expected, rate: rate, playing: playing)
        }

        private func restart(from f: Double, rate: Double, playing: Bool) {
            anchorFraction = f; anchorTime = CACurrentMediaTime()
            self.rate = rate; self.playing = playing
            let w = bounds.width, h = bounds.height
            fill.removeAnimation(forKey: "progress")
            fill.position = CGPoint(x: 0, y: h / 2)
            let start = w * CGFloat(f)
            // El valor de base es la posición actual: si la animación se perdiera, la barra se
            // queda donde iba (nunca salta al final).
            fill.bounds = CGRect(x: 0, y: 0, width: start, height: h)
            if playing, rate > 0, f < 1 {
                let a = CABasicAnimation(keyPath: "bounds.size.width")
                a.fromValue = start
                a.toValue = w
                a.duration = (1 - f) / rate
                a.timingFunction = CAMediaTimingFunction(name: .linear)
                a.fillMode = .forwards
                a.isRemovedOnCompletion = false
                fill.add(a, forKey: "progress")
            }
        }
    }
}

/// Ondas de "sonando" animadas en el servidor de dibujo del sistema: la app no hace nada por
/// fotograma, así que no gasta CPU mientras suena música.
struct WaveformBars: NSViewRepresentable {
    var color: NSColor
    var playing: Bool

    func makeNSView(context: Context) -> BarsView { BarsView() }
    func updateNSView(_ v: BarsView, context: Context) { v.update(color: color, playing: playing) }

    final class BarsView: NSView {
        private var bars: [CALayer] = []
        private var playing: Bool?
        private var color: NSColor?
        /// Alturas de reposo (pausa) y duraciones distintas para que no se muevan al unísono.
        private static let rest: [CGFloat] = [0.35, 0.55, 0.4, 0.6]
        private static let periods: [Double] = [0.42, 0.57, 0.36, 0.49]
        private static let peaks: [CGFloat] = [0.95, 0.75, 1.0, 0.8]

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            for _ in 0..<4 {
                let b = CALayer()
                b.cornerRadius = 1.25
                b.actions = ["position": NSNull(), "bounds": NSNull()]
                layer?.addSublayer(b)
                bars.append(b)
            }
        }
        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            let w: CGFloat = 2.5, gap: CGFloat = 2.6
            let total = CGFloat(bars.count) * w + CGFloat(bars.count - 1) * gap
            var x = (bounds.width - total) / 2
            for (i, b) in bars.enumerated() {
                let h = bounds.height * (playing == true ? Self.peaks[i] : Self.rest[i])
                b.bounds = CGRect(x: 0, y: 0, width: w, height: h)
                b.position = CGPoint(x: x + w / 2, y: bounds.midY)
                x += w + gap
            }
            if playing == true { startAnimations() }
        }

        func update(color: NSColor, playing: Bool) {
            if color != self.color {
                let first = self.color == nil
                self.color = color
                CATransaction.begin()
                CATransaction.setAnimationDuration(first ? 0 : 0.4)
                for b in bars { b.backgroundColor = color.cgColor }
                CATransaction.commit()
            }
            guard playing != self.playing else { return }
            self.playing = playing
            if playing {
                needsLayout = true
            } else {
                // Se quedan quietas en una altura baja, con una transición suave.
                for (i, b) in bars.enumerated() {
                    let from = b.presentation()?.bounds.height ?? b.bounds.height
                    b.removeAnimation(forKey: "wave")
                    let to = bounds.height * Self.rest[i]
                    b.bounds.size.height = to
                    let a = CABasicAnimation(keyPath: "bounds.size.height")
                    a.fromValue = from; a.toValue = to; a.duration = 0.25
                    a.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    b.add(a, forKey: "settle")
                }
            }
        }

        private func startAnimations() {
            let now = CACurrentMediaTime()
            for (i, b) in bars.enumerated() where b.animation(forKey: "wave") == nil {
                let a = CABasicAnimation(keyPath: "bounds.size.height")
                a.fromValue = bounds.height * 0.25
                a.toValue = bounds.height * Self.peaks[i]
                a.duration = Self.periods[i]
                a.autoreverses = true
                a.repeatCount = .infinity
                a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                a.beginTime = now - Double(i) * 0.13
                b.add(a, forKey: "wave")
            }
        }
    }
}

struct MusicCard: View {
    @ObservedObject var music: MusicModel
    var isActive = true
    /// Se llama al abrir Música desde la tarjeta (para cerrar el notch).
    var onOpenMusic: () -> Void = {}

    var body: some View {
        Card(background: AnyView(ArtBackdrop(music: music))) {
            if music.needsPermission {
                VStack(spacing: 8) {
                    Image(systemName: "lock.fill").foregroundStyle(.white.opacity(0.8))
                    Text("Permite que NotchWidgets controle Música")
                        .font(.system(size: 11, weight: .medium))
                        .multilineTextAlignment(.center)
                    Button("Abrir Configuración") { music.openPrivacySettings() }
                        .buttonStyle(PillButton(selected: true))
                }
            } else if music.hasTrack {
                playing
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "music.note")
                        .font(.system(size: 26))
                        .foregroundStyle(.white.opacity(0.8))
                    Text("No suena nada")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                    Button(music.isMusicRunning ? "Reproducir" : "Abrir Música") {
                        music.isMusicRunning ? music.playPause() : music.openMusic()
                    }
                    .buttonStyle(PillButton(selected: true))
                }
            }
        }
    }

    private var playing: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Tocar la portada o el nombre abre la canción en Música.
            Button {
                music.openInMusic()
                onOpenMusic()
            } label: { header }
            .buttonStyle(PressStyle(scale: 0.97))
            .help("Abrir en Música")
            .frame(maxWidth: .infinity, alignment: .leading)

            SeekBar(music: music, barHeight: 4, trackOpacity: 0.15, labelSize: 9, labelOpacity: 0.45, spacing: 2,
                    isActive: isActive)

            HStack(spacing: 22) {
                Button { music.previous() } label: { Image(systemName: "backward.fill") }
                Button { music.playPause() } label: {
                    Image(systemName: music.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 20))
                        .contentTransition(.symbolEffect(.replace.downUp))
                        .frame(width: 24)
                }
                Button { music.next() } label: { Image(systemName: "forward.fill") }
            }
            .buttonStyle(PressStyle())
            .font(.system(size: 14))
            .frame(maxWidth: .infinity)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            CoverImage(music: music) { ArtPlaceholder(symbolSize: 20) }
                .frame(width: 60, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.4), radius: 6, y: 3)

            VStack(alignment: .leading, spacing: 2) {
                Text(music.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(music.artist)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
                Text(music.album)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(1)
            }
        }
    }

    private static func time(_ s: Double) -> String {
        let t = Int(s)
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}


/// Portada de la canción con fundido suave al cambiar de canción.
struct CoverImage<Placeholder: View>: View {
    @ObservedObject var music: MusicModel
    @ViewBuilder var placeholder: Placeholder

    var body: some View {
        ZStack {
            Group {
                if let art = music.artwork {
                    Image(nsImage: art).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                } else {
                    placeholder
                }
            }
            .id(music.artworkID)
            .transition(.opacity)
        }
        .animation(.easeInOut(duration: 0.3), value: music.artworkID)
    }
}

// MARK: - Barra de progreso (se puede tocar o arrastrar para adelantar)

/// Barra de reproducción: un clic salta a ese punto y arrastrar va mostrando el tiempo; al
/// soltar, Música salta ahí. La usan el widget del notch y la pantalla de bloqueo.
struct SeekBar: View {
    @ObservedObject var music: MusicModel
    var barHeight: CGFloat = 5
    var trackOpacity: Double = 0.25
    var labelSize: CGFloat = 11
    var labelOpacity: Double = 0.6
    var spacing: CGFloat = 4
    /// Los tiempos a los lados de la barra, en vez de debajo.
    var inline = false
    /// false si no se ve (notch cerrado): no se redibuja.
    var isActive = true

    /// Fracción (0…1) mientras se arrastra; nil si no.
    @GestureState private var scrub: Double?

    var body: some View {
        // La barra la anima macOS sola (Core Animation), de forma continua y sin trabajo de la app;
        // aquí solo se actualizan los tiempos, una vez por segundo y justo cuando cambia el segundo.
        let playing = music.isPlaying && isActive
        TimelineView(.periodic(from: Self.nextSecond(music), by: playing ? 1 : 3600)) { ctx in
            let pos = scrub.map { $0 * music.duration } ?? music.position(at: ctx.date)
            Group {
                if inline {
                    HStack(spacing: 9) {
                        Text(Self.time(pos))
                        bar(playing)
                        Text("-" + Self.time(max(0, music.duration - pos)))
                    }
                } else {
                    VStack(spacing: spacing) {
                        bar(playing)
                        HStack {
                            Text(Self.time(pos))
                            Spacer()
                            Text("-" + Self.time(max(0, music.duration - pos)))
                        }
                    }
                }
            }
            .font(.system(size: labelSize, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(.white.opacity(labelOpacity))
        }
        .help("Haz clic o arrastra para adelantar")
    }

    private func bar(_ playing: Bool) -> some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let now = scrub.map { $0 * music.duration } ?? music.position()
            ProgressTrack(fraction: music.duration > 0 ? min(max(now / music.duration, 0), 1) : 0,
                          rate: music.duration > 0 ? 1 / music.duration : 0,
                          playing: playing && scrub == nil,
                          trackOpacity: trackOpacity)
            .frame(height: scrub == nil ? barHeight : barHeight * 1.8)
            .frame(maxHeight: .infinity)          // centrada en una zona más alta, fácil de tocar
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .updating($scrub) { value, state, _ in
                        state = min(max(value.location.x / w, 0), 1)
                    }
                    .onEnded { value in
                        guard music.duration > 0 else { return }
                        let f = min(max(value.location.x / w, 0), 1)
                        music.seek(to: f * music.duration)
                    }
            )
            .animation(.easeOut(duration: 0.15), value: scrub == nil)
        }
        .frame(height: max(barHeight * 3.2, 14))
        .padding(.vertical, -(max(barHeight * 3.2, 14) - barHeight) / 2 + 1)
    }

    /// El próximo instante en que la canción cambia de segundo (un poco después, para no
    /// redondear hacia atrás).
    @MainActor private static func nextSecond(_ music: MusicModel) -> Date {
        let p = music.position()
        return Date().addingTimeInterval(p.rounded(.down) + 1 - p + 0.02)
    }

    static func time(_ s: Double) -> String {
        let t = Int(max(s, 0))
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}
