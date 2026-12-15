# 客户端 Knot 二次全局代码评审文档

> 评审方式：ZCode `custom-code-review` 规则的**单轮全量评审**。本轮只产出评审报告，未修改任何业务代码，也未自动修复 P0/P1。
> 评审对象：`/Library/WorkSpace/Projects/Knot`，包含当前工作区中尚未提交的分支详情、国际化、设置页和并发改造。
> 评审时间：2026-12-15
> 基线：`main`，工作区有 40+ 个已修改/删除文件；本报告以**当前工作区**为准，不以远端 `HEAD` 为准。
> 构建基线：`make build` 通过；`make test` 输出 `GitWriteChecks: 144 项通过，0 项失败`、`✓ 全部通过：528 项检查`；`python3 scripts/check-localization.py` 输出 `235 user-facing keys checked` 且退出码为 0。
> 未执行：UI 自动化、真机网络异常注入、`swiftlint` / `swiftformat`（本机未安装）。运行时结论以静态代码和现有自检为主。

> 命名说明：ZCode Skill 默认面向 Java/Maven，要求 `后端-{需求}-代码评审文档.md`、`mvn clean compile`。本项目是 macOS SwiftUI/AppKit 客户端，因此沿用 P0–P4 分级和 `md/` 输出目录，但使用 `客户端-` 前缀，构建命令映射为 `make build` / `make test`。

---

## 一、结论摘要

**总体风险：中高，不建议按当前工作区直接对外发布。** 分层、构建和 528 项自检是可靠的基线，上一轮不少高风险问题也已经落地修复；但本轮仍发现 **1 个可直接造成数据丢失的 P0、8 个应在上线前处理的 P1**，以及国际化、并发状态、分支详情准确性和设置/菜单“看起来可用但实际没接线”的成组问题。

| 等级 | 数量 | 结论 |
|---|---:|---|
| P0 阻断发布 | 1 | 必须先修：`discard(paths:)` 的 tracked 判定失败会删除已跟踪文件或整个目录 |
| P1 必须修复 | 8 | 新/删文件 hunk 暂存、Git 操作串行化、语言切换、合并错误恢复、远端默认分支保护、菜单复制、菜单国际化、提交图收敛车道 |
| P2 建议修复 | 21 | 历史分页竞态、失败后清空选择、标签装饰、clone 清理、Keychain、全局身份、路径边界、分支详情准确性、二进制状态、生命周期、国际化体系等 |
| P3 优化建议 | 16 | 死设置面板、设计令牌、GitExecutor 边界、annotated tag、调色板、README、复杂度和 CI 门禁 |
| P4 代码整洁 | 9 | 重复修饰符、强制解包、死状态、错误 tooltip、删除菜单语义、调试输出等 |

**最需要先看的 8 个问题：**

1. `discard(paths:)` 用未检查退出码的 `git ls-files` 判断 tracked；一旦该命令失败，所有路径都会被当成未跟踪并 `removeItem`。目录路径还会因为只做精确匹配而被整体删除（P0-01）。
2. 新增/删除文件的 hunk patch 丢失了 `new file mode` / `deleted file mode` 语义；`DiffParser` 又把 `/dev/null` 归一化成真实路径，导致 `git apply --cached` 报 `does not exist in index`（P1-01）。
3. `RepoSession` 是 actor，但每个写方法在 `await` 处让出执行权；actor 可重入，`RepoViewModel.perform` 的 `isBusy` 又不是互斥锁，两个 stage/commit/merge 仍可并发（P1-02）。
4. 设置页 “English” 按钮绑定的是 `AppLanguage.systemDefault.rawValue`；中文系统下它写入的仍是 `zh-Hans`，用户无法切到英文（P1-03）。
5. `RepoSession.merge` 先 `refresh()` 再检查退出码。merge 成功但刷新失败时，UI 会把它当成 merge 失败并可能切回原分支；内层 `catch` 还把回滚错误当成 merge 错误重复显示（P1-04）。
6. 远端默认分支保护依赖 `origin` 和 `refs/remotes/origin/HEAD`；HEAD 未配置或默认分支是 `develop` 时，存在误删远端默认分支的窗口（P1-05）。
7. 菜单 “Copy Branch Name” 只调用 `notifyCopied`，没有写 `NSPasteboard`；用户看到“已复制”，剪贴板实际未变（P1-06）。
8. 提交图在多个 lane 等待同一个 commit 时，只推进节点 lane，其余 `waiting` lane 未被清空；合并历史会留下“幽灵车道”和错误连线（P1-08）。

**本轮复核确认已改善的部分：**

- Hard reset 已有二次确认（`HistoryView` 的 `confirmationDialog`），但确认文案仍硬编码中文。
- stage/unstage/discard 的路径参数已使用 `--literal-pathspecs`，上一轮“文件名被当通配符”的问题已修复；但 `ls-files` 的退出码仍未检查。
- `GitError` 已调用 `SecretRedactor`，命令参数和 stderr 中的 token 会被脱敏。
- diff/commit 读取已有请求序号，慢请求不会覆盖新选择；但写操作和快照刷新仍缺统一门禁。
- 分支详情已改为 AppKit sheet + 高度动画，慢仓库的“闪一下再出现”已有明显改善；快速返回的详情仍有紧凑高度不展开的边界（P2-19）。
- 工具栏悬浮提示默认 2000ms、可配置；复制分支名和同步成功提示已有 2 秒自动关闭。
- 528 项自检全部通过，但测试覆盖仍缺少本报告列出的关键失败路径。

---

## 二、评审范围与方法

### 2.1 范围

- `Sources/GitKit`：Git 子进程、命令封装、Diff/Log/Status/Ref 解析、分支详情、分支保护、错误与脱敏。
- `Sources/RepoKit`：`RepoSession` actor、快照、FSEvents、提交图布局、分页、最近仓库。
- `Sources/PlatformKit`：Keychain、脱敏兼容层。
- `Sources/DesignSystem`：主题、调色板、按钮样式。
- `Sources/Knot`：App/SwiftUI 视图、`AppModel`、`RepoViewModel`、菜单、设置、分支详情 presenter、命令面板。
- `Resources/en.lproj/Localizable.strings`、`Resources/zh-Hans.lproj/Localizable.strings`、`Resources/Info.plist`。
- `README.md`、`Makefile`、`scripts/check-localization.py`、CI 配置。
- 当前工作区未提交改动，重点看分支详情、国际化、设置页和并发改造。

### 2.2 规模

- `Sources` 下约 64 个 Swift 文件、约 18,700 行。
- 热点文件：`RepoViewModel.swift` 1,294 行、`SettingsView.swift` 1,246 行、`BranchDetails.swift` 989 行、`HistoryView.swift` 776 行、`GitRepository+Write.swift` 478 行、`RepoSession.swift` 441 行。
- 机械统计：`Sources/GitKit`、`RepoKit`、`PlatformKit` 共约 317 个 `public` 声明，其中仅约 116 个紧邻 `///` 文档；该统计包含存储属性和合成成员，不能简单等同于“所有方法都缺注释”，但与方法注释要求仍有明显差距。

### 2.3 方法

1. 逐文件静态阅读，重点看错误路径、取消路径、并发路径、路径/文件名边界、空仓库/裸仓库、远端 upstream、语言切换和设置/菜单接线。
2. 用脚本核对：L10n key、源码中文字面量、重复 key、public 注释覆盖、长文件/长方法、测试缺口。
3. 运行 `make build`、`make test`、`python3 scripts/check-localization.py` 作为基线。
4. 对关键 Git 行为做最小复现：新增文件 patch 去掉 `new file mode` 后 `git apply --cached` 失败；空仓库 `git reset -q HEAD --` 成功。后者说明当前 `unstage` fallback 不是缺陷，避免误报。
5. 行号以当前工作区为准；没有启动 App 做完整 UI 冒烟，涉及视觉的结论以现有 presenter 逻辑和截图钩子为准。

---

## 三、问题清单

### P0 — 阻断发布（1 个）

#### P0-01 [数据丢失] `discard(paths:)` 的 tracked 判定失败会删除已跟踪文件或整个目录

**位置**：`Sources/GitKit/GitRepository+Write.swift:51-77`

**证据**：

```swift
let listed = try await run(["--literal-pathspecs", "ls-files", "-z", "--"] + paths)
let trackedSet = Set(
    listed.stdoutString
        .split(separator: "\0", omittingEmptySubsequences: true)
        .map(String.init)
)
let tracked = paths.filter { trackedSet.contains($0) }
let untracked = paths.filter { !trackedSet.contains($0) }

if !tracked.isEmpty {
    try await runChecked(["--literal-pathspecs", "restore", "--worktree", "--"] + tracked)
}
for path in untracked {
    let url = try fileURL(forRelativePath: path)
    guard FileManager.default.fileExists(atPath: url.path) else { continue }
    try FileManager.default.removeItem(at: url)
}
```

**原因 1：未检查 `ls-files` 退出码。** `run` 只在启动失败时抛错，非零退出码会正常返回 `GitProcessResult`。如果索引损坏、权限不足、仓库被锁、Git 版本或参数异常导致 `ls-files` 失败，stdout 可能为空或不完整；`trackedSet` 随之为空，所有 path 都进入 `untracked`，随后被 `FileManager.removeItem` 删除。对已跟踪文件而言，这不是“恢复”，而是直接删除工作区文件。

**原因 2：目录路径只做精确匹配。** 传入 `dir` 时，`git ls-files -- dir` 返回的是 `dir/file`，`trackedSet` 不含 `dir`，于是 `dir` 被当成 untracked 并递归删除。只要目录里混有已跟踪文件，就会把 tracked 文件一起删掉。当前 `StatusParser` 通常只把纯 untracked 目录折叠成一条，但 `discard(paths:)` 是公开 API，未来接入目录级丢弃、批量入口或状态解析变化时就会触发；不能把安全性建立在上层当前行为上。

**修复说明**：

1. 把 `run` 改为 `runChecked`，并让任何 `ls-files` 失败在删除前直接中止：

```swift
let listed = try await runChecked(["--literal-pathspecs", "ls-files", "-z", "--"] + paths)
```

2. 对每个 path 判断“自身或子路径被 tracked”：

```swift
func isTracked(_ path: String) -> Bool {
    trackedSet.contains(path)
        || trackedSet.contains { $0.hasPrefix(path + "/") }
}
```

3. **更推荐**在 API 层拒绝目录：`discard(paths:)` 只接受文件路径；调用方先用 `status` 展开目录。若必须支持目录，则应逐个子项恢复/删除，不能对目录整体 `removeItem`。
4. 将“恢复 tracked”与“删除 untracked”分成两个阶段，并在删除前再次确认路径仍存在、不是仓库根、不是符号链接逃逸路径。
5. 增加测试：
   - fake git 让 `ls-files` 返回退出码 1，断言**没有任何文件被删除**；
   - 目录中同时存在 tracked/untracked 文件，断言只处理正确的子项；
   - 传入目录路径，断言拒绝或只删除 untracked 子项；
   - 删除已跟踪但工作区缺失的文件、含空格/换行文件名；
   - `restore` 失败时不得继续删除 untracked。

**回归范围**：`ChangesListView` 的单文件丢弃、批量丢弃、`RepoViewModel.discard(entries:)`、未来目录级操作。

---

### P1 — 必须修复（8 个）

#### P1-01 [功能缺陷] 新增/删除文件的 hunk patch 丢失创建/删除语义

**位置**：`Sources/GitKit/Parsers/DiffParser.swift:396-414`、`Sources/GitKit/GitRepository+Write.swift:432-455`

**证据**：`DiffParser` 解析了 `new file mode` / `deleted file mode`，但 `makeFileDiff()` 只把 `/dev/null` 归一化成空串，然后立即补成真实路径，最终 `FileDiff` 没有保存 `isNewFile` / `isDeletedFile`。`HunkPatchBuilder` 仍用：

```swift
let isCreation = file.kind == .untracked || file.oldPath.isEmpty || file.oldPath == "/dev/null"
let isDeletion = !isCreation && (file.newPath.isEmpty || file.newPath == "/dev/null")
```

对“已暂存的新文件”来说，`file.kind == .text`，`oldPath` 已被归一化为新路径，`isCreation` 为 false，于是不会输出 `new file mode`，`---` 也不是 `/dev/null`。最小复现：

```text
diff --git a/new.txt b/new.txt
--- a/new.txt
+++ b/new.txt
@@ -0,0 +1 @@
+hello
```

`git apply --cached` 返回 `error: new.txt: does not exist in index`。删除文件同理，`+++ /dev/null` 和 `deleted file mode` 会丢失。

**修复说明**：

1. 在 `FileDiff` 增加显式字段：

```swift
public let isNewFile: Bool
public let isDeletedFile: Bool
```

或引入 `ChangeKind { case added, deleted, modified, renamed, copied }`，由解析器直接赋值；不要依赖路径是否为空来推断。
2. `makeFileDiff()` 保留归一化后的真实路径，但把两个标志原样传到 `FileDiff`。
3. `HunkPatchBuilder` 根据标志生成：

```text
new file mode 100644
--- /dev/null
+++ b/new.txt
```

删除文件生成 `deleted file mode ...`、`--- a/old.txt`、`+++ /dev/null`。
4. 没有显式标志时，才用 `oldMode == nil && newMode != nil` / `oldMode != nil && newMode == nil` 作为兼容回退；不要仅靠 `oldPath` 是否为空。
5. `CommitDetailDrawer` 的 A/D 判断也改为使用这两个字段，解决 P2-14。
6. 增加临时仓库测试：新增、删除、重命名、复制文件分别 stage hunk / unstage hunk，断言 `git apply --cached` 成功且 index 状态正确。

**风险**：`FileDiff` 是跨模块模型，新增字段需要同步所有初始化点和 `KnotSelfTests`；建议给新字段默认值以减少一次性改动，但解析路径必须显式传值。

---

#### P1-02 [并发/数据一致性] actor 不能串行化 Git 子进程，`perform` 也不是互斥锁

**位置**：`Sources/RepoKit/RepoSession.swift:179-207`、`Sources/Knot/State/RepoViewModel.swift:1126-1140`，以及 `commit` / `merge` / `discard(hunk)` / `performSync` 等直接设置 `isBusy` 的入口。

**证据**：

```swift
public func stage(paths: [String]) async throws -> RepoSnapshot {
    try await repository.stage(paths: paths)   // 挂起，actor 可重入
    return try await refresh()
}
```

actor 只保证“同步代码段”互斥；一旦执行到 `await`，第二个 `stage` 可以进入同一个 actor。`RepoViewModel.perform` 只是：

```swift
isBusy = true
defer { isBusy = false }
let refreshed = try await operation()
```

没有 `guard !isBusy`，也没有排队或拒绝。多个按钮、菜单、右键菜单或后台刷新同时触发时，后一个操作会覆盖前一个操作的 `isBusy`，并可能与前者并发执行 `git add/commit/merge`。`RepoSession` 的注释甚至声称“serialises access”“atomically publishes”，但当前实现并不成立。

**影响**：

- 并发 `git add` / `git commit` / `git merge` 可能产生 `index.lock`、部分暂存、提交了错误内容；
- 两个 `refresh()` 并发时，较旧的快照可能后完成并覆盖较新的状态；
- 一个操作结束时把 `isBusy` 设为 false，UI 会在另一个操作仍运行时重新启用按钮；
- `loadDiff` / `loadCommit` 直接通过 `session.repository` 读取，绕过 RepoKit 的会话边界。

**修复说明**：

1. 在 `RepoSession` 内增加真正的异步串行门（FIFO `AsyncSemaphore` / 串行 `OperationQueue` / actor 内部等待队列）：

```swift
private let gate = AsyncGate()

public func stage(paths: [String]) async throws -> RepoSnapshot {
    try await gate.withLock {
        try await repository.stage(paths: paths)
        return try await refresh()
    }
}
```

所有写操作和 `refresh()` / 快照发布都经过同一临界区。不要在 actor 内用 `NSLock` 包住 `await`，那会死锁；也不要把 `Task` 包一层就当作串行化。
2. 只读操作可以并发，但快照发布必须经过 gate；或者明确“读并发、写独占”，并给 `refresh` 单独的串行门。
3. 在 `RepoViewModel` 增加 MainActor 的 `OperationGate`：`perform`、`performSync`、`commit`、`merge`、`discard(hunk)` 全部走同一个入口；`isBusy` 由 gate 状态派生，不再由各方法手动维护。
4. 所有写按钮统一 `.disabled(model.isBusy)`；`NewBranch`、`checkout`、`reset`、`confirmBranchDeletion`、`stageAll` 等入口不能只依赖 `isBusy` 的 UI 状态。
5. 禁止 UI 直接调用 `session.repository` 的写方法；读 API 也建议收敛到 `RepoSession`，至少让请求序号和 gate 在同一层生效。
6. 增加并发测试：用带延迟的 fake repository（或可注入的协议）同时发起两次 stage/commit，记录 Git 调用顺序，断言没有重叠、后一个操作等待前一个完成；测试操作失败时 `isBusy` 仍能正确归零。

**注意**：`RepoSession` 的注释和 README 当前宣称“单写者、串行化”，修复后要同步更新；如果只修 UI 的 `isBusy` 而不修 actor 重入，仍然不成立。

---

#### P1-03 [国际化/功能] 中文系统下无法把界面切到 English

**位置**：`Sources/Knot/Views/SettingsView.swift:782`、`Sources/Knot/Localization.swift:25-27`

**证据**：

```swift
segment("English", AppLanguage.systemDefault.rawValue)
segment("中文", AppLanguage.chinese.rawValue)
```

`AppLanguage.systemDefault` 不是持久化枚举值，而是按系统语言计算：

```swift
static var systemDefault: AppLanguage {
    let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
    return preferred.hasPrefix("zh") ? .chinese : .english
}
```

中文系统下 `systemDefault.rawValue == "zh-Hans"`，所以 “English” 按钮提交的也是 `zh-Hans`；两个 segment 还可能同时显示选中，用户无法切到英文。这不是视觉问题，是设置项失效。

**修复说明**：

1. 最小修复：`segment("English", AppLanguage.english.rawValue)`。
2. 如果产品要保留“跟随系统”，不要把 `systemDefault` 当作 tag；增加显式枚举：

```swift
enum AppLanguage: String {
    case system = "system"
    case english = "en"
    case chinese = "zh-Hans"
}
```

并让 `L10n.current` / `locale` 对 `.system` 解析为系统语言。设置页显示“跟随系统 / English / 中文”三项；如果只保留两项，就明确“首次启动跟随系统，之后为显式选择”。
3. `segment` 的 accessibility 也要补 `.accessibilityAddTraits(isSelected ? .isSelected : [])`，避免 VoiceOver 只读到一个无状态按钮。
4. 测试：在 `UserDefaults` 注入中文/英文系统偏好，点击 English 后断言存储值为 `en`、`L10n.t("Settings")` 返回英文、菜单和 History 日期同步变化；不要依赖测试机当前系统语言。

---

#### P1-04 [状态/错误恢复] merge 成功但刷新失败会被当成 merge 失败并触发回滚

**位置**：`Sources/RepoKit/RepoSession.swift:279-291`、`Sources/Knot/State/RepoViewModel.swift:846-956`

**证据**：

```swift
public func merge(branch: String) async throws -> RepoSnapshot {
    let arguments = ["merge", "--no-edit", branch]
    let result = try await repository.run(arguments)
    let refreshed = try await refresh()       // 先刷新
    guard result.exitCode == 0 else {         // 后检查退出码
        throw GitError.commandFailed(...)
    }
    return refreshed
}
```

如果 `git merge` 成功、`refresh()` 因锁/权限/IO 失败，`merge` 抛的是刷新错误。`RepoViewModel` 的 `catch` 会把它当成 merge 失败：若 `mergeStarted && canRollback`，它会 checkout 回原分支，并向用户报告“merge 失败”。这会让用户以为没有合并，甚至重复执行。

同一段 `catch` 还有变量遮蔽：

```swift
} catch {
    errorMessage = L10n.tFormat(
        "%@；同时无法切回 %@：%@",
        describe(error),       // 内层 checkout 错误
        originalCurrent,
        describe(error)        // 又把同一个回滚错误当原因
    )
    return false
}
```

内层 `error` 覆盖了外层 merge 错误，原始 merge 原因丢失；成功回滚后仍会走到外层 `describe(error)`，但回滚失败时用户看到的是重复的回滚文案。

**修复说明**：

1. 引入明确的结果类型：

```swift
public struct MergeOutcome {
    public let snapshot: RepoSnapshot
    public let mergeResult: GitProcessResult
    public let refreshError: Error?
}
```

`RepoSession.merge` 先执行 `git merge`、保留 `mergeResult`，再尝试刷新；刷新失败作为 `refreshError` 返回，不改变 merge 成功事实。
2. ViewModel 只在 `mergeResult.exitCode != 0` 时进入 merge 失败分支；`refreshError` 单独显示“合并已完成，但刷新失败，请手动刷新”，不得触发 checkout 回滚。
3. 失败分支保留两个独立错误：

```swift
var mergeError: Error?
var rollbackError: Error?
```

文案分别拼接，禁止用内层 `error` 覆盖外层。
4. 只有在 `mergeResult` 非零、没有 unmerged 条目、operation 空闲且用户选择“留在原分支”时才回滚；回滚失败要明确告知当前分支和目标分支。
5. 增加测试：merge 成功 + refresh 失败；merge 冲突 + 回滚失败；merge 冲突 + 回滚成功；断言不会把成功 merge 报成失败，错误文案包含原始 merge 原因。

---

#### P1-05 [数据安全] 远端默认分支保护依赖 `origin` / remote HEAD，存在误删窗口

**位置**：`Sources/GitKit/BranchProtection.swift:13`、`Sources/GitKit/GitRepository+Write.swift:143-185`、`Sources/Knot/State/RepoViewModel.swift:763-779`、`Sources/GitKit/GitRepository+Write.swift:264+`

**证据**：

- `BranchProtection.protectedShortNames` 只有 `main/master/trunk`，不含 `develop`。
- `deleteBranch` 固定 `defaultBranchName(remote: "origin")`；仓库只有 `upstream` 或默认分支在别的 remote 时保护失效。
- `deleteRemoteBranch` 虽然接收 remote，但保护依赖 `refs/remotes/<remote>/HEAD`；该引用未配置时 `defaultBranchName` 返回 nil，`origin/develop` 就不再受保护。
- `RepoViewModel.requestDeleteRemoteBranch` 只按名称调用 `BranchProtection.isProtectedRemoteBranch`，没有解析目标 remote 的 HEAD；UI 可能先展示删除入口，执行时才报错，或者在 HEAD 缺失时真的删掉。
- `fastForward(branch:)` 默认 `remote: "origin"`，`RepoSession.pull(branch:)` 调用时没有传入分支 upstream 的 remote；非 origin 仓库可能快进错远端或失败。

**修复说明**：

1. 抽出统一的 `BranchProtectionPolicy`，按以下顺序解析默认远端：
   - 分支配置 `branch.<name>.remote`；
   - `remote.pushDefault`；
   - 唯一配置的 remote；
   - 最后才是 `origin`。
2. 解析所有 remote 的 `refs/remotes/<remote>/HEAD`，把每个 remote 的默认分支都加入保护；如果 HEAD 未配置，不要静默放行：UI 显示“无法确认远端默认分支”，要求额外确认，或在删除 API 层直接拒绝，提示先执行 `git remote set-head`。
3. `deleteBranch` 用目标分支的 upstream 或统一 resolver，而不是固定 `origin`；`deleteRemoteBranch` 使用传入 remote 的 resolver。
4. UI 与 GitKit 共用同一个保护函数/策略，不要在 ViewModel 里再维护一份名称判断。
5. `fastForward` 使用 `branch.<name>.remote` 或 `resolvePushRemote(for:)`，不要默认 origin；`RepoSession.pull(branch:)` 把 remote 传进去。
6. 测试：仓库有 origin/upstream 两个 remote；origin HEAD 指向 develop；没有 remote HEAD；本地分支 upstream 指向 upstream；分别测试删除保护、fast-forward 使用的 remote。

---

#### P1-06 [功能缺陷] 菜单“Copy Branch Name”没有真正写剪贴板

**位置**：`Sources/Knot/KnotApp.swift:165-170`；对比 `BranchTreeView.swift:526-530`、`RepoView.swift:93-97`

**证据**：

```swift
Button("Copy Branch Name") {
    guard let model, !model.branch.displayName.isEmpty else { return }
    model.notifyCopied(model.branch.displayName)
}
```

只显示复制提示，没有 `NSPasteboard` 写入。侧栏和顶部按钮各自实现了写剪贴板，菜单是唯一漏掉的入口。

**修复说明**：

1. 在 `RepoViewModel` 增加单一入口：

```swift
func copyBranchName() -> Bool {
    let name = branch.displayName
    guard !name.isEmpty else { return false }
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    guard pasteboard.setString(name, forType: .string) else { return false }
    notifyCopied(name)
    return true
}
```

2. 菜单、侧栏、顶部全部调用该入口，删除重复的 pasteboard 代码。
3. detached HEAD、空分支名时禁用菜单，或复制明确的 `HEAD` 标识；不要显示成功提示却复制空串。
4. 测试：注入 `NSPasteboard(name: .init("KnotTests"))` 或抽象 `PasteboardWriting`，断言菜单动作后剪贴板内容等于分支名、提示状态被设置。

---

#### P1-07 [国际化] 菜单和 `Commands` 没有绑定应用内语言

**位置**：`Sources/Knot/KnotApp.swift:15-31, 43-200`、`Sources/Knot/KnotApp.swift:259-268`

**证据**：

- `KnotApp` 只给 `RootView` 和 `SettingsView` 加了 `.environment(\.locale, appLocale)`；`.commands { KnotCommands(...) }` 没有同样的环境。
- `KnotCommands` 大量使用 `Button("Open…")`、`Button("Commit")` 等 `LocalizedStringKey` 字面量；这些菜单标签不保证继承应用内 `AppStorage` 的语言，实际很可能跟随系统语言。
- `discardAllChanges()` 的原生 `NSAlert` 直接写英文 `"Discard all changes?"`、`"All uncommitted work..."`，完全绕过 L10n。
- `CommandPaletteView` 的 `PaletteItem.title/detail` 是英文 `String`，`Text(item.title)` 是 verbatim，不会随语言切换；`PaletteScope.title` 同样。

**修复说明**：

1. 不要依赖 `Commands` 自动继承 locale。给 `KnotCommands` 传入 `AppLanguage` 或直接使用 `L10n.t`：

```swift
Button(action: open) {
    Text(L10n.t("Open…"))
}
```

`Menu` 的 label 同理。所有菜单文案改为 `L10n.t` 或 `LocalizedStringResource`，并在 `appLanguage` 变化时让 `Commands` 重新求值。
2. 原生 `NSAlert`、`NSOpenPanel.prompt/message` 全部走 `L10n.t` / `L10n.tFormat`；不要保留英文硬编码。
3. 命令面板的 title/detail 改为本地化 key，或在构建 `PaletteItem` 时调用 `L10n.t`；`Text(item.title)` 改为 `Text(verbatim: item.title)` 仅在内容已本地化时使用，避免二次查表。
4. 增加菜单审计：在中文系统、应用语言设为 English 的情况下运行 `KNOT_DUMP_MENU=1`，断言菜单标题为英文；再反向切中文。现有 `DEBUG` 菜单 dump 钩子可以复用。
5. 测试范围还包括 About、Help、Open Recent 空状态、Clone/New Branch sheet 的按钮。

---

#### P1-08 [图形正确性] 提交图收敛车道未清理，产生幽灵车道和错误底部端口

**位置**：`Sources/RepoKit/CommitGraphLayout.swift:62-117`

**证据**：

```swift
let waiting = lanes.indices.filter { lanes[$0].expectedOID == commit.oid }
...
let incomingLanes = waiting.filter { $0 != lane }

// 只推进节点 lane
lanes[lane].expectedOID = commit.parents.first
...
// compact 时，其他 waiting lane 仍然 expectedOID == 当前 commit
```

多个 lane 同时等待同一个 commit 时，只有节点 lane 被推进到父提交；其余 `waiting` lane 没有被清空，compact 后继续存活，之后永远等不到那个 commit（它已经处理过），于是留下幽灵车道、错误颜色和底部连线。`HistoryView` 甚至注释承认保留 stale bottom ports，现有测试把 `bottomLanes.count == 1` 当成期望，却没有校验颜色是否属于节点。

另外：

- 无父 commit 的节点 lane 被 compact 删除后，代码用 `bottomLanes[nodeLane] = colorIndex` 强行补一个端口；如果该 index 已被另一条存活 lane 占用，节点线与旁路线会重叠成“假分叉”。
- 合并提交的额外 parent 如果已经有 lane 在等待，当前代码会跳过新建，但节点 lane 仍可能等待同一个 first parent，下一行出现重复等待；收敛清理可以缓解，但应明确测试。

**修复说明**：

1. 在解析节点 lane 后，立即清理其他等待者：

```swift
for index in waiting where index != lane {
    lanes[index].expectedOID = nil
}
```

`incomingLanes` 应在清理前捕获，仍用于渲染从上方汇入的线。
2. 父提交停车时，先检查是否已有 lane 等待该 parent；如果已有，节点 lane 可以选择结束到该 parent（不重复开 lane），或在下一行通过收敛逻辑合并。不要制造两个 `expectedOID` 相同的 lane。
3. 无父 commit 不要伪造 `bottomLanes`。给 `CommitGraphRow` 增加 `endsAtNode: Bool` / `hasBottomPort`，渲染器根据 `colorIndex` 画节点端帽；如果必须保留 `bottomLanes`，只能在 `bottomLanes[nodeLane] == nil` 且没有其他 lane 占用该 index 时写入。
4. 修正 `incomingLanes` 的索引语义：它当前是 compact 前的 lane 索引，渲染器若按 compact 后索引使用会错位；建议在 `CommitGraphRow` 中明确 `incomingLanes` 属于 `topLanes` 的坐标系。
5. 增加测试：
   - 三条 lane 汇聚到同一 commit：断言 `bottomLanes` 只包含节点 lane（或正确的存活 lane），颜色与节点一致；
   - 中间 lane 无父提交且右侧仍有 lane：断言不会覆盖右侧 lane 的端口；
   - 合并提交 + 多个共同祖先：断言没有 `expectedOID` 永久残留；
   - 现有 `RepoKitChecks` 的 `bottomLanes.count == 1` 期望要同步修正，并补颜色断言。

**影响**：这不会丢数据，但会让合并历史（尤其 `test-16-lts` 这类大量 merge 的分支）显示错误的图形，属于核心可视化的正确性问题，故列为 P1。

---

### P2 — 建议修复（21 个）

#### P2-01 [状态/竞态] 历史分页和筛选在请求成功前就修改本地状态，且没有 generation

**位置**：`Sources/Knot/State/RepoViewModel.swift:217-269`、`Sources/RepoKit/RepoSession.swift:120-157`

**证据**：

```swift
func setHistoryPageSize(_ size: Int) async {
    let normalized = HistoryPagination.normalized(size)
    historyPageSize = normalized          // 先改
    isLoadingMoreHistory = false          // 取消进行中的加载
    do {
        snapshot = try await session.setCommitLimit(normalized)
    } catch { errorMessage = ... }        // 不回滚
}
```

`setHistoryCurrentBranchOnly` 同样先写 `historyCurrentBranchOnly` 并持久化；请求失败后 UI 与真实查询状态不一致。`loadMoreHistory` 只有 `isLoadingMoreHistory` 布尔，没有请求序号或任务取消；筛选变化、页大小变化、后台 refresh 可能让旧分页结果覆盖新状态。

**修复**：

- 先请求、成功后提交 `historyPageSize` / `historyCurrentBranchOnly` / `snapshot`；失败时恢复旧值，或让 session 返回实际生效值。
- 引入 `historyGeneration`（单调递增），每个异步完成检查 token；筛选/页大小变化时使旧请求失效。
- 保存 `loadMoreTask` 并在筛选变化/页大小变化/关闭仓库时取消。
- `setCommitLimit` 不要先修改 `isLoadingMoreHistory`；加载状态由当前请求拥有。
- 测试：延迟 fake session 下连续 setPageSize/filter，断言最终快照只来自最后一次请求；失败时 UI 值回滚。

#### P2-02 [状态] `reconcileHistorySelection` 只在“只看当前分支”时清理已选 commit

**位置**：`Sources/Knot/State/RepoViewModel.swift:264-269`

**证据**：

```swift
private func reconcileHistorySelection() {
    guard historyCurrentBranchOnly, let commit = selectedCommit else { return }
    if !historyGraph.contains(where: { $0.id == commit.oid }) {
        clearCommitSelection()
    }
}
```

关闭筛选、改变分页、reset、checkout、pull/fetch 后，已选 commit 可能已不在当前图，但抽屉仍显示旧详情。`perform` 成功只调用 `reconcileBranchSelection`，没有统一调用历史清理。

**修复**：去掉 `historyCurrentBranchOnly` guard；只要 `selectedCommit` 不在 `historyGraph` 中就清理。所有改变历史/引用的操作（commit、reset、checkout、merge、pull、fetch、set filters）成功后统一调用 `reconcileHistorySelection()`；失败时保留用户上下文。测试页大小切换、筛选关闭、reset 后抽屉状态。

#### P2-03 [交互] 批量/单文件操作失败后仍修改选择状态

**位置**：`Sources/Knot/State/RepoViewModel.swift:565-597, 674-678`、`discardAllChanges` 等

**证据**：`stage(hunk:)`、`unstage(hunk:)`、`discard(hunk:)` 忽略 `perform` 返回的 Bool，失败后仍重新加载 diff；`checkout(branch:)` 无论成功失败都清空 `selectedDiff/selectedPath`；`discardAllChanges` 无论成功失败都清空选择。用户操作失败后会被强行踢出当前上下文。

**修复**：让 `perform` 返回带结果的结构（成功/失败、错误、快照）；只有成功才更新选择、重新加载 diff 或清空；失败时保留原选择并在原地显示错误。`checkout` 失败不要清空 diff；`stageSelected`/`unstageSelected`/`discardSelected` 同理。测试：让 Git 操作失败（非法路径/只读仓库），断言选择状态不变。

#### P2-04 [文案/行为] “Discard All Changes”只丢弃未暂存改动，但提示说会丢失所有未提交工作

**位置**：`Sources/Knot/KnotApp.swift:259-268`、`RepoViewModel.discardAllChanges`

**证据**：原生 Alert 写“All uncommitted work in the working tree will be lost”，实际 `discardAllChanges` 只取 `unstagedEntries`，不会清空暂存区。

**修复**：明确产品口径。若确实要“全部丢弃”，先把 staged 也 unstage 或 reset，并在确认文案中逐项说明；若只丢弃未暂存，改成“Discard unstaged changes?”并保留暂存区。推荐后者，破坏性更小。同步把提示改为 L10n，并增加测试：staged 文件在操作后仍存在/或按新口径被清空。

#### P2-05 [功能] 标签“加载全部”后，已加载提交上的标签装饰不更新

**位置**：`Sources/RepoKit/RepoSession.swift:160-171`

**证据**：`loadAllTags` 只替换 `refreshed.refs` 和 `tagCount`，不重建 `commits` 的 `decorations`；侧栏出现新标签，但 History 行内不显示，直到下一次完整刷新。`Commit` 的 `decorations` 是值类型字段，不会因为 `refs` 变化自动更新。

**修复**：在 `loadAllTags` 后基于新 refs 重建 decoration 索引并更新 `commits`，或调用一次 `refresh`/`log`（代价更高但简单）；推荐在 RepoKit 提供纯函数 `applyDecorations(commits:refs:)`，避免重复 Git 调用。测试：加载全量标签后，当前页提交的 `decorations` 立即出现新标签；annotated tag 也要覆盖（见 P3-04）。

#### P2-06 [异常处理] `GitRepository.open` 把超时/取消/权限错误都伪装成“不是仓库”

**位置**：`Sources/GitKit/GitRepository.swift:39-53`

**证据**：

```swift
do {
    let topLevel = try await resolvedExecutor.output(["rev-parse", "--show-toplevel"], in: directory)
    ...
} catch {
    // bare fallback ...
    throw GitError.notARepository(path: directory.path)
}
```

`output` 的 timeout、cancelled、io、executableNotFound 等错误全部被吞掉，用户看到“不是 Git 仓库”，无法区分权限、锁、Git 不可用或任务取消。

**修复**：只对 `git rev-parse` 的“not a git repository” stderr 做 notARepository 映射；`CancellationError`、`GitError.timedOut`、`.cancelled`、`.executableNotFound`、`.io` 原样抛出。给 `notARepository` 增加可选 `underlying`/`reason` 字段用于诊断。测试 fake git 分别返回 not-a-repo、timeout、cancel，断言错误类型不被错误映射。

#### P2-07 [生命周期] clone 失败/取消会留下半成品目录

**位置**：`Sources/GitKit/GitRepository.swift:87-114`、`CloneSheet`

**证据**：clone 直接写入 `destination`；`git clone` 非零退出、网络中断或 Task 取消后没有清理。用户重试同一路径会遇到“目录已存在且不为空”，需要手动删除；如果 destination 是用户已有空目录，直接删除又可能误伤。

**修复**：优先 clone 到同级临时目录（`.knot-clone-<uuid>`），成功后原子移动到 destination；失败/取消只删除临时目录。若必须直接 clone，记录 `destinationExistedBefore`，失败时只删除本次创建且内容仅为半成品的目录，不能删除用户已有目录。`CloneSheet` 取消时取消 Task 并清理。测试：模拟 clone 失败/取消，断言无半成品；已有空目录不被误删。

#### P2-08 [安全/可靠性] Keychain 更新先删后加，写入失败会丢失旧凭证

**位置**：`Sources/PlatformKit/KeychainStore.swift:35-55`

**证据**：`set` 先 `remove(account:)`，再 `SecItemAdd`；如果新值因权限、钥匙串锁定或参数错误写入失败，旧 Token 已经被删除。

**修复**：先 `SecItemUpdate`；只有 `errSecItemNotFound` 时才 `SecItemAdd`。需要删除重建时，先读取旧值，失败则回滚写入旧值。data-protection 与 legacy keychain 的 fallback 也要保持同样顺序。测试：注入 keychain 失败（或使用临时 service + 无效属性）断言旧值仍在；这是安全相关，建议优先于普通 P2。

#### P2-09 [功能/一致性] 全局作者身份依赖已打开仓库、不会预填，且两次写入非原子

**位置**：`Sources/Knot/Views/SettingsView.swift:250-275, 588-599`、`Sources/GitKit/GitRepository+Write.swift:196-201`

**证据**：

- `applyGlobalIdentity()` 先 `guard let repository = appModel.viewModel?.session.repository`，但写的是 `--global` 配置，理论上不需要打开仓库；没有仓库时设置页无法保存。
- `authorName/authorEmail` 只有 `@AppStorage`，打开设置时不会从 `git config --global user.name/email` 读取，用户看到空白；`useGlobalIdentity` 没有消费者。
- `setGlobalIdentity` 先写 name 再写 email；第二步失败会留下半套配置。

**修复**：新增不依赖 `GitRepository` 的 `GitGlobalConfigService`（只需要 `GitExecutor` + 工作目录），打开 Author 面板时读取全局配置并预填；保存前校验两项，写入失败时明确哪一项失败并尝试回滚/提示部分成功。`useGlobalIdentity` 要么实现为“使用全局身份”开关并参与 commit 环境，要么删除。测试：无仓库保存、预填、第二次写入失败。

#### P2-10 [路径边界] `fileURL` 只做词法前缀检查，symlink 可逃出仓库；根目录 `/` 会被错误拒绝

**位置**：`Sources/GitKit/GitRepository.swift:143-155`

**证据**：`candidate.standardizedFileURL` 只清理 `..`，不解析 symlink；仓库内 `link/child` 若 `link` 指向外部，仍能通过前缀检查。`root == "/"` 时 `root + "/"` 变成 `//`，所有子路径都被拒绝。

**修复**：对 root 和 candidate 的父目录做 `resolvingSymlinksInPath()` 后再比较；拒绝最终路径逃出真实根目录；单独处理 `root == "/"`（用 `hasPrefix("/")` 或 URL path components 比较）。注意 `removeItem` 对 symlink 本身只删链接，但通过 symlink 的子路径仍可能删除外部文件，必须在解析后校验。测试：仓库内 symlink 指向 `/tmp`、根目录 `/`、正常子路径。

#### P2-11 [正确性] hunk patch 的 `diff --git` / `---` / `+++` 路径没有 Git 引用/转义

**位置**：`Sources/GitKit/GitRepository+Write.swift:443-455`

**证据**：`lines.append("diff --git a/\(oldName) b/\(newName)")` 直接拼路径。文件名包含制表符、换行、双引号或以 `"` 开头时，补丁头会被破坏；`git apply` 可能解析失败或应用到错误文件。`DiffParser` 能 unquote Git 的 C 风格路径，但 builder 不会 re-quote。

**修复**：实现与 Git 一致的 `quoteGitPath`（必要时输出 C 风格 `"a/...\t..."`），或使用 `git apply --cached --src-prefix=a/ --dst-prefix=b/` 配合安全路径；至少对 `diff --git`、`---`、`+++` 三处统一转义。测试文件名含空格、tab、双引号、换行、Unicode；断言 `git apply --cached` 成功并作用到正确路径。

#### P2-12 [边界] diff/log 的路径参数没有 `--literal-pathspecs`

**位置**：`Sources/GitKit/GitRepository+Read.swift:230-262, 358-397`、`log` 的 path 参数

**证据**：`diffWorkingTree(path:)`、`diffStaged(path:)`、`diff(commit:path:)`、`log(path:)` 直接把 UI 文件路径拼到 `--` 后；文件名含 `*`、`?`、`[` 时会被 Git 当成 pathspec，匹配多个文件。stage/unstage/discard 已加 `--literal-pathspecs`，读取路径却没有，行为不一致。

**修复**：所有来自文件列表的 path 都加 `--literal-pathspecs`（放在子命令前），并为 `git show` 的 path 参数同样处理；测试文件名 `a[1].txt`、`*.swift`、`?`，断言只返回目标文件。

#### P2-13 [准确性] 分支详情的“切出点”仍可能把最旧 reflog 当成创建记录，远端候选上限会漏源

**位置**：`Sources/GitKit/BranchDetails.swift:279-297, 204-249, 417-533, 846-863`

**证据**：

- `creationEntry` 无条件取 `git reflog show` 的最旧保留项，并注释“creation entry is the oldest retained record”。reflog 过期后，最旧项可能只是某次 commit/checkout，不是 `branch: Created from ...`；详情会把错误节点显示为切出点。
- `resolveOrigin` 对 `HEAD~2` 等 revision expression 只识别为“非分支”，不会用其精确 OID；后续可能退回推断。
- `resolveRemoteOrigin` 只探测排序后的前 24 个远端分支；候选很多时真实源可能被截断。无候选时的 fallback 还可能把目标自己的 upstream 当作来源。
- `mergedBranchNames` 对 GitHub “from owner/feature” 返回 `owner/feature`，不一定映射到本地 `feature`。

**修复**：

1. `creationEntry` 只接受消息以 `branch: Created from` 开头的最旧记录；没有就返回 nil/unknown，让调用方走推断，而不是把任意 reflog 当创建记录。
2. 对 revision expression 调用 `git rev-parse --verify <expr>^{commit}`，使用解析出的 OID；显示时保留表达式或“未知来源”。
3. `resolveRemoteOrigin` 排除目标 upstream 自身；候选超过上限时宁可返回 unknown/带原因的“候选过多”，不要静默选一个可能错误的；上限做成常量并记录在结果中。
4. `mergedBranchNames` 对 `owner/feature` 做 leaf/本地分支归一化，优先匹配存在的本地分支。
5. 测试：reflog 只有 commit/checkout 记录、从 `HEAD~2` 创建、>24 个远端候选、GitHub PR 名称、upstream 自身。

#### P2-14 [UI 正确性] 二进制新增/删除文件在提交详情里显示为 M

**位置**：`Sources/Knot/Views/CommitDetailDrawer.swift:206-221`

**证据**：`isAdded/isDeleted` 只看第一个 hunk 的 `oldStart/oldCount` / `newStart/newCount`；二进制文件没有 hunk，新增/删除的二进制永远显示 `M`。

**修复**：使用 P1-01 新增的 `FileDiff.isNewFile/isDeletedFile`（或 `oldMode/newMode`）判断；无 hunk 的二进制文件也要正确显示 A/D。测试：提交新增 PNG、删除 ZIP，断言状态标签。

#### P2-15 [生命周期/竞态] `AppModel.activate` 在新 session 成功前就停掉旧 watcher，快速打开可能互相覆盖

**位置**：`Sources/Knot/State/AppModel.swift:115-153, 252-300`

**证据**：`activate` 先 `scheduledRefresh?.cancel()`、`periodicRefresh?.cancel()`、`watcher?.stop()`，再 `try await RepoSession(...)`。如果新 session 初始化失败，旧 `viewModel` 仍在显示，但监听和自动刷新已被拆掉。`openRepository` 没有 generation/取消 token，快速打开 A/B 时后完成者可能覆盖先完成者；`fetchOnOpenTask` 也没有在 activate 开始时取消，旧后台 fetch 可能继续。

**修复**：

- 先构造新 `RepoSession`/`RepoViewModel`，成功后再切换 `viewModel` 并停止旧资源；失败时保留旧仓库完整生命周期。
- 增加 `activationGeneration`（或 `Task` 取消 token），所有异步完成检查 generation；快速打开 A/B 只接受最后一次。
- `activate` 开始时取消旧的 `fetchOnOpenTask`，或在新 session 成功后再取消；避免旧 fetch 持有旧 model。
- `isWorking`/操作门禁覆盖 `openRepository`、`createRepository`、`clone`，防止并发激活。
- 测试：新 session 初始化失败后旧 watcher 仍在；连续打开两个仓库，最终状态对应第二次。

#### P2-16 [国际化体系] 全局文案仍有大量中文值未进入英文表，审计脚本存在系统性盲区

**位置**：`Sources/Knot`、`Sources/GitKit`、`Sources/RepoKit`、`scripts/check-localization.py`、两份 `Localizable.strings`

**实测数据（当前工作区）**：

- 英文表 281 个 key（279 unique，2 个重复）；中文表 448 个 key（434 unique，13 个重复）。
- 源码中“含中文的字符串值且不在英文表”的统计：`Sources/Knot` 29 个值/32 处、`Sources/GitKit` 63 个值/68 处、`Sources/RepoKit` 1 个值/1 处。该统计包含少量非 UI 文案和 `中文` 这类语言名称，但绝大多数是用户可见文案或错误说明。
- `scripts/check-localization.py` 输出 235 个 key，只匹配 `L10n.t("...")` 和 `Text/Button/...("...")` 的直接字面量；它不检查：
  - `Text(someString)`、`Button(someString)`、`ContentUnavailableView`；
  - `confirmationDialog(resetTitle)`、`.help(...)`、`.accessibilityLabel(...)`；
  - `TextField`、`ProgressView`、`Picker` 的标签；
  - `GitKit`/`RepoKit` 返回的错误文案；
  - 重复 key、冲突值、动态 key。
- 英文表重复键 `"新建分支"` 同时映射 `"New Branch"` 和 `"New branch"`；中文表有 13 个重复键。重复 key 的最终取值依赖解析顺序，容易在打包后变化。

**典型未翻译 UI 值**（节选）：

- `HistoryView.swift:106-125` 的 Reset 标题/说明、`:140/153` 空状态；
- `CommitDetailDrawer.swift:113/139` 的 `关闭提交详情`、`正在加载提交…`、`此提交没有可显示的文本修改`；
- `AppModel.swift:108-109,174,256` 的打开面板/裸仓库提示、`:25` 的 `未找到`；
- `RepoView.swift:571` 的 `开启/关闭`；
- `BranchTreeView.swift:455` 的 `分支操作`，以及 `:485/499/520` 的分支右键动作；
- `CloneSheet.swift:34/80/81` 的目录选择；
- `HistoryView` 的 `重置到此提交` 系列；
- `CommandPaletteView` 的英文 raw String 和错误快捷提示。

**典型未翻译核心错误**：`ResetMode.displayName`、`BranchInfo.displayName`、`GitError`、`GitRepository` 的路径/克隆错误、`BranchName` 校验、`StatusParser`/`LogParser` 解析错误、`RepoSession` 的刷新失败文案。GitKit 不应直接依赖 UI 的 `L10n`，但这些文案最终会进入 UI，必须通过错误码映射或 `LocalizedStringResource` 解决，而不是在中英表里各塞一份。

**修复说明**：

1. 扩展 `check-localization.py`：
   - 匹配 `Text`/`Button`/`Label`/`ContentUnavailableView`/`confirmationDialog`/`TextField`/`Picker`/`.help`/`.accessibilityLabel` 的字符串参数；
   - 识别 `String` 变量无法静态判断时，至少扫描源码中含中文的字面量并与英文表比对；
   - 检测重复 key、同 key 不同 value、空值、未使用 key；
   - 对 `L10n.tFormat` 的格式参数数量做 lint；
   - 失败时返回非零退出码，并纳入 CI。
2. 把所有用户可见 UI 文案改为 `L10n.t` / `LocalizedStringKey`；插值使用 `L10n.tFormat`，不要用 `LocalizedStringKey(identityMessage)` 包装已经本地化/动态的错误文本。
3. GitKit/RepoKit 改为结构化错误（错误码 + 参数），在 Knot 层统一映射到 L10n；`ResetMode.displayName`、`BranchInfo.displayName` 这类展示文案移到 UI 层或返回 key。
4. 清理重复 key，统一大小写；英文表 `"新建分支"` 只保留一个值。
5. 增加双语字符串测试：在中文/英文两套 locale 下遍历所有可见 pane、菜单、空状态、错误提示，断言不出现另一种语言（专有名词除外）。

#### P2-17 [需求一致性] 同步失败弹窗不会 2 秒自动关闭

**位置**：`Sources/Knot/State/RepoViewModel.swift:1212-1230`

**证据**：`completeSyncPanel` 调用 `scheduleSyncAutoDismiss()`；`failSyncPanel` 明确 `syncAutoDismissTask?.cancel()`，失败状态常驻。用户此前要求“拉取 和 推送等小弹窗也是 2 秒自动关闭 也可以手动关闭”，成功态满足，失败态不满足。

**修复**：按需求给失败态也启动 2 秒自动关闭，同时保留手动关闭和复制错误内容；如果产品决定“失败必须常驻”，应在需求/文案中明确例外，并提供“不再自动关闭”设置。实现上把自动关闭调度抽成 `scheduleSyncAutoDismiss(for: phase)`，成功/失败共用；测试注入时钟，断言 2 秒后关闭、手动关闭取消计时。

#### P2-18 [国际化/刷新] History 日期 formatter 是静态单例，切换语言后不立即更新

**位置**：`Sources/Knot/Views/HistoryView.swift:66`、`:742-770`

**证据**：`private static let dateFormatter = RelativeCommitDateFormatter()` 只初始化一次；formatter 初始化时读取 `L10n.current.locale`。运行时切换语言后，History 的 Today/Yesterday/日期仍使用旧 locale，直到重启。`CommitDetailDrawer` 的 `authorDate.formatted` 和部分数字格式化还使用系统 locale。

**修复**：按 `locale.identifier` 缓存 formatter（`[String: RelativeCommitDateFormatter]`），或在 `body` 中通过 `@Environment(\.locale)` 创建；所有日期/数字格式化显式传 `L10n.current.locale`。测试：不重启切换 en/zh，断言日期文案立即变化，且仍保持 24 小时制紧凑布局。

#### P2-19 [交互/动画] 分支详情在“秒回”时不会从紧凑高度展开

**位置**：`Sources/Knot/Views/BranchDetailPresenter.swift:97-162`

**证据**：`present()` 固定用 `compactHeight` 创建窗口；如果 `branchDetailState` 在 sheet 出现前已经加载完成，`present()` 末尾调用 `scheduleExpansionIfNeeded()`，但此时 `targetHeight` 仍是 nil，函数直接返回。之后没有新的 `objectWillChange`，sheet 就停在紧凑高度，详情内容被裁切。慢仓库会经历 loading→details，能触发 `resize`；本地小仓库/缓存命中更容易命中这个边界。

**修复**：`present()` 在创建窗口前根据当前 state 计算目标高度：

```swift
let initialHeight = state.details != nil ? contentHeight
    : (state.error != nil ? errorHeight : compactHeight)
resize(to: initialHeight)
```

或 `present()` 完成后主动调用一次 `sync()`。同时保留“先紧凑出现、再动画展开”的节奏：先设 `targetHeight`，再在 `presentedAt` 延迟后 `applyResize`。测试：fake 分支详情立即返回，断言最终窗口高度为 `contentHeight`；慢返回仍能看到进度条和展开动画。

#### P2-20 [菜单/命令面板] “New branch” 的快捷键提示与实际菜单不一致

**位置**：`Sources/Knot/Views/CommandPaletteView.swift:80`、`Sources/Knot/KnotApp.swift:162-164`、`SettingsView.swift:196`

**证据**：命令面板标注 `⌘B`，实际菜单/设置是 `⌥⌘B`。用户按提示操作会触发错误快捷键（或与系统/其他命令冲突）。

**修复**：统一为 `⌥⌘B`，并让命令面板从同一 shortcut 配置读取，避免三处硬编码；补一个快捷键一致性测试或静态 lint。

#### P2-21 [可访问性] 自定义复选框/分段控件/分支行缺少标签、状态和键盘入口

**位置**：`SettingsView.swift:743-763`、`RepoView.swift:575+`、`BranchTreeView.swift:407-425`、`HistoryView` 行点击

**证据**：

- `SettingsCheckbox` 是纯 `Button` + 图形，没有 `.accessibilityLabel` / `.accessibilityValue`；VoiceOver 只读到一个无名称按钮。
- `ViewModeSegment` 用 `onTapGesture`/自定义选中态，没有 `.accessibilityAddTraits(.isSelected)`。
- `BranchTreeView` 的分支行主要依赖 `.onTapGesture` 和右键菜单，键盘无法聚焦/触发；`History` 行也有类似问题。
- `ToolbarHintCard` 被 `.accessibilityHidden(true)`，自定义悬浮提示对 VoiceOver 不可用（按钮自身有 label 时影响较小）。

**修复**：自定义控件统一补 `accessibilityLabel`、`accessibilityValue`、`accessibilityAddTraits`；交互行改为 `Button` 或加 `.focusable()` + `.onKeyPress`；设置项用原生 `Toggle` 并自定义样式，保留原生语义。测试用 Accessibility Inspector 或 AX 树断言复选框有名称/选中状态。

---

### P3 — 优化建议（16 个）

#### P3-01 [死代码/产品完整性] 设置页仍保留大量未接线的死面板

`SettingsPane.visibleCases` 已隐藏 `.quickCommit/.ai/.icloud/.integrations/.license/.feedback`，但对应 `quickCommitPane`、`aiPane`、`icloudPane`、`integrationsPane`、`licensePane`、`feedbackPane` 仍存在：License 的 “Activate” 只是本地字符串，Feedback 的 “发送” 没有后端，Quick Commit/AI 的开关没有消费者。`stepPane` 也未使用。建议删除或移到明确的 feature flag/preview 区域，避免后续误接线；若保留，至少在代码注释和 UI 上标注 “preview only”。

#### P3-02 [设计令牌] 设置复选框仍使用旧蓝色

`SettingsView.swift:752` 使用 `Color(red: 0, green: 0.36, blue: 1)`（约 `#005CFF`），与已确认的 `KnotTheme.Colors.actionPrimary`（`#265BF6`）不一致；Welcome 图标渐变也有旧蓝。统一走 `actionPrimary`，避免设计令牌分叉。

#### P3-03 [进程边界] `GitExecutor` 的超时/取消判断存在竞态，且没有 process group / 输出上限

- 超时检查 `process.isRunning` 与 `markTimedOut()` 之间进程可能成功退出，导致成功命令被报告为超时；取消同理，`onCancel` 可能在进程已退出后把结果标成 cancelled。
- 只终止 Git 主进程，没有建立 process group；`ssh`、credential helper 等子进程可能继续持有 pipe，导致取消后等待不返回。
- `PipeReader` 的 `data` 无总量上限，超大 `git show`/`log` 可能占满内存。
- 默认读命令超时 300s，长 clone 3600s；建议按命令类型设置上限并对输出做截断/流式消费。
- 修复：用原子状态机（先 `finish` 再判断超时）、`setpgid`/`kill(-pid)`、输出硬上限、按命令类型传 `GitRunOptions.timeout`；补超时边界和取消清理测试。

#### P3-04 [解析正确性] annotated tag 使用 `%(objectname)`，装饰匹配不到 commit

`RefParser` 对 `refs/tags` 使用 `%(objectname)`；annotated tag 返回 tag object OID，而 `Commit.decorations` 按 commit OID 匹配，标签不会显示在 History 行内。改用 `%(*objectname)`（peeled）并在为空时回退 `%(objectname)`；`tagRefs` 同样处理。测试 lightweight/annotated tag 都能装饰到 commit。

#### P3-05 [视觉一致性] 提交图布局使用 8 色，渲染层只循环 3 色

`CommitGraphLayout.paletteCount = 8`，`HistoryView` 使用 `nimbleGraphPalette = Array(branchPalette.prefix(3))`；布局层认为相邻 lane 颜色不同，渲染层可能同色。把布局和渲染统一为同一 palette 数量，或把颜色身份改为 lane id，避免颜色碰撞。

#### P3-06 [文档准确性] `RepoSnapshot` 的 “point-in-time / atomically” 说法不成立

`RepoSnapshot` 是值类型，赋值是原子的，但 `loadSnapshot` 内部并发读取 status/refs/log/stashes，可能来自不同瞬间；README 也宣称“单写者、串行化”。建议改为 “best-effort coherent snapshot”，并说明并发读取和刷新代际；修复 P1-02 后再更新 README。

#### P3-07 [README 与工程状态不一致] 541 vs 528、“单写者”未实现

`README.md:91` 写 541 项自检，实际 528；`:124` 宣称每个仓库一个 `RepoSession` actor 串行化命令，但 actor 可重入，当前不成立。同步更新数字、并发模型说明、预览图片路径和版本信息；不要把未实现的能力写成已完成。

#### P3-08 [复杂度/耦合] 大文件和长方法集中，职责边界不清

- `RepoViewModel.swift` 1,294 行：状态、Git 操作、历史、同步、分支详情、选择、弹窗状态全在一个类型。
- `SettingsView.swift` 1,246 行：12 个 pane + 自定义控件 + 隐藏功能。
- `BranchDetails.swift` 989 行：reflog 推断、merge 检测、远端探测、缓存混在一起。
- `GitRepository+Write.swift` 478 行：staging、branch、sync、identity、reset、patch builder。
- `GitKit` 模型直接带 UI 文案（`ResetMode.displayName`、`BranchInfo.displayName`），造成 GitKit 对展示层的耦合。

建议按“状态/同步/分支/历史”“外观/行为/作者/诊断”“origin/merge/remote”拆分；把展示文案上移到 Knot；至少为每个新拆分的类型补职责注释和测试。

#### P3-09 [工具链] 仍使用 Swift 5 语言模式

`Package.swift` 工具链 6.x，但 `swiftLanguageModes: [.v5]`；并发检查不严格，解释了多处 `@unchecked Sendable`。建议先对 GitKit/RepoKit 开启 targeted strict concurrency，再逐步升级；至少让新增代码使用 `@MainActor`/`Sendable` 明确的边界。

#### P3-10 [质量门禁] CI 只 build/test/app，没有格式/本地化/UI 门禁

CI 没有 SwiftLint/SwiftFormat、localization 严格 lint、UI/AX 测试；本机也未安装 `swiftlint`/`swiftformat`。Actions 使用 tag 而非 SHA，未设置最小 `permissions` 和 `timeout-minutes`；仓库还提交了 `.github/.DS_Store`。建议补齐门禁并把 localization 脚本接入 CI。

#### P3-11 [注释] public API 注释覆盖不足，且部分注释已失真

机械统计约 317 个 public 声明中仅 116 个紧邻 `///`；例如 `GitExecutableLocator.Version` 的存储属性、`RepoSnapshot.CommitGraphRow` 的多个字段、`KeychainStore` 的属性没有紧邻文档。更严重的是注释与实现不一致：`RepoSession` 声称串行化/原子发布、`RepoSnapshot` 声称 point-in-time、`CommitGraphRow` 声称 bottomLanes 等于下一行 topLanes（当前幽灵车道会破坏）。建议补公共 API 的参数/返回值/错误/线程语义，并把失真注释列为阻塞项同步修正。

#### P3-12 [设置完整性] “Reset to defaults” 只清 `settings.*`，没有清 Keychain/最近仓库

`resetAllSettings()` 只遍历 `settings.` 前缀的 UserDefaults；Keychain 中的 AI key、`knot.recentRepositories`、其他非 settings 状态不会清空，和“恢复默认设置”的语义不一致。明确哪些状态属于“设置”，哪些属于“用户数据”；至少提供“恢复设置”和“清除所有本地数据”两个独立动作，并给出确认。

#### P3-13 [最近仓库] `remove` 只比较精确路径，历史别名可能删不掉

`RecentRepositoriesStore.remove` 用 `normalizedPath(url)` 与存储字符串精确比较；`load`/`deduplicated` 会解析 symlink，但 `remove` 不会把已有条目重新规范化，历史别名可能残留。修复：删除时对每条存储路径做同样规范化后比较，并持久化清理结果；测试 symlink/`/var` 别名。

#### P3-14 [错误展示] `DeleteBranchSheet`/`CloneSheet` 可能显示旧错误或不在 sheet 内展示错误

`DeleteBranchSheet` 直接显示 `model.errorMessage`，可能带入其他操作的旧错误；`CloneSheet` 失败时错误只在主界面，sheet 内没有内联错误，用户可能不知道失败原因。为每个 sheet 维护独立的 `error` 状态，操作开始时清空，失败时显示在 sheet 内并提供重试/复制。

#### P3-15 [窗口行为] `applicationShouldHandleReopen` 可能优先激活 Settings 窗口

`AppDelegate` 选择 `NSApp.mainWindow ??` 第一个可见可成为 main 的非 panel 窗口；当 Settings 是 key/main 时，点击 Dock 图标可能只把设置窗提到前面，而不是仓库主窗。优先按 `NSWindow` 的 identifier/标题识别仓库窗口，或记录主窗口引用；测试关闭主窗/打开设置后 reopen。

#### P3-16 [配置一致性] `CFBundleDevelopmentRegion` 使用 `zh_CN`，与实际 lproj `zh-Hans` 不一致

`Resources/Info.plist` 写 `zh_CN`，`CFBundleLocalizations` 是 `en`/`zh-Hans`。这可能依赖 legacy 映射，系统菜单/原生面板的回退语言不稳定。建议统一为 `zh-Hans`（或 `en`，取决于默认），并用 Finder/系统菜单/NSAlert 验证。

---

### P4 — 代码整洁（9 个）

#### P4-01 [重复] `KnotCommands` 多处重复 `.disabled(!hasRepo)`

同一命令组里对多个 Button 重复相同修饰符；可提取 `disabled(!hasRepo)` 到组容器或辅助 modifier，减少遗漏和不一致。

#### P4-02 [强制解包] `commitCount` 使用 `revision!`

`GitRepository+Read.swift:168`：

```swift
let target = (revision?.isEmpty == false) ? revision! : "--all"
```

已有空值判断，但可改为 `revision.flatMap { $0.isEmpty ? nil : $0 } ?? "--all"`，消除强制解包。

#### P4-03 [死状态] `amendLastCommit` 没有 UI 入口

`RepoViewModel.amendLastCommit` 只在 commit/初始化中读写，当前没有视图绑定；要么补“Amend last commit”开关，要么删除，避免状态看似可用实际不可达。

#### P4-04 [死枚举] `OperationState.applying` 从未被 `operationState()` 返回

检查 `operationState()` 的分支，`.applying` 不可达；如果只是占位，删除或补对应 Git 状态检测（如 `REBASE_HEAD`/`MERGE_HEAD` 之外的操作）。

#### P4-05 [Tooltip] `WelcomeView.toggleSegment` 两个按钮共用错误的 `.help` 文案

两个按钮共用 `.help(isList ? "List" : "Grid")`，未选中按钮的 tooltip 可能显示当前模式而不是它自己的动作。改为每个按钮传自己的 title/detail。

#### P4-06 [菜单语义] 本地“删除分支”菜单项没有 `role: .destructive`

`BranchTreeView.swift:520` 的 `Button("删除分支")` 没有 destructive role，与红色删除按钮/远端删除菜单不一致；补 `role: .destructive`，并统一 L10n。

#### P4-07 [可访问性] `ToolbarHintCard` 整体 `accessibilityHidden(true)`

自定义悬浮卡片对 VoiceOver 不可见；如果按钮本身已有 `accessibilityLabel`，可以接受，但应确保每个工具栏按钮都有 label + hint，而不是只依赖视觉 tooltip。补 AX 审计。

#### P4-08 [调试输出] `BranchDetailPresenter` 的 `print` 未统一 logger

DEBUG 下的 `[sheet-capture]` 使用 `print`；应改用 `KnotLog.app.debug` 或删除，避免发布/测试日志噪音和隐式 stdout 依赖。

#### P4-09 [工程整洁] 构建参数和仓库杂物

`make build` 仍使用已弃用的 `--build-system native`；SwiftPM 每次警告。不要直接删除，先验证默认构建系统（此前记录过 `Unknown property list` 风险），再迁移。仓库还包含 `.github/.DS_Store`、未跟踪预览图；补 `.gitignore` 或清理，不要误删 `knot-icon.png` 正式资源。

---

## 四、专项审计

### 4.1 国际化审计

| 项目 | 结果 |
|---|---|
| 英文表 key | 281（279 unique，2 重复） |
| 中文表 key | 448（434 unique，13 重复） |
| `check-localization.py` 检查 | 235 key，退出码 0 |
| 源码含中文但不在英文表 | Knot 29 值/32 处；GitKit 63 值/68 处；RepoKit 1 值/1 处 |
| 英文重复键冲突 | `"新建分支"` → `"New Branch"` / `"New branch"` |
| 主要盲区 | `Text(String)`、`ContentUnavailableView`、`confirmationDialog`、`.help`、`.accessibilityLabel`、`TextField/Picker` 标签、GitKit 错误、动态 key |

**结论**：现有 `0 missing` 不能证明国际化完整；它只覆盖脚本认识的直接字面量。必须同时修 UI 硬编码、GitKit 错误文案和审计脚本，否则英文界面仍会出现中文。

### 4.2 设置完整性审计

| 设置/面板 | 状态 | 说明 |
|---|---|---|
| 语言 | 有 bug | English 绑定 `systemDefault`，中文系统无法切英文（P1-03） |
| 工具栏提示延迟 | 已接线 | 默认 2000ms，Settings 可调，ToolbarHint 读取 |
| 复制/同步 2 秒提示 | 部分 | 复制成功、同步成功自动关闭；同步失败常驻（P2-17） |
| 历史页大小/当前分支 | 部分 | UI 有接线，但失败不回滚、无 generation（P2-01） |
| 作者身份 | 不完整 | 依赖已打开仓库、不预填、非原子（P2-09）；`useGlobalIdentity` 无消费者 |
| 重置设置 | 不完整 | 不清 Keychain/最近仓库（P3-12） |
| Quick Commit/AI/iCloud/Integrations/License/Feedback | 隐藏死面板 | 有假激活/假发送/无后端开关（P3-01） |
| 复选框/分段控件 | 可访问性不足 | 自定义 Button 无 label/value（P2-21） |

### 4.3 菜单完整性审计

| 菜单项 | 状态 | 说明 |
|---|---|---|
| Open/Open recent/Clone | 基本可用 | 文案未绑定应用内 locale（P1-07） |
| Copy Branch Name | 功能缺陷 | 只提示不写剪贴板（P1-06） |
| New branch | 快捷键不一致 | 命令面板 `⌘B`，菜单/设置 `⌥⌘B`（P2-20） |
| Filter History to this branch | 基本可用 | 未处理 detached HEAD 的菜单态；i18n 缺失 |
| Discard All Changes | 文案/行为不一致 | 只丢弃 unstaged，英文原生 Alert（P2-04/P1-07） |
| Delete branch（本地右键） | 语义不足 | 无 destructive role（P4-06） |
| 菜单整体 | 国际化不完整 | Commands 无 locale 环境，raw `Button("...")`（P1-07） |

### 4.4 注释、规范与复杂度

- `RepoViewModel` 的职责过多，`SettingsView` 的 pane 与控件耦合，`BranchDetails` 的推断/探测/展示混杂；不满足“高内聚低耦合”。
- `GitKit` 的错误和展示文案混入 `ResetMode.displayName`、`BranchInfo.displayName`，导致核心层依赖 UI 语言。
- 公共 API 文档覆盖不足，且 `RepoSession`/`RepoSnapshot`/`CommitGraphRow` 的注释有失真；注释不能替代测试，但至少要与实现一致。
- 长方法集中在 `merge`（约 110 行）、`loadSnapshot`、`branchDetails`、`SettingsView` 各 pane；建议每个方法 <50 行、单文件 <2,000 行作为维护阈值。

### 4.5 并发/异常/边界矩阵

| 场景 | 当前行为 | 风险 |
|---|---|---|
| 两个写操作同时触发 | actor 可重入 + `isBusy` 非锁 | index.lock、状态覆盖（P1-02） |
| merge 成功、refresh 失败 | 抛刷新错误，UI 回滚 | 误报失败/重复 merge（P1-04） |
| `ls-files` 失败 | 返回空 stdout，全部当 untracked | 删除已跟踪文件（P0-01） |
| 目录路径 discard | 精确匹配失败，整体 removeItem | 删除 tracked 子文件（P0-01） |
| 新增/删除 hunk | 无语义头 | `git apply --cached` 失败（P1-01） |
| 快速切仓库 | 旧 watcher 先停，新 session 失败 | 旧仓库失去监听（P2-15） |
| 历史筛选/分页并发 | 无 generation，先改 UI 状态 | 旧结果覆盖新状态（P2-01） |
| 分支详情秒回 | `targetHeight` nil | 紧凑高度不展开（P2-19） |
| annotated tag | 用 tag object OID | History 无标签装饰（P3-04） |
| 特殊文件名 diff | 无 literal pathspec | 匹配多个文件（P2-12） |

### 4.6 测试与工程化

现有 528 项自检覆盖解析、读写命令、会话、图布局、分支详情、脱敏和 prompt，是很好的基线；但仍缺少本报告列出的失败路径。`swiftlint`/`swiftformat` 未安装，CI 没有本地化严格门禁；README 的自检数字和并发模型已经过期。建议把“失败路径测试”作为 P0/P1 修复的验收条件，而不是修完再补。

---

## 五、修复路线图

### 第 1 批（立即，阻断发布）

1. P0-01：`discard` 全路径安全重写，先补失败/目录测试。
2. P1-01：`FileDiff` 增加新增/删除语义，hunk patch 三态测试。
3. P1-02：RepoSession 异步串行门 + ViewModel 操作门禁。
4. P1-03：语言按钮绑定修正，补双语测试。
5. P1-04：merge 结果/刷新错误分离，去掉错误遮蔽。
6. P1-05：远端默认分支统一保护，修 fastForward remote。
7. P1-06/P1-07：复制写剪贴板、Commands/NSAlert 国际化。
8. P1-08：提交图收敛 lane 清理 + 端口测试。

### 第 2 批（发布前，1–2 个迭代）

- P2-01～P2-05：历史状态、选择清理、失败保留、All 语义、标签装饰。
- P2-06～P2-10：open 错误、clone 清理、Keychain、全局身份、symlink。
- P2-11～P2-15：patch 路径、literal pathspec、分支详情、二进制状态、AppModel 生命周期。
- P2-16～P2-21：国际化体系、同步失败自动关闭、日期 formatter、秒回高度、快捷键、可访问性。

### 第 3 批（P3/P4，工程化）

- 删除/隔离死设置面板，统一设计令牌，补 GitExecutor 进程组/输出上限，修 annotated tag、调色板、README、注释、CI、Swift 6 检查。
- 清理 P4 的重复修饰符、强制解包、死状态、tooltip、删除 role、调试输出和 `.DS_Store`。

---

## 六、回归测试清单

| 编号 | 场景 | 期望 |
|---|---|---|
| R-01 | `ls-files` 退出码 1 + 已跟踪文件 | 不删除任何文件，显示错误 |
| R-02 | 目录/混合 tracked-untracked 丢弃 | 只处理正确子项，不递归删除 tracked |
| R-03 | 新增/删除/重命名 hunk stage/unstage | `git apply --cached` 成功，index 正确 |
| R-04 | 并发 stage/commit/merge | 串行执行，无 index.lock，`isBusy` 正确 |
| R-05 | 中文系统切 English | 存储 `en`，UI/菜单/日期立即英文 |
| R-06 | merge 成功 + refresh 失败 | 保留 merge 结果，不误报失败/不回滚 |
| R-07 | 远端 HEAD=develop / 无 HEAD | 默认分支受保护，UI 与 GitKit 一致 |
| R-08 | 菜单 Copy Branch Name | 剪贴板内容等于分支名，提示 2 秒关闭 |
| R-09 | 合并历史多 lane 汇聚 | 无幽灵车道，bottom port 颜色/数量正确 |
| R-10 | 历史筛选/页大小连续切换 | 只接受最后一次结果，失败回滚 |
| R-11 | 文件操作失败 | 选择/diff 上下文保留 |
| R-12 | 标签“加载全部” | 当前页 decorations 立即更新，annotated tag 可见 |
| R-13 | clone 失败/取消 | 无半成品目录，已有空目录不误删 |
| R-14 | Keychain 更新失败 | 旧凭证仍可读取 |
| R-15 | 无仓库保存全局身份 | 可保存，字段预填，错误可解释 |
| R-16 | 特殊文件名 diff/log/patch | 只作用于目标文件，patch 可 apply |
| R-17 | 分支详情秒回/慢回 | 秒回最终展开，慢回进度条+动画 |
| R-18 | 英文界面遍历设置/菜单/空状态 | 不出现中文（专有名词除外） |
| R-19 | 同步失败弹窗 | 2 秒自动关闭且可手动关闭（按最终产品口径） |
| R-20 | 设置复选框/分段控件 VoiceOver | 有名称、状态、可键盘操作 |

---

## 七、附录

### 7.1 关键验证命令

```bash
cd /Library/WorkSpace/Projects/Knot

# 构建 / 自检 / 国际化
make build
make test
python3 scripts/check-localization.py

# 当前统计
wc -l Sources/Knot/State/RepoViewModel.swift \
      Sources/Knot/Views/SettingsView.swift \
      Sources/GitKit/BranchDetails.swift \
      Sources/Knot/Views/HistoryView.swift

# 新增文件 patch 语义最小复现
# 在临时仓库中创建 new.txt，git add，取 git diff --cached -- new.txt，
# 去掉 "new file mode" 并把 "--- /dev/null" 改成 "--- a/new.txt"，
# 再 git apply --cached，预期报 "does not exist in index"。
```

### 7.2 与上一轮文档的关系

- `md/客户端-Knot-全局代码评审文档.md`：上一轮 70 项评审，已交付。
- `md/客户端-Knot-修复方案核对.md`：上一轮修复方案核对，已交付。
- 本文是**二次评审**，不是上一轮的重复：编号重新从 P0-01 开始，重点记录当前工作区仍存在/新发现的问题；已修复项在“结论摘要”中单独列出，避免把历史问题当新问题。
- 当前工作区仍未提交；本文不包含任何代码修改。修复时应先建分支/提交基线，再按第 1 批顺序推进，避免把 P0/P1 和 P3 重构混在一个提交里。

### 7.3 剩余不确定性

- 未启动 App 做完整 UI 冒烟；`BranchDetailPresenter` 秒回高度、菜单语言、同步失败关闭时间均以静态逻辑推断，修复后需用截图/时钟测试确认。
- `RepoSession` 的并发问题在真实 Git 上难以稳定复现，建议用可注入的 fake repository 做确定性测试，而不是依赖压力测试。
- `CFBundleDevelopmentRegion` 的实际回退行为依赖 macOS 版本；修复时应以 Finder/系统菜单/NSAlert 的实际语言为准。
- `swiftlint`/`swiftformat` 未安装，格式/规则问题未做工具级验证；本文的“规范”结论以静态阅读和项目现有 `.swiftlint.yml`/`.swiftformat` 为准。