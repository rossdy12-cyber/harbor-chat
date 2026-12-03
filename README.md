# Harbor Chat — DeepAI Code on the phone

A PWA that shows **every** DeepAI Code thread and its live event log, so a long-running turn
is visible while it happens instead of a spinner that quietly timed out.

## Why this shape (no Xcode, no Mac, no App Store)

DeepAI Code already writes everything it does to an event-sourced database:

```
~/.deepai-code/userdata/statev2.sqlite     orchestration_events  (341k rows, 18 threads)
~/.deepai-code/userdata/server-runtime.json  the app's own HTTP/WS API (127.0.0.1:3773)
```

`orchestration_events` has one row per event with `stream_id` (thread), `event_type`,
`occurred_at` and a JSON payload — messages, turn states, tool calls, checkpoints, errors.
Reading it gives the whole log for every chat, including the parts that happened while the
phone was asleep. That is the requirement that the current client fails at, so the app is a
thin phone-friendly window onto it rather than a native rebuild.

## Run it

```bat
python bridge.py            :: serves http://<tailscale-ip>:8787
```

Binds `0.0.0.0:8787`; prints the tailnet URL and how many threads it can see. Allow it through
the firewall once:

```bat
netsh advfirewall firewall add rule name="Harbor Chat" dir=in action=allow protocol=TCP localport=8787
```

## Put it on the iPhone

1. **Safari** → `http://100.64.0.3:8787` (the PC's Tailscale address — it must be the tailnet
   one, `127.0.0.1` means nothing to the phone).
2. Share → **Add to Home Screen**. It then runs full-screen like an app.
3. Leave it open while a turn runs: the header shows `live` / `idle` / `offline`, the log
   auto-follows, and events survive the app being backgrounded because the cursor
   (`hc.seen.<thread>` in localStorage) resumes from the last sequence it saw.

## Screens

- **☰** — every thread, newest first, with event count, last activity and the first line of
  the conversation as the title.
- **log: msg / log: all** — default view is messages, turn outcomes, checkpoints and errors;
  `all` is the raw event firehose for when something needs explaining.
- **compact** — sends the literal word `compact` into the thread, which is the CLI's own
  context-compaction command.
- Send box at the bottom.

## Send / compact — how they actually work

The desktop app's own protocol, recovered from the bundled server:

```
POST /api/auth/browser-session {credential}   credential = one-time pairing token
                                              -> session cookie
POST /api/auth/websocket-ticket               -> wsTicket (5 min)
WS   /ws?orchestrationProtocol=2&wsTicket=..  -> JSON-RPC:
     {"_tag":"Request","id":..,"tag":"orchestration.dispatchCommand",
      "headers":[],"payload":{"type":"message.dispatch", ...,
                              "dispatchMode":{"type":"start_immediately"}}}
```

Three details were the blockers, all server-side facts rather than guesses:

- protocol version is a **query param** (`orchestrationProtocol=2`), not a header — that
  was the 426;
- the websocket needs a **ticket** from `/api/auth/websocket-ticket`, handed to the
  handshake as `wsTicket=`;
- `headers` must be an **array of pairs** and every command needs a **`dispatchMode`**
  (`start_immediately` to run now, `queue_after_active` to wait behind a running turn).

The pairing token is minted by the bridge itself: it inserts a 10-minute `one-time-token`
row into `auth_pairing_links` (the same table the desktop UI fills), exchanges it for a
session cookie, and caches that for 6 h. No desktop secret, no token scraping.

## Status

| piece | state |
|---|---|
| thread list, titles, live log, resume, errors | **verified** |
| `log: msg` filtering, newest-page-on-open, paging by sequence | **verified** |
| send | **verified** — returns the sequence, message lands as `user`, run starts |
| compact | **verified** — dispatches `compact`, CLI compacts the thread |
| iPhone app (SwiftUI project) | complete, needs a macOS build for the `.ipa` |

## Two machines (this PC + Aether)

The bridge is a **hub**, not a one-machine server: run `bridge.py` on each machine that has
DeepAI Code history and list the others in `harbor-chat.json`.

```json
{
  "name": "Desktop",
  "sources": [
    { "id": "aether", "name": "Aether", "url": "http://100.64.0.8:8787" }
  ]
}
```

- `GET /api/threads` merges every reachable source; thread ids come back namespaced
  (`local:03e9d5da-…`, `aether:9d83b03a-…`) with `source`/`sourceName` alongside.
- `GET /api/threads/<ns>/events` proxies to the owning bridge; `POST /api/send` and
  `/api/compact` route to it too, so a message typed on the phone against an Aether thread is
  dispatched by Aether's own DeepAI Code instance.
- `GET /api/sources` reports each source and whether it answered.
- A source that's asleep (Tailscale offline) simply drops out of the list; the others keep
  working. Nothing is cached across machines — the owning bridge stays the source of truth.

On Aether (one time):

```powershell
git clone https://github.com/rossdy12-cyber/harbor-chat
cd harbor-chat
start-bridge.bat            :: port 8787, same as here
netsh advfirewall firewall add rule name="Harbor Chat" dir=in action=allow protocol=TCP localport=8787
```

Its `harbor-chat.json` can be edited to point back here if you want the reverse view, but only
one side needs to aggregate — the phone talks to this PC and this PC fans out.

## Reachability

The app resolves its base at launch by pinging, in order:

```
http://desktop-81e1rf4.mesh.internal:8787   MagicDNS (survives a changed tailnet IP)
http://100.64.0.3:8787                      the literal tailnet address
http://192.168.1.10:8787                    LAN, for when the phone has no Tailscale
```

First one that answers /api/ping wins and is remembered. If the chosen base stops answering it
re-resolves, so the header flips back to `live` without a relaunch. The web client is served by
the bridge itself, so it just needs whichever URL you opened it from.

Note from testing: on this PC the tailnet literal `100.64.0.3:8787` answered TCP but not HTTP,
while MagicDNS and the LAN address both answered normally — hence trying several.
