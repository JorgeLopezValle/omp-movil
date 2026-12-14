import SwiftUI

extension Color {
    enum omp {
        static let fondo = Color("fondo")
        static let superficie = Color("superficie")
        static let elevada = Color("superficieElevada")
        static let burbujaUsuario = Color("burbujaUsuario")
        static let separador = Color("separador")
        static let codigoFondo = Color("codigoFondo")
        static let texto = Color("textoPrincipal")
        static let texto2 = Color("textoSecundario")
        static let texto3 = Color("textoTerciario")
        static let acento = Color("AccentColor")
        static let acentoTexto = Color("acentoTexto")
        static let sobreAcento = Color("sobreAcento")
        static let veloAcento = Color("veloAcento")
        static let exito = Color("exito")
        static let aviso = Color("aviso")
        static let error = Color("error")
        static let marca = Color("marca")
        static let parar = Color("parar")
        static let compositor = Color("compositor")
        static let compositorBorde = Color("compositorBorde")
        static let circulo = Color("circulo")
        static let pestanaSel = Color("pestanaSel")
    }
}

// Fuentes de la app oficial de Claude (variables; el peso va por el eje wght).
extension Font {
    static let sansName = "AnthropicSansMobileVariable-TextRegular"
    static let serifName = "AnthropicSerifMobile-TextRegular"
    static let monoName = "JetBrainsMono-Regular"

    private static func points(_ style: TextStyle) -> CGFloat {
        switch style {
        case .largeTitle: 34
        case .title: 28
        case .title2: 22
        case .title3: 20
        case .headline, .body: 17
        case .callout: 16
        case .subheadline: 15
        case .footnote: 13
        case .caption: 12
        case .caption2: 11
        @unknown default: 17
        }
    }

    static func claude(_ style: TextStyle) -> Font {
        let font = Font.custom(sansName, size: points(style), relativeTo: style)
        return style == .headline ? font.weight(.semibold) : font
    }
    static func claude(size: CGFloat, weight: Weight = .regular) -> Font {
        .custom(sansName, fixedSize: size).weight(weight)
    }
    static func claudeMono(_ style: TextStyle) -> Font {
        .custom(monoName, size: points(style) * 0.94, relativeTo: style)
    }
    static func claudeMono(size: CGFloat, weight: Weight = .regular) -> Font {
        .custom(monoName, fixedSize: size).weight(weight)
    }
    /// Serif de los saludos y títulos grandes de la app oficial.
    static func claudeSerif(size: CGFloat) -> Font {
        .custom(serifName, fixedSize: size)
    }
}

/// Asterisco de Claude; gira mientras el agente trabaja, como en la app oficial.
struct SparkMark: View {
    var size: CGFloat = 18
    var working = false
    @State private var turn = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Con «Reducir movimiento» la chispa se queda quieta aunque el agente trabaje.
    private var spinning: Bool { working && !reduceMotion }

    var body: some View {
        Image("spark")
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .rotationEffect(.degrees(turn ? 360 : 0))
            .animation(spinning ? .linear(duration: 2.4).repeatForever(autoreverses: false) : .default, value: turn)
            .onAppear { turn = spinning }
            .onChange(of: spinning) { turn = spinning }
            .accessibilityHidden(true)
    }
}

extension View {
    func ompScreen() -> some View {
        self
            .font(.claude(.body))
            .foregroundStyle(Color.omp.texto)
            .tint(Color.omp.acento)
            .background(Color.omp.fondo.ignoresSafeArea())
    }

    /// `glass`: hojas medianas sin fondo propio, con el cristal del sistema de iOS 26.
    @ViewBuilder func ompSheet(glass: Bool = false) -> some View {
        let base = self
            .font(.claude(.body))
            .foregroundStyle(Color.omp.texto)
            .tint(Color.omp.acento)
            .presentationCornerRadius(28)
            .presentationDragIndicator(.visible)
        if glass { base } else { base.presentationBackground(Color.omp.superficie) }
    }
}
