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
struct MainView: View {
    @State private var store: AppStore

    init(api: API) {
        _store = State(initialValue: AppStore(api: api))
    }

    var body: some View {
        @Bindable var store = store
        // La barra va debajo, no superpuesta: un safeAreaBar externo no llega dentro de los
        // NavigationStack y el compositor de cada pestaña acabaría tapado por ella.
        VStack(spacing: 0) {
            ZStack {
                ForEach(AppTab.allCases, id: \.self) { tab in
                    let shown = store.tab == tab
                    TabStack(tab: tab)
                        .opacity(shown ? 1 : 0)
                        .allowsHitTesting(shown)
                        .accessibilityHidden(!shown)
                }
            }
            ClaudeTabBar()
        }
        .overlay {
            if let peek = store.peek {
                TabPeek(tab: peek)
            }
        }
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
        .onOpenURL { store.handle($0) }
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
            ChatScreen(api: store.api, sessionId: id, title: title, draft: draft)
        case .live(let host, let draft):
            ChatScreen(api: store.api, host: host, draft: draft)
        case .chats:
            SessionListView()
        case .project(let cwd):
            ProjectView(cwd: cwd)
        case .artifact(let artifact):
            ArtifactDetailView(artifact: artifact)
        }
    }
}
