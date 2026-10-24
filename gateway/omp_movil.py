#!/usr/bin/env python3
"""Pasarela HTTP + SSE entre la app OmpMovil del iPhone y procesos `omp --mode rpc-ui`.

API (todas con `Authorization: Bearer <token>` salvo /app.ipa):
  GET  /api/sessions                 lista de conversaciones guardadas
  POST /api/sessions {"cwd": "..."}  conversación nueva -> {"id": ...}
  GET  /api/sessions/<id>/events     SSE con los frames RPC de omp (chunks ya unidos)
  POST /api/sessions/<id>/rpc        comando RPC -> su respuesta (extension_ui_response -> 202)
  POST /api/sessions/<id>/close      termina el proceso omp de esa conversación
  GET  /app.ipa                      última IPA sin firmar
"""
import base64
import glob
import json
import os
import queue
import secrets
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

OMP = os.environ.get("OMP_BIN", os.path.expanduser("~/.local/bin/omp"))
SESSIONS = os.path.expanduser(os.environ.get("OMP_SESSIONS", "~/.omp/agent/sessions"))
TOKEN = os.environ["OMP_MOVIL_TOKEN"]
PORT = int(os.environ.get("OMP_MOVIL_PORT", "8787"))
IPA = os.path.expanduser(os.environ.get("OMP_MOVIL_IPA", "~/omp-movil/dist/OmpMovil.ipa"))
IDLE_SECS = int(os.environ.get("OMP_MOVIL_IDLE", "900"))
MAX_BODY = 32 << 20  # imágenes en base64 incluidas


class Agent:
    """Un proceso omp en modo RPC ligado a una conversación."""

    def __init__(self, cwd, resume=None):
        args = [OMP, "--mode", "rpc-ui"] + (["--resume", resume] if resume else [])
        self.p = subprocess.Popen(args, cwd=cwd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  start_new_session=True)  # stderr de omp -> journal
        self.wlock = threading.Lock()
        self.subs = set()
        self.waiters = {}
        self.pending_ui = {}
        self.busy = False
        self.alive = True
        self.last_used = time.time()
        self.seq = 0
        self.ready = threading.Event()
        threading.Thread(target=self._read, daemon=True).start()
        if not self.ready.wait(60):
            self.stop()
            raise RuntimeError("omp no arrancó")
        self.call({"type": "negotiate_protocol", "protocolVersion": 2})
        self.call({"type": "set_event_filter", "events": None, "messageUpdates": "delta"})
        self.call({"type": "set_ask_dialog", "enabled": True})
        st = self.call({"type": "get_state"})["data"]
        self.session_id, self.session_file = st["sessionId"], st.get("sessionFile")

    def _read(self):
        chunk = None
        for raw in self.p.stdout:
            try:
                f = json.loads(raw)
                if f.get("type") == "rpc_chunk":
                    if f["index"] == 0:
                        chunk = {"id": f["chunkId"], "count": f["count"], "len": f["byteLength"], "parts": []}
                    if not chunk or chunk["id"] != f["chunkId"] or f["index"] != len(chunk["parts"]):
                        chunk = None
                        continue
                    chunk["parts"].append(base64.b64decode(f["data"]))
                    if len(chunk["parts"]) < chunk["count"]:
                        continue
                    data, chunk = b"".join(chunk["parts"]), None
                    f = json.loads(data.decode("utf-8"))
                self._dispatch(f)
            except Exception as e:  # un frame roto no debe tumbar la conversación
                print("frame inválido:", e, file=sys.stderr)
        self.alive = False
        for w in list(self.waiters.values()):
            w.put({"type": "response", "success": False, "error": "omp terminó"})
        self._broadcast({"type": "gateway_exit"})
        AGENTS.drop(self)

    def _dispatch(self, f):
        t = f.get("type")
        if t == "ready":
            self.ready.set()
            return
        if t == "response" and f.get("id") in self.waiters:
            if f.get("command") == "get_state" and isinstance(f.get("data"), dict):
                for k in ("systemPrompt", "dumpTools"):
                    f["data"].pop(k, None)
            self.waiters[f["id"]].put(f)
            return
        if t == "extension_ui_request":
            m = f.get("method")
            if m in ("select", "confirm", "input", "editor", "ask"):
                self.pending_ui[f["id"]] = f
            elif m == "cancel":
                self.pending_ui.pop(f.get("targetId"), None)
            elif m in ("setWidget", "setStatus"):
                return  # superficies del TUI, la app no las usa
        elif t == "agent_start":
            self.busy = True
        elif t == "session_settled":
            self.busy = False
        self._broadcast(f)

    def _broadcast(self, f):
        for q in list(self.subs):
            q.put(f)

    def send(self, obj):
        with self.wlock:
            self.p.stdin.write(json.dumps(obj).encode() + b"\n")
            self.p.stdin.flush()

    def call(self, cmd, timeout=120):
        with self.wlock:
            self.seq += 1
            rid = f"gw{self.seq}"
        w = self.waiters[rid] = queue.Queue()
        try:
            self.send({**cmd, "id": rid})
            r = w.get(timeout=timeout)
        except queue.Empty:
            return {"type": "response", "command": cmd.get("type"), "success": False, "error": "sin respuesta de omp"}
        finally:
            self.waiters.pop(rid, None)
        r.pop("id", None)
        return r

    def stop(self):
        try:
            self.p.stdin.close()  # cierre ordenado: omp guarda y sale
        except OSError:
            pass


class Registry:
    def __init__(self):
        self.lock = threading.Lock()
        self.by_id = {}

    def get(self, sid):
        with self.lock:
            a = self.by_id.get(sid)
            if a and a.alive:
                return a
            path = session_path(sid)
            if not path:
                return None
            a = self.by_id[sid] = Agent(header(path).get("cwd") or os.path.expanduser("~"), resume=path)
            return a

    def new(self, cwd):
        a = Agent(cwd)
        with self.lock:
            self.by_id[a.session_id] = a
        return a

    def drop(self, agent):
        with self.lock:
            for k, v in list(self.by_id.items()):
                if v is agent:
                    del self.by_id[k]

    def pids(self):
        with self.lock:
            return {a.p.pid for a in self.by_id.values()}

    def reap(self):
        while True:
            time.sleep(60)
            with self.lock:
                idle = [a for a in self.by_id.values() if not a.subs and not a.busy and not a.pending_ui
                        and time.time() - a.last_used > IDLE_SECS]
            for a in idle:
                a.stop()


AGENTS = Registry()
_meta_cache = {}


def session_path(sid):
    if not sid.replace("-", "").isalnum():
        return None
    hits = glob.glob(os.path.join(glob.escape(SESSIONS), "*", f"*_{sid}.jsonl"))
    return hits[0] if hits else None


def header(path):
    with open(path, "rb") as fh:
        for _ in range(3):
            line = fh.readline()
            if not line:
                break
            o = json.loads(line)
            if o.get("type") == "session":
                return o
    return {}


def text_of(content):
    if isinstance(content, str):
        return content
    return " ".join(c.get("text", "") for c in content or [] if c.get("type") == "text")


def meta(path):
    st = os.stat(path)
    hit = _meta_cache.get(path)
    if hit and hit[0] == st.st_mtime:
        return hit[1]
    m = {"title": None, "first": None, "cwd": None, "id": None}
    with open(path, "rb") as fh:
        for n, line in enumerate(fh):
            if n > 400:
                break
            try:
                o = json.loads(line)
            except ValueError:
                continue
            t = o.get("type")
            if t in ("title", "session"):
                m["title"] = m["title"] or o.get("title")
                if t == "session":
                    m["cwd"], m["id"] = o.get("cwd"), o.get("id")
            elif t == "message" and (o.get("message") or {}).get("role") == "user":
                m["first"] = text_of(o["message"].get("content")).strip()[:200]
                break
    m["mtime"] = st.st_mtime
    _meta_cache[path] = (st.st_mtime, m)
    return m


def externally_open():
    """Ficheros de sesión que otro proceso omp (Herdr, terminal) tiene abiertos."""
    mine, out = AGENTS.pids(), set()
    for pid in os.listdir("/proc"):
        if not pid.isdigit() or int(pid) in mine:
            continue
        try:
            if open(f"/proc/{pid}/comm").read().strip() != "omp":
                continue
            for arg in open(f"/proc/{pid}/cmdline", "rb").read().split(b"\0"):
                if arg.startswith(b"--resume="):
                    out.add(os.path.realpath(arg[9:].decode()))
            for fd in os.listdir(f"/proc/{pid}/fd"):
                target = os.readlink(f"/proc/{pid}/fd/{fd}")
                if target.endswith(".jsonl") and target.startswith(SESSIONS):
                    out.add(target)
        except OSError:
            continue
    return out


def list_sessions(limit=400):
    paths = sorted(glob.glob(os.path.join(glob.escape(SESSIONS), "*", "*.jsonl")), key=os.path.getmtime, reverse=True)
    ext = externally_open()
    with AGENTS.lock:
        live = {a.session_id: a for a in AGENTS.by_id.values() if a.alive}
        live.update({k: a for k, a in AGENTS.by_id.items() if a.alive})
    out = []
    for p in paths:
        try:
            m = meta(p)
        except (OSError, ValueError):
            continue
        if not m["id"] or not m["first"] and not m["title"]:
            continue  # sesiones vacías
        a = live.get(m["id"])
        out.append({"id": m["id"], "title": m["title"] or m["first"], "preview": m["first"], "cwd": m["cwd"],
                    "updated": m["mtime"], "live": bool(a), "busy": bool(a and a.busy),
                    "external": os.path.realpath(p) in ext})
        if len(out) >= limit:
            break
    return out


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def _json(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _auth(self):
        got = self.headers.get("Authorization", "")
        if secrets.compare_digest(got.encode(), f"Bearer {TOKEN}".encode()):
            return True
        self._json(401, {"error": "token incorrecto"})
        return False

    def _body(self):
        n = int(self.headers.get("Content-Length") or 0)
        if n > MAX_BODY:
            raise ValueError("cuerpo demasiado grande")
        return json.loads(self.rfile.read(n) or b"{}")

    def _agent(self, sid):
        a = AGENTS.get(sid)
        if not a:
            self._json(404, {"error": "conversación no encontrada"})
        return a

    def do_GET(self):
        parts = self.path.split("?")[0].strip("/").split("/")
        if parts == ["app.ipa"]:
            return self._ipa()
        if not self._auth():
            return
        try:
            if parts == ["api", "sessions"]:
                return self._json(200, {"sessions": list_sessions()})
            if len(parts) == 4 and parts[:2] == ["api", "sessions"] and parts[3] == "events":
                a = self._agent(parts[2])
                if a:
                    self._events(a)
                return
            self._json(404, {"error": "ruta desconocida"})
        except Exception as e:
            self._json(500, {"error": str(e)})

    def do_POST(self):
        if not self._auth():
            return
        parts = self.path.split("?")[0].strip("/").split("/")
        try:
            body = self._body()
            if parts == ["api", "sessions"]:
                cwd = os.path.expanduser(body.get("cwd") or "~")
                if not os.path.isdir(cwd):
                    return self._json(400, {"error": f"no existe la carpeta {cwd}"})
                return self._json(200, {"id": AGENTS.new(cwd).session_id})
            if len(parts) == 4 and parts[:2] == ["api", "sessions"]:
                if parts[3] == "close":
                    with AGENTS.lock:
                        a = AGENTS.by_id.get(parts[2])
                    if a:
                        a.stop()
                    return self._json(200, {})
                if parts[3] == "rpc":
                    a = self._agent(parts[2])
                    if not a:
                        return
                    a.last_used = time.time()
                    if body.get("type") == "extension_ui_response":
                        a.pending_ui.pop(body.get("id"), None)
                        a.send(body)
                        return self._json(202, {})
                    tail = body.pop("tail", None)  # extensión de la pasarela: solo los últimos N mensajes
                    r = a.call(body, timeout=600)
                    msgs = (r.get("data") or {}).get("messages") if body.get("type") == "get_messages" else None
                    if tail and isinstance(msgs, list):
                        r["data"] = {"messages": msgs[-int(tail):], "total": len(msgs)}
                    return self._json(200, r)
            self._json(404, {"error": "ruta desconocida"})
        except Exception as e:
            self._json(500, {"error": str(e)})

    def _events(self, a):
        q = queue.Queue()
        a.subs.add(q)
        try:
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-cache")
            self.end_headers()
            hello = {"type": "gateway_hello", "sessionId": a.session_id, "busy": a.busy}
            for f in [hello, *list(a.pending_ui.values())]:
                self.wfile.write(b"data: " + json.dumps(f).encode() + b"\n\n")
            self.wfile.flush()
            while a.alive or not q.empty():
                try:
                    f = q.get(timeout=15)
                    self.wfile.write(b"data: " + json.dumps(f).encode() + b"\n\n")
                except queue.Empty:
                    self.wfile.write(b": ping\n\n")
                self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            a.subs.discard(q)
            a.last_used = time.time()

    def _ipa(self):
        try:
            data = open(IPA, "rb").read()
        except OSError:
            return self._json(404, {"error": "todavía no hay IPA"})
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Disposition", 'attachment; filename="OmpMovil.ipa"')
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


if __name__ == "__main__":
    threading.Thread(target=AGENTS.reap, daemon=True).start()
    srv = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    srv.daemon_threads = True
    print(f"omp-movil escuchando en :{PORT}", flush=True)
    srv.serve_forever()
