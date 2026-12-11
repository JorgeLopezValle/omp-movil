#!/usr/bin/env python3
"""Pasarela HTTP + SSE entre la app OmpMovil del iPhone y procesos `omp --mode rpc-ui`.

API (todas con `Authorization: Bearer <token>` salvo /app.ipa):
  GET  /api/sessions                 {"sessions": [...], "herdr": máquina|null}; cada sesión con su "host" Collab si lo tiene
  POST /api/sessions {"cwd": "..."}  conversación nueva -> {"id": ...}
  GET  /api/sessions/<id>/events     SSE con los frames RPC de omp (chunks ya unidos)
  POST /api/sessions/<id>/rpc        comando RPC -> su respuesta (extension_ui_response -> 202)
  POST /api/sessions/<id>/close      termina el proceso omp de esa conversación
  POST /api/sessions/<id>/open       la continúa en un terminal de Herdr -> {"host"} (409 si no se puede)
  GET  /api/models                   modelos de chat de omp
  GET  /api/live                     máquinas con sus sesiones omp vivas (collab list; las locales con "last": última respuesta)
  POST /api/live/<m>/<id>/link       {"generation": N} -> {"url","generation"} (409 stale_generation)
  POST /api/live/<m>/spawn           {"cwd","model"?,"thinking"?} -> {"host"} (omp nuevo en Herdr)
  POST /api/live/<m>/<id>/command    {"text": "/switch modelo[:nivel]" | "/compact"} en un terminal propio (204)
  POST /api/live/<m>/<id>/close      cierra un host abierto por la pasarela (204)
  GET  /api/machines/<m>/dirs        carpetas recientes de esa máquina
  POST /api/presence {"key"}         la app tiene ese chat abierto: sin avisos 45 s (204)
  GET  /app.ipa                      última IPA sin firmar

Entorno: OMP_MOVIL_MACHINES=servidor=local,P1=pc (nombre=local | alias ssh);
HA_URL, HA_TOKEN, HA_NOTIFY para avisar al iPhone vía Home Assistant; HC_BIN (cliente de Herdr).
"""
import base64
import glob
import json
import os
import queue
import re
import secrets
import shlex
import subprocess
import sys
import threading
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs

OMP = os.environ.get("OMP_BIN", os.path.expanduser("~/.local/bin/omp"))
SESSIONS = os.path.expanduser(os.environ.get("OMP_SESSIONS", "~/.omp/agent/sessions"))
TOKEN = os.environ["OMP_MOVIL_TOKEN"]
PORT = int(os.environ.get("OMP_MOVIL_PORT", "8787"))
IPA = os.path.expanduser(os.environ.get("OMP_MOVIL_IPA", "~/omp-movil/dist/OmpMovil.ipa"))
IDLE_SECS = int(os.environ.get("OMP_MOVIL_IDLE", "900"))
MAX_BODY = 32 << 20  # imágenes en base64 incluidas
MACHINES = dict(p.split("=", 1) for p in os.environ.get("OMP_MOVIL_MACHINES", "servidor=local").split(",") if "=" in p)
HA_URL = os.environ.get("HA_URL", "http://127.0.0.1:8123").rstrip("/")
HA_TOKEN = os.environ.get("HA_TOKEN", "")
HA_NOTIFY = os.environ.get("HA_NOTIFY", "")
PRESENCE_SECS = 45
WATCH_SECS = 12 * 3600
HC = os.environ.get("HC_BIN", os.path.expanduser("~/.local/bin/hc"))
LOCAL = next((m for m, t in MACHINES.items() if t == "local"), None)
HERDR = LOCAL if os.access(HC, os.X_OK) else None  # máquina donde se abren en Herdr las conversaciones


class Agent:
    """Un proceso omp en modo RPC ligado a una conversación."""

    def __init__(self, cwd, resume=None):
        self.cwd = cwd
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
                notify_rpc(self, "necesita tu decisión")
            elif m == "cancel":
                self.pending_ui.pop(f.get("targetId"), None)
            elif m in ("setWidget", "setStatus"):
                return  # superficies del TUI, la app no las usa
        elif t == "agent_start":
            self.busy = True
        elif t == "session_settled":
            was, self.busy = self.busy, False
            if was:
                notify_rpc(self, "ha terminado")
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


def tail_entries(path, limit=200, chunk=4 << 20):
    """Últimos mensajes de la rama activa leyendo solo el final del fichero: la app los pinta
    al instante mientras llega el snapshot de Collab o arranca el agente RPC."""
    with open(path, "rb") as fh:
        size = fh.seek(0, 2)
        fh.seek(max(0, size - chunk))
        lines = fh.read().split(b"\n")
    if size > chunk:
        lines = lines[1:]  # la primera puede venir cortada
    by_id, last = {}, None
    for line in lines:
        try:
            e = json.loads(line)
        except ValueError:
            continue
        if isinstance(e, dict) and e.get("id"):
            by_id[e["id"]] = e
            last = e
    out = []
    while last and len(out) < limit:  # se sube por parentId: solo la rama en uso, sin las abandonadas
        if last.get("type") in ("message", "custom_message"):
            out.append(last)
        last = by_id.get(last.get("parentId"))
    return out[::-1]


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


_last_cache = {}


def last_reply(sid):
    """Texto plano (≤140 caracteres) de la última respuesta del asistente de una conversación local.

    Solo lee el final del fichero (pueden pesar decenas de MB) y se cachea por mtime y tamaño."""
    path = session_path(sid)
    if not path:
        return None
    try:
        st = os.stat(path)
        hit = _last_cache.get(path)
        if hit and hit[0] == (st.st_mtime, st.st_size):
            return hit[1]
        with open(path, "rb") as fh:
            fh.seek(max(0, st.st_size - (256 << 10)))
            lines = fh.read().split(b"\n")
    except OSError:
        return None
    last = None
    for line in reversed(lines[1:] if st.st_size > (256 << 10) else lines):  # la primera línea puede venir cortada
        try:
            msg = json.loads(line).get("message") or {}
        except ValueError:
            continue
        if msg.get("role") == "assistant":
            text = " ".join(re.sub(r"[*`]+|^#+ ", "", text_of(msg.get("content")), flags=re.M).split())
            if text:
                last = text[:140]
                break
    _last_cache[path] = ((st.st_mtime, st.st_size), last)
    return last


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
    hosts = {h["sessionId"]: h for h in fetch(LOCAL)["hosts"]} if LOCAL else {}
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
        a, h = live.get(m["id"]), hosts.get(m["id"])
        out.append({"id": m["id"], "title": m["title"] or m["first"], "preview": m["first"], "cwd": m["cwd"],
                    "updated": m["mtime"], "live": bool(a or h), "busy": bool(a and a.busy or h and h.get("busy")),
                    "external": not h and os.path.realpath(p) in ext, "host": h})
        if len(out) >= limit:
            break
    return out


# ---- artefactos: ficheros que omp escribió con la herramienta write ------------------------------

_art_cache = {}
LANGS = {"py": "python", "swift": "swift", "js": "javascript", "ts": "typescript", "md": "markdown", "json": "json",
         "yml": "yaml", "yaml": "yaml", "sh": "bash", "html": "html", "css": "css", "xml": "xml", "go": "go", "rs": "rust"}


def _writes(path):
    """Rutas escritas en una sesión → (marca de tiempo, tamaño). Cacheado por mtime."""
    st = os.stat(path)
    hit = _art_cache.get(path)
    if hit and hit[0] == st.st_mtime:
        return hit[1]
    found = {}
    for o in _write_calls(path):
        p, ts, content = o
        found[p] = (ts, len(content.encode()))
    _art_cache[path] = (st.st_mtime, found)
    return found


def _write_calls(path):
    with open(path, "rb") as fh:
        for line in fh:
            if b'"name":"write"' not in line:
                continue
            try:
                o = json.loads(line)
            except ValueError:
                continue
            for c in (o.get("message") or {}).get("content") or []:
                if not isinstance(c, dict) or c.get("type") != "toolCall" or c.get("name") != "write":
                    continue
                a = c.get("arguments") or {}
                p, content = a.get("path"), a.get("content")
                if isinstance(p, str) and isinstance(content, str) and "://" not in p:
                    yield p, _epoch(o.get("timestamp")), content


def _epoch(ts):
    try:
        return datetime.fromisoformat(ts.replace("Z", "+00:00")).timestamp()
    except (AttributeError, ValueError):
        return 0.0


def _lang(p):
    return LANGS.get(os.path.splitext(p)[1].lstrip(".").lower())


def list_artifacts(limit=300):
    out = []
    for s in list_sessions(limit=200):
        sp = session_path(s["id"])
        if not sp:
            continue
        try:
            writes = _writes(sp)
        except OSError:
            continue
        for p, (ts, size) in writes.items():
            out.append({"sessionId": s["id"], "sessionTitle": s["title"], "path": p, "name": os.path.basename(p) or p,
                        "lang": _lang(p), "size": size, "updated": ts or s["updated"]})
    out.sort(key=lambda a: a["updated"], reverse=True)
    return out[:limit]


def artifact_content(sid, path):
    sp = session_path(sid or "")
    if not sp:
        return 404, {"error": "conversación no encontrada"}
    last = None
    for p, _, content in _write_calls(sp):
        if p == path:
            last = content
    if last is None:
        return 404, {"error": "artefacto no encontrado"}
    return 200, {"path": path, "content": last, "lang": _lang(path)}


# ---- varias máquinas: sesiones omp vivas (collab) --------------------------------------------
LOCK = threading.Lock()
OWNED_FILE = os.path.expanduser(os.environ.get("OMP_MOVIL_OWNED", "~/.config/omp-movil/owned.json"))
try:  # (máquina, instanceId) -> "hc:<terminal Herdr>" (o sesión tmux antigua) abierta por la pasarela
    with open(OWNED_FILE) as f:
        OWNED = {tuple(k.split("/", 1)): v for k, v in json.load(f).items()}
except (OSError, ValueError):
    OWNED = {}
WATCH = {}      # (máquina, instanceId) -> {"t": marcado, "busy": bool|None, "need": bool|None}
PRESENCE = {}   # clave -> time.monotonic() del último latido de la app


def save_owned():
    """Llamar con LOCK tomado."""
    tmp = OWNED_FILE + ".tmp"
    with open(tmp, "w") as f:
        json.dump({f"{m}/{i}": n for (m, i), n in OWNED.items()}, f)
    os.replace(tmp, OWNED_FILE)


_live = {}      # máquina -> (monotonic, resultado)
_refreshing = set()
ID_RE = re.compile(r"^[\w-]+$")
CWD_RE = re.compile(r"^/[\w./@+ -]*$")
ARG_RE = re.compile(r"^[\w./:@+-]+$")
CMD_RE = re.compile(r"^/(compact|switch [\w./:@+-]+)$")


def run(machine, argv, timeout):
    """Ejecuta argv en la máquina (local directo, resto por ssh)."""
    target = MACHINES[machine]
    cmd = argv if target == "local" else ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", target, shlex.join(argv)]
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        raise RuntimeError(f"tiempo agotado ({timeout} s)")


def omp_argv(machine, *args):
    return [OMP if MACHINES[machine] == "local" else "omp", *args]


def hc_argv(machine, *args):
    return [HC if MACHINES[machine] == "local" else "hc", *args]


def fetch(machine, fresh=False):
    with LOCK:
        hit = _live.get(machine)
        if hit and not fresh:
            age = time.monotonic() - hit[0]
            if age < 2:
                return hit[1]
            if not hit[1]["online"]:  # máquina caída: se reintenta aparte y nadie espera al ssh
                if age > 30 and machine not in _refreshing:
                    _refreshing.add(machine)
                    threading.Thread(target=_refresh, args=(machine,), daemon=True).start()
                return hit[1]
    try:
        r = run(machine, omp_argv(machine, "collab", "list", "--json"), 8)
        if r.returncode:
            raise RuntimeError((r.stderr or r.stdout).strip()[-200:] or f"código {r.returncode}")
        hosts = json.loads(r.stdout)["hosts"]
        with LOCK:
            ids = {h["instanceId"] for h in hosts}
            gone = [k for k in OWNED if k[0] == machine and k[1] not in ids]
            for k in gone:
                del OWNED[k]
            if gone:
                save_owned()
            hosts = [{**h, "machine": machine, "closable": (machine, h["instanceId"]) in OWNED,
                      "commands": OWNED.get((machine, h["instanceId"]), "").startswith("hc:")} for h in hosts]
        if MACHINES[machine] == "local":  # el fichero de sesión solo se ve en esta máquina; fuera del candado
            for h in hosts:
                h["last"] = last_reply(h["sessionId"])
        out = {"name": machine, "online": True, "error": None, "hosts": hosts}
    except (RuntimeError, OSError, ValueError, KeyError) as e:
        out = {"name": machine, "online": False, "error": str(e) or type(e).__name__, "hosts": []}
    with LOCK:
        _live[machine] = (time.monotonic(), out)
    return out


def _refresh(machine):
    try:
        fetch(machine, True)
    finally:
        with LOCK:
            _refreshing.discard(machine)



def live():
    with ThreadPoolExecutor(len(MACHINES) or 1) as ex:
        return list(ex.map(fetch, MACHINES))


def watch(machine, iid):
    with LOCK:
        w = WATCH.setdefault((machine, iid), {"busy": None, "need": None})
        w["t"] = time.time()


def present(key):
    t = PRESENCE.get(key)
    return t is not None and time.monotonic() - t < PRESENCE_SECS


def notify(title, message, url, tag):
    """Aviso al iPhone por Home Assistant; en hilo aparte, errores solo a log."""
    if not HA_TOKEN or not HA_NOTIFY:
        return

    def send():
        body = json.dumps({"title": title, "message": message,
                           "data": {"url": url, "tag": tag, "push": {"interruption-level": "time-sensitive"}}}).encode()
        req = urllib.request.Request(f"{HA_URL}/api/services/notify/{HA_NOTIFY}", data=body, method="POST",
                                     headers={"Authorization": f"Bearer {HA_TOKEN}", "Content-Type": "application/json"})
        try:
            urllib.request.urlopen(req, timeout=10).close()
            print("aviso:", title, "·", message, flush=True)
        except Exception as e:
            print("aviso HA fallido:", e, file=sys.stderr)

    threading.Thread(target=send, daemon=True).start()


def notify_rpc(agent, what):
    sid = agent.session_id
    if present(sid):
        return
    title = None
    try:
        m = meta(agent.session_file) if agent.session_file else {}
        title = m.get("title") or m.get("first")
    except (OSError, ValueError):
        pass
    title = (title or os.path.basename(agent.cwd) or "conversación")[:80]
    notify("omp · servidor", f"{title}: {what}", f"ompmovil://session/{sid}", f"omp-{sid}")


def watch_once():
    now = time.time()
    with LOCK:
        for k in [k for k, w in WATCH.items() if now - w["t"] > WATCH_SECS]:
            del WATCH[k]
        keys = list(WATCH)
    for machine in {k[0] for k in keys}:
        r = fetch(machine)
        if not r["online"]:
            continue
        hosts = {h["instanceId"]: h for h in r["hosts"]}
        for k in [k for k in keys if k[0] == machine]:
            h, w = hosts.get(k[1]), WATCH.get(k)
            if not w:
                continue
            if not h:
                WATCH.pop(k, None)
                continue
            busy, need = bool(h.get("busy")), bool(h.get("inputRequired"))
            what = None
            if w["need"] is False and need:
                what = {"approval": "necesita tu aprobación", "ask": "tiene una pregunta"}.get(h.get("inputKind"), "necesita tu decisión")
            elif w["busy"] and not busy:
                what = "ha terminado"
            w["busy"], w["need"] = busy, need
            if what and not present(f"{machine}/{k[1]}"):
                title = h.get("sessionName") or os.path.basename(h.get("cwd") or "") or "sesión"
                notify(f"omp · {machine}", f"{title}: {what}", f"ompmovil://live/{machine}/{k[1]}", f"omp-{k[1]}")


def watch_loop():
    while True:
        time.sleep(5)
        try:
            watch_once()
        except Exception as e:  # el vigilante no debe morir
            print("vigilante:", e, file=sys.stderr)


def recent_dirs(machine):
    root = shlex.quote(SESSIONS) if MACHINES[machine] == "local" else "~/.omp/agent/sessions"
    script = rf"""cd {root} 2>/dev/null || exit 0
ls -1td ./*/ 2>/dev/null | head -40 | while read -r d; do f=$(ls -1t "$d"*.jsonl 2>/dev/null | head -n1); [ -n "$f" ] || continue
  c=$(head -n3 "$f" | sed -n '/"type":"session"/s/^.*"cwd" *: *"\([^"]*\)".*$/\1/p' | head -n1)
  [ -n "$c" ] && [ -d "$c" ] && echo "$c"
done
true"""
    r = run(machine, ["sh", "-c", script], 15)
    return list(dict.fromkeys(r.stdout.splitlines()))[:25]


def link_live(machine, iid, body):
    r = run(machine, omp_argv(machine, "collab", "link", iid, "--json"), 15)
    out = r.stdout + r.stderr
    if "stale_generation" in out:
        return 409, {"error": "stale_generation"}
    if r.returncode:
        if iid not in {h["instanceId"] for h in fetch(machine, True)["hosts"]}:
            return 404, {"error": "sesión desconocida"}
        return 502, {"error": out.strip()[-200:]}
    j = json.loads(r.stdout)
    if body.get("generation") not in (None, j["generation"]):
        return 409, {"error": "stale_generation"}
    watch(machine, iid)
    return 200, {"url": j["url"], "generation": j["generation"]}


def launch(machine, cwd, args):
    """Abre omp en un terminal nuevo de Herdr, con espacio propio, y espera a que publique su host Collab.
    Se empareja por pid: omp cambia de carpeta solo (en ~ arranca en una temporal), así que el cwd no sirve."""
    first = fetch(machine, True)
    if not first["online"]:
        return 502, {"error": first["error"]}
    before = {h["instanceId"] for h in first["hosts"]}
    # hc run no hereda el entorno de la pasarela: el shell de login pone omp en el PATH
    cmd = hc_argv(machine, "run", "--bg", "--json", "--no-parent", "--cwd", cwd, "--name", "omp-movil-" + secrets.token_hex(4),
                  "--label", "herdr.space=sp" + secrets.token_hex(16), "--label", "herdr.tab=tb" + secrets.token_hex(16),
                  "--", "bash", "-lc", "exec " + shlex.join(["omp", *args]))
    r = run(machine, ["sh", "-c", f"test -d {shlex.quote(cwd)} || exit 3; exec {shlex.join(cmd)}"], 15)
    if r.returncode == 3:
        return 400, {"error": f"no existe la carpeta {cwd}"}
    try:
        addr = json.loads(r.stdout)["address"]
        pid = json.loads(run(machine, hc_argv(machine, "get", addr), 10).stdout)["pid"]
    except (ValueError, KeyError, TypeError):
        return 502, {"error": (r.stderr or r.stdout).strip()[-200:] or "Herdr no abrió el terminal"}
    end = time.monotonic() + 30
    while time.monotonic() < end:
        time.sleep(1)
        for h in fetch(machine, True)["hosts"]:
            if h["instanceId"] not in before and h.get("pid") == pid:
                with LOCK:
                    OWNED[(machine, h["instanceId"])] = "hc:" + addr
                    save_owned()
                watch(machine, h["instanceId"])
                return 200, {"host": {**h, "closable": True, "commands": True}}
    kill_terminal(machine, "hc:" + addr)
    return 504, {"error": "omp no publicó la sesión en 30 s"}


def kill_terminal(machine, name):
    if name.startswith("hc:"):
        run(machine, hc_argv(machine, "kill", name[3:]), 10)
        run(machine, hc_argv(machine, "rm", name[3:]), 10)
    else:  # sesiones tmux de versiones anteriores
        run(machine, ["tmux", "kill-session", "-t", name], 10)


def spawn_live(machine, body):
    cwd, model, thinking = body.get("cwd"), body.get("model"), body.get("thinking")
    if not isinstance(cwd, str) or not CWD_RE.match(cwd) or ".." in cwd.split("/"):
        return 400, {"error": "carpeta no válida"}
    for v in (model, thinking):
        if v is not None and not (isinstance(v, str) and ARG_RE.match(v)):
            return 400, {"error": "modelo o razonamiento no válidos"}
    args = (["--model", model] if model else []) + (["--thinking", thinking] if thinking else [])
    return launch(machine, cwd, args)


def open_session(sid):
    """Continúa una conversación guardada en Herdr; si ya está publicada, devuelve su host."""
    path = session_path(sid)
    if not path or not HERDR:
        return 404, {"error": "conversación no encontrada"}
    for h in fetch(HERDR, True)["hosts"]:
        if h["sessionId"] == sid:
            watch(HERDR, h["instanceId"])
            return 200, {"host": h}
    with AGENTS.lock:
        a = AGENTS.by_id.get(sid)
    if a and a.alive:
        if a.busy or a.pending_ui:
            return 409, {"error": "omp está trabajando en esta conversación desde el móvil; espera a que termine."}
        a.stop()  # un solo proceso por fichero: el RPC del móvil cede el sitio a Herdr
        end = time.monotonic() + 10
        while a.alive and time.monotonic() < end:
            time.sleep(0.2)
    if os.path.realpath(path) in externally_open():
        return 409, {"error": "Está abierta en un terminal que no la comparte; continúala allí."}
    cwd = header(path).get("cwd") or ""
    if not os.path.isdir(cwd):
        cwd = os.path.expanduser("~")
    return launch(HERDR, cwd, ["--resume", path])


def command_live(machine, iid, body):
    text = body.get("text")
    if not isinstance(text, str) or not CMD_RE.match(text):
        return 400, {"error": "comando no permitido"}
    with LOCK:
        name = OWNED.get((machine, iid), "")
    if not name.startswith("hc:"):
        return 403, {"error": "solo en sesiones que el móvil abrió en Herdr"}
    r = run(machine, hc_argv(machine, "send", name[3:], text), 20)
    if r.returncode:
        return 502, {"error": (r.stderr or r.stdout).strip()[-200:] or "Herdr no aceptó el comando"}
    return 204, None


_models = [0.0, None]


def models():
    if _models[1] is None or time.monotonic() - _models[0] > 600:
        r = subprocess.run([OMP, "models", "--kind", "chat", "--json"], capture_output=True, text=True, timeout=30,
                           stdin=subprocess.DEVNULL)
        _models[:] = [time.monotonic(), [{"provider": m["provider"], "id": m["id"], "name": m.get("name") or m["id"]}
                                         for m in json.loads(r.stdout)["models"]]]
    return _models[1]


def close_live(machine, iid):
    with LOCK:
        name = OWNED.pop((machine, iid), None)
        if name:
            save_owned()
        WATCH.pop((machine, iid), None)
        _live.pop(machine, None)
    if not name:
        return 403, {"error": "esa sesión no la abrió la pasarela"}
    kill_terminal(machine, name)
    return 204, None


def get_live(parts):
    if parts == ["api", "live"]:
        return 200, {"machines": live()}
    if len(parts) == 4 and parts[1] == "machines" and parts[3] == "dirs":
        if parts[2] not in MACHINES:
            return 404, {"error": "máquina desconocida"}
        return 200, {"dirs": recent_dirs(parts[2])}
    return 404, {"error": "ruta desconocida"}


def post_live(parts, body):
    if parts == ["api", "presence"]:
        key = body.get("key")
        if not isinstance(key, str) or not key:
            return 400, {"error": "falta key"}
        PRESENCE[key] = time.monotonic()
        return 204, None
    if len(parts) < 4 or parts[1] != "live" or parts[2] not in MACHINES:
        return 404, {"error": "ruta desconocida"}
    machine = parts[2]
    if len(parts) == 4 and parts[3] == "spawn":
        return spawn_live(machine, body)
    if len(parts) == 5 and ID_RE.match(parts[3]):
        if parts[4] == "link":
            return link_live(machine, parts[3], body)
        if parts[4] == "close":
            return close_live(machine, parts[3])
        if parts[4] == "command":
            return command_live(machine, parts[3], body)
    return 404, {"error": "ruta desconocida"}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def _reply(self, code, obj):
        if obj is not None:
            return self._json(code, obj)
        self.send_response(code)
        self.send_header("Content-Length", "0")
        self.end_headers()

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
                return self._json(200, {"sessions": list_sessions(), "herdr": HERDR})
            if parts == ["api", "models"]:
                return self._json(200, {"models": models()})
            if len(parts) == 4 and parts[:2] == ["api", "sessions"] and parts[3] == "events":
                a = self._agent(parts[2])
                if a:
                    self._events(a)
                return
            if len(parts) == 4 and parts[:2] == ["api", "sessions"] and parts[3] == "entries":
                path = session_path(parts[2])
                if not path:
                    return self._json(404, {"error": "sesión desconocida"})
                return self._json(200, {"entries": tail_entries(path)})
            if parts == ["api", "artifacts"]:
                return self._json(200, {"artifacts": list_artifacts()})
            if parts == ["api", "artifacts", "content"]:
                q = parse_qs(self.path.partition("?")[2])
                return self._reply(*artifact_content(q.get("session", [""])[0], q.get("path", [""])[0]))
            if parts[:2] in (["api", "live"], ["api", "machines"]):
                return self._reply(*get_live(parts))
            self._json(404, {"error": "ruta desconocida"})
        except Exception as e:
            self._json(500, {"error": str(e)})

    def do_POST(self):
        if not self._auth():
            return
        parts = self.path.split("?")[0].strip("/").split("/")
        try:
            body = self._body()
            if parts[:2] in (["api", "live"], ["api", "presence"]):
                return self._reply(*post_live(parts, body))
            if parts == ["api", "sessions"]:
                cwd = os.path.expanduser(body.get("cwd") or "~")
                if not os.path.isdir(cwd):
                    return self._json(400, {"error": f"no existe la carpeta {cwd}"})
                return self._json(200, {"id": AGENTS.new(cwd).session_id})
            if len(parts) == 4 and parts[:2] == ["api", "sessions"]:
                if parts[3] == "open":
                    return self._reply(*open_session(parts[2]))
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
    threading.Thread(target=watch_loop, daemon=True).start()
    srv = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    srv.daemon_threads = True
    print(f"omp-movil escuchando en :{PORT}", flush=True)
    srv.serve_forever()
