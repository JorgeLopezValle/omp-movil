import Combine
import SwiftUI

/// Barra de pestañas de la app de Claude: cuatro iconos rellenos sin texto y cápsula bajo el elegido.
struct ClaudeTabBar: View {
    @Environment(AppStore.self) private var store
    @Namespace private var pill
    @State private var width: CGFloat = 1
    @State private var keyboard = false
    @State private var dragging = false

    /// Margen lateral de los iconos; el arrastre se mide sobre la barra con este margen incluido.
    private let inset: CGFloat = 40

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases, id: \.self) { tab in
                item(tab)
            }
        }
        .padding(.vertical, 6)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max($0, 1) }
        // Sin contenedor: solo los iconos flotan y la elegida lleva su propia cápsula, como en la app oficial.
        .padding(.horizontal, inset)
        .padding(.bottom, 2)
        .simultaneousGesture(swipe)
        .sensoryFeedback(.selection, trigger: store.tab)
        .sensoryFeedback(.impact(weight: .medium), trigger: store.peek) { $1 != nil }
        // La cápsula también se desliza cuando la pestaña cambia desde el cajón, el menú o un enlace.
        .animation(.spring(duration: 0.3, bounce: 0.15), value: store.tab)
        .opacity(keyboard ? 0 : 1)
        .frame(height: keyboard ? 0 : nil)
        .clipped()
        .animation(.snappy(duration: 0.25), value: keyboard)
        // El teclado de una hoja o de la búsqueda del cajón no es el de la pantalla de detrás: esa barra se queda.
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboard = store.sheet == nil && !store.drawerOpen
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboard = false }
    }

    private func item(_ tab: AppTab) -> some View {
        let selected = store.tab == tab
        return icon(tab, selected: selected)
            .foregroundStyle(selected ? Color.omp.texto : Color.omp.texto3)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background {
                if selected {
                    // Al arrastrar, la cápsula crece y se vuelve una lupa de cristal transparente.
                    Capsule()
                        .fill(Color.omp.texto.opacity(dragging ? 0 : 0.12))
                        .glassEffect(dragging ? .clear.interactive() : .identity, in: .capsule)
                        .frame(width: 62, height: 40)
                        .scaleEffect(dragging ? 1.2 : 1)
                        .matchedGeometryEffect(id: "pill", in: pill)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { select(tab) }
            .onLongPressGesture(minimumDuration: 0.35) {
                withAnimation(.spring(duration: 0.35, bounce: 0.2)) { store.peek = tab }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityLabel(tab.label)
            .accessibilityIdentifier("tab.\(tab.rawValue)")
            .accessibilityAction(named: "Recientes") { store.peek = tab }
    }

    /// Como en la app oficial, todos los iconos van rellenos; el elegido cambia de color y lleva la cápsula.
    @ViewBuilder private func icon(_ tab: AppTab, selected: Bool) -> some View {
        let color = selected ? Color.omp.texto : Color.omp.texto3
        switch tab {
        case .chat: CIcon(.chatsFill, size: 22)
        case .projects: CIcon(.projectsFill, size: 22)
        case .code: CodeTabGlyph(size: 22, fill: color)
        case .artifacts: ArtifactsTabGlyph(size: 22, fill: color)
        }
    }

    /// Tocar la pestaña ya elegida vuelve a su pantalla principal, como en iOS.
    private func select(_ tab: AppTab) {
        withAnimation(.spring(duration: 0.3, bounce: 0.15)) {
            if store.tab == tab { store.retap(tab) }
            store.tab = tab
        }
    }

    /// Deslizar el dedo por la barra va cambiando de pestaña.
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                if !dragging { withAnimation(.spring(duration: 0.25, bounce: 0.3)) { dragging = true } }
                let index = Int(((value.location.x - inset) / width) * CGFloat(AppTab.allCases.count))
                let tab = AppTab.allCases[min(max(index, 0), AppTab.allCases.count - 1)]
                if tab != store.tab {
                    withAnimation(.spring(duration: 0.3, bounce: 0.15)) { store.tab = tab }
                }
            }
            .onEnded { _ in
                withAnimation(.spring(duration: 0.35, bounce: 0.35)) { dragging = false }
            }
    }
}

/// Menú de pulsación larga sobre una pestaña: recientes y «Nuevo…».
struct TabPeek: View {
    @Environment(AppStore.self) private var store
    let tab: AppTab
    /// Entrada animada propia: una transición dentro de la vista que inserta el overlay no se aplica.
    @State private var shown = false

    private struct Recent: Identifiable {
        let id: String
        let title: String
        let route: Route
    }

    private var recents: [Recent] {
        switch tab {
        case .chat:
            store.sessions.prefix(5).map {
                Recent(id: $0.id, title: $0.displayTitle, route: .session(id: $0.id, title: $0.displayTitle, draft: nil))
            }
        case .projects:
            store.projects.prefix(5).map { Recent(id: $0.cwd, title: $0.name, route: .project($0.cwd)) }
        case .code:
            store.liveHosts.prefix(5).map { Recent(id: $0.id, title: $0.displayTitle, route: .live($0, draft: nil)) }
        case .artifacts:
            store.artifacts.prefix(5).map { Recent(id: $0.id, title: $0.name, route: .artifact($0)) }
        }
    }

    private var newLabel: String? {
        switch tab {
        case .chat: "Nuevo chat"
        case .projects: "Nuevo proyecto"
        case .code: "Nueva sesión de código"
        case .artifacts: nil
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(shown ? 0.2 : 0)
                .ignoresSafeArea()
                .onTapGesture { close() }
                .accessibilityLabel("Cerrar")
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("peek.dismiss")
            VStack(alignment: .leading, spacing: 0) {
                if recents.isEmpty {
                    Text("Nada reciente")
                        .font(.claude(size: 15))
                        .foregroundStyle(Color.omp.texto2)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                } else {
                    Text("Recientes")
                        .font(.claude(size: 13, weight: .medium))
                        .foregroundStyle(Color.omp.texto2)
                        .padding(.horizontal, 18)
                        .padding(.top, 14)
                        .padding(.bottom, 4)
                    ForEach(recents) { recent in
                        row(recent.title, icon: nil, id: "peek.recent.\(recent.id)") {
                            store.paths[tab] = [recent.route]
                            store.tab = tab
                            close()
                        }
                    }
                }
                if let newLabel {
                    Divider().overlay(Color.omp.separador).padding(.horizontal, 18)
                    row(newLabel, icon: tab == .chat ? .pencil : .plusCircle, id: "peek.new") { startNew() }
                }
            }
            .padding(.vertical, 6)
            .frame(maxWidth: 340, alignment: .leading)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .padding(.horizontal, 24)
            .padding(.bottom, 8)
            .scaleEffect(shown ? 1 : 0.9, anchor: .bottom)
            .opacity(shown ? 1 : 0)
        }
        .onAppear { withAnimation(.spring(duration: 0.35, bounce: 0.2)) { shown = true } }
    }

    private func row(_ title: String, icon: CI?, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let icon { CIcon(icon, size: 20) }
                Text(title).font(.claude(size: 17)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color.omp.texto)
            .padding(.horizontal, 18)
            .frame(minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func startNew() {
        close()
        switch tab {
        case .chat: store.showRoot(.chat)
        case .projects: store.sheet = .newProject
        case .code: store.sheet = .newLive(nil)
        case .artifacts: break
        }
    }

    private func close() {
        withAnimation(.spring(duration: 0.3)) { store.peek = nil }
    }
}
