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

    /// Misma pantalla aunque cambie el título o el borrador: sirve para no apilar dos veces lo mismo.
    func sameTarget(_ other: Route) -> Bool {
        switch (self, other) {
        case (.session(let a, _, _), .session(let b, _, _)): a == b
        case (.live(let a, _), .live(let b, _)): a.id == b.id
        case (.project(let a), .project(let b)): a == b
        case (.artifact(let a), .artifact(let b)): a.id == b.id
        default: false
        }
    }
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

/// Aviso modal de algo que el usuario ha pedido y ha fallado (cerrar una sesión, abrir un enlace).
struct Notice {
    let title: String
    let message: String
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

    /// Aviso modal pendiente; `MainView` lo muestra.
    var notice: Notice?
    /// Sube cuando una sesión de Code arranca con el borrador del compositor, que entonces se vacía.
    var draftSent = 0
    /// Sube al tocar la pestaña activa estando ya en su raíz: la lista vuelve arriba.
    private(set) var topTicks: [AppTab: Int] = [:]

    private(set) var sessions: [SessionInfo] = []
    /// Chats agrupados por carpeta y sesiones vivas de todas las máquinas: se recalculan al cambiar su origen.
    private(set) var projects: [Project] = []
    private(set) var liveHosts: [LiveHost] = []
    var sessionsError: String?
    var sessionsLoaded = false
    /// Máquina donde la pasarela abre conversaciones en Herdr; nil = se abren por RPC en el servidor.
    var herdr: String?
    private(set) var machines: [Machine] = []
    var liveError: String?
    var liveLoaded = false
    var artifacts: [Artifact] = []
    var artifactsError: String?
    var artifactsLoaded = false
    /// Claves fijadas en Code: `session:<id>`.
    private(set) var pinned: [String] = UserDefaults.standard.stringArray(forKey: "pinned") ?? []

    /// Fallos de sondeo seguidos: el aviso de conexión no sale hasta el segundo, salvo si aún no hay datos.
    private var sessionFailures = 0
    private var liveFailures = 0
    private var linkTask: Task<Void, Never>?

    init(api: API) {
        self.api = api
    }

    // MARK: datos derivados

    func isPinned(_ key: String) -> Bool { pinned.contains(key) }

    func togglePin(_ key: String) {
        if let i = pinned.firstIndex(of: key) { pinned.remove(at: i) } else { pinned.insert(key, at: 0) }
        UserDefaults.standard.set(pinned, forKey: "pinned")
    }

    // MARK: carga

    /// Las peticiones se cancelan al pasar la app a segundo plano o `.inactive`: no son un fallo de conexión.
    /// Solo se asigna lo que cambia: cada escritura reevalúa las cuatro pestañas, que siguen montadas.
    func refreshSessions() async {
        do {
            let r = try await api.sessions()
            if sessions != r.sessions {
                announce(old: sessions, new: r.sessions)
                sessions = r.sessions
                projects = Dictionary(grouping: r.sessions.filter { !($0.cwd ?? "").isEmpty }) { $0.cwd ?? "" }
                    .map { Project(cwd: $0.key, sessions: $0.value.sorted { $0.updated > $1.updated }) }
                    .sorted { $0.updated > $1.updated }
            }
            if herdr != r.herdr { herdr = r.herdr }
            sessionFailures = 0
            if sessionsError != nil { sessionsError = nil }
        } catch {
            if error.isCancellation { return }
            sessionFailures += 1
            if sessionFailures >= 2 || sessions.isEmpty { sessionsError = error.localizedDescription }
        }
        if !sessionsLoaded { sessionsLoaded = true }
    }

    func refreshLive() async {
        do {
            let r = try await api.live()
            if machines != r {
                let hosts = r.flatMap(\.hosts)
                announce(old: liveHosts, new: hosts)
                machines = r
                liveHosts = hosts.sorted { $0.startedAt > $1.startedAt }
            }
            liveFailures = 0
            if liveError != nil { liveError = nil }
        } catch {
            if error.isCancellation { return }
            liveFailures += 1
            if liveFailures >= 2 || machines.isEmpty { liveError = error.localizedDescription }
        }
        if !liveLoaded { liveLoaded = true }
    }

    func refreshArtifacts() async {
        do {
            let r = try await api.artifacts()
            if artifacts != r { artifacts = r }
            if artifactsError != nil { artifactsError = nil }
        } catch {
            if error.isCancellation { return }
            artifactsError = error.localizedDescription
        }
        if !artifactsLoaded { artifactsLoaded = true }
    }

    /// Conversaciones y sesiones vivas cada 2 s mientras la app está en primer plano. Cada lista tiene su
    /// propio bucle: un `/api/live` lento (ssh a otra máquina) no retrasa los chats. El periodo es fijo.
    func poll() async {
        async let a: Void = pollLoop { await self.refreshSessions() }
        async let b: Void = pollLoop { await self.refreshLive() }
        _ = await (a, b)
    }

    /// Al salir, iOS deja ~30 s más de vida pidiéndolo: se sigue sondeando para avisar si algo acaba entonces.
    func pollInBackground() async {
        let polling = Task { await poll() }
        let id = UIApplication.shared.beginBackgroundTask(withName: "avisos") { polling.cancel() }
        await withTaskCancellationHandler { await polling.value } onCancel: { polling.cancel() }
        UIApplication.shared.endBackgroundTask(id)
    }

    // MARK: avisos

    /// Conversaciones RPC del servidor que acaban o piden decisión; las de Herdr las avisa la lista Collab.
    private func announce(old: [SessionInfo], new: [SessionInfo]) {
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for s in new where s.host == nil {
            guard let o = before[s.id] else { continue }
            let what = s.input == true && o.input != true ? "necesita tu decisión" : o.busy && !s.busy ? "ha terminado" : nil
            if let what {
                Notifier.shared.post(key: s.id, title: "omp · servidor", body: "\(s.displayTitle): \(what)", url: "ompmovil://session/\(s.id)")
            }
        }
    }

    private func announce(old: [LiveHost], new: [LiveHost]) {
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for h in new {
            guard let o = before[h.id] else { continue }
            let what: String? = if h.inputRequired && !o.inputRequired {
                ["approval": "necesita tu aprobación", "ask": "tiene una pregunta"][h.inputKind ?? ""] ?? "necesita tu decisión"
            } else if o.busy == true && h.busy != true {
                "ha terminado"
            } else { nil }
            if let what {
                Notifier.shared.post(key: h.id, title: "omp · \(h.machine)", body: "\(h.displayTitle): \(what)",
                                     url: "ompmovil://live/\(h.machine)/\(h.instanceId)")
            }
        }
    }

    private func pollLoop(_ refresh: @MainActor () async -> Void) async {
        let clock = ContinuousClock()
        while !Task.isCancelled {
            let next = clock.now + .seconds(2)
            await refresh()
            try? await Task.sleep(until: next, clock: clock)
        }
    }

    // MARK: navegación

    func path(_ t: AppTab) -> [Route] { paths[t] ?? [] }

    func openDrawer() {
        peek = nil
        // Con el teclado de Inicio o Proyecto subido, el campo oculto conservaría el foco y taparía el cajón.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        drawerOpen = true
    }

    /// Abre `route` en la pestaña indicada (o la actual) encima de lo que hubiera, salvo que ya sea lo último.
    func open(_ route: Route, in t: AppTab? = nil) {
        let target = t ?? tab
        peek = nil
        drawerOpen = false
        tab = target
        if path(target).last?.sameTarget(route) != true { paths[target] = path(target) + [route] }
    }

    /// Deja la pestaña en su pantalla principal y la muestra.
    func showRoot(_ t: AppTab) {
        peek = nil
        drawerOpen = false
        paths[t] = []
        tab = t
    }

    /// Tocar la pestaña ya elegida: vuelve a su raíz y, si ya estaba en ella, sube la lista.
    func retap(_ t: AppTab) {
        if path(t).isEmpty { topTicks[t, default: 0] += 1 } else { paths[t] = [] }
    }

    /// Crea una conversación y la abre, con el borrador si lo hay (la propia pantalla lo envía):
    /// en un terminal de Herdr si la pasarela puede, si no por RPC en el servidor.
    func startChat(cwd: String = chatFolder, draft: Draft?, title: String? = nil, in t: AppTab = .chat) async throws {
        if let herdr {
            open(.live(try await api.spawn(machine: herdr, cwd: cwd, model: nil, thinking: nil), draft: draft), in: t)
        } else {
            open(.session(id: try await api.newSession(cwd: cwd), title: draft?.title ?? title ?? "Nueva conversación", draft: draft), in: t)
        }
    }

    /// Enlaces `ompmovil://live/<máquina>/<instanceId>` y `ompmovil://session/<id>`.
    func handle(_ url: URL) {
        let parts = url.pathComponents.filter { $0 != "/" }
        peek = nil
        drawerOpen = false
        sheet = nil
        linkTask?.cancel()
        linkTask = nil
        if url.host == "live", parts.count == 2 {
            let machine = parts[0]
            func find() -> LiveHost? { liveHosts.first { $0.machine == machine && $0.instanceId == parts[1] } }
            if let h = find() {
                show(.live(h, draft: nil), in: .code)
                return
            }
            tab = .code
            linkTask = Task {
                await refreshLive()
                if Task.isCancelled { return }
                if let h = find() {
                    show(.live(h, draft: nil), in: .code)
                } else {
                    notice = Notice(title: "No se ha podido abrir el enlace", message: "La sesión ya no está abierta en \(machine).")
                }
            }
        } else if url.host == "session", parts.count == 1 {
            let title = sessions.first { $0.id == parts[0] }?.displayTitle ?? "Conversación"
            show(.session(id: parts[0], title: title, draft: nil), in: .chat)
        }
    }

    /// Deja `route` como única pantalla de la pestaña; si ya es la visible, no la cierra para volver a abrirla.
    private func show(_ route: Route, in t: AppTab) {
        tab = t
        if path(t).last?.sameTarget(route) != true { paths[t] = [route] }
    }
}
