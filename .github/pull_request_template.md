<!--
Title: "<Area>: <what changes>", e.g. "Server: rename and delete records" or "Windows client: see-through organs no longer vanish in 3D".
Never include real patient scans, screenshots of them, or anything that identifies a patient. Never include licence keys, passwords or tokens.
-->

Closes #

## What this does

<!-- What changes for whoever uses it (a clinician, IT staff, another client), then how, briefly. -->

## Why

<!-- The problem or the issue's goal. For a bug: what went wrong, and the cause. -->

## API

<!-- Delete this section if the API doesn't change. -->
- [ ] `API contract.md` and `openapi.json` are regenerated (`uv run python scripts/generate_contract.py` in `src/server`), not edited by hand.
- [ ] Clients that use the changed routes still work, or there's an issue for each one that needs updating.

## Testing

<!-- What you ran, and what you checked by hand (which scan, which steps). -->
- [ ] The checks for each area I changed pass locally (see CONTRIBUTING.md), with line coverage at 80% or more where there are tests.
- [ ] I checked the change in the running server or app, not only in tests.

## Notes for reviewers

<!-- Anything left out on purpose, known limits, or follow-up issues. Delete if none. -->
