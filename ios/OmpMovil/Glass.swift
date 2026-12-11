import SwiftUI

/// Botón redondo de cristal (44 pt) como los de la barra superior de Claude.
struct GlassIconButton: View {
    let icon: CI
    let label: String
    let id: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if icon == .menu { MenuGlyph() } else { CIcon(icon, size: 20) }
            }
            .foregroundStyle(Color.omp.texto)
            .frame(width: 44, height: 44)
            // Sin esto solo cuentan los trazos del icono: el ☰ de dos rayas finas casi nunca recibía el toque.
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.ompButton, in: .circle)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}

/// Menú de la app oficial: dos líneas, la de abajo más corta (no está en la fuente CDS).
struct MenuGlyph: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 5.5) {
            Capsule().frame(width: 17, height: 1.7)
            Capsule().frame(width: 11, height: 1.7)
        }
        .frame(width: 20, height: 20)
        .accessibilityHidden(true)
    }
}

extension Glass {
    /// Cristal claro de los botones flotantes de Claude: sin tinte, refracta lo que pasa por debajo.
    static var ompButton: Glass { .regular.interactive() }
}

/// Cabecera gris pequeña de sección («Dispositivos», «Fijadas»…).
struct SectionHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: () -> Trailing

    init(_ title: String, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.trailing = trailing
    }

    var body: some View {
        HStack {
            Text(title)
                .font(.claude(size: 15, weight: .medium))
                .foregroundStyle(Color.omp.texto2)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            trailing()
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 6)
    }
}

extension SectionHeader where Trailing == EmptyView {
    init(_ title: String) {
        self.init(title) { EmptyView() }
    }
}

extension View {
    /// Tarjeta opaca de las listas de Claude (gris #202020 en oscuro).
    func claudeCard(radius: CGFloat = 16) -> some View {
        background(Color.omp.superficie, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    /// Superficie flotante de cristal Liquid Glass.
    func glassCard(radius: CGFloat = 24) -> some View {
        glassEffect(.regular, in: .rect(cornerRadius: radius))
    }

    /// Título grande de pantalla raíz en sans semibold (como «Code»).
    func claudeLargeTitle() -> some View {
        font(.claude(size: 22, weight: .semibold)).foregroundStyle(Color.omp.texto)
    }
}
