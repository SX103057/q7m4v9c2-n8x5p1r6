# Project Context Addendum — 2026-12-08 (HK-first CM and continuity)

This addendum records decisions and verified state that should survive a conversation handoff. It supplements, and does not replace, the existing project context.

## Working preferences and research scope

- The user authorizes the assistant to make reasonable independent project-continuity decisions: preserve important findings, decisions, risks, and next steps proactively instead of waiting for the user to explicitly ask each time.
- “Cat Station” / “猫站” means the combined research subject, not only its GitHub repository. It includes the Cat Station APK the user previously supplied for reverse engineering, the GitHub repository `MiaoNest/maozhan-local-updates`, and other implementations only when their relationship can be established.
- Keep APK behavior separate from GitHub script behavior. Never assume the APK uses the same APIs, download path, or descriptor logic as the public repository unless the APK itself or runtime evidence confirms it.
- The user explicitly chose app-internal networking only. Do not propose or implement VPN, proxy, transparent proxy, relay/broker, or a remote token-forwarding service. Steam account sessions and Steam-issued credentials stay in the app; no third party should receive the user's Refresh Token or CDN authorization values.

## Steam CM route selection — HK is now the default first choice

- Device logs supplied on 2026-12-08 show the Tokyo CM endpoint `cmp1-tyo3.steamserver.net:443` timing out at about four seconds, followed by successful WSS handshake/logon and Workshop metadata request through `cmp2-hkg1.steamserver.net:443`.
- The HK endpoint then became the app's sticky successful endpoint and subsequent prerequisite queries were faster (about 1–2.5 seconds in the supplied samples).
- Code changes now move one Hong Kong endpoint to the front of the Steam directory's interleaved WebSocket candidate list. The remaining candidates preserve their original relative order. If the directory has no HK endpoint, original Steam directory order is retained.
- If the CM directory itself is unavailable, fallback order is now `cmp2-hkg1.steamserver.net:443` followed by `cmp2-tyo3.steamserver.net:443`. This is a preference, not a hard lock: alternate endpoints remain available.
- The app-run affinity cache still takes precedence after a successful endpoint is recorded; on failure the matching sticky endpoint is cleared.

## 2026-12-08 code changes and CI diagnosis

Current application-code commit: `611526c643e622a30879f80ef71d1f6ff37ae7f4`.

- `df06a91cd6b461017923b6a170c7dd9546483648`: corrected the Swift argument ordering in the Manifest fetch call; explicitly made `SteamCDNServer` conform to `Sendable`.
- `2f6e3fd18e1e0d8c4efa307780710656feeab4d9`: made Hong Kong the initial CM candidate while preserving automatic fallback.
- `611526c643e622a30879f80ef71d1f6ff37ae7f4`: added smoke tests for HK-first ordering and no-HK fallback behavior.
- Actions Run #568 attempt 2 failed in Xcode compilation with the exact compiler error: `SteamContentDirectoryClient.swift:841:13: error: argument 'cdnAuthTokenProvider' must precede argument 'serverList'`. This was a real source-code argument-order error, not a general GitHub Actions outage. The error is fixed in `df06a91`.
- Run #571 (ID `48101110589`) is the validation run for the current code commit `611526c...`; it was observed in progress at 2026-12-08T16:03:44Z UTC. Do not call it successful until its result and artifact are inspected.
- PR #2 remains Draft/Open/Unmerged. The base branch `main` has not been modified and must not be changed or merged without explicit user approval.

## Outstanding acceptance

- Once Run #571 succeeds, verify the unsigned IPA artifact belongs to the latest tested application-code commit; the older Run #566 artifact does not contain the current changes.
- On the physical iPad, test: (1) prerequisite queries now try HK first and fall back normally; (2) the Pinyin/IME first-character fix; and (3) actual SteamPipe CDN download using the app's own Steam account session where available.
- Maintain the HTTPS-only rule for Manifest Request Codes and CDN Auth Tokens. No global ATS relaxation and no authenticated HTTP CDN fallback.
- CI's anonymous `EResult=15` probe is not proof that a logged-in Steam session is denied; only test the authenticated route using the user's locally stored app session. Respect Steam's authorization decisions if the signed-in account is still denied.

## CI result — Run #571 succeeded

- GitHub Actions Run #571: `48101110589`, URL https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/48101110589.
- Result: `success`, completed 2026-12-08T16:07:40Z UTC, tested application-code SHA `611526c643e622a30879f80ef71d1f6ff37ae7f4`. The branch head subsequently advanced to `ee64a86...` only to add this documentation; no application source changed after the tested SHA.
- Generic iOS Release build succeeded.
- All 79 smoke tests passed, including the newly added HK-first and no-HK fallback assertions.
- Local HTTP direct-download progress, cancellation, status, response-size and bounded-response integration tests passed.
- Steam directory/PICS and anonymous CM probes completed. Public STS2 Workshop browse/sort probes succeeded (9/9 sort modes, 8 distinct top-10 orders).
- Live Steam CM RequiredItems probes confirmed Minty `3737336234` → BaseLib `3737335127`, with BaseLib RequiredItems empty; target `3847749746` resolved RitsuLib `3747602295`.
- Anonymous Manifest Request Code authorization sample: 5 eligible items, 0 granted, 5 AccessDenied (`EResult=15`). This is an anonymous runner probe only. It does not establish whether an authenticated Steam account session in the app can download the same item; test that separately using the locally stored Steam session and respect Steam's response.
- Supply Station catalog probe returned 30 items and totalCount 6633. Detail for `3851660845` matched identity and had no preview image in that response. Descriptor for `3847749746` matched identity and exposed UGC manifest/depot information; no direct URL.
- Manual real Supply Station UGC transfer remained skipped. No real SteamPipe file transfer was validated by this run.
- New unsigned IPA artifact: ID `16185608096`, size 1,517,614 bytes, artifact ZIP SHA-256 `150b1c9e068a75ead41942a7d5a02e59c02150ba4b8078cf047276f2ceed8670`, expires 2026-12-15T16:07:31Z. Download URL: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/48101110589/artifacts/16185608096. It is unsigned and must be signed before iPad installation.
- Physical iPad acceptance remains outstanding: verify Hong Kong is actually selected first on the user's Steam CM directory, confirm automatic fallback, test Chinese Pinyin composition, and verify real authenticated SteamPipe download. CI-runner endpoint ordering is not a substitute for the user's network/device result.


## Adaptive Steam CM endpoint selection — 2026-12-08

The user reviewed physical-device logs from 16:46–16:48 UTC and correctly questioned whether a fixed Hong Kong first-choice is robust.

### Evidence in the user's logs

- Steam directory returned 22–26 WebSocket endpoints across two regions. The code explicitly logged `initialPreference=Hong Kong`.
- `cmp2-hkg1.steamserver.net:443` completed WebSocket handshake, anonymous logon and `PublishedFile.QueryFiles#1`; the search returned 30 items and a next cursor in about one second. A later reuse of the same node also succeeded.
- `PublishedFile.GetDetails#1` through CM completed successfully for `3851660845`; the prerequisite check verified `RequiredItems count=0` in about 1.36 seconds.
- Separate `steamcommunity.com` item-page requests timed out for `3851660845` and `3847749746`. The Steam Details API itself returned HTTP 200 for both. These are separate network paths; the logs do not establish that Hong Kong is the fastest CM region, only that this HKG endpoint was working at that time.
- Device transport metrics recorded `proxyConnection=false`.

### Code change: replace regional preference with measured service latency

- Removed the fixed Hong Kong priority from CM directory ordering. Candidate endpoints now retain Steam's interleaved data-centre order.
- On a cold or stale selection, the app races up to three secure-port CM candidates using the actual read-only Steam service request. The winner is the first candidate to complete TLS, WebSocket, anonymous logon, and a valid Steam service response.
- This deliberately measures end-to-end usable service latency rather than ICMP ping or TCP connect time alone.
- Cache the measured winner for up to 180 seconds to avoid opening three sockets for each subsequent metadata request. After expiry, a new request compares current candidates again. A failed cached endpoint is cleared and the candidates are re-compared.
- The code does not send account credentials or Steam-issued secrets during this public anonymous metadata race. It is not a proxy, relay, or external token broker.
- Added smoke coverage for preserving the interleaved directory order and using alternate ports only when there are too few secure candidates.
- App source change: `f203b96c42c070c232a7dfda36da2e05a2f0ea93` (plus following detail-path changes below).

### Code change: do not block item detail display on Steam Community HTML

- `SteamWorkshopClient.fetchDetails` previously called `fetchWorkshopPageMetadata` synchronously after `GetPublishedFileDetails`, which caused an otherwise successful detail lookup to wait for an unreachable Community HTML page.
- The user's logs show exactly this pattern: Steam Details API HTTP 200, followed by `steamcommunity.com` timeout/retry, and only then `Steam detail lookup succeeded`.
- The mandatory Community page enrichment was removed from the normal detail-open path. The item summary now uses Steam Details API description and the already-available browse summary.
- `SteamWorkshopItemDetails.requiredItems` is left unavailable at detail-open time; the detail UI says the prerequisite list will be checked before download.
- The existing prerequisite flow still queries Steam CM `PublishedFile.GetDetails#1` first. Steam Community HTML remains only a fallback if CM cannot verify the list. Unavailable remains distinct from a verified empty list.
- This means Community HTML failure should no longer delay opening a normal item detail sheet; prerequisite checking may still use the HTML fallback only when CM fails.

### CI state at handoff

- The first adaptive-selection build (Run #580, ID `48111631594`) failed on a Swift optional type-inference error at `SteamCMAnonymousClient.swift:1273`. This is a code error from the new task-group return annotation, not a Steam service failure.
- Fixed with explicit optional task-group return type in commit `f203b96c42c070c232a7dfda36da2e05a2f0ea93`.
- Further details-path changes followed in commits `8e0e0b859b5c030bfedb29dbbac49be9aee96dd2` and `7834ff94052af44b500169169ac6ceb9aa230cf7`.
- Current Actions Run #581: ID `48112111489`, pending at the last check, for head SHA `7834ff94052af44b500169169ac6ceb9aa230cf7`. Do not call this revision build-verified or distribute its IPA until this run passes.
- PR #2 remains Draft/Open/Unmerged. Base `main` remains `f01900b5d8be74e34fc3ac2f611a430ef0d77e97`. Do not merge or modify `main` without explicit user approval.


## Follow-up device logs — 2026-12-08 17:14–17:16 UTC

- User's new preview log confirms the catalog initially renders seven rows with zero candidates, then Steam Web API enrichment resolves 30/30 preview URLs about one second later. Five listed rows definitely downloaded and decoded images from `images.steamusercontent.com` (207,526–1,003,684 bytes); five also emitted `imagePresent=true`. `3847749746` logged a successful decode/assignment but no corresponding `onChange(image != nil)` event in the supplied excerpt. `3849695745` had no success/failure line in the excerpt. Do not claim all rows rendered; the evidence narrows the remaining issue to per-row view lifecycle/state observation after asynchronous enrichment, while the CDN path itself worked.
- The same log still contains the pre-adaptive route markers `initialPreference=Hong Kong`, `trying last successful endpoint first`, and the old `steamcommunity.com` detail-page timeout. These are not emitted by the new source in commit `7834ff94052af44b500169169ac6ceb9aa230cf7`; therefore the supplied device run was using an older app build and cannot validate adaptive selection or the detail-open latency change.
- CI Run #581 (ID `48112111489`) succeeded for app source SHA `7834ff94052af44b500169169ac6ceb9aa230cf7`: iOS Release build passed, 80 smoke tests passed, and the live Supply Station descriptor probe validated item `3847749746`. The manual real UGC transfer remained skipped. Unsigned IPA artifact `16193000821` (1,534,366 bytes; ZIP SHA-256 `db840486f5cc96475d1479b6cae88802853acf0d5be28f1e77267d3980b838e5`) is at https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/48112111489/artifacts/16193000821 and expires 2026-12-15T17:06:18Z.
- Added extra `SupplyStationPreviewImage` lifecycle diagnostics in commit `619f2a6a480776cb3518adfd7936f8e8a0562de6`: after decode it records whether the local `@State` assignment is visible, and logs `onDisappear` with `imagePresent`, `isLoading`, and candidate count. This distinguishes a decoded image whose row disappears/recreates from an image state that remains present but is not rendered.
- CI Run #582 (ID `48118042779`) for `619f2a6...` was in progress at the last check; it had reached `Build for generic iOS device`. Do not distribute the diagnostic build until the run succeeds and its IPA artifact is confirmed.
- PR #2 remains Draft/Open/Unmerged; `main` remains `f01900b5d8be74e34fc3ac2f611a430ef0d77e97` and is untouched.


## Latest device log and diagnostic build — 2026-12-08 17:50 UTC

- The user supplied another device log. The visible seven Supply Station items all ultimately loaded valid images from `images.steamusercontent.com`; the log shows `imagePresent=true` for all seven: `3851660845`, `3849197309`, `3850255698`, `3847749746`, `3847215646`, `3849695745`, and `3851812626`. The two latter items appeared again after preview URL enrichment, then loaded successfully. For this sample, no unresolved image failure remains; this is consistent with lazy row/view reappearance after the asynchronous URL update. Do not assume every one of the 30 off-screen entries rendered, but all seven listed/visible entries did.
- The user's same log still contains old CM markers `initialPreference=Hong Kong`, `trying last successful endpoint first`, and old serial candidate logs; it also still shows `steamcommunity.com` detail page timeouts. Current branch source no longer emits these markers: it logs `selection=measured-parallel-service-response`, `fixedRegionPreference=false`, parallel candidate attempts, and a measured winner. Current `SteamWorkshopClient.fetchDetails` no longer invokes the Community HTML metadata request while opening details. Therefore the 17:50 device log did not come from the latest diagnostic IPA (Run #582); do not use it to judge those source changes.
- Run #582 (ID `48118042779`) succeeded for diagnostic app source SHA `619f2a6a480776cb3518adfd7936f8e8a0562de6`: iOS Release build succeeded and all 80 smoke tests passed. The optional manual real Supply Station UGC transfer step was skipped; the run is not a new real transfer validation.
- Latest diagnostic unsigned IPA artifact `16194835575`, 1,534,476 bytes, ZIP SHA-256 `b039aa349d3524cb1e71a0094641b79bf7be6d2f9dfc2107c36ac45a86314dac`, expires 2026-12-15T17:29:33Z. Download: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/48118042779/artifacts/16194835575. This IPA includes `imageStateAssigned` and `onDisappear` diagnostics, adaptive CM endpoint selection, and the non-blocking detail-open path. It is unsigned and must be signed before installation.
- After the user installs this exact Run #582 IPA, the CM log must include `selection=measured-parallel-service-response` and `CM Workshop metadata probe winner`; the old `initialPreference=Hong Kong` marker must be absent. Opening a Steam Workshop detail should no longer trigger `steamcommunity.com` HTML metadata requests. If preview issues recur, the added `imageStateAssigned` and `Supply Station preview view disappeared` events will distinguish local state assignment from row/view lifecycle.
- PR #2 remains Draft/Open/Unmerged. `main` remains `f01900b5d8be74e34fc3ac2f611a430ef0d77e97` and must not be changed or merged without explicit user authorization.


## CM cached-endpoint latency and transport-message correction — 2026-12-09

- Physical iPad logs after the adaptive CM change show the selected endpoint cmp2-hkg1.steamserver.net:443 consistently returning public Workshop metadata in approximately 0.77–0.96 seconds.
- The same logs show api.steampowered.com directory requests timing out at the 3-second directory budget before each otherwise successful cached-endpoint reuse. The cached winner was effective, but the code still paid the directory timeout on every metadata operation.
- Updated performWorkshopMetadataServiceMethod to try a fresh measured endpoint first. It now requests the Steam CM directory only on cold start, after the 180-second affinity expires, or after the cached service request fails. On a cache miss/failure it retains the existing directory-driven parallel service-response race and emergency fallback candidates.
- Corrected SteamWorkshopClientError.networkTimeout / networkUnavailable copy: Steam Web API timeouts must not be mislabeled as Steam Community timeouts, and the unavailable message no longer suggests a VPN. The prerequisite warning remains explicit: a timeout is unverified, never an empty dependency list.
- Added a smoke test for the transport error descriptions. CI for this revision is pending; no new physical-device acceptance is claimed yet.
- Run #583 was verified successful for app commit 45b5ba5c14b6d14fcf22404615eae7323e12dc1f: 80 smoke tests passed; unsigned IPA artifact 16198137606 (SHA-256 f8d69470ce1e1578329421caaf900e976a7026d8e4748d7d3126d7ca5d6e060f, expires 2026-12-15T18:23:12Z). The supplied 18:25–18:28 device logs show CM and image success, but do not include the auto-load trigger marker, so they do not independently prove first-entry auto-load.
- PR #2 remains Draft/Open/Unmerged; main remains unchanged.


## Supply Station preview fallback deduplication and CM-first routing — 2026-12-09

- Device logs showed that Steam CM preview lookup returned 30/30 items and visible images decoded/rendered successfully, while the nonessential api.steampowered.com preview request repeatedly timed out.
- Source review found a refresh-level duplication cause: every successful Supply Station catalog refresh replaced catalog items with fresh model values, discarding previously attached display-only steamPreviewURL values; the next refresh then looked up all 30 previews again.
- Added SupplyStationCatalogItem.preservingSteamPreviewURLs(in:from:) and steamPreviewFallbackIDs(for:). A refresh now retains a previously resolved Steam display fallback by PublishedFileID and requests only missing IDs.
- Reordered preview fallback: anonymous Steam CM is now primary with a 12-second total bound; Steam Web API is called only for IDs CM did not return. This preserves API as an independent fallback while avoiding its observed timeout on the tested network when CM already succeeds.
- Added a per-ContentView in-flight key over AppID/page/sort/PublishedFileIDs. Repeated catalog refreshes for the same unresolved batch share the existing lookup instead of opening another CM/API sequence. Diagnostics identify cached skips and duplicate in-flight skips.
- Extended the existing catalog smoke test to prove that Steam fallback URLs survive refresh and that cached items are excluded from a new fallback lookup. Full CI is required before installation; no new device acceptance is claimed.
- Run #586 for the earlier CM-cache-first / transport-message changes was cancelled before any job steps ran and produced no artifact. This is not a compile failure; the current CI must validate the complete combined change.
- PR #2 remains Draft/Open/Unmerged; main remains unchanged.


### Final preview deduplication key / CI checkpoint — 2026-12-09

- The preview in-flight key includes AppID, page, sort, search query, and the exact ordered missing PublishedFileID batch. Including the query prevents a pending lookup for an older search from suppressing a lookup for a new search that happens to return the same IDs.
- Corrected the Swift key-path in the cached-preview ID helper and rechecked the final source. The current app-code head is b59ef014fe9a7c1efb0916fc1037ac7562189905.
- GitHub Actions Run #591 (ID 48319802585) was created for the combined revision and remains queued at the latest check. No build result or IPA is available yet. Do not install an older artifact as if it contained the CM-first preview and deduplication changes.
- PR #2 remains Draft/Open/Unmerged; main remains f01900b5d8be74e34fc3ac2f611a430ef0d77e97.