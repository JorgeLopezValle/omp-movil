import SwiftUI

/// Tres puntos que se juntan en uno y se abren con el eje girado (ciclo de forma 0,8 s). El tamaño lo pone el llamador (24 pt).
struct ThinkingDots: View {
    var color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(color: Color = Color.omp.marca) { self.color = color }

    /// `spread`: 1 = fila abierta, 0,15 ≈ un solo punto. El eje gira 90° por ciclo mientras se vuelve a abrir.
    private static func pose(_ t: Double) -> (spread: Double, angle: Double) {
        let cycle = t / 0.8
        let n = cycle.rounded(.down)
        let phase = cycle - n
        let u = max(0, phase - 0.5) * 2
        return (0.575 + 0.425 * cos(2 * .pi * phase), (n.truncatingRemainder(dividingBy: 4) + u * u * (3 - 2 * u)) * .pi / 2)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { ctx in
            Canvas { g, size in
                let pose = reduceMotion ? (spread: 1.0, angle: 0.0) : Self.pose(ctx.date.timeIntervalSinceReferenceDate)
                let dot = size.width / 6
                let reach = size.width * 0.3 * pose.spread
                for i in -1...1 {
                    let d = CGFloat(i) * reach
                    let c = CGPoint(x: size.width / 2 + d * cos(pose.angle), y: size.height / 2 + d * sin(pose.angle))
                    g.fill(Path(ellipseIn: CGRect(x: c.x - dot / 2, y: c.y - dot / 2, width: dot, height: dot)), with: .color(color))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Banda más clara (1/3 del ancho, +21 % de luminancia) que barre el contenido de izquierda a derecha en 1,2 s y reposa 1,8 s.
private struct Shimmer: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
                let p = min(ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3) / 1.2, 1)
                if p >= 1 {
                    content
                } else {
                    content.overlay {
                        GeometryReader { g in
                            LinearGradient(colors: [.clear, Color.omp.texto.opacity(0.77), .clear],
                                           startPoint: .leading, endPoint: .trailing)
                                .frame(width: g.size.width / 3)
                                .offset(x: ((p * p * (3 - 2 * p)) * 4 / 3 - 1 / 3) * g.size.width)
                        }
                        .mask { content }
                        .allowsHitTesting(false)
                    }
                }
            }
        }
    }
}

extension View {
    /// Brillo de «en marcha». Con `active == false` devuelve el contenido tal cual, sin reloj.
    @ViewBuilder func shimmer(_ active: Bool = true) -> some View {
        if active { modifier(Shimmer()) } else { self }
    }
}

/// Segundos desde `start`; cambia en seco cada segundo. La fuente y el color los pone el llamador.
struct TurnClock: View {
    let start: Date

    init(start: Date) { self.start = start }

    var body: some View {
        TimelineView(.periodic(from: start, by: 1)) { ctx in
            Text("\(max(0, Int(ctx.date.timeIntervalSince(start)))) s")
                .monospacedDigit()
                .contentTransition(.identity)
        }
    }
}

/// Fila de estado al final del chat mientras el agente trabaja (puntos + «N s · pensando…» / «N s · pensó durante M s»).
/// Con `.tool` no pinta nada propio: la fila de la herramienta en marcha ya lleva sus puntos y el contador del turno
/// (queda su hueco, transparente: si apareciera y desapareciera en cada paso, todo el chat subiría y bajaría).
struct StatusLine: View {
    let activity: TurnActivity
    let start: Date?

    init(activity: TurnActivity, start: Date?) {
        self.activity = activity
        self.start = start
    }

    private var tint: Color {
        if case .starting = activity { return Color.omp.marca }
        return Color.omp.texto2
    }

    /// Cambia al cambiar de fase (no cada segundo): dispara el fundido cruzado.
    private var phase: String {
        switch activity {
        case .starting: "starting"
        case .thinking: "thinking"
        case .tool: "tool"
        case .answering(let thought): "answering-\(thought ?? -1)"
        }
    }

    @ViewBuilder private var label: some View {
        switch activity {
        case .starting, .tool:
            Text("Trabajando…")
        case .thinking:
            HStack(spacing: 0) {
                if let start { TurnClock(start: start); Text(" · pensando…") } else { Text("Pensando…") }
            }
            .shimmer()
        case .answering(let thought):
            if let thought {
                HStack(spacing: 0) {
                    if let start { TurnClock(start: start); Text(" · pensó durante \(thought) s") } else { Text("Pensó durante \(thought) s") }
                }
            } else {
                Text("Trabajando…")
            }
        }
    }

    var body: some View {
        Group {
            if case .tool = activity {
                Color.clear.frame(height: 44)
            } else {
                HStack(spacing: 12) {
                    ThinkingDots(color: tint).frame(width: 24, height: 24)
                    label
                        .font(.claude(size: 16))
                        .foregroundStyle(tint)
                        .lineLimit(1)
                        .id(phase)
                        .transition(.opacity)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
        }
        .animation(.easeInOut(duration: 0.17), value: phase)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Trabajando")
        .accessibilityIdentifier("chat-working")
    }
}

/// Desvanece la cola del texto en streaming: los glifos con índice ≥ `revealed - soft` van quedando transparentes.
struct TailFade: TextRenderer {
    var revealed: Double
    var soft: Double = 14

    var animatableData: Double {
        get { revealed }
        set { revealed = newValue }
    }

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        var i = 0.0
        for line in layout {
            for run in line {
                for slice in run {
                    var c = ctx
                    c.opacity = min(1, max(0, (revealed - i) / soft))
                    c.draw(slice)
                    i += 1
                }
            }
        }
    }
}

/// Número de glifos que pinta el Markdown de `s` (sin marcas ni URLs de enlaces), para que cuadre con los de `TailFade`.
func plainCount(_ s: String) -> Int {
    let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    return (try? AttributedString(markdown: s, options: opts))?.characters.count ?? s.count
}
