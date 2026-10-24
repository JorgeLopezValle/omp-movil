import SwiftUI

@main
struct OmpMovilApp: App {
    var body: some Scene {
        WindowGroup { RootView() }
    }
}

let defaultServer = "http://192.168.10.150:8787"

struct RootView: View {
    @AppStorage("server") private var server = defaultServer
    @AppStorage("token") private var token = ""

    var body: some View {
        if let api = API(server: server, token: token) {
            SessionListView(api: api)
        } else {
            NavigationStack { SettingsView() }
        }
    }
}

struct SettingsView: View {
    @AppStorage("server") private var server = defaultServer
    @AppStorage("token") private var token = ""

    var body: some View {
        Form {
            Section("Servidor") {
                TextField(defaultServer, text: $server)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            Section {
                SecureField("Token", text: $token)
            } header: {
                Text("Token")
            } footer: {
                Text("Es OMP_MOVIL_TOKEN de ~/.config/omp-movil/env en el servidor. Funciona en la wifi de casa o con la VPN.")
            }
        }
        .navigationTitle("Ajustes")
    }
}

struct SessionListView: View {
    let api: API
    @State private var sessions: [SessionInfo] = []
    @State private var query = ""
    @State private var error: String?
    @State private var path: [String] = []
    @State private var titles: [String: String] = [:]
    @State private var showNew = false
    @State private var showSettings = false
    @Environment(\.scenePhase) private var phase

    private var filtered: [SessionInfo] {
        guard !query.isEmpty else { return sessions }
        return sessions.filter {
            "\($0.displayTitle) \($0.preview ?? "") \($0.cwd ?? "")".localizedCaseInsensitiveContains(query)
        }
    }

    private var recentFolders: [String] {
        var seen = Set<String>()
        return sessions.compactMap(\.cwd).filter { seen.insert($0).inserted }.prefix(15).map { $0 }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List(filtered) { s in
                NavigationLink(value: s.id) { SessionRow(s: s) }
            }
            .listStyle(.plain)
            .searchable(text: $query, prompt: "Buscar conversaciones")
            .refreshable { await load() }
            .overlay {
                if let error, sessions.isEmpty {
                    ContentUnavailableView("Sin conexión", systemImage: "wifi.slash", description: Text(error))
                }
            }
            .navigationTitle("omp")
            .navigationDestination(for: String.self) { id in
                ChatScreen(api: api, sessionId: id,
                           title: titles[id] ?? sessions.first { $0.id == id }?.displayTitle ?? "Conversación")
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showNew = true } label: { Image(systemName: "square.and.pencil") }
                }
            }
            .sheet(isPresented: $showSettings) {
                NavigationStack {
                    SettingsView().toolbar { Button("Hecho") { showSettings = false } }
                }
            }
            .sheet(isPresented: $showNew) {
                NewSessionView(api: api, recent: recentFolders) { id in
                    titles[id] = "Nueva conversación"
                    path.append(id)
                }
            }
        }
        .task { await load() }
        .onChange(of: path) { if path.isEmpty { Task { await load() } } }
        .onChange(of: phase) { if phase == .active && path.isEmpty { Task { await load() } } }
    }

    private func load() async {
        do {
            sessions = try await api.sessions()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct SessionRow: View {
    let s: SessionInfo

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(s.displayTitle).font(.body).lineLimit(2)
                HStack(spacing: 6) {
                    Text(s.folder).lineLimit(1)
                    Text("·")
                    Text(s.date.formatted(.relative(presentation: .named)))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if s.busy {
                ProgressView().controlSize(.small)
            } else if s.external {
                Image(systemName: "desktopcomputer").foregroundStyle(.orange)
                    .accessibilityLabel("Abierta en el PC")
            } else if s.live {
                Circle().fill(.green).frame(width: 8, height: 8).padding(.top, 6)
            }
        }
        .padding(.vertical, 2)
    }
}

struct NewSessionView: View {
    let api: API
    let recent: [String]
    let onCreate: (String) -> Void
    @State private var cwd = "/home/jorlo"
    @State private var creating = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Carpeta de trabajo") {
                    TextField("/home/jorlo", text: $cwd)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                if !recent.isEmpty {
                    Section("Recientes") {
                        ForEach(recent, id: \.self) { f in
                            Button(f) { cwd = f }.foregroundStyle(f == cwd ? Color.accentColor : .primary)
                        }
                    }
                }
                if let error {
                    Text(error).foregroundStyle(.red)
                }
            }
            .navigationTitle("Nueva conversación")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if creating { ProgressView() } else { Button("Crear") { Task { await create() } } }
                }
            }
        }
    }

    private func create() async {
        creating = true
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
