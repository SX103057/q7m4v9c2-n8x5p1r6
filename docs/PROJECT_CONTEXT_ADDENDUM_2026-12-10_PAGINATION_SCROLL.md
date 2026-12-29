# 2026-12-10 — Pagination scroll anchor lifetime correction

## Device report

The user tested the previous async pagination change and reports that pagination still does not visibly return to the top. Their 2026-12-10 09:20–09:21 UTC logs show Steam CM page requests for pages 2, 3 and 4 completing successfully (30 items each, roughly 1.0–1.2 seconds), followed by the old diagnostic line claiming that the list had scrolled. That log only proved the call site ran; it did not prove the visible scroll offset changed.

The same log excerpt shows the image path succeeding: Steam previews downloaded from `images.steamusercontent.com`, and Supply Station fallback enrichment through Steam CM resolved 30/30 preview URLs on the sampled pages. These are separate from the scroll defect. `NSURLError -999` on parallel CM candidates is consistent with cancellation of losing candidates after a winner returned; it is not a page-request failure.

## Source-level diagnosis

The results-header scroll ID was attached to a Text inside the inner results `LazyVStack`. The entire discovery page was also hosted in an outer `LazyVStack`. When the user is near the page controls, SwiftUI can recycle off-screen lazy children. The scroll proxy can therefore be called while the target header is no longer mounted. `Task.yield()` cannot fix a target that has been recycled.

## Code change

- Change the outer discovery section container to a regular `VStack`, keeping the few section headers and their identity anchors alive.
- Change the Steam results section container to a regular `VStack`.
- Keep the 30 result rows inside their own nested `LazyVStack` so preview rows are still created on demand.
- Attach `steam-workshop-results-top` to the stable result-header HStack, not to its Text child.
- Change the log message to say that a scroll request was issued; the code has no direct measurement of the user's actual rendered scroll offset.

The async pagination helper remains: await a successful replacement page, verify that the requested page became active, yield to SwiftUI, then call `scrollTo`. Search-button and keyboard submission remain non-scrolling.

## Validation boundary

This change needs a fresh iOS Release build and all smoke tests in CI, followed by physical iPad acceptance. On device, scroll well down to the page controls, tap Next, verify the first result/header is visible at the top after the response, then tap Previous and repeat. A log line alone is not acceptance evidence. PR #2 remains Draft/Open/Unmerged; `main` must remain unchanged.


## Follow-up — measured pagination scroll correction and CI #602 (2026-12-10)

### User retest and diagnosis correction
- User retested the earlier pagination change and reported that the list still returned only partway.
- The 2026-12-10 device logs showed successful Steam CM QueryFiles responses for pages 1–3 and the log line `Workshop pagination scroll request issued`. That line proves only that the call site ran; it does not prove the visible offset reached the top.
- The same log confirms preview fallback is independent of scrolling: Steam CM preview lookup resolved 30/30 for pages 1–4, and several previews loaded/decoded from `images.steamusercontent.com`.
- Correction to the preceding diagnosis: source inspection of the then-current branch showed the discovery page already used a regular `VStack` and the results header was outside the rows' inner `LazyVStack`. Therefore, the earlier note that the results header was itself being recycled as an outer lazy child was not established by the source and should not be treated as the confirmed cause.

### Implemented follow-up
- Commit `ba98b98d8d5b9441fb87bd9de4f77715012db628` — [Fix workshop pagination scroll alignment and verification](https://github.com/SX103057/q7m4v9c2-n8x5p1r6/commit/ba98b98d8d5b9441fb87bd9de4f77715012db628).
- Applies to both Steam and Supply Station pagination.
- Moves each target ID to the stable results-section container, records its position in the named discovery ScrollView coordinate space, waits for the new page layout, issues scrollTo, checks the measured offset, and performs one no-animation correction when the offset exceeds 32 points.
- Adds explicit completion diagnostics: `Workshop pagination scroll verification`, with source, page, `anchorMinY`, and result (`aligned`, `aligned_after_correction`, `still_offset`, or unmeasured variants).
- Keeps `main` unchanged. PR #2 remains Draft/Open/Unmerged.

### CI #602 result
- [GitHub Actions run #602](https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/48519284244) completed successfully on the commit above.
- iOS Release build passed.
- All 81 smoke tests passed.
- Local HTTP direct-download progress/cancellation/status tests passed.
- Steam directory/PICS, anonymous CM, STS2 Steam Workshop browse/CM query/CM prerequisite, Minty-to-BaseLib, Supply Station catalog/detail and descriptor probes completed successfully.
- The optional selected-item real Supply Station UGC transfer probe was skipped by workflow configuration; this run does not claim a new real file transfer.
- Unsigned IPA artifact #16391852767: 1,580,838-byte uploaded ZIP, expires 2026-12-17T10:15:27Z. The contained `WorkshopDownloader-unsigned.ipa` is 1,593,691 bytes; bundle ID `com.sx103057.workshopdownloader`, version `0.1.0 (1)`. It has no code signature and must be signed before installation.
- IPA SHA-256: `f66953baee88e64b9e2ca67b80d69d59cd02ed32af611df18453a931cf6e7b66`.

### Required physical iPad acceptance
- Install the signed build from CI #602.
- For Steam: scroll well down to the page controls, tap Next, then Previous. Repeat for Supply Station.
- Confirm the visible results header is at the top after each successful page change.
- Inspect `Workshop pagination scroll verification`: `anchorMinY` should be within approximately ±32 pt and result should be `aligned` or `aligned_after_correction`.
- If still offset, capture the complete request/scroll-verification section. `still_offset` or `unmeasured` means the problem remains unresolved.
- CI verifies compilation and existing regression tests; it does not simulate a physical iPad's scroll rendering. Do not mark the pagination issue fully accepted until device testing passes.
