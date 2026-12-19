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
            NotchShape(topRadius: topRadius, bottomRadius: bottomRadius)
                .fill(.black)
                .frame(width: size.width + topRadius * 2, height: size.height)
                .shadow(color: .black.opacity(open ? 0.45 : 0), radius: 12, y: 4)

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
                MusicCard(music: music, isActive: isActive)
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
                .foregroundStyle(.white.opacity(0.65))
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
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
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
                            .foregroundStyle(isCurrentMonth ? .red : .white)
                            .contentTransition(.numericText())
                    }
                    .buttonStyle(.plain)
                    .help("Volver a hoy")
                    Spacer(minLength: 0)
                    if !isCurrentMonth {
                        Button("Hoy") { model.calendarMonthOffset = 0 }
                            .buttonStyle(PillButton(selected: true, tint: .red))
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
                            .background(Circle().fill(day == today ? Color.red : .clear).frame(width: 15, height: 15))
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

struct PillButton: ButtonStyle {
    var selected: Bool
    var tint: Color = .white
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 10, weight: .semibold))
            .frame(minWidth: 26, minHeight: 18)
            .padding(.horizontal, 4)
            .background(Capsule().fill(tint.opacity(selected ? 0.3 : 0.1)))
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Capsule())
    }
}

struct NoteCard: View {
    @AppStorage("quickNote") private var note = ""

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 4) {
                Label("Nota rápida", systemImage: "note.text")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.yellow)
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
            CoverImage(music: music) {
                Image(systemName: "music.note").foregroundStyle(.pink)
            }
            .frame(width: 20, height: 20)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .frame(width: earWidth)
            Spacer().frame(width: notchWidth)
            Image(systemName: "waveform")
                .symbolEffect(.variableColor.iterative, options: .repeating)
                .foregroundStyle(.pink)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: earWidth)
        }
    }
}

struct MusicCard: View {
    @ObservedObject var music: MusicModel
    var isActive = true

    var body: some View {
        Card {
            if music.needsPermission {
                VStack(spacing: 8) {
                    Image(systemName: "lock.fill").foregroundStyle(.pink)
                    Text("Permite que NotchWidgets controle Música")
                        .font(.system(size: 11, weight: .medium))
                        .multilineTextAlignment(.center)
                    Button("Abrir Configuración") { music.openPrivacySettings() }
                        .buttonStyle(PillButton(selected: true, tint: .pink))
                }
            } else if music.hasTrack {
                playing
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "music.note")
                        .font(.system(size: 26))
                        .foregroundStyle(.pink)
                    Text("No suena nada")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                    Button(music.isMusicRunning ? "Reproducir" : "Abrir Música") {
                        music.isMusicRunning ? music.playPause() : music.openMusic()
                    }
                    .buttonStyle(PillButton(selected: true, tint: .pink))
                }
            }
        }
    }

    private var playing: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                CoverImage(music: music) {
                    ZStack {
                        Color.pink.opacity(0.25)
                        Image(systemName: "music.note").foregroundStyle(.pink)
                    }
                }
                .frame(width: 58, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(music.title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(music.artist)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                    Text(music.album)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.4))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            SeekBar(music: music, barHeight: 4, trackOpacity: 0.15, labelSize: 9, labelOpacity: 0.45, spacing: 2,
                    isActive: isActive)

            HStack(spacing: 22) {
                Button { music.previous() } label: { Image(systemName: "backward.fill") }
                Button { music.playPause() } label: {
                    Image(systemName: music.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 20))
                }
                Button { music.next() } label: { Image(systemName: "forward.fill") }
            }
            .buttonStyle(.plain)
            .font(.system(size: 14))
            .frame(maxWidth: .infinity)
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
    /// false si no se ve (notch cerrado): no se redibuja.
    var isActive = true

    /// Fracción (0…1) mientras se arrastra; nil si no.
    @GestureState private var scrub: Double?

    var body: some View {
        // 4 veces por segundo mientras suena (y una animación lineal entre medias): la barra
        // avanza continua en vez de a saltos. En pausa casi no se redibuja.
        TimelineView(.periodic(from: .now, by: music.isPlaying && isActive ? 0.25 : 3600)) { ctx in
            let live = music.position(at: ctx.date)
            let pos = scrub.map { $0 * music.duration } ?? live
            VStack(spacing: spacing) {
                GeometryReader { geo in
                    let w = max(geo.size.width, 1)
                    let fraction = music.duration > 0 ? min(max(pos / music.duration, 0), 1) : 0
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(trackOpacity))
                        Capsule().fill(.white)
                            .frame(width: w * fraction)
                            .animation(scrub == nil ? .linear(duration: 0.25) : nil, value: fraction)
                    }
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
                HStack {
                    Text(Self.time(pos))
                    Spacer()
                    Text("-" + Self.time(max(0, music.duration - pos)))
                }
                .font(.system(size: labelSize, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(labelOpacity))
            }
        }
        .help("Haz clic o arrastra para adelantar")
    }

    static func time(_ s: Double) -> String {
        let t = Int(max(s, 0))
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}
