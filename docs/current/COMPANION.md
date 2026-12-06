# Watch & iPhone companion (v1)

Uncoil can send its agent notifications — "waiting for permission", "waiting
for input", "turn done", "waiting on a background command", "something went
wrong" — to an Apple Watch. By default that is all it does: the watch reads,
and nothing on it can change anything on the Mac but a usage refresh. Two
actions can be switched on in Settings › Watch & iPhone, each per device:
answering a permission request and sending a preset reply (see Actions from
the watch).

**The watch connects to the Mac itself.** The first design relayed everything
through the iPhone app, and iOS suspends an app as soon as the phone locks or
another app comes to the front — so the watch went quiet exactly when it was
needed. Now the watch app holds the Mac's event stream on its own, over Wi-Fi,
while it is open on the wrist. The iPhone app is the watch app's installer and
an optional setup helper; it is not needed at run time, and its own
notifications are opt-in.

The shape is borrowed from [claude-watch](https://github.com/shobhit99/claude-watch)
(a bridge on the Mac that the watch reaches directly, HTTP with Server-Sent
Events, a six-digit pairing code). No code is taken from it, and there is no
separate bridge process: the bridge is part of Uncoil.

## Architecture

```
Uncoil (Mac)                                              Apple Watch
─────────────────────────────────────────────────         ────────────────────────────
NotificationPolicy ─► CompanionSink ─► CompanionBridge ◄─ HTTP/SSE (Wi-Fi) ─► WatchModel + CompanionLink
  (per-event channel     (map, redact)  (pairing, devices,                     (haptic, list, local
   "Watch/iPhone")                       streams, NWListener)                   notification, reconnect)
                                              ▲                                     ▲
                                              │ HTTP (optional)                     │ WatchConnectivity
                                              └──────────────── iPhone app ─────────┘ (address, or a token
                                                 (installer, setup helper,             of the watch's own)
                                                  opt-in iPhone notifications)
```

- **`App/Companion/`** (Mac). `CompanionBridge` decides every request and owns
  the pairing window, the paired devices and the event streams.
  `CompanionListener` is the socket side: an `NWListener` serving a small
  HTTP/1.1 subset on the main queue, advertised over Bonjour as
  `_uncoil-watch._tcp`. It tries ports 7860–7869 in order and reports the one it
  got in Settings. `CompanionSink` is one more `NotificationSink`, so the same
  per-event channel switches that decide banners decide what leaves the Mac.
- **`Shared/CompanionProtocol.swift`**. The wire types, the constants and the
  SSE framing.
- **`Shared/CompanionReconnect.swift`**. How a paired device finds its Mac
  again — what to try, in what order, and what an answer means. Pure.
- **`Shared/CompanionLink.swift`**. The client: every request a device sends
  (`CompanionBridgeClient`) and the loop that finds the Mac and holds the
  stream (`CompanionLink`). Foundation and URLSession only, so the same source
  runs on the watch, on the iPhone and in its Local Push extension — and in the
  Mac's unit suite, which runs it against the real bridge on loopback (pair →
  stream → event → presence → revoke). Bonjour and the network-path monitor are
  plugged in from outside on the iPhone (`CompanionLinkDiscovery`,
  `CompanionNetworkMonitoring`) and simply absent on the watch.
- **`Shared/CompanionScan.swift`** and **`Shared/CompanionAutoPair.swift`**.
  Find Mac: the watch's own address (`getifaddrs`), the subnet scan's plan
  and runner (address math, order, bounded concurrency, cancellation), the
  approval request and its poll, and the confirmation code. Pure apart from
  the interface read and the URLSession calls, and run by the Mac's unit
  suite — the scan and the whole approval flow against the real bridge on
  loopback.
- **`Companion/`** (iPhone and Watch). A separate XcodeGen project,
  `Companion/project.yml`: the `UncoilCompanion` iOS 17 app, which embeds the
  `UncoilCompanionWatch` watchOS 10 app and, in an entitled build, the
  `UncoilCompanionPush` Local Push extension. `Companion/Watch/` is the watch
  app (`WatchModel`, its own pairing and Keychain token, the keypad, the
  three-page home in `WatchHome.swift`, and `WatchTheme`, the Mac palette
  transcribed by hand).
  `Companion/Common/` is iPhone-only (Bonjour, the path monitor, the App Group
  stores) and is not compiled into the watch.

## The watch, connected directly

### What watchOS allows

Checked against the watchOS 27.2 SDK in Xcode 27.2 and Apple's
[TN3135: Low-level networking on watchOS](https://developer.apple.com/documentation/technotes/tn3135-low-level-networking-on-watchos):

- **`URLSession` HTTP is allowed for every app** — TN3135's "high-level
  networking". That is all the watch uses: `data(for:)` for pairing, the probe,
  status and presence, and `bytes(for:)` for the event stream. (TN3135 counts
  `URLSessionStreamTask` and `URLSessionWebSocketTask` as low-level; neither is
  used.)
- **Bonjour is not available to an ordinary watch app.** The SDK headers mark
  `NSNetServiceBrowser` and `NSNetService` `API_UNAVAILABLE(watchos)`
  (`Foundation.framework/Headers/NSNetServices.h`). `NWBrowser` *compiles* for
  watchOS 6+ (`Network.framework/Headers/browser.h`, `API_AVAILABLE(...,
  watchos(6.0))`), but TN3135 lists `NWBrowser` and `NetService` as low-level
  networking, which watchOS blocks outside an active audio-streaming session, a
  CallKit call, or a tvOS application-service listener.
- **`NWConnection` and `NWPathMonitor` are blocked the same way**: per TN3135,
  a normal app's `NWConnection` stays in `.waiting` with `ENETDOWN`, and an
  `NWPathMonitor` stays `.unsatisfied`. So the watch cannot watch the network
  path either; it reconnects when a request fails, when the app comes to the
  front, and on its backoff timer.
- **`getifaddrs` is available.** `usr/include/ifaddrs.h` in the watchOS SDK
  declares it with no availability limit (only `getifmaddrs` carries one,
  `watchos(4.0)`), and it opens no connection, so TN3135 does not cover it.
  It compiles for watchOS and works in the watchOS simulator (where it
  reports the Mac's own interfaces). On a real watch it should report the
  watch's Wi-Fi address while the watch is on Wi-Fi; when the watch's traffic
  goes through its iPhone instead, it may report no `en*` address at all —
  then Find Mac scans the subnet of the last address that worked, and
  otherwise says so and points to Other Options.

So the watch learns where the Mac is from **(a)** Find Mac, a scan of its own
subnet (see Pairing by approval), **(b)** the iPhone app, which can
browse Bonjour and hands the address over WatchConnectivity ("Send to Watch"),
or **(c)** the address typed on the watch (Settings on the Mac and the popover
show it: an IPv4 address, the `.local` name, and the port). After that it finds
the Mac again the same way the iPhone does, minus Bonjour: the last address,
the Mac's `.local` name, then the rest of the port range, each identified by the
`X-Uncoil-Mac-ID` header before any signed request is sent.

### Staying connected in the background

The watch receives events **while the Uncoil watch app runs**. watchOS
suspends an ordinary app soon after it leaves the screen — the wrist goes down,
another app comes to the front — and a suspended app's stream carries nothing.

**In Background** (watch Settings: **Smart**, the default; **Always**; **Off**)
decides when to ask watchOS for background time with an extended runtime
session (`WKExtendedRuntimeSession`, `Companion/Watch/WatchBackground.swift`).
Checked against the watchOS 27.2 SDK in Xcode 27.2 and Apple's
[Using extended runtime sessions](https://developer.apple.com/documentation/watchkit/using-extended-runtime-sessions):

- `WKBackgroundModes` takes one session type per app: `self-care`,
  `mindfulness`, `physical-therapy` or `alarm` (Xcode's
  `DVTCorePlistStructDefs` lists them with `workout-processing` and
  `underwater-depth`). Self care (10 minutes) and mindfulness (1 hour) run only
  while the app stays frontmost; a smart alarm (30 minutes) must be scheduled
  ahead and has to sound. **Physical therapy runs in the background for up to
  1 hour** — "even if the user dismisses the app or launches another app" — and
  is the one used (`Companion/Watch/Info.plist`).
- It needs **no special entitlement**, only the Info.plist key: the watch app
  signs with an ordinary development profile. App Review may still ask what an
  app does with a physical-therapy session; for a build you sign yourself that
  does not apply.
- A session can only be **started while the app is active**, and only one runs
  at a time (`WKExtendedRuntimeSessionErrorMustBeActiveToStartOrSchedule`,
  `…InvalidationReasonSessionInProgress` in `WKExtendedRuntimeSession.h`).

`CompanionBackgroundRuntimePlanner` (shared, unit-tested) decides:

- **Smart** starts or renews a session (when it is active and less than 40
  minutes are left) **only while the Mac was busy in the last ten minutes** —
  an agent working or a permission request waiting, read from
  `CompanionStatus.activity`. It ends the session when the Mac has been idle
  for ten minutes, unreachable for five (away from home), in Low Power Mode,
  or under 20 % battery. Raising the wrist alone never renews it. Earlier
  builds renewed on every activation, so with Return to App the process
  never suspended while the watch was worn.
- **Always** is that earlier behaviour: a session on every activation, renewed
  once less than 40 minutes are left, busy or not.
- **Off** never asks for one.

A watch that only stored the earlier on/off switch is migrated once: on is
Smart, off stays Off. Every start, renewal and end (with the reason, or
watchOS's) goes to the connection log.

Without a session the app is suspended until it is opened again or watchOS
runs its **background refresh** task (`.backgroundTask(.appRefresh)`, asked
for about every 15 minutes, more reliably with the complication on the active
face): one poll, notifications for whatever arrived, and a fresh complication
snapshot. It cannot start a session; only an activation can.

### Stream on screen, poll otherwise

A server-push stream is the wrong shape for a watch with its wrist down: the
Mac's log showed streams dying every 47–60 seconds since background time kept
the process alive (the watch's 45 s idle timeout firing because heartbeats no
longer reached the app), and every reconnect cost five TCP connections. So the
watch's link (`CompanionLink` with `adaptiveTransport`) chooses by state
(`CompanionTransportPlanner`):

- **App active** (wrist up): the event stream, as before — instant, and the
  radio is up anyway. A Mac that lists `statusFrames` writes a `status` and a
  `usage` frame at the start of the stream and a `status` frame whenever the
  attention snapshot changes, so the watch no longer reads `/v1/status` and
  `/v1/usage` before each stream, after each event, or every 30 seconds.
- **Inactive or background**: one signed `GET /v1/poll` at a time — events
  since `Last-Event-ID`, the snapshot, and the usage report only when its
  displayed projection changed (`X-Uncoil-Usage-Tag`). It counts as presence.
  The Mac suggests the next poll (`CompanionPollCadence`): **20 s** while
  agents work or a permission waits, 120 s idle, 300 s after ten idle minutes,
  doubled in Low Power Mode; the watch clamps it to 10–600 s. That is also the
  alert latency with the wrist down.
- **Self-healing:** two streams in a row that end by the idle timeout without
  a single heartbeat switch the watch to polls (every 20 s) for ten minutes,
  even on screen, whatever the cause on that network.
- A Mac without `poll` keeps the earlier behaviour: a stream in every state.

Switching between the two never finds the Mac again. A replayed or polled
event older than two minutes is listed and notified but plays no haptic. The
Mac sends a watch's stream a `usage` frame only when what the watch would show
changed (whole percents, flags, resets — not `updatedAt`) and at most once a
minute; the iPhone app keeps its 20 seconds. The Mac's listener uses TCP
keepalive (20 s idle, 5 s × 3), so a watch that vanished is reaped in about
half a minute.

### Finding the Mac again (watch)

The watch has no Bonjour and no path monitor, so a paired watch finds its Mac
by **id**, with addresses as hints:

- `/v1/status` lists the Mac's current IPv4 addresses (`addresses`), and the
  pairing keeps up to six of them plus every address that worked
  (`knownHosts`), and which address worked on which subnet (`networks`, up to
  eight). A Mac with Wi-Fi and Ethernet on one network is found on either.
- Each round probes, **all at once with a 2 s timeout**: the address that
  worked on the watch's current subnet, the last address, the other known
  addresses, the `.local` name; then the rest of the port range on the main
  ones.
- When none answers, `CompanionRediscoveryPlanner` decides whether to **scan
  the subnet for the Mac's id** (the same `GET /v1/hello` scan as Find Mac,
  stopped at the first answer with the right id): at once on a network not
  scanned yet, then again after 1, 5 and 15 minutes and every 30 minutes; 30
  seconds apart when the user asks (opening the app, **Reconnect**, **Find Mac
  Again** in Settings). Never without a Mac id, and not without a Wi-Fi
  address — then the watch's traffic goes through the iPhone, and the waiting
  screen says **No Wi-Fi**. A scan hit is probed again before anything signed
  is sent there.
- After a scan of this network found nothing, the retry backs off to 60 s,
  5 minutes, then 15 minutes ("Mac not found on 192.168.1.0/24"), cut short by
  opening the app or a network change. The watch notices a new network by
  comparing its own address before each round and on activation.
- When the iPhone hands over the Mac's current address for the same Mac id,
  it is added as a hint and the watch tries at once.

### Complications

The watch app carries a WidgetKit extension (`Companion/WatchWidgets/`) with
one configurable complication in four families: **circular** (a ring of what
is left, or the number waiting), **corner** (a gauge, "62% · 2"),
**rectangular** (up to three accounts and "2 waiting") and **inline**. Its one
setting is the account, picked from the face editor (an
`AppIntentConfiguration` whose recommendations are "Tightest limit" and each
account); the default shows the most constrained account, a reached limit
first. Tapping it opens the app on the events page when something waits, the
Limits page otherwise (`uncoil-watch://events`, `uncoil-watch://limits`).

**The widget never talks to the Mac.** The watch app writes a
`CompanionWidgetSnapshot` into the App Group
`group.com.gokhantopbas.uncoil.companion.watch` (atomically) whenever the
usage, the snapshot or the connection changes, and from the background refresh
task; the extension only reads it. So its figures are "as of the last time the
app ran" — live while the app is on screen or holds background time, about
every 15 minutes through background refresh, frozen away from the Mac — and
its timeline ages by itself: dimmed with "Updated 14:05" after 20 minutes,
"—" after two hours, plus an entry at each window's reset.

Reloads are a budget (`CompanionWidgetReloadPolicy`): only when what it draws
changed (or its figures would start to read as old), at most once a minute
with the app on screen, otherwise every 15 minutes plus up to four extra an
hour when something starts or stops waiting, and at most 60 counted reloads a
day. Smart Stack relevance is high for a waiting permission or input, a
reached limit, or under 15 % left.

Privacy: accounts hidden under Settings › Home Screen are never written to
the container; only counts of what waits are written, never a project or
session title; **Settings › Complications › Hide Names** (off by default)
writes each account by its provider name only and drops plans; figures are
`privacySensitive()`, so a locked watch redacts them.

To add it: touch and hold the watch face › **Edit** › **Complications** ›
choose a slot › **Uncoil**, then the account.

While the app is in the background, an event is posted as a local
notification and watchOS shows it as its own full notification (short look,
then long look with **Allow…** / **Deny** for an answerable request) — the
app is not asked how to present it.

### Staying open: Return to App

The complication is the lighter way to keep Uncoil at a glance (see
Complications); the tip says so first. Return to App still helps: it brings
Uncoil back when the wrist comes up, so what arrived is on screen at once —
at the cost of keeping the app, not the face, on the Always On screen. To set
it:

> On the watch: **Settings › General › Return to Clock › Uncoil › Return to
> App** (on).

The watch app shows this by itself once — at its first successful connection
after it is installed — and keeps it under **Settings › How to keep Uncoil on
screen** and in the sheet the status dot opens. The flag that says it was
shown is saved the moment it is shown (`CompanionOnceFlag`), so however the
tip is closed it does not come back. Earlier builds saved it only from the
tip's **Got It** button; closing the sheet with its close button or a swipe
left it unsaved, and every reconnect — waking the wrist, a network change,
the Mac restarting — showed the tip again. When the app comes back to the front it
reconnects at once — a stream silent for longer than the heartbeat allows is
dropped and reopened — and the Mac replays the events of its current run that
the watch missed (`Last-Event-ID`, up to 50). A burst of replayed events plays
one haptic, not one each.

Each event:

1. plays a haptic (`WKInterfaceDevice.play`: `.notification` for permission,
   input, problems and the test; `.success` for a finished turn;
   `.directionUp` for a background wait);
2. goes to the top of the watch's list (the last 50 are kept);
3. with the app on screen — active, or dimmed by Always On under Return to
   App — comes up as a **full-screen card** (`WatchAlertCard`): the headline,
   project and session, what the agent asks (for a permission request), and
   what can be done about it: **Allow…** (asks once more) and **Deny** for a
   request this watch may answer, bound to the request's handle when the
   event arrived; the Mac's **quick replies** for a session waiting for input;
   **Open** (the events page) and **Dismiss**. Several events queue
   (`CompanionAlertQueue`, at most 10): the newest is shown with "+2 more",
   and **Next** brings up the one under it. In Always On the card stays,
   dimmed, with its buttons hidden until the wrist comes up;
4. is posted as a local notification from the watch app. In the foreground
   the system's small banner is never added on top of the card
   (`userNotificationCenter(_:willPresent:)` answers `[.list]` while active,
   `[.sound, .list]` while inactive so a lowered wrist still feels it); in
   the background watchOS shows it full screen by itself. Tapping a
   notification opens the app on that event's card.

The watch reports its own presence (`appState: watchDirect` while it is on
screen, `inactive`/`background` with the wrist down), and the Mac shows it as
**Watch connected directly** (or **… (screen off)**).

### Connection log

Both ends now say what the connection did, so a watch that "will not stay
connected" can be diagnosed instead of guessed at.

- **On the watch: Settings › Connection Log** — the last 200 lines
  (`CompanionConnectionLog`, kept across launches): the app launching and
  moving between active, inactive and background; the Mac found at an address
  or not found and why; the stream opening (and resuming); it ending, with the
  error and its `URLError` code; each retry and its delay; a stream dropped
  for silence; the background session starting, renewing and ending with
  watchOS's reason. A disconnect line adds how long the stream had been
  silent, how many heartbeats it carried, the scene phase, whether the watch
  had a Wi-Fi address, and the battery level; the battery is also sampled
  every ten minutes. **Send Log to Mac** uploads the log (signed
  `POST /v1/diagnostics`, on your tap only, 3 a minute, 48 KB at most) into
  `companion-watch.log` next to `companion.log` on the Mac.
- **On the Mac: `companion.log`** in `~/Library/Application Support/Uncoil/Logs/`
  (Settings › About › Open Logs Folder, and the debug bundle) — the bridge starting
  and on which port; every stream opening and closing per device (name and
  the id's first eight characters, client kind, how long it was open, and
  why it closed: the device hung up, a send failed, replaced by a new stream,
  revoked, the bridge stopped); and signed requests it refused (unknown device
  or bad signature, clock skew, replay, rate limit), at most once a minute per
  device, path and reason. Probes without credentials are not logged. A
  stream's open line names the peer address and the Mac's interface; its
  close line how long before the last write went out. Every five minutes a
  device is seen, one line counts its traffic: `traffic: Apple Watch (3201617C):
  47 requests, 5 streams, 5 closes, 0 polls in 5 min`.

Neither log ever holds a token, a signature or a request body.

### The watch's screens

Once paired, the watch app is three vertical pages the Digital Crown flips
through (`TabView` with the `verticalPage` style, watchOS 10's own pattern for
a glanceable app, as in Weather or Activity):

1. **Overview** — the screen Return to App keeps up, laid out to be read at a
   glance and to fit a 40 mm screen with one row of accounts before any
   scrolling:
   - **Attention tiles**: *Approve* (permission requests waiting), *Reply*
     (sessions waiting for a message) and *Done* (finished turns nobody has
     looked at on the Mac yet), from `/v1/status`; a session in *Done* is
     not counted again under *Reply*. Sessions waiting on a background
     command get one small line under the tiles when there are any. The
     counts are re-read every 30 s while the app is on screen (answering a
     request on the Mac sends no event) and dimmed while disconnected.
   - **Limits**: one ring pair per account — the outer ring is the five-hour
     window, the inner one the week, both coloured by what is left (green,
     amber at 40% or less, red at 15% or less, the Mac chip's bands), and the
     number is what is left of whichever binds first. A clock badge marks
     figures that are no longer being refreshed, a red badge an account the
     provider refuses; an account with no figures is a dashed ring.
   - The **latest event**, one line; tapping it opens the events page.
   - **Settings › Home Screen** chooses what the overview shows: each account
     on its own switch (hidden accounts leave both the rings and the Limits
     page; they are remembered by the report's stable account id, and an
     account the Mac starts reporting later is shown until hidden — if every
     account is hidden, both places say so and point to this screen), and
     whether the attention tiles and the latest event are shown. It lists
     only the accounts the Mac sends: which those are is the Mac's choice
     (Usage on Devices, below), and this is a second, per-watch layer on top.
2. **Events** — **Waiting on you** first: the permission requests and the
   sessions waiting for input right now, from `/v1/status`, with **Allow** /
   **Deny** or **Reply** where this watch may use them (see Actions from the
   watch) and "Answer on the Mac" where it may not. Then the last 50 events,
   newest first. Tapping the attention tiles on the overview opens this page.
3. **Limits** — a **Refresh** button with its progress and "Updated 12 s ago"
   (the newest figures), then every account and window with a bar, the
   percentage left and the reset ("in 2h 14m", or the provider's own words),
   the plan, and "Not refreshed · 18m ago" for stale figures.

The header sits in the clock's row, in the leading corner: the Uncoil mark,
the Mac's name, the connection dot — green, or amber/red with a word
(*Offline*, *Connecting*, *Revoked*) only when not connected — and a small gear.
The whole header is one button that opens Settings, which starts with the
connection: its state, the Mac's name and address, the last error, and
Reconnect (or Pair Again once revoked). The header stays within 47% of the
screen; where that is too narrow for the name or the word — a 40 mm watch — it
shows just the mark, the dot and the gear (`ViewThatFits`), and the state stays
in its accessibility label. Wider, and watchOS drops the clock from that row,
which an app that stays on screen cannot afford.

**Scroll indicator.** The bar beside the crown was the vertical pager's page
indicator, which also tracks each page's own scrolling and otherwise stays on
screen for as long as a page is shown. The pager sets
`.scrollIndicators(.hidden)`, which reaches every page's `ScrollView`, so the
bar is not drawn at rest.

**Always On.** With the wrist down (`isLuminanceReduced`) the pages lose the
violet gradient and the panel fills, colours drop to about half, nothing
animates, and times step once a minute — the counts and percentages stay.

Usage on the watch needs a Mac that lists the `usage` capability; with an
older Mac the Limits section says to update Uncoil there.

### Limits

- **Same Wi-Fi as the Mac.** The watch reaches the Mac's private address over
  the local network; networks that isolate clients (guest and many office
  networks) block it.
- **Routing through the iPhone is unverified.** When its iPhone is nearby,
  watchOS may send the watch's traffic through the phone over Bluetooth rather
  than its own Wi-Fi. Whether a request to a local address works on that path
  has not been verified; if the watch only connects with the iPhone away (or
  only with it near), that is why. TN3135 recommends testing both, with the
  iPhone's Wi-Fi and Bluetooth turned off in Settings (not Control Center).
- **Background time is bounded.** With In Background on Smart, the watch keeps
  polling with the wrist down while the Mac is busy, for up to an hour after
  Uncoil was last opened; otherwise it checks only through background refresh
  (about every 15 minutes, not guaranteed) until it is opened again. Always
  keeps the earlier hour-after-every-look behaviour.
- The `.local` name is resolved by the system's URL loading; whether watchOS
  resolves `.local` names on every network has not been verified, so the IPv4
  address is the one to type.

### Routes

| Route | Auth | What it does |
|---|---|---|
| `POST /v1/pair` `{code, deviceName, deviceKind?}` | — | Exchanges the code shown on the Mac for a bearer token, plus the Mac's `macID` and `localHostName`. `deviceKind` is `watch` from the watch app; absent (every older iPhone app) means `iphone`. |
| `GET /v1/status` | Signed (or Bearer from an older client) | Snapshot: sessions waiting on you right now, the Mac's name, `macID`, `localHostName`, `capabilities`, `doneSessionIDs` — sessions whose finished turn nobody has looked at on the Mac — `addresses` (the Mac's IPv4 addresses) and `activity` `{runningSessions, lastActiveAt}`; each absent from an older Mac. |
| `GET /v1/poll` | Signed | `{events: [{id, event}], lastEventID, status, usage?, usageTag, nextPollSeconds}`: the events after `Last-Event-ID` (none for a missing or foreign id), the snapshot, and the usage report unless `X-Uncoil-Usage-Tag` still matches. `X-Uncoil-App-State` (`active`, `inactive`, `background`) is recorded as presence. Only offered when `capabilities` lists `poll`. |
| `POST /v1/diagnostics` `{text}` | Signed | Appends the device's connection log to `companion-watch.log` on the Mac. Text only, control characters stripped, 48 KB at most, 3 a minute per device. `200` `{state: "received"}`. Only offered when `capabilities` lists `diagnostics`. |
| `GET /v1/usage` | Signed (or Bearer from an older client) | `{generatedAt, accounts: [...]}` — every account's usage the Mac has read (see Usage below). `404` from a bridge without the usage store. Only offered when `capabilities` lists `usage`. |
| `GET /v1/events` | Signed (or Bearer from an older client) | `text/event-stream`. A heartbeat comment every 15 s; `Last-Event-ID` replays the last 50 events of the current run. `X-Uncoil-Client: app`, `pushProvider` or `watch` says which client it is. Except for `pushProvider`, it starts with a `status` and a `usage` frame, and gets a `status` frame whenever the snapshot changes (`statusFrames`). |
| `POST /v1/presence` `{watchPaired?, watchAppInstalled?, watchReachable?, appState}` | Signed (or Bearer from an older client) | The iPhone reports its Apple Watch and its own app state (`active`, `inactive`, `background`, or `pushProvider` from the Local Push extension); the watch reports `watchDirect` (on screen), `inactive` or `background`, with no watch fields. `204` on success. |
| `GET /v1/hello` | — | `{service: "uncoil", macID, macName, v, pairing: "approval"}` — who is listening, for Find Mac's scan. Nothing in it is a secret: the id is in a header of every response and the name in Bonjour. |
| `POST /v1/pair/request` `{deviceName, deviceKind, requestID, publicNonce}` | — | Asks to pair; the Mac shows the request and waits for Allow or Deny. `202` with `{state: "pending", confirmationCode, expiresAt}`; the same request again is `200` with its state. `400` for an id under 128 bits, `429` over the rate limits, `503` with four requests already waiting. |
| `GET /v1/pair/request/{requestID}` | the request id | `{state}`: `pending`, `approved` (with `pairing`, the same answer as `/v1/pair` — once), `consumed` (collected already), `denied`, `expired`, `failed` (the device list is full). `404` for an id the Mac does not know. |
| `POST /v1/usage/refresh` | Signed only | Re-reads every account's usage within the usage store's policy (see Usage). `202` at once with `{state: "refreshing", accounts}`; the figures arrive as the next `usage` event. `429` with `Retry-After` more than once a minute per device; `403` for a bearer token. Only offered when `capabilities` lists `usageRefresh`. |
| `POST /v1/permissions/{requestID}` `{decision: allow\|deny, nonce}` | Signed only + switch + device grant | Answers one pending permission request (see Actions from the watch). `200` `{state: "answered", decision}`; `403` switch or grant off, or a bearer token; `404` no such pending request; `409` nonce already used, or the agent does not offer that answer; `410` it stopped waiting; `429` rate limit. |
| `POST /v1/sessions/{sessionID}/reply` `{presetID, nonce}` | Signed only + switch + device grant | Sends one of the Mac's preset replies to a session waiting for input. `202` `{state: "sent"}`; `403` (also for a bearer token), `404` (no such preset or session), `409` (not waiting, not running, a reply to it already on its way, nonce reused), `429`. |
| `POST /v1/devices/watch-token` `{deviceName?}` | Signed or Bearer (an iPhone) | A paired iPhone asks for a token for its Apple Watch, which the iPhone hands over WatchConnectivity, so the watch pairs without a code. Answers like `/v1/pair`. Only an iPhone's token may ask (`403` for a watch's); asking again replaces that iPhone's previous watch (its token stops working, its stream is closed); 5 a minute per iPhone. |

Every response — a `401` included — carries the Mac's id in an
`X-Uncoil-Mac-ID` header, and the Bonjour TXT record carries it as `id`. The id
is not a secret and grants nothing; it lets a phone recognise its Mac before it
sends a signed request.

"Signed" is the request signing described under **Request signing** in the
security model below: current clients never put their token on the wire.
"Bearer" is `Authorization: Bearer <token>`, what clients built before signing
send; it is still accepted for the routes that only read.

The Mac keeps **one stream per device and client**: a second `app` stream from
the same iPhone replaces the first (which is closed), and the app and the
extension each have one. After a network change the Mac often still holds the
phone's old connection half-open — it only notices when a write finally fails,
which can take minutes — and a phone reconnecting meanwhile must not be turned
away.

Event body: `{id, ts, kind, projectName?, sessionTitle?, sessionID}`, where
`kind` is `permission`, `input`, `turnDone`, `backgroundWait`, `problem`, or
`test` (the settings page's test button). With **Hide project and session
names** on, `projectName` and `sessionTitle` are omitted. No command text, no
transcript and no tool input is ever sent.

### Usage

`GET /v1/usage` and the stream's `usage` event carry the same body, built by
`CompanionUsageMapper` from the usage store — the figures the Mac already has.
Reading them refreshes nothing.

**Usage on Devices.** Settings › Watch & iPhone lists every account the usage
layer knows — each installed (and usage-supported) agent provider's accounts,
its default login when no account stands for it, and any account already
read — each on its own switch. The choice is stored in `settings.json` as
`companion.hiddenUsageAccounts`: the report account ids
(`<provider>.<account UUID | default>`, `CompanionUsageMapper.accountID`) that
are **not** sent, so an account added later is sent until it is turned off.
The bridge applies it in one place (`deviceUsageReport`, through
`CompanionUsageMapper.filtered`) for both `GET /v1/usage` and the `usage`
event, so a hidden account never leaves the Mac. A change goes out at once:
`usageFilterChanged()` resets the usage throttle and pushes the filtered
report to every connected device. The whole `companion` key is excluded from
interface presets, so the setting needs no classification of its own.
Attention and events are not filtered here — which events reach a device is
already chosen per event with the Watch/iPhone channel in Settings › Attention.

**Refresh from the watch.** `POST /v1/usage/refresh` asks the usage store to
read the accounts again and answers at once. It reads only the accounts the
store's own policy lets be read now (`CompanionUsageRefreshPlanner`): an
account whose credential the provider refused waits out its block (30
minutes), an account failing in a row waits out its backoff, and an account
read in the last minute is not read again. Unlike the Mac's own Refresh
button it never clears a block or a backoff — the watch is not someone at
the Mac who just signed in again — and it is not "user initiated", so a
provider's interactive route is never started. The answer says how many
accounts are being read (zero when none may be); the figures follow as the
next `usage` event, throttled like every other. One refresh a minute per
device; there is no overall limit, which would only let one device lock the
others out — the one-minute gap per account above already bounds how often a
provider is read, whoever asks. Each account is
`{id, provider, providerName, accountName?, plan?, windows, limitReached,
stale, updatedAt, unavailable?, bestEffort}`; each window
`{kind: session|weekly|other, title, usedPercent, resetsAt?, resetNote?}`, at
most four per account. `unavailable` is a code (`notSignedIn`, `signInAgain`,
`noLimits`, `notReported`, `unreadable`, `needsApproval`), never the
provider's text.

What is never sent: the email or organisation from the account's identity,
refresh errors, the source a figure came from, tokens, or paths. An account
is named by its name in Uncoil's account list, and only when its provider has
more than one. With **Hide project and session names** on, account names and
plans are left out too.

The `usage` event is pushed when the report changes: identical figures are
not resent, and changes are sent at most once every 20 s (a burst of refreshes
collapses into the latest report). It carries **no SSE id** — it is state, not
an event, so it never moves `Last-Event-ID` and is never replayed — and it is
not sent to the iPhone's Local Push extension. A client that does not know the
event name skips the frame, so older iPhone and watch apps are unaffected.

Paired devices have a **kind**, `iphone` or `watch`, stored in
`companion-devices.json` with lenient decoding: a device saved before kinds
existed, or with a kind this build does not know, is an iPhone. A watch the
iPhone asked a token for also records that iPhone (`parentID`), which is how a
second request replaces the first. Revoking either is independent.

`capabilities` in `/v1/status` is how a client knows what this Mac offers it:
every device is told `events`, `status`, `presence`, `watchToken`,
`approvalPairing`, `usage` and `usageRefresh`; `permissions` and
`quickReplies` are listed only to a device that may use them right now (the
switch on and the device granted). A client offers nothing the list does not
name, and the Mac checks again on every request.

## Actions from the watch

Two actions reach a session. Both are **off** until turned on in Settings ›
Watch & iPhone › **Actions from Devices**, and each paired device needs its
own grant — **Answer requests** and **Quick replies** beside it in the device
list, also off by default.

### Answering a permission request

**What can be answered depends on how the session asks.** Uncoil runs an
agent one of two ways:

| Session | Where the request is | From the wrist |
|---|---|---|
| A *structured* session — Claude Code over its stream-JSON protocol (`-claude-structured`), Codex over `app-server` (`-codex-app-server`) | Uncoil itself holds it: the agent asked over the protocol, the approval panel shows it, and it has an id (`AgentApproval.id`) | **Allow** (once) and **Deny**, through `AgentSessionControl.respond(toApproval:decision:)` — the call the approval panel uses |
| A *terminal* session — Claude Code, Codex, Gemini, Antigravity and the rest in their own TUI (the default) | The agent's own terminal UI; Uncoil only learns that it is waiting from a one-way hook (Claude Code's `Notification`) | **"Answer on the Mac"** |

Why terminal sessions are not answered from the wrist, after weighing both
ways it could be done:

- **A blocking `PermissionRequest` hook.** Claude Code can ask a hook to
  decide. But Uncoil's hook helper must never block the agent — every failure
  path exits at once, so an Uncoil that is slow, quit or wedged can never
  stall a session — and a deciding hook is the opposite: the agent waits on
  it. It would also change what the agent does for everyone, watch or not
  (a hook that decides replaces Claude Code's own prompt), and it covers one
  provider.
- **Typing the answer into the TUI.** The prompt is drawn by the agent and
  changes between versions (numbered choices, a highlighted default, "don't
  ask again"); nothing tells Uncoil which request is on screen or that it is
  still the one the watch saw. A keystroke that lands after the prompt
  changed — answered at the Mac, a second request in its place — picks
  whatever is highlighted, and Return alone picks the default, which is
  *allow*. Not reliable enough to act on a person's behalf.

So a terminal session's request is shown on the watch with "Answer on the
Mac", and no handle is ever issued for it. Only Allow once and Deny are
offered: "allow for the whole session" stays a decision made at the Mac. The
answer is the agent's own word (`accept` or `decline`), and only one the
agent listed for that request.

On the watch: Allow and Deny on each request under Waiting on you, with
Allow confirmed first; and on the notification, **Allow…** (opens the app,
which asks once more) and **Deny** (answers at once) — the notification
carries the actions only when the Mac lists `permissions`. The result stays
on screen: Allowed, Denied, or why not ("No longer waiting — answered or
withdrawn").

**The watch answers the request it showed, never "whatever is pending
now".** Each row and each notification is bound to the request's handle at
the moment it is shown (a notification carries it in its `userInfo`, read
from `/v1/status` right after the event), and the answer posts exactly that
handle. If the request was answered at the Mac or withdrawn — even if the
same session has asked something new since — the handle is gone and the
watch says "No longer waiting". For a device that may answer, `/v1/status`
also carries `requestSummary`: what the agent asks to do as the approval panel
has it (the tool and its command), one line of at most 80 characters with
control and format characters removed. The Allow confirmation shows it. It is
never sent with **Hide project and session names** on, and never to a device
that may not answer.

### Quick replies

A device may send a reply only by naming one of the presets defined on the
Mac (default: *continue*, *yes*, *no*, *stop*; editable, at most 8, each one
line of up to 40 characters with no control or format characters). The
device sends the preset's id; the text is the Mac's and nothing a device
sends is ever typed. It goes only to a running session whose status is
exactly *waiting for input*, with no permission request open — a terminal
showing a permission prompt never gets one, since the Return at the end of a
reply would choose the prompt's default — and through the prompt bar's own
input path (the provider's own Enter, waiting until the terminal takes input;
a structured session gets a turn). On the watch: **Reply** on a session
waiting for input opens the presets.

A preset is also bounded in Unicode scalars (80) and refused if any character
carries more than four combining marks, so forty visible characters cannot
hide a flood.

**What "waiting for input" has to mean before anything is typed**
(`CompanionReplyEligibility`, `CompanionReplyCoordinator`):

- **A reliable permission signal.** Only sessions that report when they wait
  on a permission answer: structured sessions (they ask Uncoil), and terminal
  sessions whose agent reports through hooks *including* permission waits —
  today Claude Code. Antigravity never reports a permission wait, so its
  "waiting" could hide a prompt; agents with no hooks report nothing. Those
  sessions are never offered replies (`canReply` is absent in `/v1/status`).
- **Positive evidence of a plain prompt.** For a terminal Claude Code
  session, the status must come from Claude Code's `idle_prompt` notification
  (or, from a build that sends no type, its exact "Claude is waiting for your
  input" message). A notification that merely contains "waiting" still shows
  in the sidebar as before, but is not enough to type into.
- **A live process.** The session's process must be alive. Agents are
  launched with `exec`, so the agent is the session's process; when it exits
  the session is marked ended, and there is no shell left behind that a reply
  could run in.
- **One reply at a time, re-checked at every step.** A session with a reply
  on its way — or delivered, until the session leaves *waiting for input*, or
  60 seconds — refuses the next (`409`, `reply_in_flight`). The delivery
  checks the session again right before the text is typed (after waiting up to
  12 s for the terminal's input) and again right before Enter; if it is no
  longer eligible — a turn started at the Mac, a permission prompt appeared —
  it stops there, and the audit log gets `aborted_state_changed` with the
  stage.

### Security of the write routes

- **Two keys, both off by default.** The Settings switch and the device's own
  grant; a revoked device's key stops working at once. The capability is only
  advertised while both are on, and the Mac checks both again on every
  request — a device that cached an old status gets `403`.
- **Signed requests only.** An action must be signed (see **Request
  signing** below); a bearer token is refused with `403` and
  `signature_required` in the audit log, even when it is valid — it crossed
  the network in the clear, and whoever saw it must not be able to act with
  it.
- **Single use, pending only.** A permission request is named by a random
  128-bit handle of the Mac's own, issued in `/v1/status` and never the
  agent's id. It lives exactly as long as the request: answered here, at the
  Mac or withdrawn by the agent, the handle is gone, and a request naming it
  gets `404`. A handle is spent by the first answer whatever happens next.
- **Replay-protected, twice.** The signature's nonce is single-use, and every
  action body also carries a fresh nonce (at least 128 bits) the Mac
  remembers for 15 minutes per device (`409` for one it has seen), so a
  retried or replayed request never acts twice.
- **Rate limited.** Answers: 10 a minute per device, 20 overall. Replies: 6
  a minute per device, 12 overall. Usage refresh: one a minute per device.
- **Audited, within bounds.** Every action carried out or failed is a line in
  the control plane's audit log (`<data>/audit/<date>.jsonl`) with
  `capability: companion`, the action (`permission.allow`,
  `permission.deny`, `session.reply`, `usage.refresh`), the session, the
  decision, the reason, and `device_id`. Refusals are written too, the first
  ten per device per minute; the rest of that minute are counted and written
  as one `audit.suppressed` line (`suppressed=N`) ahead of that device's next
  refusal, so a device knocking in a loop cannot grow the log without bound.
  Values are never logged: no nonce, no handle, no signature; a reply is
  recorded by its preset id.
- **Narrow.** No route takes text, a command, a path or a decision the agent
  did not offer. Nothing reaches `control.sock`, an MCP tool, a shell or a
  PTY directly: an answer goes through `respond(toApproval:)`, a reply through
  the prompt bar's input path.

## Connection status

Uncoil shows whether the watch (and an iPhone) are connected in three places,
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
| on | running | a pairing request waits for Allow or Deny | yellow — "Pairing request" |
| on | running | none paired | yellow — pairing needed |
| on | running | paired, none with a live event stream | yellow |
| on | running | a watch connected directly | green |
| on | running | at least one connected iPhone whose watch is fine | green |
| on | running | no watch connected directly, and every connected iPhone reports a watch without the Uncoil app | yellow |

A connected iPhone's watch is *fine* when the phone reports it reachable,
installed but not reachable (the normal state of a watch app that is not open on
the wrist — notifications still reach it through the phone), that no watch is
paired, or when there is no fresh report. Only "watch paired, app not
installed" degrades. Red is kept for the bridge itself failing; a device that
has not been seen for a long time is yellow, never red.

A watch paired on its own is one row with one line: **Watch connected
directly**, **Watch connected directly (screen off)**, **Watch last seen …** or
**Watch never connected**. Per iPhone, the rows say **iPhone connected** (a live event stream),
**iPhone connected, background delivery on** (the Local Push extension holds a
stream), **iPhone last seen …**, or **iPhone never connected**, and **Watch reachable**, **Watch
not reachable**, **Watch app not installed**, **No watch paired**, or **Watch
status unknown**. A disconnected iPhone's last report says nothing about its
watch now, so its watch reads unknown.

To see each state without devices, launch a UI-testing build with
`-companion-fixture green|yellow|red` (no socket is opened). Green seeds a
watch connected directly; yellow an iPhone whose watch lacks the app:

```bash
".build-cache/DerivedData/Build/Products/Debug/Uncoil.app/Contents/MacOS/Uncoil" \
  -ui-testing -reset-state -fixture demo -companion-fixture yellow -route project \
  -window-width 1100 -window-height 720 -disable-animations
```

## Reconnection

A pairing is a token and the identity of the Mac that issued it — never an
address. The Mac makes a random id once and keeps it in
`companion-identity.json` in Uncoil's data folder (owner-only); restarting
Uncoil, changing networks, getting a new address, moving to another port in
7860–7869 or being renamed in Bonjour all leave it unchanged.

The phone keeps `{macID, deviceID, macName, serviceName, lastHost, lastPort,
localHostName}` in its App Group, and the token in the Keychain. Each round of
reconnecting (`CompanionReconnectPlanner.plan`) tries, in order:

1. every Bonjour service whose TXT `id` is the paired Mac's — whatever its name;
2. the last address and port that worked;
3. the Mac's `.local` name on that port;
4. the rest of the port range on those two hosts, all at once.

Each candidate is first asked `GET /v1/status` **unsigned**; the
`X-Uncoil-Mac-ID` of the answer decides whether it is the paired Mac. Only then
are signed requests sent (the token itself never is). A connection that works is remembered as the new last
address.

**Only a `401` from the paired Mac ends a pairing** — that Mac revoked this
phone, and the app shows "Pairing revoked on the Mac". No route, a timeout, a
`503`, or another Mac at the old address are "not found yet": the app shows
**Reconnecting…**, waits 2, 4, 8, 16, then 30 seconds between rounds, and tries
at once when the network changes (`NWPathMonitor`), when the app comes to the
foreground, and when you tap **Reconnect**. A stream that was open when the
network changed is dropped and reopened rather than left to time out.

A pairing made by the first version (no Mac id) keeps working: it is matched
by its Bonjour name and last address as before, never by a port scan, and it
learns the Mac's id from its first successful connection.

**Why pairing used to break.** The first version stored only the IPv4 address
it resolved when pairing, and every reconnect went to that address and port
alone; Bonjour was used on the pairing screen and nowhere else. A new Wi-Fi
network, a new DHCP lease, or Uncoil starting on 7861 because 7860 was taken
left the phone retrying a dead address with no way back except unpairing and
pairing again.

## Background delivery (Local Push)

This is the iPhone's own, opt-in path ("Also notify on iPhone") and is
unchanged; the watch does not need it. iOS suspends an app soon after it leaves the screen. To keep notifications
coming while the iPhone is locked or the app is closed, the iPhone app uses
Apple's [Local Push Connectivity](https://developer.apple.com/documentation/networkextension/local-push-connectivity):

- The app configures an `NEAppPushManager` with the extension's bundle id
  (`com.gokhantopbas.uncoil.companion.push`), the Wi-Fi networks you list
  (`matchSSIDs`), and where the Mac was last seen (`providerConfiguration`:
  `macID`, `deviceID`, `macName`, `serviceName`, `host`, `port`,
  `localHostName` — never the token).
- While the iPhone is on one of those networks, iOS runs the
  `UncoilCompanionPush` extension (`NEAppPushProvider`). It reads the pairing
  from the App Group `group.com.gokhantopbas.uncoil.companion` and the token from
  the Keychain under the same group, finds the Mac the same way the app does,
  opens `/v1/events` with `X-Uncoil-Client: pushProvider`, and posts each event
  as a local notification — which iOS mirrors to the watch. It reports presence
  as `pushProvider`, and retries at once on iOS's minute timer.
- **No duplicates.** The app keeps its own foreground stream. Both record every
  event id in one log in the App Group (a file under an advisory lock); whoever
  records it first posts the notification. The app's recent list reads the same
  log, so events the extension received while the app was closed are there when
  it opens.
- **On the Mac**, the extension is one more authenticated stream of the same
  device. While it is connected the device row says **iPhone connected,
  background delivery on**. The extension's presence report knows nothing about
  the watch and never overwrites the app's.

**Limits.** Only on the Wi-Fi networks you list — not on cellular, not on other
Wi-Fi, not over a VPN to home. iOS decides when the extension runs (it is
stopped off those networks and may be stopped under memory pressure). The same
plain-HTTP and trust caveats as the app apply.

### The entitlement

Local Push needs `com.apple.developer.networking.networkextension` =
`[app-push-provider]`, a restricted entitlement Apple grants per team on
request: <https://developer.apple.com/contact/request/local-push-connectivity>.
Until it is granted, a provisioning profile cannot carry it and a build that
asks for it fails to sign:

```
Provisioning profile "iOS Team Provisioning Profile: com.gokhantopbas.uncoil.companion"
doesn't match the entitlements file's value for the
com.apple.developer.networking.networkextension entitlement.
```

So it sits behind one build setting in `Companion/project.yml`,
`LOCAL_PUSH_ENTITLED`:

- **`NO` (the default).** The app and the extension are signed with the App
  Group only (`Companion/Entitlements/*-LocalPush-NO.entitlements`); automatic
  signing creates the group. The extension is compiled and signed but **not
  copied into the app**, so the app installs and runs exactly as before. The
  **Background delivery** screen says "Background delivery needs Apple's Local
  Push entitlement" with the request link, and the app keeps its foreground
  stream.
- **`YES`.** Both are signed with `*-LocalPush-YES.entitlements` (App Group,
  `app-push-provider`, and — for the app — Access Wi-Fi Information), the
  `LOCAL_PUSH_YES` compilation condition switches the screen on, and the
  extension is embedded in `PlugIns/`.

Once Apple has granted the entitlement to your team:

```bash
cd Companion
# either set LOCAL_PUSH_ENTITLED: "YES" in project.yml and regenerate, or per build:
xcodegen generate
xcodebuild -project UncoilCompanion.xcodeproj -scheme UncoilCompanion \
  -destination 'generic/platform=iOS' -allowProvisioningUpdates \
  -derivedDataPath ../.build-cache/CompanionDerivedData LOCAL_PUSH_ENTITLED=YES build
```

In Xcode, set `LOCAL_PUSH_ENTITLED` to `YES` in the project's build settings
(or in `project.yml`, then regenerate) and run as usual; Xcode refreshes the
profiles once the team has the entitlement.

### On the iPhone

1. Pair as below, then open **Background delivery** on the main screen.
2. Turn **Background delivery** on.
3. Add the Wi-Fi networks where your Mac is. **Add current network** reads the
   network's name, which iOS only reveals to an app with precise Location
   access: allow **While Using the App** with **Precise** on when asked. If you
   would rather not, type the name in the field below the list.
4. The status reads **Active — connected in the background** while the iPhone
   is on a listed network and the extension is connected; the Mac's device row
   says **background delivery on**.

## Pairing by approval (Find Mac)

The watch pairs without typing anything:

1. On the Mac, **Companion bridge** is on (Settings › Watch & iPhone).
2. On the watch, open Uncoil and tap **Find Mac**. The watch reads its own
   IPv4 address and netmask, and asks every host of that subnet — capped at
   the /24 around it, at most 254 addresses, its own address first and then
   by distance from it — `GET /v1/hello` on 7860, with a one-second timeout
   and at most 48 requests in flight. A host that answers at all on 7860
   (refuses the connection, or is a bridge) is asked on 7861–7869 straight
   away, ahead of the rest of the subnet, for at most 32 hosts; a host that
   never answered is not asked again. Macs are listed as they answer. An
   older Uncoil without the hello (it answers `404` with its id header) is
   listed as **Older Uncoil — pairs with a code**.
3. Tap your Mac. The watch sends `POST /v1/pair/request` with its name, a
   request id (32 random bytes, base64url) and a public nonce, and shows
   **Approve on your Mac** with a four-digit code.
4. The Mac shows the request — a notification with **Allow** and **Deny**, a
   **Pairing requests** card in the sidebar dot's popover, and the same in
   Settings › Watch & iPhone — with the same code, and the dot turns yellow:
   **Pairing request**. Allow it if the codes match.
5. The watch polls `GET /v1/pair/request/{requestID}` every 1.5 seconds; the
   first poll after Allow returns its token (and the device is added then),
   and the watch connects. Deny shows **Denied on the Mac**; no answer within
   two minutes shows **No answer in time**. Both offer **Try Again**.

Measured in the watchOS simulator (Apple Watch SE 40 mm, watchOS 11.5) on a
home /24: the Macs on the network were listed within a second of tapping Find
Mac — including one on 7861, its 7860 being taken — and the whole scan ended
in 6.2 seconds, most of it waiting out addresses where nothing answers. A
real watch's Wi-Fi is slower; expect the list in a few seconds.

To try it in the simulator without touching your own Uncoil data, run a
bridge from the test suite: `CompanionSimulatorHarnessTests` (skipped unless
`TEST_RUNNER_UNCOIL_SIM_HARNESS_DIR` names a folder) listens on 7860–7869 on
every interface with an in-memory device list, logs to `harness.log` in that
folder, and is driven by creating files there — `approve`, `deny`, `publish`
(a test event), `events` (a burst of every kind, with long names), `usage`
(change the usage figures and push them), `offline` / `online` (stop and
restart the listener), `permission` (put the answerable fixture request back),
`stop`. With `TEST_RUNNER_UNCOIL_SIM_HARNESS_FIXTURE=1`
it also answers `/v1/status` and `/v1/usage` with fixture data: sessions in
every attention state, and accounts at 0% and 100%, stale, refused,
unavailable, best effort and with long names. In that mode both actions are
on and every paired device is granted them: one permission request is
answerable (as a structured session's would be), one is a terminal's, two
sessions take a preset reply, and Refresh brings new figures after three
seconds — each logged (`ANSWERED`, `REPLY`, `REFRESH`, `AUDIT`), never acted
on. Debug builds of the watch app
accept `-uncoil-find-mac` (open Find Mac on launch), `-uncoil-pick-mac <name>`
(pick that Mac once the scan ends), `-uncoil-no-notification-prompt`,
`-uncoil-page events|usage` (the page to open on),
`-uncoil-luminance-reduced` (the Always-On look, which the simulator cannot
produce) and `-uncoil-dynamic-type <size>` (e.g. `accessibility2`); release
builds contain none of them.

**Other Options** on the first screen keeps the earlier ways: **Enter
Address** and **Enter Code** (the six-digit code), and the iPhone's **Send to
Watch** / **Pair Watch Without a Code**.

### Security of approval pairing

- **Nothing is issued without a click on the Mac.** A request only creates a
  pending entry; the token is made when the device collects it after Allow,
  and handed out exactly once — every later poll reads `consumed`. An allowed
  request nobody collects within a minute expires without a token ever
  existing.
- **The request id is the device's secret.** It is at least 128 bits (the
  Mac refuses shorter ids or anything but base64url; the watch uses 256),
  travels only in the request body and the poll path, and is never shown,
  logged or put in a notification — the Mac's UI and the notification's
  actions name a request by a separate random handle of the Mac's own.
  Polls for ids the Mac does not know are limited to 30 a minute per
  address.
- **The confirmation code** is four digits from SHA-256 of the request id and
  the public nonce, computed by the watch and the Mac on their own. It tells
  the person at the Mac which request is the watch in their hand; another
  device asking at the same moment shows a different code. It is not a
  secret and does not authenticate anything by itself — the click does.
- **Bounded.** Requests expire after two minutes; at most four wait at once;
  3 a minute per address and 10 a minute overall. Names are cut to one line
  of 48 characters with control and format characters removed. Only while
  the bridge runs: stopping it drops every request and its notification.
- **`/v1/hello` reveals nothing new**: the Mac's id (already in a header of
  every response) and its name (already in Bonjour).
- **Same caveat as the rest of v1**: plain HTTP on the local network.
  Someone who can watch the Wi-Fi traffic can read the request id, and race
  the watch to the token after you click Allow, exactly as they could read a
  token from any later request. Use it on networks you trust.

## Pairing

On the Mac: **Settings › Watch & iPhone**, turn on **Companion bridge**. The
watch normally pairs with **Find Mac** (above). For the code, **Show pairing
code**; the page (and the status popover) also shows the address and port to
give the watch.

**The watch, with a code** (no iPhone pairing needed — under **Other
Options** on the watch):

1. Give the watch the Mac's address — either in the iPhone app (**Send to
   Watch** next to the Mac it found, or type the address there), or on the
   watch under **Enter Address** (the IPv4 address shown on the Mac, and the
   port from the picker).
2. On the watch, **Enter Code** and type the six digits on the keypad.
3. The watch gets a token of its own and appears on the Mac as a separate
   device, kind watch.

**The watch, without a code** (the iPhone paired first): in the iPhone app,
pair the iPhone (optional section **This iPhone**), then tap **Pair Watch
Without a Code**. The iPhone asks the Mac for the watch's token
(`POST /v1/devices/watch-token`) and sends it with the address over
WatchConnectivity; the watch connects as soon as it receives it.

**The iPhone** pairs the same way it always did (pick the Mac or enter its
address, type the code). It then only helps set up the watch unless **Also
notify on iPhone** is on.

Either way, the Mac answers with a 256-bit random token. The device keeps it
in its Keychain (the watch in its own); the Mac keeps only its SHA-256, in
`companion-devices.json` in Uncoil's data folder (owner-only permissions).
You pair once: the device finds the Mac again after a network change or a
restart on its own (see Reconnection).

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
  Anyone who can watch your Wi-Fi traffic can see the events and the
  snapshots, and with them project and session names unless you turn on
  **Hide project and session names**. Use it on networks you trust.

### Request signing

Current clients — the watch app, the iPhone app and its Local Push extension
— never send their token. Every request carries four headers instead:

| Header | Value |
|---|---|
| `X-Uncoil-Device` | the device id the Mac issued at pairing |
| `X-Uncoil-Timestamp` | Unix seconds, from the device's own clock |
| `X-Uncoil-Nonce` | 24 random bytes, base64url |
| `X-Uncoil-Signature` | base64url `HMAC-SHA256(key, canonical)` |

```
key       = HKDF-SHA256(ikm: SHA256(token), salt: "uncoil-companion",
                        info: "uncoil-companion-request-signing-v1", 32 bytes)
canonical = METHOD "\n" PATH "\n" TIMESTAMP "\n" NONCE "\n" hex(SHA256(body))
```

The Mac recomputes the HMAC with the key derived from the SHA-256 of the
token it stored at pairing and compares in constant time (an unknown device id
costs the same work, under a throwaway key); then checks the timestamp is
within ±120 seconds of its clock and that the nonce has not been used by that
device in the last 4½ minutes (a device that signs more than 512 requests in
that time is told to slow down; a live nonce is never forgotten to make room).
Method, path, time, nonce and body are all covered: a request signed for one
session, one decision or one route is refused if anything in it changes.
A timestamp outside the window is answered `401` with
`X-Uncoil-Auth-Error: clock_skew`, which the device reports as "check the
time" rather than "unpaired"; a replayed nonce is `409`. The device signs with
its own clock, never one a response told it: a device that adopted a time
from the network could be made to sign a request dated in the future for
someone to send later.

**Migration.** The key is derived from SHA-256(token) — exactly what the Mac
has always stored — so every device paired before signing existed signs with
its existing token, and the Mac verifies it, **without pairing again** and
without the token crossing the network again. Older clients that still send
`Authorization: Bearer` keep reading (`/v1/status`, `/v1/usage`,
`/v1/events`, `/v1/presence`, and an older iPhone asking for a watch token),
but their actions are refused until the app on that device is updated.
Updated clients only sign; they do not fall back to a bearer token for a Mac
that does not understand signatures (an older Uncoil answers them `401`),
because a fallback is exactly what someone posing as the Mac would ask for.
Update the Mac and the devices together.

**What signing does not cover**, and stays a reason to use the bridge only on
networks you trust:

- **Pairing hands the token over in the clear, once.** The answer to
  `/v1/pair`, to an allowed `/v1/pair/request/{id}` and to
  `/v1/devices/watch-token` carries the new token as plain HTTP. Someone
  recording the network at that moment can derive the device's key and act
  as it while its grants are on. Pair on a network you trust; revoke and pair
  again if you are not sure. The same is true of every token that was sent
  as a bearer header before signing — including a device that has not been
  updated yet, which keeps sending its token on every read.
- **Responses are not signed or encrypted.** Someone who can read the
  traffic reads the snapshots and events; someone who can change it (an
  active attacker on the network) can show a device a false snapshot or drop
  its requests. Signing stops them from acting as the device, not from
  lying to it.
- **The device file is now verification material.** `companion-devices.json`
  (owner-only, `0600`) holds SHA-256(token) per device, and that is enough to
  derive the signing key. Anything that can read your files as you can sign
  as your devices — though such a program could already do far more.
- **Timing.** A signed request is good for its two-minute window; one
  delayed in transit (not replayed) within it is still accepted, once.
- **A narrower surface than the control plane.** The bridge never reaches
  `control.sock`, a PTY or an MCP tool. It reaches a session only through
  the two actions above, each off until switched on and granted per device.
  Requests without a valid signature (or, for the read routes, token) get
  `401`. The parser refuses anything outside its subset (no chunked
  bodies, 8 KB of headers, 64 KB of body, 12 connections, 2 streams per device).
- **Delivery to the iPhone is best-effort, and off by default.** iOS suspends an app soon
  after it leaves the screen, and a suspended app's connection carries nothing.
  Without background delivery, notifications arrive while the iPhone app is
  open or was just in use. With it, they also arrive while the phone is locked,
  on the listed Wi-Fi networks. The iPhone posts each event as a local
  notification, and iOS mirrors those to the watch when the phone is locked and
  the watch is on your wrist. Delivery away from those networks would need push
  notifications through a relay, which is a later stage.
- The watch app connects to the Mac itself, over the same plain HTTP, while
  it is open. Its token travels from the iPhone only over WatchConnectivity
  (end-to-end encrypted between a phone and its paired watch), as a message or
  a user-info transfer — never in the persisted application context, which
  carries only the address. A watch token cannot mint further tokens.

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
4. Open Uncoil on the watch, allow **Notifications** when asked after
   pairing, and pair as described above. Then set **Return to App** for Uncoil
   on the watch (see above). The iPhone app asks for **Local Network** to find
   the Mac; it asks for **Notifications** only if you turn on **Also notify on
   iPhone**.

The default build carries the App Group `group.com.gokhantopbas.uncoil.companion`
on the app and the extension; automatic signing registers it for your team.
With your own bundle ids, change the group in `Companion/Entitlements/` and in
`CompanionShared.appGroup` (`Companion/Common/SharedStore.swift`) to match.

The watch app and its complications (`UncoilCompanionWatchWidgets`,
`com.gokhantopbas.uncoil.companion.watchkitapp.widgets`) share a second group,
`group.com.gokhantopbas.uncoil.companion.watch`
(`Companion/Entitlements/UncoilCompanionWatch*.entitlements`). Rename it
together with the bundle ids, and in `CompanionWidgetSnapshot.appGroup`
(`Shared/CompanionWidgetSnapshot.swift`). Registering a new group needs an
Apple ID signed in to Xcode (Settings › Accounts): a command-line build with
`-allowProvisioningUpdates` and no account fails with "No Accounts" and
"Provisioning profile … doesn't include the App Groups capability".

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
  iPhone and pair again. Nothing else shows this — a network problem reads
  **Reconnecting…**.
- **"Reconnecting…" does not end.** The phone cannot find the Mac by Bonjour,
  its last address, its `.local` name or the port range: check that the bridge
  is on and both are on the same network, and that the network does not isolate
  clients. You do not need to pair again.
- **Background delivery never turns Active.** The iPhone must be on one of the
  listed networks (the name must match exactly, including case), and the build
  must carry the Local Push entitlement — the screen says so when it does not.
- **Nothing arrives on the watch.** Check that the event's **Watch/iPhone**
  channel is on in Settings › Attention, set In Background to Smart or Always
  (and Return to App), and use **Send test notification**. The Mac's device row
  should say **Watch connected directly**. Then read both logs: the watch's
  Settings › Connection Log says whether it found the Mac and why its stream
  ended; the Mac's `companion.log` whether a stream opened at all, and why
  requests were refused.
- **Find Mac finds nothing.** The bridge must be on, the watch on the same
  Wi-Fi as the Mac (not only connected through its iPhone), and the network
  must not isolate clients. **This watch has no Wi-Fi address to scan from**
  means watchOS reported no Wi-Fi address — the watch is probably using its
  iPhone's connection; turn the iPhone's Bluetooth off for a moment, or use
  **Other Options › Enter Address** with the address Settings shows. A Mac
  listed as **Older Uncoil** runs a version without Find Mac: pair it with
  the code.
- **The watch says "Reconnecting…" and never connects.** It must be on the
  same Wi-Fi as the Mac. Check the address on the watch (Settings in the watch
  app) against the one the Mac shows; type the IPv4 address rather than the
  `.local` name. If it only fails with the iPhone nearby (or only away), see
  "Routing through the iPhone is unverified" above. **Reconnect** tries at
  once.
- **"Pairing revoked on the Mac" on the watch.** The watch was revoked, or the
  iPhone asked for a new watch token. Tap **Pair Again**.
