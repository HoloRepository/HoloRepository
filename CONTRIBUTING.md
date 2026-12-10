# Contributing to HoloRepository

HoloRepository turns CT scans into labelled 3D organs. A FastAPI server segments a scan, and native clients show the results. This guide covers how work gets from an issue to `main`.

## Patient data

**Never commit, attach or paste real patient data:** no scans, no screenshots of them, and no names, IDs or dates of birth. This goes for issues, pull requests, test fixtures and logs. Use the built-in sample chest CT, a public dataset (the server's slow tests use KiTS23 and MSD Task08), or a description of the scan.

## Repository layout

| Folder | What | Docs |
|---|---|---|
| `src/server` | FastAPI server: uploads, segmentation, meshes, the records API | [README](src/server/README.md), [API contract](src/server/API%20contract.md) |
| `src/clients/windows` | WinUI 3 app (.NET 8), NiiVue in WebView2 | [README](src/clients/windows/README.md), [architecture](src/clients/windows/docs/ARCHITECTURE.md) |
| `src/clients/macos` | macOS app (SwiftUI) | [README](src/clients/macos/README.md) |
| `src/clients/ios` | iOS app (SwiftUI), NiiVue in WKWebView | [README](src/clients/ios/README.md) |
| `src/clients/android` | Placeholder for an Android client (empty) | |
| `.github/workflows` | One CI workflow per part, run on pull requests that change it | |

## Issues

Open an issue before starting anything bigger than a small fix, using the **Bug report** or **Feature request** form.
- Titles start with `[BUG]` or `[FEATURE]`, then the area, e.g. `[FEATURE] Windows client: rename and delete records`.
- When a client feature needs something the API doesn't offer yet, open the API part as its own issue and link the two. A client uses only what the server's API supports. Nothing is built locally to stand in for a missing route.

## Branches and commits

- Branch from an up-to-date `main`, one branch per pull request, named `<area>/<short-description>`. For example: `server/rename-delete-records`, `windows/see-through-organs`, `macos/7-server-results`.
- Once a pull request is open, keep pushing review fixes to the same branch. Start new work on a new branch from `main`.
- Don't push to `main` directly. Everything goes through a pull request.
- Commit subjects say what changes, in the area's words: `Windows client: rename and delete scans on the server`. Use the body for why, and for anything a reviewer would otherwise have to work out.

## Checks

CI runs the checks for each part a pull request touches. Run the same ones locally before you push.

**Server**, from `src/server`, needs [uv](https://docs.astral.sh/uv/):
```sh
uv sync --locked
uv run ruff check .
uv run ruff format --check .
uv run pytest --cov=holo        # line coverage must stay at 80% or more
```
The slow tests (`uv run pytest -m slow`) need the model files, and the add-on ones also need `HOLO_TEST_SCANS`. CI skips them, so run them when you change segmentation.

**Windows client**, from `src/clients/windows`:
```powershell
dotnet test tests/HoloRepository.Core.Tests --collect:"XPlat Code Coverage"   # 80% line coverage or more
dotnet build src/HoloRepository.App -c Debug -p:Platform=x64
```
CI also builds and signs the MSIX package (`scripts/Build-Msix.ps1`). Close the running app before building, or it locks `bin\x64\Debug`.

**macOS client**, from `src/clients/macos`:
```sh
xcodebuild build -project HoloRepository2027.xcodeproj -scheme HoloRepository2027 -destination "platform=macOS" CODE_SIGNING_ALLOWED=NO
```

**iOS client**, from `src/clients/ios`:
```sh
xcodebuild build -project HoloRepository.xcodeproj -scheme HoloRepository -destination "generic/platform=iOS Simulator" CODE_SIGNING_ALLOWED=NO
```
Neither has unit tests yet, so CI only builds them, without code signing.

Tests are only part of the check. Run the server or the app and try the change: open a scan, use the feature, and look at the result.

## The API

- `src/server/API contract.md` and `src/server/openapi.json` are **generated**. Change `src/holo/main.py` or `src/holo/models.py`, then run `uv run python scripts/generate_contract.py`. Never edit them by hand.
- Clients must cope with newer servers: ignore file types and fields they don't know. They must also cope with older servers: explain a missing route in plain words rather than failing.
- When the API changes, say in the pull request which clients are affected, and open an issue for each one that needs work.

## Pull requests

- Use the pull request template. Link the issue with `Closes #<number>`, say what changes and why, and say how you tested it (commands and what you checked by hand).
- Keep a pull request to one change. Unrelated fixes go in their own.
- At least one other team member reviews before merging. Reply to each review comment: say what you changed (with the commit) or why you didn't change it.
- Merge once the checks pass and the review is approved.

## Writing

The apps are written for clinicians. Engineering details stay behind each app's technical-details setting. Docs and messages use plain words: say what happened and what to do next, e.g. "The server is still working on this scan. Try again in a moment.", not a status code alone. Keep each part's README up to date with the change that makes it out of date.
