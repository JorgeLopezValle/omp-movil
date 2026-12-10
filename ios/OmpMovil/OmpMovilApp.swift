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

/// Sesión viva pedida por un enlace `ompmovil://live/<máquina>/<instanceId>`.
struct LiveTarget: Hashable {
    let machine: String
    let instanceId: String
}

struct RootView: View {
    @AppStorage("server") private var server = defaultServer
    @AppStorage("token") private var token = ""
    @AppStorage("appearance") private var appearance = "system"
    @State private var tab = "chats"
    @State private var openSession: String?
    @State private var openLive: LiveTarget?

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
                TabView(selection: $tab) {
                    SessionListView(api: api, openId: $openSession)
                        .tabItem { Label("Chats", systemImage: "bubble.left.and.bubble.right").accessibilityIdentifier("tab.chats") }
                        .tag("chats")
                    LiveListView(api: api, open: $openLive)
                        .tabItem { Label("Code", systemImage: "laptopcomputer").accessibilityIdentifier("tab.code") }
                        .tag("code")
                }
                .toolbarBackground(Color.omp.fondo, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)
                .id(server)
                .id(token)
            } else {
                NavigationStack { SettingsView() }
            }
        }
        .ompScreen()
        .preferredColorScheme(colorScheme)
        .onOpenURL { url in
            let parts = url.pathComponents.filter { $0 != "/" }
            if url.host == "live", parts.count == 2 {
                openLive = LiveTarget(machine: parts[0], instanceId: parts[1])
                tab = "code"
            } else if url.host == "session", parts.count == 1 {
                openSession = parts[0]
                tab = "chats"
            }
        }
    }
}

struct SettingsView: View {
    @AppStorage("server") private var server = defaultServer
    @AppStorage("token") private var token = ""
    @AppStorage("appearance") private var appearance = "system"
    @State private var draftServer: String
    @State private var draftToken: String
    @State private var draftAppearance: String
    @State private var showToken = false
    @State private var testing = false
    @State private var connected = false
    @State private var connectionError: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init() {
        let defaults = UserDefaults.standard
        _draftServer = State(initialValue: defaults.string(forKey: "server") ?? defaultServer)
        _draftToken = State(initialValue: defaults.string(forKey: "token") ?? "")
        _draftAppearance = State(initialValue: defaults.string(forKey: "appearance") ?? "system")
    }

    private var validDraft: Bool {
        guard let api = API(server: draftServer, token: draftToken) else { return false }
        return ["http", "https"].contains(api.base.scheme?.lowercased() ?? "")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    sectionHeading("Servidor")
                    VStack(spacing: 0) {
                        fieldLayout {
                            Text("URL").frame(minWidth: 64, alignment: .leading)
                            TextField(defaultServer, text: $draftServer)
                                .font(.claudeMono(.subheadline))
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .accessibilityLabel("URL del servidor")
                                .accessibilityIdentifier("settings.server")
                        }
                        Divider().overlay(Color.omp.separador).padding(.leading, 16)
                        fieldLayout {
                            Text("Token").frame(minWidth: 64, alignment: .leading)
                            HStack(spacing: 4) {
                                Group {
                                    if showToken {
                                        TextField("Token", text: $draftToken)
                                    } else {
                                        SecureField("Token", text: $draftToken)
                                    }
                                }
                                .font(.claudeMono(.subheadline))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .privacySensitive()
                                .accessibilityLabel("Token del servidor")
                                .accessibilityIdentifier("settings.token")
                                Button { showToken.toggle() } label: {
                                    Image(systemName: showToken ? "eye.slash" : "eye")
                                        .foregroundStyle(Color.omp.texto2)
                                        .frame(width: 44, height: 44)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(showToken ? "Ocultar token" : "Mostrar token")
                                .accessibilityIdentifier("settings.showToken")
                            }
                        }
                    }
                    .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    Text("La URL del servidor omp de casa, con su puerto. El token es OMP_MOVIL_TOKEN de ~/.config/omp-movil/env en el servidor. Fuera de casa necesitas la VPN. Los cambios se aplican al guardar.")
                        .font(.claude(.footnote))
                        .foregroundStyle(Color.omp.texto3)
                        .padding(.horizontal, 16)
                }

                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 12) {
                        Image(systemName: connectionError != nil ? "exclamationmark.circle" : connected ? "checkmark.circle.fill" : "network")
                            .foregroundStyle(connectionError != nil ? Color.omp.aviso : connected ? Color.omp.exito : Color.omp.texto2)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(testing ? "Conectando…" : connected ? "Conectado" : connectionError != nil ? "Sin conexión" : "Conexión sin comprobar")
                                .font(.claude(.callout))
                            if let connectionError {
                                Text(connectionError).font(.claude(.footnote)).foregroundStyle(Color.omp.texto2)
                            }
                        }
                        Spacer(minLength: 0)
                        if testing { ProgressView().tint(.omp.acento) }
                    }
                    .padding(16)
                    .accessibilityElement(children: .combine)
                    Divider().overlay(Color.omp.separador).padding(.leading, 16)
                    Button { Task { await testConnection() } } label: {
                        Text("Probar conexión")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 4)
                    }
                    .disabled(!validDraft || testing)
                    .accessibilityIdentifier("settings.testConnection")
                }
                .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

                VStack(alignment: .leading, spacing: 8) {
                    sectionHeading("Apariencia")
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 4) { appearanceOptions }
                        VStack(spacing: 4) { appearanceOptions }
                    }
                    .padding(4)
                    .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Apariencia")
                }
            }
            .padding(16)
        }
        .safeAreaInset(edge: .bottom) {
            Button { save() } label: {
                Text("Guardar y conectar")
                    .font(.claude(.body).weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .foregroundStyle(Color.omp.sobreAcento)
                    .background(Color.omp.acento, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!validDraft || testing)
            .opacity(validDraft && !testing ? 1 : 0.5)
            .accessibilityIdentifier("settings.save")
            .padding(16)
            .background(Color.omp.superficie)
        }
        .navigationTitle("Ajustes")
        .navigationBarTitleDisplayMode(.inline)
        .foregroundStyle(Color.omp.texto)
        .background(Color.omp.superficie)
        .toolbarBackground(Color.omp.superficie, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .onChange(of: draftServer) { invalidateConnection() }
        .onChange(of: draftToken) { invalidateConnection() }
    }

    @ViewBuilder private var appearanceOptions: some View {
        ForEach(["system", "dark", "light"], id: \.self) { value in
            Button { draftAppearance = value } label: {
                Text(value == "system" ? "Sistema" : value == "dark" ? "Oscuro" : "Claro")
                    .font(.claude(.subheadline).weight(draftAppearance == value ? .semibold : .regular))
                    .foregroundStyle(Color.omp.texto)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .padding(.horizontal, 8)
                    .background(draftAppearance == value ? Color.omp.veloAcento : .clear,
                                in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(draftAppearance == value ? .isSelected : [])
            .accessibilityIdentifier("settings.appearance.\(value)")
        }
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(title).font(.claude(.footnote).weight(.semibold)).foregroundStyle(Color.omp.texto3)
            .padding(.horizontal, 16)
            .accessibilityAddTraits(.isHeader)
    }

    private func fieldLayout<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout { content() }
            .frame(minHeight: 52)
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
    }

    private func invalidateConnection() {
        connected = false
        connectionError = nil
    }

    @MainActor private func testConnection() async {
        guard validDraft, let api = API(server: draftServer, token: draftToken), !testing else { return }
        let testedServer = draftServer
        let testedToken = draftToken
        testing = true
        connected = false
        connectionError = nil
        defer { testing = false }
        do {
            _ = try await api.sessions()
            guard draftServer == testedServer, draftToken == testedToken else { return }
            connected = true
        } catch {
            guard draftServer == testedServer, draftToken == testedToken else { return }
            connectionError = error.localizedDescription
        }
    }

    private func save() {
        guard validDraft else { return }
        token = draftToken
        server = draftServer.trimmingCharacters(in: .whitespacesAndNewlines)
        appearance = draftAppearance
        dismiss()
    }
}

struct SessionListView: View {
    let api: API
    @Binding var openId: String?
    @State private var sessions: [SessionInfo] = []
    @State private var query = ""
    @State private var error: String?
    @State private var loading = false
    @State private var hasLoaded = false
    @State private var lastConnected: Date?
    @State private var path: [String] = []
    @State private var titles: [String: String] = [:]
    @State private var showNew = false
    @State private var showSettings = false
    @Environment(\.scenePhase) private var phase

    private var filtered: [SessionInfo] {
        sessions.filter {
            query.isEmpty || "\($0.displayTitle) \($0.preview ?? "") \($0.cwd ?? "")".localizedCaseInsensitiveContains(query)
        }.sorted { $0.updated > $1.updated }
    }

    private var groups: [(title: String, sessions: [SessionInfo])] {
        let calendar = Calendar.current
        let weekStart = calendar.dateInterval(of: .weekOfYear, for: Date())?.start ?? calendar.startOfDay(for: Date())
        var today: [SessionInfo] = []
        var week: [SessionInfo] = []
        var older: [SessionInfo] = []
        for session in filtered {
            if calendar.isDateInToday(session.date) { today.append(session) }
            else if session.date >= weekStart { week.append(session) }
            else { older.append(session) }
        }
        return [("Hoy", today), ("Esta semana", week), ("Anteriores", older)].filter { !$0.1.isEmpty }
    }

    private var recentFolders: [String] {
        var seen = Set<String>()
        return sessions.sorted { $0.updated > $1.updated }.compactMap(\.cwd)
            .filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(15).map { $0 }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if error == nil || !sessions.isEmpty { searchField }
                    if !sessions.isEmpty, let error { connectionBanner(error) }
                    if sessions.isEmpty, let error {
                        offlineView(error)
                    } else if !hasLoaded {
                        ProgressView("Cargando conversaciones…")
                            .tint(.omp.acento)
                            .frame(maxWidth: .infinity, minHeight: 240)
                    } else if filtered.isEmpty {
                        emptyView
                    } else {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(groups, id: \.title) { group in
                                Text(group.title)
                                    .font(.claude(.footnote).weight(.semibold))
                                    .foregroundStyle(Color.omp.texto3)
                                    .padding(.horizontal, 4)
                                    .padding(.top, 16)
                                    .padding(.bottom, 2)
                                    .accessibilityAddTraits(.isHeader)
                                ForEach(group.sessions) { session in
                                    NavigationLink(value: session.id) { SessionRow(s: session) }
                                        .buttonStyle(.plain)
                                        .accessibilityIdentifier("session.\(session.id)")
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await load() }
            .navigationTitle("omp")
            .navigationBarTitleDisplayMode(.large)
            .ompScreen()
            .navigationDestination(for: String.self) { id in
                ChatScreen(api: api, sessionId: id,
                           title: titles[id] ?? sessions.first { $0.id == id }?.displayTitle ?? "Conversación")
                    .toolbar(.hidden, for: .tabBar)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape").frame(width: 44, height: 44)
                            .foregroundStyle(Color.omp.acento)
                    }
                    .accessibilityLabel("Ajustes")
                    .accessibilityIdentifier("sessions.settings")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showNew = true } label: {
                        Image(systemName: "square.and.pencil").frame(width: 44, height: 44)
                            .foregroundStyle(Color.omp.acento)
                    }
                    .disabled(error != nil)
                    .accessibilityLabel("Nueva conversación")
                    .accessibilityIdentifier("sessions.new")
                }
            }
            .sheet(isPresented: $showSettings, onDismiss: { Task { await load() } }) {
                NavigationStack {
                    SettingsView().toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Listo") { showSettings = false }
                                .foregroundStyle(Color.omp.acentoTexto)
                                .frame(minHeight: 44)
                                .accessibilityIdentifier("settings.done")
                        }
                    }
                }
                .ompSheet()
            }
            .sheet(isPresented: $showNew) {
                NewSessionView(api: api, recent: recentFolders) { id in
                    titles[id] = "Nueva conversación"
                    path.append(id)
                }
                .ompSheet()
            }
        }
        .task { await load() }
        .onChange(of: path) { if path.isEmpty { Task { await load() } } }
        .onChange(of: openId, initial: true) {
            if let id = openId { path = [id]; openId = nil }
        }
        .onChange(of: phase) { if phase == .active && path.isEmpty { Task { await load() } } }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.omp.texto2).accessibilityHidden(true)
            TextField("Buscar...", text: $query)
                .accessibilityLabel("Buscar conversaciones")
                .accessibilityIdentifier("sessions.search")
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                }
                .foregroundStyle(Color.omp.texto2)
                .accessibilityLabel("Borrar búsqueda")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, query.isEmpty ? 12 : 0)
        .frame(minHeight: 44)
        .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var emptyView: some View {
        VStack(spacing: 12) {
            Image(systemName: query.isEmpty ? "bubble.left.and.bubble.right" : "magnifyingglass")
                .font(.claude(.largeTitle)).foregroundStyle(Color.omp.acento).accessibilityHidden(true)
            Text(query.isEmpty ? "Sin conversaciones" : "Sin resultados").font(.claude(.title2).bold())
            Text(query.isEmpty ? "Crea una conversación para empezar a trabajar con omp." : "Prueba con otro título o carpeta.")
                .font(.claude(.subheadline)).foregroundStyle(Color.omp.texto2)
            if query.isEmpty {
                Button("Nueva conversación") { showNew = true }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("sessions.emptyNew")
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: 280)
        .padding(20)
    }

    private func offlineView(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.slash")
                .font(.claude(size: 40))
                .foregroundStyle(Color.omp.acento)
                .frame(width: 88, height: 88)
                .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
                .padding(.bottom, 8)
                .accessibilityHidden(true)
            Text("Estás sin conexión").font(.claude(.title2).bold())
            Text("No llego a tu servidor. Conéctate al wifi de casa o activa la VPN y vuelve a intentarlo.")
                .font(.claude(.subheadline)).foregroundStyle(Color.omp.texto2)
            Text(api.base.absoluteString)
                .font(.claudeMono(.caption)).foregroundStyle(Color.omp.texto2)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Color.omp.superficie, in: Capsule())
            Text(message).font(.claude(.footnote)).foregroundStyle(Color.omp.texto3)
                .textSelection(.enabled)
            Button { Task { await load() } } label: {
                HStack(spacing: 8) {
                    if loading { ProgressView().tint(.omp.sobreAcento) }
                    else { Image(systemName: "arrow.clockwise") }
                    Text(loading ? "Conectando…" : "Reintentar")
                }
                .font(.claude(.body).weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 52)
                .foregroundStyle(Color.omp.sobreAcento)
                .background(Color.omp.acento, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(loading)
            .accessibilityIdentifier("sessions.retry")
            .padding(.top, 12)
            Button { showSettings = true } label: {
                Text("Ajustes del servidor").font(.claude(.body).weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Color.omp.elevada, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("sessions.offlineSettings")
            if let lastConnected {
                Text("Última conexión \(lastConnected.formatted(.relative(presentation: .named)))")
                    .font(.claude(.footnote)).foregroundStyle(Color.omp.texto3).padding(.top, 8)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 20)
        .padding(.vertical, 60)
        .frame(maxWidth: .infinity)
    }

    private func connectionBanner(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Sin conexión · mostrando la última lista", systemImage: "wifi.slash")
                .font(.claude(.footnote).weight(.semibold)).foregroundStyle(Color.omp.aviso)
            Text(message).font(.claude(.footnote)).foregroundStyle(Color.omp.texto2)
            HStack {
                Button("Reintentar") { Task { await load() } }.disabled(loading)
                Spacer()
                Button("Ajustes") { showSettings = true }
            }
            .frame(minHeight: 44)
        }
        .padding(16)
        .background(Color.omp.superficie, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(.top, 8)
    }

    @MainActor private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false; hasLoaded = true }
        do {
            sessions = try await api.sessions()
            lastConnected = Date()
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct SessionRow: View {
    let s: SessionInfo
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var status: String {
        if s.busy { return "Trabajando" }
        if s.external { return "Abierta también en el PC" }
        return s.live ? "Proceso vivo" : ""
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if s.busy {
                    ProgressView().controlSize(.small).tint(.omp.acento)
                } else if s.external {
                    Image(systemName: "desktopcomputer").foregroundStyle(Color.omp.aviso)
                } else if s.live {
                    Circle().fill(Color.omp.exito).frame(width: 10, height: 10)
                        .padding(4).background(Color.omp.exito.opacity(0.18), in: Circle())
                } else {
                    Color.clear
                }
            }
            .frame(width: 24, height: 24)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(s.displayTitle)
                    .font(.claude(.callout).weight(.semibold))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .foregroundStyle(Color.omp.texto)
                (Text(s.folder).font(.claudeMono(.caption))
                    + Text(" · \(s.date.formatted(.relative(presentation: .named)))").font(.claude(.footnote)))
                    .foregroundStyle(Color.omp.texto2)
                    .fixedSize(horizontal: false, vertical: true)
                if s.busy || s.external {
                    Text(status)
                        .font(.claude(.caption).weight(.semibold))
                        .foregroundStyle(s.busy ? Color.omp.acentoTexto : Color.omp.aviso)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(s.busy ? Color.omp.veloAcento : Color.omp.aviso.opacity(0.14), in: Capsule())
                        .padding(.top, 4)
                } else if s.live {
                    Text("Proceso vivo").font(.claude(.caption)).foregroundStyle(Color.omp.exito)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(s.busy ? Color.omp.veloAcento.opacity(0.35) : .clear,
                    in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .background(Color.omp.superficie, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            if s.busy {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.omp.acento.opacity(0.3))
                    .allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(s.displayTitle), \(s.folder), \(s.date.formatted(.relative(presentation: .named)))\(status.isEmpty ? "" : ", \(status)")")
        .accessibilityHint("Abrir conversación")
    }
}

struct NewSessionView: View {
    let api: API
    let recent: [String]
    let onCreate: (String) -> Void
    @State private var cwd = "/home/jorlo"
    @State private var creating = false
    @State private var error: String?
    @FocusState private var folderFocused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Carpeta de trabajo")
                        .font(.claude(.footnote).weight(.semibold)).foregroundStyle(Color.omp.texto3)
                        .padding(.horizontal, 16).padding(.top, 16)
                        .accessibilityAddTraits(.isHeader)
                    HStack(spacing: 10) {
                        Image(systemName: "folder").foregroundStyle(Color.omp.acento).accessibilityHidden(true)
                        TextField("Ruta en el servidor", text: $cwd, axis: .vertical)
                            .font(.claudeMono(.subheadline))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($folderFocused)
                            .accessibilityLabel("Carpeta de trabajo en el servidor")
                            .accessibilityIdentifier("newSession.folder")
                        if !cwd.isEmpty {
                            Button { cwd = ""; folderFocused = true } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(Color.omp.texto3)
                                    .frame(width: 44, height: 44)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Borrar carpeta")
                            .accessibilityIdentifier("newSession.clearFolder")
                        }
                    }
                    .padding(.leading, 14).padding(.trailing, 4).padding(.vertical, 5)
                    .frame(minHeight: 54)
                    .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(folderFocused ? Color.omp.acento : Color.omp.separador, lineWidth: 1.5)
                    }
                    .disabled(creating)
                    Text("Ruta en el servidor. omp se abre en esa carpeta y el agente trabaja dentro de ella.")
                        .font(.claude(.footnote)).foregroundStyle(Color.omp.texto3).padding(.horizontal, 16)

                    if !recent.isEmpty {
                        Text("Recientes").font(.claude(.footnote).weight(.semibold)).foregroundStyle(Color.omp.texto3)
                            .padding(.horizontal, 16).padding(.top, 16)
                            .accessibilityAddTraits(.isHeader)
                        VStack(spacing: 0) {
                            ForEach(recent, id: \.self) { folder in
                                if folder != recent.first {
                                    Divider().overlay(Color.omp.separador).padding(.leading, 62)
                                }
                                Button { cwd = folder; folderFocused = false } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "folder")
                                            .foregroundStyle(Color.omp.acentoTexto)
                                            .frame(width: 34, height: 34)
                                            .background(Color.omp.veloAcento, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                            .accessibilityHidden(true)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text((folder as NSString).lastPathComponent)
                                                .font(.claude(.callout).weight(.semibold)).foregroundStyle(Color.omp.texto)
                                            Text(folder).font(.claudeMono(.caption)).foregroundStyle(Color.omp.texto2)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                        Spacer(minLength: 0)
                                        if folder == cwd {
                                            Image(systemName: "checkmark").foregroundStyle(Color.omp.acento).accessibilityHidden(true)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .padding(.horizontal, 16).padding(.vertical, 8)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(creating)
                                .accessibilityLabel(folder)
                                .accessibilityHint("Usar como carpeta del proyecto")
                                .accessibilityAddTraits(folder == cwd ? .isSelected : [])
                            }
                        }
                        .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    }
                    if let error {
                        Label(error, systemImage: "exclamationmark.circle")
                            .font(.claude(.footnote)).foregroundStyle(Color.omp.error)
                            .padding(.top, 12)
                            .accessibilityIdentifier("newSession.error")
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) {
                Button { Task { await create() } } label: {
                    HStack(spacing: 8) {
                        if creating { ProgressView().tint(.omp.sobreAcento) }
                        Text(creating ? "Creando conversación…" : "Crear conversación")
                    }
                    .font(.claude(.body).weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .foregroundStyle(Color.omp.sobreAcento)
                    .background(Color.omp.acento, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(creating || cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1)
                .accessibilityIdentifier("newSession.create")
                .padding(16)
                .background(Color.omp.superficie)
            }
            .navigationTitle("Nueva conversación")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }.frame(minHeight: 44)
                        .foregroundStyle(Color.omp.acentoTexto)
                        .disabled(creating)
                        .accessibilityIdentifier("newSession.cancel")
                }
            }
            .foregroundStyle(Color.omp.texto)
            .background(Color.omp.superficie)
            .toolbarBackground(Color.omp.superficie, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        }
        .interactiveDismissDisabled(creating)
    }

    @MainActor private func create() async {
        guard !creating, !cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        folderFocused = false
        creating = true
        error = nil
        defer { creating = false }
        do {
            let id = try await api.newSession(cwd: cwd)
            dismiss()
            onCreate(id)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Reemplaza el prefijo `/home/<usuario>` por `~`.
private func shortPath(_ path: String) -> String {
    let parts = path.split(separator: "/")
    guard parts.count >= 2, parts[0] == "home" || parts[0] == "Users" else { return path }
    return parts.count == 2 ? "~" : "~/" + parts.dropFirst(2).joined(separator: "/")
}

/// Pestaña «Code»: sesiones omp vivas en todas las máquinas.
struct LiveListView: View {
    let api: API
    @Binding var open: LiveTarget?
    @State private var machines: [Machine] = []
    @State private var hasLoaded = false
    @State private var error: String?
    @State private var path: [LiveHost] = []
    @State private var showNew = false
    @State private var notice: String?
    @Environment(\.scenePhase) private var phase

    private var polling: Bool { phase == .active && path.isEmpty }

    var body: some View {
        NavigationStack(path: $path) {
            content
                .navigationTitle("Code")
                .navigationBarTitleDisplayMode(.large)
                .ompScreen()
                .navigationDestination(for: LiveHost.self) { host in
                    ChatScreen(api: api, host: host).toolbar(.hidden, for: .tabBar)
                }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showNew = true } label: {
                            Image(systemName: "plus").frame(width: 44, height: 44)
                                .foregroundStyle(Color.omp.acento)
                        }
                        .disabled(!machines.contains { $0.online })
                        .accessibilityLabel("Nueva sesión")
                        .accessibilityIdentifier("live.new")
                    }
                }
                .sheet(isPresented: $showNew) {
                    NewLiveSessionView(api: api, machines: machines) { host in
                        path = [host]
                        Task { await load() }
                    }
                    .ompSheet()
                }
                .alert("Sesión no disponible", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                    Button("Vale") { notice = nil }
                } message: {
                    Text(notice ?? "")
                }
        }
        .task(id: polling) {
            guard polling else { return }
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .task(id: open) {
            guard let target = open else { return }
            await load()
            let host = machines.first { $0.name == target.machine }?.hosts.first { $0.instanceId == target.instanceId }
            if let host { path = [host] } else { notice = "Esa sesión ya no está abierta en \(target.machine)." }
            open = nil
        }
    }

    @ViewBuilder private var content: some View {
        if !hasLoaded {
            ProgressView("Buscando sesiones…").tint(.omp.acento)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                if let error {
                    Label(error, systemImage: "wifi.slash")
                        .font(.claude(.footnote)).foregroundStyle(Color.omp.aviso)
                        .listRowBackground(Color.omp.superficie)
                        .accessibilityIdentifier("live.error")
                }
                ForEach(machines) { machine in
                    Section {
                        if machine.online {
                            ForEach(machine.hosts) { host in
                                NavigationLink(value: host) { LiveRow(h: host) }
                                    .listRowBackground(Color.omp.superficie)
                                    .accessibilityIdentifier("live.host.\(host.machine).\(host.instanceId)")
                                    .swipeActions(edge: .trailing) {
                                        if host.closable == true {
                                            Button(role: .destructive) { Task { await close(host) } } label: {
                                                Label("Cerrar", systemImage: "xmark.circle")
                                            }
                                        }
                                    }
                            }
                        } else if let e = machine.error {
                            Text(e).font(.claude(.footnote)).foregroundStyle(Color.omp.texto3)
                                .listRowBackground(Color.omp.superficie)
                        }
                    } header: {
                        machineHeader(machine)
                    }
                }
                if machines.allSatisfy({ $0.hosts.isEmpty }) { emptyHelp }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .refreshable { await load() }
        }
    }

    private func machineHeader(_ m: Machine) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "desktopcomputer").foregroundStyle(Color.omp.texto2)
            Text(m.name).font(.claude(.subheadline).weight(.semibold)).foregroundStyle(Color.omp.texto)
            Circle().fill(m.online ? Color.omp.exito : Color.omp.texto3).frame(width: 8, height: 8)
            if !m.online { Text("Sin conexión").font(.claude(.footnote)).foregroundStyle(Color.omp.texto3) }
        }
        .textCase(nil)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("live.machine.\(m.name)")
    }

    private var emptyHelp: some View {
        VStack(spacing: 10) {
            Image(systemName: "laptopcomputer").font(.claude(.largeTitle)).foregroundStyle(Color.omp.acento)
                .accessibilityHidden(true)
            Text("Sin sesiones abiertas").font(.claude(.title3).bold())
            Text("Abre omp en tu ordenador con collab.autoStart=control y aparecerá aquí. También puedes iniciar una desde el botón +.")
                .font(.claude(.subheadline)).foregroundStyle(Color.omp.texto2)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .listRowBackground(Color.clear)
        .accessibilityIdentifier("live.empty")
    }

    @MainActor private func load() async {
        do {
            machines = try await api.live()
            error = nil
        } catch {
            if Task.isCancelled { return }
            self.error = error.localizedDescription
        }
        hasLoaded = true
    }

    @MainActor private func close(_ host: LiveHost) async {
        do {
            try await api.closeLive(host)
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct LiveRow: View {
    let h: LiveHost
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var status: String {
        if h.inputRequired { return "Esperando tu decisión" }
        return h.busy == true ? "Trabajando" : "En espera"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if h.inputRequired {
                    Image(systemName: "exclamationmark.bubble.fill").foregroundStyle(Color.omp.aviso)
                } else if h.busy == true {
                    ProgressView().controlSize(.small).tint(.omp.acento)
                } else {
                    Circle().fill(Color.omp.texto3).frame(width: 8, height: 8)
                }
            }
            .frame(width: 24, height: 24)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(h.displayTitle)
                        .font(.claude(.callout).weight(.semibold))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .foregroundStyle(Color.omp.texto)
                    Spacer(minLength: 0)
                    if h.participants > 1 {
                        Label("\(h.participants)", systemImage: "person.2.fill")
                            .font(.claude(.caption).weight(.semibold)).foregroundStyle(Color.omp.texto2)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.omp.elevada, in: Capsule())
                    }
                }
                Text(shortPath(h.cwd) + (h.model.map { " · \($0.id)" } ?? ""))
                    .font(.claudeMono(.caption)).foregroundStyle(Color.omp.texto2)
                    .fixedSize(horizontal: false, vertical: true)
                if h.inputRequired {
                    Text(status)
                        .font(.claude(.caption).weight(.semibold)).foregroundStyle(Color.omp.aviso)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Color.omp.aviso.opacity(0.14), in: Capsule())
                        .padding(.top, 2)
                } else {
                    Text(status)
                        .font(.claude(.caption))
                        .foregroundStyle(h.busy == true ? Color.omp.acentoTexto : Color.omp.texto2)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(h.displayTitle), \(shortPath(h.cwd)), \(status)")
        .accessibilityHint("Abrir sesión")
    }
}

struct NewLiveSessionView: View {
    let api: API
    let machines: [Machine]
    let onStart: (LiveHost) -> Void
    @State private var machine: String
    @State private var dirs: [String] = []
    @State private var cwd = ""
    @State private var model = ""
    @State private var thinking = ""
    @State private var starting = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(api: API, machines: [Machine], onStart: @escaping (LiveHost) -> Void) {
        self.api = api
        self.machines = machines.filter(\.online)
        self.onStart = onStart
        _machine = State(initialValue: self.machines.first?.name ?? "")
    }

    private var trimmedCwd: String { cwd.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canStart: Bool { !starting && !machine.isEmpty && !trimmedCwd.isEmpty }

    private func heading(_ title: String) -> some View {
        Text(title).font(.claude(.footnote).weight(.semibold)).foregroundStyle(Color.omp.texto3)
            .padding(.horizontal, 16).padding(.top, 16)
            .accessibilityAddTraits(.isHeader)
    }

    private func field<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 14).frame(minHeight: 54)
            .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.omp.separador, lineWidth: 1.5) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if machines.count > 1 {
                        heading("Máquina")
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(machines) { m in
                                    Button { machine = m.name } label: {
                                        Label(m.name, systemImage: "desktopcomputer")
                                            .font(.claude(.subheadline).weight(.semibold))
                                            .padding(.horizontal, 14).frame(minHeight: 44)
                                            .foregroundStyle(machine == m.name ? Color.omp.sobreAcento : Color.omp.texto)
                                            .background(machine == m.name ? Color.omp.acento : Color.omp.elevada, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityAddTraits(machine == m.name ? .isSelected : [])
                                    .accessibilityIdentifier("live.newsheet.machine.\(m.name)")
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                        .padding(.horizontal, -16)
                    }
                    heading("Carpeta de trabajo")
                    field {
                        HStack(spacing: 10) {
                            Image(systemName: "folder").foregroundStyle(Color.omp.acento).accessibilityHidden(true)
                            TextField("Ruta en \(machine)", text: $cwd, axis: .vertical)
                                .font(.claudeMono(.subheadline))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .accessibilityLabel("Carpeta de trabajo")
                                .accessibilityIdentifier("live.newsheet.dir")
                        }
                        .padding(.vertical, 5)
                    }
                    .disabled(starting)
                    if !dirs.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(dirs.prefix(10), id: \.self) { dir in
                                if dir != dirs.first { Divider().overlay(Color.omp.separador).padding(.leading, 16) }
                                Button { cwd = dir } label: {
                                    HStack(spacing: 12) {
                                        Text(shortPath(dir)).font(.claudeMono(.caption)).foregroundStyle(Color.omp.texto)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Spacer(minLength: 0)
                                        if dir == cwd { Image(systemName: "checkmark").foregroundStyle(Color.omp.acento) }
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .padding(.horizontal, 16)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(starting)
                                .accessibilityLabel(dir)
                                .accessibilityAddTraits(dir == cwd ? .isSelected : [])
                            }
                        }
                        .background(Color.omp.elevada, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .padding(.top, 4)
                    }
                    heading("Modelo (opcional)")
                    field {
                        TextField("proveedor/modelo · vacío = por defecto", text: $model)
                            .font(.claudeMono(.subheadline))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(.vertical, 14)
                            .accessibilityIdentifier("live.newsheet.model")
                    }
                    .disabled(starting)
                    heading("Esfuerzo de razonamiento")
                    field {
                        Picker("Esfuerzo", selection: $thinking) {
                            Text("Por defecto").tag("")
                            ForEach(thinkingLevels, id: \.self) { Text($0).tag($0) }
                        }
                        .pickerStyle(.menu)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("live.newsheet.thinking")
                    }
                    .disabled(starting)
                    if let error {
                        Label(error, systemImage: "exclamationmark.circle")
                            .font(.claude(.footnote)).foregroundStyle(Color.omp.error)
                            .padding(.top, 12)
                            .accessibilityIdentifier("live.newsheet.error")
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) {
                Button { Task { await start() } } label: {
                    HStack(spacing: 8) {
                        if starting { ProgressView().tint(.omp.sobreAcento) }
                        Text(starting ? "Iniciando…" : "Iniciar")
                    }
                    .font(.claude(.body).weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .foregroundStyle(Color.omp.sobreAcento)
                    .background(Color.omp.acento, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!canStart)
                .opacity(canStart || starting ? 1 : 0.5)
                .accessibilityIdentifier("live.newsheet.start")
                .padding(16)
                .background(Color.omp.superficie)
            }
            .navigationTitle("Nueva sesión")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }.frame(minHeight: 44)
                        .foregroundStyle(Color.omp.acentoTexto)
                        .disabled(starting)
                        .accessibilityIdentifier("live.newsheet.cancel")
                }
            }
            .foregroundStyle(Color.omp.texto)
            .background(Color.omp.superficie)
            .toolbarBackground(Color.omp.superficie, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .task(id: machine) {
                guard !machine.isEmpty else { return }
                let old = dirs
                dirs = (try? await api.dirs(machine: machine)) ?? []
                if cwd.isEmpty || old.contains(cwd) { cwd = dirs.first ?? "" }
            }
        }
        .interactiveDismissDisabled(starting)
    }

    @MainActor private func start() async {
        guard canStart else { return }
        starting = true
        error = nil
        defer { starting = false }
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let host = try await api.spawn(machine: machine, cwd: trimmedCwd,
                                           model: m.isEmpty ? nil : m, thinking: thinking.isEmpty ? nil : thinking)
            dismiss()
            onStart(host)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
