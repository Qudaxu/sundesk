# #11 实施前基线

## 可复现的起点

2026-12-12 通过 `git fetch origin main` 核对主线。集成分支从 `0b4508a0f69db07203ddabf1dd0a2f818a90e453` 干净检出。原工作区 main 在 `6090ab04a0471eab90023c3d26c71e8155dce2d2`，落后 `4b0784c` 和 `0b4508a`。可运行 `git diff --stat 6090ab0..0b4508a` 核对 Windows 语言回退、计算机名称、前端测试和发版计划的差异。

原工作区有 11 项修改、1 项删除和 9 个未跟踪文件。已在仓库外独立保存基线 SHA、状态清单、二进制补丁、已删除的 file-transfer.schema.json 原件和未跟踪文件归档。用临时 Git 索引从原工作区基线应用补丁，与工作区比对无差异，解包后逐文件核对未跟踪内容，并校验 SHA-256 清单。恢复时在 6090ab0 的另一个干净检出内运行 `git apply /path/to/tracked.patch`，再解开 untracked.tar.gz。单独找回删除项可解开 deleted.tar。不要直接覆盖原工作区。

仅纳入原工作区的[术语表](../../GLOSSARY.md)及 [ADR-0001](../adr/0001-host-anchored-licensing-and-controller-owned-session-ui.md)。协议、设计和 Schema 草案保留在备份中。旧版行为以基线提交为准。

## 唯一设计交接

本地分支 `codex/prototype-sundeck-v2` 的 `657d87b047101cbe6a6082adc1d9c98b26592ceb` 可读。复核命令如下。

```sh
git show 657d87b047101cbe6a6082adc1d9c98b26592ceb:apps/win-companion/frontend/src/prototype/Studio.tsx | shasum -a 256
```

结果为 `31c2799952a62ff8050cb75a2909debb6b1aae0b7fbd8551b1efc819194391de`。核对 screens 顺序与 screen === 2 分支，只有 Windows 主控台为 B，首次连接、Mac 引擎中枢、串流与控制坞、双栏文件传输器为 A。原型数据、场景选择和模拟动作仅供评审。缺少该本地提交时须先取回指定对象。

## 修订记录

来自 GitHub Issue.userContentEdits 的完整正文，按 UTF-8 原样保存。仅最新一版用于实施。前两版只作历史追溯，所有被替代的容量、交互和原型引用均失效。

| UTC | 正文 | SHA-256 |
|---|---|---|
| 2026-12-11T14:52:49Z | [第 1 版](archive/issue-11-r1.txt) | `9f900cf4fab2e2a6e077fe357a8869832db9a4ea7ae036a393ade00c7d25eb6d` |
| 2026-12-12T03:46:50Z | [第 2 版](archive/issue-11-r2.txt) | `b9d801906df75b54d5406da5fd962f66236f85143cb3a3904536727bc2c043d2` |
| 2026-12-12T04:21:01Z | [第 3 版](archive/issue-11-r3.txt) | `37b35fa0cc3fbae8282906046fbecca42794ecdb33ac32b66e48248b8ac4a48f` |

## 原决策索引

以 [#11](https://github.com/Qudaxu/sundesk/issues/11) 对原决策的修订为准。

- [#1 V1 发包前产品收敛与多端演进寻路地图](https://github.com/Qudaxu/sundesk/issues/1)
- [#2 Mac 受控基座极简菜单栏与引擎中枢信息架构定型](https://github.com/Qudaxu/sundesk/issues/2)
- [#3 控制伴侣悬浮控制坞与主控台的菜单收敛、剪贴板归位及引擎价值归因设计](https://github.com/Qudaxu/sundesk/issues/3)
- [#4 控制端双栏双向文件传输器的交互模型与全屏窗口层级定义](https://github.com/Qudaxu/sundesk/issues/4)
- [#5 远端文件系统浏览与任意目标路径双向传输协议规格](https://github.com/Qudaxu/sundesk/issues/5)
- [#6 Moonlight iOS 开源许可证、App Store 分发合规性与现有 iPad 办公操控机制调研](https://github.com/Qudaxu/sundesk/issues/6)
- [#7 Mac 控 Mac 场景下原生高性能屏幕共享与 Moonlight macOS 能力对比调研](https://github.com/Qudaxu/sundesk/issues/7)
- [#8 iPad 与移动端远程办公操控产品策略及 V1 协议预留决策](https://github.com/Qudaxu/sundesk/issues/8)
- [#9 Mac 控制伴侣（Mac 控 Mac）立项必要性与产品形态决策](https://github.com/Qudaxu/sundesk/issues/9)
- [#10 Mac 引擎中枢与控制端双栏文件传输器的可交互视觉原型比选](https://github.com/Qudaxu/sundesk/issues/10)
