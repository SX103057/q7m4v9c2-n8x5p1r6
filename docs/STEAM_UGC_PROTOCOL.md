# Steam UGC / SteamPipe 技术路线

本文件记录当前实现范围、协议流程和待解决问题。它不是 Steam 的官方规范，也不能代替实际网络响应。Steam 官方 API 参考见文末链接。

## 1. 两条公开条目下载路径

### 1.1 直接文件 URL

\`ISteamRemoteStorage/GetPublishedFileDetails/v1/\` 响应中的 \`file_url\` 非空时：
- 只接受 HTTPS GET；初始 URL 必须有有效主机且不能包含 userinfo。重定向可以跨 CDN 主机，但每一跳都必须继续使用 HTTPS，禁止 HTTPS→HTTP 降级和 URL userinfo；任务下载前会独占预留输出目录，且只允许写入真实目录。
- 校验 HTTP 状态码；
- 有返回大小时校验文件大小；
- 保存到应用内部下载目录；
- 使用服务端文件名时必须清理路径分隔符和特殊字符。

当前 iOS App 已实现任务队列、进度、取消、从头重试、HTTPS 下载及大小校验；暂不支持断点续传或直链文件 SHA-1 校验。

### 1.2 SteamPipe / UGC Manifest

当 \`file_url\` 为空而 \`hcontent_file\` 非空时，响应提供的是内容清单标识，不是直接文件 URL。参考上游的公开实现，将 \`consumer_app_id\` 作为相关 depot 标识后，继续走 SteamPipe。

流程图：

\`\`\`mermaid
flowchart TD
    A[GetPublishedFileDetails] --> B{file_url 有值?}
    B -->|是| C[HTTP 直链下载]
    B -->|否| D{hcontent_file 有值?}
    D -->|否| E[返回不支持或无下载内容]
    D -->|是| F[获取 Steam 内容服务器列表]
    F --> G[尝试匿名 CM WebSocket]
    G --> H[请求 Manifest Request Code]
    G --> I[公开 CDN fallback]
    H --> J[请求 Manifest]
    I --> J
    J --> K[解析 Depot Manifest]
    K --> L[读取 Chunk 列表]
    L --> M[下载每个 Chunk]
    M --> N[解密/解压（按实际标记）]
    N --> O[校验 Adler32 / 长度]
    O --> P[按 offset 组装文件]
    P --> Q[校验文件 SHA-1]
    Q --> R[安全写入 Documents/Downloads]
\`\`\`

## 2. 内容目录与 CDN

上游公开实现使用：
- Steam CM 列表：\`ISteamDirectory/GetCMListForConnect/v1/\`
- SteamPipe 内容服务器目录：\`IContentServerDirectoryService/GetServersForSteamPipe/v1/\`
- Steam CM WebSocket：\`wss://{endpoint}/cmsocket/\`

内容服务器目录响应包含类型、host/vhost、https_support、load、weighted_load、allowed_app_ids、use_as_proxy 等字段。当前 Swift 客户端使用 GET，并显式传入 `cell_id`、`max_servers` 与 `format=json`；收到响应后再按 AppID、服务器类型（`CDN` / `SteamCache`）、`use_as_proxy` 和有效 vhost 过滤，按 `weighted_load` 排序并去重。

当前 endpoint 选择策略：
- `mandatory`：只使用 HTTPS；
- `optional`：先尝试 HTTPS，再回退 HTTP；
- 未知或空值：使用 HTTP；
- 仅将实际响应中符合 appID 的直接 CDN/SteamCache 节点作为候选；目前仍跳过 `use_as_proxy` 节点。

**真实目录验证记录（2026-12-01）：** GitHub Actions 对 appID 570、cellID 0、最多 20 个服务器执行真实请求，解析出 11 个符合条件的服务器，全部为 `SteamCache`，且 `https_support=mandatory`。这证明该请求参数、JSON 响应解码和这组服务器过滤流程有效；尚未验证真实 manifest URL、CDN token、request code 或 chunk 下载。CI 的实时探测步骤是 non-blocking（`continue-on-error`），因此以后必须查看日志中的 `LIVE Steam directory probe succeeded`，不能只凭 workflow 总体 success 判断在线探测成功。

客户端需要继续做到：
- 过滤不支持当前 AppID 的服务器；
- 优先使用官方返回且适用于该 app 的 CDN/SteamCache；
- 控制候选服务器数量、并发和超时；
- 处理 403：代码已接入有效 request code 后的 CDN auth token provider，但需先通过在线探测确认匿名 CM 能完成授权，再验证 token 和 manifest 请求；
- 不要硬编码 CDN 域名作为永久唯一来源，也不要伪造 CDN token。

公开目录 HTTP 查询可独立验证，但它并不等于 CM 授权或 manifest 访问已经成功。
### 2.1 CM 授权不可用时的公开 CDN 尝试边界

只有 CM 连接/网络传输不可用、无法取得可判断的服务端授权结果时，下载器才可以尝试一次不带请求码的公开 Manifest 路径：

`/depot/{depotID}/manifest/{manifestID}/5`

若 Steam 已返回明确的服务端结果，则必须停止并保留原错误，不得换成无请求码 URL 继续请求。包括匿名 Logon 被拒绝、Manifest Request Code 服务方法返回 EResult 拒绝，以及服务端明确未授予有效请求码（`manifestRequestCodeUnavailable`）。尤其是 `EResult=15 (AccessDenied)`，不得再走无凭据 CDN 回退路径。

对纯传输故障的无请求码尝试，不产生任何授权；Steam CDN 仍是最终访问控制点，HTTP 401/403 必须作为授权拒绝处理。只有获得正数 Manifest Request Code 后，Manifest 请求才可以使用对应的官方 CDN Token 刷新流程。不得生成、猜测、伪造或重用请求码/Token。

### 2.2 Depot Key 不可用时的严格降级

Depot Key 请求失败时，可以先检查 Manifest 的 `filenamesEncrypted` 标记：如果文件名未加密，Manifest 可继续处理；如果已加密，必须停止并报告缺少 Key，不能把密文路径直接当作普通文件路径输出。Chunk 端同样只接受无需 Key 就能识别的格式（例如未加密的 raw/VZip/VZstd/ZIP），并继续执行解压长度和 Adler32 校验；密文或未知格式仍然失败。此回退不会取得、制造或绕过任何授权，只允许 Steam 实际返回的未加密内容通过。

### 2.3 第三方 Supply Station 适配边界

当前 iOS 工程保留独立的 Supply Station 适配器接口，但默认实现保持未配置。站点公开页面介绍的是公开工坊条目的索引与下载辅助；公开用户协议禁止高频自动抓取、绕过访问限制，以及为获取非公开接口凭据或服务端实现而进行反向工程。Android 参考项目中的客户端调用不能单独证明这些接口属于公开、稳定且获准使用的 API。因此，在站点维护者提供公开 API 规格和明确许可之前，不调用其未公开下载授权端点、不枚举接口，也不发送 Steam 账号凭据。若未来接入，必须作为用户主动开启、默认关闭且与普通 Steam 下载隔离的下载源。

## 3. Steam CM 匿名会话

匿名会话不是 Steam 用户登录：
- 拉取官方 CM websocket endpoint；
- 连接 \`/cmsocket/\`；
- 发送 Protobuf EMsg ClientHello；
- 发送不包含账号名、密码、refresh token 的匿名 ClientLogon；
- 等待 LogOnResponse；
- 维持 heartbeat；
- 按请求 Job ID 匹配 service-method response；
- 收到 EResult 拒绝、超时、关闭时返回明确错误。

当前代码已加入匿名 CM：获取 WebSocket 节点、等待连接打开、发送 ClientHello/匿名 Logon、处理 EMsg.Multi/gzip、解析 LogonResponse、heartbeat、按 Job ID 匹配响应，并调用 manifest request code、CDN auth token 和 depot decryption key 请求。匿名请求不包含 Steam 用户密码、Steam Guard、refresh token 或 Cookie；机器标识是固定演示值，不读取设备硬件 ID。

**真实在线验证（2026-12-01）：** Actions run `46589060114` 证明公开样本匿名 Logon 被接受、manifest request code 获批、CDN manifest 成功下载并解析、chunk 下载成功。后续 run `46589520852` 又确认 EMsg 5439 返回成功，depot key 长度 32 bytes。key 不写日志。以上仅针对样本 `646570 / 3677098410`，不能外推到其他 depot。

**在线状态必须单独看：** 最新已完成 run 46585510583 中，Xcode build 与 11 项 smoke tests 通过，但真实 CM 探测 3 分钟后报 `Socket is not connected`。随后代码增加 didOpen 回调等待、15 秒连接/接收超时和 session cleanup；这些修正对应当前 main HEAD 766484b6f8f26f5e67dfdad31b87f838cb3c9bcb，其 CI run 46586218551 在本次文档更新时仍在执行。匿名登录与授权码仍未被认定为在线成功。

## 4. Protobuf / Steam Packet framing

当前参考上游 \`steam_messages.proto\` 的必要消息：
- \`CMsgProtoBufHeader\`
- \`CMsgClientHello\`
- \`CMsgClientLogon\`
- \`CMsgClientLogonResponse\`
- \`CMsgClientHeartBeat\`
- \`CContentServerDirectory_GetManifestRequestCode_Request/Response\`
- \`CContentServerDirectory_GetCDNAuthToken_Request/Response\`
- \`CContentServerDirectory_GetServersForSteamPipe_Request/Response\`
- \`CMsgClientGetDepotDecryptionKey/Response\`
- \`CMsgMulti\`

Steam Protobuf packet 基本 framing（必须按抓取/测试样本确认）：
- little-endian message ID，最高位标示 protobuf message；
- little-endian header byte length；
- Protobuf header；
- Protobuf message body。

Service method 请求需携带 \`target_job_name\`、源 Job ID、正确 EMsg 和会话字段。响应按 \`jobid_target\` 对应请求。不能只因 WebSocket 建立成功就认为登录成功。

## 5. Depot Manifest 容器与本次 Swift parser

Depot Manifest 由带 magic 与长度前缀的 section 组成：
- payload magic：\`0x71F617D0\`
- metadata magic：\`0x1F4812BE\`
- signature magic：\`0x1B81B817\`
- end magic：\`0x32C415AB\`

本次新增的 \`SteamDepotManifestParser.swift\`：
- 解析 section 容器；
- 对 section size 设置上限；
- 解码所需 Protobuf wire types（varint、fixed32、length-delimited）；
- 提取 depot ID、manifest ID、时间、是否加密文件名、文件路径/size/flags/SHA-1、chunk ID/checksum/offset/compressed length/original length；
- 对 chunk ID 的 20-byte 长度、边界和数值溢出做检查；
- 忽略未知 Protobuf 字段时按 wire type 安全跳过；
- 提供安全相对路径校验函数。

**它没有实现：**
- AES 文件名解密；
- AES chunk 解密；
- VZip / VZstd / ZIP 解压；
- chunk HTTP 下载、断点续传；
- 文件组装和 SHA-1 最终校验。

不能将“manifest parser smoke tests 通过”写成“Steam UGC 已可下载”。

## 6. Manifest ZIP 外层

Steam manifest 响应在进入 depot manifest parser 前可能有 ZIP 容器包装。当前解包器采用严格策略：
- 只接受单文件 ZIP；
- 只支持 stored（0）与 raw DEFLATE（8）；
- 拒绝 ZIP64、多磁盘、加密条目、多文件包和未知压缩算法；
- 限制压缩/解压后大小并核验 CRC32；
- 不把 ZIP 内部路径写入文件系统，提取结果仅保留在内存；
- 解包后再交给 depot manifest container parser，并核对 depot ID 与 manifest ID。

除本地合成 ZIP fixture 外，真实公开样本 `646570 / 3677098410` 已返回 458-byte ZIP manifest；当前解包器成功提取并解析为 1 个文件、1 个 unique chunk，且 depot/manifest ID 匹配。

## 7. Chunk 处理要求

**当前真实样本结果：** 已下载一个 4048-byte chunk，manifest 预期解压长度 4678 bytes；通过 EMsg 5438/5439 的官方请求已获得匹配 depot 的 32-byte key。真实样本已通过 AES 解密并识别为 `VSZa`（VZstd）。新增 Zstandard 1.5.7 SPM 依赖和 `decompressVZstd`：校验容器头尾、CRC 字段一致性、Zstandard 解码、解压长度与容器 CRC32；新增 Steam zero-seeded Adler32。真实 probe 已串接完整校验，但当前 HEAD run `46590942823` 尚在 Xcode build，尚未验证新实现。VZip/LZMA、ZIP chunk、文件 SHA-1 与组装仍未实现。

参考上游实现和 SteamPipe 格式，可能遇到：
- 已解压原始数据；
- VZip（LZMA）；
- VZstd（Zstandard）；
- ZIP 包装；
- 由 depot key 加密后的压缩内容。

必须先识别 magic，再选择处理流程；不能按文件扩展名猜。
每个 chunk 需核对：
- 下载响应长度与合理上限；
- 解压后的 original length；
- manifest 中的 Adler32 checksum；
- 组装后文件 SHA-1（manifest 提供时）。
遇到未支持压缩或加密格式应停止并显示具体错误，不能保存一个“看似成功”的坏文件。

## 8. 文件安全

- Manifest path 不可信。
- 解密后先做路径规范化和安全校验，拒绝绝对路径、\`..\`、空路径段、NUL/control characters、Windows drive prefix。
- 不跟随可能逃逸目标目录的符号链接。
- 需要为文件总大小、单 chunk 大小、总 chunks 数、并发数、响应超时和重试次数设上限。
- 每个任务固定 \`appID\`、\`publishedFileID\`、\`manifestID\`、来源；不要在失败后悄悄换另一个 MOD 版本继续。

## 9. 错误分类

至少区分：
- 目录 API 失败；
- CM websocket 无法连接；
- 匿名 Logon 被 Steam 拒绝；
- manifest request code 请求失败或为 0；
- CDN 403/404/5xx；
- CDN token 请求失败；
- manifest section/protobuf 格式错误；
- depot key 不可用；
- 不支持的压缩/解密格式；
- chunk 长度/checksum 错误；
- 文件 SHA-1 不匹配；
- 磁盘空间不足/写入失败；
- unsafe path。

只针对可恢复的网络错误做有限重试；权限拒绝、无效 manifest 和校验失败不应无限重试。

## 10. 参考来源

- Steam 官方 ISteamRemoteStorage：<https://partner.steamgames.com/doc/webapi/ISteamRemoteStorage>
- Steam 官方 ISteamRemoteStorage API：<https://partner.steamgames.com/doc/api/ISteamRemoteStorage>
- 上游实现（Apache-2.0）：<https://github.com/Apricityx/WorkshopAndroidDownloader>
- 上游关键路径：\`PublishedFileResolver\`、\`UgcWorkshopDownloader\`、\`SteamContentClient\`、\`SteamDirectoryClient\`、\`SteamPacketCodec\`、\`OkHttpSteamCmSession\`、\`DepotManifestParser\`、\`WorkshopChunkProcessor\`。

上游的实现细节是研究参考，不是 Valve 对匿名访问成功率或协议稳定性的保证。


## 11. VZip / LZMA chunk 格式研究（2026-12-01）

已对照 SteamKit 当前公开实现检查 VZip 帧结构。该代码仅作为协议格式参考，没有复制或移植其实现。

普通 VZip（版本 `a`，常见 magic 显示为 `VZa`）结构：

| 部分 | 长度 | 说明 |
|---|---:|---|
| Header | 7 bytes | 两字节 little-endian magic `VZ`、版本字节 `a`、4 字节时间戳或 CRC 字段 |
| LZMA properties | 5 bytes | LZMA1 属性：lc/lp/pb 字节 + 4 字节字典大小 |
| Compressed stream | 可变 | raw LZMA1 stream，不是 ZIP，也不是 XZ 文件 |
| Footer | 10 bytes | CRC32（4 bytes）、解压后长度（4 bytes）、little-endian footer magic `zv`（2 bytes） |

解析时必须检查最小长度、header magic、版本、footer magic、非负且不超过配置上限的输出长度。解压后还必须检查 CRC32，并继续检查 manifest 中的原始长度与 zero-seeded Adler32。不能仅凭 `VZa` 前缀就认定数据完整。

**Apple Compression 框架不能直接作为该格式的解码器：** Apple 文档明确说明 `COMPRESSION_LZMA` 只支持封装在 XZ 容器中的 LZMA2；Steam VZip 使用带 5-byte properties 的 raw LZMA1 stream，两者格式不兼容。参考：<https://developer.apple.com/documentation/compression/compression_lzma>。

SteamKit 的 `VZipUtil.cs` 与 `LzmaDecoder.cs` 可用于交叉核对帧布局和 raw LZMA 解码要求：
- <https://github.com/SteamRE/SteamKit/blob/7c6e2f0309aa2d33c0769d18cf799450c0d02f91/SteamKit2/SteamKit2/Util/VZipUtil.cs>
- <https://github.com/SteamRE/SteamKit/blob/7c6e2f0309aa2d33c0769d18cf799450c0d02f91/SteamKit2/SteamKit2/Util/LzmaDecoder.cs>

SteamKit 项目文件声明其许可证为 LGPL-2.1-only。当前项目没有复制这些文件；在完成许可证兼容性评估前，不应直接移植或复制其解码器。参考：<https://github.com/SteamRE/SteamKit/blob/7c6e2f0309aa2d33c0769d18cf799450c0d02f91/SteamKit2/SteamKit2/SteamKit2.csproj>。

另需区分 VZip 普通帧与 delta 帧：`VZd` 需要匹配的源 chunk 作为 preset dictionary，不能按普通 `VZa` 独立解码；`VSZd` 是另一种 Zstandard delta 路径，也需要源 chunk。当前两种 delta 均未实现。

**当前代码状态：** 尚未加入 VZip/LZMA 解码器，也没有 VZip fixture 测试。下一步先评估可在 iOS 静态链接、许可证清晰且支持 raw LZMA1 的实现，再加入真实/可复现 fixture，覆盖属性错误、截断输入、输出上限、CRC 错误和成功解码。通过测试前不得把 VZip 标记为支持。


### 11.1 Initial decoder CI result（2026-12-01 07:20 UTC）

- Code commit 1b9a2623453d2ae4c4da08c031b40ec1352ed135 passed Actions run 46597243821: Xcode Release build, 20 smoke tests, live Steam directory probe, live anonymous CM + manifest request code + authenticated manifest fetch/parse, live VZstd chunk decrypt/decompress/integrity probe, and unsigned IPA packaging/upload.
- The two VZip tests use a synthetic raw LZMA1 fixture generated with a known LZMA1 configuration. They prove this decoder path can decode that fixture and reject wrong output length, CRC corruption, and invalid properties. They do not prove that a real Steam VZip chunk has been decoded.
- The live Steam sample still returned a VZstd chunk, not VZip: encrypted chunk 4048 bytes, decrypted VZstd container 4030 bytes, decompressed output 4678 bytes, manifest Adler32 7FAA0C8E. The VZip decoder has not yet been tested against a real Steam payload.
- Delta formats VZd and VSZd, ZIP chunks, and complete multi-chunk Workshop file download remain unsupported/unverified.

## 12. Workshop AppID / DepotID mapping and PICS AppInfo（2026-12-01）

### Why this matters

The PublishedFile details response exposes `consumer_app_id` and `hcontent_file`. The latter is the manifest identifier; it is not itself a depot ID. The current sample happened to work with `appID = depotID = consumer_app_id`, but that is not sufficient evidence that every game's Workshop depot uses that same ID.

SteamRE/DepotDownloader's public UGC path reads the app's `depots.workshopdepot` value. If this value is nonzero, it uses that value as the depot ID for the Workshop manifest; otherwise it retains the requested default depot ID. See the upstream logic in [ContentDownloader.cs](https://github.com/SteamRE/DepotDownloader/blob/master/DepotDownloader/ContentDownloader.cs). This project treats that source as protocol research, not copied implementation.

### PICS AppInfo retrieval is a separate CM protocol path

The existing anonymous CM code currently implements:
- `ContentServerDirectory.GetManifestRequestCode#1`
- `ContentServerDirectory.GetCDNAuthToken#1`
- `ClientGetDepotDecryptionKey`

It does **not** currently implement Steam PICS AppInfo. PICS is not another ContentServerDirectory service method. The relevant CM message IDs are:
- `ClientPICSProductInfoRequest` / response: 8903 / 8904
- `ClientPICSAccessTokenRequest` / response: 8905 / 8906

The product-info request contains repeated app entries (appid, access_token, deprecated only_public flag). Its response can contain repeated app-info entries, unknown app IDs, and `response_pending`; the client must continue receiving matching response packets until the server says the response is complete. An app-info entry exposes appid, change number, missing-token flag, SHA, inline buffer and size.

PICS access-token requests have repeated app IDs. The response contains app access-token entries and denied app IDs. If a product-info response says `missing_token`, the client must request a token and retry only using a token the server actually returned; it must never fabricate a token or treat an unknown/denied app as public metadata.

The AppInfo/PackageInfo buffer is KeyValues (VDF), not JSON and not the binary depot manifest. Steam may return text KeyValues, bare binary KV1, or binary KV1 with the optional `VBKV` magic header and four-byte CRC field. The header form uses an Int16 WideString code-unit count without a terminator; bare Steam KV1 uses an Int32 count including the terminator. A safe parser must bound input bytes, nesting depth and node count; support quoted/unquoted text tokens, escapes, braces and comments; and decode binary strings, integers, both WideString variants and length-prefixed blobs without letting unrelated metadata invalidate the targeted lookup. It must read only the nested `depots.workshopdepot` integer or the PackageInfo `appids`/`depotids` collections needed for diagnostics, and must reject malformed/truncated values. It must not search the entire payload for a matching number, because unrelated metadata may contain other IDs.

Protocol references used for this investigation:
- [SteamKit SteamApps PICSGetProductInfo API](https://github.com/SteamRE/SteamKit/blob/master/SteamKit2/SteamKit2/Steam/Handlers/SteamApps/SteamApps.cs)
- [PICS protobuf request/response definitions](https://docs.rs/steam-protobuf/latest/src/steam_protobuf/protobufs/steammessages_clientserver_appinfo.rs.html)
- [Independent Steam manifest protocol notes](https://github.com/pixl27/steammanifest/blob/main/re/PROTOCOL.md)

### Required mapping behavior before broad compatibility claims

1. Keep `consumer_app_id` as the app context passed to Steam CM methods.
2. Resolve `workshopdepot` from public AppInfo when it is available and parseable.
3. Use the resolved Workshop depot ID for manifest request code, manifest fetch, depot key and chunk requests.
4. If the app reports `workshopdepot = 0` or omits it in an otherwise valid AppInfo response, use the documented default `consumer_app_id` mapping.
5. If AppInfo is unavailable, malformed, token-denied or unresolved, do not claim the mapping is proven. The existing consumerAppID-as-depot fallback is currently validated only by the single public sample `646570 / 3677098410`.
6. Always verify the returned manifest's embedded depot ID equals the selected depot ID before downloading chunks. A mismatch is a hard error, not a reason to try guessed IDs.

### Current implementation status

- Current UI passes `consumerAppID` as both `appID` and `depotID`.
- The known public sample succeeds with that mapping, but other apps have not been validated.
- PICS AppInfo retrieval, PICS token requests, multipart response handling and a bounded KeyValues parser are not implemented.
- Next engineering task for this area: implement/test the PICS flow separately, prove it with a harmless public AppInfo fixture and one public app metadata probe, then wire the resolved depot ID into the existing already-separated `appID`/`depotID` arguments.



## 13. Implementation status correction (2026-12-02)

This section is the authoritative current implementation/validation snapshot and supersedes older status statements in sections 1, 3, 5, 7 and 12 where they conflict.

### Implemented in the current integration branch

- PICS ProductInfo request/response (EMsg 8903/8904), AccessToken request/response (8905/8906), bounded multipart response collection, gzip EMsg.Multi expansion and access-token retry using only a token actually returned by Steam.
- A bounded text/binary KeyValues parser extracts only the nested `depots.workshopdepot` scalar. The binary reader supports bare Steam KV1 and the optional `VBKV` magic-header form (including its four-byte CRC field), strings, integers, both WideString length variants, and length-prefixed blobs; opaque blobs are skipped without allocating a second copy. It rejects malformed/truncated headers and values, invalid UTF-8, embedded NUL in text input, excessive payload/token/depth/length, and non-numeric/non-UInt32 target values. It accepts a valid AppInfo response where the key is absent or zero as a nil mapping.
- UI resolves the Workshop depot from PICS AppInfo before SteamPipe download, passes the consumer AppID separately from the resolved depot ID, and falls back to consumer_app_id only when a valid AppInfo response omits/zeros workshopdepot. PICS denial, unknown app, malformed AppInfo and transport/protocol failures abort rather than guessing.
- VZip/LZMA, VZstd, ZIP and raw chunk decoding are implemented in the current integration branch, with checksum/length validation. VZd/VSZd delta formats remain unsupported.
- The full download path includes manifest retrieval/parsing, depot key request, chunk fetch/decrypt/decompress, file assembly, Adler32/SHA-1 validation and staged file writing. Real online validation is still limited to the single public sample below.

### Validation boundary

- Actions run 46722323778, attempt 3, passed on code HEAD `02037ef02f31bd60f4998df702b7aa51c3509854`: Xcode Release build, 27 smoke tests, direct-download progress/cancel/404 integration checks, live directory/PICS/anonymous CM/UGC probe and unsigned IPA packaging.
- Live PICS resolved AppID 646570 to `workshopdepot=646570`; live UGC sample AppID 646570 / PublishedFileID 3677098410 completed manifest/chunk processing, VZstd decode, file assembly, SHA-1 and staged write. This does not establish compatibility for other AppIDs or every Workshop item.
- Follow-up parser regression tests were added in commit `9a6a89f61a916eaea4b844cbec5d91ad9aa6bbc9`: ignore unrelated `common.workshopdepot` and reject nested-object `depots.workshopdepot`. Their CI run 106 must be checked before treating these new tests as passed.
- The CI IPA is unsigned and has not been installed/tested on a physical iPad. Target-network/domestic direct-connect testing is also outstanding.
- Do not describe old statements such as “PICS not implemented”, “VZip not implemented”, or “complete UGC path not verified” as the current integration-branch status. Those statements remain historically true for earlier snapshots, not for this branch.

### Current implementation and live-validation status (2026-12-02)

The historical implementation notes above describe the protocol investigation at the time they were written. The current integration branch now implements PICS ProductInfo and AccessToken retrieval (including bounded multipart response handling, EMsg.Multi expansion and token retry), a bounded KeyValues parser for the nested `depots.workshopdepot` scalar, and UI resolution that keeps consumer AppID separate from the resolved depot ID. A valid AppInfo response with absent/zero `workshopdepot` permits the documented `consumer_app_id` fallback; denied, unknown, malformed or transport-failed responses do not trigger guesses.

Live PICS probe results:
- Actions run `46739309746` successfully queried AppIDs 570, 730, 440, 4000 and 646570. All five returned `workshopdepot` equal to their AppID.
- This five-app sample does **not** establish that all Steam games follow that mapping. It only means no counterexample has been observed in this sample.
- The current diagnostic probe has been expanded to ten public AppIDs (570, 730, 440, 4000, 646570, 252490, 221100, 255710, 294100, 105600); its new CI result is pending.

The same run passed Release build, 27 smoke tests, direct-download progress/cancellation/HTTP 404 checks, live Steam directory and anonymous CM/UGC probes, and unsigned IPA packaging. The IPA is unsigned and has not been installed on a physical device. Live full UGC end-to-end validation still covers only the single known public item documented above.


### Latest live validation update (2026-12-02, Actions run 46742813942)

The integrated branch passed its complete CI run (job 142984286321): Xcode 26.6 generic iOS arm64 Release build, 27 smoke tests, local HTTP direct-download progress/cancellation/404 integration checks, live Steam directory, live PICS AppInfo, anonymous CM/UGC probe, and unsigned IPA packaging/upload.

The ten public AppIDs queried through anonymous CM PICS AppInfo were 570, 730, 440, 4000, 646570, 252490, 221100, 255710, 294100 and 105600. All ten returned a nonzero `depots.workshopdepot` equal to the AppID. This is a finite sample only; it does not establish a universal Steam mapping. Keep resolving the field from AppInfo at runtime.

The live full UGC path again succeeded for the single known public item AppID 646570 / PublishedFileID 3677098410, including manifest/chunk processing, chunk decode, file assembly, SHA-1 validation and staged write. Do not generalize this one-item end-to-end result to all Workshop items.

Unsigned IPA artifact ID: `15538182768`; artifact ZIP SHA-256: `a3e7e30d33d1dab0864f332e4d799e040dba8d106d3b09a0c3314930d03339f3`; expires 2026-12-08T20:55:29Z. It has not been installed on a physical iPad. Domestic-network testing remains pending.

Remaining engineering/validation gaps include bounded streaming for HTTP manifest/chunk responses (current response buffering can allocate the full body before post-download size checks), VZd/VSZd delta formats, broader live UGC sample coverage, and physical-device/network tests.

### Bounded HTTP response buffering update (2026-12-02; CI pending)

Steam content-directory JSON, manifest payloads, chunk payloads, and their authenticated retry paths now use a shared URLSession.bytes(for:) incremental reader instead of buffering the entire response through data(for:). The reader rejects an oversized declared Content-Length before consuming the body, enforces the limit for unknown-length/chunked responses while reading, checks cancellation, and cancels the URLSession task immediately when the limit is crossed.

Configured limits are 2 MiB for the content-server directory JSON, 64 MiB for a manifest archive, and 64 MiB for a chunk response. Local HTTP fixtures exercise both a known oversized Content-Length body and an oversized chunked body with no declared total length. These changes are implemented but not yet CI-validated; run 46745322075 is queued for code head d2a591bd4d69e15e52400b8c2b847c219e776408.

This removes the specific risk of fully buffering an arbitrarily large HTTP manifest/chunk response before checking its size. It does not yet eliminate memory accumulation later in the pipeline: decoded chunks are still retained in memory for file assembly.
### CI validation of bounded HTTP response limits (2026-12-02; run 116)

Actions run 46745322075 completed successfully for tested code SHA `d2a591bd4d69e15e52400b8c2b847c219e776408`. The iOS arm64 Release build succeeded; all 27 smoke tests passed; direct-download progress/cancellation/HTTP 404 checks and the new bounded-response integration checks ran successfully.

The CI log explicitly reports `BOUNDED HTTP response checks succeeded: Content-Length and chunked bodies stopped above 1024 bytes`. Thus both a response declaring an oversized Content-Length and a chunked response without a declared total length were rejected after crossing the configured test cap. The same reader is used for content-directory JSON (2 MiB), manifest responses (64 MiB), chunk responses (64 MiB), and authenticated retry requests.

Live content-server directory, ten-AppID PICS AppInfo, anonymous CM/UGC probe, unsigned IPA packaging/upload all completed. All ten PICS samples returned workshopdepot equal to AppID; this is not a universal mapping guarantee. The full UGC end-to-end sample remains the single public item AppID 646570 / PublishedFileID 3677098410.

Unsigned IPA artifact ID `15539989966`, size 547,936 bytes, ZIP SHA-256 `f3128865dc43adc4d9441e075331e3797c5aac84f2545c091ddea24eb088a5bb`, expires 2026-12-08T21:14:24Z. It is unsigned and has not been installed on a physical iPad.

Remaining memory issue: decoded depot chunks are still retained in memory for assembly. VZd/VSZd delta formats, broader live UGC item coverage, physical-device runtime and domestic-network validation remain outstanding.
### Disk-backed chunk storage and streamed file assembly (2026-12-02; CI pending)

The live depot download path no longer retains every decoded chunk in a `[Data: Data]` dictionary. Each decoded chunk is written to a unique temporary chunk-store directory and released before processing the next chunk. The directory is removed on return or throw.

A new disk-backed assembler reads one chunk at a time, checks the 20-byte chunk ID, regular-file status, length, Adler32, contiguous offset/range coverage, and incrementally updates SHA-1 while writing to a staged output file. The transactional writer publishes files only after all staged outputs validate; failed assembly removes partial staging and previously published files are rolled back.

A new smoke test checks two-chunk ordering, SHA-1 verification, and cleanup when the final file SHA-1 is invalid. Test suite count is now 28. This implementation is committed but pending CI validation: run 46748186575 / run 122 tests code SHA `de6d7abacd275583be3d5c1d1a74608665080212`.

Configured upper bounds remain 64 MiB per downloaded/decoded chunk, 512 MiB total decoded unique chunks, and 256 MiB per output file. The new pipeline writes assembled output incrementally to disk rather than allocating a complete file-sized Data. Physical-device memory profiling remains necessary.

## Validation note — disk-backed writer and follow-up hardening

- Run 122 (2026-12-01 UTC) passed the arm64 Release build, 28 smoke tests, live one-item UGC depot download, SHA-1 verification, staged output, and unsigned IPA packaging. The live sample was AppID 646570 / PublishedFileID 3677098410; it is not broad compatibility proof.
- The first disk-backed pipeline version was then reviewed and a non-unique temporary spool directory caused by escaped Swift interpolation was corrected. The per-file size-limit calculation was also made overflow-safe.
- Added regression coverage for symlinked chunk-store entries and cancellation cleanup. These follow-up changes are being validated in Actions run 126; until it completes, treat them as committed but not yet CI-verified.
- The run 122 IPA is unsigned and predates those follow-up fixes; it has not been installed or tested on a physical iPad.


## Run 126 and aggregate output budget follow-up

Run 126 passed the generic iOS arm64 Release build, 28 smoke tests, local HTTP integration checks, live Steam directory/PICS/anonymous-CM probes, and the public one-file UGC sample through VZstd decoding, SHA-1 verification and staged disk write. Its unsigned IPA artifact is `15545296303` (550,423 bytes; SHA-256 `eb60c089034be8d7183f66e863342b59968f9ce73d4eb2dff9ae6825df351555`). It is not signed or physically installed.

A follow-up now caps aggregate output across all manifest files at 512 MiB using checked UInt64 arithmetic before downloading chunks. Per-file cap remains 256 MiB. Regression tests cover accepted and rejected aggregate totals. This change is committed as `90b7cf2ff8ba66e12c103ddab4fc55045137cb09`; Actions run 127 is queued and must pass before this change is considered validated.


## Run 127 — aggregate output budget validated

Actions run 127 (2026-12-02 UTC) passed the generic iOS arm64 Release build, all 28 smoke tests, local HTTP progress/cancellation/404/bounded-response checks, live Steam directory and ten-AppID PICS probes, anonymous CM authorization, and the public one-file UGC sample through manifest parsing, VZstd decoding, SHA-1 verification and staged disk write.

The aggregate output-budget acceptance/rejection assertions are included in the disk-backed writer smoke test. The downloader now rejects a manifest whose aggregate regular-file output exceeds 512 MiB by default, before fetching chunks; individual files remain capped at 256 MiB.

Unsigned IPA artifact: `15544319030` (550,612 bytes; uploaded archive SHA-256 `8727ae3af686209e596e75f41612b9ee2f1ebe7eea5c60c8419d8ef574a35a8d`). It is not signed or physically installed. The live UGC test is one public sample, not broad compatibility proof.


## Follow-up — bound Steam metadata API responses (CI pending)

The Steam CM directory response is now capped at 512 KiB and the GetPublishedFileDetails response at 2 MiB. Both share the incremental bounded-response reader already used for CDN directory, manifest and chunk traffic; known oversized Content-Length responses are rejected early and chunked/unknown-length responses stop once the cap is crossed. The local HTTP integration probe now exercises all three error types against both oversized fixture styles. This code is committed, but its Actions run 133 (`46758810053`) is still pending and must pass before it is considered validated.


## Run 133 validation and engineering notes (2026-12-02)

Run 46758810053 succeeded on code SHA `fe0cbb9a4c6e110f1af6b85bd33d1ea2b4a58555`: generic iOS arm64 Release build, 28 smoke tests, bounded HTTP-body checks for CDN/CM-directory/Workshop metadata (known-length and chunked), live Steam probes and the one-sample full UGC flow, unsigned IPA package. This confirms that tested commit only; physical installation and local-network verification remain unperformed.

Next reliability target: cap direct-file downloads handled by `URLSessionDownloadTask`. Check cumulative delegate byte callbacks, cancel on threshold, recheck completed temporary file size before publishing, clean failures, and test with fixture responses. Note that URLSession's download-task temporary-file behavior makes callback cancellation best-effort rather than a strict streaming memory/disk bound. Do not claim cap is implemented or validated until code and CI prove it.

## Direct-file download streaming hardening (2026-12-02; CI pending)

The direct file downloader has been changed from URLSessionDownloadTask temporary-file behavior to URLSessionDataTask callbacks. It checks positive Content-Length before accepting the response, then uses overflow-safe cumulative byte accounting and checks each Data callback before writing it into an app-owned staging file. A callback that would exceed the configured maximum is rejected without being written. The final file is moved to Downloads only after a successful 2xx response and normal completion; cancellation and all errors clean up the stage. Default maximum remains 256 MiB. Tests also assert no staging files remain after oversize, 404 and cancellation cases. This caps app-owned staged bytes but does not cap URLSession internal network buffers or the size of a single callback buffer. Await CI before treating this as validated.

## Run 135 — bounded direct download stream validated; one live full-download probe returned 502 (2026-12-02)

Actions run 46767128152 / #135 succeeded against `b1b68e88c6d873d1ddbf4b236e67c857d7040001`. Generic arm64 Release build and all 28 smoke tests passed. Direct-download integration tests verified 2 MiB content and progress, cancellation cleanup, HTTP 404 rejection, known Content-Length and chunked size-limit rejection, and removal of staging files after failure/cancel. The direct downloader now streams URLSessionDataTask callback buffers to a private staging file, checking cumulative bytes before each write; the staging file is capped by configured max bytes (default 256 MiB), while URLSession internal network buffers and a single callback buffer are not strictly capped.

Steam live content-server directory, ten-AppID PICS, anonymous CM authorization, manifest fetch/parse and chunk decode succeeded. The follow-on full UGC download probe failed with HTTP 502 on a subsequent content-server request. This job's UGC full-download probe is therefore not a pass, even though the step is non-blocking and the Actions run succeeded. Run 134 had previously passed the one-item full sample; rerun once before attributing this to a stable service or code issue.

Unsigned IPA artifact: ID `15550789272`, 553,905 bytes, SHA-256 `ba6ee2dba0ec5bc923f8ac04d176bc9723973ee9385e5f5fd8c007481b2207fb`, expires 2026-12-08T23:12:23Z. Not signed or installed.

## Run 135 attempt 2 and direct-download boundary test refinement (2026-12-03)

Rerunning job 143072734285 (attempt 2) for Actions run 46767128152 without changing code SHA b1b68e88c6d873d1ddbf4b236e67c857d7040001 succeeded. The full one-item live UGC path passed on the second attempt: manifest parse, VZstd chunk decode (4,678 bytes, Adler32 7FAA0C8E), file assembly, SHA-1 and staged write. The HTTP 502 seen on attempt 1 did not reproduce against the identical source; record it as a transient CDN/server response, not a demonstrated regression.

Attempt-2 unsigned IPA artifact ID 15552610142, 553,905 bytes, archive SHA-256 feef54836739ccdef635c011b2338d70f4b0ad6b754a3857fba0047d4545689d, expires 2026-12-08T23:26:47Z; not signed or installed.

Direct-download integration tests are being tightened to verify the inclusive size boundary: exactly 1,024 bytes accepted, 1,025 bytes rejected, both for Content-Length and chunked responses. Cleanup of app-owned staging files remains asserted. Await CI on the new commit.

## Delta patch format scope: VZd / VSZd (2026-12-03; research, not implemented)

VZd and VSZd should not be treated as ordinary standalone depot chunk encodings. A public MIT reference implementation separates full chunk decoding (VZa, VSZa, ZIP/raw) from delta reconstruction. Its delta flow requires the source manifest/chunk, target manifest/chunk descriptors, Steam patch metadata (`ContentDeltaChunks`), and patch bytes. Patch method 1 decompresses a delta then XORs it with source bytes; method 2 applies the source chunk as a preset dictionary (VZd uses LZMA, VSZd uses Zstandard). The Steam patch fetch path is distinct from `/depot/{depot}/chunk/{sha}`.

This project currently downloads a selected Workshop manifest from scratch and does not persist a previous manifest/source chunk cache. Therefore VZd/VSZd support is not a blocker for the initial full-download flow. Consider it as an optional incremental-update optimization later; do not feed these patch streams into the ordinary chunk decoder without source context. Research reference: https://github.com/vanyapoker/steam-tui/tree/main/crates/steam-core/src/content (MIT); a separate C reference explicitly describes these as depot patch formats but is GPL-3.0-or-later and should not be copied into this project.

Run 137 also restores the legacy oversized fixture routes because bounded metadata-response tests share them; exact 1,024/1,025-byte boundary tests are being validated separately.


## Public Workshop search API scope (2026-12-03; documentation review)

The official `IPublishedFileService/QueryFiles` Web API requires a `key` parameter described as a Steamworks Web API user authentication key. It is not documented as an anonymous no-key endpoint. The partner-focused `ISteamPublishedItemSearch` methods explicitly require a publisher authentication key and state they must be called from a secure server, never directly from a client. Do not ship either kind of API key inside the iOS binary.

The documented `ISteamRemoteStorage/GetPublishedFileDetails` call accepts known published-file IDs and returns their details; it does not provide a free-text search operation. Therefore the no-login v1 should retain manual AppID + PublishedFileID input and metadata lookup by ID. No undocumented endpoint or HTML scraping behavior is assumed stable or implemented.

References:
- https://partner.steamgames.com/doc/webapi/iPublishedFileService
- https://partner.steamgames.com/doc/webapi/isteampublisheditemsearch
- https://partner.steamgames.com/doc/webapi/ISteamRemoteStorage

## Run 137 — exact direct-download boundary and full sample validated (2026-12-03)

Actions run 46982678803 completed successfully against code SHA `de10acf2bb8377c95b59432b6e7c8e723dbe4cf9`. Xcode 26.6 generic iOS arm64 Release build succeeded; all 28 smoke tests passed. Direct-download tests accepted exactly 1,024 bytes and rejected 1,025 bytes for both Content-Length and chunked responses, with staging cleanup. Existing bounded response tests for CDN, CM directory and Workshop details also passed for known-length and chunked oversized responses.

Steam live probes: 9 eligible SteamCache directory endpoints for AppID 570, all HTTPS mandatory; PICS AppInfo succeeded for ten AppIDs (570, 730, 440, 4000, 646570, 252490, 221100, 255710, 294100, 105600), each with nonzero workshopdepot equal to its AppID. This is finite sample evidence only.

For the known public sample AppID 646570 / PublishedFileID 3677098410, anonymous CM login and manifest request-code authorization succeeded. The 458-byte manifest parsed as one file/one chunk; Steam returned an authorized 32-byte depot key; the VZstd chunk decoded to 4,678 bytes with Adler32 7FAA0C8E; full file assembly, SHA-1 verification and staged write succeeded.

Unsigned IPA artifact ID 15660043913, size 553,905 bytes, SHA-256 60c6e1b5273f689aa14ac13cb0d3b9d886bbe006cdfe37c8f96d714b62b52537, expiry 2026-12-09T22:20:12Z. It is not signed or installed on a physical device.


## Workshop 合集成员与 Mod 依赖不是同一概念

Steam 官方 Web API 将 `GetCollectionDetails` 作为单独接口列出，用于读取合集详情；`IPublishedFileService` 的查询参数 `return_children` 用于返回子条目 ID。这些字段表示条目组织/引用关系，不足以证明某个 Mod 在运行时必须依赖其子条目。

因此：
- 不得将响应中的 `children` 自动标注为“必需依赖”。
- 不得仅凭合集成员关系自动递归下载所有子条目。
- 如果未来增加合集支持，应单独呈现合集成员，并由用户选择具体下载项。
- 运行依赖只应来自作者明确声明的依赖元数据或说明；无法确认时标记为“未验证”，不推断。

官方参考：`https://partner.steamgames.com/doc/webapi/ISteamRemoteStorage`、`https://partner.steamgames.com/doc/webapi/IPublishedFileService`。


## 12. STS2 AccessDenied investigation (2026-12-03)

真机样本 AppID `2868840` / PublishedFileID `3737335127` 的日志显示：

- `GetPublishedFileDetails` 返回 HTTP 200，条目详情读取成功。
- Steam CM 目录请求成功，匿名 CM Logon 被接受。
- PICS AppInfo 成功解析 `workshopdepot=2868840`。
- 请求 `ContentServerDirectory.GetManifestRequestCode#1` 时，Steam 返回 `EResult=15`（`AccessDenied`）。

这说明失败点是 Steam 对 Manifest Request Code 的授权/参数检查，不是 CDN 下载、manifest 解包或 chunk 解码阶段。Steam 官方 EResult 表将 15 定义为 AccessDenied。SteamDB 对该接口的公开实测说明还列出 app ownership、AppID/DepotID/ManifestID 与目标 branch 的匹配检查；这些是可能的拒绝条件，单次 EResult 不能反推出具体是哪一项。

核对当前实现后，AppID 使用条目的 `consumer_app_id`，DepotID 优先使用该 AppID 的公开 AppInfo `workshopdepot`，ManifestID 使用详情响应中的 `hcontent_file`。现有实现没有显式发送请求字段 `app_branch`；虽然常见客户端对 `public` 分支会省略该字段，本次做了稳妥修正：请求默认显式携带 `app_branch="public"`，并增加 Protobuf smoke assertion。诊断日志记录 AppID、DepotID、ManifestID 和 branch，不记录任何 request code、token 或 key。

**下一步判定：** 重新运行相同 STS2 样本。若仍为 EResult 15，需进一步从 Steam 公开 AppInfo 核对该 Manifest 是否确实属于当前 public branch，以及 AppID/DepotID 对应关系；若参数完全匹配仍被拒绝，则按 Steam 授权限制处理。不得通过复用他人凭证、伪造 request code 或绕过 Steam ownership 检查来解决。


## 13. Dedicated STS2 authorization probe

The generic anonymous CM probe uses a separate public sample (AppID 646570) and must not be treated as proof that STS2 is anonymously authorized. A dedicated non-blocking CI probe now queries the public details for STS2 item `3737335127`, verifies that Steam reports a public, unbanned manifest-backed item, resolves its public `workshopdepot`, and requests a Manifest Request Code for branch `public`. It logs only public identifiers and the EResult; it never logs request codes, CDN tokens or depot keys. This separates a generic transport/protocol smoke test from the actual STS2 authorization result.

 
## 14. Run 169 — STS2 anonymous authorization confirmed denied; user-facing error clarified (2026-12-03)

GitHub Actions Run 169 (47010445612, retry attempt 2) completed successfully on commit 8cdad325c96fecb3cb32020c711205c659bd9395.

- Xcode generic iOS arm64 Release build passed.
- All 31 existing smoke tests passed before the new error-message test was added.
- Direct-download progress/cancellation checks passed.
- Steam directory, public PICS AppInfo and generic anonymous CM manifest probes completed successfully.
- The dedicated STS2 probe again resolved AppID 2868840, DepotID 2868840, ManifestID 6635831939682559514, branch public; anonymous CM Logon succeeded, but ContentServerDirectory.GetManifestRequestCode#1 returned EResult=15 (AccessDenied).
- The run packaged and uploaded an unsigned IPA. Artifact ZIP SHA-256: 5017ed1da6d76d46afd1372dd1670cf0cbd17968074b366ec522e86671347c35; contained IPA SHA-256: 10a8a0cd9fd4857c7fce4705039b727b36075df2ed121299a9a688278ceff69a. This artifact predates the error-message clarification below.
- SteamDB current STS2 depot metadata lists workshopdepot=2868840, while regular platform depots are 2868841/2868842/2868843. This supports the resolved Workshop depot mapping; it does not prove anonymous authorization for an individual Workshop manifest. Reference: https://steamdb.info/app/2868840/depots/
- The item's hcontent_file is the UGC manifest identifier. Do not compare it directly with public game-install manifest IDs for depots 2868841–2868843; those are different depots/content.
- Explicit app_branch=public did not change the STS2 result. The current evidence establishes that the anonymous session is denied; it does not reveal whether Steam's server-side cause is ownership/entitlement or another access check. Do not keep changing protocol fields without new evidence, and do not attempt to bypass the denial.

The app now maps this exact service-method/EResult combination to a clear Chinese error message: Steam denied the Workshop manifest authorization for the anonymous session; the user should verify the public identifiers/branch, and the item cannot currently be downloaded through anonymous SteamPipe. Other service-method errors retain their generic diagnostics. A smoke test covers this mapping.

 
## 15. Public Workshop browsing (2026-12-03)

Added an initial in-app public Workshop browser using Steam Community's public `/workshop/browse/` page, based on the independently inspected WorkshopAndroidDownloader implementation.

- Default browse target remains STS2 AppID 2868840.
- Supports a search query, trending sort, seven-day window, 30 items per page, and manual next-page loading.
- Parser supports both legacy `workshopItem` HTML markup and the current Valve SSR `valve-ssr-data` renderContext shape, including creator-name resolution through PlayerLinkDetails.
- Browse results are metadata only. Opening a result reuses the existing published-file details lookup; the existing download path still enforces public visibility checks and Steam authorization.
- Requests go directly to Steam Community over HTTPS. No third-party proxy, credential relay, or Steam login is introduced.
- Parser smoke tests cover legacy HTML and Valve SSR. Search failures are shown in the UI and logged locally; manual URL/ID lookup remains available as fallback.
- This is an initial browse implementation, not a guarantee that Steam's undocumented HTML structure will remain stable. It should be tested on the iPad against the live STS2 page.

 
## 16. Live public browse probe and parser hardening (2026-12-03)

- Added a non-blocking GitHub Actions live probe against the public STS2 Steam Community Workshop browse page.
- The probe reports parsed item count, pagination state, and only public PublishedFileIDs plus title byte counts; it does not log descriptions, credentials, or download tokens.
- The SSR parser now filters returned records to the requested AppID.
- HTML entity decoding now handles decimal and hexadecimal numeric entities instead of silently deleting them.
- The probe is diagnostic only. A successful browse does not imply SteamPipe manifest authorization; the STS2 EResult=15 result remains separate.

 
## 17. CI live browse invocation correction

The live browse probe now invokes the exact executable produced by the existing smoke-test compilation step (`$RUNNER_TEMP/manifest-parser-tests`). The legacy HTML parser also filters entries to the requested AppID, matching the SSR parser behavior.
