<p align="center">
  <img src="knot-icon.png" width="112" alt="Knot app icon">
</p>

<h1 align="center">Knot</h1>

<p align="center">
  <strong>精致、快速、原生、开源的 macOS Git 客户端</strong><br>
  Swift 6 + SwiftUI / AppKit 打造，交互与视觉对标 <a href="https://gitnimble.com/">Nimble</a>。
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS%2014%2B-blue" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Swift-6-orange" alt="Swift 6">
  <img src="https://img.shields.io/badge/license-Apache--2.0-green" alt="Apache-2.0">
  <img src="https://img.shields.io/badge/version-0.8.4--beta-purple" alt="0.8.4-beta">
</p>

<p align="center">
  <a href="https://github.com/congfeng12/Knot/releases"><strong>下载最新版本</strong></a> ·
  <a href="#界面预览">界面预览</a> ·
  <a href="#功能亮点">功能亮点</a> ·
  <a href="#从源码构建">从源码构建</a> ·
  <a href="https://github.com/congfeng12/Knot/issues">问题反馈</a>
</p>

> **状态：0.8.4 Beta 已发布**。本次 Beta 改进发布测试的 Drone Promote 目标配置：设置 → 发布 → 测试 中每个 Promote 目标使用独立输入框，支持动态添加 / 移除并在新增行自动聚焦，旧版逗号、分号或换行分隔配置自动拆分并保留去重；多目标时测试任务仍需选择本次目标并随任务持久化。README 同步补充「发布测试与生产」独立章节、界面预览及虚拟项目演示截图（发布设置、生产发布窗口、测试停靠面板与折叠胶囊）。包含 0.8.3 的多发布配置卡片界面重设计；0.8.2 的多套生产发布配置与触发选择、父目录最多 10 层递归扫描（含第 4 层等嵌套 worktree）、项目组拖动位置线残留修复；以及 0.8.1/0.8.0 的发布流程节点分色胶囊、多 Drone Promote 目标、左右对比固定分割线与同步平移、发布分支与一键创建发布、测试环境全局队列与 Drone 自动监控 Promote、Gitea 双平台设置、应用内问题上报、YAML 高亮、Git 身份分开展示、Maven 引用包过滤与启动项目列一次性恢复等能力。Developer ID 签名、Hardened Runtime、Apple 公证/stapling 与更新包签名校验链路已准备就绪，将在后续正式版完成签名分发。

---

## 界面预览

<table>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/changes.png" alt="变更列表与 Diff"><br>
      <sub><b>变更与提交</b> · 未暂存 / 已暂存列表、文件状态标签、Diff 语法高亮与提交框</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/history.png" alt="提交历史与分支图"><br>
      <sub><b>历史与分支图</b> · 彩色泳道、内联标签、未推送/未拉取标记、作者筛选与提交搜索</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/commit.png" alt="提交详情"><br>
      <sub><b>提交详情</b> · 所属分支、SHA / 父提交、作者与时间、文件与行统计、智能协助标签</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/project.png" alt="项目详情"><br>
      <sub><b>项目详情</b> · 远端公共 / 私有类型、工作树入口与语言占比，下方可滚动查看贡献者统计</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/branch-detail.png" alt="分支详情"><br>
      <sub><b>分支详情</b> · 切出分支 / 提交 / 时间、远端分支统计与合并关系</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/main-sync.png" alt="更新主分支并合并到当前分支"><br>
      <sub><b>更新主分支并合并到当前分支</b> · 先更新主分支，再确认合并来源与目标</sub>
    </td>
  </tr>
</table>

<p align="center">
  <img src="docs/screenshots/merge-review.png" width="1160" alt="合并代码评审与 AI 智能协助"><br>
  <sub><b>合并代码评审</b> · 默认「引用树」本地分析修改文件引用拓扑与修改方法引用树，正交连线与层级配色；可切换「代码差异」按关联整理并调用 AI 生成评审结论</sub>
</p>

<p align="center">
  <img src="docs/screenshots/ai-settings.png" width="820" alt="AI 设置与额度面板"><br>
  <sub><b>AI 设置</b> · 绑定 OpenCode GO / DeepSeek 官方 Key，查看额度面板与四项智能协助开关，5 分钟自动刷新额度</sub>
</p>

### 发布测试与生产

<table>
  <tr>
    <td width="44%" align="center" valign="middle">
      <img src="docs/screenshots/release-production.png" alt="生产发布"><br>
      <sub><b>生产发布</b> · 多配置选择、分支与版本号、执行步骤与独立可移动窗口</sub>
    </td>
    <td width="56%" align="center" valign="middle">
      <img src="docs/screenshots/release-settings.png" alt="发布配置设置"><br>
      <sub><b>发布配置</b> · 项目级多发布配置卡片、分支前缀、流程节点与模板</sub>
    </td>
  </tr>
  <tr>
    <td width="62%" align="center" valign="middle">
      <img src="docs/screenshots/release-test.png" alt="测试环境发布停靠面板"><br>
      <sub><b>测试环境发布</b> · 停靠面板聚合待开始 / 排队 / 运行任务、Promote 目标与后台执行</sub>
    </td>
    <td width="38%" align="center" valign="middle">
      <img src="docs/screenshots/release-test-capsule.png" alt="测试发布折叠胶囊"><br>
      <sub><b>测试发布胶囊</b> · 折叠态保留项目、状态、进度与预计时间，可拖动吸附</sub>
    </td>
  </tr>
</table>

---

## 为什么选择 Knot

- **100% 原生体验**：Swift 6 + SwiftUI / AppKit，无 Electron、无内嵌浏览器，启动快、内存占用低。
- **完整 Git 能力**：所有读写统一走系统 `git` 子进程，天然支持 hooks、LFS、submodule、签名与 credential helper。
- **多项目与 Worktree**：左侧项目列保留多个仓库会话；支持 Git worktree 列表、创建、打开、移除与失效清理，并与项目标签和分支占用提示联动；重启、更新或替换应用后仍恢复之前的项目列与最近项目记录。启动恢复会并行打开仓库、一次性展示全部项目标签，再在后台限流加载各项目快照，项目较多时不再逐个出现。
- **菜单栏 Quick Commit**：菜单栏面板复用当前活动项目状态，支持暂存、提交说明与提交 / 提交并推送，冲突文件与冲突标记统一走安全预检。
- **发布测试与生产**：项目级发布测试与生产发布全流程：测试环境发布支持全局队列与并发线程池、Drone 自动监控并 Promote、可拖动吸附的停靠面板与紧凑胶囊弹窗，并在重启后恢复任务；生产发布支持多套分支规则与流程节点配置、独立发布窗口、远端分支同步、版本号文件规则、合并请求创建与失败回滚，全程不依赖 AI。
- **可验证分发就绪**：正式发布流水线已接入 Developer ID Application 签名、Hardened Runtime、Apple 公证与 stapling；应用内更新在替换前使用 Security framework 校验代码签名、bundle id 与版本号（正式签名版额外锚定 Developer ID 与注入 Team ID），异常时 fail-closed；当前 Beta 在未配置签名凭据时按 ad-hoc 渠道打包，并通过预发布 ad-hoc 通道校验更新包签名。
- **代码评审加强**：合并前预览分支差异，默认进入本地「引用树」展示修改文件引用拓扑与修改方法引用树，也可切换「代码差异」按代码块平铺对比全部文件；左侧文件列表仅显示文件名并支持锚点跳转，代码文件始终排在文本类文件之前，预览窗口可双向拖动缩放。
- **精致右键菜单**：所有右键弹窗统一为圆角分组样式，带语义图标、组间分割线与蓝色/红色悬浮反馈。
- **AI 智能协助**：OpenCode GO 与 DeepSeek 官方双服务商，覆盖合并分支、合并评审、分支详情、提交详情四类场景，并实时展示额度。
- **本地优先与安全**：无账号、无遥测、无云端代理；AI Key 与 GitHub 令牌保存在 macOS 钥匙串，发送给 AI 的 diff 会先做凭据脱敏。
- **中文友好**：内置简体中文与 English，界面即时切换。

---

## 功能亮点

### 变更、Diff 与提交
- 未暂存 / 已暂存两栏文件列表，展示文件类型图标与「新增 / 修改 / 删除 / 重命名 / 冲突」状态标签；自动排除 Maven 本地仓库打包引用包（如 `~/devData/mavenrepository/...`、`.m2/repository/...`），不进入暂存/未暂存列表。
- 支持勾选文件批量暂存 / 取消暂存 / 放弃更改（带确认）；支持按 hunk 暂存、丢弃与整文件上下文。
- 统一 Diff 与并排 Diff 一键切换；unified 与 side-by-side 均按需懒渲染，大 Diff 自动截断并后台预计算布局。
- 语法高亮覆盖 Swift、Java、Kotlin、JS/TS、Python、Ruby、Go、Rust、C 系、C#、PHP、Dart、Scala、Lua、SQL、JSON、YAML、HTML/XML、CSS、Shell 等语言；统一/左右对比、提交详情、合并评审与节点修改详情等所有代码修改展示均使用 IDEA 风格关键词与属性着色。
- Markdown 文件支持 Diff / 原生渲染预览切换，工作区预览带缓存，首次打开无闪烁；预览内代码块同步语法高亮；预览工具栏与 设置 → 外观 → Diff and History 均支持页宽选择：**常规 / 超宽 / 全宽**（默认常规，居中限宽 720pt / 1080pt / 铺满可用宽度），并持久化所选页宽。
- 冲突文件左右并排对比，仅显示两侧差异；支持继续 / 中止合并、变基等操作。
- 放弃更改与 Hard Reset 支持撤销栈与文件备份恢复。
- 暂存文件或代码块后自动根据变更内容推断提交说明草案并填入提交框（不覆盖手动编辑）；提交条支持 Push changes 与快捷键自定义。

### 历史与提交详情
- 单行提交列表 + 彩色泳道提交图 + 内联分支/标签胶囊 + 相对时间。
- 未推送提交以橙色文字、浅橙行底与「未推送」标签标记；当前分支上游尚未拉取的提交以蓝色文字、浅蓝行底与「未拉取」标签标记。
- 支持只看当前分支、分页加载、作者筛选、提交说明搜索（默认最近 200 条），搜索命中内容高亮。
- 提交详情支持底部抽屉与右侧抽屉，尺寸可拖动；展示完整 SHA、父提交、作者、时间、提交说明、所属分支。
- 新增 / 修改 / 删除文件数与行统计可点击查看对应文件列表；详情弹窗提供「智能协助」标签与 AI 总结入口。

### 分支、标签与合并评审
- 本地 / 远端分支树按 `/` 分组，支持搜索、全部展开/关闭、按项目记忆多层文件夹状态；分支列的分隔线使用分支列颜色加深绘制，鼠标悬浮时淡入显示拖动块（仅拖动块可调整宽度，离开后淡出）。本地创建且远端没有对应分支的本地分支行显示「本地」徽标（悬停提示仅本地分支），远端分支保留「远端」徽标。拉取本地未推送分支（无远端跟踪）会安全跳过而不是报错；批量拉取/推送按分支汇总展示成功、跳过与失败明细，单个分支失败不会终止其余分支。
- 支持新建、切换、合并、拉取、推送、删除分支；主分支默认受保护；本地分支已合并到当前 HEAD 但 upstream 仍指向较旧提交时，`git branch -d` 的 upstream-only 拒绝会自动校验祖先关系后安全删除。未完全合并到当前分支或 upstream 的本地分支默认安全拒绝；确认弹窗提供「强制删除未合并分支」选项，失败后可在弹窗内直接勾选并重试批量/单个删除。
- 当前分支右键支持 **更新主分支并合并到当前分支**：分步弹窗先更新主分支，再确认合并来源与目标。
- 多选分支支持 **更新主分支并依次合并到所选分支**（逐分支进度）与 **批量删除本地分支**。
- 分支列支持 **一键拉取所有本地分支**（当前分支按拉取策略更新，其余分支从各自 upstream 快进且不切换工作区），并支持多选分支同时 **拉取 / 推送 / 删除**，失败结果按分支汇总展示。
- 分支列头部新增 **批量操作** 模式：开启后本地分支前显示复选框，可全选或逐项勾选，通过操作栏按钮执行 **拉取 / 推送 / 删除**；右键多选分支同样提供批量拉取与批量推送。
- 分支右键提供「发布」子菜单，包含「发布到测试环境…」「合并到发布分支…」与「一键创建发布…」，发布配置、测试发布停靠面板/胶囊及生产发布流程详见下方「发布测试与生产」。
- **错误上报与设置卡片布局**：应用内操作失败的错误弹窗（仓库/应用错误、同步失败、克隆、删除分支、合并、主分支同步、工作树、提交/分支详情、测试环境发布失败、快捷提交等）均提供「上报问题」按钮；确认前可取消不上报，上报内容自动包含详细报错、操作场景、应用与系统版本、架构、Git 版本、仓库路径、当前分支及相关上下文并对令牌等敏感信息脱敏，GitHub 令牌具备 Issues 写权限时直接创建到 `https://github.com/congfeng12/Knot/issues`，未配置令牌或权限不足时可打开浏览器预填页面手动提交。设置页各子选项内容块（如发布分支规则、发布流程节点、提交与合并请求模板、GitHub/Gitea、AI、评审分析、外观等）统一以独立卡片包裹分组内容，子项不再层层嵌套卡片。
- **合并评审引用分析性能**：引用拓扑图与修改方法引用树支持并发执行 `git grep`、文件读取与语法解析，可在 设置 → 评审分析 中调整 1–8 个并发线程（设为 1 即串行）；并发模式与串行模式的分析结果保持一致。
- **分支详情**：解析 reflog 与远端历史，展示从何分支/提交/时间切出、远端统计与合并关系，支持一键复制。
- **标签详情**：展示打标签人、时间、说明与推断所属分支。
- **合并代码评审**：当前分支右键进入，也可在搜索出的远端分支上右键将当前分支与该远端分支进行合并代码评审；确认弹窗左侧默认当前分支、右侧默认所选远端分支或远端主分支（`origin/main` / `origin/master`）；不同项目之间的评审状态相互隔离；确认后在**独立窗口**中切换为大窗口预览，不依附也不移动主窗口——点击标题区域即可单独拖动评审窗口，预览阶段可从上下左右任意边缘独立缩放，主窗口位置与尺寸保持不变。
  - 预览默认进入「引用树」模式：修改文件引用拓扑与修改方法引用树均通过本地 Git 历史与代码解析生成，**无需绑定 AI Key 或开启 AI 协助**；顶部提供「引用树 / 代码差异」切换，统一使用与首页网格/列表切换一致的胶囊分段按钮样式；
  - 修改文件引用拓扑与修改方法引用树的连接线统一采用严格水平/垂直正交路由（仅转角使用小圆角）与层级渐变配色（无箭头、无外圈光晕）；同列、循环与反向边绕列间隙布线，跨层传递引用连线穿过中间卡片时自动改走列间隙与行间隙通道避障，不绘制斜线或压在层级卡片上；选中/关联时仅通过加强颜色与线宽突出，无关连线自动淡化；选择文件（左侧文件列表或拓扑节点）时高亮对应文件、前后连接线及关联文件，上下级逐层可见且高亮强度随层级递增而衰减；文件引用关系按修改文件间的声明/引用匹配构建，忽略 import/package 行并以同文件声明优先消除同名误连，引用数按引用 token 的实际出现次数聚合；
  - 「代码差异」模式默认代码块对比并平铺展示全部文件差异，左侧文件列表仅显示文件名（悬停显示完整路径）并作为锚点点击跳转；代码文件始终排在文本/文档类文件之前，无论是否开启按关联整理；
  - 「左右对比」模式左右两列始终各占当前窗口一半，行号与修改标记固定；超长行不会撑宽整列，支持通过底部双向同步滚动条、横向触控板滑动或 Shift+滚轮同步平移左右两列，查看完整长行代码；
  - 预览窗口初始尺寸 1160×780，支持横向与纵向缩放（最小尺寸 1160×560），左侧文件列宽度保持不变，差异、引用树与文件列表随窗口高度自适应；
  - 引用分析视图支持拖拽调整：顶部修改文件引用拓扑与下方修改方法引用树之间可上下拖拽分隔条，调整不改变窗口尺寸；点击拓扑文件节点或修改方法引用树节点会打开独立的修改详情窗口（默认 840×560、最小 520×360），可拖动标题区域移动并从任意边缘缩放，切换节点时复用窗口；窗口展示路径/行号、修改与引用统计、修改方法、按声明范围过滤的语法高亮 diff 预览及「查看完整差异」入口；
  - 「按关联整理」按“新增方法 → 该方法的调用/修改 → 下一个新增方法”排序，关闭后按变更类型与文件名排序，开关切换实时刷新文件列和差异列；
  - 默认目标分支通过远端 HEAD 解析（如 `origin/HEAD -> origin/master`），避免陈旧远端分支导致文件数量异常；
  - 批量更新主分支并合并时，单个分支失败后继续处理后续分支；合并冲突提示包含冲突文件与处理建议；
  - 预览只读，不执行合并、不修改分支；
  - 可调用 AI 生成合并评审结论（需开启合并预览智能协助并绑定有效 Key；不开启时仍可使用本地引用分析）。

### 发布测试与生产

分支右键「发布」菜单提供「发布到测试环境…」「合并到发布分支…」与「一键创建发布…」；发布配置按 Git 地址区分项目独立持久化（同一仓库的 SSH / HTTPS 地址归一为同一项目），设置 → 发布 按「测试 / 生产」标签页分离，项目下拉只显示从 Git 地址解析出的仓库项目名称，后续无需重复配置，整个流程不依赖 AI。

#### 发布到测试环境
- 在 设置 → 发布 → 测试 中通过搜索弹窗选择并持久化测试分支（支持本地或远端分支，如 `origin/dev/mcp-test`），配置测试环境发布并发线程数（1–8，默认 2）；不同项目可并行执行，同一仓库任务按顺序执行，超出并发数的任务进入全局队列。
- 触发「发布到测试环境…」后不会立即执行，而是进入右下角非模态停靠面板：汇总所有项目的待开始、排队中、运行中与已完成任务，展示项目、来源/测试分支、Drone 与 Promote 信息、下一步操作、进度以及预估完成时间（基于该项目测试分支历史成功 Drone 构建的平均耗时加 Git 步骤开销，无历史时使用默认估算）。
- 点击「开始发布」或「后台执行」后依次拉取最新测试分支、将来源分支合并到测试分支并推送；开启 Drone 自动化后，只监控指定 Drone 仓库测试分支中与本次推送提交哈希一致的构建（不受同项目其他推送构建影响），打包成功后以 Promote 目标作为 Deployment 类型自动触发 Promote，并在任务中提供「打开 Drone 构建」入口。
- 面板可收起为紧凑胶囊弹窗：保留图标、项目名、状态 / 当前步骤、进度条与百分比、多任务 `+N` 标记以及预计时间；点击后以匹配几何缩放动效展开为大面板。胶囊可拖动，松开后自动吸附到左右两侧各 5 个固定点位并持久化，避免无级移动遮挡其他操作按钮。
- 进行中的测试发布任务与胶囊折叠状态、吸附位置会持久化；应用意外退出后重新打开会恢复胶囊与进度并继续监控 Drone 构建 / Promote，未完成的 Git 步骤在对应项目重新打开后继续。
- 可在 设置 → 发布 → 测试 中通过独立输入框添加或移除多个 Drone Promote 目标（自动去重，并兼容旧版逗号、分号或换行分隔配置）；配置多个目标时，测试任务卡片显示「Promote 目标」下拉选择器，未选择前不能开始；仅配置一个目标时自动使用该目标。Drone 地址、仓库、Promote 目标与访问令牌在 设置 → 发布 中配置，令牌保存在钥匙串，多个目标的选择随任务持久化。

#### 生产发布
- 同一项目可在 设置 → 发布 → 生产 中维护多套生产发布配置：每套独立包含分支前缀、基线分支、提交说明模板、合并请求标题模板与发布流程节点（最多 10 个）；配置区以圆角配置卡片列表展示名称、分支前缀 / 基线分支摘要与节点数（例如 `release/ · main · 节点 2 / 10`），以浅蓝选中态、勾选图标与悬浮反馈区分当前配置，支持新增、切换、命名与删除（带确认且至少保留一套）。
- 触发「合并到发布分支…」或「一键创建发布…」时：仅一套配置直接使用；多套配置弹出选择列表，取消不会进入发布流程；独立可移动的发布窗口按所选配置执行，固定宽度 620、最大高度 720，超出内容通过滚动查看，底部操作固定。
- 分支选择默认展示匹配前缀（默认 `release/`）的本地分支，也可切换远端分支搜索；搜索版本号（如 `1.0.50`）本地无匹配时自动切换到远端分支，远端也不存在时按配置前缀自动生成 `release/1.0.50` 等目标分支名并从基线分支创建。
- 准备发布分支前先拉取并整合远端同名发布分支的最新提交（本地落后时以远端为起点，本地已包含远端时直接沿用，分叉时先合并远端），避免远端领先导致推送被 non-fast-forward 拒绝；合并与版本修改在临时 detached worktree 中完成，不污染当前工作区；完成后推送发布分支，并按「发布流程节点」顺序执行。
- 「修改并保存版本号」节点支持 JSON / YAML / Plist 字段与正则捕获组规则：可选择当前或其他本地项目文件、拖入文件或输入绝对 / 相对路径；「框选」以代码对比同款语法高亮展示文件，框选版本号自动生成带行上下文的唯一正则规则并保存 / 恢复上次选区高亮。仓库内绝对路径映射到发布临时 worktree，其他本地 Git 项目的绝对路径文件会按其所属仓库生成发布提交并在推送前 rebase 到远端最新提交；非 Git 外部文件按规则更新并在失败时回滚；推送或更新失败时回滚外部提交、文件与发布分支。
- 「为指定项目创建合并请求」节点支持当前项目或其他已配置项目，可搜索本地 / 远端分支，也可选择 `{branch}`、`{base}`、`{version}`、`{source}` 占位符或手动输入；支持 GitHub 与自建 Gitea API，GitHub 令牌与 Gitea Access Token 在 设置 → Git 平台 中通过 GitHub / Gitea 标签页独立配置并保存到钥匙串，匹配 Gitea 地址的 HTTPS Git 操作会自动复用 Gitea Access Token，Drone 构建按钮打开 Drone 构建页面而非代码页面。

### 项目详情
- 点击工具栏项目名称，或在项目列 / 首页最近项目右键选择「查看项目详情」打开项目详情浮层（最近项目无需先打开标签页）：
  - **远端仓库**：名称、地址与公共 / 私有类型（GitHub REST API + 受限网页回退探测，带 TTL 缓存）；
  - **语言占比**：基于 HEAD 跟踪文件大小统计，彩色占比条与语言列表；
  - **贡献者**：基于 `git shortlog` 统计，展示头像、名称与提交数。

### AI 智能协助
- 设置 → **AI 协助**：
  - 支持 **OpenCode GO** 与 **DeepSeek 官方** 两个服务商，API Key 存入 macOS 钥匙串；
  - 四个独立开关：合并分支智能协助、合并预览智能协助、分支详情智能协助、提交详情智能协助；
  - 弹窗中的「智能协助」标签同时判断 **对应开关开启 + 当前服务商已绑定 Key**：灰色为未开启，紫蓝强调色为已开启；
  - AI 入口仅在对应开关开启且 Key 有效时显示（例如合并评审的「生成 AI 评审」）。
- 四类弹窗均接入真实 AI 调用：合并分支（风险检查/变更摘要/测试建议）、合并代码评审（评审结论）、分支详情（分支解读）、提交详情（提交总结），支持加载态、复制、错误重试。
- **额度面板**：打开即刷新，之后每 5 分钟自动刷新：
  - OpenCode GO：5 小时、周、月额度的消耗百分比、进度条与剩余重置时间；
  - DeepSeek 官方：剩余费用、今日消耗费用、今日消耗 token 量（本地账本 + 公开单价估算，界面标注口径）。
- 发送给 AI 的 prompt 会先经 `SecretRedactor` 脱敏（GitHub / OpenAI / OpenCode `oc_sk_` / AWS / Slack / JWT / PEM / `.env` 等凭据形状）；AI HTTP 请求使用独立会话，串行超时上限并拒绝重定向，避免 Key 被转发。

### 多项目、Worktree、菜单栏与同步
- **Worktree 管理**：Repository 菜单 / 项目详情 / 分支右键可打开「工作树」弹窗，列出主工作区与 linked worktree 的分支、路径、锁定、分离 HEAD、bare 与缺失状态；支持从现有本地分支或新建分支（可选起点）创建 linked worktree 并打开为项目标签；支持安全移除干净、未锁定工作树（不传 `--force`，不删除分支）与清理失效记录（`git worktree prune`）。分支已在其他 worktree 检出时显示可点击的「工作树」徽标并可一键打开所在工作树；目录缺失的失效记录不再占用分支，切换分支、创建工作树或 **删除分支** 时都会自动清理失效元数据，避免 `git branch -d` 报错；项目标签使用独立的工作树图标（与项目组图标区分）并显示 linked 标记；外部删除工作区后停止自动刷新并提示手动刷新或关闭。
- **Worktree 自动分组**：同一仓库（相同 common git dir）的主项目与 linked worktree 项目标签会自动整合为项目列中的可折叠分组，组标题显示仓库名与项目数量；可在 设置 → 外观 → 窗口 关闭「按仓库合并工作树」开关，关闭后各 worktree 仍保留独立工作树图标并作为独立项目显示；分组折叠状态持久化。
- **监听与刷新**：活动标签同时监听当前 worktree root、per-worktree git dir 与共享 common git dir，并过滤 `objects` / `logs` / hooks / 临时 `knot-merge-*` 等噪声事件；切回非活动标签时执行一次本地无网络刷新，避免陈旧 refs/History。
- **菜单栏 Quick Commit**：菜单栏图标可开关（默认开启）；面板直接共享当前项目 `RepoViewModel` 的暂存、提交草稿与 Amend 状态，支持提交、提交并推送、推送失败后单独重试推送；提交与推送处于同一忙碌作用域，菜单栏错误独立展示不触发主窗口弹窗；冲突文件与冲突标记文件走共享预检并引导回主窗口；关闭主窗口后仍可操作，重新打开不会重复恢复工作区。
- 左侧项目列展示所有已打开项目；支持拖动排序并显示插入指示线；直观展示当前活动项目；默认优先展示文件夹名称，当文件夹名与远端项目真实名称不一致时显示两行（下方真实项目名为更淡的次级色）；设置自定义备注名后备注名优先展示；项目列与项目详情标题同时展示根据 Git 远端地址解析出的原服务名称，便于区分 `cf_2026_q4_056` 等工作区目录。
- **项目列排序**：设置 → 外观 → 窗口 新增「项目列排序」切换：默认 **打开顺序**（保留手动拖拽排序）；可切换为 **最近文件变动**，按各项目工作区文件最新修改时间倒序排列（无文件时回退最近提交时间），时间越近越靠上，并在打开标签、窗口回到前台或文件变动时自动刷新。
- **项目组**：项目列支持新建/重命名/删除需求项目组，将多个项目归入同一需求组；项目右键通过「添加到项目组」子菜单选择目标组或移出当前组，添加后即时刷新项目与项目组层级并自动展开折叠的目标组；项目组右键支持「更新主分支并合并当前分支」，会依次更新组内每个打开项目的主分支并合并到各自当前分支，单个项目失败不中断其他项目并可重试失败项；分组支持展开/收起并持久化到本地工作区快照，仅影响项目列展示，不移动或修改磁盘项目。
- 自动 worktree 分组仅作用于未归入手动项目组的项目标签；手动分配到项目组的标签仍按项目组展示。
- 项目列与首页最近项目支持右键「查看项目详情」「设置/修改备注名」「清除备注名」；备注名按规范化仓库路径持久化并随工作区快照保留。
- 项目列「新建标签页」下方新增「克隆仓库」按钮，系统菜单栏「文件」菜单同步提供「克隆仓库…」入口。
- 项目列与最近项目记录持久化到稳定的 Application Support 快照：应用更新、重启或替换软件后仍保留已开启项目记录与最近项目，并防止重复项目进入项目列；开发与验证启动使用隔离的临时工作区，不会覆盖真实项目记录。
- 选择项目时支持多选项目目录或父目录，自动向下最多扫描 10 层子目录中的 Git 仓库（含工作树）并批量加载到项目列；加载过程显示平滑进度弹窗，已打开的项目自动跳过，不会重复添加。
- 跨标签页状态按仓库隔离：Changes 批量选择、Push after commit 等状态分离并随同仓库 Changes/History 切换保留；切换标签自动关闭 App 级分支/合并 Sheet；设置偏好同步应用到全部已打开标签；并发打开/克隆不会静默丢弃。
- 首页最近项目支持卡片 / 列表展示、多选删除与最近打开时间排序；备注名优先展示，右键可查看项目详情或设置备注名。
- 最小窗口布局：主窗口缩至 1080×680 时项目列保持固定宽度且内容完整；首页与仓库视图共享剩余宽度，不再因子视图最小宽度将项目列挤出裁切。
- Fetch / Pull / Push 工具栏按钮带进度浮窗，Git 进度通过流式 stderr 实时更新；克隆仓库同样显示带阶段、百分比、当前进度行、取消/重试与成功/失败动效的进度弹窗；后台自动刷新与外部文件变化快速感知（`.git` 变化触发全量刷新，工作区变化轻量 status 刷新）；离线回退保留已加载 History 分页；HEAD/引用变化自动重载首页历史（包括其他分支与远端引用的新提交），应用回到前台时自动补齐本地刷新。
- 拉取支持 Merge / Rebase / Fast-forward only 策略选择；非当前分支拉取先更新远端跟踪引用，避免 non-fast-forward 失败。
- 应用内更新：自动/手动检查 GitHub Releases，弹窗提示、进度条下载、解压校验并自动重启；更新前显式保存项目会话快照；GitHub API 限流时自动回退到 Releases Atom 源，避免 403 导致检查失败；替换应用前使用 Security framework 校验候选包代码签名完整性、bundle id 与版本号——正式签名版本额外锚定 Developer ID 与注入 Team ID，ad-hoc Beta 预发布版本走无 Team ID 的受限校验，拒绝未签名或篡改的候选包，任何缺失或异常均 fail-closed 并提示打开发布页面手动安装。

### 外观、设置与安全
- 浅色 / 深色 / 跟随系统外观；项目列与分支列、Changes、Diff 统一浅蓝灰视觉与柔和分割线。
- 所有右键菜单统一为圆角分组弹窗：语义图标、组间分割线、普通项蓝色悬浮、删除等危险项红色文字与红色悬浮，支持点击外部或 Esc 关闭。
- 统一 DesignSystem 设计令牌：语义字体/圆角/阴影/动效参数、自适应深浅色板（AI/语言/文件/作者），四类详情浮层、错误卡、关闭按钮、弹窗表面与输入框保持一致；动效支持 Reduce Motion 自动降级。
- 分段切换按钮统一为胶囊样式：首页网格/列表切换、合并评审引用树/代码差异及左右/代码块对比、Diff/预览切换、设置页外观/语言/提交详情与 AI 服务商选择共用 `KnotSegmentedControl`。
- 界面语言即时切换；可录制与清除操作快捷键；工具提示延迟可配置；弹窗统一加载进度条与文字关闭按钮。
- 支持全局与项目级 Git 身份覆盖；设置中获取 Git 身份时会并发探测本地 Git 身份（当前项目/全局/本机配置）与所有已配置的 GitHub / Gitea 令牌账号，并将各身份分开展示、可单独点击「使用」填入；仅当本地与令牌身份都未获取到时显示异常原因及问题上报入口；支持 GitHub 令牌验证与本地诊断日志。
- 无账号体系、无遥测；凭据保存在系统 Keychain / credential helper / ssh-agent。

---

## 下载与安装

前往 [GitHub Releases](https://github.com/congfeng12/Knot/releases) 下载最新 Beta 版本：

- `Knot-0.8.4-beta-macOS.zip`：解压后直接运行 `Knot.app`；
- `Knot-0.8.4-beta.dmg`：打开磁盘映像，将 Knot 拖入窗口内的 Applications 文件夹即可安装；
- `SHA256SUMS.txt`：发布包校验和。

> 当前 0.8.4 Beta 为 ad-hoc 签名版本（未配置 Apple Developer 签名凭据时的 Beta 通道构建）：首次打开若被 Gatekeeper 阻止，请在「系统设置 → 隐私与安全性」中允许，或右键选择「打开」。后续 1.0 正式版将切换为 Developer ID Application 证书签名、Hardened Runtime、Apple 公证与 stapling；从 ad-hoc Beta 升级时，macOS 可能因签名身份变化重新询问文件/文件夹/通知等 TCC 权限，如钥匙串中旧版保存的 GitHub 令牌或 AI Key 访问被拒绝，请在设置中重新授权或重新输入凭据，不会静默清除本地数据。

**系统要求**：macOS 14 Sonoma 及以上，系统已安装 `git` 命令行工具（可通过 Xcode Command Line Tools 安装）。

---

## 从源码构建

```bash
# 构建调试产物
make build

# 运行 1398 项自检（无 XCTest 依赖）
make test

# 组装本地开发用 ad-hoc 签名 build/Knot.app
make app

# 构建并打开应用
make run
```

> 本地 `make app` 未设置 `SIGN_IDENTITY` 时使用 ad-hoc 签名，仅供开发与 Beta 验证使用。正式发布由 `scripts/sign-and-notarize.sh` 在临时 keychain 中导入 Developer ID 证书与公证凭据，按 Release 配置构建、签名（Hardened Runtime + timestamp + `Resources/Knot.entitlements`）、公证并 stapling `.app` 与 `.dmg`，最后生成 zip 与 `SHA256SUMS.txt`；正式发布（非预发布 tag）缺少凭据时 fail-closed，不降级发布 ad-hoc 包。
>
> Release workflow 需要配置的 GitHub Actions secrets（值仅保存在仓库/环境 secrets 中）：`APPLE_TEAM_ID`、`DEVELOPER_ID_APPLICATION_IDENTITY`、`DEVELOPER_ID_APPLICATION_P12_BASE64`、`DEVELOPER_ID_APPLICATION_P12_PASSWORD`，以及 App Store Connect API Key 三元组 `APPSTORE_CONNECT_API_KEY_ID` / `APPSTORE_CONNECT_API_ISSUER_ID` / `APPSTORE_CONNECT_API_PRIVATE_KEY_BASE64`（或 `NOTARY_APPLE_ID` / `NOTARY_APP_SPECIFIC_PASSWORD`）。预发布 tag（`-beta` / `-alpha` / `-rc`）在未配置完整签名凭据时由 workflow 以 `CONFIG=release make app` 构建并按 ad-hoc 渠道打包；配置完整凭据时自动走签名与公证流程。

> 项目统一使用 `--build-system native`（`Makefile` 与 `scripts/build-app.sh` 内已固化），避免部分仅安装 Command Line Tools 的环境解析 SwiftPM 配置异常。

### 常用环境变量（Debug）

```bash
KNOT_OPEN_REPO=/path/to/repo ./build/Knot.app/Contents/MacOS/Knot  # 启动时直接打开仓库
KNOT_UI_STATE=history|commit|commit-detail|project|branch-detail|main-sync|merge-review|diff
KNOT_DEBUG=1 ./build/Knot.app/Contents/MacOS/Knot                  # 输出跟踪日志
KNOT_SIMULATE_NO_GIT=1 ./build/Knot.app/Contents/MacOS/Knot        # 模拟系统缺少 git
OPENCODE_GO_API_KEY=... make test                                  # 额外运行 OpenCode GO 真实接口检查
```

---

## 项目结构

```text
Knot/
├── Sources/
│   ├── GitKit/            # git 子进程、状态/日志/Diff/Ref 解析、写操作、Worktree、分支详情、合并评审重排、仓库摘要
│   ├── RepoKit/           # RepoSession actor、快照、FSEvents 监听、提交图、Quick Commit 结果模型、提交说明推断与分页
│   ├── PlatformKit/       # Keychain、敏感信息脱敏、更新签名校验、AI HTTP 客户端与响应限额读取
│   ├── DesignSystem/      # 颜色、字体、动效、圆角、阴影与胶囊按钮等设计令牌
│   ├── Knot/
│   │   ├── State/         # AppModel、RepoViewModel、AI 协助、项目会话备份、最近项目、更新检查
│   │   └── Views/         # 侧栏、Changes、History、合并评审、Worktree、菜单栏 Quick Commit 与各类详情弹窗、AI 设置与浮层
│   └── KnotSelfTests/     # 无 XCTest 依赖的可执行自检套件
├── Resources/             # Info.plist、AppIcon.icns、Knot.entitlements、中英文本地化资源
├── docs/screenshots/      # README 界面截图
├── scripts/               # 打包、Developer ID 签名/公证、本地化检查、样式检查与 UI 像素比对脚本
├── .github/workflows/     # CI 与 Release 流水线
├── Package.swift
├── Makefile
└── LICENSE
```

---

## 技术架构

| 层 | 选型 |
|---|---|
| 语言 / UI | Swift 6，SwiftUI 搭壳 + AppKit 承载高密度视图与原生窗口行为 |
| Git 引擎 | 系统 `git` CLI 子进程（唯一读写引擎），继承 hooks / LFS / 签名与 credential helper |
| 会话与并发 | 每个仓库一个 `RepoSession` actor；读操作并行，写操作经 `AsyncGate` 串行化并支持取消 |
| 文件监听 | FSEvents + 路径分类：活动标签监听当前工作区、per-worktree git dir 与共享 common git dir；工作区轻量 `git status` 刷新，关键 Git 元数据变化触发 metadata 刷新，过滤 objects/logs/临时 merge worktree 噪声 |
| 数据与统计 | `RepositorySummary` 并发读取；分支详情基于 reflog 与图距离推断；磁盘摘要缓存按 HEAD 键控 |
| AI 能力 | `AIClient`（OpenCode GO / DeepSeek 官方）+ Keychain 密钥 + 凭据脱敏 + 额度解析 + 本地用量账本 |
| 凭据与安全 | 系统 credential helper / ssh-agent；GitHub 与 AI 令牌存 Keychain；Git/AI 日志统一脱敏；更新包换包前 Security framework 校验代码签名、bundle id、版本号与正式版注入 Team ID，异常 fail-closed |
| 分发 | `scripts/build-app.sh` 组装并签名 `.app`；`scripts/build-dmg.sh` 生成拖拽安装 DMG；`scripts/sign-and-notarize.sh` 完成 Release 配置构建、Developer ID 签名、公证、stapling、zip/DMG 与校验和 |

### 设计要点
- **Git 只走子进程**：与终端行为一致，兼容自定义 Git 配置与 hooks。
- **写操作串行化**：同一仓库写操作通过 `AsyncGate` 串行，避免 `index.lock` 竞争与 actor 重入交错。
- **加载有上限**：历史、标签、分支详情、AI 请求均有限流/超时/输出截断或字节上限，大仓库仍可快速响应。
- **项目态可靠持久化**：项目列与最近项目除 UserDefaults 外落盘到 Application Support 快照，更新/替换应用后不丢失。
- **AI 安全边界**：仅用户点击时发送数据；发送前脱敏；Key 不入日志、不进 UserDefaults、不随安装包。

---

## 测试与质量

```bash
make test                              # 1398 项自测：Git / 会话 / Worktree / Quick Commit / 更新签名校验 / 解析器 / 合并评审 / 发布分支 / AI 协议与溢出安全
python3 scripts/check-style.py         # 空白字符、冲突标记与高风险 Swift 构造检查
python3 scripts/check-localization.py  # 1215 个用户文案键的中英文覆盖检查
```

- 设置 `OPENCODE_GO_API_KEY` 后，`make test` 会额外执行真实 OpenCode GO 额度、模型目录与聊天接口检查。
- CI（`.github/workflows/ci.yml`）在每次 push / PR 时执行构建、自测、样式与本地化检查；推送 `v*` 标签会触发 `release.yml` 自动构建 `.zip` / `.dmg` 并创建 GitHub Release。

---

## Roadmap

- [x] **M0** 技术验证：git 子进程、输出解析、hunk patch、FSEvents 监听
- [x] **M1** 骨架：仓库打开、变更、Diff、提交、分支与同步、提交图、克隆/初始化、⌘K
- [x] **M2** 界面重做：对标 Nimble 的侧栏 / 工具栏 / History / Changes / 设置，多语言
- [x] **0.3.x Beta**：项目详情、提交详情增强、多选放弃更改、多标签恢复、分支详情、语言统计、DMG 安装界面、冲突左右对比、快捷键、应用内更新、标签详情等
- [x] **0.4.0 Beta**：M3 稳定性与性能优化第一阶段、撤销栈、并发刷新与取消、提交图索引
- [x] **0.4.1 Beta**：性能优化第二批（mergeRecords 图化、CommitOrigin 缓存、summary 磁盘缓存、未拉取/未推送标记、分支搜索隔离等）
- [x] **0.4.2 Beta**：多选分支更新主分支并逐分支合并、批量删除本地分支、提交说明推断、历史状态视觉强化
- [x] **0.5.0 Beta**：合并代码评审与 AI 智能协助、AI 设置/额度面板、项目列持久化与去重、性能与闪退风险修复
- [x] **0.5.1 Beta**：合并代码评审全文件平铺预览与关联整理优化、批量合并失败续跑与冲突提示、统一分组右键弹窗、开发验证工作区隔离
- [x] **0.5.2 Beta**：合并代码评审文本文件后置与文件名简化、可缩放预览窗口、按远端 HEAD 解析默认目标分支
- [x] **0.5.3 Beta**：分支列拖动块、项目列/详情展示原服务名称、检查更新限流自动回退 Releases Atom 源
- [x] **0.5.4 Beta**：分支列悬浮拖动交互完善、Releases Atom 解析与 Release 构建稳定性修复
- [x] **0.5.5 Beta**：项目选择多选导入、父目录子项目批量加载、已导入项目去重与加载进度弹窗动效
- [x] **0.6.0 Beta**：全局 UI 一致性与动效体系重构、DesignSystem 语义令牌与 Reduce Motion、详情浮层/错误态/表单统一、跨标签页状态隔离与功能逻辑加固
- [x] **0.6.1 Beta**：合并评审引用拓扑/引用树本地分析、节点修改详情弹窗、引用关系与计数修复、预览窗口与分栏缩放、克隆实时进度弹窗、项目列备注与项目详情、最小窗口布局修复
- [x] **0.7.0 Beta**：原生 Worktree 管理、菜单栏 Quick Commit、项目列项目组、历史刷新修复、本地分支删除修复、菜单栏启动白屏修复与项目组图标统一
- [x] **0.7.1 Beta**：项目组右键子菜单与分组层级即时刷新、折叠组自动展开、合并评审引用拓扑/关系树连线样式统一并移除选中光晕
- [x] **0.7.2 Beta**：合并评审引用拓扑连线严格水平/垂直正交路由（修复同列/循环边斜线），关系树画布实时视口修复连线裁剪中断
- [x] **0.7.3 Beta**：合并评审左右对比等宽填充与同步横向滑动、独立可移动缩放评审窗口（修复预览约束崩溃）、ad-hoc Beta 更新校验与失效 worktree 占用清理
- [x] **0.7.4 Beta**：同仓库 worktree 项目自动分组与设置开关、项目列按最近文件变动排序、分支批量操作与一键拉取所有本地分支、Markdown 预览页宽（常规/超宽/全宽）、失效 worktree 批量删除修复
- [x] **0.7.5 Beta**：本地分支删除确认新增「强制删除未合并分支」选项与失败后弹窗内重试，保留主分支、当前分支与有效 worktree 保护
- [x] **0.7.6 Beta**：修改方法引用树滚动视口跟随真实滚动偏移，修复滚动后连线被裁剪缺失与下方节点不显示
- [x] **0.7.7 Beta**：引用拓扑跨层连线避障绕行、全部代码修改展示接入 IDEA 风格语法高亮并扩展语言支持、节点详情独立可拖动缩放窗口、修复 ad-hoc Beta 移除 AI Key 的 -34018 钥匙串授权错误
- [x] **0.8.0 Beta**：发布分支与一键创建发布、最多 10 个流程节点、测试环境全局队列与 Drone 自动 Promote、Gitea HTTPS 鉴权与双平台设置、应用内问题上报、YAML 高亮、Git 身份分开展示、Maven 引用包过滤、独立发布窗口与启动项目列一次性恢复
- [x] **0.8.1 Beta**：发布流程节点类型分色与扁平胶囊样式、测试环境多 Promote 目标选择与持久化、左右对比固定中间分割线与同步横向平移
- [x] **0.8.2 Beta**：同一项目多套生产发布配置与触发选择、父目录递归扫描最多 10 层及嵌套 worktree 加载、修复项目组拖动放置后位置线残留
- [x] **0.8.3 Beta**：重新设计多发布配置设置界面，配置卡片列表展示名称、分支前缀、基线分支与节点数，统一新增/删除/命名操作并适配浅色与深色主题
- [x] **0.8.4 Beta**：发布测试 Promote 目标支持多个独立输入框（动态添加 / 移除、旧分隔格式自动拆分），补充 README 发布测试与生产章节、界面预览及虚拟项目截图
- [x] **M3** 稳定性：冲突处理、撤销栈、大仓库性能基准、同步边界情况
- [ ] **1.0**：配置 Apple Developer 分发凭据后通过 `v1.0.0` 标签完成 Developer ID 签名、公证与干净机升级验收（0.7.x Beta 功能已包含）

---

## 参与贡献

欢迎通过 GitHub Issues 反馈问题与讨论需求。提交代码前请确保：

```bash
make build
make test
python3 scripts/check-style.py
python3 scripts/check-localization.py
```

均通过后再发起 Pull Request。

---

## 许可证

本项目基于 [Apache-2.0](LICENSE) 许可证开源。
