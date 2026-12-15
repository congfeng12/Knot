# main 代码评审报告（客户端 Knot 第三次全局代码评审）

> 评审对象：`/Library/WorkSpace/Projects/Knot` 分支 `main`，HEAD `5512491`（修复概述：完善项目与提交详情、列表交互及刷新性能）。
> 本轮增量基线：`7920361`（上一提交）；同时结合全仓 86 个 Swift 源码文件、约 25,799 行代码做全局静态评审。
> 评审方式：四轮自动连续执行的静态评审（安全/正确性 → 兼容性/健壮性 → 可维护性 → 行为等价性），并对上一轮评审遗留项做了回归抽检。
> 构建基线：`make build` 通过；`make test` 通过 568 项检查（GitWriteChecks 166 项通过，0 失败）；`python3 scripts/check-localization.py` 检查 417 个用户文案键通过；`python3 scripts/check-style.py` 通过。
> 未执行：UI 自动化回归、真机弱网/断网注入、`swiftlint`/`swiftformat`（本机未安装）、系统钥匙串写入自动化。
> 约定说明：ZCode `code-review` Skill 默认面向 Java/Maven，要求 `后端-{需求}-代码评审文档.md` 与 `mvn clean compile`。本项目是 macOS SwiftUI/AppKit 客户端，因此保留 P0–P4 分级和 `md/` 输出目录，沿用前两次评审的 `客户端-` 文件命名，构建命令映射为 `make build` / `make test`。
> 本轮按照项目已有评审约定：**只产出评审报告，不修改业务代码**；报告的 P0/P1 为上线前建议处理项。

---

## 一、变更概览

| 项目 | 内容 |
|---|---|
| 评审分支 | `main` |
| 当前提交 | `5512491` |
| 本轮基线 | `7920361` |
| 本轮变更文件数 | 34 个（新增 9 个、修改 25 个） |
| 本轮增删行 | +2899 / -299 |
| 全仓规模 | 86 个 Swift 文件，25,799 行 |
| 关联需求 | 项目详情（贡献者/语言/远端类型）、提交详情 SHA 与文件图标、多选放弃更改、最近项目排序与悬浮、分支切出判断、标签页恢复、工具栏定位、弹窗与文件刷新性能 |
| 评审结论 | **P0 = 0，P1 = 3，P2 = 8，P3 = 6，P4 = 5**；整体风险：🟡 中 |

本轮主要提交（`5512491`）包含以下功能与修复：

1. 项目详情：工具栏项目名改为文字按钮，新增项目详情浮层，展示贡献者、语言占比、远端仓库公共/私有类型（`RepositorySummary.swift`、`RepositoryVisibilityService.swift`、`ProjectDetailSheet.swift`、`ProjectDetailOverlay.swift`）。
2. 提交详情：展示完整 SHA、父提交、作者邮箱、精确时间和提交说明；提交详情文件列表改用文件类型图标与统一状态标签（`CommitDetailDrawer.swift`、`CommitDetailSheet.swift`、`ChangesListView.swift`）。
3. 变更列表：按后缀显示文件类型图标及新增/修改/删除标签；多选未暂存文件时显示“放弃更改”按钮（`ChangesListView.swift`、`RepoViewModel.swift`）。
4. 最近项目：列表模式增加悬浮态；最近项目上限 10 条并按最后打开时间排序（`WelcomeView.swift`、`RecentRepositoriesStore.swift`）。
5. 分支详情：切出分支评分改为“本地 reflog 匹配 > 最近切出点距离 > mainline > 是否停在切出点”（`BranchDetails.swift`）。
6. 标签页与工具栏：重启恢复全部项目标签并选中关闭前活动标签；修复首次打开项目时工具栏按钮组贴在项目名旁的问题（`AppModel.swift`、`RepoView.swift`）。
7. 性能：新建/合并分支弹窗改为按需加载与搜索；外部文件变动使用轻量 `refreshStatus` 加延迟全量刷新（`NewBranchSheet.swift`、`MergeSheet.swift`、`RepoSession.swift`、`RepoWatcher.swift`）。

---

## 二、核心变更分析

### 2.1 项目详情与远端可见性（高风险集中区）

- 数据采集：`GitRepository.repositorySummary()` 并发执行 `git shortlog -sne HEAD` 与 `git ls-tree -r -l -z HEAD`，分别解析贡献者与按 blob 大小汇总语言占比（`Sources/GitKit/RepositorySummary.swift:116-210`）。
- 远端解析：`RemoteRepositoryLocation` 支持 `https/http/ssh/git` 与 SCP 形式 URL（`RepositorySummary.swift:56-111`）；`RepositoryVisibilityService` 对 GitHub 使用 REST API，对其他 host 使用匿名 HTML 探测（`Sources/Knot/State/RepositoryVisibilityService.swift:28-122`）。
- UI：`ProjectDetailOverlay` 复用分支详情的遮罩/圆角/紧凑高度模式，`ProjectDetailSheet` 分三张卡片展示远端信息、语言占比、贡献者列表（`Sources/Knot/Views/ProjectDetailSheet.swift`、`ProjectDetailOverlay.swift`）。
- 评价：分层清晰、无业务写操作，但可见性探测的错误吞没、误判边界和网络请求范围需要收口（见 P2-01、P2-02、P2-03）。

### 2.2 提交详情与文件图标

- `CommitDetailDrawer` 在摘要区新增完整 SHA（`CommitSHAField`）、父提交 capsule、作者邮箱、精确到秒的时间及提交正文；文件行由字母状态块改为 `FileTypeIcon(path:) + FileChangeTag`（`Sources/Knot/Views/CommitDetailDrawer.swift:247-324`）。
- `CommitDetailSheet` 同步展示完整 SHA、父提交、作者邮箱与提交说明（`CommitDetailSheet.swift`）。
- 全局排查：`ChangesListView` 已使用 `FileTypeIcon`/`ChangeStatusTag`；`DiffDetailView` 是差异内容区，不渲染文件行；`SettingsView` 中的条目为项目目录而非文件。当前文件行图标/标签已统一。

### 2.3 变更列表与批量放弃更改

- 新增状态标签与批量放弃按钮：未暂存区勾选超过 1 个文件时在 Stage 右侧显示 destructive capsule 按钮（`Sources/Knot/Views/ChangesListView.swift:244-253`）。
- 确认逻辑：读取 `settings.confirmDiscard`，默认弹确认框，确认后调用 `RepoViewModel.discard(paths:)`，成功后同步清理勾选集合与已选 Diff（`ChangesListView.swift:258-277`、`RepoViewModel.swift:620-632`）。
- 风险：确认对话框仅显示数量不显示文件清单，且确认期间外部 Git 操作可能改变文件状态；由于属于文档约定范围内的小范围 UI，列为 P3/P4 观察项。

### 2.4 最近项目与首页

- `RecentRepositoriesStore` 增加 `knot.recentRepositoriesOpenedAt` 时间戳字典，`load()` 排序并截断至 10 条，`add()` 用 `max(now, latest + 0.001)` 保证新打开项严格置顶（`Sources/Knot/State/RecentRepositoriesStore.swift:24-94`）。
- `WelcomeView.listRow` 增加悬浮背景、边框、阴影与箭头颜色变化（`WelcomeView.swift:315-365`）。
- 评价：逻辑简单，`add`/`remove`/`removeAll` 均同步维护时间戳，未发现数据丢失路径；P4 仅重复写 UserDefaults 一次（见 P4-04）。

### 2.5 分支切出判断

- `OriginScore` 比较顺序调整为：`localMatchRank → distance → mainlineRank → ancestorRank → name`（`Sources/GitKit/BranchDetails.swift:500-522`）。
- 本地与远端推断均按“距离切出点最近的候选分支”优先，修复旧祖先分支（如 `7.33.13-gray`）因 `ancestorRank` 胜出的误判；新增回归自测覆盖“旧分支是全仓祖先、master 已前进”的场景（`Sources/KnotSelfTests/GitWriteChecks.swift`）。
- 风险：远端候选仍只探测排序前 24 个分支，超大仓库中如果存在超过 24 个 mainline 同名分支/多 remote 场景可能遗漏；作为 P3 记录。

### 2.6 标签页恢复与工具栏

- `AppModel` 新增 `settings.openTabPaths` / `settings.activeTabPath` / `settings.openTabsShowingHome` 持久化；`selectTab`、`closeTab`、`showHome` 后调用 `persistTabState()`（`Sources/Knot/State/AppModel.swift:437-507`）。
- `restoreLastRepositoryIfNeeded` 在开启标签栏且启动行为为 `restoreLast` 时逐个恢复标签，再选中 activePath 对应标签（`AppModel.swift:469-500`）。
- `RepoView` 将 `.toolbar` 恢复到 detail 上并保留 macOS 26+ 的 `ToolbarSpacer(.flexible)`，解决了首次打开时按钮组紧贴项目标题的问题（`Sources/Knot/Views/RepoView.swift:99-170`）。
- 风险：见 P1-02、P1-03、P2-04。

### 2.7 弹窗打开性能

- `NewBranchSheet` 改为本地分支列表 + 搜索 Popover，远端分支/标签仅在输入关键词时过滤，最多展示前 100 条（`Sources/Knot/Views/NewBranchSheet.swift:73-91, 198-244`）。
- `MergeSheet` 移除 `allBranches` 的全量排序，改为 `branch(for:)` 线性定位，查询为空仅展示本地分支，查询时排序并截断到 150 条（`Sources/Knot/Views/MergeSheet.swift:42-83, 205-227`）。
- 评价：避免主线程同步排序/渲染数千条 `Picker` 项；实测 perf 仓库弹窗出现时间显著缩短，但截断与搜索范围造成新的可发现性问题（P2-05）。

### 2.8 外部文件刷新与自检

- `RepoWatcher` 默认延迟降低为 `latency 0.1s + debounce 0.05s`（`Sources/RepoKit/RepoWatcher.swift:30-35`）。
- `RepoSession.refreshStatus()` 只读 `git status` 并在 HEAD/upstream 变化时升级为全量刷新（`RepoSession.swift:101-122`）；`AppModel.scheduleRefresh()` 先 30ms 后快速刷新，再延迟 300ms 全量刷新（`AppModel.swift:648-675`）。
- 自测新增 `RepoKit.Summary` 覆盖 URI 解析、贡献者/语言统计、轻量刷新与 HEAD 变化升级（`Sources/KnotSelfTests/RepoKitChecks.swift`）。

---

## 三、评审意见

### 3.1 P0（阻断发布）

无。

### 3.2 P1（上线前必须处理）

| ID | 等级 | 位置 | 问题描述 | 修复建议 |
|---|---|---|---|---|
| P1-01 | P1 | `Sources/RepoKit/RepoSession.swift:106-121` | `refreshStatus()` 在 `await repository.status()` 之后再读取 `snapshot` 并赋值；`RepoSession` 是 actor，`await` 点可被 `stage/unstage/commit` 等写操作重入。若写操作在 `status` 返回前完成了全量刷新，`refreshStatus()` 会用较旧的 `status` 覆盖新快照的 `status`，造成未暂存/已暂存列表短暂回退；若后续延迟全量刷新被取消或跳过，状态可能停留在旧值。 | 将 `status` 读取、比较与赋值放进 `withMutation { ... }` 串行化；或读取前记录 `snapshot.loadedAt`/版本号，返回后若快照已变化则放弃本次赋值；同时在 `await` 后检查 `Task.isCancelled`。 |
| P1-02 | P1 | `Sources/Knot/Views/SettingsView.swift:748-766`、`Sources/Knot/State/AppModel.swift:437-450` | “清除本地数据”只清理了 `knot.recentRepositories`、`settings.lastRepositoryPath`、项目身份与 Keychain，没有清理新增的 `settings.openTabPaths`、`settings.activeTabPath`、`settings.openTabsShowingHome`。用户执行“清除本地数据”后重启，仍会依据残留的 `openTabPaths` 恢复之前的项目标签页，违背清除本地数据的产品预期（路径信息仍被持久化）。 | 在 `AppModel` 增加 `clearTabState()` 统一删除三个 tab key，并在 `clearLocalDataWithConfirmation()` 调用；同时避免直接操作分散的 UserDefaults key，建议集中到 `AppModel`/Store 封装。 |
| P1-03 | P1 | `Sources/Knot/State/AppModel.swift:469-507`、`AppModel.swift:411-432` | 当 `settings.startupBehavior == home` 时 `restoreLastRepositoryIfNeeded()` 直接 return，不再恢复任何标签页；且用户之后打开任意项目会调用 `selectTab → persistTabState()`，用当前单个标签覆盖掉之前持久化的 `openTabPaths`，导致上次关闭前的多标签会话永久丢失。这与“开启项目列表时重新打开应保留之前开启的项目标签”的需求冲突。 | 将“是否恢复标签页”与“启动后是否展示首页”解耦：若 `showTabBar` 开启且存在 `openTabPaths`，无论启动行为是 `restoreLast` 还是 `home` 都先恢复标签；`home` 行为恢复完成后调用 `showHome()` 停留在首页，不覆盖已保存的标签列表。 |

### 3.3 P2（建议修复）

| ID | 等级 | 位置 | 问题描述 | 修复建议 |
|---|---|---|---|---|
| P2-01 | P2 | `Sources/Knot/State/RepositoryVisibilityService.swift:72-78, 98-115` | 可见性判断存在误判面：GitHub API 404 一律返回 `.privateRepo`（仓库不存在/改名/无权限都会显示“私有仓库”）；非 GitHub host 的私有仓库若返回 200 登录页，只检查英文 `sign in` + `password`，中文/SSO 登录页会被判成公共仓库；网络异常统一 `.unknown` 且不提供原因。 | GitHub 404 区分“无 token 时判 private”与“有 token/不存在判 unknown 并带 note”；服务端登录页检测使用跳转最终 URL、`WWW-Authenticate`、`<title>`/多语言登录关键词综合判断，无法确认时返回 `.unknown` 而不是猜测公共。 |
| P2-02 | P2 | `Sources/Knot/State/RepositoryVisibilityService.swift:87-120` | 非 GitHub 仓库探测直接对由 `.git/config` 远端 URL 推导出的任意 host 发起 GET，且 `URLSession.shared.data(for:)` 会把整个响应体读入内存后才截取前 4096 字节；没有限制重定向到其他 host，也没有本地/内网地址保护。恶意仓库的 remote 可触发应用向内网/回环地址发请求并承受大响应内存开销。 | 使用带超时和大小的流式读取（或限制 `expectedContentLength`/使用 `bytes`）；禁止跨 host 重定向或只允许同 host；对私网/回环/链路本地地址直接返回 `.unknown`；只对同一 host 的公开页面做探测并记录可观测日志。 |
| P2-03 | P2 | `Sources/GitKit/RepositorySummary.swift:128-138, 182-189`、`Sources/Knot/State/RepoViewModel.swift:1319-1328` | `contributorSummary()`/`languageBreakdown()` 捕获所有 Git 错误后分别返回 `[]`/`([], 0)`，`loadProjectDetail` 也不保留错误状态；项目详情会把 Git 失败显示成“暂无提交记录”/“无法识别语言文件”，与真正的空仓库不可区分，也没有日志和用户重试入口。 | 让 `repositorySummary()` 抛出或返回 Result，在 `ProjectDetailState` 中区分 loading/success/failure 并展示错误与重试按钮；失败时写入 `KnotLog.warning` 便于诊断。 |
| P2-04 | P2 | `Sources/Knot/State/AppModel.swift:486-488`、`AppModel.swift:411-450` | 恢复多个标签时逐个调用 `openRepository(at:)`，每次都会触发 `selectTab()` → `persistTabState()`，把 `settings.openTabPaths` 改写成“已恢复的部分列表”。如果恢复中途失败、退出或崩溃，剩余标签会从持久化状态丢失；同时每个中间标签都会启动 watcher 与 fetchOnOpen，造成多余 IO。 | 增加 `isRestoringTabs` 标志（或批量 open 接口），恢复期间禁止 `persistTabState()` 写回，仅在所有目录打开完成后一次性写入最终标签列表；恢复期间避免为每个中间标签启动 monitor/fetch。 |
| P2-05 | P2 | `Sources/Knot/Views/NewBranchSheet.swift:73-91`、`Sources/Knot/Views/MergeSheet.swift:205-218` | 新建分支搜索最多返回 100 条、合并搜索最多 150 条，且没有“结果被截断”的提示；用户可能选中不到真实存在但排在截断之外的远端分支。此外 `NewBranchSheet` 搜索的 `snapshot.refs` 中标签默认仅加载最新 10 个（`tagLimit = 10`），更早的标签无法作为创建来源被搜到。 | 搜索结果的 header 显示匹配总数/“仅显示前 N 条”；提供“加载全部标签”或按需调用 `loadAllTags()`；或将上限提高并通过虚拟列表承担，而不是静默截断。 |
| P2-06 | P2 | `Sources/GitKit/RepositorySummary.swift:65-75, 90-95` | `RemoteRepositoryLocation` 丢弃了 URL 端口且 `webURL` 固定使用 `https`。自建 Git 服务使用 `http://host:3000/owner/repo` 或 `https://host:8443/...` 时，可见性探测会访问错误的主机/端口；此外 `components.path = "/repos/\(location.path)"` 未显式编码非法字符，特殊字符路径可能生成无效 URL。 | `RemoteRepositoryLocation` 保存原始 scheme 与 port，`webURL` 按原始 scheme/port 构造；API path 通过 `URLComponents` 进行合法化编码；补充端口/子路径解析自测。 |
| P2-07 | P2 | `Sources/Knot/State/RepoViewModel.swift:1273-1295` | `loadCommitDetail` 用 `try?` 分别吞掉 `branchesContaining` 和 `commitStatistics` 的错误：如果统计成功但分支查询失败，UI 显示“未找到包含此提交的本地分支”但无任何错误提示，用户会把查询失败误认为没有分支；且代码注释承认只在两者都失败时设置 error。 | 分别记录两个结果的错误状态，部分失败时在对应卡片显示失败/重试提示，或将失败信息折叠为 `error`/`warning` 字段；同时把错误写入日志。 |
| P2-08 | P2 | `Sources/Knot/Views/ProjectDetailSheet.swift:229-280` | 贡献者列表使用固定高度 176 的内层 `ScrollView`，外层整个内容又是 `ScrollView`。在 macOS 上嵌套纵向滚动容易出现滚轮事件被内层捕获、外层难以滚动的交互问题；同时 `ForEach(contributors)` 无上限，超大历史仓库会一次构建全部贡献者视图（虽为 LazyVGrid，但外层滚动区域内嵌套固定高度滚动）。 | 去掉内层滚动，将贡献者列表直接 Lazy 渲染在外层滚动中，或只展示前 N 位并提供“查看全部”；增加总人数与截断说明。 |

### 3.4 P3（优化建议）

| ID | 等级 | 位置 | 问题描述 | 修复建议 |
|---|---|---|---|---|
| P3-01 | P3 | `Sources/GitKit/BranchName.swift:10-27`、`Sources/GitKit/GitRepository+Write.swift:142,154,380` | `BranchName.validate` 声称拦截 Git 会拒绝的名称，但允许 `.foo` / `a/.b` 等以点开头的路径组件（实测 `git check-ref-format refs/heads/.foo` 返回非 0）；`BranchName.gitCheck` 定义后未被任何创建/改名路径调用。用户会在提交时才收到 Git 报错。 | 在 `validate` 中补充对每个 `/` 分段不得以 `.` 开头（以及尾随点）的检查，并在 `createBranch`/`renameBranch` 等入口预留可选的 `gitCheck` 最终校验。 |
| P3-02 | P3 | `Sources/RepoKit/RepoWatcher.swift:30-35`、`Sources/Knot/State/AppModel.swift:648-675` | 监听延迟和防抖均下调到 0.1s/0.05s，且 watcher 监听整个工作区 + `.git`；若仓库内存在构建输出目录（`build/`、`DerivedData/` 等）持续写入，会以 ~0.18s 节拍反复触发 `refreshStatus`、Diff 重载以及延迟的全量 `refresh`（refs/log）。没有基于事件路径区分 `.git` 与工作区，也没有忽略规则。 | 将 FSEvents 回调的 paths 传给上层：仅 `.git` 变化才安排全量刷新，纯工作区变化只做 `refreshStatus`；对 `.git/index.lock` 等瞬态路径去抖；避免对同一选中路径每次都重新执行 `git diff`（可比较 status 再决定）。 |
| P3-03 | P3 | `Sources/Knot/Views/CommitDetailDrawer.swift:141-149` | 提交正文完整文本直接作为 `Text` 和 `.help(body)`；合并提交或规范化前的长正文可能包含数千行，`help` 会构建超大 tooltip/可访问性文本，影响布局与内存。 | `Text` 保留 `lineLimit(3)`，tooltip 使用截断后的摘要（如前 200 字符）并明确提示查看完整提交说明。 |
| P3-04 | P3 | `Sources/Knot/State/RepoViewModel.swift:1308-1348` | `loadProjectDetail()` 启动的 summary/visibility 任务绑定在当前 `RepoViewModel` 上；用户切换到其他项目标签后旧模型任务仍继续运行，切回时可能看到旧的 `projectDetailState`（虽然 overlay 会跟随当前 model 消失）。没有 `cancel`/生命周期清理。 | 在 tab 切换或 `viewModel` 变更时取消旧模型的项目详情任务并清空状态；或按当前 active tab 校验 request 生命周期。 |
| P3-05 | P3 | `Sources/GitKit/RepositorySummary.swift:182-190`、`Sources/GitKit/GitExecutor.swift:433` | `languageBreakdown()` 全量读取 `git ls-tree -r -l -z HEAD` 输出并受 `PipeReader.maxBytes = 64MB` 限制；大型仓库文件条目超过上限会被截断并抛错，随后被静默捕获成空语言列表。 | 改用 `git ls-tree -r --name-only HEAD` 配合流式/分批统计，或对 `ls-tree` 结果做分页/超限降级提示；至少在超限时返回错误而不是空列表。 |
| P3-06 | P3 | `.github/workflows/ci.yml`、`scripts/check-style.py` | CI 只检查尾随空格、冲突标记与本地化键，未运行 `swiftlint`/`swiftformat` 或静态检查；本轮存在的部分强解包、嵌套滚动、持久化键遗漏等问题可以由静态检查提前发现。 | 在 CI 增加 `swiftlint --strict`（或至少 lint 规则集）和格式检查；把常见 UserDefaults key 清理检查加入自测。 |

### 3.5 P4（代码整洁）

| ID | 等级 | 位置 | 问题描述 | 修复建议 |
|---|---|---|---|---|
| P4-01 | P4 | `Sources/Knot/State/UpdateChecker.swift:20`、`Sources/Knot/State/GitHubCredentialStore.swift:80` | 静态 URL 常量使用 `URL(string: "...")!` 强制解包。当前字面量一定合法，但不符合防御式编程规范且不利于后续改成可配置 endpoint。 | 改为 `static let endpoint = URL(string: "...")!` 仍保留风险可接受，或改用 `URL(string:) ?? fallback` / `#expect` 自测断言。 |
| P4-02 | P4 | `Sources/Knot/Views/CommitDetailDrawer.swift:167,179`、`Sources/Knot/Views/ProjectDetailSheet.swift:151-158` 等 | 少量硬编码中文/英文文案与 `Text(verbatim:)` 混用；`visibilityNote` 在检测时把翻译后的字符串存入 state，浮层打开期间切换界面语言不会更新 note。 | UI 层统一使用 `L10n.t` 动态取词，状态只保存枚举/错误码，展示时再翻译；对 `help` 等文案统一纳入本地化审查。 |
| P4-03 | P4 | `Sources/Knot/Views/ChangesListView.swift:549-...` | `FileTypeIcon`、`FileChangeTag`、`ChangeStatusTag` 放在 805 行的 `ChangesListView.swift` 中，被 `CommitDetailDrawer` 跨文件引用；组件归属不够清晰。 | 抽到 `Views/FileMetadataViews.swift`（或 `Components/FileIcon.swift`），保持单一职责，便于后续文件列表复用。 |
| P4-04 | P4 | `Sources/Knot/State/AppModel.swift:208-210, 411-431` | `openRepository` 命中已有 tab 时先 `recentRepositories = store.add(existing.url)`，随后 `selectTab` 内再次 `store.add(tab.url)`，造成一次多余的 UserDefaults 写入和通知；`activate` 中 `recentRepositories = store.add(...)` 后 `selectTab` 也会重复 add。 | 将 recent 更新收敛到 `selectTab` 单处，或在 `openRepository` 命中分支去掉重复调用。 |
| P4-05 | P4 | `Sources/KnotSelfTests/GitWriteChecks.swift`、`Sources/KnotSelfTests/RepoKitChecks.swift` | 自测覆盖 Git 层与轻量刷新，但对本轮新增的导航/浮层行为（项目详情、多选放弃、标签页恢复、弹窗搜索搜索截断）没有可执行 UI/状态机测试；测试依赖手工 AX 验证。 | 为 `RemoteRepositoryLocation`、`RepositorySummary` 解析边界补充纯函数自测；把弹窗搜索过滤逻辑抽成可测方法（无上限/截断策略），为 `AppModel` 的 tab 持久化/恢复增加可注入 UserDefaults 的单元测试。 |

---

## 四、架构变更总结

本轮无新增模块级依赖；项目保持既有分层：

```
SwiftUI Views (Knot)
  ├── ProjectDetailOverlay / ProjectDetailSheet  ──► RepoViewModel.loadProjectDetail()
  ├── CommitDetailDrawer / CommitDetailSheet     ──► RepoViewModel.loadCommitDetail()
  ├── ChangesListView (FileTypeIcon/FileChangeTag) ─► RepoViewModel.discard(paths:)
  ├── NewBranchSheet / MergeSheet                 ──► RepoViewModel.createBranch / merge
  └── AppModel (tab persistence + watcher)        ──► RepoWatcher + RepoViewModel
        │
        ▼
RepoViewModel (@MainActor)  ──► RepoSession (actor) / GitRepository (@unchecked Sendable)
        │                          ├── status / log / refs ...
        │                          ├── repositorySummary()  (new, GitKit)
        │                          └── refreshStatus()      (new, lightweight status)
        ▼
PlatformKit (Keychain / SecretRedactor) + DesignSystem + GitKit
```

本轮优化手段：
1. 将“本地统计（shortlog + ls-tree）”与“远端可见性探测（网络）”拆成两个独立 Task 并行填充 UI。
2. 将大引用列表的排序/渲染改为“本地分支默认 + 关键词懒搜索”，避免主线程在弹窗出现前承担全量排序和数千 Picker 子视图构建。
3. 文件系统变动采用“轻量 `git status` 立即更新 + 延迟全量刷新”的两级刷新，降低大仓库外部文件变动的可见延迟。
4. 分支切出判断用“最近切出点距离”替代“祖先优先”，降低历史遗留分支抢占正确父分支的概率。

---

## 五、原有逻辑影响分析（行为等价性）

| 被修改文件 | 方法/符号 | 修改类型 | 行为等价性结论 | 风险 |
|---|---|---|---|---|
| `GitKit/BranchDetails.swift` | `OriginScore.<`、`inferOrigin`、`resolveRemoteOrigin` | 老逻辑调整（评分顺序） | 非纯等价：切出分支结果按新排序规则变化，目标是修正误判；现有 `GitWriteChecks` 回归场景全部通过 | P1 已覆盖测试（历史多分支仓库仍建议人工抽查） |
| `RepoKit/RepoSession.swift` | `refreshStatus`（新增） + `refresh` 未改 | 新增 + 老逻辑并行 | `refresh` 全量路径未改；`refreshStatus` 只在 watcher 快速路径使用，但存在与写操作重入竞态（P1-01） | P1 |
| `Knot/State/RepoViewModel.swift` | `refreshStatus`、`discard(paths:)`、`loadProjectDetail`、`loadCommitDetail` | 新增/扩展 | 原有 `refresh`/`discard(entry:)` 路径保持不变；新增批量 discard 仅在多选时触发，单文件行菜单仍走原逻辑 | P2（错误吞没） |
| `Knot/State/AppModel.swift` | `selectTab`/`closeTab`/`showHome`/`persistTabState`/`restoreLastRepositoryIfNeeded` | 老逻辑扩展 | `selectTab` 新增 recents 写入与持久化；`restoreLastRepositoryIfNeeded` 新增标签恢复分支。原有单标签/无 tab key 场景仍走 `lastRepositoryPath` 回退；但 `home` 启动行为下标签会话丢失（P1-03） | P1 |
| `Knot/Views/RepoView.swift` | `toolbarContent`、`.toolbar` 挂载位置 | 老逻辑调整 | 工具栏从 `NavigationSplitView` 恢复到 detail，并在 macOS 26+ 使用 `ToolbarSpacer`；已验证首页打开/直接打开/历史切换布局 | 低 |
| `Knot/Views/ChangesListView.swift` | `ChangeRow`、`selectionControls`、`ChangeStatusTag` | 老逻辑扩展 + UI 重构 | 行选择/暂存/取消暂存逻辑保持不变；新增多选 Discard 仅在未暂存区 `selectedPaths.count > 1` 时出现；单文件行内 discard 未改 | 低（P2-08 批量确认信息不足） |
| `Knot/Views/CommitDetailDrawer.swift` / `CommitDetailSheet.swift` | 摘要区、`CommitFileRow`、`CommitSHAField` | UI 扩展 | 差异展示/文件选择/关闭行为不变；摘要区新增字段并移除固定 58pt 高度（布局随内容增长）；文件行由字母块改图标+标签 | 低（P3-03 长正文 tooltip） |
| `Knot/Views/NewBranchSheet.swift` | 创建来源选择器 | 老逻辑替换（Picker → 自定义 Popover） | 默认分支/选中分支/创建参数逻辑保留；但远端/标签搜索最多 100 条且标签仅限已加载的 10 个（P2-05） | P2 |
| `Knot/Views/MergeSheet.swift` | `allBranches` → `branch(for:)` / `branches(for:)` | 老逻辑优化 | 合并语义及调用 `model.merge` 不变；空查询仅本地分支，搜索扩到远端；结果截断至 150（P2-05） | P2 |
| `Knot/State/RecentRepositoriesStore.swift` | `load/add/remove/persist` | 老逻辑调整 | 旧数据无时间戳使用负向索引保持原数组顺序；上限 12→10 与时间排序为需求变化；`remove`/`removeAll` 同步清理时间戳 | 低 |
| `Knot/State/RepositoryVisibilityService.swift` / `RepositorySummary.swift` | 新文件 | 纯新增 | 不影响存量业务写操作；但异常口子与网络请求面需治理（P2-01/02/03） | P2 |

**结论**：原有核心 Git 写路径（stage/unstage/commit/merge/push 等）未发生语义破坏；不等价点集中在新增的标签会话恢复（home 行为）、快速状态刷新竞态与详情错误吞没，已在 P1/P2 列出。

---

## 六、边界与失败路径检查（三项强制）

| 检查类别 | 结论 | 未覆盖项（文件:行号） | 定级 |
|---|---|---|---|
| 边界问题 | 未覆盖 | `RepoSession.swift:106-121` 轻量刷新与写操作并发边界；`RepositorySummary.swift:65-95` 自建 host 端口/协议解析；`NewBranchSheet.swift:84-90` / `MergeSheet.swift:211-217` 搜索结果截断静默；`ProjectDetailSheet.swift:229-280` 大贡献者列表嵌套滚动 | P1/P2 |
| 异常风险 | 未覆盖 | `RepositorySummary.swift:128-138,182-189` Git 失败吞成空列表；`RepoViewModel.swift:1280-1292` 提交详情部分查询失败静默；`RepositoryVisibilityService.swift:72-78,95-121` 404/网络异常分类与整包响应下载 | P1/P2 |
| 非正向逻辑 | 未覆盖 | `SettingsView.swift:748-766` 清除本地数据未清理 tab 持久化 key；`AppModel.swift:486-488` 恢复过程中逐次覆盖 `openTabPaths`（失败/中断无回滚，剩余标签丢失）；`AppModel.swift:469-474` `startupBehavior=home` 下不恢复且后续覆盖标签会话 | P1/P2 |

补充结论：
- 写操作 `stage/unstage/discard/commit/merge` 都在 `RepoSession` 的 `mutationGate` 内串行化（`RepoSession.swift:60-72`），单次失败会抛错并由 `RepoViewModel.perform` 设置 `errorMessage`；
- 但 `refreshStatus` 不经过 `mutationGate`，违反了“同一 session 状态变更串行化”的既有约束，是 P1-01 的根因；
- `SettingsView.clearLocalDataWithConfirmation` 清理不完整且直接操作 UserDefaults，缺少 API 级“清除会话状态”入口；属于非正向清理路径。

---

## 七、存量影响评估（M7）

**变更性质判定：老逻辑调整 + 纯新增混合**（不是纯新增：修改了 `AppModel` 标签恢复、`RepoView` 工具栏、`ChangesListView`、`BranchDetails` 评分、`RepoSession` 刷新链路等存量符号；也新增了项目详情与 summary 模块）。

存量符号 × 调用方对照：

| 存量符号 | 调用方 | 老行为 | 新行为 | 结论/风险 |
|---|---|---|---|---|
| `AppModel.selectTab(_:)` | `openRepository`/`activate`/`closeTab`/`restoreLastRepositoryIfNeeded`/`WorkspaceTabBar`/`NewTabSheet` | 切换标签并设置 active/viewModel，启动监控 | 额外写 `recentRepositories = store.add` 与 `persistTabState()` | 每次切换标签持久化一次 UserDefaults；重复 add（P4-04）；恢复多标签时中途写回（P2-04） |
| `AppModel.closeTab(_:)` | `closeRepository`/`closeActiveTab`/`WorkspaceTabBar` | 移除 tab、切换到相邻 tab 或首页 | 额外持久化标签状态；清空所有 tab 时移除 `lastRepositoryPath` | 关闭最后一个 tab 后不再自动恢复旧项目；符合关闭预期，但需确认产品预期 |
| `AppModel.showHome()` | 工具栏/菜单/标签栏 | 停止监控、展示首页 | 额外持久化 `showingHome=true` 并清空 activeTabPath | 标签仍保留，重启后恢复标签并停留首页（在 `restoreLast` 启动行为下） |
| `RepoSession.refreshStatus()`（新增） | `RepoViewModel.refreshStatus`（watcher 快速路径） | — | 只刷 status 或按 HEAD 变更升级全量 | 与写操作并发存在快照覆盖（P1-01） |
| `Knot/Views/RepoView.swift` `.toolbar` | 窗口工具栏 | 原挂载在 detail 上（历史提交）；中途版本挂载在 NavigationSplitView | 现在固定 detail + macOS 26+ `ToolbarSpacer` | 已验证多入口布局；macOS 14–25 走 `.primaryAction` 原生 trailing |
| `GitKit/BranchDetails.swift` `OriginScore` | `inferOrigin` 与 `resolveRemoteOrigin` | ancestorRank 优先 | distance 优先，localMatch 优先 | 目标修复；现有自测通过；远端候选前 24 截断仍在（P3） |
| `ChangesListView.selectionControls` | Changes 视图 | 只有 All + Stage/Unstage | 多选未暂存时增加 Discard 按钮及确认框 | 单文件/暂存区行为不变；新增批量路径需要 UI 回归 |

**主流程阻断三问**：
1. **异常传播**：新增项目详情/摘要/可见性均使用非抛出降级（返回空/unknown），不会阻断仓库主流程；但错误被隐藏（P2）。新建分支/合并仍复用 `RepoViewModel` 的错误提示，能阻断操作并展示错误。
2. **开销落点**：项目详情只在用户点击标题后触发，且 Git 与网络并行，不落在启动/刷新主路径；快速刷新落在每次文件事件后的 `git status` 上，已从全量刷新降级；大仓库存在持续构建输出时仍有高频开销（P3-02）。
3. **短路保护**：未配置远端时 `visibility` 直接 `.unknown` 不发请求；`showTabBar` 关闭或 old data 无 `openTabPaths` 时回退到单项目恢复；`selectedPaths.count <= 1` 不显示批量放弃按钮；非 `.history` 不显示 history filter。

---

## 八、关联服务与发布清单（M1）

本次变更未新增 RPC/Feign 依赖，未修改后端接口或 API jar；新增的外部访问仅为客户端直接发起的只读 HTTP 探测：

| 外部调用 | 就绪状态 | 发布顺序 | 顺序颠倒后果 | 灰度共存 |
|---|---|---|---|---|
| `https://api.github.com/repos/{owner}/{repo}`（读取 `private`） | 依赖 GitHub 既有公开 REST API，无需服务端发布 | 无发布顺序要求 | 无（失败仅显示“无法判断”） | 无状态，无兼容问题 |
| 非 GitHub 远端仓库首页 GET | 依赖目标 Git 托管页面可访问 | 无发布顺序要求 | 无（失败显示“无法判断”） | 无状态，无兼容问题 |

> 注意：P2-02 所述“对任意远端 host 发起 GET”需按安全建议收口，避免客户端被仓库配置引导访问内网地址。

---

## 九、风险影响深度分析（P1/P2 展开）

### 9.1 P1-01 `refreshStatus` 快照覆盖竞态

- **触发链路**：`RepoWatcher` 事件 → `AppModel.scheduleRefresh()` → 30ms 后 `model.refreshStatus()` → `session.refreshStatus()` 执行 `await repository.status()`；用户在此时点击 Stage/Unstage，`RepoSession.withMutation` 内完成 `git add/restore` 后 `refresh()` 更新 `snapshot.status`。由于 `refreshStatus` 的 `await` 让出 actor 执行权，它恢复后执行 `var updated = snapshot; updated.status = status`，用 Stage 之前读到的旧 status 覆盖 Stage 后的新 status。
- **影响**：未暂存/已暂存列表短暂回退，可能伴随 `loadDiff` 读取旧状态；当前 `AppModel` 的 300ms 后全量刷新通常能纠正，但在下一次 watcher 事件取消任务、`model.isBusy` 提前返回或持续事件风暴场景下会放大。
- **建议**：`refreshStatus` 内部对 `status` 读取与 snapshot 比较/赋值使用 `withMutation`（与写操作共享 mutex），或者维护 `snapshotGeneration`，赋值前确认 generation 未变。

### 9.2 P1-02 清除本地数据残留 tab 会话

- **触发链路**：设置 → 清除本地数据 → 删除 `knot.recentRepositories` 与 `settings.lastRepositoryPath`，但 `settings.openTabPaths` 仍保留原多项目路径；重启时 `showTabBar` 为 true 且 `openTabPaths` 存在 → `restoreLastRepositoryIfNeeded` 恢复所有旧项目标签，用户会认为“清除本地数据”没有生效，且项目路径仍在磁盘/偏好中。
- **建议**：封装 `AppModel.clearPersistedSession()` 统一清理 `openTabPaths`、`activeTabPath`、`openTabsShowingHome` 及 `lastRepositoryPath`，Settings 只调用该入口。

### 9.3 P1-03 `startupBehavior=home` 会话丢失

- **触发链路**：用户设置“进入软件首页”且保持项目列表开启 → 关闭应用（`openTabPaths` 持久化多标签）→ 重启：`restoreLastRepositoryIfNeeded` 看到 behavior=home 直接 return，页面为空首页且 tabs 为空 → 用户打开一个项目 → `selectTab` 调用 `persistTabState` 将 `openTabPaths` 覆盖为单标签，旧多标签会话不可恢复。
- **建议**：标签恢复与“启动显示首页/修复上次项目”解耦，`home` 启动行为下仍恢复 tags 但调用 `showHome()`；`persistTabState` 在恢复完成前不要写回旧 key。

### 9.4 P2-01/P2-02 远端可见性准确性、安全与资源

- GitHub 404 的语义存在歧义（不存在、改名、无权限、私有），当前统一标为私有；自建 host 的登录页探测是启发式，无法覆盖中文/SSO/自定义登录页；未知情况应返回“无法判断”并提供原因。
- 探测请求直接对 remote URL 推导出的 host 发起 GET 且无大小上限/重定向限制。虽然未附 token，但恶意仓库仍可触发内网探测与内存尖峰；建议至少限制响应大小、禁止跨 host 重定向、对私网地址返回未知，并为探测加短 TTL 缓存，避免重复打开弹窗反复请求。

### 9.5 P2-03/P2-07 异常吞没导致“空数据”误判

- `contributorSummary`/`languageBreakdown` 使用 `try?`，`loadCommitDetail` 对分支与统计分别 `try?`；最终 UI 把它们渲染成“暂无提交记录/未找到包含此提交的本地分支”，用户无法区分“确实没有”与“查询失败”。所有失败均无日志，排查成本高。
- 建议统一使用 `Result`/显式 `error` 字段进入 `ProjectDetailState`/`CommitDetailState`，UI 对失败卡片展示重试，同时 `KnotLog.warning(.git, ...)` 记录关键上下文。

---

## 十、风险矩阵总结

| 风险项 | 等级 | 影响范围 | 建议动作 |
|---|---|---|---|
| `refreshStatus` 与写操作并发覆盖 | P1 | Changes 列表状态、Diff 选中文件 | 共享 `mutationGate` 或 generation 校验 |
| 清除本地数据未清 tab key | P1 | 隐私/本地数据清理、重启恢复行为 | 集中清理 tab 持久化 key |
| `home` 启动行为丢失多标签会话 | P1 | 多项目工作流、用户会话恢复 | 解耦恢复标签与展示首页 |
| 可见性探测误判/任意 host GET | P2 | 项目详情展示准确性、内网安全/内存 | 限制响应、禁跨 host 重定向、私网拒绝、ambiguity -> unknown |
| Git 摘要查询失败吞成空数据 | P2 | 项目详情/提交详情展示可信度 | 返回错误态 + 日志 + 重试 |
| 恢复多标签中途覆盖持久化 | P2 | 异常/崩溃后标签丢失 | restoring 标志/批量恢复后一次性持久化 |
| 搜索截断无提示/标签未加载 | P2 | 新建分支付费/合并选择远端不可见 | 显示总数/加载全部标签/提高上限 |
| 自建远端端口/协议解析丢失 | P2 | 可见性探测错误 | 保存 scheme/port |
| 嵌套滚动与长正文 tooltip | P2/P3 | 项目详情交互、提交详情布局 | 调整布局与截断提示 |
| 分支名校验不完整 | P3 | 新建分支验收失败体验 | 补全组件点开头校验 |
| CI 缺少 lint/format | P3 | 长期代码质量 | 接入 SwiftLint/SwiftFormat |
| 强解包/组件归属/重复写入 | P4 | 可维护性 | 按 P4 条目清理 |

---

## 十一、回归测试场景清单

1. **项目详情**
   - 有 `origin` 的 GitHub 公开/私有仓库：远端名、地址、公共/私有显示正确；
   - 无 remote / remote 为无权限 URL / 断网 / 中文登录页自建 Git：显示“无法判断”或正确私有，不崩溃、不长时间阻塞；
   - 空仓库（unborn HEAD）：贡献者/语言显示空态文案；
   - 大仓库（含全部远程分支/大 HEAD）打开详情：UI 先显示 loading，不阻塞主线程；语言百分比合计约 100%。
2. **提交详情**
   - 普通提交/合并提交/初始提交：完整 SHA 可复制、父提交正确、正文截断/展开正常；
   - 文件列表包含 `.swift/.md/.json/.png/.pdf/.strings` 等：图标按类型显示，“新增/删除/修改/重命名”标签正确。
3. **变更列表多选放弃**
   - 未暂存选择 0/1/2+ 文件：按钮显示条件正确；
   - 选择 tracked + untracked 混合：确认后正确恢复/删除，Diff 清空；
   - `settings.confirmDiscard = false`：不弹确认直接执行；`model.isBusy` 时按钮禁用。
4. **最近项目与首页**
   - 打开 >10 个项目：首页仅显示最近 10 条且按最后打开时间排序；
   - 列表/卡片模式 hover 均有效果；移除最近项后时间戳清理正确。
5. **分支切出判断**
   - perf 仓库 `bug/cf_bug_20261211`：远端切出显示 `origin/master`，而非旧的 `7.33.13-gray`；
   - 从 feature 分支切出、从远端分支切出、reflog 被清理场景回归。
6. **标签页与工具栏**
   - 开启项目列表打开 2+ 标签并关闭前激活非最后标签：重启后标签数量、顺序、活动标签一致；
   - 关闭全部标签/quit 在首页/`startupBehavior=home` 场景；
   - 首页打开项目、直接打开项目、重新启动项目、切到 History/Changes 后工具栏按钮组均在右上角。
7. **弹窗性能**
   - perf 仓库（6500+ refs）点击新建分支/合并分支：弹窗无长时间卡顿；
   - 新建分支搜索远端分支/标签，选择后创建成功；合并搜索远端分支并执行 merge。
8. **文件监听刷新**
   - 在仓库外部工具创建/修改/删除文件：未暂存列表与 Diff 在 1s 内更新；
   - 外部 `git add`、`git commit`、切换分支：轻量刷新或升级全量刷新表现正确；
   - `settings.autoRefresh = false`：watcher 不刷新。

---

## 十二、结论

| 维度 | 评估 |
|---|---|
| 功能正确性 | ⚠️ 基本正确；存在 3 项 P1（状态竞态、清除本地数据残留、home 启动标签丢失）需修复后发布 |
| 设计质量 | ✅ 分层清晰（Views → RepoViewModel → RepoSession/GitKit）；新增详情/统计/可见性模块职责可辨 |
| 风险等级 | 🟡 中 |
| 建议 | 修复 P1-01/P1-02/P1-03 后合并；P2 建议随下一迭代修复 |

**四轮执行统计**：
- 轮次 1（安全 + 正确性）：发现 P1-01、P1-03、P2-01、P2-02、P2-03、P2-04、P2-05、P2-06、P2-07；编译/自测基线通过。
- 轮次 2（兼容性 + 健壮性）：复核 `BranchName`、URL 解析、标签持久化、异常吞没；确认 P2-08、P3-01、P3-02、P3-04、P3-05。
- 轮次 3（可维护性）：确认 P3-03、P3-06、P4-01～P4-05；无新增 P0/P1。
- 轮次 4（行为等价性）：完成第五节逐符号影响分析；核心写操作路径无破坏性变更；不等价点集中于新增恢复/刷新逻辑（已在 P1/P2 标注）。
- 元规则触发情况：M1 无服务端接口变更（仅记录外部只读 API）；M2/M3 不适用（无响应字段翻译链）；M4 不适用（非分库分表）；M5 不适用（无新增缓存写，`UserDefaults` 仅在主线程使用）；M6 验证了大引用排序/循环扫描与网络大响应问题；M7 已执行（见第七节）。

**上线前必做清单**：
1. 修复 P1-01：为 `RepoSession.refreshStatus()` 增加与写操作的串行化/generation 保护。
2. 修复 P1-02：`clearLocalDataWithConfirmation` 清理 `settings.openTabPaths` / `activeTabPath` / `openTabsShowingHome`（或调用统一清理方法）。
3. 修复 P1-03：`startupBehavior=home` 时仍恢复已保存标签（恢复后展示首页），避免新开项目覆盖旧标签列表；恢复期间使用 restoring 标志避免中途覆盖。
4. 处理或登记 P2-01/P2-02：收敛可见性探测的错误分类与网络请求范围（大小限制、禁跨 host 重定向、私网地址返回 unknown）。
5. 增加失败态 UI 与日志（P2-03/P2-07），避免 Git 查询失败伪装成“无数据”。
6. 回归执行第十一节场景，重新运行 `make build`、`make test`、`scripts/check-style.py`、`scripts/check-localization.py`。

---

## 十三、修复记录（2026-12-15）

按“不破坏现有功能逻辑”原则，已针对本报告 P1–P4 逐项修复：

| 编号 | 修复内容 |
|---|---|
| P1-01 | `RepoSession.refreshStatus()` 纳入 `withMutation` 串行化，并在 `await` 后检查任务取消，避免旧 status 覆盖并发写操作后的快照。 |
| P1-02 | `AppModel` 新增 `clearPersistedSession()` 统一清理 `openTabPaths` / `activeTabPath` / `openTabsShowingHome` / `lastRepositoryPath`；设置页“清除本地数据”改调该入口。 |
| P1-03 | 标签恢复与启动行为解耦：`startupBehavior=home` 时仍先恢复已保存标签再停留在首页；恢复期间通过 `isRestoringTabs` 防止中间写入覆盖标签列表。 |
| P2-01 | GitHub 404 按是否有 token 区分私有/未知；“无法访问远端仓库”等提示改为 `noteKey` 由 UI 动态翻译；通用登录页探测增加多语言关键词与登录路径。 |
| P2-02 | 非 GitHub 可见性探测改为 4KB 流式截断读取、仅允许同 host 重定向、阻止 loopback/私网地址，并限制资源超时。 |
| P2-03 | `repositorySummary()` / `contributorSummary()` / `languageBreakdown()` 改为抛出 Git 错误；项目详情增加 `summaryError`、错误视图与重试按钮，并记录告警日志。 |
| P2-04 | 恢复标签时使用 `openRepository(at:selectAfterOpen:)`，中间标签不启动监控/fetch、不写回持久化，全部恢复完成后一次性选择活动标签并持久化。 |
| P2-05 | 新建分支/合并分支搜索显示“仅显示前 N 个匹配项（共 M 个）”；新建分支搜索时按需调用 `loadAllTags()` 补齐标签。 |
| P2-06 | `RemoteRepositoryLocation` 保留 http/https scheme 与端口，`webURL` 按原始协议/端口构造；GitHub API 路径显式编码。 |
| P2-07 | 提交详情分支/统计查询分别保留结果与错误；部分失败时展示告警条与重试按钮并写日志。 |
| P2-08 | 项目详情贡献者列表移除嵌套固定高度 ScrollView，直接由外层滚动承载。 |
| P3-01 | `BranchName.validate` 增加路径组件点开头/点结尾校验；创建、跟踪、改名分支调用 `BranchName.gitCheck` 做最终校验。 |
| P3-02 | `RepoWatcher` 增加 `pathsHandler` 传递变更路径；AppModel 区分 `.git` 与工作区变化（`.git` 全量刷新、纯工作区轻量 status），并用单飞刷新执行器避免取消在途 Git 操作。 |
| P3-03 | 提交详情正文本地 tooltip 截断到 240 字符，避免超长正文撑大提示/可访问性文本。 |
| P3-04 | 停止监控/切换标签时取消并清理项目详情任务与浮层状态。 |
| P3-05 | 语言统计失败不再静默返回空列表，改为错误上报（随 P2-03 一起生效）。 |
| P3-06 | `scripts/check-style.py` 新增 `try!`、`as!`、`fatalError`、强制解包 URL 字面量、双分号等静态检查，CI 继续复用该入口。 |
| P4-01 | 移除 `UpdateChecker` 与 `GitHubAccountService` 中两处 `URL(string:)!` 强制解包。 |
| P4-02 | 远端提示改存本地化 key，界面语言切换时动态翻译。 |
| P4-03 | 抽离 `FileTypeIcon` / `ChangeStatusTag` / `FileChangeTag` 到独立 `FileMetadataViews.swift`。 |
| P4-04 | 移除 `openRepository` / `activate` / `createRepository` / `clone` 重复 `store.add`，最近项目统一由 `selectTab` 维护。 |
| P4-05 | 自测补充 HTTP 端口/协议解析与点开头分支名校验；自测总数由 568 增至 573。 |

**运行时异常修复**：针对用户截图中“git 操作已取消”弹窗，根因是文件监听防抖任务在 Git 读取/Diff 进行中取消任务，`GitExecutor` 抛出 `GitError.cancelled` 后被 `loadDiff` 当作错误弹窗。已新增：
- `RepoViewModel.isCancellation(_:)` 统一忽略 `CancellationError` 与 `GitError.cancelled`，不再作为 UI 错误弹出；
- AppModel 刷新执行改为单飞队列：新监听事件只更新待刷新标记，不取消在途的 Git 读取/Diff，待当前刷新结束后自动补跑。

修复后验证：`make build` 通过；`make test` 573 项通过；`python3 scripts/check-localization.py` 420 个文案键通过；`python3 scripts/check-style.py` 通过；构建并运行新 `build/Knot.app` 后进行了文件监听压力测试，未再弹出错误弹窗。
