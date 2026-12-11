import Foundation
import Observation

struct Block {
    enum Kind { case text, thinking, tool, image }
    var kind: Kind
    var text = ""          // texto, razonamiento, JSON parcial de la herramienta o base64 de la imagen
    var toolId: String?
    var name: String?
    var args: JSON?
    var intent: String?
}

struct Msg: Identifiable {
    let id: String         // rol-timestamp: igual en el historial y en los eventos en vivo
    let ts: Double
    var role: String
    var blocks: [Block]
    var error: String?
}

struct ToolState {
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
    private var presence: Task<Void, Never>?
    private var snapshot: [JSON] = []           // entries del snapshot que aún está llegando
    private var snapshotTotal = 0
    private var reqIds: [String: JSON] = [:]    // id del diálogo -> reqId original de Collab
    var messages: [Msg] = []
    var tools: [String: ToolState] = [:]
    var busy = false
    var connected = false
    var model = ModelInfo(provider: "", id: "", name: "")
    var thinking = ""
    var queued: [String] = []
    var dialog: JSON?
    var notice: String?
    var hiddenCount = 0
    var contextPercent: Double?   // uso de contexto 0–100 (get_state.contextUsage.percent)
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

    /// Mensajes tal como se pintan: las respuestas seguidas del asistente van en una sola burbuja.
    var display: [Msg] {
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
        messages = msgs
        tools = tl
    }

    // MARK: conexión

    func start() {
        guard stream == nil else { return }
        if messages.isEmpty { Task { await preview() } }
        presence = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.api.presence(self.host.map { "\($0.machine)/\($0.instanceId)" } ?? self.sessionId)
                try? await Task.sleep(for: .seconds(20))
            }
        }
        if isCollab {
            stream = Task { [weak self] in await self?.connectCollab() }
            return
        }
        stream = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    for try await f in self.api.events(self.sessionId) { self.handle(f) }
                } catch {}
                self.connected = false
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func stop() {
        stream?.cancel()
        stream = nil
        presence?.cancel()
        presence = nil
        collab?.stop()
        collab = nil
        connected = false
    }

    /// Pide el enlace de la sala y se une como invitado. Si la sala rotó (stale_generation) busca la nueva en `live()`.
    private func connectCollab() async {
        guard let h = host else { return }
        do {
            let url = try await collabURL(h)
            guard !Task.isCancelled else { return }
            let c = CollabClient(link: try CollabLink.parse(url))
            c.onFrame = { [weak self] in self?.handleCollab($0) }
            c.onDisconnect = { [weak self] in self?.connected = false }
            c.onFatal = { [weak self] m in
                self?.connected = false
                self?.notice = m
            }
            collab = c
            c.start()
        } catch {
            notice = error.localizedDescription
        }
    }

    private func collabURL(_ h: LiveHost) async throws -> String {
        do {
            return try await api.link(h)
        } catch let e as APIError where e.message == "stale_generation" {
            let fresh = try await api.live().flatMap(\.hosts).first { $0.machine == h.machine && $0.instanceId == h.instanceId }
            guard let fresh else { throw APIError(message: "La sesión ya no está abierta en \(h.machine).") }
            host = fresh
            return try await api.link(fresh)
        }
    }

    func reload() async {
        if isCollab {  // Recargar = volver a unirse a la sala
            stop()
            start()
            return
        }
        do {
            let d = try await api.rpc(sessionId, ["type": "get_messages", "tail": 200])
            let list = d["messages"]?.arrayValue ?? []
            var msgs: [Msg] = []
            var tl = tools.filter { $0.value.running }
            for m in list { ingest(m, into: &msgs, tools: &tl) }
            let known = Set(msgs.map(\.id))
            let lastTs = msgs.last?.ts ?? 0
            msgs += messages.filter { !known.contains($0.id) && $0.ts > lastTs }  // llegados durante la carga
            hiddenCount = max(0, (d["total"]?.intValue ?? list.count) - list.count)
            messages = msgs
            tools = tl
            await refreshState()
        } catch {
            notice = error.localizedDescription
        }
    }

    func refreshState() async {
        guard let s = try? await api.rpc(sessionId, ["type": "get_state"]) else { return }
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
            if let mid = f["messageId"]?.stringValue, let id { liveKeys[mid] = id }
            messages = msgs
            tools = tl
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
            case "select", "confirm", "input", "editor", "ask": dialog = f
            case "cancel": if dialog?["id"] == f["targetId"] { dialog = nil }
            case "notify": notice = f["message"]?.stringValue
            default: break
            }
        case "notice":
            if ["warning", "error"].contains(f["level"]?.stringValue ?? "") { notice = f["message"]?.stringValue }
        default:
            break
        }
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
            ingestEntry(e, into: &msgs, tools: &tl)
            messages = msgs
            tools = tl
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
            dialog = .object(d)
        case "ui-request-end":
            if let reqId = f["reqId"] {
                let id = reqId.stringValue ?? String(reqId.intValue ?? 0)
                reqIds[id] = nil
                if dialog?["id"]?.stringValue == id { dialog = nil }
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
        busy = (s["isStreaming"]?.boolValue ?? false) || (s["isCompacting"]?.boolValue ?? false)
        if let m = s["model"] {
            model = ModelInfo(provider: m["provider"]?.stringValue ?? "", id: m["id"]?.stringValue ?? "",
                              name: m["name"]?.stringValue ?? m["id"]?.stringValue ?? "")
        }
        if let t = s["thinkingLevel"]?.stringValue { thinking = t }
        if let p = s["contextUsage"]?["percent"]?.doubleValue { contextPercent = p }
    }

    /// Rehace la conversación entera con las entries del snapshot.
    private func rebuild() {
        var msgs: [Msg] = []
        var tl: [String: ToolState] = [:]
        for e in snapshot { ingestEntry(e, into: &msgs, tools: &tl) }
        snapshot = []
        liveKeys = [:]
        messages = msgs
        tools = tl
        hiddenCount = 0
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
        let msg = Msg(id: id, ts: ts, role: role, blocks: blocks, error: err)
        if let i = msgs.lastIndex(where: { $0.id == id }) { msgs[i] = msg } else { msgs.append(msg) }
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

    private func applyDelta(_ f: JSON) {
        // shortcut: si nos conectamos a mitad de un mensaje no vemos su texto hasta message_end; bastaría con pedir get_state/get_messages
        guard let mid = f["messageId"]?.stringValue, let key = liveKeys[mid],
              let i = messages.lastIndex(where: { $0.id == key }),
              let ev = f["assistantMessageEvent"], let ci = ev["contentIndex"]?.intValue, let type = ev["type"]?.stringValue
        else { return }
        var m = messages[i]
        let kind: Block.Kind = type.hasPrefix("text") ? .text : type.hasPrefix("thinking") ? .thinking : .tool
        while m.blocks.count <= ci { m.blocks.append(Block(kind: kind)) }
        switch type {
        case "text_start", "thinking_start", "toolcall_start":
            m.blocks[ci].kind = kind
            m.blocks[ci].text = ""  // message_start ya puede traer el texto; los deltas lo rehacen
        case "text_delta", "thinking_delta", "toolcall_delta":
            m.blocks[ci].text += ev["delta"]?.stringValue ?? ""
        case "text_end", "thinking_end":
            if let c = ev["content"]?.stringValue { m.blocks[ci].text = c }
        case "toolcall_end":
            if let tc = ev["toolCall"] { m.blocks[ci] = Self.blocks(.array([tc])).first ?? m.blocks[ci] }
        default:
            return
        }
        messages[i] = m
    }

    private func queueTexts(_ q: JSON) -> [String] {
        ((q["steering"]?.arrayValue ?? []) + (q["followUp"]?.arrayValue ?? [])).map { $0.stringValue ?? textOf($0["content"]) }
    }

    // MARK: acciones

    /// Envía un mensaje; si omp está trabajando lo mete como corrección (steer).
    func send(_ text: String, images: [Data]) async {
        if isCollab {
            var frame: [String: JSON] = ["t": "prompt", "text": .string(text)]
            if !images.isEmpty {
                frame["images"] = .array(images.map { data -> JSON in
                    ["type": "image", "mimeType": "image/jpeg", "data": .string(data.base64EncodedString())]
                })
            }
            sendCollab(.object(frame))
            return
        }
        var cmd: [String: JSON] = ["type": "prompt", "message": .string(text)]
        if !images.isEmpty {
            cmd["images"] = .array(images.map { data -> JSON in
                ["type": "image", "mimeType": "image/jpeg", "data": .string(data.base64EncodedString())]
            })
        }
        if busy { cmd["streamingBehavior"] = "steer" }
        await run(.object(cmd))
    }

    /// Para el turno y devuelve el texto que estaba en cola para volver a editarlo.
    func abort() async -> String {
        if isCollab {
            sendCollab(["t": "abort"])
            return ""
        }
        guard let d = try? await api.rpc(sessionId, ["type": "abort_and_restore_queue"]) else { return "" }
        queued = []
        return queueTexts(d).joined(separator: "\n\n")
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

    private func sendCollab(_ frame: JSON) {
        guard let collab, connected else {
            notice = "Sin conexión con la sesión; espera a que vuelva."
            return
        }
        collab.send(frame)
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

    func respond(_ fields: [String: JSON]) async {
        guard let id = dialog?["id"] else { return }
        dialog = nil
        if isCollab {
            // value = texto elegido (select) o escrito (editor); cancelar = sin value
            let key = id.stringValue ?? ""
            var frame: [String: JSON] = ["t": "ui-response", "reqId": reqIds.removeValue(forKey: key) ?? id]
            if let v = fields["value"] { frame["value"] = v }
            collab?.send(.object(frame))
            return
        }
        var body = fields
        body["type"] = "extension_ui_response"
        body["id"] = id
        await run(.object(body))
    }

    private func run(_ cmd: JSON) async {
        do { try await api.rpc(sessionId, cmd) } catch { notice = error.localizedDescription }
    }
}
