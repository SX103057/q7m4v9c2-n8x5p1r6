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
