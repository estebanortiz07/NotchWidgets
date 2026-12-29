import AppIntents
import SwiftUI
import WidgetKit

@main
struct NotchWidgetsBundle: WidgetBundle {
    var body: some Widget {
        MusicWidget()
        CalendarWidget()
        NoteWidget()
        SystemWidget()
        CountdownWidget()
        ProgressWidget()
    }
}

// MARK: - Piezas comunes
//
// Con los iconos y widgets en «Transparente» (o «Tintado»), macOS quita nuestro fondo, pone su
// Liquid Glass y pinta el contenido en un solo tono: solo cuenta la opacidad. Por eso todo el
// diseño es blanco con distintas opacidades. En los otros modos se ve el degradado de abajo.

struct GlassWidgetBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.16, green: 0.19, blue: 0.27), Color(red: 0.05, green: 0.06, blue: 0.10)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            LinearGradient(colors: [.white.opacity(0.14), .clear], startPoint: .top, endPoint: .center)
        }
    }
}

extension View {
    func glassWidget() -> some View {
        foregroundStyle(.white)
            .containerBackground(for: .widget) { GlassWidgetBackground() }
            .environment(\.colorScheme, .dark)
    }
}

struct WidgetTitle: View {
    let text: String
    var body: some View {
        Text(text).textCase(.uppercase)
            .font(.system(size: 11, weight: .bold))
            .lineLimit(1)
    }
}

/// Aro de progreso.
struct Ring<Center: View>: View {
    var value: Double
    var lineWidth: CGFloat = 6
    @ViewBuilder var center: Center
    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.2), lineWidth: lineWidth)
            Circle().trim(from: 0, to: min(max(value, 0), 1))
                .stroke(.white, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .widgetAccentable()
            center
        }
        .padding(lineWidth / 2)
    }
}

struct Bar: View {
    var value: Double
    var height: CGFloat = 5
    var body: some View {
        GeometryReader { g in
            Capsule().fill(.white.opacity(0.2))
                .overlay(alignment: .leading) {
                    Capsule().fill(.white).frame(width: max(height, g.size.width * min(max(value, 0), 1)))
                        .widgetAccentable()
                }
        }
        .frame(height: height)
    }
}

struct SimpleEntry: TimelineEntry { let date: Date }
