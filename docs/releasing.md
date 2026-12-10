# Releasing

1. Set `version:` in `pubspec.yaml` (e.g. `1.2.0`, without a `+build` part: CI passes its run number as the build number), add the version's section to `CHANGELOG.md`, commit, push to `main` and wait for CI to pass.
2. Tag and push: `git tag v1.2.0 && git push origin v1.2.0`. The tag must equal the pubspec version, or the release workflow fails.
3. `.github/workflows/release.yml` runs the tests and builds from `build.yml`, then creates the GitHub Release with:
   - `AssetVault-<version>-macos.zip` (`AssetVault.app`, unsigned)
   - `AssetVault-<version>-windows-x64-setup.exe` (installer)
   - `AssetVault-<version>-windows-x64.zip` (portable folder)
   - `SHA256SUMS.txt`

CI (`ci.yml`) runs the same builds on every push to `main` and on pull requests; the files are attached to the run as artifacts.

## Windows installer

`windows/installer/AssetVault.iss` (Inno Setup 6, preinstalled on the `windows-2022` runner) packs the whole `build\windows\x64\runner\Release` folder. The build job copies the VC++ runtime DLLs (`msvcp140.dll`, `vcruntime140.dll`, `vcruntime140_1.dll`) from the runner's Visual Studio into that folder first, so neither the installer nor the portable zip needs the VC++ redistributable. It installs per user without admin rights by default (the first page offers all users), leaves `%APPDATA%\AssetVault` and the vault alone on uninstall, and keeps the fixed `AppId` so upgrades replace the old install.

It is an EXE, not an MSI: Inno Setup is preinstalled on the runners and needs no WiX authoring.

Local build on Windows, from the repo root:

```
flutter build windows --release
"%ProgramFiles(x86)%\Inno Setup 6\ISCC.exe" /DAppVersion=1.2.0 windows\installer\AssetVault.iss
```

## App icon

`assets/icon/icon.svg` is the source. After changing it run `tool/make_icons.sh` (needs `rsvg-convert` and ImageMagick) and commit the regenerated macOS and Windows icons.
