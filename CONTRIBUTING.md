# Contributing

Issues and pull requests are welcome.

## Building

See [Build from source](README.md#build-from-source). Design notes are in [docs/architecture.md](docs/architecture.md), the Epic and Fab API notes in [docs/research/epic-fab-api.md](docs/research/epic-fab-api.md).

## Pull requests

- Run `flutter analyze` and `flutter test` first; CI runs both plus the macOS and Windows builds, and a pull request needs all of them green.
- `main` has a linear history: pull requests are squashed or rebased, never merged with a merge commit.
- A bug fix comes with a test that fails without it. Tests exercise behaviour (a download, an install, a filter) rather than single functions; see `test/app/` for the fake Fab server.
- Commit messages say why the change is needed; the diff already shows what changed.
- Keep changes small and free of new dependencies where the SDK or an existing package does the job.
- Update `docs/` and the README when behaviour changes.

## Ground rules for anything touching Epic

- Requests go only to Epic and Fab hosts, and bearer tokens never to CDN hosts.
- API use stays read-only plus downloads, and backs off when Epic throttles.
- Tokens are never logged, printed or written outside the token store.
- Code from GPL projects is not copied in; this project is MIT.

## Security problems

Report them privately, see [SECURITY.md](SECURITY.md).
