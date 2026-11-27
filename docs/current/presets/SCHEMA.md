# Interface preset file format, version 1

An **interface preset** is a named set of Uncoil interface settings: theme,
attention, notifications, menu bar, sidebar, quick launch, terminal and
shortcuts. It is a different thing from a *session preset* (`SessionPreset`,
`presets.json`), which is a role a child session can take, and from a
Blueprint.

This document describes the file an export writes and an import reads. It is
also the contract for a future community preset service: the server will
validate uploads against this same schema, and the golden fixtures in
`Tests/Fixtures/presets/` (with their expected outcomes in `expected.json`) are
the shared test cases. If a fixture's outcome changes, the contract has
changed.

The code that enforces this document is `InterfacePresetValidator` and
`InterfacePresetSchema` in `App/Core/InterfacePresetValidator.swift`. Where the
two disagree, the code is wrong or this document is out of date. Fix one of
them.

## Design rules

- **No free text in the payload.** Outside the envelope's `name`,
  `description` and `tags`, every value is a boolean, a number, a value from a
  fixed list, or a colour. No paths, URLs, command lines, bundle identifiers,
  account names or other strings a person can write into.
- **Nothing personal or machine-specific.** Accounts, agent binary locations,
  launch arguments, permission and capability settings, the working mode an
  agent runs in, language, onboarding progress, per-project notification
  settings and window frames are never part of a preset (see
  [Never included](#never-included)).
- **Untrusted by default.** Every file is validated before use, including the
  app's own `interface-presets.json` when it is read back. Unknown keys are
  dropped and reported, out-of-range numbers are clamped and reported, and a
  few problems refuse the whole file.
- **Sections are optional.** A preset carries only the sections it names.
  Applying it changes those sections and leaves every other setting alone.
  Inside a section, a missing field means that field's default.

## Envelope

```json
{
  "schema": "uncoil.interface-preset",
  "version": 1,
  "id": "night-shift",
  "name": "Night shift",
  "description": "Dark, calm, and only permission requests make a sound.",
  "tags": ["dark", "calm"],
  "createdWith": { "app": "Uncoil", "version": "0.5.1", "build": 12 },
  "settings": { "attention": { "animation": { "enabled": false } } }
}
```

| Field | Type | Required | Rule |
|---|---|---|---|
| `schema` | string | yes | Exactly `uncoil.interface-preset`. Anything else is refused (`wrongSchema`). |
| `version` | integer | yes | `1`. A higher version is refused (`unsupportedVersion`). An older reader never half-reads a newer file. |
| `id` | string | no | 1–64 characters from `A–Z a–z 0–9 . _ -`, starting with a letter or digit. If it is missing or invalid, a new id is assigned (`invalidID`, warning). Ids starting with `builtin.` belong to the presets that ship with Uncoil. An import never takes one over and gets a new id. |
| `name` | string | yes | Trimmed, 1–60 characters, one line, no control or invisible formatting characters (`invalidName`, refused). |
| `description` | string | no | Trimmed, at most 280 characters. Line breaks are allowed, other control characters are not (`invalidDescription`, refused). |
| `tags` | array of strings | no | At most 8 tags. Each is trimmed, 1–24 characters, on one line (`invalidTags`, refused). A tag repeated case-insensitively is dropped (`duplicateEntry`, warning). |
| `createdWith` | object | no | `{"app": "Uncoil", "version": "<x.y.z[-suffix]>", "build": <integer>}`. Anything else is ignored (`invalidOrigin`, warning). |
| `settings` | object | yes | See below. It must contain at least one known section (`emptySettings`, refused). |

Any other top-level key is dropped (`unknownKey`, warning).

The whole file may be at most **256 KB** (262,144 bytes). A larger file is
refused before it is parsed (`tooLarge`). A file that is not JSON (`notJSON`)
or whose top level is not an object (`notAnObject`) is refused.

## Value types

| Type | Accepted form |
|---|---|
| boolean | JSON `true` / `false`. `0`, `1` and `"true"` are wrong types. |
| number | A JSON number, clamped into the field's range. |
| integer | A JSON number with no fractional part, clamped into the field's range. |
| choice | One of the listed strings, exactly. |
| colour | `#RRGGBB`, six hexadecimal digits. Written back in upper case. |
| attention colour | `status`, `token:<name>` (`highlight`, `warn`, `ok`, `info`, `danger`, `accent`, `text`), or `#RRGGBB`. |
| sound | `default`, `none`, or one of `Basso`, `Blow`, `Bottle`, `Frog`, `Funk`, `Glass`, `Hero`, `Morse`, `Ping`, `Pop`, `Purr`, `Sosumi`, `Submarine`, `Tink`. Nothing else, and never a path. |
| stop after | `never`, `cycles:<1–100>` or `seconds:<1–600>`. |
| table | An object whose keys come from a fixed list. Unknown keys are dropped. |
| list | An array of unique values. Repeats and entries past the limit are dropped. |

A value of the wrong type is dropped (`wrongType`). A string outside its list
or format is dropped (`invalidValue`). A number outside its range is clamped
(`clamped`). All three are warnings: the rest of the preset still applies, and
the dropped field takes its default.

## Sections

### `theme`

| Field | Type |
|---|---|
| `appearance` | choice: `system`, `light`, `dark` |
| `palette.isLight` | boolean |
| `palette.colors` | table of colour, keyed by palette slot |

The palette is ignored when `appearance` is `system`, because the app then
follows the Mac with its own light and dark palettes. The palette slots are
the keys of Uncoil's `theme.json`: `amp`, `antigravity`, `bg`, `border`,
`brand`, `claude`, `codex`, `cursor`, `danger`, `gemini`, `grok`, `highlight`,
`highlightActive`, `highlightBorder`, `highlightHover`, `highlightMuted`,
`info`, `ok`, `opencode`, `panel`, `panelActive`, `panelHover`, `terminalBg`,
`terminalFg`, `text`, `textDim`, `textFaint`, `textOnHighlight`, `warn`. A slot
that is missing keeps the value of Uncoil's own light or dark palette, depending
on `isLight`.

A palette whose text fails Uncoil's contrast requirements (WCAG 2.1 contrast,
4.5:1 for body text and 3:1 for secondary text and marks) is accepted with a
`lowContrast` warning.

### `attention`

| Field | Type / range |
|---|---|
| `rules.<trigger>` | table keyed by `permission`, `input`, `turnDone`, `backgroundWait`, `subagentWait`, `problem`, `unread` |
| `rules.<trigger>.mark` | boolean |
| `rules.<trigger>.orb` | choice: `status`, `calm`, `hidden` |
| `rules.<trigger>.animate` | boolean |
| `rules.<trigger>.color` | attention colour |
| `rules.<trigger>.indicator` | choice: `border`, `wash`, `borderAndWash`, `leadingBar`, `dot`, `glow`, `none` (absent means "follow the global indicator") |
| `rules.<trigger>.priority` | integer 0–100 |
| `indicator.kind` | choice, as above |
| `indicator.borderWidth` | number 0.5–3 |
| `indicator.followRowCorners` | boolean |
| `indicator.cornerRadius` | number 0–12 |
| `indicator.washOpacity` | number 0–0.4 |
| `indicator.borderOpacityLow`, `indicator.borderOpacityHigh` | number 0–1 |
| `indicator.barWidth` | number 2–6 |
| `indicator.dotSize` | number 4–10 |
| `indicator.glowRadius` | number 1–8 |
| `animation.enabled` | boolean |
| `animation.period` | number, seconds per full cycle, 0.4–8, with the photosensitivity floor below |
| `animation.curve` | choice: `easeInOut`, `linear`, `step` |
| `animation.maxSimultaneous` | integer 0–200 (0 = no limit) |
| `animation.synchronised` | boolean |
| `animation.stopAfter` | stop after |
| `animation.respectReduceMotion` | boolean |
| `animation.animateWorkingOrb`, `animation.pulseWaitingOrb` | boolean |
| `acknowledge.mode` | choice: `onView`, `onReply`, `never` |
| `acknowledge.viewDwell` | number 0–5 (seconds) |
| `scope.sidebarRows.color`, `scope.sidebarRows.motion` | boolean |
| `scope.statusOrb.color`, `scope.statusOrb.motion` | boolean |
| `scope.attentionRailColor`, `scope.menuBarIconColor` | boolean |
| `markDirectedSessions` | boolean |

**Photosensitivity floor.** An `animation.period` below **0.34 seconds**, which
is faster than three flashes a second (the WCAG 2.3.1 threshold), refuses the
whole preset (`unsafeBlinkRate`). This applies to every curve, not only
`step`. It is checked before clamping, so a file cannot rely on the clamp to
make a strobe acceptable. A period from 0.34 up to the app's own minimum of 0.4
is clamped to 0.4 with a warning.

### `notifications`

| Field | Type / range |
|---|---|
| `enabled` | boolean |
| `priority` | choice: `low`, `normal`, `high` |
| `sound` | sound |
| `events.<event>` | table keyed by `permission`, `input`, `turnCompleted`, `backgroundWait`, `problem`, `taskCompleted`, `mergeReady`, `loginRequired`, `unusedQuota` |
| `events.<event>.enabled` | boolean (absent: follows the global setting) |
| `events.<event>.priority` | choice, as above |
| `events.<event>.sound` | sound |
| `events.<event>.remind` | boolean |
| `events.<event>.channels.<channel>` | boolean, keyed by `banner`, `sound`, `dockBadge`, `dockBounce`, `menuBarCount` |
| `reminders.enabled` | boolean |
| `reminders.intervalMinutes` | integer 1–240 |
| `reminders.maxCount` | integer 0–100 (0 = until you act) |
| `quietHours.enabled`, `quietHours.allowHighPriority` | boolean |
| `quietHours.startMinute`, `quietHours.endMinute` | integer 0–1439 (minutes past midnight) |
| `onlyWhenBackgrounded`, `suppressForVisibleSession`, `groupByProject` | boolean |
| `channels.banner`, `.sound`, `.dockBadge`, `.dockBounce`, `.menuBarCount` | boolean |

`perProject` is never part of a preset (`excludedKey`). Applying a preset keeps
the user's own per-project entries.

### `menuBar`

| Field | Type |
|---|---|
| `enabled`, `monochrome`, `hideWhenIdle` | boolean |
| `iconStyle` | choice: `logo`, `symbol`, `countOnly` |
| `counters` | list of choice `running`, `waiting`, `problems`, `tasks` (at most 4) |
| `clickAction` | choice: `openMenu`, `openMainWindow` |
| `showTasksSection`, `showSessionsSection`, `showQuickLaunch` | boolean |

### `sidebar`

| Field | Type / range |
|---|---|
| `sessionLimit` | integer 0–200 (0 = show all) |
| `visible` | boolean |
| `width` | number 120–800 (points) |

### `launcher`

| Field | Type |
|---|---|
| `order` | list of choice: `claude`, `codex`, `antigravity`, `gemini`, `opencode`, `grok`, `hermes`, `cursor`, `uncoil`, `terminal` |

An empty list means "not configured", so the strip shows what is installed.
When a preset is applied, entries for agents that are not installed on that Mac
are skipped and the user is told which ones. If no entry is left, the current
strip is kept.

### `terminal`

| Field | Type |
|---|---|
| `optionAsMetaKey` | boolean |
| `imagePasteMode` | choice: `attachFile`, `agent` |
| `links.controlClickOpens`, `links.advertiseHyperlinks` | boolean |
| `links.fileTarget` | choice: `editor`, `systemDefault`, `finder` |
| `shiftEnterNewline` | table of boolean, keyed by agent (`claude`, `codex`, `antigravity`, `gemini`, `opencode`, `grok`, `hermes`, `cursor`) |

`links.browserBundleID` (the name of an app on one machine) and `workingMode`
(how much an agent may do without asking) are never part of a preset
(`excludedKey`). Importing a preset can never grant an agent more autonomy.

### `usageDisplay`

| Field | Type / range |
|---|---|
| `warningsEnabled` | boolean |
| `warningThreshold` | number 1–90 (percent remaining) |

### `shortcuts`

| Field | Type |
|---|---|
| `commandPalette` | `{"keyCode": <integer 0–127>, "modifiers": <integer>}` |

`keyCode` is a macOS virtual key code. `modifiers` is an `NSEvent.ModifierFlags`
raw value, reduced to ⌘ (1048576), ⌥ (524288), ⌃ (262144) and ⇧ (131072). It
must include ⌘ or ⌃. A shortcut built only from ⇧ and ⌥ would take a character
some keyboard layouts need, so it is dropped (`invalidValue`). This section is
exported locally, but a community upload leaves it out by default.

## Never included

These `settings.json` keys are never part of a preset. A file that contains
one of them at the top of `settings` gets an `excludedKey` warning naming it,
and the value is dropped: `accounts`, `defaultAccountByProvider`,
`defaultProvider`, `resolvedBinaries`, `agentBinaryLocations`,
`extraArguments`, `presets` (session presets), `sessionCapabilityDefaults`,
`uncoilAuto`, `quotaOptimization`, `permissionTimeoutMinutes`,
`sessionQuitBehavior`, `transcriptRetentionPolicy`, `preferredEditor`,
`language`, `onboardingVersion`, `onboardingCompletedSteps`,
`providerNoticeDismissals`. Window frames are not in `settings.json` and are
not part of a preset either: they depend on the display, so they are not a
style.

Every key of `settings.json` is classified as included or excluded in
`InterfaceSettingsCoverage`. `InterfaceSettingsCoverageTests` fails when a key
is added without a decision.

## Issue codes

| Code | Severity | Meaning |
|---|---|---|
| `tooLarge` | error | Over 256 KB. |
| `notJSON` | error | Not parseable JSON. |
| `notAnObject` | error | The top level is not an object. |
| `wrongSchema` | error | `schema` is not `uncoil.interface-preset`. |
| `unsupportedVersion` | error | `version` is newer than this reader, or below 1. |
| `missingField` | error | `schema`, `version`, `name` or `settings` is missing. |
| `invalidName` | error | `name` breaks its rule. |
| `invalidDescription` | error | `description` breaks its rule. |
| `invalidTags` | error | `tags` breaks its rule. |
| `emptySettings` | error | `settings` holds no known section. |
| `unsafeBlinkRate` | error | `attention.animation.period` is below 0.34 s. |
| `invalidID` | warning | `id` was replaced. |
| `invalidOrigin` | warning | `createdWith` was ignored. |
| `unknownKey` | warning | A key the schema does not define was dropped. |
| `excludedKey` | warning | A key that is never part of a preset was dropped. |
| `wrongType` | warning | A value of the wrong JSON type was dropped. |
| `invalidValue` | warning | A string outside its list or format was dropped. |
| `clamped` | warning | A number was moved into its range. |
| `duplicateEntry` | warning | A repeated list entry or tag was dropped. |
| `tooManyEntries` | warning | List entries past the limit were dropped. |
| `lowContrast` | warning | The palette fails a contrast requirement. |

Each issue carries a dotted `path` into the file, such as
`settings.attention.animation.period` or `settings.menuBar.counters[2]`.

## Local storage

The app keeps the user's presets in `interface-presets.json` in its data
directory (`UncoilSchema.interfacePresets`, version 1):

```json
{
  "schemaVersion": 1,
  "payload": {
    "presets": [ { "schema": "uncoil.interface-preset", "version": 1, "...": "..." } ],
    "applied": { "presetID": "builtin.quiet", "settings": { "...": "..." } }
  }
}
```

`presets` holds the same envelopes an export writes. Each one is validated
again when the file is read, and one that fails is dropped without affecting
the others. `applied` records which preset was applied last and the settings
as they read back right after applying. That is how the app knows whether you
have modified them since. Undo is kept in memory only. A file that cannot be
read is copied aside as `interface-presets-unreadable-<timestamp>.json` before
anything overwrites it. The file is included in backups and removed by
uninstall.

## Changing this schema

- A change an older reader can safely ignore, such as a new optional field or
  a new section, keeps `version: 1`. Older readers drop the unknown key with a
  warning.
- A change that alters the meaning of an existing field, narrows a range in a
  way that matters, or removes a field bumps `version`. Older readers then
  refuse the file instead of misreading it.
- Every change updates this document, the schema tree in
  `InterfacePresetValidator.swift`, and the golden fixtures with their
  `expected.json`.
