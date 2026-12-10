import CryptoKit
import Foundation

/// Enlace de una sala Collab de omp: `https://my.omp.sh/#<sala>.<secreto>`.
/// El secreto son 48 bytes (clave AES de 32 + token de escritura de 16) o 32 (solo lectura).
struct CollabLink {
    let wsURL: URL           // wss://host/r/<sala>?role=guest
    let key: SymmetricKey
    let writeToken: String?  // nil = solo lectura

    static func parse(_ raw: String) throws -> CollabLink {
        let bad = APIError(message: "Enlace de colaboración no válido.")
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        var scheme = "wss", authority = "my.omp.sh", token = s
        if s.range(of: #"^[A-Za-z0-9_-]{10,64}\.[A-Za-z0-9_-]+$"#, options: .regularExpression) == nil {
            if !s.contains("://") { s = "https://" + s }
            guard let u = URLComponents(string: s), let host = u.host, !host.isEmpty else { throw bad }
            // ws plano solo para localhost
            let local = host == "localhost" || host == "127.0.0.1"
            scheme = local && (u.scheme == "ws" || u.scheme == "http") ? "ws" : "wss"
            authority = host + (u.port.map { ":\($0)" } ?? "")
            if let f = u.fragment, !f.isEmpty {
                token = f
            } else if let r = u.path.range(of: "/r/") {
                token = String(u.path[r.upperBound...])
            } else {
                throw bad
            }
        }
        let parts = token.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2, parts[0].range(of: #"^[A-Za-z0-9_-]{10,64}$"#, options: .regularExpression) != nil,
              let secret = base64url(parts[1]), secret.count == 48 || secret.count == 32,
              let url = URL(string: "\(scheme)://\(authority)/r/\(parts[0])?role=guest")
        else { throw bad }
        return CollabLink(wsURL: url, key: SymmetricKey(data: secret.prefix(32)),
                          writeToken: secret.count == 48 ? base64urlString(Data(secret.suffix(16))) : nil)
    }

    private static func base64url(_ s: String) -> Data? {
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        t += String(repeating: "=", count: (4 - t.count % 4) % 4)
        return Data(base64Encoded: t)
    }

    private static func base64urlString(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Invitado de una sala Collab: WebSocket al relé con frames JSON cifrados con AES-GCM.
/// Reconecta solo con espera creciente (1, 2, 4… 30 s) y reenvía el hello cada vez.
/// Los callbacks se llaman en el hilo principal.
@MainActor
final class CollabClient {
    var onFrame: (JSON) -> Void = { _ in }
    var onDisconnect: () -> Void = {}       // se cayó el socket; reconectará solo
    var onFatal: (String) -> Void = { _ in } // no reconectará

    private let link: CollabLink
    private var socket: URLSessionWebSocketTask?
    private var runner: Task<Void, Never>?

    init(link: CollabLink) { self.link = link }

    func start() {
        guard runner == nil else { return }
        runner = Task { await run() }
    }

    func stop() {
        runner?.cancel()
        runner = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }

    /// Envía un frame (`{"t": …}`); si no hay socket se pierde.
    func send(_ frame: JSON) {
        guard let socket, let plain = try? JSONEncoder().encode(frame),
              let sealed = try? AES.GCM.seal(plain, using: link.key).combined else { return }
        socket.send(.data(Data(count: 4) + sealed)) { _ in }  // 4 bytes de peerId = 0
    }

    private func hello() {
        var f: [String: JSON] = ["t": "hello", "proto": 3, "name": "omp-movil"]
        if let t = link.writeToken { f["writeToken"] = .string(t) }
        send(.object(f))
    }

    private func open(_ data: Data) -> JSON? {
        guard data.count > 4, let box = try? AES.GCM.SealedBox(combined: data.dropFirst(4)),
              let plain = try? AES.GCM.open(box, using: link.key) else { return nil }
        return JSON.parse(plain)
    }

    private func fatal(_ message: String) {
        stop()
        onFatal(message)
    }

    private func run() async {
        var delay = 1.0
        while !Task.isCancelled {
            let ws = URLSession.shared.webSocketTask(with: link.wsURL)
            ws.maximumMessageSize = 32 << 20  // los snapshots de sesiones largas pasan de 1 MiB
            socket = ws
            ws.resume()
            hello()
            do {
                while true {
                    switch try await ws.receive() {
                    case .data(let d):
                        guard let f = open(d) else { continue }
                        switch f["t"]?.stringValue {
                        case "welcome": delay = 1
                        case "error" where f["resync"]?.boolValue == true: hello()
                        default: break
                        }
                        onFrame(f)
                    case .string(let s):
                        if JSON.parse(Data(s.utf8))?["t"]?.stringValue == "room-closed" {
                            return fatal("La sala se ha cerrado.")
                        }
                    @unknown default:
                        break
                    }
                }
            } catch {
                if Task.isCancelled { return }
                let code = ws.closeCode.rawValue
                switch code {
                case 4001: return fatal("Enlace rechazado o caducado (4001).")
                case 4004: return fatal("La sesión ya no está abierta (4004).")
                case 4009: return fatal("La sala no admite más conexiones (4009).")
                case 4029: return fatal("Demasiadas conexiones; espera un poco (4029).")
                default: break
                }
                socket = nil
                onDisconnect()
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 30)
            }
        }
    }
}
