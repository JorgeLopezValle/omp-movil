import Foundation

struct APIError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct SessionInfo: Decodable, Identifiable, Hashable {
    let id: String
    let title: String?
    let preview: String?
    let cwd: String?
    let updated: Double
    let live: Bool
    let busy: Bool
    let external: Bool

    var displayTitle: String { cleanTitle(title ?? preview ?? "Sin título") }
    var folder: String { (cwd as NSString?)?.lastPathComponent ?? "" }
    var date: Date { Date(timeIntervalSince1970: updated) }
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

    private func request(_ path: String, method: String = "GET", body: JSON? = nil, timeout: TimeInterval = 60) -> URLRequest {
        var r = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: timeout)
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            r.httpBody = try? JSONEncoder().encode(body)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return r
    }

    private func send(_ path: String, method: String = "GET", body: JSON? = nil, timeout: TimeInterval = 60) async throws -> Data {
        let (data, resp) = try await URLSession.shared.data(for: request(path, method: method, body: body, timeout: timeout))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw APIError(message: JSON.parse(data)?["error"]?.stringValue ?? "HTTP \(code)")
        }
        return data
    }

    func sessions() async throws -> [SessionInfo] {
        struct R: Decodable { let sessions: [SessionInfo] }
        return try JSONDecoder().decode(R.self, from: try await send("api/sessions")).sessions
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

    /// Flujo SSE de frames RPC. Termina cuando se corta la conexión.
    func events(_ id: String) -> AsyncThrowingStream<JSON, Error> {
        let req = request("api/sessions/\(id)/events", timeout: 120)  // la pasarela manda ping cada 15 s
        return AsyncThrowingStream { cont in
            let task = Task {
                do {
                    let (bytes, resp) = try await URLSession.shared.bytes(for: req)
                    guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
                        throw APIError(message: "No se pudo abrir la conversación")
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
}
