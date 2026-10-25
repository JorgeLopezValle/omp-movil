"""Servidor de pruebas de UI: solo datos sintéticos, sin acceso a omp ni a credenciales."""
import json
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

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

    def do_GET(self):
        global last_response
        if self.path == "/last-response":
            self.respond(last_response)
        elif self.path.endswith("/api/sessions"):
            if self.path.startswith("/offline/"):
                self.respond({"error": "No se pudo contactar con el servidor"}, 503)
                return
            now = time.time()
            self.respond({"sessions": [
                {"id": "chat", "title": "Arreglar la reconexión del websocket al volver de segundo plano", "cwd": "/home/jorlo/omp-server", "preview": "", "updated": now, "live": True, "busy": True, "external": False},
                {"id": "external", "title": "Migrar el histórico de sensores a SQLite con WAL", "cwd": "/home/jorlo/casa-ha", "preview": "", "updated": now-300, "live": False, "busy": False, "external": True},
                {"id": "live", "title": "Revisar el script de copias de seguridad de Immich", "cwd": "/home/jorlo/homelab", "preview": "", "updated": now-7200, "live": True, "busy": False, "external": False},
                {"id": "older", "title": "Por qué tarda tanto el build de Docker", "cwd": "/home/jorlo/dockhand", "preview": "", "updated": now-172800, "live": False, "busy": False, "external": False}]})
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
            data = {"sessionId": self.path.split("/api/sessions/")[1].split("/")[0], "model": {"id": "gpt-6-luna", "name": "GPT-6 Luna", "provider": "openai-codex"}, "thinkingLevel": "high", "isStreaming": True, "queuedMessages": {"steering": ["Y añade también un test que cubra volver desde segundo plano."], "followUp": []}}
        elif kind == "get_available_models":
            data = {"models": [
                {"id": "gpt-6-luna", "name": "GPT-6 Luna", "provider": "openai-codex"},
                {"id": "claude-sonnet", "name": "Claude Sonnet", "provider": "anthropic"},
                {"id": "local", "name": "Modelo local", "provider": "ollama"}]}
        elif kind == "extension_ui_response":
            last_response = cmd
        self.respond({"success": True, "data": data})


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", 8766), Handler).serve_forever()
