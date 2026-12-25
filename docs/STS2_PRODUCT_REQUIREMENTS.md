# STS2 产品需求与验收计划

## 1. 产品定位

本项目是 iPhone / iPad 上的 Steam Workshop 下载工具，首要场景为《Slay the Spire 2》（STS2）。下载器不运行游戏，也不执行 Mod；职责是获取公开 Workshop 内容、完整保存文件并提供导出。

- STS2 Steam Workshop AppID：`2868840`
- Workshop 页面：<https://steamcommunity.com/app/2868840/workshop/>
- 公开条目详情：通过 `ISteamRemoteStorage/GetPublishedFileDetails/v1/` 按 PublishedFileID 查询。
- 公开工坊浏览/关键词搜索已接入：请求 Steam Community `/workshop/browse/` 页面并解析公开 HTML/SSR 数据，不在客户端内置 Steamworks Web API key，也不依赖第三方凭证服务。
- 搜索支持关键词、趋势排序、近 7 天范围和分页；默认 AppID 为 STS2 `2868840`。手动链接/ID 查询仍作为备用入口。
- 搜索只证明条目可被公开列表展示，不代表 SteamPipe Manifest/CDN 授权一定允许匿名下载。

## 2. 下载流程

1. 默认填入 AppID `2868840`；用户可搜索公开工坊列表，也可输入 PublishedFileID 或粘贴 Steam 工坊详情链接。
2. 查询 Steam 公开条目详情，确认返回状态、可见性和封禁状态。
3. 若 Steam 返回 `file_url`，走受限大小的普通直链下载。
4. 若 Steam 返回 `hcontent_file` 与 `consumer_app_id`，走 SteamPipe UGC 流程；从 PICS 解析 Workshop depot，按 Steam 实际授权获取 manifest/chunks。
5. 完成文件组装和完整性校验后，保存到独立条目目录。
6. 用户通过 iOS 文件分享/导出将目录内容转移到目标电脑。

所有 Steam 授权拒绝、HTTP 401/403 和不可访问条目都应如实报错，不尝试绕过。

## 3. 文件结构要求

STS2 Mod 常见结构包含一个 JSON manifest，并按 Mod 功能需要包含 DLL 和/或 PCK。具体文件集合以每个 Workshop 条目实际发布内容为准，不能假定三种文件全部必需。

下载器必须：

- 保留 Steam manifest 提供的相对路径、子目录与文件名。
- 保证同一 PublishedFileID 的文件保存在同一条目目录。
- 不将所有文件扁平化，不擅自重命名、修改、合并或删除文件。
- 保留原始字节；下载后以 Steam 提供的长度、checksum、SHA-1 等校验结果为准。
- 对绝对路径、路径穿越、符号链接逃逸和异常文件大小继续执行现有安全限制。
- 不在 iOS 上加载或执行 DLL、PCK 或其他 Mod 内容。

当前 UGC 保存位置为 App 的 `Documents/Downloads/Workshop-{PublishedFileID}`。该目录适合导出与后续人工整理；它不是自动安装到另一台电脑 Steam 目录的功能。

## 4. 专项测试矩阵

尚未建立真实 STS2 测试样本集合。收集公开样本时，按实际文件清单分类，不预先编造 ID。

| 样本类别 | 重点检查 |
|---|---|
| 资源/PCK 为主 | PCK 完整性、文件名和相对路径 |
| 含 DLL 的 Mod | DLL 与 JSON/PCK 是否同目录、字节完整性 |
| 依赖型 Mod / 库 | 多文件和依赖说明文件是否完整保存 |
| 多文件、多层目录 | 目录结构不扁平化、不丢文件 |
| 大体积 Mod | 下载上限、进度、取消清理、磁盘空间错误 |
| 更新后的 Mod | 新旧 PublishedFileID/manifest 内容差异、重复下载目录处理 |

每个样本记录：AppID、PublishedFileID、Steam 返回类型（direct / UGC）、文件数、相对路径列表、总字节数、校验结果、真机结果和网络环境。不要在日志或测试报告中记录任何密钥、token、request code 或 Cookie。

## 5. 当前验证边界

- 已在真实设备成功下载的样本：AppID `646570` / PublishedFileID `3677098410`。这是通用 Steam UGC 下载链路验证，不是 STS2 样本。
- STS2 专项尚需使用 AppID `2868840` 下的真实公开条目进行端到端验证。
- CI 在线探测、未签名 IPA 构建、真机安装、真机下载、导出到目标电脑、STS2 游戏内识别，是不同验证阶段，不能相互替代。
- 本工具不会替代 Steam 客户端的订阅和自动更新；不承诺所有条目都允许匿名访问。

## 6. 开发顺序

1. 先取得并验证若干 STS2 公开条目，覆盖不同文件结构。
2. 核对下载后的目录与文件清单，确保结构完整。
3. 优化 STS2 条目输入、详情展示、下载历史与导出体验。
4. 持续验证公开浏览/搜索在 iPad 实际网络中的可用性；当前 GitHub CI 已能从 Steam Community 页面解析 30 条结果，但这不等于国内网络或用户设备验证通过。
5. 最后评估更新检测、依赖关系提示和批量导出；不提前承诺自动安装。


## 7. 合集与 Mod 依赖的区分

Steam 的合集（Collection）用于组织多个 Workshop 条目；合集成员关系不是 Mod 的运行依赖声明。Steam Web API 提供单独的 `GetCollectionDetails` 查询合集信息，`IPublishedFileService` 的 `return_children` 参数可请求子条目 ID。即使一个条目返回 children，也不能据此认定这些条目都是运行时必需的依赖。

后续如实现合集支持，应将其显示为“合集包含的条目”，并由用户明确选择是否逐项下载；不得默认递归下载。Mod 依赖应另行依据作者明确声明的依赖元数据或说明识别，并展示证据来源。当前版本尚未实现可靠的依赖自动识别。


## 8. STS2 匿名 Manifest 授权实测（2026-12-03）

样本 AppID `2868840` / PublishedFileID `3737335127` 已确认详情查询、匿名 CM Logon 和公开 AppInfo 查询成功；但 `GetManifestRequestCode` 返回 `EResult=15 (AccessDenied)`。这不是“下载器已完成 STS2 下载”的证据，也不能仅凭该错误断言唯一原因是缺少游戏许可。Steam 可能同时检查账号许可及 AppID、DepotID、ManifestID、branch 的匹配关系。

客户端现已将 `app_branch="public"` 显式写入请求，下一轮真机复测用于排除默认分支字段歧义。若仍被拒绝，先核对公开 AppInfo 中 Manifest 的 branch 归属；参数无误仍拒绝时，按 Steam 服务端授权结果停止，不做凭证共享或授权绕过。


## 9. 公开工坊浏览 CI 验证（2026-12-03）

- GitHub Actions Run `47015972751`（commit `20a08215e909b825c90ee264d214b7ee58f54e56`）完成，整体 `success`。
- Live probe 请求 STS2 AppID `2868840` 的 Steam Community Workshop browse 页面，解析到第 1 页 30 条结果，`hasNextPage=true`；前 5 条均有 PublishedFileID、非空标题和预览图 URL。
- 该结果证明 GitHub Actions runner 上公开页面请求与解析器工作；尚未证明用户 iPad 或国内网络可访问，也不证明这些条目可通过 SteamPipe 匿名下载。
- 同一 Run 的 STS2 Manifest Request Code probe 仍返回 `EResult=15 (AccessDenied)`；浏览成功与下载授权失败是两个独立结果。
- 未签名 IPA artifact ID `15676496186`，下载 ZIP SHA-256 `daaebfc3d274f0c2d5da828d89d8847131d1dc28c584588a31eddb0bd630ddb9`，内部 IPA SHA-256 `cb5db76775a7bfd9af5f040898574a92b31dd4d1f290f3940d2bec5515a83a6a`；已检查 ZIP 完整性。Artifact 到期时间 `2026-12-10`。


## 10. 列表导航、排序和网络容错（2026-12-03）

- 发现列表“查看”现在使用独立条目详情 sheet；详情不再插入发现列表底部。
- 分页改为上一页/下一页，切页时替换当前 30 条结果，不再把所有页累加到同一列表。
- SSR/legacy 解析器按 Steam 响应顺序保留结果，并稳定去重 PublishedFileID；不在客户端按名称或 ID 二次排序。当前排序仍为 Steam 趋势排序（近 7 天），排序异常需通过真机日志核对 Steam 原始响应顺序。
- Steam Workshop 浏览和公开条目详情请求使用 30 秒超时，并对超时、DNS 失败、连接失败、网络中断等临时错误最多重试一次；重试等待 2 秒。若大陆网络无法连接 Steam Community/API，有限重试不能替代可用网络路径。
- 错误提示明确区分超时和网络不可达；不引入第三方凭证中转。
- Run `47020129996`（commit `0beef3ee88707804687ffcfaa95a7a15cbdb19a9`）完成成功：iOS Release build、34 项 smoke tests、下载进度/取消测试、在线探测、unsigned IPA packaging 全部通过。
- Run `47020583034`（commit `a55c738ff2e7b80385c37b3d8c0ae7f578747da9`）完成成功：相同测试通过；Live STS2 browse 解析 30 条且有下一页；STS2 Manifest Request Code 仍返回 EResult=15 AccessDenied。
- 最新 artifact ID `15679580422`，ZIP SHA-256 `8f9459efb7dce131c99de65e05c8e4dc38b4800c35dbeb9570041d81c2673057`；内部 IPA SHA-256 `0e8c5163445c7e6d61094d6755f36d57cc05343ae7fa065d6cecef7a027d1c0a`。ZIP 与 IPA 均通过完整性检查。未签名，Artifact 到期时间 `2026-12-10`。
- 验收边界：GitHub runner 成功不能替代 iPad 真机和中国大陆网络验证。下一步重点是让用户在目标网络测试列表顺序、分页、详情 sheet、预览图和超时日志。

## 11. Steam 与尖塔补给站的数据来源、展示和一致性规则（2026-12-04）

### 产品取舍

不以补给站替换现有 Steam 浏览，也不要求用户在两个互不相干的页面间反复切换。保留 Steam 搜索、排序、分页、手动链接/ID 查询和详情能力；把补给站目录作为第二个正式来源接入发现体验。界面可以提供“全部 / Steam / 补给站”来源筛选；“全部”是合并展示，不代表把不同来源的字段混成一条记录。

### 身份是合并前提

- Workshop 条目的稳定身份使用 `AppID + PublishedFileID`，不能只按标题、作者名或图片去重。
- 任何跨来源补充或跳转前，必须确认两个响应的 AppID 与 PublishedFileID 均匹配当前条目。
- 身份缺失、冲突或无法确认时，保留为独立来源记录，不做自动合并，也不触发跨来源下载。
- Steam 与补给站同 ID 的条目可以在“全部”列表中去重呈现，但内部仍保留各自来源记录和原始字段，供详情页校验及下载路由使用。

### 字段来源与冲突处理

每个字段必须保留来源标记，不设置一个没有来源信息的“万能 Mod 模型”。

- Steam 返回的标题、作者、简介、标签、统计数据等标记为“Steam 提供”；补给站返回的字段标记为“补给站提供”。不能把补给站缓存的字段标成 Steam 实时数据。
- Steam 详情请求成功且身份匹配时，Steam 详情作为 Steam 工坊条目身份和 Steam 发布信息的主要核对依据。补给站详情仍保留为补给站来源，不静默覆盖 Steam 字段。
- Steam 详情不可用时，可以展示补给站提供的标题、简介和图片，但必须明确标记“补给站提供，尚未通过 Steam 详情核对”；不得显示成已由 Steam 验证。
- 两个来源的标题、简介、作者或更新时间不一致时，不拼接、不任选一个冒充权威。详情页优先展示与当前浏览来源一致的内容，并明确标注来源；存在差异时提示“来源信息不一致”，允许查看另一来源原文。
- 图片 URL、订阅数、浏览数和文件大小都要标明来源。图片能打开不等于 Mod 文件真实或完整；补给站统计不能冒充 Steam 官方统计。
- 描述保留原始来源文本，经过现有 BBCode/HTML 安全格式化后展示；格式化只改变显示，不改写或补造作者内容。缺失字段明确显示“该来源未提供”，不从另一来源无标记地填空。

### 下载与详情必须保持同一身份

- 用户从哪个来源的条目发起下载，就创建对应来源的任务；详情页展示的来源、任务记录的来源和实际请求的下载来源必须一致。
- 补给站下载必须先取得 descriptor，并严格校验 descriptor 的 AppID、PublishedFileID 与用户选择的条目完全一致；不匹配即停止，不能回退到相似标题或其他 ID。
- descriptor 的 `UGC` / `DIRECT` 是实际传输模式的唯一判定依据。UGC 使用 descriptor 指定的 manifest/depot/key/CDN 资源；DIRECT 使用经校验的 HTTPS 直链。不能因为 Steam 匿名下载失败就悄悄改走补给站，也不能把补给站失败伪装成 Steam 下载。
- 下载页和历史记录显示来源及模式，例如“补给站 · UGC”或“补给站 · DIRECT”；Steam 原生路径显示“Steam”。来源不可确定时明确报错，不猜测。
- descriptor 的标题、文件名和文件大小属于下载服务提供的元数据；可以用于任务文件命名和传输校验，但必须保留其来源，不得静默覆盖详情页中来自 Steam 的标题或简介。
- 下载完成后以实际文件清单、字节数及可用的校验值为准。列表可见、详情可读、descriptor 获取成功、文件下载完成和文件完整性校验通过，是不同状态，不能互相替代。

### 发现页体验

- 保留现有 Steam 搜索和手动 ID/链接入口，不因接入补给站而移除。
- 新增补给站来源入口；初期可以先提供清晰的来源切换，稳定后再提供合并列表。合并列表按 `AppID + PublishedFileID` 去重，但展示来源标记。
- 排序必须使用当前来源真实支持的参数。Steam 的排序参数和补给站的 `recent / updated / subscriptions / popular` 不做一一映射或伪造等价；跨来源“全部”排序若没有可比较的同口径指标，应分组展示或明确说明排序口径，不制造虚假的全局排名。
- 搜索、分页、排序状态按来源分别维护；切换来源不能把上一来源的页码、排序或搜索结果误用到另一来源。
- 详情页保留原有完整简介、图片、标签和文件信息体验，并增加来源标记、来源差异提示和明确的下载来源说明。不能为了界面简洁而隐藏会影响下载判断的冲突。

### 分阶段验收

1. 先完成补给站真实响应 schema 与字段来源映射；未确认的字段保持可选，不猜字段名。
2. 单独完成补给站目录、详情、搜索、排序和分页；Steam 原有功能回归测试必须保持通过。
3. 建立跨来源身份校验、字段冲突和来源标记的离线测试，再开放合并列表。
4. 分别验证 Steam、补给站 UGC、补给站 DIRECT 的下载路由；对身份不匹配、descriptor 过期、内容版本变化、来源不可用和授权拒绝进行负向测试。
5. 真机核对详情文本、图片、文件名、文件结构和校验结果。CI 在线探测只证明接口可达和解析，不等于真实文件端到端验证。

本节是产品与数据一致性约束。具体 UI 形式可以迭代，但身份校验、字段来源可追溯、下载来源不偷换和错误不伪装这四条不可省略。

