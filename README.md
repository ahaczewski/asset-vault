# Asset Vault

A desktop app (macOS and Windows) for the Unreal Engine assets you own on Fab: browse your whole library across several Epic accounts, keep downloaded builds in a local vault, and install plugins and asset packs into your projects in one click.

Why another launcher replacement:

- **Several Epic accounts in one library.** An asset owned by two accounts shows once, with both owners; pick which account downloads it.
- **Open source.** You can read exactly what happens with your Epic login: the app talks only to Epic and Fab, with no telemetry and no other services.
- **Legacy Marketplace items.** Assets from the old Unreal Engine Marketplace that the Fab library no longer lists (delisted packs, old plugin versions) show up too, marked Legacy, and still download.
- **Batch downloads.** Filter the grid (for example to Legacy only or Update available), click **Download all shown**, untick what you do not want and pick engine versions; the queue runs two at a time and resumes after a cancel or restart.
- **Vault and one-click install.** Builds are kept per engine version in the Epic launcher's vault layout. **Install to <project>** downloads the right build for the project's engine and copies the plugin or merges the asset pack into the project. An update replaces a vault build only once the new one is complete.

## Screenshots

| | |
|---|---|
| ![Library grid](docs/screenshots/library.png) | ![Search with a filter dropdown](docs/screenshots/search.png) |
| Library across accounts | Search and filters |
| ![Detail panel](docs/screenshots/detail.png) | ![Description](docs/screenshots/description.png) |
| Engine and account pickers, install buttons | Asset description |
| ![Legacy only](docs/screenshots/legacy.png) | ![Downloads and vault](docs/screenshots/downloads.png) |
| Legacy Marketplace items | Downloads and vault |
| ![Download all shown](docs/screenshots/download-all.png) | |
| Queue every shown asset, with a selection and engine version per asset | |

## Install

Download the latest build from [GitHub Releases](https://github.com/ahaczewski/asset-vault/releases):

- **Windows**: `AssetVault-<version>-windows-x64-setup.exe` installs for your user without admin rights (it can also install for all users). Or take the portable `AssetVault-<version>-windows-x64.zip` and run `AssetVault.exe` from the unpacked folder (keep the whole folder; the exe alone does not start). The builds are not code signed, so SmartScreen warns on first start: **More info > Run anyway**.
- **macOS**: unpack `AssetVault-<version>-macos.zip` and move `AssetVault.app` to Applications. The app is not signed or notarized, so Gatekeeper blocks the first start. Right-click the app > **Open** and confirm (on recent macOS: try to open it once, then **System Settings > Privacy & Security > Open Anyway**), or remove the quarantine flag in Terminal:

  ```
  xattr -dr com.apple.quarantine /Applications/AssetVault.app
  ```

`SHA256SUMS.txt` on the release page lists the checksums of all files.

## First login

1. Click **Add account** in the sidebar, then **Open Epic login**. Your browser opens Epic's login page (any account signed in there is signed out first, so you can add a second account).
2. Sign in. Epic then shows a short JSON text containing `authorizationCode`.
3. Paste that code (or the whole page) into the app and click **Add**. The library syncs in the background.

Repeat for each account. When Epic stops accepting a login, the account shows **Log in again**. More on using the app: [docs/usage.md](docs/usage.md).

## Your data and tokens

- App data lives in `~/Library/Application Support/AssetVault` (macOS) or `%APPDATA%\AssetVault` (Windows): cached libraries, thumbnails, settings, and your favorites, tags and notes.
- **Epic tokens are kept in the operating system's safe**: the login Keychain on macOS, and on Windows files in `accounts/` encrypted for your Windows user (DPAPI), which other programs running as you can still decrypt. Plain token files left by older versions are moved there on the first start. Removing an account in its sidebar menu deletes its tokens.
- The macOS app is not signed with a Developer ID, so macOS sees every update as a new app: the first start after an update asks for your login password once per account before it may read the Keychain. Choose Always Allow.
- Downloads go to the vault, `~/AssetVault` (`%USERPROFILE%\AssetVault` on Windows) by default, changeable in Settings. Uninstalling the app leaves the data and the vault alone.

## Build from source

Needs the [Flutter SDK](https://docs.flutter.dev/get-started/install) 3.50 (stable), plus Xcode on macOS or Visual Studio with the C++ desktop workload on Windows.

```
flutter run -d macos          # or: -d windows
flutter build macos           # build/macos/Build/Products/Release/AssetVault.app
flutter build windows         # build/windows/x64/runner/Release/
```

Design notes: [docs/architecture.md](docs/architecture.md). Epic and Fab API notes: [docs/research/epic-fab-api.md](docs/research/epic-fab-api.md). Releases: [docs/releasing.md](docs/releasing.md).

## CLI

`bin/asset_vault.dart` runs the same core without the UI (login, library, download, vault, install), for example `dart run bin/asset_vault.dart library --json`. All commands: [docs/usage.md](docs/usage.md#cli).

## Status and limitations

- Used on macOS and Windows by its author; reports of what breaks are welcome.
- No code signing on either platform, and none planned (see Install): the source is here to inspect and build.
- Login uses Epic's paste-the-code flow; if Epic retires it, logins stop working until the app follows.
- Only Unreal Engine builds are handled, not Fab's other file formats (FBX and the like).
- Source builds are found through the Windows registry, or by the project sitting inside the engine folder. On macOS only the latter works: builds registered in `Install.ini` are not found, and the app asks for the engine version instead.
- Search is a plain substring match on title, seller, category and tag, without ranking.
- The detail panel shows one image per asset, not the listing's gallery.
- A project created from a complete project keeps the original project name.
- Download sizes are unknown until a download starts, and free disk space is not checked.

## Contributing

Issues and pull requests are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md). Report security problems privately, see [SECURITY.md](SECURITY.md). Changes per release: [CHANGELOG.md](CHANGELOG.md).

## License and disclaimer

MIT, see [LICENSE](LICENSE). Third-party licenses of the bundled packages are shown in the app under Settings > About > Licenses.

Asset Vault is an independent open-source project, not affiliated with or endorsed by Epic Games. "Fab", "Unreal Engine" and "Epic Games" are trademarks or registered trademarks of Epic Games, Inc. The app logs in with the same public Epic launcher client that other community tools use and talks only to Epic and Fab hosts. Use it at your own risk, with your own accounts.
