# 客户端 Knot 修复方案核对与修订

> 核对对象：《客户端-Knot-全局代码评审文档》中的 **70 个问题**（P0 2、P1 15、P2 30、P3 16、P4 7）。
>
> 核对方式：以当前工作区代码为准，逐项对照原报告的修复说明；对关键方案做最小实验验证（SIGPIPE、`git clone --`、`git remote add --`、`git for-each-ref --count=0`、`git check-ref-format`、无 `--build-system native` 构建）。**本轮不修改业务代码**。
>
> 结论：原报告的问题定位总体成立，但修复方案不能直接照单执行。**25 项可执行，36 项需补充条件或改写，6 项不可执行/属于非正向修复，3 项应降级为误报或产品决策**。其中 P1-02、P1-04、P1-03、P1-10、P1-11、P2-01、P2-16、P2-23、P4-05 必须先改方案，否则会出现“改了但没修好”或引入新回归。

---

## 一、核对结论

### 1.1 判定口径

| 判定 | 含义 |
|---|---|
| ✅ 可执行 | 按原方案可以落地；只需注意实现细节和测试。 |
| 🟡 需修正 | 方向成立，但原方案缺少关键 API、状态条件、边界处理或验证步骤；按本文修正后再做。 |
| ❌ 不可执行/非正向 | 原方案调用不存在的 API、会构建失败、会引入死锁/崩溃，或只修表象未解决根因。 |
| ⚪ 误报/产品决策 | 当前代码不支持原报告描述，或属于“Nimble 视觉还原 vs 国际化”这类产品取舍，不应作为纯代码 bug 处理。 |

### 1.2 数量汇总

| 等级 | 总数 | ✅ 可执行 | 🟡 需修正 | ❌ 不可执行/非正向 | ⚪ 误报/产品决策 |
|---|---:|---:|---:|---:|---:|
| P0 | 2 | 2 | 0 | 0 | 0 |
| P1 | 15 | 3 | 9 | 3 | 0 |
| P2 | 30 | 4 | 23 | 2 | 1 |
| P3 | 16 | 10 | 4 | 0 | 2 |
| P4 | 7 | 6 | 0 | 1 | 0 |
| **合计** | **70** | **25** | **36** | **6** | **3** |

### 1.3 六个不能按原方案执行的点

1. **P1-02**：只把 `FileHandle.write(input)` 改成 `try write(contentsOf:)` **不能避免 SIGPIPE 崩溃**。必须先对管道写端设置 `F_SETNOSIGPIPE`（或忽略 SIGPIPE），再使用可抛错写入并捕获 `EPIPE`。
2. **P1-04**：`SecretRedactor` 没有 `redact(arguments:)` / `redact(message:)`；而且 `GitKit` 不依赖 `PlatformKit`，`GitError` 里直接调用 `SecretRedactor` 会形成反向依赖，按原方案无法编译。
3. **P1-03**：`passRetained(self)` + `queue.sync {}` 的组合有保留环和“在回调队列上同步自己”的死锁边界；必须用弱引用 box + queue-specific 判断。
4. **P1-10**：“`commit()` 返回 Bool，失败不 push”会把“commit 成功但 refresh 失败”误判成 commit 失败。需要把 commit 命令结果和刷新结果拆开。
5. **P1-11**：“merge 失败就切回原分支”在冲突状态下会被 Git 拒绝；而且“merge 成功但切回失败”不能反过来报 merge 失败。
6. **P2-16**：“复选框/选中态/胶囊全部引用 `actionPrimary`”会破坏分支胶囊的按分支配色，也与用户此前明确要求的蓝/红胶囊冲突。只能统一**按钮**和**交互控件**，不能统一所有语义色。

### 1.4 三个应降级或删除的点

- **P2-19（历史日期强制 `en_US`）**：代码注释明确说是为了还原 Nimble 参考窗口；这是产品取舍，不是纯 bug。若确定要跟随 App 语言，再做本地化。
- **P3-03（公开 patch API 不带 mode header）**：`HunkPatchBuilder.patch(file:hunk:)` 当前已经接收 `FileDiff`；“公开 API 也要求 FileDiff”不是待修项。真正的问题是 mode 硬编码和无末尾换行，已并入 P2-01。
- **P3-13（RecentRepositoriesStore 无文件锁）**：当前 `AppModel` 是 `@MainActor`，`RecentRepositoriesStore` 只在主线程调用；`UserDefaults` 本身线程安全，应用也是单实例。用 `NSFileCoordinator` 替换 `UserDefaults` 属于过度设计，不应执行。真正要修的是 P2-22 的路径归一化。

---

## 二、高风险方案逐项修订

### 2.1 P1-02：stdin 写入必须同时处理 SIGPIPE 和 EPIPE

**原方案**：改用 `try write(contentsOf:)`，用 `do/catch` 捕获 Swift 错误。

**核对结果**：不成立，属于典型的非正向修复。

- 默认 SIGPIPE 行为下，向已关闭读端的 `Pipe` 写入，进程会直接以 `SIGPIPE` 退出（实测 exit 141），Swift 的 `do/catch` 根本来不及执行。
- 先 `signal(SIGPIPE, SIG_IGN)`，再用 `try write(contentsOf:)`，会抛 `NSCocoaErrorDomain Code=512`，底层 `EPIPE`，进程存活。
- 即使忽略 SIGPIPE，继续使用非抛出的 `write(_:)`，仍会抛 `NSFileHandleOperationException`，进程 abort（实测 exit 134）。
- 在 macOS 上对管道写端设置 `F_SETNOSIGPIPE` 可行；实测 `fcntl(fd, F_SETNOSIGPIPE, 1)` 返回 0，随后 `try write(contentsOf:)` 捕获到 `EPIPE`，进程正常退出。

**修正方案**：

```swift
let handle = stdinPipe.fileHandleForWriting
// macOS: 只对这条管道关闭 SIGPIPE，避免影响整个进程。
_ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)

DispatchQueue.global(qos: .utility).async {
    defer { try? handle.close() }
    do {
        try handle.write(contentsOf: input)
    } catch {
        // 子进程提前退出时 EPIPE 是预期结果；让 terminationHandler
        // 根据 exit code/stderr 决定最终错误，不要在这里覆盖主流程。
    }
}
```

补充要求：

- 如果 `F_SETNOSIGPIPE` 返回非 0，再在应用启动时 `signal(SIGPIPE, SIG_IGN)` 作为兜底；不要只做其中一项。
- 写入线程被阻塞时，取消/超时路径必须 `terminate()` 子进程；读端关闭后写入会以 `EPIPE` 解除阻塞。
- 新增自检：假 git 立即退出 + 10 MB stdin，连续 20 次不崩溃；hook 返回 1 时也不崩溃。

### 2.2 P1-04：脱敏不能直接塞进 `GitError`

**原方案**：在 `GitError.errorDescription` 中调用 `SecretRedactor.redact(arguments:)` 和 `redact(message:)`；`AppModel.describe` 和所有错误赋值统一走 `presentableError`。

**核对结果**：API 和模块依赖都不成立。

- `SecretRedactor` 当前只有 `redact(_ text: String)` 和 `containsSecrets(_:)`，没有 `redact(arguments:)` / `redact(message:)`。
- `Package.swift` 中 `GitKit` 是底层 target，不依赖 `PlatformKit`；`PlatformKit` 反过来依赖 `GitKit`。在 `GitError` 里 `import PlatformKit` 会形成循环依赖，编译失败。
- `RepoViewModel` 里还有多处直接 `errorMessage = error.localizedDescription`，只改 `GitError` 不足以覆盖所有 UI 出口。

**修正方案（二选一）**：

**方案 A（推荐，改动小）**：

1. `GitError.errorDescription` 不再拼接完整参数，只展示子命令和退出码，例如 `git <subcommand> 失败（退出码 X）`；完整 arguments 只保留在 `GitError` 的关联值里供 debug 使用。
2. 在 `RepoViewModel` / `AppModel` 增加统一的 `presentableError(_:)`，使用 `PlatformKit.SecretRedactor.redact(...)` 处理 `errorDescription`，并替换所有直接写 `localizedDescription` 的位置。
3. 给 `SecretRedactor` 增加 URL userinfo 规则：`https://user:token@host`、`https://token@host` 统一替换为 `https://***@host`；同时保留现有 token/PEM/.env 规则。

**方案 B（彻底，改动大）**：

1. 把 `SecretRedactor` 移到 `GitKit`，或新建更底层的 `CoreKit`，让 `GitKit` 和 `PlatformKit` 都能依赖它。
2. `PlatformKit` 用 `public typealias SecretRedactor = GitKit.SecretRedactor` 保持现有调用方兼容。
3. `GitError` 统一调用 `SecretRedactor.redact(arguments.joined(separator: " "))`，并补充测试。

无论选哪个，都要新增测试：`https://user:token@host/repo.git` 失败时，弹窗、日志、截图里只能出现 `https://***@host/repo.git`。

### 2.3 P1-03：FSEvents 生命周期不能用 `passRetained(self)` + `queue.sync`

**原方案**：`passRetained(self)`，在 release 回调或 `stop()` 中 `release()`；`stop()` 用 `queue.sync {}` 排空回调队列。

**核对结果**：有两个边界不成立。

- `passRetained(self)` 会让 stream 强持有 watcher，而 watcher 又持有 stream；如果只依赖 `deinit` 调 `stop()`，这个保留环会让 `deinit` 永远不触发。
- `stop()` 可能从主线程、`deinit`，甚至 FSEvents 回调队列调用；在回调队列上 `queue.sync {}` 会同步等待自己，直接死锁。

**修正方案**：

```swift
private final class ContextBox {
    weak var watcher: RepoWatcher?
}

// start()
let box = ContextBox()
box.watcher = self
var context = FSEventStreamContext(
    version: 0,
    info: Unmanaged.passRetained(box).toOpaque(),
    retain: nil,
    release: { info in
        guard let info else { return }
        Unmanaged<ContextBox>.fromOpaque(info).release()
    },
    copyDescription: nil
)

// callback
let box = Unmanaged<ContextBox>.fromOpaque(info).takeUnretainedValue()
box.watcher?.scheduleNotification()

// init()
queue.setSpecific(key: queueKey, value: 1)

// stop()
if DispatchQueue.getSpecific(key: queueKey) != nil {
    // 已在回调队列：直接 stop/invalidate/release，或 async 到队列尾部；
    // 不能再 queue.sync。
    stopStream(stream)
} else {
    queue.sync { stopStream(stream) }
}
```

补充要求：

- `ContextBox` 只弱引用 watcher；stream 释放时 release 回调释放 box，不形成环。
- `deinit` 可以保留 `stop()` 兜底，但资源清理不能只依赖 `deinit`。
- `FSEventStreamStop/Invalidate/Release` 统一放到 `stopStream`，并保证只执行一次。
- 压力测试：反复开关仓库 500 次并制造文件变更，ASan 下无 UAF；从回调里触发 `stop` 不死锁。

### 2.4 P1-10：commit 成功但 refresh 失败，不能被当成 commit 失败

**原方案**：`commit() async -> Bool`，失败返回 false，`commitAndPush` 只有 true 才 push。

**核对结果**：会误判。`RepoSession.commit(message:amend:)` 的实现是：

```swift
try await repository.commit(message: message, amend: amend)
return try await refresh()
```

如果 `git commit` 已经成功，但随后的 `refresh()`（status/log/refs）失败，原方案会让 `commit()` 返回 false，`commitAndPush` 不 push；用户看到“commit 失败”，实际本地已经多了一个提交，下一次再点 commit 还可能产生空提交/重复操作。

**修正方案**：

1. 让 `RepoSession.commit` 返回结构化结果，例如：

```swift
struct CommitOutcome {
    let committed: Bool          // git commit 命令是否成功
    let oid: String?
    let snapshot: RepoSnapshot?  // 刷新成功时的快照
    let refreshError: Error?     // 刷新失败只作为警告
}
```

2. `RepoViewModel.commit` 返回同一个 outcome；`commitAndPush` 只检查 `committed`，不检查 `refreshError`。
3. commit 命令失败：不 push，展示 commit 错误。
4. commit 命令成功、refresh 失败：允许 push；先展示“提交已创建，但界面刷新失败”的警告，push 成功后用 push 的 refresh 结果修正快照。
5. 不要用“commitMessage 是否清空”判断成功；以 Git 命令退出码为准。

### 2.5 P1-11：merge 失败回滚要区分“冲突”和“普通失败”

**原方案**：记录原分支，merge 失败时如果没有冲突且 `stayOnCurrentBranch`，切回原分支。

**核对结果**：方向对，但条件不完整：

- 冲突时 `session.merge` 会先 `refresh` 再 throw，留下 `MERGE_HEAD` 和 unmerged entries；此时 `git switch` 会被拒绝。
- merge 成功但切回原分支失败时，原方案在 `catch` 里统一处理，会把“merge 已成功”误报成“merge 失败”。
- `originalCurrent` 可能是 `nil`（detached HEAD），不能强行切回。

**修正方案**：

1. 把 merge 和切回拆成两个阶段，记录 `mergeCompleted`。
2. merge 抛错后：
   - 若 `session.snapshot.operation == .merging` 或 `snapshot.status.conflicts` 非空：保持 target，提示“合并冲突，请解决或 abort”，不要切回。
   - 否则若 `stayOnCurrentBranch` 且 `originalCurrent != nil`：尝试切回；切回失败时把两个错误合并展示。
3. merge 成功后，再单独尝试切回；切回失败只作为警告，`merge()` 仍返回成功。
4. 自检覆盖：target 不存在（普通失败）必须回原分支；冲突失败必须留 target；切回失败不能把 merge 标成失败。

### 2.6 P2-01：patch 元数据要改模型、解析器和 builder 三处

**原方案**：让 builder 接收 `FileDiff` 的 old/new mode、`hasNoNewlineAtEOF` 元数据；路径用 git 的 C 风格引号；补测试。

**核对结果**：方向对，但原报告低估了改动范围，而且有一处描述不准确：

- `HunkPatchBuilder.patch(file:hunk:)` **已经**接收 `FileDiff`；“公开 API 也要求 FileDiff”不是待修项。
- `FileDiff` 当前只有 `oldPath/newPath/kind/hunks`，没有 mode、没有 no-newline 字段。
- `DiffParser` 明确 `if line.hasPrefix("\\") { continue }`，把 `\ No newline at end of file` 丢掉了；要保留它，必须在解析阶段记录到具体的 `DiffLine` 上。
- mode 不是文件级一个值：普通修改可能 `old mode 100644` + `new mode 100755`；新建/删除也需要分别记录。

**修正方案**：

1. 扩展模型：

```swift
public struct FileDiff {
    public let oldMode: String?
    public let newMode: String?
    // ...
}

public struct DiffLine {
    /// git diff 的 "\ No newline at end of file" 紧跟在这一行后面。
    public let hasNoNewlineAtEOF: Bool
}
```

2. `DiffParser`：
   - 解析 `old mode` / `new mode` / `new file mode` / `deleted file mode`。
   - 遇到 `\ No newline at end of file` 时，标记 hunk 中最后一条已消费的 `DiffLine`，不要丢弃。
   - 保持现有 `-c core.quotePath=false`，但 builder 仍要按 git 规则给含空格/制表符的路径加引号。
3. `HunkPatchBuilder`：
   - `diff --git`、`---`、`+++` 使用引用后的路径。
   - mode header 使用真实 mode，不再硬编码 `100644`。
   - 在对应行后输出 `\ No newline at end of file`。
4. 公开 API 不要直接改变现有 `patch(file:hunk:)` 的输出契约；新增 `patchForApply(file:hunk:)` 或在现有 API 增加 `includeModeHeaders` 参数，避免破坏已有测试/调用方。
5. 测试覆盖：新建、删除、重命名、可执行位、无末尾换行、路径含空格/制表符。

### 2.7 P2-16：统一按钮蓝，不等于把所有胶囊都改成同一个蓝

**原方案**：保留一个 `actionPrimary` 作为唯一交互蓝；复选框/选中态/胶囊全部引用它；删除或标注 `accent` 为 legacy。

**核对结果**：过度统一，属于非正向修复。

- 分支胶囊的颜色来自 `branchPalette`/`branchColor`，是按分支名稳定生成的；用户此前明确要求保留蓝色、红色等分支胶囊的区分。把所有胶囊改成 `actionPrimary` 会让所有分支看起来一样，破坏已有功能。
- `NimblePalette.accent` 同时承担“选中控件”和“modified 状态”两种语义；直接替换会改变状态色。
- `KnotTheme.Colors.accent` 确实几乎没有消费者，可以删除或标 legacy；但这和“所有胶囊统一”是两件事。

**修正方案**：

1. 只统一**交互按钮**：`KnotCapsuleButtonStyle(.primary)` 用 `actionPrimary`，destructive 用 `actionDestructive`。
2. **复选框/选中态**可以用 `actionPrimary`（如果产品确认“按钮蓝”也适用于控件），但必须先截图核对；不要影响 `StatusBadge` 的 M/A/D/R 状态色。
3. **分支/Ref 胶囊**继续使用 `branchPalette`/`branchColor`，不要改成 `actionPrimary`。
4. `KnotTheme.Colors.accent` 删除或标 `@available(*, deprecated)`；`NimblePalette.accent` 拆成 `controlAccent` 与 `statusModified` 两个 token，避免语义混用。
5. 视觉验收：分支胶囊仍按分支变色；主按钮为 `#265BF6`；删除按钮为 `#C8524E`；复选框颜色符合最终产品确认。

### 2.8 P2-23：tooltip 坐标不是“换成包含 anchor 的 screen”就能修好

**原方案**：用包含 anchor rect 的 `NSScreen`，以该 screen 的 `frame` 做转换。

**核对结果**：不够。当前 `ToolbarHint.anchor` 已经被转换成“以主屏左上角为原点”的坐标；`ToolbarHintPanel` 又用主屏高度把它转回 AppKit 左下角坐标。副屏上这两个坐标系不一致，只换 screen 仍然会错位。

**修正方案**：

1. 统一使用 AppKit 全局左下角坐标：`ToolbarHint.anchor` 直接存 `NSEvent.mouseLocation` / `window.convertToScreen` 的结果，不再做 `screenHeight - y`。
2. `ToolbarAnchorReader` 直接返回 `window.convertToScreen(inWindow)`，不要用 `primaryHeight` 再翻一次。
3. `ToolbarHintPanel`：
   - 用 `NSScreen.screens.first { $0.frame.contains(anchor.origin) }` 选屏。
   - 在 `screen.visibleFrame` 内 clamp x/y。
   - 默认放在 anchor 下方：`y = anchor.minY - height - 4`；下方空间不足时放到上方。
4. 单例 panel 在当前单窗口应用里不是问题；如果未来支持多窗口，再按 window id 持有 panel。不要把“多窗口串提示”当成当前必须修的 bug。

### 2.9 P4-05：当前不能直接移除 `--build-system native`

**原方案**：跟进 SwiftPM 迁移，移除废弃参数；CI 把 warning 当失败。

**核对结果**：在当前工具链上直接移除会构建失败。实测：

- `make build`（带 `--build-system native`）是当前可用基线；
- 去掉该参数、补上 SwiftUI macro plugin 路径后，`swift build` 报 `Unknown error parsing property list`（XCBuild/SwiftBuild 初始化失败）。

**修正方案**：

1. 本迭代保留 `--build-system native`，并在 Makefile 注释中写明“迁移前不要删除”。
2. 单独开迁移任务：先让 `swift build`（默认 `swiftbuild`）在本项目可复现通过，再移除参数；不要把它当成一行清理。
3. CI 增加一个“无 native 参数”的实验 job，允许失败但不阻塞；迁移完成后再转为必须通过。
4. 如果短期无法迁移，至少把该 warning 记录为已知问题，不要为了“消除 warning”引入构建失败。

### 2.10 P2-21：`git check-ref-format --branch` 不支持 `--`

**原方案**：调用 `git check-ref-format --branch` 做即时校验。

**核对结果**：命令本身可以校验普通分支名，但：

- `git check-ref-format --branch -- foo` 会返回 usage（该命令没有 `--` 选项）；
- 以 `-` 开头的名称可能被当成选项；
- 每敲一个字符启动一次 git 进程，输入长名称时会明显卡顿。

**修正方案**：

1. 先做本地轻量校验（非空、不能以 `-` 开头、不能包含 `..`、空格、`~^:?*[\` 等）。
2. 提交前用完整 ref 校验：`git check-ref-format "refs/heads/\(name)"`；不要给这个命令加 `--`，而是先拒绝 `-` 开头。
3. 或使用 `git check-ref-format --branch "\(name)"`，但必须先保证 name 不以 `-` 开头。
4. 校验放在提交时或 300ms debounce 后，不要每次 `onChange` 都起进程。
5. 来源列表加入 remote branch/tag 时，startPoint 用 `refs/remotes/...` / `refs/tags/...`，并确认 `git switch -c` 接受这些完整 ref。

### 2.11 P1-14：设置页不是“一个修复”，而是一次范围收缩

**原方案**：做“设置项 → 消费者 → 验证方式”清单；没有消费者的项加 feature flag/即将推出；作者、AI、Quick Commit 优先实现；iCloud/许可证/诊断/更新没有后端就隐藏。

**核对结果**：方向正确，但“全部实现”不可在一次迭代完成，而且部分功能没有后端就无法“真正实现”。这一项必须先做产品范围决策，不能当成单点代码修复。

**修正方案（按优先级）**：

1. **立即做减法**：`Reset to defaults`、`Run diagnostics`、`Send feedback`、`Check for updates`、License、iCloud、Integrations、Quick Commit。没有真实副作用的按钮，要么实现，要么隐藏/禁用并标注“未实现”，不能继续显示假成功。
2. **优先实现**：作者身份写 `git config --local user.name/user.email`（并明确只影响当前仓库）；`Reset to defaults` 遍历所有 `@AppStorage` 键并刷新当前 model；`Run diagnostics` 做真实检查（git 版本、仓库可读、Keychain 可用、磁盘空间）；`Send feedback` 打开 GitHub issue 或邮件。
3. **明确隐藏**：License 激活（无服务端）、iCloud 同步（无 CloudKit 容器/entitlement）、Check for updates（无 feed）、Integrations（无 OAuth）、AI（无 HTTP 客户端/Key 管理）。
4. **Quick Commit** 需要独立悬浮窗和全局快捷键，属于新功能，不应混在设置页修复里。
5. 建立 `key → consumer → test` 表；`@AppStorage` 无消费者的项在 CI 中告警，而不是直接删除所有“未来可能用”的偏好。

### 2.12 P2-04：`try?` 不能一律改成 warning

**原方案**：用 `do/catch` 收集 `[GitError]`，返回 `partialResult + warnings`；`concurrentMap` 每批前 `Task.checkCancellation()`；传入 cancellation token。

**核对结果**：方向对，但“所有 `try?` 都收集”的做法会产生大量噪音：

- `mergeBase` 返回非 0 表示“没有共同祖先”，是正常结果，不是错误；
- `isAncestor` 返回 1 表示“不是祖先”，也是正常结果；
- `creationEntry` 没有 reflog 时返回 nil 是正常情况。

**修正方案**：

1. 只把**非预期错误**收集为 warning：IO 错误、超时、解析失败、权限错误；把“没有 merge base / 不是祖先 / 没有 reflog”当作正常空结果。
2. `BranchDetails` 增加 `warnings: [String]`（或 `[BranchDetailWarning]`），`RepoViewModel` 保存并传给 `BranchDetailSheet`，在详情顶部显示“部分数据读取失败”。
3. `concurrentMap` 改为可取消：每批前 `try Task.checkCancellation()`，取消时 `group.cancelAll()`；`branchDetails` 的调用方保存 `Task` 句柄，关闭弹窗时 cancel。
4. UI 要区分“空结果”和“读取失败”：空结果显示“没有发现合并记录”，失败显示 warning + 重试。
5. 自检：模拟 `for-each-ref` 失败时显示 warning；模拟正常无 merge base 时显示空结果且不显示 warning。

---

## 三、全量核对表

### 3.1 P0（2 项）

| ID | 判定 | 原方案核对 | 修正/执行建议 |
|---|---|---|---|
| P0-01 | ✅ | Hard reset 前加确认；可行。 | 增加 `pendingReset` 状态和 destructive 确认；`RepoViewModel.reset` 增加 `confirmed` 参数防止新入口绕过；确认框展示目标 SHA、模式和将丢弃文件数。 |
| P0-02 | ✅ | literal pathspec 方案可行；实测 `git --literal-pathspecs restore --worktree -- 'foo*'` 只还原 `foo*`，不影响 `foo1`。 | 在 `stage/unstage/discard/ls-files` 统一加 `--literal-pathspecs` 或 `:(literal)`；补 `foo*`、`foo?`、`[abc]`、连续空格文件名测试。 |

### 3.2 P1（15 项）

| ID | 判定 | 原方案核对 | 修正/执行建议 |
|---|---|---|---|
| P1-01 | 🟡 | 取消窗口和超时方向对；但“run 后 `Task.checkCancellation()`”如果在 continuation 内直接 throw，可能不 resume continuation，导致挂起。 | `ProcessState` 增加统一的 `cancelProcess()`：`setProcess` 时若已取消立即 terminate + 2 秒 SIGKILL；`onCancel` 走同一路径；取消状态用 `finishWithFailure` 结束，不要在 continuation 内裸 throw。clone 30–60 分钟超时，branchDetails 单命令 30 秒，批量整体受 Task 取消控制。 |
| P1-02 | ❌ | 只改 `write(contentsOf:)` 不能避免 SIGPIPE；非抛出 `write` 仍会 ObjC 异常。 | 见 2.1：`F_SETNOSIGPIPE`（或忽略 SIGPIPE）+ 可抛错写入 + `defer close`；捕获 EPIPE，不覆盖主流程；补 10 MB stdin 假 git 测试。 |
| P1-03 | ❌ | `passRetained(self)` 有保留环；`queue.sync` 在回调队列上会死锁。 | 见 2.3：`ContextBox` 弱引用 + `passRetained(box)` + release 回调；queue-specific 判断，回调队列上不 sync；资源清理显式化。 |
| P1-04 | ❌ | 调用了不存在的 `SecretRedactor.redact(arguments:)`；`GitKit` 不能依赖 `PlatformKit`，原方案编译失败。 | 见 2.2：方案 A 在 UI 层 `presentableError` 脱敏并移除 `GitError` 完整参数；或方案 B 把 `SecretRedactor` 下沉到 `GitKit/CoreKit` 并保留 typealias。补 URL userinfo 规则。 |
| P1-05 | 🟡 | Keychain 方案可行；但 `KeychainStore.value` 当前把 `OSStatus` 错误吞成 nil，无法实现“Keychain 不可用要显示错误”。 | 增加 `read(_:) throws -> String?`，区分 `errSecItemNotFound` 和其他错误；`value` 保留为便利方法。迁移旧 `@AppStorage` 值成功后再删除旧键；失败时明确提示，不静默回退。 |
| P1-06 | ✅ | `git clone --progress -- <remote> <dest>` 在 git 2.54 实测 exit 0；拒绝 `-` 开头输入可行。 | 保留 `--`；trim 后拒绝 `-`、NUL、换行；正常 HTTPS/SSH 路径白名单提示；补“`--upload-pack=...` 被拒绝且不启动进程”测试。 |
| P1-07 | ✅ | `status()` 已经是 `--porcelain=v2 -z`，路径不会被 quote；用 `split(maxSplits:omittingEmptySubsequences:false)` 可保留连续/前导/尾随空格和 tab。 | 普通记录 `maxSplits: 8`、rename `9`、unmerged `10`；补 `a  b`、` leading`、`trailing `、`a\tb`、换行文件名测试。注意 `-z` 下路径是字节串，非 UTF-8 文件名仍可能被 `String(decoding:)` 替换，必要时改用 `[UInt8]`/`Data` 路径模型。 |
| P1-08 | ✅ | 请求序号方案直接可行；`loadDiff`/`loadCommit` 当前确实无请求 ID。 | 增加 `diffRequestID`/`commitRequestID`；选择时先清空旧 diff/错误并显示 loading；返回时只在 ID 匹配时赋值；`loadCommit` 的 catch 写入 `commitDetailError` 并在 drawer 显示重试。 |
| P1-09 | 🟡 | 用计数替代单个 Bool 方向对；但原方案“只有计数为 0 才允许写”会把读操作也算进去，和“读不阻塞写”自相矛盾。 | 分离 `activityCount`（只驱动 spinner）和 `hasActiveWrite`（写门禁）；读操作不阻塞写按钮，写操作必须互斥；所有写操作入口 `guard !hasActiveWrite`，不能只靠按钮 disabled；补 fetch + loadDiff + push 并发测试。 |
| P1-10 | 🟡 | `Bool` 方案会把“commit 成功、refresh 失败”误判为失败。 | 见 2.4：`CommitOutcome { committed, oid, snapshot, refreshError }`；只有 `committed == false` 才不 push；refresh 失败作为警告，push 成功后再修正快照。 |
| P1-11 | 🟡 | 回滚方向对，但冲突状态不能强切；merge 成功/切回失败要分开。 | 见 2.5：先判断 `operation == .merging`/`conflicts` 再决定是否切回；merge 成功后再单独切回，切回失败只警告；detached HEAD 不强行切回。 |
| P1-12 | 🟡 | 嵌套 `ObservableObject` 确实不会让 `KnotCommands` 重算；原方案可行，但 `Commands` 不能直接条件持有 `@ObservedObject`。 | 最小改法：`AppModel.activate` 订阅 `viewModel.objectWillChange`，转发 `AppModel.objectWillChange`，`closeRepository` 取消订阅。或抽 `RepositoryCommands: Commands` 在 `if let model` 中渲染。补“输入 message 后菜单立即 enabled”测试。 |
| P1-13 | 🟡 | 国际化方向对，但范围极大；菜单用 `LocalizedStringKey` 会跟随系统语言而不是 App 内语言；`GitError` 在 GitKit 内不能直接用 `L10n`。 | 菜单统一用 `L10n.t` 并让 Commands 依赖 `appLanguage`；Clone/右键/面板补键；`GitError` 改为结构化 code + 参数，由 UI 层本地化；增加“中英启动走核心路径”检查。不要一次性重写全部文案。 |
| P1-14 | 🟡 | “实现/禁用/隐藏”方向对，但“全部实现”不是一次迭代能完成，且 License/iCloud/更新没有后端无法真实现。 | 见 2.11：先做减法（Reset、Diagnostics、Feedback、Updates、License、iCloud、Integrations、Quick Commit），再实现作者身份/诊断/重置/反馈；AI/Quick Commit 单独排期。 |
| P1-15 | 🟡 | “所有 git 调用收回 actor”会破坏分支详情的性能取舍。 | 只把**写操作**收口到 `RepoSession`（尤其 `discard(hunk:)`）；`loadDiff`/`loadCommit`/`branchDetails` 可走只读旁路，但不得持有 index 写锁。`RepoSession` 增加写门禁；branchDetails 在写操作期间提示稍后重试/等待。 |

### 3.3 P2（30 项）

| ID | 判定 | 原方案核对 | 修正/执行建议 |
|---|---|---|---|
| P2-01 | 🟡 | 方向对，但必须扩展 `FileDiff`/`DiffLine`/`DiffParser`，不是只改 builder；公开 API 已接收 `FileDiff`。 | 见 2.6：增加 `oldMode/newMode`、`hasNoNewlineAtEOF`；parser 解析 mode 和 `\ No newline`；builder 引用路径、真实 mode、按行输出 marker；保留现有公开 API 契约，新增 `patchForApply` 或参数。 |
| P2-02 | 🟡 | `lstat`/symlink 检测方向对；但“大文件显示 X MB/未加载”“二进制原因”需要 `FileDiff` 增加元数据，UI 也要改。 | 先用 `URLResourceValues.isSymbolicLink` 或 `lstat` 判断，显示 `link -> target`，不读目标；普通文件保留大小上限；给 `FileDiff` 增加 `binaryReason`/`byteSize` 或 notice 字段；非 UTF-8 显示明确提示。 |
| P2-03 | 🟡 | `try?` 吞错要改；但“combined diff”注释错误不等于行为错误，当前 `git diff oid^ oid` 就是第一父 diff。 | 先定产品语义：保留第一父 diff，就在 UI 标注“相对第一父提交”，更新注释；若要 combined，使用 `--cc` 并扩展 parser。把 parse 错误显式抛出，UI 区分空提交/解析失败；根提交继续用 `git show` 但限制输出。 |
| P2-04 | 🟡 | “partialResult + warnings”方向对，但不能把所有 `try?` 都变成 warning；空 merge-base/非祖先是正常结果。 | 见 2.12：只收集非预期错误；`BranchDetails` 增加 warnings；`concurrentMap` 可取消；ViewModel 保存 Task 并在 dismiss 时 cancel；UI 显示“部分数据读取失败”。 |
| P2-05 | 🟡 | 加 sequence/stageIndex 方向对；但仅加序号不够，最终加载完成后晚到的 progress 仍可能把 phase 改回去。 | `BranchDetailProgress` 增加 `sequence`；`apply` 只在 sequence 更大且 `current.isLoading` 时更新；最终状态设置 `isLoading=false` 后忽略所有晚到 progress；或直接用 `phase.rawValue` 单调 + `isLoading` 守卫。 |
| P2-06 | 🟡 | 复用 refs/stash 方向对；但 `log` 是 public API，直接改签名会影响调用方。 | `log` 增加可选 `refs:` 参数（默认 nil，nil 时内部再取）；`loadSnapshot` 先并发取 refs 后传给 log；`status` 增加 `includeStashCount` 或让 loadSnapshot 用 `stashes.count` 覆盖；`loadAllTags` 用 OID→tags 索引重建 commits decorations。 |
| P2-07 | 🟡 | 上限降到 5k–10k 可行；lane 上限 16–24 需要渲染器配合，不能只改 `CommitGraphLayout`。 | 先降 `HistoryPagination.normalized` 上限并保留 UI 提示；lane 上限需要 `+N` 折叠/横向滚动和 gutter 宽度策略，单独做；`--skip` 游标分页是独立性能项，不要和上限混在一起。 |
| P2-08 | ✅ | 环境白名单方向可行；但不要继承 `LANG/LC_ALL`，否则会破坏解析假设。 | 只补 `HTTP_PROXY/HTTPS_PROXY/NO_PROXY`、`GIT_SSH_COMMAND`、`GIT_CONFIG_GLOBAL`、`SSL_CERT_FILE`、`GIT_SSL_CAINFO` 等网络/证书/SSH 变量；保留 `LC_ALL=C`；不要继承 `GIT_DIR/GIT_WORK_TREE` 等会改变仓库定位的变量。 |
| P2-09 | 🟡 | `--` 对 `remote add`/`tag` 可行（实测）；但 `push` 需要按分支 upstream/默认 remote 解析，不能继续硬编码 origin。 | `push(branch:)` 增加 `remote`；从 `branch.<name>.remote` 解析，缺失时用 `remote.pushDefault`/唯一 remote/`origin`，都没有则明确报错；`setUpstream` 使用解析出的 remote；`addRemote/createTag/deleteTag/removeRemote` 加 `--`，并拒绝 `-` 开头名称；tag 名用完整 ref 校验。 |
| P2-10 | 🟡 | 从 `refs/remotes/<remote>/HEAD` 推断默认分支可行；但 `BranchProtection` 当前是纯静态名称集合，没有 repository 上下文。 | 增加 `GitRepository.defaultBranch(remote:)`（`symbolic-ref refs/remotes/<remote>/HEAD`，缺失时回退当前分支/`init.defaultBranch`）；`deleteBranch`/`deleteRemoteBranch` 使用实例策略；`RepoViewModel.isProtectedBranchName` 同步默认分支；允许设置页配置保护列表。 |
| P2-11 | 🟡 | 复用初始 snapshot、取消 fetch 方向对；但 `RepoSession.init` 是 async throws，`RepoViewModel.init` 需要新增 snapshot 参数。 | `RepoViewModel.init(session:snapshot:)` 接收 `await session.snapshot`；`AppModel` 不再重复 `refresh`；`closeRepository` 保存并取消 `fetchOnOpenTask`、清 `errorMessage`、清 branch detail；打开新仓库失败时明确提示“仍在使用旧仓库”。 |
| P2-12 | 🟡 | 返回 Result + 保存 Task 方向对；但 clone 成功后的 `activate` 失败要和 clone 失败分开。 | `AppModel.clone` 返回 `Result<CloneOutcome, Error>`；`CloneSheet` 保存 `Task`，取消/onDisappear cancel；打开前清旧错误；clone 成功但 activate 失败时提示“已克隆但打开失败”，不要简单 dismiss。 |
| P2-13 | 🟡 | `NSWindowDelegate` 清状态方向对；但 coordinator 当前不是 NSObject，`windowWillClose` 也不一定在 `endSheet` 时触发。 | Coordinator 继承 `NSObject` 并实现 `NSWindowDelegate`；同时监听 `NSWindow.willCloseNotification`；`tearDown` 调 `model.dismissBranchDetail()` 并 cancel branchDetails Task；设置 `window.title = L10n.t("分支详情")`。 |
| P2-14 | 🟡 | 写回 UserDefaults、订阅变化方向对；但 44 个键不能一次全部接完。 | `toggleWholeFile`/`toggleDiffLayout` 写回同一 key；`RepoViewModel` 订阅 `UserDefaults.didChangeNotification`（过滤相关 key）或视图用 `@AppStorage`；优先接 `confirmDiscard`、`rememberLastMessage`、`showWholeFile/sideBySide`，其余按 P1-14 做减法。 |
| P2-15 | 🟡 | 语义色或强制浅色都可行；但不能“两者混用”。 | 选择一：给 WindowGroup/Settings/AppKit sheet 统一 `.preferredColorScheme(.light)` + `NSAppearance(named: .aqua)`，README 说明只支持浅色；选择二：把 `Color.white` 换成 `Color(nsColor: .controlBackgroundColor/.windowBackgroundColor/.labelColor)`，逐页截图验收。先选一个，不要边改边混。 |
| P2-16 | ❌ | “所有胶囊统一 actionPrimary”会破坏分支按名配色，和用户明确要求的蓝/红胶囊冲突。 | 见 2.7：只统一按钮/交互控件；保留 `branchPalette`/`branchColor` 和状态色；`SettingsCheckbox` 可改 `actionPrimary`，但需视觉确认；`KnotTheme.Colors.accent` 删除或标 legacy。 |
| P2-17 | 🟡 | UTF-16 range 方向对；但注释检测“先扫字符串”需要真正的词法状态机，不能只把顺序换一下。 | keyword 扫描改用 `String.Index`/`NSRange(range, in:)`，不要拿 scalar 下标当 UTF-16；注释检测按“字符串/字符字面量/转义”状态机跳过 `http://`；正则改 `try?` + 可选，失败时降级 plain。 |
| P2-18 | 🟡 | 真实宽度测量方向对；但 side-by-side 只把外层 `VStack` 换 `LazyVStack` 不够，单个 hunk 的 `ForEach` 仍会一次性创建所有行。 | 把 side-by-side 的行扁平化成 `[SideBySideRow]`（含 hunk header 行），用一个 `LazyVStack` 渲染；宽度用 `NSAttributedString.size()` 测量并按文件缓存；设置最大列宽 + 横向滚动。 |
| P2-19 | ⚪ | 强制 `en_US` 是代码注释明确的 Nimble 视觉还原，不一定是 bug。 | 先确认产品策略：若坚持 Nimble 还原，保留并文档化；若要跟随 App 语言，改用 `Date.FormatStyle`/`RelativeDateTimeFormatter` + `L10n` 键（Today/Yesterday/at），补中英快照。不要只把 locale 换掉而保留英文模板。 |
| P2-20 | 🟡 | 远端选中放 model、右键复用确认、缓存树方向都对；但 `BranchTreeBuilder.build` 和 `flatten` 每次 body 都重算，需要真正的缓存键。 | `remoteSelected` 改为 `RepoViewModel.selectedRemoteBranches: Set<String>`；右键“切换到此分支”设置 `showCheckoutConfirmation=true`；用 `@State cachedRows` + `onChange(of: branches/collapsedFolders/forceExpanded)` 重建，缓存键可用 refs 的 OID/name 哈希；补 4,640 refs 搜索测试。 |
| P2-21 | 🟡 | 校验和来源扩展方向对；但 `git check-ref-format --branch -- name` 不支持 `--`，每击键起进程也会卡。 | 见 2.10：本地轻量校验 + 提交前 `git check-ref-format "refs/heads/\(name)"`；拒绝 `-` 开头；来源列表加入 remote/tag；校验 debounce 或提交时执行。 |
| P2-22 | ✅ | `resolvingSymlinksInPath().standardizedFileURL.path` 可行；去重和缺失提示也合理。 | 保存前归一化并去重；`ForEach` 用唯一 path；缺失路径显示“已移动/缺失”并允许移除；注意 `/var`→`/private/var` 的显示变化，测试时用临时目录。 |
| P2-23 | ❌ | “用包含 anchor 的 screen 做转换”不够；anchor 和 panel 使用的坐标系不一致，副屏仍会错。 | 见 2.8：统一 AppKit 左下角坐标；`ToolbarAnchorReader` 直接返回 screen rect；panel 用 `visibleFrame` clamp，按上下空间决定位置；单窗口单例可保留。 |
| P2-24 | 🟡 | 过滤主窗口方向对；但“找不到再创建主窗口”会和 SwiftUI WindowGroup 重复。 | 优先 `NSApp.mainWindow`；否则 `windows.first { $0.isVisible && $0.canBecomeMain && !($0 is NSPanel) }`；miniaturized 先 `deminiaturize`；找不到时返回 `true` 让 SwiftUI 处理，不要手动 new NSWindow；手动处理后返回 `false` 避免重复。 |
| P2-25 | ✅ | 加 Button/traits/accessibilityLabel 方向可行；注意行本身和子按钮的嵌套关系。 | 行选择用 `.contentShape + .onTapGesture + .accessibilityAddTraits(.isButton) + .focusable()`，不要把一个 Button 套在另一个 Button 里；`StageCheckbox`/`SelectionCheckbox` 的父按钮补 `.accessibilityLabel` + `.accessibilityValue(isChecked ? "已选择" : "未选择")`；补键盘 Space/Return 测试。 |
| P2-26 | ✅ | 单一版本源方向对；`PlatformKit.version` 当前无引用，可删。 | `SettingsView` 从 `Bundle.main.infoDictionary["CFBundleShortVersionString"]` 读取；`Info.plist` 改为 0.2.0；README 同步；CI 校验 plist/README/Settings 一致；`PlatformKit.version` 删除或改为 build 注入。 |
| P2-27 | 🟡 | 缓存 Bundle、默认语言跟随系统方向对；但 `@AppStorage` 的默认值仍是 `.english`，只改 `L10n.current` 会出现“界面中文、选择器英文”。 | `L10n` 按语言缓存 `Bundle` 和 key→value；`KnotApp`/`SettingsView` 的 `@AppStorage` 默认值统一用 `L10n.systemDefault.rawValue`；`tFormat` 用 `String(format:locale:arguments:)`；语言切换后让 RootView/Commands 重新求值。 |
| P2-28 | 🟡 | 菜单接线方向对；但 `⌘B` 可能和文本编辑的 Bold 冲突，`Close All`/`Switch repository` 语义也不一致。 | 优先接 Merge/Tag/Remote/Fast-forward/Filter History；`Push tags` 增加 `git push --tags`；`Check for updates`/Zoom/Rebase 删除或明确“未实现”；`Close All` 改名“Close Repository”或实现真正关闭所有窗口；`⌘B` 改为不与编辑冲突的快捷键，或用 `@FocusedValue` 在文本框聚焦时禁用；`Open in VS Code/Terminal` 检查 `NSWorkspace` 返回值并提示未安装。 |
| P2-29 | 🟡 | 空仓库加载 status、裸仓库拒绝方向对；但 `RepoSession.init` 的 HEAD guard 只是避免空 log，`log` 已能处理 unborn HEAD。 | 去掉 init 的 HEAD guard，让 `loadSnapshot` 在 head=nil 时仍加载 status/refs/stashes（commits 为空）；`GitRepository.open` 检测 `isBare` 并抛明确错误或提供只读模式；补空仓库 stage/首次 commit、裸仓库提示测试。 |
| P2-30 | 🟡 | 根目录校验方向对；但 `absoluteURL(forGitPath:)` 用于 `.git` 路径，可能合法地位于 worktree 外，不能套同一个根校验。 | 新增 `resolveRepoPath(_:) throws -> URL`：拒绝绝对路径、`..`，`standardized` 后检查 `root.path + "/"` 前缀；`fileURL` 调用它或改为 throwing；`absoluteURL(forGitPath:)` 保持独立，只做 gitdir 解析；补 `../x`、绝对路径、symlink 逃逸测试。 |

### 3.4 P3（16 项）

| ID | 判定 | 原方案核对 | 修正/执行建议 |
|---|---|---|---|
| P3-01 | ✅ | `for-each-ref --count=0` 实测返回全部 tag，`limit=0` 的直觉确实是“0 条”。 | `limit <= 0` 直接返回 `[]`；或改为 `limit: Int?`，nil 才表示全部；补 0/负数/nil 测试。注意这是行为变更，检查调用方。 |
| P3-02 | 🟡 | 只 trim git 追加的换行方向对；但 `RS/FS` 出现在 commit message 时仍会字段错位。 | `parse` 只去掉记录首尾由 git 追加的 `\n`，不要 `trimmingCharacters` 整个 record；更稳的是 `-z`/NUL 分隔或 JSON；补 emoji、RS/FS、尾部空行测试。`parseSingle` 同步修。 |
| P3-03 | ⚪ | 公开 `patch(file:hunk:)` 已经接收 `FileDiff`；“公开 API 也要求 FileDiff”不是待修项；真正问题是 mode/无换行。 | 合并到 P2-01：保留现有公开 API 契约，新增 `patchForApply` 或 `includeModeHeaders` 参数；不要为了“统一”破坏已有测试/调用方。 |
| P3-04 | ✅ | `StatusSnapshot.summary`、`OperationState.displayName` 无 UI 消费者；确实是死代码/硬编码中文。 | 优先 `@available(*, deprecated)` 标记，不要直接删除 public API；把展示文案移到 UI 层 L10n；用 grep/测试防回归。 |
| P3-05 | ✅ | `CommitMessagePrompt`、`PlatformKit.version` 无业务引用；可移除或标 unavailable。 | AI 功能落地前移除/标 `@available(*, unavailable)`；`PlatformKit.version` 删除，版本改由 plist 注入；同步调整 `PlatformKitChecks`。 |
| P3-06 | ✅ | 4 处 `try!`、3 处强制解包定位准确；`try!` 的模式当前固定，但风格上可改。 | 正则改 `try?` + 可选/降级 plain；`revision!` 用 `if let`；`best!` 用 `if let current = best`；补 Int.min/空值测试。 |
| P3-07 | 🟡 | public 注释覆盖不足是事实；但“67% 全部补 doc + CI 30% 阈值”工作量很大，且容易产生无意义注释。 | 先给 public API 和复杂状态机补 `- Parameters/Returns/Throws`；CI 不设硬阈值，先做“新增 public 必须有 doc”的 diff 检查；不要为了覆盖率写废话。 |
| P3-08 | 🟡 | 拆分 `RepoViewModel`/`SettingsView`/`BranchDetails` 方向对；但当前有未提交分支详情改造，立即拆会制造冲突。 | 先提交/稳定当前功能，再按职责拆：`RepoActionService`、`RepoSelectionState`、`SyncController`；`SettingsView` 按 pane 拆文件；`BranchDetails` 拆 `OriginResolver`/`MergeHistoryIndex`/`ProgressReporter`；每步保持 541 项自检通过。 |
| P3-09 | ✅ | 加 SwiftLint/SwiftFormat/EditorConfig 可行；当前 CI 只有 build/test/app。 | 先加 `.editorconfig` 和宽松 SwiftLint 规则，基线通过后再逐步加严；CI 加 lint 和本地化 key 检查；不要把现有所有 warning 一次清零。 |
| P3-10 | ✅ | 缺进程取消/FSEvents/菜单联动测试是事实；补测试方向对。 | 用假 git 脚本测取消/超时/stdin；RepoWatcher 用临时目录 + expectation 做开关压力；菜单/设置抽纯函数做 wiring 断言；L10n 做 key 完整性检查。 |
| P3-11 | ✅ | `Color(hex:)` 在三处重复、`NimblePalette` 两套，定位准确。 | 在 DesignSystem 提供唯一 `Color(hex:)` 和语义 token；`NimblePalette` 改为引用 `KnotTheme`/`BranchPalette`；保留分支胶囊配色，不要合并成单色。 |
| P3-12 | ✅ | `KNOT_OPEN_REPO`/`KNOT_SIMULATE_NO_GIT`/`KNOT_DEBUG` 在 release 也生效，确实应包 DEBUG。 | 除明确产品功能外全部 `#if DEBUG`；release 只保留只读诊断开关；文档列出 DEBUG-only 钩子；补 release 构建检查。 |
| P3-13 | ⚪ | 当前 `AppModel` 是 `@MainActor`，store 只在主线程调用；`UserDefaults` 线程安全，应用单实例。没有“多实例互相覆盖”的实际路径。 | 不执行 `NSFileCoordinator`/JSON 文件替换。若未来支持多窗口/多实例，再把 store 收口到 `@MainActor` 或专用 actor；当前只需 P2-22 的路径归一化。 |
| P3-14 | 🟡 | 根目录校验与批量 `ls-files` 方向对；但和 P2-30/P0-02 重复，且 `ls-files --error-unmatch` 不能一次分类 tracked/untracked。 | 合并到 P0-02/P2-30：用 `git ls-files -z --cached --others --exclude-standard` 一次取集合，或直接用 `StatusEntry.kind` 区分；`discard(entries:)` 新增 API，保留 `discard(paths:)` 兼容；补大量文件测试。 |
| P3-15 | ✅ | `flatten` 递归无上限；`nodes` 递归同样有深度风险。 | 两处都改迭代栈；深度上限 64，超出折叠为一段；补 1,000 层 `/` 名称测试；UI indent 也要 clamp。 |
| P3-16 | ✅ | `abs(Int.min)` 会 trap，public API 防御不足；定位准确。 | 用 `Int(index.magnitude % UInt(graphPalette.count))` 或 `((index % count) + count) % count`；补 Int.min/负数测试。 |

### 3.5 P4（7 项）

| ID | 判定 | 原方案核对 | 修正/执行建议 |
|---|---|---|---|
| P4-01 | ✅ | 注释 800×600 vs 820×640、combined diff、NimblePalette “将进 DesignSystem” 都确实失真。 | 注释与实现同步；计划中的重构改成 TODO + issue；不要保留“未来会做”的现在时描述。 |
| P4-02 | ✅ | `KnotTheme.Colors.accent` 几乎没有消费者；删除/标 legacy 可行。 | 删除或 `@available(*, deprecated)`；交互色统一到 `actionPrimary` 时注意 P2-16 的边界，不要改分支胶囊。 |
| P4-03 | ✅ | `Quick co…` 截断、`Cancel`/`Merge`/`合并中…` 混用确实存在。 | 用完整本地化标题并调整侧栏宽度/换行；同一条操作流统一语言；不要用省略号硬截断。 |
| P4-04 | ✅ | DEBUG `print`/stderr 输出没有统一 logger；可改 `os.Logger`。 | 按 category 分级；release 不输出路径/参数；保留 DEBUG 截图日志但加 `#if DEBUG`。 |
| P4-05 | ❌ | 直接移除 `--build-system native` 在当前工具链会构建失败（`Unknown error parsing property list`），不是“清理 warning”。 | 见 2.9：保留参数；单独做 SwiftBuild 迁移任务；CI 先做非阻塞实验，不要为了消 warning 破坏构建。 |
| P4-06 | ✅ | 加 `.editorconfig`/SwiftFormat/import 排序可行。 | 先加配置和宽松规则；统一 import 顺序（AppKit/SwiftUI/本地模块）；不要一次性格式化整个仓库导致 diff 爆炸。 |
| P4-07 | ✅ | 几何常量散落是事实；收敛到 `KnotTheme.Metrics` 可行。 | 先收敛分支图/工具栏/详情弹窗的关键尺寸；给命名和注释；不要把所有局部常量都强行抽到全局。 |

---

## 四、修正后的实施顺序

原报告的五批路线图方向正确，但需要按“先修方案、再修代码”重排：

### 第 0 批：先改方案和补验证（不改业务代码）

1. 确认 P1-02 的 SIGPIPE/EPIPE 方案，补假 git 实验。
2. 确认 P1-04 的脱敏落点（UI 层 vs 下沉 `SecretRedactor`）。
3. 确认 P1-03 的 FSEvents context/queue 方案。
4. 确认 P1-10 的 `CommitOutcome`、P1-11 的 merge 状态机。
5. 确认 P2-01 的 `FileDiff/DiffLine` 模型扩展。
6. 确认 P2-16 的颜色 token 边界、P4-05 的构建迁移策略。

### 第 1 批：立即修（数据丢失/安全/构建）

1. P0-01 Hard reset 确认。
2. P0-02 literal pathspec。
3. P1-06 clone `--`。
4. P1-02 stdin SIGPIPE/EPIPE。
5. P1-04 脱敏（按确认后的方案）。
6. P1-05 Keychain + 迁移。
7. P1-03 FSEvents 生命周期。

### 第 2 批：发布前（状态一致性/核心交互）

1. P1-01 取消/超时统一。
2. P1-07 路径空格。
3. P1-08 请求序号、P1-09 读写门禁。
4. P1-10 commit outcome、P1-11 merge 回滚。
5. P1-12 菜单观察、P1-13 核心国际化。
6. P1-14 设置页减法、P1-15 写操作收口。
7. P2-01/P2-02/P2-03 文件边界。

### 第 3 批：稳定性/体验

P2-04/05/06/07/09/10/11/12/13/14/15/16/17/18/20/21/23/24/25/26/27/28/29/30。
其中 P2-07 的 lane 上限、P2-18 的 side-by-side 扁平化、P2-21 的校验、P2-23 的坐标重写需要单独设计，不要混在一个 PR。

### 第 4 批：工程化

P3/P4。P3-08 的大文件拆分放在当前未提交改造稳定之后；P4-05 的构建迁移单独排期，不和功能修复绑定。

---

## 五、回归验证清单（在原有基础上补充）

1. **SIGPIPE**：假 git 立即退出 + 10 MB stdin，连续 20 次不崩溃；`F_SETNOSIGPIPE` 失败时走 SIGPIPE ignore 兜底。
2. **脱敏**：`https://user:token@host/repo.git`、`github_pat_...`、PEM、`.env` 在弹窗/日志/截图中都不出现原文。
3. **FSEvents**：反复开关仓库 500 次 + 文件变更，ASan 无 UAF；从回调中 stop 不死锁。
4. **commit/push**：pre-commit hook 返回 1 时不 push；commit 成功但 refresh 失败时仍可 push，并出现“刷新失败”警告。
5. **merge**：target 不存在回原分支；冲突留 target 并提示；merge 成功但切回失败只警告，不报 merge 失败。
6. **路径**：`foo*`、`foo?`、`[abc]`、`a  b`、` leading`、`trailing `、tab、换行文件名；stage/unstage/discard 只作用于目标。
7. **分支详情**：`dev/test-16-lts` 进度不回退；关闭弹窗后无残留 git 进程；部分读取失败显示 warning，不伪装成“无记录”。
8. **tooltip**：主屏/副屏/不同分辨率，tooltip 都在可视区域内且不遮挡菜单栏。
9. **版本/构建**：`make build`、`make test` 仍通过；不引入 `--build-system native` 移除导致的构建失败。
10. **国际化**：中英启动走菜单、Welcome、Command Palette、Clone、历史/分支右键、错误弹窗、设置；日期策略按 P2-19 的产品决定验收。
11. **颜色**：主按钮 `#265BF6`、删除按钮 `#C8524E`；分支胶囊仍按分支名变色；复选框颜色符合最终确认。
12. **设置**：每个可见按钮要么有真实副作用，要么明确标注未实现；不再出现假成功。

---

## 六、核对方法与限制

- 本轮只做方案核对，没有修改业务代码；`md/` 下新增本文档，原评审文档保持不变。
- 代码位置以当前工作区（含未提交分支详情改造）为准；行号会随修复移动，实施时以符号/函数名为准。
- 关键实验：SIGPIPE 三种路径、`git clone --progress --`、`git remote add --`、`git for-each-ref --count=0`、`git check-ref-format --branch --`、无 `--build-system native` 构建。
- 未做：真实网络异常注入、UI 自动化、FSEvents ASan 压力、完整 70 项运行时复现。本文的“不可执行/非正向”结论以静态代码和最小实验为依据；实施时仍应在分支上补对应自检。
- 原报告“541 项自检全过”是当前基线；任何修复后必须保持 `make build`、`make test` 通过，并新增本文列出的回归用例。