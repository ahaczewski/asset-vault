# Changelog

## 1.1.0

- Source builds are recognized: a project using one gets the build for its engine version without being asked, and engines registered in the Windows registry are offered when installing a plugin into an engine.
- New filter that hides what is already downloaded.

## 1.0.0

First public release.

- One library across several Epic accounts, including legacy Marketplace items the Fab library no longer lists.
- Local vault in the Epic launcher's layout, with downloads per engine version, resume, and updates that replace a build only once the new one is complete.
- Install plugins and asset packs into projects, plugins into engines, and create projects from complete projects.
- Download all shown: queue every asset of the current filters, with a selection and an engine version per asset.
- Filters for account, kind, engine version, category, vault and project state; favorites, tags, notes and hidden assets.
- Epic tokens kept in the macOS Keychain or encrypted with Windows DPAPI.
- macOS and Windows builds, Windows installer and portable zip.
