import SwiftUI

@main
struct OmpMovilApp: App {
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
    @Environment(\.scenePhase) private var phase

    init(api: API) {
        _store = State(initialValue: AppStore(api: api))
    }

    var body: some View {
        @Bindable var store = store
        let open = store.drawerOpen
        let drawerWidth = width * 0.85
        ZStack(alignment: .leading) {
            // Solo existe abierto: montado y oculto seguía en el árbol de accesibilidad y tapaba la pantalla.
            if open {
                ChatsDrawer()
                    .frame(width: drawerWidth)
                    .transition(.opacity)
            }
            content
                .allowsHitTesting(!open)
                .accessibilityHidden(open)
                .ignoresSafeArea(.keyboard, edges: open ? .bottom : [])
                .overlay {
                    // Atenúa la pantalla asomando; tocarla o arrastrarla a la izquierda cierra el cajón.
                    if open {
                        Color.black.opacity(0.35)
                            .contentShape(Rectangle())
                            .onTapGesture { store.drawerOpen = false }
                            .gesture(DragGesture(minimumDistance: 20).onEnded { drag in
                                if drag.translation.width < -40 { store.drawerOpen = false }
                            })
                            .accessibilityLabel("Cerrar chats")
                            .accessibilityAddTraits(.isButton)
                            .transition(.opacity)
                    }
                }
                .mask { RoundedRectangle(cornerRadius: open ? 48 : 0, style: .continuous).ignoresSafeArea() }
                .offset(x: open ? drawerWidth : 0)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .animation(.smooth(duration: 0.35), value: open)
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
        .task { await store.refreshAll() }
        .task(id: phase) {
            guard phase == .active else { return }
            await store.poll()
        }
        .onOpenURL { store.handle($0) }
    }

    // La barra va debajo, no superpuesta: un safeAreaBar externo no llega dentro de los
    // NavigationStack y el compositor de cada pestaña acabaría tapado por ella.
    private var content: some View {
        VStack(spacing: 0) {
            ZStack {
                ForEach(AppTab.allCases, id: \.self) { tab in
                    let shown = store.tab == tab
                    TabStack(tab: tab)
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
            OpenSessionView(id: id, title: title, draft: draft)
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

    private enum Target { case live(LiveHost), rpc }

    var body: some View {
        switch target {
        case .live(let host):
            ChatScreen(api: store.api, host: host, draft: draft, seed: preview)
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
                    .defaultScrollAnchor(.bottom, for: .sizeChanges)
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
            .task { await open() }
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
                Button("Reintentar") { Task { await open() } }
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
        if !store.sessionsLoaded { await store.refreshSessions() }
        if let host = store.sessions.first(where: { $0.id == id })?.host {
            target = .live(host)
        } else if draft != nil || store.herdr == nil {
            target = .rpc
        } else {
            do { target = .live(try await store.api.openSession(id)) }
            catch { failure = error.localizedDescription }
        }
    }
}
