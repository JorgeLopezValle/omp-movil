import Foundation

struct APIError: LocalizedError {
    let message: String
    /// Código HTTP si el error vino de la pasarela.
    var status: Int? = nil
    var errorDescription: String? { message }
}

extension Error {
    /// La tarea se canceló (a propósito, p. ej. al pasar a segundo plano): no es un fallo que mostrar.
    var isCancellation: Bool {
        self is CancellationError || (self as? URLError)?.code == .cancelled
    }
}

struct SessionInfo: Decodable, Identifiable, Hashable {
    let id: String
    let title: String?
    let preview: String?
    let cwd: String?
    let updated: Double
    let live: Bool
    let busy: Bool
    /// Sesión RPC esperando una decisión (las Collab lo traen en `host.inputRequired`).
    let input: Bool?
    let external: Bool
    /// Terminal de omp (Herdr/collab) que tiene abierta esta conversación ahora mismo.
    let host: LiveHost?

    var displayTitle: String { cleanTitle(title ?? preview ?? "Sesión sin título") }
    var folder: String { (cwd as NSString?)?.lastPathComponent ?? "" }
    var date: Date { Date(timeIntervalSince1970: updated) }
}

struct LiveModel: Decodable, Hashable {
    let provider: String
    let id: String
    var name: String?  // solo lo trae /api/models
}

/// Sesión omp viva de una máquina (Collab).
struct LiveHost: Decodable, Identifiable, Hashable {
    let machine: String
    let instanceId: String
    let generation: Int
    let pid: Int?
    let sessionId: String
    let sessionName: String?
    let cwd: String
    let model: LiveModel?
    let startedAt: Double
    let participants: Int
    let relayConnected: Bool
    let inputRequired: Bool
    let inputKind: String?
    let busy: Bool?
    let access: String
    let closable: Bool?
    /// La pasarela puede mandarle `/switch` y `/compact` (terminal que abrió el móvil en Herdr).
    let commands: Bool?
    /// Última respuesta del asistente (≤140 caracteres, texto plano); solo las sesiones de la máquina de la pasarela la traen.
    let last: String?

    var id: String { "\(machine)/\(instanceId)" }
    var folder: String { (cwd as NSString).lastPathComponent }
    var displayTitle: String { sessionName.map(cleanTitle) ?? folder }
}

struct Machine: Decodable, Identifiable, Hashable {
    let name: String
    let online: Bool
    let error: String?
    let hosts: [LiveHost]
    var id: String { name }
}

/// Fichero que omp escribió con la herramienta `write` en una conversación.
struct Artifact: Decodable, Identifiable, Hashable {
    let sessionId: String
    let sessionTitle: String?
    let path: String
    let name: String
    let lang: String?
    let size: Int
    let updated: Double

    var id: String { "\(sessionId)|\(path)" }
    var date: Date { Date(timeIntervalSince1970: updated) }
}

struct ArtifactContent: Decodable {
    let path: String
    let content: String
    let lang: String?
}

/// Cliente de la pasarela omp-movil del servidor.
struct API {
    let base: URL
    let token: String

    init?(server: String, token: String) {
        guard !token.isEmpty, let url = URL(string: server.trimmingCharacters(in: .whitespaces)), url.host != nil
        else { return nil }
        base = url
        self.token = token
    }

    private func request(_ path: String, method: String = "GET", body: JSON? = nil, timeout: TimeInterval = 60, query: [URLQueryItem] = []) -> URLRequest {
        var url = base.appendingPathComponent(path)
        if !query.isEmpty, var c = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            c.queryItems = query
            c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")  // si no, la pasarela lee un espacio
            url = c.url ?? url
        }
        var r = URLRequest(url: url, timeoutInterval: timeout)
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            r.httpBody = try? JSONEncoder().encode(body)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return r
    }

    private func send(_ path: String, method: String = "GET", body: JSON? = nil, timeout: TimeInterval = 60, query: [URLQueryItem] = []) async throws -> Data {
        let (data, resp) = try await URLSession.shared.data(for: request(path, method: method, body: body, timeout: timeout, query: query))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw APIError(message: JSON.parse(data)?["error"]?.stringValue ?? "HTTP \(code)", status: code)
        }
        return data
    }

    /// Conversaciones y máquina donde la pasarela abre terminales Herdr (nil si no puede).
    func sessions() async throws -> (sessions: [SessionInfo], herdr: String?) {
        struct R: Decodable { let sessions: [SessionInfo]; let herdr: String? }
        let r = try JSONDecoder().decode(R.self, from: try await send("api/sessions"))
        return (r.sessions, r.herdr)
    }

    /// Abre la conversación en un terminal de Herdr (o devuelve el que ya la tiene).
    func openSession(_ id: String) async throws -> LiveHost {
        struct R: Decodable { let host: LiveHost }
        return try JSONDecoder().decode(R.self, from: try await send("api/sessions/\(id)/open", method: "POST", body: [:], timeout: 90)).host
    }

    func newSession(cwd: String) async throws -> String {
        let data = try await send("api/sessions", method: "POST", body: ["cwd": .string(cwd)])
        guard let id = JSON.parse(data)?["id"]?.stringValue else { throw APIError(message: "Respuesta inválida") }
        return id
    }

    func close(_ id: String) async throws {
        _ = try await send("api/sessions/\(id)/close", method: "POST", body: [:])
    }

    /// Comando RPC; devuelve `data` de la respuesta o lanza su `error`.
    @discardableResult
    func rpc(_ id: String, _ cmd: JSON) async throws -> JSON {
        let data = try await send("api/sessions/\(id)/rpc", method: "POST", body: cmd, timeout: 600)
        let r = JSON.parse(data) ?? .null
        if r["success"]?.boolValue == false { throw APIError(message: r["error"]?.stringValue ?? "Error de omp") }
        return r["data"] ?? .null
    }

    /// Últimos mensajes guardados en el fichero de la sesión, sin arrancar nada: vista previa al abrir.
    func entries(_ id: String) async throws -> [JSON] {
        JSON.parse(try await send("api/sessions/\(id)/entries", timeout: 15))?["entries"]?.arrayValue ?? []
    }

    /// Imagen citada en una respuesta, de la máquina de la conversación; la ruta puede ser relativa a su carpeta.
    func image(_ id: String, machine: String?, path: String) async throws -> Data {
        let query = [URLQueryItem(name: "path", value: path)] + (machine.map { [URLQueryItem(name: "machine", value: $0)] } ?? [])
        return try await send("api/sessions/\(id)/image", timeout: 30, query: query)
    }

    /// Flujo SSE de frames RPC. Termina cuando se corta la conexión.
    func events(_ id: String) -> AsyncThrowingStream<JSON, Error> {
        let req = request("api/sessions/\(id)/events", timeout: 120)  // la pasarela manda ping cada 15 s
        return AsyncThrowingStream { cont in
            let task = Task {
                do {
                    let (bytes, resp) = try await URLSession.shared.bytes(for: req)
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    guard code == 200 else {
                        var body = Data()
                        for try await b in bytes {
                            body.append(b)
                            if body.count >= 16_384 { break }
                        }
                        throw APIError(message: JSON.parse(body)?["error"]?.stringValue ?? "HTTP \(code)", status: code)
                    }
                    for try await line in bytes.lines where line.hasPrefix("data: ") {
                        if let f = JSON.parse(Data(line.dropFirst(6).utf8)) { cont.yield(f) }
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    func live() async throws -> [Machine] {
        struct R: Decodable { let machines: [Machine] }
        return try JSONDecoder().decode(R.self, from: try await send("api/live", timeout: 20)).machines
    }

    /// Enlace Collab de la sala. Si la sala rotó, la pasarela responde 409 y el error es `stale_generation`.
    func link(_ h: LiveHost) async throws -> String {
        let data = try await send("api/live/\(h.machine)/\(h.instanceId)/link", method: "POST",
                                  body: ["generation": .number(Double(h.generation))], timeout: 20)
        guard let url = JSON.parse(data)?["url"]?.stringValue else { throw APIError(message: "Respuesta inválida") }
        return url
    }

    func spawn(machine: String, cwd: String, model: String?, thinking: String?) async throws -> LiveHost {
        var body: [String: JSON] = ["cwd": .string(cwd)]
        if let model { body["model"] = .string(model) }
        if let thinking { body["thinking"] = .string(thinking) }
        struct R: Decodable { let host: LiveHost }
        return try JSONDecoder().decode(R.self, from: try await send("api/live/\(machine)/spawn", method: "POST", body: .object(body), timeout: 90)).host
    }

    func closeLive(_ h: LiveHost) async throws {
        _ = try await send("api/live/\(h.machine)/\(h.instanceId)/close", method: "POST", body: [:], timeout: 20)
    }

    /// `/switch proveedor/modelo:nivel` o `/compact` en un terminal Herdr que abrió el móvil.
    func command(_ h: LiveHost, _ text: String) async throws {
        _ = try await send("api/live/\(h.machine)/\(h.instanceId)/command", method: "POST", body: ["text": .string(text)], timeout: 20)
    }

    func models() async throws -> [LiveModel] {
        struct R: Decodable { let models: [LiveModel] }
        return try JSONDecoder().decode(R.self, from: try await send("api/models", timeout: 30)).models
    }

    func dirs(machine: String) async throws -> [String] {
        struct R: Decodable { let dirs: [String] }
        return try JSONDecoder().decode(R.self, from: try await send("api/machines/\(machine)/dirs", timeout: 20)).dirs
    }

    func artifacts() async throws -> [Artifact] {
        struct R: Decodable { let artifacts: [Artifact] }
        return try JSONDecoder().decode(R.self, from: try await send("api/artifacts", timeout: 30)).artifacts
    }

    func artifact(_ a: Artifact) async throws -> ArtifactContent {
        let q = [URLQueryItem(name: "session", value: a.sessionId), URLQueryItem(name: "path", value: a.path)]
        return try JSONDecoder().decode(ArtifactContent.self, from: try await send("api/artifacts/content", timeout: 30, query: q))
    }
}
