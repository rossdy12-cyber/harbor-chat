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
