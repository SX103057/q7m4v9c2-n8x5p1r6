# PR #2 代码审查记录

> 本文件是对功能分支的只读静态审查记录。它记录审查时观察到的实现风险，不代表这些问题都已在真机复现，也不代表完整审查已结束。后续批次应追加日期与审查 SHA，不覆盖历史记录。

## 2026-12-24 审查批次

### 审查基线

- 仓库：`SX103057/q7m4v9c2-n8x5p1r6`
- 分支：`feat/pics-workshop-depot-integrated`
- PR：[#2](https://github.com/SX103057/q7m4v9c2-n8x5p1r6/pull/2)，当时仍为 Draft / Open / Unmerged。
- 本批审查代码基线：`0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9`
- 基线 `main`：`f01900b5d8be74e34fc3ac2f611a430ef0d77e97`
- 对应 CI：[#681](https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/51488857933)，匹配该 SHA，iOS Release build 与 89 项 Smoke Tests 成功。
- CI 中实时 Steam / 补给站探测为 non-blocking；手动真实 Supply Station UGC 传输步骤为 skipped。不能仅凭 workflow success 推断所有在线业务流程成功。该轮 STS2 匿名 Manifest 授权仍返回 Steam AccessDenied，未证明 STS2 匿名 SteamPipe 下载成功。
- 审查方式：GitHub 当前分支源码和测试静态检查；未改动应用代码、`main`、PR 状态、分支名、仓库权限或可见性。

### 已确认的实现风险

以下为静态代码路径审查结论，优先级表示建议处理顺序，不表示已观测到线上故障。

#### P2 — 前置流程持久化错误未反馈

`ContentView.swift` 的 `persistPrerequisiteDownloadPlans()` 在写入失败时只设置 `prerequisitePlanStoreError`；当前文件内没有 UI 展示该状态。调用方 `recordPrerequisiteDownloadPlan()` 不返回成功/失败，入队流程仍会继续。因此当前会话中能看到的流程分组可能没有真正落盘，重启后会丢失分组记录，而对应单项下载任务仍可能存在。现有 `testPrerequisiteDownloadPlanStore` 覆盖正常保存/读取、上限和非法记录，不覆盖写入失败后的 UI 与入队行为。

建议：让保存结果成为可检查的返回值；流程计划持久化失败时明确阻止后续流程或降级为显式“未持久化”状态；为 I/O 失败添加测试。

#### P2 — 前置批量入队不是原子操作

`queueMissingPrerequisitesAndCurrent()` 逐个调用 `enqueuePreparedDownload()`，先加入缺失前置，最后才加入当前 Mod。每次任务入队独立保存任务账本；若中途写入失败，之前成功加入的前置任务不会回滚，可能继续执行，而父 Mod 没有加入。错误提示说明当前 Mod 未入队，但未充分说明已有前置任务可能部分入队。应用若在部分入队后退出，重启后也可能只留下零散任务。

建议：实现批量任务事务；若暂不做原子提交，至少将部分成功记录成明确的可恢复状态，并提供安全继续/取消操作。

#### P2 — 启动恢复遇到一次性 I/O 失败后不会在本次进程重试

`ContentView.loadApplicationState()` 在任务恢复完成前设置 `didRestoreTaskState = true`。若下载历史首次读取失败，恢复逻辑收到空历史；后续页面再次出现时因标记已设置而不会重新执行完整恢复。下载页下拉刷新只重新读历史，不重新调用任务恢复/核对。瞬时文件读写故障可能让任务状态在整个应用进程中保持错误，直到重启。

建议：采用 pending / succeeded / failed 恢复状态；成功前允许重试；历史读取失败时不要用空历史完成恢复。

#### P2 — 下载管线没有覆盖整个任务的统一绝对截止时间

各网络步骤有自己的 request/receive 超时，但 CM 节点、Manifest、多个 Chunk、Supply Station 资源与 DIRECT 下载路径没有统一的任务级 deadline。多个候选或多个分块串行时，总耗时可能累加，单次请求未超时不代表整项任务有明确上限。

建议：从任务入口向下传递绝对 deadline；每个子请求按剩余预算限时；验证 deadline 到期会取消当前网络请求和文件写入。

#### P2 — Steam Depot 多文件发布不是进程崩溃原子操作

`SteamDepotFileWriter.writeAllEntries` 能处理普通抛错/取消时的回滚，但多个最终文件逐个发布，进程被系统终止或断电时无法执行回滚。可能留下部分最终目录；在全部文件落盘但历史尚未写入时，也可能留下未被历史索引的完整目录。当前未见覆盖这些孤儿暂存/导出目录的安全启动清理流程。

建议：优先考虑同卷 staging 整目录原子 rename，并设计可恢复标记；清理时必须验证目录归属，不可盲删未知文件。

#### P2 — Depot Key 错误路径的恢复与分类不一致

`requestDepotDecryptionKey()` 在常规 CM directory 加载失败时没有与通用 CM / Manifest 授权路径一致地尝试 last-resort 节点。上层对 Depot Key 获取失败的宽泛捕获可能将原始授权拒绝或传输原因推迟到后续 Manifest/解密错误才暴露。任务列表文案也将拒绝统一描述为“匿名授权”，对已登录会话不够准确。

建议：统一可用 CM 候选与时间预算策略；保留并上报原始失败分类；区分匿名与已登录会话。

#### P2 — 下载历史容量策略会影响新任务与旧文件管理

历史容量达到上限时，新任务可能被阻止；删除历史条目又会删除该记录管理的本地文件。需要明确区分“删除索引但保留文件”与“删除记录并删除文件”的用户意图，不能让文件管理入口因容量问题意外消失。

建议：先定义清晰的数据保留策略，再实现容量治理；未经用户确认不得默默删文件或丢弃索引。

#### P3 — 前置流程卡片可能因任务记录被回收而永久显示等待

任务账本到达上限后可回收普通终态任务；前置流程计划则单独持久化。当前 `WorkshopPrerequisiteDownloadPlanView` 只从任务记录推断父任务状态，`isFinished` 依赖父任务记录仍存在，且“收起本次流程”只在识别为终态时出现。父任务记录被回收后，即使历史中仍有完成记录，卡片也可能退回“等待加入当前 Mod 任务”，且缺少可见的收起入口。

建议：流程视图使用稳定的任务 UUID/历史身份核对完成状态；父任务记录被回收时保留终态快照或允许用户安全收起。

#### P3 — 版本解析完成后可能弹出已关闭条目的旧版本选择页

`startWorkshopDepotDownload()` 启动未保存/未取消的异步任务；`resolveSteamWorkshopVersions()` 经多次网络 await 后直接写入 `steamWorkshopVersionSelection`，未再次确认当前详情仍是同一 AppID + PublishedFileID。用户在解析期间关闭详情，旧请求完成后仍可能弹出旧条目的版本选择 sheet。

建议：保存并取消 resolver Task；发布结果前核对当前详情身份和 sheet 生命周期。

### P3 — 当前状态文档过时或与实现不一致

- `README.md` 仍以 CI #669、88 项测试、旧应用 SHA 和旧 Artifact 作为最新状态；审查基线已推进至 CI #681、89 项测试和 SHA `0e52ecb`。
- `PROJECT_CONTEXT.md` 当前摘要仍写 CI #669 / 88 项测试 / 旧应用 SHA；日期标题也落后于审查日期。
- `docs/STS2_PRODUCT_REQUIREMENTS.md` 开头仍将 Steam Community HTML/SSR 描述为主要浏览路径，并将功能限制在 7 天排序；当前实现已优先使用 Steam CM QueryFiles，并支持 7/30/365 天排序。其开发顺序仍把依赖和版本检测列作未来工作，与当前实现及既有验收记录不一致。
- `docs/STEAM_UGC_PROTOCOL.md` 的 Supply Station 小节仍称当前适配器默认未配置；当前 UI 已使用 `SupplyStationAPIClient` 与下载 handler。文档前部关于 Manifest parser 尚未实现解密/解压/组装的文字属于早期状态，后续第 13 节已有实现状态更正，但文档开头未明确要求读者以更正段落为准。
- 多份带日期的历史补充记录包含旧实现/旧 CI 状态。这些历史记录不应删除；需要更新的是当前摘要，并标明历史段落的时间边界。

建议：只更新当前状态摘要和过时的现状评论，保留日期化历史记录。

#### P3 — Workshop 预览图片 URL 接受范围不一致

部分 Steam 详情 / HTML / SSR 解析路径与预览加载视图允许 HTTP URL，而另一些解析路径只接受 HTTPS；加载端也未统一拒绝 URL userinfo。这影响的是图片预览链路，不代表 Steam 文件下载路径也允许 HTTP。应统一解析与加载策略。

#### P3 — 诊断日志按 Chunk 重复改写整个日志文件

每个 UGC Chunk 处理前后都会写日志；当前 append 实现会读取已有日志、拼接后再原子重写，日志最大约 1 MiB。大量 Chunk 时会放大磁盘 I/O。尚无真机基准证明出现可感知卡顿，因此记录为性能风险而非已复现故障。

### 本批未发现新的问题

- Steam 浏览响应提交受单请求 in-flight guard 约束；Steam 预览结果应用前核对 source / AppID / page / query / sort。
- Supply Station 目录预览结果核对 AppID / page / query / sort；详情和预览补充结果核对当前 AppID + PublishedFileID。
- Steam 详情补充结果会核对当前详情条目身份。
- Steam QR 登录由视图 `.task` 启动轮询，支持取消路径；登录令牌不进入任务记录或诊断日志。
- 前置依赖图展开有总时限、深度/数量/并发上限；无法核实的依赖保持未验证，不假定为空。

### 后续审查范围

本记录不表示 PR #2 全量审查已经完成。仍需继续核对剩余差异文件、协议解析边界、测试夹具/测试覆盖、工程设置及各模块间的调用关系。CI 通过只验证 CI 实际执行的编译和测试范围，不替代 SwiftUI 真机交互、登录和授权内容下载验收。


## 2026-12-24 续审批次

### 审查基线与状态

- 本批只读审查基线：当前文档分支 HEAD `4457cb246bcfabf8fc82833d1bbe7cae4b7126ce`；应用代码仍以 CI #681 已验证的 `0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9` 为准。
- PR #2 仍为 Draft / Open / Unmerged；base/main 为 `f01900b5d8be74e34fc3ac2f611a430ef0d77e97`。本批未改应用代码或 `main`。
- 已核对当前 Xcode 工程只有一个 Application target；CI 通过 `swiftc` 单独编译并运行 `Tests/ManifestParserSmokeTests.swift`。因此 89 项 Smoke Tests 不是 XCTest / SwiftUI UI 自动化测试，不能覆盖 SwiftUI sheet 生命周期、实际布局、交互状态和真机呈现竞态。

### 新增确认的文档问题

#### P3 — README 将前置依赖流程描述为只读展示，已落后于当前功能

`README.md` 的“任务、历史与文件安全”仍称前置项目只展示、不自动下载。当前 `ContentView` 已提供用户主动选择“下载缺失前置并继续当前 Mod”的流程；确认后会准备缺失前置并将前置及当前 Mod 加入队列。README 也只描述页面 RequiredItems 区块，没有准确说明当前 Steam CM 结构化查询与页面 fallback 的分工。用户按 README 理解功能时会误以为没有可选的前置下载流程。

建议：将行为表述为“默认先检查并展示；用户明确选择后才将缺失前置与当前 Mod 加入队列”，并注明 CM / 页面数据源及不可验证状态。

#### P3 — STS2 产品需求文档的验证矩阵与开发顺序仍停留在早期阶段

`docs/STS2_PRODUCT_REQUIREMENTS.md` 的第 5、6、7 节仍把 STS2 专项验证、依赖关系提示与更新检测列为未完成/未来工作；但当前分支已实现来源版本检查、RequiredItems 读取、依赖图展开和用户确认后的队列编排，且其中部分流程已由用户验收。该文档第 1 节也仍把 Steam Community HTML/SSR 描述成公开浏览主路径，没有反映 CM QueryFiles 的当前优先路径。它不是带日期的历史日志，容易被误读为当前状态。

建议：同步当前能力与验证边界，将尚未验收的真机项单独列出；保留历史日期记录，不将 CI 在线探测写成真实下载验收。

#### P3 — Steam UGC 协议文档仍将已启用的 Supply Station 适配器标成未配置

`docs/STEAM_UGC_PROTOCOL.md` 第 2.3 节称默认适配器未配置、尚未接入；当前分支实际通过 `SupplyStationAPIClient`、`SupplyStationDownloadSession` 和来源专用 task handler 执行目录、详情、descriptor、UGC / DIRECT 下载。该段属于当前边界说明而非历史记录，结论已不正确。

建议：改为说明已接入的公开 API / 下载实现和实际授权边界，并保留不调用未公开 Steam 凭据或私有授权端点的原则。

### CI 与真机验证边界补充

- 当前 `.github/workflows/ios-build.yml` 的实时探测步骤均设置 `continue-on-error: true`，包括手动触发的真实 Supply Station UGC 文件传输步骤。因此 workflow 总体为 success 只要求构建、Smoke Tests、本地 HTTP 集成和打包步骤成功；在线 Steam / Supply Station 探测及人工 UGC 传输必须分别查看日志结果，不能从绿色徽标推断成功。
- 手动 UGC 探针会优先尝试输入的 PublishedFileID；若 descriptor 不完整或超过 32 MiB，会扫描目录并最多检查 24 个候选条目，选取合规的小样本。故确认真实传输时必须查看日志中的最终 selected PublishedFileID 和 `LIVE SUPPLY STATION UGC TRANSFER SUCCESS`，不能把 workflow success 或默认输入 ID 本身当作目标条目已成功下载的证明。
- 本批检查了本地 HTTP 测试服务器的 200 / 404 / 206、已知长度 / chunked 上限与慢速取消 fixture；没有发现新的服务器实现缺陷。Supply Station UGC / DIRECT 有 mock HTTP 端到端 handler 测试，但这些测试仍不替代实际 provider transfer 或 SwiftUI 真机交互。

### 本批未发现新的应用代码缺陷

本批重点检查 CI 触发/失败策略、命令行 Smoke Test 组织、测试服务器和当前状态文档。新增的应用功能缺陷暂未确认；此前列出的 P2 / P3 风险仍未修复，尤其是前置计划持久化错误未反馈、批量入队部分成功、启动恢复不可重试、整任务缺少绝对 deadline、文件发布非崩溃原子，以及版本选择 sheet 生命周期竞态。

### 后续审查范围

全量 PR 审查仍未完成。尚需完成所有剩余差异的跨模块复核，尤其是协议响应与错误分类、PICS depot 映射缺失边界、ZIP 导出取消 / crash 情况、直接下载与 Supply Station DIRECT 的边界、公共仓库敏感信息检查。PR #2 继续保持 Draft / Open / Unmerged，未经用户明确授权不合并。


## 2026-12-24 续审批次（二）

### 审查基线与边界

- 审查时 PR 分支文档 HEAD：`d18c2ef8cb5e9c99461c62863403d2dc1c6e4210`；本轮检查的应用代码文件仍属于此前应用代码基线，最近一次对应构建验证为 CI #681 / SHA `0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9`。当前文档提交不触发应用构建。
- PR #2 仍为 Draft / Open / Unmerged；base/main 为 `f01900b5d8be74e34fc3ac2f611a430ef0d77e97`。本轮未改应用代码或 main。
- 本批重点核对 Supply Station UGC 重定向代理、Steam CDN 授权 URL、AppInfo 版本映射、ZIP 导出和公共分支敏感信息。

### 新增风险

#### P2 — Supply Station UGC 的任务级重定向策略弱于预期的同源限制

`SupplyStationDownloadSession.swift` 在第 77 行为 URLSession 设置了 `SupplyStationCDNRedirectDelegate`，该代理只允许同源 HTTPS 重定向。但其 `requestBytes()`（约第 249–274 行）调用 `SteamContentDirectoryClient.boundedResponse()` 时没有传入 `redirectPolicy`，因此使用默认的 `.preventHTTPSDowngrade`。

`SteamContentDirectoryClient.swift` 第 329–344 行显示，`boundedResponse()` 会自行创建 `SteamCDNRedirectDelegate`，并将其作为 `session.bytes(for:delegate:)` 的任务级 delegate。默认策略 `.preventHTTPSDowngrade` 只拒绝 HTTPS 降级到 HTTP，并允许 HTTPS 跳转到其他主机。Supply Station 的 descriptor query / 刷新后的 CDN token query 会被写入资源 URL，因此跨主机 HTTPS 重定向若携带该 query，存在把授权参数发往其他主机的风险。

Apple 的 URLSession 文档说明，`bytes(for:delegate:)` 的 `delegate` 参数接收该传输任务的生命周期和认证回调；任务级 delegate 可先于 session delegate 拦截任务回调。当前不能把 session 上配置的更严格代理当作已验证的唯一保护层。现有 Smoke Tests 检查了通用 Steam CDN 重定向策略与 DIRECT 下载策略，但没有覆盖 Supply Station UGC 这一实际 async 请求调用链。

**重要限定：**这是由当前参数传递与策略差异确认的静态安全风险；本轮没有观察到真实跨域跳转，也没有证据表明任何真实 CDN token 已经泄露。不能把潜在风险描述成已发生的泄露。

建议：在 Supply Station `requestBytes()` 调用 `boundedResponse()` 时显式传入 `.sameOriginHTTPS`；增加真实 URLSession 本地重定向集成测试，分别验证同源 HTTPS 可通过、跨主机 HTTPS、HTTP 降级和 userinfo 重定向均被拒绝，并验证 query token 不会离开原始 origin。

### 本批核验结果

- Steam CDN 初始请求可依目录能力使用 HTTP / HTTPS，但含 Manifest Request Code 或 CDN auth query 的候选 URL 被限制为 HTTPS；请求代码/Token 路径使用同源 HTTPS 重定向策略。本批没有发现 Steam CDN 授权参数被代码主动放入 HTTP 请求的路径。
- Steam 的普通 file_url 下载调用显式使用 `.httpsOnly`；Supply Station DIRECT 显式使用 `.sameOriginHTTPS`。未发现生产调用方使用 DownloadManager 默认的宽松 `.allowAny` 策略。
- Steam AppInfo / KV 解析器具备 payload、token 数量、嵌套深度和 token 长度限制，并拒绝重复键；版本解析对未确认中间分支范围的候选明确标记为未验证，没有擅自推断完整分支顺序。
- ZIP 导出使用流式写入、ZIP32 上限、路径校验和 CRC 二次校验；异常抛出时会删除本次 ZIP。进程强制退出时未完成 ZIP 仍可能留在临时目录，此点并入此前“孤儿暂存/导出文件缺少安全恢复清理”的既有风险，不重复计为新缺陷。
- 对本 PR 变更的 Swift 源码、测试、配置和文档做了高置信度凭证模式扫描。未发现私钥块、常见 GitHub/AWS/Google/API key、Bearer token 或真实 Steam cookie 字面量。命中的 `sessionID` 是变量名；测试中命中的 Cookie 值为明显的合成 fixture（如 session-secret / login-secret）。这只是静态模式扫描，不能代替 GitHub Secret Scanning，也不代表覆盖所有可能的凭证格式。

### 后续审查范围

全量审查仍未结束。还需继续完成剩余差异的协议字段/错误分类、PICS depot 映射与下载执行链交叉核对、工程配置与所有文档的时间边界检查。PR #2 继续保持 Draft / Open / Unmerged；未经用户明确授权不合并。


## 2026-12-24 续审批次（三）

### 审查基线

- PR #2 当前分支在本批开始时 HEAD：`32591272d7d1d6f0f11bd5f4dc7d11a93cdec5f5`；状态仍为 Draft / Open / Unmerged，base/main 为 `f01900b5d8be74e34fc3ac2f611a430ef0d77e97`。
- 对比 `0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9` 到此前文档 HEAD `d18c2ef8cb5e9c99461c62863403d2dc1c6e4210`，GitHub Compare 显示只有审查记录文档变化；`d18c2ef8` 到 `32591272` 也只有 `docs/PR2_CODE_REVIEW_LOG.md` 变化。故本批审查的应用代码与最近一次 CI #681 所验证的应用代码基线一致，未发现其后追加的未审查应用代码提交。
- 本批继续只读检查 PICS、Manifest Request Code、Depot Key、Manifest 解密和任务错误分类。未改应用代码或 main。

### 已确认风险的进一步定位

#### P2 — Depot Key 请求缺少 CM 备用节点回退，且明确失败原因被上层吞并

1. `requestManifestRequestCode()` 使用通用 `performServiceMethod()`。该通用方法在 CM directory 不可用时会尝试 `lastResortCMServers`。
2. `requestDepotDecryptionKey()` 却直接执行 `loadCMServers()`，若 CM directory 请求失败即退出，没有同样的备用节点路径。即使前一步已成功获取 Manifest Request Code，也可能在 Depot Key 阶段因为目录 API 暂时不可用而失败。
3. Depot Key 请求若收到 Steam 明确拒绝，会抛出 `.depotKeyRejected(result)`。但 `SteamContentDirectoryClient.downloadAndSaveDepot()` 使用宽泛 `catch` 将所有 Depot Key 错误转换为 `depotKey = nil`，并继续处理 Manifest。
4. 如果文件名加密，`preparingForDownload(depotKey: nil)` 最终会报“manifest filenames are encrypted but the depot key is unavailable”；如果文件名未加密但 chunk 本身加密，chunk decoder 会报“chunk is encrypted or has an unsupported format, but no depot key was provided”。这两条都没有保留原始 Steam `EResult` / 传输失败原因。
5. 当前 UI 仅把 Manifest Request Code 方法返回的精确 AccessDenied（EResult 15）映射为 `steamAuthorizationDenied`；Depot Key 的 `.depotKeyRejected(15)` 不会进入该分类。现有 Smoke Tests 覆盖 Manifest Request Code AccessDenied 分类，但没有覆盖 Depot Key 目录故障备用节点、Depot Key AccessDenied 向 UI 传播的独立回归测试。当前只有可选实时诊断探针会调用 Depot Key 请求。

建议：将 Depot Key 请求接入与其他 CM 关键操作一致的备用节点策略；保留明确的授权拒绝并停止不必要的后续阶段，或至少将原始原因与后续需要密钥的错误关联显示；为 CM directory 失败、备用节点成功/失败、Depot Key EResult=15 增加可确定的测试。该风险不是 Steam 授权绕过问题，不能通过跳过授权检查来处理。

#### P3 — Steam AccessDenied 的任务 UI 文案固定称为“匿名”，但下载可能使用已登录会话

`SteamAnonymousDownloadTaskHandler.execute()` 在调用 `downloadAndSaveDepot()` 时构造的 CM client 会传入 `SteamAccountSessionVault.shared.current()`。因此 `requestManifestRequestCode()` 既可能通过匿名 CM 请求，也可能通过已登录账号会话请求。当前 UI 对 `isManifestAccessDenied` 一律显示“Steam 拒绝了匿名下载授权”，并解释为“当前匿名访问权限未获 Steam 授权”。当错误来自已登录会话时，该文案不准确，可能让用户误以为应用没有使用当前账号。

建议：文案改为“Steam 拒绝了当前会话的下载授权（AccessDenied）”；若需要进一步区分匿名/已登录，应把请求会话类型纳入受控的错误上下文，而不是根据错误类型猜测。

### PICS Workshop 版本兼容性核对

- Steam 官方 Steamworks 文档说明，Workshop 的最小/最大兼容边界是 Beta 分支名称；需要游戏开发者在 SteamPipe > Builds 中维护分支顺序，才能正确表达跨多个分支的范围（官方文档：https://partner.steamgames.com/doc/features/workshop/itemversioning）。
- 当前 resolver 对无边界版本、精确分支版本进行匹配；对非精确范围只列出明确命名的端点，并增加 `unverifiedRangeCount`，不把未知顺序的中间分支擅自判为兼容。Smoke Test 明确断言该行为。因此本轮不将它列为缺陷；它是保守且可解释的限制。
- `game_branch_min/max` 不应与 Workshop 内容自身的 Manifest ID 或 App Depot manifest ID 混用。当前候选保留作者快照的 Mod manifest ID，分支只作为授权请求上下文；没有发现把游戏 App manifest ID 直接当作 Mod 内容 manifest ID 的路径。

### 本批总结

- Depot Key 缺少 fallback 和错误原因被吞并的既有 P2 风险得到更精确的调用路径和影响条件确认。
- 新增 P3 任务状态文案不区分匿名/已登录 CM 会话的问题。
- PICS 分支范围处理经 Steam 官方文档对照后，当前保守实现未发现错误，不新增缺陷。
- CI #681 仍是最近一次应用代码验证；当前应用代码与该基线一致。CI 绿色不代表 Steam 对目标 Depot 的授权一定成功。

### 后续审查范围

继续检查剩余测试覆盖、工程配置、Steam UGC 文件写入与 Supply Station 调用边界，并确认 README / PROJECT_CONTEXT / 协议说明的当前状态摘要。PR #2 保持 Draft / Open / Unmerged；未经用户明确授权不合并。


## 2026-12-24 续审批次（四）

### 审查基线

- 本批审查时 PR #2 HEAD：`05433d0fe3509f1f5e6bb2fe1790fb8dc7c7f9a3`；base/main：`f01900b5d8be74e34fc3ac2f611a430ef0d77e97`。PR 仍为 Draft / Open / Unmerged。
- Xcode 工程、CI workflow、Smoke Test 入口与测试函数、README、PROJECT_CONTEXT、STS2 产品需求、Steam UGC 协议文档已核对。
- 未修改应用代码、工程配置或 main。

### 工程设置结论

- 当前 Xcode 工程只有一个 `WorkshopDownloader` iOS Application target；没有独立 XCTest target、`XCTest` test bundle、SwiftUI UI test target 或测试 target dependency。
- Deployment Target 为 iOS 16.0；Swift language version 为 5.0；设备族为 iPhone / iPad（`TARGETED_DEVICE_FAMILY=1,2`）；Debug/Release target 均设置 `CODE_SIGNING_ALLOWED=NO`。这与当前“远程构建未签名 IPA、由用户自行合法签名安装”的交付边界一致，不是应用构建缺陷。
- 唯一远程 SPM 依赖为 `meta/zstd`，工程使用 `exactVersion=1.5.7`；CZlib / CLZMA 为仓库内 Vendor 源码。没有发现浮动的 zstd 版本范围。
- Workflow 用 `xcodebuild` 构建完整 Release app；另用 `swiftc` 编译一组协议、下载、存储、Manifest、Supply Station handler 源文件与命令行 Smoke Test 程序。该独立编译不包含 SwiftUI `ContentView.swift`，但完整应用仍由前面的 Xcode Release build 编译。不要将命令行 Smoke Test 描述为 XCTest 或 UI 测试。
- Smoke Test 源码中定义了 89 个 `test...` 函数；主入口实际调用 89 次，89 个函数全部被调用，没有发现遗漏、重复或调用了不存在的测试函数。
- Workflow 中实时 Steam / PICS / CM / Supply Station 探测步骤设置 `continue-on-error: true`；真实 Supply Station UGC 传输还需手动触发。因此 workflow 总体 success 不能自动推出每项在线业务探测或真实 UGC 文件传输成功。

### 文档现状复核

- `README.md` 当前开发状态摘要仍引用 CI #669 / 88 Smoke Tests / 应用 SHA `80224e127...`；当前应用代码审查基线已是 CI #681 / 89 Smoke Tests / SHA `0e52ecb5...`。README 内已经记载的旧 CI 和真机测试历史应保留；需要更新的是“最近成功 CI”和当前构建产物摘要。
- `PROJECT_CONTEXT.md` 第 5 节与第 9 节标记为截至 2026-12-23，但仍把 CI #669、88 tests、SHA `80224e127...` 写作最新当前状态。该文件声称第 5、9 节是权威当前摘要，故这个过时信息会误导后续协作者；历史日期记录无需删除。
- `docs/STS2_PRODUCT_REQUIREMENTS.md` 第 1 节仍把 Steam Community HTML/SSR 作为公开浏览主路径并只描述 7 天排序；第 6 节仍把依赖提示列为未来工作；第 7 节说当前版本尚未实现可靠依赖识别。当前应用已优先使用 Steam CM QueryFiles、支持 7/30/365 天，并实现了基于 RequiredItems 的依赖检查、图展开和用户确认后的队列编排。因此这份未标记为历史的“需求/验收计划”仍有实质性状态陈旧问题。应同步当前功能边界和仍未验收的部分，不要删除合集与运行依赖不同的安全区分。
- `docs/STEAM_UGC_PROTOCOL.md` 第 2.3 节仍称 Supply Station 默认适配器未配置，且要求未来才接入；当前 `SupplyStationAPIClient`、`SupplyStationDownloadTaskHandler` 与 `SupplyStationDownloadSession` 已在默认任务执行器链路中注册，处理 UGC 与 DIRECT。第 13 节标记为权威更正，但没有覆盖第 2.3 节的 Supply Station 状态；旧第 5/7 节仍含早期“尚未实现”的文字，后续更正只部分覆盖。用户或协作者按前部内容阅读会得到错误当前状态。仅需修正当前实现摘要，保留日期化协议研究和旧实现历史。
- 上述 README / PROJECT_CONTEXT / STS2 requirements / Steam UGC protocol 的陈旧状态之前已列入 P3 文档风险；本批确认问题仍在，未把它们重复统计成新的应用代码缺陷。

### 覆盖边界与未发现项

- 现有测试确实调用了 89 个函数，覆盖 Manifest 解码/写入、ZIP exporter、任务与历史存储、Steam 协议、PICS parser、版本 resolver、Supply Station UGC/DIRECT mock HTTP handler 等。
- 仍没有 Xcode UI automation，也没有真实的 Supply Station UGC cross-origin redirect integration test；这与此前记录的重定向策略差异 P2 相吻合。
- 本轮没有确认新的应用代码缺陷。工程设置本身未发现构建阻断项；需要处理的是前述 P2 调用路径风险与 P3 当前文档摘要陈旧问题。

### 下一步审查

继续核对下载队列到来源 handler 的身份/授权/历史写入交叉路径，以及所有尚未覆盖的 PR diff 文档边界。完整审查尚未结束。PR #2 保持 Draft / Open / Unmerged；未经用户明确授权不合并。


## 2026-12-24 续审批次（五）

### 审查基线与范围

- PR #2 当前 HEAD：`69d830fd9345b82352a4fa37ef1258e89026bc0e`；base/main：`f01900b5d8be74e34fc3ac2f611a430ef0d77e97`。本批开始时 PR 为 Draft / Open / Unmerged，GitHub 返回 `mergeable=true`。
- 本批只读核对 `DownloadTaskExecutor.swift`、`DownloadTaskStore.swift`、`DownloadHistoryStore.swift`、`SupplyStationDownloadTaskHandler.swift`、`SteamWorkshopClient.swift`、`SupplyStationAPIClient.swift`、`SupplyStationModels.swift`、`SteamCMProtocol.swift`、`SteamCMAnonymousClient.swift`、`ContentView.swift` 及相关 Smoke Tests。
- 本批仅允许追加本审查文档；未改应用代码、main、PR 状态、分支名或仓库权限。

### 身份、来源和授权边界核验

- Steam 执行器要求任务来源为 `steamAnonymous`，AppID / PublishedFileID 均为有效正整数，并要求 `sourceItemID == publishedFileID`；然后按记录标识重新查询条目，不直接使用队列中缓存的详情执行下载。
- Steam CM 详情路径会核对返回的 PublishedFileID 与请求 ID 完全相等，并拒绝非公开、已封禁或缺少下载必要字段的条目。
- Supply Station 执行器要求任务来源为 `supplyStation`，AppID / PublishedFileID 有效且 `sourceItemID == publishedFileID`。描述符接口接收任务中的两个标识，`SupplyStationDescriptor.validated(for:publishedFileID:)` 再次要求描述符返回值与请求的 AppID / PublishedFileID 一致，并验证过期时间、下载模式和端点。身份不匹配会在下载前失败。
- 默认执行器按 `WorkshopSourceKind` 独立分派；未知来源失败关闭，不会自动发给 Steam handler。历史匹配与启动恢复也要求来源一致，避免 Steam 与 Supply Station 发布相同 AppID / PublishedFileID 时互相认领。
- 任务启动恢复采用更严格的证明条件：必须同时匹配 task UUID、source、sourceItemID、appID、publishedFileID；同一 Mod 的另一条任务、旧历史（没有 task UUID）或其他来源的历史均不能把 running 任务错误标记为 completed。对应回归测试已覆盖重复任务与跨来源场景。
- 重试仅允许从 failed / cancelled / interrupted 转回 queued；attempt 递增、queueOrder 更新，但原任务来源、条目标识、下载 method 以及 Steam branch / manifest 选择保留。完成任务不会通过该接口重新排队。活动任务有独立取消路径，不能通过删除终态任务接口直接从任务账本移除。
- 历史删除采用持久化 journal：先写删除意图，再仅删除该历史项列出的安全相对路径，随后更新历史索引并清除 journal；启动读取时会恢复未完成删除。成功删除历史后再按 source-qualified identity 清理对应 completed task。该调用链没有发现新的跨来源误删路径。
- 任务账本和前置流程快照只持久化标识、状态与展示信息，不包含 URL / token / Steam 登录凭证。Steam refresh token 由单独的 `SteamAccountSessionVault` 管理；选择记住时写入 Keychain，访问级别为 `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`；不选择记住时删除 Keychain 项但当前会话仍可暂存在内存。下载任务在执行时才读取当前会话。本批没有发现凭证写入任务 JSON、历史 JSON 或诊断日志的新增路径。

### 新增发现

#### P3 — Steam Web API 详情回退路径没有核对响应条目的 PublishedFileID

`SteamWorkshopClient.fetchDetails(appID:publishedFileID:)` 的首选 Steam CM 路径会显式验证 `cmDetail.publishedFileID == numericFileID`。但当 CM 路径失败并回退到 Steam Web API 时，代码只读取 `publishedfiledetails.first`，核对 `result == 1`、可见性和封禁状态，然后把请求时的 `normalizedAppID` / `normalizedFileID` 写入返回的 `SteamWorkshopItemDetails`；没有读取并核对 API 响应自身的 `publishedfileid` 字段。

因此，如果 Web API 在异常、错配或非预期响应情况下返回了另一条记录，后续流程可能把该记录的 file_url / consumer_app_id 等信息当成当前请求条目使用，并将下载历史标记成请求 ID。请求本身带有 `itemcount=1` 和指定 PublishedFileID，故这不是已观察到的线上错配，也没有证据表明 Steam 正常响应会这样做；这是回退路径缺少与 CM 路径一致的身份校验，属于低概率防御性完整性风险。

建议：解析响应中的 `publishedfileid`，要求它可解析为正 UInt64 且严格等于请求的 `numericFileID`，否则抛出 invalid response / identity mismatch；增加一个 Web API mock 回归用例，令第一条响应记录的 ID 与请求 ID 不同，断言不会产生可下载详情。当前 Smoke Tests 覆盖 Steam handler 的任务记录身份检查和 CM 详情解析，但未发现对 `fetchDetails` Web API 回退响应 ID 错配的独立测试。

### 未发现新的任务状态 / 历史问题

- 本批没有发现重试时丢失已选 Steam branch / manifest、source 分流串线、运行中任务被终态删除、或历史删除误删其他来源文件的新路径。
- 先前已记录的启动恢复失败后本轮不重试、跨调用实例缺少统一文件锁、下载任务总时限不足等事项仍按既有风险跟踪；本批不重复计为新增问题。
- 前述 Supply Station UGC 任务级重定向策略不一致（P2）与 Depot Key fallback / 错误吞并（P2）仍未由本批检查消除；本批没有把它们重新描述为已发生的泄露或授权绕过。

### 本批结论与后续

- 来源隔离、任务身份校验、Supply Station 描述符绑定、重试字段保留、按 task UUID 恢复完成状态、历史删除 journal 和 Steam Keychain 凭证隔离均有明确代码实现；本批未发现这些环节的新缺陷。
- 新增一个 P3：Steam Web API 详情回退路径缺少响应 PublishedFileID 与请求 ID 的一致性校验；这是静态防御性风险，未观察到真实错配。
- PR #2 继续保持 Draft / Open / Unmerged；未经用户明确授权不合并。后续继续检查剩余 diff 与已有 P2/P3 风险，不改应用代码。


## 2026-12-25 续审批次（六）

### 审查基线

- PR #2 当前 HEAD：fc7b948a087db518cffe35abc6b03da04aa2a1bf；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。本批复核时 PR 为 Draft / Open / Unmerged，GitHub 返回 mergeable=true。
- 对比最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9 与当前分支，6 个后续提交均只涉及 docs/PR2_CODE_REVIEW_LOG.md；未发现新增应用代码提交。
- 本批只读检查 SupplyStationDownloadSession.swift、SteamContentDirectoryClient.swift、SteamCMAnonymousClient.swift、SteamCMProtocol.swift、DownloadManager.swift 与 Supply Station / CDN / CM 测试代码。仅追加本审查记录，不更改应用代码、main 或 PR 状态。

### P2 生产调用链与测试覆盖再次核验

#### Supply Station UGC CDN 重定向策略差异仍然存在

- SupplyStationDownloadSession.init 为其 URLSession 设置了 SupplyStationCDNRedirectDelegate，该代理调用 DownloadRedirectPolicy.sameOriginHTTPS，设计意图是只允许保持同一 HTTPS origin 的重定向。
- 但实际资源请求 requestBytes() 调用 SteamContentDirectoryClient.boundedResponse() 时没有提供 redirectPolicy 参数。
- boundedResponse() 的默认值为 .preventHTTPSDowngrade，并且它会创建一个新的 SteamCDNRedirectDelegate，通过 session.bytes(for:delegate:) 把该代理显式绑定到当前任务。该任务级代理的策略只防 HTTPS 降级，不拒绝跨主机 HTTPS 跳转，因而弱于 Supply Station session delegate 所表达的同源意图。
- Supply Station 的 endpoint query / 刷新后的 token query 会被组合进 Manifest 和 chunk 资源 URL。若 CDN 返回跨主机 HTTPS 重定向，并将授权 query 保留到跳转请求，参数可能被发送到原 origin 之外。当前证据确认的是重定向策略差异和潜在风险；没有实际跨域重定向记录，也没有已泄露真实令牌的证据。
- 测试 testSteamCDNRedirectHandling 直接调用 SteamCDNRedirectDelegate，证明该代理的 .sameOriginHTTPS 策略本身会拒绝跨主机 HTTPS、降级和 URL userinfo；但它没有经过 Supply Station 的 requestBytes -> boundedResponse -> URLSession.bytes(delegate:) 实际生产调用链。testSupplyStationUGCSessionRefreshesCDNToken 与 testSupplyStationUGCHandlerEndToEndWithMockHTTP 测试 token 刷新、manifest/chunk 请求和文件组装，但 mock 返回的是直接 HTTP 响应，没有构造 3xx Location 跳转。因此真实调用路径的 redirect policy 回归覆盖仍缺失。
- 建议：Supply Station 的 requestBytes() 显式传入 .sameOriginHTTPS；新增端到端 URLSession redirect 测试，确保同源 HTTPS 成功、跨主机 HTTPS / HTTP 降级 / userinfo 目标被拒绝，并断言授权 query 不会离开原始 origin。

#### Steam Depot Key 缺少 CM 目录备用回退且拒绝错误被上层吞并

- requestDepotDecryptionKey() 直接执行 loadCMServers()，目录 API 抛错会直接传播；目录返回空数组也直接抛 noCMServers。该方法没有像通用 performServiceMethod() 一样，在 CM directory 不可用或无结果时切换到 lastResortCMServers。
- 获得目录后，它会遍历目录提供的候选 CM；对 anonymousLogonRejected、authenticatedLogonRejected、depotKeyRejected、serviceMethodRejected 这类明确授权/服务拒绝会停止尝试其他节点。这种错误分类本身与“明确拒绝不应通过换节点规避”的边界一致；尚缺的是目录不可用时的受控可用性回退。
- SteamContentDirectoryClient.downloadAndSaveDepot() 在获取 Depot Key 时对除取消之外的所有错误执行宽泛 catch，设置 depotKey=nil 并继续；其中也包括 Steam 明确返回的 Depot Key EResult 拒绝。若实际内容需要 Depot Key，之后只会在 Manifest 文件名准备或 chunk 解密阶段出现较泛化的“缺少 key / encrypted chunk”错误，原始 EResult 不再用于 UI 分类；若内容本身不加密，则无密钥仍可能正常完成，所以不能一概把任何 Key 获取失败都判定为下载失败。
- 当前自动化测试存在 testSteamDepotKeyRequestPacket（仅验证请求 packet / 字段）以及 CDN redirect policy 单元测试。对 requestDepotDecryptionKey() 本身没有找到独立 mock-CM 测试覆盖目录 API 失败、备用节点、明确 AccessDenied / DepotKey EResult、成功响应中的 depot ID 与 32-byte key 校验。相关可选实时探针会在实时流程中调用 Depot Key，但那不是稳定的自动化回归测试。
- 建议：在不更改 Steam 授权语义的前提下，为 Depot Key 请求补上受预算限制的备用节点候选；保留明确拒绝原因并在后续确实需要 key 时给出有来源的错误。添加可确定的 mock-CM 测试覆盖 directory failure/empty、fallback success/failure、EResult denial、响应 depotID/key 长度校验。不得为了修复可用性而忽略 Steam 的明确 AccessDenied。

### 其他安全边界复核

- Steam Manifest Request Code 路径仍区分明确授权拒绝与传输不可用：明确拒绝时阻止无请求码的 CDN fallback；仅传输 / 协议可用性错误才尝试 public CDN 路径。CDN Auth Token 只在服务器返回 401/403 且已获得正数 Manifest Request Code 后通过 Steam CM 请求；带 request code / token query 的请求要求 HTTPS，同源 HTTPS 重定向。
- 普通公开 chunk 候选在 Steam Directory 声明支持时仍可能使用 HTTP；该路径不携带请求码或 CDN 授权 query。含 auth query 的 chunk URL 被限制为 HTTPS 和同源 HTTPS redirect。当前未发现把 Steam CDN auth query 主动放入 HTTP 请求的路径。
- Supply Station UGC 的 descriptor query / token query 和 depot key 均留在 download-scoped actor / 内存对象中；测试确认请求不附带 Steam Authorization 或 Cookie header。该点不抵消上文 UGC query 在宽松跨主机重定向下可能被转发的风险。
- Steam CM 目录 fallback 及 Depot Key 错误吞并问题仍然属于已登记 P2，本批属于重新定位和测试覆盖核对，不重复计数；没有发现 Steam 授权绕过或真实凭证泄漏。

### 本批结论

- 两个 P2 的生产代码差异均再次确认；同时确认现有测试覆盖的是代理策略单元或普通 UGC 请求流程，并没有验证最关键的 Supply Station 真实重定向调用链，也没有完整的 Depot Key mock CM 行为测试。
- 本批未新增应用代码缺陷分类；Round 5 的 P3（Steam Web API 详情回退缺少响应 PublishedFileID 与请求 ID 比对）仍未修复，仍没有真实错配证据。
- PR #2 保持 Draft / Open / Unmerged；未经用户明确授权不合并。下一轮继续审查未覆盖的协议响应校验、下载写入边界与剩余 PR diff；所有代码改动仍须由用户明确授权后另行处理。


## 2026-12-25 续审批次（七）

### 审查基线与范围

- PR #2 HEAD：6d984659d0c4582112a5c6efb2c869a15aaffe3c；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。本批开始时 PR 为 Draft / Open / Unmerged，GitHub 返回 mergeable=true。
- 对比最近一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9 与当前分支，7 个后续提交均只涉及 docs/PR2_CODE_REVIEW_LOG.md；未发现新增应用代码提交。
- 本批只读审查 SteamDepotManifestParser、SteamDepotManifestArchive、SteamDepotFileWriter、SteamDepotFileAssembler、SteamCMPacketCodec、SteamProtobufMessage、SteamCMPublishedFileDetailsParser、SteamWorkshopClient 及对应 Smoke Tests。仅追加审查日志，不更改应用代码、main、PR 状态、分支名或仓库权限。

### 新增发现

#### P3 — Steam Depot Manifest 解析器未要求 Signature 区段存在

SteamDepotManifestParser.parse() 对 Payload 和 Metadata 设有重复区段检查，并在结尾要求二者存在；对 Signature 区段则只读取长度并丢弃内容，没有记录是否出现。因此一个带有效 Payload、Metadata、End marker、但完全没有 Signature magic 的容器仍可能通过当前解析器。重复 Signature 区段也不会作为结构错误被拒绝。

对照 SteamKit 的 DepotManifest 解析器：它将 ContentManifestSignature 作为一个单独 section 解析，并在解析结束时要求 payload、metadata、signature 三者均非 nil；SteamKit 的 Serialize 实现即使写空签名，也仍写入 Signature magic + 0 长度区段。参考：
- https://github.com/SteamRE/SteamKit/blob/master/SteamKit2/SteamKit2/Types/DepotManifest.cs （InternalDeserialize 中要求三个 section 对象存在；Serialize 中写入空 signature section）。
- 当前测试 testValidManifestAndUnknownFields 和 Supply Station 合成 Manifest 都带有 Signature 区段；未发现针对缺失 Signature 区段的拒绝测试。

**限定：**这里确认的是容器结构校验不完整，不是发现了签名伪造或真实完整性绕过。参考 SteamKit 的这段反序列化代码本身也只检查 Signature section 对象存在，并没有在该解析函数内执行密码学签名验证；因此本批不把“当前 parser 未进行 cryptographic signature verification”单独列成漏洞，也不推断该签名区段应在本地以何种算法验证。

建议：增加 hasSignatureSection 标志；无论 signature payload 是否为空，都要求恰好出现一个 Signature 区段；增加缺失区段与重复区段测试。若未来要实现签名验证，应先确认 Steam 正式签名算法、签名覆盖数据与信任根，再单独设计，不要自行猜测。

#### P3 — Steam CM 的 uint32 字段使用截断转换，超范围 varint 会回绕成另一个合法 ID

SteamCMProtocol.swift 的 SteamCMPublishedFileDetailsParser 将 consumer_app_id 字段（protobuf schema 定义为 optional uint32）直接用 UInt32(truncatingIfNeeded:) 转换。SteamProtobufMessage.decode() 对通用 varint 的解析结果保留为 UInt64；因此一个超过 UInt32.max 的值不会被拒绝，而是截掉高位后变成另一项 UInt32。

此字段随后被 SteamWorkshopClient.fetchDetails() 用作 consumerAppID；SteamPipe 执行器会使用它请求 Workshop depot AppInfo，并作为下载请求的 AppID。异常返回值可能因此被误解释为另一款游戏的 AppID。Steam Depot Key 响应中的 depot ID 也存在相同转换方式（UInt32(truncatingIfNeeded:)），随后与请求 depotID 比较；对超范围的协议值应拒绝，而不应先截断再比较。

Steam 的 PublishedFileDetails protobuf schema 将 consumer_appid 定义为 uint32，参考：
- https://docs.rs/crate/steamkit-protos/latest/source/protobufs/artifact/steammessages_publishedfile.steamworkssdk.proto （PublishedFileDetails.consumer_appid 字段）。
- 当前 testSteamCMPublishedFileDetailsParser 只测试正常范围的 AppID（2868840），没有超范围 varint 回绕用例；没有发现现有实时响应发生过此问题。

建议：给所有协议声明为 uint32 的字段提供 checked conversion（原始值必须 <= UInt32.max）；对超范围值抛 malformedProtobuf，而不是截断。优先覆盖 consumer_app_id、Depot Key response depot ID、CM message header 的 clientSessionID，并在相关 parser / response 测试中加入 UInt32.max + 1 与可回绕成有效 ID 的 fixture。

### 本轮排除项与未发现项

- Manifest 容器层限制各 section 64 MiB、要求 End marker、拒绝未知 section magic、重复 Payload/Metadata 和 End marker 后尾随数据；protobuf reader 限制 varint 长度、wire type、length-delimited 范围。未发现整数偏移越界或明显的无界解压路径。
- ZIP Manifest archive parser 限制单个条目、拒绝 ZIP64 / multi-disk / 加密 entry，限制压缩及解压尺寸，检查 local 与 central 文件名/压缩方法，并验证解压后长度与 CRC32。其结果只返回内存 Data，不把 ZIP entry path 直接写入文件系统。
- Manifest 文件写入会校验路径、拒绝 symlink entry，检查文件路径与目录冲突、重复普通文件路径、目标路径已存在；采用暂存后逐文件发布，抛错时回滚本次已发布文件；文件内容按 chunk Adler32 和可用时 SHA-1 校验。此前已记录的进程强制退出 / 断电非原子窗口仍然存在，本批没有新的进程崩溃实测。
- Apple FileManager 文档说明 attributesOfItem(atPath:) 返回对象自身属性，若对象是符号链接，type 会为 typeSymbolicLink；因此当前 ensureDirectory() 检查 typeDirectory 会拒绝已存在的符号链接。没有把此处错误判为“自动跟随 symlink”的漏洞。官方说明：https://developer.apple.com/documentation/foundation/filemanager/attributesofitem%28atpath%3A%29
- Steam CM packet 与 multi 解包设有 16 MiB packet、1 MiB header、256 nested packet 限制，并验证 length prefix、wire type 与 frame 边界。本轮没有确认新的 CM packet 越界缺陷。

### 本批结论

- 新增两个 P3：Manifest 缺少 Signature section 仍可通过结构解析；CM 声明为 uint32 的字段在部分位置使用截断转换，异常大值可能回绕成另一个 ID。两者均为静态输入校验风险，没有观察到真实线上坏响应。
- 前几轮已登记的 P2（Supply Station UGC redirect policy、Steam Depot Key fallback / error swallowing）仍未修复；Round 5 P3（Steam Web API 详情 fallback 缺少响应 PublishedFileID 比对）仍未修复。
- 本批没有改应用代码。PR #2 继续保持 Draft / Open / Unmerged；未经用户明确授权不合并。后续继续检查剩余调用链与回归覆盖，不能把 CI 通过等同于所有异常协议输入均已安全处理。


## 2026-12-25 续审批次（八）

### 审查基线与范围

- PR #2 HEAD：134e272c14fca252239acb6fb3d628ee89a29e0d；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。本批复核时 PR 为 Draft / Open / Unmerged，GitHub 返回 mergeable=true。
- 对比最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9 与分支，8 个后续提交仍只涉及 docs/PR2_CODE_REVIEW_LOG.md；应用代码没有新的提交。
- 本批只读检查 SteamAppInfoParser、SteamPICSPayloadParser、CM PICS 收包路径、SupplyStationDescriptor / SupplyStationAPIClient、SupplyStationDownloadTaskHandler、DownloadManager 与相关 Smoke Tests。仅追加本审查日志，不更改应用代码、main、PR 状态或分支权限。

### 新增发现

#### P3 — VBKV 头部 CRC32 字段被跳过，损坏的 Binary KeyValues 仍可解析

- SteamAppInfoParser.parseRoot() 识别 VBKV 四字节 magic，并要求至少八字节；BinaryParser.init() 随后直接把读取 offset 设为 8，跳过后四字节 checksum，没有与余下 payload 计算出的 CRC32 比较。
- 当前 Smoke Test 的 testSteamAppInfoWorkshopDepotParser 明确构造 VBKV 数据：头部后写入 0 作为 CRC field，然后继续断言 package AppID / depotID 解析成功。该测试实际固定了 CRC 不参与校验的现状。
- VBKV 格式参考解析器 ValvePython/vdf 的 vbkv_loads() 会从偏移 4 读 checksum，并要求其与 crc32(s[8:]) 相等；vbkv_dumps() 则对 payload 计算 CRC32 后写入头部。相关实现副本可参照 https://fossies.org/linux/Bottles/bottles/backend/utils/vdf.py （vbkv_loads / vbkv_dumps）；格式说明也明确 VBKV magic 后跟 CRC32：https://reverseengineering.wiki/index.php/Format:KeyValues1_(VDF,_ACF)。
- 影响限定：这是容器完整性 / 数据损坏检测缺口，不是认证或抗恶意篡改机制；CRC32 本身不是密码学签名，攻击者若可同时重算 CRC 仍可构造有效数据。当前没有发现实际 PICS 响应 checksum 不匹配或由此导致错误 Workshop Depot 选择的记录。
- 建议：按 VBKV 定义把 bytes[8...] 计算 CRC32，与头部 little-endian checksum 比较；加入正确 CRC 成功、checksum 被翻转时拒绝，以及只改 payload 不重算 checksum 时拒绝的测试。现有零 CRC fixture 应改为生成正确 checksum，而不是继续作为成功样本。

### DIRECT / PICS 收包链复核：未发现新增缺陷

- Supply Station DIRECT 描述符必须匹配任务 AppID 和 PublishedFileID；URL 必须为 HTTPS 且拒绝 userinfo。下载执行器将重定向策略设为 same-origin HTTPS。
- DIRECT 下载接收端拒绝 HTTP 206 和非 2xx 响应；收到 Content-Length 时会检查与描述符文件大小及下载上限是否一致；数据流中持续执行最大字节数限制；完成时再次检查实际接收字节数与描述符声明大小是否一致；失败时删除 staging 文件。
- Supply Station API JSON 响应有 2 MiB 上限；descriptor 解码后会再次核对 identity、过期时间、DIRECT URL 或 UGC 字段。未发现可以通过响应字段将 DIRECT 文件落盘路径导向下载目录外部的路径。
- Steam PICS ProductInfo / PackageInfo parser 会按 requested AppID / PackageID 过滤嵌套返回记录；同一响应内相同 ID 的重复 buffer 若内容不同会拒绝；响应字节数和 fragment 数均有限制。CM 收包按 expected message ID 与 jobIDTarget 关联请求。本批未发现新的跨请求响应串线。
- SteamAppInfoParser 对 KV 输入的总体 payload、token 数、嵌套深度、单 token 长度都有限制；Binary KV reader 对字段类型、字符串终止、blob 长度、WideString 长度和完整缓冲区消费均有检查。本批没有新增整数越界或不受限递归问题。
- Supply Station DIRECT 已有用户侧已验收下载行为，本批未要求用户重测，也没有修改任何业务路径。

### 既有发现状态

- P2：Supply Station UGC per-task redirect policy 未显式传入 same-origin 策略，仍未修复。
- P2：Depot Key CM 目录失败缺少备用回退、上层吞并拒绝错误，仍未修复。
- P3：Steam Web API 详情 fallback 未核对 response PublishedFileID，仍未修复。
- P3：Manifest Signature section 缺失 / 重复未校验，仍未修复。
- P3：CM uint32 字段采用 truncating conversion，仍未修复。
- 本批新增 1 个 P3：VBKV CRC32 未验证。没有观察到线上 checksum 错误或实际文件损坏事件。

### 本批结论

- DIRECT 下载路径、PICS response identity binding 与 AppInfo KV 的资源上限复核通过静态检查；没有新增已观察到的实际用户故障。
- 新增的 VBKV CRC32 缺口属于防御性容器完整性问题，优先级 P3；建议补校验和回归用例。
- PR #2 继续保持 Draft / Open / Unmerged；未经用户明确授权不得合并。仅追加本日志；不改应用源代码、main、分支名、权限或可见性。


## 2026-12-25 续审批次（九）

### 审查基线与范围

- PR #2 HEAD：427b4458534cf40fbf4364a786de2661bb186f10；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。本批写入前 PR 为 Draft / Open / Unmerged，GitHub 返回 mergeable=true。
- 相对最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，9 个后续提交只改动 docs/PR2_CODE_REVIEW_LOG.md；应用源码未变化。
- 本批只读审查 SteamContentDirectoryClient CDN 节点筛选、URL 生成、HTTP 重定向、Manifest / Chunk 请求、Steam CM CDN Auth Token 获取及日志脱敏、Keychain session vault、SteamPipe 文件校验。仅追加本日志，不修改应用源码、main、PR 状态或权限。

### 新增发现

#### P2（条件性安全风险 / 需要产品决策）— 公开 SteamPipe 下载在 HTTPS 失败后允许回退到明文 HTTP

- SteamCDNServer.directRequestEndpoints() 对 https_support="optional" 返回 HTTPS 与 HTTP 两组候选；对缺失或未识别值走默认分支，只返回 HTTP。
- manifestCandidateURLs() 在没有正数 Manifest Request Code、也没有 auth query 的公开路径中会产生 HTTPS + HTTP 候选；downloadManifestPayload() 逐个尝试，HTTPS 传输失败后会继续下一候选。chunkCandidateURLs() 对 optional 节点同样生成 HTTPS + HTTP，downloadChunkPayload() 也逐个尝试。对缺失 / 未识别 https_support 的节点则会直接走 HTTP。
- 带 Manifest Request Code 或 CDN Auth Token 的 manifest URL 被限制为 HTTPS；chunk / manifest auth query 也只会放进 HTTPS URL；携带认证材料的重定向使用 sameOriginHTTPS。故本风险不是已观察到的令牌泄露，审查未发现 Steam 请求码或 CDN token 被发往 HTTP 的路径。
- 风险在于公开内容真实性：manifest 没有经过密码学签名验证；chunk 的 Adler32 / SHA-1 与文件 SHA-1 检查依赖 manifest 内的元数据。如果在 HTTP 回退阶段遭遇能够篡改网络流量的中间人，其理论上可以同时替换公开 manifest 和对应 chunk 内容，使普通校验仍以被替换的 manifest 为基准而通过。目录响应来自 Steam HTTPS，只能保证候选主机列表的初始来源，不能保护后续 HTTP 内容连接。
- 本项目有意保留 HTTP 兼容路径，且它不是偏离所有 Steam 客户端的独有行为：SteamKit 的内容服务器目录映射也把 https_support="mandatory" 以外的节点映射为 HTTP。参考：https://github.com/SteamRE/SteamKit/blob/master/SteamKit2/SteamKit2/Steam/WebAPI/ContentServerDirectoryService.cs；ValvePython 的 Steam CDN 实现也按该字段选择 HTTP / HTTPS：https://github.com/ValvePython/steam/blob/master/steam/client/cdn.py。
- 定级为条件性 P2 安全风险，而不是已发生漏洞：需要攻击者处于可干预用户网络流量的位置，并且下载路径实际使用 HTTP（例如 HTTPS 不可用后的 fallback、或目录未提供可识别 HTTPS 支持信息）。未发现实际中间人篡改、恶意内容下载或用户数据泄露记录。
- 建议产品层明确选择：若 iOS 下载默认以内容真实性优先，可禁用 HTTP 内容回退并对未知 https_support fail closed；若必须保留兼容性，则应在技术文档与用户可见风险说明中明确“公开内容 HTTP fallback 不提供传输真实性保证”，避免把 chunk checksum 当作来源认证。未经用户授权不改这一现有网络策略。

### 安全控制复核：未发现新增缺陷

- CDN 节点仅接受 CDN / SteamCache 类型、非代理节点、允许该 AppID 的记录；vHost 要求非空且不包含首尾空白。token 使用 vHost 作为请求绑定主机，不误用物理 host。
- 公共 HTTPS 请求使用 preventHTTPSDowngrade；带 request code / token query 的 URL 使用 sameOriginHTTPS。带认证材料的重定向跨主机、降级至 HTTP 或包含 userinfo 均会被拒绝。
- Steam CM CDN Auth Token 由正式 CM service method 获取；日志不写入 token 值。错误诊断只保留失败 host / port / scheme，日志脱敏器会将带 query 的 HTTP(S) URL 整体替换。Steam AccountSessionVault 在 remember=true 时写入 Keychain，并设置 WhenUnlockedThisDeviceOnly；remember=false 会清除 Keychain 项，但当前会话仍只缓存在内存中，符合“本次运行使用、不跨设备持久保存”的语义。
- Manifest / Chunk HTTP 响应大小受上限控制；chunk 解码后有 Adler32 校验，文件组装过程也会检查 chunk 与文件内容摘要；输出路径检查和 staging / rollback 逻辑在之前批次已审查，本批未发现新问题。
- 本批未发现授权 token 被记录进诊断日志、被写入下载任务持久化状态或被重定向带往其他 HTTPS 主机的新增问题。

### 既有问题状态

- P2：Supply Station UGC task-level redirect policy 未显式传入 same-origin 策略，仍未修复。
- P2：Depot Key CM 目录失败缺少备用回退、上层吞并拒绝错误，仍未修复。
- 本批新增 1 项条件性 P2：公开 SteamPipe 在 HTTPS 失败后回退 HTTP 的内容真实性风险；属于兼容性与安全性权衡，需产品决策。
- P3：Steam Web API 详情 fallback 未核对返回 PublishedFileID，仍未修复。
- P3：Manifest Signature 区段缺失 / 重复未校验，仍未修复。
- P3：CM uint32 字段使用 truncating conversion，仍未修复。
- P3：VBKV CRC32 未验证，仍未修复。

### 本批结论

- CDN token / request code 的发送范围和重定向限制通过静态检查；未发现认证材料泄露。
- 公开内容的 HTTP fallback 是真实存在的条件性传输风险，且由现有测试明确覆盖；是否禁用属于产品安全策略选择，不应在本轮擅自改变。
- 本批只追加审查日志；PR #2 保持 Draft / Open / Unmerged，未经用户明确授权不得合并。应用源码、main、分支名、仓库权限及可见性均未修改。


## 2026-12-25 续审批次（十）

### 审查基线与范围

- PR #2 HEAD：d1f3c8fa67b58573759a97ff2a95e85cbd18f0c1；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。本批写入前 PR 为 Draft / Open / Unmerged，GitHub 返回 mergeable=true。
- 相对最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，10 个后续提交只更改审查日志；应用源码没有新提交。
- 本批只读检查 DownloadTaskStore、DownloadTaskExecutor、DownloadHistoryStore、ContentView 的队列与取消逻辑、SteamDepotFileWriter 的事务写入及对应 Smoke Tests。仅追加本日志，不更改应用源码、main、PR 状态或权限。

### 本轮结论：没有发现新的独立缺陷

- 队列由一个 activeDownloadTask worker 顺序 drain；每次只创建一个 activeTransferTask，并 await transfer.value 后再选下一条任务。未发现多个 queued task 被同一 UI 队列并行执行的路径。
- UI 取消按钮调用 activeTransferTask.cancel()；当前 executeQueuedTask 检查 Task.isCancelled、CancellationError 与 URLError.cancelled，并将正在执行的任务转为 cancelled。worker 在 await 该任务完成后继续处理剩余队列。未发现取消按钮直接删除活动任务记录或绕过任务状态转换。
- SteamDepotFileWriter.writeAllEntries 在 stage、创建目录和逐文件发布各阶段检查 cancellation；提交过程抛错时会移除本次已发布文件、清理本次新建目录与 staging 目录。SteamPipe 的 chunk 临时目录也通过 defer 清理。直接文件下载则由 URLSession task cancellation handler 取消 dataTask，错误完成路径移除 staging 文件。
- 完成任务的恢复证明要求精确 taskID、source、sourceItemID、AppID 与 PublishedFileID 匹配；相同 Mod 的另一个任务、旧历史记录（无 taskID）或其他下载来源不能把 running task 错误提升为 completed。测试覆盖成功任务、重复任务、旧历史与跨来源情况。
- 下载历史删除有 pending-deletion journal：先持久化删除意图，再删除受跟踪文件、更新历史索引并清除 journal；再次 load 会恢复未完成的删除。目录清理采用 lstat / rmdir，不会递归删除目录中未跟踪的其他文件。
- 任务和历史 store 的原子写入、容量上限、错误 URL 文本净化，以及任务取消 / FIFO / 重试 / 完成恢复已有 Smoke Test 覆盖。本批未发现新的运行时并发冲突或取消后遗留文件缺陷。

### 既有启动恢复问题复核（不重复编号）

- ContentView.loadApplicationState() 先尝试 loadDownloadHistory()，随后在执行 recoverAfterRelaunch() 之前就设置 didRestoreTaskState = true。
- 当历史读取失败时，recoveryHistory 被置为空数组，但任务恢复仍继续执行；任何原本处于 running、且完成记录实际存在于无法读取的历史文件中的任务都会被转为 interrupted，而不是保留待验证状态。
- 即使 recoverAfterRelaunch() 自身抛错，didRestoreTaskState 已经置为 true；同一个 ContentView 后续再次 onAppear 时不会自动重试恢复。需重新创建页面 / 应用进程才可能重新运行启动恢复。
- 这是之前记录的“启动恢复在成功前标记完成、暂时性读取失败不会自动重试”问题，本批只是确认了具体影响：历史索引暂时不可读时，任务状态可能产生误判；未观察到实际用户数据丢失。本轮不将同一问题重复计为新发现。建议在历史 store 成功读取前不要把 running task 作为无匹配历史来判定中断；恢复成功后再置 didRestoreTaskState，或保留显式待恢复状态并提供重试。

### 既有问题状态

- P2：启动恢复在恢复成功前设置 didRestoreTaskState，历史读取错误可能导致错误中断标记且同一页面生命周期不再自动重试；本批确认具体触发路径，未修复。
- P2：Supply Station UGC per-task redirect policy 未显式传入 same-origin 策略，仍未修复。
- P2：Depot Key CM 目录失败缺少备用回退、上层吞并拒绝错误，仍未修复。
- P2：公开 SteamPipe 在 HTTPS 失败后回退 HTTP 的内容真实性风险，仍待产品决策。
- P3：Steam Web API 详情 fallback 未核对返回 PublishedFileID，仍未修复。
- P3：Manifest Signature section 缺失 / 重复未校验，仍未修复。
- P3：CM uint32 字段 truncating conversion，仍未修复。
- P3：VBKV CRC32 未验证，仍未修复。

### 本批结论

- 下载队列串行执行、取消传播、任务状态转换、SteamPipe 事务式写入与下载历史删除恢复通过本轮静态复核；没有新增独立问题。
- 再次确认既有启动恢复问题，不重复编号、不改代码。
- 本批仅追加审查日志；PR #2 继续保持 Draft / Open / Unmerged，未经用户明确授权不得合并。应用源码、main、分支名、仓库权限及可见性均未修改。


## 2026-12-25 续审批次（十一）

### 审查基线与范围

- PR #2 HEAD：8f1dcd56e53d0ed62dd7e56798ea31d503b8fcc9；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。本批写入前 PR 为 Draft / Open / Unmerged，GitHub 返回 mergeable=true。
- 相对最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，11 个后续提交只改动 docs/PR2_CODE_REVIEW_LOG.md；应用源码未变化。
- 本批只读检查 WorkshopDownloaderApp、ContentView 根视图生命周期、onAppear / onDisappear / onChange / .task 使用、SteamQRLoginSheet 二维码轮询和认证回调，以及 Info.plist / Xcode target background 配置。仅追加本审查日志，不改应用源码。

### 新增发现

#### P2 — Steam QR 登录页重试轮询使用未受视图生命周期管理的非结构化 Task

- SteamQRLoginSheet 首次进入时使用 SwiftUI .task { await beginAndPoll() }。该任务由 SwiftUI 视图生命周期管理，视图退出时会取消。
- 但错误状态下显示的“重新获取二维码”按钮使用 Task { await beginAndPoll() } 启动非结构化任务；没有保存 Task 句柄，也没有在 sheet dismiss / onDisappear 时调用 cancel。
- beginAndPoll() 内部循环只检查 !Task.isCancelled，但重试 Task 不会因为 sheet 被 dismiss 而自动取消。因此用户点击“重新获取二维码”后再关闭登录页，轮询仍可能继续发出 Steam CM QR poll 请求。
- 更重要的是，轮询成功后代码会先调用 SteamAccountSessionVault.shared.store(verified, rememberOnThisDevice: rememberOnThisDevice)，再调用 onAuthenticated(verified) 和 dismiss()。store() 即使 rememberOnThisDevice=false，也会更新当前进程的 cachedSession；因此页面关闭后的重试任务若随后认证成功，仍可能让应用意外进入已登录状态。remember=true 时还会按用户此前勾选的选项写入 Keychain。
- ContentView 的 sheet onDismiss 会重新读取 SteamAccountSessionVault.shared.current()，进一步确认这类异步成功可以反映到已关闭的登录 UI 之外。
- 定级 P2：用户显式点击“取消”后，认证流程仍可能后台继续并更改应用的账号会话状态；同时多余轮询持续占用网络与 CM 资源。代码路径确认，但本轮没有实测到真实用户误登录或长时间后台请求。
- 建议：把重新获取二维码操作纳入 .task(id:) / 可取消的视图任务，或持有唯一 Task 句柄并在 sheet 消失时取消；对 dismiss / cancelled 状态增加最终提交前的 Task.checkCancellation()，确保取消后不会 store token 或调用 onAuthenticated。避免重试按钮产生不能追踪的 Task。

### 生命周期与后台执行复核：未新增独立发现

- WorkshopDownloaderApp 的 WindowGroup 固定创建 ContentView()；ContentView 根层只有 .onAppear { loadApplicationState(); autoLoadInitialSteamBrowseIfNeeded() }，没有 scenePhase 观察，也没有根视图 onDisappear 处理下载 worker。
- Info.plist 未配置 UIBackgroundModes；项目中未发现 BGTaskScheduler 注册或 background URLSession 配置。故当前实现没有声明可靠的后台继续下载能力。应用切到后台后，普通 Swift Task / 默认 URLSession 处理最终可能随应用挂起而暂停；若进程被系统终止，启动恢复把当时仍为 running 的任务依据历史记录重新判定。该行为属于当前实现边界；除非产品承诺后台持续下载，否则本轮不单独列为缺陷。
- ContentView 是 WindowGroup 根内容，切换 Tab 不会重新创建一个新的独立下载 worker；队列 worker 由 activeDownloadTask 单实例守卫，且单 worker 串行 await activeTransferTask。未发现 SwiftUI 普通 Tab 切换会重复创建队列 worker 的代码路径。
- 首次 QR .task 会随视图生命周期管理；本轮新增问题只限于错误后手动重试所创建的 Task {}，关闭页面后可能继续轮询。不得扩大描述成所有 QR 轮询都不会取消。
- 根视图启动恢复 didRestoreTaskState 早于历史 / 任务恢复成功设置的问题仍是第十轮已记录的 P2，本轮不重复编号。

### 既有问题状态

- P2：启动恢复在恢复成功前设置 didRestoreTaskState，历史读取错误可能导致误标 interrupted 且同一页面生命周期不再自动重试，仍未修复。
- P2：Supply Station UGC per-task redirect policy 未显式传入 same-origin 策略，仍未修复。
- P2：Depot Key CM 目录失败缺少备用回退、上层吞并拒绝错误，仍未修复。
- P2：公开 SteamPipe 在 HTTPS 失败后回退 HTTP 的内容真实性风险，仍待产品决策。
- 本轮新增 1 项 P2：Steam 二维码登录失败后重试使用未受 sheet 生命周期管理的 Task，关闭页面后可能继续轮询并异步写入账号会话。
- P3：Steam Web API 详情 fallback 未核对返回 PublishedFileID，仍未修复。
- P3：Manifest Signature section 缺失 / 重复未校验，仍未修复。
- P3：CM uint32 字段使用 truncating conversion，仍未修复。
- P3：VBKV CRC32 未验证，仍未修复。

### 本批结论

- 新增 QR 登录重试任务生命周期问题；确认其可能越过登录页取消动作并在稍后变更账号会话状态。
- 未发现根 Tab 页面切换导致下载 worker 重复执行；当前产品也未配置后台持续下载能力，本轮将其记录为明确实现边界，而非未经承诺的功能故障。
- 本批仅追加审查日志；PR #2 保持 Draft / Open / Unmerged，未经用户明确授权不得合并。应用源码、main、分支名、仓库权限与可见性均未修改。


## 2026-12-25 续审批次（十二）

### 审查基线与范围

- PR #2 HEAD（写入前）：490fd7bbfe38a89b94a44ab8e1e5ad47a059c111；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / Open / Unmerged，GitHub 返回 mergeable=true。
- 相对最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，写入前 12 个后续提交只更改 docs/PR2_CODE_REVIEW_LOG.md（571 行新增、0 行删除）；应用源码没有新提交。
- 本批只读检查 ContentView 的前置计划创建/恢复/删除/状态展示、DownloadPrerequisiteResolver、DownloadHistoryStore 的历史删除事务、PrerequisiteDownloadPlanStore 及对应 Smoke Tests。仅追加本日志，不修改应用源码。

### 新增发现

#### P3 — 前置计划把“本地已存在”保存为静态快照，删除文件后仍显示可用

- 创建前置下载计划时，ContentView 根据 DownloadPrerequisiteResolver 的当次结果计算 locallyAvailableIDs，并把该集合写入 PersistedPrerequisiteDownloadPlan；计划在应用重启后会原样恢复。
- DownloadPrerequisiteDownloadPlanView.rowStatus() 先检查 locallyAvailableIDs。命中后直接显示“此前已下载，文件存在”，不再检查当前下载历史记录或文件路径。
- 但用户可以在下载历史页执行“删除文件和记录”。deleteDownloadHistory() 调用 DownloadHistoryStore.remove() 删除该历史项跟踪的文件、更新 downloadHistory，并调用 reconcileCompletedTasksWithHistory()；该路径没有重新计算或更新已有计划的 locallyAvailableIDs，也没有同步修改 prerequisite-download-plans.json。
- 应用重启时 loadApplicationState() 分别恢复历史、任务和前置计划；恢复计划后也没有用当前文件系统状态重新核实 locallyAvailableIDs。文件若在应用关闭期间被删除，已保存计划仍会报告文件存在。
- 因此，计划创建后若用户删除了此前可用的前置文件，或文件在应用关闭期间丢失，流程卡片可能继续显示“此前已下载，文件存在”。若该前置原先因此没有进入本次队列，而删除发生在父 Mod 执行前，当前计划也不会自动把它补入队列。
- 定级 P3：属于前置流程状态过期，可能误导用户判断依赖是否仍然可用；不是已观察到的用户事故，也不证明下载文件会被自动恢复或自动删除。用户重新发起前置检查时，resolver 会重新检查历史路径，因此新检查结果可以纠正状态。
- 建议：在历史删除成功和计划恢复时重新核对每个 locallyAvailableIDs 对应的历史记录及全部文件路径；若已不存在，将该项从“本地可用”改为缺失/未核实，并让用户明确选择是否重新排入队列。若不准备维持实时状态，则将文案改为“创建计划时曾在本地”，避免声称文件当前仍存在。

### 测试覆盖核对

- testDownloadPrerequisiteResolver 覆盖了历史记录仍存在但文件已被删除时，重新执行 resolver 会把该项判为 missing；说明 resolver 本身具有重新验证能力。
- testPrerequisiteDownloadPlanStore 覆盖计划快照的读写、字段约束、记录数量、重复 ID、互斥状态、敏感 URL 文本及文件大小；但没有覆盖“已有计划创建后删除历史/文件，再恢复计划并更新 UI 状态”的跨 store 集成路径。
- 当前工程仅有命令行 Smoke Tests，没有 XCTest / UI 自动化测试目标；本轮未执行设备测试。因此新发现是静态代码路径确认，不报告为实机复现。

### 既有问题状态

- P2：启动恢复在恢复成功前设置 didRestoreTaskState，历史读取错误可能导致误标 interrupted 且同一页面生命周期不再自动重试，仍未修复。
- P2：Supply Station UGC per-task redirect policy 未显式传入 same-origin 策略，仍未修复。
- P2：Depot Key CM 目录失败缺少备用回退、上层吞并拒绝错误，仍未修复。
- P2：公开 SteamPipe 在 HTTPS 失败后回退 HTTP 的内容真实性风险，仍待产品决策。
- P2：Steam 二维码登录失败后重试使用未受 sheet 生命周期管理的 Task，关闭页面后可能继续轮询并异步写入账号会话，仍未修复。
- 本轮新增 1 项 P3：前置计划对“本地已存在”的判断是静态快照；历史/文件删除后计划状态不刷新。
- P3：Steam Web API 详情 fallback 未核对返回 PublishedFileID，仍未修复。
- P3：Manifest Signature section 缺失 / 重复未校验，仍未修复。
- P3：CM uint32 字段使用 truncating conversion，仍未修复。
- P3：VBKV CRC32 未验证，仍未修复。

### 本批结论

- 前置计划存储的数据结构和独立校验总体完整；新增问题集中在计划快照与下载历史/实际文件生命周期脱节。
- 未发现前置计划存储会保存 URL、token 或凭证；任务队列仍由 DownloadTaskStore 独立负责。
- 本批仅追加审查日志；PR #2 继续保持 Draft / Open / Unmerged，未经用户明确授权不得合并。应用源码、main、分支名、仓库权限及可见性均未修改。


## 2026-12-25 续审批次（十三）

### 审查基线与范围

- PR #2 HEAD（写入前）：34ce812888da350d13c7376ab08972df14b5b72b；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / open / Unmerged，GitHub 返回 mergeable=true。
- 对照最后一次应用代码测试基线 `0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9`，写入前分支领先 13 个提交、落后 0 个提交；此前差异只有本审查日志文件，未见应用源码变化。
- 本批检查 ContentView 的前置检查入口、计划创建/替换/容量管理、任务身份匹配和流程卡片；同时核对 DownloadTaskStore、DownloadPrerequisiteResolver、Steam 与 Supply Station 下载处理器及对应 Smoke Tests。仅追加本日志，不修改应用源码。

### 身份关联核查：未发现跨来源串线

- DownloadTaskRecord 为每次入队任务分配独立 UUID，并保存 source、sourceItemID、appID、publishedFileID；Steam 执行处理器还会验证来源及条目标识一致性。
- DownloadPrerequisiteResolver 判断本地完成项和 queued/running 任务时，均要求 source、appID、publishedFileID 匹配；Steam 与 Supply Station 的相同 AppID/PublishedFileID 不会被互相当成已下载或正在排队。
- 流程卡片按来源和 Workshop 条目标识关联任务，没有将单个任务 UUID 直接写入计划。相同来源下被多个父 Mod 共同依赖的前置项会共享同一条任务状态；在当前设计下，这本身不构成错误关联。
- 因此本轮不把“任务记录没有 parentPlanID”单独列为缺陷。它意味着计划依靠条目身份回查任务，计划被移除后不能从任务记录反向重建该计划的分组信息；这一影响与下述计划容量淘汰问题相关。

### 新增发现

#### P3 — 前置计划数量达到 10 项后，无条件淘汰最早计划，可能丢失仍在执行任务的流程视图

- ContentView.recordPrerequisiteDownloadPlan() 在新增计划后检查数量；超过 10 项时直接 removeFirst()，没有检查最早计划的父任务是否 queued/running，也没有优先清理已结束计划或向用户提示。
- PrerequisiteDownloadPlanStore.maximumEntries 同样固定为 10；计划存储只保存父 Mod、依赖清单和状态快照。DownloadTaskStore 的任务记录独立保存，并不包含对应 plan UUID。
- requestWorkshopDownload() / queueMissingPrerequisitesAndCurrent() 在每轮准备结束后会清除 prerequisiteCheckingKey / prerequisitePreparationKey；下载队列仍可能正在执行前一批任务，因此用户可以在前一流程尚未完成时继续创建其他条目的流程。第 11 个计划到来时，最早计划可能仍有父任务或前置任务排队/运行。
- 被淘汰的只是计划快照，不会取消或删除 DownloadTaskStore 中的任务，也不会删除已下载文件；但对应的流程卡片及父/前置分组关系不再显示。之后任务完成时，prerequisitePlanParent() 也无法再找到被淘汰的计划，用户只能在普通任务/历史区域分别查看结果。
- 定级 P3：属于有界历史保留策略没有保护活动流程，可能让尚未完成的流程失去分组追踪；不是下载任务被取消、文件被删除或任务身份发生串线。本轮确认代码路径，未实机复现。
- 建议：添加新计划时优先淘汰父任务已进入终态的最旧计划；若 10 项全都仍活动，则暂不淘汰并向用户明确提示容量已满，或提供显式清理已完成流程的入口。若产品有意只保留最近 10 项，也应在创建第 11 项时告知用户即将移除哪一项流程视图。

### 测试覆盖核对

- testPrerequisiteDownloadPlanStore 覆盖了存储最多 10 项的边界：直接写入 11 条时应拒绝写入，并验证原有有效文件不被覆盖。
- 该测试只覆盖 Store 的容量校验，不覆盖 ContentView.recordPrerequisiteDownloadPlan() 的 removeFirst() 淘汰策略，也没有覆盖“最早计划仍有 queued/running 任务时创建第 11 个计划”的情形。
- 当前工程没有 XCTest/UI 自动化目标；本轮为静态代码审查，未执行设备测试。因此不报告为实机复现。

### 既有问题状态

- P2：启动恢复在恢复成功前设置 didRestoreTaskState，历史读取错误可能导致误标 interrupted 且同一页面生命周期不再自动重试，仍未修复。
- P2：Supply Station UGC per-task redirect policy 未显式传入 same-origin 策略，仍未修复。
- P2：Depot Key CM 目录失败缺少备用回退、上层吞并拒绝错误，仍未修复。
- P2：公开 SteamPipe 在 HTTPS 失败后回退 HTTP 的内容真实性风险，仍待产品决策。
- P2：Steam 二维码登录失败后重试使用未受 sheet 生命周期管理的 Task，关闭页面后可能继续轮询并异步写入账号会话，仍未修复。
- P3：前置计划对“本地已存在”的判断是静态快照；历史/文件删除后计划状态不刷新，仍未修复。
- 本轮新增 1 项 P3：计划达到 10 项后无条件淘汰最早快照；尚未完成的活动流程可能失去分组追踪。
- P3：Steam Web API 详情 fallback 未核对返回 PublishedFileID，仍未修复。
- P3：Manifest Signature section 缺失 / 重复未校验，仍未修复。
- P3：CM uint32 字段使用 truncating conversion，仍未修复。
- P3：VBKV CRC32 未验证，仍未修复。

### 本批结论

- 来源隔离与前置条目任务身份匹配具备 source + AppID + PublishedFileID 三重限定；未发现 Steam / Supply Station 之间的任务状态串线。
- 新增风险限于 10 项计划快照的无条件淘汰：底层下载任务继续存在，但活动流程的分组界面和计划级结果汇总可能消失。
- 本批仅追加审查日志；PR #2 继续保持 Draft / Open / Unmerged，未经用户明确授权不得合并。应用源码、main、分支名、仓库权限及可见性均未修改。


## 2026-12-25 续审批次（十四）

### 审查基线与范围

- PR #2 HEAD（写入前）：e6d27ce43ddbf033f95dec47f89c531a46c60e23；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / open / Unmerged，GitHub 返回 mergeable=true。
- 对照最后一次应用代码测试基线 `0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9`，写入前分支领先 14 个提交、落后 0 个提交；此前差异只有本审查日志文件，应用源码未变化。
- 本批检查 DownloadArchiveExporter、DownloadArchiveExportRegistry、ContentView 导出与删除入口、DownloadHistoryStore 的删除 journal/replay、任务历史协调，以及对应 Smoke Tests。仅追加本日志，不修改应用源码。

### 导出和删除路径核查：基础实现未发现 ZIP 内容串项

- DownloadArchiveExporter 使用每次独立生成的 UUID 文件名；要求一条历史记录的全部相对路径属于同一个 Downloads 子目录，拒绝不安全路径、符号链接、重复 ZIP 内路径和非普通文件。
- 导出前计算源文件大小与 CRC32，写入时再次计算并核对大小/CRC32；复制失败时删除本次未完成 ZIP。导出负载上限为 2 GiB，且当前只生成 ZIP32，不把 ZIP64 sentinel 当作普通值。
- DownloadArchiveExportRegistry 以历史记录 UUID 分别保存 ZIP URL；ContentView 当前只允许一个导出任务同时运行，生成 ZIP 后还会确认所属历史记录仍存在才注册分享目标。正常直接删除历史成功后，会删除该记录对应的 ZIP。
- 未发现两个 Mod 的 ZIP 分享目标互相覆盖、导出文件名碰撞或 ZIP 内容被错误拼接的代码路径。

### 新增发现

#### P3 — 历史删除 journal 经刷新恢复时，没有同步清理已完成任务记录和导出 ZIP

- DownloadHistoryStore.remove() 先写入 pending-deletion journal，再删除历史记录跟踪的文件，最后保存更新后的历史索引并清除 journal。若文件已经删除、但历史索引写入失败，remove() 会抛错并保留 journal；这是设计好的可恢复事务。
- 用户在同一应用会话中拉动历史列表刷新时，ContentView 的 .refreshable 只调用 loadDownloadHistory()。该方法通过 historyStore.load() 完成 pending-deletion journal 的恢复，并更新 downloadHistory，但没有调用 reconcileCompletedTasksWithHistory()，也没有核对/清理 exportedArchives。
- 正常删除成功路径会在 deleteDownloadHistory() 中调用 reconcileCompletedTasksWithHistory()，并通过 exportedArchives.removeArchive(for:) 删除对应 ZIP；应用启动恢复路径也会在 loadApplicationState() 中进行任务历史协调。但“此前删除失败，随后由历史刷新触发 journal 恢复”这条路径绕过了这两处清理。
- 因此，历史行和原下载文件已经被 journal 删除后，同一会话中的 DownloadTaskStore 仍可能保留一个无对应历史记录的 completed 任务；其详情/流程状态仍可能显示“下载任务已完成”。若该记录此前已导出 ZIP，注册表中的 URL 和临时目录中的 ZIP 也不会被此刷新路径清理。ZIP 不再有历史行可供分享，但文件可能继续占用临时存储空间，直至系统回收或其他清理发生。
- 该 ZIP 可能较大：导出器允许最多 2 GiB 的源文件负载。此处不是 ZIP 内容串项或原 Mod 文件残留；问题是删除事务恢复后，旁路状态与派生导出文件未一起协调。
- 定级 P3：只在“删除事务已经删除源文件但历史索引写入失败，随后同一会话通过刷新恢复 journal”这一条件路径出现；不是普通成功删除路径的普遍问题。本轮确认静态代码路径，未实机复现。
- 建议：把成功读取/恢复历史后的协调集中在 loadDownloadHistory() 成功分支：对 completed 任务按当前历史索引执行 reconcile；对 registry 中已不存在的 history entry ID 移除注册并删除其 ZIP。注册表可增加按有效历史 ID 集合批量清理的接口；另可在启动时清理应用自有导出临时目录中的孤立 ZIP，避免崩溃/重启留下失去注册表引用的文件。

### 测试覆盖核对

- testDownloadHistoryDeletionRecovery 覆盖了 journal 写入失败时不得开始删文件，以及“文件已删除、历史索引写入失败”后由下一次 historyStore.load() 完成恢复；同时覆盖路径不匹配的 journal 不得删除其他文件。
- testDownloadArchiveExportRegistry 覆盖不同历史 UUID 的 URL 隔离、单条替换与删除；testDownloadArchiveExporter 覆盖 ZIP 结构、CRC32、目录布局、路径遍历和符号链接拒绝。
- 这些测试分别验证 HistoryStore、Exporter 与 Registry 的单独行为，没有覆盖 ContentView 中“删除失败 → refreshable 恢复 journal → 同步清理任务状态和导出 ZIP”的跨组件流程。当前工程无 XCTest/UI 自动化目标；本轮为静态审查，未执行设备测试。

### 既有问题状态

- P2：启动恢复在恢复成功前设置 didRestoreTaskState，历史读取错误可能导致误标 interrupted 且同一页面生命周期不再自动重试，仍未修复。
- P2：Supply Station UGC per-task redirect policy 未显式传入 same-origin 策略，仍未修复。
- P2：Depot Key CM 目录失败缺少备用回退、上层吞并拒绝错误，仍未修复。
- P2：公开 SteamPipe 在 HTTPS 失败后回退 HTTP 的内容真实性风险，仍待产品决策。
- P2：Steam 二维码登录失败后重试使用未受 sheet 生命周期管理的 Task，关闭页面后可能继续轮询并异步写入账号会话，仍未修复。
- P3：前置计划对“本地已存在”的判断是静态快照；历史/文件删除后计划状态不刷新，仍未修复。
- P3：计划达到 10 项后无条件淘汰最早快照；尚未完成的活动流程可能失去分组追踪，仍未修复。
- 本轮新增 1 项 P3：历史删除 journal 经历史刷新恢复时，没有同步协调 completed 任务记录和导出 ZIP；旁路任务状态可能陈旧，导出 ZIP 可能成为无 UI 引用的临时文件。
- P3：Steam Web API 详情 fallback 未核对返回 PublishedFileID，仍未修复。
- P3：Manifest Signature section 缺失 / 重复未校验，仍未修复。
- P3：CM uint32 字段使用 truncating conversion，仍未修复。
- P3：VBKV CRC32 未验证，仍未修复。

### 本批结论

- ZIP 生成本身有路径、大小、CRC32 和写入失败清理保护；注册表按历史 UUID 隔离，未发现导出内容或分享目标互相串项。
- 新增风险在历史删除 journal 的同会话刷新恢复路径：HistoryStore 正确完成删除后，ContentView 没有同步协调任务 ledger 和 ZIP registry/临时文件。
- 本批仅追加审查日志；PR #2 继续保持 Draft / Open / Unmerged，未经用户明确授权不得合并。应用源码、main、分支名、仓库权限及可见性均未修改。


## 2026-12-25 续审批次（十五）

### 审查基线与范围

- PR #2 HEAD（写入前）：52aea212c1d3d3d7fa267338d2c4f1d4e9086a6a；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / open / Unmerged，GitHub 返回 mergeable=true。
- 对照最后一次应用代码测试基线 `0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9`，写入前分支领先 15 个提交、落后 0 个提交；此前差异只有本审查日志文件，应用源码未变化。
- 本批检查 DownloadHistoryStore 与 DownloadTaskStore 的默认容量、加载/写入边界、终态任务回收、历史文件删除策略、前置图最大节点数和批量入队过程，并核对相关 Smoke Tests。仅追加本日志，不修改应用源码。

### 容量与文件保留核查：未发现历史上限导致自动删文件

- DownloadHistoryStore 默认最多 100 条新历史记录，存储文件默认上限 1 MiB（构造器允许的绝对上限为 4 MiB）；load() 最多接受 500 条并保留所有已有条目，不因当前配置的 maximumEntries 较低而隐藏旧记录。
- 历史已达容量时，ensureCanRecord() 会在网络传输前拒绝新任务；record() 写入时还会再次检查容量。不会为了腾空间自动淘汰旧历史，也不会静默删除其文件。用户必须在历史界面明确删除某条记录，而删除语义是删除该记录跟踪的本地文件与历史行。
- DownloadTaskStore 默认最多 100 条任务记录（最大可配置 500），账本默认上限 1 MiB、绝对上限 4 MiB。达到容量时只选择失败、取消、中断任务，以及没有历史写入警告的已完成任务记录进行淘汰；排队中、执行中和带历史写入警告的已完成任务不会被自动淘汰。
- 任务记录淘汰只影响状态账本，不会删除 DownloadHistoryStore 的历史行或下载文件。此前审查已单独记录：任务终态记录被回收后，前置计划 UI 可能失去父任务终态状态；本轮不重复该发现。
- 本轮未发现历史容量策略或任务账本普通淘汰逻辑会自动删除用户下载文件。历史容量达到上限时阻止新下载属于明确的容量策略，相关测试已经覆盖。

### 新增发现

#### P3 — 依赖图允许 100 个前置，但任务队列最多 100 条且没有为父 Mod 预留名额

- WorkshopPrerequisiteGraphExpander 的 maximumItems 默认值为 100；ContentView 调用时也明确传入 maximumItems: 100。该数量只统计依赖图中的前置条目，不包括当前父 Mod。
- DownloadTaskStore 在生产默认配置下 maximumEntries 为 100。queueMissingPrerequisitesAndCurrent() 会先遍历 latestResolution.missingItems，将每个缺失前置逐一加入任务账本，之后才执行 enqueuePreparedDownload(prompt.parent) 加入父 Mod。
- 每次 enqueuePreparedDownload() 最终调用 enqueueDownloadTask()；第一个任务入队后会启动 MainActor 队列 worker。但当前批量入队循环本身没有 await，worker 只能在该同步入队阶段让出 MainActor 后开始执行。因此，在 100 个前置均缺失、均尚未排队/下载，且任务账本没有可额外利用的空位时，循环可以先加入 100 条 queued 前置任务；随后父 Mod 成为第 101 条记录。
- DownloadTaskStore.enqueue() 达到上限时只能回收失败/取消/中断或符合条件的已完成记录。此时本批刚入队的 100 条前置仍是 queued，不能回收；于是父 Mod 入队会返回 capacityReached。外层捕获 queueWriteFailed，显示“当前 Mod 尚未加入队列”，但此前已加入的前置任务仍会继续排队执行。
- 定级 P3：这是前置图和任务账本容量边界不一致导致的部分入队。不会静默丢失前置任务或文件；但用户选择“下载缺失前置并继续下载当前 Mod”后，可能出现前置任务全部进入队列、父 Mod 却没有加入队列的情况，整个流程无法按承诺自动完成。用户需要等前置完成后再次检查/加入父 Mod。
- 本轮为静态路径核对，未实机复现；该边界依赖于最大规模的 100 个缺失前置，并非普通小型依赖图的常见路径。
- 建议：限制“本次可入队的缺失前置数量”为 taskStore 可用容量减去父 Mod 预留名额；或把任务账本上限提高到至少 maximumItems + 1 并处理既有队列占用；更稳妥的是先计算整个批次所需名额并原子预留，确保父任务能与前置批次一起被接受。若容量不足，应在开始入队前提示并分批执行，而不是入队到最后才失败。

### 测试覆盖核对

- testDownloadHistoryStore 覆盖历史容量达到上限后拒绝新写入、保留旧历史和旧文件；也覆盖以较低 maximumEntries 重新读取时不会隐藏已有记录。
- testDownloadTaskStore 覆盖任务账本容量、活动任务不被回收、带历史写入警告的已完成任务不会被回收，以及终态任务可在满足条件时释放名额。
- testWorkshopPrerequisiteGraphExpansion 覆盖依赖顺序、重复/环路消除、并发请求和层级边界；但未构造恰好 100 个缺失前置并走 ContentView 批量入队的情况。
- 现有测试分别覆盖各存储/解析器，不覆盖“最大前置图 + 任务账本容量 + 父任务最后入队”的跨组件集成路径。工程没有 XCTest/UI 自动化目标；本轮为静态审查，未执行设备测试。

### 既有问题状态

- P2：下载历史容量策略会阻止新任务；需要产品层面明确文件保留/删除意图。实现当前不会自动淘汰历史或下载文件，仍待整体产品决策。
- P2：Steam Depot 多文件发布无法保证进程崩溃/断电时整目录原子提交，仍未修复。
- P2：下载管线缺少覆盖整项任务的统一绝对 deadline，仍未修复。
- P2：启动恢复在恢复成功前设置 didRestoreTaskState，历史读取错误可能导致误标 interrupted 且同一页面生命周期不再自动重试，仍未修复。
- P2：Supply Station UGC per-task redirect policy 未显式传入 same-origin 策略，仍未修复。
- P2：Depot Key CM 目录失败缺少备用回退、上层吞并拒绝错误，仍未修复。
- P2：公开 SteamPipe 在 HTTPS 失败后回退 HTTP 的内容真实性风险，仍待产品决策。
- P2：Steam 二维码登录失败后重试使用未受 sheet 生命周期管理的 Task，关闭页面后可能继续轮询并异步写入账号会话，仍未修复。
- P3：前置流程卡片可能因终态任务记录被回收而永久显示等待，仍未修复。
- P3：前置计划对“本地已存在”的判断是静态快照；历史/文件删除后计划状态不刷新，仍未修复。
- P3：计划达到 10 项后无条件淘汰最早快照；尚未完成的活动流程可能失去分组追踪，仍未修复。
- P3：历史删除 journal 经历史刷新恢复时，没有同步协调 completed 任务记录和导出 ZIP，仍未修复。
- 本轮新增 1 项 P3：依赖图最大 100 个前置与任务账本默认 100 条记录不匹配；最坏情况下前置全部入队后父 Mod 入队失败。
- P3：Steam Web API 详情 fallback 未核对返回 PublishedFileID，仍未修复。
- P3：Manifest Signature section 缺失 / 重复未校验，仍未修复。
- P3：CM uint32 字段使用 truncating conversion，仍未修复。
- P3：VBKV CRC32 未验证，仍未修复。

### 本批结论

- 历史容量阻止新增下载而不自动删除旧索引/文件；任务账本只淘汰符合规则的终态任务记录，没有发现自动删除关联下载文件的路径。
- 新增风险是最大前置图可消耗完任务账本的全部 100 个名额，导致父 Mod 无法入队；这是容量协调缺口，不是数据损坏或文件删除。
- 本批仅追加审查日志；PR #2 继续保持 Draft / Open / Unmerged，未经用户明确授权不得合并。应用源码、main、分支名、仓库权限及可见性均未修改。


## 2026-12-25 续审批次（十六）

### 审查基线与范围

- PR #2 HEAD（写入前）：`82cd64ad70b785eb7a893af118a9de16da1e0ef2`；base/main：`f01900b5d8be74e34fc3ac2f611a430ef0d77e97`。写入前 PR 为 Draft / Open / Unmerged，GitHub 返回 mergeable=true。
- 对照最后一次应用代码测试基线 `0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9`，写入前分支领先 16 个提交、落后 0 个提交；差异仍只有本审查日志，应用源码未变化。
- 本批只读检查下载输出目录预留、Steam 与补给站四种下载路径、直接下载的目标目录约束、历史记录路径校验/删除、空目录清理和 ZIP 导出路径要求，并核对现有 Smoke Tests。仅追加本日志，不修改应用源码。

### 下载目录隔离与清理核查

- `DownloadOutputDirectoryCleanup.ensureDownloadsDirectory()` 先用 `lstat` 检查 Documents 与 Downloads 必须是真实目录；Downloads 缺失时只对最终目录调用 POSIX `mkdir`。已存在的符号链接和悬空符号链接都会被拒绝，不会沿链接创建目录。
- `createUniqueDirectory()` 用 POSIX `mkdir` 原子占用每个下载目录名。名称已被文件、目录或符号链接占用时返回 EEXIST 并改用 UUID 后缀；不会复用已有目录。创建最多尝试 16 个候选名，极端连续冲突时明确失败。
- 当前两类生产 task handler 均先预留任务独立目录，再把该目录传给下载器：Steam handler 覆盖直链和 SteamPipe Depot；Supply Station handler 覆盖 DIRECT 和 UGC。直链下载器再次验证指定目录是 Downloads 下的真实目录；Depot writer 接收预留目录作为本次输出根目录。
- 下载失败时只调用 `removeIfEmpty()`；它要求目标是 Downloads 的直接子目录、拒绝符号链接，并用 `rmdir` 删除空目录。目录内仍有未跟踪文件时不会递归删除。历史删除也只逐个删除该记录登记的普通文件，再按最深优先顺序用 `rmdir` 清理空父目录。
- 现有 `testDownloadOutputDirectoryCleanup` 已覆盖相同名称碰撞、已有空目录不复用、非空目录保留、目录外路径不删除、Downloads 根目录 symlink/悬空 symlink 拒绝，以及 cleanup 不跟随子目录 symlink。`testDownloadHistoryStore` 已覆盖跨条目删除保留其他文件、非跟踪文件保留，以及文件路径被替换为 symlink 后不会沿链接删除目标。没有发现新的目录名冲突、共享目录递归误删或当前下载 handler 复用旧目录的正常调用路径。

### 新增发现

#### P3 — 历史记录缺少跨条目的文件路径所有权约束

- `DownloadHistoryStore.record()` 会把输入 file URL 转成相对路径，并用 `Set(relativePaths)` 检查当前新记录内部没有重复路径；但它没有检查这些路径是否已经被现有其他历史记录引用。
- `loadEntries()` 只对每条记录分别调用 `isValidEntry`，也没有验证不同记录的 `relativePaths` 集合互不重叠。因此，历史 JSON 中即使两条记录指向同一个相对路径，也会通过当前结构校验。
- `remove()` / `finishPendingDeletion()` 按被删除记录的 journal 路径直接移除文件，不会先检查其他历史记录是否仍引用该路径。若发生跨记录路径重叠，删除其中一条记录会把另一条记录所指向的文件一起删除，留下仍显示在历史列表、但文件已不存在的记录。
- 当前生产下载 handler 先为每个任务原子预留独立目录，四种下载方式都使用各自目录；因此本批没有找到现行正常下载 UI 会制造跨条目相同路径的调用路径，也没有实际复现文件误删。此项是存储层对旧数据、共享路径调用者或未来新增下载入口缺少防御性约束，不应描述成已发生的用户数据丢失。
- 定级 P3（条件性数据一致性风险）。建议在 `record()` 中拒绝与现有记录重叠的路径，并在 `loadEntries()` 对历史文件执行全局所有权校验；若确实需要兼容共享路径，则删除某条历史时应先确认没有其他记录引用该文件，或将文件所有权显式建模。补充两条历史记录共用一个路径、删除其中一条，以及带重叠路径的删除 journal 恢复测试。

### 测试覆盖核对

- `testDownloadOutputDirectoryCleanup` 覆盖目录占用与清理边界；`testDownloadHistoryStore` 覆盖逐文件删除、symlink 安全和非跟踪文件保留。
- 现有测试没有覆盖不同历史记录之间共享相同 relativePath 的情况，也没有覆盖加载时拒绝跨条目路径重叠。
- 本轮为代码静态审查与现有测试断言核对，未执行 CI、模拟器或 iPad 实机测试；没有把静态路径判断描述为复现结果。

### 既有问题状态

- P2：下载历史容量策略会阻止新任务；需要产品层面明确文件保留/删除意图。
- P2：Steam Depot 多文件发布无法保证进程崩溃/断电时整目录原子提交。
- P2：下载管线缺少覆盖整项任务的统一绝对 deadline。
- P2：启动恢复在恢复成功前设置 didRestoreTaskState，历史读取错误可能导致误标 interrupted 且同一页面生命周期不再自动重试。
- P2：Supply Station UGC per-task redirect policy 未显式传入 same-origin 策略。
- P2：Depot Key CM 目录失败缺少备用回退、上层吞并拒绝错误。
- P2：公开 SteamPipe 在 HTTPS 失败后回退 HTTP 的内容真实性风险，仍待产品决策。
- P2：Steam 二维码登录失败后重试使用未受 sheet 生命周期管理的 Task。
- P3：前置流程卡片可能因终态任务记录被回收而永久显示等待。
- P3：前置计划对“本地已存在”的判断是静态快照；历史/文件删除后计划状态不刷新。
- P3：计划达到 10 项后无条件淘汰最早快照；活动流程可能失去分组追踪。
- P3：历史删除 journal 经历史刷新恢复时，没有同步协调 completed 任务记录和导出 ZIP。
- P3：依赖图最大 100 个前置与任务账本默认 100 条记录不匹配；最坏情况下前置全部入队后父 Mod 入队失败。
- 本轮新增 1 项条件性 P3：不同历史记录可引用同一相对路径，删除其中一条记录可能删除另一条仍引用的文件；当前 handler 的独立目录机制未显示正常生产触发路径。
- P3：Steam Web API 详情 fallback 未核对返回 PublishedFileID。
- P3：Manifest Signature section 缺失 / 重复未校验。
- P3：CM uint32 字段使用 truncating conversion。
- P3：VBKV CRC32 未验证。

### 本批结论

- 当前生产下载流程通过原子目录预留实现每个任务独立输出；失败清理和历史删除采用非递归空目录清理，未发现新的共享目录误删路径。
- 新增问题属于历史存储层的跨记录路径所有权约束缺失；常规 handler 当前通过独立目录规避了触发条件，但历史数据校验和删除操作本身未建立该不变量。
- 本批仅追加审查日志；PR #2 继续保持 Draft / Open / Unmerged，未经用户明确授权不得合并。应用源码、main、分支名、仓库权限及可见性均未修改。


## 2026-12-25 续审批次（十七）

### 审查基线与范围

- PR #2 HEAD（写入前）：`6896e6d5d4d4e828029aedf0ce9b958b5415244e`；base/main：`f01900b5d8be74e34fc3ac2f611a430ef0d77e97`。写入前 PR 为 Draft / Open / Unmerged，GitHub 返回 mergeable=true。
- 对照最后一次应用代码测试基线 `0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9`，写入前分支领先 17 个提交、落后 0 个提交；差异仍只有本审查日志，应用源码未变化。
- 本批进一步检查任务队列取消按钮与 worker、任务账本状态转换、失败/取消重试、DownloadProgressDelegate、Steam/Supply Station Depot 下载取消传播、临时 chunk 目录与文件 assembly 回滚，以及对应 Smoke Tests。仅追加本日志，不修改应用源码。

### 取消与重试链路复核：未发现新增独立缺陷

- UI 的“取消当前下载”操作调用当前 `activeTransferTask.cancel()`；队列 worker 自身不被取消，而是等待当前 transfer 收尾。当前执行任务把 `Task.isCancelled`、`CancellationError` 和 `URLError.cancelled` 归入取消分支，尝试将该任务转为 `cancelled`；worker 收尾后仍可继续取下一条 queued 任务。
- `DownloadTaskStore` 只允许 queued → running/cancelled、running → completed/failed/cancelled/interrupted，以及 failed/cancelled/interrupted → queued。completed 不允许直接重新启动；失败/取消重试会递增 attempt，并生成新的 queueOrder，避免重试旧任务插队越过已经等待的任务。
- 重试通过状态转换更新同一任务记录，不重建任务身份；来源、sourceItemID、AppID / PublishedFileID、下载 method、Steam branch 和选定 manifestID 均保留。现有 `testDownloadTaskStore` 覆盖任务 FIFO、运行后取消、重试移到队尾、Steam 版本选择保留以及不同来源重试。
- 直接文件下载使用 URLSession task cancellation handler；delegate 在失败回调中删除 staging 文件，成功回调才把 staging 文件移动到目标目录。调用方在 await 后再次检查 Task cancellation；若取消已生效，则删除刚提交的目标文件并抛出取消错误。Steam / Supply Station handler 的失败分支还会尝试删除本次预留的空目录。
- SteamPipe / Supply Station UGC 在请求 manifest、每个 chunk、解码后和文件组装阶段检查 cancellation；chunk cache 使用任务独立 UUID 临时目录并通过 defer 清理。文件 writer 在 staging、目录创建和逐文件发布阶段接受 cancellation check；正常取消/抛错会回滚本次 staging 和已发布文件。
- 现有 `testSupplyStationUGCHandlerCancelsInFlightChunkRequest` 使用延迟的 mock chunk 请求验证取消确实停止进行中的 URLProtocol 请求，并断言不留下输出目录或成功历史；Depot writer 测试在 assembly 中主动触发 CancellationError，并断言输出根目录为空。此前已有的本地 HTTP 慢速取消 fixture 也覆盖直接下载取消边界。
- 未发现当前 UI 取消动作会删除其他排队任务、把当前活动任务直接从账本删除、把取消状态误记为完成，或绕过来源隔离。取消操作发生在传输已完成且最终文件已经提交之后时，完成与取消之间存在正常的收尾竞态窗口；本批未将“提交已完成后取消来不及生效”扩大认定为独立缺陷。
- 本轮为静态代码审查与现有测试断言核对，没有执行 CI 或实机测试；未声称重新运行这些测试。

### 既有问题状态

- P2：下载历史容量策略会阻止新任务；需要产品层面明确文件保留/删除意图。
- P2：Steam Depot 多文件发布无法保证进程崩溃/断电时整目录原子提交。
- P2：下载管线缺少覆盖整项任务的统一绝对 deadline。
- P2：启动恢复在恢复成功前设置 didRestoreTaskState，历史读取错误可能导致误标 interrupted 且同一页面生命周期不再自动重试。
- P2：Supply Station UGC per-task redirect policy 未显式传入 same-origin 策略。
- P2：Depot Key CM 目录失败缺少备用回退、上层吞并拒绝错误。
- P2：公开 SteamPipe 在 HTTPS 失败后回退 HTTP 的内容真实性风险，仍待产品决策。
- P2：Steam 二维码登录失败后重试使用未受 sheet 生命周期管理的 Task。
- P3：前置流程卡片可能因终态任务记录被回收而永久显示等待。
- P3：前置计划对“本地已存在”的判断是静态快照；历史/文件删除后计划状态不刷新。
- P3：计划达到 10 项后无条件淘汰最早快照；活动流程可能失去分组追踪。
- P3：历史删除 journal 经历史刷新恢复时，没有同步协调 completed 任务记录和导出 ZIP。
- P3：依赖图最大 100 个前置与任务账本默认 100 条记录不匹配；最坏情况下前置全部入队后父 Mod 入队失败。
- P3：不同历史记录可能引用同一个相对路径；删除其中一条可能删除另一条仍引用的文件，当前生产 handler 的独立目录机制未显示正常触发路径。
- P3：Steam Web API 详情 fallback 未核对返回 PublishedFileID。
- P3：Manifest Signature section 缺失 / 重复未校验。
- P3：CM uint32 字段使用 truncating conversion。
- P3：VBKV CRC32 未验证。

### 本批结论

- 队列串行执行、取消传播、状态转换和重试顺序在代码中有明确边界；直接下载与 UGC chunk/assembly 的取消清理也有针对性测试断言。
- 本轮没有新增可独立确认的 P2 / P3 缺陷；此前已记录的整任务缺少绝对 deadline、Depot 多文件崩溃非原子提交和 QR 登录重试 Task 生命周期问题仍需单独处理，不因本轮复核而视为解决。
- 后续审查可转向来源请求响应与模型绑定边界，特别是 Steam CM / Supply Station 协议数据在进入 UI、缓存与历史状态之前的身份一致性和异常响应处理。
- 本批仅追加审查日志；PR #2 继续保持 Draft / Open / Unmerged，未经用户明确授权不得合并。应用源码、main、分支名、仓库权限及可见性均未修改。


## 2026-12-25 续审批次（十八）

### 审查基线与范围

- PR #2 HEAD（写入前）：`b9b64de562ccb0f6f3ef75ee30d59c855417bbb1`；base/main：`f01900b5d8be74e34fc3ac2f611a430ef0d77e97`。写入前 PR 为 Draft / Open / Unmerged，GitHub 返回 mergeable=true。
- 对照最后一次应用代码测试基线 `0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9`，写入前分支领先 18 个提交、落后 0 个提交；差异仍只有本审查日志，应用源码未变化。
- 本批只读检查 `SteamCMPublishedFileDetailsParser`、`SteamCMWorkshopQueryParser`、Steam CM 详情/依赖/预览调用方，以及 `SupplyStationAPIClient` 的 catalog / item / descriptor / token 解析与相关 Smoke Tests。重点关注请求标识绑定、重复响应身份和远端数值边界。仅追加本日志，不修改应用源码。

### 身份与异常响应核查

#### P3 — Steam CM 工坊响应未强制 PublishedFileID 在单个响应中唯一

- `SteamCMPublishedFileDetailsParser.parse()` 遍历响应中的每个 detail field 并逐条追加结果；它要求每条记录包含 PublishedFileID，但没有用 Set 检查同一个响应是否重复返回同一 ID，也没有比较重复记录内容是否完全一致。
- `SteamCMWorkshopQueryParser.parse()` 同样逐条追加结果，没有去重或拒绝重复 PublishedFileID。生成的 `SteamWorkshopBrowseItem.id` 直接等于 PublishedFileID，因此重复记录会把相同 SwiftUI Identifiable ID 带入列表。
- 详情调用方的取舍还不一致：`requestWorkshopItemDetails()` / `requestWorkshopRequiredItems()` 使用 `first(where:)` 取第一条匹配记录；`requestWorkshopPreviewURLs()` 则遍历全部返回项并写入同一个字典键，若重复则后出现的预览会覆盖先前结果。若服务端意外返回同 ID、不同字段的重复记录，详情内容与预览结果可能来自不同记录；Browse 列表还可能产生重复行 identity。
- 这不是已发现的跨任务/跨来源串线：请求仍以 PublishedFileID 区分；当前没有实际 Steam CM 日志证明服务端返回过重复记录。本项是对畸形或异常响应缺少一致性拒绝策略，定级 P3。
- 建议：在 CM details 与 QueryFiles parser 中对每个响应建立 ID 集合；相同 ID 第二次出现时，若记录完全相同可选择明确去重，否则抛 malformedProtobuf。对 QueryFiles 还可将重复 PublishedFileID 作为 malformed response，避免相同 Identifiable ID 进入 SwiftUI。补充重复 ID 完全相同与字段冲突两类 fixture，验证解析器行为确定且一致。

#### P3 — 远端分页/总数数值缺少溢出保护，畸形响应可能触发运行时整数陷阱

- `SteamCMWorkshopQueryParser.parse()` 从 protobuf field 1 读取 UInt64 total 后直接执行 `Int(...)`。若错误或恶意 CM 响应提供大于 `Int.max` 的 varint，Swift 的非精确整数转换会触发运行时陷阱，而不是返回解析错误。
- `SupplyStationCatalogPage.parse()` 的 page、pageSize 分别经 `Int(text)` 转换；字符串超出 Int 范围会变成 nil，但代码没有验证二者为正数或处于合理上限。随后当未提供 totalPages、且存在 totalCount 时，计算 `Int64(page) * Int64(pageSize)`，两个可表示的较大整数相乘仍可能溢出并触发运行时整数陷阱。此计算即使响应提供了 `hasNextPage`，也会先计算 `derivedHasNext`。
- 这两处均由远端响应字段控制；在异常数值进入解析器时，可能导致应用崩溃，而不是按 invalidResponse / malformedProtobuf 失败关闭。当前 Steam 请求页码在调用前限制为 1...1000，Supply Station 请求参数也限制 page/pageSize，但这些限制没有用于验证响应体返回的 page/pageSize/total。
- 定级 P3：需要上游返回异常数值，未观察到真实响应触发，也未在本轮执行崩溃复现。
- 建议：Steam 的 UInt64 total 使用 checked conversion（如 `Int(exactly:)`），不可表示时返回 malformedProtobuf；Supply Station 对返回 page/pageSize/totalPages 做正值与合理上限检查，并使用 `multipliedReportingOverflow` / `addingReportingOverflow` 或避免乘法的安全比较。加入 `Int.max + 1` protobuf total，以及两个可表示但乘积溢出的 page/pageSize fixture，断言抛出格式错误而不是陷阱。

### 已核实的正常保护

- Supply Station descriptor 在 decode 后调用 `validated(for:publishedFileID:)`，要求响应 AppID 和 PublishedFileID 与请求完全一致，并检查 expiry、DIRECT / UGC 必需字段、32-byte depot key 和 HTTPS endpoints。
- Supply Station catalog 的每个 item 都要求正数 PublishedFileID；catalog fetch 会传入 expectedAppID，过滤 AppID 不匹配记录；单项详情额外比较返回 AppID 和 PublishedFileID 与请求值。
- Supply Station CDN token 要求返回 origin 与预先验证的 endpoint origin 相同，且 token 包含有效且未过期的 `expiration_time`。
- Steam CM 单项详情调用会再次检查响应 PublishedFileID 与请求值完全相等，并要求 result=1；Steam API fallback 缺少该检查是早先已登记的 Round 5 P3，本轮未重复计数。
- PICS AppInfo / PackageInfo 已按 requested ID 过滤，且同一响应中重复 buffer 内容冲突会被拒绝。该既有保护没有扩展到 PublishedFileDetails / QueryFiles parser，这正是本批重复身份发现的边界。
- 本轮没有发现 Supply Station descriptor / catalog item 把不匹配的 AppID / PublishedFileID 直接交给下载执行器的新路径，也没有发现 CDN token 可被绑定到其他 origin 的新路径。

### 测试覆盖核对

- `testSteamCMWorkshopQueryRequestAndResponse` 只构造一条 QueryFiles detail，未覆盖重复 PublishedFileID，也未覆盖 field 1 total 超过 Int.max。
- `testSteamCMPublishedFileDetailsParser` 只构造一条详情记录，未覆盖重复 ID、重复 ID 内容冲突。
- `testSupplyStationCatalogPageParsing` 覆盖正常分页、错误 envelope、错误 AppID 和非法 PublishedFileID，但没有测试响应分页字段为负数、极大值或乘法溢出。
- 本轮为代码静态审查与测试断言核对，没有执行 CI、模拟器或 iPad 实机测试；未声称线上响应异常或崩溃已复现。

### 既有问题状态

- P2：下载历史容量策略会阻止新任务；需要产品层面明确文件保留/删除意图。
- P2：Steam Depot 多文件发布无法保证进程崩溃/断电时整目录原子提交。
- P2：下载管线缺少覆盖整项任务的统一绝对 deadline。
- P2：启动恢复在恢复成功前设置 didRestoreTaskState，历史读取错误可能导致误标 interrupted 且同一页面生命周期不再自动重试。
- P2：Supply Station UGC per-task redirect policy 未显式传入 same-origin 策略。
- P2：Depot Key CM 目录失败缺少备用回退、上层吞并拒绝错误。
- P2：公开 SteamPipe 在 HTTPS 失败后回退 HTTP 的内容真实性风险，仍待产品决策。
- P2：Steam 二维码登录失败后重试使用未受 sheet 生命周期管理的 Task。
- P3：前置流程卡片可能因终态任务记录被回收而永久显示等待。
- P3：前置计划对“本地已存在”的判断是静态快照；历史/文件删除后计划状态不刷新。
- P3：计划达到 10 项后无条件淘汰最早快照；活动流程可能失去分组追踪。
- P3：历史删除 journal 经历史刷新恢复时，没有同步协调 completed 任务记录和导出 ZIP。
- P3：依赖图最大 100 个前置与任务账本默认 100 条记录不匹配；最坏情况下前置全部入队后父 Mod 入队失败。
- P3：不同历史记录可能引用同一个相对路径；删除其中一条可能删除另一条仍引用的文件，当前生产 handler 的独立目录机制未显示正常触发路径。
- P3：Steam Web API 详情 fallback 未核对返回 PublishedFileID。
- P3：Manifest Signature section 缺失 / 重复未校验。
- P3：CM uint32 字段使用 truncating conversion。
- P3：VBKV CRC32 未验证。
- 本轮新增 2 项条件性 P3：Steam CM PublishedFileDetails / QueryFiles 响应没有强制 PublishedFileID 唯一；Steam CM / Supply Station 远端分页数字存在未防护的整数转换或乘法溢出路径。

### 本批结论

- Supply Station descriptor、单项详情、catalog AppID 过滤及 CDN token origin 绑定具有明确校验；Steam CM 单项详情也会核对请求 PublishedFileID。本轮没有发现这些既有身份校验被绕过的新调用路径。
- 新增两项属于异常响应解析健壮性：重复 Steam CM IDs 可能造成不一致或 UI 重复 identity；超范围 / 极端分页数值可能触发运行时整数陷阱。均为静态确认，不代表真实 Steam 或补给站已返回此类数据。
- 本批仅追加审查日志；PR #2 继续保持 Draft / Open / Unmerged，未经用户明确授权不得合并。应用源码、main、分支名、仓库权限及可见性均未修改。


## 2026-12-25 续审批次（十九）

### 审查基线与范围

- PR #2 HEAD（写入前）：`03f63f3571d743de0b8ab1f8caea3f45b8de442d`；base/main：`f01900b5d8be74e34fc3ac2f611a430ef0d77e97`。写入前 PR 为 Draft / Open / Unmerged，GitHub 返回 mergeable=true。
- 对照最后一次应用代码测试基线 `0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9`，写入前分支领先 19 个提交、落后 0 个提交；差异仍只有本审查日志，应用源码未变化。
- 本批只读检查 `SteamProtobufMessage.decode()`、`SteamCMPacketCodec`、Steam CM PICS 多片段接收与 payload parser、`SteamCMWorkshopQueryParser`、Steam AppInfo / PublishedFileDetails 字段映射，以及相关 Smoke Tests。重点复核资源消耗上限、响应身份绑定和之前未覆盖的字段边界。仅追加本日志，不修改应用源码。

### 新增发现

#### P3 — Protobuf 解码器限制了消息字节数，但没有限制字段数量，可能发生内存放大

- `SteamProtobufMessage.decode()` 将单条消息限制为 `maximumMessageBytes = 16 MiB`，并限制字段编号、varint 长度、wire type 和 length-delimited 数据边界；但解析循环没有限制最终 `fields.count`。
- 一个字段只需很少的编码字节即可占用一个 `SteamProtobufField` 数组元素。若收到大量重复的短 varint / 空字段，16 MiB 输入可以被展开为数百万个 Swift 字段对象；字段数组及其 associated value / Data 元数据会占用远高于输入包本身的内存。
- 解码器会在返回前完整构建字段数组，调用方随后才按字段编号筛选需要内容。因此，外部 CM 响应即使没有超过 16 MiB 单包上限，也可能先触发显著内存分配，低内存设备上存在内存压力或被系统终止的可能。
- 当前没有发现真实 Steam CM 响应出现异常字段密度，也没有执行内存压力或设备崩溃复现；这是静态确认的资源上限缺口，定级 P3。
- 建议增加明确的单消息最大字段数量（并评估嵌套消息累计字段预算），达到上限时抛出 `packetTooLarge` / `malformedProtobuf`。测试构造大量两字节短字段，验证在达到字段数限制时及时拒绝，而不是完整构建超大数组。

#### P3 — Steam CM QueryFiles 不核对响应条目的 consumer_appid 与请求 AppID

- `SteamCMMessageBuilder.publishedFileQueryFilesRequestBody()` 会在请求中同时写入 `creator_appid` 与 `appid`，当前浏览路径两者均使用用户正在浏览的 AppID。
- `SteamCMPublishedFileDetailsParser` 已将 PublishedFileDetails 的 field 5 解析为 `consumerAppID`；但 `SteamCMWorkshopQueryParser.parse()` 对 QueryFiles 的每条详情没有读取或验证 field 5，而是直接把调用参数 `appID` 写入 `SteamWorkshopBrowseItem.appID`。
- 因此，若 CM 返回的详情记录携带了与当前查询 AppID 不一致的 `consumer_appid`，解析器仍会把该条目标记为当前游戏的工坊项目，列表后续打开详情或发起下载时会继续使用请求时的 AppID。该路径可能把异常跨游戏条目错误归属到当前游戏。
- 请求参数已明确限定目标 AppID，且服务端通常应按该筛选条件返回结果；本轮没有观察到真实 Steam 返回跨 AppID 条目。建议将其视为异常响应下的身份校验缺口，定级 P3，而非已发生的跨游戏串线。
- 建议：当 field 5 存在时，要求其为合法的 UInt32 且等于请求 AppID；若该字段按协议允许缺失，应明确缺失时的兼容策略，但不得接受明确冲突值。添加 mock detail，分别覆盖匹配、缺失和不匹配 AppID。

### 既有协议路径复核

- Protobuf varint 最多读取 10 个字节，并检查第 10 字节是否超出 UInt64；field number、wire type、fixed32 / fixed64 和 length-delimited 边界均有检查。没有确认新的越界读取缺陷。
- Steam CM packet codec 对 packet、header 和 EMsg.Multi nested packet 数量设置上限；Multi 解压前检查声明长度不超过最大 packet 大小，逐个验证 frame 长度并重新解码嵌套 packet。
- PICS AppInfo / PackageInfo 请求按 jobIDTarget 和预期 message ID 接收响应；AppInfo 外层流程有绝对 deadline 与取消 handler，PackageInfo 诊断请求另有共享 deadline、取消检查和响应片段/字节上限。本批未确认新的跨请求串线或无界等待缺陷。
- `SteamPICSPayloadParser` 按 requested AppID / PackageID 过滤嵌套记录；同一响应中冲突的重复 AppInfo / PackageInfo buffer 会拒绝；responsePending 结束状态、missing token 与 unknown ID 仍有显式处理。未发现新的 PICS 身份错配。
- Steam CM 登录 header 的 clientSessionID、consumer_appid 和 Depot Key response depotID 已有先前登记的 UInt32 截断转换风险；本轮没有重复登记。LoggedOff / EResult 的 Int32 truncating conversion 属于对有符号协议值的现有解码路径，本轮未确认新的独立错误。
- QR auth challenge URL 继续限制为 Steam 官方域名的 HTTPS 地址；账户 token 仅保存在内存 / Keychain 会话层，没有在本轮发现新的日志或任务账本泄露路径。

### 测试覆盖核对

- `testSteamCMRejectsMalformedInput` 覆盖截断 protobuf 与不支持的 group wire type，但没有覆盖单消息最大字段数量或大量短字段的内存放大。
- `testSteamCMWorkshopQueryRequestAndResponse` 检查请求 AppID / creatorAppID 参数及正常 QueryFiles 返回，但 fixture 没有给结果 detail 设置 consumer_appid，也没有构造响应 AppID 与请求不一致的条目。
- 现有 PICS parser tests 覆盖正常 AppInfo / PackageInfo 返回、请求 ID 过滤和冲突 buffer；没有覆盖通用 protobuf field-count 预算，因为当前解码器没有该预算。
- 本轮为静态代码审查与测试断言核对，没有执行 CI、模拟器或 iPad 实机测试；没有声称发生过线上跨 AppID 响应或内存崩溃。

### 既有问题状态

- P2：下载历史容量策略会阻止新任务；需要产品层面明确文件保留/删除意图。
- P2：Steam Depot 多文件发布无法保证进程崩溃/断电时整目录原子提交。
- P2：下载管线缺少覆盖整项任务的统一绝对 deadline。
- P2：启动恢复在恢复成功前设置 didRestoreTaskState，历史读取错误可能导致误标 interrupted 且同一页面生命周期不再自动重试。
- P2：Supply Station UGC per-task redirect policy 未显式传入 same-origin 策略。
- P2：Depot Key CM 目录失败缺少备用回退、上层吞并拒绝错误。
- P2：公开 SteamPipe 在 HTTPS 失败后回退 HTTP 的内容真实性风险，仍待产品决策。
- P2：Steam 二维码登录失败后重试使用未受 sheet 生命周期管理的 Task。
- P3：前置流程卡片可能因终态任务记录被回收而永久显示等待。
- P3：前置计划对“本地已存在”的判断是静态快照；历史/文件删除后计划状态不刷新。
- P3：计划达到 10 项后无条件淘汰最早快照；活动流程可能失去分组追踪。
- P3：历史删除 journal 经历史刷新恢复时，没有同步协调 completed 任务记录和导出 ZIP。
- P3：依赖图最大 100 个前置与任务账本默认 100 条记录不匹配；最坏情况下前置全部入队后父 Mod 入队失败。
- P3：不同历史记录可能引用同一个相对路径；删除其中一条可能删除另一条仍引用的文件，当前生产 handler 的独立目录机制未显示正常触发路径。
- P3：Steam Web API 详情 fallback 未核对返回 PublishedFileID。
- P3：Manifest Signature section 缺失 / 重复未校验。
- P3：CM uint32 字段使用 truncating conversion。
- P3：VBKV CRC32 未验证。
- P3：Steam CM PublishedFileDetails / QueryFiles 响应未强制 PublishedFileID 唯一。
- P3：Steam CM / Supply Station 分页数值存在未防护的整数转换或乘法溢出路径。
- 本轮新增 2 项条件性 P3：通用 Protobuf decoder 缺少字段数量上限，可能在 16 MiB 输入下放大内存消耗；Steam CM QueryFiles 未核对响应 detail 的 consumer_appid 与请求 AppID 是否一致。

### 本批结论

- Steam CM 的 packet / protobuf 字节与帧边界、PICS 请求关联和 AppInfo / PackageInfo 的 requested-ID 过滤已有多层保护；本轮未发现新的请求串线或授权绕过。
- 新增问题集中在解析器“资源预算”和“结果条目与查询目标身份绑定”两处：均为条件性防御性问题，未观察到真实线上事件。
- 本批仅追加审查日志；PR #2 继续保持 Draft / Open / Unmerged，未经用户明确授权不得合并。应用源码、main、分支名、仓库权限及可见性均未修改。


## 2026-12-25 续审批次（二十）

### 审查基线与范围

- PR #2 HEAD（写入前）：`355fc94391e4c8926c7d5cdce903d7c4e32faa66`；base/main：`f01900b5d8be74e34fc3ac2f611a430ef0d77e97`。写入前 PR 为 Draft / Open / Unmerged，GitHub 返回 mergeable=true。
- 对照最后一次应用代码测试基线 `0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9`，写入前分支领先 20 个提交、落后 0 个提交；差异仍只有本审查日志，应用源码未变化。
- 本批只读检查 Supply Station catalog / 单项详情解析、目录列表 SwiftUI Identifiable 使用、descriptor / CDN token 校验、UGC CDN 授权刷新与相关 Smoke Tests。重点核对同一条目 ID 的唯一性与 token expiry 解释是否一致。仅追加本日志，不修改应用源码。

### 新增发现

#### P3 — Supply Station catalog 不检查 PublishedFileID 重复，可能向 SwiftUI 列表提供重复 Identifiable ID

- `SupplyStationCatalogItem.id` 直接返回 `publishedFileID`；`SupplyStationCatalogPage.parse()` 对服务端 `items` 数组逐项调用 `SupplyStationCatalogItem.parse()` 后使用 `compactMap`，没有记录已出现的 PublishedFileID，也没有拒绝或合并重复项。
- `ContentView.supplyStationResultsSection` 直接使用 `ForEach(supplyStationItems)` 展示目录结果。因此，同一响应若两次返回同一个 PublishedFileID，就会让两个列表元素拥有相同 Identifiable ID；若两条记录字段不同，还会使 UI diffing 无法稳定区分哪一条数据更新，可能表现为行状态错配、重复行刷新异常或其中一行未按预期更新。
- 当前目录请求会传入 expectedAppID，解析器会过滤 AppID 不匹配或 ID 非法的条目；单项详情还会再次核对 appID 与 PublishedFileID。因此，本项不表示已有跨 AppID 下载串线，只是目录集合缺少同一 AppID 下的 ID 唯一性检查。
- 当前没有真实 Supply Station catalog 响应重复 PublishedFileID 的记录，也没有在设备上复现 SwiftUI diffing 异常。定级 P3，属于畸形目录响应的 UI identity 防御缺口。
- 建议：在 `SupplyStationCatalogPage.parse()` 中建立本页 PublishedFileID 集合。重复 ID 的完全相同记录可明确去重；若同 ID 的标题、预览或其他业务字段冲突，应拒绝整页或拒绝冲突项并记录安全的诊断。测试覆盖完全重复与冲突重复两种 fixture。

#### P3 — CDN token 查询串允许重复 expiration_time，客户端缓存有效期可能与 CDN 解释不一致

- `SupplyStationEndpoint.validationResult()` 会校验 query 的基本 URL 编码、换行和 fragment，但不限制同名 query key 的重复次数。
- `SupplyStationToken.validated()` 使用 `queryItems?.first(where: { $0.name == "expiration_time" })` 读取第一个 expiration_time，校验该值为正格式的 Int64 且晚于当前时间；随后把完整、未经规范化的原始 query 原样保存在 `ValidatedSupplyStationToken.query` 中。
- `SupplyStationDownloadSession` 使用这个由第一个 expiration_time 得出的 `expiresAt` 决定是否复用缓存 token，但发往 CDN 的请求会携带原始完整 query。若异常 token query 含有两个不同的 expiration_time，客户端按第一个值判断缓存有效期，而 CDN 或其前置代理可能按另一个重复值解释、拒绝或判定授权过期，造成不必要的 401/403、重复刷新或下载失败。
- 该问题不会让客户端绕过 CDN 对签名授权的验证；风险是授权有效期解析不一致导致的可用性问题。本轮没有观察到真实 token 含重复键或对应 401/403，定级 P3。
- 建议：解析 token query 后要求 expiration_time 恰好出现一次；如协议明确允许重复值，则至少要求所有同名值完全一致，并确保服务端与客户端采用相同规则。测试覆盖单个有效值、完全重复值、冲突重复值和首值有效但后值过期的情况。

### 既有路径复核

- Supply Station catalog fetch 会把请求 AppID 作为 expectedAppID 传入 parser；每条有效 catalog item 必须有可解析 AppID 且与请求相同。单项详情还核对响应 AppID 和 PublishedFileID。
- Supply Station 下载任务执行前会验证 source、AppID、PublishedFileID 及 sourceItemID 一致；descriptor 的 appID / publishedFileID 必须与任务请求严格相同。
- UGC descriptor 要求正数 manifest/depot/requestCode、32-byte depot key 和至少一个有效 HTTPS endpoint；DIRECT descriptor 要求 HTTPS URL。
- CDN token 的 normalized origin 必须与正在访问的 endpoint origin 相同；CDN 下载会按 descriptor/ token 的绝对 expiry 与 safety window 决定刷新，授权失败后只进行有界重试和一次 descriptor refresh。
- Supply Station catalog 的 preview/image URL 限定 HTTPS；其 workshopURL 只作为解析模型字段，当前查看与下载流程不以该字段作为授权 URL；下载路径使用独立 descriptor。
- 没有发现 Supply Station 单项详情绕过 AppID / PublishedFileID 校验、将目录 preview 来源混作下载授权，或将 CDN token 绑定到不同 endpoint origin 的新路径。

### 测试覆盖核对

- `testSupplyStationCatalogPageParsing` 覆盖了合法 ID、错误 AppID、非法 PublishedFileID、HTTPS 图片筛选和下一页标志；没有构造同页重复 PublishedFileID。
- `testSupplyStationTokenIntegerExpiry` 覆盖小数 expiration_time 与超过 Int64 范围的值；token fixture 均只有一个 expiration_time，没有重复同名参数测试。
- UGC handler / session mock tests 覆盖 token 过期后刷新、descriptor 内容变化保护、取消和传输失败清理；没有覆盖重复 expiration_time 导致的客户端 / CDN 解析分歧。
- 本轮为静态代码与测试覆盖核对，没有执行 CI、模拟器或 iPad 实机测试；没有声称已观察到真实目录重复条目或 token 解析故障。

### 本批结论

- Supply Station 的主要下载身份绑定、详情二次核验、descriptor 内容身份固定、CDN origin 绑定与授权刷新流程总体具备保护；本轮未发现身份校验被绕过。
- 新增两项条件性 P3：catalog 列表缺少 PublishedFileID 唯一性保证；CDN token query 允许重复 expiration_time，客户端与服务端可能对缓存有效期产生不同解释。
- 本批仅追加审查日志；PR #2 继续保持 Draft / Open / Unmerged，未经用户明确授权不得合并。应用源码、main、分支名、仓库权限及可见性均未修改。


## 2026-12-25 续审批次（二十一）

### 审查基线与范围

- PR #2 HEAD（写入前）：`9dc43438617831c5e98b2cdb19ea99c0ba943d38`；base/main：`f01900b5d8be74e34fc3ac2f611a430ef0d77e97`。写入前 PR 为 Draft / Open / Unmerged，GitHub 返回 mergeable=true；当前仓库 API 元数据明确为 `public`。
- 对照最后一次应用代码测试基线 `0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9`，写入前分支领先 21 个提交、落后 0 个提交；差异仍只有本审查日志，应用源码没有变化。
- 本批检查公开仓库可发现性、历史文档交叉链接、凭证模式、GitHub Actions 最小权限、Xcode 工程签名/权限声明和 Info.plist 文件共享设置。仅追加本日志，不修改应用源码、配置或其他文档。

### 新增发现

#### P2 — 历史文档公开保留旧仓库路径，GitHub 永久重定向直接暴露当前仓库身份

- 当前仓库 `SX103057/q7m4v9c2-n8x5p1r6` 的 GitHub API 元数据为 `visibility=public`，repository ID 为 `1478798797`。
- 对旧仓库路径 `SX103057/111111111111111` 发起 GitHub API 查询，GitHub 返回 `Moved Permanently`，并将其指向 `https://api.github.com/repositories/1478798797`；该 repository ID 与当前仓库完全相同。这说明旧路径不是失效的历史链接，而是当前仓库改名后的永久别名。
- 当前 PR 分支至少有 35 处旧路径引用，分布在以下公开文档：
  - `docs/CAT_STATION_V1_0_5_APK_ANALYSIS.md`：3 处；
  - `docs/PROJECT_CONTEXT_ADDENDUM_2026-12-03.md`：8 处；
  - `docs/PROJECT_CONTEXT_ADDENDUM_2026-12-05.md`：2 处；
  - `docs/PROJECT_CONTEXT_ADDENDUM_2026-12-07_SUPPLY_STATION.md`：22 处。
- 更关键的是，2026-12-07 补记第 186 行明确写出“实际仓库是 `SX103057/111111111111111`”，同时同一文档保留了旧仓库的 Actions run 和 unsigned IPA artifact 直链。访问任一旧路径即可由 GitHub 永久迁移定位到当前 repository ID。
- PR #2 当前为 public repository 上的 Open/Draft PR；因此这些分支文档可通过公开 PR 内容查看，并不需要等待合并进 main 才会暴露。
- 影响：没有证据表明这里泄露了密码、Steam cookie、CDN token 或 Depot Key；但它直接破坏了此前“使用随机仓库名降低关键词发现概率”的目标。知道旧名称或旧 CI/artifact 链接的人可以反向定位当前仓库。按用户明确提出的仓库隐蔽目标，本项定级 P2（公开信息关联 / 可发现性泄露），不是应用运行时漏洞。
- 建议修复时，从公开分支文档中移除旧仓库全路径与旧 Actions/artifact 深链；历史状态可保留为日期、commit 前缀、run number 与测试结论，不必暴露可反向解析的旧 owner/repo 路径。对外公开的项目上下文应只保留必要摘要，详尽内部时间线应放在非公开位置。**本轮没有执行这些修改**，因为当前授权仍只允许追加审查日志。

### 其他公开面核查

- 对 README、项目上下文、Cat Station APK 分析、各日期补记、Steam UGC 协议文档、STS2 产品需求、第三方声明和工程/工作流配置运行常见高置信度凭证模式检查；未命中 PEM 私钥、常见 GitHub/AWS/Google/Slack API key、JWT 形态、Bearer 凭证、Steam 登录 cookie、邮箱地址、用户 home 路径或 RFC1918 私有 IP。该扫描不是 GitHub Secret Scanning 的替代品，也不能证明不存在所有未知格式的敏感数据。
- `.github/workflows/ios-build.yml` 声明 `permissions: contents: read`；未发现引用 `secrets.*` 或显式提升仓库写权限的步骤。手动 UGC 探针把输入放入环境变量并作为带引号的单独 CLI 参数传递，未发现 shell 字符串拼接注入路径。
- 工作流使用官方 `actions/checkout@v4` 与 `actions/upload-artifact@v4` tag，而非固定 commit SHA；这属于可选供应链加固项。当前 workflow 的仓库 token 权限只有 contents:read，本轮未把该惯例单独升级为缺陷。
- Xcode 工程未发现配置 Development Team、Provisioning Profile 或自定义 Entitlements 文件；CI Release build 明确禁用代码签名。
- `Info.plist` 打开了 `UIFileSharingEnabled` 与 `LSSupportsOpeningDocumentsInPlace`。这使 Documents 目录中的下载内容可通过 iOS Files 文件访问能力向用户展示；项目将下载产物放在 Documents/Downloads，因此它与导出/访问文件的产品用途一致。本轮没有证据表明任务历史、Steam 凭证或 Supply Station CDN 授权材料写入 Documents；该设置不是本轮新缺陷，但应在隐私说明中明确下载文件由用户通过 Files 管理。
- `THIRD_PARTY_NOTICES.md` 明确声明项目自身许可证尚未选择；它没有暗示第三方代码许可自动覆盖本项目源码。此处属于发布前许可证决策，不是秘密泄露。

### 本批结论

- 本轮确认的重点不是凭证暴露，而是历史文档把旧仓库路径、旧 Actions / artifact 链接和当前仓库身份串成了可公开追踪关系。
- 新增 1 项 P2：旧仓库路径被 GitHub 永久重定向到当前公开仓库，多个历史文档又显式保留该路径，直接削弱仓库改名带来的低可发现性。
- 本轮没有修改 README、项目上下文、日期补记、工作流、Info.plist 或工程设置；只追加审查日志。PR #2 继续保持 Draft / Open / Unmerged，未经用户明确授权不得合并。


## 2026-12-25 续审批次（二十二）

### 审查基线与范围

- PR #2 HEAD（写入前）：`3850535d6903898802566af226c0809b669cc47f`；base/main：`f01900b5d8be74e34fc3ac2f611a430ef0d77e97`。写入前 PR 为 Draft / Open / Unmerged，GitHub 返回 mergeable=true。
- 对照最后一次应用代码测试基线 `0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9`，写入前分支领先 22 个提交、落后 0 个提交；差异仍只有审查日志，应用源码未变化。
- 本批只读复核 `DownloadArchiveExporter`、`DownloadArchiveExportRegistry`、`ContentView` 导出/删除竞态、`DownloadHistoryStore` 路径解析、`DownloadManager` DIRECT 写入与重定向策略，以及相关 Smoke Tests。仅追加本日志，不修改应用源码。

### 新增发现

#### P3 — Supply Station DIRECT 描述符允许空 fileName，空字符串会压过 HTTP 文件名兜底

- `SupplyStationDescriptor.init(from:)` 对 `fileName` 只要求 JSON 值可以解码为 String；`validated(for:publishedFileID:)` 的 DIRECT 分支只核对 directURL 为有效 HTTPS URL，没有要求 `fileName` 非空或经过文件名规范化。
- `SupplyStationDownloadTaskHandler.execute()` 的 DIRECT 分支总是将 `descriptor.source.fileName` 作为 `suggestedFileName` 传入 `DownloadManager.download()`，即使该字符串为空。
- `DownloadProgressDelegate.didCompleteWithError()` 采用 `suggestedFileName ?? response?.suggestedFilename ?? fallbackFileName`。Swift 的 nil-coalescing 只会对 nil 回退；空字符串仍会优先于 HTTP Content-Disposition 推导出的 `response.suggestedFilename` 和 URL path filename。随后该值才经过 `URL(fileURLWithPath:).lastPathComponent` 处理，不能保证得到有效普通文件名。
- 因而，若服务返回的 DIRECT descriptor 中 `fileName=""`（或只含路径分隔符等无法形成有效文件名的值），即使下载响应提供了正常文件名，也可能由于 descriptor 的非 nil 空值压制回退，导致最终目标名无效或文件移动失败。
- 本轮没有观察到真实 Supply Station DIRECT descriptor 返回空文件名；现有实机验证记录也尚未证明 Supply Station DIRECT 的真实文件下载成功。因此这是服务异常/边界数据下的条件性可用性风险，定级 P3，不代表已发生真实下载故障。
- 建议：DIRECT descriptor 验证时拒绝空白 fileName，或在任务 handler 传入前把经 trim 后为空的名称转换为 nil；下载器还应把空白 suggestedFileName 视为无效候选，继续采用 HTTP suggestedFilename / URL path fallback。增加 fixture：空 fileName + 有效 Content-Disposition 时下载仍成功，并验证路径分隔符、点目录名称不会被当作最终普通文件名。

### ZIP 导出与删除边界复核

- `DownloadArchiveExporter.createArchive()` 限制源文件数、单文件名长度、ZIP32 文件大小/偏移/中央目录尺寸和总源 payload（默认 2 GiB）；拒绝不安全相对路径、不同下载目录混合、ZIP 内重名、符号链接和非普通文件。
- 导出前对所有源文件计算大小与 CRC32；写入阶段流式复制并再次核对字节数与 CRC32。正常抛错路径关闭句柄并删除不完整 ZIP；没有发现 ZIP header / central directory 长度或偏移计算的新问题。
- `ContentView.exportDownloadHistoryEntry()` 在独立 detached task 中生成 ZIP；返回主 actor 后会再次检查所属 history entry 是否仍存在，不存在时删除已完成 ZIP 而不注册分享 URL。主 actor 上的检查与 registry 写入之间没有 await，正常同一 UI 会话中的删除操作无法插入该同步区间。
- 既有的“进程终止/崩溃时可能留下临时 ZIP”仍属于 Round 14 已登记的 P3 orphan cleanup 问题；本批没有发现独立的新 crash-consistency 缺陷，不重复登记。导出目前没有用户可见的取消入口，因此不把“无取消按钮”单独作为缺陷。
- `DownloadHistoryStore.existingFileURL()` 对相对路径逐级使用 lstat，要求中间组件为真实目录、最终组件为普通文件，并拒绝 Documents 外路径和 symlink。历史删除使用 journal 与非递归目录清理。本轮没有发现新的路径逃逸或跨条目删除路径；检查仍属于静态分析，不代表消除了所有并发 TOCTOU 风险。

### DIRECT 下载边界复核

- `DownloadProgressDelegate` 只接受 HTTP 2xx；拒绝 206 partial content；若服务端提供 Content-Length，会与 descriptor fileSizeBytes 比对并检查下载上限；逐段接收时也执行累计字节上限；结束时再次比对 descriptor 声明的大小。
- 下载写入任务独立的 `.workshop-download-<UUID>.part` staging 文件；错误、超限、取消或最终移动失败时删除 staging。取消传播给 URLSession task，调用方在返回后再次检查 cancellation，若刚好在完成后取消则删除已提交文件。
- DIRECT 的调用方显式使用 `.sameOriginHTTPS`；重定向策略检查 HTTPS、主机和有效端口，并拒绝 URL userinfo。其他 Steam 直链路径使用各自 HTTPS-only 策略。
- 已有本地 HTTP probes 覆盖 Content-Length 与 chunked 响应的精确上限/超限、进度、取消、404、206、Content-Length 不匹配和 staging 清理。重定向策略 smoke test 覆盖同源 HTTPS、跨主机、降级、userinfo 和非默认端口。
- Direct probe 的 suggested filename fixture 含 `../`，测试确认目录前缀被剥离、最终文件仍保存在 Downloads 下；但没有覆盖 descriptor fileName 为 nil/空白时的 Supply Station handler 集成行为，也没有覆盖来自 Content-Disposition 的空值回退边界。

### 本批结论

- ZIP 导出在正常执行期间的结构、来源目录、路径、容量和完整性检查总体完整；并发删除后的分享注册也有二次存在性检查。既有崩溃后临时 ZIP 清理问题仍未修复。
- DIRECT 下载的 HTTPS 重定向、HTTP 响应类型、文件大小、进度、取消和 staging 清理已有针对性保护。
- 新增 1 项条件性 P3：Supply Station DIRECT descriptor 允许空 fileName，非 nil 空字符串会阻断下载器回退到 HTTP/URL 建议文件名。
- 本批为静态代码与 Smoke Test 覆盖核对，没有执行 CI、模拟器或 iPad 实机测试；没有声称真实 DIRECT 空文件名场景已发生。
- 本批仅追加审查日志；PR #2 继续保持 Draft / Open / Unmerged，未经用户明确授权不得合并。应用源码、main、分支名、仓库权限及可见性均未修改。


## 2026-12-25 续审批次（二十三）

### 审查基线与范围

- PR #2 HEAD（写入前）：`197c59b8469d8cdd0811f5bbe8c6700626fb4937`；base/main：`f01900b5d8be74e34fc3ac2f611a430ef0d77e97`。写入前 PR 为 Draft / Open / Unmerged，GitHub 返回 mergeable=true。
- 对照最后一次应用代码测试基线 `0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9`，写入前分支领先 23 个提交、落后 0 个提交；差异仍只有本审查日志，应用源码未变化。
- 本批只读检查 `SteamAppInfoParser` 的 Workshop Depot / branch manifest 映射、`SteamPICSPayloadParser` 的 ProductInfo 与 AccessToken 解码、PICS CM 收包和候选节点错误分类，以及对应 Smoke Tests。仅追加本日志，不修改应用代码。

### 新增发现

#### P3 — PICS 访问令牌响应缺少目标 AppID 时，被误判为明确拒绝并终止备用 CM 节点尝试

- Steam PICS 的 `CMsgClientPICSAccessTokenResponse` 协议将授权结果分成两个独立字段：`app_access_tokens`（field 3，内含 appid 与 access_token）和 `app_denied_tokens`（field 4，明确列出被拒绝的 AppID）。协议定义可核对：`https://docs.rs/crate/steamroom/latest/source/proto/steam/steammessages_clientserver_appinfo.proto`（`CMsgClientPICSAccessTokenResponse`）。
- `SteamPICSPayloadParser.accessToken()` 只有在 field 4 明确包含 requested AppID 时才设置 `denied=true`；只有 field 3 存在对应 AppID 且 access_token 大于零时才返回 token。若响应中两者都没有目标 AppID，结果实际是 `token=nil, denied=false`（`SteamCMProtocol.swift`，约第 977–1005 行）。
- 但 `requestPICSAppInfoBuffer()` 随后使用 `guard !tokenResult.denied, let accessToken = tokenResult.token`；只要 token 为 nil，就统一抛出 `.picsAccessDenied(appID)`，即使 `denied=false`（`SteamCMAnonymousClient.swift`，约第 824–830 行）。
- 外层 `requestWorkshopDepotMetadata()` 又把 `.picsAccessDenied` 归入立即向上抛出的终止错误，不会继续尝试列表中的其他 CM 节点（同文件约第 689–690 行）。因此，一个语法可解析但没有返回目标 AppID 令牌、也没有明确拒绝记录的响应，会被报告成 Steam 明确拒绝访问，并提前结束 PICS 查询；如果该响应来自异常或不完整的 CM 节点，本可尝试的备用节点也被跳过。
- 影响是条件性的 PICS 元数据读取可用性与错误诊断不准确；这不是下载授权绕过，也没有证据表明真实 Steam 服务器曾返回这种缺项响应。本轮没有观察到实际发生的 PICS 错误。
- 建议：仅当 `denied=true`（目标 AppID 明确出现在 `app_denied_tokens`）时归类为 `.picsAccessDenied` 并终止重试；若没有 token 且也没有明确拒绝，应归类为响应异常 / AppInfo 不可用，并按现有 deadline 尝试下一 CM 节点。不得把“未收到令牌”转化为绕过授权或强行使用未经授权的数据。
- 当前 `testSteamPICSRequestAndResponseParsing` 覆盖了成功返回 token 和明确 denied 两种情况，但没有覆盖“既无 token 又无 denied 记录”的响应，也没有验证此类响应会继续尝试备用 CM 节点。

### Depot 映射与其他响应边界复核

- `SteamAppInfoParser.metadata()` 对 `depots.workshopdepot` 要求其为可解析的 UInt32；显式零值保留为 nil，非标量、非数字或越界值会作为 malformed KeyValues 拒绝。若该 Depot 的数字记录存在，会继续解析其 manifests；branch key 顺序由解析器保留，resolver 只用 AppInfo 的 appBranches 判断作者快照兼容范围。本轮没有发现新的 Workshop Depot 数值映射错误。
- PICS ProductInfo 按 requested AppID 过滤嵌套 app 记录；unknown_appids、missing_token、重复 buffer 冲突和 response_pending 均有显式处理。CM 收包仍按预期 message ID 与 jobIDTarget 关联，并限制响应片段数量和累计字节。本轮未发现新的跨请求响应串线。
- 已登记的 AppID-as-depot fallback、PICS requested-ID filtering、冲突 buffer 拒绝、Protobuf 字段数量预算、CM uint32 截断转换、Depot Key 备用节点不足等既有问题均未重复登记。

### 测试与执行边界

- 本批核对了 `testSteamPICSRequestAndResponseParsing`、`testSteamAppInfoWorkshopDepotParser` 和相应 Smoke Test 入口；未发现覆盖“无 token 且未明确 denied”分支的断言。
- 本批为静态代码路径与协议 schema 核对，没有执行 CI、模拟器或 iPad 实机测试；没有声称真实 Steam CM 返回了异常 AccessToken 响应。
- 本批仅追加审查日志；PR #2 继续保持 Draft / Open / Unmerged，未经用户明确授权不得合并。应用源码、main、分支名、仓库权限及可见性均未修改。


## 2026-12-25 续审批次（二十四）

### 审查基线与范围

- PR #2 HEAD（写入前）：`5d1131e74b8ed1f078ddcfd5c320649748411567`；base/main：`f01900b5d8be74e34fc3ac2f611a430ef0d77e97`。写入前 PR 为 Draft / Open / Unmerged。
- 对照最后一次应用代码测试基线 `0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9`，分支领先 24 个提交、落后 0 个提交；差异文件只有本审查日志，应用源码未变化。
- 本批只读复核 `SteamCMAnonymousClient.requestWorkshopDepotMetadata()`、PICS ProductInfo 接收/错误转换、Steam EResult 的官方定义，以及 `testSteamPICSRequestAndResponseParsing` 覆盖范围。仅追加本日志，不修改应用代码。

### 新增发现

#### P3 — PICS 把 EResult.TryAnotherCM 当作终止错误，未切换备用 CM

- `receivePICSProductInfoResponses()` 在 PICS ProductInfo 响应头的 `resultCode != 1` 时抛出通用 `.serviceMethodRejected(method, resultCode, message)`；收到 `ClientLoggedOff` 时也会把其 EResult 转成同一错误类型。
- 外层 `requestWorkshopDepotMetadata()` 对 `.serviceMethodRejected` 直接 `throw`，不把当前节点记入失败列表，也不继续遍历其余 CM candidates。因此，PICS 请求只要收到任意非 OK 的 EResult，就会结束整次 AppInfo 查找。
- 但 EResult 并非全部代表访问拒绝。Valve 的 Steamworks EResult 表将 `k_EResultTryAnotherCM` 定义为值 48，语义是“当前 CM 无法服务该请求，应尝试另一个 CM”；`k_EResultServiceUnavailable` 值 20 则表示请求的服务当前不可用（官方定义：https://partner.steamgames.com/doc/api/steam_api#EResult）。SteamKit 的 CM 客户端也会在 LogOnResponse / LoggedOff 的 TryAnotherCM 或 ServiceUnavailable 情况下把当前节点标记为坏节点（参考：https://github.com/SteamRE/SteamKit/blob/master/SteamKit2/SteamKit2/Steam/CMClient.cs）。
- 因而，如果 PICS ProductInfo 请求收到 EResult 48，当前实现会违背该结果码要求的“尝试另一个 CM”语义，直接终止；值 20 也值得按节点不可用策略评估。该问题会降低 PICS 元数据查询可用性，尤其当第一候选 CM 无法处理请求、但后续候选可用时。
- 这不是授权绕过。明确的 `AccessDenied`（值 15）及其他明确权限拒绝必须继续终止，不得通过换节点规避；建议仅将协议明确指示换 CM 的结果（至少 48）分类为当前节点失败，并在既有 PICS 总 deadline 内尝试下一节点。对 ServiceUnavailable（20）可另按保守重试策略处理。
- 当前 `testSteamPICSRequestAndResponseParsing` 覆盖 PICS payload/token 成功、missing-token、unknown-AppID 和明确 denied 解析，但没有覆盖 CM packet resultCode 到 candidate-loop 的错误分类，也没有验证 EResult 48 会切换节点、EResult 15 会立即停止。
- 未观察到真实 Steam CM 在 PICS 请求中返回 EResult 48/20；本批是由明确协议语义与静态调用链确认的条件性问题，未进行实机复现。建议添加确定性测试：第一节点返回 EResult 48、第二节点返回有效 AppInfo 时应成功；第一节点返回 AccessDenied 时不得请求第二节点。

### 其他 PICS 边界复核

- PICS ProductInfo 响应仍要求匹配当前 jobIDTarget；响应片段数量最多 16、累计字节不超过 32 MiB，等待片段与心跳处理有单独边界。本轮未发现新的响应串线或资源预算缺陷。
- PICS 多片段 parser 对重复且冲突的 AppInfo buffer 会拒绝；response_pending 最终状态、requested AppID 过滤，以及 package-info 诊断不阻塞主 AppInfo 路径均已检查。未发现新的独立问题。
- Round 23 已记录的“无 access token 且无明确 denied 却误判 AccessDenied”与本轮 EResult 48 的节点切换问题发生在不同错误分支，二者不重复；既有 PICS 身份过滤、字段预算和整数转换问题也不重复登记。

### 本批结论

- 新增 1 项条件性 P3：PICS 将 EResult.TryAnotherCM（48）作为通用 serviceMethodRejected 终止，未按协议切换到备用 CM；明确 AccessDenied 仍必须终止。
- 本批为代码路径、协议定义与测试覆盖静态复核，没有运行 CI、模拟器或 iPad 实机测试；没有声称 Steam 真实返回过该 EResult。
- 本批仅追加审查日志；PR #2 继续保持 Draft / Open / Unmerged。应用源码、main、分支名、仓库权限及可见性均未修改。


## 2026-12-25 续审批次（二十五）

### 审查基线与范围

- PR #2 HEAD（写入前）：`5242a5a8d7c10c24e6b9bc34e01f856014e61625`；base/main：`f01900b5d8be74e34fc3ac2f611a430ef0d77e97`。写入前 PR 为 Draft / Open / Unmerged。
- 对照最后一次应用代码测试基线 `0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9`，分支领先 25 个提交、落后 0 个提交；差异文件只有本审查日志，应用源码未变化。
- 本批只读复核 PICS AccessToken / ProductInfo 嵌套消息的字段定义、`SteamProtobufMessage.firstVarint()` / `firstBytes()` 取值规则、PICS payload parser 以及 `testSteamPICSRequestAndResponseParsing`。仅追加本日志，不修改应用源码。

### 新增发现

#### P3 — PICS 嵌套单值字段采用 first-wins，与 Protobuf last-wins 规则不一致

- Steam PICS schema 将 `CMsgClientPICSAccessTokenResponse.AppToken.appid`（field 1）和 `access_token`（field 2）定义为 `optional uint32` / `optional uint64`；它们是单值字段，而外层 `app_access_tokens`（field 3）才是 repeated。PICS ProductInfo 的嵌套 `AppInfo.appid`、`missing_token` 等字段同样定义为 optional 单值字段（协议 schema：https://docs.rs/crate/steamroom/latest/source/proto/steam/steammessages_clientserver_appinfo.proto）。
- Protobuf 官方编码规则要求解析器允许非 repeated 单值字段在 wire bytes 中重复出现；对同一字段，后出现的值生效（last one wins），而不是 first one wins（https://protobuf.dev/programming-guides/encoding/#last-one-wins）。
- 当前 `SteamProtobufMessage.firstVarint()` 会返回该字段第一次出现且 wire type 为 varint 的值。 `SteamPICSPayloadParser.accessToken()` 用它读取 AppToken 内的 appid 与 access_token；`productInfo()` 也用它读取嵌套 AppInfo 的 appid / missing_token，并用 `firstBytes()` 读取 buffer。因而，当一个嵌套消息包含重复且冲突的 singular 字段时，当前解析结果可能与标准 Protobuf 解析结果相反。
- 例如一个 AppToken 先出现 `appid=requestedAppID`，随后又出现 `appid=anotherAppID`，当前代码会读到第一个 requestedAppID，并把其中 access_token 归到请求 AppID；标准 Protobuf 语义则以后一个 AppID 为准。反向顺序也会导致解析器忽略标准语义下实际匹配 requestedAppID 的记录。重复 access_token 时，当前代码同样会取第一个值，而非最后一个值。
- 这会使异常 / 非规范 PICS payload 的 AppID 与 token 关联发生偏差，并削弱现有 requested-AppID 过滤的可靠性；它不证明 Steam 实际发出过此类重复字段，也没有证据表明真实令牌曾被错用。本批没有真实异常响应或实机复现，定为条件性 P3。
- 建议：在 PICS 嵌套单值字段读取处实现符合协议的 last-wins 语义，或选择明确拒绝同一 singular field 的冲突重复值；不能静默采用 first-wins。若采用严格拒绝策略，应明确这是输入校验策略，并保留正常单值字段解析。补充 fixture：AppToken.appid / access_token 重复且值相同、重复且值冲突，以及 ProductInfo AppInfo.appid 重复冲突，验证不会把另一 AppID 的 token 或 buffer 归到当前请求。
- 当前 `testSteamPICSRequestAndResponseParsing` 验证了普通单值 AppToken、明确 denied 和 ProductInfo 正常 / missing-token / unknown-AppID 情况，没有重复 singular field 的 fixture，也没有对照生成式 Protobuf parser 的 last-wins 语义。

### AccessToken 接收与请求关联复核

- AccessToken 请求的返回通过 `receivePICSResponse()` 同时匹配预期 message ID 和当前 jobIDTarget；成功响应头若带非 OK resultCode 会转成 serviceMethodRejected；响应超时和 ClientLoggedOff 均有显式路径。本轮未发现新的跨 job 响应关联问题。
- AccessToken parser 对目标 AppID 的明确 denied 列表与 access token 列表分开处理；同一响应同时包含 denied 与 token 时，调用方的 `!denied` guard 会优先失败，未发现绕过明确拒绝的路径。
- Round 23 的“未返回 token 且未明确 denied 被误判 AccessDenied”和 Round 24 的“TryAnotherCM 未切换 CM”分别发生在 token-result 分类和 EResult 节点错误分类；本轮 last-wins 问题是嵌套字段解析语义差异，不重复上述问题。

### 本批结论

- 新增 1 项条件性 P3：PICS AccessToken / ProductInfo 嵌套单值字段通过 firstVarint / firstBytes 读取，与 Protobuf singular-field last-wins 规则不一致；异常重复字段可能使 AppID 与 token / buffer 错误关联。
- 本批为协议 schema、解析器与自动化测试静态复核，没有执行 CI、模拟器或 iPad 实机测试；没有声称 Steam 真实返回过冲突重复字段。
- 本批仅追加审查日志；PR #2 继续保持 Draft / Open / Unmerged。应用源码、main、分支名、仓库权限及可见性均未修改。


## 2026-12-25 续审批次（二十六）

### 审查基线与范围

- PR #2 HEAD（写入前）：`4f52596d437d112509ba4d6633e0e31e18945ced`；base/main：`f01900b5d8be74e34fc3ac2f611a430ef0d77e97`。写入前 PR 为 Draft / Open / Unmerged。
- 对照最后一次应用代码测试基线 `0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9`，分支领先 26 个提交、落后 0 个提交；差异文件只有本审查日志，应用源码未变化。
- 本批只读复核 PICS ProductInfo / PackageInfo 的 `missing_token`、ProductInfo 的 `response_pending` 布尔字段定义与 parser / receive loop 的解释方式，以及 `testSteamPICSRequestAndResponseParsing` 测试覆盖。仅追加本日志，不修改应用源码。

### 新增发现

#### P3 — PICS 布尔字段只把数值 1 当作 true，异常非零编码会被静默当成 false

- Steam PICS schema 将 ProductInfo 的 AppInfo / PackageInfo `missing_token` 定义为 `optional bool`，将 ProductInfo response 的 `response_pending` 定义为 `optional bool`（协议 schema：https://docs.rs/crate/steamroom/latest/source/proto/steam/steammessages_clientserver_appinfo.proto）。
- 常见 Protobuf 运行时的 bool 读取语义是读取 varint 后判断是否非零，例如官方 C# `CodedInputStream.ReadBool()` 实现为 `ReadRawVarint64() != 0`；生成的 PICS AppInfo parser 对 field 3 调用 `read_bool()`（参考：https://github.com/protocolbuffers/protobuf/blob/main/csharp/src/Google.Protobuf/CodedInputStream.cs；https://docs.rs/steam-protobuf/latest/src/steam_protobuf/protobufs/steammessages_clientserver_appinfo.rs.html）。
- 当前手写解析器没有采用这一语义，而是使用严格等于 1 的判断：
  - `SteamPICSPayloadParser.productInfo()`：`missing_token == 1`；若字段值为 2，则被记录为 false。若同一响应还附带非空 AppInfo buffer，外层会继续把它作为可用 buffer 返回，而不是识别为需要 token / 拒绝异常响应。
  - `SteamPICSPayloadParser.packageInfo()` 采用同样的 `missing_token == 1` 判断。
  - `SteamPICSPayloadParser.productInfo()` 将 `response_pending == 1` 作为 pending；收包循环 `receivePICSProductInfoResponses()` 则以 `response_pending != 1` 判定响应完成。值为 2 时，parser 会把 pending 状态解释为 false，收包循环也会提前终止，可能只处理到部分响应片段。
- 因而，一个带非规范 bool varint（例如 2）的 PICS 响应，会在本实现中与 Protobuf 运行时语义不一致，并出现 fail-open：missing_token 可能被误判为 false，response_pending 可能被误判为已完成。这里讨论的是异常编码下的条件性解析缺陷，不表示 Steam 实际发送过该数据，也不证明真实授权数据已被泄露。
- 建议：对 bool 字段显式验证 wire type；对值只允许 0 / 1 的严格策略，遇到其他值应拒绝整个响应；若选择兼容标准运行时，则统一使用非零即 true。无论采用哪种策略，都不能把 2 静默解释为 false。为 `missing_token` / `response_pending` 补充值 0、1、2 的 parser fixture，并增加多片段接收测试：pending 非零时不能提前结束；异常值若严格拒绝，必须返回明确 malformed response。
- 当前 PICS Smoke Test 只覆盖 missing_token 与 response_pending 的 0 / 1 编码，没有覆盖非零但非 1 的值；也没有验证该值不会让 buffer 在 token 缺失情况下被接受或让多片段响应被提前截断。

### 其他边界复核

- AccessToken parser 的明确 denied 集合仍独立于 token 字段；调用方先检查 denied，再使用 token，未发现同一响应包含 denied 与 token 时可绕过明确拒绝的路径。
- AccessToken 和 ProductInfo 的请求关联仍匹配预期 message ID / jobIDTarget；已有的响应大小、片段数量、heartbeat 和 deadline 限制仍在本轮审查范围内。未发现新的独立请求串线或资源预算问题。
- 本轮的 bool 语义缺陷与 Round 23 的“token 缺失但未 denied 被误分类”、Round 25 的“singular 字段 last-wins 不一致”属于不同问题；没有重复登记。

### 本批结论

- 新增 1 项条件性 P3：PICS `missing_token` / `response_pending` 等 bool 字段使用 `== 1` 判断，异常非零编码可能被解释为 false，导致令牌需求标志失效或响应片段提前结束。
- 本批为协议 schema、Protobuf 运行时语义、代码路径与自动化测试静态复核，没有运行 CI、模拟器或 iPad 实机测试；没有声称 Steam 真实发送过非规范 bool 值。
- 本批仅追加审查日志；PR #2 继续保持 Draft / Open / Unmerged。应用源码、main、分支名、仓库权限及可见性均未修改。


## 2026-12-25 续审批次（二十七）

### 审查基线与范围

- PR #2 HEAD（写入前）：c8202deb6584ffc9a5fd2ab86fbaa5ab214f869f；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / Open / Unmerged。
- 对照最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 27 个提交、落后 0 个提交；差异文件只有本审查日志，应用源码未变化。
- 本批只读审查 PICS Protobuf 字段 wire type 处理、CM heartbeat CMsgClientHeartBeat.send_reply schema、所有 Steam CM 接收循环中的 heartbeat 分支，以及对应 Smoke Test。仅追加本日志，不修改应用源码。

### 新增发现

#### P3 — Steam CM 心跳 send_reply 只在值恰好等于 1 时回复

- Steam 协议 schema 将 CMsgClientHeartBeat.send_reply 定义为 optional bool，field number 1（SteamTracking Protobuf schema：https://github.com/SteamTracking/Protobufs/blob/master/steam/steammessages_clientserver_login.proto）。
- Protobuf 官方 C# / Java 运行时的 bool 读取实现会将 varint 与 0 比较，任何非零值都读为 true（例如 CodedInputStream.readBool()：https://github.com/protocolbuffers/protobuf/blob/main/java/core/src/main/java/com/google/protobuf/CodedInputStream.java）。SteamKit 的生成式 Rust schema 同样将该字段读取为 bool。
- 当前 SteamCMAnonymousClient.swift 的接收逻辑在多个路径中均用 SteamProtobufMessage.firstVarint(1, in: heartbeatFields) == 1 判断是否需要回包，至少包括 PICS PackageInfo / ProductInfo / AccessToken 等等待路径，以及匿名 / 已登录 CM 服务响应等待路径（约第 1030、1117、1185、1921、1978、2021 行）。
- 因而，如果 heartbeat 消息的 send_reply 字段以非零但非 1 的 varint（例如 2）编码，标准 Protobuf 运行时会把它解释为 true，而当前代码不会发送 heartbeat reply。Steam CM 可能因此认为客户端未按要求回复，导致连接被关闭或当前 PICS / CM 请求超时。这是异常 / 非规范 bool 编码下的条件性连接可用性风险；没有证据证明 Steam 实际发送过此种编码，也没有观察到因该问题导致的真实掉线。
- 建议：对 send_reply 与第 26 轮 PICS missing_token / response_pending 采用一致策略：要么验证值只能为 0 / 1，其他值明确拒绝并记录协议异常；要么按 Protobuf 运行时非零即真规则处理。不能在所有接收路径中默默把 2 当成 false。可抽取统一的 heartbeat 解析 helper，减少多处判断发生漂移。
- 当前 Smoke Test 中 testSteamDepotKeyRequestPacket 附近只检查客户端构造的 heartbeat reply packet 及其 send_reply=0；没有测试收到 server heartbeat send_reply=1 时会发 reply，也没有覆盖非零非 1 值。该覆盖缺口意味着现有测试不能防止上述回归。
- 本项与 Round 26 的 PICS bool 解析问题属于同一类底层判断模式，但涉及不同协议消息与不同运行效果：Round 26 影响 PICS 授权标志 / 分片结束判断；本项影响 Steam CM 心跳应答和长连接维持。为避免同一根因被泛化重复，本轮只将心跳消息的连接影响单独列为相关 P3，不另行重复计算 PICS 字段缺陷。

### PICS wire type 复核

- Protobuf 解码器按 wire type 读取并构造字段值；PICS 解析器遇到预期嵌套消息字段但 wire type 不是 length-delimited 时跳过该字段，varint accessor 遇到相同 field number 但其他 wire type 时不返回值。该行为与 Protobuf 对不匹配 wire type 按未知字段跳过、使用字段默认值的兼容处理一致；本轮未将其单独列为缺陷。
- PICS 的 missing_token / response_pending 若以合法 varint wire type 但非标准布尔值（例如 2）出现时被静默解释为 false，已经由 Round 26 的 bool 语义问题覆盖，本轮不重复登记。
- unknown_appids / unknown_packageids 通过 allVarints() 同时支持 unpacked varint 与 packed length-delimited 编码；遇到不支持的 wire type 会抛 malformedProtobuf。本轮未发现新的 packed/unpacked 解析问题。
- AccessToken 的 denied 列表继续单独解析；本轮没有发现 wrong-wire field 能让明确出现在 denied 列表中的目标 AppID 绕过调用方的 denied 检查。

### 测试与执行边界

- 检查了 Smoke Test 的 heartbeat packet fixture：测试覆盖客户端发出 reply packet 的构造，并确认字段值为 0；未发现针对服务端 send_reply 入站分支的确定性测试。
- 本批为协议 schema、解析器和接收循环静态复核，没有执行 CI、模拟器或 iPad 实机测试；没有声称 Steam 真实发送过非规范 heartbeat bool。
- 本批仅追加审查日志；PR #2 继续保持 Draft / Open / Unmerged。应用源码、main、分支名、仓库权限及可见性均未修改。

### 本批结论

- 新增 1 项条件性 P3：Steam CM heartbeat 的 send_reply 在多个接收路径中只按 == 1 判断，非零非 1 的 bool 编码会漏发心跳回复。
- PICS 字段 wire type 兼容处理本身未发现新的独立缺陷；Round 26 的 PICS bool 错误解释继续保持原登记，不重复增加条目。


## 2026-12-25 续审批次（二十八）

### 审查基线与范围

- PR #2 HEAD（写入前）：0e80e42b2ea318d1a70c62dc87a2c6fcdc97deee；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / Open / Unmerged。
- 对照最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 28 个提交、落后 0 个提交；差异文件只有本审查日志，应用源码未变化。
- 本批只读复核匿名 / 账号 CM LogOnResponse 接收、账号会话验证候选节点循环、LogOnResponse EResult schema、PICS 匿名登录入口，以及 Smoke Test 中已有登录 / Multi 包 fixture。仅追加本日志，不修改应用源码。

### 新增发现

#### P3 — CM LogOnResponse 的 TryAnotherCM / ServiceUnavailable 被当作最终认证拒绝，未尝试备用节点

- Steam 的 CMsgClientLogonResponse.eresult 为 optional int32；Steam EResult 中 TryAnotherCM（48）与 ServiceUnavailable（20）表示当前 CM 节点不适合继续处理，应标记该节点并尝试其他 CM，而不是将其等同于账号凭证被拒绝（schema：https://github.com/SteamTracking/Protobufs/blob/master/steam/steammessages_clientserver_login.proto；参考实现：https://github.com/SteamRE/SteamKit/blob/master/SteamKit2/SteamKit2/Steam/CMClient.cs）。
- 当前 receiveAuthenticatedLogon() 对任何 resultCode != 1 都抛出 .authenticatedLogonRejected；verifyAccountSession() 的 candidate loop 又对这个错误直接 throw，因此即使还有其他 CM 候选，也不会继续尝试。
- 匿名路径同样存在：receiveAnonymousLogon() 把任何非 OK EResult 转成 .anonymousLogonRejected；requestWorkshopDepotMetadata() 对该错误直接终止整个 PICS AppInfo 查询，不会尝试下一个 CM candidate。
- SteamKit 的 CMClient.HandleLogOnResponse() 对 EResult.TryAnotherCM 或 EResult.ServiceUnavailable 会把当前 endpoint 标记为 ServerQuality.Bad；HandleLoggedOff() 对相同结果也执行节点降级处理。当前下载器没有在登录响应这一阶段实现对应的区分。
- 因而，当第一候选 CM 暂时不能提供服务、但下一候选可用时，当前账号验证或匿名 PICS 查询仍会失败退出。正确边界应当是：48 和 20 按当前 CM 节点失败处理，在总时间预算内尝试下一候选；真正的凭证/授权拒绝继续终止，不能用换节点绕过访问控制。
- 本批没有观察到 Steam 真实登录响应返回 48 / 20；这是由登录接收逻辑、候选循环和参考实现对照确认的条件性可用性缺陷。Round 24 登记的是已登录后的 PICS ProductInfo service response 阶段；本项发生在 LogOnResponse 会话建立阶段，属于另一条实际调用路径，二者不重复。

#### P3 — CM LogOnResponse 的 eresult 使用 first-wins，异常重复字段可能把拒绝响应判成登录成功

- Steam schema 将 CMsgClientLogonResponse.eresult 定义为 optional int32 singular field 1，默认值为 2；它不是 repeated 字段（schema：https://github.com/SteamTracking/Protobufs/blob/master/steam/steammessages_clientserver_login.proto）。
- Protobuf 官方规则规定：同一个 singular numeric field 在 wire bytes 中重复出现时，后一个值生效（last one wins；https://protobuf.dev/programming-guides/encoding/#last-one-wins）。
- receiveAuthenticatedLogon() 与 receiveAnonymousLogon() 都用 SteamProtobufMessage.firstVarint(1, in: fields) 读取 eresult。该 helper 返回第一个 varint，而不是最后一个。
- 如果异常响应先包含 eresult=1（OK），后包含 eresult=某个拒绝结果，当前代码会读取第一个 1 并继续；随后只检查 header 中 sessionID 非零，账号路径再检查 header SteamID 非零，就可能将协议标准语义下的拒绝响应当作成功登录。匿名路径也会因同样的 eresult 读取方式接受该结果。
- 这属于异常 / 冲突重复字段下的认证结果判定风险；没有证据证明真实 Steam CM 会发送重复且冲突的 eresult，也没有实际登录绕过或错误会话的观察记录。定为条件性 P3。
- 建议对登录授权结果采用正确 last-wins 规则，或对重复 eresult 明确拒绝；更保守的认证入口可直接拒绝同一 singular eresult 字段重复出现。不得静默使用 first-wins。应分别为 OK→拒绝、拒绝→OK 两种重复顺序添加 fixture，确保认证行为符合既定策略。
- 现有 Smoke Test 覆盖 authenticated LogOn 请求包构造，以及 Multi 包内单一 EResult.OK / cell_id 响应的解包；没有调用 receiveAuthenticatedLogon() / receiveAnonymousLogon() 的入站判定测试，也没有重复 eresult fixture。Round 25 的 first-wins finding 原先针对 PICS 嵌套 AppToken / AppInfo singular 字段；本项补充确认同一个 helper 还用于 CM 登录认证门槛，影响面更敏感，但不重复计算底层 firstVarint 机制的根因。

### 其他会话建立边界复核

- 账号验证拿到成功 LogOnResponse 后，要求 header clientSessionID 非零、steamID 存在且非零；匿名登录至少要求 clientSessionID 非零，steamID 缺失时使用匿名 SteamID。没有发现空 sessionID 被当作成功会话的路径。
- 账号登录请求会在初始 header 使用 zero-account Desktop SteamID；已保存的 steamID64 不会被放进初始登录 header。对应测试验证了首次与已有 SteamID 两种 session fixture 的发包行为。
- LoggedOff 在登录等待期间会被转换为认证拒绝 / 服务错误；本轮关注的 TryAnotherCM / ServiceUnavailable 分类问题已包含这一类 LoggedOff EResult 路径，没有另行拆分重复记录。
- LogOnResponse 的 cell_id 仍经 UInt32(truncatingIfNeeded:) 转换。CM header clientSessionID 的相同 UInt32 截断风险已在既有审查条目中登记，本轮没有重复增加同根因条目。

### 测试与执行边界

- Smoke Test 有 authenticated LogOn request packet fixture 和带单一 EResult.OK 的 Multi expansion fixture；没有登录响应入站状态机测试、备用节点切换测试，也没有重复 eresult 的 last-wins / reject fixture。
- 本批为 Swift 调用链、协议 schema、Protobuf 官方语义与 SteamKit 参考行为的静态复核，没有执行 CI、模拟器或 iPad 实机测试；没有声称真实 Steam 返回过这些异常结果。
- 本批仅追加审查日志；PR #2 继续保持 Draft / Open / Unmerged。应用源码、main、分支名、仓库权限及可见性均未修改。

### 本批结论

- 新增 2 项条件性 P3：LogOnResponse 的 TryAnotherCM / ServiceUnavailable 会提前终止备用 CM 节点尝试；LogOnResponse.eresult 的 first-wins 解析可能在冲突重复字段下把拒绝响应当成登录成功。
- 第二项与 Round 25 同属 firstVarint 对 Protobuf singular field 的解析语义问题，本轮明确记录其对登录认证门槛的额外影响；不是另一套独立 parser 根因。
- 本批为静态审查，没有运行 CI、模拟器或 iPad 实机测试。
- 本批仅追加审查日志；PR #2 继续保持 Draft / Open / Unmerged。应用源码、main、分支名、仓库权限及可见性均未修改。


## 2026-12-25 续审批次（二十九）

### 审查基线与范围

- PR #2 HEAD（写入前）：acd920dbf775460d0f1c51e034b16ef8888bbc21；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / Open / Unmerged。
- 对照最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 29 个提交、落后 0 个提交；差异文件只有本审查日志，应用源码未变化。
- 本批只读检查 QR PollAuth 响应字段、refresh token 到 Steam CM 登录验证的身份来源、SteamID64 的保存 / 使用位置、Keychain vault 的读写/清理临界区，以及 QR 登录界面提交会话的生命周期。仅追加本日志，不修改应用源码。

### 身份映射复核：未发现新的独立缺陷

- Steam 的 CAuthentication_PollAuthSessionStatus_Response 返回 new_client_id、new_challenge_url、refresh_token、access_token、had_remote_interaction、account_name 等字段；其中 account_name 的协议注释定位为 UI layer 使用，响应本身不包含 steamid（schema：https://github.com/SteamTracking/Protobufs/blob/master/steam/steammessages_auth.steamclient.proto）。
- 当前 QR parser 从同一 PollAuth 响应读取 refresh_token 与 account_name，要求二者均非空后才构造待验证 session；未发现跨轮询缓存旧 accountName、把不同 challenge 的 token 与名称拼接，或将 refresh_token 写入任务记录 / 诊断日志的路径。
- QR sheet 随后用该 refresh token 构造 authenticated CM LogOn；成功 LogOnResponse 的 ProtoHeader 提供 steamid，项目再把该 SteamID 写入最终 SteamCMAccountSession.steamID64。Steam 的 LogOnResponse schema 没有 account_name 字段；SteamKit 参考实现同样在成功 LogOnResponse 后从 ProtoHeader 取得 SteamID（schema：https://github.com/SteamTracking/Protobufs/blob/master/steam/steammessages_clientserver_login.proto；参考：https://github.com/SteamRE/SteamKit/blob/master/SteamKit2/SteamKit2/Steam/CMClient.cs）。
- 因此，当前架构使用 token 验证实际账号身份，再由 CM 响应确定 SteamID；accountName 是 QR auth 响应提供的 UI 标签。协议没有在 CM LogOnResponse 中提供第二个 accountName 可供交叉比较，故本批不把“没有再比较 accountName 与 SteamID”推断成身份错配漏洞。
- SteamCMAccountSession.steamID64 在会话验证时由 CM 返回值生成，后续在设置页展示；authenticatedLogonPacket 刻意不把先前存储的 steamID64 放入初始 LogOn header。实际 CM 请求会话 ID 来自该次成功 LogOnResponse 的 SteamID / client_sessionid。没有发现旧 SteamID 被拼进另一轮 QR token 或覆盖本轮实际会话身份的路径。

### Keychain 与会话生命周期复核

- SteamAccountSessionVault.current()、store()、clear() 均在同一 NSLock 临界区内操作 Keychain 与 cachedSession；store() 先完成持久化写入或删除，再发布内存缓存；clear() 在 Keychain 删除和内存清空均完成后才返回。未发现读操作在 clear() 完成后重新发布旧缓存的竞态。
- Keychain 使用单独 service/account 项；WhenUnlockedThisDeviceOnly 约束符合仅本机且解锁时访问的预期。remember=false 会删除持久化项目但保留本次进程 cachedSession；remember=true 才写入 Keychain。解码失败时 loadFromKeychain() 返回 nil，不会把损坏数据当成已验证会话。
- QR PollAuth parser 和现有 Smoke Test 覆盖非 Steam challenge URL、非标准端口、pending 状态、token/accountName 成对解析，以及 authenticated LogOn 初始 header 不使用已保存 SteamID。仍缺少对接真实 Keychain 的并发 / store-clear 生命周期自动化测试，但静态代码路径未显示新的独立缺陷。
- 已登记的 P2 仍存在：错误状态下“重新获取二维码”按钮通过未持有句柄的 Task { await beginAndPoll() } 创建非结构化任务，sheet dismiss 不会自动取消该重试任务；任务若在关闭页面后成功，仍可能 store token 并调用 onAuthenticated。该问题已在此前审查批次登记，本轮确认未修复，不重复新增。建议后续修复时将重试纳入可取消的 view task，并在 store / callback 前再次检查 cancellation。

### 与既有问题的去重

- Round 28 已登记的 LogOnResponse TryAnotherCM / ServiceUnavailable 节点重试缺陷与 eresult first-wins 认证判定仍然存在；本轮身份映射检查不重复登记。
- Round 25 / 28 的 Protobuf singular-field first-wins 风险仍覆盖相关 token / accountName / eresult 字段解析语义；本轮不将其另拆为新根因。
- 本轮没有发现 QR PollAuth token 与 accountName 跨请求混用、SteamID64 被复用为下一次登录身份，或 Keychain store/current/clear 并发造成旧会话复活的新缺陷。

### 本批结论

- 本轮未新增独立 P2 / P3。
- 确认账号身份链的职责边界：QR PollAuth 提供 refresh token 与 UI accountName；CM 登录验证 refresh token 并返回本次会话 SteamID；SteamID64 仅作为经验证会话身份元数据保存/展示。
- 已登记的 QR 登录重试任务生命周期 P2 仍未修复；本轮只确认其仍存在，不重复登记。
- 本批为源代码、协议 schema 与测试覆盖静态复核，没有执行 CI、模拟器或 iPad 实机测试。
- 本批仅追加审查日志；PR #2 继续保持 Draft / Open / Unmerged。应用源码、main、分支名、仓库权限及可见性均未修改。


## 2026-12-25 续审批次（三十）

### 审查基线与范围

- PR #2 HEAD（写入前）：04e2b07d7ff694bba48ef88d042b20f103ebff5e；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / Open / Unmerged。
- 对照最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 30 个提交、落后 0 个提交；当前差异仍只有审查日志，应用源码未变化。
- 本批只读检查 Steam 已登录 CM 请求的会话上下文、SteamPipe Manifest/CDN 授权/Depot Key 调用链、账号清除行为，以及 QR BeginAuth / PollAuth 的 service-method 发包类型与相关 Smoke Test。仅追加本日志，不修改应用源码。

### 新增发现

#### P2 — QR BeginAuth / PollAuth 的 nonAuthenticated 标记在 CM 候选循环中丢失

- SteamCMAnonymousClient.beginQRCodeAuthentication() 与 pollQRCodeAuthentication(challenge:) 分别调用外层 performServiceMethod()，并显式传入 nonAuthenticated: true（约第 216–239 行）。
- 外层 performServiceMethod() 接收该参数（约第 1252–1257 行）；但在枚举 CM 候选并调用 endpoint 重载时（约第 1291–1300 行），只传递 methodName、requestBody、endpoint 与 candidateNumber，没有继续传递 nonAuthenticated。
- endpoint 重载 performServiceMethod() 的 nonAuthenticated 默认值为 false（约第 1783–1793 行）。因此 QR 调用实际进入普通认证分支：没有 accountSession 时先发送匿名 ClientLogon，接收匿名 LogOnResponse，再通过普通 clientRequestPacket() 发送默认 EMsg.ServiceMethodCallFromClient；它不会走 nonAuthenticatedServiceMethodPacket() 分支，也就不会发送预登录专用的 EMsg.ServiceMethodCallFromClientNonAuthed。
- SteamKit 的 SteamUnifiedMessages.SendMessage() 明确按当前 SteamID 是否为空选择消息类型：尚未登录时使用 ServiceMethodCallFromClientNonAuthed，有 SteamID 时使用 ServiceMethodCallFromClient（参考实现：https://github.com/SteamRE/SteamKit/blob/master/SteamKit2/SteamKit2/Steam/Handlers/SteamUnifiedMessages/SteamUnifiedMessages.cs）。SteamKit 官方 QR 示例是在 CM Connected 后直接 BeginAuthSessionViaQRAsync，收到 refresh token 后才执行 LogOn（https://github.com/SteamRE/SteamKit/blob/master/Samples/001_AuthenticationWithQrCode/Program.cs）。
- 因而，当前下载器的二维码 BeginAuth 与 PollAuth 发包路径偏离 SteamKit 的预登录流程：它们被包装在匿名登录会话中，并使用普通已登录服务消息类型。该差异可能导致 Steam Authentication 服务拒绝请求或二维码登录无法正常完成。静态代码可以确认消息类型选择错误；本批没有真实 Steam CM 服务端复测，因此不声称已观察到确定的线上拒绝结果。
- 现有 testSteamQRCodeAuthenticationProtocol() 覆盖 QR 请求 body、轮询响应解析，以及 authenticated LogOn 初始 header 等协议细节；但没有通过外层 performServiceMethod() 验证 nonAuthenticated 标记会传到 endpoint 重载，也没有断言 BeginAuth / PollAuth 最终选择 EMsg.ServiceMethodCallFromClientNonAuthed。该测试缺口无法捕获本问题。
- 建议：将 nonAuthenticated 参数显式传递到 endpoint 重载，并增加可注入/可观察发包类型的测试，分别断言 QR BeginAuth 与 PollAuth 在无登录会话时使用 NonAuthed EMsg；普通 Steam CM 已登录服务调用仍使用 Client EMsg。不要通过匿名 LogOn 来替代预登录调用。

### 已登录会话上下文复核

- 普通 authenticated CM service 请求先发送 token-based ClientLogon；receiveAuthenticatedLogon() 从成功 LogOnResponse 的 ProtoHeader 读取本次 steamID 与 clientSessionID，形成 SteamCMSessionContext；随后 clientRequestPacket() 使用该上下文构造服务请求头。心跳 reply 也使用同一上下文。本轮未发现把缓存的 steamID64 直接当作新 CM 会话 header，或把前一次连接 sessionID 用到另一条 CM socket 的路径。
- SteamContentDirectoryClient.downloadAndSaveDepot() 在同一下载作用域内使用传入的 cmClient 请求 ManifestRequestCode、CDN Auth Token 与 Depot Decryption Key；manifest/chunk 401/403 后调用的 token provider 也引用该 cmClient。没有发现这些阶段之间切换到另一个账号 session 的路径。Steam 仍独立决定每个请求的实际授权结果；本轮没有发现绕过明确拒绝的新增路径。

### 账号清除与正在执行任务的边界

- SteamAccountSessionVault.current()/store()/clear() 在同一 NSLock 临界区内操作内存缓存与 Keychain；clear() 成功返回前会删除 Keychain 项并清空缓存。之后新建的下载 CM client 会读取到 nil，不会重新从 vault 取回旧会话。
- DownloadTaskExecutor 在 SteamPipe 下载执行过程中创建 SteamCMAnonymousClient(accountSession: SteamAccountSessionVault.shared.current())。一旦该 client 建立，accountSession 就是值快照；正在执行的下载可在清除操作之后继续用这份内存副本完成后续 Manifest/CDN token/Depot Key 请求。clear() 不会主动取消现有下载任务，也不等于在 Steam 服务端撤销 refresh token。
- 当前界面承诺的是“清除本应用的 Steam 登录信息”，没有明确承诺立即终止全部在途请求或撤销 Steam 服务器端令牌。因此本轮将其记录为需要准确理解的行为边界，不单独定为缺陷；若产品预期是立即停止所有后续凭证使用，则应另行定义清除时的下载取消与会话失效策略。

### 测试与执行边界

- 本批检查了 Swift 调用链、消息构造分支、现有 QR Smoke Test 与 SteamKit 参考实现；没有运行 CI、模拟器或 iPad 实机测试，也没有发送真实 QR 登录请求。
- 本轮新增 1 项 P2：QR BeginAuth / PollAuth 的 nonAuthenticated 标记在 CM 候选循环中丢失，导致预登录认证请求走普通匿名登录后的 Client EMsg。
- 本轮没有修改应用代码、测试、工作流、权限或其他文档；只追加本审查日志。PR #2 继续保持 Draft / Open / Unmerged，main、分支名、仓库权限与可见性均未修改。


## 2026-12-25 续审批次（三十一）

### 审查基线与范围

- PR #2 HEAD（写入前）：e51ebad7e3f6ed1f6d561f20d763f234cff2e65c；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / Open / Unmerged。
- 对照最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 31 个提交、落后 0 个提交；差异文件仍只有审查日志，应用源码未变化。
- 本批只读检查 SteamPipe 的 Manifest/CDN 访问、CDN AuthToken 获取与有效期处理、Depot Key 请求和 SteamPipe chunk / 文件写入取消路径，以及相关 Smoke Test。仅追加本日志，不修改应用源码。

### 新增发现

#### P2 — Steam CDN AuthToken 未按 Depot / CDN 主机复用，每个受保护 chunk 都可能重新建立 CM 会话

- SteamCMAnonymousClient.requestCDNAuthToken(appID:depotID:hostName:) 解析响应中的 token 与 expiration_time，返回 SteamCMCDNAuthToken(query:expirationEpochSeconds:)（约第 1222–1249 行）。该结构同时承载令牌查询串和过期时间。
- SteamContentDirectoryClient.downloadAndSaveDepot() 创建的 CDN auth provider 每次调用都会重新执行 cmClient.requestCDNAuthToken(...)，随后只返回 token.query；expirationEpochSeconds 被丢弃。没有把 token 缓存到整个 SteamPipe 下载作用域。
- 更关键的是，downloadAndSaveDepot() 通过 fetchChunk 闭包逐个处理 manifest.uniqueChunks；每次调用都会重新进入 downloadChunkPayload()。该方法内的 authTokenRequested 是单次 chunk 调用中的局部变量（约第 614–616 行），在当前 CDN host 首次返回 401/403 时请求一次 AuthToken；方法返回后该状态及拿到的 token 均不保留。下一个 chunk 又从无 token 的 URL 开始请求；若同一 host 仍要求 token，就会再次产生一次 401/403 和一次完整的 CM service-method 请求。
- 每次 requestCDNAuthToken() 会经过 performServiceMethod() 的 CM 连接流程；在 accountSession 模式下需要重新建立 WebSocket 并执行 token-based LogOn。因此当同一个受保护 CDN 主机被用于大量 chunk 时，现有实现可能为每个 chunk 重复执行一次 CM 连接、登录与 AuthToken 请求，而不是复用同一 Depot / host 的有效令牌。
- DoctorMcKay/node-steam-user 的 Steam CDN Client 文档明确说明：AuthToken 是针对特定 Depot 与 content server hostname 请求的，一个 Depot / content server 组合使用一个 token，并在 token 过期或 SteamUser 断开前缓存在内存中；文档也说明响应包含过期时间（https://github.com/DoctorMcKay/node-steam-user/wiki/Steam-CDN-Client）。DepotDownloader 当前实现亦以 (depotID, server.Host) 作为 CDNAuthTokens 的组合键（https://github.com/SteamRE/DepotDownloader/blob/master/DepotDownloader/Steam3Session.cs）。
- 影响是条件性的：只有 CDN 未带授权信息请求返回 401/403、且该 host/depot 确实需要 AuthToken 时才触发；文档指出 token 也可能为空，因此不能推断所有 SteamPipe 下载都会重复获取。对确实需要令牌且 chunk 数量较大的 Mod，重复未授权探测与 CM 登录请求会显著增加网络往返和 CM 负载，拉长下载时间并提高遇到超时/请求限制的风险。本轮没有观察到 Steam 实际限流或真实下载因此失败，不作此类实测结论。
- testCDNAuthQueryPreserved() 只验证 CDN AuthToken query 在 Manifest URL 中的保留与 vhost host 选择，不测试 token expiry、跨 chunk 复用或重新授权；Smoke Test 中没有覆盖多个 chunk 共享同一 host/depot token 的 mock-CM / HTTP 集成测试。可选 live probe 仅请求一个 Manifest 和一个样本 chunk，不能验证长序列缓存行为。
- 建议：在单次 downloadAndSaveDepot() 的下载作用域中建立内存 token provider，按经过验证的 (appID, depotID, vhost) 或协议确认的 (depotID, vhost) 缓存令牌及 expiration_time，并预留过期安全窗口；同一 host 的后续 chunk 在令牌有效时直接复用。遇到带 token 请求仍返回 401/403 时，只让该缓存项失效并在受控次数内刷新。并发请求应合并同一 key 的 refresh；令牌只留在内存中，不写入任务记录或诊断日志。测试需覆盖同 host 多 chunk 只请求一次、不同 host 分别取 token、过期刷新、token 认证失败后失效刷新，以及取消时不留下未完成刷新任务。

### Depot Key 与取消路径复核

- 既有 P2 仍然存在：requestDepotDecryptionKey() 单独加载 CM directory，目录失败或为空时没有与通用 CM service method 相同的 last-resort CM fallback；下载上层又把除取消之外的 Depot Key 错误宽泛转换成 depotKey=nil，可能丢失 Steam EResult / 原始传输原因。本轮确认该问题仍存在，不重复登记。
- Depot Key、Manifest Request Code 与 CDN AuthToken 均继续使用下载器当前 CM client；未发现请求中途切换 Steam 账号会话的新增路径。Manifest 与带 token 的 chunk URL 继续限定 HTTPS 和同源 HTTPS 跳转；令牌 query 未被写入诊断日志。
- SteamPipe chunk 下载循环在每个 chunk 前后检查 Task cancellation；CDN AuthToken provider 和 fetchChunk 闭包在调用前也检查取消。CM WebSocket service 请求使用 cancellation handler 关闭 socket / URLSession。
- persistDepotPayload() 为 decoded chunk store 设置 defer 清理；文件写入把 cancellationCheck 传入 SteamDepotFileWriter.writeAll()，writeAllEntries() 在 staging / commit 环节检查取消，并在抛错时删除 staging、回滚本次已发布文件和新建目录。testTransactionalDepotWriter() 有取消注入 fixture，确认取消后输出目录为空；testDiskBackedDepotWriter() 覆盖磁盘写入及失败清理。
- DownloadTaskExecutor 在 SteamPipe 下载失败 / 取消时会尝试移除仍为空的任务输出目录；UI 将取消的运行任务更新为 cancelled 并让队列继续。没有发现由当前可见代码路径导致的新临时 chunk 残留或取消后继续处理下一个 chunk 的缺陷。
- 覆盖边界：现有取消 fixture 测的是 writer 回滚行为；Supply Station 有在途 chunk 请求取消集成测试，但没有一条真实 SteamPipe mock-CM + HTTP 流程来验证下载中断、CM AuthToken refresh 中断和输出目录清理的端到端组合。本轮只确认静态取消链与 writer 测试，不声称真实 SteamPipe 实机取消通过。

### 测试与执行边界

- 本批为 Swift 调用链、测试 fixture 与 Steam CDN 参考实现的静态对照；没有执行 CI、模拟器或 iPad 实机测试。
- 本轮新增 1 项条件性 P2：受保护 CDN host 上的 SteamPipe chunk 未复用仍有效的 AuthToken，可能为每个 chunk 重复执行完整 CM AuthToken 请求。
- 本轮未新增 Depot Key 授权绕过、取消清理或临时文件残留缺陷；此前已登记的 Depot Key fallback / 错误吞并 P2 继续存在。
- 本轮仅追加审查日志；PR #2 继续保持 Draft / Open / Unmerged。应用代码、测试、工作流、main、分支名、仓库权限和可见性均未修改。


## 2026-12-25 续审批次（三十二）

### 审查基线与范围

- PR #2 HEAD（写入前）：7a99e060de285d035cafdab2267e6d5c5566086a；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / Open / Unmerged。
- 对照最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 32 个提交、落后 0 个提交；差异文件仍只有审查日志，应用源码未变化。
- 本批只读复核 Steam Depot Manifest 的 chunk 元数据、chunk 解码与 Adler32 / 文件 SHA-1 验证，以及 CDN 返回 HTTP 2xx 后的 payload 验证、候选主机切换和 Smoke Test 覆盖。仅追加本日志，不修改应用源码。

### 完整性与元数据校验复核

- SteamDepotManifestParser.parseChunk() 要求 chunk SHA-1 identifier 为 20 bytes、checksum / offset 存在、originalLength 与 compressedLength 均为正值；parseFile() 检查每个 chunk 的 offset + uncompressedLength 不溢出且不超出文件范围。
- SteamDepotFileAssembler 与磁盘 writer 按 offset 排序，要求 chunk ranges 从零开始连续且无 gap / overlap；每块验证解压长度与 Adler32，文件完成后在 contentSHA1 非空时验证整文件 SHA-1。
- SteamDepotChunkProcessor.decode() 对 VZip / VZstd 检查解压长度及容器 CRC，对所有格式检查解压后长度和 Adler32。官方 SteamKit DepotChunk.Process() 同样执行解压长度和 Adler32 校验；SteamKit 将 ChunkID 定义为 SHA-1 chunk identifier，但其当前处理函数并未将 SHA-1 再作为额外解压后校验。因此本批没有把“没有额外计算 ChunkID SHA-1”单独登记为缺陷，以免把非强制的额外防御措施误判为协议要求（参考：https://github.com/SteamRE/SteamKit/blob/master/SteamKit2/Steam/CDN/DepotChunk.cs；SteamKit manifest ChunkData 定义：https://github.com/SteamRE/SteamKit/blob/master/SteamKit2/SteamKit2/Types/DepotManifest.cs）。
- contentSHA1 被解析器允许为空；当它为空时最终 writer 会跳过整文件 SHA-1，但 chunk 的解压长度与 Adler32 仍会验证。该行为与 parser / writer 现有显式兼容逻辑一致。本批没有找到证据证明所有真实 Steam manifest 的 regular file 都必须包含非空 sha_content，所以没有据此另立缺陷。
- 已登记的 Manifest Signature section 缺失 / 重复不校验、公开 HTTP fallback 的 manifest authenticity 风险，以及 Adler32 / 文件摘要的既有验证边界仍然存在；本轮没有重复登记这些问题。

### 新增发现

#### P3 — CDN 返回 HTTP 2xx 后，后续 Manifest / chunk 内容校验失败不会触发备用 CDN 节点

- downloadManifestPayload() 在任一 CDN 候选返回 HTTP 2xx 时立即返回 Data（约第 483–489 行）；ZIP 解包、Manifest protobuf 解析以及 depotID / manifestID 核验发生在后续 persistDepotPayload()（约第 1056–1081 行），已经离开原本遍历 CDN 候选的循环。若一个 CDN 节点返回 HTTP 200 但内容损坏 / 截断 / 不是有效 Manifest，解析错误会直接终止任务，不会尝试后续节点。
- downloadChunkPayload() 也在任一 CDN 候选返回 HTTP 2xx 时立即返回原始 chunk bytes（约第 636–642 行）。chunk 的 AES / 压缩格式识别、解压长度与 Adler32 校验是在 persistDepotPayload() 的外层循环中随后执行（约第 1161–1173 行）。如果第一个节点返回 HTTP 200 但 payload 无法解密、解压或 Adler32 不匹配，异常会直接退出整个 depot 下载，不会回到 downloadChunkPayload() 的下一个 CDN server。
- 因此，现有“多 CDN 候选”只覆盖连接错误、HTTP 非成功状态及传输异常；它没有覆盖“HTTP 成功但内容验证失败”这一类 CDN 节点故障。只要目录中后续存在健康节点，当前任务仍可能因前一个节点交付损坏的 2xx 内容而失败，用户只能重试整项任务。
- 这属于条件性可用性问题：需要先发生 CDN 节点返回损坏 / 不完整但仍以 2xx 结束的响应；本轮没有观察到真实 Steam CDN 节点返回此类数据，也没有声称已有用户下载因此失败。定级 P3。
- 参考实现 iunius612/StS2-Launcher_Mod_Manager 的 chunk 下载循环会在 DownloadDepotChunkAsync 后检查 chunk hash，并在异常 / mismatch 时继续尝试下一个 server（其实现还会检查 SHA-1 chunk identifier；此处仅作为 retry/failover 行为对照，不据此主张 SteamKit 协议必须额外验证 chunk SHA-1）：https://github.com/iunius612/StS2-Launcher_Mod_Manager/blob/main/src/STS2Mobile/Steam/DepotDownloader.cs。SteamKit 的 DownloadDepotChunkAsync 负责验证 HTTP Content-Length / 实际传输长度并执行 chunk 解密 / 解压处理；调用方可捕获处理错误并决定是否切换节点：https://github.com/SteamRE/SteamKit/blob/master/SteamKit2/SteamKit2/Steam/CDN/Client.cs。
- 建议：将每个候选主机的“下载 + 内容验证”作为同一有界 attempt；Manifest 需在候选节点 attempt 内完成 archive 解包、解析并核对 depotID / manifestID；chunk 需在候选节点 attempt 内完成解密、解压、预期长度与 Adler32 校验。只有该节点内容校验失败时，才记录该节点失败并尝试后续候选；用户取消、明确授权拒绝、超大响应和本地存储错误应继续按原语义终止，不可借此绕过 Steam 授权限制。增加 Mock HTTP 测试：第一节点 HTTP 200 返回损坏 payload、第二节点返回有效 payload 时应成功；若所有节点损坏则报告聚合错误；取消时不得启动后续节点。

### 测试覆盖核对

- testRawChunkDecodeAndChecksum() 覆盖 raw chunk、带 depotKey 的 raw chunk、未知 / 加密样式 payload 拒绝和 Adler32 不匹配拒绝。
- testFileAssemblyAndSHA1() / testFileAssemblyRejectsInvalidChunks() 覆盖 chunk 排序、Adler32、range gap 与文件 SHA-1；VZip / VZstd fixtures 覆盖正常解压、错误长度、CRC / 格式损坏。
- testCDNAuthQueryPreserved() 与 testSteamCDNRedirectHandling() 覆盖 URL 生成和 redirect policy；Steam live probe 只下载单个 Manifest 与一个样本 chunk。没有找到实际 Steam CDN downloader 的 Mock HTTP 集成测试覆盖“HTTP 200 + 内容校验失败 + 下一 CDN host 成功”。
- 这些是源码与现有测试覆盖的静态检查；本批没有运行 CI、模拟器或 iPad 实机测试。

### 本批结论

- 本轮新增 1 项条件性 P3：Manifest / chunk 的内容校验发生在 CDN candidate loop 之外，HTTP 200 损坏响应不会触发备用节点。
- 本轮没有把 ChunkID SHA-1 的额外计算误列为协议必需项；offset、length、Adler32、文件 SHA-1、VZip / VZstd CRC 与写入回滚已有明确的校验边界。
- 既有 Depot Key fallback / 错误吞并 P2、CDN AuthToken 跨 chunk 未复用 P2、Manifest Signature section 校验 P3 和 HTTP fallback 完整性 P2 仍按先前条目跟踪，不重复计数。
- 本轮仅追加审查日志；PR #2 继续保持 Draft / Open / Unmerged。应用代码、测试、工作流、main、分支名、仓库权限和可见性均未修改。


## 2026-12-25 续审批次（三十三）

### 审查基线与范围

- PR #2 HEAD（写入前）：`56b492d197e104fdaf63e8384d83baeb7a6e5658`；base/main：`f01900b5d8be74e34fc3ac2f611a430ef0d77e97`。写入前 PR 为 Draft / Open / Unmerged。
- 对照最后一次应用代码测试基线 `0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9`，分支领先 33 个提交、落后 0 个提交；差异仍只有审查日志，应用源码未变化。
- 本批只读复核 `SteamDepotManifestFile.safeRelativePath()`、`SteamDepotFileWriter.writeAllEntries()`、`ensureDirectory()` 的路径碰撞、staging、目录创建归属和失败回滚；并检查对应 Smoke Tests 与 SteamPipe 实际调用时的输出目录隔离。仅追加本日志。

### 路径碰撞与已有文件保护

- `safeRelativePath()` 将反斜杠统一为路径分隔符，并拒绝绝对路径、空组件、`.` / `..`、控制字符和不允许的首组件冒号；规范等价的 Swift String 路径在 Set 比较时也会按字符串相等规则碰撞。
- 对大小写不同、但在 iOS 常见大小写不敏感文件系统上会映射到同一位置的路径，预检集合本身并不做大小写折叠；不过普通文件先写入随机 staging 目录，单文件写入在移动临时文件前会用 `itemExists()` 检查目标。别名文件在 staging 中发生冲突时会失败并清除 staging，不会进入最终目录。文件/目录别名冲突也会在 staging 建父目录或最终 `ensureDirectory()` 时发现类型冲突；提交前还会再次检查最终文件目标。
- 已存在的最终文件不会被覆盖：写入前有目标存在检查，提交时再检查一次，`moveItem` 也不是覆盖式写入。回滚只删除本次成功发布的文件，并对本次记录的新目录进行非递归删除；非空目录不会被递归清空。既有符号链接 / 非目录路径组件仍会被拒绝。
- 现有 `testTransactionalDepotWriter()` 覆盖 staging 失败与取消清理；`testManifestDirectoryEntries()` 覆盖同一拼写下的文件/目录冲突；`testDiskBackedDepotWriter()` 覆盖磁盘组装失败清理。测试没有专门覆盖大小写别名、Unicode 规范化别名或并发目录创建竞态。本批没有运行 CI、模拟器或 iPad 实机测试。

### 新增发现

#### P3 — 并发创建目录时，回滚可能误删另一执行者创建的空目录

- `writeAllEntries()` 先单独执行 `let existed = itemExists(at: destination, ...)`，再调用 `ensureDirectory()`；只要前一次检查返回 false，后续就会把该目录追加到 `createdDirectories`。
- 但 `ensureDirectory()` 自身明确允许目录创建竞态：若 `createDirectory()` 失败，只要再次检查发现目标已存在，就继续把它当作可用目录。若另一执行者恰好在外层 `existed == false` 与内部 mkdir 之间创建了同名真实目录，`ensureDirectory()` 会成功返回，而外层仍误认为该目录由本次事务创建。
- 如果之后另一个文件步骤失败或任务取消，catch 回滚会对该目录调用 `removeItem()`。当该目录仍为空时，它会把另一执行者创建的目录删除；若目录已包含文件，非递归删除通常会失败，因此本问题影响的是仍为空的共享目录，不是递归删除其文件内容。
- 当前 SteamPipe 正常调用会先通过 `DownloadOutputDirectoryCleanup.createUniqueDirectory()` 为每个任务原子预留独立输出目录，降低了两个下载任务共用同一根目录的机会。本问题需要另一个执行者与当前写入器同时操作同一个输出根目录（例如外部文件管理操作或未来共享目录调用）；本批没有观察到真实设备复现，故定为条件性 P3，而不是已发生的数据丢失。
- 建议：让 `ensureDirectory()` 返回“本次调用确实成功创建”与“目录原已存在 / 由其他执行者创建”的不同结果；只有 mkdir 本身成功创建的目录才加入 `createdDirectories`。增加可控竞态测试：模拟外部执行者在首次 exists 检查后创建目录，再令后续步骤取消/失败，确认回滚保留该空目录。

### 本批结论

- 本轮新增 1 项条件性 P3：目录创建竞态会让回滚错误认领并删除另一执行者创建的空目录。
- 本轮未发现大小写或 Unicode 路径碰撞会覆盖已有文件的证据；这些冲突会在 staging / 目录创建阶段失败并清理暂存输出。
- 本批仅追加审查日志；没有修改应用源码、测试、工作流、main、分支名、仓库权限或可见性。PR #2 继续保持 Draft / Open / Unmerged。


## 2026-12-25 续审批次（三十四）

### 审查基线与范围

- PR #2 HEAD（写入前）：`1de3895cf374b015ae29f520914d75ea2556c922`；base/main：`f01900b5d8be74e34fc3ac2f611a430ef0d77e97`。写入前 PR 为 Draft / Open / Unmerged。
- 对照最后一次应用代码测试基线 `0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9`，分支领先 34 个提交、落后 0 个提交；差异仍只有审查日志，应用源码未变化。
- 本批只读检查 `SteamDepotManifestArchive.extractSinglePayload()`、`findEndOfCentralDirectory()`、raw DEFLATE C wrapper 及 ZIP Smoke Tests；范围包括 EOCD / central directory / local header 偏移与边界、重复签名、压缩和解压上限、CRC 与结构重叠。仅追加本日志。

### 结构与解压保护复核

- EOCD 搜索范围限定在文件末尾最多 65,535 字节注释及 22 字节固定记录内；成功候选还要求 `endOffset + 22 + commentLength == archive.count`，并且中央目录声明的 offset + size 必须正好到达 EOCD。多磁盘、ZIP64 sentinel、多条目和加密条目均拒绝。
- 中央目录条目要求文件名非空、条目头及 name/extra/comment 长度不越界；local header 要求签名正确、文件名长度及原始字节与 central header 一致、压缩方法一致；local header 后的压缩数据必须完整落在中央目录之前。该实现只解包内存 payload，不使用 ZIP entry 文件名创建磁盘路径。
- Stored 数据要求压缩长度等于解压长度；raw DEFLATE 输出缓冲区按中央目录声明的解压长度预分配。两种长度均受 64 MiB 上限；C wrapper 还要求 zlib 返回 `Z_STREAM_END`、输入字节全部消费、输出字节数精确匹配。解压后重新计算 CRC32 并与 central header 比较。
- EOCD 反向搜索需要结合 comment length 判断候选；AOSP 的 ZIP helper 会对每个候选逐一核对 comment length 后才接受：https://android.googlesource.com/platform/frameworks/base/+/refs/heads/main/core/java/android/util/apk/ZipUtils.java。ZIP 结构说明也明确要求 EOCD 注释长度与文件尾部一致，并讨论反向定位规则：https://commonzip.org/spec/#end-of-central-directory。当前实现将长度等检查放在候选返回后的主解析函数中；对符合格式约束的归档，没有确认会选错 EOCD 的实际路径，因此本轮没有把这一点另列为缺陷。
- local header 的 CRC32 / compressedSize / uncompressedSize 冗余字段没有与 central header 逐项比较；当前实际解包由 central header 的长度界定，随后对真实解压长度和内容 CRC32 验证。没有发现由此导致越界读取、错误落盘或不同内容被写入的证据，故仅记录为格式一致性测试可补充项，不定为缺陷。
- `testManifestZIPStoredAndDeflated()` 覆盖 Stored / DEFLATE 正常解包；`testManifestZIPRejectsCorruptCRC()` 覆盖 CRC 拒绝；`testManifestZIPRejectsMultipleEntries()` 覆盖多条目拒绝。没有找到针对 local/central 文件名与压缩方法不一致、截断偏移、加密标志、ZIP64、超过 64 MiB、无效 DEFLATE 或压缩输入尾随数据的独立回归 fixture。C wrapper 的 `total_in == input_size` 检查已从源码确认拒绝 DEFLATE 尾随字节。本轮没有运行 CI、模拟器或 iPad 实机测试。

### 本批结论

- 本轮没有新增可确认的 P1 / P2 / P3 缺陷。
- 当前 Manifest ZIP 解包器具有单条目约束、压缩/解压大小上限、central/local 文件名与压缩方法一致性、数据范围边界、精确 DEFLATE 输入/输出长度及 CRC32 校验；没有发现 ZIP 条目路径被用于磁盘写入的路径穿越面。
- 测试仍偏基础，建议后续补充 local/central 元数据不一致、边界截断、超限与 ZIP 特殊记录 fixture；这属于覆盖补强建议，不把未证实的风险登记成缺陷。
- 本批仅追加审查日志；没有修改应用源码、测试、工作流、main、分支名、仓库权限或可见性。PR #2 继续保持 Draft / Open / Unmerged。


## 2026-12-25 续审批次（三十五）

### 审查基线与范围

- PR #2 HEAD（写入前）：`ccc84852ea025e2558b6bfaac497d7a9b45260b8`；base/main：`f01900b5d8be74e34fc3ac2f611a430ef0d77e97`。写入前 PR 为 Draft / Open / Unmerged，GitHub 返回 mergeable=true。
- 对照最后一次应用代码测试基线 `0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9`，写入前分支领先 35 个提交、落后 0 个提交；差异仍只有审查日志，应用源码未变化。
- 本批只读检查 `SteamDepotManifestParser` / `ProtobufReader` 的 tag、varint、重复/未知字段、嵌套长度和条目数量边界，并追踪 `SteamContentDirectoryClient.persistDepotPayload()` 在解析完成后的 chunk 去重、预算检查和下载循环。仅追加本日志，不修改应用源码或测试。

### Protobuf 格式与输入边界

- Manifest parser 的容器层将 payload / metadata 等 section 限制为默认 64 MiB；实际下载路径先由 `SteamDepotManifestArchive.extractSinglePayload()` 将 Manifest ZIP 解包输出限制为 64 MiB，再调用 `SteamDepotManifestParser.parse()`。因此长度字段不会仅凭其声明值直接越界读取。
- `ProtobufReader.readVarint()` 最多读 10 bytes，并在第 10 byte 大于 1 时拒绝 UInt64 overflow；`readLengthDelimited()` 要求长度不超过 Int.max 且不超过当前嵌套消息剩余字节；fixed32 / fixed64 skip 也检查剩余长度。解析层没有发现整数越界或嵌套切片越界路径。
- Payload → File → Chunk 只有有限的三层消息结构，不存在由输入任意递归嵌套引起的递归栈耗尽。重复文件和 chunk 字段按 repeated 结构追加；已知 singular 字段每次出现都会覆盖先前局部值，即保留最后一个值。本轮没有发现重复 singular 字段导致“第一值/最后值”语义反转的问题。
- 未知字段按其 wire type 跳过，符合 Protobuf 的前向兼容解析方式；测试 `testValidManifestAndUnknownFields()` 已覆盖未知 varint 字段。当前 reader 拒绝 field number 0 和不支持的 wire type 3 / 4 / 6 / 7。
- **未发现独立的嵌套长度越界问题**：单个 length-delimited 字段虽没有额外的 per-field 字节上限，但其长度始终受所属消息剩余字节和整个 64 MiB payload 上限约束。本轮不将“缺少每个嵌套字段各自的更小上限”单独定为缺陷。
- 但该 reader 未设置总字段数、文件条目数或每文件 chunk 数量预算。64 MiB 输入上限约束了序列化字节量，却不能直接约束解析后 `SteamDepotManifestFile` / `SteamDepotChunk` / `String` / `Data` / Set 元素的对象数量及内存成本。该问题与第十九批已登记的“通用 Protobuf decoder 无字段数量上限”属于同一类资源预算缺口；本批确认 Manifest 专用 `ProtobufReader` 也存在该缺口，作为原问题的适用范围补充，不重复计为一项新发现。尤其 output / decoded-chunk budget 要到解析完成、构造文件及 chunk 数组之后才执行，不能保护解析阶段本身。

### 新增发现

#### P3 — Manifest Protobuf reader 未拒绝超过规范上限的 field number

- `ProtobufReader.nextField()`（约第 901–912 行）将 tag 直接读为 UInt64，并计算 `number = Int(key >> 3)`；目前只检查 `number > 0` 和 wire type 是否属于 `[0, 1, 2, 5]`，没有检查字段号是否超过 Protobuf 允许的最大值。
- Protobuf 正常 field number 范围是 1 至 `2^29 - 1`（536,870,911），tag 本身按 uint32 varint 编码。当前实现允许更大的 tag / field number 进入解析流程；若其 wire type 合法，未知字段就会被 `skip()` 跳过，最终可能接受一个并非合法 Protobuf wire message 的 Manifest。
- 该行为不会把超范围字段误映射成已知字段，但会放宽格式验证边界，使畸形 / 损坏输入被当作可解析 Manifest 接受。当前测试只覆盖正常未知字段 99，没有覆盖最大合法字段号及超范围字段号。未观察到 Steam 返回此类 tag，也没有实机复现，定为条件性 P3。
- 建议在 `nextField()` 验证原始 tag 不超过 `UInt32.max`，并验证 `fieldNumber <= 536_870_911`；对 tag 超过规范范围的输入直接抛出 `invalidProtobuf`。增加最大合法字段号可被 skip、超出一位即拒绝的边界 fixture。
- 协议依据：Protocol Buffers 官方 Encoding 文档将 tag 定义为 `uint32 varint`；官方 Proto Limits 文档规定普通字段号范围为 1 至 `2^29 - 1`。参考：https://protobuf.dev/programming-guides/encoding/ 、https://protobuf.dev/programming-guides/proto-limits/ 。

#### P2 — 每下载一个 chunk 都重新构建完整 uniqueChunks 集合，产生近似平方级工作量

- `SteamDepotManifest.uniqueChunks`（约第 62–70 行）是计算属性。每次访问都会重新遍历所有 regular files 的所有 chunk 引用，并新建 `Set<Data>` 与结果数组以去重。
- `SteamContentDirectoryClient.persistDepotPayload()` 的 chunk 下载循环（约第 1161–1164 行）先通过 `manifest.uniqueChunks.enumerated()` 生成迭代序列，但循环体内每处理一个 chunk 又调用一次 `manifest.uniqueChunks.count` 生成日志文本。该 count 不是 O(1) 属性读取，而是再次扫描全部文件和 chunk、重新构建 Set 与数组。
- 若有 N 个基本互不重复的 chunk 引用，下载循环中的这条日志路径就会额外执行约 N 次完整 N 项去重；整体由近似 O(N) 的预处理放大到 O(N²)，同时反复分配临时 Set / 数组。Manifest 允许多文件、多 chunk，且没有显式 chunk 数量上限；64 MiB 序列化字节和 512 MiB decoded-byte 预算并不能保证 chunk 数很小（例如大量小文件 / 小 chunk）。
- 对普通 chunk 数较少的 Mod，额外工作可能不明显；对高度碎片化或异常密集的 Manifest，它可能使下载阶段 CPU 时间和临时内存随 chunk 数平方增长，造成明显卡顿、耗电，甚至使任务在完成大量网络请求前难以推进。本轮为代码路径静态确认，没有实测大规模 Manifest 的耗时或内存峰值，也没有声称用户已遇到此故障，定为条件性 P2。
- 建议在进入预算计算和下载循环时只计算一次 `let uniqueChunks = manifest.uniqueChunks`，并缓存 `uniqueChunkCount = uniqueChunks.count`；后续总字节预算、进度 totalUnits、enumerated 下载循环和日志都复用同一数组及 count。增加高 chunk-count 的性能 / 回归测试，确保去重只做一次，不在热循环中重建集合。

### 测试覆盖核对

- `testValidManifestAndUnknownFields()` 覆盖一个正常未知 varint 字段；没有覆盖非法超范围 field number、字段数量预算、极端文件条目数或极端每文件 chunk 数。
- Manifest section / ZIP payload 的 64 MiB 限制、varint 溢出、length-delimited 截断、chunk ID 长度、chunk offset / file size 范围和后续 aggregate output / decoded chunk byte budget 均有独立代码检查；这些已有保护不等于解析对象数量上限。
- 本批只做源码和既有 Smoke Test 静态核对，没有运行 CI、模拟器或 iPad 实机测试；没有修改任何测试或应用代码。

### 本批结论

- 新增 1 项条件性 P2：`manifest.uniqueChunks.count` 在每个 chunk 下载循环中重复重建集合，形成近似平方级工作量。
- 新增 1 项条件性 P3：Manifest Protobuf reader 接受超过规范最大值的 field number。
- 第十九批已登记的“Protobuf 字段数量无上限”现象扩展到 Manifest 专用 reader；作为既有问题的范围补充，不重复计数。
- 未发现独立的 length-delimited 越界或任意递归嵌套问题；未知字段跳过和 singular 字段最后值覆盖行为未发现新的语义错误。
- 本批仅追加审查日志；没有修改应用源码、测试、工作流、main、分支名、仓库权限或可见性。PR #2 继续保持 Draft / Open / Unmerged。


## 2026-12-25 续审批次（三十六）

### 审查基线与范围

- PR #2 HEAD（写入前）：`cb1fbeb621f8a982c68d1542ad42cf2f8cb24fb7`；base/main：`f01900b5d8be74e34fc3ac2f611a430ef0d77e97`。写入前 PR 为 Draft / Open / Unmerged，GitHub 返回 mergeable=true。
- 对照最后一次应用代码测试基线 `0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9`，写入前分支领先 36 个提交、落后 0 个提交；差异仍只有审查日志，应用源码未变化。
- 本批继续检查 SteamPipe Chunk 的 CDN 下载、manifest `compressedLength` 使用、解码输入消费边界、私有 chunk store 和文件写入验证；同时复核下载循环的串行调度、重复遍历和取消检查。仅追加本日志，不修改应用代码或测试。

### 下载与解码流程核对

- `persistDepotPayload()` 先累计 `manifest.uniqueChunks` 的解压长度并做总预算检查，然后逐个调用 `fetchChunk(chunk.idHex)`；每次响应完成后执行 `SteamDepotChunkProcessor.decode()`，校验解压长度和 Adler32，再写入每次下载独有的临时 chunk store。文件组装逐块读取该临时目录中的数据，再次核对长度、Adler32、偏移连续性和可选文件 SHA-1。
- 当前 Chunk 网络请求按顺序串行执行，一次只下载 / 解码并持久化一个 Chunk。它没有产生多个完整 Chunk 同时驻留内存的并发峰值；这符合当前磁盘缓存与 64 MiB 单 Chunk 限制的保守策略。本批没有把“尚未并发下载多个 Chunk”单独登记为缺陷。
- 取消检查位于每次 Chunk 请求前后、下载字节流读取过程中、解码前后及文件组装循环中；没有发现取消后继续启动下一个 Chunk 的路径。
- 第三十五批发现的 `manifest.uniqueChunks.count` 热循环重复重建仍然存在：该计算属性每次访问都会重新构建 Set 与结果数组；本轮不重复计数。其余预算、临时目录和文件写入路径没有发现新的独立调度缺陷。

### 新增发现

#### P3 — 下载后的 Chunk 长度没有与 Manifest 的 compressedLength 核对

- Manifest parser 的 `parseChunk()` 会解析 `cb_compressed` 到 `SteamDepotChunk.compressedLength`，并要求该值大于零；但该字段只作为元数据保存，没有进入网络下载结果校验。
- `persistDepotPayload()` 的 `fetchChunk` 闭包只传递 Chunk ID；收到 CDN 返回的 `Data` 后，直接交给 `SteamDepotChunkProcessor.decode()`。解码器虽然接收完整的 `SteamDepotChunk`，实际只检查 `uncompressedLength`、格式、解压后的字节数和 Adler32，没有读取 `compressedLength`。
- `downloadChunkPayload()` 对响应只检查 HTTP 状态及通用 `maximumChunkBytes`（默认 64 MiB），`boundedResponse()` 也只按统一上限增量收集数据；两者都没有将实际响应字节数与该 Chunk 自己的 Manifest `compressedLength` 比较。因此，一个长度与 Manifest 声明不一致、但仍在 64 MiB 通用上限内的 HTTP 2xx body 可以进入解码器；如果其 VZip 流含可被解码器忽略的尾随压缩字节，解压输出长度和 Adler32 仍可能通过，最终接受该非规范长度的传输内容。
- 相关 VZip C wrapper `Vendor/CLZMA/lzma_wrapper.c` 将 `input_size` 传入 `LzmaDecode()`，但返回后只检查结果码与 `output_size == destination_capacity`，没有检查 `input_size` 是否已全部消费；调用使用 `LZMA_FINISH_ANY`。因此它不能替代 Manifest `compressedLength` 的精确输入长度校验。
- SteamKit 的 CDN `DownloadDepotChunkAsync` 明确把响应 Content-Length 与 `chunk.CompressedLength` 比较；如果响应没有 Content-Length，则仍以 Manifest 的 CompressedLength 作为预期读取长度，并检查实际读入字节数是否相同。参考实现：https://github.com/SteamRE/SteamKit/blob/master/SteamKit2/SteamKit2/Steam/CDN/Client.cs（约第 255–307 行）。
- 本轮没有观察到真实 CDN 返回长度不匹配的 Chunk，也没有构造并实测一个带合法 VZip 输出及尾随字节的响应。因此这是对 Manifest 声明完整性和无效 CDN payload 接受边界的静态发现，定为条件性 P3，而不是已发生的文件内容损坏。
- 建议在下载成功后、进入解码前，要求实际响应字节数严格等于 `chunk.compressedLength`；对缺失 Content-Length 的响应也应以流实际收集字节数作同样比较。若发生不匹配，应将该 CDN 候选标记为无效，并结合第三十二批已记录的 2xx 内容校验失败问题，在有界候选循环内尝试下一健康 CDN；取消、明确授权拒绝、响应超限和本地存储错误仍应保持终止语义。同步让 VZip wrapper 检查 decoder 消费的输入长度，并增加实际 HTTP body 长短不符、带尾随字节的 VZip fixture、无 Content-Length 的 chunked 响应长度不符等测试。

### 测试覆盖核对

- `testRawChunkDecodeAndChecksum()` 与 VZip / VZstd / ZIP 解码 fixtures 覆盖输出长度、格式及 Adler32 / CRC；构造的 `SteamDepotChunk.compressedLength` 多数只是 fixture 元数据，解码断言没有验证它与输入数据长度一致。
- Steam CDN 相关现有测试覆盖候选 URL 与 redirect policy；没有找到 Mock HTTP 测试验证 Chunk body 实际字节数必须等于 Manifest `compressedLength`，也没有 found VZip 解码器拒绝已完整产生输出但仍留下未消费尾随输入的测试。
- 现有 `boundedResponse()` 逐字节增量读取响应，并在超过统一最大字节数时取消请求；这提供了硬上限，但不等价于对每个 Chunk 的 Manifest 长度做精确校验。本批没有对该逐字节收集路径作性能基准，因此不另行登记性能缺陷。
- 本批只进行了源码和现有 Smoke Test 静态审查，没有运行 CI、模拟器或 iPad 实机测试。

### 本批结论

- 本轮新增 1 项条件性 P3：Chunk CDN 响应实际长度未与 Manifest `compressedLength` 核对，且 VZip 包装层没有确认压缩输入全部消费。
- 第三十二批记录的“HTTP 2xx 但 payload 校验失败不会切换备用 CDN”仍然成立；本轮只补充新的、具体的 compressedLength 校验缺口，不重复登记候选节点回退本身。
- 第三十五批记录的 `uniqueChunks.count` 重复重建 P2、Manifest field number 上限 P3 和 Protobuf 字段数量预算缺口均继续存在，不重复计数。
- 本批仅追加审查日志；没有修改应用源码、测试、工作流、main、分支名、仓库权限或可见性。PR #2 继续保持 Draft / Open / Unmerged。


## 2026-12-25 续审批次（三十七）

### 审查基线与范围

- PR #2 HEAD（写入前）：`b6bb1506c51cccfe1d4d5868a7789680a52de579`；base/main：`f01900b5d8be74e34fc3ac2f611a430ef0d77e97`。写入前 PR 为 Draft / Open / Unmerged，GitHub 返回 mergeable=true。
- 对照最后一次应用代码测试基线 `0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9`，写入前分支领先 37 个提交、落后 0 个提交；差异仍只有审查日志，应用源码未变化。
- 本批集中复核 Manifest Payload 的 repeated file / chunk 条目数量、64 MiB section 限制与解析对象分配顺序，并对照官方 `content_manifest.proto` 及 SteamKit 元数据读取方式。仅追加本日志，不修改应用代码或测试。

### 数量预算与对象内存

- `SteamDepotManifestParser.parsePayload()` 对每个 field 1（FileMapping）直接执行 `files.append(try parseFile(...))`；`parseFile()` 对每个 field 6（ChunkData）直接执行 `chunks.append(try parseChunk(...))`。两个循环都没有最大 file count、单文件 chunk count 或总 chunk-reference count。
- 每个文件项会构造并保留 path String、contentSHA1 Data、可选 linkTarget、chunk Array 及其元素；每个 Chunk 又会保留 SHA identifier Data 和多个整数属性。序列化 payload 最大 64 MiB，但解析成 Swift 对象后的内存开销并不等于输入字节数：Array / Data / String / Set 的元素与分配元数据会增加内存占用。
- 实际下载链在 Manifest ZIP 解包输出限制 64 MiB 后，调用 parser 完整构造所有文件及 chunks；随后才调用 `validateOutputBudget()` 检查总输出大小、随后才计算所有 unique chunks 的解压字节预算。因此这两道磁盘 / 解压预算无法保护更早发生的 Manifest 解析分配。
- 本批没有实际测量极端条目数下的内存峰值，也没有设备 OOM 复现。该“字段/条目数量无预算，解析对象可放大内存”与第十九批通用 Protobuf 字段数量问题及第三十五批 Manifest reader 范围补充是同一资源预算问题；本批只补充 file / per-file chunk / total chunk-reference 三个层级和预算检查的时间顺序，不重复新增缺陷。
- 从最小合法字段结构看，64 MiB 负载在编码层可以包含大量重复 FileMapping 或 ChunkData；具体可容纳数量取决于文件名及各 varint 的编码长度。由于对象内存布局随 Swift / 构建环境变化，本批不伪造一个确定的“输入字节到 RAM 倍率”或 OOM 阈值。

### Manifest Metadata 字段核对

- 官方 `steam/content_manifest.proto` 定义的 `ContentManifestMetadata` 字段包括：`depot_id=1`、`gid_manifest=2`、`creation_time=3`、`filenames_encrypted=4`、`cb_disk_original=5`、`cb_disk_compressed=6`、`unique_chunks=7`、`crc_encrypted=8`、`crc_clear=9`。字段 5、6、7、9 均为 optional；该 schema 没有单独的 file count 或 total chunk-reference count 字段。参考：https://github.com/SteamTracking/Protobufs/blob/master/steam/content_manifest.proto 。
- 当前 `parseMetadata()` 使用字段 1、2、3、4、8；字段 5、6、7、9 按未知字段跳过。SteamKit 的 `ParseProtobufManifestMetadata()` 将 `cb_disk_original` 和 `cb_disk_compressed` 读入元数据属性，但未用它们与重新遍历 Payload 得出的总量做强制一致性校验；其 Protobuf metadata 解析也未将 `unique_chunks` 作为必需字段校验。参考：https://github.com/SteamRE/SteamKit/blob/master/SteamKit2/SteamKit2/Types/DepotManifest.cs 。
- 因上述字段在 schema 中是 optional，且参考实现也没有将其作为强制一致性门槛，本批不把“当前 parser 未消费字段 5、6、7、9”单独定为协议缺陷，也不建议把服务端声明的 optional count / size 直接当作可信安全预算。若未来读取它们用于提前拒绝，仍需对字段存在性、范围及与实际解析结果的关系作明确策略；真正可靠的硬上限仍应由客户端本地的 file / chunk 数量及字节预算提供。
- 当前 metadata parser 对 depotID、manifestID 及已消费的 uint32 字段有范围检查；本轮未发现新的数值截断问题。

### 测试覆盖核对

- `testValidManifestAndUnknownFields()` 构造两个文件条目、两个 chunk 引用（其中同一 chunk ID 去重为一个），并验证未知 field 99 跳过；没有高 file count、高 chunk-reference count 或字段数量达到预算边界的测试。
- 现有 aggregate output / decoded chunk byte tests 验证字节总预算，但这些断言发生在 Manifest 已解析、文件与 Chunk 对象已构建之后；不能替代解析阶段的数量预算。
- 没有发现 metadata optional 字段被当前代码错误地当作必需字段；也没有证据证明 Steam 协议要求 parser 必须拒绝 metadata 汇总值与 Payload 遍历结果不一致。

### 本批结论

- 本轮没有新增独立 P1 / P2 / P3 缺陷。
- 第十九批与第三十五批已记录的 Protobuf 字段数量 / Manifest 条目数量预算缺口继续成立；本轮明确其覆盖 repeated files、每文件 chunks、总 chunk references，以及磁盘 / decoded-byte 预算发生在 parser 完成之后这一时序。
- Manifest Metadata 的 `cb_disk_original`、`cb_disk_compressed`、`unique_chunks`、`crc_clear` 为 optional；本轮没有将忽略这些字段误判为协议必需校验缺陷。
- 本批只做源码、测试和上游 schema 静态对照，没有运行 CI、模拟器或 iPad 实机测试。
- 本批仅追加审查日志；没有修改应用源码、测试、工作流、main、分支名、仓库权限或可见性。PR #2 继续保持 Draft / Open / Unmerged。


## 2026-12-25 续审批次（三十八）

### 审查基线与范围

- PR #2 HEAD（写入前）：10c07b80842c0d285dc74dbd9247dc125474ef66；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / Open / Unmerged，GitHub 返回 mergeable=true。
- 对照最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，写入前分支领先 38 个提交、落后 0 个提交；差异仍只有审查日志，应用源码未变化。
- 本批只读检查 Manifest repeated file / chunk 条目的路径去重、Chunk ID 去重、跨文件共享 chunk 的验证，以及 ContentManifestPayload.FileMapping.size 的 optional/presence 语义。仅追加本日志，不修改应用代码或测试。

### 重复路径与共享 Chunk 核对

- SteamDepotFileWriter.writeAllEntries() 在写入 staging 前为普通文件路径建立 filePaths 集合；相同输出文件路径重复出现会立即拒绝。目录路径由 directoryPaths Set 去重；如果普通文件路径与显式目录路径或其隐式父目录冲突，也会在 staging / commit 前拒绝。
- 对大小写不同但在目标文件系统上可能映射到同一位置的文件名，预检 Set 不一定认为字符串相同；然而普通文件先写入独立 staging，单文件 writer 会检查 staging 目标是否已存在，最终 commit 也会再次检查目标是否出现。因此没有发现同名别名会静默覆盖前一个文件的路径；遇到文件系统级碰撞时，预期结果是任务失败并清理 staging，而不是覆盖。
- SteamDepotManifest.uniqueChunks 按 Chunk SHA identifier（Data）去重，并保留首次出现的 Chunk 描述。跨不同文件共享同一 Chunk ID 是正常去重场景；每个文件组装时仍使用其自身 Chunk descriptor，逐项核对解压长度、Adler32、offset 连续性，并在文件 SHA-1 非空时核对整文件摘要。因此，如果同一 Chunk ID 在不同文件映射中出现不同的 uncompressedLength 或 checksum，下载可能先按首个描述取得一次数据，但后续文件 staging 会因长度 / Adler32 不匹配而失败；writeAllEntries() 在全部文件 staging 完成前不会开始发布文件，不会静默写出冲突内容。
- 相同 Chunk ID 的 compressedLength 未被下载路径核对，是第三十六批已登记的独立校验缺口；本轮不重复计数。不同文件的 offset 属于文件内位置，不应被误当成 Chunk 内容身份的一部分。
- 本轮没有发现新的重复路径覆盖或跨文件共享 Chunk 静默串数据缺陷。相关测试有共享 Chunk 去重（testValidManifestAndUnknownFields() / testManifestDirectoryEntries()）和文件组装长度 / Adler32 校验（testFileAssemblyRejectsInvalidChunks()）；没有专门测试同一 Chunk ID 但不同 checksum / uncompressedLength 的多文件冲突，不过现有写入路径在 staging 时会执行相应检查。

### 新增发现

#### P3 — Manifest FileMapping.size 是 optional，但 parser 对所有条目强制要求字段显式出现

- 官方 Steam schema steam/content_manifest.proto 将 ContentManifestPayload.FileMapping.size 定义为 optional uint64 size = 2，而不是 required 字段。Proto2 的 optional 数值字段允许在线路数据中完全省略；读取未设置字段时，其默认值为数值零。官方 Proto2 语言指南明确说明：未设置 optional 字段不会序列化到 wire，并且数字字段 getter 返回默认值 0。参考：https://github.com/SteamTracking/Protobufs/blob/master/steam/content_manifest.proto 、https://protobuf.dev/programming-guides/proto2/ 。
- 当前 SteamDepotManifestParser.parseFile()（约第 701–754 行）将字段 2 保存到 size: UInt64?，之后无条件要求该值存在；字段不存在时即使该映射是合法的零字节普通文件或目录项，也会抛出解析错误。
- 零字节文件和目录本身由下游模型支持：SteamDepotFileAssembler.write() 对 file.size == 0 且没有 Chunk 的普通文件执行空文件写入；目录条目由 flags=64 单独表示，不作为普通输出文件组装。当前 parser 的强制 presence 检查发生在这些后续逻辑之前，因此会阻止这两类省略零值字段的记录进入下游。
- SteamKit 的 ParseProtobufManifestPayload() 直接将解析后的 file_mapping.size 传入 FileData，没有额外要求 size 字段必须显式存在；proto2 解析器对未设置数值字段提供零默认值。参考：https://github.com/SteamRE/SteamKit/blob/master/SteamKit2/SteamKit2/Types/DepotManifest.cs 。这是一种兼容性对照，不证明 Valve 的每一个真实 manifest 都会省略 size。
- 因而，若服务端对零值 size 采用合法的“省略默认值”编码，当前实现会拒绝整个 Manifest，即使其中仅包含一个零字节文件或目录条目。它不会导致内容被错误写出；影响是对符合 proto2 optional 语义的某些 Manifest 产生不必要的解析失败。尚未取得真实 Steam CDN manifest 样本证明服务端确实省略该字段，故定为条件性 P3。
- 建议：将未设置的 size 按协议默认值解析为 0，并依靠现有 chunk range / file size / writer 约束拒绝“非零 Chunk 却声明零大小”等矛盾；或者明确限定只有目录 / 无 Chunk 的空文件映射可以省略 size。增加 wire fixture：目录 flags=64 且没有字段 2、零字节普通文件没有字段 2 均应按 size=0 解析；同时验证有 Chunk 的条目在 size 缺失时仍被 range 检查拒绝。

### 测试覆盖核对

- testManifestDirectoryEntries() 手工构造 SteamDepotManifestFile 模型，并测试目录与普通文件写入；它没有从 Protobuf wire fixture 解析一个省略 field 2 的目录记录。
- testValidManifestAndUnknownFields() 的两个 FileMapping 都显式添加 fieldVarint(2, 4)；没有空文件 / 目录映射省略 size 字段的 Protobuf 测试。
- 已有 chunk 校验和文件写入保护没有发现新的重复 Chunk ID 覆盖问题；跨文件冲突元数据测试可以补充，但不将现有 staging 时的长度 / checksum 拒绝误报为静默数据损坏。
- 本批只进行了 Swift 源码、Smoke Test 和上游 Protobuf schema / SteamKit 参考实现静态核对，没有运行 CI、模拟器或 iPad 实机测试；没有观察到实际 Steam Manifest 因省略 size 而解析失败。

### 本批结论

- 新增 1 项条件性 P3：Manifest parser 将 optional FileMapping.size 当作必须显式出现，可能拒绝省略零值的空文件 / 目录映射。
- 未发现重复普通文件路径会静默覆盖、也未发现跨文件共享 Chunk ID 会在当前 staging 流程下静默写出不一致内容。
- 第三十二批 CDN 2xx 内容校验回退、第三十五批 uniqueChunks.count 重复重建、第三十六批 compressedLength 校验以及第十九 / 三十五 / 三十七批 Protobuf 数量预算问题仍按既有条目跟踪，不重复计数。
- 本批仅追加审查日志；没有修改应用源码、测试、工作流、main、分支名、仓库权限或可见性。PR #2 继续保持 Draft / Open / Unmerged。


## 2026-12-25 续审批次（三十九）

### 审查基线与范围

- PR #2 HEAD（写入前）：6a94f5ff44c771c15b0e7bcff7eb9e09ddc9caed；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 仍为 Draft / Open / Unmerged，分支 HEAD 与 PR HEAD 一致。
- 对照最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 39 个提交、落后 0 个提交；差异仍只有本审查日志，未见应用源码、测试或工作流差异。
- 本轮只读检查 Steam Manifest 文件名加密 / 解密、解密后路径规范化与安全校验、文件名 SHA 字段（sha_filename）的用途及相关测试。仅在本日志追加审查记录。

### 文件名解密与路径处理

- SteamDepotManifest.decryptingFilenames() 对每个文件的 filename 执行解密；若 linktarget 非空，也执行相同解密。活动调用指向文件顶层的 SteamDepotFilenameCryptor。它要求 32-byte depot key，限制加密和明文长度；去除 Base64 中的空白后执行标准 Base64 解码，验证 AES block framing，再由首个 16-byte 区块解出 IV，并用 AES-256-CBC / PKCS#7 解密后续区块。明文必须是非空 UTF-8，且不能含内嵌 NUL。
- 该解密结构与 SteamKit 的 DepotManifest.DecryptFilenames / TryDecryptName 实现一致：Base64 解码、首块 AES-ECB 解出 IV、剩余数据 AES-CBC + PKCS#7。SteamKit 对结尾 NUL 只删除一个；项目顶层实现会删除所有连续尾部零字节。当前没有真实 Manifest 样本证明 Steam 会提供多个尾部 NUL，也没有发现该差异能绕过路径安全校验或覆盖既有文件；本轮将它记为实现差异，不定为缺陷。参考：https://github.com/SteamRE/SteamKit/blob/master/SteamKit2/SteamKit2/Types/DepotManifest.cs 。
- 解密后的文件路径先统一将反斜杠转换为斜杠，再调用 safeRelativePath()。该函数拒绝空路径、绝对路径、控制字符、空路径分量、"." / ".." 分量及首个分量中的冒号；文件写入器还会再次调用 safeRelativePath()。当前写入流程拒绝 symbolic-link 条目，不跟随解密后的 linktarget 创建链接。
- 源文件中另有一个嵌套在 SteamDepotChunkProcessor 内、同名但行为略有区别的 SteamDepotFilenameCryptor。当前 decryptingFilenames() 使用的是顶层类型；未发现下载调用引用该嵌套类型。它属于冗余实现 / 可维护性清理项，不构成本轮可确认的运行缺陷。

### sha_filename 字段语义

- Steam 官方 ContentManifestPayload.FileMapping 将字段 4 sha_filename 定义为 optional bytes；字段 5 sha_content 也是 optional bytes。当前 parser 读取字段 5 作为 contentSHA1 并在文件内容组装时验证 SHA-1；字段 4 未单独解析，落入未知字段 skip 分支。Schema：https://github.com/SteamTracking/Protobufs/blob/master/steam/content_manifest.proto 。
- SteamKit 将 sha_filename 存入 FileData.FileNameHash，并在明文文件名序列化时按反斜杠分隔符及小写文件名计算 SHA-1；其 ParseProtobufManifestPayload() 直接把字段赋给 FileNameHash，没有在解析 / 解密流程中强制重新计算并比较该值。参考：https://github.com/SteamRE/SteamKit/blob/master/SteamKit2/SteamKit2/Types/DepotManifest.cs 。
- 因而，sha_filename 是文件名 SHA-1 元数据，但当前找到的协议 schema 与 SteamKit 参考路径不足以证明下载器必须用它验证解密后的路径。该字段为 optional，且项目下载 / 写入不依赖 FileNameHash；不能仅因当前忽略字段 4 就认定存在文件名完整性漏洞。本轮不将其登记为缺陷。
- 字段 5 sha_content 的用途与字段 4 不同：项目将其作为文件内容 SHA-1，在组装文件时校验；本轮未发现该验证路径出现新的绕过。

### 测试覆盖与本批结论

- testEncryptedManifestFilenameDecryption() 覆盖已知加密路径解密、带 key / 不带 key 的处理以及明显非法 Base64；没有专门覆盖加密 linktarget、多重尾部 NUL 或 sha_filename 与明文路径不匹配的 fixture。
- 结合实际调用路径、safeRelativePath()、写入器的二次路径检查及 SteamKit 对照，本轮没有发现新增且可确认的 P1 / P2 / P3 功能或安全缺陷。sha_filename 不校验不作为缺陷；尾部零字节处理差异和未使用的嵌套重复 helper 保留为非阻断清理观察。
- 本批只进行了 Swift 源码、现有测试和上游 schema / SteamKit 参考实现的静态核对，没有运行 CI、模拟器或 iPad 实机测试，也没有取得新的 Steam CDN Manifest 实样。
- 本批仅追加审查日志；没有修改应用源码、测试、工作流、main、分支名、仓库权限或可见性。PR #2 继续保持 Draft / Open / Unmerged。


## 2026-12-25 续审批次（四十）

### 审查基线与范围

- PR #2 HEAD（写入前）：fb295ece2e535afa67073779eb6a96a4a4ece5fe；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / Open / Unmerged，分支 HEAD 与 PR HEAD 一致。
- 对照最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 40 个提交、落后 0 个提交；差异仅为审查日志，应用源码、测试和工作流未发生变化。
- 本批只读检查 Steam Manifest 文件类型标志位、普通文件 / 目录 / 符号链接分类、目录层级写入与历史删除，并核对对应测试和既有审查记录。仅追加本日志。

### 新增发现

#### P3 — EDepotFileFlag.Executable 未被保留，下载文件及导出 ZIP 会丢失执行权限

- Steam 的 EDepotFileFlag 定义包含 Executable = 32、Directory = 64、Symlink = 512 等独立 bit。参考：https://docs.rs/steam-enums/latest/steam_enums/edepotfileflag/enum.EDepotFileFlag.html 。ValvePython 的 DepotFile 也将 is_executable 定义为检查 Executable bit。参考：https://github.com/ValvePython/steam/blob/master/steam/core/manifest.py 。
- 当前 SteamDepotManifestFile 只根据 flags 的 64 与 512 判定 Directory / Symlink；isRegularFile 对其余条目一律返回 true。Manifest parser 会保存完整 flags，但 SteamDepotFileAssembler.write() 通过 FileManager.createFile(atPath:contents:) 创建 staging 文件，没有读取 Executable bit，也没有对输出文件设置 POSIX permissions。
- 后续 DownloadArchiveExporter 同样没有保留执行属性：ZIP central directory 的 version-made-by 固定写为 20（DOS host），external attributes 字段固定写为 0；源文件结构也没有携带 manifest flags / 文件权限。因此，即使下载文件本身在文件系统上有执行位，导出 ZIP 也不会编码对应 Unix mode；当前代码路径中下载阶段本身同样没有设置。
- 这不是所有 Workshop 条目都会触发的问题，只影响 Manifest 将某普通文件标记为 Executable 的场景；尤其当用户将导出的 ZIP 解压到 Linux / macOS 并需要执行其中的工具 / 脚本时，会出现字节完整但无法按预期执行的兼容性问题。SteamRE/DepotDownloader 曾有相同类型的缺陷报告：SteamCMD 保留可执行位，而下载器输出的 shell 文件没有执行权限。该 issue 描述的是另一项目的复现，不代表本项目已实测；参考：https://github.com/SteamRE/DepotDownloader/issues/448 。
- 定级条件性 P3：本应用运行于 iOS，通常不会在设备内执行这些下载文件；但它支持将内容导出为 ZIP，且目标是保留通用 Steam Workshop 内容。若内容包含应保留的 Executable 文件，当前下载 / 导出链路丢失该元数据。
- 建议：在模型中显式提供 isExecutable；落盘时按平台设置适当的 POSIX execute bit（不要无条件扩大其他读写权限）；ZIP exporter 为可执行文件写入正确的 Unix host / external attributes。新增 fixture：flags=32 的文件写入后核对 execute bit；导出 ZIP 后检查 central-directory mode 并用标准解压器确认执行属性可恢复。不要执行 InstallScript 文件；该标志对应 Steam 安装流程语义，不属于普通下载器应自动运行的操作。

#### P3 — Manifest 声明的孤立空目录不会随下载历史删除，可能留下整个任务目录

- SteamDepotFileWriter.writeAllEntries() 会把所有显式 Directory 条目放入 directoryPaths，并从普通文件及显式目录路径计算 requiredDirectories；即使某个显式目录不包含任何普通文件，也会在提交阶段被创建。
- 但 writeAllEntries() 的返回值 published 只记录成功发布的普通文件 URL，不包含显式目录 URL。SteamContentDirectoryClient.downloadAndSaveDepot() 仅将该数组作为 savedURLs 返回；DownloadHistoryStore.add() 又只根据这些 fileURLs 建立 relativePaths，没有记录 Manifest 的显式目录清单。
- 删除历史时，finishPendingDeletion() 逐个删除已跟踪的 relativePaths，再调用 removeEmptyDownloadDirectories(for: relativePaths:)。该函数只把每个已跟踪文件的父目录加入待清理集合，不会扫描或识别同一任务目录内与任何文件路径无关的 Manifest 空目录。
- 因此，若 Manifest 同时包含普通文件和一个独立空目录（例如 task/Assets/Empty，但没有任何文件位于 Assets/Empty），下载时该目录会被创建；删除历史时它不在任何文件路径的父目录链上，不会被 rmdir。任务根目录因仍包含该空目录而无法删除，导致已删除任务留下空目录 / 孤立任务文件夹。清理逻辑以 rmdir 拒绝非空目录是正确的数据保护策略；问题在于历史记录未保存本次创建的目录信息，而非应改为递归删除。
- 现有 testManifestDirectoryEntries() 仅覆盖包含普通文件的目录（BaseLib/manifest.json）；已有历史删除测试覆盖 tracked file 的父目录清理，但未覆盖一个与所有普通文件无关的显式空目录。先前目录清理审查也没有确认这一 Manifest 条目 → 历史删除的完整生命周期问题。
- 建议：让 Depot writer 返回本次成功创建的目录清单，并将其安全地关联到对应历史记录 / 删除 journal；删除时只对该任务本次拥有且仍为真实目录的路径按最深优先执行非递归 rmdir，遇到非空目录仍保留。增加回归测试：一个普通文件 + 一个独立空目录，删除历史后确认任务目录及空目录清理；另放置一个非跟踪文件，确认它与所在目录不被误删。

### 未发现问题 / 既有项目边界

- Directory bit（64）与 Symlink bit（512）的分类顺序安全：symlink flag 或非空 linktarget 会先使 isSymbolicLink 为 true，writeAllEntries() 随后直接拒绝，不会把符号链接按普通文件写出；目录与普通文件的精确路径冲突、重复普通文件路径、隐式父目录冲突已由现有预检处理。本轮未发现新的路径穿越或目录覆写问题。
- ReadOnly、Hidden、UserConfig、VersionedUserConfig、CustomExecutable、InstallScript 等标志也不会改变当前下载文件的字节组装。对通用下载器而言，不自动应用 Steam 客户端的安装 / 用户配置行为可以是合理边界；尤其不应执行 Manifest 中的 InstallScript。本轮仅将可执行权限丢失登记为条件性兼容问题，没有把不执行 InstallScript 误报为缺陷。
- 本批只进行了 Swift 源码、现有测试与上游 flag / 类似项目行为的静态核对，没有运行 CI、模拟器或 iPad 实机测试，也没有构造真实 Steam Manifest 进行设备复现。
- 本批仅追加审查日志；没有修改应用源码、测试、工作流、main、分支名、仓库权限或可见性。PR #2 继续保持 Draft / Open / Unmerged。


## 2026-12-25 续审批次（四十一）

### 审查基线与范围

- PR #2 HEAD（写入前）：0a9c996372292ef04eba071a03840cf6fb71c276；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / Open / Unmerged，分支 HEAD 与 PR HEAD 一致。
- 对照最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 41 个提交、落后 0 个提交；差异仅为审查日志，应用源码、测试和工作流未发生变化。
- 本批只读检查 Steam Depot Chunk 的 AES-256-CBC 解密顺序、编码识别、Depot Key 存在时的明文 / 密文分流，以及 Steam / Supply Station 两条实际数据源调用链。重点与既有压缩长度、Adler32、LZMA 输入消耗及 CDN 2xx 内容校验问题区分。仅追加本日志。

### 新增发现

#### P3 — Depot Key 存在时，Chunk 密文长度若恰好等于未压缩长度，会被提前误判为 raw 并跳过解密

- Valve Steamworks 官方 SteamPipe 文档说明：内容在下载前一直处于加密状态；SteamPipe 将文件拆分成约 1 MB 的 Chunk，每个 Chunk 在上传到内容分发系统前被压缩并加密，客户端下载时才解密和展开。参考：https://partner.steamgames.com/doc/sdk/uploading （“Introduction to the SteamPipe Content System”与“Game Content Structure - Best Practices”）。
- SteamDB 对 Steam 下载流程的技术说明同样描述每个 Chunk 先用 LZMA 压缩，再用 depot 的 AES-256 key 加密。参考：https://steamdb.info/blog/steam-download-system/ 。
- SteamKit 的 DepotChunk.Process() 对有 depotKey 的输入先解开头 16-byte encrypted IV，再以该 IV 执行 AES-256-CBC / PKCS#7 解密，之后才识别 VSZa / VZa / ZIP 格式并解压；不会先以输入长度等于未压缩长度为由把网络响应当作明文。参考：https://github.com/SteamRE/SteamKit/blob/master/SteamKit2/SteamKit2/Steam/CDN/DepotChunk.cs 。
- 当前项目 SteamDepotChunkProcessor.decrypt() 在 AES framing 前调用 detectEncoding(encryptedChunk, expectedLength)。detectEncoding() 若发现 data.count == expectedLength 就返回 .raw；decrypt() 随即原样返回，不再调用 decryptAES256CBCWithEncryptedIV()。外层 decode() 之后只会看到字节数正确，再计算 Adler32。
- AES-CBC 的 Steam framing 包含 16-byte encrypted IV，以及带 PKCS#7 padding 的 CBC ciphertext。完整传输长度为 16 + 16 × (floor(clearCompressedPayloadLength / 16) + 1)，因此长度必然按 16-byte 对齐；当压缩后数据长度落在与某个未压缩长度对应的填充区间时，密文总长度可能恰好等于 Manifest 的 uncompressedLength。对这种合法密文，当前代码会把密文当作 raw；长度检查通过，但 Adler32 是针对解密后原始数据计算的，通常会不匹配，从而使有效 Chunk 下载失败。该问题是条件触发的解码拒绝，不是已证实的静默内容损坏；本轮没有取得触发此长度关系的真实 Steam CDN 样本。
- Steam 与 Supply Station 调用链均将资源端点返回的 Chunk 字节原样交给共享 decoder：Steam downloadChunkPayload() 的返回数据传给 persistDepotPayload()；Supply Station fetchChunk() 调用 fetchBytes() / requestBytes()，成功时直接返回 HTTP response data，没有在本地先解密，再由 SteamDepotResourceSource 携带 32-byte depotKey 调用同一 persistDepotPayload()。因此现有 Supply Station source 也没有在传给 decoder 前把这些字节转换成已解密的 raw chunk。
- 现有 testRawChunkDecodeAndChecksum() 不仅测试无 key 的 raw 数据，还使用全零 32-byte key 断言 15-byte raw 数据在 key 存在时也必须原样接受。这个 fixture 证明了代码当前的明文优先分支，但不代表 SteamPipe 线上传输格式；测试没有覆盖有效 AES 密文的 wire length 恰好等于 expected uncompressedLength 的情形。此前 Round 39 仅记录该测试与 raw 解码行为，没有将其与 SteamPipe “所有内容下载前保持加密”的协议约束对照，本轮属于新发现。
- 定级条件性 P3：仅当合法加密 Chunk 的传输字节数恰好等于其未压缩长度时触发；触发后该 Chunk 的解码会失败，当前没有对应真实 CDN 样本，故保留条件性定级。
- 建议：当 Depot Key 存在时，SteamPipe 密文路径应先按协议验证 AES framing 并解密，再对解密后的内容识别 VZip / VZstd / ZIP 等格式；若确需支持某个明确返回已解密内容的外部来源，应在 resource source 中用显式传输模式表达，不要用密文长度或 magic 字节碰撞来猜测加密状态。将现有“有 key 时接受 raw”的测试改为明确的已解密来源模式测试，并新增一个 AES 加密 fixture，使 wire payload 长度等于 Manifest uncompressedLength，确认其仍先解密、再通过长度与 Adler32 检查。

### 未发现问题 / 既有项目边界

- 本轮确认 CBC 实现的基本结构与 SteamKit 对照一致：首个 16-byte 块使用 AES-256-ECB 解出 IV，后续数据使用 AES-256-CBC / PKCS#7；这不是 AES-GCM 协议。本轮没有发现新的 key 长度、IV 派生或 CBC padding 错误。
- 本轮不重复登记 Round 36 的 compressedLength 未核对、VZip LZMA wrapper 未确认完整消费输入、Round 32 的 HTTP 2xx 损坏内容不触发 CDN host fallback；本问题发生在解码器的解密前格式识别阶段，根因与它们不同。
- 本批只进行了 Swift 源码、现有测试、SteamKit 实现与 Valve Steamworks 文档的静态对照，没有运行 CI、模拟器或 iPad 实机测试，也没有使用真实 CDN Chunk 进行长度碰撞复现。
- 本批仅追加审查日志；没有修改应用源码、测试、工作流、main、分支名、仓库权限或可见性。PR #2 继续保持 Draft / Open / Unmerged。


## 2026-12-25 续审批次（四十二）

### 审查基线与范围

- PR #2 HEAD（写入前）：082fd7907b6c67a58cbdad48994e682d7a71b5ae；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / Open / Unmerged，分支 HEAD 与 PR HEAD 一致。
- 对照最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 42 个提交、落后 0 个提交；当前差异仅为审查日志。
- 本轮只读检查任务取消刚开始时的 Steam Workshop 详情解析链：DownloadTaskExecutor 到 SteamAnonymousDownloadTaskHandler、SteamWorkshopClient.fetchDetails()、CM 请求 / Web API fallback、boundedResponse() 与重试等待，以及 Supply Station handler 的入口取消检查。重点确认取消是否会被错误吞掉并继续请求、写文件或写入成功历史。此前已检查的队列取消、Depot Chunk 中断、writer rollback 与 QR 登录重试问题不在本轮重复登记。仅允许追加本日志。

### 取消边界核验：未发现新增问题

- ContentView.executeQueuedTask() 将正在执行的传输任务保存为 activeTransferTask，UI 取消按钮取消该 Task；执行结果按 CancellationError、Task.isCancelled 或 URLError.cancelled 识别取消状态。队列 worker 等待当前传输收尾后再处理后续 queued 项目。
- SteamAnonymousDownloadTaskHandler.execute() 在详情查询前检查任务类型和记录身份；SteamWorkshopClient.fetchDetails() 先请求 Steam CM 的 PublishedFileDetails。CM 请求由 performServiceMethod() 的 cancellation handler 管理，取消时关闭对应 WebSocket 和 URLSession；CM 请求失败时，fetchDetails() 先捕获 CancellationError，再检查 Task.isCancelled，避免把取消误当普通 CM 故障并进入 Web API fallback。
- Steam Web API fallback 使用 responseWithRetry()；底层 boundedResponse() 调用 URLSession 异步 bytes(for:)。遇到可重试网络错误时，重试等待使用 Task.sleep；取消等待会抛出 CancellationError，不会正常推进下一次 retry。取消型 URLError 也不在 retryable 集合中，因此不作为普通网络错误重试。
- SteamAnonymousDownloadTaskHandler 在 fetchDetails() 返回后立即执行 Task.checkCancellation()，之后才会解析 direct / SteamPipe 方式并创建输出目录；取消发生在详情等待阶段时，不会继续走后续输出目录创建与文件写入。
- SupplyStationDownloadTaskHandler 的 execute() 在入口和关键异步步骤后执行 Task.checkCancellation()；UGC 路径在建立资源源后再次检查取消，随后才预留输出目录并进入共享 Depot 下载器。直接下载入口由 DownloadManager.download() 自身在开始阶段检查取消，并使用 URLSession task cancellation handler。
- 本轮没有发现 Steam 详情请求在取消后继续转入 Web API、取消错误被误分类为普通失败、取消发生在详情查询阶段仍创建下载目录，或由该阶段继续写入成功历史的新路径。
- 已登记的 QR 登录重试 Task 未随 sheet dismiss 取消（早期 P2）属于另一独立认证界面问题；本轮未检查其修复状态，也不重复登记。此前已登记的 Steam / Supply Station 下载取消、writer 回滚和跨状态存储边界同样不重复计数。
- 本轮为源码静态审查，没有运行 CI、模拟器或 iPad 实机测试，也没有执行真实 Steam CM / Web API 网络取消试验。

### 本批结论

- 本轮新增缺陷：0 项。
- 仅追加本审查记录；未修改应用源码、测试、工作流、main、PR 状态、分支名、仓库权限或可见性。PR #2 继续保持 Draft / Open / Unmerged。

## 2026-12-25 续审批次（四十三）

### 审查基线与范围

- PR #2 HEAD（写入前）：29f9753f5e5088569a3fcb10171d3be72dd9931b；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / Open / Unmerged，分支 HEAD 与 PR HEAD 一致。
- 对照最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 43 个提交、落后 0 个提交；当前差异仅为审查日志。
- 本轮只读检查 Steam CM 的服务请求 EResult 传播：Manifest Request Code、CDN AuthToken、Depot Decryption Key，以及使用缓存测量 CM endpoint 的 Workshop metadata fast path。重点核对 EResult.TryAnotherCM（48）是否触发候选节点切换；不把明确 AccessDenied 当作可重试错误。仅追加本日志。

### 新增发现

#### P3 — Steam 内容服务请求收到 EResult.TryAnotherCM（48）时，多个 CM 入口仍把它作为终止错误

- Valve 官方 EResult 文档将 k_EResultTryAnotherCM 定义为 48，含义为当前 CM 无法为该请求提供服务，客户端应尝试另一个 CM。参考：https://partner.steamgames.com/doc/api/steam_api?l=english#EResult 。本问题只针对 48，不将 AccessDenied（15）或其他服务级错误泛化为可重试。
- 通用 CM 服务响应接收器 receiveServiceResponse() 在响应头的 resultCode 非 1 时统一抛出 .serviceMethodRejected(methodName, resultCode, message)。requestManifestRequestCode() 与 requestCDNAuthToken() 都通过标准 performServiceMethod() 调用该接收器；标准候选循环在 .serviceMethodRejected 分支直接抛错，不区分结果码 48，因此当前节点返回 TryAnotherCM 后不会试下一个 CM。Manifest Request Code 的上层下载流程随后只可能尝试现有无 request-code 的 CDN fallback；CDN AuthToken 路径则将该错误直接交回 Chunk 请求流程。
- Depot Key 使用独立的 ClientGetDepotDecryptionKey 响应格式。官方 Protobuf schema 将 CMsgClientGetDepotDecryptionKeyResponse.eresult 定义为 optional int32 field 1（default 2）；当前 requestDepotDecryptionKey() 把任何非 1 的值都转换为 .depotKeyRejected(result)，并在候选循环的 .depotKeyRejected 分支直接抛出。因此若某个 CM 返回 EResult 48，即使目录中还有其他候选，也不会尝试下一节点。Schema：https://github.com/SteamTracking/Protobufs/blob/b0fca8fcaa149fefd36969c0437227f67edb00ad/steam/steammessages_clientserver_2.proto#L112-L121；项目代码位于 SteamCMAnonymousClient.swift 的 requestDepotDecryptionKey() 与 catch 分支。
- 另一个受影响入口是 performWorkshopMetadataServiceMethod() 的缓存 endpoint 快速路径。对尚在有效期内的 measured endpoint（最大年龄 180 秒），若服务响应为 .serviceMethodRejected，当前代码将错误直接向上抛出，而不是清除该 affinity 并回到目录候选竞争流程。该路径被 PublishedFile.QueryFiles#1 与 PublishedFile.GetDetails#1 使用；冷启动候选竞争路径本身会把单个候选错误收集为失败并等待其他候选，因此本问题限定于缓存 endpoint 快速路径。
- 影响是条件性的：只有某个 CM 对上述请求实际返回 EResult 48 时才触发；当前会让本来应尝试其他 CM 的操作提前失败。对于缓存 endpoint 路径，失败还不会清除 affinity，因此在其原有 180 秒有效期内，后续 Workshop metadata 请求可能继续命中同一端点并重复失败。当前没有取得 Steam 真实返回上述接口 EResult 48 的样本，不声称线上已发生。
- 该问题与 Round 24 的 PICS ProductInfo service response 错误分类、Round 28 的 LogOnResponse 错误分类发生在不同请求阶段；本批新增的是 Manifest Request Code、CDN AuthToken、Depot Key 与已缓存 metadata endpoint 的服务响应入口。Round 19 / 33 记录的 CM directory unavailable / Depot Key directory fallback 问题发生在获取候选目录阶段，不等同于已连接候选端点返回 EResult 48。
- 现有 testManifestAccessDeniedMessage() 只验证 Manifest Request Code 的 EResult 15 分类和文案；testSteamDepotKeyRequestPacket() 只验证出站请求包字段。没有发现对 requestManifestRequestCode()、requestCDNAuthToken() 或 requestDepotDecryptionKey() 的入站 EResult 48 响应以及跨候选切换做确定性 mock-CM 回归覆盖；也没有覆盖缓存 endpoint 收到 48 后清除 affinity 并重新选节点的测试。
- 建议：将 EResult 48 从通用 .serviceMethodRejected / .depotKeyRejected 中识别为当前 endpoint 的可切换失败，在既有候选数量和请求 deadline 内尝试下一个 CM；缓存 endpoint 返回 48 时清除匹配 affinity 并走候选选择。AccessDenied（15）及其他明确授权拒绝必须继续终止，不得靠换节点规避 Steam 授权。增加 mock-CM 测试：首节点返回 48、下一节点成功；首节点返回 15 时不得请求下一节点；缓存 endpoint 返回 48 后应清除 affinity 并重新竞争。

### 未发现问题 / 既有项目边界

- 本轮没有将 EResult.ServiceUnavailable（20）扩展为新的发现；它与 48 的协议含义不同，本批只登记语义明确要求尝试其他 CM 的 48。
- downloadAndSaveDepot() 后续把 Depot Key 请求的非取消错误降级为 depotKey = nil 的既有错误保留问题，早期 P2 已登记；本批不重复登记该宽泛 catch，只记录其底层 Key 请求若收到 48 也未尝试下一 CM。
- 本批仅进行了 Swift 源码、Protobuf schema、现有测试与 Valve EResult 文档的静态对照，没有运行 CI、模拟器或 iPad 实机测试，也没有进行真实 Steam CM EResult 48 注入测试。
- 本批仅追加审查日志；没有修改应用源码、测试、工作流、main、分支名、仓库权限或可见性。PR #2 继续保持 Draft / Open / Unmerged。
## 2026-12-25 续审批次（四十四）

### 审查基线与范围

- PR #2 HEAD（写入前）：d012bf8004f76ca7e54eb1ad26314ffc6cc89dac；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / Open / Unmerged，分支 HEAD 与 PR HEAD 一致。
- 对照最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 44 个提交、落后 0 个提交；当前差异仅为审查日志。
- 本轮只读复核 SteamWorkshopClient.fetchDetails() 的 CM 详情结果分类与 Steam Web API fallback；并追查 PublishedFileDetails.consumer_appid 在详情解析到 SteamPipe 下载执行器之间的含义与使用。只允许追加本日志。

### 复核结论

- `fetchDetails()` 的 CM 路径要求响应 PublishedFileID 与请求一致、result=1、visibility=0、banned 不为 true，并要求至少存在有效 fileURL 或可组合的 hcontentFile + consumerAppID。CM 返回 itemUnavailable、非公开 / banned 状态（以 malformedProtobuf 表示）、缺失必要字段或其他协议 / 网络错误时，均会进入 Web API fallback；取消异常单独抛出，Task 已取消时也不会继续 fallback。
- Web API fallback 自己再次检查 result==1、visibility==0、banned==0，才构造详情对象。因此，仅从 CM 失败后会请求 Web API，不能推出绕过了 Steam 的公开性检查；API fallback 必须自行给出符合公开条件的响应。CM 与 API 结果不一致时，现有代码确实由后一个 API 响应决定是否继续，但本轮没有证据证明 Steam 两个端点之间存在可利用的状态不一致，也没有观察到实际私有条目因此被接受。
- CM 的 visibility 是 optional 字段；当前实现缺失时按信息不完整处理并走 API fallback，而不是把缺失值默认当作公开。API fallback 对 visibility / banned 采取明确检查。本轮未发现缺失 visibility 会直接绕过公开性校验的新路径。
- Steam 官方 ISteamRemoteStorage 文档对 PublishedFileDetails 中的 m_nConsumerAppID 给出的定义是“将消费该内容的 App ID”。因此 SteamPipe handler 使用返回的 consumerAppID 查询 AppInfo / Workshop depot，并据此发起下载，本身符合该字段语义；consumerAppID 与用户进入 Workshop 浏览时使用的 AppID 不同，单凭这一差异不足以认定跨应用串线。参考：https://partner.steamgames.com/doc/api/ISteamRemoteStorage?l=english ，RemoteStorageGetPublishedFileDetailsResult_t 字段说明。项目执行器还记录 appIDMatchesConsumer 诊断信息，但该布尔值不是拒绝条件。
- 本轮没有发现可独立确认的新错误分类缺陷。既有 Round 5 P3（Web API fallback 未核验响应 publishedfileid 与请求 ID 一致）仍然存在；这是 fallback 响应身份绑定问题，本轮不重复登记。CM details parser 对重复 PublishedFileID 的处理、consumer_appid 超范围 UInt32 截断，以及其他历史字段边界仍按既有条目跟踪。

### 测试与执行边界

- 已静态检查 fetchDetails() CM 与 API 两条分支、SteamCMPublishedFileDetailsParser、SteamCM GetDetails 请求使用的 PublishedFileID，以及 SteamAnonymousDownloadTaskHandler 中 consumerAppID 的下游用途；并对照 Steam 官方 API 字段说明和既有审查日志。
- 本批没有运行 CI、模拟器或 iPad 实机测试；没有注入 CM / Web API 不一致响应，也没有真实私有条目的交叉端点测试。结论仅限静态路径与协议字段语义，不声称实测过服务端状态不一致。
- 本批仅追加审查日志；没有修改应用源码、测试、工作流、main、分支名、仓库权限或可见性。PR #2 继续保持 Draft / Open / Unmerged。
## 2026-12-25 续审批次（四十五）

### 审查基线与范围

- PR #2 HEAD（写入前）：338358140b2ada2556d62d43f3e16a6a791a57f5；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / Open / Unmerged，分支 HEAD 与 PR HEAD 一致。
- 对照最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 45 个提交、落后 0 个提交；当前差异仅为审查日志。
- 本轮只读复核 Workshop 详情中的 appID / consumerAppID、作者快照、游戏分支兼容数据、版本候选、持久化下载任务以及 SteamPipe 执行时的 depot / manifest 身份验证。

### 新增发现

#### P3 — Steam Workshop 作者快照查询使用浏览 AppID，而分支范围按 consumerAppID 解析，应用上下文不一致

- `ContentView.resolveSteamWorkshopVersions(for:)` 同时取得 `appID = UInt32(item.appID)` 与 `consumerAppID = item.consumerAppID`。随后 `requestWorkshopAuthorSnapshots(appID:publishedFileID:)` 使用 `appID` 请求 PublishedFile.GetItemInfo；但 `requestWorkshopDepotMetadata(appID:)` 使用 `consumerAppID` 读取该游戏的分支列表。两组数据最终被同时传给 `SteamWorkshopManifestResolver.resolve(itemInfo:changeHistory:appBranches:currentManifestID:)`，由同一个 resolver 比较作者快照的 game_branch_min/max 与分支记录名称。
- Steam 官方 ISteamUGC 文档将 nConsumerAppId 定义为“将使用该 Workshop item 的 App ID”；官方 Workshop Item Versioning 文档说明，作者快照兼容范围对应游戏自己的 Steam beta branches。因此用于解释这些 game_branch_min/max 的分支列表，必须与该 item 的 consumer app 上下文一致。参考：https://partner.steamgames.com/doc/api/ISteamUGC?language=english （CreateItem / StartItemUpdate 的 nConsumerAppId 说明）；https://partner.steamgames.com/doc/features/workshop/itemversioning （版本兼容范围对应游戏 beta branches）。
- 同一仓库的实时 STS2 版本诊断流程 `runLiveSTS2Workshop...` 在读取 PublishedFileDetails 的 consumer_app_id 后，调用 `requestWorkshopAuthorSnapshots(appID: consumerAppID, ...)`，随后也用同一 consumerAppID 查询 AppInfo / beta branches。正式 UI 的 resolver 路径却传入 `item.appID`，与该诊断流程不一致。
- 当 `item.appID != item.consumerAppID` 时，当前正式流程会把请求上下文为浏览 AppID 的作者快照，与消费应用的分支列表混合解析。若 GetItemInfo 的 appid 上下文影响返回的游戏版本信息，可能造成作者快照范围被错误匹配到另一款应用的分支，进而错误地显示或过滤版本候选。若两个 ID 相同（现有 STS2 fixtures 的情形），此问题不触发。当前没有真实跨 AppID 样本证明 Steam 服务端对该接口实际返回何种差异，因此保留条件性 P3，不声称已观察到错误候选。
- Smoke Test `testSteamCMPublishedFileVersionProtocol()` 构造单一 AppID=2868840 的请求，并用同一组游戏分支验证 resolver；未覆盖 browse/request AppID 与 consumerAppID 不同的案例。实时诊断代码使用 consumerAppID，不能替代对正式 UI resolver 调用参数的回归测试。
- 建议：正式版本解析应以 `consumerAppID` 作为作者快照请求 AppID，并确保作者快照与 AppInfo branch list 在同一个 consumer-app 上下文中解析；若 item 缺少可信 consumerAppID，应明确降级到 change-history / current-manifest 路径，不要混用浏览 AppID 和消费应用分支。补充 `item.appID != consumerAppID` 的 mock fixture，断言 GetItemInfo 请求字段和 AppInfo 请求使用相同 consumerAppID，且候选版本只按该应用的分支匹配。

### 其他身份绑定复核

- 版本候选仍保留作者快照 / 保存历史中的 Workshop 内容 Manifest ID；resolver 注释明确区分 Mod 内容 Manifest ID 与游戏自身 Depot manifest。`game_branch_min/max` 作为兼容性上下文，不被转换成 Manifest ID。本轮没有发现将游戏 App Depot manifest 直接作为 Mod Manifest 的新路径。
- 选择的 Steam branch 与 Manifest ID 会写入下载任务记录。执行器会重新查询同一 source / AppID / PublishedFileID 的详情，再使用最新 consumerAppID 解析 Workshop Depot；下载后的 Depot Manifest parser 还会要求响应中的 depotID 与 manifestID 同时匹配本次请求。该验证能阻止不匹配 depot / manifest 的 payload 被当成成功结果。本轮未登记关于这条执行校验的新缺陷；跨时间元数据变化可能导致请求失败的情况没有实测。
- Round 5 的 Web API fallback PublishedFileID 校验、Round 19 / 33 AppID-as-depot fallback 等既有条目不重复登记。

### 测试与执行边界

- 已静态检查 ContentView 版本解析与任务入队、SteamCMAnonymousClient 作者快照请求、SteamWorkshopManifestResolver、DownloadTaskStore 任务验证、SteamAnonymousDownloadTaskHandler 执行、SteamAppInfoParser 的 Workshop Depot 映射，以及 SteamDepotManifest 的下载后身份校验。
- 本批没有运行 CI、模拟器或 iPad 实机测试；没有 mock Steam CM 验证跨 AppID 的 GetItemInfo 返回差异，也没有声称在线上已观察到候选错配。
- 本批仅追加审查日志；没有修改应用源码、测试、工作流、main、分支名、仓库权限或可见性。PR #2 继续保持 Draft / Open / Unmerged。
## 2026-12-25 续审批次（四十六）

### 审查基线与范围

- PR #2 HEAD（写入前）：5927aa128cde3a5b2ae25d6fd7a130cfdc00f19a；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / Open / Unmerged，分支 HEAD 与 PR HEAD 一致。
- 对照最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 46 个提交、落后 0 个提交；当前差异仅为审查日志。
- 本轮沿 PICS AppInfo 到 SteamPipe 请求链，核对 consumer AppID、AppInfo workshopdepot、实际 DepotID、Manifest Request Code、Depot Key、CDN AuthToken、CDN manifest URL 和下载后 Manifest 身份校验。

### 复核结论

- PICS `requestWorkshopDepotMetadata(appID:)` 对当前请求 AppID 读取 AppInfo，并通过 `SteamPICSPayloadParser.productInfo(responseBodies:requestedAppID:)` 过滤目标 AppID；合法 AppInfo 中 `depots.workshopdepot` 被解析为可选 UInt32。零值 / 缺失保留为 nil；非标量、非数字、越界值与冲突重复 Key 会被拒绝，不会悄悄转换成另一个 DepotID。
- 对已解析出 Workshop DepotID 的情况，下载执行器使用 `consumerAppID` 作为 AppID，并使用 AppInfo 返回的 workshopDepotID 作为实际 depotID。CDN directory / server selection 按 consumer app 的 AppID 查询；Manifest 和 chunk URL 则使用实际 DepotID；这一分工符合协议字段语义，不应要求 AppID 必须等于 DepotID。
- `CMsgClientGetDepotDecryptionKey` 的 schema 定义 field 1 为 depot_id、field 2 为 app_id，当前请求构造器按此顺序写入；`CContentServerDirectory.GetManifestRequestCode` 的字段顺序为 app_id、depot_id、manifest_id、app_branch，构造器也保持一致，并只在非 public 分支发送 app_branch；`GetCDNAuthToken` 的字段顺序为 depot_id、host_name、app_id，构造器匹配 schema。协议参考：https://github.com/SteamTracking/Protobufs/blob/b0fca8fcaa149fefd36969c0437227f67edb00ad/steam/steammessages_clientserver_2.proto ；https://github.com/SteamTracking/Protobufs/blob/b0fca8fcaa149fefd36969c0437227f67edb00ad/steam/steammessages_contentsystem.steamclient.proto 。
- `downloadAndSaveDepot()` 在 Manifest Request Code、CDN AuthToken、Depot Key 请求中始终传入同一 consumer AppID 与解析出的 Workshop DepotID；CDN manifest URL 使用 DepotID / Mod ManifestID；收到的 Manifest 解包后，`persistDepotPayload()` 要求内部 depotID 与 manifestID 同时等于请求值，不匹配时拒绝继续组装文件。没有发现已解析 DepotID 在这条链中被错误替换或与另一个应用的 Depot 混用。
- `SteamAppInfoMetadata.workshopDepotManifests` 解析的是 AppInfo 中实际 Workshop Depot 的游戏分支 Manifest 映射；其与 Workshop 作者快照中的 Mod 内容 ManifestID 并非相同身份空间。当前代码没有把该游戏 Depot ManifestID 替代 Mod ManifestID；resolver 仍使用作者快照 / 保存历史给出的 Mod ManifestID，并用游戏 AppInfo beta branch 名称做兼容性筛选。本轮未发现新的 ManifestID 混用路径。
- AppInfo 中 `workshopdepot` 缺失或为零时，`SteamAnonymousDownloadTaskHandler` 仍使用 `consumerAppID` 作为 effective DepotID。该 AppID-as-depot fallback 早期已有登记，未在本轮重复新增；它并不等同于“正常情况下 AppID 和 DepotID 必须相同”。同样，Depot Key 获取失败后被宽泛 catch 转成 nil 的问题也已有 P2 记录，本轮不重复登记。
- PICS 的可选 PackageInfo 访问成员检查只用于诊断，不作为下载授权或 Depot 选择依据；本轮没有发现其结果会改变 Manifest Request Code 请求或放宽 Steam 授权检查的路径。
- 结论：本轮没有发现可独立确认的新缺陷。AppID / DepotID 的实际映射在成功取得有效 workshopdepot 时保持一致；缺失映射时的 fallback、Depot Key 备用节点 / 错误吞并仍由既有审查条目跟踪。

### 测试与执行边界

- 已静态检查 PICS requested-AppID 过滤、AppInfo `workshopdepot` 解析和异常 KeyValues 拒绝、三种 Steam CM 请求 protobuf 字段顺序、CDN manifest URL 参数、SteamPipe 调用方参数，以及落盘前 Manifest depotID / manifestID 的最终比较；对照对应 parser / request builder smoke fixtures 与既有日志。
- 本批没有运行 CI、模拟器或 iPad 实机测试；没有真实 Steam 服务器授权探测、跨 AppID / DepotID 组合的在线测试或故障注入。结论仅限源码与协议 schema 静态核对。
- 本批仅追加审查日志；没有修改应用源码、测试、工作流、main、分支名、仓库权限或可见性。PR #2 继续保持 Draft / Open / Unmerged。


## 2026-12-25 续审批次（四十七）

### 审查基线与范围

- PR #2 HEAD（写入前）：4cbe70f313bc04358d891645032b638df8e0bdde；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / Open / Unmerged，分支 HEAD 与 PR HEAD 一致。
- 对照最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 47 个提交、落后 0 个提交；当前差异仅为审查日志。
- 本轮只读检查 SteamPipe 在 Manifest / Chunk CDN 收到 HTTP 401/403 后请求 Steam CM CDN AuthToken 的调用链，重点确认 GetCDNAuthToken 的明确 AccessDenied 是否会被继续 CDN host fallback 吞并。只追加本日志。

### 新增发现

#### P3 — GetCDNAuthToken 收到 EResult.AccessDenied（15）后，Manifest / Chunk 下载仍继续尝试其他 CDN 主机

- `downloadManifestPayload()` 与 `downloadChunkPayload()` 在 HTTPS CDN 返回 HTTP 401/403 后，会调用传入的 `cdnAuthTokenProvider(server.cdnAuthHostName)`。SteamPipe 下载闭包进一步调用 `cmClient.requestCDNAuthToken(appID:depotID:hostName:)`，请求仍使用当前下载的 consumer AppID、DepotID，以及当前 CDN 主机对应的 hostName。
- `requestCDNAuthToken()` 通过标准 `performServiceMethod()` 调用 `ContentServerDirectory.GetCDNAuthToken#1`。CM 收到非成功响应时会抛出 `.serviceMethodRejected(methodName, resultCode, message)`；标准 CM 候选循环会把 `.serviceMethodRejected` 直接抛出，不会把该明确服务响应当作 CM 传输失败继续换 CM。因此，若响应是 EResult.AccessDenied（15），明确拒绝已经从 CM 层正确传出。
- 问题发生在外层 CDN 下载循环：Manifest 和 Chunk 的 AuthToken provider 调用都被宽泛 `catch` 捕获，只保存为 `lastAuthProviderError`，随后继续遍历其余 CDN 候选主机。若后续主机在不带 AuthToken 的初始请求中返回 2xx，当前方法会直接返回数据；若全部主机失败，最终也只会把原错误包装成 `SteamContentDirectoryError.requestFailed("CDN auth token could not be obtained: ...")`，而不是保留可识别的 Steam 授权拒绝类型。
- 这与 Manifest Request Code 阶段的处理不同：`downloadAndSaveDepot()` 会检查 `blocksUnauthenticatedManifestFallback`，并让明确 CM service rejection 终止，不进入无 request-code 的 CDN fallback。AuthToken 阶段没有相应的错误分类检查；Manifest 请求仍使用已获准的 request code，Chunk 请求则在收到 401/403 后按 CDN host 逐个申请 token。
- `GetCDNAuthToken` 请求本身包含 hostName，因此 AccessDenied 是否对整个 Depot / 会话全局有效，还是只针对该主机，不能仅凭当前静态代码确定。本轮没有捕获到真实 Steam EResult 15 响应，也没有证明换 host 后一定会成功。因此该发现定为条件性 P3：至少当前实现没有让明确的 AuthToken 拒绝立即终止；在拒绝应按下载授权边界处理的情况下，后续 CDN 主机探测可能使同一下载继续并取得内容。
- 当前 `SteamCMProtocolError.isManifestAccessDenied` 只识别 `GetManifestRequestCode#1` 的 EResult 15；错误文案也只对该方法特殊处理。现有 `testManifestAccessDeniedMessage()` 覆盖 Manifest Request Code 的拒绝分类，但 `Tests/ManifestParserSmokeTests.swift` 没有确定性 mock 测试实际驱动 `downloadManifestPayload()` / `downloadChunkPayload()`，验证 AuthToken provider 抛出 `GetCDNAuthToken#1` EResult 15 后是否停止访问后续 CDN 主机。
- 建议：增加独立的 `isCDNAuthTokenAccessDenied` 或等价 typed error；Manifest 与 Chunk 的 provider catch 应先识别该明确拒绝并立即向上抛出，不能继续试其他 CDN host，也不能降级为普通网络失败。补充 mock 测试：首个 CDN 返回 401/403、AuthToken CM 响应 EResult 15，断言后续 CDN host 不再被请求且最终错误保留授权拒绝类型；分别覆盖 Manifest 和 Chunk。
- 本发现与 Round 43 的 EResult.TryAnotherCM（48）不同：Round 43 检查的是 CM 服务端要求尝试其他 CM 时的节点切换；本轮检查的是 EResult.AccessDenied（15）从 AuthToken provider 返回后，外层 CDN host 循环未停止。两者不重复。

### 其他复核与执行边界

- 未发现通过生成或伪造 request code / token 的路径；本轮观察到的是授权 Token 请求明确失败后仍会继续探测其他 CDN 主机。不能据此断言 Steam 一定会对另一主机授予授权。
- 已静态检查 `SteamContentDirectoryClient.swift` 的 Manifest / Chunk 401/403 分支、AuthToken provider 的捕获与最终错误归类，`SteamCMAnonymousClient.swift` 的 GetCDNAuthToken 与 CM 候选循环，以及现有 Smoke Test 对应覆盖范围。
- 本批没有运行 CI、模拟器或 iPad 实机测试；没有真实 Steam EResult 15 注入、CDN 多主机故障注入或在线授权验证。结论仅限源码静态路径，不声称实测发生了跨主机授权成功。
- 本批仅追加审查日志；没有修改应用源码、测试、工作流、main、分支名、仓库权限或可见性。PR #2 继续保持 Draft / Open / Unmerged。


## 2026-12-25 续审批次（四十八）

### 审查基线与范围

- PR #2 HEAD（写入前）：fbec8f0e1de032f2bfd492936eddadd7dd0e4b52；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / Open / Unmerged，分支 HEAD 与 PR HEAD 一致。
- 对照最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 48 个提交、落后 0 个提交；当前差异仅为审查日志。
- 本轮只读检查 Steam CDN Manifest / Chunk 的非 2xx HTTP 响应处理，重点检查 429 / 503 限流与服务不可用响应中的 Retry-After 是否被处理，以及后续 Chunk 是否重复访问已限流节点。仅追加本日志。

### 新增发现

#### P3 — SteamPipe Chunk 下载没有处理 CDN 429 / 503 的 Retry-After，也没有在同一次 Depot 下载中暂时避开已限流节点

- RFC 6585 将 HTTP 429 定义为 rate limiting；响应可以包含 Retry-After，指示客户端再次请求前应等待多久。RFC 9110 说明 503 响应中的 Retry-After 表示服务预计不可用的时间，并规定该字段可以是 HTTP-date 或 delay-seconds。协议参考：https://www.rfc-editor.org/rfc/rfc6585.html#section-4 ；https://www.rfc-editor.org/rfc/rfc9110.html#section-10.2.3 。
- downloadChunkPayload() 对 401 / 403 单独走授权处理；其他所有 HTTP 状态码只记录到 lastHTTPStatus 并继续尝试当前主机的下一个 endpoint / 后续 CDN server。代码没有读取 HTTPURLResponse 的 Retry-After 响应头，也没有针对 429 或 503 设置等待期限、主机冷却时间或状态记录。downloadManifestPayload() 对非 401 / 403 的处理相同。
- 单次 SteamPipe Depot 下载在 downloadAndSaveDepot() 中先取得一份 cdnServers，之后每次 fetchChunk 都把同一份 serverList 传入 downloadChunkPayload()。每次调用都会从该数组的第一个 server 重新开始遍历；decodeServers() 按 weightedLoad 排序后保留服务器列表，但下载器没有在某个 server 返回 429 / 503 后把它从本次下载的后续候选中临时降权或冷却。
- persistDepotPayload() 通过顺序 for 循环逐个下载 manifest.uniqueChunks。因此，当某个较优先 CDN server 对一个 Chunk 返回 429 / 503，而后续 server 成功提供该 Chunk 时，下一个 Chunk 仍会从同一列表头部立即重新请求此前返回 429 / 503 的 server。若服务端在响应中提供 Retry-After，该值也不会影响这一后续请求。若限流范围跨越同一用户、资源或一组服务器，继续快速向同一组服务器发请求可能增加无效往返并延长整项 Mod 的下载时间。
- RFC 6585 明确说明限流可以按单资源、整个服务器或一组服务器计数；因此，切换 CDN host 不保证避开同一限流范围。本轮没有观察到真实 Steam CDN 返回 429 / 503，也没有证明实际 Steam 节点的限流范围或 Retry-After 使用情况。该问题是由可确认的请求循环与 HTTP 状态处理推导出的条件性 P3，不声称线上已发生限流或下载失败。
- 现有 Smoke Tests 覆盖 CDN URL 生成、重定向策略、bounded HTTP response 和 Supply Station 自身 token 刷新，但没有确定性 mock 测试驱动 Steam downloadChunkPayload() 的 429 / 503 响应，验证 Retry-After 被读取、同一次 Depot 下载的后续 Chunk 不再立即访问冷却节点。该测试缺口与本轮观察到的状态管理缺失相对应。
- 建议：对 429 / 503 解析并验证 Retry-After（支持 HTTP-date 与 delay-seconds，且设置合理上限）；在单次 Depot 下载范围内记录带冷却期的 CDN host / endpoint，并让后续 Chunk 优先选择未冷却节点。冷却信息应只存在于当前下载内存状态，不写入持久任务或日志。为 429 带 / 不带 Retry-After、503 带 Retry-After、冷却过期、后续 Chunk 不再立即访问已冷却节点补充 mock HTTP 集成测试。
- 本轮未把“非 401 / 403 状态继续尝试其他 CDN server”本身判为缺陷：404 / 5xx 在某个边缘节点上的短暂缺失或故障可能由其他 server 成功提供，保留备用节点是合理的。问题限定于已明确给出等待提示、或明确表示请求速率受限的响应没有影响后续 Chunk 请求计划。

### 其他复核与执行边界

- Round 32 已登记的 2xx 响应内容损坏后不触发 CDN host fallback 与本轮 HTTP 429 / 503 响应处理及跨 Chunk 冷却缺失不同，不重复登记。Round 47 的 CDN AuthToken AccessDenied 被宽泛 catch 后继续尝试其他 host 也属于另一错误分支。
- 已静态检查 SteamContentDirectoryClient.swift 的 Manifest / Chunk HTTP 状态分支、CDN server 排序与去重、SteamPipe 下载范围内的 serverList 复用、persistDepotPayload() 的 Chunk 顺序执行，以及 Smoke Test 的现有覆盖；并对照 RFC 6585 / RFC 9110 的状态码与 Retry-After 定义。
- 本批没有运行 CI、模拟器或 iPad 实机测试；没有真实 Steam CDN 429 / 503 样本，也没有注入 Retry-After 的 mock HTTP 故障测试。结论仅限源码与协议行为静态核对。
- 本批仅追加审查日志；没有修改应用源码、测试、工作流、main、分支名、仓库权限或可见性。PR #2 继续保持 Draft / Open / Unmerged。


## 2026-12-25 续审批次（四十九）

### 审查基线与范围

- PR #2 HEAD（写入前）：384072c1a13c4ef2bf29577e9383ae5baa081b7c；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / Open / Unmerged，分支 HEAD 与 PR HEAD 一致。
- 对照最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 49 个提交、落后 0 个提交；当前差异仅为审查日志。
- 本轮检查 Steam CDN Manifest / Chunk HTTP 错误状态分类与多节点错误汇总，重点确认 4xx / 5xx 是否采用不同重试策略，以及最终返回的 HTTP 状态是否能代表整个候选遍历的失败情况。仅追加本日志。

### 新增发现

#### P3 — SteamPipe Manifest / Chunk 的最终 HTTP 错误只保留最后一个响应状态，可能掩盖前面更有诊断价值的失败

- downloadManifestPayload() 与 downloadChunkPayload() 都使用单个可变变量 lastHTTPStatus。每当某个 CDN 普通请求或带 AuthToken 的请求返回非 2xx、且不是 401 / 403 时，就直接把该响应状态写入 lastHTTPStatus，然后继续尝试剩余 endpoint / CDN server。
- 候选遍历完成后，如果没有更高优先级的 AuthToken provider error 或 sawAuthorizationFailure，两个方法都只抛出 SteamContentDirectoryError.httpStatus(lastHTTPStatus)。因此该错误不是按状态类别、出现次数或失败原因选择，而是纯粹采用最后一次被记录的 HTTP 状态。
- 例如，前面的 CDN 节点返回 429 或 503，随后节点返回 404，而最后一次响应恰好是 404，最终向调用方暴露的就是 HTTP 404。前面发生的速率限制或服务暂不可用会从最终错误类型 / 文案中消失。反过来，最后一个节点的偶发 503 也可能覆盖前面更一致的 400 / 410 响应。每个节点的状态虽有诊断日志，但上层抛出的 task error 只包含单一的最后状态码，不能准确概括本次候选遍历的多种失败。
- 这会降低故障判断准确性：用户或上层重试逻辑可能根据最后一个 404 判断内容不存在，而实际候选列表中曾出现 429 / 503；也可能把单节点最后的临时故障误当作整组节点一致失败。该问题影响 Manifest 与 Chunk 两条路径，普通 URL 与带 AuthToken 的 URL 遍历都存在相同的 last-response-wins 模式。
- 本轮没有将所有非 401 / 403 的 4xx 都判定为必须立即终止。HTTP 404 不表示该资源必然永久不存在，也可能只是当前 CDN 副本尚未缓存；对不同 CDN 节点继续尝试具有合理性。RFC 9110 将 4xx 定义为客户端错误类别，并明确 410 才表示资源在源站很可能永久不可用；这些语义本身并不能证明任意一个边缘节点的 404 就应终止整个副本遍历。参考：https://www.rfc-editor.org/rfc/rfc9110.html#section-15.5 。
- 建议：保留整个候选遍历的结构化状态记录（至少按状态码 / endpoint 类别汇总），并采用明确、可测试的最终错误选择规则；例如在没有授权拒绝时保留出现过的 429 / 503 信号，不让后续普通 404 静默覆盖，并在日志 / task error 中区分“单节点错误”与“所有候选均失败”。为 503→404、429→404、404→503、多个节点同码、混合 HTTP 与 transport failure 增加 mock HTTP 测试，断言最终诊断不会仅由最后一个响应偶然决定。
- 现有 Smoke Tests 覆盖 bounded HTTP response、URL 构造和 redirect policy，但未发现实际驱动 Steam downloadManifestPayload() / downloadChunkPayload() 多 CDN 状态混合的 mock 测试，也未覆盖 lastHTTPStatus 的状态选择规则。

### 其他复核与执行边界

- 对 HTTP 状态分类的复核结果：当前 Steam CDN Manifest / Chunk 除 401 / 403 外，其他状态都继续尝试后续 endpoint / CDN server；404 的跨副本 failover 可能是合理行为。没有 Steam CDN 实际状态样本支持把 400、404、410、413 或 416 一概改成 terminal，因此本轮不单独登记“所有 4xx 均应终止”的问题。
- Round 48 的 429 / 503 Retry-After 与跨 Chunk host cooldown 缺失，关注的是后续请求计划；本轮关注遍历结束时多个响应状态被覆盖后的最终错误表示。两者是不同问题，不重复登记。
- Round 32 的 2xx 内容无效后不触发 CDN host fallback、Round 47 的 CDN AuthToken AccessDenied 被捕获后继续尝试其他 host，也均属于不同错误分支，本轮不重复登记。
- 已静态检查 SteamContentDirectoryClient.swift 的 Manifest / Chunk 普通 HTTP 与 AuthToken URL 分支、lastHTTPStatus 的所有赋值点和最终返回顺序、DownloadTaskStore 的错误消息持久化入口，以及现有 Smoke Test 覆盖；并对照 RFC 9110 对 4xx / 404 / 410 的定义。
- 本批没有运行 CI、模拟器或 iPad 实机测试；没有注入多 CDN 节点混合 HTTP 状态的 mock 测试，也没有真实 Steam CDN 故障样本。结论仅限源码与标准语义静态核对。
- 本批仅追加审查日志；没有修改应用源码、测试、工作流、main、分支名、仓库权限或可见性。PR #2 继续保持 Draft / Open / Unmerged。


## 2026-12-25 续审批次（五十）

### 审查基线与范围

- PR #2 HEAD（写入前）：be65153206ecab5989870f105784a9a5b3240549；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / Open / Unmerged，分支 HEAD 与 PR HEAD 一致。
- 对照最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 50 个提交、落后 0 个提交；当前差异仅为审查日志。
- 本轮检查 Steam CDN HTTP response streaming 的字节上限、URLRequest 超时语义、URLSession 资源超时配置与慢速持续发送场景。重点确认现有 25 / 30 秒 timeout 是否构成单次响应的绝对完成期限。仅追加本日志。

### 对既有 P2 的具体证据补充（不重复登记）

#### P2 — 下载管线没有覆盖整个任务的统一绝对截止时间：HTTP streaming 还缺少单次响应的绝对完成上限

- SteamContentDirectoryClient.init() 默认注入 URLSession.shared；boundedResponse() 使用 session.bytes(for:delegate:) 逐字节读取响应，在每次收到字节后检查任务取消，并在实际累计字节超过 maximumBytes 时取消底层 URLSessionTask。若 Content-Length 已声明超过上限，也会在开始读取前拒绝响应。字节数上限本身得到执行，本轮未发现它可被未知长度/chunked 响应绕过。
- Manifest request 设置 URLRequest.timeoutInterval = 25 秒，Chunk request 设置 30 秒；但这不是整个响应从开始到结束的硬性时限。Apple 对 URLSessionConfiguration.timeoutIntervalForRequest 的官方定义是等待更多数据的空闲超时，而且每次收到新数据都会重置计时器。URLRequest.timeoutInterval 的说明也将超时与请求在连接尝试期间保持 idle 联系起来。官方文档：https://developer.apple.com/documentation/foundation/urlsessionconfiguration/timeoutintervalforrequest ；https://developer.apple.com/documentation/foundation/urlsessionconfiguration/timeoutintervalforresource ；https://developer.apple.com/documentation/foundation/urlrequest/timeoutinterval 。
- Apple 对 URLSessionConfiguration.timeoutIntervalForResource 的定义才是整个资源传输允许耗费的最长时间，其默认值文档为 7 天。当前 SteamContentDirectoryClient 没有创建具有显式较短 resource timeout 的专用 session，也没有在 boundedResponse() 内用绝对截止时间包住整个 bytes sequence。因此，只要 CDN 持续在每次 idle timeout 到期前发送少量新数据，单次响应就可能长时间保持活跃；64 MiB / 2 MiB 字节上限限制总数据量，但不限制传输这些字节所允许的总时长。
- boundedResponse() 的 Task.checkCancellation() 能响应上层主动取消，但自身没有建立独立的总时长截止时间。上层当前亦没有覆盖完整下载管线的统一绝对 deadline；该整体问题已在本日志前部列为 P2。本轮进一步明确：缺少绝对 deadline 不仅会使多个普通请求/Chunk 的时间累加，单个持续 trickle 的 HTTP response 也可长期占用当前任务。
- Tests/ManifestParserSmokeTests.swift 中的 runBoundedResponseProbe() 检查已知 Content-Length 和 chunked 响应超过字节上限时会停止；已有延迟响应测试验证主动取消会停止请求。但没有 mock 服务器按短于 idle timeout 的间隔持续发送少量数据、让总传输时间超过预期并断言一个绝对响应期限会触发的测试。现有“慢速取消”测试验证的是用户取消路径，不等同于自动绝对 deadline。
- 建议：沿用前面已登记的 P2，从任务入口向下传递绝对截止时间；boundedResponse() 应按剩余预算约束从请求开始到 stream EOF 的整个时间，并在到期时取消底层 URLSessionTask。URLSession resource timeout 可作为补充防线，但不能代替跨多个 CDN 节点、Manifest 和所有 Chunk 的任务级 deadline。补充 trickle fixture：每次间隔短于 request idle timeout，累计时长超过绝对 deadline，断言请求按预算取消、任务状态失败/取消正确，且不留下临时输出。
- 本轮不新增第二个 P2/P3：此项属于既有“整项下载缺少统一绝对 deadline”的同一根因与修复方向，本条仅追加更精确的 HTTP response 证据与测试要求。

### 其他复核与执行边界

- 已确认 boundedResponse() 在已知 Content-Length 超限时提前取消，在未知长度或 chunked 响应中逐字节计数并于越界时取消；没有发现单纯依靠 Content-Length 的上限漏洞。
- 已静态检查 SteamContentDirectoryClient 的 session 默认值、boundedResponse() 流式读取、Manifest / Chunk URLRequest 的 timeoutInterval、Smoke Test 的 bounded response probe 与既有取消用例，并对照 Apple Foundation 文档的 request-idle timeout 与 resource-total timeout 定义。
- 本批没有运行 CI、模拟器或 iPad 实机测试；没有注入按固定间隔持续发送的 mock slow-trickle 响应，也没有实测 URLSession 在 iOS 18 上的具体 timeout 行为。结论依据项目代码与 Apple 文档语义，未声称已完成真机复现。
- 本批仅追加审查日志；没有修改应用源码、测试、工作流、main、分支名、仓库权限或可见性。PR #2 继续保持 Draft / Open / Unmerged。


## 2026-12-25 续审批次（五十一）

### 审查基线与范围

- PR #2 HEAD（写入前）：342224ef9873ed642b1db56a3561129e5f83be4a；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / Open / Unmerged，分支 HEAD 与 PR HEAD 一致。
- 对照最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 51 个提交、落后 0 个提交；当前差异仅为审查日志。
- 本轮从 ContentView 队列执行入口向下追踪 DownloadTaskExecutor、Steam 下载 handler、PICS AppInfo、Steam CM 授权、CDN directory、Manifest / Chunk 请求和文件写入的时间预算与取消传递。目的是把既有“整个下载任务没有统一绝对 deadline”的 P2 定位到具体阶段，不重复新增同根因问题。

### 对既有 P2 的调用链定位（不重复登记）

#### P2 — 下载管线没有覆盖整个任务的统一绝对截止时间：任务入口到网络及文件写入阶段均未共享一个 deadline

- 队列入口位于 ContentView.startQueueWorker() / drainDownloadQueue()。队列 worker 创建一个单独的 activeTransferTask 执行当前记录，再等待 transfer.value；流程中没有创建单调时钟绝对 deadline，也没有按已耗时间终止当前任务。UI 的“取消当前下载”按钮调用 activeTransferTask.cancel()；执行器捕获 CancellationError / cancelled URL error 后将记录标为 cancelled，队列 worker 随后继续处理下一项。这是用户主动取消机制，不是系统自动截止时间。
- SteamAnonymousDownloadTaskHandler.execute() 顺序调用 SteamWorkshopClient.fetchDetails()；SteamPipe 任务随后调用 SteamCMAnonymousClient.requestWorkshopDepotID()，再调用 SteamContentDirectoryClient.downloadAndSaveDepot()。这些阶段之间没有 deadline 参数或共享剩余预算对象，前一阶段消耗的时间不会从后一阶段可用时间中扣除。
- PICS AppInfo 是一个局部例外：requestWorkshopDepotMetadata() 自行建立约 40 秒的 overall deadline，并为目录请求和每个 CM endpoint 使用剩余预算 / attempt deadline；它通过 timeout task 关闭 WebSocket。requestWorkshopDepotID() 因而有独立的 40 秒上限。但这个预算不会返回或传递给随后执行的 Manifest Request Code、CDN directory、Manifest、Depot Key、Chunk 和文件写入阶段，不能充当整项下载 deadline。
- Manifest Request Code 与 CDN AuthToken 都调用标准 performServiceMethod()。该方法先加载 CM directory，再依次尝试候选 endpoint；目录请求使用单独的请求超时，每个 WebSocket attempt 也有自己的 request/resource timeout 和 receive-message idle timeout。receiveServiceResponse() 的消息循环最多处理 32 轮，匿名 / 已登录 LogOn 接收循环也有各自轮数上限，但每次 receive 的 idle timeout 会独立计时；候选节点依次失败时，下一节点重新获得自己的时限。以上均是每个阶段 / 连接 / 接收操作的局部边界，不是覆盖“目录 + 所有 CM 候选 + Manifest / Token / Chunk”的单一绝对预算。
- Depot Key 请求单独调用 loadCMServers()，随后循环 CM candidates 并逐个执行 WebSocket 请求；未传入调用方 deadline，也没有为完整候选循环包上一层 withServiceAttemptTimeout。该路径的目录 fallback 与错误保留仍属于早先已登记的 Depot Key P2，不在本轮重复计数。
- CDN directory 使用 URLRequest.timeoutInterval = 20 秒并通过 boundedResponse() 限制响应体字节；Manifest URL 请求为 25 秒，Chunk URL 请求为 30 秒。boundedResponse() 检查响应字节上限并在逐字节循环中检查 Task cancellation，但没有接收 deadline 参数、没有建立绝对 watchdog，也没有为 SteamContentDirectoryClient 的默认 URLSession.shared 配置较短的 timeoutIntervalForResource。Apple 将 timeoutIntervalForRequest 定义为等待新数据的超时，收到新数据会重置计时；timeoutIntervalForResource 才是整个资源传输时限，文档默认值为 7 天。参考：https://developer.apple.com/documentation/foundation/urlsessionconfiguration/timeoutintervalforrequest ；https://developer.apple.com/documentation/foundation/urlsessionconfiguration/timeoutintervalforresource ；https://developer.apple.com/documentation/foundation/urlrequest/timeoutinterval 。
- 单次 Depot 下载取得的 CDN server list 会被复用于 Manifest 与所有 Chunk；persistDepotPayload() 按 manifest.uniqueChunks 顺序逐个 fetchChunk，没有整项剩余预算。大量 Chunk 时，各 Chunk 的每次 CDN host / endpoint 请求局部超时可以逐次累加；一个持续发送新数据的响应也可能越过 request idle timeout，而完整任务没有总时限负责取消它。
- 文件处理并非完全不响应取消：persistDepotPayload() 在阶段转换、Chunk 循环和网络取回前后调用 Task.checkCancellation()；SteamDepotFileWriter.writeAllEntries() / 文件 assembler 通过 cancellationCheck 在文件、Chunk、发布阶段协作式检查，普通错误或取消会进入回滚 / 清理。问题在于 cancellationCheck 只判断任务是否已被外部取消，不判断单调时钟是否已经超过一个总 deadline；文件解码、哈希、读写也没有共享剩余时间预算。
- 普通直链下载同样没有由 DownloadTaskExecutor 传入的绝对 deadline：DownloadManager 使用 URLSession.shared 的 dataTask 将数据写入 staging 文件，并使用 withTaskCancellationHandler 在 Task 被取消时调用 task.cancel()。这是有效的主动取消路径，但没有设置该下载任务的总传输期限或将它与队列任务的总预算关联。
- 建议：在任务开始执行时创建基于 ProcessInfo.systemUptime 的单调绝对 deadline，并将其显式传入详情查询、AppInfo、CM service method、CDN directory、Manifest / AuthToken / Depot Key、每个 Chunk、解码和文件写入。每个阶段开始前计算 remaining budget；单次请求的 idle timeout、resource timeout 和 CM candidate timeout 都不得超过剩余时间。deadline watchdog 到期时应取消当前网络 task / WebSocket，并让文件写入的 cancellationCheck 同时检查 deadline；确保 stage error 不被转换为普通网络 fallback 后继续执行。URLSession timeoutIntervalForResource 可作为单次资源请求的额外上限，但不能代替跨所有阶段的任务级 deadline。
- 回归测试应覆盖：前一阶段已经消耗大部分预算时，后一阶段只能使用剩余预算；CM candidate 轮换不能重置总预算；CDN slow-trickle 即使持续刷新 idle timer 也会在总 deadline 到期时被取消；多个 Chunk 的累计耗时到达 deadline 后不再启动下一 Chunk；写入阶段到期会清理 staging / 已发布文件；用户主动取消仍保持现有取消语义且队列继续处理后续任务。

### 取消传递复核与边界

- 已确认的主动取消链：ContentView 持有 activeTransferTask；Steam CM performServiceMethod() 使用 withTaskCancellationHandler 取消 WebSocket 并 invalidateAndCancel session；DownloadManager 的直链 dataTask 使用 onCancel 调用 task.cancel()；Steam CDN / depot 路径在候选、请求、Chunk 和文件写入边界检查 Task cancellation。
- PICS AppInfo 的局部 deadline watchdog 会取消对应 WebSocket；CM metadata 的部分快速查询使用 withServiceAttemptTimeout() 包装单次 attempt。它们是局部实现，未扩展到标准 Manifest Request Code / CDN AuthToken / Depot Key / 整体 SteamPipe 下载。
- 本轮没有发现主动取消链上的独立新缺陷；未将缺少 deadline 再拆成多个重复 P2。Round 50 的 slow-trickle HTTP response 发现是本轮已映射的同一问题，本批仅说明它如何嵌入完整任务时限缺口。

### 测试与执行边界

- 已静态检查 ContentView 队列 worker / activeTransferTask、SteamAnonymousDownloadTaskHandler.execute()、DownloadTaskExecutor、SteamWorkshopClient.fetchDetails()、SteamCMAnonymousClient 的 PICS deadline / 标准 CM service method / Depot Key / AuthToken 路径、SteamContentDirectoryClient 的 directory / boundedResponse / Manifest / Chunk / downloadAndSaveDepot，以及 SteamDepotManifest 的 Chunk 循环和文件写入取消检查。
- 本批没有运行 CI、模拟器或 iPad 实机测试；没有注入跨阶段 deadline 耗尽、CM 节点轮换、CDN slow-trickle、多个 Chunk 累计预算或文件发布阶段超时故障。结论仅限源码调用链静态追踪。
- 本批仅追加审查日志；没有修改应用源码、测试、工作流、main、分支名、仓库权限或可见性。PR #2 继续保持 Draft / Open / Unmerged。



## 2026-12-25 续审批次（五十二）

### 审查基线与范围

- PR #2 HEAD（写入前）：5cbd8b9d4f06ad90c611e0931eea0bdd67cf34c3；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / Open / Unmerged，分支 HEAD 与 PR HEAD 一致。
- 对照最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 52 个提交、落后 0 个提交；当前差异仅为审查日志。
- 本轮检查既有任务级 deadline 缺口与取消处理、任务状态持久化、队列后续任务行为，以及 Direct Download / SteamPipe 两条路径在任务中止后的临时文件和输出目录清理。仅追加本日志。

### 对既有 P2 的状态语义与清理要求补充（不重复登记）

#### P2 — 整项下载缺少统一绝对 deadline：自动超时必须与用户主动取消区分

- ContentView.executeQueuedTask() 的 catch 当前将 Task.isCancelled、CancellationError 和 URLError.cancelled 统一判定为 wasCancelled，并将 DownloadTaskRecord 状态写为 .cancelled；其他错误（包括普通 URLSession 空闲超时 URLError.timedOut）则写为 .failed，并保留 error.localizedDescription。当前代码没有自动任务 deadline，因此此处是未来接入 deadline 时必须满足的状态语义，不是当前已有的自动超时错误分类问题。
- 这意味着未来若 deadline watchdog 只是调用 activeTransferTask.cancel()，任务会满足 Task.isCancelled；若 watchdog 只调用底层 URLSessionTask.cancel()，下载委托通常会向 continuation 返回 URLError.cancelled。两种简单实现都会沿当前分支显示“已取消”，而不是“下载失败 / 已超时”，把系统自动终止伪装成用户主动点击取消，也会丢失超时原因。
- 建议将超时作为独立、可识别的终止原因传递，例如抛出 DownloadDeadlineExceeded 这类明确错误，或在任务上下文中保留 cancellation reason。超时应持久化为失败状态（或将来新增明确的 timeout 状态），并保存可读的超时错误；用户点击取消仍维持 .cancelled。若 watchdog 需要取消底层请求，应先记录 deadline 已触发，再确保底层 URLError.cancelled 不覆盖这一原因。不要只依赖 Task.isCancelled / URLError.cancelled 来推断取消发起者。
- DownloadTaskStore 当前允许 running → completed / failed / cancelled / interrupted；failed 与 cancelled 都可重新排队，重试时 attempt 加一并获得新的 queueOrder。状态区分可以沿用现有模型：自动 deadline 标 failed，记录具体 timeout 错误，队列在当前 transfer 结束后继续处理下一条 queued 任务；用户主动取消标 cancelled。无需为了该 P2 单独增加另一条重复问题。
- 队列层由 drainDownloadQueue() 创建并持有 activeTransferTask，await transfer.value 后重置当前进度，再回到 while 循环读取下一条任务。界面取消按钮只取消 activeTransferTask，并未取消队列 worker 本身。因此当前用户取消后后续任务继续执行的行为与产品提示一致；自动 deadline 结束当前 transfer 后也可继续队列，但不应把 deadline 误报成用户取消。
- Direct Download 的清理链已存在：DownloadProgressDelegate.didCompleteWithError() 在传输错误时删除 staging .part 文件；成功时才把 staging 文件 move 到目标路径。DownloadManager.download() 在 await 后再次检查 Task cancellation；若任务在文件刚提交后已被取消，会删除刚提交的 destination 文件并重新抛出。DownloadTaskExecutor 在 Direct Download 抛错时只尝试移除该任务专属、且仍为空的输出目录。
- SteamPipe 清理链也已存在：persistDepotPayload() 通过 defer 删除本次任务专属的临时 Chunk 目录；SteamDepotFileWriter.writeAllEntries() 先将文件写入 staging，提交阶段若抛错会尝试逆序删除已发布文件、尝试删除本次创建的目录并移除 staging；外层 handler 随后只移除仍为空的任务输出目录。该设计避免递归删除用户文件，清理失败不会被强制扩大为目录递归删除。
- 上述回滚与目录删除使用 try? / best-effort 清理；静态代码证明的是清理动作会被尝试，而不是在磁盘 I/O 错误、权限变化或进程被系统强制终止时能保证物理清理完成。既有多文件发布不具备崩溃原子性的问题仍按此前记录处理，本轮不重复登记。

### 结论、测试与执行边界

- 本轮没有发现可独立于“统一绝对 deadline”P2 的新增缺陷。关键修复验收条件应包括：用户取消仍写 .cancelled；自动 deadline 写 .failed / 明确超时原因；二者都会停止当前网络与文件阶段、执行各自回滚清理，并且队列 worker 能继续处理后续 queued 项。
- 建议补充 mock / 单元测试：分别模拟 activeTransferTask 用户取消、deadline watchdog 取消 Task、deadline watchdog 取消底层 URLSessionTask；断言状态、错误消息、队列下一项执行和临时文件清理。另覆盖 Direct Download 在 staging、刚 move 到 destination 两个时点触发 deadline，以及 SteamPipe 在 Chunk 下载、逐文件 staging、部分文件已发布后触发 deadline。
- 已静态检查 ContentView 的取消入口、drainDownloadQueue() / executeQueuedTask() 状态分支、DownloadTaskStore 状态转换、DownloadTaskExecutor 的两类输出目录清理、DownloadManager.DownloadProgressDelegate 的 staging / commit / cancellation 路径、SteamContentDirectoryClient 的 Chunk 临时目录 defer，以及 SteamDepotFileWriter 的 staging / rollback 路径。
- 本批没有运行 CI、模拟器或 iPad 实机测试；没有执行取消 / deadline 故障注入，也没有实际生成临时文件来验证删除结果。结论仅限源码静态追踪，不声称完成运行时验证。
- 本批仅追加审查日志；没有修改应用源码、测试、工作流、main、分支名、仓库权限或可见性。PR #2 保持 Draft / Open / Unmerged。


## 2026-12-25 续审批次（五十三）

### 审查基线与范围

- PR #2 HEAD（写入前）：f7558323fac2597dcf0904d23e20ccfcd45bfb54；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / Open / Unmerged，分支 HEAD 与 PR HEAD 一致。
- 对照最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 53 个提交、落后 0 个提交；当前差异仅为审查日志。
- 本轮检查进程终止与启动恢复的交界，重点核对 Direct Download 的 staging 文件、任务输出目录、任务记录与历史记录的提交顺序，以及现有恢复 / 清理测试。仅追加本日志。

### 新增发现

#### P3 — Direct Download 在进程突然终止后可能遗留 .part 暂存文件，重试会另建目录而不会回收旧文件

- 生产下载路径由 SteamAnonymousDownloadTaskHandler.execute() 先调用 DownloadOutputDirectoryCleanup.createUniqueDirectory() 为单条任务预留 Documents/Downloads 下的独立任务目录，再把该目录名传给 DownloadManager.download(outputDirectoryName:)。DownloadManager 在该任务目录内创建 .workshop-download-<UUID>.part 文件，URLSession delegate 将收到的数据直接写入该暂存文件；只有 transfer 成功后才把它 move 为最终文件名。
- 正常错误路径由 DownloadProgressDelegate.urlSession(_:task:didCompleteWithError:) 关闭 FileHandle 并尝试删除 stagingFileURL；任务取消时 DownloadManager 的 cancellation handler 会取消 URLSessionDataTask，并等待 delegate continuation 结束。因而网络错误或正常收到取消回调时，现有清理逻辑可以工作。
- 但 .part 的删除依赖当前进程中的 URLSession delegate 回调。若应用进程在下载过程中崩溃或被系统 / 用户强制终止，当前进程内的 delegate 与 continuation 已不存在，不能依赖 didCompleteWithError() 随后执行；现有代码没有把 staging 路径或任务输出目录持久化到 DownloadTaskRecord，也没有在启动恢复时扫描并回收该类暂存文件。
- ContentView.loadApplicationState() 调用 loadDownloadHistory() 与 taskStore.recoverAfterRelaunch()，然后协调 completed task 和 history；它没有执行 Downloads 目录扫描。DownloadTaskStore.recoverAfterRelaunch() 对没有精确匹配完成历史的 running 任务只写入 interrupted 状态与“重新执行时从头下载”的说明，不读取文件系统，也不清理旧任务目录。当前 DownloadOutputDirectoryCleanup.removeIfEmpty() 只对空目录执行非递归 rmdir；含有 .part 文件的目录不会被移除。
- 用户从 interrupted 状态重试时，handler 再次以条目标题 / PublishedFileID 生成基础目录名并调用 createUniqueDirectory()。旧目录因为仍含 .part 文件而不是空目录，POSIX mkdir 会遇到 EEXIST；分配器随后改用带随机 UUID 后缀的新目录。旧 .part 文件因此不会被覆盖或自动回收，且没有历史记录行指向它；重复强制退出 / 重试可能累积多个孤立目录并占用 Documents 空间。删除 interrupted task 记录也只删除 task ledger 项，不会清理该非空目录。
- 现有 runDirectDownloadCancellationProbe() 验证的是同一进程中用户取消后，delegate 回调删除 .part 的正常路径；测试使用未指定 outputDirectoryName 的 DownloadManager()，staging 文件位于 Downloads 顶层。directDownloadStagingFiles() 也只枚举 Downloads 的直接子项，不递归检查生产 handler 使用的任务子目录。没有发现模拟进程突然终止、恢复 running task 并核对嵌套任务目录残留的测试。
- 建议：在启动前为每个任务目录建立可持久化的任务归属标记 / journal，并将明确的 staging 路径或目录标识关联到 task UUID；启动恢复时只对可验证为本应用创建、且所属任务已 interrupted / 不再运行的目录执行受限清理。至少应安全移除已知 .part 文件，再仅在目录确实为空时调用 rmdir；不能对 Downloads 任意目录递归删除，也不能仅凭目录名称猜测所有权。另一选择是让 staging 始终位于有独立所有权标记的专用临时根目录，并在恢复时按 journal 做幂等清理。
- 建议增加生产路径级回归测试：在任务专属子目录中预置 .workshop-download-<UUID>.part 与 running task 记录，模拟新进程启动 / recoverAfterRelaunch()，验证只清理该 task 所拥有的暂存文件；同目录放入非跟踪用户文件时必须保留目录及该文件；重试时不应继续累积孤儿目录。现有正常取消测试仍应保留，确保 delegate cleanup 不退化。

### 与既有问题的边界

- Round 1 已记录的 P2“Steam Depot 多文件发布不是进程崩溃原子操作”关注 SteamDepotFileWriter 逐个发布最终文件、在进程终止后无法执行 rollback，以及可能遗留完整 / 部分 SteamPipe 任务目录。本轮 P3 关注另一条独立的数据路径：普通 Direct Download 的 URLSession .part 暂存文件在任务完成 move 之前因进程终止而失去 delegate 清理机会。两者涉及不同 writer、不同文件形态和不同清理入口，不重复登记同一个实现缺陷。
- Round 10 已记录的 P2“启动恢复在历史读取或任务恢复失败后不会在本次进程重试”关注恢复标记过早置位、历史 I/O 故障导致状态误判；本轮即使假设历史读取和任务状态恢复均成功，Direct Download .part 仍不会被扫描或清除，故不是该 P2 的重复表述。
- Round 52 已确认的 Direct Download 正常错误 / 正常取消回滚只覆盖 delegate 能执行的当前进程路径；本轮补充的是进程突然终止这一不同生命周期边界。

### 其他恢复路径复核与执行边界

- 当前 task ledger 只保存 task UUID、来源、工坊身份、method、状态、attempt、错误信息及可选 Steam branch / manifestID；没有输出目录名或 staging 文件路径。成功历史保存后，task UUID + source + sourceItemID + AppID + PublishedFileID 的精确匹配可将 running 恢复为 completed；缺少历史时保守恢复为 interrupted。
- 已确认启动恢复对 queued / running 的状态处理有明确回归测试，且成功历史匹配要求 task UUID 和来源身份一致；没有发现不同 Mod / 不同来源的历史误认领为本任务成功。历史读取失败触发的误标与不重试问题仍按既有 P2 处理。
- 本轮没有发现新的 deadline 持久化 / 重启执行机制；目前任务 deadline 本身尚未实现。当前进程终止后把原 running task 作为 interrupted、由用户显式从头重试，是现有产品路径；本轮不把“应用没有自动恢复网络下载”单独视为缺陷。
- 本批为源码、历史审查记录和现有测试断言静态核对；没有运行 CI、模拟器或 iPad 实机测试，没有杀进程实测 .part 是否残留，也没有运行新的故障注入。结论是从 staging 写入与启动清理缺失的代码路径推导，不声称已实机复现。
- 本批仅追加审查日志；没有修改应用源码、测试、工作流、main、分支名、仓库权限或可见性。PR #2 保持 Draft / Open / Unmerged。


## 2026-12-25 续审批次（五十四）

### 审查基线与范围

- PR #2 HEAD（写入前）：fdf670da86a573f6ff9bbeafad7c168ea6ff12ad；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / Open / Unmerged，分支 HEAD 与 PR HEAD 一致。
- 对照最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 54 个提交、落后 0 个提交；当前差异仅为审查日志。
- 本轮检查 Direct Download、SteamPipe 和 Supply Station DIRECT / UGC 完成时，最终文件发布、历史记录持久化、任务状态更新三者之间的先后顺序与恢复证明。仅追加本日志。

### 文件发布与历史记录的提交顺序复核（补充既有风险，不重复登记）

- Steam 匿名 Direct Download 的顺序是：DownloadProgressDelegate 在 URLSession 传输结束后将 .part 文件 move 为最终文件名；DownloadManager.download() 检查取消状态并返回最终 URL；SteamAnonymousDownloadTaskHandler.execute() 随后调用 DownloadHistoryStore.record() 写入历史。
- Steam 匿名 SteamPipe 的顺序是：SteamDepotFileWriter 完成 staging / 文件发布后，downloadAndSaveDepot() 返回已发布文件 URL；handler 随后才调用 DownloadHistoryStore.record()。Supply Station DIRECT 也先由 DownloadManager 发布最终文件，Supply Station UGC 则由 SteamDepotFileWriter 发布文件；两种路径均在资源完成后才执行 historyStore.record()。
- 因此，在最终文件已发布、但历史记录尚未原子写入的短暂窗口内发生进程终止，文件可能已存在但没有 history entry。task ledger 此时仍是 running；启动恢复找不到精确 taskID / source / sourceItemID / AppID / PublishedFileID 历史匹配，会将该记录标记为 interrupted。当前恢复流程不会根据任务目录内容重建历史，也不会识别并回收此时已完整发布的文件。用户重新执行时，createUniqueOutputDirectory() 为重试分配另一个空目录，旧的完整文件可能继续留在 Documents/Downloads 中而不出现在下载历史里。
- 历史记录成功写入后，ContentView 才在 handler 返回后把任务状态转换为 completed。这一顺序是合理的：若进程恰好在 historyStore.record() 成功、但 taskStore.transition(.completed) 前退出，启动恢复可以通过 history entry 中的 downloadTaskID 和精确来源身份将 running 任务恢复为 completed。现有 testDownloadTaskHistoryRecovery / testDownloadTaskStore 已验证精确 taskID、source、sourceItemID、AppID 和 PublishedFileID 匹配；不同任务、legacy 无 taskID 历史和跨来源历史均不能误认领。
- DownloadHistoryStore.record() 在校验文件位于 Documents、为普通文件且路径安全后，构建带 taskID 的 entry，并通过 Data.write(options: .atomic) 保存历史索引。该原子写入保护历史文件本身，但它与前面的文件 move / Depot 多文件发布仍不是一个跨文件系统对象的原子事务；这不能消除两步之间的进程终止窗口。
- 本轮没有将上述短暂窗口另立为 P3：Round 1 的 P2“Steam Depot 多文件发布不是进程崩溃原子操作”已明确记录“所有文件已落盘、历史尚未写入”可能留下完整而未索引的目录。本轮确认同一提交顺序还存在于 Direct Download 和 Supply Station DIRECT / UGC，但根因仍是“最终输出发布与历史索引缺少统一的崩溃恢复事务”，建议将该 P2 的修复验收范围扩展到所有 handler，而不是按来源重复编号。
- Round 53 的 P3 .part 暂存文件问题仍然不同：它发生在 Direct Download 最终 move 之前，留下的是未完成响应体；本轮确认的是 move / SteamPipe 发布成功之后、history entry 写入之前可能遗留完整输出。两者清理策略也不同：前者应处理已登记 staging file；后者需要持久化发布意图 / 输出目录归属，并在恢复时安全地核对文件是否完整及是否可重新建档。
- 建议为该既有 P2 增加跨组件事务 / 恢复协议：任务开始前持久化 task UUID 与专属输出目录归属；文件完成后先写入可恢复的 published / awaiting-history 记录，随后提交 history entry，最后标记任务 completed；启动时对未完成的发布意图按 task UUID 幂等核对文件路径、常规文件类型与必要完整性信息，选择安全补建历史或清理本次输出。不要只按条目标题 / PublishedFileID 匹配目录，也不要盲目递归删除 Downloads 下未登记目录。
- 回归测试应分别模拟：文件发布后、history atomic save 前终止；history save 成功后、task completed 转换前终止；history save 明确失败但进程继续运行；重启后重复恢复两次。断言不会误标完成、不会丢失用户文件、不会产生不可追踪的重复副本，且恢复操作具有幂等性。

### 其他复核与执行边界

- 本轮确认 task ledger 的完成恢复依赖精确 task ID 和来源限定身份；历史记录不单凭同一 PublishedFileID 或相同 Mod 名称认领另一次任务。失败 / 取消 / interrupted 重试会增加 attempt 并分配新 queueOrder，但沿用原任务 UUID。
- 现有测试覆盖任务状态恢复、历史 ID / 来源匹配、成功 DIRECT / UGC 传输与 history entry 创建；未发现模拟“发布后进程死亡、history 保存前”并在新进程恢复的跨组件故障注入测试。
- 本批为当前分支源码、审查日志和测试断言的静态检查；没有运行 CI、模拟器或 iPad 实机测试，也没有执行进程终止 / 文件系统故障注入。结论不表示真实设备已复现该崩溃窗口。
- 本批仅追加审查日志；没有修改应用源码、测试、工作流、main、分支名、仓库权限或可见性。PR #2 保持 Draft / Open / Unmerged。


## 2026-12-25 续审批次（五十五）

### 审查基线与范围

- PR #2 HEAD（写入前）：9f39d71889ad2fc10926e294d758f41fb184527e；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。写入前 PR 为 Draft / Open / Unmerged，分支 HEAD 与 PR HEAD 一致。
- 对照最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 55 个提交、落后 0 个提交；当前差异仅为审查日志。
- 本轮围绕失败 / 取消 / interrupted 任务重试、任务 UUID 与 attempt 的关系、每次输出目录预留、历史删除 journal 和 relativePaths 所有权核对。重点确认是否有已知 P3 之外的新路径重叠、旧目录误删或重试任务重复认领历史。仅追加本日志。

### 本轮结论：没有发现新的独立缺陷

- DownloadTaskStore.transition(id:to:.queued) 在失败 / 取消 / interrupted → queued 时沿用原 task UUID 和原任务身份字段，attempt 加一并重新分配 queueOrder；任务进入队列后再转为 running。完成任务不能直接转回 running。ContentView.retryDownloadTask() 只调用该状态转换，不另外创建一个不同身份的任务记录。
- SteamAnonymousDownloadTaskHandler 在 Direct Download 与 SteamPipe 开始文件输出前，均调用 DownloadOutputDirectoryCleanup.createUniqueDirectory() 为本次执行原子预留 Documents/Downloads 下的新目录。SupplyStationDownloadTaskHandler 的 DIRECT / UGC 也调用相应原子目录预留 helper。若前一次尝试的目录仍存在（无论含有文件还是非空子目录），mkdir 返回 EEXIST，分配器会使用 UUID 后缀另建目录，不会复用、覆盖或清空旧目录。
- 因此，同一个 task UUID 的不同 attempt 可以对应不同的输出目录；成功历史 entry 记录的是本次成功返回的 fileURLs 对应的相对路径，而不是仅依赖 task UUID 推算目录。重试之前遗留的 .part / 已发布但未入历史的文件不会因新 attempt 自动复用；这些孤儿输出仍属于 Round 53 / Round 54 已记录的异常终止清理与发布恢复问题，本轮不重复登记。
- DownloadHistoryStore.record() 在单个 entry 内拒绝重复 relativePaths，并通过 relativeFileInfo() 检查 Documents 边界、每级路径均为真实目录 / 普通文件、拒绝 symlink，再存储相对路径；但 loadEntries() 的 isValidEntry() 只逐条校验单条记录，未在整个历史集合上建立相对路径全局互斥约束，record() 也未拒绝与已有 entries.relativePaths 重叠的路径。
- DownloadHistoryStore.remove() 先将 entryID 与该 entry 的 relativePaths 写入 pending-deletion journal，然后 finishPendingDeletion() 按这些路径删除文件，清理仅剩空目录，更新 history index，最后清除 journal。finishPendingDeletion() 不查询其他 entry 是否仍引用相同 relativePath。因此，若历史账本中存在跨记录路径重叠，删除任意一条记录仍可能删除另一条记录所引用的文件。
- 上述跨记录路径所有权缺口已作为条件性 P3 在此前审查批次登记。本轮再次核对测试与生产 handler：testDownloadHistoryStore() 覆盖删除一条记录时保留另一条独立路径文件、保留同目录未跟踪文件；四种正常生产下载路径均通过独立目录预留，未找到正常 UI / handler 会让两个不同任务自然获得同一个输出相对路径的调用路径。故本轮不重复登记、不扩大为已发生的数据丢失。
- 用户删除历史时，ContentView.deleteDownloadHistory() 先调用 HistoryStore.remove()；成功后移除对应 entry 的 ZIP archive，并调用 reconcileCompletedTasksWithHistory() 移除不再有历史依据且没有 history-warning 的 completed task ledger record。失败 / cancelled / interrupted task 的删除路径只删 task ledger record，不会主动递归删除 Downloads 文件；完成任务的历史删除路径与终态任务记录删除路径保持分离。
- retry 保留相同 task UUID 但 attempt 递增；启动恢复用 task UUID + source + sourceItemID + AppID + PublishedFileID 匹配历史。正常执行中，只有 handler 完成文件发布及 history record 后才返回成功，调用方随后才写 task completed。未发现正常可达路径让已存在上一轮成功历史的任务又变为 failed / cancelled / interrupted 并重新重试，从而让同一 task UUID 的旧历史错误认领一个新的 attempt。若将来新增“已完成任务可重试”或中途保留成功历史的重试语义，应为每次 attempt 增加明确 attempt ID，并把它纳入 history recovery identity；当前实现不需要另立问题。
- 本轮确认的已知边界：Round 53 的 Direct Download .part 崩溃残留，Round 54 的输出发布与历史提交窗口，及此前跨记录 relativePath 重叠 P3 均尚未修复；本轮只复核其相互关系，未将同一根因拆分成新编号。

### 测试与执行边界

- 已静态核对 DownloadTaskStore.enqueue()/transition()/remove()/removeCompleted()、ContentView.retryDownloadTask()/deleteDownloadHistory()、DownloadHistoryStore.record()/loadEntries()/relativeFileInfo()/remove()/finishPendingDeletion()、Steam / Supply Station handler 的输出目录预留，以及 testDownloadTaskStore() / testDownloadHistoryStore() 的重试与删除断言。
- 现有测试没有直接构造两条不同历史记录引用同一相对路径的冲突 fixture；这一缺口属于此前已登记的跨记录路径所有权 P3 的测试范围，不是新缺陷。
- 本批没有运行 CI、模拟器或 iPad 实机测试，也没有注入并发历史写入、同路径冲突或重试中进程终止故障。结论仅限静态调用链和测试断言检查。
- 本批仅追加审查日志；没有修改应用源码、测试、工作流、main、分支名、仓库权限或可见性。PR #2 保持 Draft / Open / Unmerged。


## 2026-12-29 续审批次（五十六）

### 审查基线与范围

- PR #2 写入前 HEAD：a06c6d690ece3ac6e6b58a6ab6e5c9aeb9099ec3；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。PR 为 Draft / Open / Unmerged，PR head、分支 ref 与预期 HEAD 一致。
- 相对最后一次应用代码测试基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 56 个提交、落后 0 个提交；对比差异仅为审查日志。
- 本轮检查 DownloadHistoryStore / DownloadTaskStore 的整表读改写、原子保存、删除 journal 重放、ContentView 的历史刷新 / 删除 / 任务更新入口，以及 SwiftUI Scene / actor 隔离。目标是确认是否存在当前生产路径可达的并发覆盖、journal 与新记录交错，或任务 UI 状态与持久化状态静默分离。仅追加审查日志。

### 存储读改写与执行器隔离

- DownloadHistoryStore 与 DownloadTaskStore 都是无内部锁的值类型；load / record / remove / transition / enqueue 等方法通过读取完整 JSON 数组、在内存修改、再用 Data.write(options: .atomic) 替换整个文件。原子写入避免读者看到半写入的 JSON，但它本身不提供跨调用实例 / 跨进程的读改写互斥；两个真正并发的独立写入者若各自从同一旧快照开始，理论上仍可能互相覆盖更新。
- 当前代码中的历史写入来自 SteamAnonymousDownloadTaskHandler 与 SupplyStationDownloadTaskHandler；协议、两个 handler 和 DownloadTaskExecutor 均标记为 @MainActor。历史读取和删除入口位于 ContentView 的 onAppear / refreshable / UI 操作；任务账本读取、入队、转换、删除和启动恢复也由 ContentView 的 UI 操作与 @MainActor queue worker 调用。
- 上述 store 方法均为同步函数；其整段 read → modify → atomic save，及 history journal 的写入 → 文件删除 → index save → journal clear 过程内部没有 await。当前已发现的生产调用点因此在同一主 actor 上串行执行，不会在这些同步事务中途切换到另一个同 actor 的 store 调用。下载网络 await 发生在任务执行过程的外层；真正 record() 时会重新 load() 并再次检查 capacity，而不是只依赖下载开始前的 ensureCanRecord() 预检。
- ContentView 的任务队列 worker 和 executeQueuedTask() 显式标记 @MainActor；startQueueWorker() 通过 activeDownloadTask 防止同一 ContentView 实例重复启动 worker。handler 在网络 await 前后仍保持 @MainActor 隔离，historyStore.record() 是文件发布完成后的同步提交步骤。
- ContentView.updateDownloadTask() 先调用 taskStore.transition() 持久化状态，再 reload() 更新 UI；任一步失败都会设置 taskStoreError。队列在 transfer 返回后检测到该错误会停止继续 drain，不会把存储失败当作成功并无提示地推进下一任务。若 transition 的原子写入已成功、紧随其后的 reload 暂时失败，磁盘状态仍已提交，UI 会显示状态错误；下一次成功读取或重启恢复可重新取得持久化状态。该路径属于可见错误，不构成本轮新增的静默状态丢失问题。
- historyStore.load() 先读取索引，再读取 pending-deletion journal；若 journal 存在，则完成受限删除事务、更新索引并再次读取索引后才返回。record() 先调用 load()（因此会先完成待处理删除）再追加新 entry；remove() 也先调用 load()，再持久化本次删除意图。当前同步主 actor 调用之间没有可观察到的 journal / record 交错窗口。
- 已知“跨调用实例缺少统一文件锁”仍是存储类型本身的防御性限制：若未来有非 MainActor 后台写入者、应用扩展、额外进程或新的并发调用入口，完整 JSON read-modify-write 可能发生 lost update；journal 多阶段操作也需要共享互斥。当前没有找到这类第二写入者的生产调用路径，因此本轮不把既有风险重复登记为新缺陷，也不声称存储层已具备跨进程安全性。

### 多窗口路径专项核对

- App 入口确实使用 SwiftUI WindowGroup，并且每个 ContentView 实例有独立的 @State didRestoreTaskState / activeDownloadTask；若同时存在多个 scene，各实例各自 onAppear 调用 recoverAfterRelaunch()，就可能把另一实例正在执行的 running / queued 任务误判为上次进程退出后遗留任务。这条触发条件值得检查，但不能只凭 WindowGroup 认定当前 iPad app 已启用多窗口。
- 当前目标在 iOS 16、iPhone/iPad 构建中使用显式 WorkshopDownloader/Info.plist，且 project.pbxproj 将 GENERATE_INFOPLIST_FILE 设为 NO。该 Info.plist 没有 UIApplicationSceneManifest / UIApplicationSupportsMultipleScenes；Apple 文档说明 iPadOS 同时多窗口需要 UIApplicationSupportsMultipleScenes=true。因此当前配置没有启用 iPad 多窗口，本轮不将“第二个 ContentView scene 运行启动恢复”登记为现存可达缺陷。
- 若未来明确启用多窗口，必须把恢复流程提升为应用级单次协调，而非每个 ContentView scene 各自运行；并应共享唯一任务 worker，或显式让 scene 只观察账本、不执行全局启动恢复。该建议是未来启用多窗口时的验收条件，不代表当前已触发。

### 本轮结论与测试边界

- 当前生产调用点未发现可达的同步 store 写入并发、history journal 重放与 record 交错、或任务状态写入失败后被静默忽略的新缺陷。
- 现有 store 仍没有跨进程文件锁 / 事务协调；此防御性边界此前已有记录，本轮只确认当前主 actor 调用路径。历史刷新恢复后未同步协调 completed task / ZIP registry 的既有 P3 仍然存在，本轮不重复登记。
- 本批为静态源代码和调用路径审查；没有运行 CI、模拟器、iPad 实机测试、并发压力测试或故障注入。没有实证结论声称覆盖多进程并发场景。
- 本批仅追加审查日志；未修改应用源码、测试、工作流、main、分支名、仓库权限或可见性。PR #2 保持 Draft / Open / Unmerged。
## 2026-12-29 续审批次（五十七）

### 审查基线与范围

- 写入前 PR #2 / feature branch HEAD：4b80d5a814ac6f375f27b1c3bcf88b1647242939；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97；PR 为 Draft / Open / Unmerged，PR head、branch ref 与 pull ref 三者一致。GitHub 当前返回 mergeable=true。
- 相对最后一次应用代码 CI 基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 57 个提交、落后 0 个提交；唯一差异是本审查日志。写入前日志 blob：2cb154e8a613d96a9ed9f4d7fdfd1a451ff10b67。
- 本轮复查历史删除 journal 的持久化顺序、崩溃后重放、ContentView 刷新路径、completed task ledger 的协调，以及 ZIP export registry 与临时归档文件的清理。目标是确认此前 P3 是否已修复，以及是否存在不同根因的新缺陷。仅追加本日志。

### 删除事务和恢复重放

- DownloadHistoryStore.remove() 先读取并完成任何旧 journal，再将目标 entry ID 与 relativePaths 写入 pending-deletion journal；随后 finishPendingDeletion() 校验 journal entry ID 和 relativePaths 与当前索引一致，再逐条调用 existingFileURL() 检查 Documents 边界、真实目录/普通文件及 symlink，删除已存在文件并执行非递归空目录清理。
- 删除阶段遇到文件已不存在时会跳过；这使“文件已删除、索引保存失败”后的 journal 重放具备幂等性。文件删除和目录清理完成后才保存过滤后的历史索引；只有索引原子保存成功后才清除 journal。若中途失败，journal 保留，下一次 load() 可继续执行。
- 若 journal 对应 entry 已不在索引中，finishPendingDeletion() 会清除 journal 并返回当前 entries；若 entry 仍存在但相对路径不匹配，则拒绝执行。没有发现 journal 可将任意路径作为删除目标、重复删除导致异常，或在此路径新增的符号链接跟随问题。
- ZIP 创建在 detached task 中执行；完成后回到主 actor，只有 downloadHistory 仍包含所属 entry ID 才会登记分享 URL，否则会尝试删除刚生成的 ZIP。正常删除成功路径会移除 registry 映射、尝试删除 ZIP，并调用 reconcileCompletedTasksWithHistory()。

### 既有 P3 复核：仍未修复，不重复登记

- 当前 ContentView 的 .refreshable 仍只调用 loadDownloadHistory()。该函数成功读取/恢复 historyStore journal 后，只更新 downloadHistory 并清除 historyLoadError；没有调用 reconcileCompletedTasksWithHistory()，也没有按当前有效 history ID 集合清理 exportedArchives。
- 因此，若同一会话中的 deleteDownloadHistory() 在 journal 已写入且源文件已删除后，因历史索引保存或 journal 清除失败而抛错，界面会保留原内存历史和 ZIP registry。随后用户拉动历史列表刷新，historyStore.load() 可以完成 journal 重放并移除历史条目，但该刷新路径仍不会清理 completed task ledger 记录或已注册 ZIP。ZIP 文件可能继续留在 temporaryDirectory，占用临时空间且已失去历史行引用。
- 应用启动路径会在 loadDownloadHistory() 后执行一次 task recovery / reconcile；上述问题针对的是同一 ContentView 生命周期中“删除失败 → 后续 refresh 恢复”的路径。ZIP registry 是 ContentView 的 @State，重启后不会恢复其映射；进程终止遗留临时 ZIP 的清理问题仍是此前独立登记的 orphan-export P3，不与本条混为一谈。
- 该缺陷已在早期审查批次登记为条件性 P3，本轮确认当前源码仍未修复，不新增编号、不重复追加 issue。

### 新问题筛查与测试边界

- 未发现与既有刷新恢复 P3 不同根因的新增 P2 / P3。历史 Store 的 journal 顺序、缺失文件重放、路径校验和导出完成后的 history-ID 二次检查仍然有效；没有将正常删除成功路径误报为不安全删除。
- testDownloadHistoryDeletionRecovery 覆盖 Store 层 journal 重放；testDownloadArchiveExportRegistry 与 testDownloadArchiveExporter 分别覆盖 registry 和 ZIP 结构 / 完整性。现有测试没有覆盖 ContentView 的“删除失败 → 刷新恢复 → completed task 与 ZIP registry 清理”跨组件流程，仍是已知测试缺口。
- 本轮为静态源代码和调用路径复核，没有运行 CI、模拟器、iPad 实机测试、文件系统故障注入或 UI 自动化。没有把历史 CI 成功误称为本轮回归测试。
- 本轮仅追加审查日志；不修改应用源码、测试、工作流、main、分支名、PR 状态、仓库权限或可见性。PR #2 保持 Draft / Open / Unmerged。
## 2026-12-29 续审批次（五十八）

### 审查基线与范围

- 写入前 PR #2 / feature branch HEAD：3ad662cdeda7ed332896bd869d128a384d358f9c；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。PR head、branch ref、pull ref 一致，PR 为 Draft / Open / Unmerged。写入前审查日志 blob：bc9d9d90ea0aa03b9bbdc21a27503d9f34b18616。
- 相对应用代码 CI 基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 58 个提交、落后 0 个提交；唯一差异文件仍是审查日志。
- 本轮检查前置依赖图准备、批量入队、计划快照创建/恢复、任务身份关联、流程卡片状态计算，以及任务容量回收后是否能准确反映前置结果。仅追加本日志。

### 入队与身份关联核查

- DownloadPrerequisiteResolver 在排队前按 source + appID + publishedFileID 匹配历史和 queued/running 任务；Steam 与 Supply Station 的同 ID 条目仍按来源隔离。preparePrerequisiteDownload() 对 Supply Station 前置重新请求同一来源 descriptor，对 Steam 前置重新获取 Steam details 并选择可用下载方式。
- queueMissingPrerequisitesAndCurrent() 在网络准备阶段完成后重新执行 resolver，避免把准备期间刚完成或刚排队的前置重复入队；再按依赖图顺序加入缺失前置，最后加入父 Mod。队列任务写入是同步 MainActor 调用，当前循环没有 await，因此 worker 不会在这段同步批量入队循环中途抢先执行。
- 本轮未发现新的 source / appID / PublishedFileID 身份串线，也没有发现正常调用路径把一个来源的前置 descriptor 用作另一来源下载授权。
- 批量入队仍然是多个独立 taskStore.enqueue()，中途失败不会回滚已成功入队的前置；这是此前已登记的非原子批量入队问题，本轮不重复编号。前置计划持久化失败后仍继续入队、且错误没有形成可靠用户提示的问题，也属于此前已登记的计划持久化错误处理问题。

### 既有 P3 补充：任务账本回收会丢失前置子任务结果

- WorkshopPrerequisiteDownloadPlanView 只接收 plan、tasks 和下载进度，不接收 downloadHistory。latestTask() 按 source + appID + publishedFileID 从任务账本查找最新记录；rowStatus() 在未命中本地可用快照 / 跳过 / 未核实分支后，只能根据该任务记录显示排队、下载、完成、失败、取消或中断。任务记录缺失时，已核实计划会显示“尚未加入队列”。
- DownloadTaskStore.enqueue() 到达 maximumEntries 时，可自动回收失败、取消、中断任务，以及没有 history-warning 的 completed 任务。回收只删除任务账本记录，不删除 DownloadHistoryStore 历史记录或下载文件。
- 因此，当某前置子任务已经成功下载并写入历史，但其 completed task record 后来因任务容量压力被回收时，若该项目创建计划时并不在 locallyAvailableIDs 快照中，流程卡片将失去其成功状态，并可能退回“尚未加入队列”。同理，失败的前置任务记录被回收后，hasFailedPrerequisite() 不再能识别该失败；父 Mod 即使随后完成，流程摘要也可能不再显示“有前置未完成”。
- 该情形要求任务账本达到容量压力，并且前置任务的终态记录被回收；它不会删除已下载文件或历史，也不代表下载本身失败。它会使仍显示的流程卡片丢失前置完成/失败结果，可能误导用户对整个依赖流程的判断。
- 这与审查日志早期已登记的“任务记录被回收后，前置流程卡片失去终态状态”的根因相同：计划没有持久化各个前置任务的 task UUID / attempt / 最终结果，也没有在流程视图中以历史条目补足已完成状态。本轮仅补充子任务状态行和失败摘要的影响范围，不重复登记新的 P3。
- 既有的 locallyAvailableIDs 静态快照、10 项计划淘汰、依赖图 100 项与任务账本 100 条不匹配，均再次确认仍未修复；它们彼此影响不同，但都已有独立记录，本轮不重复编号。

### 测试覆盖与结论

- 已检查 testDownloadPrerequisiteResolver、testPrerequisiteDownloadPlanStore、testDownloadTaskStore、testDownloadTaskCompletionRecovery 与 testCompletedTaskHistoryMatchesSource 的调用注册和相关断言。现有测试分别覆盖 resolver 的本地/排队判定、计划存储约束、任务容量回收与任务恢复，但没有 ContentView 流程卡片集成测试验证“前置任务终态记录被回收后，仍能通过历史/持久化结果恢复状态”。
- 当前工程没有 XCTest / UI 自动化目标；本轮为静态代码和调用路径审查，没有运行 Smoke Tests、CI、模拟器、iPad 实机或任务账本容量故障注入。
- 未发现超出既有 P2 / P3 清单的独立新缺陷。上述子任务结果丢失仅作为既有任务账本回收 P3 的补充说明。
- 本轮仅追加审查日志；未修改应用源码、测试、工作流、main、分支名、PR 状态、仓库权限或可见性。PR #2 保持 Draft / Open / Unmerged。
## 2026-12-29 续审批次（五十九）

### 审查基线与范围

- 写入前 PR #2 / feature branch HEAD：a1e649df7a50d9df85469910a62008fa697107c3；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。PR head、branch ref、pull ref 一致，PR 为 Draft / Open / Unmerged。写入前审查日志 blob：12b5831ca41487246e6ba1f4d0967a474e5adca7。
- 相对最后一次应用代码 CI 基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 59 个提交、落后 0 个提交；唯一差异仍为本审查日志。
- 本轮检查前置准备失败、部分入队后的再次检查/重试、用户取消传播、队列 worker 收尾、任务状态转换及持久化失败后的恢复路径。只读审查，并与既有“批量入队非原子”“计划保存失败”和“启动恢复失败不重试”问题排重。

### 取消和普通重试路径

- UI 的“取消当前下载”只调用 activeTransferTask.cancel()；队列 worker 本身继续等待该 transfer 收尾，随后按 FIFO 读取下一条 queued task。executeQueuedTask() 将 Task cancellation / CancellationError / URLError.cancelled 标记为 cancelled；失败任务则标记 failed。对前置子任务取消或失败后仍继续尝试后续前置和父 Mod，是当前 UI 文案明确描述的行为，本轮未将其误判为取消整个依赖图。
- DownloadTaskStore 只允许 queued → running / cancelled、running → completed / failed / cancelled / interrupted，以及 failed / cancelled / interrupted → queued。重试会递增 attempt 并更新 queueOrder，排到现有队列末尾；不会复用已完成状态直接启动，也不会更换原 task UUID / 来源身份。现有 testDownloadTaskStore 覆盖状态转换、取消、FIFO 与重试顺序。
- queueMissingPrerequisitesAndCurrent() 在开始入队前先准备缺失前置；开始入队后逐个独立保存前置，最后加入父 Mod。中途写入失败不会回滚已入队项；这属于早已登记的 P2“前置批量入队不是原子操作”。计划持久化错误仍只记录到 prerequisitePlanStoreError、但不会可靠地阻止后续入队，也属于既有 P2。本轮不重复登记。

### 新增条件性 P3 — 重试状态已提交、随后账本读取失败时，任务会留在 queued 且本会话没有恢复入口

- ContentView.retryDownloadTask() 的顺序为：先调用 taskStore.transition(id:to:.queued) 持久化重试状态；再调用 taskStore.load() 刷新 downloadTasks；只有两步均成功才清除 taskStoreError 并调用 startQueueWorker()。catch 分支只显示错误，不重新读取任务账本，也不启动 worker。
- 因此，如果第一次 transition 已成功写入磁盘，但紧随其后的 taskStore.load() 遇到一次性读取错误，磁盘记录已经是 queued，而当前内存中的 downloadTasks 仍保留点击前的 failed / cancelled / interrupted 状态。界面仍显示旧的“从头重试”按钮，且没有独立的任务账本刷新 / 重新启动队列入口。
- 用户再次点击该按钮时，transition() 会重新读取磁盘，发现状态已经是 queued；queued → queued 不在 isAllowedTransition() 中，因而返回 invalidTransition。catch 再次只显示错误，仍不会调用 startQueueWorker()。任务记录既不能通过当前 UI 的删除操作移除（remove() 只接受 failed / cancelled / interrupted），也不会由下载历史列表的 .refreshable 刷新，因为该刷新只调用 loadDownloadHistory()。
- 在没有其他下载入队的情况下，activeDownloadTask 已结束且没有 worker 会继续消费该 queued 任务。后续成功入队一个新任务会调用 startQueueWorker() 并可能顺带消费它；或者重启应用后 recoverAfterRelaunch() 会把遗留 queued 任务改为 interrupted，再由用户重试。因此此问题会使任务在当前会话中卡住，需要额外动作恢复，但没有证据表明它会删除已下载文件或破坏任务身份。
- 同一层队列也有相关边界：若 executeQueuedTask() 最初的 queued → running 状态写入失败，catch 分支仍尝试把记录转换为 failed；由于 queued → failed 不允许，该次状态更新也会失败并设置 taskStoreError，drainDownloadQueue() 随后停止。磁盘中的 queued 项只能等待后续 worker 重新启动或启动恢复转换为 interrupted。该路径与上述重试后读失败都说明状态 I/O 失败后缺少本会话任务账本重新协调入口；本轮作为同一 P3 的次级触发条件记录。
- 定级 P3（条件性）：需要任务账本的某次读写出现短暂 I/O 故障，正常存储路径不受影响；但一旦命中，已有持久化状态与 UI 状态分离，当前重试操作无法自行恢复。建议将“状态变更成功 + 刷新失败”区分为已提交状态，并在下一次可读时重新协调 / 启动 worker；同时为 worker 开始时的 queued → running 失败保留 queued 状态而不再尝试非法 queued → failed 转换。
- 现有 testDownloadTaskStore 覆盖 Store 层状态转换与 FIFO，但没有覆盖 ContentView.retryDownloadTask() 中 transition 成功、随后的 load 失败这一两阶段故障，也没有测试 queued → running 写入失败后是否能在本会话重新恢复队列。当前工程没有 XCTest / UI 自动化目标；本轮未运行 Smoke Tests 或故障注入。

### 本轮结论与执行边界

- 未发现新的来源身份串线、取消误标完成、取消当前任务误删除后续队列项，或重试时旧 task UUID / Steam branch / manifest 选择丢失。
- 新增 1 项条件性 P3：状态转换已提交但后续账本刷新失败时，UI 与磁盘任务状态分离，队列 worker 不会在本会话自动恢复。它不同于既有批量入队部分成功，也不同于应用启动时 didRestoreTaskState 过早置位的历史恢复 P2。
- 本轮为静态源代码、现有 Smoke Test 注册和历史审查记录核对；没有运行 CI、模拟器、iPad 实机测试、I/O 故障注入或网络取消实验。该发现是从明确的调用顺序与状态转换表推导，不声称已实机复现。
- 本轮仅追加审查日志；未修改应用源码、测试、工作流、main、分支名、PR 状态、仓库权限或可见性。PR #2 保持 Draft / Open / Unmerged。
## 2026-12-29 续审批次（六十）

### 审查基线与范围

- 写入前 PR #2 / feature branch HEAD：cee0021cdb86537984ef31c78b6c1e560a8f079e；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。PR head、branch ref、pull ref 一致，PR 为 Draft / Open / Unmerged。写入前审查日志 blob：ea6b98fe43950a2153b6e6c0304513b35fd734e4。
- 相对应用代码 CI 基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 60 个提交、落后 0 个提交；唯一差异文件仍为本审查日志。
- 本轮复核 recoverAfterRelaunch() 的重复调用行为、queued/running 任务的启动恢复、部分前置流程重启后的状态，以及用户逐条重试父 Mod / 前置 Mod 时全局 FIFO 是否仍保持依赖顺序。只追加审查日志。

### 恢复幂等性核查：存储层未发现新的独立问题

- DownloadTaskStore.recoverAfterRelaunch() 只修改 queued 与 running：queued 统一变为 interrupted；running 只有在历史中存在精确 task UUID + source + sourceItemID + AppID + PublishedFileID 匹配时才变为 completed，否则变为 interrupted。completed / failed / cancelled / interrupted 在后续调用中不再改写。
- recoverAfterRelaunch() 对发生变化的整份任务记录调用 save()；save() 编码完整账本并使用 Data.write(options: .atomic)。成功提交后再次调用恢复函数，终态状态保持不变；若保存失败，则函数抛错，原子写入不会把部分 JSON 作为有效账本提交，下一次启动仍可基于磁盘旧状态重新尝试。未发现同一份有效账本重复恢复会反复递增 attempt、重排 queueOrder 或反复覆盖终态错误的路径。
- 这不消除既有 ContentView 启动协调 P2：loadApplicationState() 在 recover 成功前设置 didRestoreTaskState；历史读取失败时以空 history 执行恢复，recover / 后续协调失败也不会在同一 ContentView 生命周期自动重试。该错误发生在应用层恢复触发与历史证明可用性，不是 recoverAfterRelaunch() 成功后的幂等性问题，本轮不重复登记。
- 现有测试 testDownloadTaskStore / testDownloadTaskCompletionRecovery 覆盖 queued/running 恢复、精确历史匹配、重复任务和跨来源排除；未覆盖完整 ContentView 重启流程，也没有显式调用两次 recoverAfterRelaunch() 验证无变化或注入 save() 故障。本轮未运行 Smoke Tests 或故障注入。

### 新增条件性 P3 — 重启后逐条重试依赖流程时，父 Mod 可以先于尚未重试的前置执行

- 依赖流程正常入队时，queueMissingPrerequisitesAndCurrent() 先逐项加入缺失前置，最后才加入父 Mod；queueOrder 因此初始表示“前置在前、父 Mod 在后”。流程卡片也明确说明“先处理缺失前置，再尝试下载当前 Mod”。
- 应用重启时，recoverAfterRelaunch() 会把尚未完成的 queued 任务，以及没有精确完成历史证明的 running 任务都改为 interrupted。它不会把整个 prerequisite plan 作为一个恢复单元重新排队，也不会在 task record 中保留不可拆分的父子重试约束。
- 任务状态列表对每一条 failed / cancelled / interrupted 任务都提供相同的“从头重试”按钮。retryDownloadTask() 不检查该记录是否为 prerequisite plan 的父任务，也不检查该计划是否还有未完成前置；它只将所选任务改回 queued，然后立即调用 startQueueWorker()。没有依赖组重试入口或父任务重试前置条件。
- 每次 failed / cancelled / interrupted → queued 转换都会把该记录的 queueOrder 设为当前账本最大值加一；nextQueuedTask() 随后选择 queueOrder 最小的 queued 任务。因此，如果应用关闭前某个前置正在 running、父 Mod 仍 queued，重启后两者都变成 interrupted，用户先点击父 Mod 的“从头重试”，父 Mod 会先成为唯一 queued 任务并立即开始执行；尚未重试的前置仍为 interrupted，不会阻止父 Mod。
- 同样，即使用户准备依次重试多个任务，队列顺序也由用户点击顺序决定，而不是原始依赖顺序。父 Mod 的任务记录仍携带原 source / AppID / PublishedFileID，但执行器会直接执行这个任务，不会在每次 task retry 前自动重新展开 RequiredItems。
- 该路径要求存在一个已建立的依赖计划、应用在前置 / 父任务未全部完成时退出，并且用户从任务状态列表先重试父 Mod；不是说每次重启都会自动错误下载，也不会破坏 task UUID 或删除文件。但它可能使当前 Mod 在前置尚未下载完成前就开始执行，直接违背流程卡片承诺的执行顺序。
- 定级 P3（条件性）：重启恢复把同一依赖流程拆成独立 interrupted 任务，逐条重试接口又允许父任务先入队并启动。建议将依赖组作为恢复 / 重试单位，按持久化计划恢复未完成前置并把父任务排在所有必需前置之后；或在父任务重试前重新解析并验证前置状态，确保未完成依赖不会被绕过。
- 现有 testDownloadTaskStore 仅覆盖通用任务 FIFO 和单条任务 retry 会移至队尾；testDownloadTaskCompletionRecovery 验证运行中任务的历史认领，没有构造“父任务 + 前置任务 → 重启全部 interrupted → 父任务先重试”的依赖流程 fixture。当前没有 SwiftUI UI 自动化目标，本轮未运行设备测试。

### 已有问题排重与本轮结论

- 不重复登记 P2“前置批量入队非原子”：本轮新问题发生在整个批次已按依赖顺序写入成功后，因进程重启而所有未完任务转为 interrupted，再由用户逐条重试时顺序可被打乱；不是入队循环中途写失败。
- 不重复登记 Round 59 P3“状态转换已提交但随后 load 失败，当前会话没有队列恢复入口”：该问题由 I/O 失败造成磁盘 / 内存状态分离；本轮即使任务账本读写全部成功，也可由用户先重试父 Mod 触发错误依赖顺序。
- 本轮新增 1 项条件性 P3。恢复函数本身在持久化成功后具备幂等状态转换；既有启动恢复 P2 继续未修复。除此以外，未发现新的重复恢复、task UUID 误认领或自动重复执行路径。
- 本轮为静态源代码与测试断言审查；没有运行 CI、Smoke Tests、模拟器、iPad 实机测试或重启 / 文件系统故障注入。未声称已实机复现。
- 本轮仅追加审查日志；未修改应用源码、测试、工作流、main、分支名、PR 状态、仓库权限或可见性。PR #2 保持 Draft / Open / Unmerged。
## 2026-12-29 续审批次（六十一）

### 审查基线与范围

- 写入前 PR #2 / feature branch HEAD：52362816de11cde17551b9d7ab01d7a10782b97e；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。PR head、branch ref、pull ref 一致，PR 为 Draft / Open / Unmerged。写入前审查日志 blob：9c09394f3c92660a2010a247bbeb2b9887159b36。
- 相对应用代码 CI 基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 61 个提交、落后 0 个提交；唯一差异文件仍为本审查日志。
- 本轮沿前置计划快照与任务账本之间的写入顺序，检查计划创建、缺失前置逐个入队、父 Mod 入队、应用重启后的计划/任务双 store 恢复，以及流程卡片是否提供补齐或关闭入口。仅追加本日志。

### 跨 store 崩溃窗口核查

- continueWithCurrentDownload() 与 queueMissingPrerequisitesAndCurrent() 均先调用 recordPrerequisiteDownloadPlan()。该方法先更新内存中的计划列表，再调用 persistPrerequisiteDownloadPlans()；后者将计划快照独立保存到 PrerequisiteDownloadPlanStore。只有返回后，调用方才调用 enqueuePreparedDownload() 写入 DownloadTaskStore。
- queueMissingPrerequisitesAndCurrent() 的顺序是：先完成前置详情准备和第二次 resolver 检查；随后保存完整计划快照；再按缺失前置顺序逐项 enqueuePreparedDownload()；最后才 enqueuePreparedDownload(prompt.parent)。每条任务记录独立写入任务账本，计划快照与任务账本之间没有共同事务、跨文件 journal 或原子提交点。
- 因此，若进程在计划保存成功、第一条任务记录写入之前退出，重启后计划文件可以存在，但对应前置与父任务均不存在。若进程在某条前置成功写入后、其余前置或父任务写入前退出，则计划快照仍描述完整依赖集合，而任务账本只含成功写入的部分条目。这里的“部分成功”是正常流程中的进程终止窗口，不要求先发生磁盘写入错误。
- 启动时 loadApplicationState() 分别读取任务账本 / 执行 recoverAfterRelaunch()，再调用 loadPrerequisiteDownloadPlans() 读取计划快照；没有根据计划快照自动补入缺失任务，也没有通过任务账本反向重建缺失计划。queued 子任务随后会按既有启动恢复规则变为 interrupted；没有任务记录的计划项仍然只是计划中的静态条目。
- WorkshopPrerequisiteDownloadPlanView.latestTask() 只从任务账本按 source + appID + PublishedFileID 查找任务。查不到时，已核实的缺失前置显示“尚未加入队列”，父任务为空时 overallStatus 显示“等待加入当前 Mod 任务”。因此，计划保存成功但尚无任何任务记录的重启状态不会伪装成已经排队或已经完成；但卡片也不会自动继续入队。
- 该卡片没有专门的“继续准备 / 补齐队列”操作。其“收起本次流程”按钮仅在 parentTask?.status.isTerminal == true 时显示；parentTask 为 nil 的快照孤项无法从该卡片直接收起。用户可以返回原 Mod 详情重新执行前置检查，由新一轮 resolver 检查重建流程并替换相同 source / appID / PublishedFileID 的旧计划；这属于间接恢复，不是计划卡片自身的恢复入口。
- 若只部分入队后进程退出，恢复后的计划会显示已存在任务的中断状态，缺失任务仍显示未加入；用户重新检查可重新判断已有排队 / 已完成项并补入剩余项。但旧的中断任务仍可能需要单独处理，父任务顺序风险已在 Round 60 记录，本轮不重复登记。

### 与既有问题的关系：确认边界，不新增重复编号

- **既有 P2「前置批量入队不是原子操作」**：已覆盖多个独立 taskStore.enqueue() 之间失败或退出会留下部分前置、父任务未入队的情况。本轮进一步确认，即使没有 I/O 错误，进程也可能在单个独立写入之间终止；已持久化的计划快照不会自动补齐任务。此为同一批量流程缺少事务 / 可恢复提交状态的延伸，不另立 P2 / P3。
- **既有 P2「前置流程持久化错误未反馈」**：persistPrerequisiteDownloadPlans() 仍只设置 prerequisitePlanStoreError，recordPrerequisiteDownloadPlan() 不返回保存成败；调用方会继续入队。该错误字段在当前 UI 中没有展示。故计划存储写入失败时，当前会话仍可能有任务在执行，但重启后缺少对应计划分组。此为既有问题，本轮不重复登记。
- 单项 store 的格式边界与文件校验测试不能替代跨 store 的 crash consistency。testPrerequisiteDownloadPlanStore 覆盖计划快照读写、容量、重复 ID、非法来源、互斥状态及非法内容；task store 测试覆盖任务状态 / FIFO / 恢复。未发现测试模拟“计划已保存、0 项任务入队”“若干前置已入队、父任务未入队”两种终止切点，并在新页面中断言显示与可恢复行为。
- 本轮未发现计划快照与任务账本在正常完整执行中发生身份串线或自动重复下载的新独立路径。结论是跨 store 恢复不完整、需要用户重新进入原 Mod 发起新检查；不是证明任务记录或已下载文件丢失。

### 本轮结论与执行边界

- 本轮没有新增独立 P2 / P3；对既有批量入队非原子与计划保存错误两项 P2 补充了“进程在两次独立文件写入之间突然终止”的具体窗口，以及重启后计划卡片无直接继续 / 收起入口的 UI 表现。
- 建议后续修复时将流程状态（计划 ID、各前置任务身份、父任务身份、准备/入队进度）作为可恢复 workflow journal；启动时先核对任务账本并幂等补齐缺失任务，或者提供明确的继续 / 放弃操作。若先落计划快照，保存失败必须阻止队列继续或显式标记未持久化。
- 本轮为静态源码与现有测试断言审查；没有运行 CI、Smoke Tests、模拟器、iPad 实机或进程终止故障注入测试。未声称已实机复现。
- 本轮仅追加审查日志；未修改应用源码、测试、工作流、main、分支名、PR 状态、仓库权限或可见性。PR #2 保持 Draft / Open / Unmerged。
## 2026-12-29 续审批次（六十二）

### 审查基线与范围

- 写入前 PR #2 / feature branch HEAD：ffdd3840ffbfa1656e3fdd65fb773e95d867dced；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。PR head、branch ref、pull ref 一致，PR 为 Draft / Open / Unmerged。写入前审查日志 blob：0026e1a2e41328e816bbb4ddd0073a56562ddd94。
- 相对应用代码 CI 基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 62 个提交、落后 0 个提交；唯一差异文件仍为本审查日志。
- 本轮检查同一个前置 Mod 被多个父 Mod 共同依赖时的去重、来源限定、计划卡片状态映射、任务失败/取消/完成、任务记录容量回收及下载历史删除后的同步行为。重点排查跨计划状态串线或一个计划错误影响另一个计划。仅追加本日志。

### 多计划共享前置：身份与活动状态复用符合当前设计

- DownloadPrerequisiteResolver.resolve() 对历史和 queued/running 任务的判断使用 source + appID + publishedFileID。相同来源、AppID 和 PublishedFileID 的依赖项被认为是同一 Workshop 条目；Steam 与 Supply Station 即使 AppID / PublishedFileID 相同，也不会共享另一来源的历史或活动任务。
- queueMissingPrerequisitesAndCurrent() 在网络准备阶段后重新运行 resolver。若某前置已被另一个计划的任务加入队列，latestResolution.queuedItems 会包含该项；当前计划不会再次把它放入 missingItems。enqueuePreparedDownload() 又会在写入新任务前检查同一来源身份的 queued/running 记录，因此两个父计划共享一条活动前置任务，而不是正常路径中各自重复下载一份。
- 第二个计划保存时，将 queued 项从 locallyAvailableIDs 中排除；计划卡片的 latestTask(for:) 再按相同 source + appID + publishedFileID 读取共享的任务记录。因此共享前置处于 queued / running / completed / failed / cancelled / interrupted 时，多个计划会显示同一条任务的当前状态。这与“同一前置只需处理一次”的流程语义一致。
- 若共享前置任务失败或取消，任务记录仍存在时，所有引用它的计划都显示失败 / 取消；任务重试后状态转换作用于同一 task UUID，所有计划会同步显示新的 attempt 状态。没有发现某一个计划的失败会把共享任务记录单独改写为另一个计划的状态，或跨 Steam / Supply Station 认领同一任务。
- 同一个条目同时作为一个计划的父 Mod、另一个计划的前置时，prerequisitePlanParent() 只为该任务选取以它为父项的计划生成该父流程完成摘要；isTrackedPrerequisiteTask() 仍能识别其他计划对该条目的依赖，且各计划卡片均通过任务身份读取最新状态。未发现因此覆盖或错误归属任务记录的独立路径。

### 终态记录丢失后的共享计划状态

- WorkshopPrerequisiteDownloadPlanView.latestTask() 只接收 plan 与 task records，并按 source + appID + publishedFileID 找最新任务；视图没有接收 DownloadHistoryEntry。ContentView.latestTaskRecord() 与 prerequisitePlanResultMessage() 同样只从当前 downloadTasks 查任务状态。
- DownloadTaskStore.enqueue() 在容量达到上限时可淘汰失败、取消、中断任务，以及没有 history-write warning 的 completed 任务。任务记录被淘汰后不会删除 DownloadHistoryStore 的成功历史或文件，但所有引用该前置的计划都会同时查不到该任务记录。
- 删除成功历史时，ContentView.reconcileCompletedTasksWithHistory() 会移除不再有历史依据的 completed task record；历史删除 journal 在刷新中恢复时未同步完成任务 / 导出 ZIP 协调的既有 P3 也仍在。对于计划创建时没有将该 ID 写入 locallyAvailableIDs 的共享前置，一旦其 completed task record 被淘汰或因历史删除被协调移除，所有计划卡片都会失去该前置的完成状态；当前计划视图不从仍存在的历史行重新验证。
- 因此共享前置本身没有发生身份串线，但共享依赖意味着同一任务记录的终态状态是多个计划共同依赖的单一状态来源。该记录一旦回收，多个计划会同时退回“尚未加入队列”，而不是显示“曾经完成”或根据现存历史重新判断。这是此前已登记“任务账本回收导致前置子任务结果丢失”P3 的同一根因，不另立新编号。
- 如果用户明确删除共享前置的成功历史及其文件，所有引用该前置的计划均应重新判断为本地缺失；当前计划里的 locallyAvailableIDs 是创建时快照，仍可能显示“此前已下载，文件存在”。此行为属于既有 P3“本地可用状态快照不会随历史/文件删除刷新”，不是共享任务映射新缺陷。
- 任务记录被回收或历史项被删除后，若随后重新建立新任务记录，卡片只读取 updatedAt 最新的任务。当前未发现仍存留的旧终态任务会覆盖新任务的正常顺序；但缺少历史回看意味着计划不能可靠地区分“从未入队”“曾经完成后被删除”和“终态记录被容量回收”三种情况。

### 测试覆盖核对与排重

- testDownloadPrerequisiteResolver 覆盖单个计划中的已安装历史、同来源 queued 任务、不同 AppID / source 不匹配、重复 PublishedFileID，以及文件路径失效后的重新判定；没有直接覆盖两个不同父计划同时引用同一个 child 并验证它们共享状态。
- testDownloadTaskStore 覆盖任务容量回收、活动任务保护与终态状态转换；testDownloadTaskCompletionRecovery 覆盖 task UUID / source / Workshop identity 的精确历史匹配；但没有跨计划共享 child、任务终态被回收后用 history 恢复多个计划 UI 状态的集成测试。
- 早期审查已明确记录：计划没有持久化各个前置任务的 task UUID / attempt / 最终结果，流程视图也没有以 history 补足已完成状态；任务账本终态记录回收会使计划丢失子任务结果。本轮进一步确认多个共享前置计划会共同受到该状态来源丢失影响，不重复编号。
- 本轮没有发现新的独立 P2 / P3。当前的共享去重、同源身份映射和多个计划读取同一任务状态符合设计；风险限于此前已登记的任务终态回收 / 历史状态同步问题。
- 本轮为静态代码与测试断言审查；没有运行 CI、Smoke Tests、模拟器、iPad 实机或任务容量 / 历史删除故障注入。未声称已实机复现。
- 本轮仅追加审查日志；未修改应用源码、测试、工作流、main、分支名、PR 状态、仓库权限或可见性。PR #2 保持 Draft / Open / Unmerged。
## 2026-12-29 续审批次（六十三）

### 审查基线与范围

- 写入前 PR #2 / feature branch HEAD：4ab39fa3fe6b0dd80f9974d9f574de1d80774e78；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。PR head、branch ref、pull ref 一致，PR 为 Draft / Open / Unmerged。写入前审查日志 blob：0ec8b9378158fa905e0f9ca786227bbdf5dba57c。
- 相对应用代码 CI 基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 63 个提交、落后 0 个提交；唯一差异文件仍为本审查日志。
- 本轮审查 SteamPipe branch / Manifest 选择如何进入任务账本、版本选择 sheet 的生命周期、父任务与前置任务入队去重，以及任务列表 / 计划卡片是否使用版本字段识别任务。重点排查过期版本选择界面能否绕过活动任务检查，创建同一 Workshop 条目的不同 Manifest 任务。仅追加本日志。

### 新增条件性 P3 — SteamPipe 版本选择 sheet 过期后仍可提交，可能为同一条目排入不同 Manifest 的第二条活动任务

- itemCard() 打开版本解析入口时，会根据当时的 matchingTask 状态计算 hasActiveTask，并将其作为外层“选择版本并下载”按钮的 disabled 条件。这只能阻止按钮打开时已经存在 queued / running 任务的情形。
- startWorkshopDepotDownload(_ item:) 会异步查询作者快照 / 保存历史和游戏分支元数据；请求完成后无条件把候选项放入 steamWorkshopVersionSelection。该异步查询期间没有重新核对相同 source + AppID + PublishedFileID 是否已经进入任务账本。
- 版本选择 sheet 内的 ForEach(selection.resolution.candidates) 为每个 candidate 创建 Button；这些按钮没有根据当前 downloadTasks / hasActiveTask 更新 disabled 状态。点击后 startWorkshopDepotDownload(_:candidate:) 直接关闭 sheet 并调用 requestWorkshopDownload()。
- requestWorkshopDownload() 只检查 prerequisiteCheckingKey 和 prerequisitePreparationKey 是否为 nil，以串行化前置检查 / 准备流程；它没有重新检查 prompt.parent 自身是否已经有 queued / running 任务。
- enqueuePreparedDownload() 的去重条件对 SteamPipe 请求要求已有任务的 source、AppID、PublishedFileID、steamBranch 和 steamManifestID 全部匹配。不同 branch / Manifest 的同条目 queued / running 任务会被当成不同任务，允许再调用 enqueueDownloadTask() 创建新的 task UUID。该条件本身能区分版本，但没有阻止过期 picker 在原版本仍活动时提交另一版本。
- 一条可达的竞态路径是：另一个父 Mod 的前置准备流程已先启动并正在异步查询；用户关闭原页面 / 打开一个同为其前置项的条目并开始 SteamPipe 版本解析；版本解析请求等待网络期间，先前的前置流程把该条目以默认 SteamPipe 元数据加入队列并结束 preparation key；随后旧版本选择 sheet 仍显示可选 candidate，用户点击不同 branch / Manifest。此时 requestWorkshopDownload() 的全局准备锁已释放，父条目自身未再核对活动任务，enqueuePreparedDownload() 因 Manifest 不同而再次入队。
- DownloadTaskStore 没有对 source + AppID + PublishedFileID 建立“同一条目最多一个活动任务”的唯一约束；它只校验每条记录字段有效。队列 worker 本身是单实例串行消费，因此这里不是两个网络传输同时运行，而是同一 Workshop 条目出现一条 running 任务和一条不同版本的 queued 任务，之后会依次执行两次并分别预留输出目录。它可能重复消耗网络与本地空间，并留下两份版本输出。
- 当两条任务都存在时，任务状态列表只显示标题、来源、attempt 和更新时间，不显示 Steam branch / Manifest ID，用户难以看出两条记录对应不同版本。WorkshopPrerequisiteDownloadPlanView.latestTask() 与 ContentView.latestTaskRecord() 只按 source + AppID + PublishedFileID 选择 updatedAt 最新记录，也不按 branch / Manifest ID 区分；因此计划中的同一前置行只显示其中一条任务状态，可能呈现“等待下载”，而计划的 activePlanTask 另显示正在下载该条目，无法在 UI 中清楚辨认两次版本任务。
- 定级 P3（条件性）：要求另一个已启动的前置准备流程在版本解析网络等待期间入队同一个条目，并且用户随后继续点击仍打开的候选版本 sheet。普通情况下，外层 itemCard 的 hasActiveTask 会阻止用户开始新的版本选择；本轮没有证据表明每次下载都会重复，也没有实机复现。问题在于异步状态变化后候选 sheet 不重新校验，以及去重允许不同 Manifest 的第二条活动任务。
- 建议：candidate 按钮触发前 / requestWorkshopDownload() 入队前重新读取任务账本，若相同 source + AppID + PublishedFileID 已有 queued / running 任务，应阻止第二次提交并提示用户等当前任务完成或先取消；如果产品有意允许同一条目多版本排队，则必须让任务列表和计划卡片按 branch + Manifest 展示独立状态，不要只用条目 ID 合并显示。

### 版本字段持久化与既有问题排重

- DownloadTaskRecord 对 SteamPipe 任务持久化 steamBranch 与 steamManifestID；SteamAnonymousDownloadTaskHandler.execute() 读取 record.steamManifestID（没有显式选择时回退 item.manifestID）和 record.steamBranch（没有显式选择时回退 public），并将选定值用于 Manifest 请求。retryDownloadTask() 调用 taskStore.transition()，状态转换不会覆盖这两个字段，因此单条任务重试会保留原 branch / Manifest。
- testDownloadTaskStore 覆盖选定 public-beta branch 和 Manifest ID 的持久化，并验证 FIFO / retry 状态转换；但没有两个同一 PublishedFileID、不同 Manifest 的活动记录 fixture，也没有测试版本 picker 打开后条目被另一前置流程加入队列、随后旧 picker 再提交的竞态。当前工程没有 SwiftUI UI 自动化测试目标。
- 不把这条问题与 Round 60 条件性 P3 合并：Round 60 是应用重启后所有依赖任务变为 interrupted，用户手动先重试父 Mod，导致父任务越过尚未重试的前置；本轮是版本选择 sheet 异步等待期间，另一个计划的自动入队使原 picker 变旧，随后显式候选按钮创建不同 Manifest 的第二条活动任务。触发入口、任务字段差异与 UI 状态错误表现均不同。
- 不重复早期“Steam branch / Manifest 选择在单条任务重试时丢失”的检查：当前 task ledger 明确保留这两个字段，旧任务状态转换也不会重写它们。本轮新问题不是字段丢失，而是版本选择 action 过期后缺少同一条目活动任务再校验。
- 本轮为静态代码路径和测试断言审查；未运行 CI、Smoke Tests、模拟器、iPad 实机或并发任务故障注入。没有声称已实机复现竞态。
- 本轮仅追加审查日志；未修改应用源码、测试、工作流、main、分支名、PR 状态、仓库权限或可见性。PR #2 保持 Draft / Open / Unmerged。
## 2026-12-29 续审批次（六十四）

### 审查基线与范围

- 写入前 PR #2 / feature branch HEAD：27d9c7a9222da65fbee5b87d2918244ad1327b5f；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。PR head、branch ref、pull ref 一致，PR 为 Draft / Open / Unmerged。写入前审查日志 blob：6735d84e90adda908cd15f1a3cf3dc48eb2038ae。
- 相对应用代码 CI 基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 64 个提交、落后 0 个提交；唯一差异文件仍为本审查日志。
- 本轮检查 SwiftUI Steam / Supply Station 详情 sheet、Steam 详情异步补全、SteamPipe 版本解析 sheet、AppID 切换清理、候选点击与异步任务生命周期；重点核对页面关闭或条目上下文变化后是否仍发布过期 UI 状态。仅追加本日志。

### 详情与版本选择 sheet 生命周期复核

- Steam 详情由 itemDetails 驱动 sheet。浏览结果行通过 lookupItem(appID:publishedFileID:preferredSummary:) 打开时，会立即将浏览摘要写入 itemDetails；详情查询成功分支在写入完整结果前核对当前 itemDetails 的 AppID + PublishedFileID，页面已关闭或已切换身份则丢弃结果。这条成功路径具备身份保护。
- 但 lookupItem() 的 catch 分支没有做同样的身份核对：若用户先关闭浏览摘要详情 sheet，再遇到旧 fetchDetails 请求失败，catch 仍会写入 itemDetailLookupError 与全局 statusMessage。错误不会重新打开详情 sheet，但可能让已关闭请求的失败信息污染当前发现页状态，或留在下一次详情状态之前。该现象与成功分支的身份保护不对称，属于同一个“异步详情请求未统一绑定 sheet 生命周期”的根因；本轮不另立 P3。
- 若 lookupItem() 以无 browseSummary 的手动 ID 开始，开始时会把 itemDetails 设为 nil；成功分支的 presentsBrowseSummaryImmediately 为 false，因此即使用户在响应前离开发现 Tab，成功响应仍会写入 itemDetails 并打开详情 sheet。这可能是手动查询“等待结果后再显示详情”的预期交互；本轮未发现其允许并行打开另一个 lookup，因为 lookupItem() 入口以 isLookingUp 防止重叠，AppID 与搜索字段也在 isLookingUp 时禁用。没有足够依据把这一点单独列为缺陷。
- Supply Station 详情路径相对完整：lookupSupplyStationItem() 打开摘要后请求详情，成功和失败分支均在更新 supplyStationDetails / supplyStationDetailError 前重新核对当前 AppID + PublishedFileID；后续补充 Steam preview 的独立 Task 也再次核对当前详情身份。关闭旧详情或切换到另一条详情后，迟到的 descriptor / preview 结果会被丢弃。
- 发现页 AppID 的 onChange 会清空 itemDetails 与 supplyStationDetails，但不清空 steamWorkshopVersionSelection，也不取消正在执行的 Steam 版本解析任务。AppID 输入在 isResolvingSteamWorkshopVersions 期间没有被禁用；因此用户可以在版本解析等待期间修改 AppID，详情上下文随之清空，而旧 resolver 仍可能在请求完成后把旧条目的候选写入 steamWorkshopVersionSelection。该路径与旧详情被关闭后候选 sheet 仍弹出的已登记问题属于同一根因：resolver Task 未被持有 / 取消，且发布候选结果前没有再次验证当前详情身份。此处补充 AppID 改变这一种触发方式，不另立 P3。
- startWorkshopDepotDownload() 只在启动前检查 isResolvingSteamWorkshopVersions；resolveSteamWorkshopVersions() 在异步请求结束后无条件创建 SteamWorkshopVersionSelection，不核对当前 itemDetails 是否仍匹配原 item。旧版本选择 sheet P3 仍然在当前代码中存在，尚未修复；建议持有 resolver Task，在详情关闭 / AppID 切换时取消；结果写入前同时比较当前详情 AppID + PublishedFileID 与捕获的原条目 identity。
- 版本选择 sheet 的每个候选按钮点击后同步调用 startWorkshopDepotDownload(_:candidate:)；该方法同步清空 steamWorkshopVersionSelection 并调用 requestWorkshopDownload()，后者会在创建 Task 前同步设置 prerequisiteCheckingKey。因此同一轮 UI 连续点候选的第二次回调会撞上已设置的全局检查锁并返回；本轮未发现仅由同一 sheet 快速双击导致两条候选请求都进入前置检查的独立路径。不同 Manifest 第二条活动任务的前置准备竞态已在 Round 63 作为独立 P3 记录，本轮不重复。
- 其他浏览异步状态已有较一致的过期保护：Steam 与 Supply Station 搜索入口限制重叠请求；浏览预览结果应用前核对 source、AppID、page、query、sort；Supply Station 详情和二次预览应用前核对当前详情身份。本轮未发现这些路径新的跨页面结果覆盖。

### 版本选择过期结果 P3 的状态与测试覆盖

- 审查日志早期风险清单已登记 P3“版本解析完成后可能弹出已关闭条目的旧版本选择页”：启动未保存 / 未取消的异步任务，经多次网络 await 后直接写入 steamWorkshopVersionSelection，缺少当前详情身份和 sheet 生命周期确认。本轮确认该问题仍然存在，并补充 AppID onChange 清空详情但不取消 resolver 的触发方式；不重复新增编号。
- 当前没有持有版本解析的 Task 句柄、没有在关闭 itemDetails / AppID onChange 时取消该请求，也没有在写入候选之前验证当前 itemDetails identity。resolver 的 isResolvingSteamWorkshopVersions 只是一个布尔显示 / 启动门闩，不是 task cancellation 或请求身份 token。
- 本轮在 Tests/ManifestParserSmokeTests.swift 中没有找到 Steam 详情 sheet 关闭、AppID 切换、resolver 迟到结果、候选 sheet 重复呈现等 SwiftUI 生命周期测试；现有版本 resolver 测试只验证纯数据候选解析逻辑，不能覆盖 View 状态与 async Task 生命周期。当前工程没有 SwiftUI UI automation 目标。
- 已知“过期版本选择结果可在关闭详情后弹出”与 Round 63“过期候选可在另一前置任务入队后提交不同 Manifest”相关但不相同：前者是 resolver 结果发布到错误 / 已关闭详情上下文；后者是候选 sheet 仍有效时，外部任务状态变化后点击旧候选，最终创建不同 Manifest 的重复活动任务。两项触发条件和修复检查点分别是 resolver 发布结果的身份 / lifecycle token 与候选最终入队前的任务活动身份检查，因此保留为独立既有风险。
- 本轮没有发现新的独立 P2 / P3。详情请求 catch 分支缺少身份检查、AppID 切换未取消版本解析，都作为既有异步生命周期 P3 的补充证据；Supply Station 路径具有身份保护；候选 sheet 快速重复点击受同步 prerequisiteCheckingKey 门闩限制。
- 本轮为静态源码与测试断言审查；没有运行 CI、Smoke Tests、模拟器、iPad 实机或 SwiftUI 自动化。未声称已复现页面关闭后的迟到结果。
- 本轮仅追加审查日志；未修改应用源码、测试、工作流、main、分支名、PR 状态、仓库权限或可见性。PR #2 保持 Draft / Open / Unmerged。


## 2026-12-29 续审批次（六十五）

### 审查基线与范围

- 写入前 PR #2 / feature branch HEAD：860c28a7a725b61067ffb7f50bb40463c8c440d8；base/main：f01900b5d8be74e34fc3ac2f611a430ef0d77e97。PR head、branch ref、pull ref 一致，PR 为 Draft / Open / Unmerged。写入前审查日志 blob：ad81b586866c1aad5a0851236c595c5cb59d2b35。
- 相对应用代码 CI 基线 0e52ecb5fdde4a0b2f85b082380b4f7eebdafbf9，分支领先 65 个提交、落后 0 个提交；唯一差异文件仍为本审查日志。
- 本轮检查 Steam 手动 ID 查询、Steam 浏览行详情查询、补给站目录详情查询、来源切换器、两个详情 sheet 的呈现状态，以及各自的 in-flight 标志与 defer 释放时机。仅追加本日志。

### 新增条件性 P3 — Steam 与补给站详情查询之间没有全局互斥

- ContentView 的“内容来源” Picker 位于第 408–418 行；它只有 pickerStyle 与 onChange，没有按 isLookingUp / isLookingUpSupplyStation 禁用。AppID TextField 第 420–423 行虽然在任一详情查询期间都会禁用，但这不阻止用户切换 Steam / 补给站来源。
- Steam 浏览行“查看”按钮第 593–603 行仅检查 isBrowsing 与 isLookingUp；补给站行“查看”按钮第 782–786 行仅检查 isBrowsingSupplyStation 与 isLookingUpSupplyStation。两个入口没有检查另一来源是否正在详情查询。
- lookupItem(appID:publishedFileID:preferredSummary:) 第 2793–2812 行只以 !isLookingUp 作为入口门闩；lookupSupplyStationItem(_:) 第 2663–2679 行只以 !isLookingUpSupplyStation 作为门闩。两者均为 @MainActor 方法，并在各自第一次网络 await 之前同步设置自己的状态，因此同一来源内的重复入口会被拦截；但两个独立布尔值并不构成跨来源互斥。
- 可达路径：用户通过手动 ID 按钮（第 516–529 行）启动 Steam 查询，而该 PublishedFileID 当前不在 browseItems 中时，lookupItem() 会令 itemDetails = nil，且 presentsBrowseSummaryImmediately 为 false；网络请求等待期间，“内容来源” Picker 仍可切换。随后用户切换到补给站并点击已显示目录行的“查看”，lookupSupplyStationItem() 会先把目录摘要写入 supplyStationDetails（第 2674–2679 行），立即打开补给站详情 sheet，再异步请求完整详情。若 Steam 手动查询在补给站详情 sheet 仍打开时返回，Steam 成功分支因 presentsBrowseSummaryImmediately 为 false 而不执行浏览摘要身份检查，直接将 resolvedDetails 写入 itemDetails（第 2841–2857 行）。因此两个独立 sheet 的 item 状态可能同时为非 nil。
- itemDetails、steamWorkshopVersionSelection 与 supplyStationDetails 分别绑定第 212、235、320 行的独立 sheet modifier。当前没有全局活动详情请求身份或统一 sheet presentation 状态；上述时间交错可能使另一个来源的详情 sheet 等待当前 sheet 关闭后再出现，或形成难以预期的连续弹窗。静态代码已确认两个请求可并行进入及两个 sheet 状态可同时写入；具体 SwiftUI 呈现顺序和用户可见表现尚未通过 UI 自动化或实机验证，因此定为条件性 P3，而非声称已复现。
- 这与 Round 64 的“单个 Steam 详情请求在 sheet 关闭后仍写入迟到结果”不同：Round 64 是同来源请求缺少 sheet 生命周期身份保护；本轮是来源切换期间两个不同来源的独立门闩允许同时运行，并竞争两个 sheet 的展示状态。也不同于同一来源重复查询；两个入口各自的 MainActor 布尔门闩和 defer 释放逻辑本身没有发现交叉清零问题。
- 建议：用一个跨来源共享的详情查询锁 / active lookup identity；或者在 isLookingUp || isLookingUpSupplyStation 为 true 时禁用来源 Picker，并让两个详情入口都检查该全局状态。若允许后台查询，则结果发布前应验证来源仍是当前来源、请求身份仍有效且没有另一个详情 sheet 正在展示；用户关闭或切换来源后应取消请求或丢弃其 UI 结果。
- 本轮未发现两个独立 defer 会互相清除忙碌状态：Steam 查询只清除 isLookingUp，补给站查询只清除 isLookingUpSupplyStation；由于同来源入口在首次 await 前设置门闩，同来源重叠查询不会进入。本项缺少 ContentView 级跨来源重叠 / 多 sheet 生命周期自动化覆盖。
- 本轮为静态源码和现有测试结构审查；未运行 CI、Smoke Tests、模拟器、iPad 实机或 SwiftUI UI 自动化。没有声称已实机复现双 sheet 竞态。
- 本轮仅追加审查日志；未修改应用源码、测试、工作流、main、分支名、PR 状态、仓库权限或可见性。PR #2 保持 Draft / Open / Unmerged。
