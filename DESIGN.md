# Helium Workspaces & Follow-me Sync: Design

Status: **DRAFT, waiting for your approval.** All decisions except D9 (sync foundation, under investigation) are made (2026-12-10). No implementation has started.
Baseline: Helium `033c8ac` on Chromium 159.0.8154.58.
Background reading: [`docs/workspaces/HELIUM_STRUCTURE.md`](docs/workspaces/HELIUM_STRUCTURE.md).

Decisions that are yours are marked **[DECISION]** and collected in §8.
Each one comes with my recommendation.

---

## 0. Summary

* **Workspaces** are built on a feature Chromium 159 already has: **tab group
  focus mode** (`features::kTabGroupsFocusing`, upstream-experimental and off
  by default). Focus mode keeps every tab in the `TabStripModel` and hides
  the tabs outside the focused group from the horizontal strip and the
  vertical (collection-based) strip, from Ctrl+Tab cycling and from
  close-tabs-to-the-right. It also persists the focused group across
  restarts. A workspace is a tab group that is always focused, with its
  group header hidden. Upstream maintains all the hiding plumbing, so our
  C++ patches stay small.
* **Follow-me sync** lives entirely in a TypeScript **component extension**.
  Its records follow the Firefox tabs engine (one record per device, each
  written only by its own device), are E2E-encrypted, and go to pluggable
  backends (GitHub Gist, self-hosted HTTP). It talks to the browser through
  a private `chrome.heliumWorkspaces` API, shaped like Helium's existing
  `syncVaultProvider` API.
* All changes are **separate patches in `patches/helium-workspaces/`, appended
  as one block at the end of `patches/series`**. All new files live under our
  own directories in `chromium/`. We expect about 8 patches, mostly 20–200
  lines each.

---

## 1. Patch strategy (the hard constraint)

| Layer | Where | Rebase cost |
|---|---|---|
| New C++ (`WorkspaceController`, `WorkspaceService`, switcher view, API impl) | `chromium/chrome/browser/ui/helium_workspaces/`, `chromium/chrome/browser/extensions/api/helium_workspaces/` | ~0: new files, no context lines. They only break when Chromium APIs they *call* change. |
| Extension (TS), settings UI, sync engine, backends | `chromium/components/helium_workspaces_extension/` | 0 (only the WebExtension API and our private API) |
| Reference sync server (Go) | `workspaces-server/` (outside the Chromium tree) | 0 |
| Hooks into Chromium code | `patches/helium-workspaces/*.patch` | the real cost, so each patch is small and single-purpose |

Planned patches. Sizes are estimates; each one gets an entry in `CHANGES.md`.

| # | Patch | Purpose | Est. |
|---|---|---|---|
| 1 | `enable-tab-group-focus.patch` | Turn `kTabGroupsFocusing` on by default, `kTabGroupsFocusFreezing=false` (hidden tabs must not be frozen; Memory Saver still applies) | ~10 |
| 2 | `focus-mode-workspace-hooks.patch` | `TabStripModel`: when focus mode would *exit* (tab outside the group activated, group emptied), ask a `WorkspaceDelegate` first, so the controller switches workspace instead. Per-workspace pinned tabs: the pinned branch of `IsTabValidInFocusedGroup()` consults the delegate. | ~60 |
| 3 | `workspace-group-views.patch` | Hide the group header and the "unfocus" button for workspace groups. Filter per-workspace pinned tabs in `PinnedTabContainerView`. | ~80 |
| 4 | `workspace-switcher-host.patch` | Give the native switcher a slot in the horizontal strip region and in the vertical strip's bottom container. | ~40 |
| 5 | `workspace-commands.patch` | `IDC_HELIUM_WORKSPACE_{1..9,NEXT,PREV,NEW,MANAGE}`; entries in Helium's custom-shortcuts table and the app menu; "Move tab to workspace ▸" in the tab context menu. | ~150 |
| 6 | `workspace-session-restore.patch` | Hand the window's session `extra_data` (group→workspace map) to the controller at restore time | ~30 |
| 7 | `helium-workspaces-api.patch` | Register the private extension API: schema list, `_api_features.json` (allowlisted to our component extension only), permission ID, histogram enums. Same shape as Helium's `core/sync/provider/api.patch`. | ~150 |
| 8 | `helium-workspaces-component.patch` | Load the component extension (`component_loader`, allowlist, resource IDs, `chrome_paks.gni`). Same shape as `core/fixups-component-setup.patch`. | ~100 |
| (opt.) | `before-quit-hook.patch` | A short shutdown delay so the final upload can finish (§3.6). | ~60 |
| (P3) | `memory-saver-exact-timeout.patch`, `memory-saver-never-sleep-sites.patch` | Phase 3 | ~100 |

Rules I'll follow:
* Patches touch Chromium files only, never Helium-owned files in `chromium/`.
  The one likely exception is one line in `HeliumPinsService` (§2.5). If
  needed, it gets listed in `CHANGES.md` as a known merge-conflict point.
* Each patch keeps few context lines and hooks in through observer/delegate
  interfaces. The logic itself goes in new files.
* After every upstream Helium merge: `devutils/validate_patches.py`, then
  refresh our block only.

### Deviations from the requested split (justified)

1. **Workspace definitions (name, emoji, colour, order) are stored in C++ (a
   profile pref), not in the extension.** The native switcher, the
   shortcuts and session restore need them synchronously, at window
   creation and before any extension service worker has started.
   Reading from an extension would mean visible flicker and races at
   startup. The extension still owns the *settings UI* for them, through the
   private API. All other storage (sync state, keys, backend config, device
   list cache) stays in the extension.
2. **The switcher UI is native views, not extension UI.** It sits inside the
   tab strip, and extensions can't draw there.
3. **Remote commands use per-sender outboxes plus acks** (§3.7), not one
   queue per target that the target clears. Reason: the Gist API has no
   conditional writes, so two senders appending to the same queue file
   could silently drop a command. With outboxes, every file still has
   exactly one writer. **[DECISION D5]**

---

## 2. Feature 1: Workspaces

### 2.1 Model

* `WorkspaceService` (KeyedService, per profile): the list of workspace
  definitions `{id (GUID), name, emoji, color (ARGB), order}` in pref
  `helium.workspaces.list`, plus `helium.workspaces.last_used`.
  Off-the-record profiles get no workspaces. **[DECISION D7, default: off]**
* `WorkspaceController` (`BrowserWindowFeature`, per window): maps
  `workspace id ↔ TabGroupId` in this window and owns the
  "active workspace" of the window. Definitions are profile-wide. Each window
  has its own tabs per workspace (Zen's classic model). **[DECISION D3]**
* A window's tabs in workspace W are the tabs of W's group, plus per-workspace
  pinned tabs tagged with W. Essentials (§2.5) show everywhere.

### 2.2 How hiding works (and the alternatives)

| Option | How | Verdict |
|---|---|---|
| **W1: focus mode (chosen)** | Workspace = tab group, always focused | Hidden tabs stay in the model (no close, no reload). Memory Saver, audio, downloads, `chrome.tabs`, tab search and session restore all keep working. Both strips already hide them. **Cost:** you can't make your own tab groups *inside* a workspace (no nested groups) **[DECISION D1]**, and we depend on an experimental upstream feature (see §9). |
| W2: our own "hidden" bit plus view filters | Add `IsHidden` to the tab model and filter every consumer | Focus mode's filter is spread over ~25 upstream files. Doing it ourselves means about that many patches. Too expensive to rebase. |
| W3: stash detached tabs | Detach inactive tabs into a holder | Detached tabs drop out of Memory Saver, session restore and tab features, which assume a window. Fragile. |

Details on W1:
* **Switch**: `EnterFocusMode(group_of(W))`. If W has no tabs in this window,
  first create a New Tab in a new group for W.
* **New tabs** (Ctrl+T, links, extensions) join the active workspace's group.
  If Chromium doesn't already do that in focus mode, the controller
  regroups the tab on insertion.
* **Activating a hidden tab** (tab search, `chrome.tabs.update`, a
  notification click, Ctrl+Tab MRU) switches to that tab's workspace instead
  of leaving focus mode (patch 2).
* **Last tab of a workspace closed**: open a New Tab in the same workspace.
  **[UX default, veto in D8]**
* **Group header hidden** for workspace groups; the switcher shows the
  identity instead. Chromium's group colour palette doesn't limit us, since
  the colour is our own.
* **Freezing**: upstream freezes tabs outside the focused group by default
  (`kTabGroupsFocusFreezing`). We turn that off so background workspaces
  behave like any background tab: not frozen, and Memory Saver may discard
  them as usual.
* **Saved tab groups**: Chromium auto-saves groups (and Helium's vault sync
  includes `SAVED_TAB_GROUP`). Workspace groups are marked so they never
  become saved groups. If that needs code, it goes in patch 2.
* **Swipe**: the vertical strip already supports swiping between focused
  groups (`vertical_tab_strip_focus_swipe_controller`), which gives
  Zen-style swiping between workspaces for free.

### 2.3 Switcher, shortcuts, menu

* **Switcher**: a compact row of workspace emoji at the edge of the strip,
  with the active one highlighted in its colour. Click switches. A context
  menu has rename / emoji / colour / delete / "Manage workspaces…" (opens
  the extension's settings page), and "+" adds a workspace.
  * Horizontal tabs: at the start of the strip, before the pinned tabs.
  * Vertical tabs: in the bottom container (like Zen).
  **[DECISION D4: placement]**
* **Commands**: switch to workspace 1–9, next/previous, new workspace,
  move tab to workspace N. All go through Helium's custom keyboard
  shortcuts page, so you can rebind them. **[DECISION D2: default keys.]**
  Linux Chromium already uses Ctrl+1..9 *and* Alt+1..9 for tab selection.
* **Menu**: a "Workspaces ▸" submenu in the app menu, and "Move to
  workspace ▸" in the tab context menu.

### 2.4 New windows, restore

* **New window** (not from restore): opens in `last_used`, the workspace
  most recently activated in any window of the profile.
* **Session restore**: upstream already restores groups and the focused group.
  The controller writes `helium.ws.groups = {groupId: workspaceId}` and
  `helium.ws.pins = {tabSessionId: workspaceId}` to window extra data
  (`SessionService::AddWindowExtraData`, which is public). Patch 6 hands that
  data back at restore. A group whose workspace was deleted meanwhile
  becomes a normal tab group.

### 2.5 Pinned tabs and essentials

Helium already has **persistent pins** (`HeliumPinsService`, pref
`helium.persistent_pins`, on by default): every normal window gets a copy of
each pin, hibernated until used. That is exactly "essentials".

* **Essentials = Helium's existing pins, unchanged.** They're visible in all
  workspaces, because focus mode already keeps pinned tabs visible.
* **Per-workspace pinned tabs**: real pinned tabs carrying a workspace tag.
  Patches 2 and 3 hide them outside their workspace. `HeliumPinsService` must
  not turn them into profile-wide pins. That needs one guard line in a
  Helium-owned file, or an upstream-friendly hook. **[DECISION D6]**
* Pin a tab → which kind? The context menu gets "Pin to workspace" next to
  "Pin" (= essential). **[UX default, veto in D8]**

### 2.6 Private API (`chrome.heliumWorkspaces`, phase 1 part)

Allowlisted to our component extension ID only, behind the
`HeliumWorkspacesApi` feature flag.

```ts
getWorkspaces(): Workspace[]
createWorkspace(init), updateWorkspace(id, patch), deleteWorkspace(id), reorderWorkspaces(ids)
getActiveWorkspace(windowId), switchWorkspace(windowId, workspaceId)
moveTabsToWorkspace(tabIds, workspaceId)
onWorkspacesChanged, onActiveWorkspaceChanged
```

Phase 2 adds the session snapshot calls (§3.5).

---

## 3. Feature 2: Follow-me session sync

### 3.1 Foundation: standalone, or reuse Helium's vault sync?

Helium already has a custom Chromium-sync backend ("vault"). It is
E2E-encrypted, gets its storage from an extension through
`syncVaultProvider`, and includes `SESSIONS`, which already shows other
devices' tabs. I recommend **not** building on it:

* The vault transport requires *atomic conditional writes with exact
  revisions*. The Gist API can't do that, so the Gist backend would be
  impossible.
* `SESSIONS` is view-only ("tabs from other devices"). It has no takeover and
  no workspace metadata. Adding those means patching sync protos and the
  sessions sync bridge: large C++ patches with high rebase cost.
* A standalone engine in the extension needs no C++ beyond the snapshot API,
  and you can test it fully in Node.

Cost: a second encryption and transport stack next to Helium's. If you
also use Helium sync, turn off its "Tabs" type to avoid two "other devices"
views. **[DECISION D9]**

### 3.2 Storage layout (any backend)

| Name | Writer | Content |
|---|---|---|
| `meta` | first device, create-if-absent | `{v:1, kdf:{alg:"PBKDF2-SHA256", iter:600000, salt}, check: <ciphertext of a constant>}`. Public, not secret. |
| `device-<deviceId>` | that device only | encrypted record (§3.3) |
| `outbox-<deviceId>` | that device only | encrypted list of commands it sent (§3.7) |

### 3.3 Device record (plaintext before encryption)

```jsonc
{
  "v": 1,
  "deviceId": "uuid", "deviceName": "laptop",
  "lastActive": 1765370000000,       // backend-clock ms (§3.4)
  "uploadedAt": 1765370004000,
  "cleared": false,                  // true = empty snapshot, ignore for takeover
  "acks": { "<senderDeviceId>": 17 },// highest command seq processed (§3.7)
  "snapshot": {
    "workspaces": [{ "id", "name", "emoji", "color", "order" }],
    "essentials": [{ "url", "title" }],
    "windows": [{
      "activeWorkspaceId": "…",
      "workspaces": [{
        "workspaceId": "…",
        "tabs": [{
          "pinned": false, "active": true, "lastUsed": 1765369990000,
          "history": [{ "url", "title" }],   // ≤ 25 entries, like Firefox
          "index": 3                         // current entry in history
        }]
      }]
    }]
  }
}
```

No page state, form data or cookies. Only URLs and titles.

**Encryption**: passphrase → PBKDF2-SHA256 (600k iterations, WebCrypto) with
the salt from `meta` → HKDF → AES-256-GCM key. Each upload:
`gzip(JSON)` → AES-GCM with a random 96-bit IV and
`AAD = "helium-follow-me/v1|" + recordName`, so the backend can't swap
records between devices. The derived key lives as a **non-extractable
CryptoKey** in the extension's IndexedDB. The passphrase is never stored.
Wrong passphrase → `meta.check` fails to decrypt → setup refuses. (Argon2id
would be stronger but needs a vendored WASM library, see D10.)

### 3.4 Clocks

Device clocks drift, and comparing `lastActive` across devices is the
whole mechanism. Every backend response carries the server's time (HTTP
`Date` from GitHub, `serverTime` from our server). The engine keeps
`offset = serverTime − localNow` and stamps `lastActive` as
`localNow + offset`. That gives 1-second precision, which is plenty for
human device switching. Ties go to the lexically larger `deviceId`
(deterministic).

### 3.5 Engine (state machine)

```
            startup / wake / focus-after-idle
                         │
                         ▼
   ┌────────────── RESOLVING ───────────────┐   uploads BLOCKED (stale-device guard)
   │ fetch all records (or changed-since)   │   local changes still tracked, only the
   │ drop: own, cleared, older than TTL     │   newest pending snapshot is kept
   │ best = max(lastActive, deviceId)       │
   │ if best.lastActive > myActiveAtTrigger │──► TAKEOVER: applySessionSnapshot(best)
   └──────────────────┬─────────────────────┘          lastActive = now
                      ▼                                    │
                    ACTIVE ◄───────────────────────────────┘
   debounced upload (5 s after a change), on focus loss, before quit (§3.6)
   network failure in RESOLVING → stay blocked, retry with backoff
   PAUSED (user) → no fetch, no upload
```

Key rules:
* **`myActiveAtTrigger`** is this device's `lastActive` captured *at the
  moment the trigger fired*, before any new activity. If you start typing
  while the fetch is still in flight, that activity can't make this stale
  device "win".
* **Never upload while RESOLVING.** That includes the pending debounced
  upload and the focus-loss upload.
* Persisted locally (`chrome.storage.local`): `deviceId`, `lastActive`,
  the last `serverTime` per backend, and the cached device list.
* **Wake detection**: `chrome.idle.onStateChanged` (`locked`/`idle` →
  `active`), plus a `chrome.alarms` heartbeat whose drift beyond 2 minutes
  means the machine slept. **Focus-after-idle**: window focus after more
  than N minutes without input (default 10, configurable).
* **Takeover = `applySessionSnapshot`** (C++, in the private API):
  1. Workspace definitions ← the snapshot's (upsert, keep ids).
  2. For each target tab, reuse an unused local tab whose current URL
     matches (move it into the workspace and position). Otherwise create
     it with its back/forward history, *unloaded* (Helium's lazy restore),
     via `chrome::AddRestoredTab` with `SerializedNavigationEntry`s.
  3. Local tabs not in the target are closed into Recently Closed.
     **[DECISION D8: undo / confirmation]**
  4. Windows: the snapshot's windows are matched to local windows by order;
     missing ones are created, extra local ones closed. Essentials follow
     the snapshot.
  5. Activate each window's `activeWorkspaceId` and active tab.
* **"Upload now"** forces an upload but still goes through RESOLVING if a
  trigger is pending. **"Take over from X"** applies X's snapshot even if
  it's older. **Pause** stops everything.
* **Device list**: name, last active ("3 min ago"), tab and workspace
  counts, cleared or stale state.

Phase 2 additions to the private API:
```ts
getSessionSnapshot(): Snapshot
applySessionSnapshot(snapshot, {reuseOpenTabs: true}): ApplyResult
onSessionChanged   // coalesced: any tab, URL, order, pin or workspace change
getDefaultDeviceName(): string   // hostname
```

### 3.6 "Before quit"

Chromium doesn't wait for extension service workers at shutdown, so an
upload at quit is best effort. Mitigations: the 5 s debounce, plus
uploading on focus loss, which covers most real switches (you leave the
laptop, the window loses focus or the screen locks). The optional patch
delays shutdown by up to ~3 s until the extension acks its final upload.
**[DECISION D11]**

### 3.7 Remote commands ("close this tab on my laptop")

* A sender appends `{seq, target, type, args, createdAt}` to its **own**
  `outbox-<sender>`. `seq` increases per sender.
* The target processes entries addressed to it with
  `seq > myRecord.acks[sender]`, then raises `acks[sender]` in **its own**
  record.
* A sender drops entries from its outbox once the target's record shows
  them acked, or after 14 days.
* Commands for v1: `closeTab {url, workspaceId}`, `openTab {url, workspaceId}`,
  `switchWorkspace {workspaceId}`.

That gives the same behaviour as "the target processes the queue, then
clears it", but no file ever has two writers.

### 3.8 Clearing, TTL, pruning

* **Disconnect or clear this device** overwrites its record with
  `cleared:true, snapshot:null`. Records are never deleted to clear them.
* **TTL** (default 90 days, configurable): readers ignore records whose
  `lastActive` is older. A record that old is also *pruned* (deleted). That
  doesn't break the "readers miss deletions" rule, because every reader
  already ignores it by age. The reference server also prunes by
  modification time.

### 3.9 Backends

```ts
interface SyncBackend {
  list(since?: number): Promise<{serverTime: number, records: RawRecord[]}> // {name, modified, data}
  put(name: string, data: Uint8Array): Promise<{serverTime: number, modified: number}>
  putIfAbsent(name: "meta", data): Promise<boolean>
  remove(name: string): Promise<void>   // TTL pruning only
}
```

**(a) GitHub Gist.** One *secret* gist, with a fine-grained or classic
token scoped to `gist`. Files: `meta`, `device-*`, `outbox-*` (ciphertext,
base64). `list` = `GET /gists/{id}` with `If-None-Match` (a 304 costs no
rate limit). Truncated files over 1 MB are fetched from `raw_url`.
"Changed since" is client-side: a per-file hash, since gists have no
per-file mtime. `put` = `PATCH /gists/{id}` with only our own file, so
concurrent devices touch different files. Limits: 5000 requests/hour;
uploads are debounced, and fetches only happen on triggers plus every 5
minutes while active. Caveat: **gist revision history keeps every old
ciphertext** forever. It's encrypted, but you can't erase it short of
deleting the gist.

**(b) Self-hosted HTTP** (`workspaces-server/`, Go, single static binary,
SQLite, Dockerfile, ~400 lines):
```
GET    /v1/c/{collection}/records?since=<ms>  → {serverTime, records:[{name, modified, data}]}
PUT    /v1/c/{collection}/records/{name}      → {serverTime, modified}
PUT    /v1/c/{collection}/records/meta?ifAbsent=1  → 201 | 412
DELETE /v1/c/{collection}/records/{name}
Auth: Authorization: Bearer <token>; tokens map to collections in a config file.
Server-side TTL pruning; max record size (default 8 MB); TLS via your reverse proxy.
```

### 3.10 Privacy

Only the encrypted records and `meta` leave the machine, and only to the
backend you configure. No telemetry, no Google endpoints. Network access
needs no extra permissions beyond the host you configure (the extension
requests optional host permission for your server's origin, plus
`api.github.com` / `gist.githubusercontent.com` for Gist).

---

## 4. Phase 3 (optional): auto-sleep controls

Helium already has `memory-saving-by-default`, `infinite-tab-freezing` and
`hibernate-tab-context-menu`. Phase 3 exposes Memory Saver's
time-before-discard as an exact number of minutes, plus a per-site "never
sleep" list. That reuses Chromium's existing "always keep these sites
active" exception list if it's still present in 159, otherwise one small
patch. Two patches at most. Designed in detail after phases 1 and 2.

---

## 5. Tests

| Kind | What | Runs |
|---|---|---|
| TS unit tests (`node --test`, no browser) | **Takeover engine with fake backend and fake clock:** newer device wins; older loses; tie-break; **stale-device guard** (no upload before resolve, the pending upload is dropped after takeover); **wake from sleep** (heartbeat drift → RESOLVING; activity during resolve doesn't count); **empty-record clearing** ignored as a candidate; **TTL** ignore and prune; offline → stays blocked; pause; "take over from X"; command seq/ack lifecycle; crypto round-trip, AAD swap detection, wrong passphrase; Gist and HTTP backends against a mocked `fetch` | seconds, CI-able |
| Go tests | reference server: since-filter, ifAbsent, auth, pruning, size limit | `go test` |
| C++ unit tests | `WorkspaceService` prefs, snapshot builder, URL-reuse matching | `unit_tests` |
| `browser_tests` | switching hides tabs **without reload** (same `WebContents`, no new commit); a hidden tab can be discarded; essentials and per-workspace pins visibility; commands; new window → last used; **session restore** keeps assignments (PRE_ test); `applySessionSnapshot` reuses tabs; **end-to-end takeover**: component extension + an `EmbeddedTestServer` speaking the HTTP backend protocol | build host |
| `interactive_ui_tests` | shortcuts, switcher clicks, vertical-strip variant | build host |

---

## 6. Phases

| Phase | Deliverable | Done when |
|---|---|---|
| 0 | Unmodified Helium builds and runs on your machine | `he build`, `he run` works |
| 1 | Patches 1–8 (API phase-1 subset), native switcher, extension with workspace settings page, C++ and browser tests | working build, tests green |
| 2 | Snapshot API, sync engine, both backends, reference server, settings/devices UI, all tests in §5 | working build, two profiles following each other through the local server |
| 3 | Auto-sleep controls | working build |

Each phase ends with a commit series on `claude/clever-gates-4sl8qh` (or a
branch you name) and an updated `CHANGES.md`.

---

## 7. Extension layout

```
chromium/components/helium_workspaces_extension/
  BUILD.gn            ts_library (//tools/typescript) → generate_grd → grit
  manifest.json       MV3, fixed key → stable ID; permissions: heliumWorkspaces,
                      storage, idle, alarms, tabs; optional host perms
  src/background/     engine.ts, triggers.ts, commands.ts, crypto.ts,
                      backends/{gist,http}.ts, snapshot.ts
  src/ui/             settings page: workspaces, sync setup, devices, controls
  test/               node --test suites (run with a package.json script for dev;
                      the GN build only compiles, so no npm at browser build time)
```

---

## 8. Decisions I need from you

| ID | Question | My recommendation |
|---|---|---|
| D1 | Building on focus mode means a workspace can't contain your own tab groups. OK? | **Decided: yes for now. Tab groups inside workspaces are wanted later** (see §9) |
| D2 | Default workspace shortcuts? Linux Chromium uses Ctrl+1..9 and Alt+1..9 for tabs. | **Decided: Ctrl+Alt+1..9**, Ctrl+Alt+←/→ for previous/next, all rebindable |
| D3 | Multi-window: workspace definitions shared per profile, tabs per window? | **Decided: yes** (Zen classic) |
| D4 | Switcher placement: horizontal = start of strip; vertical = bottom container? | **Decided: yes** |
| D5 | Commands via per-sender outbox plus acks instead of target-cleared queues? | **Decided: outbox + acks** |
| D6 | Per-workspace pins: may I add a one-line guard in Helium's `HeliumPinsService` (a merge-conflict point)? | **Decided: yes** (Essentials = Helium pins, plus per-workspace pins) |
| D7 | Workspaces in incognito windows? | **Decided: off** |
| D8 | Takeover safety: tabs that only exist locally get closed. | **Decided:** automatic takeover with a toast "Took over from *laptop* · Undo" (undo restores the pre-takeover state for 2 minutes); the closed tabs also go to Recently Closed |
| D8b | Closing the last tab of a workspace | **Decided: opens a New Tab in that workspace** |
| D8c | Pinning: "Pin" = essential, "Pin to workspace" separate | **Decided: yes** |
| D9 | Standalone sync instead of Helium's vault/`SESSIONS` | **Under investigation:** you asked me to check whether follow-me can sit on Helium's vault first (`docs/workspaces/VAULT_INVESTIGATION.md`) |
| D10 | KDF: PBKDF2-600k (native WebCrypto) vs Argon2id (vendored WASM) | **Decided: Argon2id** (vendored WASM; only applies if sync stays standalone, since the vault has its own crypto) |
| D11 | Shutdown-delay patch for a reliable final upload | **Decided: no** in v1; rely on focus-loss and debounced uploads |
| D12 | Where to build (see HELIUM_STRUCTURE.md §5): this cloud session can't do it | **Decided: your Linux machine** (32 GB RAM, connected to this session), with `workspaces-dev/bootstrap-linux.sh` |

## 9. Risks

* **Tab groups inside workspaces (wanted later, D1).** Focus mode can't
  nest groups. To keep that door open, all workspace logic talks to the tab
  model through one `WorkspaceDelegate` / membership interface, never by
  assuming "workspace == group" outside `WorkspaceController`. Later we can
  either switch to option W2 (our own visibility bit, more patches) or follow
  upstream if focus mode gains nesting. The sync record format already
  stores workspace membership per tab, not per group, so it won't change.

* **Focus mode is upstream-experimental.** It may change shape or be
  removed. Mitigations: our hooks are behind one delegate interface, browser
  tests catch behaviour changes on every bump, and W2 is the documented
  fallback.
* **Saved tab groups and Helium sync** could pick up workspace groups. Must
  be verified in phase 1.
* **Gist size and rate limits** with hundreds of tabs: gzip keeps a
  300-tab snapshot around 100–200 KB, so it's fine.
* **Takeover is destructive by design.** D8's undo is the safety net.
