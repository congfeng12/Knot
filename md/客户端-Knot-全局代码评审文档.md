# 客户端 Knot 全局代码评审文档

> 评审方式：ZCode `custom-code-review` 规则的**单轮全量评审**。本次只产出评审报告，未修改任何业务代码，也未自动修复 P0/P1。
> 评审对象：`/Library/WorkSpace/Projects/Knot`，包含工作区未提交的分支详情改造。
> 评审时间：2026-12-15
> 基线版本：`main` 最新提交 `7518772`（`feat(ui): Nimble-style polish...`）与 `c2a80f0`（`docs: refresh README...`），外加 8 个已修改文件、1 个新增文件。
> 构建基线：`make build` 通过；`make test` 输出 `GitWriteChecks: 144 项通过，0 项失败`、`✓ 全部通过：541 项检查`；git 为 `/usr/bin/git 2.54.0 (Apple Git-157)`。

> 命名说明：ZCode Skill 默认要求 `后端-{需求}-代码评审文档.md`。本项目是 macOS SwiftUI 客户端，沿用同样的 P0–P4 分级和 `md/` 输出约定，但把前缀改为 `客户端-`，避免把客户端问题误标为后端问题。

---

## 一、结论摘要

**总体风险：中高，不建议按当前状态直接对外发布。** 代码分层和构建基线不错，分支详情、历史分页、设置页视觉等近期改造方向也合理；但存在 2 个可直接造成数据丢失的 P0、15 个应在上线前处理的 P1，以及明显的国际化、设置/菜单“看起来可用但实际没接线”问题。

| 等级 | 数量 | 结论 |
|---|---:|---|
| P0 阻断发布 | 2 | 必须立即修复：硬重置无确认、丢弃文件可能被 pathspec 通配符放大 |
| P1 必须修复 | 15 | 凭证泄露、进程/监听生命周期、并发状态、推送与合并回滚、菜单状态、核心国际化、设置假功能等 |
| P2 建议修复 | 30 | 边界、性能、可访问性、设计令牌、错误提示等 |
| P3 优化建议 | 16 | 死代码、测试、工程化、调试钩子、路径/数值边界等 |
| P4 代码整洁 | 7 | 注释失真、重复实现、构建参数、格式规范等 |

**最需要先看的 8 个问题：**

1. `HistoryView` 的“重置到此提交 → Hard”没有任何二次确认，误点即可丢失工作区改动（P0-01）。
2. `discard(paths:)` 把文件名直接当 pathspec，`foo*`、`*.swift` 这类名字会匹配并丢弃其他文件（P0-02）。
3. `GitError` 会把完整 git 参数拼进错误文案，clone URL 里的 token 可能出现在弹窗、截图和日志里；`SecretRedactor` 已实现但完全没被调用（P1-04）。
4. AI API Key 用普通 `@AppStorage` 明文落盘，但设置页文案宣称存在 macOS Keychain（P1-05）。
5. `GitExecutor` 的取消可能在进程启动前发生，之后进程仍会继续跑；clone 和分支详情没有超时/强制终止兜底（P1-01）。
6. `RepoWatcher` 用 `Unmanaged.passUnretained(self)` 作为 FSEvents context，停止监听时没有等待回调队列排空，存在 use-after-free 崩溃面（P1-03）。
7. `commitAndPush()` 在 commit 失败后仍然 push，可能把旧提交推到远端（P1-10）。
8. 菜单、Welcome、Command Palette、CloneSheet、分支右键菜单等大量文案绕过 L10n；中文界面会出现英文，英文界面会出现中文（P1-13）。

**做得好的地方：**

- `GitKit`、`RepoKit`、`DesignSystem`、`Knot` UI 分层清楚，git 子进程使用参数数组而不是 shell 拼接，避免了命令注入的主要路径。
- 解析器基本是纯函数，541 项自检覆盖解析、读写命令、会话、图布局、分支详情、脱敏和 prompt；`GitWriteChecks` 144 项通过。
- 分支详情性能优化方向正确：merge-base 复用、按 base 去重、`concurrentMap` 批处理；弹窗从 SwiftUI sheet 改为 AppKit sheet 并做高度动画，解决了原来的“闪一下再出现”。
- 分支保护、远端分支 typed confirmation、历史分页“已加载 / 总数”等近期需求已经落地。
- 代码中 `as!`、`fatalError` 基本没有；强制解包仅 3 处，且大多有前置守卫。

---

## 二、评审范围与方法

### 2.1 范围

- `Sources/GitKit`：git 子进程、命令封装、解析器、分支详情、错误与定位。
- `Sources/RepoKit`：`RepoSession` actor、快照、FSEvents、提交图布局、分页、最近仓库。
- `Sources/PlatformKit`：Keychain、脱敏、AI prompt 占位。
- `Sources/DesignSystem`：主题、按钮样式。
- `Sources/Knot`：App/SwiftUI 视图、`AppModel`、`RepoViewModel`、菜单、设置、分支详情 presenter。
- `Resources/zh-Hans.lproj/Localizable.strings`、`Resources/en.lproj/Localizable.strings`。
- `README.md`、`Resources/Info.plist`、`Makefile`、`scripts/build-app.sh` 中与版本/构建相关的描述。
- 工作区未提交改动：`BranchDetails.swift`、`RepoSession.swift`、`RepoViewModel.swift`、`BranchDetailSheet.swift`、`BranchDetailPresenter.swift`、`RepoView.swift`、`AppModel.swift`、两份 Localizable.strings。

### 2.2 规模

- `Sources` 下 64 个 Swift 文件、18,679 行。
- 热点文件：`RepoViewModel.swift` 1,171 行、`SettingsView.swift` 1,215 行、`BranchDetails.swift` 989 行、`RepoView.swift` 831 行、`HistoryView.swift` 715 行、`ChangesListView.swift` 654 行。
- 约 24 个方法达到 50 行以上（按括号深度粗略统计，不含测试）。
- 约 344 个 `public` 声明中，230 个（约 67%）没有紧邻 `///` 文档；核心模型（`RepoSnapshot`、`CommitGraphRow`、`BranchDetails`）的注释质量明显高于视图和 ViewModel。

### 2.3 方法

1. 逐文件静态阅读，重点看错误路径、取消路径、并发路径、路径/文件名边界、空仓库/裸仓库、远端 upstream、国际化键。
2. 用脚本核对：设置项引用、L10n 键差异、硬编码中文字面量、public 注释覆盖、长函数统计。
3. 运行 `make build`、`make test` 作为基线；未做 UI 自动化、fuzzing 和真机网络异常注入，运行时结论以静态证据为主。
4. 行号以当前工作区为准；未提交改造也纳入评审。

---

## 三、问题清单

### P0 — 阻断发布（2 个）

#### P0-01 [数据丢失] “重置到此提交 → Hard”没有二次确认

- 位置：`Sources/Knot/Views/HistoryView.swift:277-284`
- 现状：右键菜单直接执行 `await model.reset(to: commit, mode: mode)`；`ResetMode.hard` 的文案是“Hard（丢弃所有改动）”，但没有任何确认弹窗。
- 影响：一次误点就会执行 `git reset --hard`，未提交的工作区改动不可恢复。这是 Git 客户端最典型的高危操作，不能依赖用户“看清楚了”。
- 修复说明：
  1. 在 `HistoryView` 增加 `@State private var pendingReset: (Commit, ResetMode)?`，菜单只设置 pending 状态。
  2. 用 `.confirmationDialog` 或自定义 `ResetConfirmSheet` 展示：目标提交短 SHA、模式、将丢弃的文件数量/列表，Hard 模式用 destructive 按钮并显示“不可撤销”。
  3. 只有确认后才调用 `model.reset`；取消时清空 pending。
  4. 建议在 `RepoViewModel.reset` 内部再加一道“Hard 模式必须传入 `confirmed: true`”的参数，防止未来其他入口绕过。
- 验证：对未提交文件执行 Hard 重置，取消时文件必须保持不变；确认后才变化；错误路径要恢复弹窗状态。

#### P0-02 [数据丢失] `discard(paths:)` 把文件名当 pathspec，可能丢弃非目标文件

- 位置：`Sources/GitKit/GitRepository+Write.swift:51-68`
- 现状：
  - `git ls-files --error-unmatch -- <path>` 判断是否 tracked；
  - tracked 路径统一执行 `git restore --worktree -- <tracked>`。
  - `path` 直接来自 `StatusParser` 的文件名，没有 `:(literal)` 或 `--literal-pathspecs`。
- 影响：文件名包含 `*`、`?`、`[`、`]` 时，git 会按 glob 解释。例如用户只想丢弃名为 `foo*` 的文件，`git restore --worktree -- 'foo*'` 会同时还原 `foo1`、`foo2` 等匹配文件；如果这些文件有未提交改动，会被一并丢弃。`discardAll` 同样受影响。
- 修复说明：
  1. 所有 pathspec 统一加 literal 前缀：`":(literal)\(path)"`；或命令级加 `--literal-pathspecs`（放在子命令前：`git --literal-pathspecs restore ...`）。
  2. `stage`、`unstage`、`discard`、`ls-files` 四处都要改，不能只改 discard。
  3. 在 `StatusEntry`/`FileDiff` 层统一生成 literal pathspec，避免每个调用点手写。
  4. 增加自检：创建 `foo*`、`foo1` 两个文件，分别修改，丢弃 `foo*` 后断言 `foo1` 仍有改动。
- 验证：macOS/Linux 文件名允许 `*`、`?`、`[`；测试必须覆盖连续空格、前后空格、Unicode 文件名。

---

### P1 — 必须修复（15 个）

#### P1-01 [进程/并发] `GitExecutor` 取消可能发生在进程启动前，且缺少统一超时/强制终止

- 位置：`Sources/GitKit/GitExecutor.swift:126-194`；`GitRepository.clone`、`RepoSession.branchDetails` 的调用点。
- 现状：`withTaskCancellationHandler` 的 `onCancel` 读取 `state.process`；但 `state.setProcess(process)` 在 `process.run()` 之后才执行。如果任务在 `run()` 之前被取消，`state.process` 为 nil，`onCancel` 不会 terminate；随后 `process.run()` 仍会启动，子进程继续跑完。取消只调用 `process.terminate()`（SIGTERM），没有像 timeout 路径那样 2 秒后 SIGKILL。
- 影响：用户关闭 clone 弹窗、关闭分支详情、退出仓库后，git 进程可能继续运行；锁屏/凭证弹窗场景会卡住。`clone` 的 `timeout` 为 nil，`branchDetails` 的多个 git 调用也没有统一超时，存在永久挂起面。
- 修复说明：
  1. `ProcessState.setProcess(_:)` 内检查 `cancelled`/`timedOut`，若已取消立即 `terminate()`，并在 2 秒后 `SIGKILL`。
  2. `onCancel` 也走统一的 `cancelProcess()`，不要只判断 `process.isRunning`。
  3. 给 clone、branchDetails 的每个子命令设置合理超时（clone 可用 30–60 分钟，branchDetails 单命令 30 秒）；批量探测要有整体 deadline。
  4. 在 `process.run()` 后立即 `Task.checkCancellation()`，失败则 terminate 并返回 `.cancelled`。
  5. 增加测试：在 `run()` 前取消、在 `run()` 后取消、子进程忽略 SIGTERM 三种情况都必须结束。
- 验证：用一个 `sleep 30` 的假 git 脚本，取消后 2 秒内进程消失；关闭详情弹窗后 `pgrep` 不再有残留。

#### P1-02 [崩溃] stdin 写入使用 `FileHandle.write`，子进程提前退出时可能触发未捕获 ObjC 异常

- 位置：`Sources/GitKit/GitExecutor.swift:148-152`
- 现状：`DispatchQueue.global` 中执行 `stdinPipe.fileHandleForWriting.write(input)`；如果 git 因参数错误、hook 拒绝、磁盘满等原因提前退出，管道读端关闭，写入会抛 `NSFileHandleOperationException`/EPIPE。Swift 的 `do/catch` 捕获不了 Objective-C 异常，应用会崩溃。
- 影响：大 patch、长 commit message、pre-commit hook 失败时容易触发；属于低概率但高严重度的崩溃。
- 修复说明：
  1. 改用 `try stdinPipe.fileHandleForWriting.write(contentsOf: input)`，用 `do/catch` 捕获 Swift 错误；`close()` 也放 `defer`。
  2. 写入前检查 `process.isRunning`；写入失败时只记录 debug 信息，不要让它影响主流程。
  3. 更好的做法：用 `Process.standardInput` 的 `Pipe`，在子进程退出时主动关闭写端，并给写入加一个小超时。
  4. 增加自检：用一个立即退出的假 git 接收 10 MB stdin，断言不崩溃、返回 `.commandFailed` 而不是 crash。
- 验证：构造 `git commit -F -` 但 hook 返回 1 的场景，连续触发 20 次不崩溃。

#### P1-03 [崩溃/并发] `RepoWatcher` 的 FSEvents context 使用 `passUnretained`，停止时未与回调队列同步

- 位置：`Sources/RepoKit/RepoWatcher.swift:58`、`:95-112`
- 现状：`FSEventStreamContext` 的 `info` 是 `Unmanaged.passUnretained(self).toOpaque()`；`stop()` 只做 `FSEventStreamStop/Invalidate/Release`，没有等待 `queue` 上正在执行的回调结束。`deinit` 又调用 `stop()`。
- 影响：关闭仓库/退出应用时，如果 FSEvents 回调正在执行，`fromOpaque` 可能拿到已释放的 watcher，造成 use-after-free 崩溃。这类崩溃通常难复现、难定位。
- 修复说明：
  1. 优先使用 `Unmanaged.passRetained(self)`，并在 stream 的 release 回调或 `stop()` 中明确 `release()`；或者把 context 指向一个由 stream 强持有的 box，box 内 `weak var watcher`。
  2. `stop()` 在 `FSEventStreamInvalidate` 后对回调队列做一次同步屏障（`queue.sync {}`），确保当前回调结束再 release。
  3. `deinit` 不应依赖可能正在回调的 `self`；把资源清理放到显式的 `stop()`，`deinit` 只做兜底。
  4. 增加压力测试：反复打开/关闭仓库 500 次，同时制造文件变更。
- 验证：Address Sanitizer 下反复开关仓库无 UAF 报告。

#### P1-04 [安全] `GitError` 暴露完整 git 参数与 stderr，`SecretRedactor` 完全未使用

- 位置：`Sources/GitKit/GitError.swift:20-25`；`Sources/PlatformKit/SecretRedactor.swift`；`AppModel.describe`、`RepoViewModel` 的错误赋值。
- 现状：`GitError.commandFailed` 的 `errorDescription` 把 `arguments` 直接 `joined(separator: " ")`，并拼接 stderr。clone 的 remote URL 可能包含 `https://user:token@host/repo`；错误弹窗、截图、用户复制的反馈都会带出 token。
- 影响：凭证泄露；用户把错误截图发到 issue 或群聊时尤其危险。`SecretRedactor` 已有实现和测试，但业务代码零引用，属于“做了安全设施却没用”。
- 修复说明：
  1. 在 `GitError.errorDescription` 中统一调用 `SecretRedactor.redact(arguments:)` 和 `SecretRedactor.redact(message:)`；不要只在 clone 调用点处理。
  2. `SecretRedactor` 增加对 `https://...@`、`Authorization:`、`token=`、`password=`、`ssh://` 的覆盖；测试里加入真实格式样例。
  3. `AppModel.describe` 和所有把 `error.localizedDescription` 写进 `@Published errorMessage` 的地方，统一走一个 `presentableError(_:)`。
  4. 不要在错误文案里默认展示完整命令；debug 日志可以保留，但必须脱敏并只写 stderr。
- 验证：clone 一个含 token 的 URL 并制造失败，弹窗中只能看到 `https://***@host/...`。

#### P1-05 [安全/配置] AI API Key 明文存 UserDefaults，但 UI 宣称存在 Keychain

- 位置：`Sources/Knot/Views/SettingsView.swift:332`、`:348`、`:606`；`Sources/PlatformKit/KeychainStore.swift`。
- 现状：`settings.aiAPIKey` 是普通 `@AppStorage`，明文写入 UserDefaults；设置页文案写“Keys stay in the macOS Keychain”“Tokens are stored in the macOS Keychain”；`KeychainStore` 写了但没有任何业务调用。
- 影响：任何能读用户 Preferences 的进程/备份都能拿到 API Key；与 UI 承诺不符，属于安全与信任问题。
- 修复说明：
  1. 用 `KeychainStore(service: "com.knot.gitclient")` 读写 `aiAPIKey`；视图用 `@State` + `onAppear` 加载，保存时调用 `set`，删除时 `remove`。
  2. 迁移旧值：首次读取若 UserDefaults 有值，写入 Keychain 后删除旧键，并记录一次迁移标记。
  3. 修改文案为真实行为；如果暂时不做 Keychain，则明确写“仅保存在本机 Preferences，未加密”，并不要把 secure 输入当成安全存储。
  4. 增加自检：Keychain 不可用时 UI 要显示错误，不能静默回退到 UserDefaults。
- 验证：`defaults read com.knot.gitclient` 不再出现 API Key；Keychain 中有对应 item。

#### P1-06 [安全] clone 的 remote 参数未加 `--`，恶意“URL”可被当作 git 选项

- 位置：`Sources/GitKit/GitRepository.swift:90-97`
- 现状：`git clone --progress <remote> <destination>`；`remote` 来自用户输入。git 的选项解析允许 `--upload-pack=<cmd>`、`--config` 等；以 `-` 开头的字符串可能被当成选项，导致本地命令执行或写入非预期配置。
- 影响：用户被诱导粘贴一个“仓库地址”就可能触发本机命令；虽然需要用户交互，但 Git 客户端不应该把输入当选项。
- 修复说明：
  1. 在 remote 前插入 `--`：`["clone", "--progress", "--", remote, destination.path]`；确认目标 git 版本支持 `--`（2.54 支持）。
  2. 输入校验：trim 后拒绝以 `-` 开头的 remote；拒绝包含 NUL/换行的值；对 `file://`、`ssh://`、`https://`、SCP-like 做白名单提示，但不要只靠白名单。
  3. `addRemote`、`createTag` 等接收用户字符串的命令同样加 `--` 或做 `check-ref-format`。
  4. 加一个自检：remote 为 `--upload-pack=/bin/echo` 时必须被拒绝，且不启动 clone。
- 验证：正常 HTTPS/SSH URL 可 clone；`--help`、`-c` 开头输入被拒绝并给出可读错误。

#### P1-07 [数据一致性] `StatusParser` 把路径中的连续空格压成一个，后续 stage/discard 作用到错误路径

- 位置：`Sources/GitKit/Parsers/StatusParser.swift:110-148`
- 现状：`record.components(separatedBy: " ")` 后 `parts[8...].joined(separator: " ")`；`components` 会保留空串，但 `joined` 只补一个空格，`a  b` 会变成 `a b`。renamed/unmerged 同理。
- 影响：文件名含连续空格时，`StatusEntry.path` 与真实路径不一致，UI 选中后 stage/discard 会操作错误文件或报“pathspec did not match”。这是静默的数据一致性问题。
- 修复说明：
  1. 不要用 `joined` 还原路径。按固定字段数切分：`record.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: false)`，第 9 段原样保留；renamed 用 `maxSplits: 9`，unmerged 用 `maxSplits: 10`。
  2. 或使用 `git status --porcelain=v2 -z` 的 NUL 记录，按 NUL 切分后直接取路径，不再按空格拼。
  3. 增加自检：文件名 `a  b`、` leading`、`trailing `、`a\tb`，断言解析路径逐字节一致。
- 验证：对 `a  b` 修改并 stage，`git status` 只出现该文件；discard 也只影响该文件。

#### P1-08 [状态/竞态] `loadDiff`/`loadCommit` 没有请求序号，慢请求会覆盖新选择，异常还会被静默吞掉

- 位置：`Sources/Knot/State/RepoViewModel.swift:321-348`
- 现状：
  - `loadDiff` 开始时不清空 `selectedDiff`；旧请求完成时无条件 `selectedDiff = ...`。
  - `loadCommit` 的 `catch` 直接把 `commitDetailDiffs = []`，不记录错误。
  - 快速切换文件/提交时，旧请求可能晚于新请求返回，UI 显示“文件 B + 文件 A 的 diff”。
- 影响：用户可能基于错误 diff 执行 stage/discard；提交详情空白但没有任何错误提示。
- 修复说明：
  1. 给 `RepoViewModel` 增加 `diffRequestID` 和 `commitRequestID`（`UUID` 或递增 Int）；每次选择递增，异步返回后只在 ID 仍匹配时赋值。
  2. `selectEntry` 时先 `selectedDiff = nil`、`diffError = nil`，显示 loading；`selectCommit` 时同理。
  3. `loadCommit` 的 catch 写入 `commitDetailError`，由 `CommitDetailDrawer` 展示“加载失败 + 重试”，不要伪装成空 diff。
  4. `loadDiff` 的 catch 保留错误状态，不要继续显示旧 diff。
- 验证：在 2,000 个提交的仓库里快速点 10 个提交，最终 drawer 必须对应最后一次点击；失败时显示错误而非空白。

#### P1-09 [并发] `isBusy` 是单个 Bool，多个异步操作会互相把状态清成 false；所有操作缺少统一串行门禁

- 位置：`Sources/Knot/State/RepoViewModel.swift:321-348`、`:538-548`、`:1023-1050`；`isBusy` 属性约 129 行。
- 现状：`loadDiff`、`loadCommit`、`discard(hunk:)`、`perform`、`performSync` 都直接 `isBusy = true` / `defer { false }`。fetch 进行中用户点文件，`loadDiff` 完成后会把 `isBusy` 清成 false，后续按钮重新可用，可能并发启动 push/commit。
- 影响：UI 的“忙碌”状态不可信；git index 锁冲突、推送/提交交错、错误互相覆盖。
- 修复说明：
  1. 用 `busyCount: Int` 或 `Set<Activity>` 管理，`beginActivity`/`endActivity` 成对；只有计数为 0 才允许写操作。
  2. 区分“读操作”（loadDiff/loadCommit）和“写操作”（commit/push/merge/stage/discard）；读操作不应阻塞写操作按钮，但写操作必须互斥。
  3. 所有写操作统一走 `withWriteLock`/`perform`，在入口 `guard !hasActiveWrite`，不要只依赖按钮 `.disabled`。
  4. 增加并发自检：同时触发 fetch + loadDiff + push，断言不会出现两个写操作。
- 验证：打开仓库触发自动 fetch，立刻点文件、再点 commit，commit 必须等 fetch 结束或明确提示“正在同步”。

#### P1-10 [数据一致性] `commitAndPush()` 在 commit 失败后仍然 push

- 位置：`Sources/Knot/State/RepoViewModel.swift:553-570`（`commit()` 无返回值，`commitAndPush()` 先 `await commit()` 再 `await push()`）。
- 现状：`commit()` 失败时只设置 `errorMessage`，没有返回 Bool；`commitAndPush` 不检查结果，继续 `await push()`。
- 影响：pre-commit hook 拒绝、空提交、冲突等情况下，用户看到“commit 失败”，但应用仍然把旧的本地提交推到远端；如果用户以为没有提交，可能造成远端状态与预期不一致。
- 修复说明：
  1. `commit() async -> Bool`，成功返回 true，失败返回 false；`commitAndPush` 只有 true 才 push。
  2. 或者把 commit+push 合并成一个 session 方法，内部按顺序执行并在 commit 失败时直接返回。
  3. `push` 前检查 `snapshot.status.ahead`/是否有可推提交；没有则提示“没有需要推送的提交”。
  4. 增加自检：用一个返回 1 的 pre-commit hook，断言 push 没被调用。
- 验证：hook 拒绝时远端 ref 不变；错误弹窗只出现 commit 错误。

#### P1-11 [数据一致性/分支状态] `merge(source:target:stayOnCurrentBranch:)` 失败后不切回原分支

- 位置：`Sources/Knot/State/RepoViewModel.swift:785-846`
- 现状：方法先 checkout target，再 merge source；如果 merge 失败，`catch` 只 `session.refresh()`，没有恢复 original current branch。即使 `stayOnCurrentBranch == true`，用户也被留在 target 分支。
- 影响：用户以为“停留在当前分支”，实际分支被切走；后续提交可能落到错误分支。冲突场景下确实不能强切回，但非冲突失败/checkout 失败应恢复。
- 修复说明：
  1. 记录 `originalBranch = currentLocalBranchName`、`switchedToTarget`。
  2. merge 失败时：
     - 如果存在未解决冲突，保持 target 并明确提示“合并冲突，已在 target 分支，请解决或 abort”；
     - 如果没有冲突且 `stayOnCurrentBranch`，尝试 `checkout originalBranch`；切回失败则把两个错误合并展示。
  3. merge 成功但切回失败时，也要提示当前仍在 target。
  4. 增加自检：非冲突失败（例如 target 不存在）必须回到原分支；冲突失败必须保持 target 且提示冲突。
- 验证：构造一个 merge 失败但无冲突的场景，检查 `git branch --show-current` 恢复原分支。

#### P1-12 [菜单状态] `KnotCommands` 只观察 `AppModel`，不观察 `RepoViewModel`，菜单 enabled 状态会停留在旧值

- 位置：`Sources/Knot/KnotApp.swift:35-36`；`KnotCommands` 内 `model?.canCommit`、`snapshot.stashes` 等判断。
- 现状：`@ObservedObject var appModel: AppModel`；`RepoViewModel` 是另一个 `ObservableObject`，其 `canCommit`、`isBusy`、`snapshot.stashes` 变化不会触发 Commands 重算。
- 影响：用户输入 commit message 后，菜单里的 Commit/Commit and push 仍然是 disabled；`Pop stash` 也可能停留在旧状态。按钮能用但快捷键/菜单不能用，体验不一致。
- 修复说明：
  1. 抽一个 `ModelCommands: View`/`Commands` 子结构，`@ObservedObject var model: RepoViewModel`，在 `if let model = appModel.viewModel` 中渲染。
  2. 或者让 `KnotCommands` 持有 `@ObservedObject var model: RepoViewModel`，由 `KnotApp` 在 model 变化时重建 commands。
  3. 对 `canCommit` 只依赖 `message`、`stagedEntries`、`isBusy` 的派生值，避免在 Commands 里做昂贵计算。
- 验证：输入 message 后不点按钮，直接看菜单项是否立即变 enabled；stage 文件后 `Pop stash` 状态同步。

#### P1-13 [国际化] 菜单与核心页面大量硬编码，语言切换无法覆盖

- 位置：`Sources/Knot/KnotApp.swift:44-204`（约 40 个菜单标题全英文）；`WelcomeView.swift`、`CommandPaletteView.swift`、`CloneSheet.swift`、`BranchTreeView.swift`、`HistoryView.swift`、`AppModel.swift` 的 NSOpenPanel 文案。
- 现状：
  - 菜单标题如 `Check for Updates…`、`Merge…`、`Filter History to this branch` 全部硬编码英文，Localizable.strings 中没有键。
  - `CloneSheet` 全部中文，英文界面下整页中文。
  - `HistoryView` 右键“复制 SHA/复制短 SHA/重置到此提交/Hard…”中文；`BranchTreeView` 右键“切换到此分支/复制分支名/删除分支/分支操作”中文。
  - `NSOpenPanel` 的 prompt/message 中文（`AppModel`、`CloneSheet`）。
  - 设置页个别动态文案（License、Update）用英文句子作为 `LocalizedStringKey`，中文包没有对应翻译。
- 影响：中文用户看到英文菜单/欢迎页/命令面板；英文用户看到中文 clone、右键菜单、错误。语言设置只在部分 `L10n.t` 路径生效，体验割裂。
- 修复说明：
  1. 建立“所有用户可见文案必须走 L10n”的规则；菜单标题用 `L10n.t` 或 `LocalizedStringKey`，并把语言作为 Commands 的观察依赖，切换语言时重建。
  2. 为 `CloneSheet`、`BranchTreeView` 右键、`HistoryView` 右键、`AppModel` 面板、`ResetMode.displayName`、`GitError` 增加中英键。
  3. `GitError` 不要直接返回中文；在 UI 层按 error code 映射，或让 GitKit 返回结构化 code + 参数。
  4. 引入脚本检查：扫描 `Text("`/`Button("`/`NSOpenPanel` 的中文字面量，与 en/zh 键做差集，CI 失败。
- 验证：分别用中文、英文启动，走 clone、分支右键、历史右键、错误弹窗、设置 License/Update，界面不应出现另一种语言。

#### P1-14 [功能完整性] 设置页有大量“看起来可用、实际没接线/假实现”的功能

- 位置：`Sources/Knot/Views/SettingsView.swift`；详细清单见 5.2。
- 现状（代表性）：
  - `Reset to defaults` 是空闭包（约 259 行）。
  - `Run diagnostics` 永远写“Checked at … · no issues”（约 407 行）。
  - iCloud 永远“Synced just now”（约 370 行）；Integrations 全是静态 `connected: false`（约 377–384 行）。
  - License 任意非空 key 点 Activate 就显示“License activated on this Mac.”，Manage devices 固定“1 of 3”（约 425–435 行）。
  - `Send feedback` 只是复制到剪贴板（约 474–480 行）；`Check for updates` 固定“up to date”（约 519 行）。
  - 作者姓名/邮箱只写 `@AppStorage`，没有写入 `git config`；AI 功能完全没有调用；Quick Commit 整页没有落地；通知/开机启动/iCloud/许可证/诊断都没有接系统 API。
- 影响：用户会以为这些功能可用，实际无效；这比“没有这个设置”更伤信任。发布前必须实现、禁用或隐藏。
- 修复说明：
  1. 做一张“设置项 → 消费者 → 验证方式”的清单；没有消费者的项一律加 `feature flag` 并显示“即将推出”，或直接从 UI 移除。
  2. 作者身份：保存时执行 `git config --local user.name/user.email`（或明确说明只影响本应用提交），并在提交前读取。
  3. AI：接入 Keychain 后实现 commit message/diff explain，或把整页标为 Coming soon；不要保留假输入框。
  4. Quick Commit：实现悬浮窗或移除整页；通知/开机启动分别用 `UNUserNotificationCenter`、`SMAppService`；iCloud/许可证/诊断/更新没有后端就隐藏。
  5. `Reset to defaults` 应重置所有 `@AppStorage` 键并刷新 UI；`Send feedback` 改为打开邮件/GitHub issue 或明确写“复制到剪贴板”。
- 验证：逐项点击，每个按钮都要有真实副作用或明确的“未实现”状态；不能出现“成功”假提示。

#### P1-15 [架构/并发] `RepoViewModel` 直接调用 `session.repository` 执行写操作，绕过 actor 串行化

- 位置：`Sources/Knot/State/RepoViewModel.swift:326`、`:344`、`:543`、`:928`
- 现状：`loadDiff`/`loadCommit`/`branchDetails` 直接读 `session.repository`；`discard(hunk:)` 直接执行 `session.repository.discard(hunk:)` 后再 `session.refresh()`。`RepoSession` 的 actor 设计假设“所有 git 调用串行”，但这些路径绕过了 actor。
- 影响：hunk 丢弃、提交、推送、分支详情可能并发运行；git index 锁冲突、快照与工作区不一致、分支详情读到一半状态变化。分支详情为了绕过 fetch 阻塞而直连是合理的性能取舍，但写操作不能这样。
- 修复说明：
  1. 写操作全部收口到 `RepoSession` actor：新增 `discard(hunk:)` 的 actor 方法，内部串行执行并返回新快照。
  2. 读操作如果必须绕过 actor（分支详情），使用独立的 `readExecutor`/只读队列，并明确不持有 index 锁；不要让写操作走同一条旁路。
  3. `RepoSession` 增加 `isPerformingWrite` 或 operation gate；branchDetails 在写操作进行时返回“稍后重试”或等待。
  4. 给 `RepoSession` 增加自检：并发 discard/commit 时只有一个 git 进程持有 index 锁。
- 验证：同时触发 hunk discard 和 commit，不能出现 `index.lock` 错误；分支详情在 checkout 期间不返回混合数据。

---

### P2 — 建议修复（30 个）

#### P2-01 [数据完整性] `HunkPatchBuilder` 不处理路径引用、文件 mode 和“无末尾换行”

- 位置：`Sources/GitKit/GitRepository+Write.swift:357-400`
- 现状：`diff --git a/\(oldPath) b/\(newPath)` 直接拼路径；`new file mode 100644`/`deleted file mode 100644` 硬编码；不输出 `\ No newline at end of file`。
- 影响：文件名含空格/制表符时 patch 无法 apply；可执行文件 stage 后变成 100644；文件末尾无换行时 hunk apply 可能补一个换行，改变文件内容。
- 修复说明：让 builder 接收 `FileDiff` 的 old/new mode、`hasNoNewlineAtEOF` 元数据；路径用 git 的 C 风格引号（含空格时 `"a/foo bar"`）；在每个 hunk 的最后一行按需输出 `\ No newline at end of file`；补测试覆盖新建/删除/重命名/可执行/无换行。

#### P2-02 [安全/边界] `diffUntracked` 跟随符号链接，且大文件/二进制没有说明

- 位置：`Sources/GitKit/GitRepository+Read.swift:255-298`
- 现状：`Data(contentsOf:)` 跟随 symlink；`attributesOfItem` 也跟随；>2 MiB 直接标记 binary；非 UTF-8 用替换字符解码。
- 影响：未跟踪的 symlink 指向 `/etc/passwd` 时，diff 面板会显示目标内容；用户可能误以为仓库包含该内容。大文件/二进制只显示“Binary”，没有原因/大小。
- 修复说明：用 `lstat` 判断 symlink，显示 `link -> target` 而不是读目标；对普通文件设置大小上限并显示“文件过大（X MB），未加载”；二进制检测用前 8 KB 的 NUL 判断并显示类型；非 UTF-8 显示“非 UTF-8 文本”而不是乱码。

#### P2-03 [异常处理] `diff(commit:)` 把解析失败吞成空 diff，merge commit 语义与注释不符

- 位置：`Sources/GitKit/GitRepository+Read.swift:300-340`
- 现状：`try? DiffParser.parse(...) ?? []`；注释称“combined diff (merge commit)”，实际执行 `git diff oid^ oid`，是相对第一父的普通 diff；根提交 fallback `git show` 可能输出整棵树。
- 影响：解析失败时用户看到“没有变更”，无法区分空提交和错误；merge commit 展示的可能不是用户以为的 combined diff。
- 修复说明：把 parse 错误向上抛，UI 显示“diff 解析失败 + 重试”；明确 merge commit 采用 `--first-parent` 还是 `--cc`，并更新注释；根提交用 `git show --format= --stat`/`--root` 限制输出，给超大 diff 加上限。

#### P2-04 [异常处理/取消] `BranchDetails` 大量 `try?` 吞错，批量探测没有取消检查

- 位置：`Sources/GitKit/BranchDetails.swift:823/960/968/977/984`、`:908-944`
- 现状：`mergeRecords`、`origin`、`mergedIn` 等多处 `try?`；失败时返回空数组，UI 显示“没有发现合并记录”；`concurrentMap` 每批 6 个，循环前不检查 `Task.isCancelled`。
- 影响：权限/超时/损坏仓库会被误判为“没有合并记录”；关闭详情弹窗后仍会继续跑几十/几百个 git 进程。
- 修复说明：用 `do/catch` 收集 `[GitError]`，返回 `partialResult + warnings`，UI 显示“部分数据读取失败”；在 `concurrentMap` 每批前 `try Task.checkCancellation()`；给 `branchDetails` 传入 cancellation token，`RepoViewModel.dismissBranchDetail` 取消对应 Task。

#### P2-05 [状态] 分支详情 `phase` 可能回退，百分比和阶段文案不一致

- 位置：`Sources/Knot/State/RepoViewModel.swift:951-959`；`BranchDetails` 进度回调。
- 现状：`progress = max(current.progress, update.progress)`，但 `phase` 无条件覆盖；多个 `Task { @MainActor }` 回调可能乱序到达，出现 62% 时阶段退回“读取分支信息”。
- 影响：进度条看起来倒退，用户以为卡住/重试。
- 修复说明：给 `BranchDetailProgress` 加 `sequence`/`stageIndex`；`apply` 只在 `sequence` 更大或 `stageIndex` 不倒退时更新 phase；progress 与 phase 用同一个状态机，不要分别取 max/覆盖。

#### P2-06 [性能/功能] `RepoSession.loadSnapshot` 重复枚举 refs/stash；`loadAllTags` 不更新已有提交的 tag 装饰

- 位置：`Sources/RepoKit/RepoSession.swift:316-340`、`:365-390`；`GitRepository+Read.log` 约 `:84-90`。
- 现状：`loadSnapshot` 同时调用 `repository.refs` 和 `repository.log`，而 `log` 内部又调用一次 `refs`；`status()` 和 `stashes()` 各跑一次 `git stash list`。`loadAllTags` 只替换 `refs`，不重建 commits 的 decorations。
- 影响：大仓库每次刷新多跑 2–3 个进程；用户加载全部 tag 后，历史行上的新 tag 要等下一次 refresh 才出现。
- 修复说明：让 `log` 接收外部 `refs` 或返回它使用的 refs，避免重复；`loadSnapshot` 只调用一次 `stashes`；`loadAllTags` 用 OID → tag 的索引重建 `commits.decorations`。

#### P2-07 [性能/边界] 历史分页上限 1,000,000 且提交图没有 lane 上限

- 位置：`Sources/RepoKit/HistoryPagination.swift`；`Sources/RepoKit/CommitGraphLayout.swift:38-141`；`HistoryView` 图 gutter。
- 现状：`normalized` 允许 1,000,000；`CommitGraphLayout` 每行 `lanes.filter/contains`，没有 lane 数上限；gutter 宽度随 lane 增长。
- 影响：手改 UserDefaults 可让一次 `git log` 拉百万条，内存/布局爆炸；分支极多时图会横向撑爆窗口，且布局 O(n²)。
- 修复说明：把上限降到 5,000–10,000，并在 UI 提示；图 lane 上限 16–24，超出用 `+N` 折叠/横向滚动；用 `Set`/字典优化 lane 查找；分页使用 `git log <lastOID>^` 游标而不是大 skip。

#### P2-08 [配置] `GitExecutor.defaultEnvironment` 丢弃代理、`GIT_SSH_COMMAND`、全局 config 等变量

- 位置：`Sources/GitKit/GitExecutor.swift:59-77`
- 现状：只保留固定 PATH/HOME/TMPDIR/SSH_AUTH_SOCK 等；克隆/抓取时用户配置的 `HTTP_PROXY`、`HTTPS_PROXY`、`NO_PROXY`、`GIT_SSH_COMMAND`、`GIT_CONFIG_GLOBAL`、`SSL_CERT_FILE`、`GIT_SSL_CAINFO` 全部丢失。
- 影响：企业代理、自签证书、自定义 SSH 命令、全局 git 配置用户会 clone/fetch 失败，且错误难理解。
- 修复说明：采用“父进程环境白名单 + 显式覆盖”的策略，至少保留上述变量；不要继承所有变量（避免污染），但要把网络/证书/SSH 相关加入白名单；增加设置项覆盖代理。

#### P2-09 [功能/安全] `push(branch:)` 硬编码 `origin`；`addRemote`/`createTag` 对用户输入缺少校验

- 位置：`Sources/GitKit/GitRepository+Write.swift:209-227`、`:269-285`
- 现状：`push` 固定 `origin`，即使仓库有多个远端或分支 upstream 不叫 origin；`addRemote`/`createTag` 直接把 name/url/reference 作为参数。
- 影响：多远端仓库推错地方或直接失败；以 `-` 开头的 name/tag 可能被 git 当选项。
- 修复说明：`push` 增加 `remote` 参数，从分支 upstream 或 `snapshot.remotes` 解析；没有 upstream 时明确提示；`addRemote`/`createTag` 加 `--`（若命令支持）并做 `git check-ref-format`；补测试。

#### P2-10 [安全] 分支保护只覆盖 main/master/trunk，未识别仓库默认分支

- 位置：`Sources/GitKit/BranchProtection.swift`
- 现状：硬编码 `main`、`master`、`trunk`；remote 的 `origin/main` 通过 leaf 匹配。
- 影响：默认分支叫 `develop`、`production`、`release` 的仓库，删除保护失效。
- 修复说明：从 `refs/remotes/<remote>/HEAD` 或 `git symbolic-ref refs/remotes/origin/HEAD` 推断默认分支；允许设置页配置保护列表；至少把当前分支和默认分支都保护。

#### P2-11 [生命周期/性能] `AppModel.activate` 打开仓库时重复加载快照；错误/任务状态清理不完整

- 位置：`Sources/Knot/State/AppModel.swift` 的 `activate`/`openRepository`/`closeRepository`/`fetchOnOpen`。
- 现状：`RepoSession.init` 已 `loadSnapshot`，紧接着 `model.refresh()` 又完整加载一次；`closeRepository` 不清 `errorMessage`、不取消 `fetchOnOpen` Task；打开新仓库失败时旧 `viewModel` 仍保留。
- 影响：大仓库打开慢一倍；关闭后 fetch 仍可能持有 model；下次打开弹旧错误；用户以为新仓库已打开。
- 修复说明：让 `RepoSession.init` 不加载或让 `RepoViewModel` 复用初始 snapshot；`closeRepository` 取消 fetch/periodic/refresh Task、清 error、清 branch detail；`openRepository` 失败时明确保留旧仓库并提示“仍在使用旧仓库”，或关闭旧仓库。

#### P2-12 [生命周期] `CloneSheet` 用旧 `errorMessage` 判断成功，取消克隆不会停止任务

- 位置：`Sources/Knot/Views/CloneSheet.swift:85-100`
- 现状：`startClone` 完成后 `if appModel.errorMessage == nil { dismiss() }`；如果打开前有旧错误，成功后 sheet 不消失。取消按钮只 `dismiss()`，clone Task 继续。
- 影响：成功克隆后弹窗残留；用户取消后仍在后台下载，`isWorking` 卡住。
- 修复说明：`AppModel.clone` 返回 Bool/Result；`CloneSheet` 只根据返回值 dismiss；`cloneTask` 保存并在取消/`onDisappear` 时 cancel；`AppModel` 清理 `isWorking`。打开 clone 前清空 error。

#### P2-13 [生命周期] `BranchDetailPresenter` 没有 `NSWindowDelegate`，teardown 不清状态

- 位置：`Sources/Knot/Views/BranchDetailPresenter.swift`（`present`/`dismiss`/`dismantleNSView`）
- 现状：AppKit sheet 由 presenter 手动管理；父窗口关闭、系统结束 sheet 时 coordinator 不知道；`tearDown` 只 dismiss，不清 `model.branchDetailState`；窗口 title 为空。
- 影响：重新打开仓库可能自动弹出旧详情；sheet 与状态悬挂；VoiceOver/Window 菜单显示空标题。
- 修复说明：让 coordinator 实现 `NSWindowDelegate`，`windowWillClose` 清状态/取消 Task；`tearDown` 调 `model.dismissBranchDetail()`；设置 `window.title = L10n.t("分支详情")`；dismiss 时取消进行中的 branchDetails。

#### P2-14 [设置联动] `showWholeFile`/`sideBySide` 只在 init 读取，工具栏切换不回写；大量设置项无消费者

- 位置：`Sources/Knot/State/RepoViewModel.swift` 初始化；`DiffDetailView` 工具栏；`SettingsView` 44 个 `@AppStorage`。
- 现状：`showWholeFile`/`sideBySide` 只在 `RepoViewModel.init` 读一次；设置页修改后当前仓库不生效；工具栏 toggle 也不写 UserDefaults。44 个 `@AppStorage` 中只有 10 个在 SettingsView 外被读取。
- 影响：用户改设置没反应；重启后 toolbar 选择丢失；设置页像“装饰”。
- 修复说明：视图直接用 `@AppStorage` 绑定，或 `RepoViewModel` 订阅 `UserDefaults.didChangeNotification`；工具栏 toggle 写回同一 key；对未使用键做清理/功能开关。详细清单见 5.2。

#### P2-15 [UI/深色模式] 设置页/主内容大量固定 `Color.white`，深色模式下白底白字

- 位置：`SettingsView.swift` 的 `SettingsCard`/`SettingsFieldRow`；`ChangesListView` 的 `NimblePalette`；`RepoView` 主区域 `.background(Color.white)`；`KnotTheme.Colors.nimbleBackground` 固定浅色。
- 现状：全项目没有 `preferredColorScheme`/`NSAppearance` 适配；`Text` 用 `.primary`（深色模式变白）叠在固定白卡片上。
- 影响：系统深色模式下设置页、变更列表、diff 卡片不可读。
- 修复说明：改用语义色（`Color(nsColor: .windowBackgroundColor)`、`.controlBackgroundColor`、`.labelColor`、`.separatorColor`）；或者明确只支持浅色，给窗口设置 `.preferredColorScheme(.light)` 并在 README 说明。不要两者混用。

#### P2-16 [设计令牌] 多个蓝色不一致，复选框仍是旧蓝

- 位置：`Sources/DesignSystem/Theme.swift:7/88/101`；`Sources/Knot/Views/ChangesListView.swift:20-22`、`:450/471`；`SettingsView.SettingsCheckbox`。
- 现状：`actionPrimary` 是用户确认的 `#265BF6`，但 `NimblePalette.accent`/`nimbleModified` 是 `#005CFF`，`SettingsCheckbox` 又写 `Color(red:0,green:0.36,blue:1)`；`KnotTheme.Colors.accent` `#0A84FF` 几乎未使用。
- 影响：按钮、复选框、分支胶囊的蓝色不一致；用户已经明确要求统一按钮蓝色。
- 修复说明：保留一个 `actionPrimary` 作为唯一交互蓝；复选框/选中态/胶囊全部引用它；删除或标注 `accent` 为 legacy；提供外观快照测试。

#### P2-17 [高亮/边界] `SyntaxHighlighter` 把 Unicode scalar 下标当 UTF-16 NSRange，含 emoji 的行会错位

- 位置：`Sources/Knot/Views/SyntaxHighlighter.swift:191-210`、`:167-174`
- 现状：keyword 扫描用 `Array(text.unicodeScalars)` 的 `start`/`index` 直接构造 `NSRange(location:length:)`；`NSRange` 是 UTF-16 偏移，遇到 emoji/非 BMP 字符会偏移。`//` 检测会把 `http://` 当注释；三个正则用 `try!`。
- 影响：代码高亮颜色错位；URL 字符串被当注释；正则常量错误会直接崩溃（虽然模式固定）。
- 修复说明：用 `NSString` 的 `range(of:options:range:)` 或 `String.Index` 转 `NSRange`；注释检测先扫描字符串字面量，跳过其中的 `//`；正则改为 `try?` + 空正则兜底，或 `NSRegularExpression` 静态初始化失败时降级 plain。

#### P2-18 [性能/布局] `DiffDetailView` 按字符数估宽，CJK/宽字符会被裁剪；side-by-side 非 Lazy

- 位置：`Sources/Knot/Views/DiffDetailView.swift` 的 `estimatedUnifiedWidth`、side-by-side 列表。
- 现状：用字符数 × 固定宽度估算；中文/全角字符宽度约 2 倍，横向会被裁剪；side-by-side 用非 LazyVStack，大 diff 卡顿。
- 影响：中文代码/注释显示不全；大文件滚动掉帧。
- 修复说明：用 `NSFont`/`NSAttributedString.size()` 或 `NSString.size(withAttributes:)` 计算真实宽度；设置最大宽度并允许横向滚动；side-by-side 改用 `LazyVStack`，按行分页/虚拟化。

#### P2-19 [国际化] 历史日期强制 `en_US`，Today/Yesterday 硬编码英文

- 位置：`Sources/Knot/Views/HistoryView.swift:681-714`、`:243`
- 现状：`Locale(identifier:"en_US")`、`dateFormat "MMM d"`、`"Today, \(clock)"`、`"Yesterday, \(clock)"`、`"\(day) at \(clock)"`。
- 影响：中文界面显示 `Nov 27 at 15:15`、`Today`；与设置语言不一致。
- 修复说明：用 `Date.FormatStyle`/`RelativeDateTimeFormatter`，按 `L10n.current`/`Locale` 格式化；Today/Yesterday/at 走本地化键；补中英快照测试。

#### P2-20 [交互/性能] `BranchTreeView` 远端选中用行内 `@State`，右键 checkout 无确认，树每次 body 重算

- 位置：`Sources/Knot/Views/BranchTreeView.swift:240-460`；`BranchTreeBuilder`。
- 现状：`remoteSelected` 是每行 `@State`，多个远端行可同时高亮；右键“切换到此分支”直接 checkout，而双击有确认；`rows` 每次 body 重新构建，搜索时会把最多 4,640 个远端 ref 一起展开。
- 影响：选择状态不一致；误点右键直接切分支；大仓库 hover/选择卡顿。
- 修复说明：远端选中放入 `RepoViewModel` 的 `Set` 或 `SidebarView` 单一状态；右键 checkout 复用双击的 confirmation；把 tree 缓存在 `@StateObject` 或 model，按 refs 哈希更新。

#### P2-21 [输入校验] `NewBranchSheet` 不校验 ref 名，创建来源只支持本地分支

- 位置：`Sources/Knot/Views/NewBranchSheet.swift:115-145`
- 现状：`canCreate` 只判断非空；非法名靠 git 报错；`localBranches` 只含 `.branch`，不能基于远端/tag 创建。
- 影响：用户输入 `foo..bar`/`foo lock` 后点创建才报错；无法从远端分支或 tag 开新分支。
- 修复说明：调用 `git check-ref-format --branch` 做即时校验并显示 inline error；来源列表加入 remote branch/tag（用 `refs/remotes/...`、`refs/tags/...` 作为 startPoint）；提交前 trim 并禁止空名。

#### P2-22 [体验] Welcome 最近仓库不做路径归一化，同一仓库可通过不同路径重复出现

- 位置：`Sources/Knot/State/RecentRepositoriesStore.swift`；`WelcomeView` 的 `ForEach(id: \.self)`。
- 现状：`standardizedFileURL` 不解析 symlink；`~/repo` 与 `/Users/.../repo`、symlink 路径会被当成不同仓库。
- 影响：最近列表重复；打开时可能指向不同路径。
- 修复说明：保存前 `resolvingSymlinksInPath().standardizedFileURL.path`；去重；对不存在的路径显示“已移动/缺失”并允许移除。

#### P2-23 [UI] `ToolbarHintPanel` 用主屏高度换算坐标，副屏会错位；全局单例在多窗口串提示

- 位置：`Sources/Knot/Views/ToolbarHint.swift:21-27`、`:114-127`、`:193-199`
- 现状：`NSScreen.screens.first?.frame.maxY` 作为坐标系基准；`ToolbarHintPanel.shared` 全局单例。
- 影响：副屏/不同分辨率上 tooltip 位置错误；多窗口时提示串台。
- 修复说明：用包含 anchor rect 的 `NSScreen`，以该 screen 的 `frame` 做转换；panel 按窗口持有，或至少按 window id 隔离。

#### P2-24 [窗口] `AppDelegate.applicationShouldHandleReopen` 取 `windows.first`，可能选到 tooltip panel/sheet

- 位置：`Sources/Knot/AppDelegate.swift` 的 `applicationShouldHandleReopen`。
- 现状：`NSApplication.shared.windows.first` 没有过滤可见/可成为主窗口的窗口。
- 影响：点 Dock 图标时可能激活 ToolbarHintPanel 或已关闭 sheet，主窗口不出现。
- 修复说明：优先 `NSApp.mainWindow`，否则 `windows.first(where: { $0.isVisible && $0.canBecomeMain && !($0 is NSPanel) })`；找不到再创建主窗口。

#### P2-25 [可访问性] 多个交互只有 `onTapGesture`/无标签复选框，键盘和 VoiceOver 不可达

- 位置：`ChangesListView` 的 `ChangeRow`/`SelectionCheckbox`、`HistoryView` 行、`RepoView` 分支名复制、`SettingsCheckbox`、`ChangeRow` 的 `onTapGesture`。
- 现状：行选择用 `onTapGesture`；`SelectionCheckbox` 是无文字 Button，`SettingsCheckbox` 没有 `.accessibilityLabel`；分支名复制用 `onTapGesture`。
- 影响：键盘用户无法选择文件/提交；VoiceOver 只读“button”，不知道勾选含义。
- 修复说明：行选择改成 `Button` 或加 `.accessibilityAddTraits(.isButton)` + `.focusable()`；复选框传 `label`/`.accessibilityLabel`/`.accessibilityValue`；分支名复制加 `Button` 语义和 `⌘C` 可发现性。

#### P2-26 [发布] `Info.plist` 版本 0.1.0，设置页/README 写 0.2.0

- 位置：`Resources/Info.plist:41-42`；`SettingsView.swift:513`；`README.md:8`；`PlatformKit.swift:5`。
- 影响：About、Finder 显示、更新检查、支持排查的版本不一致；用户无法判断实际版本。
- 修复说明：建立单一版本源（`Version.xcconfig` 或构建脚本注入），`Info.plist`/设置页/README 同源；`PlatformKit.version` 若不用则删除；CI 检查一致性。

#### P2-27 [国际化基础] `L10n.t` 每次新建 Bundle、每次读 UserDefaults；默认语言固定英文

- 位置：`Sources/Knot/Localization.swift:29-41`；`SettingsView` 的 `appLanguage` 默认值。
- 现状：每次 `t` 都 `Bundle.main.path` + `Bundle(path:)` + `UserDefaults`；`L10n.current` 默认 `.english`，中文系统首次启动仍是英文；`tFormat` 没有 locale。
- 影响：设置页/列表大量文案调用时有性能开销；中文用户首次体验英文；数字/日期格式与 App 语言不一致。
- 修复说明：按语言缓存 `Bundle` 和 key→value 字典；没有保存偏好时用 `Locale.preferredLanguages` 推断；`String(format:locale:arguments:)` 传入 `Locale(identifier: current.rawValue)`。

#### P2-28 [菜单完整性] 多个已实现功能在菜单中是 disabled 占位，快捷键与设置页宣称不一致

- 位置：`Sources/Knot/KnotApp.swift:47`、`:105-113`、`:149-154`、`:178-205`；`SettingsView` Shortcuts 列表。
- 现状：
  - `Merge…`、`Merge main into branch`、`Rebase branch onto main`、`Filter History to this branch`、`Fast-forward branch`、`New tag…`、`Push tags`、`Edit remote…` 全部 disabled；其中 `MergeSheet`、`createTag/deleteTag/addRemote/removeRemote/fastForward`、`setHistoryCurrentBranchOnly` 已有实现。
  - 设置页写 ⌘B 新建分支、⌥⌘C 复制分支名，但 `KnotApp` 没有对应 `.keyboardShortcut`。
- 影响：用户找不到功能；菜单像“半成品”；快捷键承诺不兑现。
- 修复说明：逐项接线或删除；Merge/Tag/Remote/Fast-forward 复用现有 model 方法；Filter History 调 `model.setHistoryCurrentBranchOnly`；补 ⌘B/⌥⌘C 或改设置文案；给菜单项加 `.disabled` 的真实条件。

#### P2-29 [空仓库/裸仓库] `RepoSession.init` 在 unborn HEAD 时直接返回空快照；`GitRepository.open` 接受裸仓库

- 位置：`Sources/RepoKit/RepoSession.swift:46-54`；`Sources/GitKit/GitRepository.swift:25-45`
- 现状：`rev-parse --verify HEAD` 非 0 时 `return`，初始 snapshot 为空；虽然 `AppModel.activate` 随后 `refresh()` 会补 status，但直接使用 `RepoSession` 的调用方会看不到未跟踪文件。`open` 对 bare repo 回退到 `--absolute-git-dir`，后续 status 会失败。
- 影响：契约不一致；裸仓库打开后报错/空白；空仓库首屏短暂空白。
- 修复说明：`loadSnapshot` 支持 head 为 nil：仍然加载 status/refs/stashes，commits 为空；`open` 检测 bare 并给明确“只读/不支持”提示，或实现只读模式；补空仓库/裸仓库测试。

#### P2-30 [输入/路径] `fileURL(forRelativePath:)` 接受绝对路径和 `..`，缺少根目录校验

- 位置：`Sources/GitKit/GitRepository.swift` 的 `fileURL(forRelativePath:)` / `absoluteURL`。
- 现状：`path.hasPrefix("/")` 直接 `URL(fileURLWithPath:)`；`appendingPathComponent("../x")` 可能逃出仓库根。
- 影响：git 输出通常可信，但恶意/损坏仓库或未来新增调用方可能让“Reveal/Discard”操作到仓库外；属于防御性边界问题。
- 修复说明：只接受仓库相对路径；`standardizedFileURL` 后检查 `path.hasPrefix(root.path + "/")`；拒绝 `..` 组件和绝对路径；集中到一个 `resolveRepoPath` 并测试。

---

### P3 — 优化建议（15 个）

#### P3-01 [边界] `TagRefs(limit: 0)` 会加载全部 tag
- 位置：`Sources/GitKit/GitRepository+Read.swift:144-146`
- 原因：`git for-each-ref --count=0` 表示“不限制”，与调用方“0 条”的直觉相反。
- 修复：`limit <= 0` 直接返回 `[]`；或把参数改为 `limit: Int?`，`nil` 才表示全部；补测试。

#### P3-02 [解析边界] `LogParser` 对整个 record 做 whitespace trim，body 含 RS/FS 会破坏分隔
- 位置：`Sources/GitKit/Parsers/LogParser.swift:13-22`、`:73-75`
- 原因：`trimmingCharacters(in: .whitespacesAndNewlines)` 会去掉 body 末尾有意保留的空行/空格；commit message 含 `\u{1e}`/`\u{1f}` 时字段错位。
- 修复：只 trim git 追加的记录尾部换行；改用 `-z`/NUL 分隔或 JSON 格式；补含 emoji、RS/FS、尾部空行的测试。

#### P3-03 [API 一致性] `HunkPatchBuilder.patch(file:hunk:)` 公开版不带 mode header
- 位置：`Sources/GitKit/GitRepository+Write.swift:357-400`
- 原因：内部版会带 mode，公开版不会；未来调用方用公开 API 生成 patch 可能 apply 失败。
- 修复：只保留一个带完整元数据的 builder，公开 API 也要求 `FileDiff`；文档写清适用场景。

#### P3-04 [死代码] `StatusSnapshot.summary`、`OperationState.displayName` 等中文派生文案没有 UI 消费者
- 位置：`Sources/GitKit/Models/StatusModels.swift`
- 原因：这些字符串硬编码中文，且搜索不到调用点；保留会误导后续开发者。
- 修复：删除或改为 `L10n` 键并接入 UI；用 `grep`/测试防死代码回归。

#### P3-05 [死代码] `CommitMessagePrompt`、`PlatformKit.version` 无业务引用
- 位置：`Sources/PlatformKit/CommitMessagePrompt.swift`、`PlatformKit.swift:5`
- 原因：AI 功能未实现，prompt 只存在测试；版本常量与 `Info.plist` 不一致。
- 修复：AI 功能落地前移除/标记 `@available(*, unavailable)`；版本常量删除或从构建注入。

#### P3-06 [健壮性] `try!` 4 处、强制解包 3 处
- 位置：`SyntaxHighlighter.swift:146-148`、`SecretRedactor.swift` 的 `try!`；`GitRepository+Read.swift:155` 的 `revision!`；`BranchDetails.swift:388/510` 的 `best!`。
- 原因：正则模式当前固定，`try!` 不会失败；强制解包有前置守卫，但风格不佳，未来改动容易变崩溃。
- 修复：正则用 `try?` + 降级；强制解包改为 `guard let ... else { throw ... }` 或 `if let`。

#### P3-07 [注释] 约 67% 的 public 声明没有紧邻 `///`
- 位置：全仓库；重点 `RepoViewModel`、`SettingsView`、`BranchDetails`。
- 原因：公共 API 是模块边界，缺少参数/返回值/错误说明会增加调用方误用。
- 修复：给 `public` 类型/方法补 `- Parameters/Returns/Throws`；CI 加文档覆盖率阈值（可从 30% 起步，逐步提高）。

#### P3-08 [复杂度] 大文件/长方法集中
- 位置：`RepoViewModel.swift` 1,171 行、`SettingsView.swift` 1,215 行、`BranchDetails.swift` 989 行；约 24 个方法 ≥50 行。
- 原因：状态、动作、格式化、持久化、UI 通知混在同一个类型；`SettingsView` 每个 pane 都在一个文件里。
- 修复：按职责拆 `RepoActionService`、`RepoSelectionState`、`SyncController`；`SettingsView` 按 pane 拆文件；`BranchDetails` 拆 `OriginResolver`、`MergeHistoryIndex`、`ProgressReporter`。

#### P3-09 [工程化] 没有 SwiftLint/SwiftFormat/EditorConfig，CI 只 build/test
- 位置：仓库根、`.github/workflows`（如有）。
- 原因：风格、强制解包、长函数、本地化键缺失都靠人工；当前 `make` 还有 SPM 废弃参数警告。
- 修复：加 `.swiftlint.yml`、`.swiftformat`、`.editorconfig`；CI 增加 lint、本地化 key 检查、`swift build` warning 检查。

#### P3-10 [测试] 541 项自检覆盖解析/读写，但缺少进程取消、FSEvents 生命周期、UI 菜单/设置联动测试
- 位置：`Sources/KnotSelfTests`。
- 原因：本轮 P1 中多个问题（取消、stdin、watcher、菜单状态）都没有自动化覆盖。
- 修复：为 `GitExecutor` 增加 fake git 脚本测试；为 `RepoWatcher` 增加开关压力测试；为 `KnotCommands`/设置项增加可测试的 wiring 断言；加一个本地化 key 完整性测试。

#### P3-11 [重复] `Color(hex:)` 在多个文件重复实现，主题存在两套调色板
- 位置：`Theme.swift`、`ChangesListView.swift`、`DiffDetailView.swift`、`SettingsView.swift`。
- 原因：Nimble 采样色和语义色并存，复制实现导致行为漂移。
- 修复：在 DesignSystem 提供唯一 `Color(hex:)` 和语义 token；`NimblePalette` 改为引用 `KnotTheme`；删除重复扩展。

#### P3-12 [调试钩子] `KNOT_OPEN_REPO`、`KNOT_SIMULATE_NO_GIT`、`KNOT_DEBUG` 在 release 也生效
- 位置：`RootView` 的 `KNOT_OPEN_REPO`；`GitExecutableLocator` 的 `KNOT_SIMULATE_NO_GIT`；`AppModel.trace`。
- 原因：环境变量可改变发布版行为，增加支持面和攻击面。
- 修复：除明确的产品功能外，全部包 `#if DEBUG`；release 只保留只读诊断开关；文档列出 DEBUG-only 钩子。

#### P3-13 [存储] `RecentRepositoriesStore` 无文件锁/原子写，多实例可能互相覆盖
- 位置：`Sources/Knot/State/RecentRepositoriesStore.swift`
- 原因：当前主线程使用，但多窗口/多实例没有保护；`UserDefaults` 写入也不是跨进程事务。
- 修复：用 App Group/`NSFileCoordinator` 或带锁的 JSON 文件；写入 `atomically: true`；多实例用 `NSDistributedNotificationCenter` 刷新。

#### P3-14 [防御/性能] `fileURL` 路径遍历风险；`discard(paths:)` 对每个 path 串行跑 `ls-files`
- 位置：`GitRepository.swift` 的路径解析；`GitRepository+Write.swift:51-68`
- 原因：防御性边界不足；大量文件 discard 时 O(n) 进程。
- 修复：集中 `resolveRepoPath` 做根目录校验；`ls-files` 一次批量查询所有 paths，再分组 restore；加路径边界测试。

#### P3-15 [递归边界] `BranchTreeBuilder.flatten` 递归深度无上限
- 位置：`Sources/Knot/Views/BranchTreeView.swift` 的 `flatten`。
- 原因：分支名可包含很多 `/`；极端名字可能造成深递归/布局卡顿。
- 修复：改为迭代栈；限制展示深度（如 64），超出折叠为一段；补极端名称测试。

#### P3-16 [数值边界] `graphColor(_:)` 对 `Int.min` 使用 `abs` 会触发溢出崩溃
- 位置：`Sources/DesignSystem/Theme.swift:43-45`
- 原因：`graphPalette[abs(index) % graphPalette.count]`；Swift 的 `abs(Int.min)` 会 trap。当前调用点都传 lane 下标（非负），但这是 public API，防御不足。
- 修复：改用 `((index % count) + count) % count` 或 `Int(index.magnitude % UInt(count))`；补 `Int.min`/负数测试。

---

### P4 — 代码整洁（7 个）

#### P4-01 [注释失真] 设置窗口注释写 800×600，实际 820×640；`diff(commit:)` 注释称 combined diff，实际第一父 diff；`NimblePalette` 注释称共享调色板将进 DesignSystem，实际仍是文件私有
- 修复：注释与实现同步；把“计划中的重构”改成 TODO 并关联 issue，或直接删除。

#### P4-02 [未使用 token] `KnotTheme.Colors.accent`（#0A84FF）几乎没有消费者
- 修复：删除或标记 legacy；所有交互色统一到 `actionPrimary`。

#### P4-03 [命名/文案] 设置侧栏 `"Quick co…"` 截断；`Cancel`/`Merge`/`合并中…` 中英混用
- 修复：用完整本地化标题；统一同一条操作流的语言；避免用省略号硬截断。

#### P4-04 [调试输出] DEBUG 钩子里的 `print`、`stderr` 输出没有统一 logger/级别
- 修复：统一 `os.Logger`，按 category 分级；release 不输出路径/参数。

#### P4-05 [构建] `make` 使用 `--build-system native`，SPM 已警告该参数将废弃
- 修复：跟进 SwiftPM 迁移，移除废弃参数；CI 把该 warning 视为失败。

#### P4-06 [格式] 没有 `.editorconfig`/import 排序/行宽规范
- 修复：加 `.editorconfig`、SwiftFormat 规则；统一 import 顺序（AppKit/SwiftUI/本地模块）。

#### P4-07 [魔法数字] 分支图/工具栏/详情弹窗中大量几何常量散落
- 修复：收敛到 `KnotTheme.Metrics` 或各视图的 `Metrics` enum；给关键尺寸加注释。

---

## 四、专项审计

### 4.1 国际化审计

**基线数据：**

- `zh-Hans` 373 条（唯一 360），重复 key 12 个：`Changes`、`Commit`、`Copy branch name`、`Commit and push`、`Repositories`、`Synced just now`、`system git`、`Open in Finder`、`Open…`、`Close`、`Files`、`Copy`。
- `en` 136 条（唯一 134），重复 key 2 个：`分支详情`、`新建分支`。
- 代码中通过 `L10n.t/tFormat` 使用的 key 约 110 个；其中 3 个中文 key 没有英文映射：
  - `“%@”尚未在当前工作区检出，是否在本地切换到该分支？`
  - `切换`
  - `无法解析远端分支对应的本地分支名。`
- 另有动态 `Text("当前分支的历史会显示在这里。")` 缺少英文键。
- 绕过 L10n 的中文字面量约 118 行、26 个文件（排除 `L10n.t` 调用与注释）；集中在 `BranchTreeView` 13、`HistoryView` 12、`GitRepository+Write` 11、`CloneSheet` 11、`StatusParser` 10、`GitError` 9、`StatusModels` 9。
- 硬编码英文：`KnotApp` 菜单约 40 条；`WelcomeView`、`CommandPaletteView` 基本全英文；`ChangesListView` 的 `Push changes`/`Commit message`/`More actions`/`Reveal in Finder`；`DiffDetailView` 的 `Chunk`/`Lines`/`Stage chunk`/`Discard`。

**页面/模块矩阵：**

| 区域 | 中文界面 | 英文界面 | 结论 |
|---|---|---|---|
| 菜单栏 | 英文 | 英文 | 完全未国际化，P1 |
| Welcome | 部分英文 | 英文 | 欢迎语/按钮未走 L10n，P1 |
| Command Palette | 英文 | 英文 | 未国际化，P1 |
| CloneSheet | 中文 | 中文 | 整页中文，P1 |
| 历史右键 | 中文 | 中文 | 上下文菜单中文，P1 |
| 分支右键 | 中文 | 中文 | 上下文菜单中文，P1 |
| 设置页 | 大部分中文 | 大部分英文 | 主标签已翻译，但 License/Update/Quick Commit 等动态文案有英文硬编码 |
| 错误弹窗 | 中文 | 中文 | `GitError` 中文，P1/P2 |
| 分支详情 | 中文 | 英文 | 大部分 key 有 en，但 3 个 key 缺 en；`Text(verbatim:)` 错误直接显示 |
| 历史空态 | 中文 | 英文 | 主要 key 已翻译，`当前分支的历史...` 缺 en |
| 日期 | 英文 | 英文 | 强制 `en_US`，P2 |

**修复顺序：**

1. 先处理 P1 核心路径：菜单、Welcome、Command Palette、CloneSheet、历史/分支右键、错误弹窗。
2. 补齐 3 个缺 en 的 key 和动态中文 key；把 `GitError` 改成结构化 code，UI 层本地化。
3. 给所有 `NSSavePanel/NSOpenPanel` 的 prompt/message 走 L10n。
4. 增加 CI 脚本：扫描 `Text("`/`Button("`/`NSOpenPanel` 的中文字面量，自动和 en 键做差集；缺键失败。
5. `L10n` 缓存 Bundle，默认语言跟随系统，`tFormat` 带 locale。

### 4.2 设置完整性审计

`SettingsView` 有 44 个 `@AppStorage` 键；其中只有 10 个在 SettingsView 之外被读取：

`appLanguage`、`syntaxHighlighting`、`hideCommitBox`、`showWholeFile`、`sideBySide`、`tooltips`、`toolbarHintDelayMS`、`autoRefresh`、`historyPageSize`、`fetchOnOpen`。

其中 `showWholeFile`/`sideBySide` 只在 `RepoViewModel.init` 读取一次，设置页/重启外的行为不即时。另有 `historyCurrentBranchOnly` 用 UserDefaults 直接存取，不在 44 个 `@AppStorage` 内。

**未被业务读取的 34 个键（按页面分组）：**

| 页面 | 键 | 现状 |
|---|---|---|
| Appearance | `showAppIcons`、`highDensity`、`confetti`、`showBranchIcon` | 只写 UI，无消费者 |
| Changes | `showFoldersInChanges`、`hideFilePaths`、`wrapLongLines`、`hideCommitAuthor`、`confirmDiscard` | 只写 UI；`confirmDiscard` 未影响实际确认逻辑 |
| History | `showCheckpoints`、`singleClickCheckout` | 未接行为 |
| Notifications | `notifyOnPush`、`notificationSound` | 未接 `UNUserNotificationCenter` |
| Quick Commit | `quickCommitEnabled`、`quickCommitSize`、`quickCommitPosition`、`quickCommitTheme`、`quickCommitPush` | 整页无落地 |
| Startup | `openAtLogin` | 未接 `SMAppService` |
| Commit | `rememberLastMessage` | 未保存/恢复 commit message |
| Author | `authorName`、`authorEmail`、`useGlobalIdentity` | 未写 `git config` |
| AI | `aiAPIKey`、`aiProvider`、`aiModel`、`aiCommitMessages`、`aiExplainDiffs` | AI 功能未实现；Key 明文 |
| iCloud | `icloudSettings`、`icloudPins` | 未接 CloudKit |
| Privacy | `crashReports`、`analytics` | 未接任何上报 |
| License | `licenseKey` | 假激活 |
| Feedback | `feedbackText` | 只复制到剪贴板 |

**假功能/未接线清单：**

- `Reset to defaults` 空闭包（`SettingsView.swift:259`）。
- `presetChip` 只是静态 `Text`（`:296-298`、`:564`）。
- `Run diagnostics` 永远 `Checked at … · no issues`（`:407`）。
- iCloud 永远 `Synced just now`（`:370`）。
- Integrations 全是静态 `connected: false`（约 `:377-384`）。
- License 任意非空 key 激活成功；Manage devices 固定 `1 of 3`（`:425-435`）。
- `Check for updates` 固定 `Knot is up to date.`（`:519`）。
- `Send feedback` 只复制到剪贴板（`:474-480`）。
- 作者设置不写 git config；AI 无实现；Quick Commit 无实现。
- 设置页顶部注释“Every pane is present so the window never falls back to a 'not wired up' placeholder”与事实相反（`:7-9`）。

**修复建议：**

- 发布前做减法：没有后端/系统 API 的页面统一收进 `FeatureFlags`，UI 显示“即将推出”或直接隐藏；不要让用户以为可用。
- 作者信息、AI、Quick Commit 是用户最可能实际使用的三项，优先实现；其余可以放到 roadmap。
- `Reset to defaults` 应遍历所有 `@AppStorage` 键并重置；同时刷新当前 `RepoViewModel`。
- 给设置项建立“key → consumer → 测试”表，CI 检查 `@AppStorage` 无消费者告警。

### 4.3 菜单完整性审计

| 菜单项 | 当前状态 | 已有实现 | 建议 |
|---|---|---|---|
| Check for Updates… | disabled | 无 | 接 Sparkle/自建更新，或删除 |
| Zoom In/Out/Actual Size | disabled | 无 | 实现字号缩放，或删除 |
| Merge… | disabled | `MergeSheet` | 直接接 `showMergeSheet` |
| Merge main into branch | disabled | `RepoViewModel.merge` | 接当前分支 + main，或删除 |
| Rebase branch onto main | disabled | 无 | 实现或删除 |
| Filter History to this branch | disabled | `setHistoryCurrentBranchOnly` | 接当前分支；与 toolbar 同步 |
| Fast-forward branch | disabled | `repository.fastForward` | 接分支右键/菜单 |
| New tag… | disabled | `createTag` | 接 sheet（tag 名/目标 ref） |
| Push tags | disabled | 无 | 实现 `git push --tags` 或删除 |
| Edit remote… | disabled | `addRemote/removeRemote` | 接 remote 编辑 sheet |
| Stash/Pop stash | 仅最新一条 | `stash/popStash` | 增加 stash 列表/apply/drop |
| Close All | 关闭仓库 | `closeRepository` | 改为关闭所有窗口，或改名“Close Repository” |
| Switch repository… | 打开命令面板 | `CommandPalette` | 改成仓库选择器，或改名 |
| Open in Visual Studio Code/Terminal | 找不到应用静默返回 | `NSWorkspace` | 显示“未安装”，并支持用户选择应用 |
| 快捷键 ⌘B/⌥⌘C | 设置页宣称 | 无 | 加 `.keyboardShortcut` 或改文案 |

菜单状态观察问题见 P1-12；国际化见 P1-13。

### 4.4 注释、规范与复杂度

- 约 344 个 public 声明，230 个（67%）没有紧邻 `///`。`RepoSnapshot`、`CommitGraphRow`、`BranchDetails` 的注释质量较好；`RepoViewModel`、`SettingsView`、`BranchDetails` 的公共方法缺口最大。
- 约 24 个方法 ≥50 行；最长 `BranchDetails.resolveRemoteOrigin` 约 118 行、`DiffParser.parse` 约 117 行、`GitExecutor.run` 约 116 行、`HistoryView.draw` 约 110 行。
- 没有 SwiftLint/SwiftFormat/EditorConfig；`make` 使用 `--build-system native`，SPM 已警告将废弃。
- 设计令牌重复：`KnotTheme.Colors.accent` #0A84FF、`nimbleModified` #005CFF、`actionPrimary` #265BF6、`NimblePalette.accent` #005CFF、`SettingsCheckbox` #005CFF；用户要求统一按钮蓝，但复选框仍是旧蓝。
- `print` 4 处，均在 DEBUG 钩子（AppDelegate 菜单 dump、BranchDetailPresenter 截图）；`KNOT_OPEN_REPO`/`KNOT_SIMULATE_NO_GIT` 未包 DEBUG，release 也生效。
- `try!` 4 处（SyntaxHighlighter 3 + SecretRedactor 1），无 `as!`/`fatalError`；强制解包 3 处（`revision!`、`best!` 两处），均有前置守卫但风格不佳。

### 4.5 异常与边界矩阵

| 场景 | 现状 | 风险 | 相关项 |
|---|---|---|---|
| 文件名含 `* ? [` | pathspec 当 glob | 误 stage/discard | P0-02 |
| 文件名含连续空格 | StatusParser 压成一个空格 | 操作错误路径 | P1-07 |
| 文件名含空格 | HunkPatchBuilder 不引用 | patch 无法 apply | P2-01 |
| 文件无末尾换行 | patch 不输出 `\ No newline` | 补换行/内容变化 | P2-01 |
| 可执行文件 stage | mode 硬编码 100644 | 丢失可执行位 | P2-01 |
| 未跟踪 symlink | `Data(contentsOf:)` 跟随 | 显示目标内容 | P2-02 |
| 大文件/二进制 | >2 MiB 直接 binary | 无说明/无法查看 | P2-02 |
| merge commit diff | 实际第一父 diff | 与注释/预期不符 | P2-03 |
| 详情读取出错 | `try?` 吞成空数组 | 误显示“没有记录” | P2-04 |
| 关闭详情弹窗 | 不取消批量 git | 后台进程继续跑 | P2-04 |
| 空仓库/unborn HEAD | init 直接返回空快照 | 直接调用方看不到文件 | P2-29 |
| 裸仓库 | open 接受 | status 失败/空白 | P2-29 |
| 深层分支名 | 递归 flatten | 深递归/布局卡顿 | P3-15 |
| 副屏 tooltip | 主屏高度换算 | 位置错误 | P2-23 |
| 快速切换 diff/commit | 无请求序号 | 旧结果覆盖新选择 | P1-08 |

### 4.6 测试与工程化

- `make test` 541 项全过，`GitWriteChecks` 144 项通过；Keychain 写入检查按规则跳过。
- 缺少：`GitExecutor` 取消/stdin 异常、`RepoWatcher` 生命周期、`StatusParser` 多空格路径、pathspec glob、hunk patch no-newline/mode、菜单/设置 wiring、L10n key 完整性、UI 冒烟。
- CI 只有 build/test/app，没有 lint、没有本地化 key 校验、没有 UI 测试；`make` 的 SPM 废弃参数警告没有当失败处理。
- 建议把本轮 P0/P1 的复现用例先写成自检，再做修复；修复后 `make test` 必须保持 541+ 全过。

---

## 五、修复路线图

### 第 1 批（立即，阻断发布）

1. P0-01 Hard reset 确认。
2. P0-02 pathspec literal。
3. P1-04 token 脱敏。
4. P1-05 AI Key 迁移 Keychain。
5. P1-06 clone `--`。
6. P1-03 watcher 生命周期。
7. P1-10 commitAndPush 成功判断。

### 第 2 批（发布前，1–2 个迭代）

1. P1-01/02 进程取消与 stdin。
2. P1-07 路径空格。
3. P1-08/09 请求序号与 busy 状态。
4. P1-11 merge 回滚。
5. P1-12 菜单状态。
6. P1-13 国际化核心路径。
7. P1-14 设置假功能减法/接线。
8. P1-15 actor 写操作收口。

### 第 3 批（P2，稳定性/体验）

- 文件边界（P2-01/02/03）、BranchDetails 错误/取消（P2-04/05）、性能（P2-06/07/18/20）、环境（P2-08）、push/remote（P2-09）、保护分支（P2-10）、生命周期（P2-11/12/13）、设置联动/深色/令牌（P2-14/15/16）、高亮/日期/可访问性（P2-17/19/25）、版本/菜单/空仓库（P2-26/28/29/30）。

### 第 4 批（P3/P4，工程化）

- 死代码、注释、测试、lint、调试钩子、路径防御、UI 规范；与功能迭代并行，不阻塞发布但应设 owner。

---

## 六、回归测试建议

**P0/P1 必测：**

1. 未提交文件 + Hard 重置：取消不变、确认才变；错误路径不崩溃。
2. 文件名 `foo*`、`foo1`、`a  b`、` leading`、`trailing `：stage/unstage/discard 只作用于目标。
3. clone URL 含 `https://user:token@...` 失败：错误弹窗不含 token。
4. AI Key 保存后 `defaults read` 不含明文；Keychain 可读；重启后能加载。
5. clone 输入 `--upload-pack=...`：被拒绝，不启动进程。
6. 关闭仓库/详情弹窗：FSEvents 不崩溃、无残留 git 进程。
7. pre-commit hook 返回 1：commit 失败且不 push。
8. merge 失败（无冲突）：恢复原分支；有冲突：留在 target 并提示。
9. 输入 commit message 后菜单立即 enabled；stage 文件后 Pop stash 状态同步。
10. 中文/英文启动，走菜单、Welcome、Command Palette、Clone、历史/分支右键、错误弹窗、设置 License/Update。

**边界/性能：**

1. 空仓库：看到未跟踪文件，可 stage、首次 commit。
2. 裸仓库：明确不支持/只读，不显示空白。
3. `dev/test-16-lts`：分支详情进度不回退，关闭弹窗后进程结束。
4. 4,640 个远端 ref / 2,422 个 first-parent 合并：侧栏/历史不卡死，图不横向撑爆。
5. 10,000 条历史分页：内存/滚动可接受，加载更多不重叠。
6. 深色模式：设置页/变更/diff 可读。
7. 副屏：tooltip 位置正确。
8. 键盘/VoiceOver：行选择、复选框、分支复制可达。

---

## 七、附录

### 7.1 关键统计命令

```bash
# 文件/行数
find Sources -name '*.swift' | wc -l
find Sources -name '*.swift' -print0 | xargs -0 wc -l | tail -1

# 构建/测试
make build
make test

# 设置键
grep -n "@AppStorage" Sources/Knot/Views/SettingsView.swift

# 中文字面量（排除 L10n 调用/注释，粗略）
python3 - <<'PY'
import re, pathlib
for f in pathlib.Path('Sources').rglob('*.swift'):
    if 'SelfTests' in str(f):
        continue
    for i, line in enumerate(f.read_text(errors='ignore').splitlines(), 1):
        if line.strip().startswith('//'):
            continue
        for m in re.finditer(r'"[^"\n]*[\u4e00-\u9fff][^"\n]*"', line):
            if re.search(r'L10n\.t(?:Format)?\(\s*$', line[:m.start()]):
                continue
            print(f'{f}:{i}: {m.group(0)}')
PY

# public 注释覆盖
python3 - <<'PY'
import re, pathlib
total = documented = 0
for f in pathlib.Path('Sources').rglob('*.swift'):
    lines = f.read_text(errors='ignore').splitlines()
    for i, line in enumerate(lines):
        if re.match(r'^(public|open)\s+(struct|class|enum|actor|func|var|let|init|protocol|typealias)\b', line.strip()):
            total += 1
            j = i - 1
            while j >= 0 and not lines[j].strip():
                j -= 1
            if j >= 0 and lines[j].strip().startswith('///'):
                documented += 1
print(total, documented, total - documented)
PY
```

### 7.2 术语

- **P0**：阻断发布，数据丢失/崩溃/严重安全。
- **P1**：必须修复，凭证、并发、核心功能、国际化主路径。
- **P2**：建议修复，边界、性能、体验、可访问性。
- **P3**：优化建议，死代码、测试、工程化。
- **P4**：代码整洁，注释、重复实现、格式。

### 7.3 评审限制

- 本次是静态评审 + 构建/自检基线，没有做真机网络异常注入、UI 自动化、fuzzing 和长时间稳定性测试。
- 行号基于当前工作区（含未提交分支详情改造）；如果后续代码变动，以函数名/符号定位为准。
- 本报告没有修改任何业务代码；`md/` 目录和本文件是唯一新增产物。