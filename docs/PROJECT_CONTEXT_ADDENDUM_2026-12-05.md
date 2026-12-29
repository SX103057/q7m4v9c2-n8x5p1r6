# Project context addendum — 2026-12-05

## Run 367 / current application code validation

- GitHub Actions Run: [47497889645](https://github.com/SX103057/111111111111111/actions/runs/47497889645).
- Validated application code commit: `5f0de66d5ede8d48a71463e06212f156a7db3e48` (`Fix throwing history assertion in symlink test`).
- Result: success. Generic iOS arm64 Release build, direct-download local HTTP progress/cancellation checks, live probe steps, unsigned IPA packaging and upload all completed.
- The smoke suite contains 64 distinct tests. The workflow executes the suite 9 times: 576 `SMOKE PASS` records total, including `testDownloadHistoryStore` passing in all 9 rounds.
- The latest artifact is unsigned IPA artifact `15923406925`, 985,725 bytes; upload ZIP SHA-256 `8c6586cf55757f481710a2951038a8e4703c0c8ea5750c99f61cdec69ac01330`. Link: <https://github.com/SX103057/111111111111111/actions/runs/47497889645/artifacts/15923406925>. It expires 2026-12-12 08:15:24 UTC. It has not been signed, installed, or tested on a physical iPad.

## Download-history symlink hardening

- The earlier deletion-side fix rejects symbolic links in every stored relative-path component, including links whose targets are elsewhere inside Documents.
- The current write-side fix in `DownloadHistoryStore.relativeFileInfo(for:documentsDirectory:fileManager:)` keeps the caller's lexical path instead of resolving it first, validates that it is a safe Documents-relative path, and calls `existingFileURL` before recording the file.
- `existingFileURL` uses `lstat` component-by-component: parent components must be real directories and the final component must be a regular file. An internal symlink is rejected rather than being recorded as its target.
- Regression coverage attempts to record an internal symlink and asserts that the operation throws `fileMissing` and leaves no history entry. This is included in `testDownloadHistoryStore`, which passed in all 9 rounds of Run 367.
- Accuracy boundary: component-wise `lstat` checks are not an atomic openat-style operation. Do not describe this as eliminating every possible concurrent path-replacement (TOCTOU) race; it closes the ordinary symlink-following paths covered by the tests.

## Latest live probe boundaries

- Public Steam sample AppID `646570`: anonymous CM logon and manifest request-code call succeeded (`granted=true`).
- STS2 AppID `2868840`: 6 requested items, 5 had eligible manifest metadata, and all 5 manifest request-code calls were rejected with `EResult=15`. No STS2 manifest/chunks were obtained. This remains an authorization boundary; do not attempt to bypass it or use other users' credentials.
- Spire Supply Station live catalog returned 30 STS2 items. The selected item detail matched its identity. Its live descriptor matched AppID/item identity, selected UGC mode, exposed file-size/manifest/depot fields, and listed 8 validated endpoints; no direct URL was present.
- The Supply Station live descriptor does not establish a successful real CDN file transfer. UGC and DIRECT end-to-end transfer behavior remains validated with synthetic local HTTP fixtures only.

## State

- PR #2 remains Draft/Open and unmerged.
- Latest IPA remains unsigned and needs lawful signing plus physical iPad installation/testing.
- Continue to distinguish build success, automated tests, live descriptor/authorization probes, real CDN file transfer, and physical-device validation as separate evidence levels.


## Manual live UGC transfer probe (added after Run 367)

- Added CLI flag: `--live-supply-station-ugc-download-probe <PublishedFileID>`.
- Added an optional `workflow_dispatch` input `supply_station_published_file_id`. A normal push never downloads an arbitrary catalog item; the live transfer step runs only when someone manually dispatches the workflow with a chosen item ID.
- The selected ID must be a positive decimal PublishedFileID for STS2 AppID `2868840`. The descriptor must validate as UGC and match the requested item.
- Probe limits: manifest and individual chunk response ≤ 8 MiB; aggregate decoded and output data ≤ 32 MiB; a descriptor advertising a larger file is skipped.
- The probe reuses `SupplyStationDownloadSession` and `SteamContentDirectoryClient.downloadAndSaveDepot(resourceSource:)`, so the real CDN path includes descriptor/token refresh, manifest parse, chunk decode/integrity checks, file assembly, and per-file SHA-1 verification.
- Output is written only to a unique runner temporary directory and removed via `defer`; the IPA artifact step does not include test downloads. Logs report only item identity, file count, and byte count; URL query values, request codes, CDN tokens, keys, and error details are withheld.
- Probe result is deliberately separate from CI's overall build/test result. A green build alone does not mean the live transfer ran or succeeded.
- At the time of this note the latest validation run for the new probe source, Actions Run `47503724833` on commit `5cc6f6fc80e9515b70f71178d744f0bf11442783`, is still in progress. Do not mark the new code CI-verified until it completes.
- A real transfer has not yet been run: it requires an explicitly selected PublishedFileID that the user is authorized to test, entered in the manual workflow input.
