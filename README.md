# Knot

**A fast, native, open-source Git client for macOS.**<br>
一个用 Swift + SwiftUI/AppKit 打造的开源 macOS Git 客户端。

> 状态：**早期规划** — 技术可行性研究已完成，正在准备 PoC。

## 为什么做 Knot

现有 macOS Git 客户端要么依赖 Electron（内存占用高、启动慢），要么闭源；开源的原生方案（GitUp、GitX 等）交互与功能多年未更新。

Knot 想补上这个空档：

- **100% 原生**：Swift 6 + SwiftUI/AppKit，不内嵌浏览器引擎；
- **键盘优先**：⌘K 命令面板覆盖全部 Git 动作，支持 hunk / 行级暂存；
- **本地优先**：无账号、无云端代理，仓库永远在本机，凭据只进 Keychain；
- **开源可审计**：Apache-2.0，可自行构建、可企业内部分发；
- **中文友好**：从第一天就做中文界面与文档。

## 技术路线（拟）

| 层 | 选型 |
|---|---|
| 语言 / UI | Swift 6，SwiftUI 搭壳 + AppKit 承载高密度视图（NSTableView / NSOutlineView / NSTextView） |
| Git 引擎 | 系统 `git` CLI 子进程（唯一写入引擎），预留 libgit2 只读加速层 |
| 文件监听 | FSEvents + DispatchSource |
| 凭据 | Keychain + 系统 credential helper / ssh-agent |
| 更新 / 分发 | Sparkle 2（EdDSA）+ Developer ID 公证直发（不上 Mac App Store） |
| 许可证 | Apache-2.0 |

完整的对标拆解、引擎选型、性能实测、风险矩阵与 PoC 计划见 **[docs/技术可行性分析.md](docs/技术可行性分析.md)**。

## 进度

- [x] 技术可行性分析 — [docs/技术可行性分析.md](docs/技术可行性分析.md)
- [ ] M0 技术 PoC：引擎吞吐 / Diff 与行级暂存 / 提交图 / Quick Commit / 签名与公证
- [ ] M1 骨架：打开仓库、变更与历史、⌘K 骨架、可签名分发
- [ ] M2 MVP：暂存、提交、Diff、分支、同步、克隆
- [ ] M3 Beta：提交图、撤销栈、冲突基础处理、中文
- [ ] M4 1.0：AI 提交信息、GitHub/Bitbucket/Linear 集成、Worktree、菜单栏

## 参与贡献

项目处于早期阶段，欢迎通过 Issue 讨论需求与技术方案。贡献指南与开发环境说明将在 M0 之后补充。

## 许可证

[Apache-2.0](LICENSE)
