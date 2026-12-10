# Using Asset Vault

## App

- Add your Epic accounts in the sidebar. An asset owned by several accounts appears once; pick which account downloads it in the detail panel.
- Choose the current project in the toolbar (Add project... picks a `.uproject`). Then select an asset and click **Install to <project>**: the app downloads the build for the project's engine into the vault if needed and installs it. When the vault holds an older build or another platform, it asks whether to install that one or update the vault first. Plugins go to `<Project>/Plugins/`; asset packs are merged into `<Project>/Content/` after showing what would be added or overwritten; complete projects use **Create project...**; plugins can also go into an engine (**Install to engine...**).
- The detail panel also downloads, updates, reveals and deletes vault builds for any engine version. An update replaces the vault build only once the new one is complete; a cancelled or failed update keeps the old one (Epic serves only the newest build), which installs as before. The partly downloaded update shows as "update partly downloaded" and resumes when you update again; **Discard partial update** (detail panel or the vault tab) frees its space and keeps the old build. Cards show badges for in vault, installed in the current project and update available; the sidebar filters by them. **Hide downloaded** in the sidebar hides assets already in the vault, except those with an update available, so what is left is what you still have to download or update.
- Assets you own from the old Unreal Engine Marketplace that Fab does not list (delisted packs, old plugin versions) show up too, marked **Legacy**; the sidebar's Source filter shows only them or only Fab assets. Older versions missing from a Fab asset are added to it.
- The sidebar's Engine version, Listing type and Category dropdowns narrow their list as you type (Up/Down and Enter to pick, Esc to close).
- **Download all shown** (cloud icon next to the asset count) queues downloads for every asset the current filters show, e.g. Legacy only, or Update available. It lists each download to choose from (Select all, Select none, Invert selection): assets not in the vault get their newest engine version, or the one picked under Engine version for all of them (rows of assets without that version keep their newest and show a warning sign), or one picked per row; builds in the vault that are incomplete are resumed and outdated ones updated, and no other engine version is added to an asset already in the vault. Assets that are current, already downloading or have nothing to download are skipped. Sizes are only known once a download starts, so check the free space on the vault drive. Two downloads run at a time; a failed one does not stop the rest, and running it again later (also after quitting) picks up what is missing.
- **Downloads and vault** (toolbar) lists downloads (cancel, cancel all, retry, resume) and every vault folder, including ones from the Epic launcher that match no library asset.

## Login

Add account opens the Epic login page in your browser; after logging in, the page shows a JSON blob with `authorizationCode`. Paste it (or just the code) into the app. The app stores Epic's tokens and refreshes them itself; remove an account in its sidebar menu to delete them. When Epic stops accepting a login, the account shows a Log in again button: adding the account again replaces its tokens. When Epic wants you to act on its web site first (new terms, verification), the account or the login dialog offers to open that page.

## Data

- App data: `~/Library/Application Support/AssetVault` (macOS), `%APPDATA%\AssetVault` (Windows), or `ASSET_VAULT_DATA` if set. Holds the cached libraries, thumbnails, `settings.json` and `organization.json` (favorites, tags, notes).
- Account tokens: the login Keychain on macOS (items named `AssetVault:<folder>`), files encrypted for your Windows user in `accounts\` on Windows. They cannot be copied to another computer or user: log in there again. After an update macOS asks once per account to allow reading them, because the app is not signed with a Developer ID.
- Vault: `~/AssetVault` by default (`%USERPROFILE%\AssetVault` on Windows), changeable in Settings. One folder per build, in the Epic launcher's vault layout. Changing the vault folder does not move existing downloads.

## CLI

`bin/asset_vault.dart` drives the pure-Dart core in `lib/epic/` and `lib/vault/` without the UI:

```
dart run bin/asset_vault.dart login
dart run bin/asset_vault.dart accounts
dart run bin/asset_vault.dart library [--account <id>] [--json]
dart run bin/asset_vault.dart manifest <accountId> <assetNamespace/assetId> <artifactId> [--platform Windows|Mac] [--save <file>]
dart run bin/asset_vault.dart download <accountId> <assetNamespace/assetId> <artifactId> [--platform Windows|Mac] --out <dir>
dart run bin/asset_vault.dart vault list
dart run bin/asset_vault.dart vault get <accountId> <assetNamespace/assetId> [--engine 5.4] [--platform Windows|Mac]
dart run bin/asset_vault.dart install <artifactId> (--project <path.uproject> [--yes] | --engine-root <dir> | --new-project <dir>)
dart run bin/asset_vault.dart projects [add <path.uproject>]
dart run bin/asset_vault.dart engines
```

`login` prints a login URL and reads the pasted code or JSON page. `library` and `vault get` include legacy Marketplace content the Fab library lacks (keys `ue/<catalogItemId>`). `vault get` picks the artifact for the engine version (default: newest) and the platform (default: this OS if listed), and resumes or upgrades an existing entry. `install` of an asset pack prints which files it would add or overwrite and needs `--yes` to overwrite; for a plugin, `--yes` allows replacing a same-named plugin folder Asset Vault did not install. `--vault <dir>` overrides the vault path from `settings.json`.

`download` writes into `<dir>/data` and makes it match the manifest exactly: it resumes, repairs, and deletes files the build does not contain. It refuses a non-empty `<dir>` it did not create.
Set `ASSET_VAULT_DATA` to use another data directory.

## Probes

The scripts in `tool/` start the real app and drive its UI (`flutter run -d macos -t tool/<name>.dart`): `perf_probe.dart` and `scroll_probe.dart` measure frame times, `live_probe.dart` runs real downloads and installs, `screenshots.dart` renders the README screenshots with the accounts shown as "Account 1", "Account 2" (it renders at 2x; halve and quantize before committing: `magick <in> -resize 50% -strip <out>` then `pngquant --ext .png --force <out>`). `tool/make_icons.sh` regenerates the app icons from `assets/icon/icon.svg`.
