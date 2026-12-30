"""Servidor de pruebas de UI: solo datos sintéticos, sin acceso a omp ni a credenciales."""
import asyncio
import base64
import hashlib
import json
import os
import struct
import threading
import time
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from websockets.asyncio.server import serve

last_response = {}
questions = [
    {"id": "strategy", "header": "Estrategia", "question": "¿Cómo prefieres arreglar la reconexión?", "options": [
        {"label": "Reconectar al volver", "description": "Recupera la conexión al abrir la app."},
        {"label": "Mantener un ping", "description": "Vigila la conexión mientras la app está activa."}], "recommended": 0},
    {"id": "checks", "header": "Comprobaciones", "question": "¿Qué comprobamos al terminar?", "multi": True, "options": [
        {"label": "Wifi de casa", "description": "Conexión directa al servidor."},
        {"label": "VPN", "description": "Acceso fuera de casa."}]}
]


def messages():
    history = [
        {"role": "user", "timestamp": 1, "content": [{"type": "text", "text": "Al volver de segundo plano sale esto y no se recupera hasta que cierro la app. ¿Lo miras?"}]},
        {"role": "assistant", "timestamp": 2, "content": [
            {"type": "thinking", "thinking": "Voy a revisar el estado de la conexión y el ciclo de vida de la app."},
            {"type": "text", "text": "Lo más probable es que el socket se quede *medio abierto*. Voy a confirmarlo en el código."},
            {"type": "toolCall", "id": "one", "name": "grep", "arguments": {"pattern": "scenePhase"}},
            {"type": "toolCall", "id": "two", "name": "read", "arguments": {"path": "ClientWS.swift"}},
            {"type": "toolCall", "id": "three", "name": "read", "arguments": {"path": "ChatScreen.swift"}},
            {"type": "text", "text": "## Qué pasa\n\nLa solución es escuchar `scenePhase` y forzar la reconexión:\n\n```swift\n.onChange(of: scenePhase) { _, phase in\n    guard phase == .active else { return }\n    Task { await client.reconnect() }\n}\n```\n\n| Evento | Antes | Ahora |\n| --- | --- | --- |\n| Vuelve a primer plano | nada | reconecta |\n\n> El servidor conserva la conversación."},
            {"type": "toolCall", "id": "failed", "name": "bash", "arguments": {"command": "swift test --filter Reconexion"}},
            {"type": "toolCall", "id": "running", "name": "bash", "arguments": {"command": "swift test --filter Reconexion"}}
        ]},
        *[{"role": "toolResult", "timestamp": 3+i, "toolCallId": k, "content": [{"type": "text", "text": "Lectura completada"}]} for i, k in enumerate(["one", "two", "three"])],
        {"role": "toolResult", "timestamp": 6, "toolCallId": "failed", "isError": True,
         "content": [{"type": "text", "text": "\n".join(["Fallo de prueba de reconexión"] + [f"Detalle {i}" for i in range(1, 40)] + ["ÚLTIMA LÍNEA DE LA SALIDA"])}]}
    ]
    blocks = history[1]["content"]
    history[1]["content"] = blocks[:3]
    history.insert(2, {"role": "assistant", "timestamp": 3, "content": blocks[3:]})
    return history


# Sesiones vivas simuladas (Collab): clave AES y token de escritura fijos por host.
def make_host(machine, instance, cwd, name=None, **extra):
    return {"machine": machine, "instanceId": instance, "generation": 1, "pid": 1000, "sessionId": "sess-" + instance,
            "sessionName": name, "cwd": cwd, "model": {"provider": "openai-codex", "id": "gpt-6-luna"},
            "startedAt": time.time() * 1000, "participants": 1, "relayConnected": True, "inputRequired": False,
            "inputKind": None, "busy": False, "access": "control", "closable": False, **extra}


LIVE = {
    "servidor": {"online": True, "error": None, "hosts": [
        make_host("servidor", "aaaaaaaaaaaaaaaa", "/home/jorlo/omp-movil", "Arreglar la reconexión", busy=True,
                  last="Reconecto el socket al volver a primer plano y repito el último envío pendiente."),
        make_host("servidor", "bbbbbbbbbbbbbbbb", "/home/jorlo/kodi", "KODI: Revisar la caja de Kodi", inputRequired=True, inputKind="approval", busy=False,
                  last="Antes de reiniciar CoreELEC necesito tu permiso para borrar la caché de miniaturas.")]},
    "P1": {"online": True, "error": None, "hosts": [make_host("P1", "cccccccccccccccc", "/home/jorlo/proyectos", "Probar el visor",
                                                              last="El visor ya abre los STL grandes sin congelarse; falta probarlo con el modelo de la caja.")]},
    "P2": {"online": False, "error": "sin conexión", "hosts": []},
}
DIRS = {"servidor": ["/home/jorlo/omp-movil", "/home/jorlo/kodi"], "P1": ["/home/jorlo/proyectos"], "P2": []}
spawned = 0

# Ficheros que omp "escribió" en las sesiones de ejemplo: (sesión, título, ruta, lang, contenido, antigüedad en s)
ARTIFACTS = [
    ("chat", "Arreglar la reconexión del websocket al volver de segundo plano", "/home/jorlo/omp-server/Sources/Reconexion.swift", "swift",
     "import Foundation\n\n/// Reconecta el socket al volver a primer plano.\nfinal class Reconexion {\n    private var intentos = 0\n\n    func reconectar(cliente: ClientWS) async {\n        intentos += 1\n        guard intentos < 5 else { return }\n        await cliente.reconnect()\n        // Línea larga para comprobar el desplazamiento horizontal: " + "abcdefghij" * 12 + "\n    }\n}\n", 60),
    ("chat", "Arreglar la reconexión del websocket al volver de segundo plano", "/home/jorlo/omp-server/NOTAS.md", "md",
     "# Reconexión\n\n## Qué pasa\n\nAl volver de segundo plano el socket queda *medio abierto*.\n\n- Escuchar `scenePhase`\n- Forzar la reconexión\n\n| Evento | Ahora |\n| --- | --- |\n| Vuelve a primer plano | reconecta |\n\n> El servidor conserva la conversación.\n", 5400),
    ("external", "Migrar el histórico de sensores a SQLite con WAL", "/home/jorlo/casa-ha/migrar_sensores.py", "py",
     "import sqlite3\n\n\ndef migrar(origen, destino):\n    con = sqlite3.connect(destino)\n    con.execute('PRAGMA journal_mode=WAL')\n    for fila in origen:\n        con.execute('INSERT INTO sensores VALUES (?, ?, ?)', fila)\n    con.commit()\n", 3 * 86400),
    ("older", "Por qué tarda tanto el build de Docker", "/home/jorlo/dockhand/Dockerfile", "dockerfile",
     "FROM node:22-slim\nWORKDIR /app\nCOPY package*.json ./\nRUN npm ci\nCOPY . .\nCMD [\"node\", \"server.js\"]\n", 20 * 86400),
]


def secret(instance):
    return hashlib.sha256(("clave-" + instance).encode()).digest() + hashlib.sha256(("token-" + instance).encode()).digest()[:16]


def room_id(instance):
    return "room" + instance


def b64url(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def api_parts(path):
    return path.partition("/api/")[2].split("/") if "/api/" in path else []


def long_history():
    """Conversación de 80 mensajes que acaba en una respuesta con aviso, desplegable e imagen."""
    entries = []
    for i in range(1, 41):
        entries += [("user", f"Pregunta {i}."), ("assistant", f"Contestación {i}.")]
    entries.append(("user", "¿Activo la instalación en segundo plano?"))
    entries.append(("assistant", "Mejor no.\n\n:::warning No actives la instalación en segundo plano\nCambia el archivo `hosts` y gasta "
                    "unos **21 MB** de memoria.\n:::\n\n:::details Registro completo\n```\nlínea 1\n```\n:::\n\n"
                    '<img src="capturas/ejemplo.png" alt="Captura de ejemplo" width="300">'))
    return [{"type": "message", "message": {"role": r, "content": [{"type": "text", "text": t}], "timestamp": n}}
            for n, (r, t) in enumerate(entries, 1)]


DIAGRAMS = """Así queda:

```mermaid
flowchart LR
  A[qBittorrent] -->|a toda velocidad| B[NVMe]
  B -->|enlace al instante| C[Jellyfin / Kodi]
  B -->|de madrugada| D[Discos duros]
```

```svg
<svg viewBox="0 0 320 120" font-size="14">
  <rect x="10" y="10" width="140" height="100" rx="10" fill="none" stroke="var(--c1)" stroke-width="2"/>
  <text x="80" y="65" text-anchor="middle" fill="var(--c1)">Caja</text>
  <path d="M150 60 H 220" stroke="var(--muted)" stroke-width="2"/>
  <circle cx="260" cy="60" r="40" fill="none" stroke="var(--warning)" stroke-width="2"/>
</svg>
```"""


def sample_png(w=300, h=180):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    row = b"\0" + b"\xd9\x77\x57" * w
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(row * h)) + chunk(b"IEND", b""))


def seal(aes, frame):
    iv = os.urandom(12)
    return bytes(4) + iv + aes.encrypt(iv, json.dumps(frame, ensure_ascii=False).encode(), None)


async def relay(ws):
    """Relay + host simulado: un único proceso hace de sala y de omp."""
    instance = ws.request.path.split("?")[0].rsplit("/", 1)[-1].removeprefix("room")
    aes = AESGCM(secret(instance)[:32])

    async def send(frame):
        await ws.send(seal(aes, frame))

    async for raw in ws:
        if isinstance(raw, str):
            continue
        msg = json.loads(aes.decrypt(raw[4:16], raw[16:], None))
        kind = msg.get("t")
        if kind == "hello":
            cwd = next((h["cwd"] for m in LIVE.values() for h in m["hosts"] if h["instanceId"] == instance), "/home/jorlo")
            entries = long_history() if instance.startswith("cccc") else [
                {"type": "message", "message": {"role": "user", "content": "Hola desde el PC", "timestamp": 1}},
                {"type": "message", "message": {"role": "assistant", "content": [{"type": "text", "text": "Respuesta guardada en el PC"}], "timestamp": 2}}]
            await send({"t": "welcome", "proto": 3, "header": {"type": "session", "id": "x", "cwd": cwd},
                        "state": {"isStreaming": False, "queuedMessageCount": 0, "cwd": cwd, "participants": []},
                        "agents": [], "entryCount": len(entries)})
            await send({"t": "snapshot-chunk", "final": True, "entries": entries})
            if instance.startswith("bbbb"):
                await send({"t": "ui-request", "request": {"reqId": "r1", "kind": "select", "title": "¿Permitir bash?", "options": ["Permitir", "Denegar"], "approval": True}})
        elif kind == "prompt":
            text = msg.get("text", "")
            now = int(time.time() * 1000)
            user = {"role": "custom", "customType": "collab-prompt", "content": text, "timestamp": now}
            if text == "largo":  # respuesta escrita poco a poco, más alta que la pantalla
                full = "\n\n".join([f"Párrafo {i} de una respuesta larga que ocupa más de una línea en la pantalla del móvil." for i in range(1, 31)]
                                   + ["FIN DE LA RESPUESTA"])
                start = {"role": "assistant", "content": [], "timestamp": now + 1}
                for event in ({"type": "agent_start"}, {"type": "message_start", "message": user}, {"type": "message_end", "message": user},
                              {"type": "message_start", "messageId": "m1", "message": start},
                              {"type": "message_update", "messageId": "m1", "assistantMessageEvent": {"type": "text_start", "contentIndex": 0}}):
                    await send({"t": "event", "event": event})
                for i in range(0, len(full), 40):
                    await send({"t": "event", "event": {"type": "message_update", "messageId": "m1", "assistantMessageEvent": {
                        "type": "text_delta", "contentIndex": 0, "delta": full[i:i + 40]}}})
                    await asyncio.sleep(0.04)
                done = {**start, "content": [{"type": "text", "text": full}]}
                await send({"t": "event", "event": {"type": "message_end", "messageId": "m1", "message": done}})
                await send({"t": "event", "event": {"type": "agent_end"}})
                continue
            answer = DIAGRAMS if text == "diagrama" else "Eco: " + text
            reply = {"role": "assistant", "content": [{"type": "text", "text": answer}], "timestamp": now + 1}
            for event in ({"type": "agent_start"}, {"type": "message_start", "message": user}, {"type": "message_end", "message": user},
                          {"type": "message_start", "message": reply}, {"type": "message_end", "message": reply}, {"type": "agent_end"}):
                await send({"t": "event", "event": event})
            await send({"t": "state", "state": {"isStreaming": False, "queuedMessageCount": 0, "cwd": "/home/jorlo", "participants": []}})
        elif kind == "ui-response":
            await send({"t": "ui-request-end", "reqId": msg.get("reqId")})


def run_relay():
    async def main():
        async with serve(relay, "127.0.0.1", 8767):
            await asyncio.Future()
    asyncio.run(main())


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def respond(self, data, status=200):
        body = json.dumps(data, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def respond_empty(self):
        self.send_response(204)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def live_post(self, parts, cmd):
        global spawned
        machine = LIVE.get(parts[0])
        if machine is None:
            self.respond({"error": "máquina desconocida"}, 404)
        elif parts[1:] == ["spawn"]:
            spawned += 1
            host = make_host(parts[0], "dddddddddddd%04d" % spawned, cmd.get("cwd", "/home/jorlo"), closable=True)
            machine["hosts"].append(host)
            self.respond({"host": host})
        else:
            host = next((h for h in machine["hosts"] if h["instanceId"] == parts[1]), None)
            if host is None:
                self.respond({"error": "sesión desconocida"}, 404)
            elif parts[2] == "link":
                self.respond({"url": "ws://127.0.0.1:8767/r/%s.%s" % (room_id(host["instanceId"]), b64url(secret(host["instanceId"]))), "generation": host["generation"]})
            else:
                machine["hosts"].remove(host)
                self.respond_empty()

    def artifacts_get(self, url):
        if url.path.endswith("/api/artifacts"):
            now = time.time()
            self.respond({"artifacts": [
                {"sessionId": sid, "sessionTitle": title, "path": path, "name": path.rsplit("/", 1)[-1], "lang": lang,
                 "size": len(content.encode()), "updated": now - age} for sid, title, path, lang, content, age in ARTIFACTS]})
            return
        query = parse_qs(url.query)
        found = next((a for a in ARTIFACTS if [a[0]] == query.get("session") and [a[2]] == query.get("path")), None)
        if found is None:
            self.respond({"error": "Artefacto no encontrado"}, 404)
        else:
            self.respond({"path": found[2], "lang": found[3], "content": found[4]})

    def do_GET(self):
        global last_response
        parts = api_parts(self.path)
        url = urlsplit(self.path)
        if url.path.endswith("/api/artifacts") or url.path.endswith("/api/artifacts/content"):
            if url.path.startswith("/offline/"):
                self.respond({"error": "No se pudo contactar con el servidor"}, 503)
            else:
                self.artifacts_get(url)
            return
        if url.path.endswith("/image"):
            if parse_qs(url.query).get("machine") != ["P1"]:  # el chat de ejemplo es de P1: hay que pedírsela a P1
                self.respond({"error": "imagen no encontrada"}, 404)
                return
            body = sample_png()
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if parts == ["live"]:
            self.respond({"machines": [{"name": n, **m} for n, m in LIVE.items()]})
            return
        if len(parts) == 3 and parts[0] == "machines" and parts[2] == "dirs":
            self.respond({"dirs": DIRS.get(parts[1], [])})
            return
        if self.path == "/last-response":
            self.respond(last_response)
        elif self.path.endswith("/api/sessions"):
            if self.path.startswith("/offline/"):
                self.respond({"error": "No se pudo contactar con el servidor"}, 503)
                return
            now = time.time()
            self.respond({"sessions": [
                {"id": "chat", "title": "WS: Arreglar la reconexión del websocket al volver de segundo plano", "cwd": "/home/jorlo/omp-server", "preview": "", "updated": now, "live": True, "busy": True, "external": False},
                {"id": "external", "title": "Migrar el histórico de sensores a SQLite con WAL", "cwd": "/home/jorlo/casa-ha", "preview": "", "updated": now-300, "live": False, "busy": False, "external": True},
                {"id": "live", "title": "Revisar el script de copias de seguridad de Immich", "cwd": "/home/jorlo/homelab", "preview": "", "updated": now-7200, "live": True, "busy": False, "external": False},
                {"id": "older", "title": "Por qué tarda tanto el build de Docker", "cwd": "/home/jorlo/dockhand", "preview": "", "updated": now-172800, "live": False, "busy": False, "external": False}], "herdr": None})
        elif self.path.endswith("/events"):
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Connection", "close")
            self.end_headers()
            def frame(value):
                self.wfile.write(("data: " + json.dumps(value, ensure_ascii=False) + "\n\n").encode())
                self.wfile.flush()
            try:
                frame({"type": "gateway_hello", "sessionId": "chat", "busy": True})
                time.sleep(1)
                frame({"type": "tool_execution_start", "toolCallId": "running"})
                frame({"type": "tool_execution_update", "toolCallId": "running", "partialResult": {"content": [{"type": "text", "text": "Building for debugging…\nCompiling OmpCore ClientWS.swift\nLinking OmpPackageTests"}]}})
                if self.path.startswith("/ask/"):
                    frame({"type": "extension_ui_request", "method": "ask", "id": "question", "questions": questions})
                if self.path.startswith("/editor/"):
                    frame({"type": "extension_ui_request", "method": "editor", "id": "editor", "title": "Editar mensaje", "prefill": "Comprueba también la VPN al terminar."})
                if self.path.startswith("/select/"):
                    frame({"type": "extension_ui_request", "method": "select", "id": "select", "title": "Elige una carpeta", "options": ["omp-server", "casa-ha", "homelab"]})
                if self.path.startswith("/confirm/"):
                    frame({"type": "extension_ui_request", "method": "confirm", "id": "confirm", "title": "¿Compactar el contexto?", "message": "Se resumirá la conversación para liberar espacio."})
                for _ in range(120):
                    time.sleep(1)
                    self.wfile.write(b": ping\n\n")
                    self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError):
                pass
            self.close_connection = True
        else:
            self.respond({"error": "No encontrado"}, 404)

    def do_POST(self):
        global last_response
        cmd = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
        parts = api_parts(self.path)
        if parts[:1] == ["live"]:
            self.live_post(parts[1:], cmd)
            return
        if self.path.endswith("/close"):
            self.respond({})
            return
        if self.path.endswith("/api/sessions"):
            self.respond({"id": "new"})
            return
        kind = cmd.get("type")
        data = {}
        if kind == "get_messages":
            data = {"messages": messages(), "total": 150}
        elif kind == "get_state":
            data = {"sessionId": self.path.split("/api/sessions/")[1].split("/")[0], "model": {"id": "gpt-6-luna", "name": "GPT-6 Luna", "provider": "openai-codex"}, "thinkingLevel": "high", "isStreaming": True, "contextUsage": {"tokens": 40000, "contextWindow": 200000, "percent": 20}, "queuedMessages": {"steering": ["Y añade también un test que cubra volver desde segundo plano."], "followUp": []}}
        elif kind == "get_available_models":
            data = {"models": [
                {"id": "gpt-6-luna", "name": "GPT-6 Luna", "provider": "openai-codex"},
                {"id": "claude-sonnet", "name": "Claude Sonnet", "provider": "anthropic"},
                {"id": "local", "name": "Modelo local", "provider": "ollama"}]}
        elif kind == "extension_ui_response":
            last_response = cmd
        self.respond({"success": True, "data": data})


if __name__ == "__main__":
    threading.Thread(target=run_relay, daemon=True).start()
    ThreadingHTTPServer(("127.0.0.1", 8766), Handler).serve_forever()
