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
/// Detecta conexiones muertas (ping cada 15 s, silencio > 40 s) y handshakes que no terminan (30 s).
/// Descifra y parsea fuera del hilo principal; los callbacks se llaman en el hilo principal.
@MainActor
final class CollabClient {
    var onFrame: (JSON) -> Void = { _ in }
    var onDisconnect: () -> Void = {}       // se cayó el socket; reconectará solo
    var onFatal: (String) -> Void = { _ in } // no reconectará

    private enum Phase { case welcome, snapshot, live }

    private static let pingEvery = Duration.seconds(15)
    private static let silence = Duration.seconds(40)
    private static let handshakeTimeout = Duration.seconds(30)

    private var link: CollabLink
    private let relink: (() async throws -> CollabLink)?
    private var socket: URLSessionWebSocketTask?
    private var runner: Task<Void, Never>?
    private var pinger: Task<Void, Never>?
    private var phaseTimer: Task<Void, Never>?
    private var lastRx = ContinuousClock.now
    private var phase = Phase.welcome

    /// `relink` vuelve a pedir el enlace cuando la sala rotó (4004) o el handshake falla varias veces seguidas.
    init(link: CollabLink, relink: (() async throws -> CollabLink)? = nil) {
        self.link = link
        self.relink = relink
    }

    func start() {
        guard runner == nil else { return }
        runner = Task { await run() }
    }

    func stop() {
        runner?.cancel()
        runner = nil
        endConnection()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }

    /// Envía un frame (`{"t": …}`); lanza si no hay socket o el envío falla.
    func send(_ frame: JSON) async throws {
        let down = APIError(message: "Sin conexión con la sesión.")
        guard let socket else { throw down }
        let key = link.key
        let sealed = await Task.detached(priority: .userInitiated) { Self.seal(frame, key) }.value
        guard let sealed else { throw down }
        do { try await socket.send(.data(sealed)) } catch { throw down }
    }

    nonisolated private static func seal(_ frame: JSON, _ key: SymmetricKey) -> Data? {
        guard let plain = try? JSONEncoder().encode(frame),
              let sealed = try? AES.GCM.seal(plain, using: key).combined else { return nil }
        return Data(count: 4) + sealed  // 4 bytes de peerId = 0
    }

    nonisolated private static func open(_ data: Data, _ key: SymmetricKey) -> JSON? {
        guard data.count > 4, let box = try? AES.GCM.SealedBox(combined: data.dropFirst(4)),
              let plain = try? AES.GCM.open(box, using: key) else { return nil }
        return JSON.parse(plain)
    }

    /// Hello sin esperar a que el socket esté abierto; si falla, `receive()` también falla.
    private func hello(_ ws: URLSessionWebSocketTask) {
        var f: [String: JSON] = ["t": "hello", "proto": 3, "name": "omp-movil"]
        if let t = link.writeToken { f["writeToken"] = .string(t) }
        guard let sealed = Self.seal(.object(f), link.key) else { return }
        ws.send(.data(sealed)) { _ in }
    }

    private func fatal(_ message: String) {
        stop()
        onFatal(message)
    }

    /// Reinicia el temporizador de handshake: si no avanza en 30 s se corta el socket y se reconecta.
    private func armTimer(_ ws: URLSessionWebSocketTask) {
        phaseTimer?.cancel()
        phaseTimer = Task { [weak self] in
            try? await Task.sleep(for: Self.handshakeTimeout)
            guard !Task.isCancelled, self != nil else { return }
            ws.cancel(with: .goingAway, reason: nil)
        }
    }

    private func startPinger(_ ws: URLSessionWebSocketTask) {
        pinger?.cancel()
        pinger = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pingEvery)
                guard !Task.isCancelled, let self else { return }
                if self.lastRx.duration(to: .now) > Self.silence {
                    ws.cancel(with: .goingAway, reason: nil)  // conexión muerta: receive() falla y se reconecta
                    return
                }
                ws.sendPing { error in
                    Task { @MainActor [weak self] in
                        if error == nil { self?.lastRx = .now } else { ws.cancel(with: .goingAway, reason: nil) }
                    }
                }
            }
        }
    }

    private func endConnection() {
        pinger?.cancel()
        pinger = nil
        phaseTimer?.cancel()
        phaseTimer = nil
    }

    /// Vuelve a pedir el enlace. false = no hay enlace nuevo (error fatal ya notificado, o fallo de red pasajero).
    private func renewLink() async -> Bool {
        guard let relink else { return true }
        do {
            let fresh = try await relink()
            if Task.isCancelled { return false }
            link = fresh
            return true
        } catch {
            if Task.isCancelled || error.isCancellation { return false }
            if error is URLError { return true }  // sin red: se reintenta con el enlace actual
            fatal(error.localizedDescription)
            return false
        }
    }

    private func run() async {
        var delay = 1.0
        var roomClosed = false      // el relé avisó de que la sala se cerró (4001): el anfitrión puede recrearla
        var roomMisses = 0          // 4001/4004 seguidos sin llegar a welcome
        var handshakeFails = 0      // conexiones seguidas que no llegaron a welcome
        var badFrames = 0           // frames seguidos que no se pudieron descifrar
        while !Task.isCancelled {
            let ws = URLSession.shared.webSocketTask(with: link.wsURL)
            ws.maximumMessageSize = 32 << 20  // los snapshots de sesiones largas pasan de 1 MiB
            socket = ws
            ws.resume()
            phase = .welcome
            lastRx = .now
            armTimer(ws)
            startPinger(ws)
            hello(ws)
            var expected = 0, received = 0
            var wrongKey = false
            do {
                while true {
                    let msg = try await ws.receive()
                    lastRx = .now
                    switch msg {
                    case .data(let d):
                        let key = link.key
                        let decoded = await Task.detached(priority: .userInitiated) { Self.open(d, key) }.value
                        guard let f = decoded else {
                            badFrames += 1
                            if badFrames >= 3 {  // clave o enlace erróneos: no tiene sentido seguir esperando
                                wrongKey = true
                                ws.cancel(with: .goingAway, reason: nil)
                            }
                            continue
                        }
                        badFrames = 0
                        switch f["t"]?.stringValue {
                        case "welcome":
                            delay = 1
                            roomMisses = 0
                            handshakeFails = 0
                            expected = f["entryCount"]?.intValue ?? 0
                            received = 0
                            if expected == 0 {
                                phase = .live
                                phaseTimer?.cancel()
                            } else {
                                phase = .snapshot
                                armTimer(ws)
                            }
                        case "snapshot-chunk" where phase == .snapshot:
                            received += f["entries"]?.arrayValue?.count ?? 0
                            if f["final"]?.boolValue == true || received >= expected {
                                phase = .live
                                phaseTimer?.cancel()
                            } else {
                                armTimer(ws)  // el plazo es por trozo, no por snapshot
                            }
                        case "error" where f["resync"]?.boolValue == true && phase != .welcome:
                            phase = .welcome
                            armTimer(ws)
                            hello(ws)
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
                endConnection()
                if Task.isCancelled { return }
                let code = ws.closeCode.rawValue
                var renew = false
                switch code {
                case 4001:
                    roomClosed = true
                    roomMisses += 1
                case 4004:
                    roomMisses += 1
                    if relink != nil { renew = true } else if !roomClosed { return fatal("La sesión ya no está abierta (4004).") }
                case 4009: return fatal("Ya hay un anfitrión conectado a la sala (4009).")
                case 4029: return fatal("La sala está llena (4029).")
                default:
                    if wrongKey {
                        if relink == nil { return fatal("Enlace o clave de la sala incorrectos.") }
                        renew = true
                    } else if phase == .welcome {
                        handshakeFails += 1
                        if handshakeFails >= 3 && relink != nil { renew = true }
                    }
                }
                if roomMisses > 8 { return fatal("La sesión ya no está abierta (\(code)).") }
                socket = nil
                onDisconnect()
                if renew {
                    handshakeFails = 0
                    badFrames = 0
                    guard await renewLink() else { return }  // cancelado, o ya se notificó el error fatal
                }
                if Task.isCancelled { return }
                try? await Task.sleep(for: .seconds(delay * .random(in: 0.75...1.25)))
                delay = min(delay * 2, 30)
            }
        }
    }
}
