import Observation
import SwiftUI

/// Carpeta en la que se abren los chats sueltos de la pestaña Chat.
let chatFolder = "/home/jorlo"

enum AppTab: String, CaseIterable, Hashable {
    case chat, projects, code, artifacts

    var label: String {
        switch self {
        case .chat: "Chat"
        case .projects: "Proyectos"
        case .code: "Code"
        case .artifacts: "Artefactos"
        }
    }
}

/// Primer mensaje escrito en Inicio o Code antes de que exista la conversación.
struct Draft: Hashable {
    var text: String
    var images: [Data] = []

    var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && images.isEmpty }
    var title: String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "Nueva conversación" : String(t.prefix(60))
    }
}

enum Route: Hashable {
    case session(id: String, title: String, draft: Draft?)
    case live(LiveHost, draft: Draft?)
    case project(String)
    case artifact(Artifact)
}

/// Proyecto = conversaciones del servidor agrupadas por carpeta de trabajo.
struct Project: Identifiable, Hashable {
    let cwd: String
    let sessions: [SessionInfo]

    var id: String { cwd }
    var name: String {
        let n = (cwd as NSString).lastPathComponent
        return n.isEmpty ? cwd : n
    }
    var updated: Double { sessions.map(\.updated).max() ?? 0 }
    var date: Date { Date(timeIntervalSince1970: updated) }
}

enum AppSheet: Identifiable {
    case settings
    case newProject
    case newLive(Draft?)

    var id: String {
        switch self {
        case .settings: "settings"
        case .newProject: "newProject"
        case .newLive: "newLive"
        }
    }
}

@MainActor @Observable
final class AppStore {
    let api: API
    var tab: AppTab = .chat
    var paths: [AppTab: [Route]] = [:]
    var sheet: AppSheet?
    /// Pestaña cuyo menú de pulsación larga está abierto.
    var peek: AppTab?
    /// Cajón lateral de chats abierto: la pantalla principal queda desplazada a la derecha.
    var drawerOpen = false

    var sessions: [SessionInfo] = []
    var sessionsError: String?
    var sessionsLoaded = false
    /// Máquina donde la pasarela abre conversaciones en Herdr; nil = se abren por RPC en el servidor.
    var herdr: String?
    var machines: [Machine] = []
    var liveError: String?
    var liveLoaded = false
    var artifacts: [Artifact] = []
    var artifactsError: String?
    var artifactsLoaded = false
    /// Claves fijadas en Code: `session:<id>` o `live:<máquina>/<instanceId>`.
    private(set) var pinned: [String] = UserDefaults.standard.stringArray(forKey: "pinned") ?? []

    init(api: API) {
        self.api = api
    }

    // MARK: datos derivados

    var projects: [Project] {
        Dictionary(grouping: sessions.filter { !($0.cwd ?? "").isEmpty }) { $0.cwd ?? "" }
            .map { Project(cwd: $0.key, sessions: $0.value.sorted { $0.updated > $1.updated }) }
            .sorted { $0.updated > $1.updated }
    }

    var liveHosts: [LiveHost] {
        machines.flatMap(\.hosts).sorted { $0.startedAt > $1.startedAt }
    }

    func isPinned(_ key: String) -> Bool { pinned.contains(key) }

    func togglePin(_ key: String) {
        if let i = pinned.firstIndex(of: key) { pinned.remove(at: i) } else { pinned.insert(key, at: 0) }
        UserDefaults.standard.set(pinned, forKey: "pinned")
    }

    // MARK: carga

    func refreshSessions() async {
        do {
            let r = try await api.sessions()
            sessions = r.sessions
            herdr = r.herdr
            sessionsError = nil
        } catch {
            sessionsError = error.localizedDescription
        }
        sessionsLoaded = true
    }

    func refreshLive() async {
        do {
            machines = try await api.live()
            liveError = nil
        } catch {
            liveError = error.localizedDescription
        }
        liveLoaded = true
    }

    func refreshArtifacts() async {
        do {
            artifacts = try await api.artifacts()
            artifactsError = nil
        } catch {
            artifactsError = error.localizedDescription
        }
        artifactsLoaded = true
    }

    func refreshAll() async {
        async let a: Void = refreshSessions()
        async let b: Void = refreshLive()
        async let c: Void = refreshArtifacts()
        _ = await (a, b, c)
    }

    /// Conversaciones y sesiones vivas cada 2 s mientras la app está en primer plano.
    func poll() async {
        while !Task.isCancelled {
            async let a: Void = refreshSessions()
            async let b: Void = refreshLive()
            _ = await (a, b)
            try? await Task.sleep(for: .seconds(2))
        }
    }

    // MARK: navegación

    func path(_ t: AppTab) -> [Route] { paths[t] ?? [] }

    func openDrawer() {
        peek = nil
        drawerOpen = true
    }

    /// Abre `route` en la pestaña indicada (o la actual) encima de lo que hubiera.
    func open(_ route: Route, in t: AppTab? = nil) {
        let target = t ?? tab
        peek = nil
        drawerOpen = false
        tab = target
        paths[target] = path(target) + [route]
    }

    /// Deja la pestaña en su pantalla principal y la muestra.
    func showRoot(_ t: AppTab) {
        peek = nil
        drawerOpen = false
        paths[t] = []
        tab = t
    }

    /// Crea una conversación y la abre con el borrador, que la propia pantalla envía:
    /// en un terminal de Herdr si la pasarela puede, si no por RPC en el servidor.
    func startChat(cwd: String = chatFolder, draft: Draft, in t: AppTab = .chat) async throws {
        if let herdr {
            open(.live(try await api.spawn(machine: herdr, cwd: cwd, model: nil, thinking: nil), draft: draft), in: t)
        } else {
            open(.session(id: try await api.newSession(cwd: cwd), title: draft.title, draft: draft), in: t)
        }
    }

    /// Enlaces `ompmovil://live/<máquina>/<instanceId>` y `ompmovil://session/<id>`.
    func handle(_ url: URL) {
        let parts = url.pathComponents.filter { $0 != "/" }
        if url.host == "live", parts.count == 2 {
            paths[.code] = []
            tab = .code
            Task {
                await refreshLive()
                if let h = liveHosts.first(where: { $0.machine == parts[0] && $0.instanceId == parts[1] }) {
                    paths[.code] = [.live(h, draft: nil)]
                } else {
                    liveError = "La sesión ya no está abierta en \(parts[0])."
                }
            }
        } else if url.host == "session", parts.count == 1 {
            let title = sessions.first { $0.id == parts[0] }?.displayTitle ?? "Conversación"
            paths[.chat] = [.session(id: parts[0], title: title, draft: nil)]
            tab = .chat
        }
    }
}
