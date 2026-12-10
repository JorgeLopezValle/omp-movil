import SwiftUI

/// Glifos de `cds_icon_symbols_ios.ttf`, la fuente de iconos de la app oficial de Claude.
/// Valor = desplazamiento sobre U+E000.
enum CI: UInt32 {
    case plus = 0x01, plusCircle = 0x02
    case archive = 0x08
    case arrowUp = 0x13
    case artifacts = 0x17, book = 0x1d
    case camera = 0x25, chevronDown = 0x27, chevronLeft = 0x29, chevronRight = 0x2a
    case bubbleFill = 0x36, bubble = 0x37
    case chatsOutline = 0x39, chatsFill = 0x3a, check = 0x3b
    case code = 0x48, codeRect = 0x49
    case coffee = 0x4c, noteArrow = 0x4e
    case terminal = 0x51, squares = 0x56
    case ellipsis = 0x61, pencil = 0x64
    case file = 0x6c, fileUpload = 0x6e, copy = 0x6f, filter = 0x70, folder = 0x72
    case ghost = 0x75
    case globe = 0x82, cap = 0x83
    case photo = 0x8c, laptop = 0x93
    case bulb = 0x97, bolt = 0x98, link = 0x9a
    case location = 0xa6, brain = 0xa8, at = 0xa9, mic = 0xab
    case pin = 0xbd, play = 0xc1
    case projectsOutline = 0xc9, projectsFill = 0xca
    case menu = 0xcf, document = 0xd2, search = 0xd3, searchCircle = 0xd4, docBranches = 0xd5, gear = 0xd6
    case shareNodes = 0xd9, share = 0xda
    case sort = 0xe3, speaker = 0xe4
    case stop = 0xea, stopFill = 0xec
    case thumbDown = 0xf9, thumbDownFill = 0xfa, thumbUp = 0xfb, thumbUpFill = 0xfc
    case trash = 0x101, shield = 0x102
    case badgeCheck = 0x107, voice = 0x108
    case grid = 0x10c, wrench = 0x10e, xmark = 0x10f
    case diamond = 0x11c, retry = 0x11d
    case circle = 0x186
    case codeSquare = 0x10e0

    var character: String { String(UnicodeScalar(0xE000 + rawValue)!) }
}

/// Un icono de la fuente oficial, centrado en un marco cuadrado fijo.
struct CIcon: View {
    let icon: CI
    var size: CGFloat = 22
    var weight: Font.Weight = .regular

    init(_ icon: CI, size: CGFloat = 22, weight: Font.Weight = .regular) {
        self.icon = icon
        self.size = size
        self.weight = weight
    }

    var body: some View {
        Text(icon.character)
            .font(.custom("CDSIconSymbols-Regular", fixedSize: size).weight(weight))
            .fixedSize()
            .frame(width: size * 1.2, height: size * 1.2)
            .accessibilityHidden(true)
    }
}

/// Icono de la pestaña Code: cuadrado relleno con `‹ ›` calado.
struct CodeTabGlyph: View {
    var size: CGFloat = 22
    var fill: Color = Color.omp.texto
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(fill)
                .frame(width: size * 0.92, height: size * 0.92)
            HStack(spacing: size * 0.06) {
                Image(systemName: "chevron.left")
                Image(systemName: "chevron.right")
            }
            .font(.system(size: size * 0.34, weight: .heavy))
            .foregroundStyle(.black)
            .blendMode(.destinationOut)
        }
        .compositingGroup()
        .frame(width: size * 1.2, height: size * 1.2)
        .accessibilityHidden(true)
    }
}

/// Icono relleno de la pestaña Artefactos: dos tarjetas, la de atrás inclinada (la fuente solo trae el contorno).
struct ArtifactsTabGlyph: View {
    var size: CGFloat = 22
    var fill: Color = Color.omp.texto
    var body: some View {
        let card = RoundedRectangle(cornerRadius: size * 0.14, style: .continuous)
        ZStack {
            card.fill(fill)
                .frame(width: size * 0.5, height: size * 0.64)
                .rotationEffect(.degrees(10))
                .offset(x: size * 0.14, y: -size * 0.07)
            card.fill(.black)
                .blendMode(.destinationOut)
                .frame(width: size * 0.62, height: size * 0.76)
                .offset(x: -size * 0.1, y: size * 0.08)
            card.fill(fill)
                .frame(width: size * 0.5, height: size * 0.64)
                .offset(x: -size * 0.1, y: size * 0.08)
        }
        .compositingGroup()
        .frame(width: size * 1.2, height: size * 1.2)
        .accessibilityHidden(true)
    }
}
