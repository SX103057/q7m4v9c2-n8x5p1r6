# Project context addendum — 2026-12-07: Supply Station mainland responsiveness

## User-observed symptoms

The user observed that after Supply Station search results appear, Mod preview images are slow or absent, the “View” detail page is slow to open, and prerequisite checks are slow or ineffective.

## Confirmed request paths and causes

- Catalog/item JSON is served by the Supply Station API at `https://workshop.apricityx.top`.
- Preview image URLs are supplied by the catalog/detail response and may point to separate image/CDN hosts. The previous client only used Steam preview fallback when the Supply Station image URL was missing; it did not try fallback when a present URL was unreachable.
- The previous detail lookup awaited `/api/workshop/item` before presenting the sheet, so a 20-second API timeout could block the whole “View” interaction even though the search result already contained useful summary fields.
- Prerequisite `RequiredItems` are fetched from Steam Community page metadata, not from a Supply Station-specific API. The previous implementation used a 25-second timeout plus a 2-second retry for each item, and recursively fetched dependency pages serially. Mainland access failures on Steam Community could therefore make the check feel stalled.
- The Supply Station status page had reported normal core service status during the initial investigation, but those checks did not represent mainland operator networks. Do not use provider-region health or GitHub CI probes as evidence that mainland direct access works.

## Implementation on feature branch

Repository: `SX103057/111111111111111`  
Branch: `feat/pics-workshop-depot-integrated`  
PR: #2, Draft/Open/Unmerged  
Latest tested application SHA: `ce4936c8c9e59982a692b1083a8dbaf237210403`

1. Preview candidates:
   - Catalog model exposes ordered preview candidates and deduplicates URLs.
   - Preview and image candidates are restricted to HTTPS. Workshop item links retain the existing HTTP/HTTPS handling.
   - Preview loading uses a bounded URLSession loader: 8-second request timeout, 12-second resource timeout, 8 MiB memory cache, 32 MiB disk cache, 12 MiB response ceiling.
   - The UI tries provider image candidates first and appends a Steam preview as final display-only fallback.
   - Steam preview fallback is fetched asynchronously for every catalog item on the page (not only entries with no provider URL) and asynchronously for details. Provider metadata and download source remain Supply Station.
   - Diagnostic output records only preview host, candidate index, HTTP status or URL error code, and byte count. Do not log image URL query values or authorization material.

2. Details:
   - Tapping a Supply Station result immediately opens the sheet using the catalog summary.
   - The full item API request enriches the sheet asynchronously.
   - On enrichment failure, the summary stays visible and the sheet displays an explicit failure message.

3. Prerequisite checks:
   - Source remains Steam Community `RequiredItems`; no unverified Supply Station endpoint was invented.
   - Supply Station root and nested Steam Community requests use an 8-second timeout and no retry, failing promptly while preserving “unavailable/unverified” semantics.
   - Steam-source prerequisite requests retain 25-second timeout and one 2-second retry.
   - Dependency metadata is fetched breadth-first with a maximum of four concurrent sibling requests. A separate depth-first traversal reconstructs deterministic dependency-first post-order.
   - Duplicate/cycle handling, unresolved metadata, depth limit (8), and item limit (100) remain.
   - Tests cover cross-linked siblings and out-of-order request completion.

## CI evidence

Successful Actions run #496:
https://github.com/SX103057/111111111111111/actions/runs/47814317232

- Head SHA: `ce4936c8c9e59982a692b1083a8dbaf237210403`
- iOS Release build: passed.
- All 75 smoke tests: passed.
- Local HTTP progress/cancellation integration: passed.
- Steam content server, PICS, anonymous CM, STS2 manifest authorization, Steam Workshop browsing, Minty RequiredItems, Supply Station catalog/detail/descriptor probes: passed.
- The optional live Supply Station UGC file-transfer step was skipped; it requires manual workflow dispatch. Do not describe this run as a new real UGC file-transfer test.
- Unsigned IPA artifact #16055479844: https://github.com/SX103057/111111111111111/actions/runs/47814317232/artifacts/16055479844
- Artifact expiry: 2026-12-14T11:55:14Z.
- IPA is unsigned and requires signing before installation.

## Acceptance still required

- Install on a physical iPad and validate on mainland direct networks (Wi-Fi and, where possible, another carrier).
- Confirm image fallback behavior and review new preview host/error-code logs.
- Confirm details open immediately even if detail enrichment is unreachable.
- Confirm a genuine empty RequiredItems response differs from timeout/unavailable status.
- Do not claim the mainland connectivity problem is solved until these tests are performed.

## Physical iPad log evidence — 2026-12-07

User tested Supply Station item 3851660845 for AppID 2868840 and provided the following diagnostic output:

- Preview fallback returned requested=30, resolved=30 from Steam for the page; Supply Station fallback aggregation likewise reported requested=30, resolved=30.
- Loaded preview images in the supplied excerpt succeeded from images.steamusercontent.com; there were no preview failure entries in the supplied excerpt. This confirms the tested image path worked in that session, not that every image host/network is universally reachable.
- Steam Community item-page lookup timed out for 3851660845; prerequisite status was correctly recorded as unavailable. It must not be represented as an empty RequiredItems list.
- The user then proceeded with the Supply Station UGC download. Descriptor validation succeeded (8 endpoints; 5 usable HTTPS endpoints; 3 rejected). Manifest parsed as 4 files / 53 unique chunks.
- Storage preflight passed: available bytes 11,370,508,288; required including reserve 640,119,176; total output 51,624,132 bytes; largest file 51,610,624 bytes.
- All 53 chunks were decoded and integrity-checked. File assembly completed and the download logged savedFiles=4.

### Interpretation

This is a successful physical-device Supply Station UGC download, not just a CI probe. The tested device/network could reach the Supply Station descriptor and CDN path sufficiently to download the selected item. The observed remaining failure is Steam Community prerequisite metadata access. The log excerpt does not prove whether the Steam Community timeout was caused by DNS, TLS, packet loss, route quality, or a Steam-side response; the previous SteamDiagnosticLog.describe string was pasted with mojibake in the error description, so the exact low-level cause remains unknown.

### Diagnostic follow-up changes (feature branch, pending new CI)

- Stop writing the literal "No diagnostic events recorded yet." placeholder into the log file when Settings is opened.
- If an older build already wrote that marker, remove the leading marker on the next real log append.
- Show "暂无诊断日志" in Settings when no log file exists.
- Add exact per-request timeoutMs, maxRetries, elapsedMs, and verified/unavailable status to each RequiredItems lookup.
- Correct the generic Steam timeout message so it no longer claims that every request was retried. Supply Station prerequisite checks use an 8-second timeout and zero retries; Steam-source checks retain their existing timeout/retry policy.

## Diagnostic follow-up CI result — 2026-12-07

The diagnostic cleanup and RequiredItems request instrumentation are now CI-verified.

- Successful Actions run: #497 — https://github.com/SX103057/111111111111111/actions/runs/47817368699
- Tested application commit: 6ce16f8e98b43be2183835da035b617abfd8c04c
- iOS Release build: success.
- All 75 smoke tests: success, including the new tests for removing the stale empty-log placeholder.
- Local HTTP download progress/cancellation integration: success.
- Steam content directory, PICS, anonymous CM, STS2 authorization/browse, Minty RequiredItems, Supply Station catalog/detail/descriptor probes: success.
- Manual real Supply Station UGC transfer step: skipped (manual opt-in).
- New unsigned IPA artifact: 16059540778, 1,304,093 bytes; expires 2026-12-14T12:12:37Z.
- Artifact link: https://github.com/SX103057/111111111111111/actions/runs/47817368699/artifacts/16059540778
- IPA remains unsigned and must be signed before installation.

The workflow tested application commit 6ce16f8. Documentation-only commits after it do not alter application code and are excluded from the iOS workflow by paths-ignore.

## Raw Steam transport error diagnostics CI result — 2026-12-07

A further diagnostic refinement was added after inspecting the physical-device timeout log. The old custom SteamWorkshopClientError code (shown as code=7) replaced the original URLError, so the previous excerpt could not identify the underlying transport failure.

The Steam request retry wrapper now records, before converting the error:
- Requested host only (never the complete URL or query parameters)
- Raw URLError code
- Attempt number and total attempts
- Configured retry budget

Successful run:
- Actions run: https://github.com/SX103057/111111111111111/actions/runs/47817961942
- Tested application SHA: 32d3936b05e8108ee6e26b81b2b66ce800fa3729
- iOS Release build: success
- 75 smoke tests: success
- Local HTTP progress/cancellation integration: success
- Steam/STS2 and Supply Station public metadata probes: success
- Manual real Supply Station UGC transfer: skipped (manual opt-in)
- Unsigned IPA artifact: 16058397148, 1,303,895 bytes
- Artifact link: https://github.com/SX103057/111111111111111/actions/runs/47817961942/artifacts/16058397148
- Expiry: 2026-12-14T12:16:01Z
- IPA requires signing before installation.

The next physical-device check should run the RequiredItems check for PublishedFileID 3851660845 once, then export the diagnostics. Expected Supply Station request instrumentation includes timeoutMs=8000 and maxRetries=0, plus the raw URLSession error code if the request fails.


## Second physical iPad network check and bounded retry adjustment — 2026-12-07

User supplied a second real-device excerpt for Supply Station item PublishedFileID `3847749746` (AppID `2868840`).

### What the excerpt proves

- The root Steam Community RequiredItems request was configured with `timeoutMs=8000` and `maxRetries=0`.
- The transport log identified `host=steamcommunity.com`, raw `urlErrorCode=-1001` (URLSession timeout), `attempt=1/1`, and `retryBudget=0`.
- The request ended after `elapsedMs=8028`, consistent with the configured 8-second timeout. The prerequisite result was correctly marked unavailable, not empty.
- During the separate Supply Station download, `api.steampowered.com` also produced transient `-1001` transport timeouts at `attempt=1/2`, followed by the configured 2-second retry. The supplied excerpt does not show a second-attempt failure for those requests, while UGC chunk processing continued.
- Supply Station descriptor validation and manifest preparation succeeded: 89 manifest entries, 1,100 unique chunks. Storage preflight passed with 10,556,862,464 available bytes and 2,810,475,492 bytes required including reserve. The excerpt stops at chunk 61/1,100, so this particular download must not be described as completed.

### Code adjustment on the feature branch

The zero-retry policy for Supply Station RequiredItems was too aggressive for the observed transient Steam timeouts. Commit `92d0c344a75f52cc20e3bbc115a2713f85324e14` changes both the root lookup and nested dependency-page lookups to retain the 8-second per-attempt timeout but allow one retry after 2 seconds.

- Expected request diagnostic: `maxRetries=1`; a first transient timeout should show `attempt=1/2, retryBudget=1` and the 2-second retry message.
- A second timeout still returns unavailable; it is never interpreted as an empty RequiredItems block.
- Worst-case latency for a failed individual page lookup rises from about 8 seconds to about 18 seconds. This is an intentional tradeoff to recover from one transient timeout without returning to the previous 25-second-plus-retry policy.
- The data source remains Steam Community page metadata. No third-party proxy, unverified Supply Station dependency endpoint, or credential relay was introduced.

CI for application commit `92d0c344a75f52cc20e3bbc115a2713f85324e14` is running as Actions run #499:
https://github.com/SX103057/111111111111111/actions/runs/47820188296

The retry adjustment is not yet CI-verified or physically re-tested. Do not claim it fixes the Steam Community connectivity issue until CI succeeds and a physical-device test confirms either a successful retry or a correctly reported second failure.


## Persistent blank preview follow-up — 2026-12-07

The user clarified that Supply Station preview images remain entirely blank. Inspection of the current feature-branch implementation established:

- Catalog parsing currently recognizes the string fields `previewUrl` and `imageUrls` (HTTPS only). The model orders candidates as primary preview, additional provider image URLs, then the optional Steam display-only fallback.
- The SwiftUI preview component starts its own asynchronous URLSession load from that candidate list. It does not await the Steam fallback metadata lookup before trying provider image URLs. Therefore, Steam API timeouts alone do not explain why provider images remain blank.
- Existing preview logs only recorded per-candidate request failures and successful loads. They did not record the initial candidate count or explicitly record an empty candidate list. An empty/mismatched image-field parse could therefore leave a blank/placeholder view without a diagnostic that identifies the cause.
- The supplied 12:32–12:33 excerpt records Steam API/Community timeouts and the Steam preview fallback lookup failure, but contains no actual image-CDN request success/failure records. It cannot establish whether provider image hosts are unreachable or image URLs are absent/filtered during parsing.

Feature-branch diagnostic change:
- Commit `7778f271d04ff3f397a068232ebab5deaf62da91` adds explicit preview-load-start candidate count, a `no_image_candidates` result, and an `all candidates exhausted` result. It does not yet claim to fix image delivery.
- CI Run #500 was triggered for this commit and was still in progress at the time of this note: https://github.com/SX103057/111111111111111/actions/runs/47822733657
- Next physical iPad run should export diagnostics after opening the Supply Station catalog. Interpret the new logs as follows:
  - `candidateCount=0` / `no_image_candidates`: inspect the live API JSON schema and parser field mapping.
  - candidate count above zero followed by per-host `urlErrorCode` or HTTP errors: investigate CDN reachability, redirects, TLS, and response content.
  - `preview loaded` but still visually blank: investigate SwiftUI sizing/clipping/state rendering rather than network access.

CI Run #499 for the preceding RequiredItems retry adjustment succeeded: https://github.com/SX103057/111111111111111/actions/runs/47820188296. It does not validate the new preview diagnostics or prove the image issue fixed.

### Image candidate and rendering evidence — 2026-12-07 12:46–12:47 UTC

- User's latest iPad log records seven initial preview tasks with `candidateCount=0`, each correctly ending as `no_image_candidates`. These are catalog entries for which the Supply Station response supplied no accepted HTTPS preview URL at the moment of the first render.
- At 12:46:55, Steam fallback lookup and the follow-up preview resolution both reported `requested=30, resolved=30`. After that update, the view started candidate loads with `candidateCount=1`; multiple requests to `images.steamusercontent.com` succeeded and decoded to UIImage, with response sizes from 112,538 to 1,003,684 bytes. Further image loads also succeeded through 12:47:27.
- This proves that, for at least some visible entries in this session, the URLSession image transport and UIImage decoding succeeded. It does **not** prove that SwiftUI actually displayed those decoded images, nor that every catalog row received a fallback URL. Existing diagnostics omit PublishedFileID and cannot correlate an empty-candidate event with the later successful image event.
- Current code inspection: `SupplyStationPreviewImage` stores the decoded UIImage in local `@State` and uses `.task(id: urls.map(\.absoluteString))` to restart loading when candidate URLs change. `SupplyStationCatalogItem.previewURLs` combines Supply Station `previewURL`, `imageURLs`, then the display-only Steam fallback. The page fallback update maps the current catalog items and writes `steamPreviewURL`; therefore the observed empty-first / populated-later sequence is expected for items whose original response has no preview URL.
- The persistent user-visible blank symptom is not yet explained by this log alone. Next diagnostic change should correlate each image task with the item PublishedFileID and distinguish: (1) no candidates before fallback, (2) fallback candidate assigned, (3) request succeeded and UIImage decoded, and (4) view state/render lifecycle. Avoid increasing Steam retries: current logs show the image CDN succeeds, while Steam Community RequiredItems still independently times out with `-1001`.
- CI Run #500 succeeded for diagnostic commit `7778f271d04ff3f397a068232ebab5deaf62da91`: https://github.com/SX103057/111111111111111/actions/runs/47822733657. This validates build/tests, not physical UI rendering.
- Repository identity correction: the actual repository is `SX103057/111111111111111` (15 digits); the earlier 13-digit repository path returns 404. PR #2 remains Draft/Open/Unmerged; main remains untouched.

### Item-correlated image-state diagnostics — 2026-12-07

- Commit `4d81e9cd237f93fa2c2abd8b60edea81a2c7d465` updates `SupplyStationPreviewImage` diagnostics to include the exact PublishedFileID on candidate-start, no-candidate, request failure, successful decode, exhausted candidates, view appearance, and `@State image != nil` transitions.
- This is deliberately diagnostic rather than a speculative rendering rewrite: the previous logs showed successful network transfer and UIImage decoding, but could not identify which item or whether SwiftUI's local image state became non-nil for the same item.
- GitHub Actions Run #501 is running for this commit: https://github.com/SX103057/111111111111111/actions/runs/47824314065. Do not distribute this build until CI completes successfully.
- After CI, the next physical iPad log should show whether the blank row's PublishedFileID reaches `imagePresent=true`. If the state becomes true while the view remains blank, investigate SwiftUI layout/rendering; if it remains false, inspect the matching candidate/request/decode path.

### Steam CM structured Workshop dependencies — 2026-12-07

- Confirmed the key alternative to the timing-out `steamcommunity.com` HTML page: the existing anonymous Steam CM WebSocket client can call unified service method `PublishedFile.GetDetails#1` with `includechildren=true`. The protobuf request uses repeated fixed64 `publishedfileids` (field 1), `includechildren` (field 4); response details expose `num_children` (field 49) and repeated `children` (field 53), each containing a child PublishedFileID. Protocol schema references: SteamKit protobuf definition and PublishedFileDetails fields.
- Added request-body builder, response parser, child count consistency validation, child title enrichment, and a live probe. The implementation deliberately refuses to treat a response with neither a child count nor children as a verified empty list.
- Live CI Run #507 succeeded: https://github.com/SX103057/111111111111111/actions/runs/47825213264. Actual anonymous Steam CM results:
  - Minty Spire 2 `3737336234` → BaseLib `3737335127`.
  - BaseLib `3737335127` → verified empty dependency list.
  - User's previously timing-out item `3847749746` → RitsuLib `3747602295`.
- Integrated Steam CM as the preferred source in `SteamWorkshopClient.fetchRequiredItems`, retaining Steam Community HTML as fallback. The UI prerequisite flow now routes Supply Station catalog items through the shared check, and if an item-detail lookup did not already provide a verified list, it invokes the same CM-first lookup. If both sources fail, the state remains unavailable and is not treated as an empty list.
- Integration commits: `28aa6cef8c4dc48a14c1c3fc9c47e8f26e74e837` (CM-first source) and `8c98eef4f0f3961ef4a690ea8fe3ee54612cc2ba` (shared UI flow).
- CI Run #509 for the integrated flow is running: https://github.com/SX103057/111111111111111/actions/runs/47825670474. Do not distribute its IPA until it completes successfully. This is CI validation, not physical iPad acceptance.
- Image work is paused as user confirmed images are functioning. PR remains Draft/Open/Unmerged; main remains untouched.


### Integrated Steam CM prerequisite flow — CI #509 result (2026-12-07)

The integrated prerequisite flow has now passed CI.

- Actions run #509: https://github.com/SX103057/111111111111111/actions/runs/47825670474
- Tested application SHA: `8c98eef4f0f3961ef4a690ea8fe3ee54612cc2ba`.
- iOS Release build: success.
- All 76 smoke tests: passed, including `testSteamCMPublishedFileDetailsParser`, malformed-response rejection, and multi-level expansion.
- Local HTTP download progress/cancellation integration: passed.
- Live anonymous Steam CM dependency probe: `3737336234` → `3737335127`; BaseLib `3737335127` → verified empty; target `3847749746` → `3747602295` (RitsuLib).
- Live Minty RequiredItems probe: parsed one prerequisite, BaseLib `3737335127`; BaseLib RequiredItems parsed as count 0.
- The optional real Supply Station UGC file-transfer step was skipped (manual opt-in). This run does not claim a new live file transfer.
- Unsigned IPA artifact #16062063366, 1,319,073 bytes: https://github.com/SX103057/111111111111111/actions/runs/47825670474/artifacts/16062063366
- Artifact SHA-256: `7c30e5dc490e14de95ff689d4dde9a5e57af17eec8c1cbb17684651d65ad7d7b`.
- Artifact expires 2026-12-14T13:03:05Z. IPA is unsigned and must be signed before installation.

### Current prerequisite acceptance boundary

- CI and the live Steam CM probe verify that the server-side dependency lookup and parser work for the tested IDs. They do not prove the iPad app's UI progress/status presentation or that the prerequisite download is correctly chained into the selected Mod download on-device.
- Physical iPad acceptance is now the next step. For item `3847749746`, verify that the app visibly reports RitsuLib `3747602295`, shows progress while checking/downloading prerequisites, and clearly distinguishes prerequisite completion from the main Mod download.
- Repeat the same Mod download after RitsuLib is already present. The app should still show the prerequisite check result (for example, already present/skipped), rather than silently omitting the check.
- If the CM request and HTML fallback both fail, the UI must report the prerequisite state as unavailable/unverified, never “no prerequisites.”
- User confirmed image display is working; image investigation remains paused.
- PR #2 remains Draft/Open/Unmerged; `main` remains unchanged.


### Supply Station catalog instability and endpoint-isolated probes — 2026-12-07

CI Run #517 completed successfully for application commit `6ced812548759be4a62743d52e719238ec72ddfe`.

- Actions run #517: https://github.com/SX103057/111111111111111/actions/runs/47835839207
- iOS Release build: passed.
- All 76 smoke tests: passed.
- Local HTTP direct-download progress/cancellation integration: passed.
- The live Supply Station catalog probe reported `The request timed out.`
- The following descriptor probe reported `HTTP 502` while looking up its catalog sample. Important: the descriptor probe first called `fetchCatalog`; it never reached `/api/downloads/browser/descriptor`. Therefore this 502 is further evidence of catalog API instability, not an independently observed descriptor-route failure.
- The health page showed the core service and Steam upstream checks as healthy at its latest displayed check, but its listed core-process probe does not establish that each catalog/detail/descriptor route is healthy.
- Unsigned IPA artifact #16066083821 was created (1,328,587 bytes), expires 2026-12-14T14:04:02Z: https://github.com/SX103057/111111111111111/actions/runs/47835839207/artifacts/16066083821. It contains application commit `6ced812`; it does not contain the later CI-probe-only commit below.

### CI probe correction — pending verification

Commit `b8f28bbbd654fbb6da0019f06ed283d2970708ce` changes the live probes so each endpoint can be diagnosed independently:

- Catalog: `GET /api/workshop/mods`, AppID 2868840, page 1, pageSize 30, sort popular.
- Item detail: `GET /api/workshop/item`, fixed previously verified public item 3851660845. It no longer depends on a successful catalog response.
- Download descriptor: `GET /api/downloads/browser/descriptor`, fixed previously verified public item 3847749746. It no longer looks up the ID through the catalog first.

This is a test/diagnostic change, not a change to the app's request behavior. It is not yet CI-verified. The next run must report each route's own HTTP status or transport error before concluding whether the provider has a wider outage or only a catalog-route problem.

- PR #2 remains Draft/Open/Unmerged.
- `main` remains unchanged.


### Cat Station 1.0.6 APK reverse engineering and Workshop version selection — 2026-12-07

User supplied “猫站本地版 1.0.6内测.zip” (an APK package, not source). Findings from APK inspection and comparison with the public Sts2MobileLauncher source:

- The Android Web UI delegates download actions to the native Android layer; the web JavaScript is not itself the Workshop file downloader.
- The mod download engine has two paths: Steam file_url direct download, or Steam UGC Manifest/Chunk download through Steam CM/SteamPipe. The app also packages a separate whole-game SteamDepot downloader; that is not the Workshop mod downloader.
- The APK's native Supply Station descriptor client contains the base domain spire-api-v1.maokk.top; the web catalogue script has multiple API-domain fallbacks. The public upstream source inspected at commit 18d7db6fd766c8ae744e8cadcc095f917b1e76ac uses workshop.apricityx.top, which is also our iOS app's current Supply Station service. Treat these as different build/service configurations, not interchangeable endpoints.
- Identified catalogue/detail supplemental API routes include /item, /bundle, /gallery, /stats, /comments, /profiles, and translation. The inspected web layer delegates actual downloads to native code. No evidence found that Cat Station's metadata API itself is a new Workshop content-delivery source.
- Decision: do not switch our download path to Cat Station's API. A future optional read-only metadata adapter may be considered for supplementary images, creator profiles, comments, and statistics, subject to service terms/stability and clear provenance. Steam remains authoritative for PublishedFileID, file metadata, branch/Manifest identity, and download authorization. Cat API metadata must not silently overwrite Steam metadata or be presented as the file source.
- User requested that the previously observed Supply Station 502 be treated as temporary provider instability. No new app architecture or fallback was added solely because of that incident.

### Steam Workshop branch/Manifest resolution — implementation in progress

The first implementation is on feat/pics-workshop-depot-integrated only; PR #2 remains Draft/Open/Unmerged and main remains unchanged.

- Added PICS AppInfo parsing for the Workshop depot's real branch-to-current-Manifest map: depots/<workshopDepotID>/manifests/<branch>/gid.
- Added anonymous Steam CM PublishedFile.GetItemInfo#1 AuthorSnapshot retrieval and PublishedFile.GetChangeHistory#1 saved-snapshot retrieval, with response parsing based on the public upstream protobuf schema.
- Added a resolver that matches snapshot Manifest IDs against the PICS Workshop depot branch map. Steam game_branch_min / game_branch_max values are retained as the Mod's declared game-compatibility range for display only; they are never assumed to be actual Steam depot branch names.
- If no verified author/history candidate maps to a current Steam branch, the existing WebAPI hcontent_file Manifest remains available as an explicitly labelled public current-default fallback. It is not labelled as a verified author snapshot.
- Added a version-selection sheet showing branch, Manifest ID, source, compatibility range, and snapshot date. The selected steamBranch and steamManifestID are stored in the download task ledger; old task records decode with nil values and retain the legacy public behavior. The Steam manifest authorization request now receives the selected branch, the executor uses the selected Manifest on retries, and completion history records that selected Manifest.
- Task de-duplication is version-aware for SteamPipe tasks, so an active task for another branch/Manifest is not silently treated as the selected task.
- Relevant implementation commits: bd5eab32b92bcd07c1bf930fb6f0012134f609b5, b954e87a91905fac23bbac44966ccc3d79c91283, de0f1bdbe60335b921124420255d94ae429df896, 3ec42fef27d6f0bf1d107c69edd2c45a6f57933b, 22043845e5eb52947d47ccfd981fe62b91376963, 338e37b71053b156b159e5bf097188309ca8afb5, ae930e482b21050ef97fa544f25383db1d1307c8, 8c595b37687a82c101d39bcd6344cfe762818503, eaf73602140ebaf8cd59cfac908e01a4226129aa, e3e05f5c74f217ace0a68b04eba8e22a621aec06, and 9d2274f133acb1086bdd3045af5c8de4b4cd9028.
- Regression coverage includes PICS AppInfo branch mapping, GetItemInfo/GetChangeHistory request and response parsing, author-snapshot precedence, saved-history fallback, compatibility-range separation, unmatched snapshots, current-default fallback, and task persistence of a selected branch/Manifest.
- CI run #532 is currently building the feature branch head 9d2274f133acb1086bdd3045af5c8de4b4cd9028: https://github.com/SX103057/111111111111111/actions/runs/47855874367. Do not claim build/test success or distribute an IPA until this run completes successfully. CI is not physical iPad acceptance.
- No physical iPad test has yet verified the version picker, branch-authorized Manifest retrieval, or retry behavior.

### Steam account authentication decision

- The Cat Station Android implementation uses an in-app Steam username/password flow with Steam Guard and stores a Refresh Token. It is a useful protocol reference but does not meet our privacy preference; do not copy its credential-entry UI or collect passwords, Guard codes, browser cookies, or Steam session tokens.
- Steam OpenID can establish the user's Steam identity but does not itself prove STS2 ownership or authorize SteamPipe UGC content. The ownership-check publisher API requires a publisher-authorized Steamworks key; our app does not own STS2 and must not assume it can obtain one.
- Keep anonymous Steam CM/SteamPipe as the current path. Revisit account sign-in only after a supported official browser-based authorization path and a real end-to-end proof that it grants the required Workshop download entitlement. No Steam login UI or credential storage has been added.


### Corrections and results after Cat Station review — 2026-12-07

The earlier note above that calls Supply Station #517 a pending independent descriptor investigation is superseded by the isolated follow-up probes below. User explicitly asked that the intermittent 502 be treated as a temporary provider issue; do not redesign the downloader around that incident.

- CI #532 completed successfully: https://github.com/SX103057/111111111111111/actions/runs/47855874367
- Application commit in #532: 9d2274f133acb1086bdd3045af5c8de4b4cd9028; iOS Release build passed; 77 smoke tests passed; local HTTP progress/cancel integration passed.
- The independent Supply Station catalog probe succeeded (30 items). The independent descriptor probe for PublishedFileID 3847749746 succeeded and returned a UGC descriptor with Manifest/depot identity and 8 CDN endpoints. The earlier #517 502 did not reach the descriptor endpoint because the test first failed during catalog lookup.
- Anonymous Steam CM browse/AppInfo remained available, but the live STS2 Manifest authorization probe returned EResult 15 AccessDenied for all five eligible UGC samples. This is an explicit authorization result, not evidence of a transport outage. The app must never bypass it with an unauthenticated CDN request.
- The optional real Supply Station UGC file-transfer probe in #532 was skipped; CI success does not equal a new live full-file download.
- User asked to treat #517's 502 as temporary. No special source fallback or architecture change was added solely due to that transient error.

### Steam Workshop branch/Manifest resolution — implemented, awaiting newest CI

- The version selector is now wired to the real Steam download task: it resolves AuthorSnapshot first, uses saved change history only if there are no author snapshots, maps snapshot Manifest IDs against PICS AppInfo's current Workshop Depot branch table, and separately labels the author's game compatibility range.
- hcontent_file remains an explicit public current-default fallback when no verified snapshot candidate is available. It is not represented as a matched snapshot.
- The selected branch and Manifest ID are persisted into the task ledger, used for the actual GetManifestRequestCode call and retry, and written into completion history. Queue de-duplication treats different branch/Manifest selections as different SteamPipe tasks.
- CI #532 validated the then-current branch/Manifest resolver with 77 smoke tests. It did not include the subsequent QR authentication work and did not physically test the version selector on iPad.

### Steam QR sign-in — privacy-first implementation on feature branch

The user agreed that Steam authentication and Cat Station API integration could be considered, and left the trade-offs to the assistant.

Decision:
- Use the official Steam Mobile QR confirmation flow, not Cat Station's in-app password/Steam Guard entry flow.
- Never collect Steam passwords, Steam Guard codes, browser cookies, steamLoginSecure, or session cookies in this app.
- The QR challenge is rendered locally with CoreImage. The challenge URL is validated as HTTPS on recognized Steam domains before a QR is rendered. Steam can rotate the challenge URL; the UI updates the QR when a new URL is returned.
- The BeginAuthSessionViaQR and PollAuthSessionStatus requests use Steam's non-authenticated CM service message (EMsg 9804, ServiceMethodCallFromClientNonAuthed); this is not an anonymous Steam game-content session.
- After the user confirms on Steam Mobile, the returned Refresh Token is used as CMsgClientLogon.access_token, matching the SteamKit QR sample. The code first verifies an authenticated CM logon and obtains SteamID64 before publishing the account session to the app.
- The user is not automatically sent to QR login. They must explicitly tap Settings → Steam account → “Use official Steam QR login”.
- By default the Refresh Token is held in memory only. “Remember on this device” is opt-in and stores the account name, SteamID64, and Refresh Token in iOS Keychain with kSecAttrAccessibleWhenUnlockedThisDeviceOnly. The app exposes a local clear/logout action; it does not claim to revoke the Steam token on Valve's servers.
- When a session exists, Steam CM manifest authorization, CDN auth-token requests, and depot key requests use that account session. Without a session, the previous anonymous path continues. Steam's authorization result remains decisive; EResult 15 must stop the download and must not trigger an unauthenticated fallback.
- The login UI clarifies that signing in does not prove STS2 ownership and does not guarantee authorization for every Workshop item. The Steam manifest authorization check is performed per requested content.
- Request/response bodies and token values are not logged. Existing diagnostic redaction includes refresh/access tokens. Keychain persistence failures do not publish a half-saved account session; sign-out reports Keychain deletion failure rather than claiming success.

Protocol references checked:
- SteamKit QR sample: SteamAuthentication.cs, QrAuthSession.cs, AuthSession.cs, and Samples/001_AuthenticationWithQrCode/Program.cs.
- QR Begin request fields: device_details (field 3) and website_id (field 4); device details carry friendly name, platform and OS. The implementation now matches this shape rather than redundantly filling top-level legacy fields.
- Poll response fields: new_client_id (1), new_challenge_url (2), refresh_token (3), access_token (4), account_name (6). The implementation updates client ID and challenge URL, and uses the Refresh Token for CM login as the SteamKit example does.
- First token-based ClientLogon uses SteamKit's zero-account/zero-instance Individual SteamID placeholder until Steam returns the real SteamID in LogonResponse. The implementation was corrected to match the reference.
- EMsg ServiceMethodCallFromClientNonAuthed is 9804, confirmed in SteamKit's generated EMsg enum.

Implementation commits for QR auth, session handling and UI include:
fffd45da900085a7bf871c074d4b813ce7a0822d,
fc6ed4fc934d92dd928a5efbfc962037d9d27a6d,
013b365b947e398fbb065c86a0109490055a6f42,
f86197bc2e55ec08c484b195679bc19380982ef9,
f4b2573632f8753cdc4f7b2577113009e128bc03,
7848c4a4c3d1559c2c731f79a2aabc29de6172bd,
97b23d70505d7defc146f6ea44091512a1cc1680,
546ef2ca28bb5a23c0ca736dbf4ef2d9d9c433c5,
32e43fa318414cd6ebd03e18c27f28a2b1b462b0,
2c55592e79be84cda60ddb2670c0ce67518af3cf,
894d60ac752557eb6890505117ea4e9be803382c,
57a4a0eec91db92ff7f5807083c9195cb4040da6,
5c7158a24661d9bfed7e581b348a063c62019c4d,
22936486426ab3c540e83b7fff9d77a7eb18200e,
a63f8f9c686d067320680b8c48fbd98c18904732,
3d78df29cec99fa9d669bddc08ec11466aa02671.

- The QR protocol smoke test was added as test #78. The latest feature branch head before this documentation-only commit is 3d78df29cec99fa9d669bddc08ec11466aa02671; CI Run #550 is queued: https://github.com/SX103057/111111111111111/actions/runs/47861711987.
- Do not claim QR login works end-to-end or distribute a new QR-enabled IPA until the newest CI build/test run passes. No real user QR login or physical iPad scan has been performed. CI protocol fixtures cannot prove the live Steam auth endpoints will accept the login transaction.
- Keep PR #2 Draft/Open/Unmerged; main remains unchanged.

### Cat Station API integration decision

- Do not integrate Cat Station API as a Workshop file source. The APK's actual download action is delegated to the native downloader; the catalogue API only enriches listing/detail metadata and does not establish file authenticity or entitlement.
- A future read-only metadata adapter for preview images, creator profile, comments, or statistics can be assessed separately. It must remain optional, identify its source and timestamp, and never overwrite Steam PublishedFileID, file URL/UGC Manifest, branch match, or download-source provenance.
- No Cat Station API code or new third-party service dependency has been added to this feature branch.

## Priority pivot — prerequisite checks and Supply Station previews (2026-12-07)

The user has asked to pause the broader Steam QR/Cat Station/integrity-audit work without discarding it, and return first to two iPad-reported issues: blank Supply Station preview images and slow/unavailable Steam RequiredItems checks.

### Diagnosis from the latest device log

- At 2026-12-07 16:31:30Z, 16 Supply Station rows appeared with zero preview candidates. At 16:31:32Z, a one-item Steam preview fallback for PublishedFileID `3847749746` succeeded from `images.steamusercontent.com`. This confirms the image request/decode path can work, but the page's fallback must handle partial API results instead of treating any nonempty response as complete.
- In the previous page-level fallback code, Steam CM was queried only when the Steam Web API returned zero previews. If the API returned a partial dictionary, all remaining IDs were left blank. Detail sheets also had no Steam CM fallback when the single-item Web API lookup failed.
- RequiredItems logs showed URLSession `-1001` timeouts, which correctly resulted in an unavailable/unverified prerequisite result—not a verified empty list. The logged 8-second Supply Station timeout only applied to the Steam Community HTML request; the preferred Steam CM path used an independent 15-second timeout across multiple server candidates. This explains why the real elapsed time could substantially exceed the displayed/configured HTML timeout.
- On the later 16:33:45Z excerpt the CM directory returned HTTP 200 and 23 endpoints; the excerpt ends at candidate 1 connecting, so it does not establish whether that CM request succeeded.

### Changes made in this pivot

- Page-level preview fallback now asks Steam CM only for IDs still missing after the Steam Web API response, then merges CM results without replacing API results or accepting unrequested IDs.
- Supply Station detail preview lookup now tries Steam CM if the Steam Web API returns no preview or fails.
- Added a smoke test for partial preview-result merging, priority preservation, and rejecting unrequested IDs.
- RequiredItems lookup now gives the entire Steam CM attempt a cancellation-aware total deadline (capped at 15 seconds); the existing HTML fallback still has its own request timeout/retry policy. Supply Station root and nested checks now use a 15-second HTML timeout instead of 8 seconds.
- Fixed the compile error found in Run #550: an out-of-scope `nonAuthenticated` argument had accidentally been passed to the PICS AppInfo buffer helper. PICS continues to use its existing anonymous CM logon path.

### Acceptance still required

- CI must build the exact updated head and pass all smoke tests.
- On the iPad, verify several Supply Station items across one catalog page, including a partial Steam Web API response and a CM fallback case; inspect per-ID candidate count and successful image render.
- Re-test a known STS2 mod with RequiredItems (preferably Minty / BaseLib chain) and confirm that a positive dependency list, a verified empty list, and an unavailable result remain distinctly represented. A timeout must never be labeled as “no prerequisites.”
- Steam QR authentication, Cat Station metadata integration, and the Steam-vs-Supply-Station content-integrity audit remain preserved as pending work; do not merge PR #2 or alter `main`.

### Follow-up after Run #551 — compile fix and immediate partial image rendering

- Run #551 for commit `10a24f987e92eb49c6321b54eb7e680b4ff5e703` failed in the iOS app build, so its smoke tests did not run. The failure was in the Steam account settings UI: an `if let signedInSteamAccount` immutable local binding shadowed the `@State` property, and the sign-out action attempted to assign nil to that local constant.
- The settings view now binds the displayed value as `currentAccount` and explicitly clears `self.signedInSteamAccount` after Keychain clearing succeeds.
- Catalog preview enrichment now applies any Web API preview URLs to the matching rows immediately, before waiting for the CM fallback. Steam CM is queried only for still-missing IDs. Any CM results are then merged without replacing API results or changing Supply Station metadata.
- Steam CM preview requests now use the same cancellation-aware total-deadline helper as RequiredItems requests, with a 12-second default ceiling, so display-only fallback cannot hang indefinitely across multiple CM hosts.
- The detail sheet's Steam CM preview fallback also uses this bounded helper.
- These changes still require a successful CI run and physical iPad acceptance; they do not yet prove that every item exposes a public Steam preview or that all image hosts are reachable from the user's network.

### RequiredItems end-to-end deadline correction

- A second timing review identified that the preceding commit bounded the Steam CM phase but left the Steam Community fallback outside that phase's deadline. With the HTML request retry, worst-case total lookup time could still be much longer than intended.
- `fetchRequiredItems` now wraps the complete sequence (Steam CM first, then Steam Community HTML fallback) in one cancellation-aware total deadline.
- The CM phase receives at most 40% of the total budget, capped at 12 seconds, leaving time for the HTML fallback. Supply Station parent and nested dependency lookups use a 25-second total budget; Steam-source lookups use 35 seconds. The HTML per-attempt timeouts and one configured retry remain bounded by the outer deadline.
- When the overall deadline expires, the result is unavailable/unverified (`nil`), never a verified empty list. Logs include total budget and elapsed time.

### CI Run #553 — QR protocol smoke-test assertion correction

- Run #553 retry attempt 2 successfully compiled the iOS Release application, then failed in the smoke-test executable at `testSteamQRCodeAuthenticationProtocol`, before later tests could run.
- The failing assertion compared the protobuf-decoded negative iOS EOSType int32 as a 32-bit unsigned integer. The production `fieldInt32` encoder correctly sign-extends negative int32 values to the protobuf varint representation; the assertion was comparing it using the wrong integer width/sign.
- The test now truncates the decoded varint back to `Int32` and compares that signed value to `iosUnknownOSType`. The production QR request encoding is unchanged.
- This run did not execute all smoke tests, live probes, or IPA packaging because the smoke-test process stopped at that assertion. A fresh run is required after the test correction.

### CI Run #554 — Manifest AccessDenied wording assertion

- Run #554 for commit `c5c864f40b4136401df3b8f99086982a3211150b` completed with failure. The iOS Release build passed, and `testSteamQRCodeAuthenticationProtocol` passed after the signed-int32 assertion correction.
- The smoke-test executable then stopped in `testManifestAccessDeniedMessage` at the old wording assertion. The test still required phrases from an earlier user-facing message (`访问授权限制` and `暂不可通过匿名 SteamPipe 下载`), while the current production message correctly explains that Steam rejected the current session, that this is not a network/parsing error, that no unauthorized CDN fallback will be attempted, and that a Steam account with the relevant game access may retry.
- The correction updates only the smoke-test expectations to cover the current user-facing semantics. It does not change runtime authorization handling or weaken the rule against unauthorized CDN fallback.
- Because the smoke-test process stopped here, direct-download progress/cancellation tests, live Steam/Supply Station probes, and unsigned IPA packaging were skipped in this run. A fresh CI run is required to validate the remaining stages.
