# AGENTS.md

Instructions for coding agents working in this repository. People should read [CONTRIBUTING.md](CONTRIBUTING.md). This file covers the same ground, plus the rules that are easy to break without knowing the codebase.

## The project

HoloRepository turns CT scans into labelled 3D organs. A FastAPI server (`src/server`) segments an uploaded scan and serves the results: a label map, a label table and organ meshes. Native clients upload scans and show the results in NiiVue.

| Folder | Stack | Read first |
|---|---|---|
| `src/server` | Python 3.14, FastAPI, uv, PyTorch/MONAI | `README.md`, `API contract.md` |
| `src/clients/windows` | .NET 8, WinUI 3, xUnit; NiiVue in WebView2 | `README.md`, `docs/ARCHITECTURE.md` |
| `src/clients/macos` | Swift, SwiftUI; NiiVue in a web view | `README.md` |
| `src/clients/ios` | Swift, SwiftUI, iOS 17+; NiiVue in WKWebView | `README.md`, `CLAUDE.md` (its rules apply to any agent) |
| `src/clients/android` | empty placeholder | |

Work inside the part you were asked to change. A change that needs another part, such as a new API route for a client feature, is a separate issue and pull request unless you were asked to do both.

## Commands

Run each from the part's folder. CI (`.github/workflows/`) runs the same commands on pull requests that touch that part.

| Part | Check |
|---|---|
| Server | `uv sync --locked`, `uv run ruff check .`, `uv run ruff format --check .`, `uv run pytest --cov=holo` |
| Windows | `dotnet test tests/HoloRepository.Core.Tests --collect:"XPlat Code Coverage"`, `dotnet build src/HoloRepository.App -c Debug -p:Platform=x64` |
| macOS | `xcodebuild build -project HoloRepository2027.xcodeproj -scheme HoloRepository2027 -destination "platform=macOS" CODE_SIGNING_ALLOWED=NO` |
| iOS | `xcodebuild build -project HoloRepository.xcodeproj -scheme HoloRepository -destination "generic/platform=iOS Simulator" CODE_SIGNING_ALLOWED=NO` |

- Line coverage must stay at 80% or more for the server and for the Windows core library. CI fails below that.
- The server's slow tests (`uv run pytest -m slow`) need the downloaded model files, and CI skips them. Run them when you change segmentation.
- A running Windows app locks `bin\x64\Debug`. Close it, or build to another `-p:OutDir=`.
- Running the server: `uv run fastapi run src/holo/main.py` (127.0.0.1:8000). Its data, logs and jobs live in `HOLO_DATA_DIR`, by default `%LOCALAPPDATA%\HoloRepository` or `~/Library/Application Support/HoloRepository`.

## Rules

**Patient data.** Never commit or attach real scans, screenshots of them, or anything that identifies a patient. Use the sample chest CT, the public datasets named in `src/server/README.md`, or synthetic data in tests.

**The API contract is generated.** `src/server/API contract.md` and `openapi.json` come from `src/holo/main.py` and `src/holo/models.py`. Change the code, then run `uv run python scripts/generate_contract.py`. Never edit them by hand.

**Clients only use what the API offers.**
- Don't build a client feature on a route, field or add-on the server on `main` doesn't have. Stop and open an issue for the API part instead.
- Don't invent data: no mock patients, sample reports or placeholder results presented as real. The Windows client's sample chest CT and offline demo are labelled as such.
- Read the API tolerantly. Ignore file types and fields you don't know. Use a record's `name` when it has one, otherwise `Scan <first 8 characters of the id>`.
- Tell an older server apart from a real error. A route the server doesn't have answers 404 `{"detail":"Not Found"}`, while the server's own 404s say what's missing (e.g. `"No record {id}."`).

**Keep copies in step.** Some server data and some code exist in more than one place:

| What | Source | Copies |
|---|---|---|
| Label names | `src/server/src/holo/segmentation/labels.json` | Windows `ServerLabels.json`, iOS `Resources/Server/server_labels.json` (the fallback for servers without a label table) |
| Tissue order (the textured mesh's green channel indexes it) | `Tissue` in `src/server/src/holo/processing/texturing.py` | Windows `NiiVue/holo-niivue.js` (`TISSUES`) and `ServerTissues.cs` |
| Splitting the server's combined mesh per organ | Windows `ServerMeshSplitter.cs` | iOS `ServerMeshSplitter.swift` (a port) |
| NiiVue | 0.69.0, bundled in each client | update all of them together |

If you change one of these, update the copies or open an issue for each one you leave.

**Don't hand-edit Xcode projects.** Files added to the source folders are picked up automatically. Target settings are changed in Xcode.

**Keep each file's encoding and line endings.** Many Windows client files are UTF-8 with a BOM and CRLF line endings. Edit in place rather than rewriting whole files.

## Verifying a change

Tests are not enough for anything a user sees. Run the server or the app, open a scan, use the feature and look at the result: the 3D view, the organ list, the message shown. Report what you checked, and what you couldn't check.

## Branches, commits and pull requests

- Branch from `main` as `<area>/<short-description>` (`server/…`, `windows/…`, `macos/…`, `ios/…`). Use one branch per pull request, and keep review fixes on it.
- Commit and PR titles: `<Area>: <what changes>`, e.g. `Server: rename and delete records`.
- Pull requests use `.github/pull_request_template.md`. Link the issue (`Closes #<number>`), and say how the change was tested.
- Update the part's README in the same pull request when the change makes it out of date.
- Don't push to `main`, merge, or post on issues and pull requests unless the person you're working for asks.

## Writing for users

The clients are written for clinicians. Messages say what happened and what to do next, in plain words, e.g. "The server is still working on this scan. Try again in a moment." Engineering details (addresses, status codes, HU values) stay behind each app's technical-details setting.
