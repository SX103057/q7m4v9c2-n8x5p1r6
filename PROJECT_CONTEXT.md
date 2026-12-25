# 项目长期上下文（每次继续开发前先读）

> 本文件是本仓库的项目记忆和工作约定。任何后续会话、代码代理或协作者在修改代码前，都应先阅读本文件与 \`docs/STEAM_UGC_PROTOCOL.md\`，然后以 GitHub 当前 \`main\` 分支为准重新核对状态。聊天记录只作辅助，不代替仓库现状。
>
> **状态更新规则：** 第 5 节和第 9 节是当前实现状态与下一步优先级的权威摘要；第 10 节及后续带日期的记录是历史变更日志。较早快照中的“尚未完成/待实机测试”不得覆盖后续明确记录的完成结果。

## 1. 项目身份与唯一工作仓库

- 项目：Workshop Downloader for iOS（iOS 创意工坊下载器）。
- 唯一目标仓库：<https://github.com/SX103057/q7m4v9c2-n8x5p1r6>
- 默认分支：\`main\`。
- Xcode 工程：\`WorkshopDownloader.xcodeproj\`。
- App target / scheme：\`WorkshopDownloader\`。
- Bundle ID：\`com.sx103057.workshopdownloader\`。
- 最低系统：iOS 16.0。
- 设备：iPhone 与 iPad（\`TARGETED_DEVICE_FAMILY = 1,2\`）。
- **不要再把旧仓库 \`SX103057/WorkshopDownloader-iOS\` 当成当前项目仓库。** 当前唯一仓库就是上面这个数字名称的仓库。

## 2. 产品目标

做一个原生 iOS / iPadOS 创意工坊下载器，目标不是把 APK 或 Android 运行时移植到 iOS。

优先目标：
1. 在 iPhone / iPad 上原生运行，界面使用 SwiftUI。
2. Steam 浏览默认使用匿名公开查询；需要账号会话时，用户可主动使用 Steam 官方二维码登录。下载只处理当前匿名会话或用户账号实际获准访问的内容，不保证登录后任何具体工坊条目都可下载。
3. 先让单个公开工坊条目的详情查询与下载可靠，再实现列表搜索、分页、任务队列和文件管理。
4. 数据来源保持可替换：优先验证补给站服务；Steam 公共协议作为另一个来源和 UGC 下载路径。
5. 尽量支持国内网络直连，但不能把“预期可直连”说成“已验证可直连”。必须在真实网络环境做测试。
6. 主要开发操作尽可能通过 GitHub 和远程 macOS Actions 完成，减少要求用户在 iPad 上手工敲代码、或必须拥有 Mac/Xcode 的步骤。
7. 输出未签名 IPA 只是构建产物；安装前仍需由用户通过自己的合法签名方式签名。

非目标和明确边界：
- 不收集 Steam 密码或 Cookie。Steam 浏览默认匿名；应用提供用户主动发起的官方二维码登录。二维码登录返回的刷新令牌默认仅保存在应用进程内；只有用户明确启用“在此设备记住 Steam 登录”时才保存在系统 Keychain，访问级别为 `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`。用户可清除本应用保存的会话。该登录仅提供账号会话，不保证 Steam 会授权访问任意具体工坊内容。
- 不尝试访问私有、付费、已删除、被限制或用户无权访问的项目。
- 不绕过 Steam 访问控制、加密、速率限制或补给站的访问限制。
- 不能假定所有 Steam 工坊条目都可匿名下载。
- 不把 Android APK、DEX、Android SO 或 Android 专用 Kotlin/JVM 组件直接塞进 iOS App。
- 不把尚未测试的接口地址、协议猜测或“已编译”写成“端到端已可下载”。

## 3. 用户工作方式与沟通约定

- 用户主要使用 iPad；优先给出实际可在 iPad 上完成的简单步骤。
- 用户编程基础有限，避免把大量手动工程操作丢给用户。能在仓库中直接完成的改动，优先通过 GitHub 文件/提交能力完成。
- 回答中文，客观、直接、短句；区分“已写入”“已编译”“已上传 IPA”“已安装”“真实网络下载验证”这几种完全不同的状态。
- 不要重复询问已在对话或此文件中明确的信息。
- 不要要求用户发送 GitHub PAT、密码、Steam 密码、Cookie、API 私钥或签名私钥。
- 发现仓库公开时，提醒用户不要把密钥、账号数据、私人日志或敏感信息提交进去。仓库当前可见性可能变化，每次重要工作时重新读取 GitHub 仓库元数据，不要仅依赖旧记忆。
- 用户说“继续”时，结合本文件的“当前状态”和“下一步”直接推进，不要重新从零问项目目标。

## 4. 技术路线与架构

### 应用层
- SwiftUI 页面、导航、输入校验、加载状态、错误信息、文件分享。
- 不要在 View 中直接放置复杂网络协议；使用独立客户端与服务层。
- 下载任务应有明确状态、取消、进度和来源信息。

### Core
- \`Core/Models\`：领域模型（工坊条目、版本、下载任务、结果）。
- \`Core/Sources\`：\`WorkshopSource\` 协议与数据源仓库，隔离来源差异。
- \`Core/Downloads\`：任务管理、文件保存、完整性校验、解压与文件导出。
- 后续可以加 SQLite 持久化，但不要在没有需求或测试前过早引入数据库。

### 数据源
- \`Sources/Steam\`：Steam Web API、公开工坊浏览，以及 SteamPipe/UGC 协议客户端。
- \`Sources/SupplyStation\`：补给站客户端；只有在确认接口、许可、参数、响应格式和访问限制后才接入。
- \`Sources/SteamWorkshopClient.swift\` 目前包含公开条目详情查询；后续应按职责拆分，不要无限堆进一个文件。

### 编译与交付
- GitHub Actions 工作流：\`.github/workflows/ios-build.yml\`。
- 使用 GitHub 托管 macOS runner 和 Xcode，构建 generic iOS device。
- 当前工作流输出 \`WorkshopDownloader-unsigned-IPA\` artifact。它不是可直接安装的已签名 App。
- 自动构建以 Xcode 实际退出码和 Actions job 结果为准；只看到 workflow queued / in_progress 不能算成功。
- 构建成功后检查 artifact 是否真实存在、是否过期，并在需要时下载检查 IPA 内部结构。
- 一次逻辑改动尽量合并成一个原子提交，避免逐文件提交造成多个互相竞争的 Actions。更新分支前必须先读取最新 main SHA，并用 expected SHA 防止覆盖其他提交。
- GitHub 写入建议流程：创建 blobs → 基于最新 base tree 创建 tree → 创建 commit → 使用 expected SHA 更新 main ref → 验证 branch tree → 检查 Actions。

## 5. 当前已实现内容（截至 2026-12-23；以当前功能分支代码和对应验证为准）

### 浏览、搜索与详情

- SwiftUI 原生 iPhone / iPad 应用；发现、下载、设置三个主要标签页。
- Steam Workshop 支持搜索、AppID 过滤、分页、详情、多个服务端排序；STS2 的 9 种排序已通过 CI 在线探测。
- Steam CM `PublishedFile.QueryFiles#1` 支持 7 天、30 天和 365 天趋势查询。30 天和 365 天排序在 iPad 第 1、2 页均返回 30 条，滚动锚点验证通过。
- Steam 详情优先使用匿名 CM 的 `PublishedFile.GetDetails#1`；信息不完整时才使用受校验的 Web API fallback。
- 图片使用缓存和候选 URL 回退；补给站目录可以通过 Steam CM 补全显示用预览图。图片来源补全不改变条目标题、描述、身份和下载来源。

### Steam 与 PICS / UGC

- Steam PICS AppInfo 解析 Workshop depot 映射；匿名 CM 客户端支持公开内容的服务连接、查询、Manifest Request Code、CDN Auth Token 等服务调用。
- SteamPipe 路径包含内容服务器目录、Manifest 获取与解析、Depot key 获取、Chunk 下载/解密/解压、Adler32 / SHA-1 校验、磁盘暂存和事务式文件组装。
- CDN 授权请求对齐实际内容 URL 使用的虚拟主机 `vhost`；避免把物理 `host` 误传给 token 请求。该修复及回归测试已通过 CI #606。
- Steam Workshop 普通直链的 `file_url` 和 Web API fallback 只接受 HTTPS；URLSession 初始地址与重定向链都禁止 HTTP、HTTPS 降级和 URL userinfo，同时允许跨 CDN 主机 HTTPS 跳转。补给站 DIRECT 保持同源 HTTPS。该策略及回归测试已由 CI #637 验证。
- Steam 的明确 Manifest `AccessDenied` 必须原样作为授权拒绝处理；不能将它降级为普通网络错误，也不能绕过 Steam 访问控制。
- Steam 官方二维码登录已实现：BeginAuthSessionViaQR / PollAuthSessionStatus、挑战 URL 白名单校验、账号 CM Logon 验证和可选 Keychain 记住会话。刷新令牌不写入任务记录或诊断日志；真实账号登录和登录后 STS2 内容访问授权尚无 iPad 实机验收结论。
- Steam Workshop 版本选择已实现：读取 AuthorSnapshot 和 Saved Change History，与当前 PICS Workshop Depot 分支 Manifest 进行精确匹配，候选项显示来源、Manifest ID、游戏兼容范围和日期。没有匹配的历史快照会排除，不会猜测分支；选择后将准确的 branch / Manifest ID 固定进下载任务。
- STS2 匿名 Manifest 样本曾有 5 个请求返回 `EResult=15 (AccessDenied)`。这说明部分 STS2 内容不能通过当前匿名路径下载，不代表 Steam Workshop 详情、PICS 或所有其他游戏的公开内容均不可用。

### 尖塔补给站

- 已接入补给站公开目录、详情和下载 descriptor；支持 UGC 与 DIRECT 两种传输模式。
- UGC 下载包含 descriptor 身份核对、Manifest / Chunk、CDN token 刷新、解码、文件组装和完整性验证；DIRECT 使用受约束的 HTTPS 路径。
- 真实 UGC 文件传输已有历史 CI 小样本和 iPad 实机验证；2026-12-07 iPad 日志中的条目 `3851660845` 下载了 4 个文件、53 个分块，输出约 51.6 MB，完整性检查通过。CI #606 的手动 UGC 文件传输步骤为 skipped，不应将其误写成一次新的真实下载。
- DIRECT 模式代码已实现，但尚缺一份明确的真实文件端到端验收记录；应作为发布前的定向检查，而不是把整个补给站下载模块标记为未完成。
- 补给站与 Steam 是独立来源。标题、简介、条目身份、版本、下载授权与历史记录必须保持来源一致；Steam 预览图 fallback 只负责展示，不代表 Steam 提供了补给站 Mod 文件。

### 下载、依赖、历史与导出

- 持久化 FIFO 下载队列、单活动传输、进度、取消、失败清理、重试和来源感知历史记录已实现。
- 前置依赖使用 Steam 页面明确声明的 `RequiredItems`；可区分明确空列表与不可用/未验证状态。缺失前置后的检查、下载进度、继续主 Mod，以及前置已安装后再次检查的 UI 流程已由用户此前验收；无回归时不要求重复。
- 版本检查已接入 Steam 与补给站的来源版本令牌；信息不足时返回“无法确认”，不伪造“已更新”或“有更新”。
- 完整 Mod ZIP 导出已实现：流式写入、保留相对路径和 UTF-8 文件名、CRC32 检查、限制路径穿越和符号链接、拒绝跨记录混合文件。CI 已有 ZIP 结构与内容测试；iPad 分享面板、Files 保存和两个不同 Mod 的内容身份仍需最终验收。
- 历史记录删除只清理被该记录追踪的文件和空目录；不应删除共享目录或无关内容。

### 当前验证与仓库状态

- 工作仓库：`https://github.com/SX103057/q7m4v9c2-n8x5p1r6`；默认分支 `main` 当前 SHA 为 `f01900b5d8be74e34fc3ac2f611a430ef0d77e97`。
- 功能分支：`feat/pics-workshop-depot-integrated`；PR [#2](https://github.com/SX103057/q7m4v9c2-n8x5p1r6/pull/2) 仍为 Draft / Open / Unmerged。当前最新应用代码 SHA 为 `80224e127250af74135ee92f71e90928bfc619bd`，已由 [CI Run #669](https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/51191914739) 完整验证；分支后续可能只推进文档提交，代码验证应以该应用 SHA 和对应 Actions 为准。当前 `main` HEAD 仍为 `f01900b5d8be74e34fc3ac2f611a430ef0d77e97`，未经明确授权不得修改或合并。
- **CI Run #669 成功：** Xcode generic iOS Release build 成功；88 项 Smoke Tests 全部通过；HTTP 直链进度/取消/状态/上限集成测试通过；Steam CM 目录、PICS AppInfo、匿名 CM、STS2 Manifest / Workshop browse / search / dependencies、Minty prerequisite、Supply Station 目录/详情/descriptor 在线探测步骤均成功。手动 UGC 文件传输步骤是 skipped，本轮不计为新的端到端 UGC 文件下载验证。
- **HTTP 206 部分响应修复已验证：** 普通直链下载器现在拒绝 HTTP 206，因为当前路径不实现 Range 请求和 Content-Range 重组。Run #669 本地服务器探针确认返回部分内容时不发布最终文件，也不遗留 staging 文件。此前 ZIP32 classic EOCD sentinel 边界修复由 Run #664 成功验证；Run #669 的完整 Smoke Tests 继续通过。
- **PICS AppInfo 网络恢复改造已验证编译与现有探针：** 一次请求总预算 40 秒、CM 目录请求最多 3 秒、单个 CM 候选最多 15 秒；优先近期实际成功的测量节点，再用 Steam 当前目录的跨区域交错节点，并在前两个目录节点之后提前尝试备用节点。传输异常时清除失效的成功节点缓存；Steam 明确登录拒绝、服务拒绝或 PICS AccessDenied 仍按原规则停止，不通过换节点绕过授权。已为截止时间和候选顺序增加 Smoke Tests。
- **PICS 在线结果边界：** Run #669 的多 AppID 探针 10/10 成功取得公开 AppInfo，且记录了实际成功节点及耗时；STS2 AppID `2868840` 与《杀戮尖塔》AppID `646570` 的 `workshopdepot` 均解析为各自 AppID。但本轮两者的 `workshopBranchManifestCount=0`，`common.FreeToDownload` 缺失；这不等于已验证到分支 Manifest 映射。CI 运行在 GitHub runner，也不等于中国大陆 iPad 网络的直连验收。
- **88 项 Smoke Tests：** 包括 PICS deadline/candidate selection、ZIP/ZIP32、Steam 协议、下载任务与历史、Supply Station UGC/DIRECT fixture、文件校验及安全边界。具体 Run #669 日志中输出了 `88 smoke tests passed`。
- **最新未签名 IPA：** [Run #669 Artifact #17605491337](https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/51191914739/artifacts/17605491337)，上传 ZIP 大小 1,609,443 bytes，SHA-256 `0a01599e14bc2f9ba35955227f562141cdeb18899764181b0a6123471abd8830`，到期时间 2026-12-29 23:10:04 UTC。该产物对应应用代码 SHA `80224e127250af74135ee92f71e90928bfc619bd`，安装前必须由用户使用自己的合法签名方式签名。
- iPad 已验收：Steam 7 / 30 / 365 天排序和分页；补给站第 1、2 页预览图 Steam CM fallback 30/30；大型 STS2 Mod `3829924471`；前置依赖下载与继续主 Mod 流程。没有具体回归时不重复测试这些项目。
- **历史容量策略（已由 CI #624 验证，SHA `0584f9d`）：** `DownloadHistoryStore` 默认仍为 100 条；到达上限会在下载前以明确错误阻止新任务，`load()` 保留并显示已有所有记录，不再 `.prefix(maximumEntries)` 隐藏旧索引，`record()` 不再替换最旧条目。用户删除历史时才会删除该条目追踪的本地文件。旧版本已经丢失索引的目录无法从旧 JSON 自动恢复；不能自动清理这些未知归属的文件。
- **已由 CI #614 验证：** 已完成任务与历史记录核对现在同时比较来源、AppID 和 PublishedFileID；Steam QR 挑战 URL 拒绝非默认 HTTPS 端口；Steam 账号会话 Vault 将 Keychain 读取、写入和清除串行化，避免清除后旧读取结果重新缓存。
- **已由 CI #646 验证：** 下载文件已成功落盘、但历史索引写入失败时，执行结果会携带固定且不含 URL/凭据的警告；完成任务保留该警告并跨重启显示，不因没有历史条目而被自动清理，也不会被任务容量回收。用户可以选择只移除任务提示，文件不删除。
- **已由 CI #619 验证：** Steam 下载失败时仅尝试删除空的 app-owned 输出目录；先用 `lstat` 排除符号链接和非目录，再用 POSIX `rmdir`，不会递归删除非空目录。
- **已由 CI #624 / #637 / #651 验证：** 历史达到 100 条时，在网络请求前阻止新任务，不丢旧索引。Steam 与补给站通过 POSIX `mkdir` 原子预留唯一目录；`Downloads` 根目录先经 `lstat` 检查、缺失时用 `mkdir` 创建，拒绝悬空和现存符号链接；普通直链下载器只接受真实已预留目录。失败时只删除本次预留且仍为空的目录，不递归清理未登记文件。
- PR #2 仍为 Draft / Open / Unmerged；`main` 未修改。未经用户明确授权不得合并。
- 最新成功构建的 unsigned IPA Artifact #17490438578：<https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/50922616476/artifacts/17490438578>；SHA-256 `be709396f6c2350e99c850905c34d209906e4d8186767a93dd0bf1085b885131`；到期时间 2026-12-28 23:15:53 UTC。该产物对应最新已通过 CI #651 的应用 SHA `890b32729ddbe17b570289068f94faa244037cd6`；安装前必须签名。
- 仓库当前为 Public；项目许可证尚未指定。提交前检查密钥、账号凭据和私人数据。

## 6. Steam UGC 下载的已知真实流程

对于公开条目，\`GetPublishedFileDetails\` 可能返回：
- \`file_url\`：可尝试普通 HTTP 直链下载。
- \`hcontent_file\`：SteamPipe/UGC 清单路径，需要后续协议处理。不能把它当作文件 URL。

上游参考实现显示，UGC 路径通常需要：
1. 从 Steam 内容服务器目录发现可用 CDN。
2. 尝试建立 Steam CM WebSocket 会话并匿名 Logon（仅针对公开内容，不使用账号密码）。
3. 调用 \`ContentServerDirectory.GetManifestRequestCode#1\` 请求 manifest 授权码；可能返回失败或零值，必须按真实响应处理。
4. 需要时调用 \`ContentServerDirectory.GetCDNAuthToken#1\` 获取特定 host 的 CDN token；不能伪造 token。
5. 从 CDN 读取 \`/depot/{depotId}/manifest/{manifestId}/5/{requestCode}\`。在没有有效 request code 的公开 fallback 情况下，可以按已验证实现尝试不带尾部授权码的公开路径；失败时应准确呈现错误。
6. 解析 SteamPipe depot manifest 容器，读取文件元数据、chunk SHA 标识、偏移、长度和 Adler32 checksum。
7. 下载每个 chunk：\`/depot/{depotId}/chunk/{chunkSHA}\`。
8. 按实际格式处理 VZip、VZstd 或 ZIP chunk；若有 depot key 且文件名/chunk 被加密，才可使用该 key 解密。不能把所有 chunk 假定为一种压缩格式。
9. 按 chunk offset 组装文件，并验证长度、Adler32 与文件 SHA-1。
10. 将文件安全写入应用目录；拒绝绝对路径、\`..\` 路径穿越、符号链接逃逸和不合理的超大文件。

**重要：** 公开匿名 CM 会话不等于拥有所有 depot 权限。对受限内容必须停止并返回 Steam 的实际拒绝结果，不能绕过鉴权。

## 7. 重要参考资料与第三方许可

- Steam 官方 \`ISteamRemoteStorage\` 文档：<https://partner.steamgames.com/doc/webapi/ISteamRemoteStorage>
- Steam 官方 UGC / Remote Storage API 文档：<https://partner.steamgames.com/doc/api/ISteamRemoteStorage>
- 协议和 manifest 参考上游项目：<https://github.com/Apricityx/WorkshopAndroidDownloader>
- 上游仓库 \`LICENSE\` 标明 Apache License 2.0。当前 Swift 代码是独立编写的，不能因此误称已移植其 Kotlin 代码。若后续直接复制、改写或移植上游代码，必须先遵守 Apache-2.0 条款：随附许可证、保留适用版权/专利/归属声明，标明被修改文件，并遵守上游 NOTICE（如有）。同时更新 \`THIRD_PARTY_NOTICES.md\`。
- 本项目自身许可证尚未确定；不要擅自声称项目已采用 MIT/Apache 等许可证。

## 8. 开发和质量规则

- 先查证，再实现；先做最小可验证闭环，再扩展。
- 每个协议层必须有单元测试或可复现的 smoke test，不要只靠“编译成功”。
- 解析二进制数据时检查边界、长度、整数溢出、重复字段和未知字段；未知 Protobuf 字段需按 wire type 正确跳过。
- 下载器须设置超时、响应大小限制、并发上限、有限重试和清晰日志；不能无限循环或无限下载。
- 不记录完整 token、Cookie、Steam ID、私钥或任何认证材料。
- 不静默吞掉错误；尤其不能把 403/访问拒绝、manifest code=0、缺少 depot key 等情况伪装成普通网络失败。
- 文件名只允许安全相对路径；不要直接把服务器返回路径拼接到 Documents。
- 下载任务应固定条目 ID、AppID、来源、manifest/版本信息，避免中途错误混用另一来源/版本。
- 所有“国内直连”结论都必须有具体网络、时间和请求结果作为依据。
- 上游代码升级或协议变化时，重新核对许可、diff、构建、测试和错误处理。

## 9. 当前下一步优先级（截至 2026-12-23）

1. **完成 PR #2 全量代码审查。** CI #669 已通过，但仍需逐段审查下载状态机、Steam / Supply Station 来源隔离、授权和错误边界、历史持久化、文件组装、ZIP 导出及安全路径处理。保持 Draft / Open，不合并。
2. **进行中国大陆 iPad 直连验收。** 本轮 PICS 在线成功是在 GitHub runner 上发生的，不能代替用户目标网络。应在用户实际使用的网络环境记录 CM 目录获取、测量节点、TLS/WS、匿名 Logon、AppInfo 与实际错误时延；不使用外部代理绕行，也不固定强制某一区域节点。
3. **完成定向设备验收。** Steam QR 登录/清除/可选记住会话；AuthorSnapshot / ChangeHistory 历史版本候选选择与实际 Manifest 下载；版本检查；ZIP 分享 / Files 保存 / A-B Mod 内容身份；Supply Station 分页滚动；DIRECT 模式真实文件下载。
4. **明确 PICS 映射边界。** Run #669 成功读取 STS2 与《杀戮尖塔》公开 AppInfo，取得 `workshopdepot`；但两者 branch manifest count 为 0，不能假定分支映射已经可用。下一次应在不改变授权策略的前提下，追查 AppInfo 字段缺失是否为 Steam 返回数据本身、请求类型或解析器遗漏，并以真实原始响应 fixture 验证。
5. **Supply Station 真实传输补充验收。** 本轮 CI 的人工 UGC 文件传输步骤跳过；已有历史 iPad UGC 真实传输通过记录。DIRECT 模式仍缺真实文件端到端验收。
6. **发布前仓库检查。** 仓库是 Public；检查密钥、账号凭据、私人数据和不应公开的日志；确定项目许可证和第三方声明。
7. **暂缓非必要新功能。** 自动下载前置、合集/批量下载、暂停/断点续传、并发下载、VZd/VSZd 增量补丁不是当前 PR 的必要条件。

执行原则：只补真实缺陷和必要验收；不重复已完成的 Steam 排序、图片 fallback、大型 Mod `3829924471` 与前置流程测试。不得把 CI 在线探测等同于真实文件传输或 iPad UI 验收。
## 10. 最近一次验证快照（2026-12-01）
- 最近一次 CI 验证的代码提交：`9f64f24e358cad353b09de68499ab05f21818aca`。本文件之后可能有仅修改文档的 commit；每次开发前必须重新从 GitHub 读取 `main` ref，不要依赖这里的 SHA 作为当前分支 HEAD。
- 最新代码验证 Actions：<https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46582608689>，对应代码提交 `9f64f24e358cad353b09de68499ab05f21818aca`，结果 `success`。
- Actions 步骤结果：Xcode generic iOS device 构建成功；8 项 smoke tests 通过；实时 Steam 内容目录 probe 成功；未签名 IPA 打包和上传成功。
- 实时目录 probe 日志：appID=570、cellID=0、最多请求 20 个，返回 11 个通过筛选的服务器，类型全部为 `SteamCache`，`https_support` 全部为 `mandatory`。没有把 CDN 主机名写入日志。它只验证目录 API 与 JSON 解码，不验证 manifest 路径。
- 新增目录 JSON fixture 测试覆盖：CDN/SteamCache 类型筛选、AppID 限制、代理节点排除、空/空白 vhost 排除、weighted_load 排序、结果数量限制，以及 mandatory/optional HTTPS 分支。
- Steam API 请求当前显式添加 `format=json`；响应解码和筛选逻辑抽成 `SteamContentDirectoryClient.decodeServers`，方便 fixture 测试。
- 最新 Artifact：`15455363245`，名称 `WorkshopDownloader-unsigned-IPA`，artifact ZIP 152,803 bytes，创建于 2026-12-01 05:24:20 UTC，到期时间 2026-12-08 05:24:18 UTC。
- 已下载并检查本次 IPA：`/mnt/data/WorkshopDownloader-0.1.1-live-directory-unsigned.ipa`，文件大小 156,003 bytes；SHA-256 `b8ec405f3e6fe24639a441b233c38bb76b177c14baec482652d705a4f7d58665`；Bundle ID `com.sx103057.workshopdownloader`；版本 `0.1.0 (1)`；MinimumOSVersion `16.0`；UIDeviceFamily `[1,2]`；Mach-O CPU type arm64；未包含 `_CodeSignature`，属于未签名 IPA；文件共享与原位打开均开启。
- 构建日志中的 `AppIntents` metadata skipped 警告因 App 不依赖 AppIntents.framework，不影响构建。GitHub Actions 依赖另有 Node.js/punycode/url.parse deprecation warnings；不属于 App 运行时错误。
- 中间尝试的 Actions run `46582449941` 因我写入的 YAML `run:` 字段引用格式错误而立即失败、未创建 job；随后在 commit `9f64f24...` 修为 block scalar，并由上述成功 workflow 验证。
- 当前仍未真实验证 Steam CDN manifest 响应格式、request code/CDN auth token、匿名 CM、chunk 下载/解密/解压/校验/组装。`downloadManifestPayload` 的 64 MiB 限制目前是在 `URLSession.data(for:)` 完整缓冲后检查，不是流式内存上限；后续应改为流式或 delegate 限制。
- ZIP 解包器仍只支持单文件 ZIP 的 stored/DEFLATE，默认解压上限 64 MiB；拒绝 ZIP64、加密、多磁盘、多文件与未知压缩方法。
- 当前客户端仍跳过 `use_as_proxy` 节点，不实现代理模板；补给站适配器仍为未配置占位。
- 仓库最新元数据显示 visibility 为 `public`；提交前检查是否含凭据或私有数据。
### 10.1 最新进度补记（2026-12-01）

- 当前 main 代码 HEAD：`766484b6f8f26f5e67dfdad31b87f838cb3c9bcb`。仓库当前 visibility 为 public。
- 最新代码工作流：<https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46586218551>，该 run 对应上述 HEAD；本补记生成时仍在执行，不能写成已成功。
- 上一轮已结束工作流：<https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46585510583>，对应提交 `cd2025848e1d87ce58bf8763d11459fe08d0f955`，overall success；Xcode build succeeded、11 smoke tests passed、live Steam directory probe succeeded，artifact `15456349496`（193,463 bytes，2026-12-08 05:50:45 UTC 到期）。
- 该上一轮的 non-blocking CM 在线探测并未成功：步骤运行到 3 分钟超时，日志显示 `LIVE CM anonymous request failed: The operation couldn’t be completed. Socket is not connected`。因此不能说匿名 Logon、manifest request code 或 CDN token 已获得。
- SteamCMAnonymousClient.swift 随后的修正：使用 URLSessionWebSocketDelegate.didOpenWithProtocol 确认 WebSocket 打开后才发送 ClientHello/Logon；open 等待和每次 receive 均有超时；连接失败也会清理 session；CM endpoint 做 URL 结构校验；LogonResponse 要求非零 session ID。
- SteamCMProtocol.swift 将 iOS OS 类型按 uint32 wire value 编码；IOSUnknown = -600 的枚举值参考 SteamKit 公共枚举。匿名登录不设置用户名、密码、Steam Guard code、refresh token 或 Cookie，也不发送机器硬件 ID。
- 旧的 no-request-code manifest 路径对样本返回 HTTP 401/403。样本 `646570 / 3677098410` 的 Steam details 返回 visibility=0、banned=0、file_url 为空、hcontent_file 与 consumer_app_id 存在；consumer_app_id=646570。这只能证明样本为公开且未封禁，不保证 depot 访问授权。
- 未签名 IPA artifact `15456349496` 属于旧提交 `cd202...`（握手等待修正之前），不是当前 HEAD 的 IPA。当前最新 HEAD 的 IPA 需等 run `46586218551` 完成后再获取和检查。
- 下一步只围绕真实 CM：打开 WebSocket → 匿名 LogonResponse → request code → CDN token → manifest response。任何拒绝必须记录 EResult/HTTP 状态，不绕过授权。即使 manifest 可解析，也仍未代表 chunk 下载已完成。

### 10.2 最新进度补记（2026-12-01 06:20 UTC）

- 当前 main HEAD：`c249a2d0f4ab3c3585da4fc3580cc6b0e34f9bf1`。
- Actions：<https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46589520852>，结果 success；Xcode generic iOS 构建成功，公开 Steam 样本在线探测完成，unsigned IPA 已上传。
- 真实样本：AppID/consumerAppID `646570`，PublishedFileID `3677098410`；Steam details 返回 `result=1`、`visibility=0`、`banned=0`、`file_url` 为空、`hcontent_file` 存在。
- CM 日志确认：WebSocket 打开、ClientHello/匿名 ClientLogon 发送成功，收到 EMsg.Multi，成功解出 LogonResponse，匿名登录被接受；manifest request code 已授权。
- 真实 CDN manifest HTTP 成功，响应 458 bytes，ZIP magic `504B0304`；单文件 ZIP 解包、SteamPipe manifest 解析成功，1 个文件、1 个 unique chunk，depotID/manifestID 匹配。
- 真实 chunk CDN 请求成功，返回 4048 bytes；manifest 的 compressedLength=4048、uncompressedLength=4678。数据前缀不是可识别明文格式，推测需要 depot key 解密，但尚未实际解密。
- 新增官方 `ClientGetDepotDecryptionKey` EMsg 5438/5439 请求。真实匿名 CM 收到 EMsg 5439，Steam 返回 EResult=1，depot ID 匹配，返回 32-byte depot key。key value 没有写入日志或持久化。该结果证明 Steam 在该公开样本上允许匿名会话取得 depot key；不代表其他 depot 均可取得。
- 当前 smoke test runner 调用了 13 个测试函数；旧输出文字仍显示 12，已在本次文档提交中修正为 13。CI run 46589520852 的日志打印仍是 12，因此修正后的显示数字要等下一轮 CI 确认。
- Artifact `15458053345`，ZIP 226,599 bytes，创建于 2026-12-01 06:20:20 UTC，到期 2026-12-08 06:20:17 UTC。IPA 已下载检查：`/mnt/data/wdipa-depotkey/WorkshopDownloader-unsigned.ipa`，230,056 bytes，SHA-256 `186c1355a907dc84f8d0d43a4fbb2637281bfd7c2f4dbf4674ea886599de550b`；Bundle ID `com.sx103057.workshopdownloader`，MinimumOSVersion 16.0，UIDeviceFamily 支持 iPhone/iPad，Mach-O arm64，未签名（无 `_CodeSignature`），文件共享与原位打开开启。
- 当前仍未实现：AES 解密、VZip/VZstd/ZIP chunk 解压、Adler32/文件 SHA-1 校验、按 chunk offset 组装文件、将 UGC 流程接入 App UI。chunk 只完成网络下载，不能说 MOD 文件已下载完成。
- 下一项最小任务：基于官方 depot key 对刚下载的公开样本 chunk 做 AES 解密并仅输出解密后格式标识/长度；不输出 key。然后再决定 LZMA/Zstd 依赖方案。

### 10.3 AES chunk decryptor implementation（2026-12-01 06:24 UTC）

- 当前 main HEAD：`89f2e85796a57ab2e32e3d0b6357681b5e761db3`。
- 新增 `SteamDepotChunkProcessor`：使用 CommonCrypto AES-256，按 SteamPipe chunk 方式先对前 16-byte IV block 做 AES-ECB 解密，再对剩余密文做 AES-CBC/PKCS7 解密；限制 key 长度 32 bytes、输入块对齐和输出最大 64 MiB。
- 解密后只识别 `VSZa`（VZstd）、`VZa`（VZip）、ZIP local header、raw（长度等于 manifest original length）或 unknown；当前尚未执行 VZip/VZstd/ZIP 解压，也未做 Adler32 / SHA-1 / 文件组装。
- 增加 NIST AES-256-ECB 测试向量，smoke test runner 调用 14 个测试函数。测试输出数量文本已更新为 14。
- 对应 Actions run <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46590136363> 在本补记时仍为 queued；此前代码提交 `c249a2d...` 的 build 与 live probe 成功，但不能把此前 CI 结果算作 AES 新代码的编译/测试结果。
- AES 解密器尚未接入真实 live chunk probe，也未用 Steam 返回的 depot key 对样本 chunk 实际解密。当前阶段只能说代码已写入，不能说解密成功。
- 下一步：等当前 HEAD CI 结束；若通过，再把真实 probe 的 `rawChunk + depotKey` 送入处理器，只输出解密后的 magic/长度，不输出 key 或明文内容；再依据真实格式选 LZMA/Zstandard 解码方案。

### 10.4 AES options correction and live chunk probe（2026-12-01 06:26 UTC）

- 当前 main HEAD：`75143f0096c47f29ac9e9b8812081081a05c5c2e`。
- 前一提交 `89f2e857...` 的 CI run `46590136363` 构建失败：CommonCrypto 没有 `kCCOptionNoPadding` 常量。已修正为 ECB 只设置 `kCCOptionECBMode`（默认不填充）；AES-CBC 仍使用 PKCS#7。
- 已把真实在线样本 probe 接入 AES processor：成功取得 depot key 后，使用内存中的 key 解密刚下载的 raw chunk，只输出格式名、解密长度和前缀 hex，不输出 key 或 chunk 全文。
- 新提交 CI run：<https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46590342755>，对应 HEAD `75143f0...`；本补记时仍在执行，Xcode build 阶段尚未结束。不得宣称 AES 已编译通过或真实 chunk 已解密。
- 当前 smoke test 包含 NIST AES-256-ECB 向量和格式识别；真实样本 AES 解密结果尚待在线 probe。若解密成功，再实现 VZip LZMA / VZstd Zstandard 解压；若失败，先核对加密布局与 padding。

### 10.5 AES test compile correction（2026-12-01 06:27 UTC）

- 当前 main HEAD：`78f496e943f1d958e2ca532764bc592b910af13b`。
- 上一轮 `75143f0...` 的 iOS App build 已通过；smoke-test 编译失败原因是 `precondition(try ...)` 把 throwing 表达式放进非 throwing autoclosure。已改为先 `let decrypted = try ...` 再 `precondition(decrypted == expected)`。
- 当前 Actions：<https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46590517566>，对应 HEAD `78f496e...`，本补记时处于 in_progress，仍在 generic iOS build 阶段。尚未确认测试通过，也尚未看到真实 chunk AES probe 结果。
- AES 实现已修正为 IV block 使用 AES-256 ECB（无填充），密文主体使用 AES-256 CBC/PKCS7。真实探测在拿到 depot key 后调用解密器并只打印 encoding/长度/短前缀，不打印 key。
- 下一步：检查 run `46590517566` 的 build、14 个 smoke tests、真实 CM/manifest/chunk/depot-key/AES probe。若真实 AES 成功，再加入 VZip LZMA 或 VZstd 解码；若失败，先分析真实错误和 chunk 格式，不猜测。

### 10.6 真实 VZstd 识别与解压实现（2026-12-01 06:30 UTC）

- 当前代码提交：`a27ddc3cec0592d7efcda7eb68d29453492acfaf`；仓库当前 main 可能在本记录之后再推进。
- 上一轮 Actions `46590517566`（HEAD `78f496e...`）已成功：Xcode build、14 项 smoke tests、匿名 CM/manifest/chunk/depot-key 在线探测全部通过。真实 chunk AES 解密后识别为 `VSZa`，VZstd 容器明文长度 4030 bytes。
- 本轮新增 Zstandard 1.5.7 Swift Package Manager 依赖（`https://github.com/meta/zstd.git`，BSD license），App target 链接 `libzstd`。新增 `decompressVZstd`：校验 `VSZa`/`zsv`、头尾 CRC 字段一致、解压输出长度与 manifest 一致、Zstandard 解码成功、CRC32；新增 Steam zero-seeded Adler32 计算。
- Live probe 已串接 AES → VZstd 解压 → 输出长度/容器 CRC32 → manifest Adler32 校验。只输出长度和 checksum，不输出 depot key 或 chunk 明文。
- 新增两项 smoke tests，覆盖小型有效 Zstandard frame 解压/zero-seed Adler32、错误长度和 CRC 字段拒绝；总计 16 项。CI smoke runner 为 macOS 安装 Homebrew zstd，仅用于 standalone 测试；iOS App 使用固定 SPM 依赖，不依赖 Homebrew。
- 当前 Actions run <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46590942823>，对应 HEAD `a27ddc3...`，记录时仍处于 Xcode generic iOS build；尚未验证 SPM package 能否在 iOS target 成功集成，也尚未得到 live VZstd/Adler32 结果。不能写成解压已通过。
- 下一步：检查 run `46590942823` 的 Xcode SPM resolve/build、16 tests、真实样本在线 VZstd 解压和 Adler32。若通过，再实现 VZip/LZMA、ZIP chunk 解压与文件组装。

### 10.7 Xcode SPM reference correction（2026-12-01 06:32 UTC）

- 提交 `a27ddc3...` 的 CI run `46590942823` 失败在 Xcode 工程解析阶段，报 `Missing package product 'libzstd'`。原因是 `XCRemoteSwiftPackageReference` 和产品依赖对象已声明，但没有把 package reference 放入 `PBXProject.packageReferences`。
- 已在提交 `0ad1444d0d8d56403aefb1e7301b7f2be2166d34` 补入 `packageReferences`。对应新 CI run <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46591100757>，记录时仍在 generic iOS build，尚未确认 package resolve、编译、16 tests 或在线 VZstd probe。
- 当前 main HEAD：`0ad1444d0d8d56403aefb1e7301b7f2be2166d34`。文档提交 `b1ac7f7...` 已包含 Zstandard BSD 许可文本。
- 下一步：先确认当前 run 的 SPM resolve 与 Xcode build；再看 16 smoke tests 和真实样本 VZstd 解压/CRC32/manifest Adler32。不要把 AES 成功等同于 VZstd 解压成功。

### 10.8 Smoke-test module map path correction（2026-12-01 06:34 UTC）

- 最新 run `46591100757`：Xcode generic iOS build **成功**，随后 smoke test 失败；日志明确为 standalone `swiftc` 通过仓库内 `Vendor/Zstd/module.modulemap` 找不到 `zstd.h`。这不是 iOS app target 的 Xcode 编译错误，App target 已通过编译。
- 原因：Homebrew 的 `zstd.h` 位于 `$ZSTD_PREFIX/include`，但仓库 module map 的 `header "zstd.h"` 是相对 module map 文件目录解析；将该目录加入普通 `-I` 并不能修复此 module map 的头文件相对路径。
- 已修改 CI standalone smoke test：在 `$RUNNER_TEMP` 临时生成 module map，并通过 `-Xcc -fmodule-map-file=...` 指向它；`-I "$ZSTD_PREFIX/include"` 提供头文件搜索路径；不再把 `Vendor/Zstd` 当作模块搜索路径。App 仍通过 SPM package `meta/zstd` 提供 `libzstd` module。
- 此次修正尚未提交/验证。下一步提交后观察 standalone tests；若继续失败，依据新日志处理。真实 VZstd 在线 probe 仍未执行。

### 10.9 临时 module map 修复已提交（2026-12-01 06:36 UTC）

- 最新 main HEAD：`536f0d00e9931716345fe31b441d9d545de459ae`。
- `786d945...` 修正 standalone smoke test 的 Zstandard module map：CI 在 `$RUNNER_TEMP` 动态生成 module map，使用 Homebrew zstd include 路径；不再通过仓库 `Vendor/Zstd/module.modulemap` 导入。该旧 module map 已删除。
- 新 CI run：<https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46591698379>，对应 `536f0d0...`。截至 06:36 UTC 仍在 Xcode generic iOS build，尚未验证 smoke tests、真实在线 VZstd/Adler32 或 IPA。
- 前一轮 run `46591100757` 已证实 Xcode App target build succeeded；失败只发生在 standalone smoke test 导入 Homebrew zstd header 时。
- 注意：提交 `786d945...` 和 module map 删除提交 `536f0d0...` 触发了两次 CI；较早 run `46591672127` 已被新 run 自动取消，当前以 `46591698379` 为准。
- 下一步：观察当前 run；若 standalone tests 通过，再看真实样本 VZstd 解压和 manifest Adler32。不可把 iOS build 成功写成完整 chunk 下载成功。

## 11. 每次会话结束前必须更新本文件

更新以下内容：
- 当前代码已经实现什么；
- 哪些功能尚未实现；
- 当前 main 的 commit SHA；
- 最近一次有效构建的 Actions URL、结果和 artifact ID/过期日期；
- 已发现但尚未修复的警告/缺陷；
- 下一项最小可验证任务。

不要把计划写成完成状态。


### 10.10 CI header-resolution diagnosis and correction（2026-12-01 06:40 UTC）

- `536f0d0...` 对应 Actions run `46591698379` 已结束，结果 failure。Xcode generic iOS device build **成功**；失败发生在 standalone smoke-test 编译阶段，未执行 16 项测试、live Steam probes 或 IPA 打包。
- 日志确认问题仍是 module map 中 `header "zstd.h"` 无法找到头文件。虽然传入了 `-I "$ZSTD_PREFIX/include"`，但 Clang 在导入显式 module map 时未按预期解析该头文件搜索路径。
- 已在提交 `1c5a56904e81e52adf0602bd7af434a3d9a8e3df` 修改 workflow：生成临时 module map 时，将 header 改为 `"$ZSTD_PREFIX/include/zstd.h"` 的绝对路径，避免依赖相对路径/搜索路径解析。
- 对应最新 Actions run：<https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46592283451>，提交 `1c5a569...`；本补记时状态 queued，尚无新验证结果。
- 当前 main 代码 HEAD 为 `1c5a56904e81e52adf0602bd7af434a3d9a8e3df`；仓库 visibility 仍为 public。
- 下一步：检查 run `46592283451`。如果 smoke tests 编译通过，检查 16 项测试、真实 AES→VZstd 解压→长度/CRC32/manifest Adler32 probe，最后检查 unsigned IPA artifact。若仍失败，依据新日志继续修正；不要跳过 smoke tests 直接宣称解压可用。


### 10.11 Smoke-test fixture type correction（2026-12-01 06:42 UTC）

- `1c5a569...` 的 run `46592283451`：Xcode generic iOS build **成功**，Zstandard Homebrew 安装步骤成功；standalone smoke-test 编译失败，尚未运行任何测试或在线 probe。
- 新失败原因已从日志定位：两项 VZstd 测试的 fixture 使用 `Data`，但复用的 `appendUInt32LE(_:to:)` helper 参数类型为 `inout [UInt8]`，导致 8 处编译类型错误。不是 Zstandard 头文件问题。
- 已在提交 `5b0fcd0fbdf8693086288d14dea2878be6efb401` 修复：fixture buffer 改为 `[UInt8]`，调用 `decompressVZstd` 时显式包装为 `Data`。
- 新代码提交触发的 CI 尚待检查。下一步检查新 run 的 Xcode build、standalone compile、16 tests、在线 VZstd probe 和 IPA artifact。若测试继续失败，按编译器/运行时具体日志处理。
- 重要：截至此记录，VZstd 的实现已写入，但还没有通过 smoke tests，更没有通过真实在线 chunk 解压与 Adler32 校验；没有当前 HEAD 的 IPA。

- 后续确认：修复提交 `5b0fcd0...` 触发 Actions run `46592506839`（https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46592506839）。截至 2026-12-01 06:43 UTC，job 仍在执行 Xcode generic iOS build，测试、live probes、IPA 均未开始；当前没有可供验证的新结果。

### 10.12 VZstd smoke-test assertion correction（2026-12-01 06:52 UTC）

- Run `46592506839`（HEAD `5b0fcd0...`）已结束：Xcode generic iOS build **成功**，Homebrew Zstandard 安装成功；16 项 smoke-test executable 已成功编译，但运行时在 `Tests/ManifestParserSmokeTests.swift:55` 的 zero-seeded Adler32 断言失败。后续 live probes、IPA 打包均被跳过。
- 失败定位：测试 payload 为 `hello`，zero-seeded Adler32 的 A 累加值为 532 (`0x0214`)，B 累加值为 1575 (`0x0627`)，正确组合值是 `0x06270214`；旧断言 `0x06510214` 错误。实现算法本身按 zero-seed 逐字节累加，当前证据指向测试期望值写错，而非解压器失败。
- 已提交修正：`ccaffed9aec05b879e3d606e23e19360b2875591`，将断言改为 `0x06270214`。
- 新 CI run：`46593710825`，https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46593710825；本记录时 queued，尚未验证。
- 下一步：检查该 run 的 smoke tests；若通过，再看真实 Steam 样本 AES→VZstd 解压→CRC32→manifest Adler32 在线验证，最后检查 unsigned IPA。当前仍没有本 HEAD 的 IPA，也没有完成 Workshop 文件下载/组装。


### 10.13 Steam depot file assembly and SHA-1 verification（2026-12-01 07:04 UTC）

- 上一阶段 run `46593710825`（HEAD `ccaffed9...`）已完整成功：Xcode Release build、16 smoke tests、Steam CDN directory、匿名 CM、真实 manifest/chunk/depot-key、AES 解密、VZstd 解压、长度/CRC32/manifest Adler32 校验、unsigned IPA 打包和上传均通过。
- 该 run 的真实在线样本：AppID `646570`，manifest 1 file / 1 unique chunk；chunk raw 4048 bytes，AES 解密为 VZstd 容器 4030 bytes，解压为 4678 bytes；CRC32 与 manifest Adler32（`7FAA0C8E`）验证通过。仍只代表该单一样本。
- 成功 artifact：ID `15460218193`，名称 `WorkshopDownloader-unsigned-IPA`，artifact 压缩包 427409 bytes，有效期至 `2026-12-08T06:53:16Z`；下载链接 https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46593710825/artifacts/15460218193。注意 427409 是 artifact ZIP 大小，不是 IPA 内部大小。
- 新增纯函数式 `SteamDepotFileAssembler.assemble(file:decodedChunks:maximumFileBytes:)`：依据每个 chunk 的 offset 排序并组装完整文件；验证 decoded length、Steam zero-seeded Adler32、chunk 连续覆盖（拒绝 gap/overlap）、文件总长度及 SHA-1；拒绝将符号链接当普通文件组装；默认单文件上限 256 MiB。当前仅返回 Data，不负责网络下载或落盘。
- 新增 2 项 smoke tests：乱序 chunk 组装 + SHA-1 验证；错误 Adler32 / gap 拒绝。测试总数由 16 增至 18。实现提交 `a720da43e58608bfc6f7827ae83b35469c6323a4`，测试提交 `fb7cb7f911e6ea16461626c6da11fc3c3ef29916`。
- 新 CI run `46595150224`（实现提交）处于 in_progress；随后测试提交触发 `46595153981`，当前 pending，最终应以 HEAD `fb7cb7f...` 的 run 为准。尚未确认 assembler 编译/测试通过；不要把文件组装写成已验证。
- 当前 HEAD（代码提交）`fb7cb7f911e6ea16461626c6da11fc3c3ef29916`；本上下文文档提交本身会在其后更新 HEAD。- 仍未实现：VZip/LZMA；chunk下载队列/并发与重试；将 assembler 接入真实 chunk 下载；完整文件落盘；目录创建与文件安全策略；大文件流式处理；真实完整 Workshop 文件端到端验证；UI入口集成。当前不能宣称已完成完整 Workshop 下载。
- 下一步：检查 run `46595153981` 的 Xcode build 与 18 smoke tests；通过后，再实现可控内存/临时文件策略的文件写入层和真实单文件端到端下载验证。VZip/LZMA 需要独立格式研究与测试，不能假定所有项目只使用 VZstd。
- 已知警告：GitHub Actions `actions/checkout@v4` 和 `actions/upload-artifact@v4` 使用的 Node.js 20 将被强制升级到 Node.js 24，属于 CI action runtime deprecation warning，不是本次编译/测试失败原因。


### 10.14 File assembler CI verification and VZip format research（2026-12-01 07:14 UTC）

- 最新 main 在本次补记前的代码 HEAD：`fb7cb7f911e6ea16461626c6da11fc3c3ef29916`；本次文档提交之后的 main HEAD 需以 GitHub branch ref 为准。
- 最新代码 CI run：<https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46595153981>，对应 HEAD `fb7cb7f...`，结果 `success`。Xcode Release generic iOS build 成功；18 项 smoke tests 全部通过；在线目录/匿名 CM 探测步骤完成（均为 non-blocking，单凭 workflow success 不代表在线探测成功）；unsigned IPA 打包与上传成功。
- 本次 unsigned IPA artifact：ID `15461805562`，名称 `WorkshopDownloader-unsigned-IPA`，artifact ZIP 大小 427,243 bytes，SHA-256 `b82dc4a173af1265739259c84364080212c2bf4a0b675bda9d9c0c8179770a54`，有效期至 `2026-12-08T07:08:53Z`。这是未签名 IPA 的 artifact ZIP，不是已签名可直接安装的 App。
- 单独实现组装器的 run `46595150224` 被 workflow concurrency 自动取消；随后包含测试的 HEAD run `46595153981` 成功，因此以 HEAD run 的构建和 18 项测试结果为准。
- `SteamDepotFileAssembler.assemble` 现在已通过 CI 编译和两项新增 smoke tests：乱序 chunk 正确重组并通过 SHA-1；错误 Adler32 与 gap 被拒绝。仍然只是内存组装纯函数，未接入网络 chunk 下载，也未做磁盘写入、原子落盘或真实完整 Workshop 文件验证。
- VZip 格式研究已记录在 `docs/STEAM_UGC_PROTOCOL.md`：普通 VZip 帧为 7-byte header + 5-byte LZMA properties + raw LZMA1 stream + 10-byte footer（CRC32、输出长度、`zv`）；必须检查版本、长度、CRC32，并继续核对 manifest Adler32。
- Apple `COMPRESSION_LZMA` 只支持 XZ 容器中的 LZMA2，不兼容 Steam VZip 的 raw LZMA1。SteamKit 的 VZip/LZMA 参考实现声明为 LGPL-2.1-only；当前仓库没有复制或移植该代码。不能未经许可证评估就直接采用。
- `VZd` 与 `VSZd` 属于 delta 格式，需要前序源 chunk，不能当作普通独立 VZip/VZstd chunk 解码；两者均未实现。
- 下一项最小任务：确定一个许可证兼容、可在 iOS 静态链接且支持 raw LZMA1 的实现；先加入 VZip fixture 与解码边界测试，再考虑接入 chunk processor。此之前不要声称 VZip 或完整 Workshop 下载已支持。


### 10.15 Initial VZip/LZMA decoder integration（2026-12-01 07:18 UTC）

- 当前代码提交：\`1b9a2623453d2ae4c4da08c031b40ec1352ed135\`。
- 新增 \`Vendor/CLZMA/\`：从 7-Zip 官方 \`ip7z/7zip\` 仓库固定 revision \`d3296e39e1f1f92c7b41c0c3848e65640428d42d\` 引入 C raw LZMA decoder 及其必要头文件；上游文件标注 Igor Pavlov public domain，项目官网也声明 LZMA SDK 为 public domain。第三方说明已写入 \`THIRD_PARTY_NOTICES.md\`。未复制 SteamKit LGPL 实现。
- 新增项目自有 C wrapper \`lzma_wrapper.c/.h\` 和 Swift module \`CLZMA\`。wrapper 预检 LZMA properties，限制字典属性大小，并要求解码输出长度精确匹配目标 buffer。
- \`SteamDepotChunkProcessor.decompressVZip\` 已加入：校验 \`VZa\` header/version、\`zv\` footer、manifest 预期输出长度、输出上限、字典上限，调用 raw LZMA1 解码器，并核验 VZip CRC32。Steam manifest Adler32 仍由后续 chunk pipeline 校验。
- 新增一个由 Python raw LZMA1 编码生成的 52-byte 测试明文 fixture，新增成功解码/Adler32、错误长度、CRC 损坏和无效 properties 测试。测试数预期由 18 增至 20；尚未通过 CI，不要标记为已验证。
- 新 CI run：<https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46597243821>，对应当前代码提交。记录时 Xcode generic iOS build 已成功，Homebrew Zstandard 安装步骤仍在执行；smoke tests、在线 probes 和 IPA packaging 尚未开始。
- 下一步：等待 run \`46597243821\` 完成。若失败，优先读取 Xcode/clang/Swift 编译器的具体错误；若测试失败，确认 VZip fixture 的 LZMA properties、输出长度、CRC32 与 Adler32 期望值。只有 20 项测试通过后，才可称本地 VZip fixture 解码已验证；仍需真实 Steam VZip chunk 验证。
- 仍未实现：VZd/VSZd delta；ZIP chunk处理；网络chunk下载与解密/解压全流程调度；把 chunk processor 和 assembler 接入真实文件下载；安全落盘/原子写入；用户界面入口；完整 Workshop 文件端到端验证。


### 10.16 VZip synthetic fixture and online pipeline CI success（2026-12-01 07:20 UTC）

- Code HEAD 1b9a2623453d2ae4c4da08c031b40ec1352ed135 对应 Actions run 46597243821，结果 success。Xcode Release generic iOS build 成功；20 项 smoke tests 通过；live Steam directory probe 成功；匿名 CM Logon 成功；manifest request code granted；authenticated manifest fetch 成功（458 bytes ZIP）；manifest parse 成功（1 file / 1 unique chunk）；chunk fetch 成功（4048 bytes）；depot key 请求成功（32 bytes，key 未输出）；AES 解密为 VZstd 成功；VZstd 解压、长度、CRC32、manifest Adler32 校验成功（4678 bytes，Adler32 7FAA0C8E）；unsigned IPA 打包和上传成功。
- VZip/LZMA 新增两项 smoke tests 使用合成 raw LZMA1 fixture（52-byte 明文），成功解码并核对 zero-seeded Adler32；同时拒绝错误长度、CRC32 损坏与非法 LZMA properties。这是合成 fixture 验证，不是真实 Steam VZip chunk 验证。
- 最新 unsigned IPA artifact：ID 15461349558，链接 https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46597243821/artifacts/15461349558，artifact ZIP 427,243 bytes，SHA-256 af7892f4cf7e245224e80a9821a26fb1436ccb4ec2c91188f15917388f8fb0d8，有效期至 2026-12-08T07:19:47Z。这是 unsigned IPA，仍需用户自行签名安装。
- 最新代码提交仍为 1b9a2623453d2ae4c4da08c031b40ec1352ed135；其后仅有本次协议文档和上下文文档更新，不触发 CI。
- 不能据此声称完整 Steam Workshop 文件下载已完成。当前 VZip processor 尚未接入真实 chunk 下载流程；真实在线样本返回的是 VZstd，不是 VZip。VZd/VSZd delta、ZIP chunks、chunk 下载队列、文件组装器接入、完整文件安全落盘、UI入口和完整多文件/多chunk端到端验证仍未完成。
- 下一项最小任务：将 chunk processor（raw/VZip/VZstd/ZIP）统一成可测试入口，接入已验证的 chunk AES 解密与 manifest checksum；再将其与 assembler 串联，先做单文件单chunk真实样本完整文件输出及 SHA-1 验证。必须保留对未知/不支持格式的明确失败，不可静默保存损坏文件。


### 10.17 Unified chunk decode path added（2026-12-01 07:22 UTC）

- 当前代码提交：553ef1f8b802013bdc97d1adaf09c1014f303c2e。
- 新增统一入口 SteamDepotChunkProcessor.decode(_:depotKey:chunk:maximumOutputBytes:)：可按识别结果分派 raw、VZip、VZstd 和单文件 ZIP；如需解密则调用现有 AES 解密；统一检查解压后长度与 manifest zero-seeded Adler32。无 depot key 且输入无法识别为公开明文格式时明确失败。
- CI 的真实样本探测已改为调用统一 decode 入口，不再由在线探测代码手动分开调用 AES、VZstd 解压和 Adler32。
- 新增 raw chunk + checksum 测试；总 smoke test 数预期 21。当前 VZip synthetic fixture 测试仍直接调用 decompressVZip，待后续再补充统一入口的 VZip dispatch 测试。
- Actions run 46597622198 对应代码 HEAD 553ef1f...；记录时 Xcode generic iOS build 正在执行，smoke tests、live probes 和 IPA 尚未开始。
- 下一步：检查 run 46597622198。若通过，确认在线样本通过统一 decode 路径，并将 VZip synthetic fixture 改为经统一入口测试；仍需真实 VZip chunk 验证。


### 10.18 Verified file writer implementation（2026-12-01 07:27 UTC）

- 在提交 `483adcbe8a2ab64ea241131bebeb2c4ce9a30793` 新增 `SteamDepotFileWriter.write`：先调用已校验的内存组装器，之后才写入 app-owned 输出目录；使用 manifest 路径安全检查；逐级检查目录节点必须是真实目录而非符号链接；拒绝覆盖已有目标；先写同目录唯一临时文件，再 move 到最终路径。
- 新增 writer smoke test：写入嵌套路径并核对文件内容；重复写入同一目标必须拒绝覆盖。
- 测试代码随后在提交 `3b2ccba6f0987ba1a618e230c5d330e2db6e1475` 修正 throwing file-read assertion 的写法。当前 main HEAD 为该 SHA。
- 最新 CI run：<https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46598394227>，对应 HEAD `3b2ccba...`，状态 pending，尚无构建、测试或 IPA 结果。中间提交 `219ae4d...` 对应 run `46598376979` 被 concurrency 自动取消，应以 HEAD run 为准。
- 当前 smoke tests 预期由 21 增至 22；必须等 CI 结果确认。
- 重要限制：writer 目前是独立安全落盘原语，尚未接入真实 Steam chunk 下载调度；assembler 仍然一次性在内存中组装单文件，默认 256 MiB 上限。尚无完整 Workshop 文件端到端下载。
- 下一步：检查 run `46598394227` 的 Xcode build、22 smoke tests、live probes 和 unsigned IPA；若通过，再将真实 chunk 下载与 decode → assemble → write 串联。处理 manifest encrypted filenames、VZd/VSZd delta、ZIP chunk、HTTP streaming size limits 与大文件内存策略时必须分别验证，不得把未支持格式误报为成功。


### 10.19 SteamPipe 单 depot 下载编排（2026-12-01 07:33 UTC）

- 提交 `965d5704aead07f22d4baa97d3da389c03d5a2dc` 在 `SteamContentDirectoryClient.swift` 增加 `downloadAndSaveDepot`。
- 编排步骤：CM 获取 manifest request code → 下载/解包/解析 manifest → 检查 manifest/depot ID → 拒绝尚未支持的 encrypted filenames → 对唯一 chunk 总解码量做预算 → CM 获取 depot key → 按 manifest chunk ID 下载 CDN chunk（401/403 时只通过官方 CM token provider 请求 token）→ AES/格式解压/长度/Adler32 验证 → 每个 manifest 文件组装并校验 SHA-1 → 安全写入输出目录。
- Depot key 仅保存在本次函数调用的局部变量，不写入文件或日志。遇到授权拒绝不会尝试绕过。
- 该 API 要求调用者提供明确的 `appID`、`depotID`、`manifestID`。`hcontent_file` 是 Workshop 内容对应的 manifest ID（需解析为 UInt64）；`consumer_app_id` 提供该条目所属 consumer app。ValvePython/steam 的 get_manifest_for_workshop_item 参考实现以 consumer_appid 同时作为 appID/depotID，并以 hcontent_file 作为 manifestID。实际项目仍应先验证 API 返回字段与 Steam 授权结果，不能把 hcontent_file 当作 depotID。
- 限制：只支持当前已实现的 raw/VZip/VZstd/单文件 ZIP chunk；VZd/VSZd delta 和加密文件名仍拒绝/不支持。chunk 请求目前顺序执行，所有解码 chunk 暂存内存；默认总解码 chunk 预算 512 MiB、单 chunk 64 MiB、单文件写入上限 256 MiB。manifest/chunk HTTP 响应仍由 URLSession 一次性载入后才检查大小，不是严格 streaming 限制。
- 写入多个文件不是整体事务：如果后续文件写入失败，之前已完成的文件可能留在输出目录；后续需要增加临时 staging 目录和整体提交/回滚策略。
- CI run `46599096661` 对应提交 `965d570...` 已成功：Release build、现有 smoke tests、Steam directory/anonymous CM 探测和 unsigned IPA 打包上传全部完成。
- 下一步：检查 run `46599096661`。若编译失败，先修复；若通过，新增对 orchestration 的 mock/injected-client 测试，再处理事务式目录写入与 UI 需要的可靠 depot/manifest 标识来源。


### 10.20 Staged multi-file depot publishing（2026-12-01 07:42 UTC）

- 已确认 run `46599096661`（代码提交 `965d570...`）最终成功：Xcode Release build、现有 smoke tests、Steam directory/anonymous CM probes、unsigned IPA packaging/upload 全部完成。它验证的是单 depot 编排代码可编译并通过既有测试，不代表该新编排已做完整真实 Workshop 文件端到端下载。
- 新增 `SteamDepotFileWriter.writeAll(files:decodedChunks:to:maximumFileBytes:fileManager:)`，先检查所有相对路径与重复目标，再在输出根目录内创建唯一 staging 目录，将每个文件完成组装、Adler32/SHA-1 校验并写入 staging；全部准备成功后才逐个 move 到最终路径。若发布 move 中途失败，会删除已发布文件并清理 staging，避免留下已发布的半套 depot 文件。
- `SteamContentDirectoryClient.downloadAndSaveDepot` 已改用 `writeAll`，不再逐文件直接写入最终目录。
- 新增 transactional writer smoke test：模拟第二个文件缺少 chunk，验证第一个文件虽然已在 staging 写好，但失败后最终输出目录仍为空；随后验证两文件成功发布。测试总数预期为 23，等待 CI 确认。
- 新代码提交序列：writer `1ffb71f7e25ed44e9ef5e342318951309c1ee94e`；编排接入 `072e1de7c7d471f5323d59b713a4357a8f9e4d19`；测试 `08f4356111480aa4f0be80dc384c12ec653625c7`；测试读取修正后当前 main HEAD 为 `84aec5cdab79d967411ecd93317b61c18a6816e5`。
- CI run 对应当前 HEAD 尚待核实。不要将测试预期数量或 staging writer 标为已验证，直到查看 HEAD 对应 Actions 结果。
- 事务语义边界：这不是文件系统层面的单次原子目录替换；文件会在 commit 阶段逐个 move，若 move 失败会尽力回滚已发布文件。回滚后可能残留已创建的空父目录；进程被强制终止/设备断电也无法保证回滚。输出根目录必须是 app-owned 目录。
- 下一步：检查 HEAD `84aec5c...` 的 CI。若编译/测试失败，按日志修复；若通过，继续解决 Steam Workshop details 与 depot/manifest ID 的可靠关联，避免把 `hcontent_file` 错当作 depot/manifest ID，并设计真实可调用的单 depot UI流程。


### 10.21 Transactional writer CI passed; Workshop ID mapping correction（2026-12-01 07:45 UTC）

- 当前代码 HEAD：84aec5cdab79d967411ecd93317b61c18a6816e5；本次上下文文档 commit：2033748735f244cb790897ff1dc178994d854310。
- HEAD Actions run 46600542229 成功：https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46600542229。Xcode Release build 成功；23 项 smoke tests 通过（包含 multi-file staging rollback test）；Steam content-server directory live probe 成功（appID 570，10 个 SteamCache 节点，HTTPS mandatory）；匿名 CM Logon、manifest request code、真实 manifest 下载/解析、真实 chunk 下载、depot key 授权、AES→VZstd decode、长度/CRC32/Adler32 校验成功；unsigned IPA 打包上传成功。
- 该真实在线样本 AppID=646570 / PublishedFileID=3677098410：API 返回 consumer_app_id、hcontent_file；CM 授权成功；manifest 1 file/1 unique chunk；chunk 4048 bytes，解密解压为 4678 bytes，Adler32 7FAA0C8E。仍未通过新 downloadAndSaveDepot API 做真正的“下载→组装→SHA-1→写盘”端到端执行；当前 probe 只验证到 chunk decode。
- 新 unsigned IPA artifact：ID 15463836726，链接 https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46600542229/artifacts/15463836726，artifact ZIP 473,486 bytes，SHA-256 ddfad76315a7612e9367eb7fd25035f384b121e14bbde1b86a65d2002fafce4c，有效期至 2026-12-08T07:44:28Z。未签名，不可直接视作已签名可安装 App。
- 修正早期误判：hcontent_file 不是 depotID，但它确实是 Workshop item 对应的 manifest ID。ValvePython/steam 的 get_manifest_for_workshop_item 参考实现使用 consumer_appid 作为 appID 与 depotID，并将 hcontent_file 转成 manifest ID 传给 get_manifest_request_code / get_manifest。引用代码：https://github.com/ValvePython/steam/blob/master/steam/client/cdn.py。另一公开 Go 实现说明 Workshop depot ID 可能来自 AppInfo 的 WorkshopDepotID，缺省才回退 appID；因此更稳妥的后续实现应先用 consumer_app_id + hcontent_file 按已验证的公开路径尝试，若 Steam 拒绝则明确失败，不得猜测或绕过。
- 后续已完成：SteamWorkshopClient 解析 consumer_app_id 与 hcontent_file；UGC 下载按钮已接入 UI；Steam API 详情只允许 visibility=0 且 banned=0 的条目继续。完整端到端探测仍待解决 manifest encrypted filenames。


### 10.22 Steam encrypted manifest filename support added（2026-12-01 07:49 UTC）

- 研究 SteamKit 的公开 DepotManifest 参考实现后确认：manifest 加密文件名以 Base64 表示，解码后为 AES-256 CBC 数据；前 16 bytes 是 AES-ECB 加密的 IV，后续为 CBC/PKCS#7 密文；解密后按 UTF-8 解释，去掉末尾 NUL，并把 Steam 备用目录分隔符转换为平台路径分隔符。符号链接目标若存在也需要解密。参考源：https://github.com/SteamRE/SteamKit/blob/master/SteamKit2/SteamKit2/Types/DepotManifest.cs。当前项目重新实现算法，未复制 SteamKit 代码。
- 新增 SteamDepotChunkProcessor.decryptAES256CBCWithEncryptedIV，共用现有 CommonCrypto AES helper；新增 SteamDepotFilenameCryptor.decrypt，限制 Base64/明文长度、检查 AES framing、UTF-8、NUL；新增 SteamDepotManifest.decryptingFilenames(using:) 返回已解密的新 manifest，并在使用前对每条路径执行 safeRelativePath 验证。
- downloadAndSaveDepot 现在在获取官方授权 depot key 后解密 manifest filenames，再进行 chunk budget、chunk decode、file assemble、SHA-1、staged publish；不再因 encrypted filenames 一律拒绝。
- UI 已新增 Steam UGC 下载入口；SteamWorkshopClient 解析 consumer_app_id 为 UInt32、hcontent_file 为 manifestID UInt64；下载只允许 API 明确返回 visibility=0、banned=0 的条目。匿名 CM/manifest/CDN 若被拒绝仍立即停止。
- 新增 encrypted filename synthetic fixture 测试，测试 Base64/AES解密与 manifest path 更新；总 smoke test 预期 24。fixture 使用测试专用 key，不是 Steam depot key。
- 最近一次完整真实探测 run `46601100847` 通过 build、23 smoke tests 和 IPA packaging，但 full depot API 明确失败于 `manifest filenames are encrypted`。这是新增实现的直接修复目标。
- 当前代码 HEAD：`d59617de0959936da2376ce84e0128bc19d99dfa`。对应 CI run `46601445973`：https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46601445973；本记录时 queued，尚未构建/测试/在线验证。
- 下一步：检查 run `46601445973` 的编译、24 smoke tests、真实 UGC 完整下载探测。如果 live full-depot probe 成功，确认真实样本完成 manifest filename decrypt → chunk fetch/decrypt/decompress/checksum → file assembly/SHA-1 → staged disk write；若失败，根据具体错误继续修正。随后把 SteamWorkshopClient 的字段映射加入独立 smoke test，而不只依赖 app target 编译。


### 10.23 CI compile failure diagnosed and corrected（2026-12-01 07:52 UTC）

- Run `46601445973` 对提交 `d59617d` 失败，原因明确：`SteamDepotManifest.decryptingFilenames` 调用了 `SteamDepotFilenameCryptor.decrypt`，但上一次代码编辑只插入了调用点，没有把 `enum SteamDepotFilenameCryptor` 类型定义成功插入文件。Xcode 报 `cannot find 'SteamDepotFilenameCryptor' in scope`，不是 AES/CommonCrypto 或 UI 逻辑错误。
- 已在 `SteamDepotManifest.swift` 的 `SteamDepotChunkProcessor` 前新增实际 `SteamDepotFilenameCryptor` 类型，复用同一文件内 AES-256-CBC-with-encrypted-IV helper；输入 Base64/长度/AES block framing 与输出 UTF-8/长度均受限，去除末尾 NUL。
- 修复 commit：`e0e22d5fd21495434171dd88c1a42fc5e9862caa`。
- 新 CI run `46601939810`：https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46601939810；当前 queued，尚未验证编译或测试。
- 下一步：检查该 run。若编译通过，验证新增 filename fixture test；再观察 live full-depot probe。不要把 CI compile pass 等同真实文件下载通过。


### 10.24 Filename decrypt CI passed synthetic fixture; real sample rejected encrypted filename framing（2026-12-01 07:54 UTC）

- Run `46601939810` 对提交 `e0e22d5` 已成功：Release build、24 smoke tests、Steam content-server directory live probe、anonymous CM/manifest/chunk/depot-key live probe、unsigned IPA packaging/upload 全部成功。
- 新增 filename synthetic fixture test 通过，证明本地构造的标准 Base64 + AES-256 ECB-IV/CBC-PKCS7 文件名可正确解密；但真实 Workshop 样本完整下载仍失败，原始错误：`encrypted filename has invalid Base64 or AES framing`。这说明合成测试不足以证明真实 manifest path 格式，不能宣称端到端成功。
- 真实样本依旧：AppID/consumerAppID 646570，PublishedFileID 3677098410，manifest 1 file/1 unique chunk；匿名 CM 授权、manifest 458 bytes 下载/解析、chunk 4048 bytes 下载、depot key 32 bytes 授权、chunk AES+VZstd 解码为 4678 bytes、Adler32 7FAA0C8E 均成功。失败发生在 manifest filename 解密阶段，尚未进入文件组装/SHA-1/写盘。
- 新 unsigned IPA artifact ID `15463503914`，run `46601939810`，链接 https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46601939810/artifacts/15463503914；artifact archive 485,900 bytes，SHA-256 `0e18a5b38dabb1e935b82cddf8165489ed82c01284e26219aed0d459b851c93d`，有效期 2026-12-08T07:53:52Z。未签名。
- 新修订：`SteamDepotFilenameCryptor` 仅剔除 Base64 允许的空白并严格校验标准 Base64 字符；区分 Base64 错误与 AES framing 错误。commit `73438e6b1ee5d43f9a5e318e67da3d46223f3712`。
- 另在 live probe 加入脱敏诊断：只记录首文件名 UTF-8 字节数、Base64 解码后字节数和前 24 bytes hex，不记录完整文件名或 key。commit `6dce395cbed4df373a48fb44c0115d3c5076c154`。
- 当前诊断 CI run `46602288998`（commit `73438e6`）进行中；diagnostic-only commit 的 run 需从 Actions 列表刷新确认。下一步查看诊断日志，判定真实 manifest path 是 Base64 内容、是否经过其它包装/编码，或 parser 对字段处理错误。不得盲目放宽解密校验。


### 10.25 Real public Workshop depot download end-to-end success (2026-12-01 07:57 UTC)

- Diagnostic CI run `46602309536` (HEAD `6dce395cbed4df373a48fb44c0115d3c5076c154`) completed successfully: Xcode Release build, 24 smoke tests, directory probe, anonymous CM/manifest/depot-key requests, live chunk decoding, and unsigned IPA packaging/upload all passed.
- Crucially, the live full-depot probe now succeeded: `LIVE WORKSHOP full depot download + chunk decode + file assembly + SHA-1 + staged write succeeded: files=1`. This validates the real sample through encrypted filename handling, chunk fetch/decode, assembly, SHA-1, and staged write. Sample remains AppID/consumerAppID 646570, PublishedFileID 3677098410, one file and one unique chunk.
- Diagnostic values: filename UTF-8 bytes=65; Base64 decoded bytes=48; prefix hex (sanitized)=39684F5A644C6A54486B4A4977767370483543464B6A6847. These are diagnostics only; no full filename or key was logged. The previously unexplained framing failure is now resolved by the current code path, but this single sample does not prove broad format compatibility.
- Live chunk remained: raw 4048 bytes; AES/VZstd decode output 4678 bytes; manifest Adler32 `7FAA0C8E`. File assembly, SHA-1 and staged disk publication passed.
- Artifact: unsigned IPA ID `15463538373`, run URL https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46602309536/artifacts/15463538373 ; archive size 486073 bytes, SHA-256 `7f1a731036beb45343563535824c93419d98c5c156cd4321768b9c28d49f7478`. Unsigned, retention 7 days (expires approx 2026-12-08 UTC).
- This is the first recorded real end-to-end successful single-file public Workshop depot download/write in the project. Remaining gaps: validate other samples/formats, encrypted path/link edge cases, VZip with a real sample, VZd/VSZd delta support, multi-file and large-depot behavior, true streaming memory limits, downloader queue/resume, and UI progress/cancellation/error UX.
- Next priority: improve the user-facing download experience and robustness without overstating compatibility; start with progress/cancellation and UI error reporting or additional representative live samples.


### 10.26 UGC progress UI, cancellation propagation, and regression CI passed（2026-12-01 12:48 UTC）

- Code HEAD for this CI: `77b478ee3b165b1c92bca1c4dd2b1c263c723c27`; CI run `46649369080` completed successfully: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46649369080.
- Xcode Release build succeeded; 25 smoke tests passed. Tests now include progress fraction semantics and cancellation during staged multi-file output; cancellation test verifies that staging is removed and no output file is published.
- Added `SteamDepotDownloadPhase` and `SteamDepotDownloadProgress`. `downloadAndSaveDepot` now emits UI-safe progress callbacks for Steam authorization, manifest retrieval, depot key request, manifest path processing, chunk download/decode/checksum, file assembly, and completion.
- UI now retains the active UGC download Task, renders a progress panel and a Cancel button, and distinguishes cancellation from network/protocol failures. UI progress is based on completed+validated chunks, not guessed byte progress. Network/authorization and file-assembly phases remain indeterminate; the app does not claim precise per-byte download progress.
- Cancellation is checked through the SteamPipe orchestration, CDN server/request retries and chunk loops. Steam CM WebSocket requests use a task cancellation handler that cancels the socket/session. File assembly and staged write now accept a cancellation check and check it between chunks, files, and publish operations; the existing writer rollback removes staged output and any files published before a failure.
- The live end-to-end public Workshop sample still succeeds in this CI: anonymous CM logon and manifest request code, encrypted manifest parsing, chunk download/decrypt/decompress, file assembly, SHA-1 verification and staged write; result `files=1`. This remains one known public sample, not broad format compatibility proof.
- Live Steam content directory probe and anonymous CM/manifest/depot-key probe completed successfully. Unsigned IPA packaging and artifact upload succeeded.
- New unsigned IPA artifact ID `15488318352`, run URL https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46649369080/artifacts/15488318352 ; archive size 505198 bytes; SHA-256 `f145dcb3e74a83968cc384706650a03822736781a6f0230babbfb763b5178ee5`; expires 2026-12-08T12:48:33Z. This artifact is unsigned and has not been installed or tested on a physical iPad/iPhone.
- Scope limitations: progress/cancel is currently integrated for the Steam UGC depot download path, not yet the simpler `file_url` DownloadManager path. Chunk progress advances after each complete chunk is decoded and checksum-verified; it does not stream byte-level progress. File assembly reports an indeterminate phase, though cancellation checks are active during chunk assembly and staged publication. Pause/resume and queue management are still unimplemented.
- Next priorities: validate more real Workshop samples and multi-file manifests, implement cancellable/progress-aware direct `file_url` downloads, then design pause/resume and queue support. Keep VZip real-sample verification and VZd/VSZd delta support as separate format coverage tasks.

### 10.27 Unified progress and cancellation for direct file_url downloads（2026-12-01 12:53 UTC；CI pending）

- Current implementation commits: direct downloader progress `99230043ea6916ca34f04202fcabd3fd7c39fe9f`; shared progress model `d7ddf3a3cef9ad1ced5c26b4490c0a990e4299de`; UI task unification `3977ec0da2e3add48d7ce551c4fdd330e254193a`; progress tests and smoke-test source inclusion `324212248ae7632a35f4def93e5bd67c79ccb698` / `fa5ab80320c5b6a7711308fe986bc169c53d183b`; final actor-isolated completion callback fix `4f9eac38ae4104f19a306d69a2f040be006564d4`.
- Added a shared `WorkshopDownloadPhase` / `WorkshopDownloadProgress` model to `DownloadManager.swift`. It supports Steam stages, byte-based direct file progress, unknown server content length, and completed state. Steam depot progress now uses this same type.
- `DownloadManager.download(from:suggestedFileName:progress:)` now calls `URLSession.download(for:delegate:)` with a `URLSessionDownloadDelegate` progress reporter. It reports received bytes and expected bytes when available, checks task cancellation before publishing the temporary download, removes temporary files on errors, and reports completion only after moving the file into Documents/Downloads.
- UI now routes both direct `file_url` and Steam UGC actions through a shared `activeDownloadTask`, shared progress display, and shared cancel button. The UGC and direct download paths no longer have separate active-task state. Direct download cancellation depends on URLSession async task cancellation; a physical-device cancellation test is still pending.
- Smoke tests now cover direct file progress fractions with and without a known expected size. The workflow's host Swift compile includes DownloadManager.swift, WorkshopSource.swift, and WorkshopItem.swift so the progress model is tested in the same source compile as the Steam parser suite.
- Current final code HEAD: `4f9eac38ae4104f19a306d69a2f040be006564d4`. CI run `46650496806` (run 79) was queued as of this record; earlier intermediary pushes were cancelled by the workflow's `cancel-in-progress` concurrency policy. Do not claim this direct-download extension has passed CI until run 79 or an equivalent final-HEAD run completes.
- Known limitations: direct progress is based on URLSession delegate byte counts; if the server does not supply expected bytes, the UI shows received bytes without a percentage. UGC progress remains chunk-count based, not per-byte. Pause/resume, persistent queue, retry policy and physical-device tests are not implemented.
- Next: validate the final HEAD CI; fix compilation or test failures based on logs. If CI passes, proceed to queue design only after adding physical-device coverage for direct and UGC cancellation behavior.


### 10.28 CI compile failure and URLSession delegate conformance fix（2026-12-01 12:59 UTC）

- Final direct-download CI run `46650496806` failed during Xcode Release module emission. Exact compiler error: `DownloadProgressDelegate` did not conform to `URLSessionDownloadDelegate`, because the protocol also requires `urlSession(_:downloadTask:didFinishDownloadingTo:)`.
- This was a compile-time protocol conformance issue, not a failure in the download progress logic or Steam network probe; subsequent CI stages were skipped.
- Fixed by implementing the required `didFinishDownloadingTo` callback in `DownloadProgressDelegate`. The callback intentionally does not move the temp file because the async `URLSession.download(for:delegate:)` result path owns the temporary-file handling.
- Fix commit: `d805bc2705086a266d09a87a05b3b563618554ad`. CI run `46651761371` is queued; do not claim the fix passed until that run completes.

### 10.29 Direct-download progress delegate corrected to observe URLSessionTask byte counters（2026-12-01 13:22 UTC；CI pending）

- Re-examined Apple's async `URLSession.download(for:delegate:)` contract. Its `delegate` parameter is `URLSessionTaskDelegate`; it returns a temporary file URL through the async result. It does not promise that `URLSessionDownloadDelegate.didWriteData` / `didFinishDownloadingTo` callbacks are delivered to the supplied task delegate. The earlier implementation's no-op `didFinishDownloadingTo` was therefore unnecessary, and the presumed byte callback path was not adequately justified.
- Replaced `DownloadProgressDelegate` conformance with `URLSessionTaskDelegate`. On `urlSession(_:didCreateTask:)`, it observes the task's `countOfBytesReceived` and `countOfBytesExpectedToReceive` KVO properties and forwards byte counts to the existing MainActor progress handler. Unknown/zero expected size remains nil. This retains the async download API's returned temporary-file ownership and task-cancellation behavior while using task-level progress properties documented by Apple.
- Code commit: `4d48ac4026f49fad0693164f59ab4f1a40de3e33`. CI run `46655625446` (run 81) was queued at 2026-12-01 13:22 UTC. The earlier retry attempt for `46651761371` was canceled when this newer code commit was pushed; it is not a validation result.
- Smoke tests still cover direct-download progress fraction semantics (known and unknown total size); the host Swift compile includes `DownloadManager.swift`. CI must establish that the new KVO code compiles and that the existing build/test suite passes. A live local-server transfer test and physical-device direct-download progress/cancellation test are still needed before claiming runtime behavior verified.
- Apple API references reviewed: `URLSession.download(for:delegate:)` documents the delegate parameter as `URLSessionTaskDelegate` and returns a saved file URL; `URLSessionTask` exposes byte counters and documents task properties as KVO-observable. See https://developer.apple.com/documentation/foundation/urlsession/download%28for%3Adelegate%3A%29 and https://developer.apple.com/documentation/foundation/urlsessiontask.

### 10.30 Latest direct-progress CI: app build passed; smoke-test compile exposed stale pre-unification type（2026-12-01 13:29 UTC）

- CI run `46655625446` for code commit `4d48ac4026f49fad0693164f59ab4f1a40de3e33` completed with failure. The Xcode Release build succeeded. The failure occurred in the host smoke-test compile, not in the app target.
- Exact failure in `Tests/ManifestParserSmokeTests.swift`: two uses of removed `SteamDepotDownloadProgress` in `testDepotDownloadProgressValues()`. The implementation had already unified progress types into `WorkshopDownloadProgress`, but those two test constructions had not been updated.
- Fixed both stale references to `WorkshopDownloadProgress`. Fix commit: `99592e4b56e6eb7edcb57d52bb2fb48564f5400f`. The semantics under test remain: 50% chunk progress, indeterminate assembly progress, completed=100%, direct known-length byte progress=50%, and unknown-length progress has no fraction.
- Next CI run should verify the test correction and the new `URLSessionTaskDelegate` KVO implementation. No IPA was produced by run `46655625446`, because smoke-test compilation failed before live probes and packaging.

### 10.31 Replace uncertain async-task KVO hook with explicit task-specific URLSessionDownloadDelegate（2026-12-01 13:36 UTC；CI pending）

- Although `URLSessionTask` supports KVO, the earlier implementation depended on `urlSession(_:didCreateTask:)` being delivered to the delegate passed to `download(for:delegate:)`, then observing task byte counters. To avoid uncertainty about that lifecycle callback on a task-specific async delegate, the direct-download path was moved to an explicit `URLSessionDownloadTask` with its own task-specific delegate.
- `DownloadProgressDelegate` now conforms to `URLSessionDownloadDelegate`; byte updates come from Apple's `didWriteData` callback. On `didFinishDownloadingTo`, it validates HTTP status, sanitizes the filename, creates `Documents/Downloads`, and moves the temporary file to a unique destination before the temporary URL expires. `didCompleteWithError` then resolves the async continuation, returning the saved URL or propagating/cleaning errors.
- `DownloadManager.download` now creates `session.downloadTask(with:)`, assigns the task-specific delegate, and bridges completion with `withCheckedThrowingContinuation`. `withTaskCancellationHandler` calls `task.cancel()`; failed/canceled tasks do not publish partial output. A cancellation that races after the final file is moved is checked before returning, and the published file is removed on that path.
- Implementation commits: delegate `a566a8b6d5b3f3a35ab9df5115fd3d3d3b2a276f`; continuation wiring `b93f50fd42f6172d31e2fccaff79e643a2ed3a9a`; explicit static helper call `47634571f6f3b218dffb92c0670302f168b1d7c2`.
- New CI run `46658046362` (run 85) targets final code HEAD `47634571f6f3b218dffb92c0670302f168b1d7c2`; queued at 2026-12-01 13:36 UTC. Earlier in-progress run 83 was superseded by newer code pushes. Do not claim this delegate-based rewrite passed until run 85 completes.
- Next: compile/test this explicit delegate implementation, then add local HTTP integration coverage for byte progress, response validation, file publication, and cancellation. Existing smoke tests only cover progress model mathematics, not real URLSession transfer callbacks.

### 10.32 Direct download moved to explicit task delegate; local HTTP integration tests added（2026-12-01 13:42 UTC；CI pending）

- The task-specific `URLSessionDownloadDelegate` implementation passed CI before the integration-test addition: run `46658046362` (run 85), code HEAD `47634571f6f3b218dffb92c0670302f168b1d7c2`; Release build, 25 smoke tests, live Steam directory/anonymous CM probes, full single-file public Workshop depot probe, and unsigned IPA packaging all succeeded.
- Artifact from run 85: unsigned IPA ID `15493061876`, size 513522 bytes, SHA-256 `3bdc1dc400b0e41ba079f6a01fa1c55db64ac3b8e0944bc4c4ae748f67591237`, expires 2026-12-08T13:38:24Z. This artifact includes the task-specific delegate implementation but predates the local HTTP integration tests and delegate lifetime guard.
- Direct-download implementation uses an explicit `URLSessionDownloadTask` with a task-specific `URLSessionDownloadDelegate`; `didWriteData` reports byte progress, `didFinishDownloadingTo` validates HTTP status and moves the temporary file to a sanitized unique path under Documents/Downloads, and `didCompleteWithError` resolves a checked continuation. Cancellation invokes `task.cancel()`. The delegate is explicitly kept alive through task completion using `withExtendedLifetime`.
- Added `Tests/DirectDownloadTestServer.py`, a loopback-only fixture server serving a deterministic 2 MiB payload slowly and a 64 MiB slow endpoint. Added optional `--direct-download-probe` and `--direct-download-cancel-probe` modes to `Tests/ManifestParserSmokeTests.swift`.
- The successful-transfer integration probe verifies exact payload bytes, sanitized saved path, nonzero byte-progress callback, expected Content-Length, final received byte count, and completed phase. The cancellation probe waits for received bytes, cancels during transfer, accepts only cancellation errors, and verifies that no partial final file was published.
- Workflow run `46659068024` (run 90) targets HEAD `05da62da781b7e9d46f893572fe8e94e65a61662`; it is in progress as of 2026-12-01 13:42 UTC. This run is the first CI execution including the local HTTP progress/cancellation tests. Do not claim these runtime tests pass until run 90 completes.
- Earlier intermediate runs 87–89 were superseded and canceled by subsequent pushes; run 90 contains the complete test harness and workflow step.
- Next after run 90: fix any compile/runtime failure from exact logs; if passed, direct-download progress and cancellation have macOS-host HTTP integration coverage. Physical iPad testing remains outstanding. Then review UI progress phase ordering and error messages before starting queue/resume work.

### 10.33 Direct-download local HTTP integration tests passed; CI and unsigned IPA succeeded（2026-12-01 13:44 UTC）

- Workflow run `46659068024` (run 90), HEAD `05da62da781b7e9d46f893572fe8e94e65a61662`, completed successfully: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46659068024.
- Xcode Release build succeeded; all 25 existing parser/protocol/file-writer/progress-model smoke tests passed. The new local HTTP integration step also passed.
- Direct download success probe used a loopback HTTP server and a deterministic 2 MiB fixture. It verified exact response bytes (`2,097,152`), safe `Documents/Downloads` destination, byte-progress callback >0, Content-Length reporting, progress reaching the full expected byte count, and completion status. Log: `DIRECT DOWNLOAD progress + payload verification succeeded: bytes=2097152`.
- Cancellation probe used a slow 64 MiB local HTTP response. It verified bytes were received before cancellation, canceled the transfer, accepted the cancellation result, and confirmed no partial final file was published. Log: `DIRECT DOWNLOAD cancellation + no-partial-file verification succeeded`.
- Live Steam content-server directory and anonymous CM/manifest/depot-key probe passed. The known public sample (AppID/consumerAppID 646570, PublishedFileID 3677098410) again completed full depot download, chunk decoding, file assembly, SHA-1 verification, and staged write (`files=1`). This is still one known public sample, not broad compatibility proof.
- Unsigned IPA artifact ID `15492848100`, run URL https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46659068024/artifacts/15492848100; archive size 513756 bytes; SHA-256 `5fbb8d0036cd89108da590cd4cae26f16e4d972b9b77aa10498efa20f55650f0`; expires 2026-12-08T13:43:33Z. It is unsigned and has not been installed/tested on a physical iPad.
- Direct `file_url` path now has macOS loopback integration coverage for progress, exact payload, destination path, and cancellation cleanup. Physical iPad runtime testing remains outstanding.
- Next priority: audit progress event ordering and user-facing state transitions in `ContentView.swift`; then consider queue/persistence. Do not implement resumability as universal: direct URLSession downloads can use resume data when supported, while SteamPipe UGC needs separate chunk checkpointing.

### 10.34 Workshop `workshopdepot` mapping gap identified; PICS protocol researched and documented（2026-12-01 13:48 UTC）

- Important compatibility caveat: `GetPublishedFileDetails`'s `hcontent_file` is the manifest identifier, not a depot ID. The current UI passes `consumer_app_id` as both `appID` and `depotID`; the known sample works, but this is not proof for every game's Workshop depot.
- SteamRE/DepotDownloader's UGC implementation checks AppInfo `depots.workshopdepot`; if nonzero, it uses that as the Workshop depot ID, otherwise it keeps its default depot ID. This is why blind `consumer_app_id == depotID` assumptions are unsafe. Public source: https://github.com/SteamRE/DepotDownloader/blob/master/DepotDownloader/ContentDownloader.cs.
- Existing `SteamCMAnonymousClient` currently only supports unified ContentServerDirectory service calls and the depot-key EMsg. It does not implement PICS AppInfo. PICS is a separate CM message path: ProductInfo request/response EMsg 8903/8904 and access-token request/response 8905/8906.
- Protocol research confirms ProductInfo response is potentially multipart (`response_pending`); app entries can contain `missing_token`, `sha`, inline `buffer`, etc. If token is missing, the client must request an app access token and retry only with a token actually issued by Steam. Unknown/denied app IDs or missing data must not be treated as public metadata.
- Inline PICS AppInfo buffer is NUL-terminated text KeyValues/VDF, not JSON or depot manifest protobuf. A bounded parser needs escaped/quoted and unquoted tokens, braces, comments, maximum size/depth/node limits, and must extract the nested `depots.workshopdepot` key—not scan for arbitrary integer values.
- New protocol documentation added at `docs/STEAM_UGC_PROTOCOL.md` section 12, commit `0baf272c264d5255504225119bdda9df94759703`. References in that document include SteamKit PICS API, protobuf definitions, SteamRE/DepotDownloader mapping behavior, and independent Steam protocol notes.
- Implementation status: PICS request/response/token handling and KeyValues parser are NOT implemented. Known sample `646570 / 3677098410` still validates current consumerAppID-as-depot behavior for that one sample only. Existing manifest parser already hard-fails if embedded manifest depot ID does not match the requested depot ID.
- Recommended next implementation task: add PICS support as an isolated layer with synthetic protobuf/VDF fixtures first, handle multipart response and token retry with hard bounds, then run one public AppInfo live metadata probe before wiring its resolved workshopdepot into the existing separate appID/depotID parameters. Never guess alternate depot IDs or try a list of IDs until one is authorized.

### 10.35 UI cleanup and final-progress-order assertions pending CI confirmation（2026-12-01 13:45 UTC）

- UI commit `638b32d26878af854594d7fe22ba25c446f4ec86` moves `defer { isDownloading = false; activeDownloadTask = nil }` before the early guards in both direct and UGC download functions. This prevents a missing URL/metadata early return from leaving a stale active task that blocks later downloads.
- Test commit `e01b9e8a637fc0683069ba747917e9130deef805` strengthens the local direct-download integration probe to require the final progress event to be `.completed`, catching late queued byte-progress callbacks that might regress the UI after completion.
- CI run `46659712684` (run 92) tests code HEAD `e01b9e8a637fc0683069ba747917e9130deef805`; last checked at 2026-12-01 13:45 UTC it was pending/queued. No result should be claimed until it starts and completes.

### 10.36 Direct-download continuation race handling and HTTP-status test added（2026-12-01 14:04 UTC；CI pending）

- After run 90 passed, a concurrency audit found a narrow race: `URLSessionTaskDelegate.didCompleteWithError` could theoretically run before `DownloadManager` installed its checked continuation. The old delegate dropped the completion when no continuation was present, potentially leaving the awaiting task suspended. `DownloadProgressDelegate` now stores a pending `Result<URL, Error>` when completion arrives first; `install(_:)` consumes and resumes that result if present, otherwise records the continuation. Both paths synchronize state with the same lock.
- Race fix commit: `079ae9a033b363f9bd09a6d78086801390c233bf`.
- Added `/not-found.bin` to `Tests/DirectDownloadTestServer.py` (HTTP 404 with a small response body). Added `--direct-download-status-probe`, which requires `WorkshopSourceError.httpStatus(404)` and verifies that no file is left in Documents/Downloads.
- Test commit: `ee1f2ae911e77c7820ab081f6dc9430e1ec83cbc`; fixture server commit: `605047ac1fd76b35b766537095ce1007dcbee801`; workflow invokes it in commit `98a29f41eecf5d1d57d32db7a5f241192619dfbf`.
- Latest CI run `46663053637` (run 97) targets HEAD `98a29f41eecf5d1d57d32db7a5f241192619dfbf`; queued at 2026-12-01 14:03 UTC at time of record. Its test set includes direct success, in-flight cancellation/no partial publication, and HTTP 404 rejection/cleanup. Do not claim these new checks passed until this run completes.
- Other same-day repository work is present in the preceding context sections 10.34–10.35 (PICS/AppInfo investigation and UI final-progress ordering); preserve those changes. The current run is on the shared `main` branch, so avoid pushing unrelated commits while CI is queued/running because workflow concurrency cancels the previous run.

### 10.37 PICS branch compile fix and live public AppInfo probe succeeded（2026-12-01 14:08 UTC）

- Feature branch `feat/pics-workshop-depot` CI run `46663476005` (run 98) completed successfully at 2026-12-01 14:07:44 UTC; HEAD `f649e693f1bbe32f1180a9b23c9e4d4b00d2e1c7`. Release build, 27 smoke tests (including new AppInfo KeyValues and PICS protobuf fixtures), direct-download progress/cancellation integration tests, live Steam directory probe, live PICS probe, live anonymous CM/UGC probe, and unsigned IPA packaging all succeeded.
- Fixed the compile failure in `SteamPICSPayloadParser.productInfo`: a throwing `allVarints` call had been placed on the right-hand side of `||`, which Swift rejects because the operator can throw. It now evaluates `let unknownAppIDs = try ...` separately and updates the flag with a nonthrowing `if`. Commit `f649e693f1bbe32f1180a9b23c9e4d4b00d2e1c7`.
- Live PICS result for AppID `646570`: anonymous CM logon succeeded; ProductInfo response arrived in EMsg.Multi and expanded to EMsg 8904; AppInfo buffer parsed; resolved `workshopdepot=646570`. Exact probe log: `LIVE PICS AppInfo probe succeeded: appID=646570, workshopDepotID=646570`.
- This is an actual live validation for one app only. It does not prove `consumer_app_id == workshopdepot` in general. PICS metadata resolution remains isolated in `SteamCMAnonymousClient.requestWorkshopDepotID(appID:)`; current feature-branch UI still needs to call it before `downloadAndSaveDepot` and pass the resolved `depotID` separately from the app ID. Fall back to consumerAppID only when a valid AppInfo buffer explicitly omits `workshopdepot` or returns zero. Permission denial, unknown AppID, malformed AppInfo, or transport failure must not trigger guessed depot IDs or silently bypass access controls.
- Feature branch unsigned IPA artifact ID `15495218288`, run URL https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46663476005/artifacts/15495218288; archive size 538241 bytes; SHA-256 `a02290946d10432bbbfac9aa0ca6993e05c61e7a93ce440dbeda9f205aad487c`; expires 2026-12-08T14:07:37Z. Unsigned and not installed/tested on a physical iPad.
- Main branch direct-download/HTTP 404 integration run `46663053637` (run 97) was still queued at the time of this record. It contains the continuation completion-race fix and HTTP 404 rejection/cleanup test; check it before reporting those tests as passed.

### 10.38 Main branch continuation-race and HTTP 404 checks passed; PICS branch now wires depot resolution（2026-12-01 14:12 UTC）

- Main run `46663053637` (run 97), HEAD `98a29f41eecf5d1d57d32db7a5f241192619dfbf`, completed successfully. Release build, 25 smoke tests, local HTTP direct-download success/progress, in-flight cancellation/no partial publication, HTTP 404 rejection/cleanup, live Steam directory and anonymous CM probes, full known public Workshop sample download/write, and unsigned IPA packaging all passed.
- Exact direct integration logs: `DIRECT DOWNLOAD progress + payload verification succeeded: bytes=2097152`; `DIRECT DOWNLOAD cancellation + no-partial-file verification succeeded`; `DIRECT DOWNLOAD HTTP 404 rejection + cleanup succeeded`.
- Main unsigned IPA artifact ID `15495078371`, run URL https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46663053637/artifacts/15495078371; archive size 514627 bytes; SHA-256 `86adace7c26ca809cf48daf67511a5e8f1f2f3e0851c985685c21651cf998a21`; expires 2026-12-08T14:10:53Z. It includes the direct-download continuation race fix and HTTP 404 integration check. Unsigned; physical iPad installation still not tested.
- PICS branch integration commit `e93d501ef0443fe91d60138d6e69607ce5c5097c` (`feat/pics-workshop-depot`) now resolves `workshopdepot` through `SteamCMAnonymousClient.requestWorkshopDepotID(appID:)` before creating the output directory and passes the resolved `depotID` separately into `downloadAndSaveDepot`. It only falls back to `consumer_app_id` when AppInfo is valid but omits/zeros `workshopdepot`; PICS denial, unknown app, parse failure or transport failure aborts instead of guessing.
- The same branch commit also ports the race-safe continuation completion state, explicit delegate lifetime retention, and the local HTTP 404 rejection/no-file test into the feature branch workflow. Feature branch run `46664466518` (run 101) targets this commit and was pending at 2026-12-01 14:11 UTC; do not claim it passed until it completes.

### 10.39 Draft PR opened for PICS depot-resolution integration（2026-12-01 14:19 UTC）

- Opened draft PR #1: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/pull/1, title `Resolve Workshop depot IDs through Steam PICS AppInfo`; base `main`, head `feat/pics-workshop-depot` at `e93d501ef0443fe91d60138d6e69607ce5c5097c`.
- PR is intentionally draft and not merged. GitHub currently reports `mergeable=false` / `mergeable_state=dirty`; branch compare is diverged (feature ahead 15, behind 7), so the merge tree must be reconciled with current main before merging. Do not force-push or merge blindly.
- Feature CI run `46664466518` (run 101) for the integrated head remains queued as of 2026-12-01 14:19 UTC; no compile/test outcome exists yet. Wait for that result before any further feature-branch code edits or a merge-tree reconciliation.


### 10.40 PR #1 integrated PICS path CI passed; documentation corrected（2026-12-02）

- 最新仓库状态已重新读取：`main` HEAD 为 `8819bb0732907e322c2f269e87ea2d0d8743b6c6`（该 HEAD 含 8 个仅在共同祖先之后的主分支提交）；`feat/pics-workshop-depot` HEAD 为 `e93d501ef0443fe91d60138d6e69607ce5c5097c`。
- PR #1 仍为 open draft，标题 `Resolve Workshop depot IDs through Steam PICS AppInfo`。当前 compare：feature ahead 15、behind 8、status diverged；GitHub 仍报告 dirty/不可直接合并。**不得 force-push 或直接合并。**
- 纠正此前 10.39 记录：PR feature CI run `46664466518`（run 101）现已完成并成功，测试 HEAD `e93d501ef0443fe91d60138d6e69607ce5c5097c`。Xcode Release build 成功；27 项 smoke tests 通过；direct-download 本地 HTTP 进度/取消/404 清理测试通过；Steam directory、公开 PICS AppInfo、匿名 CM/manifest/depot-key/chunk probe 通过；公开样本完整 depot 下载、chunk decode、文件组装、SHA-1 与 staged write 成功（files=1）；未签名 IPA 上传成功。
- PICS live probe 日志：AppID 646570 的 CM ProductInfo 响应成功解析，`workshopdepot=646570`。仅验证一个 AppID，不能证明所有游戏映射相同。
- PR feature unsigned IPA artifact ID `15496154967`，run URL https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46664466518/artifacts/15496154967；artifact ZIP 539,833 bytes；SHA-256 `8ce316543e9776a7c50165d0cd4b0bd89d55e2238b0ea8bc91f6a8836196c0ec`；expires 2026-12-08T14:26:03Z。未签名，未在 iPad 实机安装。
- Main branch direct-download integration run `46663053637`（run 97）成功：25 smoke tests、2 MiB 下载进度/内容核对、取消不发布半成品、HTTP 404 拒绝及清理、公开 Steam 样本 full depot download/write、IPA packaging 均通过。Main artifact `15495078371` SHA-256 `86adace7c26ca809cf48daf67511a5e8f1f2f3e0851c985685c21651cf998a21`。
- 当前分叉的 8 个主分支提交包括直接下载 continuation race 修复、HTTP 404 fixture/test、workflow 变更以及上下文文档更新；feature branch 已独立带入部分同类变更，但还没有吸收 main 的全部提交。不能只凭两边 CI 各自通过就认为合并后的树通过。
- 已修订 README：此前 README 状态落后，错误地把 VZstd、完整文件组装和 PICS 实现描述为未完成或未验证。新 README 明确区分 main 与 PR feature 状态、单样本验证范围、unsigned IPA 和实机测试缺口。
- 下一步首要工作：建立基于当前 main 的整合分支，采用三方合并方式保留 main 的 direct-download continuation/HTTP 404 改动及 feature 的 PICS parser/UI wiring；重新跑 Release、27+ smoke、direct HTTP probes、PICS probe 和 full UGC probe。合并后 CI 成功才可合并 PR。随后再扩展不同 AppID 的 PICS 映射覆盖，不急于开始下载队列。


### 10.41 基于当前 main 的整合分支 CI 成功（2026-12-02）

- 整合分支：`feat/pics-workshop-depot-integrated`，测试 HEAD `02037ef02f31bd60f4998df702b7aa51c3509854`；基于当时最新 main 创建，当前尚未合并回 main。
- Actions run 105：<https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46722323778>，第三次尝试（attempt 3）于 2026-12-01 19:50:32 UTC 完成，overall success。前两次尝试因 macOS runner 未分配而 cancelled，第三次获得 runner 后完整执行；不能将前两次取消归因于代码错误。
- Job `142933378571` 所有步骤成功：Xcode 26.6 generic iOS arm64 Release build；27 项 smoke tests；本地 HTTP direct-download progress/cancellation/404 integration；Steam live directory；公开 PICS AppInfo；匿名 CM/manifest/depot-key/chunk；unsigned IPA packaging/upload。
- 测试日志明确显示：27 smoke tests passed；PICS AppID 646570 -> workshopdepot=646570；匿名 CM LogonResponse accepted；manifest HTTP 458 bytes 并解析出 1 file/1 chunk；Steam 返回 32-byte depot key（密钥未记录）；chunk decode encoding=vzstd，4678 bytes，Adler32 `7FAA0C8E`；完整 depot download + file assembly + SHA-1 + staged write 成功（files=1）。
- 新 unsigned IPA artifact ID `15531712998`，artifact ZIP 539,829 bytes，SHA-256 `ba525e14a0c61bcd8b860f0c118e1b56956e539026a3e20b2bc07cbcbeaf5240`，创建于 2026-12-01 19:50:25 UTC，到期 2026-12-08 19:50:23 UTC。Artifact 是未签名 IPA，未在真实 iPad 安装/运行。
- 本次 CI 是整合分支验证，不等于 main 已包含 PICS 改动；尚未合并。PR #1 是旧的 diverged feature branch，保留作为历史草稿，不可盲目合并。应为当前整合分支建立新的 PR 指向 main，并在审查后再决定是否合并。
- 测试仍只有一个在线公开样本 AppID 646570 / PublishedFileID 3677098410；不能泛化所有游戏。VZd/VSZd 等尚未支持格式、真实 iPad 实测、国内网络实测仍是缺口。


### 10.42 新整合 PR #2 已建立并确认可合并（2026-12-02）

- 新 Draft PR #2：<https://github.com/SX103057/q7m4v9c2-n8x5p1r6/pull/2>，标题 `Integrate Steam PICS Workshop depot resolution`，base `main`，head `feat/pics-workshop-depot-integrated`。
- PR 创建后 GitHub 首次返回 mergeable=false（计算中）；随后重新读取 PR API，状态为 open/draft，`mergeable=true`、`mergeable_state=clean`。compare 显示整合分支 ahead 4、behind 0，无分叉。
- PR #2 head SHA：`9c4b7a62c5ad19889da959c37b74555cf7bdad35`；base SHA：`d86cbe7c192041e4ed411e3bf51e6da179427cbb`；10 files changed。PR 未合并，保持 draft，等待进一步审查/确认。
- 旧 PR #1 保持未关闭状态，不影响 PR #2；不要误将旧 PR #1 当作当前可合并分支。
- CI run 105 验证的是代码 HEAD `02037ef...`，之后只更新了 README / PROJECT_CONTEXT 文档；因此功能代码与 CI 验证完全一致，PR head 的后续提交不改变已验证的应用代码。

### 10.43 PICS parser key-scope regression tests added; CI pending（2026-12-02）

- 在 `Tests/ManifestParserSmokeTests.swift` 的 AppInfo parser 测试中新增两项边界断言：`common.workshopdepot` 不得被误识别为 `depots.workshopdepot`；`depots.workshopdepot` 若为嵌套对象而非 UInt32 scalar 必须拒绝。
- 代码提交：`9a6a89f61a916eaea4b844cbec5d91ad9aa6bbc9`，分支 `feat/pics-workshop-depot-integrated`。
- Actions run 106：<https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46733318684>，Job ID `142950318275`，已创建并排队；尚无编译/测试结果。
- 新测试通过前不得更新为已验证；run 106 完成后检查完整步骤、日志、artifact。
- PR #2 随分支更新自动包含该提交；仍保持 draft、未合并。

### 10.44 Run 106 retry succeeded; expanded PICS multi-AppID probe queued（2026-12-02）
- Actions run 106（`46733318684`）第 2 次尝试成功，Job `142961293153` 全部步骤成功。27 项 smoke tests、2 MiB direct-download progress、取消后无半成品、HTTP 404 清理、Steam directory、单 AppID PICS、匿名 CM/manifest/depot-key/VZstd/file assembly/SHA-1/staged write，以及 unsigned IPA packaging/upload 均成功。
- Run 106 unsigned IPA artifact：ID `15534939392`，539,829 bytes，SHA-256 `68852eaa021c6f5cdad3d3a2d810a265e97ae13a9aacba76dc73c562bec14796`，expires `2026-12-08T20:31:19Z`。Unsigned only; no physical-device install.
- Strict PICS parser tests were present in the tested branch: `common.workshopdepot` is ignored; nested `depots.workshopdepot` object is rejected; duplicate key, invalid UTF-8, embedded NUL, and token-flood inputs are rejected. The 27-test count includes the AppInfo/PICS fixtures.
- Expanded the non-blocking live PICS diagnostic probe from only AppID 646570 to public app IDs [570, 730, 440, 4000, 646570]. It reports whether each returned workshopdepot equals or differs from the appID, and reports unavailable/denied results without guessing or bypassing access controls. Increased only this diagnostic step timeout to 8 minutes.
- Code commit `0743befcc7b6c110e440042ac530acff9f8f66ea`; workflow timeout commit / branch head `e051ac43f2306e4022717277fa36e54891913f36`. CI run `46739309746` is pending for the final head; immediately preceding run `46739301733` was cancelled by concurrency when the workflow file update arrived. Do not interpret that cancelled attempt as a test failure.
- PR #2 remains open Draft and unmerged. Physical iPad install, real domestic-network test, broader UGC sample coverage, and VZd/VSZd support remain outstanding.

### 10.45 Run 107 multi-AppID PICS probe succeeded; expanded ten-app probe queued（2026-12-02）
- Actions run `46739309746` on code HEAD `e051ac43f2306e4022717277fa36e54891913f36` completed successfully. Xcode 26.6 iOS arm64 Release build succeeded; 27 smoke tests passed; direct-download progress/cancel/HTTP 404 integration checks passed; live Steam directory, PICS, anonymous CM/UGC probes passed; unsigned IPA packaged and uploaded.
- Multi-AppID live PICS query succeeded for five public apps: 570, 730, 440, 4000, 646570. Every response included a nonzero `depots.workshopdepot` equal to the AppID. This is evidence only for these five AppIDs, not a universal Steam rule. No observed sample differs yet.
- Run 107 unsigned IPA artifact ID `15538915412`, 539,828 bytes, SHA-256 `f0a9b98a5cd61ba8b90963fb604708a38d577449257f271a4d90b8cb0a59015e`, expires `2026-12-08T20:41:10Z`. Unsigned; no device installation.
- Extended diagnostic probe to ten AppIDs: [570, 730, 440, 4000, 646570, 252490, 221100, 255710, 294100, 105600]. Code commit `97506ede2ec69399fecbdf66a8100af5e854454c`; waiting for CI run. This is diagnostic only; no access-control bypass or guessed depot IDs.
- PR #2 remains open Draft, unmerged, mergeable clean before the latest probe-only commit. VZd/VSZd support, physical iPad test and domestic-network test remain outstanding.


### 10.46 Run 108 ten-AppID PICS probe and full integration CI succeeded (2026-12-02)

- Actions run `46742813942`: <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46742813942>; job `142984286321`; overall success. Tested code HEAD `97506ede2ec69399fecbdf66a8100af5e854454c`.
- Xcode 26.6 generic iOS arm64 Release build succeeded; 27 parser/protocol/chunk/writer/download smoke tests passed; local HTTP direct-download 2 MiB progress/content verification, cancellation/no-partial-file, and HTTP 404 cleanup checks passed.
- Live Steam content-server directory probe succeeded: appID 570, cellID 0, 7 eligible SteamCache servers, HTTPS mandatory for all.
- Ten-app live PICS AppInfo probe succeeded for all ten IDs: 570, 730, 440, 4000, 646570, 252490, 221100, 255710, 294100, 105600. Each returned a nonzero `depots.workshopdepot` equal to its AppID. This remains a ten-sample observation, not a universal rule; retain runtime PICS resolution and do not hardcode the mapping.
- Full live Workshop UGC sample again succeeded through depot download, chunk decode, file assembly, SHA-1 verification and staged write (`files=1`). This still validates only the known public sample AppID 646570 / PublishedFileID 3677098410, not broad item compatibility.
- Unsigned IPA packaging/upload succeeded. Artifact ID `15538182768`, name `WorkshopDownloader-unsigned-IPA`, 539,838 bytes; artifact ZIP SHA-256 `a3e7e30d33d1dab0864f332e4d799e040dba8d106d3b09a0c3314930d03339f3`; download: <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46742813942/artifacts/15538182768>; expires `2026-12-08T20:55:29Z`. Unsigned; not installed or tested on physical iPad.
- PR #2 remains Draft and unmerged. Physical iPad install/runtime, domestic-network direct-connect testing, broader real UGC item coverage, VZd/VSZd support, and bounded streaming of manifest/chunk HTTP responses remain outstanding.

### 10.47 Bounded streaming HTTP response limits implemented; CI pending (2026-12-02)

- Identified that manifest/chunk byte limits were previously checked only after URLSession.data(for:) had buffered the complete response. This left a memory-exhaustion gap despite the post-download size checks.
- Replaced the content-directory JSON, manifest, chunk, and authenticated retry response reads in SteamContentDirectoryClient with a shared URLSession.bytes(for:) incremental reader. It checks Content-Length for early rejection, enforces the byte cap while consuming unknown-length/chunked responses, checks task cancellation, and cancels the underlying URLSessionDataTask immediately on oversize.
- Limits: Steam content-server directory JSON 2 MiB; manifest 64 MiB; chunk 64 MiB. Both unauthenticated and official-token retry paths use the same bounded reader.
- Added local HTTP fixtures for an oversized Content-Length response and an oversized chunked response without a known total length. Added a CI probe that expects both to be rejected after crossing a 1,024-byte test cap.
- Code commits: acdd6aad4cf842e373d7d0a8c52e73bb713e12d7 (streaming reader/call-site conversion), a8fc922335fd5ba496915a46f30907f8031b9432 (oversize test fixtures/probe), f4a5a4ad40aafa6eb638ca5714501a22b10801f2 (workflow probe), 9559e3eb764808f4d24940f9a3e6ef1678212353 (counter overflow guard), and d2a591bd4d69e15e52400b8c2b847c219e776408 (cancel transfer immediately on size rejection).
- Latest CI run 46745322075 tests head d2a591bd4d69e15e52400b8c2b847c219e776408; as of this note the job is queued and has not validated the changes. Earlier rapid-push attempts were cancelled by workflow concurrency and must not be counted as test failures or passes.
- Remaining memory pressure issue: decoded depot chunks are still accumulated in memory before file assembly; bounded HTTP reads address network-response buffering but do not yet make the full depot pipeline disk-streaming.
### 10.48 Run 116 validates bounded streaming response limits (2026-12-02)

- Actions run 46745322075 / run number 116: <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46745322075>; job 142993328882; completed success. It built tested code head d2a591bd4d69e15e52400b8c2b847c219e776408.
- Xcode 26.6 generic iOS arm64 Release build succeeded; all 27 smoke tests passed; direct-download progress/content, cancellation/no-partial-file, HTTP 404 handling, and bounded-response probes all ran in the successful local HTTP integration step.
- Log explicitly reports: `BOUNDED HTTP response checks succeeded: Content-Length and chunked bodies stopped above 1024 bytes`. This validates both known-length and unknown-length/chunked oversized response rejection.
- Live Steam content-server directory probe, ten-AppID PICS AppInfo probe (all 10 returned workshopdepot equal to AppID), anonymous CM/UGC probe, unsigned IPA packaging and artifact upload all completed successfully. Full live UGC sample remains the single public item AppID 646570 / PublishedFileID 3677098410.
- Unsigned IPA artifact ID 15539989966, 547,936 bytes; ZIP SHA-256 `f3128865dc43adc4d9441e075331e3797c5aac84f2545c091ddea24eb088a5bb`; expires 2026-12-08T21:14:24Z. Download: <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46745322075/artifacts/15539989966>. Not signed or installed on physical iPad.
- Docs-only commits after the tested code updated PROJECT_CONTEXT.md and docs/STEAM_UGC_PROTOCOL.md; latest PR head may therefore be newer than the exact tested code SHA, but the tested implementation SHA is recorded above.
- Remaining: decoded depot chunks still accumulate in memory before assembly; VZd/VSZd delta formats remain unsupported; broader UGC coverage, physical iPad runtime and domestic-network tests remain outstanding.
### 10.49 Disk-backed chunk spool and streaming file assembly implemented; CI pending (2026-12-02)

- Replaced the in-memory `[Data: Data]` collection in `downloadAndSaveDepot` with a private temporary chunk directory. Each decoded chunk is written under its 40-character SHA identifier and released before the next chunk is processed; the temporary directory is removed with `defer` on success, failure or cancellation.
- Added a disk-backed `SteamDepotFileAssembler.write` path. It reads one chunk at a time, validates chunk ID length, regular-file type, decoded length, Adler32, exact contiguous offsets and file bounds, writes bytes through FileHandle, and incrementally computes CommonCrypto SHA-1. It deletes partial staged output on any error.
- Added a transactional `SteamDepotFileWriter.writeAll(files:chunkDirectoryURL:...)` path that stages all outputs and publishes only after every file has passed validation. The previous in-memory dictionary writer remains for unit-test/backward compatibility; the live depot pipeline now calls the disk-backed overload.
- Added a smoke test covering multi-chunk ordering, streamed SHA-1 verification, and rollback/cleanup after invalid final SHA-1. Test suite count is now 28.
- Code commits: f8567cf4b4f8b2c92d17d7f6f4bee6eda34102cc (streaming assembler), bc28b4919333a4988d936772b2593af8368f980b (transactional disk-backed writer), 2d253aa0b4455e6799059ec300b2422575f3321a (chunk spool in live depot path), 48438df153f64c65b329ee17273d9a5609a1f590 and 3eb2c9390c65633f88fb0a77054910406fc5d5e1 (disk writer test and assertion fix), de6d7abacd275583be3d5c1d1a74608665080212 (negative-limit and SHA update checks).
- Latest CI run 46748186575 / run 122 tests code SHA de6d7abacd275583be3d5c1d1a74608665080212; it is queued and has not validated the implementation yet. Rapid-push runs 117-121 were cancelled by concurrency and are not test failures/passes.
- Memory is now bounded to network response buffers plus the current encrypted/decoded chunk and the current file chunk during assembly, subject to existing 64 MiB chunk and 256 MiB file limits. The final file is written directly to disk instead of allocating a full output Data. This has not yet been confirmed by CI or physical-device profiling.

### 10.50 Run 122 validates disk-backed depot pipeline; follow-up hardening queued (2026-12-02)

- Actions run 46748186575 / run number 122: <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46748186575>; job 143003696587; completed success. It tested code SHA `de6d7abacd275583be3d5c1d1a74608665080212`.
- Xcode 26.6 generic iOS arm64 Release build succeeded. All 28 smoke tests passed, including the initial disk-backed writer test. Direct-download progress/cancellation/404 and bounded Content-Length/chunked response tests passed.
- Live Steam directory, ten-AppID PICS probe, anonymous CM authorization, manifest, depot-key, VZstd chunk decode, full one-file depot download, file assembly, SHA-1 and staged write all succeeded. The ten PICS AppIDs all returned workshopdepot equal to AppID; this is a ten-sample observation, not a universal guarantee.
- Unsigned IPA artifact ID `15540914191`, 549,741 bytes; uploaded archive SHA-256 `bdb58e4a2ee33ffda1854ed9348d78747798ec11f5e99d5d4a347338ee0d1fd9`; expires `2026-12-08T21:34:47Z`. Artifact: <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46748186575/artifacts/15540914191>. This artifact predates the follow-up fixes below; unsigned and not installed on a physical iPad.
- Post-run source review found the chunk spool directory's UUID interpolation had been escaped, making the path constant rather than unique. Fixed in commit `5b2b269b08c605176ed13074fb8df52e99e1a2c1`; confirmed current source contains real Swift interpolation. Also made the derived per-file size cap overflow-safe in `34e3d5c679af4011c8fe8675023d9bbcdfbe0792`.
- Added tests for rejecting a symlinked chunk-store entry without modifying its external target, and for cancellation cleanup in the disk-backed writer. Test path interpolation was corrected in `bb2ce3f9f7d59ba387346fab394f12e66450fca2`.
- Latest validation run 126 is `46753330071`, testing head `5b2b269b08c605176ed13074fb8df52e99e1a2c1`; as of this note it is queued. Do not treat the follow-up fixes/tests as CI-validated until run 126 completes.
- PR #2 remains Draft and unmerged. Physical iPad install/runtime, domestic-network direct-connect testing, broader live UGC coverage, VZd/VSZd delta formats, and real-device memory/disk-space profiling remain outstanding.


### 10.51 Run 126 success; aggregate output budget hardening queued (2026-12-02)

- Actions run 46753330071 / run number 126: <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46753330071>; job 143022060875; completed success on code SHA `5b2b269b08c605176ed13074fb8df52e99e1a2c1`.
- Xcode generic iOS arm64 Release build passed; all 28 smoke tests passed, including disk-backed symlink rejection and cancellation cleanup; local HTTP progress/cancel/404/bounded response tests passed.
- Live probes: Steam content directory; PICS AppInfo 10/10 successful (each returned workshopdepot equal to AppID, sample-only); anonymous CM login and manifest request code; manifest parse (one file/one chunk); 32-byte depot key; VZstd decode 4,678 bytes with Adler32 `7FAA0C8E`; full one-file UGC depot download, SHA-1 verification and staged write succeeded.
- Unsigned IPA artifact ID `15545296303`, 550,423 bytes; uploaded archive SHA-256 `eb60c089034be8d7183f66e863342b59968f9ce73d4eb2dff9ae6825df351555`; expires `2026-12-08T21:57:35Z`. Artifact: <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46753330071/artifacts/15545296303>. Unsigned, not installed/tested on a physical iPad.
- Further review found that each file had a 256 MiB cap and unique decoded chunks had a 512 MiB cap, but a manifest with many individually valid files could still request a much larger aggregate output. Added checked aggregate output-size accounting with a default 512 MiB cap, performed before chunk downloads, plus acceptance/rejection smoke tests. Commit `90b7cf2ff8ba66e12c103ddab4fc55045137cb09`.
- Actions run 127 / ID `46755053346` is queued to validate this aggregate output budget change. Do not claim it is validated until it completes.
- PR #2 remains Draft and unmerged. Physical-device install/runtime, domestic-network direct-connect, broader UGC samples, VZd/VSZd delta support and device disk/memory profiling remain open.


### 10.52 Run 127 success — aggregate output budget validated (2026-12-02)

- Actions run 46755053346 / run number 127: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46755053346; job 143028234396; completed success against code SHA `90b7cf2ff8ba66e12c103ddab4fc55045137cb09`.
- Xcode 26.6 generic iOS arm64 Release build succeeded. All 28 smoke tests passed; the aggregate output budget acceptance/rejection assertions run inside the disk-backed writer smoke test. Local HTTP progress/cancel/404/bounded-response checks passed.
- Live Steam checks passed: content-server directory, 10/10 public PICS AppInfo lookups (all returned workshopdepot equal to AppID; this is a finite sample), anonymous CM authorization, manifest request code, manifest fetch/parse, 32-byte depot key, VZstd chunk decode (4,678 bytes; Adler32 `7FAA0C8E`), and full one-file UGC depot download with file assembly, SHA-1 verification and staged write.
- Unsigned IPA artifact ID `15544319030`, 550,612 bytes; uploaded artifact archive SHA-256 `8727ae3af686209e596e75f41612b9ee2f1ebe7eea5c60c8419d8ef574a35a8d`; expires `2026-12-08T22:11:55Z`. Artifact: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46755053346/artifacts/15544319030. It is unsigned and has not been installed/tested on a physical iPad.
- Aggregate regular-file output is now capped at 512 MiB by default, with each file capped at 256 MiB; checked UInt64 accounting rejects an oversized manifest before chunk downloads begin.
- PR #2 remains Draft and unmerged. Physical-device install/runtime, domestic-network direct-connect, wider real UGC coverage, VZd/VSZd delta formats, and device disk/memory profiling remain outstanding.


### 10.53 Bound metadata HTTP response bodies (2026-12-02; CI run 133 pending)

- Review found that the small JSON responses used by Steam's CM directory and GetPublishedFileDetails API were read with `URLSession.data(for:)`, without an explicit response-body cap. The CDN directory/manifest/chunk paths already use incremental bounded reads.
- Generalized `SteamContentDirectoryClient.boundedResponse` so callers can supply their own typed size-limit error.
- Steam CM directory JSON now has a 512 KiB cap; Steam Workshop details JSON has a 2 MiB cap. Both use incremental `URLSession.bytes(for:)` reads, reject oversized Content-Length early, and stop chunked/unknown-length responses as soon as the cap is crossed.
- Extended the local HTTP bounded-response probe to exercise CDN, CM-directory and Workshop-details error types against both Content-Length and chunked oversized fixtures. Added `SteamWorkshopClient.swift` to the smoke-test compile command.
- Code commits are on the integration branch; latest code/workflow commit `fe0cbb9a4c6e110f1af6b85bd33d1ea2b4a58555`. Actions run 133 / ID `46758810053` is queued; do not treat this hardening as CI-validated until the run completes.
- Run 127 remains the latest successful validation of the previous code state. PR #2 remains Draft and unmerged.


### 10.54 Run 133 confirmed; engineering review notes and next action (2026-12-02)

- Run 46758810053 / #133 completed successfully on code SHA `fe0cbb9a4c6e110f1af6b85bd33d1ea2b4a58555`: arm64 Release build, 28 smoke tests, bounded-response tests for CDN/CM/Workshop-details against known-length and chunked responses, live Steam probes and full single-sample UGC flow, unsigned IPA packaging.
- Artifact ID `15548049458`; 550,821 bytes; archive SHA-256 `0e28ae6d861bcbc2a5d0144fa7fff235288d2cdb17a2953f68d5acbf4d76ef50`; expiry 2026-12-08 22:46 UTC. Unsigned, not installed on device.
- Current next security/reliability review target: `DownloadManager`'s direct URLSessionDownloadTask. It currently downloads into the URLSession temporary location and only checks/moves after completion; no configured maximum response size. Add a size cap, progress-callback cancellation path, final temp-file size check, cleanup, and local integration test for both declared and unknown length if feasible. Important limitation: URLSessionDownloadTask buffers to temporary storage; delegate-based cancellation is best-effort and not as precise as the incremental byte-reader used for small API/manifest/chunk response bodies.
- Workflow experience notes for future assistant work: do not assume GitHub API tree/commit calls succeed; verify commit SHA and branch head after each write. Rapid sequential pushes can cancel CI due `cancel-in-progress`; batch changes, then run CI and inspect job steps/logs/artifact. CI pass validates the tested commit SHA only, not later edits, IPA signing, installation, device runtime, or network behavior in the user's location. Keep all claims scoped to the test evidence.
- Avoid repeatedly rebuilding project summaries without code progress. Preferred cycle: inspect source and tests -> identify concrete risk -> implement narrowly -> add fixture/test -> batch commit -> verify CI -> record the exact SHA/run/artifact -> move to the next issue.

### 10.56 Direct URL downloads now stream to a bounded app-owned staging file (2026-12-02; CI pending)

- Replaced the `URLSessionDownloadTask` delegate in `DownloadManager` with a `URLSessionDataTask`/`URLSessionDataDelegate` implementation.
- HTTP response status is validated before accepting the body. A positive `expectedContentLength` above the configured cap is rejected before body delivery.
- Each received Data callback is checked with overflow-safe cumulative byte accounting before it is written to the app-owned staging file. The buffer that would cross the cap is not written, and the task is cancelled.
- Successful responses close and move the staging file into Downloads only after completion. HTTP errors, network errors, cancellation and size-limit errors remove the staging file. The default direct-file limit remains 256 MiB.
- Integration tests now assert that known-length/chunked oversize failures, HTTP 404, and cancellation do not leave hidden staging files. Existing byte-progress/content verification stays in place.
- This bounds the app-owned staging file to the configured cap. It does not promise a hard limit on URLSession's internal networking buffers or the transient Data callback size.
- Must not call this change CI-validated until the new Actions run completes and its exact tested SHA is confirmed.

### 10.57 Run 135 success — direct downloads are now bounded streaming writes (2026-12-02)

- Actions run 46767128152 / #135: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46767128152; job 143070710039; completed success on code SHA `b1b68e88c6d873d1ddbf4b236e67c857d7040001`.
- Xcode generic iOS arm64 Release build succeeded; all 28 smoke tests passed. Local HTTP integration tests passed for full 2 MiB payload byte equality and progress, cancellation/no published partial file, HTTP 404 rejection, and Content-Length + chunked over-limit responses. New assertions confirmed `.workshop-download-*.part` staging files were removed after size-limit, HTTP error, and cancellation.
- Direct downloader uses URLSessionDataTask/URLSessionDataDelegate. It rejects a known Content-Length above the configured 256 MiB default before accepting the response, checks overflow-safe cumulative bytes before each callback buffer is written, writes accepted bytes to a private app-owned staging file, and publishes only on successful completion. This bounds the staging file, not URLSession's internal networking buffers or an individual Data callback.
- Live content-server directory, ten-AppID PICS AppInfo probe (10/10; each same-as-appID in this finite sample), and anonymous CM manifest authorization succeeded. The live diagnostic fetched/parsed a manifest and decoded the 4,678-byte VZstd chunk (Adler32 `7FAA0C8E`). However, the subsequent independent full-depot download probe ended with HTTP 502 from Steam content servers. That probe is non-blocking; do not report full UGC as passing for Run 135. Run 134's separate full sample had succeeded, so this may be transient but requires another observation.
- Unsigned IPA artifact ID `15550789272`, 553,905 bytes; uploaded archive SHA-256 `ba6ee2dba0ec5bc923f8ac04d176bc9723973ee9385e5f5fd8c007481b2207fb`; expires `2026-12-08T23:12:23Z`. Artifact: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46767128152/artifacts/15550789272. Unsigned and not installed on a physical iPad.
- Follow-up: repeat the live UGC probe once without code changes to distinguish a transient 502 from a repeatable failure. Do not add blind CDN retries without observing candidate-level status and keeping retry count/time bounded.

### 10.58 Run 135 second attempt confirms transient Steam HTTP 502; exact-limit coverage added (2026-12-03)

- Re-ran job 143072734285 (attempt 2) of Actions run 46767128152 without changing source code. It completed success on the same tested code SHA b1b68e88c6d873d1ddbf4b236e67c857d7040001.
- Direct-download tests again passed: 2 MiB payload equality/progress, cancellation cleanup, HTTP 404 cleanup, known-length and chunked over-limit rejection, staging cleanup.
- Live Steam full UGC sample succeeded on attempt 2: manifest fetched/parsed, 4,678-byte VZstd chunk decoded with Adler32 7FAA0C8E, and full depot file assembly/SHA-1/staged write completed (files=1). The HTTP 502 from attempt 1 did not reproduce on the unchanged code revision; classify it as a transient server/CDN response observation, not a code regression.
- Attempt-2 IPA artifact ID 15552610142, 553,905 bytes, archive SHA-256 feef54836739ccdef635c011b2338d70f4b0ad6b754a3857fba0047d4545689d; expires 2026-12-08T23:26:47Z. Same code SHA; unsigned and not installed.
- New test refinement: exercise inclusive byte boundary. Exactly 1,024 bytes should succeed for both Content-Length and chunked responses; 1,025 bytes should fail for both. The tests also assert staging-file cleanup. This refinement awaits its own CI.

### 10.59 Exact-size boundary test fixture correction and VZd/VSZd scope review (2026-12-03; Run 137 pending)

- Exact-size test commit `efcd6da596d85f8568f7340e867a23b02cdc90a2` introduced 1,024-byte success and 1,025-byte rejection fixtures for known Content-Length and chunked bodies. Review caught that the old `/oversized-known.bin` and `/oversized-chunked.bin` fixtures were also used by `runBoundedResponseProbe`; they were restored in commit `de10acf2bb8377c95b59432b6e7c8e723dbe4cf9` before the corrected CI run. Run 136 (older fixture state) was cancelled by `cancel-in-progress`; it is not a pass/fail result. Run 137 is validating the corrected branch head.
- Important test-workflow lesson: before renaming or replacing local HTTP fixture routes, search every consumer in the smoke-test executable and workflow; fixture reuse is shared test infrastructure.
- Format research: VZd/VSZd are delta-patch stream formats, not additional ordinary full chunk encodings. Public MIT reference implementation separates normal chunk decode (VZa/VSZa/ZIP/raw) from delta patch reconstruction; delta reconstruction requires an authorized source manifest/chunk, target manifest, patch metadata (`ContentDeltaChunks`/patch method), and source bytes. Method 1 is decompressed XOR; method 2 uses preset-dictionary decompression (VZd=LZMA, VSZd=Zstd). The Steam content patch retrieval flow is separate from ordinary `/chunk/{sha}` downloads.
- Product scope consequence: fresh downloads of one selected Workshop manifest do not need VZd/VSZd patch reconstruction. Treat delta patches as a later bandwidth optimization/update feature, only after the app persists source manifests/chunks and correctly queries/validates Steam patch metadata. Do not add bare VZd/VSZd to the normal chunk decoder without source-chunk context.


### 10.60 Steam Workshop public search API review (2026-12-03; research only)
- Official Steamworks docs for `IPublishedFileService/QueryFiles` list a required `key` parameter and describe it as a Steamworks Web API user authentication key. This is not an anonymous no-key search route. Do not embed a personal/user API key in the iOS app, and do not claim this endpoint meets the current no-login product requirement. The docs also require query parameters such as appID, query type, file type and tag filters. Source: https://partner.steamgames.com/doc/webapi/iPublishedFileService
- The separate `ISteamPublishedItemSearch` methods (RankedByPublicationOrder / RankedByTrend / RankedByVote / ResultSetSummary) explicitly require a publisher authentication key and state that the API must be called from a secure server, never directly from clients. This is not suitable for a direct-from-iOS implementation without an authorized backend. Source: https://partner.steamgames.com/doc/webapi/isteampublisheditemsearch
- By contrast, `ISteamRemoteStorage/GetPublishedFileDetails` documents only a count and known published-file IDs; it supports metadata lookup once an item ID is already known, not free-text discovery. Source: https://partner.steamgames.com/doc/webapi/ISteamRemoteStorage
- Conclusion for v1: keep manual AppID + PublishedFileID entry and known-ID metadata lookup. Do not implement an undocumented private endpoint or scrape HTML as though it were a stable supported API. A Steam Community browser link can be evaluated later as a user-assisted discovery path, but no such integration has been validated yet.
- Search support remains a product limitation, not a blocker for the existing download pipeline. Revisit only if a documented anonymous route or a legitimate backend authorization model becomes available.

### 10.61 Run 137 success — exact direct-download boundary validated (2026-12-03)

- Actions run `46982678803` / Run 137: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46982678803. Job `143827827273` completed success against application/test code SHA `de10acf2bb8377c95b59432b6e7c8e723dbe4cf9`.
- Xcode 26.6 generic iOS arm64 Release build succeeded. All 28 smoke tests passed.
- Local HTTP direct-download integration succeeded: 2 MiB payload/progress; cancellation cleanup; HTTP 404 cleanup; exact inclusive size boundary (1,024 bytes accepted and 1,025 bytes rejected) for both Content-Length and chunked framing. The existing CDN/CM/Workshop metadata-response limit probes also passed for known-length and chunked over-limit fixtures.
- Live Steam directory probe succeeded: AppID 570, cellID 0, 9 eligible SteamCache endpoints, all requiring HTTPS.
- Public PICS AppInfo probe succeeded for all ten IDs: 570, 730, 440, 4000, 646570, 252490, 221100, 255710, 294100, 105600. Every response contained a nonzero `depots.workshopdepot` equal to its AppID. This is a ten-sample observation, not a universal rule; runtime AppInfo parsing remains required.
- Anonymous Steam CM logon and `GetManifestRequestCode` succeeded (`granted=true`) for the known public Workshop sample AppID 646570 / PublishedFileID 3677098410. Manifest HTTP fetch returned 458 bytes and parsed as one file / one unique chunk. Steam authorized a 32-byte depot decryption key (key value was not logged); VZstd decoding produced 4,678 bytes and manifest Adler32 `7FAA0C8E`; complete depot download, file assembly, SHA-1 verification and staged write succeeded (`files=1`).
- Unsigned IPA artifact ID `15660043913`, size 553,905 bytes; archive SHA-256 `60c6e1b5273f689aa14ac13cb0d3b9d886bbe006cdfe37c8f96d714b62b52537`; expires `2026-12-09T22:20:12Z`. Artifact URL: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46982678803/artifacts/15660043913. Unsigned only; not installed or tested on a physical iPad.
- Docs-only follow-up commits recorded API research after the tested code SHA. The feature branch remains PR #2, open Draft and unmerged. The above run validates code SHA `de10acf2...`, not any later application-code edits.
- Next narrow improvement: localize `DirectDownloadError.sizeLimitExceeded` from English to Chinese, add a smoke assertion for the localized message, and update the app's help/settings copy to state the 256 MiB ordinary direct-download limit. Keep this as one code/test commit and rerun CI.

### 10.62 Direct-download size-limit error localized; Run 138 pending (2026-12-03)

- Code commit `c75eb2f20439aee5053f2ef8300d79ee9bcaaabe` updates `DirectDownloadError.sizeLimitExceeded` to a Chinese message that includes the configured byte limit, adds an exact smoke assertion for that message, and exposes the ordinary direct-download cap as 256 MiB in the Settings screen.
- GitHub Actions Run 138 / ID `46984301090` was created for this code commit and is currently in progress. Do not call the localization or UI copy CI-validated until the exact run completes successfully.
- This change does not alter the 256 MiB default, the HTTP streaming / staging logic, or the separate SteamPipe UGC per-chunk / per-file / aggregate limits.
- After Run 138 completes: inspect all steps/logs/artifact and record the exact tested SHA. If successful, continue with persistent download history and queue design; keep Steam public keyword search deferred because official API docs require authentication keys (see section 10.60).

### 10.63 Run 138 validates localized direct-download size feedback (2026-12-03)

- Actions run `46984301090` / Run 138: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46984301090; job `143833676160`; completed success on code SHA `c75eb2f20439aee5053f2ef8300d79ee9bcaaabe`.
- Xcode 26.6 generic iOS arm64 Release build succeeded; all 28 smoke tests passed, including the exact Chinese `DirectDownloadError.sizeLimitExceeded` message assertion.
- Local HTTP tests passed: 2 MiB payload/progress; cancellation cleanup; HTTP 404; exact 1,024-byte acceptance / 1,025-byte rejection for Content-Length and chunked; bounded CDN/CM/Workshop metadata responses.
- Live PICS AppInfo probe again succeeded for 10/10 requested public AppIDs. Anonymous CM + one known public Workshop full-depot pipeline also succeeded: manifest fetch/parse, authorized depot key, VZstd chunk decode, file assembly, SHA-1 and staged write. These online full-download results still cover one known public item only.
- Unsigned IPA artifact ID `15661587376`, 553,342 bytes; archive SHA-256 `e9d8e8641dbf5e39ab842fc7511585c14450381eedf6c27521b135f0b152fab3`; expires `2026-12-09T22:24:35Z`. Artifact URL: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46984301090/artifacts/15661587376. Unsigned and not installed on a physical iPad.
- Latest verified application code SHA is `c75eb2f...`; the following work on persistent download history has not yet been implemented or CI-validated.
- Next feature scope: persist completed download metadata and safe relative paths in Application Support, restore the Downloads list after relaunch, and add bounded JSON-store tests. Do not persist absolute sandbox paths or pretend this is a resumable transfer queue; resume/pause is a separate future feature.

### 10.64 Reference-project study: Cat Station and WorkshopAndroidDownloader (2026-12-03)

- User clarification: these projects are learning/reference sources, not a requirement to force a Cat Station integration. Do not implement a third-party route merely because its source code exists. Verify the service contract, permission, stability and actual need first.
- `MiaoNest/maozhan-local-updates` is a public repository described as the Cat Station local-app update list. GitHub repository metadata currently reports no declared license. Its `main` branch contains update metadata, STS2 version/date information, hot IDs and author data; it is not itself a general-purpose mod file server.
- Its `scripts/update_authors.py` references a Workshop catalog URL at `workshop.apricityx.top/api/workshop/mods` for AppID 2868840; its descriptor refresher references `stsmod.com/api/downloads/browser/descriptor` as a fallback. These are observations from project scripts, not a complete documented public API contract. Do not assume anonymous access, long-term stability or permission for bulk use without more verification.
- The `descriptors` branch snapshot was generated at `2026-12-02T14:24:46Z` and contained 59 entries for AppID 2868840. All 59 had per-item `requestCode`; the latest `expiresAt` in that snapshot was `2026-12-02T14:35:10Z`; none of the 59 had a depot key or endpoint list in that snapshot. These request codes were already expired at the time of review. Never embed or reuse snapshot request codes as durable URLs.
- The main-branch historical descriptor format has included depot-key fields and CDN endpoints. The refresher workflow uses Steam refresh-token/shared-secret repository secrets to create new descriptors. Do not copy secrets, tokens, depot keys, or credential workflows into this iOS client; do not store any such values in download history or logs. Prefer runtime Steam-authorized flows already implemented in this project.
- `Apricityx/WorkshopAndroidDownloader` declares Apache-2.0. Its repository structure is useful for learning separation between catalog/browse/detail, Steam protocol, download engine, download center, and library/finalization. Its Steam browse flow reads `/workshop/browse/` HTML/SSR page data and parses both legacy markup and SSR data; that is a web-page integration, not a documented stable Web API. Its detail enrichment uses `GetPublishedFileDetails` for known IDs.
- The Android reference's JSON-backed download center persists queued/running/paused/success/failed task state, while the current iOS change persists completed history only. This is an architectural reference, not copied Kotlin code. Current iOS download pause/resume and task-queue persistence remain separate future work.
- No code has been copied from either reference repository in this research pass. `THIRD_PARTY_NOTICES.md` remains accurate: WorkshopAndroidDownloader is an Apache-2.0 research reference only. Do not copy code from MiaoNest/maozhan-local-updates without a license grant/confirmed license.
- Integration decision: keep `SupplyStationClient` as an explicit not-configured adapter until the actual Cat Station source the user wants is identified and its endpoint/response/access rules are verified. A unified history model is prepared to label `.supplyStation` entries as 猫站, but no Cat Station network download is claimed to work.

### 10.65 Multi-source completed-download history implementation; Run 139 queued (2026-12-03)

- Code commit `19d6d3900c434adcf63f1be3255c404487f46ae0` adds `Core/Downloads/DownloadHistoryStore.swift`, registers it in Xcode and the smoke-test compiler, connects both Steam direct-file and SteamPipe success paths to the store, and replaces the Downloads placeholder with a persistent completed-history list.
- The history schema is source-neutral: `WorkshopSourceKind` plus source item ID/title, optional game/author/version and Steam identifiers, download method, Documents-relative file paths, aggregate bytes and completion time. `.supplyStation` is displayed as 猫站 for future entries; the adapter itself is still not configured.
- Storage is bounded JSON in Application Support (default 100 entries / 1 MiB, hard-capped by initializer limits). Only files inside the app Documents tree are accepted; history stores safe relative paths, never absolute sandbox paths or download URLs/tokens. Path traversal, empty components, backslashes and files outside Documents are rejected. Deleting a history row deletes only the history record, not the actual downloaded files.
- New smoke test `testDownloadHistoryStore` covers Steam multi-file and Cat Station-source round trips, app relaunch/reload, chronological ordering, aggregate byte count, relative-path-only persistence, outside-Documents rejection, history retention limit, record removal and corrupt JSON rejection. Total smoke-test count is now 29.
- Actions Run 139 / ID `46988580819` completed successfully for exact code SHA `19d6d3900c434adcf63f1be3255c404487f46ae0`; job `143848990329`. Xcode 26.6 generic iOS arm64 Release build succeeded; all 29 smoke tests passed, including `testDownloadHistoryStore`; direct-download progress/cancellation/HTTP status/size-boundary checks and bounded HTTP response checks succeeded. The live ten-AppID PICS probe succeeded (all ten returned `workshopdepot` equal to AppID; finite sample only), and the known public UGC sample AppID 646570 / PublishedFileID 3677098410 completed manifest, VZstd chunk decoding, file assembly, SHA-1 validation and staged write. Unsigned IPA artifact ID `15663152875`, 587,412 bytes, SHA-256 `b6ec6c457e22f26a5c4175476c2ec9acbbc3870ec2feb6de335111f73ede52c0`, expires `2026-12-09T22:54:48Z`. It is unsigned and not installed on a physical iPad.


### 10.66 Run 139 completed-download history CI validation (2026-12-03)

- Actions Run 139: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46988580819; job `143848990329`; tested application code SHA `19d6d3900c434adcf63f1be3255c404487f46ae0`; completed success.
- Xcode 26.6 generic iOS arm64 Release build succeeded. All 29 smoke tests passed, including `testDownloadHistoryStore`. The test covers Steam multi-file and Cat Station-source round trips, store recreation/reload, chronological ordering, aggregate size, relative-path-only serialization (no absolute Documents path or URL), outside-Documents rejection, retention cap, history-record removal, path traversal checks and corrupt JSON rejection.
- Existing direct-download local HTTP integration checks passed; the live PICS AppInfo diagnostic returned successful responses for all ten requested public AppIDs (570, 730, 440, 4000, 646570, 252490, 221100, 255710, 294100, 105600), each with `workshopdepot` equal to its AppID. This is a ten-sample observation, not a universal guarantee.
- The one known public UGC sample (AppID 646570 / PublishedFileID 3677098410) again passed: anonymous CM, manifest retrieval/parse, VZstd chunk decode (4,678 bytes; Adler32 `7FAA0C8E`), file assembly, SHA-1 validation and staged write. This remains one-item online end-to-end coverage.
- Unsigned IPA artifact ID `15663152875`, 587,412 bytes, SHA-256 `b6ec6c457e22f26a5c4175476c2ec9acbbc3870ec2feb6de335111f73ede52c0`, expiry `2026-12-09T22:54:48Z`. Artifact URL: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46988580819/artifacts/15663152875. No signing, physical installation or target-network validation has occurred.
- PR #2 remains open, Draft and unmerged. The current branch head after docs-only updates may differ from the tested application code SHA; the exact validated implementation SHA is `19d6d390...`.
- Next engineering target: keep completed history separate from active transfer state. Design a persistent task ledger for queued/running/failed/cancelled tasks, mark tasks left `running` as interrupted on relaunch, and expose retry as a fresh attempt initially. Do not label a transfer as resumable until direct-download HTTP Range/ETag behavior and SteamPipe manifest/chunk checkpoint semantics are implemented and tested. Pause/resume is not equivalent between the two download methods.


### 10.67 Download-history file sharing and path revalidation (2026-12-03; Run 142 succeeded)

- Added `DownloadHistoryStore.existingFileURL(for:documentsDirectory:fileManager:)`. It validates relative-path syntax, resolves symlinks, checks the target remains beneath the resolved Documents root, and returns only existing regular files. Missing files, directories and symlinks escaping Documents return nil.
- The Downloads history rows show SwiftUI `ShareLink` only after this resolver returns a valid file URL. A moved/deleted file is displayed as unavailable; persisted strings are not blindly converted into shareable URLs.
- Smoke coverage in `testDownloadHistoryStore` verifies in-container resolution, external-symlink rejection and missing-file handling.
- Code commits: `cf4c6333195c5d3a9c9c30d2cfaff811c497e5e1` (resolver), `738cda0d14b554c0c99030fcebda8b6c8f0ac413` (regression tests), `c0a514d4ffdcc9fc8017c911d3212dae60ed231e` (ShareLink UI).
- Actions Run 142 / ID `46990193597` completed successfully for exact application code SHA `c0a514d4ffdcc9fc8017c911d3212dae60ed231e`; all 29 smoke tests, iOS arm64 Release build, local HTTP probes, Steam diagnostic probes, one public UGC sample and unsigned IPA packaging/upload passed. Full results and artifact are recorded in section 10.68.
- CI does not validate behavior of the system share sheet or the app's sandbox on a real iPad. Device verification remains outstanding.

### 10.68 Run 142 validates safe download-history file sharing (2026-12-03)

- Actions Run 142 / ID `46990193597`: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46990193597; job `143854793706`; exact application code SHA `c0a514d4ffdcc9fc8017c911d3212dae60ed231e`; completed success.
- Xcode 26.6 generic iOS arm64 Release build succeeded. All 29 smoke tests passed; `testDownloadHistoryStore` now also checks that normal in-container files resolve, symlinks escaping Documents are rejected, and missing files are unavailable. The UI's SwiftUI ShareLink compiles successfully.
- Local HTTP integration passed: 2 MiB payload/progress, cancellation and no partial file, HTTP 404 cleanup, exact 1,024-byte acceptance / 1,025-byte rejection for both Content-Length and chunked bodies, and bounded CDN/CM/Workshop response checks.
- Live Steam content-server directory probe succeeded. PICS AppInfo succeeded for all ten requested public AppIDs (570, 730, 440, 4000, 646570, 252490, 221100, 255710, 294100, 105600); each returned a nonzero `workshopdepot` equal to its AppID. This remains a ten-sample observation only.
- The one public UGC sample AppID 646570 / PublishedFileID 3677098410 completed anonymous CM authorization, manifest retrieval/parse, VZstd chunk decode, file assembly, SHA-1 verification and staged write. This remains one-item end-to-end coverage.
- Unsigned IPA artifact ID `15665465176`, 593,176 bytes, uploaded ZIP SHA-256 `f15f4f0ed234aff525844ea5c4659f0e1a4683c02f4e258cedcecfae3b93332b`; expires `2026-12-09T23:00:10Z`. Artifact URL: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46990193597/artifacts/15665465176. Unsigned; not installed on a physical iPad.
- PR #2 remains open, Draft and unmerged. The latest docs-only branch head is newer than the tested application code SHA; Run 142 validates exactly `c0a514d4...`.
- Remaining verification: sign with the user's own legitimate certificate, install on a physical iPad, test history restoration after app relaunch, open the system share sheet for an existing file, then move/delete the file and confirm the row is marked unavailable. Also test on the intended network; none of these device/network checks are covered by CI.

### 10.69 Persistent download task-state ledger validated (2026-12-03; Run 143)

- Code commit `607e5f9f9ec0cc862d237ba818b34432e187ef38` adds `Core/Downloads/DownloadTaskStore.swift`, registers it in the Xcode project and CI smoke-test compiler, and integrates task-state writes into the current direct-file and SteamPipe download flows.
- The separate task ledger records source, source item ID, title, AppID/PublishedFileID where applicable, download method, status, attempt count, timestamps and a sanitized error summary. It does not store direct URLs, file URLs, request codes, CDN tokens or depot keys.
- Supported states: queued, running, completed, failed, cancelled and interrupted. State transitions are validated; failed/cancelled/interrupted can transition to queued for a new attempt and increment the attempt counter. Completed tasks cannot restart via an invalid transition.
- On app restoration, queued/running tasks are marked interrupted with an explanation that the next attempt starts from the beginning. This app version does not replay queued work, schedule background tasks or resume partial transfers.
- Retention is bounded (default 100 records / 1 MiB, hard caps 500 / 4 MiB). The store does not evict queued/running tasks; it prunes terminal records first and reports capacity reached if all retained entries are live.
- The Downloads screen displays non-completed task statuses separately from completed file history. The current UI remains single-active-download; this is a persistent state ledger, not yet a multi-item FIFO executor. A new user-visible retry action has since been added in code commit `773aa53771a4618604f5c28b02e78dec71c98c78`; see section 10.70 for its pending CI result.
- Smoke test `testDownloadTaskStore` covers persistence/reload, status transitions, relaunch interruption, retry attempt count, cancelled/completed transitions, completed-state transition rejection, URL/token redaction, active-task retention and invalid Steam IDs. Total smoke count: 30.
- Actions Run 143 / ID `46991541744`: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46991541744; job `143859563380`; tested code SHA `607e5f9f9ec0cc862d237ba818b34432e187ef38`; completed success. Xcode 26.6 generic iOS arm64 Release, all 30 smoke tests, local HTTP integration, live Steam directory/PICS/anonymous CM sample and unsigned IPA packaging/upload succeeded.
- Run 143 unsigned IPA artifact ID `15665302515`, 621,240 bytes, uploaded ZIP SHA-256 `d9fdd6e6e68dd089f844d93939c0c5ab7841a5722c0e4d11423ac6b6a9b67a0e`, expires `2026-12-09T23:08:04Z`. Artifact URL: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46991541744/artifacts/15665302515. Unsigned; not installed on a physical iPad.
- The PICS ten-AppID sample and one public UGC sample remain finite diagnostic coverage; they do not establish universal Workshop compatibility.
- Next: add a user-visible retry action for failed/cancelled/interrupted Steam tasks using saved AppID + PublishedFileID and a fresh details lookup. Then separately design a real FIFO task executor. Do not claim pause/resume or byte-range/SteamPipe checkpoint continuation until implemented and tested.


### 10.70 User-visible retry for interrupted Steam tasks added; Run 144 pending (2026-12-03)

- Code commit `773aa53771a4618604f5c28b02e78dec71c98c78` adds a `从头重试` action to failed, cancelled and interrupted Steam task rows.
- Retrying uses the saved AppID and PublishedFileID to fetch fresh `GetPublishedFileDetails` metadata. It then reuses the recorded method (ordinary `file_url` direct download or SteamPipe UGC), but reuses no previous URL, manifest request code, CDN token or depot key.
- The existing task transitions back to queued then running, increments its attempt count, and ends completed/cancelled/failed. A metadata lookup or method-availability failure is recorded as failed. The actual download code accepts an existing task ID so retry does not create a duplicate task row.
- Retry is a full attempt from the beginning, not resume. It is limited to Steam direct-file/SteamPipe tasks; other source methods are not offered the button. The user interface still allows only one active transfer at a time.
- Actions Run 144 / ID `46992007387`: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46992007387; job `143861233239`; tested code SHA `773aa53771a4618604f5c28b02e78dec71c98c78`; completed success. Xcode 26.6 generic iOS arm64 Release, all 30 smoke tests, local HTTP integration, live Steam directory/PICS/anonymous CM sample and unsigned IPA packaging/upload passed.
- Run 144 artifact ID `15666165473`, 631,002 bytes; uploaded ZIP SHA-256 `851b80b20ccbad99fa8ee73bd9c2e14219315ee3d7942369fa0d7753c6ecccf2`, expires `2026-12-09T23:12:49Z`. Unsigned and not installed on a physical iPad.
- The retry lookup currently uses the same cancellable task object but has no dedicated lookup progress display; the task can be cancelled during an active transfer using the existing download control, while the brief detail re-query phase is not separately surfaced as a progress stage.


### 10.71 Run 144 validates fresh-details Steam retry (2026-12-03)

- Actions Run 144 / ID `46992007387`, job `143861233239`, tested code SHA `773aa53771a4618604f5c28b02e78dec71c98c78`; overall success.
- Xcode 26.6 generic iOS arm64 Release build succeeded; all 30 smoke tests passed. Existing local HTTP integration (payload/progress, cancellation cleanup, HTTP 404, exact size boundaries and bounded responses), live Steam directory, ten-AppID PICS, anonymous CM/UGC and one-item full depot flow also succeeded.
- The added UI retry button compiles: failed/cancelled/interrupted Steam tasks re-query `GetPublishedFileDetails` using the saved AppID and PublishedFileID, then re-run the originally recorded direct-file or SteamPipe method using the same task row. Old URLs/request codes/tokens/keys are not persisted or reused.
- Unsigned IPA artifact `15666165473`, 631,002 bytes, SHA-256 `851b80b20ccbad99fa8ee73bd9c2e14219315ee3d7942369fa0d7753c6ecccf2`; expires `2026-12-09T23:12:49Z`. No signing or physical device test.
- Run 144 does not validate actual tap/retry behavior on a physical iPad; it validates compilation plus the existing task-store tests and integration suite. The UI retry path itself has not been exercised against a real failed task/device scenario.
- Next architecture step: convert download entry points to enqueue FIFO tasks; add an explicit nextQueued task selection in the persistent store, one MainActor worker, and tests that prove creation-order execution, no parallel transfers, cancellation stops the active task but preserves later queued items, and relaunch converts pending queued/running tasks to interrupted rather than unexpectedly auto-starting.


### 10.72 FIFO download executor initial implementation and CI correction history (2026-12-03)

- Initial code commit `71585b3d120db26613167e25849f2c1e6db89c3f` introduced persistent FIFO selection via `DownloadTaskStore.nextQueuedTask()`; its initial `createdAt` ordering was later replaced by the monotonic `queueOrder` in section 10.74.
- The Downloads UI can now enqueue another queried Steam item while a transfer is active; the lookup button is no longer blocked by a download. The item action changes to “加入下载队列” while another transfer is running.
- One MainActor queue worker drains queued tasks sequentially. It re-fetches current Steam details for each item, then dispatches by the recorded method (direct `file_url` or SteamPipe UGC). Task URLs/request codes/tokens/keys are not persisted.
- The queue worker and the active item transfer are separate Tasks. The cancel button cancels only the active transfer Task; the worker remains alive and continues with later queued items. A failure in one item is recorded, then the worker continues to the next queued item.
- Retry now returns a failed/cancelled/interrupted item to queued and starts or joins the same FIFO worker; it no longer launches a separate parallel retry execution path.
- Added FIFO unit assertions: the oldest queued record is selected first, and after it transitions to running the next-oldest queued record is selected. The existing smoke count remains 30.
- Run 145 / ID `46993978745` was cancelled by workflow concurrency after a test assertion correction; it was not a code failure. Run 146 / ID `46994039388` failed at Xcode compile because a ContentView struct closing brace was missing; tests were skipped. Commit `1a2f457d032273db26b404549b8c4e1635190ec8` fixed the brace and passed in Run 147.
- Scope: one active transfer, sequential queue execution only. On relaunch, queued/running tasks still become interrupted and are not auto-resumed. No pause/resume or byte-range/SteamPipe chunk checkpoint support.
- Run 149 later validated queue tail ordering and the cancellation-preserves-next-task store behavior; see section 10.74. Remaining hardening: backward-compatible task JSON migration and stopping the worker if persistence fails.


### 10.73 Run 147 validates the initial FIFO queue executor (2026-12-03)

- Actions Run 147 / ID `46994227977`; job `143869128046`; tested code SHA `1a2f457d032273db26b404549b8c4e1635190ec8`; completed success.
- Xcode 26.6 generic iOS arm64 Release build succeeded. All 30 smoke tests passed, including FIFO selection: oldest queued task is selected first; after it transitions to running, the next queued item becomes next.
- Local HTTP integration passed: 2 MiB direct-download payload/progress, cancellation cleanup, HTTP 404 cleanup, exact 1,024/1,025-byte size-boundary tests for Content-Length and chunked responses, and bounded CDN/CM/Workshop response limits.
- Live Steam directory probe, ten-AppID PICS AppInfo probe and one known public UGC sample all succeeded. The public UGC sample still validates one item only; the ten AppID mapping results remain a finite diagnostic sample.
- Run 147 unsigned IPA artifact ID `15665828147`, 630,754 bytes, uploaded ZIP SHA-256 `50c8921d2136624c39872737b1b8a1f372d9bbad1bf3df8f04bbdc933463c93c`, expires `2026-12-09T23:26:22Z`. Artifact URL: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46994227977/artifacts/15665828147. Unsigned; not installed on a physical iPad.
- Implemented FIFO semantics: one MainActor worker, one active transfer Task, new items can be queried/enqueued during an active transfer, cancel affects only the active transfer and the worker continues with later queued tasks, retry re-enters the same queue and re-fetches current Steam details. The app remains a single-transfer-at-a-time queue, not concurrent downloading.
- Remaining review: define requeue ordering explicitly (a retried older task currently retains its original createdAt when FIFO selection sorts by createdAt), and ensure task-store write failures cannot cause a queued task to be selected repeatedly. Add tests for retries returning to the queue tail and storage/state-transition failure handling before calling the executor fully hardened.
- Physical iPad UI testing is still outstanding: enqueue multiple different IDs while one transfer runs, observe order, cancel active item while later tasks continue, relaunch with queued tasks and confirm they appear interrupted rather than auto-starting. No pause/resume or byte-range/SteamPipe checkpoint continuation.


### 10.74 Run 149 validates monotonic FIFO queue ordering (2026-12-03)
- Code SHA `4fd9cc76cb93b0833e7fd34881fd02a2337f0480`; Actions Run 149 / ID `46994982155`; job `143871986860`; completed success.
- `DownloadTaskRecord` now carries a monotonically increasing `queueOrder`. New entries receive the next sequence; retrying failed/cancelled/interrupted tasks receives a fresh sequence and therefore joins the queue tail. `nextQueuedTask()` orders by this sequence rather than creation timestamp precision.
- Added tests proving a retry of an older task stays behind items already waiting, and cancelling the active task leaves the next queued item selectable.
- Xcode 26.6 generic iOS arm64 Release build succeeded; all 30 smoke tests passed. Local HTTP integration and live Steam directory/PICS/anonymous CM/public UGC probes all succeeded.
- Unsigned IPA artifact ID `15665119339`, 631,836 bytes, uploaded ZIP SHA-256 `a440e2d9446f0babafbac73f2fe1bb5566737a72438b7c0b0b95a5448b563971`; expires `2026-12-09T23:31:01Z`. URL: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46994982155/artifacts/15665119339. Unsigned; not installed on a physical iPad.
- Run 149 validates exact code SHA `4fd9cc76...`. The subsequent compatibility/storage-failure hardening below is not covered by Run 149.

### 10.75 Legacy task migration and queue persistence-failure stop added; later validated in Run 152 (2026-12-03)

- Code commit `74b96cf79ff8b81c06ba22ee4f4410da7bdebbb4` adds backward decoding when older task JSON lacks `queueOrder` (decodes as zero), migrates all such legacy records to a stable sequence sorted by `createdAt` and UUID, then atomically writes the normalized file.
- Added a regression fixture matching the prior task JSON shape without `queueOrder`; it asserts the old task loads with a valid queue sequence and the on-disk JSON is rewritten with the new field.
- The FIFO worker now stops after a transfer if `taskStoreError` is non-nil. This prevents repeated selection of a task that remains queued because the transition to running could not be persisted.
- Actions Run 150 / ID `46995461078` for SHA `74b96cf79ff8b81c06ba22ee4f4410da7bdebbb4` was cancelled by workflow concurrency before its job was assigned; it is not a code failure and produced no test result. Commit `f2d639dfe19bc226578916298dc6377e72d278db` then added validation before writing migrated records and a regression asserting invalid legacy files remain byte-for-byte unchanged. These final migration changes were compiled and tested successfully in Run 152; see section 10.77.

### 10.76 Migration write safety refinement; Run 151 failed and Run 152 pending (2026-12-03)

- Commit `f2d639dfe19bc226578916298dc6377e72d278db` validates every normalized legacy task record before writing the migration. A legacy entry whose source item identifier contains a URL or otherwise violates the current record rules is rejected without changing the original JSON file.
- Its regression supplies an old-format task JSON with a URL-valued `sourceItemID`, expects `invalidRecord`, and asserts that the original bytes remain unchanged.
- Actions Run 151 / ID `46995906395` tested the migration code but failed during iOS arm64 Release compilation because the local task array was declared `let` and later mutated. No smoke tests or IPA packaging ran on that attempt.
- Fix commit `63f5b68b8253bf448df02f4340f82aec8e6d3c00` changes the local array to `var` and makes the invalid-legacy-file assertion perform throwing I/O before the `precondition` autoclosure.
- Run 152 / ID `46997056856` then completed successfully for that exact code SHA. See section 10.77 for the full validation and artifact.



### 10.77 Run 152 validates legacy task migration and queue-state hardening (2026-12-03)

- Actions Run 152: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46997056856 ; job `143879210687`; exact tested application-code SHA `63f5b68b8253bf448df02f4340f82aec8e6d3c00`; completed **success**.
- Xcode 26.6 generic iOS arm64 Release build succeeded. All 30 smoke tests passed, including persistent FIFO retry-to-tail, preserving the next queued task after cancellation, decoding legacy task JSON without `queueOrder`, assigning stable queue order, atomically rewriting valid legacy data, and rejecting invalid legacy data without changing its original bytes.
- Local HTTP integration passed: 2 MiB direct download payload/progress, cancellation with no published partial file or leftover staging file, exact 1,024-byte acceptance and 1,025-byte rejection for both Content-Length and chunked responses, and bounded CDN/CM/Workshop metadata responses.
- Live Steam content-server directory probe succeeded: appID 570 returned 11 eligible SteamCache endpoints, all requiring HTTPS.
- Live PICS AppInfo succeeded for all ten diagnostic AppIDs: 570, 730, 440, 4000, 646570, 252490, 221100, 255710, 294100 and 105600. All ten returned a nonzero `workshopdepot` equal to the AppID. This remains a finite sample, not a universal mapping guarantee; keep runtime PICS resolution.
- Anonymous CM/UGC full-flow probe succeeded for public sample AppID 646570 / PublishedFileID 3677098410: anonymous logon, manifest request-code grant, 458-byte manifest parse (one file/one chunk), authorized 32-byte depot key (secret value not logged), VZstd decode (4,678 bytes; Adler32 `7FAA0C8E`), file assembly, SHA-1 verification and staged write.
- Unsigned IPA artifact ID `15668781389`, uploaded ZIP size 636,202 bytes, SHA-256 `41670e07f90bb8d72697de80fe2420a88f77f852f1e74e46111751c4cfa3a8aa`; expires `2026-12-09T23:49:08Z`. Download: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46997056856/artifacts/15668781389. This is an unsigned artifact, not signed or installed on a physical iPad.
- Run 151's build failure was corrected by `63f5b68...`; Run 152 is the successful validation for the correction and legacy migration. The following branch-head changes are docs-only.
- Remaining actual validation: install/sign on physical iPad, exercise queue UI (enqueue multiple entries, cancel active while later entries continue, relaunch and confirm interrupted tasks do not auto-start), test real target-network/domestic direct connection, and increase live full-UGC sample coverage. No pause/resume or byte-range/SteamPipe checkpoint support.


### 10.78 Run 153 validates multi-record legacy migration ordering (2026-12-03)

- Test-only commit `d3c677ca3785bbf6beefe172a44196e9d73b5048` expands the legacy `download-tasks.json` migration fixture from one record to three. Application source is unchanged from the Run 152-tested SHA `63f5b68b8253bf448df02f4340f82aec8e6d3c00`.
- The fixture asserts earlier `createdAt` receives the earlier queue sequence, equal timestamps are deterministically tie-broken by UUID, all three records survive migration, and an invalid legacy file is rejected without any byte changes.
- Actions Run 153 / ID `46998624994`, job `143884790633`, tested exact commit `d3c677ca3785bbf6beefe172a44196e9d73b5048`; completed **success**. Xcode 26.6 iOS arm64 Release build and all 30 smoke tests passed.
- Local HTTP integration passed: 2 MiB direct-download payload/progress, cancellation/no partial file, exact 1,024/1,025-byte boundaries for Content-Length and chunked framing, and bounded CDN/CM/Workshop response bodies.
- Live Steam directory probe succeeded: AppID 570 returned 9 eligible SteamCache endpoints, all HTTPS mandatory. PICS AppInfo succeeded for ten AppIDs (570, 730, 440, 4000, 646570, 252490, 221100, 255710, 294100, 105600); all ten returned nonzero workshopdepot equal to their AppID. This finite sample is not a universal rule.
- Anonymous CM/UGC probe succeeded again for the public sample AppID 646570 / PublishedFileID 3677098410, including authorization, manifest, VZstd chunk decode, file assembly, SHA-1 verification and staged write.
- Unsigned IPA artifact ID `15668399043`, uploaded ZIP size 636,202 bytes, SHA-256 `a9abab5346a10f38f335042e72e8cdad1fac30a0419e56533053566a1a267a1f`; expires `2026-12-09T23:55:16Z`. Download: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/46998624994/artifacts/15668399043. Unsigned; not installed on a physical iPad.
- Run 153 verifies the broader test fixture and rebuilds the same application source already validated by Run 152. Remaining: real iPad install/runtime, queue UI test, target-network verification and broader full-UGC item coverage.


### 10.79 Exportable Steam diagnostics added; expanded stage coverage is awaiting final CI (2026-12-03)

- Initial diagnostics UI and bounded logger landed in commit `3ee074a62df093e9fa5d953f9e288f02a1569a4c`; Actions Run 155 / ID `47001409693` completed successfully. This validates the first implementation only.
- The logger writes timestamped events to Application Support/Diagnostics/steam-diagnostics.log, retains at most approximately 1 MB, and is exposed under Settings → Diagnostics with ShareLink export and a clear action. It is local-only; no automatic upload or telemetry was added.
- Expanded instrumentation landed in `b82fdd1a33bdb2dc654d117cc64646512f42fe50`, covering Steam details lookup, CDN directory selection, manifest requests, per-chunk CDN attempts, SteamPipe manifest/key/decrypt/assemble stages, direct-download staging and high-level failures.
- Follow-up fixes: `347b13a3f2873d112c865788cd3c8e4825ef902f` fixes Swift interpolation in high-level failure logs; `924c9832e8bd1940bad699e0ebb7532ee07cfb69` and `74bc34987c8c7f7fcd2940fac910129cb63d88c1` preserve NSError domain/code for typed PICS/CM errors; `f9f95eaaca9234f793bf3dc40cbeb4ab90fc026b` moves log storage from purgeable Caches to Application Support.
- Current branch head at the time of this note is `f9f95eaaca9234f793bf3dc40cbeb4ab90fc026b`; Actions Run 160 / ID `47003234208` was pending at the last check. Do not claim the expanded coverage compiles until that exact head's run completes.
- Privacy: the logger deliberately omits packet bodies, depot key values, manifest request-code values and CDN auth query values. Common credential-labelled fields and URL query strings are redacted from error descriptions. Public AppID/PublishedFileID, manifest identifiers, chunk hashes, CDN hostnames, response status/size and underlying error domain/code may appear. Users should still inspect an exported log before sharing it.
- Remaining limitations: Steam CM WebSocket lifecycle events are more detailed than before but the logger is not a packet capture; direct download logs do not include the full remote URL; no remote log upload exists. Physical iPad installation and a real failing-network reproduction remain outstanding.


- Follow-up commit `6bd0f3a3f731cc07d3714b367955665c58cbea13` adds explicit CM directory fetch/HTTP status/JSON decode/accepted-endpoint diagnostics. The previous Run 160 was cancelled by workflow concurrency after this final source change; the new code SHA is awaiting its own CI result. Current code head is `6bd0f3a3f731cc07d3714b367955665c58cbea13`.

- Final follow-up commit `806d1050148cd9c6f8f2aee93754c10ada84bdff` adds PICS access-token lifecycle stage messages and explicit CM service-method send/response milestones. Secret token values and request bodies remain withheld. Run 161 was superseded by this commit; Run 162 / ID `47003626678` is queued for the latest source.

### 10.80 Run 163 构建交付与首个真实设备下载验证（2026-12-03）

- Run 163 / ID `47005222362`，提交 `389b8dfeae859b51c76f680205c1bd70c2d28a33`，结果 `completed / success`。该提交仅增加本节对应的构建重建记录文件，用于重新生成可交付 IPA；应用功能代码基线包含前述诊断日志实现。
- Xcode generic iOS device 构建、30 项 smoke tests、direct-download 本地 HTTP 集成测试、Steam directory/PICS/匿名 CM/公开 UGC 在线探测、unsigned IPA 打包和上传均成功。
- Artifact ID `15671109426`，名称 `WorkshopDownloader-unsigned-IPA`，大小 655,454 bytes；ZIP SHA-256：`7c9dffe63e66d4d5670739b48e81c05258903d7900aaccc8776817cbfafdd46b`；到期时间 `2026-12-10T00:42:53Z`。已实际下载并校验 SHA-256 与 GitHub artifact digest 一致，`unzip -t` 检查无错误。该 IPA 为未签名产物。
- **首次用户真实设备下载反馈：** 用户于 2026-12-03 报告，使用当前交付版本下载公开样本 PublishedFileID `3677098410` 成功。该样本对应 AppID `646570`。因此该样本的完整下载路径现有 CI 在线端到端验证和用户真实设备实测两项证据；此前“尚未真机验证”的状态对该样本已更新为通过。
- 实测范围仅限 AppID `646570` / PublishedFileID `3677098410`。尚不能据此推断其他 Workshop 项目、不同内容类型、不同网络环境或所有 iOS 设备均可正常下载。
- 下一步优先在真实设备验证：不同公开条目、下载队列多任务顺序、取消当前任务后后续任务继续、重启后 queued/running 项目转为 interrupted 且不自动启动；同时记录实际网络环境，验证国内直连情况。若出现失败，先从设置页导出诊断日志并检查敏感信息，再分析。


### 10.81 STS2 首要应用场景确立（2026-12-03）

- 产品优先目标调整为《Slay the Spire 2》（STS2）Steam Workshop 下载；Steam Workshop AppID 已核实为 `2868840`。底层 Steam 下载协议保持通用，不把协议实现写死为 STS2。
- 发现页默认 AppID 设为 `2868840`，用户仍可编辑 AppID，因此不会移除其他 Steam 游戏的通用能力。
- STS2 Workshop 页面：`https://steamcommunity.com/app/2868840/workshop/`。当前无登录客户端仍采用手动输入 PublishedFileID → GetPublishedFileDetails → direct file / SteamPipe UGC 下载；不嵌入需要认证的搜索 API key，不依赖未经验证的 HTML 抓取。
- STS2 Mod 常见交付内容为 JSON manifest，按 Mod 实际需要附带 DLL 和/或 PCK；不假定每个 Mod 都同时包含三者。必须保留 manifest 的原始相对路径和同一 Mod 的文件关系，不扁平化、不擅自重命名、不自动修改内容。
- 当前 UGC 文件保存到 `Documents/Downloads/Workshop-{PublishedFileID}`，每个条目独立目录；Steam manifest 的相对路径由安全文件组装流程保留。当前没有面向 STS2 的专用 manifest 结构检查器，也没有自动部署到 PC 的能力。
- **重要样本区分：** 用户真机验证成功的 PublishedFileID `3677098410` 对应 AppID `646570`，只能证明 Steam UGC 通用下载链路在该样本上成功，不能作为 STS2 AppID `2868840` 的专项验收结果。
- STS2 专项验收必须至少覆盖：仅含 PCK/资源的 Mod、含 DLL 的 Mod、包含依赖库的 Mod、多文件/多层目录 Mod、较大文件 Mod；每个测试都记录 PublishedFileID、返回的文件清单、文件数量/大小、SHA-1 校验结果和真机结果。只使用公开且可匿名访问的条目；Steam 拒绝授权时停止。
- 不在 iOS 上执行 DLL、PCK 或其他 Mod 内容。下载器职责是安全下载、保留目录结构、提供导出；用户在目标电脑上按 STS2 的 Mod 加载方式使用。
- 下一步优先级：① 用 STS2 公开样本验证 AppID 2868840 的详情查询、PICS workshopdepot 解析和真实 UGC 完整下载；② 对照真实 Mod 目录检查文件结构是否完整；③ 真机测试导出/分享；④ 再考虑 STS2 专用条目列表、收藏/历史和更新检查。未取得真实样本前不臆造 PublishedFileID 或声称兼容性。


### 10.82 Steam Workshop 链接输入（2026-12-03）

- 发现页现可粘贴完整 Steam Workshop item URL，或直接输入数字 PublishedFileID。
- 新增 `SteamWorkshopItemInput.publishedFileID(from:)`，只接受纯数字 ID，或 `steamcommunity.com/sharedfiles/filedetails/?id=...` 形式的 http/https 链接；仅允许 steamcommunity.com / www.steamcommunity.com 主机，ID 必须为正 UInt64。其他主机、其他路径、空值、非数字 ID 均拒绝。
- 查询前会将输入规范化为数字 PublishedFileID，后续 Steam API 逻辑不变。
- 自动化 smoke tests 新增 11 项链接解析断言：数字输入、空白裁剪、https/http 标准链接、附加 query 参数、0、非 Steam 主机、错误路径、尾随非数字字符、空输入。
- 实现提交：`3c116fd953f76ca7f62758e8db645c064f35d8e4`；测试修正提交：`2e260faf414f13ac5f3c1b731f347909fbc84bee`。
- 修正数字输入 ID=0 与 UInt64 溢出值均拒绝；增加对应测试。最终代码提交 `833362dd93d99784ec11adef345fbbad7089349d`。对应 CI Run 167（`47007410608`）已创建，当前待运行；在 Run 167 成功前，不把新增测试标为 CI 已通过。
- Steam Workshop 当前官方页面确认 AppID `2868840`。示例条目必须逐项确认仍公开、未被移除且允许匿名详情访问后，才能纳入专项真机样本；搜索结果或网页可见不等于 Steam API 一定允许下载。


### 10.83 Run 167：Workshop URL 输入通过 CI；合集与依赖关系边界核实（2026-12-03）

- Actions Run 167：`47007410608`，代码提交 `833362dd93d99784ec11adef345fbbad7089349`，结果 `completed / success`。Xcode generic iOS arm64 Release build、31 项 smoke tests、direct-download 本地 HTTP 进度/取消测试、Steam directory/PICS/匿名 CM 在线探测和 unsigned IPA 打包/上传均成功。
- Artifact ID `15673251770`，名称 `WorkshopDownloader-unsigned-IPA`，ZIP 大小 658,767 bytes，SHA-256 `1d33e89b5b075bd4f71d71ad71bdfce9377752cc6eb0deb2f0401944cb4f3429`，到期时间 `2026-12-10T00:58:58Z`。已下载至本地并校验 SHA-256 与 GitHub artifact digest 一致，`unzip -t` 无错误；内部 IPA 文件大小 663,816 bytes。此产物未签名，尚未据此声称真机安装成功。
- Workshop URL 输入支持纯数字 ID 和 Steam Community 标准详情 URL；ID=0、UInt64 溢出、非 Steam 主机和错误路径被拒绝。11 项解析测试已通过。
- 官方 Steam Web API 文档列出 `ISteamRemoteStorage/GetCollectionDetails`，用于获取合集详情；`IPublishedFileService` 的查询参数 `return_children` 表示返回子条目 ID。子条目/合集成员不等于 Mod 的运行依赖，不能将 `children` 直接标记为必需依赖或自动递归下载。
- 当前 `SteamWorkshopClient` 请求中包含 `includechildren=true`，但当前详情模型尚未解析或展示 `children`。后续若支持合集，应作为单独的“合集成员”能力实现，先核实返回格式、条目类型与公开访问行为；依赖识别应另行依据 Mod 作者明确声明的元数据/说明。不能从合集成员关系推断依赖。
- 本次文档核对来源：Steamworks `ISteamRemoteStorage` Web API 文档与 `IPublishedFileService` Web API 文档。参考链接：`https://partner.steamgames.com/doc/webapi/ISteamRemoteStorage`、`https://partner.steamgames.com/doc/webapi/IPublishedFileService`。
- 下一步：先做真实 STS2 公开条目端到端验收；并单独评估合集展示需求。不要把合集递归下载混入普通 Mod 下载流程。


---

## 2026-12-03 最新状态补充：STS2 Manifest Request Code

- 真机样本：AppID `2868840` / PublishedFileID `3737335127`。
- 已成功：Steam Workshop 详情 HTTP 200、匿名 CM Logon、PICS AppInfo；解析出 `workshopdepot=2868840`。
- 阻塞：`ContentServerDirectory.GetManifestRequestCode#1` 返回 `EResult=15 (AccessDenied)`。失败发生在 manifest 授权阶段，尚未进入 CDN manifest 或 chunk 下载。
- 不能把 EResult 15 单独解释成“必然没有游戏许可”。还需排查 AppID、DepotID、ManifestID、branch 是否对应同一公开分支。
- 本次代码修正：Manifest Request Code 请求显式携带 `app_branch="public"`；新增 Protobuf smoke assertion；诊断日志记录请求参数元组但不记录 request code、CDN token 或 depot key。
- 下一步：重新构建并在相同 STS2 样本上复测。若仍为 AccessDenied，核对公开 AppInfo 的 Manifest/branch 关系；若参数正确仍拒绝，则按 Steam 授权边界停止。
- 猫站公开脚本采用服务器端 Steam 账号登录并申请临时 request code/depot key；这只能让客户端免登录，不能证明资源本身免许可，也不是纯匿名授权方案。


## 2026-12-03 CI verification and STS2-specific probe

- Commit `7b228a94cbb51872f370e68e6e85fe96e46f0c47` passed Run `47009765529`: Xcode arm64 Release build, 31 smoke tests, direct-download progress/cancellation checks, live Steam directory/PICS checks, generic anonymous CM manifest request, and unsigned IPA packaging.
- The generic live CM test used AppID `646570` / PublishedFileID `3677098410` and successfully received a manifest request code. This is protocol evidence only; it does not establish STS2 access.
- Artifact ID `15672914459`, SHA-256 `4fc1d18ae79bff21d16a280daab2072beaf904c46d66a98fd62b3be52145d54a`, unsigned IPA inside ZIP size 664331 bytes.
- A separate non-blocking CI probe is being added for STS2 AppID `2868840` / PublishedFileID `3737335127`, fetching current public item details and requesting the manifest code with branch `public`.

 
## 2026-12-03 — Run 169 STS2 authorization result and next step

- Run 169 ID 47010445612, retry attempt 2, completed successfully; commit 8cdad325c96fecb3cb32020c711205c659bd9395.
- Xcode iOS arm64 Release build, 31 smoke tests, local direct-download tests, Steam directory/PICS probes, generic anonymous CM authorization probe, STS2-specific probe step, IPA packaging and artifact upload all completed successfully.
- Important distinction: the workflow succeeded, but the STS2 authorization probe itself reported EResult=15 (AccessDenied). The exact target tuple was AppID 2868840 / DepotID 2868840 / ManifestID 6635831939682559514 / branch public. Anonymous CM Logon and PICS AppInfo succeeded; Manifest Request Code was denied.
- SteamDB lists STS2 workshopdepot=2868840; regular install depots are 2868841/2868842/2868843. Do not compare the UGC hcontent_file manifest with regular install-depot public manifests.
- Explicit app_branch=public did not fix the denial. No evidence identifies the precise server-side reason. Do not continue blind protocol changes or bypass Steam access checks.
- Latest unsigned IPA artifact ZIP SHA-256: 5017ed1da6d76d46afd1372dd1670cf0cbd17968074b366ec522e86671347c35; contained IPA SHA-256: 10a8a0cd9fd4857c7fce4705039b727b36075df2ed121299a9a688278ceff69a. The verified file is available at /mnt/data/WorkshopDownloader-Run47010445612-attempt2-unsigned.ipa; artifact expires 2026-12-10.
- Next: add a specific user-facing AccessDenied explanation for ContentServerDirectory.GetManifestRequestCode#1 with EResult 15, test it, then shift effort back to product usability and a documented authorization limitation rather than repeated live retries.

 
## 2026-12-03 — Public Workshop browse feature added

- Commit after 37ee02b9 adds an initial public Steam Community Workshop browser to the iOS app.
- Default AppID is STS2 2868840. Search uses the public /workshop/browse/ HTML route with trending sort, seven-day window and 30 results/page.
- Parser supports legacy workshopItem HTML and Valve SSR valve-ssr-data renderContext, including creator name resolution.
- UI exposes search and next-page loading; selecting a result reuses the existing details lookup. Existing download authorization and public visibility checks remain unchanged.
- No Steam credentials or third-party proxy are used. Manual URL/PublishedFileID entry remains as fallback.
- Added two parser smoke tests; expected suite count is now 34.
- Next: wait for CI; then live-test the STS2 browse page on iPad. Do not claim live browsing works until the actual response is verified. Keep SteamPipe AccessDenied separate from browse success.
 
## 2026-12-03 — Live STS2 browse verification added

- Added optional flag --live-sts2-workshop-browse-probe and a non-blocking CI step for the public Steam Community browse route.
- SSR results are filtered to the requested AppID; numeric HTML entities are decoded correctly.
- CI output is limited to count, pagination state, PublishedFileID and title byte count. No credential-bearing URLs or user data are logged.
- Next: check CI live probe. If Steam blocks GitHub's network or changes markup, the result is diagnostic only; verify on the iPad before claiming live browsing works.

 
## 2026-12-03 — Browse probe command correction

- Corrected the CI live browse step to invoke $RUNNER_TEMP/manifest-parser-tests, the actual executable created by the workflow's swiftc step.
- Legacy HTML results are now filtered by the requested AppID as SSR results already are.


## 2026-12-03 — Run 175：公开 STS2 工坊浏览验证

- Run `47015972751`，commit `20a08215e909b825c90ee264d214b7ee58f54e56`，结果 `completed / success`。Xcode iOS Release build、34 项 smoke tests、direct-download progress/cancellation、Steam directory/PICS/匿名 CM probes、STS2 manifest authorization probe、Workshop browse probe、unsigned IPA packaging/upload 均完成。
- Live STS2 Workshop browse probe：AppID `2868840` 第 1 页解析 `30` 条，`hasNextPage=true`；前 5 条均有 PublishedFileID、非空标题和 preview URL 标记。仅证明 GitHub runner 上请求/解析成功，iPad 实际网络仍待验证。
- STS2 Manifest Request Code probe 仍返回 `EResult=15 (AccessDenied)`；不要把公开列表浏览成功误认为下载授权成功。
- Artifact ID `15676496186`，ZIP SHA-256 `daaebfc3d274f0c2d5da828d89d8847131d1dc28c584588a31eddb0bd630ddb9`；内部 IPA SHA-256 `cb5db76775a7bfd9af5f040898574a92b31dd4d1f290f3940d2bec5515a83a6a`。已下载并通过 ZIP 完整性检查，未签名。
- 发现并修正产品说明中的过期描述：发现页已支持关键词搜索，不再是“当前不支持关键词搜索”；设置页现区分“公开工坊浏览已接入、待 iPad 真机验证”与下载数据源状态。
- 下一步：让用户在 iPad 上验证工坊搜索与预览图；继续完善空状态、搜索错误反馈、详情信息展示和批量导出体验。Steam 授权失败按服务端结果处理，不绕过。


## 2026-12-03 — Workshop UX / network resilience follow-up

- User feedback: workshop list ranking/order feels inconsistent; tapping “查看” puts details at the bottom rather than opening a detail page; pagination appends to the list; requests time out on mainland China networks.
- Changes on `feat/pics-workshop-depot-integrated`:
  - `ContentView.swift`: Workshop item details now open in a dedicated sheet; pagination now has Previous/Next and replaces the current page instead of appending; empty page feedback clarified.
  - `SteamWorkshopClient.swift`: stable first-occurrence deduplication for both SSR and legacy parsers; Steam response order is retained without client-side re-sort.
  - Steam browse and details requests now use 30-second request timeout and one retry after 2 seconds for transient timeout/DNS/connection errors. Error messages distinguish timeout from network unavailability.
  - `Tests/ManifestParserSmokeTests.swift`: SSR fixture now contains a duplicate and a second item; asserts duplicates are removed while the original order is preserved.
- Commits: `dee730483019754444c4a8b2a2f6c8426a3c1b47` (detail sheet/pagination), `df17e53094e6f71bc144ed850e1f40a22227dea5` (browse retries), `98358b03068fe2bd59c923da174dd8b707b8ba64` (stable order/dedup), `0beef3ee88707804687ffcfaa95a7a15cbdb19a9` (parser regression test), `a55c738ff2e7b80385c37b3d8c0ae7f578747da9` (details retries).
- Run 180 `47020129996` and Run 181 `47020583034` both completed successfully. Latest Run 181 passed Release build, 34 smoke tests, direct-download progress/cancel tests, live Steam directory/PICS/anonymous CM probes, STS2 manifest probe step, public STS2 Workshop browse probe, and IPA packaging.
- Latest live browse result: STS2 AppID `2868840`, page 1, 30 items, hasNextPage=true. First five records had PublishedFileID, nonempty titles and preview markers.
- STS2 manifest request remains denied with EResult 15 (AccessDenied); no authorization bypass is implemented.
- Latest artifact ID `15679580422`, ZIP SHA-256 `8f9459efb7dce131c99de65e05c8e4dc38b4800c35dbeb9570041d81c2673057`, inner IPA SHA-256 `0e8c5163445c7e6d61094d6755f36d57cc05343ae7fa065d6cecef7a027d1c0a`; both ZIP and IPA integrity checks passed. Unsigned, expires 2026-12-10.
- Remaining unknowns: actual iPad navigation behavior, Steam's server-side result ordering versus parser order, preview CDN reachability, and mainland China direct connectivity. A 30-second timeout + one retry improves resilience but cannot overcome an unreachable Steam endpoint. Do not claim these issues are fixed on-device until the user tests the new IPA.

---

## 2026-12-03 — 工作经验与当前状态更新（Workshop 排序）

### 当前分支与验证状态

- 当前工作分支：`feat/pics-workshop-depot-integrated`。本轮操作前已重新读取分支头；当前代码头为 `7f03c23a0d5b3f3942ecedb3374370f199517ac9`。
- 排序功能已提供五个选项：近 7 天热门（`trend + days=7`）、近 30 天热门（`trend + days=30`）、最多订阅（`totaluniquesubscribers`）、最近更新（`lastupdated`）、最新发布（`mostrecent`）。
- CI Run `47028680040`（提交 `0a2eb20c6ecee82c06daa02a1a8af7c1b0a6d59b`）已成功：iOS Release 编译通过、38 项 smoke tests 通过、本地直链进度/取消测试通过、未签名 IPA 已上传。
- 同一 Run 的在线 STS2 工坊探测中，五种排序均返回 30 条记录，前 10 个 ID 的顺序各不相同（5/5 成功、5 种不同顺序）。这证明请求参数改变了 Steam 返回结果，但**不同顺序本身不能证明每种排序的语义正确**。
- 为验证排序语义，后续测试会通过 `GetPublishedFileDetails` 批量读取结果的 `subscriptions`、`time_updated`、`time_created`，检查最多订阅、最近更新、最新发布三种结果是否按对应字段递减。对应修订提交为 `7f03c23a0d5b3f3942ecedb3374370f199517ac9`；其 Actions Run `47030706594` 当前正在执行，**尚未验证通过**。先前未修正元组比较的测试提交 Run `47030675342` 已因后续提交触发并发取消，不应作为失败或成功依据。
- 当前最新 IPA artifact（Run `47028680040`）ID `15682666917`，ZIP 大小 737,304 bytes，未签名；它对应提交 `0a2eb20`，不包含后续排序元数据核验测试代码。若需要包含最新代码的 IPA，必须等待 Run `47030706594` 成功并检查其新 artifact。
- STS2 下载授权仍未解决：AppID `2868840`、DepotID `2868840`、ManifestID `6635831939682559514`、branch `public` 的匿名 `GetManifestRequestCode` 返回 `EResult=15 (AccessDenied)`。详情查询、匿名 CM Logon、PICS AppInfo 和公开工坊列表浏览成功，不能替代 Manifest 授权成功。不得通过账号凭据转交、伪造授权或绕过 Steam 检查解决。

### 本轮沉淀的开发经验（后续代理必须遵守）

1. **先查真实仓库，再动手。** 每次“继续”先读取当前分支头、相关文件和最近 Actions；不要只相信聊天摘要或旧的项目文档。确认工作分支与目标分支，不要误把旧仓库或 `main` 当作当前开发分支。
2. **一次提交围绕一个完整逻辑单元。** 先准备所有相关文件，再创建 blob/tree/commit；更新分支时使用刚读取的 expected SHA。避免多个紧邻提交造成 Actions 互相取消。若必须修复，先确认上一个 Run 状态，再提交修复。
3. **CI 结果必须绑定精确 commit SHA。** Run 成功只证明它实际检出的那个 SHA。检查 run 的 `head_sha` 是否等于当前分支头；不能拿前一个提交的成功结果替最新代码背书。
4. **区分构建通过与在线探测通过。** 当前 workflow 的 Steam 在线探测步骤设置了 `continue-on-error: true`，所以整个 job 绿色不代表所有在线探测均成功。必须检查 step 结论与日志里的明确结果；`queued/in_progress` 不算完成。
5. **区分“参数被接受”与“语义正确”。** 排序结果各不相同，只能说明参数影响了排序/筛选。要核验排序含义，需读取同一批条目的真实元数据并验证单调顺序；若元数据缺失，报告覆盖率，不能静默跳过后声称正确。
6. **不要把推测写成接口事实。** `trend + days=30`、`totaluniquesubscribers`、`lastupdated`、`mostrecent` 已在当前 STS2 页面探测中返回不同列表；但只有进一步核验元数据，才能确认其排序含义。没有证据的下载量/收藏量排序不能伪装成已支持功能。
7. **日志只记录诊断所需的最小信息。** 可记录公开 AppID、PublishedFileID、HTTP 状态、分页、排序参数、错误码和数量；不得记录 Steam 密码、Cookie、刷新令牌、request code、CDN token、depot key 或签名私钥。用户可见日志功能应优先提供可导出的诊断文件，并在导出前避免敏感字段。
8. **测试分层。** 解析器/协议 fixture 测试验证确定性逻辑；本地 HTTP 测试验证下载进度、取消、状态码和大小限制；Steam 在线探测验证当前服务端行为；iPad 实机测试验证真实网络、界面、预览图和文件导出。四类证据不可互相替代。
9. **成功样本不能外推全部游戏。** AppID `646570` / PublishedFileID `3677098410` 的完整匿名下载成功，只证明该公开样本。STS2 的 `EResult=15` 必须单独报告，不能用通用样本覆盖。
10. **遇到授权拒绝要停止盲目改协议。** 先核对 AppID、DepotID、ManifestID、branch 与公开 AppInfo 的一致性；若参数已核对仍被拒绝，就把它作为当前访问边界记录，不尝试复用他人会话或绕过授权。

### 下一步执行顺序

1. 等待 Run `47030706594` 完成，检查是否编译通过、38 项测试是否通过、三种元数据排序是否递减且覆盖率是否完整。
2. 若测试失败，只修复明确的编译/测试问题；更新前重新读取 branch head 和 expected SHA。
3. 若排序元数据核验通过，再更新本文件记录具体验证结果；若失败或字段缺失，按实际情况修正选项或标记为未经验证。
4. 后续优先改善搜索相关性诊断、列表/详情体验和日志导出；不要反复重试已明确返回 AccessDenied 的 STS2 Manifest 请求，除非出现新的授权或参数证据。
5. 仍需用户在 iPad 上验证当前 IPA 的真实搜索、预览图、分页、详情弹窗、下载/导出和目标网络表现。GitHub Actions 不能替代实机验收。


## 2026-12-03 — Run 190 排序元数据核验结果（修订）

- Run `47030706594` 对应代码提交 `7f03c23a0d5b3f3942ecedb3374370f199517ac9`，已完成且 overall conclusion 为 success。
- Xcode generic iOS Release build、38 项 smoke tests、本地 HTTP 下载进度/取消测试、unsigned IPA 打包和上传均成功。
- STS2 Workshop browse 在线探测：五种 sort 均返回 30 项且有下一页；前十 ID 顺序 5/5 不同。此结果仅证明请求返回了不同列表。
- 元数据请求对三个排序组均完整取得 10/10 项字段，但单调性检查结果：
  - `mostSubscribed / subscriptions`：`descending=false`，值为 1095160, 897830, 471266, 325114, 326397, 313938, 324519, 278297, 255159, 221674。
  - `recentlyUpdated / time_updated`：`descending=false`，值为 1796269955, 1796269957, 1796269589, 1796269591, 1796269590, 1796269589, 1796269577, 1796269591, 1796269588, 1796269590。
  - `mostRecent / time_created`：`descending=true`，值为 1796263395, 1796259989, 1796257893, 1796255405, 1796255396, 1796240462, 1796239042, 1796238425, 1796236935, 1796233648。
- 因此不能把“最多订阅”和“最近更新”标记为已通过语义验证；目前证据也不足以直接断言 Steam 的排序参数无效。可能涉及排序规则与详情元数据不完全一致、服务端缓存或页面排序逻辑差异，均需进一步证据，不能擅自下结论。
- Workflow 对在线探测设置了 `continue-on-error: true`，所以 Run 绿色不代表上述两项指标通过。今后必须把编译/本地测试结果与在线排序语义结果分开汇报。
- Run 190 unsigned IPA artifact：ID `15682648928`，ZIP 737,304 bytes，SHA-256 `275901f3535af0b6c5fbb30f76158caeb5e67021ebdceea154e9d0cfe8277c3f`，保留至 2026-12-10。该 IPA 对应 `7f03c23`，未签名，未实机验证。
- 当前分支头在本次记录前为文档提交 `814e84f0a57bd15cd7c026c3b088ae85f0d6dd09`；本节是对上文“Run 正在执行”的结果修订。
- 下一步：不要先改排序参数猜测修复。应分别保存同一时间窗口的原始 browse 返回顺序和详情元数据，检查详情 API 是否完整、是否存在缓存/时间戳并列，再与 Steam 页面显示排序交叉核验。若仍不能证明语义，UI 说明保持保守；先继续产品体验和可导出诊断日志。

## 2026-12-03 — 诊断日志脱敏独立测试与 Run 193

- 修正诊断日志脱敏：完整遮蔽 Authorization Bearer/Basic、Proxy-Authorization、Cookie/Set-Cookie、常见 Steam/API token、request code、depot key，以及带 query 的 HTTP(S)/WebSocket URL。
- 发现并修正上一版测试的假阳性风险：Cookie 规则会遮蔽同一行剩余内容，因此不同敏感字段必须逐个输入、逐个断言。现在测试分别验证 Bearer、Basic、Cookie/Steam session、refresh token/request code/depot key、URL query token，并检查无敏感信息的普通日志内容仍保留。
- Run 47031962728（代码提交 7351d5d594f6b6937a2255cdba395561bb433114）完成，overall success：
  - iOS Release generic-device build 成功。
  - 39 项 smoke tests 全部通过，包含独立脱敏测试。
  - 本地 HTTP 下载进度/取消测试通过。
  - Steam Content Server Directory、PICS AppInfo、匿名 CM 授权在线探测通过。
  - STS2 匿名 Manifest Request Code 仍返回 EResult=15；未获得 manifest request code，未进入 manifest/chunk 下载。此项在线探测为 non-blocking，整体 CI 绿色不代表 STS2 匿名下载可用。
  - STS2 Workshop 五种排序各返回 30 项、均有下一页，前十顺序 5/5 不同；但订阅数排序和更新时间排序仍未通过元数据递减核验，创建时间排序通过。当前值：
    - subscriptions：1095188, 897864, 471280, 325119, 326397, 313941, 324531, 278305, 255169, 221677（descending=false）
    - time_updated：1796270493, 1796270410, 1796270195, 1796270185, 1796270017, 1796269955, 1796269957, 1796269589, 1796269591, 1796269590（descending=false）
    - time_created：1796263395, 1796259989, 1796257893, 1796255405, 1796255396, 1796240462, 1796239042, 1796238425, 1796236935, 1796233648（descending=true）
  - 未签名 IPA artifact ID 15683453626，大小 737,721 bytes，SHA-256 2dce90caa3a1b5f32ecda70fd62ed50af08e75fe48820acb1fa2c3dcaf0f049d，保留至 2026-12-10。该 IPA 未签名，未实机验证。
- 下一项代码清理：Workshop 搜索诊断中的 descriptionMatchesQuery 实际比较的是 SSR short_description，应改名为 shortDescriptionMatchesQuery，避免将短摘要误称为完整描述。详情页的完整描述来自 Details API description，不要将两种字段混为一谈。

## 2026-12-03 — Run 194：最新字段命名修正与 IPA

- 代码提交 `91531449cd2e7242d9c090aef6c72a57d9ba14a8`，Run `47032360358`（run_number 194）已完成，overall success。
- Xcode 26.6 generic iOS Release build 成功；39 项 smoke tests 全部通过；本地 HTTP 下载进度/取消测试通过。
- Workshop 搜索诊断字段已由 `descriptionMatchesQuery` 改为 `shortDescriptionMatchesQuery`，明确表示它只检查 SSR 的 `short_description`，不代表完整详情描述。
- 通用公开样本 AppID `646570` / PublishedFileID `3677098410` 完成在线端到端下载：匿名 CM Logon、Manifest Request Code、Manifest 获取与解析、Depot Key、VZstd chunk 解码、checksum、文件组装、SHA-1 和 staged write 均成功。该结果只适用于该样本，不可外推到所有 AppID。
- STS2（AppID/DepotID `2868840`，ManifestID `6635831939682559514`，branch `public`）匿名 CM Logon 与 PICS AppInfo 成功，但 `ContentServerDirectory.GetManifestRequestCode#1` 返回 `EResult=15 (AccessDenied)`。因此 STS2 Manifest/Chunk 下载仍未开始，不能宣称 STS2 下载已打通。
- STS2 Workshop 五种排序均返回 30 项且有下一页，前十项顺序 5/5 不同；元数据核验仍显示 `mostSubscribed/subscriptions` 与 `recentlyUpdated/time_updated` 非递减，`mostRecent/time_created` 递减。前两项排序语义尚未得到验证，不能仅凭列表不同宣称正确。
- 本次 unsigned IPA artifact：ID `15683264540`，名称 `WorkshopDownloader-unsigned-IPA`，上传大小 737,773 bytes；artifact ZIP SHA-256 `288018d7654132e3c4a3951867767ba64ca903d71fdc80a97ea6415c7f10fcd5`。下载地址：<https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47032360358/artifacts/15683264540>。未签名、未进行 iPad 实机验证，保留 7 天。
- 在线 Steam 探测步骤为 non-blocking；Run overall success 仅代表 job 成功，不代表 STS2 Manifest 探测成功。
- 下一步：优先在 iPad 安装并验证本次 IPA 的搜索、分页、详情、预览图、下载队列和文件导出；继续分析搜索词命中完整描述/分类的情况，避免仅凭 short_description 本地诊断误判 Steam 搜索结果。不要盲目重试已明确 AccessDenied 的 STS2 Manifest 请求，也不要绕过 Steam 授权。


## 2026-12-03 — 搜索相关性诊断增强（待 CI 验证）

- 重新核对分支 HEAD：`fc8c5aeb88f94ce9ac08f40ff3f1af2c28e2c6bc`；Run 194 对应代码 SHA 为 `91531449cd2e7242d9c090aef6c72a57d9ba14a8`，Run overall success，但在线探测仍需逐项读取日志。
- 现有 Workshop SSR 解析只提供 `title`、`short_description`、`tags`；详情 API 的 `description` 才是完整描述。此前仅检查前三项，不能据此断言 Steam 搜索返回了无关内容。
- 在线 STS2 Workshop 探测增加固定关键词 `baselib` 的只读诊断：取搜索前 10 条，批量调用公开 GetPublishedFileDetails，分别输出标题、短简介、标签、完整描述是否命中，以及完整描述是否存在和字符数。不会输出完整描述或认证材料。
- 这项改动只增强 CI 诊断，不会在 App 每次搜索时额外请求 10 条详情，也不改变用户看到的搜索结果或 Steam 排序参数。
- 排序元数据核验暂时保持原样：不同列表顺序不等于排序语义已验证；mostSubscribed 与 recentlyUpdated 仍须保留“未证实”状态。
- STS2 匿名 Manifest Request Code 的 EResult=15 仍作为访问边界处理，不因本次搜索诊断改动而重试或绕过。
- 下一步：等待本次代码提交的 CI，核对 query diagnostic 是否拿到详情 API 的完整描述；若完整描述也没有命中，则继续检查 Steam 的分类/过滤条件和 SSR queryKey，而不是本地过滤搜索结果。


## 2026-12-03 — Run 195 搜索完整描述诊断结果

- Run 195：`47033864865`，提交 `c90ea74742338c25feae2c412be6441766a3097a`，overall success。
- iOS Release generic-device build 成功；39 项 smoke tests 全部通过；本地 HTTP 下载进度/取消测试通过；unsigned IPA 成功打包并上传。
- 新增 `baselib` 搜索诊断：Workshop browse 返回 30 项且有下一页；抽查前 10 项，GetPublishedFileDetails 均返回 `result=1`，完整描述 10/10 包含 `baselib`，标题 0/10，标签 0/10，短简介只有部分命中。由此确认 Steam 搜索命中完整描述；之前仅检查标题/短简介/标签导致的“无关结果”判断不成立。不要在客户端按这三个字段强行过滤。
- 这次详情诊断仅运行于 CI 在线探测，不增加 App 搜索时的详情请求。
- 排序仍未通过元数据递减核验：mostSubscribed 的 subscriptions 前 10 项为 `1095239,897926,471303,325122,326413,313954,324540,278305,255193,221695`，不是递减；recentlyUpdated 的 time_updated 前 10 项也不是递减；mostRecent 的 time_created 前 10 项递减。三项元数据均完整 10/10。五种排序仍各返回 30 项、有下一页，前十顺序 5/5 不同。不能把“列表不同”当成排序语义验证成功。
- STS2 anonymous Manifest Request Code 仍返回 `EResult=15`。通用公开样本 `3677098410` 本次 CM anonymous logon 和 request-code 调用成功，但随后的 manifest 请求返回 HTTP 503；因此本次在线探测不构成该样本完整下载成功的新证据，既有端到端成功记录仍以之前实测记录为准。
- Run 195 IPA artifact：ID `15685061207`，大小 `737771` bytes，SHA-256 `1a3bd30c3dbd6ca9a7ed1c3e27dd2e377537899c9b37ad25db1bfc30e0742487`，保留至 2026-12-10。未签名、未实机验证。
- 下一步：继续查 Steam Workshop `totaluniquesubscribers` / `lastupdated` 的服务端排序语义，比较同一批 ID 的 browse 顺序和详情元数据，检查请求参数组合与缓存/快照时差；在获得证据前不改参数、不重排列表。

## 2026-12-03 — Workshop sort parameter A/B probe（待 CI 验证）

- 新增只读在线对照：对 `mostSubscribed` 与 `recentlyUpdated`，比较现有参数与额外加入 `browsefilter=trend` 后的前 10 个 PublishedFileID。
- 两组请求保留相同的 `browsesort`、`actualsort`、AppID、section、分页参数；只改变是否包含 `browsefilter=trend`，记录列表是否相同。
- 目的：验证新版 Workshop 页面常见的 `browsefilter=trend` 是否影响当前列表；在结果出来前不修改 App 正式请求参数。
- 参考背景：Steam 官方 Workshop 更新说明列出 Most Subscribed、Last Updated、Most Recent 标签；Steam 社区曾有用户报告 Most Subscribed 排序与订阅数不一致。该报告是旁证，不足以单独证明当前 STS2 排序异常由 Steam 服务端造成。
- 下一步：根据 A/B 结果判断是否继续测试其他参数组合；仍以实测为准。

## 2026-12-03 — Run 196：browsefilter A/B 结果与当前验证状态

- Run 47034647252（run_number 196）对应提交 `19df072387a0761f77915c412cfd46c9e5a80a29`，已完成，overall conclusion 为 success；job `144007684943` 成功。
- Xcode 26.6 generic iOS Release build 成功；39 项 smoke tests 全部通过；本地 HTTP 下载进度/取消测试通过；未签名 IPA 打包及上传成功。
- Steam Workshop 五种排序在线探测均成功返回 30 项并有下一页，前十顺序仍为 5/5 不同。
- 排序语义核验仍未通过两项：
  - `mostSubscribed / subscriptions`：metadata 10/10，但 `descending=false`；值为 `1095268,897946,471307,325129,326406,313955,324549,278310,255201,221689`。
  - `recentlyUpdated / time_updated`：metadata 10/10，但 `descending=false`；值为 `1796271411,1796271378,1796271413,1796271412,1796271414,1796271413,1796271411,1796271412,1796271412,1796271413`。
  - `mostRecent / time_created`：`descending=true`；值为 `1796269086,1796263395,1796259989,1796257893,1796255405,1796255396,1796240462,1796239042,1796238425,1796236935`。
- `browsefilter=trend` A/B 结果：对 `mostSubscribed` 和 `recentlyUpdated`，加入该参数后的前 10 个 PublishedFileID 与当前请求完全一致（两组均 `sameTop10AsCurrent=true`）。因此该参数不是当前异常的修复方案；未修改 App 正式请求参数。
- 当前正式请求仍使用 `browsesort` 与 `actualsort` 同值：`totaluniquesubscribers`、`lastupdated` 等；A/B 仅额外添加 `browsefilter=trend`，并未证明其他参数组合、排序缓存或 Steam 服务端逻辑的原因。不得据此断言 Steam 排序接口一定有 bug。
- `baselib` 搜索诊断再次抽查前 10 条：详情 API 均返回 `result=1`，完整描述 10/10 命中，标题 0/10、标签 0/10、短简介仅部分命中。维持结论：Steam 搜索可命中完整描述，不要只按标题/标签/短简介本地过滤。
- 通用公开样本 AppID `646570` / PublishedFileID `3677098410` 本次在线探测再次完成端到端下载：匿名 CM Logon、Manifest Request Code、Manifest 获取/解析、Depot Key、VZstd chunk 解码、size/CRC32/Adler32 校验、文件组装、SHA-1 和 staged write 全部成功。此结果只证明该公开样本，不代表 STS2。
- STS2 AppID/DepotID `2868840`、ManifestID `6635831939682559514`、branch `public` 的匿名 Manifest Request Code 仍返回 `EResult=15 (AccessDenied)`；未获取 manifest request code，未开始 STS2 manifest/chunk 下载。不要绕过授权或复用他人会话。
- Run 196 IPA artifact：ID `15684862480`，大小 `737767` bytes，artifact ZIP SHA-256 `d0febb7b611a7c6b0c2f1eadd50cc485aa694647b7d8475fcc6ffe4c0e5ffeb4`，保留至 2026-12-10。下载地址：<https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47034647252/artifacts/15684862480>。未签名、未实机验证。
- 下一步：不再重复测试 `browsefilter=trend`。应调查 Steam 当前 Workshop 页面实际生成的查询参数组合，逐项比较 `browsesort`、`actualsort`、`section`、可能的筛选参数与排序值；每次只改变一个变量，记录完整前十 ID，再对候选结果做元数据核验。还需检查页面排序和详情元数据的采样时间差及并列时间戳。未有明确证据前，不改正式参数、不在客户端伪造排序。


## 2026-12-03 — Run 197：Workshop 排序参数矩阵与最新构建

- 代码提交：`43d626b8704f56c204f04e798415d1cee5a346aa`；Actions Run 197：`47035570960`，job `144010787407`，结果 `success`。
- Xcode 26.6 generic iOS Release build 成功；自动化 smoke-test 步骤成功；本地 HTTP 下载进度/取消步骤成功；Steam 目录、PICS、匿名 CM、STS2 manifest 和 Workshop 在线探测均执行完成；unsigned IPA 打包、上传成功。
- 新增排序参数矩阵只用于 CI 在线诊断，未修改 App 正式请求参数。对 `mostSubscribed` 与 `recentlyUpdated` 各比较四种变体：
  - `browsefilter_trend`：与 baseline 前 10 个 PublishedFileID 完全相同（两种 sort 均 `sameTop10AsCurrent=true`）。
  - `browsesort_only`：与 baseline 前 10 个 ID 完全相同（两种 sort 均 true）。
  - `without_section`：与 baseline 前 10 个 ID 完全相同（两种 sort 均 true）。
  - `actualsort_only`：两种 sort 均变成与当前 trending7Days 相同的前 10 个 ID（`3847749746,3845211404,3847110148,3847215646,3846346496,3847225139,3848453998,3847941496,3845260588,3847700108`），与各自 baseline 不同。
- 这组结果支持一个有限结论：在当前 STS2 页面查询中，`browsesort` 是维持两种目标排序结果的关键参数；仅保留 `actualsort` 不足以维持目标排序，而额外添加 `browsefilter=trend` 或移除 `section` 都没有改变前 10 项。它尚不能解释 Steam 为什么返回的订阅数/更新时间元数据与列表顺序不一致，也不能证明所有 AppID 都遵循相同逻辑。
- baseline 在线探测：五种 sort 均返回 30 项且有下一页；五种前十顺序互不相同。mostSubscribed 的 `subscriptions` 字段 10/10 存在但未严格递减（`1095276,897959,471319,325134,326401,313950,324553,278310,255211,221689`）；recentlyUpdated 的 `time_updated` 10/10 存在但未严格递减（`1796271997,1796271411,1796271378,1796271413,1796271412,1796271414,1796271413,1796271411,1796271412,1796271412`）；mostRecent 的 `time_created` 严格递减。排序语义仍未完全验证，不能只凭列表不同认定排序正确。
- STS2 AppID/DepotID `2868840`、ManifestID `6635831939682559514`、branch `public` 的匿名 Manifest Request Code 仍被 Steam 以 `EResult=15 (AccessDenied)` 拒绝；没有 manifest/chunk 下载。继续尊重 Steam 授权边界，不重试绕过。
- 通用公开样本 `646570 / 3677098410` 的 details 在线请求成功（`result=1`、`visibility=0`、`banned=0`）；本次 Run 197 的日志未将该次流程报告为完整端到端下载成功，不应把旧 run 的成功结果误记为本次新验证。
- unsigned IPA artifact：ID `15686325467`，大小 737,795 bytes，ZIP SHA-256 `51e9a984376c7158c6579240c0515f44e1b91eeced9ea12ec77b502876818537`，保留至 2026-12-10 04:31:56 UTC。下载地址：<https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47035570960/artifacts/15686325467>。未签名，未进行 iPad 实机验证。
- 下一步：保留正式参数不变；调查 Steam 页面实际排序参数与服务端排序结果的关系，重点确认 `browsesort` 对所有目标排序的映射，并针对 `subscriptions` / `time_updated` 非递减问题采集同一批 ID 的详情元数据与时间戳，避免把数据快照时差、并列值或字段语义误判为排序错误。之后优先推动用户侧 iPad 安装验证。


## 2026-12-03 — Run 198：移除冗余 actualsort 后验证

- 代码提交：`a2c0ef856431f43269063d07352906281604b86c`；Actions Run 198：`47036446832`，job `144013722785`，结果 `success`。
- 正式 Workshop browse 请求移除了 `actualsort`，保留 `browsesort`、`section=readytouseitems`、`appid`、`searchtext`、`childpublishedfileid`、语言、分页和每页数量等原参数。Run197 参数矩阵已证明：`browsesort` 单独存在与 baseline 前十 ID 一致；`actualsort` 单独存在会退回 trending7Days 前十 ID。Run198 实际请求验证五种 sort 均成功返回 30 项、hasNextPage=true，五种前十顺序互不相同。
- 构建与测试：Xcode 26.6 generic iOS Release build 成功；39 项 smoke tests 通过；本地 HTTP 下载进度与取消验证通过；unsigned IPA 打包及上传成功。
- Run198 最新 sort 前十 ID：
  - trending7Days：`3847749746,3845211404,3847110148,3847215646,3846346496,3847225139,3848453998,3847941496,3845260588,3847700108`
  - trending30Days：`3843957561,3833267664,3839332861,3841981500,3839934327,3801467393,3838432138,3841341540,3835187613,3847749746`
  - mostSubscribed：`3737335127,3747602295,3747501308,3737322022,3748603697,3747497501,3747526103,3748331824,3749708876,3747952763`
  - recentlyUpdated：`3842857277,3849909692,3848546237,3846128886,3846033589,3845481869,3843563400,3827736489,3826059674,3823009966`
  - mostRecent：`3849933237,3849909692,3849892430,3849880394,3849870011,3849869901,3849771707,3849760697,3849755840,3849743831`
- 详情元数据仍存在排序指标不完全递减的现象：mostSubscribed 的 `subscriptions` 为 10/10，但 `descending=false`；recentlyUpdated 的 `time_updated` 为 10/10，但 `descending=false`；mostRecent 的 `time_created` 严格递减。现阶段不能据此断言 Steam 的浏览排序失效；需要区分服务端索引排序字段、详情 API 字段语义、缓存/采样时间差和并列值。
- 在线下载验证：通用公开样本 AppID `646570` / PublishedFileID `3677098410` 本次再次完成 Steam details、匿名 CM manifest request code、manifest、Depot Key、VZstd chunk decode、完整性校验、SHA-1、staged write，`files=1`。STS2 AppID/DepotID `2868840` / ManifestID `6635831939682559514` / public branch 的匿名 Manifest Request Code 仍返回 `EResult=15 (AccessDenied)`，没有 manifest/chunks。
- unsigned IPA artifact：ID `15684913824`，大小 737,669 bytes，SHA-256 `d2450ad80fa292ce83d84948ef100231eb45b3c2ec8f0d87188c436b1afaf07c`，保留至 2026-12-10 04:37:17 UTC。地址：<https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47036446832/artifacts/15684913824>。未签名、未实机验证。
- 下一步：排序请求参数已简化，避免继续重复验证已证实的参数。优先分析 Steam 详情 API 的 `subscriptions` / `time_updated` 是否等价于浏览页内部排序字段；必要时对 30 项列表而非仅前十项采集指标。STS2 Manifest 授权问题继续保留为独立阻塞，不尝试绕过 Steam 权限。


## 2026-12-03 — Run 200：SSR 排序字段探针首次成功

- Run 200：`47037198349`，代码提交 `eaca031dc82525a6b72c8f097848b77a28d153f8`，job `144016371525`，overall success。
- Xcode 26.6 generic iOS Release build 成功；39 项 smoke tests 通过；本地 HTTP 下载进度/取消验证通过；五种 Workshop sort 均返回 30 项、hasNextPage=true，前十顺序 5/5 不同；unsigned IPA 打包及上传成功。
- SSR 正则修正后，首次成功读取 Steam 页面 `valve-ssr-data` 的 `renderContext.queryData`。结果对象 keys 包含 `subscriptions`、`lifetime_subscriptions`、`lifetime_favorited`、`time_updated`、`time_created`、`views`、`favorited` 等。此前探针未把 `lifetime_subscriptions` 纳入候选值比较，这是继续核对“最受订阅”排序的关键遗漏。
- 当前 SSR 结果中，mostSubscribed 前十的 `subscriptions` 为 `1095345,898010,471327,325143,326412,313957,324573,278316,255238,221695`，并非严格递减；但 `lifetime_subscriptions` 字段虽存在，Run200 尚未输出其数值，因此目前仍不能判断排序是否按该字段。
- recentlyUpdated 前十 SSR `time_updated` 值为 `1796272861,1796272845,1796272689,1796272642,1796272528,1796272270,1796272271,1796272270,1796272271,1796272270`。差异集中在末尾约 1 秒，可能涉及秒级时间戳并列/更新竞争；不能简单认定排序失效，下一轮会直接在同一 SSR 快照内检查。
- 详情 API 与 SSR 的 subscriptions 数值相差约 1–2，说明两次读取并非完全同一快照；后续排序判断优先使用 SSR 同一响应里的字段，避免混用请求时间。
- 参数矩阵维持既有结论：`browsesort` 单独存在与 baseline 前十相同；仅 `actualsort` 会退回 trending7Days；`browsefilter=trend` 和移除 section 不改变前十。正式请求仍只保留 `browsesort`。
- STS2 anonymous Manifest Request Code 仍返回 `EResult=15 (AccessDenied)`，未获取 manifest/chunks；不绕过 Steam 授权。
- unsigned IPA artifact：ID `15685799652`，大小 737,669 bytes，artifact ZIP SHA-256 `484fecb052489e45528f13cfa7c1cac0860ba2450f243fa1666d9b32b15b8e0b`，下载地址：<https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47037198349/artifacts/15685799652>。未签名、未进行 iPad 实机验证。
- 下一步：扩展 SSR 探针，直接输出同一响应前十项的 `subscriptions`、`lifetime_subscriptions`、`lifetime_favorited`、`time_updated`、`time_created` 是否递减；以同一 SSR 快照为准，之后再决定是否需要调整排序参数。不要根据详情 API 的单独字段推断 Steam 页面内部排序字段。


## 2026-12-03 — Run 201：同一 SSR 快照排序字段结果

- Run 201：`47037913982`，提交 `735e128b60e0623e5d3db52afaa3dfba6758ac95`，job `144018669958`，overall success。Xcode 26.6 iOS Release 构建成功；39 项测试通过；本地 HTTP 下载进度/取消验证通过；五种 Workshop sort 均返回 30 项且有下一页；unsigned IPA 打包上传成功。
- SSR 诊断首次直接拿到页面内部字段。mostSubscribed 前十的 `subscriptions` 并非递减（`1095365,898030,471335,325150,326420,313960,324575,278316,255245,221696`），但 `lifetime_subscriptions` 严格递减（`1315530,1067871,652604,462334,445961,416114,407231,360601,360233,350621`）。这强烈支持 Steam 页面排序使用累计订阅量，而不是当前 `subscriptions`。这是当前样本的强证据，不应外推所有 AppID。
- 同一 SSR 快照中，recentlyUpdated 的 `time_updated` 前十为 `1796273161,1796273162,1796273090,1796272861,1796272845,1796272689,1796272642,1796272528,1796272270,1796272271`，出现两处局部逆序；因此不能称为严格按该字段降序。可能是秒级时间戳并列附近的索引/刷新时序，也可能实际排序指标不同，尚未证实。
- mostSubscribed 的 `lifetime_favorited` 并非递减；recentlyUpdated 的 `time_created` 也并非递减。mostRecent 的 `time_created` 仍严格递减。
- Run 201 artifact：ID `15686596264`，737,669 bytes，SHA-256 `68dedd5e00e04275b60ae4f1dad2aa7e8ed9a3fa55626e60d6be20c0e6b50c58`，链接 <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47037913982/artifacts/15686596264>。未签名、未实机验证。
- 下一步：将同一 SSR 快照的排序单调性检查从前十扩展到全部 30 项，分别输出递减/递增判断与完整数值。若累计订阅量仍严格递减，可将 mostSubscribed 视为已获得字段级验证；recentlyUpdated 若仍有逆序，再单独研究其内部索引语义。正式 App 请求参数暂不变。


## 2026-12-03 — Run 202：SSR 完整 30 项排序核验

- Run 202：`47038345748`，代码提交 `b9ff6da3cf5203ae03f5aae1567a19b812ec646e`，job `144020118749`，overall success。Xcode 26.6 generic iOS Release build 成功；39 项 smoke tests 通过；本地 HTTP 下载进度/取消验证通过；Steam 在线探测步骤完成；unsigned IPA 打包和上传成功。
- 五种 Workshop sort 均返回 30 项且 `hasNextPage=true`，前十 ID 顺序 5/5 不同。当前正式请求参数继续只使用 `browsesort`，本轮未改动生产排序逻辑。
- 同一 SSR 快照对 mostSubscribed 全部 30 项的字段核验：
  - `subscriptions`：不递减也不递增，不能解释页面排序。
  - `lifetime_subscriptions`：前 30 项整体呈明显递减趋势，但并非严格递减；第 26/27 项出现 `176508 → 176511` 的小幅逆序，其余主体序列持续下降。因此它比 `subscriptions` 更接近页面排序指标，但仍不能称为严格字段级证明。
  - `lifetime_favorited`：多处逆序，不符合列表顺序。
- 同一 SSR 快照对 recentlyUpdated 全部 30 项：
  - `time_updated` 不严格递减，局部值集中在相同秒或相邻秒（例如 `1796272270/1796272271`、`1796271411–1796271414`），说明秒级整数时间戳不足以完全重建内部排序；不能据此断言服务端排序错误。
  - `time_created` 明显不符合该列表顺序。
- 当前较稳妥结论：mostSubscribed 的内部排序可能使用比当前 `subscriptions` 更接近 `lifetime_subscriptions` 的累计指标，但单一 30 项快照仍有一处逆序，尚未证实具体排序键；recentlyUpdated 也不能仅靠 SSR 的秒级 `time_updated` 完全解释。保持现有正式参数，不在客户端二次排序、不伪造排序结果。
- `baselib` 查询诊断：返回 30 项且有下一页；抽查前 10 项详情 API 均成功，完整描述 10/10 命中关键词，标题 0/10、标签 0/10、短简介仅部分命中。维持结论：Steam 搜索可命中完整描述，不能只按标题/标签/短简介本地过滤。
- 参数矩阵再次确认：`browsefilter=trend`、仅 `browsesort`、移除 `section` 均与 baseline 前十一致；仅 `actualsort` 会退回与 trending7Days 相同的前十。因此保留正式请求仅 `browsesort`，不再重复已证实的参数试验。
- STS2 匿名 Manifest Request Code 仍为 `EResult=15 (AccessDenied)`；未获取 manifest/chunks。此状态是访问控制结果，不绕过、不复用他人凭据。
- Run 202 unsigned IPA artifact：ID `15687810852`，737,669 bytes，artifact ZIP SHA-256 `7fd82beb7d297b77bea5660cee1559992716f8b1371833061f8fc7ccdf2fdc34`，链接 <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47038345748/artifacts/15687810852>。保留至 2026-12-10；未签名、未进行 iPad 实机验证。
- 下一步：不再为 mostSubscribed/recentlyUpdated 盲目增加同类字段输出。若继续研究排序，应找同一页面实际请求的服务端排序定义或可重复的多快照证据；优先推进 iPad 对当前 IPA 的搜索、分页、详情、下载与导出实测。通用公开样本的下载能力与 STS2 的访问拒绝应继续分开记录。


## 2026-12-03 — Search request state hardening

- Review found that the search TextField's keyboard submit path remained active while a request was in flight. Although the search button and sort picker were disabled, keyboard submission could start overlapping requests; response timing could then overwrite the displayed results with an older query.
- Added a main-actor in-flight guard to ignore overlapping browse requests.
- A page-1 search now clears the previous result set and pagination flag immediately. If the new query fails, stale results from the previous query are not left visible as though they belong to the new query.
- This is a narrow UI state fix. Steam request parameters, server result ordering, parsers, and download behavior are unchanged.
- Validation required: current iOS Release build and all smoke/integration checks. Physical iPad keyboard/network behavior remains unverified until device testing.


## 2026-12-03 — Run 203 validation and search-input consistency

- Run 203：`47051622376`，HEAD `fece5817eaeb2a9c3c67531e5270ad8081909230`，job `144064709757`，overall success。Xcode iOS Release build succeeded；39 smoke tests passed；local HTTP progress/cancellation checks passed；Steam online probes completed；unsigned IPA artifact uploaded。
- Live STS2 Workshop browse returned 30 items and `hasNextPage=true` for all five configured sorts: trending 7 days, trending 30 days, most subscribed, recently updated, and most recent. Each returned a distinct first-page ordering. Existing production sort parameters remain unchanged.
- Run 203 unsigned IPA artifact: ID `15693272861`, 738,102 bytes, artifact ZIP SHA-256 `8b12232cc30c1d7b778aba8a52ccb8497cd1311b3dda52b7e61aaec796d3eda4`; link <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47051622376/artifacts/15693272861>. Unsigned; not installed or tested on a physical iPad.
- STS2 anonymous Manifest Request Code still returns `EResult=15 (AccessDenied)`; no manifest/chunks downloaded and no access control bypass attempted.
- Further UI review found AppID and search query fields remained editable during an active browse request. This could display results for the captured old query while the visible fields had already changed. Disable both inputs during browse requests, matching the existing disabled sort picker and search button. No network, sorting, parser, or download behavior change.
- PR #2 remains open and draft; GitHub reports mergeable/clean. Do not merge without explicit user authorization.


## 2026-12-03 — Lookup interaction state hardening

- Review found that Workshop result-row “查看” buttons remained active while a details lookup was in progress. A second tap could replace the visible AppID/PublishedFileID inputs while the first request was still completing, leaving the form and returned detail sheet out of sync.
- Added an in-flight guard inside `lookupItem()` and disabled result-row lookup actions while browsing or looking up.
- Disabled AppID and PublishedFileID text inputs during an active details lookup so the displayed identifiers remain consistent with the request in flight.
- No Steam request parameters, search behavior, detail parsing, download queue, or authorization behavior changed.
- Validation required: iOS Release build and existing smoke/integration checks. Physical iPad interaction remains unverified.


## 2026-12-03 — Workshop description BBCode normalization

- User reported raw BBCode fragments such as [h2], [hr], [url], and [img] appearing in the full description.
- Root cause: the existing plain-text normalizer handled HTML tags/entities only; Steam Workshop descriptions can contain BBCode and full-width bracket variants.
- Added text-safe normalization for headings, separators, paragraphs, lists, emphasis, links, and image references. Full-width square brackets are normalized before parsing.
- Link targets and image URLs remain visible as plain text; the app does not load remote images or activate links embedded in untrusted descriptions.
- Unknown well-formed BBCode markers are removed while their inner text is preserved; common malformed horizontal-rule fragments are normalized.
- Added smoke coverage for the mixed-format sample and full-width heading tags.
- Validation: Run206 (pagination boundary test addition) succeeded before this change. New BBCode behavior awaits the next CI run and iPad verification.


## 2026-12-03 — Run 207 follow-up: malformed BBCode and test count

- Run 207 (47055176163) succeeded: generic iOS Release build, smoke tests, local HTTP progress/cancellation checks, online probe steps, and unsigned IPA packaging/upload all completed successfully.
- Follow-up review found the sample input already included `[hr]l/hr]`, but the test asserted only that a separator existed; it did not assert that the malformed trailing fragment was removed. The prior cleanup regex could not match `l/hr]` because its leading letter prevented the negative lookbehind from matching at the slash.
- Tightened malformed horizontal-rule recovery to handle the orphan fragment and added a regression assertion that `l/hr]` does not remain in the rendered description.
- Corrected the smoke-test success message from 39 to 41, matching the number of test invocations in the runner.
- Follow-up validation required: new CI run. IPA remains unsigned and has not been verified on a physical iPad.

 
## 2026-12-03 — Workshop browse metrics surfaced

- Added optional SSR-backed metrics to browse items: lifetime unique subscriptions, lifetime favorites, and views.
- Browse rows display these as “累计订阅 / 累计收藏 / 浏览” when Steam supplies them. The app does not label subscriptions as downloads: the public SSR payload does not expose a confirmed download-count field.
- Missing metric fields remain nil, preserving compatibility with legacy HTML results and partial SSR records. No client-side reordering is performed; Steam's server result order remains authoritative.
- Added parser smoke assertions for numeric metric extraction and missing-field behavior.
- Validation required: CI build and smoke tests. Counts are informational only and do not imply a new server-side sort option.


## 2026-12-03 — Run 209: Workshop metrics display

- Current branch HEAD: `d01a33902474f84658437ee43b98f7f9fac02d32`; commit message: `feat: show Steam Workshop popularity metrics`.
- Actions Run 209: `47056767866`, result success. Xcode iOS Release build succeeded; **41 smoke tests passed**; local HTTP progress/cancellation checks passed; Steam online probe steps completed; unsigned IPA packaging/upload succeeded.
- Run 209 artifact: `15694049398`, 743,980 bytes; artifact ZIP SHA-256 `49f88598c8159ae945ea274cb449e0655b2372a0924c07927f734f12534625c6`; link <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47056767866/artifacts/15694049398>. Unsigned; not installed or tested on a physical iPad.
- Added optional SSR metrics to browse rows: `lifetime_subscriptions` displayed as 累计订阅, `lifetime_favorited` as 累计收藏, and `views` as 浏览. Missing fields remain nil; no fallback zero is invented. No client-side reordering is performed.
- Live STS2 Workshop browse probe returned 30 items and `hasNextPage=true` for all five configured sorts: trending 7 days, trending 30 days, most subscribed, recently updated, and most recent. Each produced a distinct top-ten order.
- The 30-item `mostSubscribed` SSR snapshot was strictly descending by `lifetime_subscriptions`; the same list was not monotonic by `subscriptions` or `lifetime_favorited`. This supports using `lifetime_subscriptions` as the display metric, but does not establish a download-count field or new sort option.
- `recentlyUpdated` SSR `time_updated` values still contain local inversions; do not client-sort or claim the timestamp field fully explains the server ordering.
- STS2 PICS AppInfo successfully resolved `workshopdepot=2868840`; anonymous CM LogonResponse was accepted. The subsequent `ContentServerDirectory.GetManifestRequestCode#1` was rejected with `EResult=15 (AccessDenied)`. No STS2 manifest/chunks were obtained. This remains an access-control boundary, not a reason to retry with other users' credentials or bypass it.
- Public query diagnostic for `baselib` returned 30 items; in the first ten inspected details, full descriptions matched the query while titles/tags often did not. Preserve full-description-aware search semantics; do not replace with title-only filtering.
- Run 209 confirms build/tests and the listed online probe observations only. It does not verify UI rendering, IPA signing, iPad installation, or STS2 UGC download.


## 2026-12-03 — Run 210/211：指标边界测试与窄屏显示修正

- Run 210（Actions `47057905917`，代码提交 `ae3055610b84b4edffcad551db275611ffec8aa9`）成功。新增 SSR metrics 边界覆盖：正常整数、numeric string、异常字符串、负数和字段完全缺失；41 项 smoke tests、generic iOS Release build、本地 HTTP 下载进度/取消验证均通过。
- Run 211（Actions `47058425082`，代码提交 `8273b636e633d00e9271ec66a442e48c4f6e7d25`）成功。修复 Workshop 浏览列表热度指标在窄屏下被单行截断的问题：指标文本允许最多两行并按内容扩展高度；不改变指标来源、含义或排序逻辑。
- Run 211 的 41 项 smoke tests、Xcode iOS Release build、本地 HTTP 进度/取消验证均通过；在线探测步骤完成；unsigned IPA 已上传。
- Run 211 artifact：ID `15696046455`，744,461 bytes；artifact ZIP SHA-256 `34f655b420ee8a0b5a7ca1396d9fc4f6d5bb96e41457d53319756c61b6551eef`；链接 <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47058425082/artifacts/15696046455>。未签名、未进行 iPad 实机验证。
- Run 210/211 的 STS2 匿名 Manifest Request Code 均仍返回 `EResult=15 (AccessDenied)`；未获取 STS2 manifest/chunks。CI 的在线探测步骤成功执行，不代表 STS2 内容授权成功。
- 当前分支应用代码 HEAD：`8273b636e633d00e9271ec66a442e48c4f6e7d25`。README 与本文件此次更新仅为文档同步；文档路径被 workflow 的 `paths-ignore` 排除，不会触发 iOS 构建。
- 下一步优先级仍是使用合法签名在 iPad 实测列表布局、浏览/搜索/分页、详情简介、下载、队列、历史和分享；同时将 STS2 AccessDenied 保持为明确阻塞，不尝试绕过。


## 12. 当前状态补记（2026-12-03 07:54 UTC）

- 当前应用代码提交：`62d10d24861bcce552c6eda2d96486394126cfb9`，父提交为 Run 213 已验证代码 `ae2c6b3e4d5463818b630b948ee9bb44cc9aa895`。
- Run 213：Actions ID `47060630828`，成功。Xcode generic iOS Release build 成功；42 项 smoke tests 通过；直接下载进度/取消本地 HTTP 集成测试通过；unsigned IPA 上传成功。Artifact ID `15697537428`，ZIP 751,598 bytes，SHA-256 `2b7aafe07e9b09993f7982a76958ea8db893647b9220d90e98b49b0769fc0dbb`。
- Run 213 的任务删除、中文简介 fallback、详情按钮状态逻辑均已包含在对应应用代码提交 `ae2c6b3e...` 中；该版本未做 iPad 实机验证。
- Run 214：Actions ID `47061548105`，验证应用代码提交 `62d10d24861bcce552c6eda2d96486394126cfb9`，结果 success。Xcode Release build、42 项 smoke tests、本地 HTTP direct-download progress/cancel/status/limit tests、在线探测步骤、unsigned IPA package/upload 均成功。
- Run 214 IPA artifact ID `15697621912`，artifact ZIP 761,537 bytes，SHA-256 `f50a2d33962710f58b824f1a0fea6f0851e563bee87d281c53c498a162118dc7`；链接 <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47061548105/artifacts/15697621912>。未签名，未安装或实测。
- 提交 `62d10d2486...` 的 UI 修复：详情弹窗根据 AppID + PublishedFileID 查找最近任务；显示排队、运行、完成、失败、取消、中断状态；失败信息显示在弹窗内；运行时把下载阶段、详情和进度条放入弹窗，并在弹窗内提供取消按钮。失败/取消/中断任务可再次下载。CI 已通过，但 SwiftUI 运行时交互仍需实机验收。
- STS2 在线 Workshop browse probe：五种排序 `trending7Days`、`trending30Days`、`mostSubscribed`、`recentlyUpdated`、`mostRecent` 均返回 30 项和下一页标志，前十项顺序各不相同。SSR `lifetime_subscriptions` 在 `mostSubscribed` 结果中 30/30 降序；`subscriptions` 是当前订阅量，不应误认为累计订阅排序指标。收藏量/浏览量目前只展示，不添加未经验证的排序。
- STS2 AppID `2868840` / DepotID `2868840` / ManifestID `6635831939682559514` 的匿名 Manifest Request Code 仍被 Steam 以 `EResult=15 (AccessDenied)` 拒绝。匿名 CM 登录与公开 AppInfo 成功，不能推导出 manifest 授权成功；不绕过。
- 已知公开样本 AppID `646570` / PublishedFileID `3677098410` 的完整匿名 UGC 下载探测仍成功：manifest、VZstd chunk、文件组装、SHA-1 与暂存写入。
- 仓库元数据再次确认 `private=false` / `visibility=public`。不自行更改可见性；提醒用户核对公开仓库历史、日志和内容是否包含密钥或私人数据。
- PR #2 仍为 Draft / Open，未合并。未做 iPad 实机验证。
- 下一步：用用户自己的合法签名方式安装 Run 214 IPA，实测弹窗状态与进度显示、取消、失败任务删除/再次下载、中文详情简介、列表分页与文件分享。之后按实机反馈修正。不要把 CI 成功说成实机通过。


## 2026-12-03 — Download deletion behavior correction

- User reported failed-task deletion behaving like retry, no swipe-to-delete for completed downloads, and completed-history deletion leaving local files behind.
- Code review confirmed completed task records are hidden from the task-state section; the visible “已完成” list is backed by a separate history store. Its previous remove(id:) implementation only rewrote download-history.json and never deleted the files listed by relativePaths.
- Added explicit trailing swipe actions for failed/cancelled/interrupted tasks and completed history rows. Retry and delete buttons in the same SwiftUI List row now use borderless style to prevent row button hit-target ambiguity.
- Completed-history deletion now resolves each stored relative path back inside the app Documents directory, deletes regular files, then removes the history record. Missing files are tolerated; paths resolving outside Documents (including external symlinks) are not followed. If file deletion fails, the history record remains so the user can retry.
- Smoke test now asserts deleting a history entry removes its local file while preserving files belonging to other entries.
- Run 220 (`47081921039`) on commit `da029abf56e15ce397e2eca843564df2e581980f` passed: iOS Release build, smoke tests (including completed-file deletion assertions), direct-download progress/cancel tests, Steam probes, unsigned IPA packaging and upload. Artifact ID `15706838056`, ZIP 771,429 bytes, SHA-256 `c0f8e4917a7456915b50e37712d2308af7f0a986e8a481837ff92c054d2c88b5`; artifact expires 2026-12-10. IPA remains unsigned. User's iPad verification on 2026-12-03 confirmed that failed-task deletion does not retry, swipe deletion works for failed and completed rows, and deleting completed history removes its tracked local files. These three high-priority behaviors currently have no known issue. A remaining issue was reported: empty per-download directories stayed behind.


## 2026-12-03 — Remove empty completed-download folders

- The user confirmed the three previously reported high-priority deletion behaviors are now correct on iPad: failed-task delete does not trigger retry; swipe delete works for failed/completed entries; completed-history deletion removes tracked local files.
- Remaining reported defect: after completed-history deletion, empty directories created for that download (including nested directories) remained under Documents/Downloads.
- Cause: history records contain relative file paths, and the removal routine deleted the files but did not prune their now-empty parent directories. Both direct downloads and SteamPipe downloads write under Documents/Downloads/<item-specific-directory>/, with SteamPipe files potentially nested further.
- Fix committed as `a66e77dc87b918cdbfd1bb94901c51fa2d2d387e` (`fix: remove empty folders after deleting downloads`). After deleting the recorded files, the history store now walks their parent directories deepest-first under Documents/Downloads and removes only real empty directories. It does not remove the shared Downloads root, follow symlinks, or recursively delete untracked content. Non-empty directories are preserved.
- Smoke tests now cover nested empty folder cleanup, preservation of the shared Downloads root and an unrelated Steam folder, and preservation of untracked files in a non-empty directory.
- At the time of this note, Run 221 (`47085009775`) for the fix commit was queued; do not call the change CI-verified until that run reports success.

## 2026-12-03 — Run 221/222：空目录清理验证

- Run 221（Actions ID `47085009775`）失败原因已确认：iOS Release build 成功，失败发生在 smoke test 的旧路径断言。测试 fixture 已改为嵌套路径 `Downloads/CatStation/Assets/Icons/cat-mod.zip`，但一处断言仍期待旧路径 `Downloads/CatStation/cat-mod.zip`；这不是空目录清理实现的运行失败。
- 在提交 `aced776abd8e096e83baae3b43eead204363144f`（`test: update nested download history path expectation`）中修正该断言。
- Run 222（Actions ID `47086600621`，HEAD `aced776abd8e096e83baae3b43eead204363144f`）结果 `success`。generic iOS Release build、Steam depot manifest parser smoke tests、direct-download progress/cancellation tests、Steam 在线探测步骤、unsigned IPA package/upload 全部完成成功。
- Run 222 unsigned IPA artifact：ID `15709586134`，名称 `WorkshopDownloader-unsigned-IPA`，artifact ZIP 780,460 bytes，SHA-256 `86efa68e3d1ab7fc3161113436f12ceed33fe30f4c5310937ad95c0e4f1c9fd7`；链接 <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47086600621/artifacts/15709586134>；到期时间 2026-12-10 10:31:21 UTC。该 IPA 未签名。
- CI 已验证空目录清理相关 smoke tests：深层空目录会被清理，共享 Downloads 根目录和无关 Steam 目录保留；含未记录文件的非空目录不会被误删。
- **仍待 iPad 实机验收**：安装并测试删除已完成下载后，条目专属空目录及多层子目录是否实际消失；同时确认非空目录/其他下载内容不受影响。CI 通过不等于 iPad 实测通过。
- PR #2 仍为 Draft/Open，未合并。


## 2026-12-06 — Run #400 与下载反馈收尾

- 当前默认分支 `main` HEAD 为 `f01900b5d8be74e34fc3ac2f611a430ef0d77e97`。开发分支 `feat/pics-workshop-depot-integrated` 已由 `ae99b122...` 更新至 `ba59a14e7f111755fb3d9e5ffc06b5a6b709315b`；PR #2 仍 Draft/Open，未合并。
- Run #400（Actions ID `47648172475`，HEAD `ae99b122...`）结果 `success`：Xcode generic iOS Release build 成功、66 项 smoke tests 通过、本地 HTTP 直链进度/取消集成测试通过、Steam/STS2/补给站在线探测步骤完成、unsigned IPA package/upload 成功。
- Run #400 artifact：`WorkshopDownloader-unsigned-IPA`，ID `15986344137`，大小 1,050,109 bytes，ZIP SHA-256 `0d9352b79573b7689b376ee95234d7b7b21d6dc533ff16ceaad740d60879f14d`，到期 `2026-12-13T12:17:42Z`。IPA 未签名。
- 用户反馈最新版本的下载进度与完成提示现在表现正常。当前代码在下载页显示运行任务进度/阶段/详情/取消入口，结果通过 alert 和“最近一次任务结果”保留；Steam 与补给站详情 sheet 也有对应进度和结果提示。
- Run #400 的 STS2 Steam Manifest 探测：请求 6 个条目，5 个具备 Manifest metadata；5 个请求均返回 `EResult=15 (AccessDenied)`，未获取这些 STS2 样本的 Manifest/Chunks。匿名 Steam CM 登录与公开 AppInfo 可用，不代表下载授权通过。
- Run #400 的补给站在线目录返回 30 项并支持下一页，所测详情身份匹配，下载描述符身份匹配且模式为 UGC，存在 Manifest/Depot 元数据和 8 个校验端点。**手动真实 CDN UGC 传输步骤为 `skipped`；目前 UGC/DIRECT 传输端到端仍只有本地模拟 HTTP fixture 验证。**
- 本轮工程收尾：设置页补给站状态从旧的“待核实接入”改为“已接入（目录/详情/UGC/DIRECT，实机待验）”；Steam 普通直链下载现在把详情 API 的 `item.fileSize` 传给 DownloadManager，使其校验响应/实际下载字节数。此改动需由本轮提交的 CI 再次验证。
- 仓库可见性当前为 Public，GitHub 仓库 license 元数据为空。项目许可证尚未指定；公开仓库提交前继续检查是否包含密钥、token、Cookie、账号数据或私人日志。
- 尚未实现：Mod 版本/更新检测、依赖识别、合集管理、批量下载、暂停/断点续传、并行下载、VZd/VSZd 增量补丁；猫站未作为独立来源接入。
- 下一最小可验证任务：检查本轮 CI；随后在获得明确测试条目 ID 且符合服务条款/作者许可时，手动运行补给站 UGC 真实传输探针并核对文件清单、字节数及校验结果。不要把 workflow 中 `Skipped` 的步骤写成通过。

- 本轮收尾提交 `ba59a14e7f111755fb3d9e5ffc06b5a6b709315b` 的 Run #401（Actions ID `47650332616`）正在执行；Run #400 仍是最近一次完整成功验证，但不覆盖 ba59a14 的新增文件大小参数传递。检查 Run #401 结果后再更新验证状态。README 已区分最近成功的 Run #400 与当前进行中的 Run #401。


## 2026-12-06 — Run #401 完成与导出缺口复核

- 应用代码提交 `ba59a14e7f111755fb3d9e5ffc06b5a6b709315b` 对应 Run #401（Actions ID `47650332616`）已完成，结果 `success`。Xcode generic iOS Release build 成功；66 项 smoke tests 通过；本地 HTTP 直链进度/取消集成测试通过；Steam、STS2 Workshop、补给站目录/详情/下载描述符在线探测步骤完成；unsigned IPA package/upload 成功。
- Run #401 artifact：`WorkshopDownloader-unsigned-IPA`，ID `15988600527`，大小 1,049,958 bytes，ZIP SHA-256 `4e4c7c7ef5400d744bb9dd005a0947c47333ebdd936431161378f1c7d1f9b681`，到期 `2026-12-13T12:41:17Z`。IPA 未签名。
- 本轮代码变更通过 CI：Steam 普通直链 handler 将 `item.fileSize` 传入 DownloadManager；设置页补给站状态已修正为“已接入（目录/详情/UGC/DIRECT，实机待验）”。
- Run #401 STS2 Steam Manifest 请求：6 个样本请求中 5 个具备 Manifest metadata，5 个请求均返回 `EResult=15 (AccessDenied)`，未获取这些 STS2 样本的 Manifest/Chunks。
- Run #401 补给站在线结果：目录 30 项、`hasNextPage=true`、`totalCount=6515`；所测详情身份匹配；描述符身份匹配、模式为 UGC，存在 Manifest/Depot 元数据和 8 个校验端点。手动真实 CDN UGC 文件传输步骤仍为 `skipped`，本轮没有真实文件下载结果。
- 下载历史 UI 复核发现：每条记录只展示 `relativePaths.prefix(3)` 的逐文件 ShareLink；超过 3 个文件只显示数量，没有整目录或 ZIP 导出。这是完整 Mod 转移体验的明确缺口，后续应实现并对多层相对路径、文件数量和大文件做测试。
- 用户已反馈最新版本的下载进度与完成提示表现正常；不得将这一项扩大解释为完整 iPad 回归全部通过。
- 当前 PR 分支 HEAD 为文档提交 `05dadb991148df77c81207c389eba550380c6f76`，其中应用代码头为 `ba59a14...`。PR #2 仍 Draft/Open，未合并。默认分支 main 仍为 `f01900b...`。
- 仓库当前可见性为 Public，license 元数据为空。下一最小任务：手动运行 workflow_dispatch 的补给站 UGC 真实传输探针（默认条目 `3847749746`，仍需符合服务条款/作者许可）；取得真实下载结果后核对文件清单、实际大小、SHA-1 和目录结构。随后实现整目录/ZIP 导出。


## 2026-12-06 — 完整 Mod ZIP 导出实现与 Run #405

- 本轮修复此前已知的多文件导出缺口：下载历史条目增加“导出完整 Mod ZIP”，打包完成后通过 iOS ShareLink/系统分享面板导出；此前前 3 个文件的逐文件 ShareLink 保留。
- 新增 `WorkshopDownloader/Core/Downloads/DownloadArchiveExporter.swift`。采用 ZIP STORE（不压缩）和流式读写（1 MiB buffer），避免将完整 DLL/PCK/资源文件读入内存。打包前计算 CRC32，写入期间重新校验字节数和 CRC32；发现文件变化即停止并删除不完整归档。
- ZIP 内去掉应用私有的 `Downloads/<item folder>/` 前缀，保留 Mod 自身目录结构和 UTF-8 文件名。只接受同一下载目录中的历史追踪普通文件，拒绝 traversal、symlink、跨下载目录混合打包和超过 2 GiB 的归档。当前 ZIP32、不支持 ZIP64。
- 新增 `testDownloadArchiveExporter`，验证标准 CRC32 向量、系统 `unzip -t`、Python `zipfile.testzip()`、中文路径/entry 集合、JSON/PNG/DLL 原始字节一致、路径穿越、符号链接和大小限制。注意 macOS 系统 `unzip -Z -1` 的中文列表输出受本地字符编码影响，测试已改用 Python zipfile 验证 UTF-8 名称；不要把该终端显示问题误认成 ZIP 内容损坏。
- Run #405（Actions ID `47652081372`，HEAD `46173eec99a0e60e01a7aa13c19570e00eba1cc4`）结果 `success`。Xcode generic iOS Release build、67 项 smoke tests（57 sync + 10 async）、本地 HTTP 直链进度/取消集成测试、Steam/STS2/补给站在线探测、unsigned IPA packaging/upload 均成功。ZIP 新测试在 smoke suite 的重复执行轮次里均 PASS。
- Run #405 artifact：`WorkshopDownloader-unsigned-IPA`，ID `15989245018`，大小 1,081,063 bytes，Artifact ZIP SHA-256 `d50341e6d584dd40ff3e6c2eca95e7baafc29119fdea96bd8bf1b5d6c3cad8ef`，到期 `2026-12-13T12:58:53Z`。IPA 未签名。
- Run #405 的 STS2 Steam Manifest 探测仍是 5/5 `EResult=15 (AccessDenied)`。补给站目录/详情/描述符在线探测完成，但真实 CDN UGC 文件传输手动步骤 `skipped`，没有真实传输结果。
- 完整 ZIP 导出尚待 iPad 真机验收：确认 UI 按钮可用、分享面板打开、能存到 Files/传到电脑，并验证真实 Mod 的多文件/中文目录结构。CI 证明 exporter 与合成文件样本工作，不等于真实设备分享行为通过。
- Run #406（Actions ID `47652377508`，HEAD `9e1283f32bac09cc46aafcf492be95e03f22ef71`）只修正 smoke-test 汇总数字从 66 到 67；截至本补记时该 run 仍 in progress，不能记录为 success。Run #405 已验证相同应用代码。
- 当前分支 HEAD 为 `9e1283f32bac09cc46aafcf492be95e03f22ef71`；PR #2 仍 Draft/Open，未合并；main 仍为 `f01900b5d8be74e34fc3ac2f611a430ef0d77e97`。
- 下一项：等 Run #406 完成并同步状态；其后手动运行 workflow_dispatch 的真实 UGC transfer probe（需符合服务条款/作者许可），再做 ZIP 导出 iPad 实测。

## 2026-12-06 — Run #406 最新 HEAD 全部通过

- PR 分支提交 `9e1283f32bac09cc46aafcf492be95e03f22ef71` 对应 Run #406（Actions ID `47652377508`）已完成，结果 `success`。Xcode generic iOS Release build、67 项 smoke tests、本地 HTTP 直链进度/取消集成测试、Steam/STS2/补给站在线探测、unsigned IPA packaging/upload 全部成功。
- Run #406 中 `testDownloadArchiveExporter` 在重复 smoke-test 轮次中均 PASS；汇总文本现在准确报告 67 项测试（57 项同步 + 10 项异步）。
- Run #406 artifact：`WorkshopDownloader-unsigned-IPA`，ID `15988823713`，1,081,063 bytes，Artifact ZIP SHA-256 `ae04ecf6b34a3d496bac69d9a6bc269ef8dbd69dd54ff4f7177285652c1c73a3`，到期 `2026-12-13T13:03:02Z`。IPA 未签名。
- Run #406 STS2 Steam Manifest 探测仍返回 5/5 `EResult=15 (AccessDenied)`；补给站在线目录/详情/描述符探测完成，但手动真实 CDN UGC transfer step `skipped`，本轮无真实 CDN 下载结果。
- 最新应用代码的多文件 Mod ZIP 导出已实现并通过 CI：在下载历史行点击“导出完整 Mod ZIP”，后台流式写入归档，完成后显示“分享完整 ZIP”入口。ZIP 内去掉 App 私有的 Downloads/item 前缀，保留 Mod 目录结构及 UTF-8 中文名；使用 STORE 无压缩 ZIP32，最大 2 GiB；前后 CRC32 校验文件，拒绝不安全路径、符号链接、跨 item 文件和超限包。
- ZIP exporter 具体改动始于 `187fba8d307e90ae0a4aa39963ff567517d91f95`；ZIP 工作流续行修正 `1f19471f64c6275851a3d5d0ad1439a797c6afab`；ZIP entry 比较测试修正 `a2075cfea24b5facc9c2d054ffe2db6caab49cb2`；改用 Python zipfile 处理 UTF-8 ZIP 文件名测试 `46173eec99a0e60e01a7aa13c19570e00eba1cc4`；测试摘要计数修正 `9e1283f32bac09cc46aafcf492be95e03f22ef71`。
- 真机边界：自动化测试验证 exporter 的合成多文件样本，但未验证 iPad ShareLink/Files 流程或任一真实 Mod 导出的最终使用体验。真实补给站 CDN UGC 文件传输也仍待手动运行探针。
- 当前 PR #2 仍 Draft/Open，未合并；main 仍为 `f01900b5d8be74e34fc3ac2f611a430ef0d77e97`。当前工作分支 HEAD 后续会因本次 docs-only 更新变化；应用验证精确对应 Run #406 HEAD `9e1283f...`。
- 下一最小任务：在授权允许前提下手动运行补给站 UGC 真实传输探针；之后使用合法签名 IPA 在 iPad 实测 ZIP 分享面板、Files 导出和完整文件结构。

## 2026-12-06 — Per-entry complete Mod ZIP share-state fix

- iPad acceptance found a cross-entry UI regression: after Mod A finished ZIP export and its row showed “分享完整 ZIP”, exporting Mod B caused Mod A's row to revert to “导出完整 Mod ZIP”.
- Root cause in `WorkshopDownloader/Features/Library/ContentView.swift`: the view stored only one `exportedArchiveEntryID` and one `exportedArchiveURL`. Starting any new export cleared both values, so only the most recently exported history entry could retain a ShareLink.
- Fixed in commit `963d6e2d4cd2e1eb96bff7d4dae3812340ac492b` (`fix: keep completed ZIP shares per Workshop item`). Added `DownloadArchiveExportRegistry`, keyed by `DownloadHistoryEntry.id`, so each completed Mod keeps its own ZIP URL. Starting or completing another Mod's export does not clear earlier ShareLinks.
- When a completed history entry is deleted successfully, its associated temporary ZIP is removed from the registry and best-effort deleted from the temporary directory. Other entries' ZIPs are left untouched.
- Added `testDownloadArchiveExportRegistry`: verifies A remains shareable after B is exported, replacing A does not affect B, and deleting A does not remove B's URL. The smoke-test summary is now 68.
- Run #408 (Actions ID `47654680805`) was triggered by commit `963d6e2...`. At the time of this note, it was still in progress at the generic iOS Release build step; do not mark this fix CI-verified until the run completes successfully. Run #407 success is for the prior commit and does not verify this fix.
- Still requires iPad acceptance: export A, export B, verify both rows retain “分享完整 ZIP”, open each share sheet and confirm each file belongs to the correct PublishedFileID; then delete A and confirm B's share link still works. CI success does not replace this device test.
- PR #2 remains Draft/Open and unmerged. The default branch `main` is not changed by this fix.

## 2026-12-06 — Run #408 success and UGC probe scope correction

- Run #408 (Actions ID `47654680805`) for application commit `963d6e2d4cd2e1eb96bff7d4dae3812340ac492b` completed with `success`: generic iOS Release build, 68 smoke tests, direct-download progress/cancellation integration checks, non-blocking online probes, unsigned IPA packaging/upload. Artifact ID `15990295648`, 1,083,991 bytes, artifact ZIP SHA-256 `c47fb57310d79475560f1f87d5981e6564d80a48c63fe6391315b4fc96f83804`, expires `2026-12-13T13:26:05Z`; IPA is unsigned.
- The user said the cross-Mod ZIP share state now seems okay. Treat the code defect as fixed and CI-verified; do not claim the detailed A/B archive contents or Files export were individually confirmed unless the user reports that explicit check.
- Review of the next mainline task found a scope mismatch: workflow_dispatch description and README documented a 32 MiB total live UGC probe output limit and 8 MiB per manifest/chunk, but `runLiveSupplyStationUGCDownloadProbe` in `Tests/ManifestParserSmokeTests.swift` actually used 128 MiB and printed 128 MiB in fallback diagnostics.
- Fixed in commit `cafd888a98b30fe3f4d1df93827b14e1ba5527dc` (`fix: align live UGC probe with 32 MiB bound`). The probe now uses named constants for a 32 MiB total decoded/output cap and 8 MiB manifest/chunk cap. Added `testLiveSupplyStationProbeBounds`, bringing the smoke suite to 69 tests. The 128 MiB diagnostics were corrected to 32 MiB.
- Run #409 (Actions ID `47655310526`) was triggered by `cafd888...`; at note time it was still in progress at generic iOS Release build. Do not mark `cafd888` CI-verified until this run succeeds. This push-triggered run does not execute the real UGC transfer step; workflow step `Probe selected Spire Supply Station UGC file transfer (manual opt-in)` is restricted to workflow_dispatch and should remain skipped on normal pushes.
- Mainline next task remains real Supply Station UGC end-to-end transfer verification using an explicitly permitted public/test PublishedFileID (workflow default `3847749746`). Verify actual manifest/chunk fetch, decoded output bytes, per-file SHA-1, file count, relative paths and cleanup. The current GitHub connection exposes read and file-write operations but no workflow_dispatch trigger operation; do not claim this manual run was started. The repository owner can start it from Actions → iOS Build → Run workflow, keeping the default ID unless another sample is specifically authorized.
- PR #2 remains Draft/Open and unmerged; main branch remains unchanged.

## Version-detection implementation preflight (2026-12-06; not yet implemented)

- `DownloadHistoryEntry` already has optional `version`, but neither `SteamDownloadTaskHandler.recordCompletedDownload` nor `SupplyStationDownloadTaskHandler` passes a value to `DownloadHistoryStore.record`; current completed history therefore does not preserve a source revision.
- Steam detail parsing currently preserves `file_size`, `hcontent_file` and `consumer_app_id`. `hcontent_file` is already used by this app as the selected Workshop manifest identifier and is a candidate payload-revision token. The detail parser does not currently preserve `time_updated`; the browse SSR parser does expose `time_updated`. Do not make a binary-update decision based only on metadata timestamps, which can move independently of the downloaded payload.
- Supply Station catalog items already decode `updatedAt` and `contentVersion`, and the descriptor also includes `contentVersion` plus manifest identity. The detail UI displays `updatedAt` / `contentVersion`, but the download handler does not persist the descriptor's version into history.
- Before implementing update checks, validate that each source's revision identifier remains stable across repeated reads and changes when payload content changes. For Steam, compare the stored `hcontent_file`/manifest identity rather than using `time_updated` alone. For Supply Station, compare its opaque `contentVersion` together with manifest identity after confirming the service's semantics. Missing/ambiguous identifiers must yield “无法确认版本”, not “已是最新”.
- Planned behavior: store a source-qualified version token at successful download time; add a per-history-entry check action; report “发现新版本 / 未发现新版本 / 无法检测”; never auto-overwrite existing files or silently switch download source. Re-download remains a user-initiated separate task.
- This is the next product feature after the real Supply Station UGC transfer is proven end to end. Do not let version-check UI obscure the current blocking evidence gap: Run #408's manual UGC transfer step was skipped, and Run #409 is a normal push run that skips it too.

## 2026-12-06 — Run #409 completed successfully

- Run #409 (Actions ID `47655310526`) on code/test commit `cafd888a98b30fe3f4d1df93827b14e1ba5527dc` completed with `success`.
- Verified: generic iOS Release build; 69 smoke tests; `testLiveSupplyStationProbeBounds` passed in each smoke-suite execution; direct-download progress/cancellation integration tests; Steam directory/PICS/anonymous CM probes; STS2 browse and authorization probes; Supply Station catalog/detail/descriptor probes; unsigned IPA packaging/upload.
- Artifact ID `15989728595`, 1,083,992 bytes, artifact ZIP SHA-256 `2ec1e68027666b2d695f34c4dab10bdd6f9cd32f131d5fd4c0f78c749968ea6a`, expires `2026-12-13T13:32:57Z`; IPA is unsigned.
- The 32 MiB total output / 8 MiB per-manifest-or-chunk contract is now consistent between workflow description, README and the actual probe constants. The regression test asserts both bounds.
- The manual real UGC CDN transfer step remains `Skipped` in Run #409 because it is only enabled for `workflow_dispatch`. This run proves the probe compiles and its configured bounds are tested; it does **not** prove the live transfer works.
- Current PR #2 is still Draft/Open and unmerged. Main remains unchanged.

## 2026-12-06 — Run #410: first successful real Supply Station UGC transfer

- User manually triggered workflow_dispatch Run #410 (Actions ID `47655813482`) on branch `feat/pics-workshop-depot-integrated`, HEAD `77f319a5781e1c285a2dc07ccff61653ae3c3c75`. The entire run completed `success`; build, 69 smoke tests, live probes, manual UGC transfer and unsigned IPA packaging/upload all succeeded.
- Requested default PublishedFileID `3847749746` was queried first. Its descriptor advertised `1,181,276,194` bytes (~1.18 GB), over the 32 MiB probe cap, so it was not downloaded. Probe selected another public catalog item `3851749171` after checking one detail record; advertised size was `1,706,730` bytes.
- Actual UGC transfer for selected ID `3851749171`: AppID 2868840, DepotID 2868840, ManifestID `2699260170733534171`; Manifest response 621 bytes / extracted payload 516 bytes; parsed 2 files with encrypted filenames and 3 unique chunks; actual saved output `1,706,730` bytes; per-file SHA-1 verification passed. This is the first evidence of a successful real Supply Station CDN UGC end-to-end transfer in the project, not merely descriptor lookup or mock HTTP.
- Important scope: Run #410 does **not** prove that requested ID `3847749746` can be transferred, because its 1.18 GB descriptor exceeded the bounded probe limit and the probe substituted the small catalog sample. It also does not establish compatibility for all Workshop items or DIRECT mode.
- The probe created its output under a unique runner temporary directory and used a best-effort deferred cleanup (`try?`). The success log said `temporaryOutputWillBeRemoved=true`; it did not independently verify post-removal absence. Do not record cleanup as verified from Run #410.
- Run #410 IPA artifact ID `15989604950`, 1,083,992 bytes, artifact ZIP SHA-256 `ce8e94cce5792c9644628f909626efdf79c4762fb1394183a264951bc01408d7`, expires `2026-12-13T13:38:09Z`; IPA unsigned.
- To make cleanup claims evidence-based, commit `759efb845c7352bb6754addaff07d14718b8e830` changes the live probe to explicitly remove the output directory and verify it no longer exists before printing transfer success; the deferred cleanup remains as error fallback. Added `testLiveProbeOutputCleanup`, raising smoke tests from 69 to 70. Run #411 (Actions ID `47657409940`) is triggered by that commit and must complete successfully before this hardening is CI-verified.
- Next: check Run #411; then move to the version-detection feature preflight recorded above. Store source-qualified revision tokens on successful downloads; compare Steam `hcontent_file`/manifest identity and Supply Station `contentVersion` plus manifest identity; ambiguous/missing tokens must report “无法确认版本”. Do not auto-overwrite local files.
- PR #2 remains Draft/Open and unmerged; main branch remains unchanged.
## 2026-12-06 — Run #411: UGC probe output cleanup verified

- Run #411 (Actions ID `47657409940`) on commit `759efb845c7352bb6754addaff07d14718b8e830` completed with `success`: generic iOS Release build, 70 smoke tests, direct-download progress/cancellation checks, online Steam/STS2/Supply Station probes, unsigned IPA packaging/upload.
- New `testLiveProbeOutputCleanup` passed: it creates a nested temporary fixture, calls the same cleanup helper as the live UGC probe, verifies that the temporary root no longer exists, then verifies idempotent cleanup.
- The live UGC probe now explicitly removes its output directory and verifies non-existence before printing its transfer-success line. The `defer` remains a best-effort fallback for failures. This is stronger than Run #410's earlier `temporaryOutputWillBeRemoved=true` claim.
- Run #411 artifact ID `15991276716`, 1,083,992 bytes, artifact ZIP SHA-256 `d8d337a84e937786e3daecc4172de37ca190d3ad42dd10b2967f9760918d2351`, expires `2026-12-13T13:54:00Z`; IPA unsigned.
- The actual live transfer sample remains Run #410 / PublishedFileID `3851749171`; Run #411 was a normal push build and skipped the manual network transfer. Cleanup logic is CI-verified but has not yet been re-run against live transfer after the explicit-cleanup change.
- Next product task: source-qualified download version detection. The current `DownloadHistoryEntry.version` field is unused by both download handlers. Implement token capture at successful download and a read-only per-entry check, with `unknown` as the result when no comparable baseline exists. Never auto-overwrite existing downloads.
## 2026-12-06 — Source-aware Workshop version checks and Run #415

- Feature implementation started in commit `c691b707013025a148757867aa119913aebe5be5`: `DownloadHistoryEntry.version` now carries a compact source-qualified revision token; successful Steam and Supply Station downloads persist it; completed download history rows expose a read-only “检查更新” action. No automatic overwrite is performed.
- Steam token uses `hcontent_file` / Workshop manifest identity as the primary comparison. If a manifest identifier is unavailable, it falls back to Steam's remote `time_updated` watermark. Supply Station token combines its opaque `contentVersion` field and manifest ID; any comparable source field changing is reported as a remote revision-identifier change. Missing token, missing legacy baseline, malformed token, or source mismatch returns `unknown`.
- UI result wording was deliberately changed to “发现远端版本标识或更新时间变化；本地文件未修改，可重新下载后核对内容。” A changed timestamp or opaque version token does not itself prove that the downloaded binary bytes differ. Actual file content remains verified only after re-download using the normal integrity checks.
- The first attempt Run #412 (Actions ID `47657953370`) failed during Release build because Swift requires named arguments to follow the declaration order: both history-record calls placed `version` after `appID`. Fixed by moving `version` before `appID` in commit `a74e7e8a3e656eace5fd588710b2d486dbc98f41`.
- Run #413 (Actions ID `47658112937`) on `a74e7e8...` completed `success`: generic iOS Release build, 71 smoke tests, direct-download progress/cancellation integration, online probes and unsigned IPA packaging/upload. Artifact ID `15991715897`, 1,101,166 bytes, SHA-256 `1be7dfaf63783bee3e70c0b968edbb0c19238c3e1c81b456744b0b44ad0544f9`; IPA unsigned.
- An additional persistence assertion and more cautious UI wording were added in commit `04e97fa8dbe47492a2ccef59593bf9f9bd0ba74e`. Its Run #414 (Actions ID `47658537969`) failed in the smoke-test compiler because the test fixture placed `version` before `authorName`; fixed in commit `dd05cc858a005a80d922d4b3f4b381d87ed8088d` by restoring the declared argument order.
- Run #415 (Actions ID `47658733410`) on `dd05cc8...` completed `success`: generic iOS Release build, 71 smoke tests (including revision-token compare and history write/reload assertions), direct-download progress/cancellation checks, online Steam/STS2/Supply Station metadata probes, unsigned IPA packaging and upload. The `workflow_dispatch`-only UGC transfer step was skipped as expected on a normal push.
- Run #415 artifact ID `15991034344`, 1,100,378 bytes, artifact ZIP SHA-256 `9f91ebdeab28d015b76a6e54a4f50423c9ec9faf8a56789df501ad9194e3c13b`, expires `2026-12-13T14:07:24Z`; IPA unsigned.
- Still required: signed iPad device acceptance for new Steam and Supply Station history entries, unchanged/changed/unknown update-check outcomes, old histories without a baseline, plus ZIP share and Files regressions. CI success is not device acceptance.
- PR #2 remains Draft/Open and unmerged; main branch unchanged.
## 2026-12-06 — Supply Station descriptor versionId and Run #421

- Upstream reference inspection of `ModinMobileSTS/Sts2MobileLauncher` showed the Supply Station browser descriptor carries `versionId` in addition to `contentVersion` and `manifestId`. The upstream client uses `versionId` to pin the selected descriptor snapshot when refreshing CDN authorization. Do not treat it as a user-facing semver string; it is an opaque identity value.
- Commit `21cbb74b8f90e72526589a1954d19b1027bd00e3` adds optional `versionID` (`versionId` JSON key) to `SupplyStationDescriptor`, saves it when a Supply Station download completes, and reads it again during the history “检查更新” action. Supply Station tokens now use `wrev2|supplyStation|manifest|contentVersion|versionId`; existing `wrev1` Steam and Supply Station tokens remain readable. History token validation limit is raised from 128 to 192 bytes to safely hold the two bounded opaque fields.
- Commit `d9bc7a8ba41770002506d04952aa8612fde6b4fb` makes the comparison fail conservative: when an identity field that was saved at download time is absent from the remote descriptor, result is `unknown`, not `current`. A change in any shared saved field is still `updateAvailable`; unchanged shared saved fields yield `current` only when none of the saved identity fields disappeared.
- Commit `3bba573321a14dfdd0cd6380046df4b504d23b21` adds tests for DIRECT descriptor `versionId` decoding, wrev2 history write/reload and re-comparison, changed versionId detection, missing remote versionId returning unknown, and legacy wrev1 compatibility.
- Earlier Run #419 was cancelled by follow-up commits while it was running. Run #420 was superseded by the test commit. The final exact HEAD Run #421 (Actions ID `47662802599`, commit `3bba573321a14dfdd0cd6380046df4b504d23b21`) completed `success`: iOS Release build, 72 smoke tests, direct-download progress/cancellation integration checks, Steam/STS2/Supply Station online probes, unsigned IPA packaging and upload. The manual workflow_dispatch-only real UGC transfer step was skipped as expected for a normal push.
- Run #421 artifact ID `15992712850`, 1,103,703 bytes, artifact ZIP SHA-256 `06dd837a72e70376a7bcbe92c7463fdbf83a88586db3e527773a8455e6ccaaa3`, expires `2026-12-13T14:48:06Z`; IPA unsigned.
- Remaining acceptance: install the signed IPA on iPad and verify Steam/Spire Supply Station history baselines, unchanged/changed/unknown outcomes, remote fields disappearing, old records without baselines, and ZIP/Files regressions. CI is not a substitute for device validation.
- PR #2 remains Draft/Open and unmerged; main remains unchanged.
## 2026-12-06 — Steam revision fallback hardening and Run #423

- Commit `81cb628bfa2e3960972677536cae3325b1dde775` hardens Steam revision comparison. If the installed history captured `hcontent_file`/Manifest identity and the remote response still includes it, that identity is authoritative: equal means current, different means update available. If the saved Manifest identity disappears remotely, a strictly newer `time_updated` still reports an update, but an equal/older or absent timestamp returns unknown. Only histories that never had a Manifest identity use timestamp equality as the fallback current result.
- Commit `24eb0197ecc4c8a41b1363c35df872395abe0526` adds regression assertions for both missing-remote-manifest cases: same timestamp => unknown; newer remote timestamp => updateAvailable.
- Run #422 (Actions ID `47663161764`) for the code-only commit was superseded/cancelled after the test commit. Final exact HEAD Run #423 (Actions ID `47663178827`, commit `24eb0197ecc4c8a41b1363c35df872395abe0526`) completed `success`: Release build, 72 smoke tests, direct-download progress/cancellation integration, Steam/STS2/Supply Station online metadata probes, unsigned IPA packaging and upload. The real UGC transfer step was skipped by design because this was a normal push, not workflow_dispatch.
- Run #423 artifact ID `15993199443`, 1,103,585 bytes, artifact ZIP SHA-256 `2628c552579e5afa63f2d948cba956461f83b6794f849db33176cc0728f1b5c8`, expires `2026-12-13T14:53:36Z`; IPA unsigned.
- Final local acceptance remains outstanding: install the signed IPA on iPad and verify Steam/Supply Station history baselines and the unchanged/updated/unknown states, old history compatibility and ZIP/Files workflows.
- PR #2 remains Draft/Open and unmerged; main unchanged.
## 2026-12-07 — Read-only Steam RequiredItems display and Run #424

- Steam public Workshop item pages expose a distinct “Required items” block. Do not confuse that block with the page's reverse-dependency list (“items that depend on this item”) or with collection membership. The current implementation reads only the item's explicit `RequiredItems` section. `GetCollectionDetails` remains a separate collection API; collection members are not treated as dependencies.
- Commit `ccacee7fd5ac128b6b815752a508bd46938167db` adds `SteamWorkshopRequiredItem` and an optional `requiredItems` field to Steam item details. The existing localized item-page fetch is shared: one page request yields both localized description and the required-item list. Parser bounds are 2 MiB for HTML, 64 KiB for the section, 1,000 anchors scanned, and 100 entries returned. It accepts only HTTPS Steam Community `sharedfiles/filedetails` links with positive numeric PublishedFileIDs, deduplicates IDs, excludes the current item, and keeps only anchors containing a `requiredItem` element inside the `RequiredItems` block.
- UI shows the read-only required-mod list above download controls, with title, PublishedFileID and a Workshop details link. It distinguishes an explicit empty list (`[]`) from unavailable page metadata (`nil`). It does not auto-download requirements, block the current download, inspect free-form description text for dependencies, resolve DLC, or interpret collection children/reverse dependents as requirements.
- Smoke test `testWorkshopRequiredItemsParser` covers duplicate IDs, relative URLs, HTML entity decoding, unrelated links outside the RequiredItems block, self-ID exclusion, missing section vs explicit empty section. Run #424 (Actions ID `47746803103`) on exact app commit `ccacee7fd5ac128b6b815752a508bd46938167db` completed `success`: generic iOS Release build, 73 smoke tests, direct-download progress/cancellation integration, Steam/STS2/Supply Station metadata probes, unsigned IPA packaging and upload. Manual workflow_dispatch-only UGC transfer was skipped as expected on a normal push.
- Run #424 artifact ID `16028940337`, 1,116,895 bytes, Artifact ZIP SHA-256 `4fa96d5d4e99495953007c4c60f74a761e15b54dcaaad4639352d6b55f2b0465`, expires `2026-12-14T04:08:44Z`; IPA unsigned.
- Live Steam web results for STS2 examples show a visible “Required items” section, including examples that list BaseLib or RitsuLib. This corroborates that the page can expose requirements, but Run #424 validates parser fixtures rather than live parsing of raw item-page HTML. The real iPad detail-sheet behavior and raw page markup must still be checked on device before calling this fully accepted.
- Next device acceptance: open known STS2 items with one/multiple required mods and an item without requirements; verify names/IDs, no unrelated links, unavailable vs empty distinction and tap-through. Ensure no dependency is silently downloaded. Then re-check ZIP/Files and version-check UX.
- PR #2 remains Draft/Open and unmerged; main unchanged.


## 2026-12-07 — Download-time RequiredItems checks and Run #432

- User device testing found that the earlier RequiredItems implementation only displayed Steam's declared prerequisites; it did not warn before download or check whether the prerequisite files were already available. The earlier "dependency detection implemented" description was too broad. This section records the actual download-time behavior added afterward.
- Commits:
  - `64fed0d0e47dfd376f35bc48c8eb4040eb1bcdab`: added `DownloadPrerequisiteResolver`, using exact AppID + PublishedFileID history and verifying that every recorded relative path still resolves to an existing regular file. Stale history entries with deleted files do not satisfy a prerequisite.
  - `7e4ef312bf96e95c91703c858df785fab64aa4be`: exposed a public Steam page RequiredItems lookup for items opened from the Supply Station catalog without depending on the Steam details API's downloadable-file fields.
  - `6ea4b184e8a5005268e6acaa412c957c6eb959f4`: inserted prerequisite preflight into the Steam direct-file, SteamPipe, and Supply Station download actions. Missing items are shown in a confirmation prompt; the user can queue missing prerequisites before the current item, download only the current item, or cancel. Unavailable metadata is treated as unknown and gets a warning; it is not treated as an empty dependency list.
  - `2be7189b8518a449e2b3d5b4072340b9a27a4a9d`: moved the confirmation dialog onto the relevant Steam/Supply Station detail sheet and clarified that prerequisites are queued only after confirmation.
  - `4a3c8198c72b66acbf375f22b4442dd5763c38bd`: expanded the resolver test for same PublishedFileID under another AppID and corrected the smoke-test summary to 74.
  - `8ee0f3b182b29216d5e158251032fe9596203af0`: fixed the cross-AppID test expectation. A history record from AppID 570 must remain missing when the parent item belongs to AppID 2868840.
- Resolution semantics: an existing local download satisfies a prerequisite only when AppID and PublishedFileID match and all recorded files still exist. A queued/running task is shown separately to prevent duplicate queue entries. Steam dependencies are preflighted and each is assigned the available Steam direct-file or SteamPipe method; Supply Station selections keep the Supply Station source. The current item is appended after the prerequisite tasks in the sequential FIFO queue. No automatic source switching occurs.
- This is a direct RequiredItems check, not recursive/transitive dependency resolution. It does not install files into the game; "available locally" means this app's own download history and files. Downloading prerequisites requires explicit user confirmation.
- Run #432 (Actions ID `47753583231`) on exact commit `8ee0f3b182b29216d5e158251032fe9596203af0` completed `success`: generic iOS Release build, direct-download progress/cancellation integration test, Steam/PICS/anonymous CM/STS2 browse and authorization probes, Supply Station catalog/detail/descriptor probes, unsigned IPA package and upload. All 74 smoke tests passed, including `testDownloadPrerequisiteResolver`, `testWorkshopRequiredItemsParser`, `testDownloadArchiveExportRegistry`, and `testDownloadArchiveExporter`. The manual workflow_dispatch-only live UGC transfer step was `skipped`, as expected on a normal push; this run does not claim a new real CDN transfer.
- Run #432 artifact ID `16031177323`, 1,154,446 bytes, expires `2026-12-14T05:06:43Z`; IPA is unsigned.
- Still required on a signed iPad build: test a known item with one missing prerequisite and one with multiple prerequisites; verify the prompt names/IDs and that prerequisite tasks precede the parent; test that an existing complete local download is not flagged, an incomplete/stale history is flagged, queued work is not duplicated, same numeric ID under another AppID is still missing, and unavailable RequiredItems metadata is presented as unknown. Also verify the selected provider remains unchanged. CI success is not device acceptance.
- PR #2 remains Draft/Open and unmerged; do not merge until device acceptance and review are complete.


## 2026-12-07 — Source-aware prerequisite preflight and Run #435

- Follow-up to Run #432: the prior resolver matched AppID + PublishedFileID and local files but did not yet restrict the match to the parent download's selected provider. This was tightened before treating another source's history as proof that a prerequisite is available.
- Commit 7f9d049a05ea4aeae8db39d1615d644d427d0b51 adds source to DownloadPrerequisiteResolver.resolve. A prerequisite is satisfied only by a complete local history entry with the same source, AppID, PublishedFileID, and all recorded regular files present. A queued/running task only prevents another queue entry when its source, AppID, and PublishedFileID all match. This is intentionally conservative: same numeric identity from another provider is not silently treated as equivalent content.
- Commit cdb282ca491e0228119e34e64fcac19a96395f14 adds preflight for Supply Station prerequisites: each missing RequiredItems entry must return a valid Supply Station descriptor for the requested AppID + PublishedFileID before any task is added. A Steam RequiredItems link alone does not prove the alternate provider hosts the prerequisite. If descriptor preparation fails, no parent task is added; the user receives a prompt to choose only the current item or cancel.
- Commit 9ee0f3b182b29216d5e158251032fe9596203af0 adds cross-source history/queue regression cases to testDownloadPrerequisiteResolver.
- Run #435 (Actions ID 47754028354) on exact commit 9ee0f3b182b29216d5e158251032fe9596203af0 completed success. Generic iOS Release build, all 74 smoke tests, direct-download local HTTP progress/cancellation tests, Steam content-directory/PICS/anonymous-CM probes, STS2 Manifest authorization and Workshop browse/sort probes, Supply Station catalog/detail/descriptor probes, and unsigned IPA packaging/upload passed. The manual-only live UGC transfer step was skipped on this push and is not counted as a live transfer success.
- Run #435 unsigned IPA artifact ID 16031920747, 1,154,933 bytes, expires 2026-12-14T05:12:33Z. No artifact SHA-256 was reported by the artifact metadata endpoint; do not invent one.
- Latest online authorization evidence remains: 6 STS2 items requested, 5 eligible for Manifest lookup, 0 granted, 5 returned EResult=15 (AccessDenied). The Steam anonymous route was not bypassed.
- Device acceptance remains outstanding. On a signed iPad build, test (1) one missing prerequisite, (2) multiple missing prerequisites, (3) a complete existing local prerequisite, (4) stale/missing files, (5) already-queued prerequisite, (6) same PublishedFileID under a different AppID, (7) same AppID/PublishedFileID from a different source, (8) unavailable RequiredItems metadata, and (9) Supply Station descriptor rejection. Confirm the parent only enters the queue after all prerequisite preflight succeeds and only after user confirmation.
- PR #2 remains Draft/Open and unmerged. Do not merge until iPad device acceptance and review are complete.


## 2026-12-07 — Provider-aware prerequisite prompts, Run #437

- Commits after Run #435:
  - `1e9fdfe46da9af3253d61297433175ba2e6c911f`: Supply Station prerequisite task titles now use the title from the identity-validated Supply Station descriptor (falling back to the Steam RequiredItems title only if the provider title is empty). The prompt and status wording explicitly name the currently selected provider.
  - `76514f538900bdcae2cd9dea40eb0cb11fd93ece`: expanded `testDownloadPrerequisiteResolver` with a positive Supply Station case: a complete same-source local file satisfies the prerequisite, and a same-source queued task is recognized as queued.
- Run #437 (Actions ID `47754658518`) on exact commit `76514f538900bdcae2cd9dea40eb0cb11fd93ece` completed **success**. Generic iOS arm64 Release build, all 74 smoke tests, local HTTP download progress/cancellation test, Steam content-directory/PICS/anonymous-CM probes, STS2 Manifest authorization and Workshop browse probes, Supply Station catalog/detail/descriptor probes, and unsigned IPA package/upload passed. The manual workflow_dispatch-only live UGC transfer step was **skipped** on this ordinary push; this run does not establish a new live CDN transfer.
- `testDownloadPrerequisiteResolver` passed and covers:
  - Same-source local history with all files present satisfies a prerequisite.
  - Stale history with missing files does not satisfy it.
  - Same AppID + PublishedFileID from another source does not satisfy it.
  - Same PublishedFileID under another AppID does not satisfy it.
  - Same-source queued tasks are recognized; other-source queued tasks are not.
  - Duplicate RequiredItems IDs are deduplicated.
- Final download behavior:
  - Read the Steam page's explicit RequiredItems list before adding the selected item to the queue. An explicitly empty list allows the current item; unavailable HTML/RequiredItems metadata is an unknown state and prompts rather than being treated as no dependencies.
  - Local availability is determined from this app's completed download history, matching provider + AppID + PublishedFileID, and checking that every recorded file still exists. This does **not** verify that a Mod is installed or enabled inside the game.
  - The user must explicitly choose to queue missing prerequisites; alternatives are to download only the current item or cancel. The parent task is queued after prerequisite tasks, using the existing sequential FIFO queue.
  - Steam prerequisites are resolved through the Steam source and assigned the available direct-file or SteamPipe method. Supply Station prerequisites must each pass the Supply Station descriptor's AppID/PublishedFileID validation before queue insertion. No source switching occurs.
  - If preflight cannot prepare a prerequisite, no prerequisite or parent task is added by that preflight; the user receives a second choice to download only the current item or cancel.
- Run #437 unsigned IPA artifact ID `16031063155`, 1,155,567 bytes, expires `2026-12-14T05:17:09Z`. The artifact is unsigned and has not been installed or tested on a physical iPad. No SHA-256 was provided by the artifact metadata endpoint.
- Remaining acceptance: install a user-signed build on iPad and test one/multiple missing prerequisites; an already-downloaded same-source prerequisite; stale/missing files; queued same-source prerequisite; same identity from another AppID/provider; unavailable RequiredItems metadata; and a Supply Station descriptor rejection. Verify prerequisite tasks precede the parent, the parent is not queued on failed preflight, and the prompt offers only-current/cancel as appropriate.
- PR #2 remains Draft/Open and unmerged. Do not merge until signed iPad acceptance and code review are complete.


## 2026-12-07 — Provider-title accuracy, Supply Station prerequisite regression, and Run #437

- Commit 1e9fdfe46da9af3253d61297433175ba2e6c911f clarified the user-facing prompt so the missing/queued prerequisite groups explicitly name the selected source; it also uses the Supply Station descriptor's own item title when available rather than silently relying on the Steam page title.
- Commit 76514f538900bdcae2cd9dea40eb0cb11fd93ece adds the positive Supply Station resolver regression: matching source + AppID + PublishedFileID history with existing files satisfies the prerequisite, and a matching Supply Station queued task is recognized as already queued.
- Run #437 (Actions ID 47754658518) validated application-code commit 76514f538900bdcae2cd9dea40eb0cb11fd93ece and completed success. The generic iOS arm64 Release build, all 74 smoke tests, direct-download local HTTP progress/cancellation, live Steam/PICS/anonymous-CM/STS2 authorization and Workshop browse probes, Supply Station catalog/detail/descriptor probes, and unsigned IPA package/upload passed. Manual live UGC transfer was skipped as expected for a normal push.
- Run #437 artifact ID 16031063155, 1,155,567 bytes, expires 2026-12-14T05:17:09Z. Unsigned; not installed on a physical iPad.
- The feature branch subsequently received a documentation-only commit recording Run #435 and source-aware prerequisite validation; the application code in that docs commit is unchanged from the Run #437-tested code.
- PR #2 remains Draft/Open and unmerged. Remaining acceptance is on a signed iPad: check one/multiple missing prerequisites, matching completed files, missing/stale files, already queued items, mismatched AppID/source IDs, unavailable RequiredItems metadata, Supply Station descriptor mismatch/rejection, and the order of prerequisite tasks before the parent. Verify the user's explicit choice is respected. Do not merge before device acceptance and review.

## 2026-12-07 — Minty Spire 2 RequiredItems route fix, Steam search relevance, and Run #453

- User acceptance uncovered three visible product gaps: the Minty Spire 2 download did not show BaseLib as a required prerequisite; Steam keyword searches were ranked by trend instead of Steam relevance; pagination did not reliably return to the result header. User also requested direct links to original Steam Workshop pages.
- Root cause for Minty's missing BaseLib:
  - The public item page for Minty Spire 2 (PublishedFileID 3737336234) has a div.requiredItemsContainer#RequiredItems.
  - The BaseLib anchor is https://steamcommunity.com/workshop/filedetails/?id=3737335127, not /sharedfiles/filedetails/.
  - Earlier parsing correctly found the RequiredItems container but rejected the BaseLib URL because the accepted path whitelist contained only sharedfiles/filedetails.
  - Commit f8cbe534f484cc907d6863259fe4d8df98e9f344 accepts both sharedfiles/filedetails and workshop/filedetails.
  - Commit 966eb2b3949c47908cee991cd00582f79a0ef51a adds an exact Minty-style fixture for the real requiredItemsContainer markup and the workshop/filedetails URL.
- Run #453 (Actions ID 47771325053) on exact code commit 966eb2b3949c47908cee991cd00582f79a0ef51a completed success:
  - Generic iOS Release build succeeded.
  - 75 smoke tests passed, including the RequiredItems parser and recursive prerequisite graph tests.
  - Local direct-download HTTP progress/cancellation integration passed.
  - Steam content-directory, PICS, anonymous CM, STS2 authorization and Workshop browse probes passed at the workflow-step level.
  - Supply Station catalog and descriptor probes passed.
  - Unsigned IPA packaging and upload succeeded.
  - Manual workflow_dispatch-only live UGC file transfer was skipped on this push; no new real CDN file transfer is claimed.
- Crucial live Minty probe output from Run #453:
  - LIVE STS2 Workshop query diagnostic: query=Minty Spire 2, sort=textsearch, items=30, hasNextPage=true, inspected=30, containsMintySpire2=true.
  - LIVE STS2 Minty RequiredItems: parent=3737336234, state=parsed, count=1, ids=3737335127.
  - LIVE STS2 Minty prerequisite verified: BaseLib PublishedFileID=3737335127.
  - LIVE STS2 BaseLib RequiredItems: state=parsed, count=0.
  - LIVE STS2 BaseLib has no declared RequiredItems.
  This is the first CI run in this sequence whose logs confirm the exact BaseLib PublishedFileID and the dependency page's verified empty list. Earlier runs #447/#449 had overall success because the Minty check was non-blocking, but their inner Minty probes failed; do not refer to those probes as successful.
- Steam browse UX changes already in the tested code:
  - Steam web search uses browsesort=textsearch with a 7-day window for keyword relevance; when search text is empty and relevance remains selected, the request falls back to 7-day trend.
  - Nine public web sorts are exposed: search relevance, top-rated, today's trend, 7-day trend, 30-day trend, one-year trend, unique subscribers total, newest, and recently updated.
  - SteamWorks game-playtime sorts are not advertised as public web-browse sorts; those are a separate game-side query capability.
  - Search, sort changes, previous/next page navigation scroll to the result header before issuing the new request.
  - Search result rows and item detail views now link to the original Steam Workshop page.
- Recursive prerequisite behavior:
  - Dependencies are traversed recursively in post-order, so deeper prerequisites are queued before the items that depend on them, and the parent item is queued last.
  - Duplicate and cyclic PublishedFileIDs are deduplicated; traversal is bounded to 8 levels and 100 distinct dependencies.
  - A prerequisite page with unavailable/unrecognized metadata remains unresolved; it is not silently treated as an empty dependency list. The user can choose to proceed with known missing prerequisites, but the prompt states that this is not equivalent to Steam's full subscribe-to-all behavior when nested requirements are unverified.
  - Local-availability matching remains exact by source + AppID + PublishedFileID and requires all recorded files to exist; queued/running matching is also source-aware. No automatic provider switching.
- Run #453 IPA artifact ID 16039255580, 1,171,116 bytes, expires 2026-12-14T07:25:56Z. It is unsigned and has not been installed on a physical iPad; no SHA-256 was provided by the artifact metadata endpoint.
- Still required: signed iPad acceptance of the exact Minty flow. Verify the download action shows BaseLib, displays its ID, checks local state, queues BaseLib before Minty when missing, does not prompt when BaseLib files are already present, and preserves the selected download source. Also test one multi-level dependency chain, one unknown nested dependency, cycle/duplicate protection, search relevance against the same term in Steam, all nine web sorts, pagination scroll-to-top, and opening the original Steam page. CI does not replace device acceptance.
- PR #2 remains Draft/Open and unmerged. Do not merge until signed iPad acceptance and review are complete.


## 2026-12-07 — Steam-native search, pagination, original-page links, and recursive RequiredItems fix (Run #453)

This addendum supersedes earlier statements above that described prerequisite handling as direct-only or stated that live Minty RequiredItems parsing remained unverified.

### Verified Minty Spire 2 dependency chain
- Exact Steam item IDs:
  - Minty Spire 2: PublishedFileID `3737336234`
  - BaseLib: PublishedFileID `3737335127`
- The public Steam page for Minty Spire 2 declares BaseLib as a required item. The live parser now accepts both public Workshop item URL paths, `/sharedfiles/filedetails` and `/workshop/filedetails`, and both `#RequiredItems` and `.requiredItemsContainer` page containers.
- The actual failure was not a Steam network failure: an earlier live probe fetched HTTP 200 and recognized the page but returned zero prerequisites. The root cause was that the link used `/workshop/filedetails`, whereas the parser only accepted `/sharedfiles/filedetails`. Commit `f8cbe534f484cc907d6863259fe4d8df98e9f344` added the second official Workshop path. Commit `966eb2b3949c47908cee991cd00582f79a0ef51a` added a regression fixture matching Minty's actual markup.
- Final live probe in Run #453 logged:
  - `LIVE STS2 Minty RequiredItems: parent=3737336234, state=parsed, count=1, ids=3737335127.`
  - `LIVE STS2 Minty prerequisite verified: BaseLib PublishedFileID=3737335127.`
  - `LIVE STS2 BaseLib RequiredItems: state=parsed, count=0.`
  - `LIVE STS2 BaseLib has no declared RequiredItems.`
- A successful, recognized Steam item page with no RequiredItems container is an explicit empty prerequisite list; a failed or unrecognized page stays unknown. A malformed/oversized present RequiredItems block stays unknown rather than being silently treated as no dependencies.
- The Steam RequiredItems parser accepts only HTTPS links to Steam Community's `sharedfiles/filedetails` or `workshop/filedetails` pages with a positive numeric `id`, inside the explicit RequiredItems / requiredItemsContainer region. Duplicate IDs are removed. Links outside that region are not treated as dependencies.

### Recursive dependency and queue behavior
- `WorkshopPrerequisiteGraphExpander` walks RequiredItems recursively, in dependency-first post-order; deduplicates IDs and protects against cycles. Safety bounds are depth 8 and 100 unique dependencies.
- If a child page cannot be verified, that child remains in an explicit unresolved list; its unknown nested dependencies are not assumed empty.
- The download preflight checks local completion against the selected provider + AppID + PublishedFileID and verifies all recorded files still exist; matching queued/running tasks are listed separately to prevent duplicate enqueue.
- User confirmation is required before adding missing prerequisites. If the user chooses the prerequisite option, dependencies are queued before the parent. The other actions are only the current item or cancel. There is no silent Steam/Supply Station source switching and no automatic Steam subscription.
- Supply Station selections must validate every prerequisite via the selected provider's own descriptor before queue insertion. If the provider does not host a required item or a descriptor cannot be verified, preflight does not enqueue the parent; the user can choose only-current or cancel.

### Steam Workshop search and browse behavior
- The Steam search relevance value used by the public Community browse endpoint is `browsesort=textsearch` with the 7-day query window. It is not the guessed `relevance` value. Empty searches automatically fall back to 7-day trend.
- Public page sort options currently implemented: search relevance, top rated all-time, popular today, trending 7 days, trending 30 days, popular year, unique subscribers total, newest, recently updated.
- Run #453 live STS2 browse probe returned 30 entries for each of the 9 supported values, all with a next page. The top-10 fingerprints had 8 distinct orders, so the supported server sorts are reaching Steam rather than being locally relabeled.
- Live query probe for `Minty Spire 2` returned 30 items and logged `containsMintySpire2=true`.
- Steam playtime/session-duration sorts shown by the Steam client are not exposed as equivalent public anonymous Community browse sort values. They are not presented as fake options; implementing those would require a different Steamworks client query/authentication path.
- Pagination/search/sort changes now scroll the Steam results section back to the top. Steam result rows and item detail sheets have a link to the original Steam Workshop page.

### Final CI evidence
- Run #453 (Actions ID `47771325053`) on exact head `966eb2b3949c47908cee991cd00582f79a0ef51a`: completed `success`.
- Validated: generic iOS arm64 Release build; all 75 smoke tests; local HTTP download progress/cancellation integration; Steam content-directory/PICS/anonymous-CM probes; STS2 Manifest authorization probe; live public Steam Workshop browse/sort and search probes; the dedicated Minty→BaseLib RequiredItems probe; Supply Station catalog/detail/descriptor probes; unsigned IPA package and upload.
- The Minty live dependency probe is a non-blocking workflow step, but its explicit stderr output confirms BaseLib was parsed; it did not fail in Run #453.
- Manual workflow_dispatch-only real UGC transfer was skipped on this ordinary push. Run #453 is not a new live CDN file-transfer result.
- Run #453 unsigned IPA artifact ID `16039255580`, size 1,171,116 bytes, expires `2026-12-14T07:25:56Z`. IPA is unsigned and has not been installed on a physical iPad.
- PR #2 remains Draft/Open and unmerged. Signed iPad acceptance is still required for the actual UI prompt/queue order, one and multiple prerequisite chains, already-downloaded BaseLib, stale local files, queued dependencies, unavailable metadata, source-specific Supply Station validation, pagination scroll behavior, and original-page links. CI and online parsing do not replace device acceptance.


## 2026-12-07 — Search field isolation, original-page link placement, and prerequisite review UI

- User acceptance found that tapping “查看” on a Steam browse result copied that row's PublishedFileID into the manual lookup field. The result-row lookup now passes its AppID and PublishedFileID explicitly to a dedicated lookup overload; it does not mutate the user's AppID or PublishedFileID text fields. Manual lookup continues to normalize the user's own input.
- Removed the Steam original-page link from beside the Steam browse-row “查看” button. The Steam detail view retains its existing original-page link.
- Added a Steam Community original-page link to the Supply Station item detail only, conditional on a positive AppID and a valid PublishedFileID. The detail continues to state “补给站提供 · 尚未通过 Steam 详情核对”; the link does not claim the Supply Station description or download descriptor has been verified against Steam.
- Replaced the native prerequisite confirmation dialog with a large, scrollable review sheet. It identifies the parent Mod, AppID, PublishedFileID and selected download source; separates missing, locally complete and already queued items; keeps long explanatory text scrollable and the action area fixed; and retains the user choices to queue known missing prerequisites followed by the parent, download only the current Mod, or cancel.
- Added an explicit `localAvailabilityVerified` state to the prompt. The UI shows a “本地已有完整文件” group only when the local directory and resolver actually completed the check. Unknown/unavailable states are not presented as local availability.
- A dependency whose own nested RequiredItems metadata is unknown is marked inline in its one status row (“下一层依赖未核实”) rather than being repeated in a separate list. The unresolved warning remains visible.
- The sheet explains that this is a local-file/queue preflight; it does not subscribe items on Steam. Existing source identity matching, recursive dependency expansion, provider-specific descriptor checks, task queue order and Steam authorization behavior are unchanged.
- Code changes are limited to `WorkshopDownloader/Features/Library/ContentView.swift`; no downloader, Steam protocol, Supply Station API or task queue implementation was changed. The `main` branch was not modified.
- Final UI code HEAD: `0fce66c337a12406fc7a49f6458badaacd7aeaa4` (four commits from the initial code fix through duplicate-row cleanup).
- Latest validation run for that exact HEAD: Actions run `47775787926`, currently `in_progress` at the time of this record. The generic iOS Release build step completed successfully; the 75-test smoke-test step was still running. No overall CI pass or new IPA artifact is claimed until the run finishes. The optional live UGC transfer is manual opt-in and is not expected on a normal push.
- No new IPA has yet been confirmed packaged or installed. The new UI still requires visual acceptance on a signed iPad build: check that the manual PublishedFileID remains unchanged after opening a result; Steam original-page links appear only inside details; the Supply Station link opens the Steam page while preserving source labeling; and the prerequisite sheet layout, groups, long text, and all three actions behave correctly on the device.
- PR #2 remains Draft/Open and unmerged. Do not merge before the user has reviewed and accepted the new UI and the final CI run is known.

### Final CI result — Run #453 successor for the prerequisite/detail UI update (2026-12-07)

- Actions run `47775787926` completed with overall conclusion `success` on the exact application-code SHA `0fce66c337a12406fc7a49f6458badaacd7aeaa4`.
- Generic iOS arm64 Release build passed. All 75 smoke tests passed, including recursive Workshop prerequisite expansion, source-aware prerequisite resolution, Supply Station catalogue/UGC token handling, download history/queue behavior, cancellation, integrity and ZIP coverage.
- Local direct-download integration passed: 2 MiB payload/progress and declared-size verification; cancellation with no partial file; HTTP 404 rejection and cleanup; bounded-response checks for CDN, CM directory and Workshop details.
- Live public Steam checks passed at the probe-step level: content-server directory returned 8 eligible SteamCache endpoints for the tested app; PICS AppInfo mapping probes completed; generic public anonymous CM/manifest sample probe completed; public STS2 Workshop browse/query probe completed.
- Live STS2 RequiredItems probe again verified Minty Spire 2 PublishedFileID `3737336234` declares BaseLib `3737335127`; BaseLib's RequiredItems list parsed as empty.
- Important negative authorization result remains unchanged: the dedicated STS2 authorization probe tested 6 items (5 eligible manifest-backed) and logged `granted=0, accessDenied=5`, with Steam returning `EResult=15 (AccessDenied)`. The step completing successfully means the diagnostic probe completed, not that Steam granted anonymous download access. Do not attempt to bypass this denial.
- Supply Station live catalog/detail and descriptor probes succeeded. Descriptor identity matched AppID 2868840 and the expected item; mode UGC, manifest/depot present, 8 endpoints. This validates the descriptor/metadata path, not a full selected-item CDN file transfer.
- Manual opt-in Supply Station UGC file transfer step was skipped on this ordinary push as configured. Do not claim a new live full-file transfer from Run 47775787926.
- Unsigned IPA artifact: ID `16039733181`, name `WorkshopDownloader-unsigned-IPA`, archive size 1,199,911 bytes, uploaded ZIP SHA-256 `16e2bdb6e8408d7b933fa56a603788c2861db45023ccf7d591392c169fd71cfd`, created `2026-12-07T07:58:48Z`, expires `2026-12-14T07:58:46Z`. It is unsigned; CI packaging does not mean it has been installed or visually accepted on a physical iPad.
- Run URL: `https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47775787926`. Artifact UI URL: `https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47775787926/artifacts/16039733181`.
- New UI still needs visual acceptance on a signed iPad build: verify manual PublishedFileID stays unchanged after tapping a Steam browse result; Steam original-page link appears only in the Steam detail view; Supply Station detail opens its matching Steam Community page without changing the provider/source label; the prerequisite sheet is readable on the device with long descriptions and all actions working.
- PR #2 remains Draft/Open and unmerged. The project code under test is unchanged after Run 47775787926; only this project-context record is being updated, and `PROJECT_CONTEXT.md` is ignored by the iOS build workflow's path filter.


## 2026-12-07 — Prerequisite workflow progress UI and Run #47785360481

- User-reported issues: after choosing "download missing prerequisites and continue", no understandable progress appeared and it was unclear whether the parent Mod would also be downloaded; subsequent attempts silently skipped prerequisite review when prerequisites were already local.
- Updated only `WorkshopDownloader/Features/Library/ContentView.swift` on `feat/pics-workshop-depot-integrated`; `main` remains unchanged and PR #2 remains Draft/Open/unmerged.
- Every download attempt now presents prerequisite review, including when Steam reports an empty RequiredItems list, when all prerequisites are already present, or when prerequisites are already queued. Unknown RequiredItems metadata remains an explicit warning and does not get treated as an empty list.
- After confirmation, the app records an in-memory workflow plan, queues missing prerequisites in the existing dependency order, then queues the parent Mod last. The "download current Mod only" action marks missing prerequisites as skipped; skipped status takes precedence over old task failures so a prior failed attempt is not misreported as a failure in the current workflow.
- A workflow card is shown in the relevant Steam/Supply Station detail and in the Downloads tab. It lists each prerequisite and the parent Mod separately, follows the currently running task's phase and byte/chunk progress, and distinguishes local files, queued, running, completed, failed, cancelled, interrupted and skipped states.
- Individual prerequisite success/failure popups are suppressed during a tracked workflow. The parent task's terminal result produces one workflow summary that explicitly states both the parent outcome and each prerequisite outcome. A prerequisite failure does not silently become success; existing FIFO behavior continues to attempt later queued tasks and reports the failed item.
- Workflow summaries are currently in-memory UI state (up to 10 recent plans) and are not restored after a force quit/relaunch. Persisted task records and download history remain unchanged. The user must visually validate the revised UI and progress tracking on a signed iPad build; CI does not establish real-device acceptance.
- Code commit: `b68f6fabed9859596978380343481238b47ae100`.
- GitHub Actions run #47785360481: `success`. Generic iOS Release build passed; all 75 Smoke Tests passed; direct-download progress/cancellation/404/size-limit tests passed. Steam PICS AppInfo and STS2 Workshop browse probes completed. The cross-game Steam anonymous Manifest + chunk probe for AppID `646570` succeeded. Important limitation: the STS2 anonymous Manifest authorization sample had `requested=6`, `eligibleManifestItems=5`, `granted=0`, `accessDenied=5`; the diagnostic step completed, but Steam did not grant STS2 anonymous UGC authorization. Minty Spire 2 RequiredItems parsed as parent `3737336234` -> BaseLib `3737335127`. Supply Station catalog/detail and UGC descriptor probes passed. The real live Supply Station UGC file-transfer step was skipped by design.
- Unsigned IPA artifact: ID `16044501327`, name `WorkshopDownloader-unsigned-IPA`, size `1,257,025` bytes, expires `2026-12-14T09:01:19Z`. Artifact ZIP SHA-256: `cf409c65ee5c00f7b399cba7666d021924118aac505d1d703c70af71b46b681f` (digest of the uploaded artifact ZIP, not a separately verified hash of the IPA inside it).
- No physical iPad installation was performed. The artifact is unsigned. User visual acceptance remains outstanding.


## 2026-12-07 — Prerequisite workflow UI accepted; next reliability milestone

- The user has confirmed acceptance of the latest prerequisite review/progress workflow UI on 2026-12-07. Treat this UI iteration as accepted; do not continue cosmetic changes without a new concrete defect.
- The accepted application code is commit `b68f6fabed9859596978380343481238b47ae100`, validated by Actions run `47785360481` (success). The current feature branch HEAD `55d5e2c1555b5697f3ec263e98043e61519393e0` adds only project-context documentation after that code commit.
- PR #2 remains Draft/Open and unmerged. The user has not explicitly instructed a merge. Recommended release housekeeping: perform a final diff/review, mark the PR ready, and merge the accepted feature branch to `main` only after explicit approval. Do not change `main` implicitly.
- Recommended next implementation milestone: persist prerequisite workflow plans and their parent/prerequisite relationships so the progress summary can be reconstructed after app relaunch or interruption. Current `prerequisiteDownloadPlans` are in-memory only (up to 10 plans); task records and history persist independently, so after relaunch the queue remains recoverable but the grouped workflow summary is lost.
- Persistence design should keep provider + AppID + PublishedFileID identity exact; avoid inferring a parent relationship solely from a matching numeric PublishedFileID. Persist only task/workflow identifiers and statuses, never temporary URLs, CDN tokens or credentials. Reconcile stale plans against persisted task records and history on launch; ensure task deletion/history deletion cannot leave a false “completed” workflow card. Bound retained plans and migrate old task/history data safely.
- Add deterministic tests for relaunch recovery with (a) one prerequisite and parent, (b) multiple recursive prerequisites, (c) one already-local prerequisite, (d) one already-queued prerequisite, (e) failed/cancelled prerequisite with later queued work, (f) parent failure, (g) deletion of a prerequisite or parent history entry, and (h) interrupted app relaunch. Do not change the existing FIFO order, selected provider, or Steam authorization behavior.
- Previously logged completed-download cleanup (file deletion and pruning empty item-specific directories) has CI coverage; the original three deletion behaviors were device-confirmed on 2026-12-03. Do not reopen that work absent a new reproduced defect. Source-aware version-token checks have been implemented and CI-tested; any remaining device checks should be treated as acceptance tasks, not a reason to rewrite the feature.
- Strategic constraint remains: STS2 anonymous Steam Manifest requests are still denied by Steam (5/5 eligible sample items returned AccessDenied in Run #47785360481). Do not attempt to bypass this. Keep Supply Station and Steam source identities separate; the successful bounded live Supply Station transfer from Run #410 remains the concrete end-to-end sample evidence, not proof that every item/mode is supported.


## 2026-12-07 — Prerequisite workflow persistence implementation started

- Latest branch head verified before edits: `0aaa9b8408d695ccc4e13e34f30774e7e511ddee`; PR #2 remains Draft/Open/unmerged.
- Added a dedicated bounded JSON store for prerequisite workflow snapshots in Application Support. The snapshot stores source-qualified parent identity, AppID/PublishedFileID, method, prerequisite IDs/titles, and local/skipped/unresolved flags only; it deliberately excludes URLs, CDN tokens, and credentials.
- Integrated restore on application-state load and atomic save when a workflow is recorded or dismissed. The UI plan ID is restored so the same grouped workflow card can be reconstructed after relaunch.
- Store limits: at most 10 plans, 100 prerequisites per plan, 256 KiB serialized size, numeric validated AppID/PublishedFileIDs, unique prerequisite IDs, and bounded safe text.
- This is an initial implementation pending CI. Do not treat it as validated until build and smoke tests pass. Follow-up review must verify behavior when task/history entries are deleted and add explicit store migration/corruption tests.


### 2026-12-07 follow-up: persistence hardening and tests

- Run #462 passed the generic iOS build, smoke suite, direct-download progress/cancellation checks, live public metadata probes, and unsigned IPA packaging/upload. The manual Supply Station UGC file-transfer probe was skipped; STS2 anonymous Manifest authorization probe completed but is not evidence of access being granted.
- Follow-up hardening: prerequisite workflow restoration now runs independently of task-ledger recovery. A damaged task ledger therefore does not suppress otherwise valid workflow snapshots.
- Added smoke coverage for empty store, save/reload identity, the 10-plan bound, rejection of imported-file parents, preservation of existing data after rejected writes, malformed JSON, and oversized persistence files.
- These follow-up changes are pending CI and have not yet been device-accepted.

### 2026-12-07 — Run #465 passed; persistence validation tightened

- Actions run `47790013763` for commit `10ab48a1f72a424eac1999be8e0db8741bcbc615` completed successfully. Generic iOS Release build, all registered smoke tests, direct-download progress/cancellation integration checks, metadata probes, unsigned IPA packaging and artifact upload passed.
- Artifact `16045628888`, `WorkshopDownloader-unsigned-IPA`, 1,272,602 bytes; uploaded artifact ZIP SHA-256 `4ccd9628ea64645a3f72376142c416b07c5d3a6567dfc5d549ebd1b2786218cd`; expires `2026-12-14T09:34:56Z`. This is an unsigned IPA artifact, not a signed or device-installed build.
- The optional manual Supply Station UGC file-transfer step was skipped. The STS2 anonymous Manifest probe is diagnostic only; prior access-denied results remain respected.
- Post-CI review tightened `PrerequisiteDownloadPlanStore`: reject duplicate workflow UUIDs; reject overlapping local/skipped/unresolved classifications; and reject unsafe persisted unavailable-reason text (including URLs/control characters). Added smoke cases proving these invalid snapshots are rejected without overwriting the previous valid store.
- Follow-up commits: `d8a4332d9cc1e05712bd01881a170c6da4994b8f` (store validation), `cb88602ba9c7bcf2b8c4d2d0d100481e5ef7cd4a` (tests), `feab43c10f141a73996e5236c368f07a0c895802` (move throwing loads outside precondition autoclosures).
- These post-Run-#465 changes are awaiting a new CI run; do not treat them as validated until that run succeeds.
- PR #2 remains Draft/Open/unmerged; `main` remains unchanged. No physical iPad acceptance is claimed.

## 2026-12-07 — Prerequisite workflow acceptance and live UGC regression status

### Prerequisite workflow acceptance

- The user confirmed acceptance of the prerequisite review/progress/persistence workflow on 2026-12-07. Treat this iteration as accepted; do not reopen UI styling or workflow behavior without a concrete reproduced defect.
- Latest application-code commit validated by CI: `feab43c10f141a73996e5236c368f07a0c895802` (`Fix throwing calls in workflow validation tests`).
- Actions Run #468: <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47794273282>, workflow run ID `47794273282`, completed successfully on 2026-12-07T09:54:07Z.
- Run #468 confirms generic iOS Release build success, all 75 smoke tests passed (including `testPrerequisiteDownloadPlanStore`), local HTTP direct-download progress/cancellation/status/response-bound checks passed, live Steam PICS/CM/STS2 Workshop/RequiredItems probes completed, and Supply Station catalog/detail/descriptor probes completed.
- Supply Station descriptor probe on Run #468 logged: AppID 2868840, item identity matched, mode UGC, file size present, manifest present, depot present, 8 endpoints. This is descriptor readiness only, not a file-transfer result.
- The manual opt-in Supply Station UGC transfer step in Run #468 was `skipped`; do not claim a new live file transfer from Run #468.
- Run #468 unsigned IPA artifact: ID `16047119645`, size 1,274,861 bytes, uploaded artifact ZIP SHA-256 `2bd0ad7da667fbd5f1d1c24f15b12116f0af9b387c870f353d5cb5749855aefc`, expires `2026-12-14T09:54:01Z`. Unsigned; not proof of installation. Artifact URL: <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47794273282/artifacts/16047119645>.
- The feature branch received a later documentation-only commit `231ff3053fd4313d53825f76ed24639cd60bfcec` after the code tested by Run #468. This context update will add another documentation-only commit; the app code remains the tested `feab43c...` code.

### Real Supply Station UGC transfer evidence

- Previous manual workflow_dispatch Run #410: <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47655813482>, run ID `47655813482`, code SHA `77f319a5781e1c285a2dc07ccff61653ae3c3c75`, completed successfully on 2026-12-06.
- Run #410 requested the default sample `3847749746`; its advertised output was 1,181,276,194 bytes, exceeding the probe's 32 MiB cap. The probe correctly rejected it and selected bounded public catalog item `3851749171` (advertised 1,706,730 bytes).
- Actual transfer log confirms AppID `2868840`, PublishedFileID `3851749171`, manifest `2699260170733534171`; manifest parsed as 2 files / 3 unique chunks, 1,706,730 output bytes; per-file SHA-1 checks passed; temporary output was scheduled for cleanup.
- This is a genuine historical end-to-end file-transfer result, not merely a manifest/descriptor probe.
- Comparison from Run #410 code SHA to current tested code SHA shows 83 later commits. The Supply Station download session implementation file `SupplyStationDownloadSession.swift` was unchanged. The post-Run-#410 Supply Station handler/model changes add optional descriptor `versionId` decoding and include that identity in the persisted revision token; they do not change the chunk transfer session itself. However, the latest code has not yet repeated the live file-transfer probe, so the evidence must remain labeled historical.
- Current feature workflow has a manual `workflow_dispatch` input `supply_station_published_file_id`, a 32 MiB output cap, and a manually gated transfer step. For the next repeat, explicitly use `3851749171` rather than the 1.18 GiB default catalog sample so the same bounded item is tested without fallback.
- The available GitHub connector in this session supports reading runs/logs and repository writes, but does not expose the Actions `workflow_dispatch` trigger operation. Do not silently change the workflow to run real downloads on ordinary pushes; preserve its explicit manual opt-in. The user can trigger the run from GitHub Actions UI on `feat/pics-workshop-depot-integrated` with input `3851749171`, then share/confirm the run result for verification.

### Branch and PR state (rechecked 2026-12-07)

- The feature branch has now been synchronized with current `main` by merge commit `4673ada7e5becdaeff014be5f27f830dec3461e8`, with the existing feature tree preserved. The current `main` commit is a second parent; this changed only branch ancestry, not application or workflow file contents.
- Current `main` head: `f01900b5d8be74e34fc3ac2f611a430ef0d77e97`, commit message `Expose live UGC probe input on default-branch workflow` (2026-12-05). This commit only changes `.github/workflows/ios-build.yml` by adding the manual live-probe input. The feature branch already contains the equivalent `workflow_dispatch` input block (default `3847749746`), but its commit ancestry is still one commit behind main.
- After the ancestry-only sync, GitHub compare reports feature branch ahead by 512 commits and behind by 0; merge base equals current `main` SHA `f01900b5d8be74e34fc3ac2f611a430ef0d77e97`. GitHub reports PR mergeable. `main` was not changed. Do not merge the PR or alter `main` without the user's explicit authorization.
- PR #2 remains Draft/Open/unmerged: <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/pull/2>. The PR description had stale Run #453 validation details and was refreshed separately to reflect Run #468 and the explicit remaining transfer gate.
- Next minimum step: run the manual bounded Supply Station file-transfer probe on the current feature branch using PublishedFileID `3851749171`; verify the transfer step's own conclusion and SHA-1 success in logs, not just the overall workflow conclusion (the step is configured `continue-on-error: true`). The available GitHub connector has no workflow_dispatch trigger action, so the user must start this run in the Actions UI. Then perform the final PR diff review. Keep the PR Draft and do not merge until the user explicitly authorizes it.


## 2026-12-07 — Large Workshop Mod file-size limit diagnosis and fix pending CI

### User reproduction

- The user tested STS2 Steam Workshop item AppID 2868840, PublishedFileID 3829924471.
- Steam details returned HTTP 200; the public Workshop page parsed successfully and exposed one prerequisite. The selected Supply Station descriptor validated as UGC with 8 supplied endpoints (5 usable HTTPS, 3 rejected).
- Supply Station manifest was fetched and parsed successfully: 11 files, 1,406 unique chunks, encrypted filenames successfully prepared.
- The task then failed before chunk download with SteamDepotManifestError.invalidFile: "file exceeds assembly size limit: YukiMakoto.pck".
- Root cause confirmed in SteamContentDirectoryClient.persistDepotPayload: a hard-coded per-file limit of 256 MiB was applied by SteamDepotFileWriter.validateOutputBudget. The disk-backed writer itself already writes one decoded chunk at a time and hashes incrementally; the rejection was an arbitrary guard before transfer, not a chunk format, CDN or authorization error.

### Fix committed on feature branch; CI pending

- Changed SteamPipe/Supply Station aggregate decoded-chunk cache limit and aggregate final output limit from 512 MiB to 2 GiB each.
- Removed the independent 256 MiB per-file ceiling from the download pipeline: each file is now bounded by the aggregate output limit, which remains overflow-checked.
- Added a disk-capacity preflight before any chunk retrieval. It requires capacity for the decoded chunk cache + final files + a 512 MiB safety reserve, and fails early with a clear storage-space error.
- The file writer remains disk-backed; it does not allocate a full Data buffer for the large PCK. Chunk decoding remains separately bounded at 64 MiB per chunk. No access restrictions or source-selection behavior changed.
- Improved size-limit diagnostics to report actual file size and configured limit.
- Added regression coverage that accepts a 300 MiB file under the 2 GiB aggregate limit, confirms the old 256 MiB bound rejects it, and tests storage-budget arithmetic, insufficient capacity and overflow handling.
- Latest application code SHA: 857506d904a1e3ed3e06f339e6e86364bee0984b.
- Latest CI Run #475: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47800459733, workflow run ID 47800459733, currently in progress at the time of this note. Do not mark the large-file fix validated until iOS build and all smoke tests pass. Earlier runs #470–#474 correspond to intermediate commits and were canceled by concurrency after newer commits arrived; they are not failures.
- This commit is not yet physically tested on iPad. After CI success, user should install/sign the new IPA and retry the same item 3829924471. Verify the storage preflight report, chunk progress, file assembly, per-file SHA-1 and complete output.

### Manual real transfer baseline

- User manually triggered workflow_dispatch Run #469 on branch head 35063e9381b114a5547beb36a1092493e90cc666: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47797810452.
- The run succeeded, and its actual Supply Station transfer step succeeded for item 3851749171: AppID 2868840, manifest 2699260170733534171, 2 files, 3 chunks, 1,706,730 output bytes, per-file SHA-1 verified, temporary output cleanup verified.
- This validates the preceding code's bounded live file-transfer path; it does not test the new large-file limits, which are still pending CI and iPad retest.

- PR #2 remains Draft/Open/Unmerged. main remains unchanged. Do not merge before the large-file fix passes CI and the same large item is retried successfully on the device.


### Follow-up — large-file fix passed Run #475

- Application-code commit `857506d904a1e3ed3e06f339e6e86364bee0984b` completed Actions Run #475 successfully: <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47800459733> (run ID `47800459733`, completed 2026-12-07T10:30:40Z).
- Confirmed successful steps: generic iOS Release build; all 75 smoke tests; local HTTP direct-download progress/cancellation/status/bounded-response integration; Steam directory/PICS/anonymous-CM and STS2 browse/RequiredItems probes; Supply Station catalog/detail/descriptor probes; unsigned IPA package/upload.
- Regression coverage `testDiskBackedDepotWriter` passed, including acceptance of a 300 MiB manifest file under a 2 GiB aggregate output allowance, rejection under the old 256 MiB per-file bound, disk-budget arithmetic, one-byte-insufficient capacity and overflow rejection.
- Logs show the storage-preflight code executed in the CI UGC mock/live probe path and emitted the expected fields. This validates the code path on GitHub's macOS runner, not the actual available-space result on the user's iPad.
- The optional selected-item real Supply Station UGC transfer step was `skipped` on Run #475 (push event/manual opt-in). The run proves the new code builds/tests and the descriptor probe works; it does not prove a full real UGC file transfer at the new larger limits.
- New unsigned IPA artifact: ID `16050529948`, name `WorkshopDownloader-unsigned-IPA`, size 1,276,968 bytes, uploaded artifact ZIP SHA-256 `43948c9b2c4ef0438b5bad896c71ada666122f551598e5e1130ec434869065c3`, expires `2026-12-14T10:30:35Z`. Download URL: <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47800459733/artifacts/16050529948>. Unsigned; it must be signed before iPad installation.
- Latest application-code fix is CI-validated. The same large item `3829924471` has not yet been retried on the physical iPad. That device test is still required before calling the original issue closed.
- When the user retries item `3829924471`, inspect the storage-preflight values (`largestFileBytes`, `totalOutputBytes`, `decodedChunkBytes`, `availableBytes`, `requiredWithReserveBytes`), then chunk progress, final file assembly and per-file SHA-1. If the preflight rejects the item, use the measured manifest and capacity values to decide the next change; do not blindly raise bounds.


### 2026-12-07 — Detail sheet scroll-position reset reported; fix pending CI/device acceptance

- User reported that after tapping “查看” to open a Workshop item detail, scrolling partway down unexpectedly jumps back to the top.
- Reviewed `ContentView.swift`: both Steam and Supply Station detail sheets wrapped a single finite detail card in a `ScrollView`, while each card itself returned a root `LazyVStack`. The card also contains sections whose presence can update as task/progress/prerequisite state changes. The lazy stack was unnecessary for these finite detail screens and is a plausible source of scroll-layout invalidation during parent state refreshes; the exact runtime trigger has not been reproduced on a physical device.
- Changed both detail-card roots from `LazyVStack` to ordinary `VStack`.
- Added stable, item-qualified identities to the Steam and Supply Station detail ScrollViews. The identity changes only when the selected AppID/PublishedFileID changes, not when the same item’s task/progress state refreshes.
- Code commit: `925c35f0fe01c779891ff2cb8bab1dbd3a12a535`.
- Actions Run #477: <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47805058567>, currently in progress at the time of this note. Do not hand the build to the user or mark the scroll fix CI-validated until the run passes.
- This is a layout-level mitigation, not physical confirmation. After CI passes, install the new IPA and test long Steam details and Supply Station details by scrolling through the middle repeatedly, including while any other download task updates. Confirm that the scroll position remains stable and that the “前置检查” sheet still opens normally.
- PR #2 remains Draft/Open/Unmerged; main is unchanged.


### Follow-up — detail scroll fix passed Run #477

- Detail scroll fix code commit `925c35f0fe01c779891ff2cb8bab1dbd3a12a535` completed Actions Run #477 successfully: <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47805058567> (run ID `47805058567`, completed 2026-12-07T10:58:35Z).
- Generic iOS Release build succeeded; all 75 smoke tests passed; local HTTP direct-download progress/cancellation/status/bounded-response checks passed; all scheduled live metadata/authorization diagnostic probes completed successfully.
- The manual selected-item Supply Station UGC transfer step was skipped by design because Run #477 was a push event; this run does not claim a new real file transfer.
- Unsigned IPA artifact: ID `16053462138`, name `WorkshopDownloader-unsigned-IPA`, size 1,277,137 bytes, uploaded artifact ZIP SHA-256 `05a75a281ee149cc7b23ae2b09555d6ba5735faabdb3039d1e70151362518edc`, expires `2026-12-14T10:58:30Z`. Download URL: <https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47805058567/artifacts/16053462138>. Unsigned; it must be signed before iPad installation.
- The code change is CI-validated, but scroll position has not yet been physically confirmed on iPad. User acceptance should test both Steam and Supply Station detail sheets, repeatedly scrolling through long descriptions and checking that a same-item task/progress state refresh does not jump the view to the top. Also confirm the prerequisite review sheet still presents normally.
- Current app code after Run #477 has not changed; subsequent commit `8760f12532324e027b9183a0c47c6c40f4edf54d` only documents this CI result. PR #2 remains Draft/Open/Unmerged; `main` remains unchanged.


## 2026-12-07 — Preview fallback implementation passed CI Run #516

- Latest app code SHA: `1c951d5a4e90bcfc897d9269696fb4c383ae573a`.
- GitHub Actions Run #516: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47828615588; completed successfully at 2026-12-07T13:37:23Z UTC (second attempt). The first attempt was cancelled before build execution; rerun completed normally.
- Generic iOS Release build succeeded; all 76 smoke tests passed, including `testSteamCMPublishedFileDetailsParser` and `testSteamWorkshopPreviewURLBatchParser`; local HTTP download progress/cancellation/status/bounded-response integration passed.
- Live Steam prerequisite probes reconfirmed: Minty Spire 2 `3737336234` → BaseLib `3737335127`; BaseLib returned a parsed, verified empty RequiredItems list; target `3847749746` → RitsuLib `3747602295` through anonymous Steam CM. These are runner-side live metadata results, not physical iPad acceptance.
- Steam directory/PICS/anonymous CM and STS2 Workshop browse probes completed. The optional manual Supply Station UGC transfer step was skipped; no new real UGC file transfer is claimed.
- Supply Station catalog and descriptor probes both returned HTTP 502. Treat this as a provider availability failure during this CI run; it does not validate the provider's current health.
- Unsigned IPA artifact ID `16066011114`, size 1,328,777 bytes, artifact URL https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/47828615588/artifacts/16066011114, expires `2026-12-14T13:37:16Z`. Uploaded artifact ZIP SHA-256: `80e58a95b1ad9b598f82482e2a2f8503b6a4077874643f30b1307321647198d8`. It must be signed before installation.
- Required physical iPad acceptance: install this revision after signing; verify Supply Station images actually render and identify whether Steam Web API or Steam CM supplied their URLs; recheck prerequisite result/progress and repeat-download messaging for item `3847749746`. No image rendering or UI fix is claimed from CI alone.
- PR #2 description updated with Run #516 and the acceptance boundary. PR remains Draft/Open/Unmerged; `main` remains unchanged.


## 2026-12-09 — Device preview acceptance, Run #591 success, and detail-cache follow-up

### Physical device logs (2026-12-09 16:54–16:56 UTC)

- First-entry Steam browse auto-load is confirmed on device: `initial-entry-auto` scheduled, direct Steam CM QueryFiles returned 30 rows, next page available, elapsed about 1.4 seconds.
- The UI requested `searchRelevance` while the query was empty. This is intentionally normalized to `trending7Days` in both `SteamWorkshopClient.searchWorkshop` and `SteamCMAnonymousClient.requestWorkshopBrowse`; the UI helper text already explains that empty searches fall back to the 7-day trend. Do not label this as a sort-mapping defect.
- Adaptive CM selection behaved correctly: the initial measured winner was `cmp2-hkg1.steamserver.net:443` (~887 ms). A subsequent cached attempt did not open its WebSocket in time, so the affinity was cleared and the directory refreshed. A new measured winner `cmp3-hkg1.steamserver.net:443` was selected (~842 ms), then reused successfully on subsequent calls (~739–974 ms). This confirms failover/reselection as well as fast cache reuse; do not hard-code HK as the preferred region.
- Supply Station display-only Steam preview fallback resolved 30/30 through Steam CM. The first few cells initially appeared with zero candidates while enrichment was still pending; after the CM response, five visible thumbnails fetched from `images.steamusercontent.com`, were assigned to image state, and reached `imagePresent=true`.
- Repeated page refreshes emitted `all current items already have cached Steam previews`; a concurrent duplicate request was also suppressed. This confirms cache preservation and request deduplication on the physical device.
- Steam Web API detail calls still intermittently timed out (`-1001` / `-1005`), but a detail preview fallback through Steam CM succeeded. These are transient transport failures, not proof of Steam CM failure.
- Steam CM RequiredItems returned a verified empty list for item `3851660845`; another selected item `3847749746` returned one prerequisite, `3747602295`, which itself returned a verified empty list.

### GitHub Actions Run #591 — attempt 3 passed

- Run #591: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/48319802585, run ID `48319802585`, attempt 3, application SHA `b59ef014fe9a7c1efb0916fc1037ac7562189905`, completed successfully at 2026-12-09T16:11:37Z.
- Generic iOS Release build passed; all 81 smoke tests passed; local HTTP direct-download progress/cancellation/status/bounded-response tests passed; package and upload passed.
- Live STS2 prerequisite probes verified Minty `3737336234` -> BaseLib `3737335127`, BaseLib's declared RequiredItems list empty, and `3847749746` -> RitsuLib `3747602295`.
- Live Supply Station catalog probe returned 30 items for AppID 2868840; item detail identity matched. Descriptor probe for `3847749746` returned mode UGC, file-size information, manifest and depot present, 8 endpoints, no direct file URL. This is descriptor readiness, not a new file-transfer test.
- The manual opt-in Supply Station UGC transfer step was skipped on this normal push. Do not claim Run #591 performed a real UGC file transfer.
- STS2 anonymous Manifest authorization sample: 5 eligible items, 0 granted, 5 access denied; Steam returned EResult 15 for the sampled public Workshop item Manifest request codes. Respect this Steam access boundary; do not attempt bypasses or third-party token relays.
- Control sample AppID 646570 / item `3677098410` completed anonymous CM Manifest request-code, manifest fetch, manifest parse, and chunk download/decode. This validates the generic public pipeline on that separate app, not STS2 anonymous manifest access.
- Run #591 unsigned IPA artifact: `16304193407`, size 1,539,688 bytes, SHA-256 `a0a7bd2741c1df3f3e3831e098b1c086ef7526513f60467f1e9896c3fb1f50f3`, expires 2026-12-16T16:11:31Z. Artifact URL: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/48319802585/artifacts/16304193407. Unsigned; it must be signed before installation.
- The repeated pre-run cancellations were runner-allocation symptoms (runner_id 0, no steps, no artifacts); attempt 3 actually acquired a runner and completed. Do not describe attempts 1–2 as compile/test failures.

### Sort diagnostic follow-up

- Current code maps `recentlyUpdated` to Unified QueryFiles query type 21. Steam's official `EPublishedFileQueryType` documentation identifies 21 as `RankedByLastUpdatedDate`: https://partner.steamgames.com/doc/webapi/IPublishedFileService.
- Run #591 returned all 9 sort requests successfully, but the diagnostic comparison of result order against `time_updated` was not strictly descending for `recentlyUpdated` (both QueryFiles-derived IDs and Steam Community SSR metadata were sampled). The enum mapping itself is documented correctly; whether the observed order reflects Steam-side indexing/cache semantics or a request/data issue remains unresolved. Do not silently reorder results client-side without verifying the authoritative sort contract and effect on pagination/cursors.

### Detail preview cache follow-up (CI pending)

- Device logs showed opening Supply Station detail for `3851660845` triggered another Steam Web API preview lookup even though the list had already cached a working Steam preview URL; API failure was followed by a successful CM fallback.
- Commit `a91bba0a864a1781923ff6df9a310ab3130e27f8` changes `ContentView.swift`: merge a list item's cached Steam preview URL into refreshed detail metadata by PublishedFileID; skip further lookup when the cache exists; otherwise use Steam CM first and Steam Web API only as fallback.
- Actions Run #592: https://github.com/SX103057/q7m4v9c2-n8x5p1r6/actions/runs/48355828251, run ID `48355828251`, application SHA `a91bba0a864a1781923ff6df9a310ab3130e27f8`, queued at last check. Do not mark this change CI-validated until the Release build and all 81 smoke tests pass; no artifact yet.
- PR #2 remains Draft/Open/unmerged; `main` remains `f01900b5d8be74e34fc3ac2f611a430ef0d77e97`. Do not merge or alter `main` without explicit authorization.

 
## 2026-12-09 — Steam detail sheet latency diagnosis and CM-first detail metadata

### User reproduction and root cause

- Device logs for opening STS2 item 3851660845 show lookup starts at 16:54:31 UTC; api.steampowered.com Details request times out at 16:54:52 (-1001); the client waits 2 seconds and retries; HTTP 200 arrives at 16:54:55.
- The Steam API request alone therefore consumed about 24 seconds. The subsequent RequiredItems calls through Steam CM took about 0.9–2.7 seconds.
- Source review found two causes: the Steam result-row 查看 action only passed a preferred description string, while .sheet(item: $itemDetails) could not present until fetchDetails returned; and SteamWorkshopClient.fetchDetails queried the Web API first despite the same item being available through Steam CM.
- Supply Station detail is a separate route: it opens immediately using catalog data and enriches it asynchronously. Do not conflate that with the Steam result-row route above.

### Fix staged on the feature branch

- Detail presentation now uses the already-returned Steam browse row's title, description and preview to open the detail sheet immediately. The row-derived summary is labeled as a search-result summary until the full details arrive.
- While metadata is being verified, download controls remain unavailable and show a progress state; the placeholder does not claim a direct URL is absent or that the item is not downloadable.
- If the user dismisses the early detail sheet before enrichment finishes, the late result is discarded instead of reopening the sheet.
- Extended the existing Steam CM PublishedFile.GetDetails parser to read consumer AppID, filename, file size, file URL, hcontent_file, full/short descriptions, update time, visibility and banned state.
- CM details requests can request the full description. Steam CM is now the primary source for full public item metadata; Web API remains a fallback when the CM response fails, is incomplete, or does not contain a usable direct-URL or UGC mapping.
- The existing API fallback validation for public visibility and ban status remains in place. CM results are accepted only with explicit public visibility, no banned flag, matching PublishedFileID, successful result, and sufficient download metadata. Unknown/incomplete CM responses fall back to API rather than being misreported.
- Extended testSteamCMPublishedFileDetailsParser with full-detail field coverage and a request-builder assertion for full-description mode. Smoke-test count remains 81.
- Physical device acceptance still required: click 查看 for a Steam row and verify the sheet appears immediately; then verify Steam details CM: succeeded and total lookup time. If CM is incomplete, confirm the log says API fallback and that the sheet remains visible while metadata is loading.
- Keep PR #2 Draft/Open/unmerged and main unchanged.


## 2026-12-10 — Steam browse image resilience and search scroll retention

- Run #594 (Actions ID `48363054135`) completed successfully on feature commit `3f1be78c58bb276334bbee133a133d758cccbb21`: generic iOS Release build, all 81 Steam/depot smoke tests, direct-download progress/cancellation integration tests, public Steam/PICS/CM/STS2 browse/dependency probes, Supply Station catalog/detail/descriptor probes, and unsigned IPA packaging/upload all passed. The manual opt-in real Supply Station UGC transfer step was skipped. Artifact ID `16312932705`, size 1,558,801 bytes, ZIP SHA-256 `6e0756e0d3d53ccd3f495679b46d467b02adc26b20b1560eec70b55b2759eac6`, expires `2026-12-16T17:39:12Z`; unsigned and not yet physically installed.
- User reported two further observations: a few Steam browse thumbnails are missing; tapping Steam search unexpectedly jumps the scroll position to a fixed top-of-results position, unlike Supply Station.
- Code diagnosis: Steam's search button and keyboard submit explicitly called `scrollProxy.scrollTo("steam-workshop-results-top")`. In addition, page-1 searches immediately emptied `browseItems`, collapsing the ScrollView while the request was pending. Supply Station does not do either: it preserves the last successful catalog until a replacement succeeds.
- Image diagnosis: Steam browse rows used bare `AsyncImage` with one URL and no diagnostics/retry/cache path; Steam QueryFiles results may omit preview URLs, and only Supply Station had an asynchronous Steam CM -> Web API metadata fallback for missing preview IDs.
- Implemented on the feature branch: Steam searches retain the previous result set and scroll height until a successful replacement; the search button and keyboard submit no longer force-scroll, while existing explicit pagination/sort scroll behavior remains unchanged. The previous result header marks the set as updating or stale after failure.
- Steam QueryFiles parser retains up to five deduplicated preview candidates. Items without any candidate schedule a non-blocking batched fallback through anonymous Steam CM, then Steam Web API only for IDs still missing; late results apply only if the same Steam AppID/page/query/sort is still active. Download source and Steam access authorization are unchanged.
- The two source-specific thumbnail implementations were consolidated into a shared cached loader used by both Steam and Supply Station. It tries available candidate URLs in order and retries transient/HTTP 5xx/429 failures once; logs now identify source, PublishedFileID, host, candidate and attempt.
- Smoke fixture now asserts that multiple QueryFiles preview candidates are preserved. This change awaits CI and physical iPad acceptance. Device acceptance should confirm: a few previously missing Steam previews load when Steam metadata supplies a candidate; missing/unavailable images still fail visibly as a placeholder without blocking result display; Steam search while scrolled retains the viewport rather than jumping; new results replace the old list only after success; failed searches keep and label the prior results. No physical acceptance is claimed yet.
- PR #2 must remain Draft/Open/unmerged; main stays at `f01900b5d8be74e34fc3ac2f611a430ef0d77e97`.


## 2026-12-10 device-log follow-up and preview lifecycle fix

- CI run #596 for commit `c6d4dbd6c3796d1fd68439f108f30cf20e191c8d` completed successfully: iOS Release build, parser smoke tests, local download/cancellation checks, live Steam/PICS/CM and Supply Station probes, unsigned IPA packaging/upload. The manual live Supply Station UGC file transfer remained skipped; no full real-file transfer proof is claimed.
- Device log sample (2026-12-10 09:01–09:02 UTC): STS2 Steam CM browse returned 30 items in about 0.8–1.5 seconds using the cached measured HK CM endpoint. Visible Steam preview requests succeeded from `images.steamusercontent.com`. Supply Station preview fallback performed a Steam CM GetDetails batch for 30 IDs and reported `requested=30, resolved=30`; its resolved images then loaded successfully.
- The UI log `requestedSort=searchRelevance` followed by CM `sort=trending7Days` is expected for an empty search field: `SteamWorkshopClient.searchWorkshop` deliberately maps empty-query Search Relevance to the seven-day trending default. The UI text already states this. A non-empty search query is needed to exercise text relevance.
- Repeated `Workshop preview view disappeared/appeared` events are consistent with LazyVStack row lifecycle. Source inspection found the actual avoidable work: every re-run of the preview view's `.task(id:)` began by clearing `image`, then reloaded/redecoded the same URL even when `@State` still held a successful image. This could cause a visible placeholder flash despite successful cached responses.
- Follow-up fix on the feature branch: retain an already-loaded per-view image on row reappearance, and add a bounded shared NSCache for decoded preview images keyed by URL, so a recreated row can reuse its decoded UIImage before issuing another URLSession request. URLCache remains in place as the disk/network response cache.
- PR #2 remains Draft/Open/Unmerged. Do not merge or modify `main` without explicit approval.


## 2026-12-10 — pagination scroll-to-top regression follow-up

- User's latest device logs show Steam Workshop browse page 1, page 2, and a return to page 1 all succeeded through anonymous Steam CM. Page requests returned 30 items in about 0.9–1.6 seconds. The log excerpt contains successful browse requests but no direct scroll-position instrumentation.
- The same logs validate the preview fallback: Steam browse thumbnails loaded from `images.steamusercontent.com`; Supply Station catalog rows initially had no preview candidates, then Steam CM `PublishedFile.GetDetails` resolved 30/30 candidates for page 1 and page 2. The images then loaded, frequently through the shared decoded-memory cache. This supports the metadata fallback path; it is not evidence of a real UGC file transfer.
- User reports pagination no longer returns to the top. Source inspection found Previous/Next still called `scrollProxy.scrollTo` immediately before starting the asynchronous page request. The request then updates the page and replaces the LazyVStack rows, which can override or invalidate the earlier scroll operation. This is the leading source-level explanation; device reproduction has not been independently observed.
- Fix committed on the feature branch as `af9ade9daf81c284ebaaef27d9f9665c8e90c052` (`Restore scroll-to-top after successful Workshop pagination`): Previous/Next now use a shared async helper; it awaits the page request, confirms the target page actually became active and contains results, yields once for SwiftUI to apply the new page, then scrolls to the stable results-header ID. Failed paging does not falsely scroll to a non-existent new page. Search button and keyboard submit remain non-scrolling so the earlier viewport-retention behavior is preserved.
- PR #2 remains Draft/Open/Unmerged; current base/main remains `f01900b5d8be74e34fc3ac2f611a430ef0d77e97`. The pagination fix awaits CI and physical iPad acceptance. After installing the matching build, verify Next and Previous each move to the first result after the replacement completes; also confirm search while scrolled does not jump.
