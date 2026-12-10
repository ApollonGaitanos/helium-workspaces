# Original requirements (as given by the project owner, 2026-12-10)

I want to fork Helium (github.com/imputnet/helium, the privacy-focused
ungoogled-chromium–based browser, GPL-3.0) and add two features:
Zen-style workspaces and "follow-me" session sync. I'm on Linux.

## Before writing any code
1. Study how Helium is structured. It is patch-based (like ungoogled-chromium):
   a patch series applied on top of upstream Chromium, plus platform repos
   (e.g. helium-linux) for packaging. Explain the repo layout, the build
   pipeline, and how Helium rebases onto new Chromium versions.
2. Tell me the build requirements (disk, RAM, time) and set up the build
   environment. Ask me before kicking off a full Chromium build.
3. Write a design doc (DESIGN.md) and wait for my approval before
   implementing.

## Hard constraint: survive Chromium updates
Every change must be its own patch file in the series, as small as possible,
so rebasing onto a new Chromium version stays cheap. Prefer this split:
- Minimal C++ patches only where the browser UI must change (tab strip
  visibility, workspace switcher UI, a private extension API).
- Everything else (sync logic, storage, settings UI) in a bundled component
  extension written in TypeScript, talking to the C++ side through a
  private API (e.g. chrome.heliumWorkspaces).
Justify any deviation from this in the design doc.

## Feature 1: Workspaces (like Zen Browser)
- A workspace is a named set of tabs inside one window, with its own name,
  icon/emoji and colour.
- Switching workspaces hides the other workspaces' tabs from the tab strip
  (including vertical tabs if enabled). They must NOT be closed or reloaded.
  Hidden tabs keep their state; Memory Saver may discard them as normal.
- Pinned tabs: per-workspace pinned tabs, plus an optional global "essentials"
  set visible in all workspaces.
- Switcher: keyboard shortcuts (Ctrl+1..9 style, configurable), a
  command/menu entry, and a compact switcher UI at the edge of the tab strip.
- New windows open in the last-used workspace.
- Workspaces are per profile (native Chromium profiles stay as they are).
- Session restore must keep workspace assignments across restarts.

## Feature 2: Follow-me session sync (modelled on Firefox Sync's tabs engine)
Behaviour: when I use the browser on device A and later open it on device B,
B takes over A's state: workspaces, their tabs (with back/forward history),
order, pinned tabs, active workspace.

Model it on how Firefox Sync handles open tabs, not on a CRDT:
- One record per device. Each device is the only writer of its own record;
  no device ever modifies another device's record. So there are no write
  conflicts and no merge logic.
- A record contains: device id, device name, lastActive timestamp, and the
  full session snapshot (workspaces → tabs → URL history, pinned/essentials,
  active workspace).
- Upload: debounced, a few seconds after any tab/workspace change, plus on
  focus-loss and before quit.
- Takeover: when a device becomes active (startup, window focus after idle,
  wake from sleep), it fetches all device records. If another device's
  lastActive is newer than this device's, it replaces its local session
  with that snapshot (reusing already-open tabs with the same URL where
  possible, to avoid reloads), then uploads its own record reflecting the
  adopted state.
- Stale-device guard: after startup or wake, a device must fetch and
  resolve takeover BEFORE it is allowed to upload. A device that has been
  asleep must never overwrite a newer session.
- Never delete a record to clear it. Overwrite it with an empty snapshot
  instead (readers that fetch "changed since" won't notice deletions).
  Records older than a configurable TTL (e.g. 90 days) are ignored and
  pruned.
- Remote actions (e.g. "close this tab on my laptop") go through a
  per-device command queue that the target device processes and then
  clears, like Firefox's clients/commands. Not by editing its record.
- Backend: pluggable interface. Implement two backends:
  (a) GitHub Gist (one file per device record + one per command queue), and
  (b) a simple self-hosted HTTP endpoint (I self-host; include a minimal
      reference server, e.g. a small Node or Go service with a Dockerfile),
      supporting "fetch records modified since <timestamp>".
- End-to-end encryption: records are encrypted client-side with a
  passphrase-derived key; the backend only ever sees ciphertext.
- Manual controls: "Upload now", "Take over from device X", pause sync,
  and a device list with last-active times and tab counts.
- No Google sync, no telemetry; only the encrypted records go to the
  backend I configure.

## Optional (phase 3, only after 1 and 2 work)
- Configurable tab auto-sleep: expose Memory Saver's inactivity timeout as an
  exact value (minutes) in settings, plus a per-site "never sleep" list.

## Process
- Work in phases: (0) build unmodified Helium, (1) workspaces,
  (2) sync, (3) optional auto-sleep. Each phase ends with a working build.
- Write tests: unit tests for the takeover logic (newer device wins,
  stale-device guard, wake-from-sleep, empty-record clearing, TTL pruning)
  and browser tests for workspace switching, takeover and session restore.
- Keep a CHANGES.md describing each patch and why it exists.
- Ask me when a decision is mine to make; don't guess on UX.
