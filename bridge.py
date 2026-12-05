"""Harbor Chat v2.0 — Unified DeepAI Code + Google Antigravity Desktop Bridge.

Serves:
  1. DeepAI Code threads from ~/.deepai-code/userdata/statev2.sqlite (incremental O(1) index,
     <1ms response even on multi-GB SQLite databases) + WebSocket orchestration dispatch.
  2. Google Antigravity Desktop conversations from ~/.gemini/antigravity/brain/<id>/...
     + live dispatch & new conversation creation via language_server.exe agentapi.
  3. Sibling Harbor bridges configured in harbor-chat.json (polled asynchronously).
  4. Shared secret / HMAC Bearer token verification synced with TrueNAS Harbor Hub.
"""
from __future__ import annotations

import base64
import datetime as dt
import hashlib
import hmac
import http.cookiejar
import json
import os
import re
import secrets
import socket
import sqlite3
import struct
import subprocess
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, unquote, urlparse

HOME = os.path.expanduser("~")
USERDATA = os.path.join(HOME, ".deepai-code", "userdata")
DB = os.path.join(USERDATA, "statev2.sqlite")
RUNTIME = os.path.join(USERDATA, "server-runtime.json")

AGY_BRAIN = os.path.join(HOME, ".gemini", "antigravity", "brain")
HARBOR_UPLOADS_DIR = os.path.join(HOME, ".gemini", "antigravity", "scratch", "harbor_uploads")
os.makedirs(HARBOR_UPLOADS_DIR, exist_ok=True)
AGY_LANG_SERVER = os.path.join(
    os.environ.get("LOCALAPPDATA", os.path.join(HOME, "AppData", "Local")),
    "Programs", "antigravity", "resources", "bin",
    "language_server.exe" if os.name == "nt" else "language_server",
)

SECRET_CONFIG = os.path.join(HOME, ".harbor-bridge-secret.json")
PORT = int(os.environ.get("HARBOR_CHAT_PORT", "8787"))
HERE = os.path.dirname(os.path.abspath(__file__))
CONFIG = os.path.join(HERE, "harbor-chat.json")

TAG_DISPATCH = "orchestration.dispatchCommand"
_lock = threading.Lock()
_session = {"opener": None, "expires": 0.0}


# --------------------------------------------------------------------------- auth helpers
def _load_secret_cfg() -> dict:
    try:
        if os.path.exists(SECRET_CONFIG):
            with open(SECRET_CONFIG, "r", encoding="utf-8") as f:
                return json.load(f)
    except Exception:
        pass
    return {}


def verify_bearer_jwt(token: str, jwt_secret: str) -> str | None:
    if not token or not jwt_secret or "." not in token:
        return None
    b64_part, _, sig_hex = token.partition(".")
    expected = hmac.new(jwt_secret.encode("utf-8"), b64_part.encode("ascii"), hashlib.sha256).hexdigest()
    if not hmac.compare_digest(sig_hex, expected):
        return None
    try:
        pad = "=" * (-len(b64_part) % 4)
        payload = json.loads(base64.urlsafe_b64decode(b64_part + pad).decode("utf-8"))
        if payload.get("exp", 0) < time.time():
            return None
        return str(payload.get("u") or "")
    except Exception:
        return None


def is_request_authorised(headers, query_str: str) -> bool:
    sec = _load_secret_cfg()
    env_tok = os.environ.get("HARBOR_TOKEN", "").strip()
    bridge_secret = (sec.get("bridgeSecret") or env_tok or "").strip()
    jwt_secret = (sec.get("jwtSecret") or "").strip()

    if not bridge_secret and not jwt_secret:
        return True

    given = (headers.get("X-Harbor-Token") or "").strip()
    auth = (headers.get("Authorization") or "").strip()
    bearer = auth[7:].strip() if auth.lower().startswith("bearer ") else ""
    if not given and not bearer:
        q = parse_qs(query_str)
        qtok = (q.get("token", [""])[0] or "").strip()
        given = qtok
        bearer = qtok

    if bridge_secret and given and hmac.compare_digest(given, bridge_secret):
        return True
    if bridge_secret and bearer and hmac.compare_digest(bearer, bridge_secret):
        return True
    if jwt_secret and bearer and verify_bearer_jwt(bearer, jwt_secret):
        return True
    return False


# --------------------------------------------------------------------------- DeepAI SQLite (Incremental O(1))
def db():
    conn = sqlite3.connect(f"file:{DB}?mode=ro", uri=True, timeout=6)
    conn.row_factory = sqlite3.Row
    return conn


def rw_db():
    conn = sqlite3.connect(DB, timeout=10)
    conn.row_factory = sqlite3.Row
    return conn


def upstream() -> tuple[str, int]:
    try:
        with open(RUNTIME, "r", encoding="utf-8") as f:
            cfg = json.load(f)
        return cfg.get("host", "127.0.0.1"), int(cfg.get("port", 3773))
    except Exception:
        return "127.0.0.1", 3773


def base_url() -> str:
    host, port = upstream()
    return f"http://{host}:{port}"


def iso(d: dt.datetime) -> str:
    return d.strftime("%Y-%m-%dT%H:%M:%S.") + f"{d.microsecond // 1000:03d}Z"


_deepai_index: dict[str, dict] = {}
_deepai_cursor_seq: int = 0
_deepai_seeded: bool = False


def _seed_deepai_index():
    global _deepai_cursor_seq, _deepai_seeded
    if not os.path.exists(DB):
        _deepai_seeded = True
        return
    try:
        with db() as c:
            max_row = c.execute("SELECT COALESCE(MAX(sequence), 0) AS m FROM orchestration_events").fetchone()
            high_seq = int(max_row["m"]) if max_row else 0

            titles: dict[str, str] = {}
            for r in c.execute(
                "SELECT stream_id, payload_json FROM orchestration_events "
                "WHERE aggregate_kind='thread' AND stream_version=0"
            ):
                try:
                    p = json.loads(r["payload_json"])
                    t = (p.get("title") or "").strip().replace("\n", " ")
                    if t:
                        titles[r["stream_id"]] = t[:80]
                except Exception:
                    pass

            stats = c.execute(
                "SELECT stream_id, COUNT(*) AS events, MIN(occurred_at) AS first_at, MAX(occurred_at) AS last_at "
                "FROM orchestration_events WHERE aggregate_kind='thread' GROUP BY stream_id"
            ).fetchall()

            built: dict[str, dict] = {}
            for st in stats:
                sid = st["stream_id"]
                preview = ""
                last_role = None
                first_user_title = titles.get(sid)
                recent = c.execute(
                    "SELECT event_type, payload_json FROM orchestration_events "
                    "WHERE aggregate_kind='thread' AND stream_id=? ORDER BY sequence DESC LIMIT 18",
                    (sid,),
                ).fetchall()
                for rr in recent:
                    if rr["event_type"] == "message.updated":
                        try:
                            mp = json.loads(rr["payload_json"])
                            txt = (mp.get("text") or "").strip().replace("\n", " ")
                            if txt:
                                preview = txt[:120]
                                last_role = mp.get("role")
                                break
                        except Exception:
                            pass
                if not first_user_title:
                    early = c.execute(
                        "SELECT event_type, payload_json FROM orchestration_events "
                        "WHERE aggregate_kind='thread' AND stream_id=? ORDER BY sequence ASC LIMIT 12",
                        (sid,),
                    ).fetchall()
                    for er in early:
                        if er["event_type"] == "message.updated":
                            try:
                                mp = json.loads(er["payload_json"])
                                txt = (mp.get("text") or "").strip().replace("\n", " ")
                                if txt:
                                    first_user_title = txt[:80]
                                    break
                            except Exception:
                                pass
                built[sid] = {
                    "raw_id": sid,
                    "events": int(st["events"]),
                    "firstAt": st["first_at"],
                    "lastAt": st["last_at"],
                    "title": (first_user_title or sid)[:80],
                    "preview": preview,
                    "lastRole": last_role,
                }
        with _lock:
            _deepai_index.clear()
            _deepai_index.update(built)
            _deepai_cursor_seq = high_seq
            _deepai_seeded = True
    except Exception:
        _deepai_seeded = True


def _tail_deepai_index():
    global _deepai_cursor_seq
    if not os.path.exists(DB):
        return
    if not _deepai_seeded:
        _seed_deepai_index()
        return
    try:
        with db() as c:
            rows = c.execute(
                "SELECT sequence, aggregate_kind, stream_id, event_type, occurred_at, payload_json "
                "FROM orchestration_events WHERE sequence > ? ORDER BY sequence ASC LIMIT 4000",
                (_deepai_cursor_seq,),
            ).fetchall()
        if not rows:
            return
        with _lock:
            for r in rows:
                _deepai_cursor_seq = max(_deepai_cursor_seq, int(r["sequence"]))
                if r["aggregate_kind"] != "thread":
                    continue
                sid = r["stream_id"]
                item = _deepai_index.get(sid)
                if not item:
                    item = {
                        "raw_id": sid,
                        "events": 0,
                        "firstAt": r["occurred_at"],
                        "lastAt": r["occurred_at"],
                        "title": sid[:80],
                        "preview": "",
                        "lastRole": None,
                    }
                    _deepai_index[sid] = item
                item["events"] += 1
                item["lastAt"] = r["occurred_at"]
                etype = r["event_type"]
                if etype in ("thread.created", "thread.metadata-updated", "thread.title.regeneration.complete"):
                    try:
                        p = json.loads(r["payload_json"])
                        t = (p.get("title") or "").strip().replace("\n", " ")
                        if t:
                            item["title"] = t[:80]
                    except Exception:
                        pass
                elif etype == "message.updated":
                    try:
                        p = json.loads(r["payload_json"])
                        txt = (p.get("text") or "").strip().replace("\n", " ")
                        if txt:
                            item["preview"] = txt[:120]
                            item["lastRole"] = p.get("role")
                            if item["title"] == sid[:80]:
                                item["title"] = txt[:80]
                    except Exception:
                        pass
    except Exception:
        pass


# --------------------------------------------------------------------------- Antigravity Desktop Integration
_agy_meta_cache: dict[str, bool] = {}  # conv_id -> is_root_conversation
_agy_file_cache: dict[str, tuple[float, int, dict]] = {}  # conv_id -> (mtime, size, summary_dict)
_USER_REQ_RE = re.compile(r"<USER_REQUEST>\s*(.*?)\s*</USER_REQUEST>", re.DOTALL)
_AGY_MSG_RE = re.compile(
    r"\[Message\]\s+[^\n]*?\bsender=([^\s/]+)\s+[^\n]*?\bcontent=(.*?)\s*</SYSTEM_MESSAGE>",
    re.DOTALL,
)
_UUID_RE = re.compile(r"\b([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\b", re.IGNORECASE)
_HARBOR_ATT_RE = re.compile(
    r"\[Harbor Attachment:\s*([^|\]]+?)\s*\(([^,)]+),\s*([^)]+)\)\s*\|\s*id=([A-Za-z0-9_-]+)\s*\|\s*path=[^\]]+\]"
)


def _extract_harbor_attachments(text: str) -> tuple[str, list[dict]]:
    if not text or "[Harbor Attachment:" not in text:
        return text, []
    atts: list[dict] = []
    for m in _HARBOR_ATT_RE.finditer(text):
        atts.append({
            "name": m.group(1).strip(),
            "mimeType": m.group(2).strip(),
            "sizeLabel": m.group(3).strip(),
            "id": m.group(4).strip(),
        })
    cleaned = _HARBOR_ATT_RE.sub("", text).strip()
    return cleaned, atts


def _save_incoming_attachments(raw_atts: list | None, conv_id: str = "") -> tuple[str, list[dict]]:
    if not raw_atts or not isinstance(raw_atts, list):
        return "", []
    lines: list[str] = []
    saved_meta: list[dict] = []
    for item in raw_atts[:8]:
        if not isinstance(item, dict):
            continue
        b64 = str(item.get("dataBase64") or "").strip()
        if not b64:
            continue
        try:
            raw_bytes = base64.b64decode(b64)
        except Exception:
            continue
        orig_name = os.path.basename(str(item.get("name") or "attachment.bin")).strip()
        safe_name = re.sub(r"[^A-Za-z0-9._-]", "_", orig_name)[:80] or "attachment.bin"
        mime = str(item.get("mimeType") or "application/octet-stream").strip()
        att_id = re.sub(r"[^A-Za-z0-9_-]", "", str(item.get("id") or ""))[:40] or uuid.uuid4().hex[:16]

        global_path = os.path.join(HARBOR_UPLOADS_DIR, f"{att_id}__{safe_name}")
        with open(global_path, "wb") as f:
            f.write(raw_bytes)
        with open(global_path + ".meta.json", "w", encoding="utf-8") as mf:
            json.dump({"id": att_id, "name": orig_name, "mimeType": mime, "size": len(raw_bytes)}, mf)

        target_path = global_path
        if conv_id and _UUID_RE.fullmatch(conv_id):
            conv_up_dir = os.path.join(AGY_BRAIN, conv_id, ".harbor_uploads")
            try:
                os.makedirs(conv_up_dir, exist_ok=True)
                target_path = os.path.join(conv_up_dir, f"{att_id}__{safe_name}")
                with open(target_path, "wb") as cf:
                    cf.write(raw_bytes)
            except Exception:
                target_path = global_path

        posix_path = target_path.replace("\\", "/")
        kb = max(1, len(raw_bytes) // 1024)
        lines.append(
            f"[Harbor Attachment: {orig_name} ({mime}, {kb} KB) | id={att_id} | path={posix_path} — use read_file to view/inspect this attached file]"
        )
        saved_meta.append({"id": att_id, "name": orig_name, "mimeType": mime, "path": posix_path})
    return ("\n".join(lines), saved_meta)


def _find_upload_file(att_id: str) -> tuple[str | None, str]:
    clean_id = re.sub(r"[^A-Za-z0-9_-]", "", att_id)[:40]
    if not clean_id or not os.path.isdir(HARBOR_UPLOADS_DIR):
        return None, "application/octet-stream"
    prefix = clean_id + "__"
    for fn in os.listdir(HARBOR_UPLOADS_DIR):
        if fn.startswith(prefix) and not fn.endswith(".meta.json"):
            full = os.path.join(HARBOR_UPLOADS_DIR, fn)
            mime = "application/octet-stream"
            meta_p = full + ".meta.json"
            if os.path.isfile(meta_p):
                try:
                    mime = json.load(open(meta_p, "r", encoding="utf-8")).get("mimeType") or mime
                except Exception:
                    pass
            return full, mime
    return None, "application/octet-stream"


def _clean_agy_user_text(raw: str) -> str:
    if not raw:
        return ""
    if "<SYSTEM_MESSAGE>" in raw and "<USER_REQUEST>" not in raw:
        m_msg = _AGY_MSG_RE.search(raw)
        if m_msg:
            return m_msg.group(2).strip()
        return ""
    m = _USER_REQ_RE.search(raw)
    if m:
        return m.group(1).strip()
    if "<CONTEXT_SUMMARY>" in raw:
        after = raw.split("</CONTEXT_SUMMARY>")[-1].strip()
        m2 = _USER_REQ_RE.search(after)
        if m2:
            return m2.group(1).strip()
        return after
    cleaned = re.sub(r"<ADDITIONAL_METADATA>.*?</ADDITIONAL_METADATA>", "", raw, flags=re.DOTALL)
    return cleaned.strip()


def _is_agy_root_conversation(conv_id: str, first_line_raw: str) -> bool:
    if conv_id in _agy_meta_cache:
        return _agy_meta_cache[conv_id]
    # Fast check: subagents start with a SYSTEM_MESSAGE step at step 0/1 unless root
    if os.path.exists(AGY_LANG_SERVER):
        try:
            kw = {"creationflags": 0x08000000} if os.name == "nt" else {}
            r = subprocess.run(
                [AGY_LANG_SERVER, "agentapi", "get-conversation-metadata", conv_id],
                capture_output=True, text=True, timeout=3, **kw,
            )
            if r.returncode == 0 and r.stdout.strip():
                meta = (
                    json.loads(r.stdout)
                    .get("response", {})
                    .get("conversationMetadata", {})
                    .get("metadata", {})
                )
                parent_id = meta.get("parentConversationId") or ""
                is_root = parent_id == "" and meta.get("subagentSpec") is None
                _agy_meta_cache[conv_id] = is_root
                return is_root
        except Exception:
            pass
    try:
        obj = json.loads(first_line_raw)
        is_root = obj.get("type") == "USER_INPUT" and "<USER_REQUEST>" in str(obj.get("content", ""))
    except Exception:
        is_root = False
    _agy_meta_cache[conv_id] = is_root
    return is_root


def _scan_agy_threads() -> list[dict]:
    if not os.path.isdir(AGY_BRAIN):
        return []
    host_label = sources()[0]["name"]
    out = []
    for cid in os.listdir(AGY_BRAIN):
        if not _UUID_RE.fullmatch(cid):
            continue
        tf = os.path.join(AGY_BRAIN, cid, ".system_generated", "logs", "transcript.jsonl")
        if not os.path.isfile(tf):
            continue
        try:
            st = os.stat(tf)
        except OSError:
            continue
        cached = _agy_file_cache.get(cid)
        if cached and cached[0] == st.st_mtime and cached[1] == st.st_size:
            if cached[2]:
                out.append(dict(cached[2]))
            continue

        try:
            with open(tf, "rb") as f:
                first_raw = f.readline().decode("utf-8", errors="replace")
                if not _is_agy_root_conversation(cid, first_raw):
                    _agy_file_cache[cid] = (st.st_mtime, st.st_size, {})
                    continue
                # Read head (first 16KB) for title +firstAt, and tail (last 128KB) for lastAt + preview + step_index
                f.seek(0)
                head_chunk = f.read(32768).decode("utf-8", errors="replace")
                tail_offset = max(0, st.st_size - 196608)
                f.seek(tail_offset)
                tail_chunk = f.read().decode("utf-8", errors="replace")
        except Exception:
            continue

        title = ""
        first_at = None
        for line in head_chunk.splitlines():
            line = line.strip()
            if not line:
                continue
            try:
                obj = json.loads(line)
            except Exception:
                continue
            if not first_at and obj.get("created_at"):
                first_at = obj["created_at"]
            if obj.get("type") == "USER_INPUT":
                txt = _clean_agy_user_text(str(obj.get("content") or ""))
                if txt:
                    title = txt.replace("\n", " ")[:80]
                    break

        last_at = first_at
        preview = ""
        last_role = None
        step_count = 0
        tail_lines = tail_chunk.splitlines()
        if tail_offset > 0 and tail_lines:
            tail_lines = tail_lines[1:]
        for line in reversed(tail_lines):
            line = line.strip()
            if not line:
                continue
            try:
                obj = json.loads(line)
            except Exception:
                continue
            if step_count == 0:
                step_count = int(obj.get("step_index") or 1)
                last_at = obj.get("created_at") or last_at
            stype = obj.get("type")
            if stype == "PLANNER_RESPONSE":
                c_txt = str(obj.get("content") or "").strip().replace("\n", " ")
                t_calls = obj.get("tool_calls") or []
                if c_txt:
                    preview = c_txt[:120]
                    last_role = "assistant"
                    break
                elif t_calls and not preview:
                    tname = t_calls[0].get("name", "tool") if isinstance(t_calls[0], dict) else "tool"
                    preview = f"[running {tname}…]"
                    last_role = "assistant"
            elif stype in ("USER_INPUT", "SYSTEM_MESSAGE"):
                u_txt = _clean_agy_user_text(str(obj.get("content") or "")).replace("\n", " ")
                if u_txt:
                    preview = u_txt[:120]
                    last_role = "user"
                    break

        if not last_at:
            last_at = dt.datetime.fromtimestamp(st.st_mtime, tz=dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

        summary = {
            "id": f"agy:{cid}",
            "engine": "antigravity",
            "source": "local",
            "sourceName": host_label,
            "events": max(step_count, 1),
            "firstAt": first_at,
            "lastAt": last_at,
            "title": title or f"Antigravity {cid[:8]}",
            "preview": preview,
            "lastRole": last_role,
        }
        _agy_file_cache[cid] = (st.st_mtime, st.st_size, summary)
        out.append(dict(summary))
    return out


_agy_byte_cursor: dict[str, tuple[int, int]] = {}  # conv_id -> (last_seq, byte_offset)


def _parse_agy_step_line(line: str, after: int, kinds: str) -> tuple[int, dict | None]:
    try:
        obj = json.loads(line)
    except Exception:
        return 0, None
    seq = int(obj.get("step_index") or 0)
    if seq <= after:
        return seq, None
    stype = obj.get("type") or "STEP"
    at = obj.get("created_at") or ""

    if stype in ("USER_INPUT", "SYSTEM_MESSAGE"):
        clean = _clean_agy_user_text(str(obj.get("content") or ""))
        if not clean:
            if kinds == "all":
                return seq, {"seq": seq, "type": "system.wakeup", "at": at, "payload": {"status": "wakeup"}}
            return seq, None
        disp_text, atts = _extract_harbor_attachments(clean)
        pl: dict = {"role": "user", "text": disp_text[:4000]}
        if atts:
            pl["harborAttachments"] = atts
        return seq, {"seq": seq, "type": "user.prompt", "at": at, "payload": pl}

    if stype == "PLANNER_RESPONSE":
        content = str(obj.get("content") or "").strip()
        thinking = str(obj.get("thinking") or "").strip()
        raw_tools = obj.get("tool_calls") or []
        tool_summaries = []
        for tc in raw_tools:
            if isinstance(tc, dict):
                tname = tc.get("name") or "tool"
                args = tc.get("args") or tc.get("arguments") or {}
                tsum = ""
                if isinstance(args, dict):
                    tsum = str(args.get("toolSummary") or args.get("Path") or args.get("query") or args.get("CommandLine") or "")[:90]
                tool_summaries.append(f"{tname}({tsum})" if tsum else tname)
        if not content and not tool_summaries and kinds == "msg" and not thinking:
            return seq, None
        payload: dict = {"role": "assistant"}
        if content:
            payload["text"] = content[:6000]
        elif tool_summaries:
            payload["text"] = "⚡ " + " · ".join(tool_summaries)
        if thinking:
            payload["thinking"] = thinking[:1800]
        if tool_summaries and content:
            payload["tools"] = tool_summaries
        ev_type = "tool.call" if (tool_summaries and not content) else "assistant.response"
        return seq, {"seq": seq, "type": ev_type, "at": at, "payload": payload}

    if kinds == "all":
        return seq, {
            "seq": seq,
            "type": stype.lower(),
            "at": at,
            "payload": {"status": str(obj.get("status") or ""), "text": str(obj.get("content") or "")[:500]},
        }
    return seq, None


def agy_events(conv_id: str, after: int, limit: int = 250, kinds: str = "msg") -> list[dict]:
    tf = os.path.join(AGY_BRAIN, conv_id, ".system_generated", "logs", "transcript.jsonl")
    if not os.path.isfile(tf):
        return []
    try:
        st = os.stat(tf)
    except OSError:
        return []

    cursor = _agy_byte_cursor.get(conv_id)
    if after > 0 and cursor is not None:
        cached_seq, cached_off = cursor
        if st.st_size == cached_off and after >= cached_seq:
            return []
        if st.st_size >= cached_off and after >= cached_seq:
            parsed_tail: list[dict] = []
            max_seq = cached_seq
            try:
                with open(tf, "rb") as f:
                    f.seek(cached_off)
                    raw_new = f.read()
                    new_off = cached_off + len(raw_new)
                for raw_ln in raw_new.decode("utf-8", errors="replace").splitlines():
                    raw_ln = raw_ln.strip()
                    if not raw_ln:
                        continue
                    s_idx, ev = _parse_agy_step_line(raw_ln, after, kinds)
                    if s_idx > max_seq:
                        max_seq = s_idx
                    if ev is not None:
                        parsed_tail.append(ev)
                if raw_new.endswith(b"\n"):
                    _agy_byte_cursor[conv_id] = (max_seq, new_off)
                return parsed_tail[:limit]
            except Exception:
                pass

    # Initial load (after == 0) or cache miss: seek to last 2MB so multi-60MB transcripts load in <15ms
    parsed_events: list[dict] = []
    max_seq = 0
    try:
        with open(tf, "rb") as f:
            start_off = max(0, st.st_size - 2_097_152) if after == 0 else 0
            f.seek(start_off)
            chunk = f.read()
            end_off = start_off + len(chunk)
        lines = chunk.decode("utf-8", errors="replace").splitlines()
        if start_off > 0 and lines:
            lines = lines[1:]
        for line in lines:
            line = line.strip()
            if not line:
                continue
            s_idx, ev = _parse_agy_step_line(line, after, kinds)
            if s_idx > max_seq:
                max_seq = s_idx
            if ev is not None:
                parsed_events.append(ev)
        if chunk.endswith(b"\n") and max_seq > 0:
            _agy_byte_cursor[conv_id] = (max_seq, end_off)
    except Exception:
        return []

    if after == 0:
        return parsed_events[-limit:]
    return parsed_events[:limit]


def agy_send(conv_id: str, text: str) -> dict:
    if not os.path.exists(AGY_LANG_SERVER):
        return {"ok": False, "errors": [f"Antigravity language_server not found at {AGY_LANG_SERVER}"]}
    try:
        kw = {"creationflags": 0x08000000} if os.name == "nt" else {}
        r = subprocess.run(
            [AGY_LANG_SERVER, "agentapi", "send-message", "--title=Ross (Harbor iPhone)", conv_id, text],
            capture_output=True, text=True, timeout=20, **kw,
        )
        if r.returncode != 0:
            err = (r.stderr or r.stdout or f"exit {r.returncode}").strip()
            return {"ok": False, "errors": [err[:400]]}
        return {"ok": True}
    except Exception as e:
        return {"ok": False, "errors": [str(e)]}


def agy_new_conversation(text: str, model: str = "pro", title: str = "") -> dict:
    if not os.path.exists(AGY_LANG_SERVER):
        return {"ok": False, "errors": [f"Antigravity language_server not found at {AGY_LANG_SERVER}"]}
    before_dirs = set(os.listdir(AGY_BRAIN)) if os.path.isdir(AGY_BRAIN) else set()
    clean_title = (title or text.strip().splitlines()[0])[:60]
    cmd = [AGY_LANG_SERVER, "agentapi", "new-conversation"]
    if model and model in ("flash_lite", "flash", "pro"):
        cmd.append(f"--model={model}")
    if clean_title:
        cmd.append(f"--title={clean_title}")
    cmd.append(text)
    try:
        kw = {"creationflags": 0x08000000} if os.name == "nt" else {}
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=25, **kw)
        combined = (r.stdout or "") + "\n" + (r.stderr or "")
        if r.returncode != 0 and not r.stdout.strip():
            return {"ok": False, "errors": [combined.strip()[:400] or f"exit {r.returncode}"]}
        new_id = None
        m = _UUID_RE.search(r.stdout or "")
        if m:
            new_id = m.group(1).lower()
        if not new_id and os.path.isdir(AGY_BRAIN):
            after_dirs = set(os.listdir(AGY_BRAIN)) - before_dirs
            uuids = [d for d in after_dirs if _UUID_RE.fullmatch(d)]
            if uuids:
                new_id = uuids[0].lower()
        if new_id:
            _agy_meta_cache[new_id] = True
            return {"ok": True, "threadId": f"agy:{new_id}", "conversationId": new_id}
        return {"ok": True, "threadId": "", "raw": (r.stdout or "")[:200]}
    except Exception as e:
        return {"ok": False, "errors": [str(e)]}


# --------------------------------------------------------------------------- Sibling sources & merged thread list
_remote_threads_cache: list[dict] = []


def sources():
    cfg = {"sources": []}
    try:
        with open(CONFIG, "r", encoding="utf-8") as f:
            cfg = json.load(f)
    except Exception:
        pass
    out = [{"id": "local", "name": cfg.get("name") or socket.gethostname(), "url": None}]
    for src in cfg.get("sources", []):
        if src.get("url"):
            out.append({
                "id": src["id"],
                "name": src.get("name", src["id"]),
                "url": src["url"].rstrip("/"),
                "token": src.get("token") or "",
            })
    return out


def remote_json(src, path, timeout=2.0):
    url = src["url"] + path
    headers = {}
    token = src.get("token") or ""
    if token:
        headers = {"Authorization": f"Bearer {token}", "X-Harbor-Token": token}
        url += ("&" if "?" in url else "?") + "token=" + urllib.parse.quote(token)
    try:
        req = urllib.request.Request(url, headers=headers)
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return json.loads(r.read())
    except Exception:
        return None


def _background_sync_loop():
    global _remote_threads_cache
    _seed_deepai_index()
    while True:
        try:
            _tail_deepai_index()
            rem: list[dict] = []
            for src in sources()[1:]:
                data = remote_json(src, "/api/threads", timeout=2.0)
                if not data:
                    continue
                for t in data.get("threads", []):
                    tid = t["id"]
                    if tid.startswith(src["id"] + ":"):
                        continue
                    if tid.startswith("local:"):
                        tid = tid.split(":", 1)[1]
                    copy_t = dict(t)
                    copy_t["id"] = f"{src['id']}:{tid}"
                    copy_t["source"] = src["id"]
                    copy_t["sourceName"] = src["name"]
                    copy_t.setdefault("engine", "antigravity" if "agy:" in tid else "deepai")
                    rem.append(copy_t)
            _remote_threads_cache = rem
        except Exception:
            pass
        time.sleep(2.0)


def parse_thread_ref(raw_id: str) -> tuple[str, str, str]:
    """Returns (source_id, engine, inner_id)."""
    raw_id = unquote(raw_id)
    known_sources = {s["id"] for s in sources()}
    parts = raw_id.split(":")
    if len(parts) >= 3 and parts[0] in known_sources:
        return parts[0], parts[1], ":".join(parts[2:])
    if len(parts) == 2:
        if parts[0] == "agy":
            return "local", "agy", parts[1]
        if parts[0] in ("deepai", "local"):
            return "local", "deepai", parts[1]
        if parts[0] in known_sources:
            return parts[0], "deepai", parts[1]
    return "local", "deepai", raw_id


def threads() -> list[dict]:
    if not _deepai_seeded:
        _seed_deepai_index()
    host_label = sources()[0]["name"]
    merged: list[dict] = []
    with _lock:
        for sid, info in _deepai_index.items():
            merged.append({
                "id": f"deepai:{sid}",
                "engine": "deepai",
                "source": "local",
                "sourceName": host_label,
                "events": info["events"],
                "firstAt": info["firstAt"],
                "lastAt": info["lastAt"],
                "title": info["title"],
                "preview": info["preview"],
                "lastRole": info["lastRole"],
            })
    merged.extend(_scan_agy_threads())
    merged.extend(_remote_threads_cache)
    merged.sort(key=lambda t: t.get("lastAt") or "", reverse=True)
    return merged


# --------------------------------------------------------------------------- DeepAI read + write
KINDS_SQL = {
    "msg": (
        "message.updated", "checkpoint.captured", "run.updated", "run-attempt.updated",
        "thread.auto-settle", "thread.stop", "runtime-request.updated",
        "thread.title.regeneration.complete", "thread.metadata.update",
        "context-handoff.created", "context-transfer.created",
    ),
}

KEEP = (
    "text", "role", "streaming", "status", "state", "title", "error", "message",
    "summary", "kind", "tone", "name", "command", "nodeId", "runId", "reason",
)


def slim(obj):
    if not isinstance(obj, dict):
        return obj
    out = {}
    for k in KEEP:
        if k in obj and obj[k] not in (None, "", [], {}):
            v = obj[k]
            out[k] = v[:4000] if (k == "text" and isinstance(v, str)) else (v[:400] if isinstance(v, str) else v)
    if "text" in out and isinstance(out["text"], str) and "[Harbor Attachment:" in out["text"]:
        disp, atts = _extract_harbor_attachments(out["text"])
        out["text"] = disp
        if atts:
            out["harborAttachments"] = atts
    if not out:
        out = {k: v for k, v in list(obj.items())[:4] if not isinstance(v, (dict, list))}
    return out


def events(thread_id: str, after: int, limit: int = 300, kinds: str = "msg"):
    src_id, engine, tid = parse_thread_ref(thread_id)
    if src_id != "local":
        src = next((x for x in sources() if x["id"] == src_id), None)
        remote_tid = f"{engine}:{tid}" if engine == "agy" else tid
        data = remote_json(src, f"/api/threads/{urllib.parse.quote(remote_tid, safe='')}/events?after={after}&kinds={kinds}", timeout=4) if src else None
        return (data or {}).get("events", [])

    if engine == "agy":
        return agy_events(tid, after, limit=limit, kinds=kinds)

    if not os.path.exists(DB):
        return []
    keep = KINDS_SQL.get(kinds)
    where = "aggregate_kind='thread' and stream_id=? and sequence>?"
    args: list = [tid, after]
    if keep:
        where += " and event_type in (" + ",".join("?" * len(keep)) + ")"
        args += list(keep)
    order = "desc" if after == 0 else "asc"
    with db() as c:
        rows = c.execute(
            f"SELECT sequence, event_type, occurred_at, payload_json "
            f"FROM orchestration_events WHERE {where} ORDER BY sequence {order} LIMIT ?",
            (*args, limit),
        ).fetchall()
        if order == "desc":
            rows = list(reversed(rows))
        return [
            {"seq": r["sequence"], "type": r["event_type"], "at": r["occurred_at"], "payload": slim(json.loads(r["payload_json"]))}
            for r in rows
        ]


def http_post(path, body, opener):
    req = urllib.request.Request(
        base_url() + path,
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    with opener.open(req, timeout=10) as r:
        raw = r.read()
    return json.loads(raw) if raw else {}


def ensure_session(force: bool = False):
    if not force and _session["opener"] and time.time() < _session["expires"]:
        return _session["opener"]

    now = dt.datetime.now(dt.timezone.utc)
    scopes, credential = None, None
    with db() as ro:
        row = ro.execute(
            "SELECT credential, scopes FROM auth_pairing_links "
            "WHERE label='harbor-bridge' AND consumed_at IS NULL AND revoked_at IS NULL AND expires_at > ? "
            "ORDER BY created_at DESC LIMIT 1",
            (iso(now),),
        ).fetchone()
        if row:
            credential, scopes = row["credential"], row["scopes"]
        else:
            any_row = ro.execute("SELECT scopes FROM auth_pairing_links ORDER BY created_at DESC LIMIT 1").fetchone()
            scopes = any_row["scopes"] if any_row else "[]"

    if not credential:
        credential = secrets.token_hex(4).upper()
        conn = rw_db()
        try:
            conn.execute(
                "INSERT INTO auth_pairing_links "
                "(id, credential, method, scopes, subject, label, proof_key_thumbprint, created_at, expires_at) "
                "VALUES (?,?,?,?,?,?,?,?,?)",
                (
                    str(uuid.uuid4()), credential, "one-time-token", scopes,
                    "one-time-token", "harbor-bridge", None, iso(now),
                    iso(now + dt.timedelta(minutes=10)),
                ),
            )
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
    def __init__(self, ticket: str, timeout: float = 10):
        host, port = upstream()
        key = base64.b64encode(os.urandom(16)).decode()
        self.sock = socket.create_connection((host, port), timeout=timeout)
        path = f"/ws?orchestrationProtocol=2&wsTicket={ticket}"
        req = (
            f"GET {path} HTTP/1.1\r\nHost: {host}:{port}\r\nOrigin: http://{host}:{port}\r\n"
            f"Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {key}\r\n"
            f"Sec-WebSocket-Version: 13\r\n\r\n"
        )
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
        self.sock.sendall(bytes(header) + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(data)))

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
            payload = bytes(b ^ mask[i % 4] for i, b in enumerate(self.buf[offset + 4:offset + 4 + length]))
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


def dispatch(thread_id: str, text: str, mode: str = "start_immediately", attachments: list | None = None) -> dict:
    src_id, engine, tid = parse_thread_ref(thread_id)
    if src_id != "local":
        src = next((x for x in sources() if x["id"] == src_id), None)
        if not src:
            return {"ok": False, "errors": [f"unknown source {src_id}"]}
        try:
            hdrs = {"Content-Type": "application/json"}
            tok = src.get("token") or ""
            if tok:
                hdrs.update({"Authorization": f"Bearer {tok}", "X-Harbor-Token": tok})
            remote_tid = f"{engine}:{tid}" if engine == "agy" else tid
            req = urllib.request.Request(
                src["url"] + "/api/send",
                data=json.dumps({"thread": remote_tid, "text": text, "mode": mode, "attachments": attachments or []}).encode(),
                headers=hdrs,
                method="POST",
            )
            with urllib.request.urlopen(req, timeout=45) as r:
                return json.loads(r.read() or b"{}")
        except Exception as e:
            return {"ok": False, "errors": [f"{src['name']} unreachable: {e}"]}

    att_block, _ = _save_incoming_attachments(attachments, conv_id=tid if engine == "agy" else "")
    full_text = (text.strip() + ("\n\n" + att_block if att_block else "")).strip()
    if not full_text:
        return {"ok": False, "errors": ["Empty message"]}

    if engine == "agy":
        return agy_send(tid, full_text)

    try:
        opener = ensure_session()
        ticket = http_post("/api/auth/websocket-ticket", {}, opener)["ticket"]
        ws = WsClient(ticket)
        try:
            reply = ws.request(TAG_DISPATCH, {
                "type": "message.dispatch",
                "commandId": str(uuid.uuid4()),
                "threadId": tid,
                "messageId": str(uuid.uuid4()),
                "createdBy": "user",
                "creationSource": "mobile",
                "text": full_text,
                "attachments": [],
                "dispatchMode": {"type": mode},
            })
        finally:
            ws.close()
    except urllib.error.HTTPError as e:
        body = e.read()[:200].decode("utf-8", "replace")
        if e.code == 401:
            try:
                ensure_session(force=True)
            except Exception:
                pass
        return {"ok": False, "errors": [f"{e.code} {e.reason}", body]}
    except Exception as e:
        return {"ok": False, "errors": [str(e)]}

    exit_ = reply.get("exit", {})
    if exit_.get("_tag") == "Success":
        _tail_deepai_index()
        return {"ok": True, "sequence": (exit_.get("value") or {}).get("sequence")}
    return {"ok": False, "errors": [json.dumps(exit_.get("cause", exit_))[:400]]}


# --------------------------------------------------------------------------- HTTP server
class Handler(BaseHTTPRequestHandler):
    server_version = "HarborChat/2.0"

    def log_message(self, *a):
        pass

    def _authorised(self) -> bool:
        u = urlparse(self.path)
        return is_request_authorised(self.headers, u.query)

    def _json(self, obj, code=200):
        body = json.dumps(obj).encode("utf-8")
        try:
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Access-Control-Allow-Origin", "*")
            self.send_header("Access-Control-Allow-Headers", "Content-Type, Authorization, X-Harbor-Token")
            self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
            self.send_header("Connection", "close")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionAbortedError, ConnectionResetError):
            pass

    def do_OPTIONS(self):
        try:
            self.send_response(204)
            self.send_header("Access-Control-Allow-Origin", "*")
            self.send_header("Access-Control-Allow-Headers", "Content-Type, Authorization, X-Harbor-Token")
            self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
            self.end_headers()
        except Exception:
            pass

    def do_GET(self):
        u = urlparse(self.path)
        q = parse_qs(u.query)
        authed = self._authorised()

        if u.path == "/api/ping":
            sec = _load_secret_cfg()
            auth_req = bool(sec.get("jwtSecret") or sec.get("bridgeSecret") or os.environ.get("HARBOR_TOKEN"))
            self._json({
                "ok": True,
                "version": 3,
                "authRequired": auth_req,
                "authenticated": authed,
                "setupRequired": False,
                "upstream": upstream(),
            })
            return

        if u.path == "/api/auth/status":
            sec = _load_secret_cfg()
            auth_req = bool(sec.get("jwtSecret") or sec.get("bridgeSecret") or os.environ.get("HARBOR_TOKEN"))
            self._json({
                "ok": True,
                "authRequired": auth_req,
                "authenticated": authed,
                "setupRequired": False,
            })
            return

        if u.path in ("/", "/index.html"):
            app_html = os.path.join(HERE, "app.html")
            if os.path.isfile(app_html):
                body = open(app_html, "rb").read()
                try:
                    self.send_response(200)
                    self.send_header("Content-Type", "text/html; charset=utf-8")
                    self.send_header("Cache-Control", "no-store")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                except Exception:
                    pass
                return

        if not authed:
            self._json({"error": "unauthorised", "authRequired": True}, 401)
            return

        try:
            if u.path == "/api/threads":
                self._json({"threads": threads(), "upstream": upstream(), "now": time.time()})
            elif u.path.startswith("/api/threads/") and u.path.endswith("/events"):
                tid = unquote(u.path[len("/api/threads/"):-len("/events")].strip("/"))
                after = int(q.get("after", ["0"])[0])
                kinds = q.get("kinds", ["msg"])[0]
                self._json({"thread": tid, "events": events(tid, after, kinds=kinds)})
            elif u.path.startswith("/api/uploads/"):
                att_id = unquote(u.path[len("/api/uploads/"):].strip("/"))
                fpath, mime = _find_upload_file(att_id)
                if not fpath:
                    self._json({"error": "upload not found"}, 404)
                    return
                raw = open(fpath, "rb").read()
                self.send_response(200)
                self.send_header("Content-Type", mime)
                self.send_header("Cache-Control", "private, max-age=86400")
                self.send_header("Connection", "close")
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)
            elif u.path == "/api/sources":
                seen = []
                for src in sources():
                    reachable = True if src["id"] == "local" else remote_json(src, "/api/ping") is not None
                    seen.append({**src, "reachable": reachable})
                self._json({"sources": seen})
            else:
                self._json({"error": "not found"}, 404)
        except (BrokenPipeError, ConnectionAbortedError, ConnectionResetError):
            pass
        except Exception as e:
            self._json({"error": str(e)}, 500)

    def do_POST(self):
        if not self._authorised():
            self._json({"error": "unauthorised", "authRequired": True}, 401)
            return
        u = urlparse(self.path)
        n = int(self.headers.get("Content-Length") or 0)
        try:
            body = json.loads(self.rfile.read(n) or b"{}")
        except Exception:
            body = {}
        try:
            if u.path == "/api/send":
                self._json(dispatch(
                    body.get("thread", ""),
                    body.get("text", ""),
                    body.get("mode", "start_immediately"),
                    attachments=body.get("attachments"),
                ))
            elif u.path == "/api/compact":
                _, engine, _ = parse_thread_ref(body["thread"])
                if engine == "agy":
                    self._json(dispatch(body["thread"], "/compact"))
                else:
                    self._json(dispatch(body["thread"], body.get("text") or "compact"))
            elif u.path == "/api/new":
                engine = (body.get("engine") or "antigravity").lower()
                raw_text = (body.get("text") or "").strip()
                att_block, _ = _save_incoming_attachments(body.get("attachments"))
                text = (raw_text + ("\n\n" + att_block if att_block else "")).strip()
                if not text:
                    self._json({"ok": False, "errors": ["empty prompt"]}, 400)
                    return
                if engine in ("antigravity", "agy"):
                    self._json(agy_new_conversation(text, model=body.get("model") or "pro", title=body.get("title") or raw_text[:60]))
                else:
                    self._json({"ok": False, "errors": ["Use TrueNAS DeepAI or an existing Desktop DeepAI thread"]}, 400)
            else:
                self._json({"error": "not found"}, 404)
        except KeyError as e:
            self._json({"error": f"missing {e}"}, 400)
        except Exception as e:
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
    threading.Thread(target=_background_sync_loop, daemon=True).start()
    srv = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    ip = tailscale_ip() or "<this-pc-ip>"
    print(f"Harbor Chat v2.0 bridge on http://{ip}:{PORT} (DeepAI + Antigravity)")
    try:
        if os.path.exists(DB):
            ensure_session()
            print("DeepAI session: pairing exchange ok - send/compact live")
    except Exception as e:
        print(f"DeepAI session: {e} - read path + Antigravity still live")
    srv.serve_forever()
