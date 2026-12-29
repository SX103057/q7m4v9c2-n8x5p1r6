# Cat Station v1.0.5 APK — static analysis notes

Date: 2026-12-04  
Input: user-supplied `v1.0.5 2.apk`  
Analysis method: APK archive inspection plus static DEX class/method/string-reference analysis. This is not a complete JADX/apktool source decompilation. No live descriptor, CDN-token or download-authorisation request was made.

## 1. Main conclusion

The APK contains a complete Workshop catalog/download path and embeds the Spire Supply Station client. It is not merely a web wrapper.

There are two related but distinct layers:

- The Cat Station app layer: `com.godot.game.MaoBackend`, `MaoDownloadService`, `SteamWorkshopCatalog` and `SteamWorkshopDownloader`.
- The embedded Supply Station / Steam download layer: `top.apricityx.workshop.workshop.SpireSupplyStationClient`, `WorkshopDownloadEngine`, `UgcWorkshopDownloader`, `DirectWorkshopDownloader`, `SteamCdnTransport` and `SteamCdnAuthTokenCache`.

The app's catalog backend and its embedded downloader both use the Apricityx Workshop service. The Cat Station updater scripts' `stsmod.com` descriptor fallback is a separate code path; it must not be mistaken for the endpoint used by the APK's embedded `SpireSupplyStationClient`.

## 2. Catalog and item data

Static call references in `MaoBackend` and `SteamWorkshopCatalog` confirm these service routes:

- `GET /api/workshop/mods`: catalog search. Query parameters include `appId`, `page`, `pageSize`, `sort`, and optional `days`, `tag`, and `query`. The APK uses AppID `2868840` for the STS2 catalog.
- `GET /api/workshop/item?appId=2868840&publishedFileId=...`: item detail. The client reads fields such as `title`, `description`, `previewUrl`, `imageUrls`, `fileSizeBytes`, and `updatedAt`.
- `/api/workshop/versions`: this route string is present in the APK and is part of the Workshop version/branch resolution surface. The exact complete response contract still needs to be taken from the resolver method or a non-sensitive fixture before implementing a Swift decoder.

Catalog search uses the service first and has a Steam Workshop browse fallback. Detail lookup likewise has a Steam PublishedFileDetails fallback. The APK enriches catalog entries using Steam metadata rather than treating the service result as the sole source for every field.

## 3. Supply Station descriptor contract

The embedded `SpireSupplyStationClient` builds requests from:

```
https://workshop.apricityx.top/api/downloads/browser/
```

The descriptor route is `descriptor`. The request includes:

- `appId`
- `publishedFileId`
- `refresh=true`
- `gameBranch` when the selected branch is not `supply-station-default`
- `versionId=manifest:<manifestId>` when a specific resolved variant is selected

The DEX model fields for a descriptor are:

| Field | Model type / purpose |
|---|---|
| `appId` | Integer application identity |
| `publishedFileId` | Decimal Workshop item ID string |
| `mode` | `UGC` or `DIRECT` |
| `contentVersion` | Content-version identity used during refresh checks |
| `directUrl` | Direct file URL for `DIRECT` |
| `manifestId` | Decimal 64-bit manifest ID string for `UGC` |
| `depotId` | Unsigned 32-bit depot ID |
| `depotKeyBase64` | Base64-encoded depot key |
| `requestCode` | Decimal 64-bit manifest request code string |
| `endpoints` | CDN endpoint list |
| `expiresAt` | ISO-8601 expiry timestamp |
| `title`, `fileName` | Display/output metadata |
| `fileSizeBytes` | Optional file size |

Each endpoint has `origin` and `query`. The token response has the same two fields.

### Validation observed in the APK

- The returned `appId` and `publishedFileId` must match the requested item. A mismatch is rejected.
- CDN origins must be HTTPS on port 443, with no username/password, and with exactly `/` as path and no query or fragment.
- The descriptor expiry is parsed as an instant. If already expired, the client reloads the descriptor once; if it remains expired, the download fails.
- For `DIRECT`, the supplied URL must be HTTPS and must not contain URL username/password credentials. The APK's observed check does not establish a fixed host allowlist.
- UGC authorization material is decoded and held in the in-memory download operation. It is not part of the persisted Workshop task model.
- CDN token acquisition uses `/cdn/token` with a `host` parameter. A rejected token causes a refresh request. Token origin must match the descriptor endpoint origin; the token query's `expiration_time` is parsed to establish expiry.
- During descriptor refresh, the client checks that the content identity has not changed. If the content version or core UGC identifiers/key change during a transfer, it stops instead of mixing resources from two versions.

No live descriptor values, request codes, depot keys, CDN queries or CDN URLs are included in this document.

## 4. Two download modes

### UGC

The descriptor supplies the manifest/depot identity, depot key, manifest request code and CDN endpoint information. The APK then calls the existing UGC engine with:

- the resolved UGC item,
- the CDN endpoint set,
- the decoded depot key,
- the manifest request code,
- a manifest-fetch callback,
- a chunk-fetch callback.

The reusable pipeline remains Steam manifest parsing, filename decryption, chunk retrieval/decoding, integrity checks, and output assembly. The Supply Station client provides the authorized resource transport; it does not replace the UGC parser or file writer.

### DIRECT

A `DIRECT` descriptor becomes a separate `DirectUrlItem`. The engine invokes `DirectWorkshopDownloader`, not the UGC manifest/chunk path. The Android downloader supports HTTP Range continuation and restarts from byte zero if the server does not honor a range request. Cancellation is wired to the active HTTP call.

For the iOS implementation, reuse the existing bounded `DownloadManager`, but add strict redirect validation: do not permit HTTPS-to-HTTP downgrade, unexpected cross-origin redirects, or forwarding authorization query values to a different host.

## 5. Cat Station app bridge

`MaoBackend.dispatch` exposes app operations including `search`, `itemSummary`, `detail`, `prerequisites`, `download`, `cancel`, `delete`, `deleteFile`, `status`, `history`, `author` and `authorWorks`.

The `download` operation creates a job and runs the downloader asynchronously through the app's executor. This is app orchestration around the embedded downloader, not a separate download protocol. The app also contains a Steam metadata fallback and prerequisite inspection path.

## 6. What this means for WorkshopDownloader-iOS

Current branch: `feat/pics-workshop-depot-integrated`  
Current branch HEAD at analysis time: `e2f168b26f0a38cd1804c0a562577427ebbaf9cb`.

The existing iOS project already has:

- a `SupplyStationClient` adapter stub,
- a source-specific `DownloadTaskExecutor` registry,
- a bounded direct `DownloadManager`,
- Steam depot manifest parsing, chunk processing and file assembly,
- a task ledger that intentionally stores identifiers/state rather than transient URLs or credentials.

The Supply Station adapter is currently unconfigured, and only the Steam anonymous handler is registered by default. More importantly, the existing `SteamContentDirectoryClient.downloadAndSaveDepot` currently obtains its own Steam CM manifest request code, CDN tokens and depot key. It also obtains Steam's public content-server directory. That method cannot simply be called unchanged with a Supply Station descriptor; it must accept a separate, injected resource source.

Recommended implementation sequence:

1. Add typed descriptor/endpoint/token models and offline validation tests using fabricated fixtures.
2. Implement the verified catalog, item and descriptor request paths in `SupplyStationClient`, with bounded response sizes and strict item-identity checks.
3. Introduce a per-download resource-source boundary for manifest and chunk retrieval. Keep the existing Steam anonymous provider as-is; add a separate Supply Station provider that uses descriptor endpoints and expiry-aware CDN tokens.
4. Refactor the existing depot download operation to accept a supplied depot key and resource provider while continuing to reuse the current manifest parser, chunk processor and file writer.
5. Add a source-specific task handler. Route `DIRECT` through the bounded direct downloader and `UGC` through the shared depot engine.
6. Keep all descriptor keys, request codes, endpoint queries, CDN tokens and direct URLs ephemeral. Never put them in task history, persistent task JSON or diagnostic logs.
7. Test parsing, expiry, item mismatch, endpoint validation, token-origin mismatch, refresh/content-version changes, direct redirect policy, cancellation, and both content modes with offline fixtures before any live interoperability test.

Do not change the current Steam anonymous path into an unauthenticated fallback. The Supply Station descriptor is a distinct source-authorised path; a Steam 401/403 remains an access-control result for the ordinary Steam source.

## 7. Explicit limits of this analysis

- This was static DEX inspection, not a complete decompilation of Kotlin source.
- No live descriptor or CDN-token API was called.
- No real Steam credentials or authorisation material was read or reproduced.
- No live Workshop item was downloaded during this analysis.
- The exact `/api/workshop/versions` response schema and the full set of catalog sort semantics still need separate verification.

## 8. Implementation progress committed on 2026-12-04

- \`d0de4e4\`: added \`SupplyStationModels.swift\` with the APK-matched descriptor, endpoint and token JSON shapes, strict validation, and synthetic offline tests for both UGC and DIRECT descriptors, item identity, expiry, HTTPS origins, and token-origin/expiry checks.
- \`6e52ad0\`: added \`SteamDepotResourceSource\` as a download-scoped injection boundary. \`SteamContentDirectoryClient\` now has a second depot-download entry point that receives a manifest/chunk provider and a depot key, while both entry points reuse the same manifest parser, chunk processor, integrity checks, resource limits, and file writer. The original Steam CM/CDN authorization entry point remains intact.
- \`9b7f491\`: added a redirect policy to the bounded direct-download manager. The default keeps existing Steam URL behavior; callers can request same-origin HTTPS-only redirects to prevent forwarding a signed direct URL across hosts. Offline tests cover same-origin, cross-origin, HTTPS downgrade and alternate-port cases.
- GitHub Actions run \`#304\` for commit \`6e52ad0\` completed successfully: iOS Release build, smoke-test step, direct-download progress/cancellation checks, existing non-blocking public Steam probes, and unsigned IPA packaging all passed.
- CI artifact: [WorkshopDownloader unsigned IPA](https://github.com/SX103057/111111111111111/actions/runs/47298619575/artifacts/15823372239). It expires on 2026-12-11.

The descriptor HTTP client, CDN-token refresh/session, DIRECT routing, Supply Station task handler registration, and a minimal STS2 details-page queue entry are now implemented. A task is queued with an automatic method marker; the returned descriptor chooses UGC or DIRECT at execution time. This is an implementation milestone, not yet a verified live download.

Still outstanding:
- Service-backed `/api/workshop/mods` and `/api/workshop/item` catalog integration.
- Parsing and presenting `/api/workshop/versions` choices, plus the native Steam branch/version resolver equivalent.
- Passing a selected branch/version through the task record and descriptor refresh path.
- Live, ordinary STS2 descriptor/token interoperability and one full UGC and one DIRECT download test.
- Installation and testing on a physical iPad.

## 9. Additional APK findings: version endpoint and Steam branch resolver

The MaoBackend bridge exposes a branches operation. It calls:

    GET https://workshop.apricityx.top/api/workshop/versions?appId=2868840&publishedFileId=<id>

The bridge reads the response body as text and returns it inside a raw field. Its versionChoice adapter projects the following keys when a version choice is selected:

- gameBranch
- versionId
- manifestId
- publishedAt
- minBranch
- maxBranch
- status

This proves that the APK consumes these names, but does not establish that they are the complete server schema, nor the meaning/allowed values of every field. The /versions response should therefore be treated as a raw server contract until a safe, redacted fixture is available.

The APK's native downloader has a separate Steam-backed branch-resolution path. SteamWorkshopDownloader.loadBranchOptions constructs a WorkshopVariantResolver backed by:

- PublishedFileResolver for Steam PublishedFileDetails,
- an item-info provider that queries Steam PublishedFile ItemInfo,
- a change-history provider that queries Steam PublishedFile Change History.

The resolver collects candidate manifest snapshots from author snapshots, the ItemInfo manifest fallback, and change-history snapshots. Candidate metadata includes branch range, manifest/depot identity, source, timestamp and file size. The APK labels source provenance with values such as:

- cm_get_item_info_author_snapshot
- cm_get_item_info_manifest_id
- cm_get_change_history_snapshot
- webapi_hcontent_file
- requested_branch_default_manifest
- direct_file_url

The branch ordering helper gives public and public-beta explicit sort ranks. Other branch names are not assumed to outrank them.

The two paths must not be conflated:

- The branches bridge operation returns the Apricityx /versions endpoint payload for the web bridge.
- The downloader's native branch choices are resolved from Steam PublishedFile metadata and change-history snapshots, then passed into the Supply Station descriptor request as the selected branch/version.

For STS2 compatibility, a robust iOS implementation should preserve both the selected branch/version identity and its source provenance. Do not silently substitute a default manifest when a requested branch could not be verified.

### Catalog sort behavior verified in DEX

The embedded SteamWorkshopCatalog.searchSupplyStation sends appId, page, pageSize, sort, days, and optional query to /api/workshop/mods. Its enum-to-service sort mapper emits these observed values:

- recent
- updated
- subscriptions
- popular

The Cat Station bridge's older stationSearch path additionally accepts a tag filter and clamps page/page-size before constructing its request. Its UI-facing sort aliases include most-subscribed, top-rated, most-voted, updated, newest, most-recent, last-updated, and relevance; those aliases should not be treated as proven server sort values without tracing their mapping branches and observing the service contract.

## 10. Current implementation and CI verification — 2026-12-04

Current branch head at this update: `55fda524519592278d66642c79a3aa3d1547edd3`.

### Implemented in WorkshopDownloader-iOS

- `SupplyStationModels.swift`: matches the APK's serialized descriptor, endpoint and token fields; validates app/item identity, mode-specific fields, 32-byte UGC key, HTTPS CDN origin, descriptor expiry and token origin/integer expiry.
- `SupplyStationAPIClient.swift`: builds the APK-observed descriptor and CDN-token URLs on the fixed `workshop.apricityx.top` origin; caps JSON responses at 2 MiB and validates the decoded result.
- `SupplyStationDownloadSession.swift`: a download-scoped actor which obtains Manifest and Chunk bytes from descriptor endpoints, refreshes host CDN tokens after HTTP 401/403, refreshes the descriptor once when needed, and rejects changed content identity. Temporary authorization remains in memory.
- `SteamDepotResourceSource`: a new injection boundary in `SteamContentDirectoryClient`. The existing Steam anonymous authorization path remains unchanged; the Supply Station UGC path reuses the same manifest parser, chunk decoder, integrity checks and file writer.
- `SupplyStationDownloadTaskHandler.swift`: registered by default for `.supplyStation`; descriptor `UGC` and `DIRECT` modes are routed separately. A Supply Station task can use `.other` as an automatic mode marker, and the descriptor determines the actual result method.
- Direct download now supports a same-origin HTTPS-only redirect policy for signed URLs. The regular Steam path retains its existing redirect behavior.
- STS2 item details now expose a separate “Use Spire Supply Station” queue action. Existing Steam anonymous buttons are unchanged. Failed Supply Station transfers clean their new output directory; direct failure also removes an empty directory.

### CI run #317

GitHub Actions run [#317](https://github.com/SX103057/111111111111111/actions/runs/47302979774) completed successfully on the branch head above:

- Xcode iOS Release build: passed.
- 53 smoke tests: passed.
- Direct-download progress/cancellation local HTTP test: passed.
- Steam content-server directory, PICS AppInfo, anonymous CM, STS2 manifest authorization probe, and Workshop browse/query probes: completed.
- Unsigned IPA packaged and uploaded. Artifact ID `15824996773`, size `896333` bytes, expires `2026-12-11T09:06:33Z`.

### Live Steam findings from run #317

- Anonymous CM login succeeded for the sampled connections.
- Manifest Request Code was rejected for all 5 eligible sampled STS2 Workshop items with `EResult=15` (`AccessDenied`). This is a Steam authorization result, not a transport failure.
- Five browse sort modes returned distinct first-page orderings: `trending7Days`, `trending30Days`, `mostSubscribed`, `recentlyUpdated`, and `mostRecent`.
- Workshop SSR responses exposed subscription, favorite, view, created/updated timestamps, preview, tags, short description and other item metadata. The `baselib` query test found full descriptions in the inspected details.

The CI probes did not call the Supply Station descriptor or CDN-token API. No descriptor secrets, CDN queries, Depot Keys or Request Codes were collected from the Supply Station service, and no Workshop file was downloaded. Therefore the new Supply Station implementation is compile- and fixture-tested, but live end-to-end behavior remains unverified. It only proceeds when the service itself returns a valid descriptor; it does not turn a Steam AccessDenied response into Steam authorization.

The unsigned IPA is available at [run #317 artifact](https://github.com/SX103057/111111111111111/actions/runs/47302979774/artifacts/15824996773). It has not been signed, installed or tested on a physical iPad.
