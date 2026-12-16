import SwiftUI

@main
struct OmpMovilApp: App {
    init() { Notifier.shared.setUp() }

    var body: some Scene {
        WindowGroup {
            RootView()
                .tint(.omp.acento)
        }
    }
}

let defaultServer = "http://192.168.10.150:8787"

struct RootView: View {
    @AppStorage("server") private var server = defaultServer
    @AppStorage("token") private var token = ""
    @AppStorage("appearance") private var appearance = "system"

    private var colorScheme: ColorScheme? {
        switch appearance {
        case "dark": .dark
        case "light": .light
        default: nil
        }
    }

    var body: some View {
        Group {
            if let api = API(server: server, token: token) {
                MainView(api: api)
                    .id("\(server)|\(token)")
            } else {
                NavigationStack { SettingsView() }
            }
        }
        .ompScreen()
        .preferredColorScheme(colorScheme)
    }
}

/// Las cuatro pestañas siguen vivas a la vez para no perder la navegación ni el texto escrito al cambiar.
/// El cajón de chats va detrás: al abrirlo, todo lo demás se desplaza a la derecha y queda asomando.
struct MainView: View {
    @State private var store: AppStore
    @State private var width: CGFloat = 0
    /// Arrastre en vivo del cajón: el contenido sigue al dedo y al soltar se decide por posición y velocidad.
    @State private var dragX: CGFloat = 0
    @State private var dragging = false
    @Environment(\.scenePhase) private var phase

    init(api: API) {
        _store = State(initialValue: AppStore(api: api))
    }

    var body: some View {
        @Bindable var store = store
        let open = store.drawerOpen
        let drawerWidth = width * 0.85
        // Desplazamiento actual del contenido y su fracción respecto al cajón completo.
        let x = min(max((open ? drawerWidth : 0) + dragX, 0), drawerWidth)
        let progress = drawerWidth > 0 ? x / drawerWidth : (open ? 1 : 0)
        ZStack(alignment: .leading) {
            // Solo existe abierto o arrastrándose: montado y oculto seguía en el árbol de accesibilidad y tapaba la pantalla.
            if open || dragging {
                ChatsDrawer()
                    .frame(width: drawerWidth)
                    .transition(.opacity)
                    .simultaneousGesture(drawerDrag(drawerWidth))
            }
            content
                .simultaneousGesture(edgeDrag(drawerWidth))
                .allowsHitTesting(!open)
                .accessibilityHidden(open)
                .ignoresSafeArea(.keyboard, edges: open ? .bottom : [])
                .overlay {
                    // Atenúa la pantalla asomando; tocarla o arrastrarla a la izquierda cierra el cajón.
                    Color.black.opacity(0.35 * progress)
                        .contentShape(Rectangle())
                        .onTapGesture { store.drawerOpen = false }
                        .gesture(drawerDrag(drawerWidth))
                        .allowsHitTesting(open)
                        .accessibilityHidden(!open)
                        .accessibilityLabel("Cerrar chats")
                        .accessibilityAddTraits(.isButton)
                }
                .mask { RoundedRectangle(cornerRadius: 48 * progress, style: .continuous).ignoresSafeArea() }
                .offset(x: x)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .animation(.smooth(duration: 0.35), value: open)
        .alert(store.notice?.title ?? "", isPresented: Binding(get: { store.notice != nil }, set: { if !$0 { store.notice = nil } }),
               presenting: store.notice) { _ in
            Button("Vale", role: .cancel) {}
        } message: { Text($0.message) }
        .sheet(item: $store.sheet) { sheet in
            Group {
                switch sheet {
                case .settings:
                    NavigationStack { SettingsView() }
                case .newProject:
                    NewSessionView()
                case .newLive(let draft):
                    NewLiveSessionView(draft: draft)
                }
            }
            .environment(store)
        }
        .environment(store)
        .task { await store.refreshArtifacts() }
        .task(id: phase) {
            switch phase {
            case .active: await store.poll()
            case .background: await store.pollInBackground()
            default: return
            }
        }
        .onOpenURL { store.handle($0) }
    }

    /// Arrastre para abrir desde el borde izquierdo: solo en la raíz de Chat y Code (donde está el ☰), para no
    /// pisar el gesto de volver atrás de las pantallas apiladas.
    private func edgeDrag(_ drawerWidth: CGFloat) -> some Gesture {
        // Espacio global: la vista que recibe el gesto es la que se desplaza, y en el local el dedo «no se movería».
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onChanged { v in
                if !dragging {
                    guard !store.drawerOpen, store.sheet == nil, store.peek == nil,
                          store.tab == .chat || store.tab == .code, store.path(store.tab).isEmpty,
                          v.startLocation.x < 24, v.translation.width > abs(v.translation.height) else { return }
                    dragging = true
                }
                dragX = min(max(v.translation.width, 0), drawerWidth)
            }
            .onEnded { v in
                guard dragging else { return }
                settle(open: v.translation.width > drawerWidth * 0.4 || v.predictedEndTranslation.width > drawerWidth * 0.6)
            }
    }

    /// Arrastre a la izquierda sobre el cajón o sobre la pantalla asomando: el contenido sigue al dedo.
    private func drawerDrag(_ drawerWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onChanged { v in
                if !dragging {
                    guard store.drawerOpen, v.translation.width < -abs(v.translation.height) else { return }
                    dragging = true
                }
                dragX = min(max(v.translation.width, -drawerWidth), 0)
            }
            .onEnded { v in
                guard dragging else { return }
                settle(open: !(v.translation.width < -drawerWidth * 0.3 || v.predictedEndTranslation.width < -drawerWidth * 0.5))
            }
    }

    private func settle(open: Bool) {
        withAnimation(.smooth(duration: 0.35)) {
            dragging = false
            dragX = 0
            store.drawerOpen = open
        }
    }

    // La barra va debajo, no superpuesta: un safeAreaBar externo no llega dentro de los
    // NavigationStack y el compositor de cada pestaña acabaría tapado por ella.
    private var content: some View {
        VStack(spacing: 0) {
            ZStack {
                ForEach(AppTab.allCases, id: \.self) { tab in
                    let shown = store.tab == tab
                    TabStack(tab: tab)
                        .environment(\.isTabVisible, shown)
                        .opacity(shown ? 1 : 0)
                        .allowsHitTesting(shown)
                        .accessibilityHidden(!shown)
                        // accessibilityHidden no llega dentro del NavigationStack: la visible va encima para
                        // que la prueba de toque de accesibilidad no encuentre antes la de otra pestaña.
                        .zIndex(shown ? 1 : 0)
                }
            }
            ClaudeTabBar()
        }
        .overlay {
            if let peek = store.peek {
                TabPeek(tab: peek)
            }
        }
    }
}

extension EnvironmentValues {
    /// Falso en las pestañas que siguen montadas pero ocultas: sus pantallas no deben seguir vivas.
    @Entry var isTabVisible = true
}

/// Pila de navegación de una pestaña.
struct TabStack: View {
    @Environment(AppStore.self) private var store
    let tab: AppTab

    var body: some View {
        NavigationStack(path: Binding(get: { store.path(tab) }, set: { store.paths[tab] = $0 })) {
            root
                .navigationDestination(for: Route.self) { RouteView(route: $0) }
        }
    }

    @ViewBuilder private var root: some View {
        switch tab {
        case .chat: HomeView()
        case .projects: ProjectsView()
        case .code: CodeView()
        case .artifacts: ArtifactsView()
        }
    }
}

struct RouteView: View {
    @Environment(AppStore.self) private var store
    let route: Route

    var body: some View {
        switch route {
        case .session(let id, let title, let draft):
            // Abierta desde un enlace en frío, la ruta no conoce aún el título: se toma de la lista cuando llega.
            OpenSessionView(id: id, title: store.sessions.first { $0.id == id }?.displayTitle ?? title, draft: draft)
        case .live(let host, let draft):
            ChatScreen(api: store.api, host: host, draft: draft)
        case .project(let cwd):
            ProjectView(cwd: cwd)
        case .artifact(let artifact):
            ArtifactDetailView(artifact: artifact)
        }
    }
}

/// Abre una conversación guardada: en el terminal de Herdr que ya la tenga, en uno nuevo si la
/// pasarela puede abrirlo, o por RPC en el servidor. Decide una vez al entrar.
struct OpenSessionView: View {
    @Environment(AppStore.self) private var store
    let id: String
    let title: String
    let draft: Draft?
    @State private var target: Target?
    @State private var failure: String?
    @State private var preview: ChatModel?
    @State private var attempt = 0

    private enum Target { case live(LiveHost), rpc }

    /// Terminal de Herdr que ya tiene la conversación, si la lista ya lo sabe: se entra directo, sin pantalla de espera.
    private var known: LiveHost? { store.sessions.first { $0.id == id }?.host }

    var body: some View {
        switch target ?? known.map(Target.live) {
        case .live(let host):
            ChatScreen(api: store.api, host: host, draft: draft, seed: preview)
                .onAppear { if target == nil { target = .live(host) } }
        case .rpc:
            ChatScreen(api: store.api, sessionId: id, title: title, draft: draft, seed: preview)
        case nil:
            Group {
                if let preview, !preview.messages.isEmpty {
                    // Lo guardado se ve ya; abrir en Herdr puede tardar varios segundos.
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 22) {
                            ForEach(preview.display) { MessageView(msg: $0, tools: preview.tools) }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                    }
                    .defaultScrollAnchor(.bottom)
                    .safeAreaBar(edge: .bottom, spacing: 0) {
                        status
                            .padding(16)
                            .frame(maxWidth: .infinity)
                            .glassEffect(.regular, in: .rect(cornerRadius: 24))
                            .padding(.horizontal, 12)
                            .padding(.bottom, 4)
                    }
                } else {
                    status
                        .padding(24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(Color.omp.fondo)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .task(id: attempt) { await open() }
            .task {
                let p = ChatModel(api: store.api, sessionId: id)
                await p.preview()
                preview = p
            }
        }
    }

    private var status: some View {
        VStack(spacing: 16) {
            if let failure {
                Text(failure).font(.claude(.body)).foregroundStyle(Color.omp.texto)
                Button("Reintentar") { attempt += 1 }
                    .font(.claude(.body).weight(.semibold))
                Button("Abrir aquí sin Herdr") { target = .rpc }
                    .font(.claude(.body))
                    .accessibilityIdentifier("open.rpc")
            } else {
                ProgressView(store.herdr == nil ? "Abriendo…" : "Abriendo en Herdr…")
            }
        }
        .multilineTextAlignment(.center)
    }

    private func open() async {
        failure = nil
        // Si el primer refresco falló no se sabe si hay Herdr: se reintenta antes de decidir.
        if !store.sessionsLoaded || store.sessionsError != nil { await store.refreshSessions() }
        if let host = store.sessions.first(where: { $0.id == id })?.host {
            withAnimation(.smooth) { target = .live(host) }
        } else if draft != nil || store.herdr == nil {
            withAnimation(.smooth) { target = .rpc }
        } else {
            do {
                let host = try await store.api.openSession(id)
                withAnimation(.smooth) { target = .live(host) }
            } catch {
                if !error.isCancellation { failure = error.localizedDescription }
            }
        }
    }
}
