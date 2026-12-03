"""Harbor Chat - a phone-friendly window onto DeepAI Code.

Two data paths, both taken from the app itself rather than guessed:

READ   ~/.deepai-code/userdata/statev2.sqlite, table orchestration_events: one row per
       event (thread id, type, timestamp, JSON payload) for every thread. That is the log
       the desktop UI never shows you, and it survives the phone being asleep.

WRITE  the app's own orchestration protocol over its websocket, as the bundled server
       implements it:
         1. POST /api/auth/browser-session {credential}  -> session cookie
            `credential` is a one-time pairing token; the app mints them into the
            auth_pairing_links table, so the bridge writes one itself (10 min TTL) and
            exchanges it. No desktop secret, no token scraping.
         2. POST /api/auth/websocket-ticket              -> short-lived ws ticket
         3. WS /ws?orchestrationProtocol=2&wsTicket=...  -> JSON-RPC frames:
            {"_tag":"Request","id":..,"tag":"orchestration.dispatchCommand",
             "headers":[],"payload":{...}}  and every command carries a dispatchMode
            ({"type":"start_immediately"} to run now, {"type":"queue_after_active"} to
            wait behind a running turn).

    python bridge.py            # http://<tailscale-ip>:8787
"""
from __future__ import annotations

import base64
import datetime as dt
import http.cookiejar
import json
import os
import secrets
import socket
import sqlite3
import struct
import threading
import time
import urllib.error
import urllib.request
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import urllib.parse
from urllib.parse import urlparse, parse_qs

HOME = os.path.expanduser("~")
USERDATA = os.path.join(HOME, ".deepai-code", "userdata")
DB = os.path.join(USERDATA, "statev2.sqlite")
RUNTIME = os.path.join(USERDATA, "server-runtime.json")
PORT = int(os.environ.get("HARBOR_CHAT_PORT", "8787"))
HERE = os.path.dirname(os.path.abspath(__file__))

TAG_DISPATCH = "orchestration.dispatchCommand"
_lock = threading.Lock()
_session = {"opener": None, "expires": 0.0}


# --------------------------------------------------------------------------- plumbing
def db():
    conn = sqlite3.connect(f"file:{DB}?mode=ro", uri=True, timeout=5)
    conn.row_factory = sqlite3.Row
    return conn


def rw_db():
    conn = sqlite3.connect(DB, timeout=10)
    conn.row_factory = sqlite3.Row
    return conn


def upstream() -> tuple[str, int]:
    try:
        cfg = json.load(open(RUNTIME))
        return cfg.get("host", "127.0.0.1"), int(cfg.get("port", 3773))
    except Exception:
        return "127.0.0.1", 3773


def base_url() -> str:
    host, port = upstream()
    return f"http://{host}:{port}"

CONFIG = os.path.join(HERE, "harbor-chat.json")
# set HARBOR_TOKEN on a machine to require it; the hub then needs the same value per source
INBOUND_TOKEN = os.environ.get("HARBOR_TOKEN", "").strip()
_remote_cache = {}


def sources():
    """Local bridge plus any other machines running this bridge (see harbor-chat.json)."""
    cfg = {"sources": []}
    try:
        cfg = json.load(open(CONFIG))
    except Exception:
        pass
    out = [{"id": "local", "name": cfg.get("name") or socket.gethostname(), "url": None}]
    for src in cfg.get("sources", []):
        if src.get("url"):
            out.append({"id": src["id"], "name": src.get("name", src["id"]),
                        "url": src["url"].rstrip("/"), "token": src.get("token") or ""})
    return out


def split_ns(ns_id: str):
    if ":" in ns_id:
        src, _, tid = ns_id.partition(":")
        return src, tid
    return "local", ns_id


def remote_json(src, path, timeout=2.5):
    """GET a sibling bridge. Cached briefly so a phone poll doesn't hammer the tailnet."""
    key = (src["id"], path)
    hit = _remote_cache.get(key)
    if hit and time.time() - hit[0] < 8:
        return hit[1]
    url = src["url"] + path
    headers = {}
    token = src.get("token") or ""
    if token:
        headers = {"Authorization": f"Bearer {token}", "X-Harbor-Token": token}
        url += ("&" if "?" in url else "?") + "token=" + urllib.parse.quote(token)
    try:
        req = urllib.request.Request(url, headers=headers)
        with urllib.request.urlopen(req, timeout=timeout) as r:
            data = json.loads(r.read())
    except Exception:
        data = None
    _remote_cache[key] = (time.time(), data)
    return data


def iso(d: dt.datetime) -> str:
    return d.strftime("%Y-%m-%dT%H:%M:%S.") + f"{d.microsecond // 1000:03d}Z"


# --------------------------------------------------------------------------- read path
_cache = {"at": 0.0, "data": None}


def threads(force: bool = False):
    """Thread list, cached for 20 s - the store holds 300k+ events and the phone polls."""
    with _lock:
        if not force and _cache["data"] and time.time() - _cache["at"] < 20:
            return _cache["data"]
    out = []
    with db() as c:
        base = c.execute("""
            select stream_id, count(*) as events,
                   min(occurred_at) as first_at, max(occurred_at) as last_at
            from orchestration_events
            where aggregate_kind = 'thread'
            group by stream_id
            order by last_at desc
        """).fetchall()
        first, last = {}, {}
        for r in c.execute("""
                select stream_id, payload_json from orchestration_events
                where event_type = 'message.updated'
                order by sequence
        """):
            p = json.loads(r["payload_json"])
            text = (p.get("text") or "").strip().replace("\n", " ")
            if not text:
                continue
            first.setdefault(r["stream_id"], (text, p.get("role")))
            last[r["stream_id"]] = (text, p.get("role"))
        for r in base:
            t, role = first.get(r["stream_id"], (None, None))
            pre, pre_role = last.get(r["stream_id"], (None, None))
            out.append({"id": r["stream_id"], "events": r["events"], "lastAt": r["last_at"],
                        "firstAt": r["first_at"], "title": (t or r["stream_id"])[:70],
                        "preview": (pre or "")[:110], "lastRole": pre_role or role})
    for t in out:
        t["id"] = "local:" + t["id"]
        t["source"] = "local"
        t["sourceName"] = sources()[0]["name"]

    merged = list(out)
    for src in sources()[1:]:
        data = remote_json(src, "/api/threads")
        if not data:
            continue
        for t in data.get("threads", []):
            tid = t["id"]
            if ":" in tid:
                prefix, _, rest = tid.partition(":")
                if prefix == src["id"]:
                    continue                     # that bridge already lists our threads
                if prefix == "local":
                    tid = rest                   # its own local threads, re-prefixed below
            t["id"] = f"{src['id']}:{tid}"
            t["source"] = src["id"]
            t["sourceName"] = src["name"]
            merged.append(t)
    merged.sort(key=lambda t: t.get("lastAt") or "", reverse=True)

    with _lock:
        _cache.update(at=time.time(), data=merged)
    return merged


KINDS_SQL = {
    # what a phone actually wants: messages, turn outcomes, checkpoints, errors
    "msg": ("message.updated", "checkpoint.captured", "run.updated", "run-attempt.updated",
            "thread.auto-settle", "thread.stop", "runtime-request.updated",
            "thread.title.regeneration.complete", "thread.metadata.update",
            "context-handoff.created", "context-transfer.created"),
}

KEEP = ("text", "role", "streaming", "status", "state", "title", "error", "message",
        "summary", "kind", "tone", "name", "command", "nodeId", "runId", "reason")


def slim(obj):
    """Payloads are whole domain objects; keep what a phone needs to show."""
    if not isinstance(obj, dict):
        return obj
    out = {}
    for k in KEEP:
        if k in obj and obj[k] not in (None, "", [], {}):
            v = obj[k]
            out[k] = v[:400] if isinstance(v, str) else v
    if not out:
        out = {k: v for k, v in list(obj.items())[:4] if not isinstance(v, (dict, list))}
    return out


def events(thread_id: str, after: int, limit: int = 300, kinds: str = "msg"):
    src_id, tid = split_ns(thread_id)
    if src_id != "local":
        src = next((x for x in sources() if x["id"] == src_id), None)
        data = remote_json(src, f"/api/threads/{tid}/events?after={after}&kinds={kinds}", timeout=4) if src else None
        return (data or {}).get("events", [])
    keep = KINDS_SQL.get(kinds)
    where = "stream_id=? and sequence>? and aggregate_kind='thread'"
    args = [tid, after]
    if keep:
        where += " and event_type in (" + ",".join("?" * len(keep)) + ")"
        args += list(keep)
    # first load (after=0) wants the newest page; later polls walk forward from the cursor
    order = "desc" if after == 0 else "asc"
    with db() as c:
        rows = c.execute(f"""select sequence, event_type, occurred_at, payload_json
                            from orchestration_events
                            where {where}
                            order by sequence {order} limit ?""",
                         (*args, limit)).fetchall()
        if order == "desc":
            rows = list(reversed(rows))
        return [{"seq": r["sequence"], "type": r["event_type"], "at": r["occurred_at"],
                 "payload": slim(json.loads(r["payload_json"]))} for r in rows]


# --------------------------------------------------------------------------- write path
def http_post(path, body, opener):
    req = urllib.request.Request(base_url() + path, data=json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json"}, method="POST")
    with opener.open(req, timeout=10) as r:
        raw = r.read()
    return json.loads(raw) if raw else {}


def ensure_session(force: bool = False):
    """Trade a self-minted pairing token for a session cookie (cached 6 h)."""
    if not force and _session["opener"] and time.time() < _session["expires"]:
        return _session["opener"]

    now = dt.datetime.now(dt.timezone.utc)
    scopes, credential = None, None
    with db() as ro:
        row = ro.execute("""select credential, scopes from auth_pairing_links
                            where label='harbor-bridge' and consumed_at is null
                              and revoked_at is null and expires_at > ?
                            order by created_at desc limit 1""", (iso(now),)).fetchone()
        if row:
            credential, scopes = row["credential"], row["scopes"]
        else:
            any_row = ro.execute("""select scopes from auth_pairing_links
                                    order by created_at desc limit 1""").fetchone()
            scopes = any_row["scopes"] if any_row else "[]"

    if not credential:
        credential = secrets.token_hex(4).upper()
        conn = rw_db()
        try:
            conn.execute("""insert into auth_pairing_links
                            (id, credential, method, scopes, subject, label,
                             proof_key_thumbprint, created_at, expires_at)
                            values (?,?,?,?,?,?,?,?,?)""",
                         (str(uuid.uuid4()), credential, "one-time-token", scopes,
                          "one-time-token", "harbor-bridge", None, iso(now),
                          iso(now + dt.timedelta(minutes=10))))
            conn.commit()
        finally:
            conn.close()

    jar = http.cookiejar.CookieJar()
    opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(jar))
    res = http_post("/api/auth/browser-session", {"credential": credential}, opener)
    if not res.get("authenticated"):
        raise RuntimeError(f"pairing exchange failed: {res}")
    _session.update(opener=opener, expires=time.time() + 6 * 3600)
    return opener


class WsClient:
    """Just enough websocket: one handshake, JSON text frames, read until this reply."""

    def __init__(self, ticket: str, timeout: float = 10):
        host, port = upstream()
        key = base64.b64encode(os.urandom(16)).decode()
        self.sock = socket.create_connection((host, port), timeout=timeout)
        path = f"/ws?orchestrationProtocol=2&wsTicket={ticket}"
        req = (f"GET {path} HTTP/1.1\r\nHost: {host}:{port}\r\nOrigin: http://{host}:{port}\r\n"
               f"Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {key}\r\n"
               f"Sec-WebSocket-Version: 13\r\n\r\n")
        self.sock.sendall(req.encode())
        buf = b""
        while b"\r\n\r\n" not in buf:
            chunk = self.sock.recv(4096)
            if not chunk:
                raise ConnectionError("handshake closed")
            buf += chunk
        head, _, self.buf = buf.partition(b"\r\n\r\n")
        if b"101" not in head.split(b"\r\n")[0]:
            raise ConnectionError(head.split(b"\r\n")[0].decode(errors="replace"))

    def send(self, obj):
        data = json.dumps(obj).encode()
        mask = os.urandom(4)
        n = len(data)
        header = bytearray([0x81])
        if n < 126:
            header.append(0x80 | n)
        elif n < 65536:
            header.append(0x80 | 126)
            header += struct.pack(">H", n)
        else:
            header.append(0x80 | 127)
            header += struct.pack(">Q", n)
        self.sock.sendall(bytes(header) + mask
                          + bytes(b ^ mask[i % 4] for i, b in enumerate(data)))

    def _fill(self, want):
        while len(self.buf) < want:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise ConnectionError("socket closed")
            self.buf += chunk

    def read_frame(self) -> bytes:
        self._fill(2)
        opcode, masked, length = self.buf[0] & 0x0F, self.buf[1] & 0x80, self.buf[1] & 0x7F
        offset = 2
        if length == 126:
            self._fill(4)
            length = struct.unpack(">H", self.buf[2:4])[0]
            offset = 4
        elif length == 127:
            self._fill(10)
            length = struct.unpack(">Q", self.buf[2:10])[0]
            offset = 10
        if masked:
            self._fill(offset + 4 + length)
            mask = self.buf[offset:offset + 4]
            payload = bytes(b ^ mask[i % 4]
                            for i, b in enumerate(self.buf[offset + 4:offset + 4 + length]))
            offset += 4
        else:
            self._fill(offset + length)
            payload = self.buf[offset:offset + length]
        self.buf = self.buf[offset + length:]
        if opcode == 0x8:
            raise ConnectionError("server closed")
        return payload if opcode in (0x1, 0x2) else b""

    def request(self, tag: str, payload: dict, deadline: float = 20) -> dict:
        req_id = str(uuid.uuid4())
        self.send({"_tag": "Request", "id": req_id, "tag": tag, "headers": [], "payload": payload})
        end = time.time() + deadline
        while time.time() < end:
            self.sock.settimeout(max(0.2, end - time.time()))
            try:
                frame = self.read_frame()
            except socket.timeout:
                break
            if not frame:
                continue
            try:
                msg = json.loads(frame)
            except Exception:
                continue
            if msg.get("_tag") == "Exit" and msg.get("requestId") == req_id:
                return msg
        raise TimeoutError("no reply from the orchestration socket")

    def close(self):
        try:
            self.sock.close()
        except Exception:
            pass


def dispatch(thread_id: str, text: str, mode: str = "start_immediately") -> dict:
    """Send a user message into a thread, on whichever machine owns it."""
    src_id, tid = split_ns(thread_id)
    if src_id != "local":
        src = next((x for x in sources() if x["id"] == src_id), None)
        if not src:
            return {"ok": False, "errors": [f"unknown source {src_id}"]}
        try:
            hdrs = {"Content-Type": "application/json"}
            tok = src.get("token") or ""
            if tok:
                hdrs.update({"Authorization": f"Bearer {tok}", "X-Harbor-Token": tok})
            req = urllib.request.Request(
                src["url"] + "/api/send",
                data=json.dumps({"thread": tid, "text": text, "mode": mode}).encode(),
                headers=hdrs, method="POST")
            with urllib.request.urlopen(req, timeout=25) as r:
                return json.loads(r.read() or b"{}")
        except Exception as e:  # noqa: BLE001
            return {"ok": False, "errors": [f"{src['name']} unreachable: {e}"]}

    thread_id = tid
    try:
        opener = ensure_session()
        ticket = http_post("/api/auth/websocket-ticket", {}, opener)["ticket"]
        ws = WsClient(ticket)
        try:
            reply = ws.request(TAG_DISPATCH, {
                "type": "message.dispatch",
                "commandId": str(uuid.uuid4()),
                "threadId": thread_id,
                "messageId": str(uuid.uuid4()),
                "createdBy": "user",
                "creationSource": "mobile",
                "text": text,
                "attachments": [],
                "dispatchMode": {"type": mode},
            })
        finally:
            ws.close()
    except urllib.error.HTTPError as e:
        body = e.read()[:200].decode("utf-8", "replace")
        if e.code == 401:
            ensure_session(force=True)
        return {"ok": False, "errors": [f"{e.code} {e.reason}", body]}
    except Exception as e:  # noqa: BLE001
        return {"ok": False, "errors": [str(e)]}

    exit_ = reply.get("exit", {})
    if exit_.get("_tag") == "Success":
        return {"ok": True, "sequence": (exit_.get("value") or {}).get("sequence")}
    return {"ok": False, "errors": [json.dumps(exit_.get("cause", exit_))[:400]]}


# --------------------------------------------------------------------------- http
class Handler(BaseHTTPRequestHandler):
    server_version = "HarborChat/1.0"

    def log_message(self, *a):
        pass

    def _authorised(self) -> bool:
        if not INBOUND_TOKEN:
            return True
        given = (self.headers.get("X-Harbor-Token") or "").strip()
        auth = (self.headers.get("Authorization") or "").strip()
        if auth.lower().startswith("bearer "):
            given = given or auth[7:].strip()
        if not given:
            q = parse_qs(urlparse(self.path).query)
            given = (q.get("token", [""])[0] or "").strip()
        return given == INBOUND_TOKEN

    def _json(self, obj, code=200):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if not self._authorised():
            self._json({"error": "unauthorised"}, 401)
            return
        u = urlparse(self.path)
        q = parse_qs(u.query)
        try:
            if u.path in ("/", "/index.html"):
                body = open(os.path.join(HERE, "app.html"), "rb").read()
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Cache-Control", "no-store")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            elif u.path == "/api/threads":
                self._json({"threads": threads(), "upstream": upstream(), "now": time.time()})
            elif u.path.startswith("/api/threads/") and u.path.endswith("/events"):
                tid = u.path.split("/")[3]
                after = int(q.get("after", ["0"])[0])
                kinds = q.get("kinds", ["msg"])[0]
                self._json({"thread": tid, "events": events(tid, after, kinds=kinds)})
            elif u.path == "/api/sources":
                seen = []
                for src in sources():
                    reachable = True if src["id"] == "local" else remote_json(src, "/api/ping") is not None
                    seen.append({**src, "reachable": reachable})
                self._json({"sources": seen})
            elif u.path == "/api/ping":
                cached = _cache["data"]
                self._json({"ok": True, "threads": len(cached) if cached else -1,
                            "upstream": upstream(), "version": 2})
            else:
                self._json({"error": "not found"}, 404)
        except BrokenPipeError:
            pass
        except Exception as e:  # noqa: BLE001
            self._json({"error": str(e)}, 500)

    def do_POST(self):
        if not self._authorised():
            self._json({"error": "unauthorised"}, 401)
            return
        u = urlparse(self.path)
        n = int(self.headers.get("Content-Length") or 0)
        try:
            body = json.loads(self.rfile.read(n) or b"{}")
        except Exception:
            body = {}
        try:
            if u.path == "/api/send":
                self._json(dispatch(body["thread"], body["text"], body.get("mode", "start_immediately")))
            elif u.path == "/api/compact":
                self._json(dispatch(body["thread"], body.get("text") or "compact"))
            else:
                self._json({"error": "not found"}, 404)
        except KeyError as e:
            self._json({"error": f"missing {e}"}, 400)
        except Exception as e:  # noqa: BLE001
            self._json({"error": str(e)}, 500)


def tailscale_ip():
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("100.100.100.100", 80))
        ip = s.getsockname()[0]
        s.close()
        if ip.startswith("100."):
            return ip
    except Exception:
        pass
    return None


if __name__ == "__main__":
    srv = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    ip = tailscale_ip() or "<this-pc-ip>"
    print(f"Harbor Chat bridge on http://{ip}:{PORT}  (upstream {upstream()[0]}:{upstream()[1]})")
    print(f"threads visible: {len(threads(force=True))}")
    try:
        ensure_session()
        print("session: pairing exchange ok - send/compact live")
    except Exception as e:  # noqa: BLE001
        print(f"session: FAILED ({e}) - read path still works")
    srv.serve_forever()
