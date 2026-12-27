# Contributing to MacDreamView

## Development

Use macOS 14 or later with a Swift 6 toolchain. Apple Silicon is the primary development platform. The package has no external dependencies. Run these from the repository root.

```sh
make build
make test
make app
```

Run `make coverage` for the Swift line coverage report or `make ci` for the full test, release build, and bundle signing checks. Use `make release` before running hardware diagnostics. Run the release CLI directly when testing Ctrl-C so the signal reaches the process being tested.

Screen capture, IOSurface, and localhost UDP have opt-in integration tests. GitHub CI enables the localhost UDP round trip. The [README](README.md#build-and-test) documents the environment variables and permissions for local runs. The Metal test runs when a Metal device is available. A Govee device is only needed for physical validation.

## Releases and documentation

Branch pushes and pull requests run the build and tests. Pushing a tag such as `v0.1.0` publishes an Apple Silicon installer to GitHub Releases after the tests pass. The tag supplies the installer and app version. To build the installer locally, run `make package PACKAGE_VERSION=0.1.0`. It writes the package to `.build/installers`.

Select **GitHub Actions** under **Settings → Pages → Build and deployment → Source**. The **Publish documentation** workflow runs for release tags and can also be run manually from the Actions tab. If the `github-pages` environment restricts deployments, allow tags matching `v*` for automatic release-tag deployments. The parts of the site come from:

- **Guides:** `README.md`, this file and `docs/`. `Website/site.py` turns them into pages, and stops the build if a link is broken. Add a new guide to `PAGES` in that file. It supports the Markdown used in these guides, so keep lists flat and avoid raw HTML.
- **Front page and styling:** `Website/site/`.
- **Swift library references:** the comments in the code, with an introduction for each library in `Website/API/`.

Run `make docs` to generate the site in `.build/pages`. It needs Python 3 and Xcode, with no other dependencies. To preview it, run `python3 -m http.server --directory .build/pages` and open `http://localhost:8000`. For a project site served under a subpath, pass `DOCS_BASE_PATH=/repository-name`. The workflow gets this value from the Pages settings.

## Code and tests

- Keep `GoveeKit` reusable independently of the app. Put packet formats, UDP transport, discovery, and streaming lifecycle there. Keep device-specific behaviour in explicit profiles.
- Keep frame delivery bounded in `CaptureKit` and retain captured frames until GPU work completes. Keep logical sampling regions in `ColourEngine` and packet order, pacing, and retry policy in `SyncEngine`.
- Add regression tests for changed behaviour. Use deterministic fixtures and simulated transports for automated protocol and sync tests.
- For a new SKU, follow [Adding a model](docs/devices.md#adding-a-model). Record protocol evidence and fixture provenance in the [protocol notes](docs/protocol.md).

## Reporting issues and submitting changes

- Include the Mac model or chip, macOS version, MacDreamView version or commit, and the steps to reproduce. For a lighting issue, add the Govee model, firmware if available, whether discovery or direct IP worked, and what the lights actually did.
- Share only relevant logs. Replace local addresses, device IDs, hostnames, and account names with placeholders before posting. The [hardware checklist](docs/diagnostics.md#hardware-results-to-record) lists useful diagnostics.
- In a pull request, describe the change and the checks you ran. Include physical results when available and identify any hardware checks that are still pending. Keep generated app bundles and coverage output out of the change.
- Preserve upstream attribution and licence notices. Contributions to the project are covered by its [MIT licence](LICENSE).
