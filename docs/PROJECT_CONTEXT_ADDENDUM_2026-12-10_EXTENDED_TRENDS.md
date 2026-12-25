# Steam 工坊 30 天 / 365 天热门排序改为 CM QueryFiles — 2026-12-10


## iPad 实机验收 — 2026-12-10 11:02–11:04 UTC

以下结论来自用户本次提供的 iPad 运行日志，不是 CI 推断。

### Steam CM 排序与分页

- Steam CM 匿名登录、TLS 服务端证书校验均成功；本段请求诊断为 `proxyConnection=false`。
- 首次目录探测并行比较 3 个候选，最终选中 `cmp1-hkg1.steamserver.net:443`，服务响应延迟约 1.126 秒；后续复用缓存端点，单次服务延迟约 0.8–1.1 秒。
- 近 7 天：第 1 页 30 条，耗时 1.728 秒；第 2 页 30 条，耗时 1.054 秒。第 2 页滚动锚点校验通过（`anchorMinY=0pt`）。
- 近一年：第 1 页 30 条，耗时 1.054 秒；第 2 页 30 条，耗时 1.000 秒；两页均有下一页。第 2 页滚动锚点校验通过。
- 近 30 天：第 1 页 30 条，耗时 1.029 秒；第 2 页 30 条，耗时 1.168 秒；第 2 页滚动锚点校验通过（`anchorMinY=11pt`）。
- 三种排序均直接由 Steam CM `PublishedFile.QueryFiles#1` 成功返回，未走此前约 64 秒超时的 HTML 路径。30 天和 365 天参数均已在真实 iPad 环境验证，不再是仅有 CI 证据。
- 日志中的空搜索 `requestedSort=searchRelevance` 被客户端按既有规则解析为 `trending7Days`（无搜索词时的默认排序）；这与实际 CM 请求的 `sort=trending7Days` 一致，不是 30 天/年度排序被错误降级。
- 并行探测中其他候选出现的 `-999` 是胜出连接后取消未采用候选的记录；本段实际胜出请求均成功，不应把这些取消记录计为 CM 服务失败。

### 补给站图片与前置元数据

- 补给站列表刚切换来源时，图片候选暂时为 0；随后 Steam CM `PublishedFile.GetDetails#1` 对第 1、2 页分别完成 `requested=30, resolved=30`。
- 随后日志显示图片从 `images.steamusercontent.com` 成功下载并赋值，包含真实字节数及 `imageStateAssigned=true`。这验证了“补给站条目 + Steam CM 图片补全”的显示 fallback；不能据此声称图片候选原本由补给站接口提供。条目标题、描述及下载授权仍按补给站来源处理。
- 另一次 Steam CM 前置检查对 PublishedFileID `3850255698` 得到 1 个前置 `3747602295`；对该前置再次查询得到 0 个子前置。依赖图结果为 `discovered=1, unresolved=0, missing=1, queued=0, deadlineReached=false`，总耗时 2.843 秒。这证明了本次依赖元数据查询成功，不等于已经验证前置下载和主 Mod 下载的完整 UI 流程。

### 大型 Mod 测试状态更正

- 用户指出大型 STS2 Mod `3829924471`（AppID `2868840`）此前已经做过实机测试。此前把它继续列为“尚需重测”是项目记录遗漏。
- 因此从当前待验收清单移除，不再要求用户重复下载测试。该结论仅记录“此前已测试”；本次粘贴的日志片段不含大型文件传输过程，故不在此补写未出现在本段中的文件大小、分块数量或 SHA-1 数值。


## 用户反馈与本轮范围

- 用户确认上一版分页滚动的实际画面“应该没问题了”。结合 CI #602 的定位测量结果（Steam 与补给站锚点均在约 ±2pt 内）以及本次用户反馈，分页滚动修复标记为通过；本轮没有再改滚动代码。
- 本轮集中处理设备日志中“近 30 天热门”和“近一年热门”在 Steam Community HTML 页面上连续 -1001 超时、单次操作约 63–64 秒的问题。
- 图片不在本轮改动范围内。此前设备日志及本次日志均显示补给站图片 fallback 能成功补齐，暂停无证据的重复修改。

## 根因与协议区别

- 设备日志显示，trending30Days 和 mostPopularYear 因 supportsUnifiedQuery == false 被主动导向 steamcommunity.com/workshop/browse/，并分别用 days=30、days=365 请求 HTML。两次请求均触发 -1001，造成约 64 秒的等待。
- Steamworks 的 IPublishedFileService/QueryFiles Web API 文档对 RankedByTrend 的 days 参数给出 1–7 天范围；这不等同于 Steam Client 的工坊接口。
- Steamworks 的 ISteamUGC::SetRankedByTrendDays 客户端接口允许 1–365 天。另一个真实 Workshop 客户端实现也使用 PublishedFile.QueryFiles#1、query_type=3，将 days=30/365 发送给已登录 Steam Client 服务。
- 本项目的 Steam CM protobuf 构造器已经实现 QueryFiles 字段 14（days）。本轮通过真实 CM 请求实测确认，匿名 Steam Client CM 服务也接受 30 和 365，因此无需为这两种公开排序强制用户登录。

## 本轮代码变更

应用代码提交：8e93e344c32accee2b522757f2b961ec972a7c62

- SteamWorkshopBrowseSort.supportsUnifiedQuery 现在允许 30 天与 365 天排序走现有 Steam CM PublishedFile.QueryFiles#1 路径。
- unifiedTrendDays 对应值现在分别为 30 和 365；两者继续使用 query_type=3（RankedByTrend）。
- 两种排序在 CM 不可用时仍保留 Steam Community HTML fallback，但单次超时缩短为 10 秒且不重试，避免再次出现约 64 秒的无效等待。它不会将近 7 天数据冒充为 30 天或一年数据。
- 其他排序、下载、前置检查、补给站目录/详情和图片加载流程未在本轮改变。

自动化测试提交：71a9ed795a25e93ccc4b619d416f77f9bce10077

- Smoke test 检查 30 天与 365 天都使用 query_type=3，并验证 protobuf 字段 14 分别等于 30 和 365。
- 扩展现有 live Steam CM QueryFiles probe，分别实际请求 30 天和 365 天；每个结果独立记录，单项失败不会遮住另一项。

## CI #604 真实验证结果

- Actions：[Run #604](https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/48526029105)
- 测试应用代码 SHA：71a9ed795a25e93ccc4b619d416f77f9bce10077
- 结论：success。
- iOS Release 编译成功。
- 81 项 Smoke Tests 全部通过。
- 本地 HTTP 直链下载进度、取消和 HTTP 状态/响应上限集成测试通过。
- Steam 实时目录、PICS、公开 UGC 匿名 CM 授权、STS2 Manifest 授权与工坊浏览探测完成。
- 9 种 STS2 工坊排序全部成功（successfulSorts=9/9），前十条结果形成 8 种不同排序。
- 新增独立匿名 CM QueryFiles 实测：
  - trending30Days：days=30，state=success，返回 30 条，hasNextPage=true。
  - mostPopularYear：days=365，state=success，返回 30 条，hasNextPage=true。
  - 两个响应分别于 2026-12-10 10:36:13.488Z 和 2026-12-10 10:36:13.911Z 记录，间隔约 0.42 秒。
- Steam 前置依赖探测及 Supply Station 目录、详情、下载 descriptor 探测完成。
- 手动 opt-in 的真实 Supply Station UGC 文件传输步骤为 skipped；本次没有新的真实文件传输验收。

## 构建产物

- unsigned IPA artifact ID：16397325310
- [Run #604 artifact](https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/48526029105/artifacts/16397325310)
- 上传 ZIP：1,579,015 bytes；GitHub digest：sha256:d44a4aa62ad13ccb35418a7bd08c2b2d8d45362b7e15fcf09389421cac72c2a3。
- 提取的 IPA：1,592,628 bytes；SHA-256：948add7e42689e10999b80fe8ddadd61bc5acc1677c19a6e522d1c61bc246d00。
- Bundle ID：com.sx103057.workshopdownloader；版本：0.1.0 (1)。
- 包内无签名目录和 provisioning profile；此 IPA 是 unsigned，安装前必须按用户自己的签名方式签名。
- Artifact 预计于 2026-12-17 10:36:38 UTC 过期。

## 当前实机验收状态（截至 2026-12-10）

本节按用户对前序对话的回顾修正；不再把已做过的项目列为新一轮必测任务。

### 已完成 / 不要求重复验收

- Steam CM 7 天、30 天、365 天排序及分页：本次 iPad 日志已验证，30 天与 365 天各自第 1、2 页均成功；分页滚动锚点均校验通过。
- 补给站图片：本次 iPad 第 1、2 页均通过 Steam CM 补齐 30/30 条预览信息，图片实际从 `images.steamusercontent.com` 加载并赋值。此处只代表显示用图片 fallback，不改变补给站条目与下载数据来源。
- 大型 STS2 Mod `3829924471`（AppID `2868840`）：用户确认此前已做过 iPad 实机测试；从必测列表移除，不要求重复下载。
- 前置依赖流程：前序工作已围绕缺失前置后继续下载、下载进度反馈、前置已安装后再次请求仍展示检查结果进行实现与验收；按用户回顾不再列为本轮必测项。本次日志另验证 `3850255698 → 3747602295`，并验证该前置返回 0 个子依赖，依赖图 `unresolved=0`。如果以后发生 UI 或队列回归，再针对具体回归排查。

### 网络环境说明（不作为当前阻塞项）

- 本次设备日志中的 Steam CM 请求多次记录 `proxyConnection=false`，且香港 CM 节点服务请求成功。这能证明本次设备连接没有被该诊断标记为代理连接，但日志本身不能确定设备所在国家/运营商，也不能单独当成“大陆各运营商直连均通过”的证明。
- 项目此前确实做过补给站网络可达性与超时诊断；大陆网络在不同节点/运营商上的稳定性属于持续观察项，不应再要求用户为了完成当前 PR 而重复做一轮无明确目标的网络测试。只有实际出现大陆网络回归时，再收集对应失败请求与运营商环境。

### 当前待办

- 本轮没有需要用户重复执行的强制实机验收项。
- Run #604 unsigned IPA 仍需按用户自己的签名方式签名后方可安装；构建信息见上文。
- 后续工作转为代码审查、PR 变更核对与发布决策；PR 仍保持 Draft / Open / Unmerged，未经用户明确授权不得合并。

## 分支与 PR 状态

- 所有代码和文档更改都只在 feat/pics-workshop-depot-integrated。
- PR #2 保持 Draft / Open / Unmerged。
- main 未修改，未执行合并。
- 本次没有改变 Steam 的访问控制，也没有绕过 STS2 Manifest 授权。

## PR 代码审查补充 — Steam CDN 授权 host/vhost 修正（2026-12-10）

### 发现与修正

- Steam 内容服务器目录返回两个不同字段：物理服务器 `host` 与内容请求使用的虚拟主机 `vhost`。本项目构造 manifest/chunk URL 时使用 `vhost`，但先前请求 `ContentServerDirectory.GetCDNAuthToken#1` 时误传物理 `host`。
- 当两个字段不同，token 请求所绑定的主机可能与实际下载 URL 不一致，导致需要 CDN token 的服务器无法通过授权重试。
- 已改为两个请求都使用 `server.cdnAuthHostName`（当前映射为 `vhost`）。新增目录 fixture，明确令 `host=cache-b-edge.example.test`、`vhost=cache-b.example.test`，并断言 CDN 授权 host 选择 vhost。
- 代码提交：`6be5f48c9a7d0cacc40bcf7cd9a2434cfd86c274`
- 回归测试提交：`63354d2d56aea5f702bd2078d0a4d226f8efeff9`

### CI #606 验证

- [GitHub Actions Run #606](https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/48533554338) 成功，测试 head SHA：`63354d2d56aea5f702bd2078d0a4d226f8efeff9`。
- iOS Release 编译成功；Smoke Tests 全部通过；本地 HTTP 下载进度/取消集成测试通过。
- Steam 目录、PICS、匿名 CM UGC 授权、STS2 Manifest 授权、工坊查询/依赖及补给站目录/详情/descriptor 实时探测完成。
- 手动 opt-in 的真实 Supply Station UGC 文件传输仍为 skipped，本次不声称新完成了一次真实文件传输。
- unsigned IPA artifact：`16400830793`；ZIP 大小 1,579,043 bytes；SHA-256：`b0560645bbccfcb05b4133ab04e5a4383dbff88ded0a1be1e3993fa46d118e78`；过期时间 2026-12-17 11:19:53 UTC。

### 凭证与文件边界审查摘要

- Steam 显式 Manifest AccessDenied 不会退回未授权 CDN 请求；只有 transport/protocol unavailable 才尝试不带 request code 的公开路径。
- Steam PICS token、depot key、Manifest Request Code 与 CDN token 均未发现被写入诊断日志的代码路径；日志对 URL query、常见 token/key/request-code 字段做脱敏。
- Steam 与 Supply Station 任务 handler 按来源隔离。持久化任务记录只保存来源、条目 ID、状态和必要版本信息；含 URL scheme 的失败文本会在写入任务记录前替换为通用提示。
- Supply Station descriptor 校验 HTTPS endpoint、token origin 与过期时间；CDN token 只在下载 session actor 中缓存；Supply Station 跨 origin 或非 HTTPS 重定向被拒绝。
- Manifest 文件路径拒绝绝对路径、`.`/`..` 分量和符号链接条目；下载文件通过 staging 写入并在 SHA-1 校验成功后提交；失败会清理暂存与已发布文件。
- 非阻塞优化观察：Steam CDN token 当前按每次 401/403 触发请求，未建立跨 chunk 的下载级 token cache。若以后有真实 Steam CDN token-auth 服务器导致每个 chunk 重复申请，再依据 expiry 实现有界缓存；当前未观察到该行为，也不作为本轮阻塞项。
- Steam CDN 的 HTTP redirect 目前仍使用 URLSession 默认处理；没有证据表明临时授权参数被转发到第三方，也没有在不了解 Steam CDN 合法跳转行为前强行收紧。若后续出现跨主机 redirect 日志，再针对具体行为验证。

