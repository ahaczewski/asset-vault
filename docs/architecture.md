# Asset Vault - architecture

Desktop app (Flutter, macOS + Windows) to browse, organize, download and install Unreal Engine assets owned on Fab across several Epic accounts.
API facts live in `docs/research/epic-fab-api.md`.

## Rules

- Requests go only to Epic/Fab hosts and their CDNs. No telemetry, no third parties.
- Tokens never get logged or printed. Bearer tokens are never sent to CDN hosts.
- GPL reference projects are read-only inspiration; code is written from the format description.
- Dependencies: pure Dart where possible. Native plugins must support Swift Package Manager on macOS (no CocoaPods on the dev machine).
- No state management framework: `ChangeNotifier` + `ListenableBuilder`.
- Persistence is JSON files written atomically (temp file + rename). No database until JSON proves too slow.

## Layout

```
lib/
  epic/      pure Dart, no Flutter imports: auth, Fab client, manifest + chunk parsing, downloader
  vault/     pure Dart: vault on disk, install into projects/engines, engine + project discovery
  app/       app state (ChangeNotifiers) tying epic/ and vault/ to the UI, user organization (tags, favorites)
  ui/        widgets
bin/asset_vault.dart CLI over epic/ and vault/ for end-to-end checks without the UI
tool/perf_probe.dart  app entry point that scripts the real UI: screenshots + frame timings
tool/live_probe.dart  same, through real downloads, installs, update, cancel/resume and delete
tool/scroll_probe.dart  grid frame timings without and during a download
tool/screenshots.dart  README screenshots (accounts aliased, scratch settings, project and vault)
tool/make_icons.sh    app icons for macOS and Windows from assets/icon/icon.svg
windows/installer/    Inno Setup script for the Windows installer
.github/workflows/    CI (build.yml shared by ci.yml and release.yml)
test/        functional tests; fixtures in test/fixtures
```

## Data directory

`ASSET_VAULT_DATA` env var if set, else macOS `~/Library/Application Support/AssetVault`, Windows `%APPDATA%\AssetVault`.

```
accounts/<accountId>.dpapi  Windows: raw Epic token response encrypted with DPAPI for the current user, rewritten on every refresh (rename retried; if it still fails the rotated tokens stay in memory, saving is retried on each use, and the account shows the error)
accounts/<accountId>.lock   serializes token refreshes of the account across processes; empty
                            macOS keeps the token response in the login Keychain instead: generic password, service `AssetVault:<accounts folder>`, account `<accountId>`
                            `accounts/<accountId>.json` (plain, from before the safe was used, or written by `AccountStore` without a safe) is moved into the safe on first use
library/<accountId>.json    {fetchedAt, results: raw Fab library results}, shown at startup before the sync
library/<accountId>.legacy.json  {fetchedAt, assets: launcher assets (namespace ue), catalog: slimmed catalog items},
                            only catalog items with an app name missing from the Fab library
thumbs/<sha1(url)>          thumbnail disk cache
settings.json               vaultPath, projects (.uproject paths), UI prefs (unknown keys are kept); unreadable -> copied to .bad
organization.json           {assets: {"<assetNamespace>/<assetId>": {favorite, hidden, tags, note}}}; unreadable -> copied to .bad
```

## Model

- Asset identity: `<assetNamespace>/<assetId>`. The same asset owned by two accounts is one grid entry listing both owners.
- Library entries with `distributionMethod == ENGINE` are dropped. Duplicates within one account are merged (union of `projectVersions`).
- A downloadable unit is an artifact (`projectVersions[].artifactId`), covering a set of engine versions and platforms.
- Legacy Marketplace content the Fab library lacks (`lib/epic/legacy.dart` `withLegacy`, applied per account when the caches are loaded): launcher app names already present as Fab artifacts are skipped. Missing app names of a catalog item whose app names belong to exactly one Fab asset (of any account: every account's Fab cache is read first) are added to that asset as extra versions; when only another account has that asset on Fab, this account gets a copy of its entry holding only the legacy versions, so the asset stays one grid entry and this account downloads through the launcher. Otherwise the item becomes its own asset `ue/<catalogItemId>` with `source: "legacy"` and no listing URL. Legacy versions carry `source: "legacy"`, `namespace` and `catalogItemId`, built from `releaseInfo` (`appId` -> artifact, `compatibleApps` -> engine versions, Windows/Mac platforms). Kind comes from the catalog category paths (`plugins`, `projects`, `assets`); the manifest path rule still decides at install time, and an item of unknown kind (only a `hidden` category) gets the install buttons of its vault build's kind once it is downloaded.
- `FabClient.requestDownload` is the one place that picks Fab's or the launcher's manifest call, by the version's source. Epic's 403 `missing_permission` is final (not retried).

## App state and UI

- `AppState` (`lib/app/app_state.dart`) holds `Library` (accounts, per-account sync state, unified `Asset` list), `Organization`, `Downloads`, `Projects`, `Browse` (query, results, selection), `ThumbCache` and the loaded `Settings`; widgets reach it through `AppScope.of(context)`.
- `Library` rebuilds `assets` from the cache files in an isolate; a sync writes the cache file first (encoded in an isolate), then rebuilds. `FabClient` decodes responses over 64 KB in an isolate (library pages, the launcher's asset list). Accounts sync one after another; each fetches its Fab library, then its legacy content (a legacy failure keeps the new Fab library and shows as the account's error).
- `Asset.byAccount` keeps each owner's own entry: downloads must use one of those accounts. `Asset.item` is the merged entry for display.
- Grid speed: search text is precomputed per asset, sort orders are cached per library version, `Browse` refilters synchronously (< 2 ms for 10k). Cards have a fixed extent; thumbnails are decoded at card size (bucketed to 128 px), downloads are LIFO with 6 in flight, cancelled when a card leaves, and deferred while scrolling fast.
- Badges and the vault/project filters use `AppState.flagsOf(key)`: per-asset bits (in vault, update, installed, downloading) kept in maps that `Downloads` and `Projects` rebuild when the library, the vault or the project changes, so a card lookup is O(1).
- Engine filter: asset packs match engine X when they have a build for X or older, code plugins only for exactly X (the `pickArtifact` rule, precomputed as integer ranks per asset).
- `settings.json` also keeps `sort`, `cardSize` and `currentProject`.

### Downloads

- `Downloads` (`lib/app/downloads.dart`) owns the vault index (entries by artifact id, listed in an isolate), the job queue (2 at a time) and per-job progress (`DownloadJob`, a `ChangeNotifier` the grid never listens to; progress is sent at most 10 times a second).
- Each job runs `Vault.downloadToVault` in its own isolate (SHA-1 and inflate of GBs would stall the UI). The isolate gets access tokens from the main isolate over a port: refresh-token rotation must happen in one place, and the token file lock (`fcntl`) does not exclude isolates of the same process.
- Download all shown: `Downloads.plan` turns assets into `PlannedDownload`s (new: newest engine version with the first owner, switchable with `forEngine`; resume or update of vault entries; nothing for assets already in the vault and current, downloading, or without builds) without any request, and `downloadAll` queues the picked ones with one queue pump and flag rebuild (`cancelAll` likewise). Manifests are fetched inside the jobs, so at most `parallel` hit Epic at a time.
- Cancel is polled by the downloader; a cancelled or failed job leaves an incomplete entry that the next download resumes, inside the file it was writing too. One job per artifact; installs, deletes and discards of a partial update of an artifact are refused while it downloads, and downloads while it installs (`withEntry`).
- Removing an account (`AppState.removeAccount`) first takes it out of `Library.accounts`, so no new sync or download of it starts, then cancels its downloads and waits for its sync (a refresh in either would write the token file back), then deletes its files; quitting cancels downloads and waits for running installs. An unreadable vault folder is reported (`Downloads.error`, also in the sidebar) and never stalls the queue. A vault folder chosen in Settings that is missing (unplugged drive) is an error and downloads fail instead of re-creating it; only the default vault is created by the first download.
- Isolates of one group share the heap: every old-generation collection marks the UI's heap too and pauses all isolates, so the downloader keeps chunk-sized lists out of the churn. It reads chunk responses and inflates into a pool of chunk-sized buffers (`_ChunkFetcher`), and hands whole lists with offsets to `RandomAccessFile.writeFrom` and the zlib filter (both copy partial views). What remains is dart:io's own socket buffers. `tool/scroll_probe.dart` measures grid frame times without and during a download, against Fab or a local stand-in (`PROBE_FAB`). `Isolate.spawnUri` (a separate group) is not available in AOT builds.
- SHA-1 (`lib/epic/sha1.dart`) calls the OS through `dart:ffi` leaf calls on the typed data itself (CommonCrypto on macOS, CNG `bcrypt.dll` on Windows), about 15x faster than `package:crypto`, which remains the fallback on other platforms or if the native self-check fails. A chunk is hashed once when verified, and once more as part of its file.
- Errors reach the user through `describeError` (Epic 403/429 = "Fab is rate limiting, try again in a minute.").
- Deleting from the vault refuses folders that do not look like vault entries (no `vault.json` or `manifest`), in case the vault path points at a folder with other things in it. Changing the vault path does not move files.

### Projects and install flow

- `Projects` (`lib/app/projects.dart`) keeps the known projects, the current project and the plugins installed in it (`installedPlugins`, by asset key), and runs installs in isolates. One install per destination at a time (`Projects.exclusive`, keyed by project folder, engine root or new project folder): a second is refused, since both would replace the same folders. The install flows hold the lock from start to end, and the install buttons of a busy project are disabled.
- `lib/ui/install_flow.dart` is the user path: project engine from `readUProject` (asked when the engine is not found) -> `pickArtifact` -> `Downloads.ensure` (a complete entry is used as it is; download when missing or partial). A complete entry of an older build or another platform is replaced only when the user picks "Update vault first" over "Install the build in the vault" -> install by the kind read from the manifest, asking before replacing a foreign plugin folder or overwriting asset pack files. Dialogs and snackbars go through the navigator overlay, so a flow survives the detail panel closing.
- `AssetActions` (`lib/ui/asset_actions.dart`, in the detail panel) shows the engine, account and platform choice and the vault state of the chosen build.

## Vault

User-chosen directory (default `~/AssetVault`, or `<dataDir>/vault` when `ASSET_VAULT_DATA` is set), Epic Launcher compatible layout:

```
<vault>/<artifactId>/data/...    files exactly as in the manifest
<vault>/<artifactId>/manifest    raw manifest bytes, written last = completion marker
<vault>/<artifactId>/vault.json  EGL fields (assetId = artifactId, title, build, size, dates, ...)
                                 plus ours under "assetVault": accountId, assetNamespace, assetId, title,
                                 buildVersion, platform, engineVersions, kind, size
```

- Ours sit under `assetVault` because EGL's top-level `assetId` means the artifact id. Entries without it (EGL, other tools) are listed with what is known.
- A new or incomplete entry is downloaded straight into `data/`: a file already present with the manifest's SHA-1 is skipped; files not in the manifest are deleted. This gives resume and repair.
- A complete entry (update, platform switch, repair) is staged: `data.new` is seeded with same-sized files copied from `data/` (verified like any present file, so unchanged files are not fetched), downloaded into, and only once everything verified the marker is dropped, `data` -> `data.old`, `data.new` -> `data`, then `vault.json` and the new marker are written. A `data.old` an earlier run could not delete is deleted before the swap (failing there keeps the old build complete). Epic serves only the newest build, so a cancelled or failed update must leave the old build complete and usable; the next run resumes in `data.new`. Such an entry is listed as complete with `VaultEntry.partialUpdate`; "Discard partial update" (`Downloads.discardUpdate`, refused while the artifact downloads or installs) deletes only `data.new` and a leftover `data.old`, and does nothing for an entry without marker. Installs read only `data/` by the stored manifest, so a partial `data.new` never reaches them; only `diskSize` counts it. An entry without marker but with `data.new` (crash during the swap) gets `data.new` swapped in before the download resumes.
- A file is written as `<name>.avpart` and renamed once its SHA-1 matches. Cancel, failure or quit keep the `.avpart`; the next run cuts it back to its last complete chunk part, re-hashes that prefix and continues. The whole-file SHA-1 is the judge: on mismatch (a partial of another build, a corrupted disk) the partial is deleted and the file downloaded once more from scratch. `.avpart` files of paths the manifest no longer lists, or next to an already verified file, are deleted.
- One folder per artifact, so a second platform of the same artifact replaces the first (staged like an update); `platform` records which one is there.
- Update available = vault `buildVersion` differs from the library's `buildVersions` entry for the same platform. Fab often lists only Windows; then another platform's build is compared without its `-Windows`/`-Mac` suffix (builds of one release differ only there). Legacy versions list only the Windows build and their Mac build numbers differ, so a legacy build of another platform is never flagged. Installed plugins are compared the same way via their marker.
- Artifact choice: exact engine version, else for anything but code plugins the nearest lower one. Platform: the host OS if listed, else the first listed.

## Install

- Target project picked by `.uproject`; its `EngineAssociation` selects the artifact (engine version) automatically, the user can override.
- Kind is decided from manifest paths: `Engine/Plugins/**` plugin, top-level `*.uproject` complete project, `Content/**` asset pack.
- Plugin -> `<Project>/Plugins/<uplugin name>/` (skip `Intermediate/`), or into an engine root as-is.
- Asset pack -> merge `Content/` into `<Project>/Content/`.
- Complete project -> copy `data/` into a new folder.
- Replace safely: write to a temp dir, move the old copy aside, swap, roll back on failure. Temp dirs live in `<Project>/Intermediate/AssetVault/` (engines: `<root>/Engine/Intermediate/AssetVault/`), same volume but not scanned for plugins, so a crash leftover is no duplicate plugin; the next install of that plugin restores or deletes it. Failing to delete the old copy after the swap does not fail the install. Create project stages in a fresh hidden `.assetvault-*` folder beside the new project, so folders the user keeps there are never taken for leftovers.
- Engine installs refuse files outside `Engine/Plugins/` and replacing a plugin folder this app did not install, unless it is under `Engine/Plugins/Marketplace/`.
- Every installed plugin folder gets `.assetvault.json` (artifactId, buildVersion, platform, assetNamespace, assetId, accountId) so a project's plugins can be matched to updates.
- Asset packs: a plan step lists new, changed (would be overwritten) and identical files; changed files are written only after the user confirms.
- Plugins: an install refuses with `ForeignPluginException` listing every same-named plugin folder Asset Vault did not install; the user is asked about all of them before `replaceForeign`.
- Engines come from EGL's `LauncherInstalled.dat` (entries whose `AppName` is `UE_<major>.<minor>`). Source builds come from the string values of `HKCU\Software\Epic Games\Unreal Engine\Builds` (identifier -> engine root, Windows only), their version from the root's `Engine/Build/Build.version`. A `.uproject` whose `EngineAssociation` is not a version resolves like Unreal does it: empty means the project sits inside the engine tree (the nearest parent folder with a `Build.version`), anything else is an identifier in that registry key. When neither finds an engine the user picks the version.
