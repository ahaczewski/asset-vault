# Security

Asset Vault holds Epic account tokens, so security reports are taken seriously.

## Reporting a vulnerability

Report privately through [GitHub's private vulnerability reporting](https://github.com/ahaczewski/asset-vault/security/advisories/new). Do not open a public issue for anything that could expose tokens or let a crafted asset, manifest or library response write outside the vault or a project.

Include the app version, the operating system and steps to reproduce. Never include your tokens, authorization codes or the contents of the `accounts` folder.

Only the latest release is supported.

## What the app does with your credentials

- Tokens are kept in the login Keychain on macOS and in files encrypted with DPAPI for your Windows user on Windows.
- They are sent only to Epic and Fab hosts, never to the download CDNs or anywhere else.
- There is no telemetry and no server of ours.
- Builds are not code signed. Verify downloads against `SHA256SUMS.txt` on the release page, or build from source.
