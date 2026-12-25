# Workshop Downloader for iOS

面向 iPhone / iPad 的原生 SwiftUI Steam Workshop 下载器。首要应用场景是《Slay the Spire 2》（STS2，AppID `2868840`），下载协议保持通用。Steam 浏览默认无需登录；应用另提供用户主动发起的 Steam 官方二维码登录，不收集 Steam 密码或 Cookie。刷新令牌默认仅保存在应用进程内；用户明确选择“在此设备记住”后才写入本机 Keychain，也可随时清除。是否能下载具体内容仍由 Steam 服务端授权决定；应用不绕过访问控制、不伪造授权。

## 当前开发状态

- 当前工作仓库：<https://github.com/SX103057/q7m4v9c2-n8x5p1r6>；默认分支为 `main`。
- 当前开发分支：`feat/pics-workshop-depot-integrated`。PR [#2](https://github.com/SX103057/q7m4v9c2-n8x5p1r6/pull/2) 仍为 Draft / Open / Unmerged；未经明确授权不合并、不修改 `main`。
- 当前 `main` HEAD：`f01900b5d8be74e34fc3ac2f611a430ef0d77e97`；工作分支最新 HEAD 请以 PR [#2](https://github.com/SX103057/q7m4v9c2-n8x5p1r6/pull/2) 实时显示为准。
- **最近成功 CI：[Run #669](https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/51191914739)**（应用代码 SHA `80224e127250af74135ee92f71e90928bfc619bd`）。iOS Release 构建成功；88 项 Smoke Tests 全部通过；本地 HTTP 进度/取消与 HTTP 206 部分响应拒绝探针通过，206 测试确认未发布最终文件且未遗留 staging 文件；Steam 目录、PICS AppInfo、匿名 CM、STS2 工坊浏览/依赖、补给站目录/详情/下载描述符在线探测通过。PICS 在线探针 10/10 公开 AppID 取得 AppInfo；STS2 的 AppID `2868840` 与《杀戮尖塔》AppID `646570` 均解析到 `workshopdepot`，但本次日志中的 branch manifest count 为 0、`FreeToDownload` 缺失，不应把它扩大解释为完整分支映射已验证。手动启用的 Supply Station UGC 实际文件传输步骤为 skipped，本轮不计为真实文件传输验证。
- Run [#662](https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/50939920164) 已成功验证任务重启恢复逻辑和旧版历史 JSON 兼容；Run [#660](https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/50938100705) 已成功验证历史删除 journal 与失败恢复。这些是 CI/Smoke Test 结果，不替代 iPad 真机验收。
- 最新未签名 IPA：[Run #669 Artifact #17605491337](https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/51191914739/artifacts/17605491337)，上传 ZIP 大小 1,609,443 bytes；SHA-256：`0a01599e14bc2f9ba35955227f562141cdeb18899764181b0a6123471abd8830`；到期时间为 2026-12-29 23:10:04 UTC。该产物对应应用代码 SHA `80224e127250af74135ee92f71e90928bfc619bd`，属于未签名 IPA，安装前必须签名。
- Steam 7 天、30 天和 365 天排序及分页已在 iPad 验证；30 天和 365 天的第 1、2 页均返回 30 条，滚动锚点验证通过。补给站第 1、2 页的 Steam CM 图片补全均为 30/30，图片成功加载。
- 大型 STS2 Mod `3829924471` 已由用户此前实机测试；前置依赖下载与继续主 Mod 的 UI 流程也已在此前验收。二者都不属于当前强制重测项。
- 补给站 UGC 已有真实文件下载成功记录，包括此前 iPad 对条目 `3851660845` 的 4 文件 / 53 分块 / 约 51.6 MB 下载与完整性验证。不能把 CI 中手动传输步骤的 skipped 误写成 UGC 链路从未验证。
- Steam CDN 授权的 `host` / `vhost` 不一致问题已修复；Manifest 与 Chunk 的 CDN token 请求使用内容 URL 对应的虚拟主机，并有回归 fixture。
- Steam 普通直链的 `file_url` 与 Web API fallback 只接受 HTTPS；初始 URL 和每次重定向均拒绝 HTTP、HTTPS 降级及 URL userinfo。允许跨 CDN 主机 HTTPS 跳转；补给站 DIRECT 仍采用更严格的同源 HTTPS 策略。
- Steam 与补给站下载任务先用 POSIX `mkdir` 原子预留唯一输出目录；`Downloads` 根目录先经 `lstat` 验证再用 `mkdir` 原子创建，拒绝现存和悬空符号链接。失败时只清理本次预留且仍为空的目录。
- Steam 官方二维码登录和按作者快照 / 保存的更新历史选择 Workshop Manifest 版本的代码已接入，并有协议解析与版本匹配 Smoke Tests。真实扫码登录、登录后具体 STS2 内容授权、历史版本选择后的真实下载，尚无当前 PR 的 iPad 实机验收结论；登录不保证突破 Steam 对具体内容的权限限制。
- 下载文件成功但历史 JSON 写入失败时，任务仍标记为已完成，并在任务列表显示“历史记录未保存”警告；该警告跨重启保留。用户可选择“仅移除提示（保留文件）”，不会删除下载文件。
- 历史删除采用可恢复事务：先持久化待删除 journal，再删除该记录追踪的文件、更新索引，最后清理 journal；恢复时验证历史条目身份和路径完全匹配，失败时保留 journal 供下次加载重试。
- 重启恢复不会自动续传：queued 任务恢复为 interrupted；running 任务只有在历史记录中的任务 UUID、来源、来源条目 ID、AppID 和 PublishedFileID 全部匹配时才恢复为 completed，否则恢复为 interrupted。旧版缺少任务 UUID 的历史记录不会被误判为完成。
- 历史记录默认上限仍为 100 条；达到上限后，新下载会在网络请求前被阻止并提示用户整理历史。历史上限导致旧文件失去管理入口的问题仍待确定保留策略，不能默默丢索引或未经确认删除用户文件。
- ZIP 导出已由 Run #664 的 ZIP32 边界修复及 Run #669 的 88 项 Smoke Tests 验证：`maximumPayloadBytes` 限制所有 Mod 原始文件的合计大小，默认 2 GiB，不是最终 ZIP 文件总大小。当前使用 STORE 无压缩 ZIP32，封装开销可能使最终 ZIP 略大于 2 GiB；不支持 ZIP64。Classic ZIP32 的保留 sentinel 值不作为合法长度/偏移使用。导出还会校验 CRC32，并拒绝路径穿越、符号链接、跨下载目录混合打包和超限输入文件。
- 仓库目前为 **Public**，尚未指定项目许可证。公开仓库提交前继续检查密钥、账号凭据和私人数据。

本节是当前状态的权威摘要。下方带有更早日期的验证记录属于历史快照；发生冲突时，以本节、对应日期的项目补充文档和 GitHub 当前分支/Actions 状态为准。

## Workshop 浏览与排序

已接入 Steam Community Workshop 浏览页解析（SSR JSON，兼容旧 HTML fallback）、关键词查询、分页、AppID 过滤和详情查看。STS2 的 9 种排序均已通过 CI 在线探测；iPad 实机已明确验证热门（7 天）、热门（30 天）和热门（365 天），其中 30 天与 365 天排序的第 1、2 页均正常返回 30 项并通过滚动锚点校验。

请求排序由 Steam 服务端决定，客户端保留服务端顺序，不自行重排。公开 SSR 数据可用于展示的指标：
- 累计订阅：`lifetime_subscriptions`
- 累计收藏：`lifetime_favorited`
- 浏览量：`views`

这些指标仅用于信息展示，不代表新增了对应的服务端排序。当前没有确认可用的下载量字段，因此不会把订阅数标成下载量。缺失字段保持为空，不伪造 0。

## 下载来源与能力

### Steam Community

- Steam 公开工坊条目详情查询（AppID + PublishedFileID）。
- Steam PICS AppInfo 解析 `depots.workshopdepot`。
- 匿名 Steam CM 会话、manifest request code、CDN token 与 depot key 请求；可选 Steam 官方二维码登录，登录后用刷新令牌建立账号 CM 会话。密码和 Cookie 不由应用收集；令牌默认仅存内存，只有用户显式选择记住时才保存到本机 Keychain。
- Steam Depot Manifest 解析、chunk 解密/解压、Adler32 / SHA-1 校验及事务式文件组装。
- 普通公开直链下载，应用自有 staging 文件默认上限 256 MiB。
- Steam Manifest 明确返回 AccessDenied 时，持久化为独立失败类型并展示授权拒绝说明；不把普通网络错误误标为授权问题，也不尝试未授权 CDN 回退。
- 支持从 Steam 作者快照或保存的更新历史中解析版本候选，并与当前 Workshop Depot 的真实分支 Manifest 映射匹配后供用户选择；未匹配的快照不会猜测分支。协议和匹配逻辑有 CI 测试，设备端版本选择与下载验收仍需单独确认。

### Spire Supply Station（尖塔补给站）

- 已接入公开目录、条目详情和下载描述符 API。
- 描述符支持 UGC / DIRECT 模式；下载会校验 AppID、PublishedFileID、内容版本和描述符身份。版本记录额外保存描述符 `versionId`（若服务端提供），与 Manifest ID、`contentVersion` 一起作为远端版本身份线索。
- UGC 路径支持 manifest/chunk 获取、CDN token 刷新、文件组装与完整性校验；DIRECT 路径使用受限 HTTPS 下载。
- 下载任务使用独立来源标识和历史记录，不与 Steam Community 来源静默互换。
- 在线已验证：STS2 目录、条目详情、UGC 下载描述符和一个真实 CDN UGC 文件传输可用。Run #410 成功样本 ID `3851749171`，文件数 2、实际输出 1,706,730 bytes、逐文件 SHA-1 校验通过；请求的默认 ID `3847749746` 因超过 32 MiB 探针限制而未传输。
- 已添加手动在线 UGC 传输探针：仅 UGC 模式执行，Manifest/单 Chunk 上限 8 MiB、总解码和输出上限 32 MiB，文件只写入 runner 临时目录，不上传文件内容。Run #410 已实际执行一次，详情见上；当前代码已增加显式清理后的存在性检查，Run #411 验证通过。
- **UGC 模式的真实 CDN 文件传输已对公开小样本完成一次端到端验证。** DIRECT 模式尚未做真实 CDN/文件样本验收；UGC 结果也不代表所有工坊条目都可下载。在线描述符成功与真实文件传输成功仍须分别记录。

### 猫站

猫站与尖塔补给站是不同来源。目前没有把猫站作为独立网络数据源接入本应用；不能把补给站适配器的完成状态说成猫站已接入。

## 任务、历史与文件安全

- 持久化 FIFO 下载队列：单活动传输；取消当前项后保留后续任务；重试从头开始并排到队尾；重启后未完成任务标记为中断，不自动续跑。
- 支持下载进度、取消清理、失败回滚、已完成下载历史与系统分享。
- Steam 工坊详情会读取页面明确标记的 `RequiredItems` 区块，并在下载前以只读列表展示所声明的前置 Mod 和详情链接；列表不可读取与明确为空是两种状态。当前不会自动下载前置项，也不会把合集成员或“依赖此项目的作品”当作当前 Mod 的前置。
- 完成下载时保存来源版本基线：Steam 优先记录 `hcontent_file`/Manifest 标识，缺失时使用远端 `time_updated`；尖塔补给站记录 `contentVersion` 与 Manifest 标识。
- 下载历史中的 Steam/尖塔补给站记录提供只读“检查更新”。Steam 优先比较 `hcontent_file`/Manifest；历史基线本来没有 Manifest 身份时才用远端 `time_updated` 回退。若曾保存 Manifest 身份而远端缺失，只有更新时间明确变晚时提示可能更新，否则返回未知。补给站比较 `contentVersion`、`versionId` 与 Manifest ID。补给站新版令牌使用 `wrev2`，仍兼容读取旧 `wrev1`。已保存的身份字段若远端缺失、旧历史无版本基线或字段无法比较，均显示“无法确认”。检查不会自动覆盖本地文件。
- 已完成下载记录提供逐文件分享入口（最多显示前 3 个文件），并新增“导出完整 Mod ZIP”，可将该记录追踪的全部文件打包后通过 iOS 分享面板导出。
- ZIP 使用流式写入和 CRC32 前后核验；保留 Mod 内部相对路径和 UTF-8 文件名，不包含 App 的 Downloads/item 前缀。当前为 STORE 无压缩 ZIP32；2 GiB 限制针对所有 Mod 原始文件的合计大小，不是最终 ZIP 文件大小；不支持 ZIP64.
- 导出只使用该历史记录登记的普通文件；拒绝路径穿越、符号链接、跨下载目录混合打包和超限归档。ZIP 暂存于应用临时目录，完成后可通过系统分享。
- 删除历史时，只清理受该记录追踪的文件和空目录；保留共享目录、无关下载和未记录文件。
- 历史路径的读取、登记和删除会拒绝符号链接路径，避免内部链接把操作转向另一份文件。路径检查采用逐组件 `lstat`；它不是对所有并发路径替换（TOCTOU）竞态的原子防护。
## 验证边界与已知限制

- 在线公开样本 AppID `646570` 的匿名 CM 登录及 manifest request-code 调用获准；一个公开样本此前完成过 manifest 获取与解析、depot key、VZstd chunk 解码、文件组装、SHA-1 校验及暂存写入。这不代表所有游戏和条目都兼容。
- 本轮 STS2 在线授权探测请求 6 个条目，其中 5 个具备 manifest metadata；5 个 manifest request-code 均返回 `EResult=15 (AccessDenied)`，未获取 STS2 manifest/chunks。必须尊重该访问结果，不使用他人凭据或尝试绕过。
- Steam Community 搜索结果可能命中完整描述，而不只标题、标签或短简介；当前查询结果不应只按标题/标签在本地过滤。
- 当前不支持 VZd / VSZd 增量 patch、暂停/断点续传或并发下载。完整 ZIP 导出为打包导出，不等于压缩下载或安装 Mod。
- 一个公开样本的完整下载成功不等于所有游戏、工坊条目和网络环境均兼容。
- ZIP 导出已通过 CI 的系统 unzip 结构/CRC 检查和 Python zipfile UTF-8 路径、字节一致性测试；尚待 iPad 真机验证分享面板。
- Steam 与补给站来源版本令牌比较、Steam Manifest 缺失回退边界、wrev2 写入/重载、旧 wrev1 兼容、UGC/DIRECT `versionId` 解码、远端身份字段缺失时返回未知，已通过 Run #423 的 72 项 smoke tests。RequiredItems 解析、去重、相对链接、标题清理、当前项排除、区块缺失/显式空列表区分已通过 Run #424 的 73 项 smoke tests。版本检测与真实 Steam 页面前置列表仍待 iPad 真机验收；当前只展示，不自动下载。检测的是来源提供的版本标识或远端更新时间变化，不等于证明文件字节必然不同；重新下载后的文件完整性仍以 SHA-1 等内容校验为准。
- 项目许可证尚未指定。引入第三方代码前必须检查许可和声明要求。

## STS2 文件说明

下载器负责获取和导出文件，不在 iOS 上加载或执行 Mod。STS2 Mod 可能包含 JSON manifest、DLL、PCK 等文件，具体取决于 Mod；下载器保留 manifest 中的相对目录结构，不擅自改名或合并。导出到运行游戏的电脑后，按游戏自身的 Mod 安装方式处理。

## 构建

使用 macOS 与 Xcode 打开 `WorkshopDownloader.xcodeproj`，选择 `WorkshopDownloader` scheme。

```sh
xcodebuild \
  -project WorkshopDownloader.xcodeproj \
  -scheme WorkshopDownloader \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO \
  build
```

GitHub Actions 生成未签名 IPA。安装前需使用用户自己的合法签名方式完成签名。

## 下一步

1. 完成 PR #2 全量差异审查，重点覆盖下载状态、来源隔离、授权边界、文件组装、历史持久化和 ZIP 导出；审查完成前保持 Draft / Open，不合并。
2. 处理历史记录 100 条上限导致旧文件失去管理入口的问题，先确定保留策略，不能默默丢索引，也不能未经确认删除用户文件。
3. 补齐定向设备验收：Steam QR 登录/清除/可选记住会话、历史版本候选选择与实际下载、版本检查、ZIP 分享和 Files 保存、A/B Mod 内容身份、Supply Station 分页滚动、DIRECT 模式真实文件下载。
4. 不重复测试已通过的 Steam 排序、图片 fallback、大型 Mod `3829924471` 和前置流程；只有出现具体回归才重测。
5. 发布前检查 Public 仓库中的密钥/私人数据，确定项目许可证和第三方声明。自动前置、合集、暂停续传、并发和 VZd/VSZd 增量补丁留作后续版本。
