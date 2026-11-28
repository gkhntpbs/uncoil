# Watch & iPhone companion (v1)

Uncoil can send its agent notifications — "waiting for permission", "waiting
for input", "turn done", "waiting on a background command", "something went
wrong" — to an iPhone, and through it to an Apple Watch. Version 1 is
notifications only: nothing on the phone or the watch can answer a request or
change anything on the Mac.

The shape is borrowed from [claude-watch](https://github.com/shobhit99/claude-watch)
(a bridge on the Mac, Bonjour discovery, HTTP with Server-Sent Events, a
six-digit pairing code). No code is taken from it, and there is no separate
bridge process: the bridge is part of Uncoil.

## Architecture

```
Uncoil (Mac)                                     iPhone                    Watch
────────────────────────────────────────────     ──────────────────────    ─────────────
NotificationPolicy ─► CompanionSink ─► CompanionBridge ◄─ HTTP/SSE ─► CompanionClient ─WCSession─► WatchModel
  (per-event channel     (map, redact)   (pairing, devices,    (LAN)     (local notifications,       (recent list,
   "Watch/iPhone")                        streams, NWListener)            recent list, reconnect)      haptic)
```

- **`App/Companion/`** (Mac). `CompanionBridge` decides every request and owns
  the pairing window, the paired devices and the event streams.
  `CompanionListener` is the socket side: an `NWListener` serving a small
  HTTP/1.1 subset on the main queue, advertised over Bonjour as
  `_uncoil-watch._tcp`. It tries ports 7860–7869 in order and reports the one it
  got in Settings. `CompanionSink` is one more `NotificationSink`, so the same
  per-event channel switches that decide banners decide what leaves the Mac.
- **`Shared/CompanionProtocol.swift`**. The wire types, the constants and the
  SSE framing, compiled into the Mac app and both companion targets so the two
  ends cannot drift apart.
- **`Companion/`** (iPhone and Watch). A separate XcodeGen project,
  `Companion/project.yml`: the `UncoilCompanion` iOS 17 app, which embeds the
  `UncoilCompanionWatch` watchOS 10 app.

### Routes

| Route | Auth | What it does |
|---|---|---|
| `POST /v1/pair` `{code, deviceName}` | — | Exchanges the code shown on the Mac for a bearer token. |
| `GET /v1/status` | Bearer | Snapshot: sessions waiting on you right now, the Mac's name, and `capabilities`. |
| `GET /v1/events` | Bearer | `text/event-stream`. A heartbeat comment every 15 s; `Last-Event-ID` replays the last 50 events of the current run. |
| `POST /v1/presence` `{watchPaired?, watchAppInstalled?, watchReachable?, appState}` | Bearer | The iPhone reports its Apple Watch and its own app state (`active`, `inactive`, `background`). `204` on success. |

Event body: `{id, ts, kind, projectName?, sessionTitle?, sessionID}`, where
`kind` is `permission`, `input`, `turnDone`, `backgroundWait`, `problem`, or
`test` (the settings page's test button). With **Hide project and session
names** on, `projectName` and `sessionTitle` are omitted. No command text, no
transcript and no tool input is ever sent.

The seam for a later stage is `capabilities` in `/v1/status`: the Mac lists
`events`, `status` and `presence`. Answering a request from the wrist will be a new route
behind its own switch on the Mac, and a new capability a client checks for.

## Connection status

Uncoil shows whether the iPhone and the watch are reachable in three places,
all read from one model (`CompanionConnectionSummary` in
`App/Companion/CompanionConnectionStatus.swift`):

- a small dot in the main window's sidebar footer, just left of the
  multiple-selection and collapse buttons — its tooltip lists every device,
  and clicking it opens Settings › Watch & iPhone;
- a **Watch & iPhone** section in the menu-bar menu, with the same dot, one
  line per device and a way to the settings pane;
- the device list in Settings › Watch & iPhone.

All three are hidden while the bridge is switched off. In a narrow sidebar the
dot gives way rather than pushing the footer's buttons.

**Presence.** While its event stream is open the iPhone app sends
`POST /v1/presence` on connect, every 60 seconds, whenever WatchConnectivity
reports a change (watch paired or unpaired, watch app installed, watch app
opened or closed), and when the app moves between foreground and background. It
only sends it to a Mac whose `/v1/status` lists `presence`. The Mac keeps the
last report per device in memory, with the time it arrived; a report older than
three intervals (180 seconds) counts as absent. A watch field the phone cannot
answer yet (its WatchConnectivity session is not activated) is sent as absent
and shown as unknown. An older iPhone app that never sends presence keeps
working, and its watch shows as **unknown**, which never turns the dot yellow
or red.

**The mapping**, first match wins:

| Bridge switch | Bridge | Devices | Dot |
|---|---|---|---|
| off | — | — | hidden |
| on | failed to start (no free port, a network error) | — | red |
| on | starting, or not started in a test launch | — | yellow |
| on | running | none paired | yellow — pairing needed |
| on | running | paired, none with a live event stream | yellow |
| on | running | at least one connected iPhone whose watch is fine | green |
| on | running | every connected iPhone reports a watch without the Uncoil app | yellow |

A connected iPhone's watch is *fine* when the phone reports it reachable,
installed but not reachable (the normal state of a watch app that is not open on
the wrist — notifications still reach it through the phone), that no watch is
paired, or when there is no fresh report. Only "watch paired, app not
installed" degrades. Red is kept for the bridge itself failing; a device that
has not been seen for a long time is yellow, never red.

Per device, the rows say **iPhone connected** (a live event stream), **iPhone
last seen …**, or **iPhone never connected**, and **Watch reachable**, **Watch
not reachable**, **Watch app not installed**, **No watch paired**, or **Watch
status unknown**. A disconnected iPhone's last report says nothing about its
watch now, so its watch reads unknown.

To see each state without devices, launch a UI-testing build with
`-companion-fixture green|yellow|red` (no socket is opened):

```bash
".build-cache/DerivedData/Build/Products/Debug/Uncoil.app/Contents/MacOS/Uncoil" \
  -ui-testing -reset-state -fixture demo -companion-fixture yellow -route project \
  -window-width 1100 -window-height 720 -disable-animations
```

## Pairing

1. On the Mac: **Settings › Watch & iPhone**, turn on **Companion bridge**, then
   **Show pairing code**.
2. On the iPhone: open Uncoil Companion, pick the Mac from the list (or enter
   its address and the port shown on the Mac), and type the six digits.
3. The Mac answers with a 256-bit random token. The phone keeps it in its
   Keychain; the Mac keeps only its SHA-256, in `companion-devices.json` in
   Uncoil's data folder (owner-only permissions).

A code is valid for five minutes and five wrong guesses. A used-up code is
replaced by a new one on screen; after three codes the window closes until
**Show pairing code** is clicked again. Pairing requests are rate-limited per
address (5 a minute) and overall (20 a minute). A successful pairing closes the
window.

**Revoke** in the device list deletes the device's hash and drops its live
connection at once.

## Security model and limits

- **Off by default.** Nothing listens until the bridge is turned on, and it
  never starts under a test run or a UI-test launch.
- **Plain HTTP on the local network.** v1 has no TLS and no payload encryption.
  The token protects who can read the stream; anyone who can watch your Wi-Fi
  traffic can see the events, and with them project and session names unless
  you turn on **Hide project and session names**. Use it on networks you trust.
- **A narrower surface than the control plane.** The bridge never reaches
  `control.sock`, a session, a PTY or an MCP tool. Requests without a valid
  token get `401`. The parser refuses anything outside its subset (no chunked
  bodies, 8 KB of headers, 64 KB of body, 12 connections, 2 streams per device).
- **Delivery is best-effort.** iOS suspends an app soon after it leaves the
  screen, and a suspended app's connection carries nothing. Notifications arrive
  while the iPhone app is open or was just in use. The iPhone posts each event
  as a local notification, and iOS mirrors those to the watch when the phone is
  locked and the watch is on your wrist. Reliable delivery to a locked phone
  needs push notifications through a relay, which is a later stage.
- The watch app does not connect to the Mac itself; it shows what the iPhone
  relays over WatchConnectivity, plays a haptic when an event arrives while it
  is open, and keeps the last 50 events.

## Building and installing on your own devices

You need Xcode 16 or later, [XcodeGen](https://github.com/yonaskolb/XcodeGen),
an iPhone on iOS 17 or later, and optionally an Apple Watch on watchOS 10 or
later paired with it. Any Apple ID signed in to Xcode can sign a development
install; with a free one, the install expires after seven days.

```bash
cd Companion
xcodegen generate
open UncoilCompanion.xcodeproj
```

1. In Xcode, select the **UncoilCompanion** target › **Signing & Capabilities**,
   and choose your own team. Do the same for **UncoilCompanionWatch**. If the
   bundle ids are taken for your team, change them in `Companion/project.yml`
   (`com.example.uncoil.companion` and `com.example.uncoil.companion.watchkitapp`
   — the watch id must start with the phone id, and
   `WKCompanionAppBundleIdentifier` must match the phone id) and regenerate.
2. Connect the iPhone, select it as the run destination, and run the
   **UncoilCompanion** scheme. The first time, enable **Developer Mode** on the
   iPhone (Settings › Privacy & Security) and trust your developer certificate
   (Settings › General › VPN & Device Management).
3. The watch app is installed with the phone app. If it does not appear, open
   the Watch app on the iPhone, find Uncoil under **Available Apps**, and tap
   **Install** — or run the **UncoilCompanionWatch** scheme with the watch as
   the destination (Developer Mode must be on on the watch as well).
4. Open Uncoil Companion, allow **Local Network** and **Notifications** when
   asked, and pair as described above.

Command-line builds, for a quick check without a device:

```bash
cd Companion && xcodegen generate
xcodebuild -project UncoilCompanion.xcodeproj -scheme UncoilCompanion \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath ../.build-cache/CompanionDerivedData build
xcodebuild -project UncoilCompanion.xcodeproj -scheme UncoilCompanionWatch \
  -destination 'generic/platform=watchOS Simulator' \
  -derivedDataPath ../.build-cache/CompanionDerivedData build
```

## Troubleshooting

- **The Mac does not appear in the list.** The bridge must be on (the status
  line in Settings says "Listening on port …"), both devices on the same
  network, and Local Network allowed for Uncoil Companion in the iPhone's
  Settings › Privacy & Security › Local Network. Networks that isolate clients
  (many guest and office Wi-Fi networks) block Bonjour and the connection; enter
  the address by hand to tell the two apart.
- **macOS asks about the local network.** When the bridge starts, macOS may
  ask whether Uncoil may find and connect to devices on your local network.
  Allow it; you can change it later in System Settings › Privacy & Security ›
  Local Network.
- **"Could not start" on the Mac.** All ten ports in 7860–7869 are taken.
- **"Pairing revoked on the Mac".** The device was revoked; unpair on the
  iPhone and pair again.
- **Nothing arrives.** Check that the event's **Watch/iPhone** channel is on in
  Settings › Attention, use **Send test notification**, and keep the iPhone app
  open.
