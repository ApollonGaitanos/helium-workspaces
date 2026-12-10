# Can follow-me sync sit on Helium's vault? (decision D9)

Investigated 2026-12-10 against Helium `033c8ac` and Chromium 159.0.8154.58.

## What the vault is

* A **custom backend for Chromium's own sync engine**. Helium keeps a whole
  sync server's state (Chromium's `LoopbackServer`) as an **encrypted
  journal of immutable commits**. A new commit is published by
  conditionally replacing **one shared head object**
  (`chromium/components/sync/engine/sync_vault/sync_vault_store.h`).
* All devices write to that one head. Concurrent writes are resolved by
  compare-and-swap: the transport must give "write only if the revision
  still matches", and the loser reloads and retries.
* Storage comes from a **provider extension** through `syncVaultProvider`
  (`readObject` / `writeObject` with `expectedRevision`, `collectEpochs`,
  key wrapping). The bridge to extensions landed today (#3118). The API is
  behind `kApiSyncVaultProvider`, which is **disabled by default**, and
  **Helium ships no provider extension**. So today nobody can store a
  vault anywhere without writing a provider.
* Limits: 16 MB per encrypted object, 4 MB per commit, 64-byte object IDs.
* Data types allowed over it: bookmarks, history, passwords-free autofill,
  extensions and their settings, `SESSIONS` (open tabs),
  `SAVED_TAB_GROUP`, and more (`CustomSyncSupportedTypes()`).

## Three ways follow-me could use it

### V1: Chromium's `SESSIONS` type over the vault
Chromium already uploads each device's open tabs, one writer per device
(that is the Firefox tabs-engine model).

* `session_specifics.proto` has **no tab group and no workspace field**.
  Adding them means patching sync protos and
  `local_session_event_handler_impl.cc`, which are high-churn upstream files.
* History is capped at **6 entries before and after** the current page
  (`kMaxSyncNavigationCount = 6`). Firefox keeps 25. Changing it is
  another upstream patch.
* `SESSIONS` is view-only. Takeover, the stale-device guard and commands
  would all be new C++ around the sync service.
* **Verdict:** this goes against the hard constraint. Large patches go into
  sync code that Chromium changes every milestone.

### V2: our own records in `chrome.storage.sync`, synced through the vault
The extension writes `device-<id>` and `outbox-<id>` keys to
`chrome.storage.sync`. Chromium syncs those as `EXTENSION_SETTINGS`, and
the vault encrypts and stores them. Each key has one writer, which keeps
the Firefox model.

* `storage.sync` quotas (100 KB total, 8 KB per item) are far too small for
  session snapshots. Lifting them for our extension needs a patch.
* Component extensions are not normally synced at all, which would need
  another patch. (I couldn't confirm this from here, since
  `chrome/browser/extensions/sync` isn't in my partial checkout.)
* **The stale-device guard can't be guaranteed.** The extension can't ask
  the sync engine to "fetch from the vault now and tell me when it's done".
  After a wake it would read whatever the local sync database holds, which
  may be stale, and the engine may upload our change before downloading.
  That breaks a hard requirement unless we add C++ that drives the sync
  engine, so even more patches.
* Every snapshot upload becomes a commit on the shared head that all your
  bookmark, history and other sync traffic also competes for.
* **Verdict:** small on paper, but it loses the stale-device guarantee and
  needs about three patches into the extension and sync layers.

### V3: standalone engine (the current DESIGN.md plan)
* Keeps every requirement: per-device records, a guaranteed stale-device
  guard (the engine controls fetch-before-upload itself), 25-entry
  history, workspace metadata, Gist.
* Needs no patches to sync code. It depends only on the WebExtension API
  and our own private API, not on a disabled API that landed today.
* Cost: a second encryption and transport stack next to Helium's. That is
  roughly 600 lines of TypeScript, unit-tested in Node.

## Gist and conditional writes
The vault needs revision-checked writes. Gist can't do them. A **private
GitHub repository** can: the contents API's `PUT .../contents/{path}` takes
the file's current `sha` and fails with 409 when it has changed. That would
make a GitHub-repo backend vault-capable, and it is also a safer standalone
backend than Gist. Something to keep in mind, not needed now.

## Recommendation
**V3, standalone, as specified.** The vault's design (one shared,
compare-and-swap head, driven by Chromium's sync engine) doesn't fit
"each device writes only its own record, fetch before upload" without
patching sync internals. Its provider side is also too new to depend on.

Later we could make our self-hosted server and a GitHub-repo backend also
work as vault providers for your *other* Helium sync data. That would be a
separate, optional project.
