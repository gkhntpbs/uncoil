# Changelog

All notable changes to Uncoil are recorded here.

Uncoil follows [Semantic Versioning](https://semver.org). The `0.x` series *is*
the beta: features bump the minor, fixes bump the patch, and `1.0.0` will be the
statement that the app is out of beta. Each released section's body is used
verbatim as the GitHub Release notes and as the in-app update notes, so the
release notes are written once, here.

Uncoil has two update channels and one history. A **Stable** release opens a
`## [x.y.z] - DATE` section; an **Edge** release — a build published before
acceptance, to people who chose Edge in Settings › About — opens
`## [x.y.z-edge.BUILD] - DATE`. Work in progress accumulates under
`## Unreleased` until one of the two claims it. When an Edge line is promoted
to Stable, its sections are folded into the one stable section that release
publishes: the Edge headings are how a build was announced, not a second
history to maintain. The website lists the stable sections at `/releases/` and
the Edge builds at `/edge/`, straight from the signed feed.

## Unreleased

## [0.6.0-edge.11] - 2026-12-08

### Added

- Project notes. Each project page has a Notes panel that is always there,
  for the project's own context: free text, labelled fields, links, prompt
  snippets and checklists, with tags and pinning. Notes are kept with Uncoil's
  data, never in the repository.
- Insert from notes. A notes button in every session's title bar, and ⇧⌘K,
  opens a searchable picker over the project's notes. ⏎ types a field, a
  snippet or a whole note into the prompt, ⌥⏎ adds its label, and ⌘⏎ also
  sends it.
- Agents can read a project's notes through `uncoil_projects list_notes` and
  `get_note`, for their own project only. They cannot write notes. A note or
  block can be hidden from agents.
- Project vault. Each project page has a Vault panel for test accounts,
  passwords, API keys and one-time codes (TOTP). Values are stored in the macOS
  Keychain and never in Uncoil's files. Revealing, copying or inserting a value
  asks for Touch ID or your password. Copied values are cleared from the
  clipboard after 30 seconds.
- Each vault item has its own agent access: Never (the default), Ask each
  time, Sessions of this project, or Specific sessions. Agents read items
  through a new `uncoil_vault` MCP tool. The tool is off until you grant
  `vault.list` and `vault.read` to a session. Every agent read is recorded
  with which session asked and the result, but never the value.
- Vault values also appear in the notes picker. A secret is only ever typed
  into the prompt, never sent in the same keystroke. The first time, the
  picker warns that the value will stay in the agent's transcript.

- Pinned pages at the top of the sidebar, in the style of a browser's pinned
  tabs: tiles for Uncoil's own pages, fixed while the project tree scrolls
  under them. Economics and Extensions are pinned to start with. Drag a tile
  onto another to reorder, or right-click one to remove it. Settings ›
  Sidebar adds and removes pages, and can also turn on a search field above
  the tiles that opens the command palette. The search field is off by
  default.
- Pinned pages open inside the window instead of a window of their own. The
  project list slides away to the left and the page's own sections take its
  place in the sidebar; a Home button beside the sidebar toggle brings the
  projects back, with the project or session you left. Selecting a project or
  session also returns home. The command palette opens Extensions the same
  way; the Extensions menu still opens its separate window.
- The title bar shows a button only when nothing else on screen does its job:
  Home only away from home, and the search button only while the sidebar's
  own search field is out of sight.
- An Economics page, opened from its tile. It shows your time and your
  agents' time per project and per agent, for today, the last 7 days or the
  last 30 days. It also shows how long agents were at work, the agent-hours
  summed across sessions, and how long they waited on you.
- Economics reads your agents' history. Claude Code and Codex transcripts,
  including those of other account profiles, are read in the background
  from where the last pass stopped. Work done before recording began or in
  another terminal now counts, filed under the project whose folder it ran
  in. Only times, folders, model names and token counts are kept; nothing
  that was said. Where Uncoil measured a session itself, the measurement
  wins, so no session is counted twice.
- Economics shows what your agents' tokens would cost at API prices, per
  project and per model. This is not what a subscription charged. Claude
  prices come from Anthropic's price list. Codex prices come from
  third-party reports and are labelled as such. Models without a known price
  are counted in tokens and shown as unpriced.
- An hourly rate prices your time. Each project can also have its own rate.
  A new rate is a new record, so work already priced keeps its rate unless
  you choose to reprice it.
- Economics follows only the projects you choose, through "Choose Projects…"
  in its sidebar or in its settings. Each one is personal or work. The
  sidebar shows each group's total and every project in it. A group opens
  as one page, and a project opens on its own.
- Economics follows the main sidebar's folders, with their icons and
  colours, nested as they are there. A folder opens to list what it holds,
  and its page counts its projects together. Groups you make yourself still
  work beside the folders, and the folders can be switched off. "Choose
  Projects…" can search projects, folders and groups, and shows the folder
  each project sits in.
- A calendar in Economics, by weeks, month or year. Each day shows a chip
  for every project worked on, in the project's own colour, with its time
  and value, and the payments and invoices of that day. A week ends with its
  total and how much of each weekly limit it used.
- Client billing in Economics. Record invoices and payments for a project,
  folder or group, and see what was billed, what came in, what is still to
  come, and how much work has not been billed yet.
- Agent time counts as your work. An agent working on a project while you
  are not is valued at your hourly rate, so a project's work value includes
  what agents did for you. It can be switched off in Economics settings.
  Plans and expenses are shown apart, as what you spent.
- "Your time, at a glance" on the Economics overview: client work against
  your own projects and time by project as rings, with a few plain
  sentences about the range, including how much room the pace leaves to rest.
- Subscriptions can be tied to one account and marked as paid by your
  company. A company plan is never counted as your spending, and the
  Accounts panel shows how much of each plan went to work and how much to
  your own projects. Weekly limits are recorded as Uncoil reads them, so
  each project's share of a week's limit can be shown.
- Amounts in Economics are written the way their currency's country writes
  them, with cents, and the dollar value beside them.
- Project groups in Economics. Put projects that belong together, such as a
  product and its apps, under one name. A group's work is counted once
  however many of its projects ran at the same time, and it can carry
  expenses of its own. In the sidebar and in the overview a group opens to
  list its projects, and each one still opens on its own. A group is
  personal or work as a whole.
- The Economics overview is one summary panel instead of eight cards:
  - the total cost and what it is made of;
  - beside it, API value, time, and how many times over the plans paid for
    themselves;
  - below, the project tree with plans and models beside it.
  An empty range keeps the same layout, filled with dashes, and offers the
  longer ranges.
- Every record in Economics' settings can be changed or deleted: hourly
  rates, with the day each one starts; subscriptions, with an optional end
  date; one-off expenses (a domain, a font, a server) for a project or
  shared; and model prices. A price you set covers models the table has no
  price for, and corrects the ones it has. A change replaces the old record
  rather than rewriting it, so the history stays explainable.
- Economics lists your projects in its sidebar. Clicking one opens that
  project's own figures:
  - its time and total cost;
  - your time's value, its share of your plans and its API value;
  - a day-by-day breakdown and its models.
  Settings sit at the bottom of the sidebar, and the range picker (today,
  7 days, 30 days, 12 months) moves to the title bar.
- Subscriptions. Enter the plans you pay for (Claude, ChatGPT/Codex or
  anything else). Each plan's cost over the range is set against what its
  agent's work would have cost on the API, as a multiple. It is shared out
  among projects by how much of that work each used. Plan cost no work
  accounts for stays visible as unused.
- Your country sets the currency. Every amount is converted at the exchange
  rate of its own day. Rates come from the European Central Bank's free data
  API. In Türkiye, today's rate comes from the Central Bank of the Republic
  of Türkiye. Annual inflation comes from the World Bank, and you can type
  your own figure instead. The rate card shows how much your rate has lost
  to inflation since you set it. Only currency and country codes are sent,
  and no account or key is needed.

### Changed

- A session's header and a project's header are now the window's title bar.
  Each is one compact line in the title-bar row, aligned with the traffic
  lights, instead of a card below it, so the terminal gains about 85 points of
  height. Everything the cards showed is still there. A long session or
  project name is shortened, with the full name on hover, so it no longer
  squeezes the account, limit and branch beside it. The session's account,
  branch and worktree give way one at a time as the window narrows. The gaps
  between controls still move the window, and double-clicking them zooms it.
  A session popped out into its own window has the same title bar, and its
  leading button returns the session to the main window.
- The title bar's run button shows what the run is doing: a spinner while it
  starts, a stop button while it runs, and a red warning when it failed or
  exited with an error, which opens the run's log. Right-click it to run,
  stop, restart or open the log. Projects have it in their title bar too.
- The sidebar's tiles and rows line up. They share one inset from the
  sidebar's edges and one corner radius. A session group no longer has a
  filled background of its own. The lines connecting a project to its
  sessions now drop from the middle of the project's icon.
- Corners nested inside other rounded surfaces now follow a concentric
  system: the inner radius is the outer radius minus the inset between them.
  This applies to tab tracks, list rows inside panels, rows inside popovers
  and similar cases, so the gap between the two curves stays even all the way
  around.
- Economics foundation: Uncoil now records how long you and your agents work
  on each project, on this Mac only. Agent time comes from session status, and
  your own time from prompts and keystrokes, with a five-minute idle window, so
  agents running in parallel never add to your hours. Sleep, screen lock and
  switching users pause recording. After a crash, time is recovered up to the
  last minute it was confirmed. History is kept in an append-only local
  database and is included in backups.
- Apple Watch keeps receiving in the background: In Background (in the
  watch's Settings) keeps checking with the Mac with the wrist down or another
  app in front, for up to an hour after Uncoil was last opened. On Smart, the
  default, it does so only while agents work on the Mac and stops when the Mac
  is idle, out of reach, or the watch is in Low Power Mode or under 20 %
  battery; Always keeps checking regardless; Off never does. A background
  refresh checks about every 15 minutes in between. Notifications that arrive
  meanwhile show as the watch's full notifications.
- Uncoil complications for the Apple Watch: circular, corner, rectangular and
  inline, showing how much of an account's limit is left and how many sessions
  wait on you. Pick the account in the face editor, or leave it on the
  tightest limit. Figures dim with their time after 20 minutes without news
  and blank after two hours; tapping opens Uncoil on the right page. Settings
  › Complications › Hide Names shows providers only.
- Send Log to Mac in the watch's Settings › Connection Log uploads the watch's
  connection log to the Mac, into `companion-watch.log` next to
  `companion.log`; only when you tap it.
- Full-screen alerts on the Apple Watch: an event that arrives while Uncoil is
  on screen comes up as a full-screen card instead of the small banner at the
  bottom, with Allow… and Deny, quick replies, Open and Dismiss where they
  apply. Several events queue, newest first.
- Edit the Apple Watch home screen: Settings › Home Screen on the watch hides
  accounts you do not use from the usage rings and the Limits page, and can
  hide the attention counts or the latest event.
- Choose on the Mac which accounts' usage reaches your devices: Settings ›
  Watch & iPhone › Usage on Devices lists every account with a switch. Hidden
  accounts are never sent, new accounts are sent until you turn them off, and a
  change reaches connected devices at once. The watch's own Home Screen
  settings now only list the accounts the Mac sends.
- The Apple Watch header (mark, Mac name, status dot and a small gear) is one
  button that opens Settings, which now starts with the connection's state,
  address and a Reconnect button.
- Connection logs for the Apple Watch: the watch keeps a log of its
  connection (Settings › Connection Log), and the Mac writes every stream
  opening and closing, with the reason, to `companion.log`.

- Refresh usage from the Apple Watch: the Limits page has a Refresh button
  with its progress and how long ago the newest figures were read. The Mac
  reads only the accounts its own refresh policy allows now — an account whose
  sign-in was refused, or that keeps failing, waits as it would anyway — at
  most once a minute per device.
- Answer permission requests from the Apple Watch: Allow (confirmed first) or
  Deny on a request, on the watch and on its notification. Off by default:
  turn on "Allow the watch to answer permission requests" in Settings ›
  Watch & iPhone and allow each device in the device list. Works for sessions
  that ask Uncoil itself (structured Claude Code and Codex sessions); a
  request an agent asks in its own terminal says "Answer on the Mac".
- Quick replies from the Apple Watch: send one of the replies defined on the
  Mac (continue, yes, no, stop by default; editable) to a session waiting for
  input — never text typed on the watch. Off by default, with its own switch
  and per-device permission. Every answer and reply is written to the audit
  log with the device that sent it.

- The Apple Watch app has a new home: three pages the Digital Crown flips
  through. The overview shows how many sessions want permission, a reply, or
  have finished a turn you have not looked at, a ring pair per account with
  how much of its five-hour and weekly limits is left, and the latest event;
  the next pages list the events and every limit with its reset time. The
  big title is gone: the Uncoil mark, the Mac's name and a connection dot sit
  in the clock's row, and the dot only gains a word when something is wrong.
  The screens dim for Always On and fit every size from 40 to 49 mm. Usage
  needs this version of Uncoil on the Mac as well: the bridge now answers
  `GET /v1/usage` and pushes changes to the watch, throttled — account names
  and plans only, never emails, and none of that with Hide project and
  session names on.
- Pair the Apple Watch without typing anything. On the watch, **Find Mac**
  scans the Wi-Fi network for Uncoil (the watch has no Bonjour, so it asks
  its neighbours over HTTP; Macs are listed within a second or two), and
  tapping your Mac asks it to pair. The Mac shows the request as a
  notification with Allow and Deny, in the sidebar dot's popover and in
  Settings › Watch & iPhone, with a four-digit code the watch shows too; the
  dot turns yellow while a request waits. Allow it and the watch connects.
  Requests expire after two minutes, are rate-limited, and hand out their
  token once. Entering the address and the six-digit code stays under
  **Other Options** on the watch.
- Watch & iPhone companion. Turn on the bridge in Settings › Watch & iPhone
  and pair an iPhone with a six-digit code; Uncoil's notifications (waiting for
  permission, waiting for input, turn done, waiting on a background command,
  problems) then reach the iPhone app on your local network, and your Apple
  Watch through it. Each event has a new Watch/iPhone channel in Settings ›
  Attention, project and session names can be hidden, paired devices can be
  revoked, and a test button checks the link. Notifications only: nothing on
  the phone or the watch can control a session. The link is plain HTTP on the
  local network behind a pairing token, and notifications arrive while the
  iPhone app is open or was just in use. The iPhone and Watch apps are built
  from source for now; see `docs/current/COMPANION.md`.
- Watch & iPhone connection status at a glance. A small dot in the sidebar
  footer turns green while a paired iPhone is connected and its watch is fine,
  yellow when no iPhone is connected, none is paired yet, or the watch app is
  missing, and red when the bridge could not start; hovering or clicking it
  opens the status popover described below. The menu-bar menu has
  a matching Watch & iPhone section, and the settings page shows each device's
  iPhone and watch state. The iPhone app now reports its watch's state to the
  Mac; an older iPhone app keeps working and its watch shows as unknown. All of
  it is hidden while the bridge is off.
- Background delivery for the iPhone companion, through Apple's Local Push
  Connectivity. On the Wi-Fi networks you list in the iPhone app, iOS keeps a
  small extension connected to your Mac while the phone is locked or the app is
  closed, and notifications (mirrored to the watch) arrive as they happen. It
  needs a restricted entitlement Apple grants on request; until a build carries
  it, the iPhone app explains what is missing and links to the request form,
  and the Mac shows "background delivery on" for an iPhone whose extension is
  connected. An event the app and the extension both receive is shown once.
- A Watch & iPhone status popover on the sidebar dot. Rest the pointer on the
  dot and it opens after a moment, staying while the pointer is over the dot or
  the popover; click the dot to pin it until you click it again, click
  elsewhere, or press Escape. It shows the overall state in words (Connected,
  Waiting for iPhone, Pairing needed, Watch app missing, Bridge stopped) with a
  one-line reason and the address the bridge listens on, one card per paired
  iPhone with its connection and its watch's state, and three actions: Send
  Test Notification, Show Pairing Code (the code and its countdown appear right
  there) and Open Settings. It updates while open, and follows Reduce Motion and
  Increase Contrast. Opening Settings, which the dot's click used to do, is now
  the popover's last button.
- The Apple Watch connects to your Mac directly. The Uncoil watch app pairs
  with the Mac's six-digit code on a small keypad on the watch (or the iPhone
  app pairs it for you, with no code), gets a pairing of its own, and holds the
  event stream over Wi-Fi itself while it is open: every event plays a haptic,
  appears in the watch's list and is posted as a watch notification. Set
  Settings › General › Return to Clock › Uncoil › Return to App on the watch
  and it stays open; the app shows this tip once. It reconnects on its own
  ("Reconnecting…"), and events missed while it was closed arrive when it opens
  again. The iPhone no longer needs to be open, unlocked or nearby: its app is
  the watch app's installer and a setup helper ("Send to Watch" hands over the
  Mac's address), and its own notifications are now opt-in ("Also notify on
  iPhone", off by default) so nothing arrives twice. On the Mac, a watch is a
  device of its own — "Watch connected directly" in the popover, the menu and
  Settings — and turns the dot green. Settings and the popover show the Mac's
  local address and port to type on the watch. The watch must be on the same
  Wi-Fi as the Mac.
- A Fix button for Claude usage that is waiting on Claude Code's one-time
  "trust this folder" question. It reads usage again, and if Claude Code is
  still asking, opens `claude` in Uncoil's usage folder under that account so
  you can choose "Yes, I trust this folder" once. "Copy command" gives the same
  step for your own terminal. Uncoil never edits Claude's settings itself.
- A "Usage troubleshooting" list in Settings › General shows whether usage can
  be read for each Claude account, with Fix beside any account that needs the
  approval. While one does, the Settings button shows a badge that opens this
  list.
- The onboarding Accounts step shows "Usage reading: Ready" or "Needs one-time
  approval" under each signed-in Claude login, checked in the background.
- Antigravity CLI (`agy`), Google's successor to Gemini CLI, as an agent of its
  own. Its hooks report session start, thinking, tool calls and finished turns,
  so its status is read rather than guessed; it resumes its own conversation
  with `--conversation`; its working modes (Plan, Accept Edits, Auto,
  Dangerously Skip Permissions) and its MCP servers in
  `~/.gemini/config/mcp_config.json` are managed like the other agents'.
  Antigravity sends no event while it waits for a permission answer, so its
  sessions never show "Waiting for permission" — the agent's page and the
  notification settings say so.
- Installing Antigravity from Uncoil. Its installer is a script from the
  internet, so every install asks first: it shows the command and where it
  comes from, downloads the script so you can see its size and SHA-256, and
  only runs that file — in a terminal you can watch — when you click Run.
- A migration from Gemini CLI to Antigravity CLI, offered and never automatic.
  It previews every change (default agent, presets, launcher, Uncoil Auto,
  sessions to convert or keep, hooks, MCP servers that can be carried over),
  backs up Uncoil's settings and sessions first, and can be undone. Extra
  arguments are listed to re-enter rather than copied, running sessions are
  left alone, and a project's `.gemini/skills` rename is its own separate
  button.

- Settings › Attention, a page of its own for how a session that wants you is
  marked. Every trigger — permission request, waiting for a reply, turn done,
  background command, sub-agents working, problems, other unread events — has
  its own switch for marking the row, its status dot, whether it moves, its
  colour (status, palette or custom), its indicator and its priority. The
  indicator can be a border, a wash, both, a leading bar, a dot, an inner glow
  or nothing, with its width, corners, strengths and sizes adjustable; motion
  has its cycle length, a breathe, linear or blink curve, a cap on how many
  rows move at once, and an optional stop after a number of cycles or seconds.
  A live preview row shows the result, "Mark permission requests only" is one
  click, and "Reset Attention to Defaults" undoes it all. The page says which
  agents can never reach a trigger (Antigravity sends no permission event;
  agents without live status only reach turn-done, problem and unread).
- Notification channels: banner, sound, Dock badge, Dock bounce (off by
  default) and menu-bar count, each switchable globally and per event. The
  Dock badge counts sessions you have not looked at yet and clears as soon as
  you do. With the banner off, an event's sound can still play on its own.
- Choose what clears a mark: looking at the session (optionally for a few
  seconds), only replying, or only the state changing.
- Each surface — sidebar rows, status dots, the Attention Center bell, the
  menu-bar icon — can drop colour, and the rows and dots motion, on their own.
- VoiceOver reads a marked row's state and whether it is unread.
- Interface presets in Settings › Interface Presets: named sets of interface
  settings (theme, attention, notifications, menu bar, sidebar, quick launch,
  terminal and shortcuts) that you apply in one click and undo in one more.
  Five ship with Uncoil: Default, Quiet (long-lived sessions), Permission
  only, Loud and Reduced motion. Quiet is for keeping many sessions open: no
  motion and no sound, and only permission requests and problems mark a row
  or show a banner.
- Save the current settings as a preset, choosing which sections it keeps;
  rename, duplicate and delete your own. Settings shows which preset is in
  effect and whether you have changed something it covers since.
- Export a preset to a file and import it on another Mac. An import is checked
  before anything is kept: you see what was corrected or ignored and what
  would change, and a file that is not a preset, comes from a newer Uncoil, or
  flashes faster than three times a second is refused. Accounts, agent
  locations, launch arguments, permissions, language and per-project
  notification settings are never part of a preset. The file format is
  documented in `docs/current/presets/SCHEMA.md`.
- "Apply preset: …" and "Undo preset: …" in the command palette.
- Backups include your interface presets, and uninstalling removes them.

### Changed

- The Apple Watch uses far less battery: it holds the live connection to the
  Mac only while Uncoil is on screen and otherwise asks once in a while — every
  20 seconds while agents work, every few minutes when the Mac is idle — with
  one request instead of five connections per reconnect. Usage figures reach
  the watch only when what it shows changes.
- The Mac's `companion.log` now counts each device's requests every five
  minutes and names the address and interface of every stream.
- The Return to App tip on the watch recommends the complication first.

- Right-clicking the empty part of the sidebar now offers New Project… first,
  above New Project Folder….
- Gemini CLI is now a legacy agent: it stopped serving Google AI Pro/Ultra and
  free accounts on 18 June 2026 and still works with paid API keys and Code
  Assist Standard/Enterprise. New-session menus, the launcher, onboarding and
  Uncoil Auto offer it only where it is already set up, existing Gemini
  sessions keep working, and a dismissible sidebar notice (and the agent's own
  page) points to the migration. API-key users are told nothing is broken.
- Settings and session files that mention an agent this version does not know
  — written by a newer Uncoil — now load everything else and keep that entry
  untouched on save, instead of failing to load.
- Attention controls moved from Theme and Colours to Settings › Attention.
  Existing pulse, speed, strength and marking choices carry over unchanged, and
  the old settings keys are still written, so an older Uncoil reading the same
  settings file keeps them.
- Every marked row now moves on one shared clock, so marked rows pulse
  together instead of out of step, and only the most urgent rows (twelve by
  default) move at a time; the rest stay marked but still. Nothing animates
  while Uncoil's windows are hidden or covered, and the status dots pulse in
  time with the rows.
- Uncoil Auto's agents no longer mark their rows while a conversation is
  driving them, unless "Mark sessions Uncoil Auto is driving" is on.

### Security

- The watch, the iPhone app and its background delivery no longer send their
  pairing token over the network. Every request is signed instead (HMAC-SHA256
  over the method, path, time, a single-use nonce and the body, with a key
  derived from the token), so someone reading the Wi-Fi traffic cannot act as
  the device. Answering a permission request, sending a quick reply and
  refreshing usage from a device now require a signed request; an older app
  that still sends its token can keep reading, but cannot act until it is
  updated. Devices that are already paired keep working without pairing
  again — but a token is still handed over in the clear once, when a device
  pairs, so pair on a network you trust. Update Uncoil on the Mac and on the
  devices together: an updated watch or iPhone does not connect to an older
  Mac.
- Quick replies from the watch can no longer land on a permission prompt. A
  reply used to be checked once, when it arrived, and typed seconds later; a
  second reply, or a turn started at the Mac in the meantime, could put a
  permission prompt on screen whose default (allow) the reply's Return would
  pick. Now a session takes one reply at a time, and the Mac checks the
  session again right before typing and right before Return, calling the
  reply off (and noting it in the audit log) if anything changed. Replies are
  only offered where "waiting for input" can be trusted: agents that report
  permission waits (not Antigravity), at Claude Code's own idle prompt, with
  the agent still running.
- Allow and Deny on the watch answer exactly the request they were shown for.
  They used to answer whatever that session had pending at the moment of the
  tap, which after an answer at the Mac could be a request never shown on the
  watch; that now says "No longer waiting". The Allow confirmation shows what
  the agent asks to do (the tool and command, shortened) when the Mac has it
  and names are not hidden.
- A device that keeps sending refused requests can no longer grow the audit
  log without bound: ten refusals a minute per device are written, the rest
  counted in one line. Quick-reply presets are also bounded in Unicode
  scalars and refuse stacks of combining marks.

### Fixed

- The Economics range picker in the title bar answers clicks again.
- A test launch no longer clears the Economics choices of the installed app:
  it keeps them in a separate defaults domain.

- Clicking a button while its help bubble is showing works the first time.
  The bubble used to take that click to close itself, so the button needed a
  second one.
- A new window (⌘N) no longer lists every project folder with nothing in
  it, under the "No projects in this window" message. It shows only the
  folders around its own projects, and the projects other windows hold are
  listed as rows that scroll instead of running off the bottom. The New
  Window question no longer shows the page behind it through its text.
- The tabs in a project's title bar (General, Tasks, Run, Tests, Issues) take
  clicks again; the page's scroll area reached up under the title bar and
  swallowed them.
- ⇧⌘R restarts the selected session again. The Extensions menu's Rescan had
  the same shortcut and, sitting later in the menu bar, took it; Rescan no
  longer has a shortcut.
- A paired Apple Watch finds the Mac again after a network change: it tries
  every address the Mac has (Wi-Fi and Ethernet) and the one that worked on
  this network, and when none answers it looks for the Mac across the network
  by its id. Away from the Mac it waits longer between tries instead of
  draining the battery all day. Settings has Find Mac Again.
- The Apple Watch's connection no longer drops and reopens every minute with
  the wrist down.
- The scroll bar beside the Digital Crown no longer stays on screen on the
  Apple Watch.
- An Apple Watch whose connection gave up because its pairing could not be
  read (before the first unlock after a restart) tries again when the app is
  opened, instead of waiting for a relaunch.
- An Apple Watch reconnecting after a drop no longer cuts its wait between
  attempts short when an earlier attempt's timer fires late.
- The Apple Watch no longer shows "Keep Uncoil open" every time it connects to
  the Mac. The tip is shown once, at the first connection after installing,
  however it is closed, and stays available under Settings › How to keep
  Uncoil on screen.

- A paired iPhone no longer has to pair again when the network changes. The
  phone used to remember only the address it found the Mac at, so a new Wi-Fi
  network, a new DHCP lease, or Uncoil restarting on another port left it
  retrying a dead address. The Mac now has a stable id, advertised over Bonjour
  and returned with every answer; the phone finds it again by that id, then by
  its last address, its `.local` name and the rest of the port range, retries
  on network changes and when it comes to the foreground, and shows
  "Reconnecting…" meanwhile. Only revoking it on the Mac sends it back to
  pairing. A phone reconnecting after a network change is also no longer
  refused because the Mac still held its old connections open.
- Claude usage no longer stays empty on Macs with a current Claude Code. The
  usage reader didn't recognise the new wording of Claude Code's folder trust
  question ("Quick safety check: Is this a project you created or one you
  trust?"), typed `/usage` into it, and then reported a Keychain problem that
  didn't exist. It now recognises the question and answers "Yes" only when
  Uncoil's usage folder holds nothing but its own README and Claude Code shows
  no warning. Otherwise the card says the folder needs a one-time approval and
  offers Fix.
- Usage readings start up to six seconds sooner. The reader no longer waits a
  fixed time before typing when Claude Code's prompt is already showing.
- A session that finished its turn and is waiting for your next message stops
  blinking once you have looked at it, and starts again with its next turn. It
  used to stay marked until you replied.
- Turning notifications off, quiet hours, or "only when in the background" no
  longer removes the sidebar mark as well; marking follows the attention rules
  alone.
- Sessions in a split pane or a pop-out window in front count as seen, and an
  event for the session already on screen no longer marks it. Coming back to
  Uncoil counts as looking at what is on screen.
- Reading a session's row in the Attention Center now clears its sidebar mark,
  and looking at the session reads its Attention Center rows.
- "Not about the session on screen" now applies to fresh events,
  not only to reminders, and covers split panes and pop-out windows.
- Reminders no longer mark a session again after you have seen it.
- Reduce Motion is respected: marks and status dots hold still while it is on.
  Increase Contrast keeps the mark's border clearly visible.

## [0.5.1-edge.10] - 2026-11-20

### Fixed

- Uncoil no longer crashes a few seconds after launch when the system language
  is Turkish. The usage warning ("N% left of the window") had its Turkish
  translation's arguments swapped, so the percentage was read as an object and
  the app quit as soon as an account's usage crossed the warning threshold. Every
  translation's format arguments are now checked against the source string by a
  unit test.

## [0.5.0-edge.9] - 2026-11-13

### Added

- A status legend: hovering a session's status in the header, the sidebar or a project's session cards explains every state and color, grouped by working, needs you, finished and stopped, and highlights the current one.
- Sessions whose turn ended while a command the agent started is still running show a new "Background command running" state, with the command, until it exits.
- Project folders can be nested. Folders move into other folders by drag and drop or from the context menu, and a folder's run indicator covers the projects inside it.
- Selecting several sessions in the sidebar offers batch Interrupt, Pause, Hibernate, Wake, End and Delete.
- Appearance settings choose which states the sidebar marks and how strongly and how fast the markers animate.
- Settings > Agents can check every agent CLI for updates and update them all at once.
- Codex usage shows the remaining rate-limit resets and, when known, when they expire.
- Links printed in a session open with ⌘-click, or optionally ⌃-click; file links such as `App/Main.swift:42` open at that line in the chosen editor, web links in the chosen browser. New sessions can ask CLIs for clickable links.
- Projects on an external disk that is not connected say so instead of opening an empty terminal, and their sessions start once the disk is back.
- A launch screen draws the Uncoil mark while the app comes up.
- Usage tracking, sessions and app events are logged to plain-text files in `~/Library/Application Support/Uncoil/Logs`, which Settings > About opens and the debug bundle includes.
- MCP permission requests open a separate approval window and wait for a decision. Approvals can be given once or until revoked; closing the window denies.
- Double-clicking the main window's title bar fills the available screen without entering fullscreen; double-clicking again restores the previous frame.

### Changed

- The project page is laid out as a summary strip with sessions beside worktrees, pull requests and remote hosts on wide windows, and offers to start an agent when the project has no sessions.
- An empty command palette lists live sessions, projects and a few everyday commands instead of every command.
- Hover help, the usage card, the attention list and run history no longer stack: one help bubble at a time, never over a menu, sheet or the command palette.
- Permission requests use a fixed-size panel; long session names no longer resize it.
- Clicking anywhere on a project folder row expands or collapses it.
- Agent guidance keeps ordinary work in the current session and uses Uncoil MCP only when the task needs managed state; delegation requires user or project instructions.

### Fixed

- Usage tracking on a fresh Mac: agent CLIs are found through the login shell's `PATH`, Claude's folder-trust prompt no longer blocks the usage probe, Codex 0.167 and later accept the probe's approval mode, Keychain reads in the background never prompt, and a rejected credential is retried periodically instead of never.
- Uncoil's windows no longer merge into tabs when macOS prefers tabs.
- The session header's status no longer pushes other controls aside when its text is long.
- Hovering the command palette no longer scrolls the list away under the pointer.
- Computer Use honors caller-specific approvals; expired and consumed requests can be requested again, and stale notification actions cannot grant a decided request.
- Child report delivery reports persistence failures instead of claiming success.

## [0.4.0-edge.8] - 2026-10-30

### Added

- Project run processes can survive app quit through a separate background supervisor, reconnect on relaunch, and be opened, restarted or stopped from the menu bar. Per-configuration quit settings default to stopping; quit actions can keep Uncoil in the menu bar or stop everything explicitly.

- Weekly quota reminders warn once per account before unused allowance resets. General settings offer notify-only, prefer-unused-quota, or ignore behavior, reset lead time, and a minimum unused percentage.
- Usage cards show a recent consumption rate and projected unused quota after at least 30 minutes of observations. Auto can prefer eligible agents with expiring quota when no target is selected; explicit targets, mentions, and specialist roles remain unchanged.

- Projects can be organized into sidebar folders with their own name, icon, and color. Drag projects into or out of folders and reorder folders without moving files or sharing project settings.
- Hover explanations show full session names and describe common session controls, including handing work to another agent.
- Agents can resize their browser viewport, choose a device pixel ratio, and scroll an element into view before interacting with it.
- Settings > Integrations > Drivers shows the installed agent-browser version and offers a manual update when it is older than the recommended release.

### Changed

- Project folders use the same row typography, spacing, and hover surface as projects; a rotating chevron at the right controls their visibility.
- Handoff controls share a dedicated icon showing work moving between two sessions.
- The sidebar can grow with the window instead of stopping at its original width.
- File attachments and their progress indicator are shared across main, split, and separate session windows. The indicator now appears near the bottom of the session.
- Turkish translations cover previously untranslated settings, tasks, onboarding, handoff, and usage screens; usage window names, account labels, and time units are localized too.

### Fixed

- Sidebar columns and session labels grow with the sidebar. New automatic session names keep the full first line; older shortened Claude and Codex names can show their full text when the matching local conversation still has it.
- Hover help uses one popover, wraps the entire label, and allows long explanations to scroll instead of inheriting a row's one-line limit.
- Manually refreshing Claude usage can request macOS access to the CLI's Keychain credential on a fresh installation. Expired file credentials no longer hide the default account's newer Keychain login, and rejected or outdated cached credentials can be replaced without restarting Uncoil. Background refreshes remain non-interactive.
- File drops can resolve file URLs supplied as data when an item provider cannot load a URL object.
- Claude and Codex sessions with Uncoil MCP attached receive guidance to use Uncoil for worktrees, dev servers, tasks, session coordination, and browser checks.

## [0.3.0-edge.7] - 2026-10-26

### Added

- Claude Code's own sub-agents are tracked. While sub-agents it started are still working, the session shows **Sub-agents working** instead of Ready, and "Turn done" waits until the last one finishes.
- A project can turn each notification event on or off for itself, or leave it to the app setting.
- The task list groups tasks by file when it shows every TODO.md, and the new-task picker names each file by its path.
- **SSH Hosts** (Settings > Integrations): import hosts from `~/.ssh/config` (Includes followed), add your own (written to `~/.ssh/uncoil_config`, reachable after a one-time, confirmed `Include` line), and open a plain `ssh` terminal on any of them.
- **Remote hosts per project.** Pick which SSH hosts a project uses from its settings (new **Remote Hosts** tab, with a link to the full list) or its overview panel. Agents started in the project are told only those hosts — Claude via `--append-system-prompt`, Codex via `developer_instructions` — and `uncoil_projects {"action":"context"}` returns the current list to a running session. A project with no hosts adds nothing to its agents' context.
- **Rename a session** from its sidebar context menu (**Rename…**). A name you give is kept — the first prompt no longer overwrites it — and clearing it hands the session back to automatic naming.
- **Import sessions** from Claude Code and Codex (project context menu > **Import Sessions…**). Uncoil lists the conversations those CLIs already keep for the project — in `~/.claude`, `~/.codex` and each account profile's config folder, held in the project folder or one of its git worktrees — with their own titles and dates. The ones you pick arrive as sleeping sessions; waking one resumes the conversation. Nothing is copied, and a conversation is never imported twice.
- **Shorter session lists in the sidebar.** Each project shows its 5 most recently used sessions (pinned ones always, and the one you have open), and a **Load more** row reveals the next ones; **Show less** folds the list back to its first page. Groups page on their own. Change the number, or show all, in Settings > General > Sidebar.

### Fixed

- A closed or sleeping session no longer flips back to Running when a late status report from its agent arrives. Only relaunching or waking a session brings it back.
- Restarting a Codex session resumes its conversation instead of sometimes starting fresh.
- A Codex session reopened mid-turn shows what it is doing, and a finished Codex turn sends "Turn done".
- Long Claude sessions open faster: the agent starts while earlier turns load, and only the end of the transcript is read.
- The task screen no longer stutters with many tasks while agents are working.
- The open-task badge stays legible at 99+.
- Clicking Settings while its badge shows opens the page the badge is about, and the trail is marked down to the agent with the update.
- Project settings list each MCP server and skill once, say which agents have it, and an agent's tab shows only its own.
- A session started in a folded project opens the project, so its other sessions stay visible.
- The project launcher no longer appears under a click aimed at the project.

## [0.2.0-edge.6] - 2026-10-23

First published Edge package, including the current 0.2.0 development line and the pending Uncoil Auto/Codex work.

### Fixed

- Updating or switching channels preserves compatible settings and completed setup even when newer agent profiles or preferences are present. Unrecognized values are retained, incompatible settings are backed up before conversion, and unreadable settings are never replaced with startup defaults.
- Selecting a channel immediately checks that channel for an available package.

### Added

- Settings › About chooses which updates Uncoil offers you. Stable is what
  every installation gets and stays on unless you say otherwise; Edge receives
  a release as soon as it is cut, before it has been through acceptance, and
  says so beside the picker. Switching back to Stable waits for the next
  Stable release rather than putting an older build over the newer one, and
  the choice cannot be changed while an update is being installed. The page
  also says which channel the copy you are running came from.

- Uncoil knows where its own updates come from. The release pipeline now
  produces a package that carries its channel, its version and its build, and
  refuses to be published as anything else: a bundle whose Info.plist, git tag
  and release notes disagree never reaches a feed. Each channel is generated
  from its own packages only, every enclosure is checked against the key the
  app ships with, and the website verifies after every deploy that the package
  a feed advertises can actually be downloaded at the length it claims.

- Agents in Uncoil can direct other agents by meaning rather than by keystroke. Through Uncoil's MCP tools an agent can ask what a session supports, read its conversation as a structured timeline, follow it event by event — waiting for the next one instead of polling terminal output — submit a prompt, interrupt a turn, and resume a stopped session back in its conversation. The same calls work for a structured Codex session and for an agent that is only a terminal; what differs is reported, not guessed from the agent's name. Answering another session's approval is a separate, opt-in grant, or a per-session permission you give, because it decides on your behalf that a command may run.
- An agent can start a session the way you do: choosing the agent, the account, the model, the effort, the working mode, the project or worktree, and the first prompt. Choices the installed CLI does not offer are refused rather than passed along to fail, a plain shell is never started this way, and the new session can never hold more permissions than the agent that started it. A new `uncoil_agents` tool lists the agents installed, their accounts and what each one offers, and `uncoil_system describe` reports the whole control-plane contract — versions, every action and whether it only reads, and every error code.
- Claude can run as a structured session, the way Codex can. With `-claude-structured`, a Claude session speaks Claude Code's own JSON interface instead of driving its terminal: its replies, commands, file edits and tool calls arrive as the same structured timeline Codex sessions have, its permission prompts are answered in Uncoil's approval panel, and other agents can submit to it, interrupt it and follow it through the control plane exactly as they do Codex. Approving a tool "for this session" stays in the session — it never writes a rule into the project's Claude settings. A session that cannot start this way falls back to the ordinary Claude terminal, and a resumed session shows its earlier conversation. Still opt-in: it gives up Claude's own prompt and slash commands until Uncoil has its own.
- A call an agent retries runs once. An action sent with an idempotency key returns its first answer to a retry, so an agent that timed out and asked again cannot submit the same prompt, or answer the same approval, twice.
- Uncoil Auto: a session of Uncoil's own, started from Quick Launch like an agent, from which a project's agents are directed. Name an agent with `@` and the prompt is typed into that agent's own terminal; name two and both get it; name one that has no session yet and it is started. What each agent then says and does — replies, commands, edits with their diffs, tool calls — comes back into the conversation under the agent's name, read from the transcript the CLI already keeps, so Claude Code, Codex and the rest run exactly as before and nothing stands between you and them. Addressing an agent after another one answered hands it that answer as context, which is how agents hear each other. Beside the conversation, every agent in the project shows its state, what it last did and how much of its limit is left; clicking one — or an agent's name in the conversation — opens its own terminal in a window. Typing `@` or `/` opens completions above the field: agents, Uncoil Auto's commands (`/new`, `/stop`, `/agents`, `/clear`, `/help`), and after `@agent /` that agent's own commands. The conversation is kept across launches and picks up where it was: what the agents did while Uncoil was closed is read from their transcripts and added in place, marked as such. A prompt that names nobody goes to the agent on the round button beside the field — the only agent when there is one, the newest otherwise — and stays with it until you pick another; an `@mention` sends one message elsewhere without moving it.
- Uncoil Auto has its own page under Settings › Agents. It chooses which agents a conversation can reach — a conversation can narrow that further from its agents panel, never widen it — and an agent that is not open to it cannot be addressed or started from there. The session header says whether the control plane is up, and each agent in the panel shows its own MCP link. Agents a conversation is directing no longer notify while you are looking at that conversation, which already shows their replies and waits; the page can set this to notify as usual, or to only permission requests. Sessions outside Uncoil Auto notify exactly as before.
- Edge: Auto runs in Uncoil Auto. `/auto <task>` — or, if you choose so in Settings, any message that names no agent — runs the task with the conversation's agent as Main and brings in specialists around it, each in a session of its own that you can open from the conversation or the agents panel: an Explorer that reads the repository so its search stays out of Main's context, a Researcher for documentation and release notes, a Worker that implements Main's brief in its own worktree, and an Advisor — Fable by default — for a deep second opinion before the plan, on a repeated failure and, if you like, before completion. Specialists hand back a structured result rather than their whole conversation. After every Worker turn the project's own test suite is run, and a run is complete only on that evidence, not on the Worker's word; a run with nothing to verify with says so. Retries, repeated-failure thresholds, budgets and time limits are policies, and every agent keeps its own approvals. Small control decisions — whether research is needed, what to do with a failure, whether a finished change deserves a review — can be put to Laya, a local System 1 decision model managed from the settings page; each decision starts in shadow mode, where Laya's answer is recorded but the policy acts, and can be made active one at a time. A diagnostics view shows every step of a run, every decision with Laya's probabilities and what the policy did, and every verification with its output. Settings › Uncoil Auto configures it all — the agent, account, model and effort of each role, set one by one, and the checkpoints, policies and limits.

### Changed

- The Session Presets editor is gone. A preset is a role — what a child session started by an agent through `create_child` is allowed to do — and editing roles by hand asked you to design a permission model before you could use the app. The built-in roles are the model now. A list written by an older build is still read and still honoured, so an existing setup keeps working.

- Settings separates what Uncoil connects to from what Uncoil is. GitHub and the Computer Use drivers are under Integrations — things you bring and can take away again — while the control plane, permissions and retention sit under Advanced. The Agent Status Hooks page is gone: installing those hooks is what Connect in the Agents list already does, and having it in two places meant one of them was always showing a stale answer.

- Notifications are one page. They were four — General, Events, Reminders, Quiet Hours — for a single decision: when should Uncoil interrupt you. Whether an event repeats is now set on the event itself, where its switch, priority and sound already are; it used to be a second list on the Reminders page, so the same value had two homes and one of them always looked out of date. Each event opens to show its own priority, sound and repeat, and stays a single switch until you need them.

- Settings has a page per agent. Setting up Codex used to mean visiting four pages — Installed Agents, Accounts, CLI Tools, Run Parameters, Working Mode — each one a table of every agent against a single setting, so three quarters of every page was about some other agent. Now the page is the agent: its logins, what it does without asking, the parameters its sessions start with, and the CLI Uncoil runs, in one place — opened from the row in the Agents list that already says whether that CLI was found. The sidebar is unchanged, because a row per agent would grow it with every CLI installed. Links and palette entries written against the old pages open the Agents list, which still says which CLIs were found and where they live.

- Quick Launch reaches every agent. The pill of agent marks over a project row now ends in a plus once the pointer is on it, and that opens the full list — the agents left out of your Quick Launch order, and the plain terminal, which until now could only be started from the command palette. The marks themselves are unchanged: one click starts that agent, right-click picks a second login.
- Clicking a project opens and closes it. The disclosure chevron is gone: it was an 8pt mark at the far edge of the row that had to be aimed at, and the row itself is the target now. A folded project opens when you click it, and the project you are already on folds away; arriving at a project from somewhere else only selects it, so getting to a project never hides what it is holding.
- A folded project still shows the session you are looking at. Folding one used to hide everything under it, including the session filling the rest of the window — so the sidebar could show no trace of the agent you were reading, and there was no row to click back to. That one row stays, whatever is folded.
- A session's actions are a menu, and the menu bar has one too. The session header had grown a square icon per verb, and none of them had a menu item or a keyboard shortcut, so restarting a session or opening its folder meant being at that header with a mouse. There is now a Session menu in the menu bar that acts on whatever is selected, and the same list behind the header's `...`. Two controls stayed in the header on purpose: the run button, because its colour is how you know the project's dev server is up and a menu you have to open is not a status, and the handoff button, which only appears when a login is about to stop your work.
- A project's settings are one sheet, beside the project. Customise gained a Notifications tab, so what a project may interrupt you for is decided where the project is rather than in a global settings pane that listed every project you have and made you find yours. The pane is gone; the sheet is Cmd-I, and there is now a Project menu in the menu bar carrying it, New Session and Open in Finder — verbs that until now existed only in the sidebar's right-click menu, with no shortcut and nothing to discover unless you thought to right-click.

- Control-plane calls are tied to the session that makes them. Each session is started with a token only Uncoil can issue, and a call is that session's only when the token matches; until now a session id alone was enough to act as that session. A session started before this update can still read, but has to be restarted before it can change anything.
- A prompt or interrupt sent to a session that is not running says so. It used to be typed into nothing and reported as sent.

### Fixed

- Codex sessions keep their conversation again. Since Codex 0.160 a thread is written to disk only after its first prompt, so Uncoil — which looked for it during the first half-minute — never learned which thread a session was in, and reopening it started over. Uncoil now reads the thread from the Codex process it started, the moment Codex opens it, and follows it when you switch thread from inside Codex with `/new` or `/resume`.
- Codex sessions show what Codex is doing — working, running a tool, done, interrupted — read from the thread Codex is writing, and take their name from Codex's own title for the thread.
- A Codex session is no longer named after the terminal's reply to a colour query (`10;rgb:e9e9/…`); sessions already named that way get their name back. Capitals and characters typed with Shift — `/` on a Turkish keyboard among them — are kept in a session's name when the agent uses the kitty keyboard protocol, and a bare `/model` or `/status` no longer names a session.
- Codex's "Approve for me" working mode starts Codex with its own `--approve-for-me`, which hands approvals to Codex's automatic reviewer, instead of turning approvals off.
- "Open in Finder" opens the project's folder instead of showing it selected in its parent. The editor menus — the project dashboard's, a session's `⋯` and the sidebar's — list every installed editor with its icon, and offer Xcode when the folder holds an Xcode workspace, project or Swift package, opening that rather than the bare folder.

- Uncoil Auto's conversation and its message field use Uncoil's own thin scroller instead of the system one, which came back whenever the transcript was rebuilt.
- Uncoil Auto's message field no longer shows the Writing Tools / Siri button: a prompt for an agent is not prose to rewrite.
- Shift+Enter inserts a clean newline in Codex, OpenCode, Grok, Hermes and Cursor. They took the backslash Claude Code expects as text — and in OpenCode the carriage return after it sent the prompt. They now get a line feed (⌃J).
- Option symbols type again with Option as Meta on. On Turkish, German and other layouts `@`, `#`, `[` and `|` live behind Option, and every one of them arrived as a Meta chord instead of the character.

- The Drivers page stops reporting a stale answer. Installing the Chromium runtime, or granting the Cua driver its macOS permissions, ended by re-probing the driver — but the probe refused to run while an action was in progress, and the action was still marked in progress when it asked. The page went on saying the runtime was missing until it was refreshed by hand. An installed driver now says where it is, which version answered, and — one row each — which macOS permissions it actually holds. The driver reports those in ticks and crosses; Uncoil reads that and says what it means, rather than pasting the tool's output onto the page.

- A session on an account profile no longer breaks Codex. Project extension
  scope was read from `~/.codex/config.toml` while the session launched with the
  account's own `CODEX_HOME`, so switching a server off named one the profile
  never declared — and Codex refused the whole config with `invalid transport`.
  The scope is now read from the config root the session actually uses.

- Restarting a session restarts it everywhere. The verb was written out at each surface that offered it, and the copies had drifted: restarting from the session header or a split pane rebuilt that one terminal view, while the command palette, the group view and Settings rebuilt every view of the session. So a restart from the header left the split pane, the popout and the group view still showing the process it had just killed. Closing and deleting a session were duplicated the same way, each copy deciding for itself whether the process was closed before the record went.
- A second window no longer restarts the app's services. Opening one with Cmd-N re-resolved every agent binary, asked every CLI for its version again, re-ran the cleanup of dropped images and reassigned the runtime daemon's session bookkeeping out from under the first window. The services the app has to start belong to the app; they now start once, whatever the windows do.

- Waiting on child sessions for longer than 30 seconds no longer always times out. Uncoil's MCP server gave up on every call after 30 seconds while `wait_for_children` waits two minutes by default, so the agent was told the wait had failed while Uncoil went on waiting for nobody. The server now waits as long as the call asked to, and cancelling a call in the agent now stops it in Uncoil too, instead of leaving it running out its clock.
- Starting an agent on a task through the control plane assigns the task to it. The session started, but the task was never linked to it, and the title given for it was ignored.

### Development

- Development is consolidated on `edge`, with the simplification state and daily worktree changes preserved in local backup tags. Release build allocation now advances beyond both Stable and Edge release tags, preventing a stable promotion from reusing an Edge build number, and a release now carries its channel in the bundle so a package can be identified independently of the preference selected in the app. The Edge feed itself is not published yet, so choosing Edge today finds nothing to install.

- The website serves the two channels. `uncoil.gokhantopbas.com` gained an
  Edge feed alongside the stable one, an `/edge/` page generated from that feed
  rather than written by hand, and a 404 page that says the address is wrong
  instead of implying the site is down — which matters on the host that also
  serves the update feed. The deploy asks both feeds the questions Sparkle will
  ask, plus one it cannot: whether the package each item points at exists.

- Release notes are still written once, but they now name a channel. A stable
  release opens `## [x.y.z]`, an Edge release `## [x.y.z-edge.BUILD]`, and the
  tooling reads the notes from the heading that matches the package it is about
  to publish. The `/releases/` page stays the stable history; Edge builds are
  listed on `/edge/` from the signed feed, so no second list has to be kept in
  step by hand.

## [0.2.0] - 2026-09-03

### Added

- Blueprints: the prompt you always write when you start a project of a certain shape, kept and named. Most people build the same shapes over and over — a workspace with `api/`, `web/` and `docs/` under it, the same three files at the root, the same opening instructions — and retype that paragraph every time. Write it once, and adding a folder offers it as a card. Uncoil creates nothing on disk itself, which is the point rather than a shortcut: whether `api/` should hold a Fastify skeleton or a Go module, and what *this* project's CLAUDE.md should say, is judgement, and judgement is what the agent is for — a tree stamped out by the app would still need all of it applied afterwards. A blueprint can also be applied to a project you already have, from its right-click menu or the command palette. Each one decides whether its prompt is sent the moment the session opens or typed in and left for you to read first; off is the default.
- A blueprint can be written by talking to an agent. "Write One With an Agent" opens a session whose only job is to interview you about how you actually work and then save the result — it is told not to invent a layout for you, because a blueprint its author does not recognise is worse than none. That session is the only one allowed to write blueprints: the grant is opt-in and belongs to the session you opened for it, since a blueprint is text a *later* session gets handed, and anything that could write one silently could leave instructions behind for a session that has not started yet. Anything an agent writes — or that you import from someone else — arrives as a draft that cannot start on its own until you have opened it and kept it.
- The new-project sheet asks the useful question first. It now opens centred on the window with the project's name and path at the top, a pencil that opens renaming and the icon and colour in place, and a row of cards: Default on the left, then your blueprints. The MCP and skill list moved behind one button, because "which setup is this?" is asked every time and "which of my MCP servers does this need?" is asked by people who have felt the cost of the answer being wrong. Cancel now removes the folder it just added, so a button that says Create can un-create.
- MCP servers and skills can be chosen per agent. A tab strip across the picker — All agents, then the agents from your Quick Launch list, terminal aside — lets one project give Codex a server it does not give Claude Code. Silence inherits: an agent with nothing to say about a server follows the all-agents rule, and an exception disappears again the moment it agrees with it. Exceptions are named on the All tab rather than hidden behind a tab nobody opens.
- A project decides which MCP servers and skills its agents get. An agent handed twenty servers and thirty skills pays for all of them in its context window before it reads a line of your code, and most of them have nothing to do with the project in front of it. Every project now has an "MCP & Skills" tab in Customize, and adding a folder asks the question once, up front. Nothing is written to your agent's own configuration — the choice is applied per session, at launch, through each CLI's own mechanism, so a session in one project can carry a different set from a session in another at the same moment. Everything is on until you turn it off, which means a project you never configure behaves exactly as it did before, and a server you install next week reaches every project that has not refused it. A change applies to the next session; one already running keeps what it started with, because no agent CLI can be told to reload this mid-conversation.
- Uncoil says which half of that it can actually deliver, per agent, rather than implying all of it. Codex scopes both servers and skills; Claude Code and OpenCode scope servers. Claude Code's skills are not scoped, and the screen says so where you are choosing them: the CLI has no per-session skill selection, and the two ways to fake one would each cost more than they save — one would drop the settings file Uncoil's own status hooks live in, so sessions would stop reporting themselves, and the other would take Uncoil's skills away from every `claude` you start outside the app. Agents with no per-session mechanism at all get no invented flags. Every entry in that table was read off the installed CLI, and a test holds the screen and the launcher to the same answer so the app cannot start claiming one thing while doing another.

- An agent's running sessions can be restarted together. Most agent CLIs read their configuration and their own code once, at launch, so a session that was already open keeps running the version it started with — Claude Code says so itself, asking to be restarted the moment it finishes updating. Doing that meant finding every session of that agent and restarting each by hand, which is exactly the list Uncoil already keeps. Settings › Agents › CLI Tools now offers it per agent, and offers it whenever that agent has something running rather than only after an update, because "restart it" is the answer to more than one question. Sleeping sessions are left asleep: hibernation already ended their process, so they come back on the new version when they are next opened, and waking them to restart them would undo the thing they were put to sleep for.
- A count in a red circle, on the corner of the control that leads to it. The settings button carries the first one — the number of agent CLIs with an update waiting — and it is a component rather than one button's decoration, because this is a shape the app will want again. It draws nothing at zero, so a caller can attach one unconditionally and let the number decide; it takes no layout space, so a rail of icons never shifts sideways when one of them has news; it grows into a capsule for two digits instead of squashing them and caps at 99; and the digit's colour is chosen from the fill's own brightness rather than fixed, because the meaning colours swap ends between the light and dark themes — the dark theme's red is a light rose, the light theme's a deep crimson, and white text is right on exactly one of them.

- The theme can follow your Mac. Settings › Theme and Colours now offers System, Light and Dark instead of two options, one of which was labelled "On" — a mistranslation of "Açık", which is Turkish for both *light* and *on*. On System, Uncoil switches when macOS does, at sunset or whenever you flip it. Switching appearance restores that theme's own colours, which was already true and is now said out loud under the picker.
- Themes cross over instead of snapping. Changing appearance repaints every surface in every window at once, and doing it on a single frame read as a glitch rather than as a setting taking effect; the interface now fades out, changes, and fades back in. Reduce Motion turns it off, as does the app's own animation switch.
- Hermes carries its own brand mark, drawn in the interface's own text colour. The mark ships with no colour of its own — it takes whatever it is drawn in — so that is what Uncoil does with it: light on the dark theme, dark on the light one, legible on both without a palette entry to get wrong.
- Hermes is an agent Uncoil runs. Its configuration is YAML rather than JSON or TOML, so Uncoil edits `~/.hermes/config.yaml` in place instead of reading and rewriting it: Hermes' own example config is over a thousand lines of commented documentation people copy from and edit, and a round trip through a parser would return it alphabetised, re-quoted and stripped of every comment that explained why a setting was there. Only the `mcp_servers:` entries Uncoil manages are touched; everything else comes back byte for byte. Accounts are kept apart with `HERMES_HOME`, which moves the whole Hermes home — config, credentials and session store together. Everything claimed for it was read off the installed CLI: `--resume` for waking a session, `-m` and `--reasoning` for the model and effort pickers (whose levels are read from the help text, so a Hermes release that adds one is followed automatically), `--yolo` for the one approval mode it documents, and `hermes update` for updating itself. Uncoil adds no flag it has not checked. Waking a session also passes `--no-restore-cwd`, because Hermes otherwise returns to the directory the session was recorded in and would quietly move the agent out of the worktree Uncoil started it in.
- Hermes reports what it is doing, the way Claude Code does. It is the only other agent with a real hook system, and Uncoil now speaks it: session state is read rather than guessed from the terminal, and a session names itself after the first thing you ask it. Connecting it writes the hooks into your own `config.yaml`, after a backup, touching nothing but its own entries — your hooks and the comments explaining them come back exactly as you wrote them. Hermes asks for consent once per hook before it will run one, so Uncoil records that consent for the six commands it just added, and for nothing else: it never turns on the setting that would approve every future hook from anyone. The events do not line up by name and were read off Hermes' own source instead — its `on_session_end` fires at the end of every *turn*, not of the session, and taking the name at face value would have marked every session finished after its first reply. One gap is worth knowing: Hermes has no event for stopping to ask you something, so a session waiting on one of its approval prompts is still read from the terminal.
- Uncoil can be told where an agent is. A fixed list of install locations cannot cover every way a CLI gets onto a Mac — nix, pipx, mise, a company image, an install kept on an external disk — so every row in Settings › Agents now has a "Locate…" button. Settings › Agents is the home for this — every row there has a "Locate…" button, installed or not — and the Extensions window's card offers the same thing so acting in either place is the same act. Point it at the executable or at the folder holding it and every part of the app believes you at once: the Agents list, session launch and the usage checks all ask the same question and now get the same answer. Nothing is copied or moved; the install stays exactly where it is. A location with nothing in it is refused rather than saved silently, and one that has gone away — an ejected disk — is said so in the row while the ordinary search carries on, so unplugging a drive never makes an agent you also installed normally vanish.
- Uncoil finds the agents on your Mac and says how well it can actually work with each one. Settings › Agents › Installed Agents lists every agent it knows — Claude Code, Codex, Gemini CLI, OpenCode, Grok, Cursor and Amp — whether it is installed, and which of four levels it is at: live events, control plane, terminal only, or found-but-nothing-more. The level is what is true rather than what sounds good: Claude Code reports session events through hooks, Codex and OpenCode load Uncoil's tools but send no events, and the rest are read from their terminal. Where Uncoil can close the gap itself — Claude Code's hooks missing, half-installed, or pointing at a helper that has moved — the row offers the one action that closes it, and "Connect all" does the lot. Each agent is judged against its own ceiling, so an agent that has no hook system to install is not marked as wanting one forever. The same list opens the Extensions window's Agents screen.
- OpenCode, Grok and Cursor are agents Uncoil runs. Each was checked against the installed CLI before anything was claimed for it: OpenCode takes Uncoil's MCP server through `OPENCODE_CONFIG_CONTENT`, which merges over your own config without writing to it, so its sessions reach the control plane with nothing to set up. Grok and Cursor have no per-session equivalent, so Uncoil reads their terminals and says so rather than advertising tools that would not answer. All three resume a conversation, take their own working modes — Grok's from `--permission-mode`, Cursor's from `--mode`, `--auto-review` and `--force` — and keep separate accounts in their own config roots (`GROK_HOME`, `CURSOR_CONFIG_DIR`). Uncoil adds no flag it has not read in the CLI's own help.
- Every agent has its own mark and colour, in the Extensions list and in Settings. Cursor and OpenCode come from Simple Icons; Amp and Grok from their vendors' published assets. A brand mark is not always square — Amp's is a wordmark twice as wide as it is tall — so the marks are drawn to their own proportions inside a fixed column, which keeps the names lined up without squashing the logo to fit.
- The Issues area is drawn from the same surfaces too: the issue and its labels in the head, the body, its assignees and the comment box in a drawer that only exists when it is open, and the one thing Uncoil can actually do about an issue — hand it to an agent — as the card's own action rather than one icon among four. The demo fixture now carries issues, run configurations and a repository of its own, so all three areas can be looked at without a network or an account.
- The Run area is drawn from the same surfaces the Tests screen is: a card whose head is the configuration and its one action — start, or stop — with everything that changes while it runs folded into the drawer beneath. A configuration that has never been started has no drawer at all. The status ring distinguishes a run that is *live* from a test that *passed*: both are green, but a dev server that is up is not a verdict, so it carries no tick. The five housekeeping controls are bare glyphs beside the one that matters, instead of five filled boxes that all looked equally important.
- The Tests screen moves. Opening a suite, switching a filter, a step arriving from a run in flight, a suite going from running to green — each of these changed the screen instantly and invisibly before, and each is now a transition on the app's own springs. A tally of zero is no longer a button: clicking it could only empty the list.
- A suite that is running shows how far it has to go, not just how far it has come. Frameworks that announce their plan — pytest's `collected 15 items`, cargo's `running 8 tests` — are read for it, and the rest fall back to the last run's total, which the fraction says out loud is an estimate. The fraction is also the control that shows every step, so the count of steps and the way to see all of them are one thing.
- The Tests screen is built from a set of shared surfaces rather than one screen's own layout: a status ring that distinguishes never-run from running from passed from failed, a card with a drawer tucked under it, a tally chip, a row with a status mark and its own rounded shape, and a summary bar that reads the same whether a run is in flight or finished. Each is a component in `App/UI/Components`, so the next screen that reports on long-lived work — runs, tasks, sessions — is drawn the same way instead of approximately the same way. A suite now leads with its name and one large action; how it went is folded into the drawer beneath, where the tallies double as the filter for the steps.
- The Tests screen says what a run did, step by step. A finished suite used to show its failing tests by name and nothing else — the reason was in the log tail, if it was anywhere. Every test the runner reported is now a row: what it was, whether it passed, was skipped or failed, and how long it took, with the failure message the runner actually printed sitting under the test it belongs to. Failures are what the list opens on, and a suite that came back red opens itself, because a run of four hundred green rows is exactly what hides the one red one. The chips above the list switch between all of them, and their counts are the rows they produce. Failure messages are read from XCTest, `swift test`, `go test`, `cargo test` and pytest; a framework whose failures Uncoil cannot read leaves the message empty rather than showing an unrelated line that happened to be nearby.
- A failing suite can be handed to an agent. "Fix with agent" on a red suite — or on one test, from its detail window — opens a new session on your default agent and settings, named after what is wrong, and hands it the failing names, the reasons the runner gave, the files the run wrote, and a note on the MCP actions that drive the suite: `test_run` to re-run it, `test_results` to read the last result, `test_list` and `test_update` for the configuration. A new session rather than whichever agent happened to be active: a failure is its own piece of work, and dropping it into a session halfway through something else buries both. The prompt tells the agent to decide first whether the test or the code is wrong and to say which, and not to weaken or delete an assertion to make it pass — a suite turned green by deleting what it was checking is worse than a red one.
- Maestro is a framework Uncoil reads, so mobile and web end-to-end flows report the same way unit tests do. A project with flows in `.maestro/` — or in `e2e/` or `flows/`, once a file there actually declares an `appId` or a `url` — gets a suite proposed for it, pointed at a screenshot directory inside the project rather than Maestro's own default under the home folder. Each command of a flow is a row of its own, under the flow it belongs to, with the reason a failed assertion gave underneath it and whatever the run drew alongside it: `Tap on "Sign in"`, not one line saying the flow failed. Maestro draws its output as a box on the terminal, so the frame and the colour codes come off before any of it is read. Running a flow still needs the `maestro` CLI on PATH and a device or browser it can reach — Uncoil runs the command, it does not install anything.
- A step opens onto the whole of it. A row can only ever show the first lines of a failure and the number of files a test produced; clicking one opens a window with the message in full and selectable, thumbnails of what it drew, and the run it belonged to — the command, the framework, the exit code, when it finished and what it came to.
- A suite that is running says what it is doing. The steps appear as the runner prints them — a count, the elapsed time, and the last few tests to report — so a suite that takes four minutes is watchable instead of a spinner over a log. What arrives live is read by the same parser that reads the finished run, so nothing changes shape when the suite ends; a framework whose output is not parsed still shows its output, which is all there is to show.
- A test suite can show what it drew. Give a suite an `artifacts` directory in `.uncoil/tests.json` — where it writes its screenshots, its recordings, its report — and the files it produced during the run are listed with it: images open in the app, everything else in whatever app owns it. A file whose name names a test is shown under that test, and one that names nothing is shown under the run. Only files written while the run was in flight count, so yesterday's screenshot is never attached to today's failure, and a path pointing outside the project is refused — the field is editable by agents.
- Sessions name themselves after the first thing you ask them. Until now only Claude did, through its hooks; every other agent — Codex, Gemini, a plain terminal — kept "new session" forever, because what you type goes straight from the keyboard to the terminal and the app never saw it. It sees it now, and the name is taken from your own words rather than from a model, so it costs no quota and works with nothing logged in. It happens once: a session keeps the name it was given, and a name that means something is never overwritten. Text Uncoil sends on its own account — a branch-change note, a repair prompt — never names anything.
- Uncoil updates itself. It checks `uncoil.gokhantopbas.com` once a day for a newer version, verifies what it downloads against a signature before installing it, and tells you only when there is something to install. "Check for Updates…" sits under the Uncoil menu for when you want to ask, and Settings › About can turn the automatic check off. Updates are only ever offered — nothing installs without you saying so.

### Fixed

- "Add Project" selects the folder you just added. It reached for the last project in the list, and the list keeps the Scratch workspace at the bottom, so anyone with a scratch folder got shown Scratch instead — and got shown the wrong project again when the folder was already open.
- Uncoil no longer dies when its background service goes away. The app talks to that service over a socket, and it is designed to expect the service to disappear — it is upgraded, it is ended after a stall, it crashes — which is why the sending code checks what the write came back with and reconnects. It never got to: writing to a socket whose other end has gone raises SIGPIPE, and a process that has not said otherwise is killed by it outright. The service had said otherwise on its own side and the app had not, so the very case the reconnection logic was written for was the case that ended the app instead. Both ends now ask for the error rather than the signal, which is what the code on both sides was already written to handle.

- Reopening a session goes back into the conversation, or says why it could not. Uncoil passed `--resume <id>` whenever it had an id, and an id is not a promise. Claude files each conversation under the working directory it was held in and prunes old ones, so a transcript it no longer had answered `No conversation found with session ID: …` and quit — the session opened onto one line of error and nothing else. Codex takes an exclusive writer lock per thread and refuses a second one, so any Codex process still running from an earlier Uncoil — one that outlived the app or its background service — made `codex resume` fail with `thread … already has an active writer`, which is why it "mostly just didn't work". Both are now asked before the flag is used: Claude's transcript is looked for where Claude actually keeps it (the directory-name rule was read off real installs, hyphen for hyphen, and a worktree has a directory of its own), and Codex's lock is tested rather than assumed. A conversation that is genuinely gone is forgotten rather than asked for again — a record still holding a dead id could never learn the id of the session that started in its place, so every later launch repeated the same failure — and the session says on its own status line that it started fresh, and which of the two reasons it was. A provider whose store Uncoil has not verified is resumed exactly as before: refusing a resume that would have worked is worse than the error it avoids.

- Codex sessions bind to the thread they actually started. Uncoil matched a new session to a transcript by file modification time and took the oldest — but a thread another agent is still working in is written to constantly, so the file times said nothing about which thread belonged to the session that had just launched. In a directory with two Codex sessions, which is the ordinary case in Uncoil, the new session could be bound to the other one's thread: resuming it later meant reopening somebody else's conversation, or being told the thread already had an active writer, which it did. The match is now made on the thread's own start time, taken from the transcript's first line, and the newest wins.

- Codex's permission mode is Codex's again. Every launch carried `--sandbox` and `--ask-for-approval` whether or not anyone had opened the setting, so whatever was configured in `~/.codex/config.toml` — or chosen inside Codex's own `/approvals` — was overruled every time, and there was no way to ask Uncoil to stop. There is now: "Provider default" is offered, and it is the default, for every agent. Uncoil adds no flag it was not asked for, and that has to include the flags nobody asked for by default. Read Only is a real mode rather than a label: it used to be quietly turned into Codex's workspace-write, which is to say the one mode whose name promises it cannot write was the one that could. The second code path — the app-server transport, which takes no command line and sends the same choice as two protocol fields — had drifted from the first and fell through to workspace-write for everything it did not name; both now come from one mapping, and on "provider default" it reads the user's own config file instead of substituting Uncoil's idea of a sensible pair. Every flag and every pair was launched against the installed CLI before being offered.

- Agent CLI updates work, and the ones that cannot are no longer offered. Every part of this was one mistake with several faces: the newest version was asked of npm no matter where the tool actually came from. Codex is installed here as a Homebrew cask; npm had published a version Homebrew had not, so Uncoil offered an update, ran `brew upgrade`, got nothing — and reported a failure for a tool that was in fact current. Each install is now asked of its own channel: Homebrew installs of `brew outdated`, npm and Volta installs of the registry, and Grok of itself, since `grok update --check --json` answers with the version it would install. Four fixes follow from the same reading. A cask upgrades with `brew upgrade --cask`, not `brew upgrade` — on a cask the latter looks for a formula by that name, finds none and stops. An npm update now puts its own Node first on `PATH` instead of merely naming its npm: npm is a script with a `#!/usr/bin/env node` line, so it runs under whichever node resolves first and takes its global prefix from *that* interpreter — measured here, nvm's own npm reported `/opt/homebrew/Cellar/node/26.0.0` as its prefix and would have installed Gemini into a Node that Gemini does not come from, exited 0, and left the version untouched. Everything Uncoil runs on your behalf now runs with the PATH your interactive shell has, in its order, rather than a login shell's: `zsh -l` sources `.zprofile` but not `.zshrc`, and nvm lives in `.zshrc`, so the app and the terminal were resolving different programs by the same name. And the four agents that ship their own updater — Claude, Grok, Cursor, Hermes — get a button at last: they had none, because the only thing that produced one was a version comparison they could not take part in. Where a version genuinely cannot be known in advance, Uncoil offers "Check & Update" and says nothing it has not checked; only a version it has actually seen counts towards the badge.

- New sessions no longer open onto a terminal that never prints anything. A session's keystrokes were written straight to its terminal, and a terminal only holds a few kilobytes of input before it makes the writer wait for the program to read some. An agent that stopped reading for a moment — one busy in a long tool call, one that had been paused — was enough: the write never returned, and it was made on the one queue inside the background service that also carries every other session's output and every command Uncoil sends it. Everything stopped at once. Because that service deliberately outlives the app, so agents survive a restart, quitting Uncoil and opening it again found the same stuck service and connected to it: every new session, Claude or Codex alike, came up blank and stayed blank, while the same CLI in Terminal.app was fine. In practice only rebooting cleared it. Input the terminal cannot take now waits its turn instead of stopping the service, and three things back that up: the service's daily scan runs where it cannot block anything, having previously been able to hang the whole service with the timeout meant to end it queued behind the hang; Uncoil's own end of the connection no longer waits on a service that has stopped listening, so the heartbeat that watches for exactly that can still run; and a service that accepts a connection and then says nothing for ten seconds, twice, is ended and started again rather than reconnected to forever.

- The settings sidebar stays where you left it when you change the theme. Uncoil re-identifies its views when the palette changes, because the colours are read in a way SwiftUI cannot track on its own — but that key was attached to the whole settings window, so it rebuilt the source list too and threw it back to the top: exactly where you were standing when you changed the theme, since that is the page the control is on. It is now attached to the page being shown, which is the part that needed it.

- Uncoil no longer disagrees with itself about which CLIs are installed. It had three separate lists of where to look for an agent binary — one for launching a session, one for the Extensions screen, one per usage probe — and they held different directories, so a CLI installed under `~/.volta/bin` was visible on one screen and missing on another, and one under `~/.npm-global/bin` the other way round. There is one list now, and finding a CLI the list does not cover no longer costs a login shell per lookup: the shell's own `PATH` is read once per run instead of once per question, which is what made asking about seven agents slow.

- Agent marks stay visible in the light theme. The marks for OpenCode, Grok, Cursor and Amp were fixed colours rather than palette entries, which is fine on a dark background and not on a light one: Grok's own white measured 1.00:1 against the white panel — the mark was not faint, it was absent — and the other three sat between 1.03 and 2.54 where the app holds everything else to 3. They are palette entries now, inverted rather than dimmed for the light preset, and the contrast test covers every agent mark instead of two of them.

- Gemini's blue is readable on a light background. It never had a light value of its own, and nothing checked it until every mark was brought under the contrast test: the shipped blue measured 2.92:1 on a hovered panel, under the same floor Claude's and Codex's colours were darkened for.

- Sessions no longer freeze, and a frozen one no longer takes the app with it. Two faults in the runtime daemon, both of which ended the same way: a session that stopped responding, a restart button that did nothing about it, and processes left behind to be killed by hand. The first is that the daemon wrote a session's replay to disk on *every* chunk of output — half a megabyte at a time, 8.5 GB in half an hour of ordinary use — on the same queue it uses to carry every session's output and answer every command, so restarting a session meant waiting behind a backlog of disk writes. The replay is now written on a timer, which is all a file nobody reads until the app restarts ever needed. The second is that the daemon wrote to the app with a blocking call: if the app stopped reading for a moment, the socket filled and the daemon stopped inside that write — every session, every command, at once. It now queues what the app cannot take yet, and drops a client that never catches up instead of waiting on it forever.

- Reading a Claude account's limit asks the CLI first, and stops asking for your password. Uncoil went to Anthropic's API first, which meant finding a credential of its own — and when the one on disk was not there it went to the Keychain, where macOS asks before handing another application's login over. On a five-minute timer that is a password prompt five minutes apart, and it never settles during development because the answer is recorded against a signature every rebuild changes. The installed `claude` reads its own login, so it asks nobody anything, and the account it answers for is by construction the one you are working with rather than whatever the found credential belonged to. The API is still there, behind it, for a machine with no CLI installed.

- Uncoil no longer crashes after hours of being left open. Reading Claude's usage panel waits on a file descriptor, and the bit that marks which one to wait on was written in a way that trapped whenever the number the system handed out was 31, 63, 95 and so on — reachable only after enough files had been opened and closed, which is why it took an afternoon of ordinary use to arrive. Descriptors past the end of the set are now refused instead of written past it.

- Picking a filter on a collapsed suite opens it. Choosing what to look at was changing a list nobody could see.
- The Tests screen's `All` filter shows every step again. On a run with failures it fell straight back to the failures, because "the user chose All" and "the user has chosen nothing yet" were the same state internally, and the second one means "lead with what failed".

### Changed

- The changes panel is gone from the session view. It listed the working directory's changed files and its last few commits beside the terminal — a summary of what the agent had done that was quicker to get from the agent itself, or from the project screen, which shows the same thing. Diffs were never in it and are unaffected: they are still on the task screen's Show Diff and in the merge screen.

### Fixed

- Three ways a task file could silently lose tasks are closed. A code fence that never closed — a typo, or a ``` answered with `~~~` — used to run to the end of the file and take every task after it: they disappeared from the app while still sitting in the file. A fence now holds only if it closes, which is the same reading unterminated frontmatter already got. A `#` written inside a task's description — a shell comment, an issue number, a Markdown example — was read as a heading however deeply it was indented, which cut the task's text off at that line and rewrote the section every task below it belonged to; indentation now decides what belongs to a task, for that line as for every other. And a rule written straight under a paragraph is read as the rule it looks like, instead of turning the paragraph's last line into a heading — that one mattered beyond appearances, because a task's section is part of its identity, so everything below the rule changed identity at once and lost the session assignments and board placement saved against it.
- Editing a task's description no longer flattens it. The writer stripped every line's own indentation and deleted every blank line, so a description holding a code fence, a nested list or a paragraph break came back from an edit as one flat run — written to the file, where the structure could not be recovered. A body is now shifted into place rather than reflowed: whatever indentation all its lines share is replaced by the block's, and everything between them survives. The same fault made an agent adding a single note rewrite the whole description; a note is now appended to the body exactly as it stands.
- A task is shown as the sentence it is, not as its first physical line. Task files are written to a column width, so a long task is one sentence broken across several lines — and Uncoil read only the first of them, which is why most tasks appeared to stop mid-sentence. The lines that are only that sentence continuing are now read as part of it and drawn as one wrapped paragraph; in this project's own list that is 107 of 146 tasks. What the file says on the task's own line is untouched, so renaming and every other patch still land exactly where they did.
- What a task says beyond its sentence — a nested list, a fenced example, a second paragraph — is reachable everywhere. It used to live in the document view only, behind a chevron, and nowhere at all in the list. Every list row has that chevron now, and the body is selectable text. Tasks that are only a wrapped sentence no longer offer one, because there is nothing behind it.
- The Tasks screen scrolls smoothly with a long list. Four things were being redone on every redraw of a screen that redraws for anything: the Markdown marks were stripped from every visible row by compiling ten regular expressions per row, per pass; each row scanned every assignment in the project twice and each board card filtered *and sorted* up to five hundred stored results; the heading-and-task interleave was re-sorted for every file; and the board and session views built every row eagerly instead of only the visible ones. All four are now done once and reused.
- Typing in the task search field no longer stalls. Every keystroke fuzzy-scored every task in the project and re-laid out the whole screen; the field stays immediate and the work it causes waits for a pause in the typing.
- A `TODO.md` created in a subdirectory that had none is noticed straight away. The watcher could only watch files that already existed, so a new task file stayed invisible until something else forced a rescan. One filesystem-event stream now covers the project, and it ignores everything that is not a task file — a build writes thousands of files a second and none of them can change what your tasks are.
- A project's own `TODO.md` is found even when git is told to ignore it. Scanning followed the project's `.gitignore`, and a task list is very often kept out of the history on purpose — so the file a project actually plans its work in was the one file Uncoil refused to show. Ignore rules are no longer consulted, files in nested git repositories count as the project's own, and the depth limit is generous enough for a repository inside a monorepo inside a project. What is still skipped is only what cannot hold your tasks: dependency trees and tool caches, by name. `build`, `dist` and `target` left that list — they are as often somebody's own source directory as generated output, and a wrongly skipped file is invisible rather than merely unwanted.
- The sidebar stops calling running agents closed. A session's status lives in memory while the agents themselves live in a daemon that outlives the app, so every session restored at launch had no status — and a missing status was read as "Closed". The app spent the first moment of every launch reporting that your agents had stopped, and went on saying it forever if the daemon never answered. "Not known yet" is now a state of its own, shown as such, and it lasts about a second.
- A daemon hiccup no longer closes every running agent. The daemon is asked once, at the handshake, what it still has; a session left out of that one answer was written to disk as ended, permanently, with no way back — including when the daemon answered while restarting, before it had re-adopted the sessions it still owned. A session missing from one answer is now shown as not yet known and asked about again; only the second silence closes it.
- Gemini sessions no longer show another agent's work. Gemini reports nothing and never binds a session id, which made it the standing fallback for every Claude event that named no session — so a row that had done nothing announced that it was running or waiting for permission. Events are only ever guessed onto a session whose agent reports through hooks at all.
- A session whose record says it ended can no longer keep claiming it is working. Reconciliation skipped ended records entirely, so that disagreement was the one direction nothing corrected.
- The app icon follows the system appearance. In dark mode the Dock showed the light icon — a white tile, at full brightness, next to everything else that had gone dark. The cause was that both the light and the dark artwork had their background painted into the image, and macOS 26 composes an icon the other way round: the app supplies the artwork, the system supplies the background per appearance. The spiral is now a single layer with nothing behind it, recovered exactly from the two existing images, so light, dark and tinted are all drawn from the same one.
- The sidebar no longer reshuffles its sessions while you work. A session that had never been dragged was placed by when it was last active, so every reply from an agent moved its row — usually to the top, usually while the cursor was already on its way to another one. Order is now fixed when the session is created: new sessions join the end of the list, existing ones keep the order you last saw them in, and nothing moves again unless you move it.

## [0.1.2] - 2026-10-23

### Fixed

- Upgrading or switching channels preserves supported settings and completed setup even when the settings file contains newer agent profiles or preferences. Unrecognized records are retained, incompatible files are backed up before conversion, and unreadable settings are never overwritten by startup defaults.
- Selecting an update channel immediately checks that channel for an available release, including when automatic background checks are disabled. Installing an offered update still requires confirmation.

## [0.1.1] - 2026-10-22

### Added

- Settings › About now lets you choose Stable or Edge updates. Stable remains the default. Your choice survives a relaunch, and the installed release channel is shown separately.
- Edge updates use a separate feed. Switching back to Stable waits for a newer Stable build without downgrading the app or its data. Channel changes are disabled while an update is in progress.
- Uncoil updates itself. It checks `uncoil.gokhantopbas.com` once a day for a newer version, verifies what it downloads against a signature before installing it, and tells you only when there is something to install. "Check for Updates…" sits under the Uncoil menu for when you want to ask, and Settings › About can turn the automatic check off. Updates are only ever offered — nothing installs without you saying so.

### Fixed

- Project launcher controls and the Attention Center’s resolve button remain individually accessible to assistive technology.

## [0.1.0] - 2026-08-04

First public beta. Everything Uncoil does today ships in this release — the
dated sections at the end of this file are development entries from before the
project was versioned, and they are part of 0.1.0 too.

### Added

- Uncoil is free software, published under the Apache License 2.0 with a README that explains what it is and how to build it. The only dependency is SwiftTerm (MIT), and the build instructions no longer point at one particular Mac's disk.
- Real multi-window support. ⌘N already opened a second window, but every window read the same stored selection and fought over it; a window now takes an identity when it appears, keeps its own selection and split pane, remembers its frame under a name of its own, and gives everything back when it closes. Opening one by hand asks what it should open on — clone the main window, clone a named window, or start empty — and a clone opens on the source's project and view rather than its session. The arrangement comes back at launch, and quitting is told apart from closing so the last window out does not record a single-window app.
- Settings › CLI Tools answers "what is on this Mac" in one place: per agent, how it was installed, its version, the path on `PATH`, what that path resolves to, and the exact command an update would run. The resolved path is the part that matters — the launcher is nearly always a symlink, and which install a tool belongs to is only visible at the other end of it. "Up to date" is no longer shown before both halves of the comparison are in.
- The project list belongs to the window. An empty window is empty including its sidebar, and a project opened in one window is in that window; its empty sidebar lists the projects the app has and this window does not, one click each, so a clean window is not a dead end. Windows that predate this — the one you already had, and every window restored from an older version — go on showing every project, including ones added later.
- A session is shown in one window at a time, and the others say so. This was already true of the machinery and not of the interface: one `TerminalView` exists per session, an `NSView` has one superview, and a second window mounting the same terminal took it out of the first silently, mid-render. Selecting a session claims it, navigating away gives it up, and claiming never steals — a window that does not have it draws "This session is open in another window" where the terminal would be, names the window that does, and offers both answers: go there, or move it here. Dragging a terminal into a popout still takes it, because someone who did that meant to, and the popout is a window under the same rule.

### Fixed

- Updating an agent CLI installed through a Node version manager works. Reported as "Gemini shows an update but updating fails", and it was three defects at once: install detection asked for substrings that a path like `~/.nvm/versions/node/v24.1.0/bin/gemini` does not contain, so it read as unknown; there was no Gemini update command at all beyond the Homebrew one; and the Homebrew command used the tool's own name, while Homebrew calls them `gemini-cli` and `claude-code`. Detection now follows the symlink — a global npm package always lands under `lib/node_modules` whoever manages the Node — and runs that Node's own npm, so the update goes back where the binary came from rather than into whichever Node the login shell happens to resolve. An install that still cannot be placed says so instead of guessing. And the outcome is checked rather than trusted: the version before and after are compared, so "the command succeeded and nothing moved" is reported as exactly that.
- A request from the menu bar, a notification or the command palette now lands in exactly one window instead of every window at once. A session already open somewhere goes to the window that has it, in preference to the one in front — otherwise "take me to my agent" would have been answered with "this session is open in another window".
- ⌘K opens the palette in the window you are in. A single key monitor closed over the first window's palette, so the shortcut toggled one nobody was looking at.

### Changed

- Settings were reorganised around six categories instead of eight. Four of the old ones held a single page — a category of one is a heading pretending to be a group, and it pushed the pages that belong together apart. Pages also sat where they had been written rather than where they are looked for: Quick Launch is a strip in the interface and was filed under Agents; Menu Bar was a category of its own; Status Tracking writes into Claude Code's own `settings.json`, so it is not a privacy setting. The tree is now General · Agents · Notifications · Appearance · **Uncoil** · About, and every page is reachable from a category that lists it.
- Everything about Uncoil's own machinery is under one heading: Permissions, Uncoil MCP, Agent Status Hooks, Drivers, GitHub and Data and Transcripts. Permissions and the control plane that enforces them had been filed under different categories, which is exactly the question nobody would think to ask in two places.
- "Mode and Keyboard" was two unrelated things on one page: a per-agent trust policy and how the keyboard behaves in a prompt. It is now **Working Mode** under Agents and **Keyboard and Input** under General — which also collects the Option-as-Meta toggle that had been sitting in a "Keyboard" section on the General page, so keyboard settings are no longer in two places. Deep links written against the old page still resolve.
- The working-mode step in first-run setup marks each agent with its own logo. Three cards under one generic glyph read as three copies of the same setting, which is the one thing that page must not say.

- The interface has depth and weight it did not have before. Corner radii were nine different values across the app and are now three, tied to what a surface is — chip, panel, or a sheet that floats above the window — alongside new spacing, motion and elevation tokens. Panels catch a hairline of light along the top edge, floating surfaces cast a real shadow whose density follows the palette (a light window needs a darker shadow than a dark one), and the sidebar sits on its own surface instead of sharing the detail column's fill, so the window reads as two planes rather than one field split by a line. Every animation moved from `easeOut` to a high-damping spring in the same duration range. Two animation bugs fell out of it: the project dashboard's hover ignored `-disable-animations`, and the command palette's transition never ran because nothing animated the condition that mounts it — it now scales in from the top.
- Controls acknowledge the pointer. The two shared button styles now light up under the cursor — a ghost button was previously indistinguishable from a label — and every button gives slightly under the click and springs back. Icon buttons across the sidebar, session header, attention centre, editor control and file tree went with them.
- Prose and data are set in different faces. Mono stays the product's voice on everything that *is* data — ids, paths, branch names, log output, counters, project and session titles — while sentences a person reads (the whole first-run flow, the Extensions screen title and description, empty states) are set in the system face. A paragraph in a terminal face is what made a careful interface read as a developer utility.
- The Extensions search heading still said "Arama"; it says "Search".
- The Extensions window got the same pass. Its navigator, package cards, catalog cards and the rows inside the catalog detail sheet all answer the pointer now — a grid of entirely-clickable cards that reacted to nothing was the worst of it; a card picks up the accent edge and lifts. Disclosure chevrons turn instead of jumping, and the descriptions, summaries, remedies and empty states are set in the prose face while names, versions, paths and counts stay mono. Settings needed none of this: it is built on the platform's own list and controls, which already carry macOS's hover and press behaviour.

- The first-run welcome page shows the full application icon rather than the menu-bar glyph, which was drawn at 17×24 with an inset and read as thin and soft at display size.

- A performance and memory pass across the app. Rendering: session status updates now publish only real changes (hook and PTY events repeat the same status many times a second, and each publish re-rendered the whole window), long lists — packages, updates, task rows, session cards and history — build only their visible rows, run history is no longer re-read from disk at log-output frequency, the Keychain is no longer queried on every catalog render, status orbs draw at 15 fps and stop entirely under `-disable-animations`, and live window resizes no longer walk the whole view tree per frame. Memory: ended sessions release their handlers and keep at most the four most recent terminal buffers, the catalog detail cache is bounded (each entry can carry a skill's whole file set), only the newest 500 audit lines are decoded at launch, resolved permission records expire after seven days, Codex sessions no longer leak per-turn item state or the server log handle, the security scanner streams past files over 16 MB and hashes bytes without a second copy, Bumblebee output is capped at 4 MB like every other process runner, and the command palette lets its file index go when it closes.

### Fixed

- Cleared and read notifications stayed cleared. Marks were dropped for any row that left the list, and task rows leave it constantly — they come from a scan that runs on its own schedule and has produced nothing during the first refreshes of every launch — so every mark the user made was thrown away moments before the same rows came back. A row's absence is now only taken as "over" when the snapshot could have produced it: a session's status row while its session is present, a task row once the scan has produced something. Genuine recurrences still return unread, which is what occurrence signatures were always for.
- A skipped setup step counts as answered. Declining to add a project during first-run left "Finish setup" in the sidebar on every launch afterwards, forever; skipping is an answer, and a flow the user has been through has no remainder. Everything a skipped step would have configured is still in Settings, and About still restarts the whole flow.

### Added

- A project with no `TODO.md` is offered one, on its General page, with a sentence about what the file buys: a Tasks tab, agents assigned to checkboxes, review and merge. It writes a starter file on request — the same template first-run setup uses — and "Not for this project" retires it for that project permanently. Tasks were previously invisible to anyone who skipped the first-run step, since without a task source there is no Tasks tab to discover.

### Changed

- The Sessions panel's "Organise Automatically" is now a quiet heading action rather than a full bordered button that outweighed the panel it belonged to.

- The runtime daemon now reaps abandoned sessions: a session with no client attached for 24 hours that has shown no sign of life in as long is terminated (its agent CLI and MCP helper go with it). "Sign of life" is terminal output *or* CPU time — an agent quietly waking now and then to check a timer or a date burns CPU and is never touched, and a quiet-but-open session in the app stays the app's business. Without this, sessions left behind by quit apps and dev builds accumulated indefinitely.
- Finished the Turkish→English string migration the tests were still asserting against: 96 pre-existing unit-test failures traced to stale Turkish expectations and fixtures, plus genuine half-migrated output in code — fuzzy search had lost its Turkish case/diacritic folding ("gorev" no longer matched "görev"), the menu bar still said "kuyrukta/bloklu", quarantine audits said "(bulgu f1)", the stale-edit sheet mixed "# Your edit" with "# Dosyadaki hâli", and orchestrator plans said "Dalga N". The test scheme now pins `en-US` so the suite is deterministic on non-English systems. All 1418 tests pass.

### Added

- Added two catalog pages to the Extensions window — **MCP Catalog** (the official MCP Registry) and **Skill Catalog** (GitHub): a searchable, paginated grid with popularity views where the source has them (Popular / Trending / Hot), official/deprecated/audit badges, installed and update-available markers, and a detail sheet with publisher, repository, versions, release history, license, GitHub stars, required environment variables (secrets flagged), third-party audit results and the file list. Installing goes through the machinery ordinary installs use: MCP servers become version-pinned definitions planned per selected agent through the adapter's diff-and-backup transaction (an agent that already declares the name is blocked, not overwritten); skills are staged, run through the security scanner, Bumblebee and the install guard, then land as one immutable revision (pinned to the registry's content hash) symlinked into each chosen agent. Responses are disk-cached with a stale-cache fallback shown as such when offline. Skill discovery runs on GitHub through the app's existing device-flow session — seed sources (topics, a SKILL.md search, a small curated list) merged and deduplicated, sections computed transparently from stars and activity (stars are labelled as stars, never as installs), each repository's tree walked at a pinned commit so a repo holding many skills offers each one separately — no extra API key for any catalog source. Both catalogs filter and rank locally — the MCP registry's alphabetical noise is replaced by a curated Featured section (GitHub, Chrome DevTools, Context7, Sentry, Notion, Stripe, Supabase, Linear, Firecrawl) plus a documented quality rank, and browse views hide entries with nothing to install, no description, `awesome-` index repos, near-zero-star shells and predominantly CJK listings (search still finds everything). See `docs/current/extensions/CATALOG.md`.

- Added a first-run flow, in its own window, over nine skippable steps: what Uncoil is and which language to read it in; which agent CLIs are on this Mac (detected, versioned, with a copyable install command for what is missing — Uncoil never runs an installer itself); account profiles and their isolated config roots, with the provider's own login one click away; the status hooks and the notification permission, spelled out with the backup they write and the user's own hooks they leave alone; **what the agents may do** — the eight MCP tools grouped into what is granted by default and what stays opt-in (Computer Use, task delete/orchestrate/worktree/merge), with the intersection rule and the `{"action":"help"}` self-documentation shown rather than described; the first project, its git status and the editor; **tasks**, where the project just added is scanned for `TODO.md` and either counted (open tasks, paths, how a task becomes agent work) or offered a starter file that never overwrites an existing one; and **extensions**, which introduces the security scanner's rating ladder before offering to take over the skills and MCP servers already installed by hand — each adoption going through the same planner, diff and backup the Extensions window uses. Every step can be skipped and the whole flow can be left from the corner; what was skipped stays listed as "Finish setup" at the bottom of the sidebar, and Settings › About can run the whole thing again.
- Rebuilt Settings on macOS's own furniture and split ten flat panes into a category tree: a source list with General / Agents / Notifications / Menu Bar / Appearance / Privacy and Permissions / Integrations / About, `Form(.grouped)` detail pages with system controls and system type, a resizable window (it was pinned at 660×620), rows that stack their control under the label when the window gets narrow, and a search box that matches the *settings inside* a page rather than page titles — "reminder", "icon" and "silent" all find something now. Existing deep links (`defaults`, `transcripts`, …) still resolve.
- Made notifications answerable per event instead of three global switches: permission, input, turn done, error, task done, merge ready and login needed each carry their own on/off, priority and sound, resolved event → project → global. Delivery filters were added alongside — notify only while Uncoil is in the background, stay quiet about the session already on screen, and group a project's banners into one Notification Center stack.
- Added repeat reminders: a state nobody has answered — an agent waiting for input, a permission request, a lost login — re-announces itself on a configurable interval, up to a configurable count. A sweep re-checks the session's *current* status before each repeat, so a reminder for something the user already handled is dropped rather than fired. Momentary events (a finished turn) are excluded: there is no condition left to remind about.
- Added quiet hours, including windows that wrap past midnight, with an option to let high-priority events (an agent that cannot proceed) through anyway.
- Gave the menu-bar monitor its own settings page: icon style (Uncoil mark, SF Symbol, or counters alone), a single-colour option, which counters ride next to it (running / waiting / problems / tasks), hiding the item entirely while idle, which sections the drop-down carries, and a live preview showing both the current state and a busy one.
- Notifications now also come from the Attention Center, so failing tests, merge conflicts, runtime trouble, lost logins, finished tasks and merge-ready branches can notify — each governed by its own event setting. Permission and input stay with the hook reducer, so nothing is announced twice.
- Gave settings text inputs the ordinary form shape — label above, full-width field below — instead of the platform's label-on-the-left row, and gave the well an edge that can actually be seen. The palette's `bg`, `panel` and `border` sit within 5–16/255 of each other in the dark theme, so a field drawn from them was a rectangle nobody could find; the border now comes from `textFaint`, and `SettingsFieldRenderTests` renders a field offscreen and asserts on measured contrast, so "the field is invisible" is a failing test rather than a bug report.
- Added Project Run / Dev Preview: a Run tab on the project dashboard that starts the project's development environment — dev servers, Xcode builds, compose stacks, multi-process chains with dependencies — from configurations living in the repo-owned `.uncoil/run.json`. Uncoil detects likely configurations from package scripts, Xcode containers, compose files, Makefiles, Procfiles, pyproject and static sites (root plus one directory level); detection only ever suggests and never overwrites what a user or agent wrote. Each run shows live status, a log tail, a preview-URL link, and — on failure — a machine-readable diagnosis (port in use, command not found, missing dependencies, invalid scheme, docker down…) with a hint. The same feature is exposed to agents as the `uncoil_run` MCP tool (list/detect/status/logs/start/stop/restart/update/remove), so "fix the project run configuration" is a workable instruction: the agent reads the failure, repairs the file, and retries. See `docs/current/RUN_PREVIEW.md`.
- Added a default run configuration per project: star one in the Run tab (or set `"default": true` in `.uncoil/run.json`, or call `uncoil_run set_default`) and every session header gains a play/stop button for it in the top-right control cluster — the project can be started and stopped without leaving the agent conversation. Id-less `uncoil_run` calls (`{"action":"start"}` and friends) resolve to the same default, so an agent told "run the project" doesn't need to discover configuration ids first; a project with a single configuration needs no flag at all.
- Made runs observable and steerable while they live: each row shows a live three-line output pulse and a spinner while starting, the full log view gains an stdin field (Flutter's `r`, REPL commands) mirrored by the MCP `send_input` action, every run writes its own timestamped log with the last ten per configuration browsable from a history popover (and the `history` action), run buttons are coloured (green start, red stop) in the Run tab and the session header, and a failed run's banner offers "Fix with agent" — one click hands the diagnosis, log tail and repair instructions to the project's most recent agent session.
- Fixed `uncoil_tasks` missing from the MCP helper's tool catalogue: the capability was routed and documented in-app but invisible to agents' `tools/list`, so no agent could actually call it.
- Rebuilt the sidebar tree on AppKit's outline view while keeping every row's design: dragging now shows an insertion line between the exact two rows a session or project will land between, a session can be dropped straight into a group (a collapsed one included) and reordered inside it, ⌘- and ⇧-click select several sessions without first turning on the selection mode, and the arrow keys walk the tree. Rows are recycled, so a status tick redraws one row instead of the whole list. Dragging still works from anywhere on a row — the grip is the hint, not the only handle — and dropping a session outside the window still opens it in its own.
- Added a real hierarchy to the sidebar: a project's groups and sessions now indent under it with a hairline tying them to it, a session inside a group indents once more, and a collapsed project says how many sessions it is hiding. Projects order and pin among themselves; sessions order and pin among their own siblings, with "Move Up/Move Down" beside the drag for when a steady hand is not wanted. A project's context menu can create an empty group to drag sessions into, and a grouped session can be taken back out from its own menu.
- Added a new palette: a violet highlight in four states with its own muted surface, border and text-on-highlight, a brand colour that stays the same in both themes, and per-theme success/warning/danger/info — the green that reads on black is unreadable on white, so they can no longer be one fixed value. Every pair the app puts on screen is checked by `ThemeContrastTests`; the pressed highlight is held to the secondary bar rather than the text bar, because the shipped dark pair measures 4.34:1 there and the state lasts as long as a mouse button is down.
- Added a theme sampler that renders both palettes to PNG offscreen (`TEST_RUNNER_UNCOIL_THEME_SAMPLE_DIR=… xcodebuild test -only-testing:UncoilTests/ThemeSamplerRenderTests`), so a palette change can be looked at rather than only asserted about.
- Added macOS notifications that actually arrive, and a place to see why they do not: Settings → Bildirimler now shows whether macOS has authorised Uncoil, asks for permission when that is still possible, opens System Settings when it is not (macOS never asks twice), and sends a test notification on demand. Permission is requested once at launch instead of from inside whichever notification happened to be first — which is how a refusal, or a prompt nobody saw, turned into every later notification vanishing in silence.
- Added a pulsing sidebar row for the session a notification came from: it breathes in the colour of what it is waiting for — an approval, an answer — and keeps doing so after a finished turn, which otherwise looks exactly like an idle session, until the session is opened.
- Added `-notification-selftest`, which reads the authorization state, posts one notification and reports what the system says was delivered, so "do notifications work here?" has an answer that does not involve watching for a banner.
- Added a warm project page: git state, worktrees, pull requests and the task count are kept between visits instead of being rebuilt every time the project is opened. Reopening a project now draws the last known page immediately and refreshes behind it only once the page is a minute and a half old — or straight away after something Uncoil itself changed, like creating a worktree. The Tasks screen keeps its scan the same way, so returning to it costs a stat per file rather than a full re-read.
- Added skeleton placeholders for the first load of a project, in place of panels that sat empty or asserted the wrong empty state ("this folder is not a git repo") for the moment before the answer arrived.
- Added the macOS text-editing keys to agent prompts: ⌘⌫ discards the line, ⌥⌫ deletes the word behind the cursor, and ⌘←/⌘→ jump to its start and end. Command never reaches a terminal on its own — AppKit keeps it for menus — so these did nothing at all before; ⌥←/⌥→ already moved by word and are left to the terminal.
- Added a real line editor to structured Codex sessions, which had been accepting plain ASCII and backspace and nothing else: the prompt now has a cursor that moves by character and by word, deletes that respect it, and accepts any character a keyboard can produce — Turkish letters were silently dropped before.
- Added a highlight to the board column a task card is about to land in; until now a drop said nothing until the file had already been rewritten.
- Fixed the sidebar's project rows growing when the agent launcher faded in on hover, which shifted every row below and broke the alignment: the launcher now floats over the row instead of being laid out inside it, so hovering changes nothing but opacity.
- Added reordering and pinning to the sidebar's projects: drag a project row from anywhere to move it (no handle — unlike a session, a project has nowhere else a drag could take it), pin one to hold it at the top, or nudge it up and down from the context menu. The order persists.
- Added the Uncoil logo as the menu-bar icon, replacing the symbol-and-counter cluster: plain (theme-adaptive) when idle, the color logo while agents are working, and a yellow version whenever anything waits on the user — input, permission, or a problem. Waiting always outranks working.
- Added creating a task from the Tasks screen: "New task" opens a sheet with the file, the heading to file it under, and a live preview of the exact line — written through the same byte-range patch path as every other edit, matching the siblings' indent and list marker (an ordered `3.` is followed by `4.`), so the file's structure is never disturbed.
- Added model, effort and working-mode selection to task dispatch — in both the dispatch sheet and the bulk-start sheet — with the options detected from each installed CLI: Claude's model/effort lists come from its own `--help`, Codex's default model from `~/.codex/config.toml`, and effort lands as `--effort` for Claude and `model_reasoning_effort` config for Codex (applied to the app-server path too).
- Added a "Start automatically" toggle to dispatching: when off, the session opens with the chosen model/effort/mode and the prompt is typed into it — Codex's structured composer included — but nothing runs until the user presses Enter.
- Added a redesigned project header with the Genel/Tasks switch inside it, an open-task badge, and no Tasks tab at all when the project has no task file.
- Added a proper "Start tasks…" sheet in place of the orchestrator plan alert: searchable task list, multi-select seeded from the plan, skipped-task reasons inline, and a Claude/Codex picker that dispatches the selection in one click.
- Added per-row "Start" menus that name the agent before it is called, and a sent-task message that says which agent and session took the work.
- Added quick git actions per task: a commit sheet listing the changed files (only ticked files are staged), an editable task-derived message, and one-click "Commit + open PR" via gh.
- Added `-project-area tasks` and a TODO.md file to the demo fixture for deterministic Tasks-screen runs.
- Added an Extensions menu to the menu bar: opening any Extensions screen directly, plus rediscovery, health check and a Bumblebee scan without going through the command palette.
- Added creating a skill inside Uncoil (name, description, body, and the installed agents to link it to) and taking one in from a folder, both landing in the store as immutable revisions.
- Added "adopt everything" on the Skills and MCP Servers screens, behind a confirmation that says what is copied, what is backed up and what is skipped.
- Added a window-wide notice stack to Extensions: messages stack instead of replacing each other, what went well fades on its own, and a warning or failure stays with its full output behind a "Detail" toggle.
- Added real feedback to Run Health Check: it shows it is running, opens the Overview, and reports how many checks passed, warned or failed, with every line available in the notice's detail.
- Added download progress to the Bumblebee install: the release step, the downloaded megabytes, verification, unpacking and installation are each named as they happen.
- Added "Verify the version" on the Security screen, which asks the installed binary for its version and runs its self-test without scanning anything.
- Added MCP servers to "adopt everything": a server's definition is taken over into the store the way a skill's files are, with the same plan, backup and confirmation.
- Added one-click Bumblebee installation from the project's own GitHub releases: the archive is verified against the `checksums.txt` published with it, unpacked with its rule files into Uncoil's tools directory, and refused outright on a mismatch. No install script is ever fetched or run.
- Added a window-wide search to Extensions: it filters the sidebar and lists matching extensions, agents, sources, findings, updates and activity entries, each row opening the screen that owns it.
- Added a search field to the Assignments screen and `-route extensions`, `-extensions-section <name>`, `-extensions-query <text>` for opening a given Extensions screen deterministically.
- Added the Project Tasks system end to end: lossless `TODO.md` discovery and parsing, byte-range patching, document, list, Kanban and session views, task↔session metadata with fingerprint relinking, claims, orchestration, worktree/review/test/merge flows, the `uncoil_tasks` MCP surface, and per-file git state with conflict-aware read-only editing.
- Added task test runs, review verdicts and merge attempts as persisted results, with completion refused on a failing test or a review that asked for changes, and a merge screen that shows the diff, runs, verdict and every remaining blocker before the user approves.
- Added task events to the Attention Center and menu bar, with shortcuts to a project's board, its task sessions and stopping its orchestrator.
- Added Gemini CLI, Cursor and Amp config management through one shared JSON adapter, and surfaced the config transaction plan and one-click rollback in the Agents screen.
- Added per-source-class capabilities for extensions, bundled-extension manifest verification, adoption of externally installed extensions with a diff and backup, and remote MCP health, capability diff and server-reported version.
- Added extension discovery sources, an install preview (owner, licence, commit, scripts, permissions, agents, findings, exact commit, diff) and install guards that refuse a moving reference, a blocked finding, unapproved executables or an invalid structure.
- Added the Bumblebee integration layer: binary resolution order, version and self-test handling with untrusted results on failure, NDJSON scan parsing with `scan_summary` validation, a single-scan lock and per-kind timeouts, both lock files, and a threat catalog versioned apart from the binary with validation, diff and rollback.
- Added Uncoil's own security findings for changed shell commands and unsigned binaries, and made quarantine disable an extension everywhere while deleting nothing.
- Added backup and restore with schema validation, opt-in transcripts, secrets never exported, missing-extension reporting from exact commits, and an all-or-nothing restore.
- Added a release pipeline script with hardened runtime, signature verification and optional notarization/stapling, plus an uninstall plan that removes what Uncoil created and keeps what the user wrote.
- Added a schema registry so every persisted shape declares its version, with older bare-array documents still read and documents from a newer version refused rather than half-read.
- Added a one-click acceptance workspace with Swift and JavaScript samples, deterministic process fixtures, and permission-classified fake MCP tools.
- Completed the guided acceptance flow for Claude and Codex sessions, grouping, bulk actions, reconnect and replay, worktrees, Browser, Computer Use permission decisions, process recovery, and session artifact reporting.
- Added command-palette Debug Bundle export with scoped app/runtime logs, agent versions, sanitized configs, MCP diagnostics, permission decisions, crash reports, acceptance results, and system information.
- Added runtime protocol negotiation, heartbeat, crash recovery, sleep/wake reconnect, graceful upgrade drain, bounded replay storage, log rotation, process limits, and real daemon integration tests.
- Added persisted quit behavior with “Keep sessions running” and “Terminate all agents on quit” choices.
- Added explicit main-window recreation, frame autosave, and project/group/session selection restoration.
- Added closed-session history with persisted exit/restart metadata and safe versioned metadata migration.
- Added deterministic Claude and Codex session resume, including Codex rollout metadata discovery.
- Added a session preset editor for provider, arguments, prompt template, permission mode, and capability boundaries.
- Added opt-in transcript retention with 7-day, 30-day, and unlimited policies plus confirmed sensitive transcript cleanup.

### Changed

- Settings no longer uses the app's bespoke mono type and hand-drawn panels. It is the one surface where matching macOS beats matching Uncoil, because that is where a user arrives with expectations from every other app they own.
- The menu-bar monitor's on/off switch moved out of `UserDefaults` and into settings.json alongside the rest of its options; a deliberate "off" from an older build is carried over on upgrade.
- Codex sessions run the Codex CLI again, the way Claude sessions run theirs. The app-server protocol speaks JSON rather than running a TUI, which left Uncoil owning the prompt, the history and the editing — and a new session opened onto a bare cursor with none of it. The protocol client stays behind `-codex-app-server` rather than being deleted: structured approvals and turn state are built on it, and its tests still run.
- Reorganized active product, MCP, and historical reference documentation.
- Made background GitHub Keychain reads non-interactive so development builds no longer repeatedly request the login password.
- Moved transcript writes off the UI thread and shell-quoted preset arguments before launching child sessions.

### Fixed

- Fixed a theme switch reaching only the parts of the window that happened to redraw for some other reason: the sidebar changed while the session header and the terminal stayed in the old palette. `Theme` reads the live palette statically, so nothing told SwiftUI to re-evaluate — the windows now rebuild their content when, and only when, the colours change, and terminals survive it because they are owned by the registry rather than by the view.
- Fixed the terminal keeping its old background after a theme change, and agents rendering a dark theme inside a light Uncoil. Live terminals are re-painted on the spot, and the terminal now answers the question agents actually ask — SwiftTerm reports its background colour over OSC 11, and `COLORFGBG` says the same thing for the CLIs that read it — so an agent starting in a light Uncoil picks its light theme. An already-running agent keeps the colours it chose: nothing can re-ask it without restarting the session, and the history is worth more than the palette.
- Fixed the app's accent being the Codex brand blue: 47 of its 48 uses were the interface's own accent rather than anything to do with Codex, and they now read the palette's highlight. The provider mark stays the agent's own colour.
- Fixed the sidebar's multi-select mode leaving the session rows without their checkboxes, and the previously selected row keeping its highlight after the selection moved. Sidebar rows are recycled, so anything they draw from outside their own record — the checkbox column, the selection — now rebuilds the rows that care, and only those.
- Fixed the console filling with "Publishing changes from within view updates is not allowed" from two places. Opening a session marked the record started from inside `makeNSView` — the line right below it already deferred the status change for exactly that reason — and reloading the sidebar's rows makes AppKit re-map the selection on the spot, whose answer was written straight back into SwiftUI state mid-update.
- Fixed the project rows sitting too far from the sidebar's left edge; indentation is there to show what belongs to what, and a top-level row belongs to nothing.
- Fixed dragging a session out of the window writing a text clipping onto the desktop instead of opening the session in its own window: the drag offered outside apps a copy, the Finder took it, and a drag something accepted can never count as "refused everywhere" — which is the condition for popping out. Nothing outside Uncoil is offered a session any more.
- Fixed the pinned marker showing as a yellow dot instead of a pin. The icon was asked for by a name the bundled font does not have — it is the outline set, with no filled variants — and an unknown name falls back to a dot, silently. Pinned is now the same pin as the button that sets it, filled, in the same colour.
- Fixed the project file tree reading directories it had no reason to read: folders were listed again on every redraw of their parent, whether or not they were open, and the listing was capped at 120 entries to keep that affordable. A folder is now read when it is opened, once, and shows everything in it.
- Fixed the Tasks tab stalling the app: discovery and parsing ran synchronously on the main thread and the watcher re-parsed everything every five seconds; scanning now runs off-main with per-file change stamps, debounced events, and a poll that only fires when a file actually changed.
- Fixed the false "No TODO.md found" flash before the first scan finished; the empty state now appears only after a scan really came back empty.
- Fixed the click-freeze when dispatching a task with a worktree: `git worktree add` ran on the main thread.
- Fixed the parser silently dropping numbered checkboxes (`1. [ ]`), `[-]`/`[~]`/`[/]` marks, blockquote tasks and setext-heading grouping — this repo's own TODO.md had 45 tasks that never appeared.
- Fixed the Tasks default view: List is the landing view; Document is an option, not the default.
- Fixed the Extensions overview grid: tiles with a detail line were taller than the ones without, so the grid read as misaligned; every tile is now the same size and the columns adapt to the window.
- Fixed the Assignments matrix using fixed column widths, which pushed it out of a narrower window instead of resizing with it.
- Fixed the assignment screens offering every known agent: only the agents actually detected on this machine are listed, since binding an extension to an absent agent manages nothing.
- Fixed an adopted or Uncoil-created extension disappearing on the next discovery pass, because discovery kept only Uncoil-owned packages.
- Fixed the app opening in the screen's top-right corner: the main window's frame restore picked `NSApp.windows.first` — which is the menu-bar extra's 32×30 status-item window — and saved *its* position under the main window's name, and `.defaultPosition(.center)` centred the window's origin before its size was known so it grew into the corner. The frame is now bound to the real window, an implausible saved frame is discarded, and a first launch is centred properly.
- Fixed the Bumblebee integration calling flags the binary does not have (`--json`, `--ndjson`, `--lock-file`), which made every scan fail with "flag provided but not defined" and left the version unknown. Uncoil now uses `scan --profile … --root …`, `selftest -quiet` and plain `version`, and reads the `record_type` schema the scanner actually emits.
- Fixed scans running without the exposure catalog that ships beside the binary, which meant a scan could only ever report inventory and never a single finding.
- Fixed a manual scan having nothing to scan: it now covers the store, the shared `~/.agents/skills` location and every managed revision.
- Fixed the Extensions window using the system scrollbars instead of Uncoil's, because the style was applied to the ScrollView rather than to its content.
- Fixed skills counting as "broken" for agents they were never assigned to, which reported healthy installs as failing symlinks, and stopped Repair from linking every skill into every agent.
- Fixed adoption leaving every agent reading its own copy: a skill's files now move into the store once, each agent folder is backed up and replaced with a symlink to that copy, the detected duplicate is removed, and the skill stops being reported as unmanaged. Adopting looked like it did nothing precisely because of this.
- Fixed `GitService` trimming its command output, which ate the leading space of a ` M path` porcelain code and returned the first changed file's path one character short.
- Fixed moving a task into a file whose last line had no newline gluing the moved block onto that line, and the same case in `create_subtask` over MCP.
- Fixed relative paths being computed by string prefix, which collapsed every nested file to its bare name because macOS reports `/private/var` where the URL says `/var`.
- Fixed the backup secret heuristic matching any field whose name contained "key", which silently dropped the permission decisions.
- Fixed the extension registry file being collected three times in a backup because three contents name it.
- Fixed stale Claude Code hook entries pointing at a deleted DerivedData bundle by repairing Uncoil's own entries at launch.
- Injected the bundled Uncoil MCP server and session-scoped control-plane environment into Codex launches without modifying the user's global Codex configuration.
- Redacted secrets, prompt/history fields, home/temp/project/external-volume paths, and token-bearing CLI arguments from diagnostic exports.
- Moved the foundation plan to `docs/roadmap/FOUNDATION_PLAN.md`.
- Established `TODO.md` as the canonical implementation backlog.
- Replaced the legacy UI-control MCP with Computer Use for Codex.
- Disabled project-scoped tooling for Claude Code.
- Embedded executable helpers under `Contents/Helpers` so macOS accepts their code signatures.
- Added an explicit runtime protocol mismatch alert and hardened daemon single-instance and child cleanup behavior.
- Restored daemon-backed session persistence, reconnect, and terminal replay across app restarts.
- Fixed running-app reopen events producing no visible main window.

### Removed

- Removed the legacy project-level UI-control MCP configuration.
- Removed ignored Finder metadata files from the repository tree.

## 2026-07-24

### Added

- Session groups, bulk session actions, and automatic organization.
- Agent Browser and Computer Use driver settings.
- Provider working-mode settings.
- Foreground process-group terminal resize support.

## 2026-07-23

### Added

- Original clean-room SwiftUI application foundation.
- Persistent terminal runtime daemon.
- Six-tool MCP control plane with orchestration, permissions, artifacts, browser, and computer capabilities.
- Command palette, settings, themes, notifications, popout windows, and split sessions.