# 项目进度补记（2026-12-03 10:43 UTC）

## Run 224：删除 Mod 后残留“下载任务已完成”状态修复

- 用户反馈：下载并删除某个 Mod 后，再次打开该 Mod 的详情页，底部仍显示“下载任务已完成”。
- 根因：已完成任务账本（DownloadTaskStore）与下载历史（DownloadHistoryStore）分开持久化。删除历史及本地文件时，旧逻辑没有同步删除任务账本中的 `.completed` 记录；详情页仍从任务账本读取状态，因此显示陈旧完成状态。
- 修复代码提交：`7f2e50ad647f79fc505321dc57a40b69ce680889`。新增专用 `removeCompleted(id:)`，只允许清理已完成任务；删除历史后按 AppID + PublishedFileID 检查是否仍有其他历史记录，没有才清理相应完成任务。应用启动恢复后也会清理找不到对应历史的旧完成记录。
- 安全保护：仅在下载历史成功加载后执行对账；如果同一 Mod 仍有其他有效下载历史则保留完成状态；缺少 AppID 或 PublishedFileID 的记录不会被清理。
- 测试补充提交：`ecdf03cb5d71b6a8b49dc0dfbdb5fe9f7bae85c9`，验证专用接口删除完成任务、普通删除接口仍拒绝删除完成任务，以及删除结果确实持久化。
- Actions Run 224：<https://github.com/SX103057/111111111111111/actions/runs/47088348825>，验证 HEAD `ecdf03cb5d71b6a8b49dc0dfbdb5fe9f7bae85c9`，结果 success。Xcode generic iOS Release build、Steam depot manifest parser smoke tests、direct-download progress/cancellation tests、Steam 在线诊断步骤、unsigned IPA package/upload 全部成功。
- Run 224 unsigned IPA artifact：ID `15709117831`，名称 `WorkshopDownloader-unsigned-IPA`，ZIP 大小 782,134 bytes，SHA-256 `c6c29dad38d41fd675a9d7fd82c4a8a43b9b53d508c98b8e86fb0c7aa0f3611d`。链接：<https://github.com/SX103057/111111111111111/actions/runs/47088348825/artifacts/15709117831>。到期时间：2026-12-10 10:42:08 UTC。该 IPA 未签名。
- 当前整合分支 HEAD：`ecdf03cb5d71b6a8b49dc0dfbdb5fe9f7bae85c9`。PR #2 仍为 Draft/Open，未合并。
- **仍需 iPad 实测**：安装本次 IPA 后，先确认旧版本遗留的已完成任务状态会在启动对账时消失；再下载一个 Mod、删除其下载历史和本地文件，重新打开详情页，确认不再显示“下载任务已完成”。同时确认同一个 Mod 若仍有另一条有效下载历史，完成状态不会被误清理。
- 本次 CI 通过只证明编译和自动化测试通过，不等于 iPad UI 实测通过。IPA 是未签名构建产物，需要用户使用自己的合法签名方式签名安装。


## 后续推进清单（版本检测暂缓，主线优先）

### 未来功能：Mod 版本与更新检测（暂不进入当前开发）

- 作者版本号：先调查 STS2 工坊 Mod 的真实文件结构，只读取作者明确提供的元数据；没有可靠版本字段时显示“未提供”，不从简介或文件名猜测。
- Steam 更新时间：读取公开详情中的 `time_updated`，单独标记为“Steam 更新于”，不得冒充作者版本号。
- 内容版本标识：评估 `hcontent_file` / manifest ID 是否适合作为内容变化标识；UI 不将其称为语义版本号。
- 更新状态：在标识可靠且本地存在下载记录时比较远端与本地值，显示“有更新 / 最新 / 无法判断”；不自动覆盖本地文件。
- 数据流梳理：Steam 详情 → 详情页 → 下载请求 → 下载历史 → 已下载列表；先明确持久化迁移与兼容策略，再实现。
- 验收：至少使用多个真实 STS2 Mod 样本验证元数据格式、更新前后标识变化和误报边界。

### 当前主线：完成 STS2 公开工坊下载闭环

1. 继续核对 STS2 AppID `2868840` 的公开 AppInfo、Workshop depot、manifest branch、manifest ID 与 Manifest Request Code 请求参数，定位 `EResult=15 (AccessDenied)` 的可证实原因。
2. 将“浏览成功、详情查询成功、匿名 CM 登录成功、manifest 授权成功、文件下载及校验成功”分别记录，禁止把前几项误报为下载成功。
3. 只使用公开条目和 Steam 实际授予的访问权限；若服务端仍拒绝，保留准确错误并停止，不使用他人凭据或尝试绕过。
4. 扩充公开 UGC 完整下载样本，优先覆盖 STS2 的真实文件清单；同时保留已有通用公开样本回归。
5. 对每次代码修改执行 Release build、自动化测试、在线探测和未签名 IPA 打包；真机安装、目标网络下载及导出必须单独标记为待实测，不能由 CI 代替。
6. 继续完善日志的可诊断性，确保记录阶段、请求类别、错误码和耗时，但不记录 Cookie、token、request code、密钥或其他凭证。

### 当前已知边界

- 当前开发分支 HEAD：`a0858191b7e3363c25b92583679e0a16e36c9501`（本清单提交前）。
- PR #2 继续保持 Draft/Open，不擅自合并。
- 仓库 GitHub 元数据显示为 Public；若预期为私有，需要用户在 GitHub 设置中自行确认。


## Run 226：public branch 编码修正后的 STS2 授权复测（2026-12-03 11:01 UTC）

- 代码提交：`f60cd4c42028e4bea886192e6da01e6d2aafb227`，将 public 分支从 Manifest Request Code 请求中省略 field 4；非 public 分支仍发送 `app_branch`。新增默认 public、大小写 PUBLIC、beta 三组回归断言。
- Actions Run 226：<https://github.com/SX103057/111111111111111/actions/runs/47091445808>，HEAD 与上述提交一致，结果 **success**。
- 验证结果：Xcode generic iOS arm64 Release build 成功；42 项 smoke tests 通过；本地 HTTP 下载进度/取消测试通过； unsigned IPA 成功打包并上传。
- 在线正向对照：公开样本 AppID `646570` / PublishedFileID `3677098410` 的匿名 CM 登录、Manifest Request Code、Depot Key（32 bytes）、VZstd Chunk 解码、文件组装、SHA-1 校验及 staged write 全部成功。
- STS2 在线复测：PICS AppInfo 确认 Workshop depot 为 `2868840`；三个公开条目 `3737335127`、`3747602295`、`3747501308` 均解析出 manifest，使用 `appID=2868840`、`depotID=2868840`、`branch=public` 请求授权，结果全部为 `EResult=15 (AccessDenied)`；汇总 `requested=3, eligibleManifestItems=3, granted=0, accessDenied=3`。
- 结论边界：public branch 字段编码已按 ValvePython 的公开实现对齐，但未改变 STS2 授权结果。通用匿名下载链路由 646570 正向样本证明可工作；STS2 当前拒绝发生在 Manifest Request Code 阶段。仅凭 EResult 15 不能确定服务端拒绝的具体规则，不能把它直接等同于“所有公开 STS2 Mod 均禁止匿名下载”。
- 下一步诊断顺序：核对 STS2 的公开 AppInfo 中 Workshop depot / manifest branch 元数据与 item 的 `consumer_appid`、`hcontent_file` 映射；再检查是否存在可公开验证的同 AppID 授权样本。若仍无授权，保留明确的 AccessDenied 错误并评估合规替代来源，不尝试绕过 Steam 权限。
- Run 226 unsigned IPA artifact：ID `15711016345`，大小 781,918 bytes，SHA-256 `a36f1dab7032d1da7dad90f22c9d2f8b62724c0d9d05b2d8e77f12e753137e03`；链接：<https://github.com/SX103057/111111111111111/actions/runs/47091445808/artifacts/15711016345>；到期 2026-12-10 11:01:08 UTC。未签名，尚未进行 iPad 真机安装测试。
- PR #2 继续保持 Draft/Open，未合并。仓库 API 当前显示为 Public；如原本预期为私有，请用户自行核对可见性设置。


## Run 227：扩大 STS2 匿名授权样本后的复测（2026-12-03 11:12 UTC）

- 代码提交：`3d51b432327b5cfe3d97c3fa2e08b7d4e0e7d599`，只扩展在线诊断样本，不修改应用运行时代码。
- Actions Run 227：<https://github.com/SX103057/111111111111111/actions/runs/47093211677>，HEAD 与上述提交一致，结果 **success**。
- STS2 在线复测：六个公开条目 `3737335127`、`3747602295`、`3747501308`、`3850021476`、`3850018136`、`3849998962` 均成功解析 Manifest ID；匿名 CM LogonResponse 均被接受；六次 Manifest Request Code 均返回 `EResult=15 (AccessDenied)`。汇总：`requested=6, eligibleManifestItems=6, granted=0, accessDenied=6`。
- 正向对照：同一 Run 中 `646570 / 3677098410` 再次成功完成匿名 Manifest 授权、32-byte Depot Key 获取、Depot 下载、Chunk 解码、文件组装及 SHA-1 校验。
- 结论：失败稳定发生在 STS2 Manifest Request Code 授权阶段；当前证据排除了单个 item 异常、Manifest ID 缺失、匿名 CM 登录失败以及通用匿名下载链路整体不可用等解释。仍不能仅凭 EResult 15 确认 Steam 服务端具体拒绝规则，也不能将样本结果扩大为对所有 STS2 条目的绝对断言。
- 下一步：停止盲目调整请求字段；对照检查公开 AppInfo 的 Workshop depot 定义、branch/manifest 元数据与 item 的 `consumer_appid`、`hcontent_file` 对应关系；寻找同 AppID 下可公开验证的授权正向样本。若服务端持续拒绝，保留准确错误并评估由作者/发行方提供的合法下载渠道，不尝试绕过 Steam 权限。
- Run 227 unsigned IPA artifact：ID `15712922228`，ZIP 大小 781,917 bytes，SHA-256 `d86c29e9e9d549c6504c7b99a2ba3be702dab9c496d526225d5e73f9dae36ffa`；链接：<https://github.com/SX103057/111111111111111/actions/runs/47093211677/artifacts/15712922228>；到期 2026-12-10 11:12:42 UTC。未签名，尚未进行 iPad 真机安装测试。
- PR #2 继续保持 Draft/Open，未合并。仓库 API 当前显示为 Public；如原本预期为私有，请用户自行核对可见性设置。


## Run 227 后的协议边界复核

- Run 225 的早期 STS2 探测显式发送 `app_branch=public`，三个样本均 AccessDenied；Run 227 对六个样本省略 public branch 字段后仍全部 AccessDenied。因此当前证据不支持把 branch 字段编码视为拒绝的根因；不要继续围绕 public 字段做无依据的反复改动。
- 当前 `SteamAppInfoParser.workshopDepotID(from:)` 只读取 PICS `depots/workshopdepot` 数值，不读取该 Depot 的其他 manifest/branch 元数据。Run 227 日志只确认 `workshopdepot=2868840`，不能据此声称已经验证完整 branch/manifest 元数据一致性。
- 第三方公开协议实现与 SteamKit/DepotDownloader 资料显示，UGC 下载流程仍会检查 App/Depot 访问权限；这与付费 App 的匿名授权失败现象相符，但不构成 Steam 对 STS2 具体拒绝原因的官方确认。EResult 15 只表示 AccessDenied。
- 后续只做可证实的只读诊断：记录并核对 Workshop details 的 `consumer_app_id`、PICS `workshopdepot`、item `hcontent_file` 映射及公开 AppInfo 中可见的 depot 元数据；若仍无权威证据，结论保持“匿名会话无权获得该 Manifest 的下载授权”。不加入凭据伪造、token 重用或访问控制绕过逻辑。


## DepotDownloader UGC 流程对照（2026-12-03；只读代码审查）

对照 SteamRE/DepotDownloader 当前公开实现后，确认以下实现差异与边界：

- DepotDownloader 的 `DownloadPubfileAsync(appId, publishedFileId)` 使用调用者传入的 `appId` 查询条目详情；当条目有 `hcontent_file` 时，将其作为 manifest ID，并以 `(appId, hcontent_file)` 进入 UGC 下载流程。之后从同一 AppID 的 AppInfo 读取 `depots/workshopdepot`，并将 UGC manifest 对应的 DepotID 替换为该 Workshop depot。
- DepotDownloader 的 UGC 路径在请求 Manifest 前，会先检查账户是否有权访问 AppID；解析 Workshop depot 后，还会检查账户是否有权访问该 Depot。其匿名账户访问检查使用公开匿名许可包数据，并额外考虑 AppInfo 的 `FreeToDownload`。这说明“CM 匿名登录成功”不等于“目标 App/Depot 已获下载授权”。
- 当前本项目的调用链则从详情响应读取 `consumer_app_id`，将其作为 AppID；再读取该 AppID 的 `workshopdepot`，最后把 `consumer_app_id + workshopdepot + hcontent_file` 传入 Manifest 授权请求。Run 227 的汇总日志没有逐条记录 `requested appID` 与 `consumer_app_id` 的对应值，因此尚不能从该 Run 证明二者逐条相等。STS2 的既有诊断均以 2868840 为请求 AppID，且 PICS workshopdepot 为 2868840，但应补充无敏感信息的逐项映射日志后再作严格结论。
- DepotDownloader 对 UGC 使用调用者 AppID，并不会把 `consumer_app_id` 作为它的下载 AppID；这构成值得核对的实现差异，但不能单凭第三方工具的做法认定本项目使用 `consumer_app_id` 一定错误。必须先用同一公开条目确认请求参数和字段语义。
- DepotDownloader 的 UGC 路径把默认分支传给 Manifest Request Code 请求，但其 `hcontent_file` 是 UGC manifest ID；它不会用普通游戏 Depot 的 `manifests/public/gid` 去替代该 UGC manifest。故不应把 UGC 的 `hcontent_file` 与普通游戏 Depot 的 public manifest GID 混为一谈，也不应仅因 workshopdepot 是一个标量就推断其自身必有可读取的常规分支 manifest 表。
- 当前本项目的 `SteamAppInfoParser.workshopDepotID(from:)` 仅解析 `depots/workshopdepot` 标量；对当前 UGC 下载路径而言，这与 DepotDownloader 读取该字段的方式一致。下一步应优先核对 AppID 来源、Workshop depot 映射和账户授权边界，而不是盲目扩展普通 Depot 的 manifest 分支解析。

### 下一步（不改变授权行为）

1. 在诊断日志中记录非敏感的 `requestedAppID`、`consumerAppID`、`resolvedWorkshopDepotID`、`manifestID`，并输出相等性判断；不记录任何凭据或授权令牌。
2. 使用 STS2 多个公开条目验证上述映射是否稳定；若 requestedAppID 与 consumerAppID 不同，先查清 API 字段语义再决定调用参数，不自动猜测或静默替换。
3. 不实现第三方工具的账户授权绕过，不复用任何其他账户凭据。匿名 Manifest 请求仍被拒绝时，保留 Steam 返回的 AccessDenied，并把“缺少 App/Depot 访问权限”记录为可能原因而非已证实根因。

参考：
- SteamRE/DepotDownloader `ContentDownloader.cs`：`ProcessPublishedFileAsync`、`DownloadPubfileAsync`、`DownloadAppAsync`、`AccountHasAccess`。公开源码：<https://github.com/SteamRE/DepotDownloader/blob/master/DepotDownloader/ContentDownloader.cs>
- SteamRE/DepotDownloader `Steam3Session.cs`：Manifest Request Code 请求与匿名会话提示。公开源码：<https://github.com/SteamRE/DepotDownloader/blob/master/DepotDownloader/Steam3Session.cs>


## consumer_app_id 字段语义补充（Steamworks 官方结构定义）

- Steamworks 的 `RemoteStorageGetPublishedFileDetailsResult_t` 将 `m_nConsumerAppID` 明确定义为“将消费该文件的 App ID”；因此 Web API 响应中的 `consumer_app_id` 是目标消费应用标识，不是作者应用标识，也不是 manifest/depot 标识。
- 这支持本项目把 `consumer_app_id` 作为 Workshop UGC 的目标 AppID。SteamRE/DepotDownloader 的 `-pubfile` 路径使用调用者显式传入的 AppID，是其命令行接口设计；它没有读取响应中的 `consumer_app_id`，不能单凭这一点认定本项目参数错误。
- 对本项目而言，仍应把用户当前浏览/输入的 AppID 与详情返回的 `consumer_app_id` 一并记录并比较。若二者不一致，应明确报告条目所属消费应用与当前浏览 AppID 不一致，不能静默把差异当作正常；但不能仅凭字段不同就断言 Steam 的 AccessDenied 一定由此造成。
- 官方参考：<https://partner.steamgames.com/doc/api/ISteamRemoteStorage>（`RemoteStorageGetPublishedFileDetailsResult_t.m_nConsumerAppID`）。


## 付费游戏与匿名 Workshop 授权的区别（2026-12-03）

用户提出：STS2 是付费游戏，Steam 可能因此禁止未购买者匿名下载其 Workshop Mod。该方向值得检查，但“付费”本身不足以解释当前对照结果：

- STS2 AppID `2868840` 是付费游戏；Steam 商店页面显示购买价格。
- 现有匿名下载正向样本 AppID `646570` 是原作《Slay the Spire》，同样是付费游戏；Steam 商店页面提供购买入口。Run 227 中，该 AppID 的公开 Workshop 项目 `3677098410` 已匿名完成 Manifest 授权、Depot Key 获取、内容下载、解码、SHA-1 校验和 staged write。
- 因此，不能推断“只要游戏是付费游戏，匿名用户就必然不能下载它的公开 Workshop 内容”。更准确的待验证假设是：Steam 对不同 App/Depot 的匿名许可包授权或 `FreeToDownload` 元数据配置不同。
- DepotDownloader 当前公开实现的 `AccountHasAccess` 逻辑会检查匿名用户许可包 ID `17906` 中的 AppID/DepotID，并检查 AppInfo `common/FreeToDownload`。这是第三方实现对 Steam 访问判断的参考，不是 Valve 对本项目拒绝原因的官方解释。
- 目前本项目只解析 AppInfo 的 `depots/workshopdepot`，没有解析 `common/FreeToDownload`，也没有读取匿名许可包 `17906` 的 appids/depotids。因此现有数据不足以判断 STS2 是缺少匿名 App/Depot entitlement，还是有其他服务端授权条件。
- 下一步应增加只读诊断：对 `646570` 和 `2868840` 同时读取并记录 AppInfo 的 `common/FreeToDownload`（只记录布尔值/缺失状态），并评估通过公开 PICS PackageInfo 响应只读检查匿名许可包 `17906` 是否包含对应 AppID / Workshop depot。该检查只用于解释授权边界，不得用来伪造许可、改变账户身份或绕过 Steam 的拒绝。
- 若匿名许可包数据不能被公开读取，或结果仍不能解释差异，则保持结论为“STS2 匿名会话的 Manifest Request Code 被 Steam 返回 AccessDenied，具体服务端规则未知”，不要将推测写成确定政策。

参考：
- Steam 商店：《Slay the Spire》AppID 646570：<https://store.steampowered.com/app/646570/>
- Steam 商店：《Slay the Spire 2》AppID 2868840：<https://store.steampowered.com/app/2868840/Slay_the_Spire_2/>
- SteamRE/DepotDownloader `ContentDownloader.cs` 中的 `AccountHasAccess`：<https://github.com/SteamRE/DepotDownloader/blob/master/DepotDownloader/ContentDownloader.cs>


## Run 246 与 Manifest 回退安全边界复核（2026-12-04）

- Run 246：<https://github.com/SX103057/111111111111111/actions/runs/47245346551>，应用代码 SHA `8e13a621a340135b0e33ce01f1ac9345659b4dbf`，整体 success。
- Xcode iOS Release build 成功；42 项 smoke tests 通过；本地 HTTP 下载进度/取消/404/大小限制测试通过；未签名 IPA 打包成功。
- Package `17906` 的匿名许可包 KeyValues 内容仍不能由当前解析器解析。该查询已降为 best-effort，不再阻断公开 AppInfo：STS2 `2868840` 成功解析 `workshopdepot=2868840`。
- STS2 在线授权探测共检查 6 个公开条目：5 个条目具有可用 Manifest 信息，5 个均在 `ContentServerDirectory.GetManifestRequestCode#1` 收到 `EResult=15 (AccessDenied)`；另 1 个条目因详情结果异常且缺少 Manifest 字段而跳过。没有任何 STS2 Manifest Request Code 获批。
- 正向对照 `646570 / 3677098410` 的匿名 CM、Manifest、Depot Key、VZstd 解码、文件组装和 SHA-1 校验仍成功。此对照不能证明 STS2 有权匿名访问。
- 复核发现旧下载主流程对所有 Manifest Request Code 错误都无差别尝试无 code CDN URL。现已收紧：匿名 Logon 被拒绝、服务方法明确拒绝、未授予 Manifest Request Code 时 fail closed；只有 CM/网络传输不可用、无法取得服务端授权判断时才尝试公开 CDN 路径。HTTP 401/403 仍是拒绝，不请求或伪造授权。
- 本轮新增回归断言覆盖显式拒绝与纯传输故障的分流。该代码修改尚待新的 Actions run 验证。
- Run 246 未签名 IPA artifact：ID `15793921460`，802,785 bytes，ZIP SHA-256 `960f4f7ae3f6ac4e1a4e80035f57d05b3cb8743e562e945d8c8ea7c45fca38b2`；<https://github.com/SX103057/111111111111111/actions/runs/47245346551/artifacts/15793921460>；到期 2026-12-11 01:42:07 UTC。未在 iPad 真机安装验证。
