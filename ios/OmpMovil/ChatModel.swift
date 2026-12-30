import Foundation
import Observation

struct Block: Equatable {
    enum Kind { case text, thinking, tool, image }
    var kind: Kind
    var text = ""          // texto, razonamiento, JSON parcial de la herramienta o base64 de la imagen
    var toolId: String?
    var name: String?
    var args: JSON?
    var intent: String?
    var startedAt: Date?   // razonamiento: primer instante visto en vivo (nil en el historial)
    var endedAt: Date?     // razonamiento: cierre visto en vivo
}

/// En qué está el turno en curso; lo pinta `StatusLine`.
enum TurnActivity: Equatable {
    case starting                     // turno en marcha sin nada que pintar todavía
    case thinking                     // razonamiento sin cerrar
    case tool(String)                 // toolId de una herramienta sin terminar ("" si aún no tiene id)
    case answering(thought: Int?)     // texto en curso o entre herramientas; segundos pensados del último razonamiento
}

struct Msg: Identifiable, Equatable {
    let id: String         // rol-timestamp: igual en el historial y en los eventos en vivo
    let ts: Double
    var role: String
    var blocks: [Block]
    var error: String?

    /// Respuesta sin nada que pintar todavía (p. ej. `text_start` recién llegado).
    var isBlank: Bool {
        role == "assistant" && error == nil && blocks.allSatisfy { ($0.kind == .text || $0.kind == .thinking) && $0.text.isEmpty }
    }
}

struct ToolState: Equatable {
    var output = ""
    var isError = false
    var running = false
}

struct ModelInfo: Identifiable, Hashable {
    let provider: String
    let id: String
    let name: String
}

let thinkingLevels = ["off", "minimal", "low", "medium", "high", "xhigh"]

@MainActor @Observable
final class ChatModel {
    let api: API
    let sessionId: String  // id con el que la pasarela conoce el proceso, aunque omp bifurque el fichero
    private var forkWarned = false
    var host: LiveHost?    // sesión Collab (remota); nil = sesión RPC del servidor
    var isCollab: Bool { host != nil }
    /// Modelo, razonamiento y compactar: por RPC, o en Collab solo si la pasarela abrió el terminal en Herdr.
    var canCommand: Bool { host.map { $0.commands == true } ?? true }
    private var collab: CollabClient?
    /// Clave de avisos: `LiveHost.id` o el id de la sesión RPC (`host` solo cambia de generación, no de id).
    private var noticeKey: String { host?.id ?? sessionId }
    private var snapshot: [JSON] = []           // entries del snapshot que aún está llegando
    private var snapshotTotal = 0
    private var reqIds: [String: JSON] = [:]    // id del diálogo -> reqId original de Collab
    var messages: [Msg] = [] {
        didSet { if !patching { display = Self.merged(messages.dropFirst(windowStart)) } }
    }
    /// Primer mensaje que se pinta: lo anterior espera a «Mostrar mensajes anteriores».
    private var windowStart = 0
    private var shown = 60      // mensajes del final que se pintan al cargar
    private var rpcTail = 200   // mensajes que se piden a la pasarela
    /// Mensajes anteriores a lo que se ve, cargados o no.
    var earlierCount: Int { windowStart + hiddenCount }
    /// Mensajes tal como se pintan: las respuestas seguidas del asistente van en una sola burbuja.
    private(set) var display: [Msg] = []
    @ObservationIgnored private var patching = false
    var tools: [String: ToolState] = [:]
    var busy = false {
        didSet { if oldValue && !busy { turnStart = nil } }
    }
    /// Inicio del turno en curso (al enviar o al ver `agent_start`); nil si no hay turno o nos unimos a mitad.
    var turnStart: Date?
    /// Ecos optimistas de lo que acabo de enviar; se quitan al llegar el eco real, al fallar el envío o a los 8 s de haber conexión.
    var pending: [Msg] = []
    var connected = false {
        didSet { if connected { hasConnected = true; failure = nil } }
    }
    private(set) var hasConnected = false   // ya hubo conexión: «Sin conexión» deja de ser «Conectando…»
    private(set) var stateLoaded = false     // ya llegó el modelo/estado real
    var failure: String?                     // último motivo por el que no hay conexión
    var model = ModelInfo(provider: "", id: "", name: "")
    var thinking = ""
    var queued: [String] = []
    var dialog: JSON? {
        didSet { if dialog == nil, !dialogQueue.isEmpty { dialog = dialogQueue.removeFirst() } }
    }
    var notice: String?
    var toast: String?            // aviso informativo de una extensión: no modal, se va solo
    var hiddenCount = 0
    var contextPercent: Double?   // uso de contexto 0–100 (get_state.contextUsage.percent)
    private var dialogQueue: [JSON] = []       // diálogos que llegaron con otro abierto
    private var retryDialog: JSON?             // diálogo cuya respuesta falló; vuelve al cerrar el aviso
    private var toastTask: Task<Void, Never>?
    private var liveKeys: [String: String] = [:]   // messageId del stream -> Msg.id
    private var stream: Task<Void, Never>?

    init(api: API, sessionId: String) {
        self.api = api
        self.sessionId = sessionId
    }

    init(api: API, host: LiveHost) {
        self.api = api
        self.sessionId = host.sessionId
        self.host = host
    }

    /// Estado del turno derivado de la última respuesta y de las herramientas.
    var activity: TurnActivity {
        guard let row = display.last, row.role == "assistant" else { return .starting }
        var hadTools = false
        for b in row.blocks.reversed() {
            switch b.kind {
            case .tool:
                if b.toolId.flatMap({ tools[$0] })?.running ?? true { return .tool(b.toolId ?? "") }
                hadTools = true
            case .image:
                return .answering(thought: Self.thoughtSeconds(row.blocks))
            case .text:
                if !b.text.isEmpty { return .answering(thought: Self.thoughtSeconds(row.blocks)) }
            case .thinking:
                if !hadTools && b.endedAt == nil { return .thinking }
                return .answering(thought: Self.thoughtSeconds(row.blocks))
            }
        }
        return hadTools ? .answering(thought: nil) : .starting
    }

    private static func thoughtSeconds(_ blocks: [Block]) -> Int? {
        guard let b = blocks.last(where: { $0.kind == .thinking }), let s = b.startedAt, let e = b.endedAt else { return nil }
        return max(1, Int(e.timeIntervalSince(s).rounded()))
    }

    /// Texto de un mensaje de usuario tal como se compara el eco con su pending.
    private static func plain(_ m: Msg) -> String {
        m.blocks.filter { $0.kind == .text }.map(\.text).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Pinta ya lo que se acaba de enviar. Idempotente por texto (el borrador inicial lo añade `ChatScreen` y luego `send` lo repite);
    /// no hace nada con texto vacío ni con `/comandos` (Collab puede no devolver eco).
    func addPending(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.hasPrefix("/"), !pending.contains(where: { Self.plain($0) == t }) else { return }
        let msg = Msg(id: "pending-\(UUID().uuidString)", ts: Date().timeIntervalSince1970 * 1000, role: "user",
                      blocks: [Block(kind: .text, text: text)], error: nil)
        pending.append(msg)
        Task { [weak self] in
            // la caducidad cuenta desde que hay conexión: si conectar tarda, la burbuja no se va antes de poder enviarse
            while let self, !self.connected, self.pending.contains(where: { $0.id == msg.id }) {
                try? await Task.sleep(for: .milliseconds(250))
            }
            try? await Task.sleep(for: .seconds(8))
            self?.pending.removeAll { $0.id == msg.id }
        }
    }

    /// Tras sustituir `messages` por una recarga: quita los pendings cuyo texto ya viene como mensaje de usuario.
    private func dropEchoedPending() {
        guard !pending.isEmpty else { return }
        pending.removeAll { p in
            let t = Self.plain(p)
            return messages.contains { $0.role == "user" && $0.ts >= p.ts - 10_000 && Self.plain($0) == t }
        }
    }

    /// Quita el pending que corresponde a este texto (eco real llegado o envío fallido).
    private func dropPending(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let i = pending.firstIndex(where: { Self.plain($0) == t }) { pending.remove(at: i) }
    }

    /// Los bloques de razonamiento sustituidos por el mensaje completo conservan su cronometraje.
    private static func carryTimes(_ blocks: [Block], from old: [Block]) -> [Block] {
        var blocks = blocks
        for i in blocks.indices where i < old.count && blocks[i].kind == .thinking && old[i].kind == .thinking {
            blocks[i].startedAt = old[i].startedAt
            blocks[i].endedAt = old[i].endedAt
        }
        return blocks
    }

    /// Sustituye la conversación y pinta su tramo final, empezando en un mensaje del usuario si hay uno cerca:
    /// así la primera fila conserva su id al cargar más por arriba.
    private func show(_ msgs: [Msg]) {
        windowStart = Self.start(msgs, last: shown)
        messages = msgs
    }

    private static func start(_ msgs: [Msg], last n: Int) -> Int {
        let from = max(0, msgs.count - n)
        guard from > 0 else { return 0 }
        return msgs[max(0, from - 150)...from].lastIndex { $0.role == "user" } ?? from
    }

    func showEarlier() async {
        shown = messages.count - windowStart + 100
        if windowStart == 0, hiddenCount > 0, !isCollab {
            rpcTail += 400
            await reload()
            return
        }
        windowStart = Self.start(messages, last: shown)
        display = Self.merged(messages.dropFirst(windowStart))
    }

    /// Toma lo que ya había pintado la vista previa.
    func adopt(_ seed: ChatModel) {
        windowStart = seed.windowStart
        messages = seed.messages
        tools = seed.tools
    }

    private static func merged(_ messages: ArraySlice<Msg>) -> [Msg] {
        var result: [Msg] = []
        for message in messages {
            if message.role == "assistant", let last = result.last,
               last.role == "assistant", last.error == nil {
                result[result.count - 1].blocks.append(contentsOf: message.blocks)
                result[result.count - 1].error = message.error
            } else {
                result.append(message)
            }
        }
        return result
    }

    /// Pinta al instante lo guardado en el fichero mientras llega el snapshot o arranca el agente.
    /// Los ids (rol-timestamp) coinciden con los de después, así que al sustituirlos no hay salto.
    func preview() async {
        guard messages.isEmpty, let list = try? await api.entries(sessionId), messages.isEmpty else { return }
        var msgs: [Msg] = []
        var tl: [String: ToolState] = [:]
        for e in list { ingestEntry(e, into: &msgs, tools: &tl) }
        show(msgs)
        dropEchoedPending()
        tools = tl
    }

    // MARK: conexión

    func start() {
        guard stream == nil else { return }
        if messages.isEmpty { Task { await preview() } }
        Notifier.shared.shown(noticeKey)
        if isCollab {
            stream = Task { [weak self] in await self?.connectCollab() }
            return
        }
        stream = Task { [weak self] in
            var delay = 1.0
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    for try await f in self.api.events(self.sessionId) {
                        delay = 1
                        self.handle(f)
                    }
                } catch {
                    if error.isCancellation { return }
                    if !self.connectionFailed(error) { return }
                }
                self.connected = false
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 30)
            }
        }
    }

    /// Anota por qué no hay conexión y avisa una vez por motivo. Devuelve false si reintentar no sirve
    /// (sesión inexistente o token rechazado).
    private func connectionFailed(_ error: Error) -> Bool {
        connected = false
        let message = error.localizedDescription
        if failure != message { notice = message }
        failure = message
        let status = (error as? APIError)?.status
        return status != 401 && status != 404
    }

    /// Cierra y vuelve a abrir la conexión (botón «Reintentar»).
    func retry() {
        stop()
        start()
    }

    func stop() {
        stream?.cancel()
        stream = nil
        Notifier.shared.hidden(noticeKey)
        collab?.stop()
        collab = nil
        toastTask?.cancel()
        connected = false
    }

    /// Pide el enlace de la sala y se une como invitado. Si la sala rotó (stale_generation) busca la nueva en `live()`;
    /// si el enlace falla reintenta con espera creciente.
    private func connectCollab() async {
        var delay = 1.0
        while !Task.isCancelled, let h = host {
            do {
                let url = try await collabURL(h)
                guard !Task.isCancelled else { return }
                let c = CollabClient(link: try CollabLink.parse(url), relink: { [weak self] in
                    guard let self, let h = self.host else { throw APIError(message: "La sesión ya no está abierta.") }
                    return try CollabLink.parse(try await self.collabURL(h))
                })
                c.onFrame = { [weak self] in self?.handleCollab($0) }
                c.onDisconnect = { [weak self] in self?.connected = false }
                c.onFatal = { [weak self] m in
                    self?.connected = false
                    self?.failure = m
                    self?.notice = m
                }
                collab = c
                c.start()
                return
            } catch {
                if error.isCancellation || Task.isCancelled { return }
                if !connectionFailed(error) { return }
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 30)
            }
        }
    }

    private func collabURL(_ h: LiveHost) async throws -> String {
        do {
            return try await api.link(h)
        } catch let e as APIError where e.message == "stale_generation" {
            let fresh = try await api.live().flatMap(\.hosts).first { $0.machine == h.machine && $0.instanceId == h.instanceId }
            guard let fresh else { throw APIError(message: "La sesión ya no está abierta en \(h.machine).", status: 404) }
            host = fresh
            return try await api.link(fresh)
        }
    }

    func reload() async {
        if isCollab {  // Recargar = volver a unirse a la sala
            retry()
            return
        }
        do {
            let d = try await api.rpc(sessionId, ["type": "get_messages", "tail": .number(Double(rpcTail))])
            let list = d["messages"]?.arrayValue ?? []
            var msgs: [Msg] = []
            var tl = tools.filter { $0.value.running }
            for m in list { ingest(m, into: &msgs, tools: &tl) }
            let known = Set(msgs.map(\.id))
            let lastTs = msgs.last?.ts ?? 0
            msgs += messages.filter { !known.contains($0.id) && $0.ts > lastTs }  // llegados durante la carga
            hiddenCount = max(0, (d["total"]?.intValue ?? list.count) - list.count)
            show(msgs)
            dropEchoedPending()
            tools = tl
            await refreshState()
        } catch {
            if !error.isCancellation { notice = error.localizedDescription }
        }
    }

    func refreshState() async {
        guard let s = try? await api.rpc(sessionId, ["type": "get_state"]) else { return }
        stateLoaded = true
        if let m = s["model"] {
            model = ModelInfo(provider: m["provider"]?.stringValue ?? "", id: m["id"]?.stringValue ?? "",
                              name: m["name"]?.stringValue ?? m["id"]?.stringValue ?? "")
        }
        thinking = s["thinkingLevel"]?.stringValue ?? ""
        contextPercent = s["contextUsage"]?["percent"]?.doubleValue
        busy = (s["isStreaming"]?.boolValue ?? false) || (s["isCompacting"]?.boolValue ?? false)
        if let q = s["queuedMessages"] { queued = queueTexts(q) }
        if let sid = s["sessionId"]?.stringValue, sid != sessionId, !forkWarned {
            forkWarned = true
            notice = "Estaba abierta en el PC: omp sigue en una copia nueva de la conversación."
        }
    }

    // MARK: eventos

    func handle(_ f: JSON) {
        switch f["type"]?.stringValue {
        case "gateway_hello":
            connected = true
            busy = f["busy"]?.boolValue ?? false
            Task { await reload() }
        case "gateway_exit":
            connected = false
        case "message_start", "message_end":
            guard let m = f["message"] else { return }
            var msgs = messages
            var tl = tools
            let id = ingest(m, into: &msgs, tools: &tl)
            if let mid = f["messageId"]?.stringValue, let id {
                // el mensaje que se empezó a pintar sin ver su inicio (ver applyDelta) cede su sitio al real
                if let old = liveKeys[mid], old != id, old.hasPrefix("live-") {
                    if let o = msgs.first(where: { $0.id == old }), let n = msgs.firstIndex(where: { $0.id == id }) {
                        msgs[n].blocks = Self.carryTimes(msgs[n].blocks, from: o.blocks)
                    }
                    msgs.removeAll { $0.id == old }
                }
                liveKeys[mid] = id
            }
            // el eco real sustituye a su pending en el mismo cambio, sin parpadeo
            var echo: Msg?
            if let id, !messages.contains(where: { $0.id == id }) { echo = msgs.first { $0.id == id } }
            messages = msgs
            tools = tl
            if let echo, echo.role == "user" { dropPending(Self.plain(echo)) }
        case "message_update":
            applyDelta(f)
        case "tool_execution_start":
            if let id = f["toolCallId"]?.stringValue { tools[id] = ToolState(running: true) }
        case "tool_execution_update":
            if let id = f["toolCallId"]?.stringValue {
                tools[id, default: ToolState(running: true)].output = textOf(f["partialResult"]?["content"])
            }
        case "tool_execution_end":
            if let id = f["toolCallId"]?.stringValue {
                tools[id] = ToolState(output: textOf(f["result"]?["content"]), isError: f["isError"]?.boolValue ?? false)
            }
        case "agent_start":
            busy = true
            if turnStart == nil { turnStart = Date() }
        case "agent_end":
            if isCollab { busy = false }  // en Collab no hay session_settled; `state` lo confirma
        case "session_settled":
            busy = false
            Task { await refreshState() }
        case "queue_update":
            queued = queueTexts(f)
        case "model_changed", "thinking_level_changed":
            Task { await refreshState() }
        case "extension_ui_request":
            switch f["method"]?.stringValue {
            case "select", "confirm", "input", "editor", "ask": present(f)
            case "cancel":
                let target = f["targetId"]
                if retryDialog?["id"] == target { retryDialog = nil }
                if dialog?["id"] == target { dialog = nil } else { dialogQueue.removeAll { $0["id"] == target } }
            case "notify":
                if let text = f["message"]?.stringValue {
                    if f["notifyType"]?.stringValue == "error" { notice = text } else { showToast(text) }
                }
            default: break
            }
        case "notice":
            if ["warning", "error"].contains(f["level"]?.stringValue ?? "") { notice = f["message"]?.stringValue }
        default:
            break
        }
    }

    /// Un diálogo nuevo no pisa al abierto: espera su turno para que omp reciba respuesta a todos.
    private func present(_ d: JSON) {
        if dialog == nil { dialog = d } else { dialogQueue.append(d) }
    }

    private func showToast(_ text: String) {
        toast = text
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { toast = nil }
        }
    }

    /// Al cerrar el aviso vuelve el diálogo cuya respuesta no salió, para poder contestarlo otra vez.
    func noticeDismissed() {
        notice = nil
        guard let d = retryDialog else { return }
        retryDialog = nil
        if dialog == nil { dialog = d } else { dialogQueue.insert(d, at: 0) }
    }

    // MARK: Collab

    func handleCollab(_ f: JSON) {
        switch f["t"]?.stringValue {
        case "welcome":
            connected = true
            snapshot = []
            snapshotTotal = f["entryCount"]?.intValue ?? 0
            if let s = f["state"] { applyCollabState(s) }
            if snapshotTotal == 0 { rebuild() }
        case "snapshot-chunk":
            snapshot += f["entries"]?.arrayValue ?? []
            if f["final"]?.boolValue == true || snapshot.count >= snapshotTotal { rebuild() }
        case "entry":
            guard let e = f["entry"] else { return }
            var msgs = messages
            var tl = tools
            let before = msgs.count
            ingestEntry(e, into: &msgs, tools: &tl)
            messages = msgs
            tools = tl
            if msgs.count > before, let last = msgs.last, last.role == "user" { dropPending(Self.plain(last)) }
        case "event":
            if let e = f["event"] { handle(e) }
        case "state":
            if let s = f["state"] { applyCollabState(s) }
        case "ui-request":
            guard let r = f["request"], let reqId = r["reqId"] else { return }
            let id = reqId.stringValue ?? String(reqId.intValue ?? 0)
            reqIds[id] = reqId
            var d: [String: JSON] = ["type": "extension_ui_request", "id": .string(id),
                                     "title": .string(r["title"]?.stringValue ?? "")]
            if r["kind"]?.stringValue == "editor" {
                d["method"] = "editor"
                d["prefill"] = r["prefill"] ?? ""
            } else {
                // las aprobaciones también son un select; la respuesta es el texto de la opción elegida
                let options = r["options"]?.arrayValue ?? []
                d["method"] = "select"
                d["options"] = .array(options.map { .string($0.stringValue ?? $0["label"]?.stringValue ?? "") })
                d["optionDetails"] = .array(options.map { o in
                    var detail: [String: JSON] = [:]
                    if let t = o["description"]?.stringValue { detail["description"] = .string(t) }
                    return .object(detail)
                })
            }
            present(.object(d))
        case "ui-request-end":
            if let reqId = f["reqId"] {
                let id = reqId.stringValue ?? String(reqId.intValue ?? 0)
                reqIds[id] = nil
                if retryDialog?["id"]?.stringValue == id { retryDialog = nil }
                if dialog?["id"]?.stringValue == id { dialog = nil } else { dialogQueue.removeAll { $0["id"]?.stringValue == id } }
            }
        case "bye":
            connected = false
            collab?.stop()
            notice = "La sesión ha terminado" + (f["reason"]?.stringValue.map { ": \($0)" } ?? ".")
        case "error":
            if f["resync"]?.boolValue != true { notice = f["message"]?.stringValue }
        default:
            break  // agents y demás no se usan
        }
    }

    private func applyCollabState(_ s: JSON) {
        stateLoaded = true
        busy = (s["isStreaming"]?.boolValue ?? false) || (s["isCompacting"]?.boolValue ?? false)
        if let m = s["model"] {
            model = ModelInfo(provider: m["provider"]?.stringValue ?? "", id: m["id"]?.stringValue ?? "",
                              name: m["name"]?.stringValue ?? m["id"]?.stringValue ?? "")
        }
        if let t = s["thinkingLevel"]?.stringValue { thinking = t }
        if let p = s["contextUsage"]?["percent"]?.doubleValue { contextPercent = p }
    }

    /// Rehace la conversación con las entries del snapshot.
    private func rebuild() {
        var msgs: [Msg] = []
        var tl: [String: ToolState] = [:]
        for e in snapshot { ingestEntry(e, into: &msgs, tools: &tl) }
        snapshot = []
        liveKeys = [:]
        show(msgs)
        dropEchoedPending()
        tools = tl
        connected = true
    }

    /// Solo cuentan los mensajes y los prompts de invitados; model_change y compañía se ignoran.
    private func ingestEntry(_ e: JSON, into msgs: inout [Msg], tools tl: inout [String: ToolState]) {
        switch (e["type"]?.stringValue, e["customType"]?.stringValue) {
        case ("message", _):
            if let m = e["message"] { ingest(m, into: &msgs, tools: &tl) }
        case ("custom_message", "collab-prompt"):
            var m: [String: JSON] = ["role": "custom", "customType": "collab-prompt", "content": e["content"] ?? ""]
            if let ts = e["timestamp"]?.doubleValue ?? Self.isoMillis(e["timestamp"]?.stringValue) { m["timestamp"] = .number(ts) }
            ingest(.object(m), into: &msgs, tools: &tl)
        default:
            break
        }
    }

    private static func isoMillis(_ s: String?) -> Double? {
        guard let s else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d.timeIntervalSince1970 * 1000 }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s).map { $0.timeIntervalSince1970 * 1000 }
    }

    /// Añade o sustituye un AgentMessage; los toolResult van al estado de su herramienta.
    @discardableResult
    private func ingest(_ m: JSON, into msgs: inout [Msg], tools tl: inout [String: ToolState]) -> String? {
        var role = m["role"]?.stringValue ?? "?"
        let guestPrompt = role == "custom" && m["customType"]?.stringValue == "collab-prompt"
        if guestPrompt { role = "user" }
        if m["display"]?.boolValue == false || role == "developer" { return nil }  // contexto oculto que omp se pasa a sí mismo
        let ts = m["timestamp"]?.doubleValue ?? Date().timeIntervalSince1970 * 1000
        if role == "toolResult" {
            if let id = m["toolCallId"]?.stringValue {
                tl[id] = ToolState(output: textOf(m["content"]), isError: m["isError"]?.boolValue ?? false)
            }
            return nil
        }
        var blocks = Self.blocks(m["content"])
        if role != "user" && role != "assistant" {
            // compactaciones, resúmenes de rama, mensajes de extensiones…
            let t = textOf(m["content"]).isEmpty ? (m["summary"]?.stringValue ?? "") : textOf(m["content"])
            guard !t.isEmpty else { return nil }
            blocks = [Block(kind: .text, text: t)]
        }
        var id = "\(role)-\(Int(ts))"
        // el prompt llega como entry y como evento con marcas de tiempo distintas: se funden por texto
        if guestPrompt, let old = msgs.last(where: {
            $0.role == "user" && abs($0.ts - ts) < 10_000 && $0.blocks.first?.text == blocks.first?.text
        }) { id = old.id }
        let err = m["stopReason"]?.stringValue == "aborted" ? "Interrumpido" : m["errorMessage"]?.stringValue
        var msg = Msg(id: id, ts: ts, role: role, blocks: blocks, error: err)
        if let i = msgs.lastIndex(where: { $0.id == id }) {
            msg.blocks = Self.carryTimes(msg.blocks, from: msgs[i].blocks)
            msgs[i] = msg
        } else {
            msgs.append(msg)
        }
        return id
    }

    static func blocks(_ content: JSON?) -> [Block] {
        if let s = content?.stringValue { return [Block(kind: .text, text: s)] }
        return (content?.arrayValue ?? []).compactMap { c -> Block? in
            switch c["type"]?.stringValue {
            case "text": return Block(kind: .text, text: c["text"]?.stringValue ?? "")
            case "thinking": return Block(kind: .thinking, text: c["thinking"]?.stringValue ?? "")
            case "image": return Block(kind: .image, text: c["data"]?.stringValue ?? "")
            case "toolCall":
                return Block(kind: .tool, toolId: c["id"]?.stringValue, name: c["name"]?.stringValue, args: c["arguments"],
                             intent: c["intent"]?.stringValue ?? c["arguments"]?["i"]?.stringValue)
            default: return nil
            }
        }
    }

    /// Aplica un delta del mensaje en curso. Si nos unimos a mitad de un mensaje no vimos su `message_start`:
    /// se pinta lo que llegue desde ahora en un mensaje provisional (`live-…`) que `message_end` sustituye por el completo.
    private func applyDelta(_ f: JSON) {
        guard let mid = f["messageId"]?.stringValue,
              let ev = f["assistantMessageEvent"], let ci = ev["contentIndex"]?.intValue, let type = ev["type"]?.stringValue
        else { return }
        let kind: Block.Kind
        if type.hasPrefix("text") { kind = .text } else if type.hasPrefix("thinking") { kind = .thinking } else if type.hasPrefix("toolcall") { kind = .tool } else { return }
        let key: String
        if let known = liveKeys[mid] {
            key = known
        } else {
            key = "live-\(mid)"
            liveKeys[mid] = key
            messages.append(Msg(id: key, ts: Date().timeIntervalSince1970 * 1000, role: "assistant", blocks: [], error: nil))
        }
        guard let i = messages.lastIndex(where: { $0.id == key }) else { return }
        patching = true  // se muta en el sitio; `display` solo rehace su última fila
        while messages[i].blocks.count <= ci { messages[i].blocks.append(Block(kind: messages[i].blocks.count == ci ? kind : .text)) }
        switch type {
        case "text_start", "thinking_start", "toolcall_start":
            messages[i].blocks[ci].kind = kind
            messages[i].blocks[ci].text = ""  // message_start ya puede traer el texto; los deltas lo rehacen
        case "text_delta", "thinking_delta", "toolcall_delta":
            messages[i].blocks[ci].text += ev["delta"]?.stringValue ?? ""
        case "text_end", "thinking_end":
            if let c = ev["content"]?.stringValue { messages[i].blocks[ci].text = c }
        case "toolcall_end":
            if let tc = ev["toolCall"], let b = Self.blocks(.array([tc])).first { messages[i].blocks[ci] = b }
        default:
            break
        }
        if kind == .thinking {
            if messages[i].blocks[ci].startedAt == nil { messages[i].blocks[ci].startedAt = Date() }
            if type == "thinking_end" { messages[i].blocks[ci].endedAt = Date() }
        }
        patching = false
        patchDisplay(i)
    }

    /// Rehace solo la fila de `display` que contiene `messages[i]` si es la última; si no, la recalcula entera.
    private func patchDisplay(_ i: Int) {
        guard i == messages.count - 1, let last = display.last else { display = Self.merged(messages.dropFirst(windowStart)); return }
        var start = i
        while start > windowStart, messages[start].role == "assistant", messages[start - 1].role == "assistant", messages[start - 1].error == nil {
            start -= 1
        }
        guard last.id == messages[start].id else { display = Self.merged(messages.dropFirst(windowStart)); return }
        var row = messages[start]
        if start < i {
            for j in (start + 1)...i {
                row.blocks.append(contentsOf: messages[j].blocks)
                row.error = messages[j].error
            }
        }
        display[display.count - 1] = row
    }

    private func queueTexts(_ q: JSON) -> [String] {
        ((q["steering"]?.arrayValue ?? []) + (q["followUp"]?.arrayValue ?? [])).map { $0.stringValue ?? textOf($0["content"]) }
    }

    // MARK: acciones

    /// Envía un mensaje; si omp está trabajando lo mete como corrección (steer).
    /// Devuelve false si no salió, para que quien llama devuelva el texto y las fotos al compositor.
    @discardableResult
    func send(_ text: String, images: [Data]) async -> Bool {
        // un mensaje en plena ejecución va a la cola (`queued`): ni eco optimista ni reloj nuevo
        let startsTurn = !busy
        if startsTurn {
            addPending(text)
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/") { turnStart = Date() }
        }
        let sent = await deliver(text, images: images)
        if !sent, startsTurn {
            dropPending(text)
            if !busy { turnStart = nil }
        }
        return sent
    }

    private func deliver(_ text: String, images: [Data]) async -> Bool {
        if isCollab {
            var frame: [String: JSON] = ["t": "prompt", "text": .string(text)]
            if !images.isEmpty {
                frame["images"] = .array(images.map { data -> JSON in
                    ["type": "image", "mimeType": "image/jpeg", "data": .string(data.base64EncodedString())]
                })
            }
            return await sendCollab(.object(frame))
        }
        var cmd: [String: JSON] = ["type": "prompt", "message": .string(text)]
        if !images.isEmpty {
            cmd["images"] = .array(images.map { data -> JSON in
                ["type": "image", "mimeType": "image/jpeg", "data": .string(data.base64EncodedString())]
            })
        }
        if busy { cmd["streamingBehavior"] = "steer" }
        return await run(.object(cmd))
    }

    /// Para el turno y devuelve el texto que estaba en cola para volver a editarlo.
    func abort() async -> String {
        if isCollab {
            await sendCollab(["t": "abort"])
            return ""
        }
        do {
            let d = try await api.rpc(sessionId, ["type": "abort_and_restore_queue"])
            queued = []
            return queueTexts(d).joined(separator: "\n\n")
        } catch {
            if !error.isCancellation { notice = error.localizedDescription }
            return ""
        }
    }

    func setModel(_ m: ModelInfo) async {
        if isCollab {
            await command("/switch \(m.provider)/\(m.id)" + (thinking.isEmpty ? "" : ":\(thinking)"))
            return
        }
        await run(["type": "set_model", "provider": .string(m.provider), "modelId": .string(m.id)])
    }

    func setThinking(_ level: String) async {
        if isCollab {
            guard !model.id.isEmpty else { return }
            if await command("/switch \(model.provider)/\(model.id):\(level)") {
                thinking = level  // Collab no siempre informa del razonamiento
            }
            return
        }
        await run(["type": "set_thinking_level", "level": .string(level)])
    }

    func compact() async {
        if isCollab { await command("/compact"); return }
        await run(["type": "compact"])
    }

    /// Escribe un comando de omp en el terminal de Herdr; el `state` de Collab trae luego el cambio.
    @discardableResult private func command(_ text: String) async -> Bool {
        guard let host, canCommand else { return false }
        do { try await api.command(host, text); return true } catch { notice = error.localizedDescription; return false }
    }

    @discardableResult private func sendCollab(_ frame: JSON) async -> Bool {
        guard let collab, connected else {
            notice = "Sin conexión con la sesión; espera a que vuelva."
            return false
        }
        do {
            try await collab.send(frame)
            return true
        } catch {
            notice = error.localizedDescription
            return false
        }
    }

    func models() async -> [ModelInfo] {
        if isCollab {
            guard canCommand, let list = try? await api.models() else { return [] }
            return list.map { ModelInfo(provider: $0.provider, id: $0.id, name: $0.name ?? $0.id) }
        }
        let d = try? await api.rpc(sessionId, ["type": "get_available_models"])
        return (d?["models"]?.arrayValue ?? []).map {
            ModelInfo(provider: $0["provider"]?.stringValue ?? "", id: $0["id"]?.stringValue ?? "",
                      name: $0["name"]?.stringValue ?? $0["id"]?.stringValue ?? "")
        }
    }

    /// Responde al diálogo abierto. Si la respuesta no sale, el diálogo vuelve al cerrar el aviso del error.
    func respond(_ fields: [String: JSON]) async {
        guard let pending = dialog, let id = pending["id"] else { return }
        dialog = nil
        let sent: Bool
        if isCollab {
            // value = texto elegido (select) o escrito (editor); cancelar = sin value
            let key = id.stringValue ?? ""
            var frame: [String: JSON] = ["t": "ui-response", "reqId": reqIds[key] ?? id]
            if let v = fields["value"] { frame["value"] = v }
            sent = await sendCollab(.object(frame))
            if sent { reqIds[key] = nil }
        } else {
            var body = fields
            body["type"] = "extension_ui_response"
            body["id"] = id
            sent = await run(.object(body))
        }
        if !sent { retryDialog = pending }
    }

    @discardableResult private func run(_ cmd: JSON) async -> Bool {
        do {
            try await api.rpc(sessionId, cmd)
            return true
        } catch {
            if !error.isCancellation { notice = error.localizedDescription }
            return false
        }
    }
}
