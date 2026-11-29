# SunDeck Milestone 2 阶段交接：真机输入集成阻断

> [!NOTE]
> **后续进展更新（2026-11-28）**：经 `docs/MILESTONE_2_INPUT_RESEARCH.md` 调研与本机真机探针实测，M2 输入集成架构已正式定型为 **方案 B2**（Mac 端 `apps/mac-companion` 原生 `CGEventTap` 键位引擎 + 远程光标防消失守护），具体分工与新验收步骤见 `docs/MILESTONE_2_PLAN.md` §6。以下内容保留作为此前 Windows 侧阻断排查的历史记录。

> 生成时间：2026-11-28 10:47（Asia/Hong_Kong）
> 仓库基线：`main` / `6b9ed85`
> 读者：在**另一台机器**上接续工作的新 Agent
> 当前结论（历史快照）：**代码实现与自动化测试已完成，但原 Windows 侧输入方案未通过 M2 真机 DoD，已转向方案 B2。**

## 1. 当前状态摘要

- `apps/win-companion` 的 M2 代码、React 设置页、构建脚本和 Catch2 测试已存在。
- 恢复后的诊断基线已成功完成前端构建和 MSVC Release 编译；Catch2/CTest **59/59 通过**。
- 真机测试证明当前 Moonlight 输入边界不满足 DoD。已试方案及排除证据集中在 `docs/MILESTONE_2_PLAN.md` §4.2 的阻断记录中，**不要重复这些失败实验**。
- 本轮所有失败候选均已撤回；没有遗留 Raw Input 诊断窗口、同步消息候选、原始触发键保留分支或 `[DEBUG-ctrl01]` / `[DEBUG-raw01]` 探针。
- 当前保留的是诊断基线，不是可用修复。`apps/win-companion/src/hook/KeyInjector.hpp` 也明确标注了这一限制。
- **没有 commit，也没有 push。** 任何早期“代码已完成、只待验收”的说法均已过期，以本文和 §4.2 阻断记录为准。

## 2. 权威资料与阅读顺序

1. `AGENTS.md`：GPL 隔离、依赖白名单、Windows 钩子线程与防卡键铁律。
2. `docs/SunDeck_PRD.md` §6.2、§7：M2 功能规范和 DoD；§6.2 同时记录了当前真机阻断。
3. `docs/MILESTONE_2_PLAN.md` §2、§4.2、§5：既有架构、手工验收步骤、已确认决策；§4.2 是本轮失败方案的排除清单。
4. `packages/protocol-schemas/keymap.schema.json`：键位配置 Schema。
5. 本文仅补充会话现场和后续入口，不复制上述规范内容。

## 3. 已实现内容与验证边界

主要实现位置：

| 内容 | 路径 |
|---|---|
| 纯 C++20 键位状态机 | `apps/win-companion/src/keymap/KeymapEngine.cpp` |
| 配置加载、校验与原子保存 | `apps/win-companion/src/keymap/KeymapConfig.cpp` |
| 低级键盘钩子与焦点生命周期 | `apps/win-companion/src/hook/KeyboardHookService.cpp` |
| 当前混合投递基线及阻断说明 | `apps/win-companion/src/hook/KeyInjector.hpp` / `.cpp` |
| 引擎回归测试 | `apps/win-companion/tests/KeymapEngineTests.cpp` |
| 配置与脱敏测试 | `apps/win-companion/tests/KeymapConfigTests.cpp`、`RedactorTests.cpp` |
| 构建入口 | `scripts/build-win.ps1` |

验证边界：

- 单元测试覆盖引擎判定、配置和脱敏，**不能模拟 Moonlight 自身的输入捕获、Windows Shell 热键抢占或真实远端 Command 行为**。
- 真机已确认：普通 Windows 记事本中的 Ctrl+A 正常，同一物理按键在 Moonlight 聚焦时进入异常路径。详细证据见 §4.2。
- 鼠标相关现象没有形成独立、已验证的修复结论；不要把某次失败候选中的鼠标表现当作修复证据。
- M3/M4 范围目录仍保持原样，没有开始剪贴板、同步、授权等功能。

## 4. Git 与同步现场（新机器必读）

当前仓库不是“只有少量已跟踪文件修改”的状态：

- 多个已有文件被修改，包括构建脚本、主程序、PRD 和 M2 计划。
- `apps/win-companion/src/`、`tests/`、`frontend/` 中大量核心源码仍是 **untracked**。
- 本交接文档也是新增未提交文件。

因此：

- **不能只复制 `git diff`，也不能只提交已跟踪修改**，否则新机器会缺少引擎、钩子、测试和前端源码。
- 如需同步当前阻断现场，应由用户明确决定是否建立 WIP/快照提交或完整文件包；不要用“M2 已完成”的提交语义包装当前状态。
- 同步后先运行 `git status --short`，确认上述新文件实际存在。
- `build/`、`node_modules/`、前端 `dist/` 和 WebView2 用户数据不是源码交付物，不需要同步；在新机器重新构建。

## 5. 在新机器重建

前置依赖以 `apps/win-companion/vcpkg.json`、`frontend/package.json` 和 `scripts/build-win.ps1` 为准；不要沿用旧机器的 vcpkg 绝对路径。

当前脚本需要从 `apps/win-companion` 作为工作目录调用。直接从仓库根目录运行曾因 `cmake --preset` 找不到 `CMakePresets.json` 而失败；本轮没有修改这一构建脚本行为。

```powershell
cd apps\win-companion
powershell -NoProfile -ExecutionPolicy Bypass -File ..\..\scripts\build-win.ps1 -VcpkgRoot <你的-vcpkg-根目录>
```

也可在构建后单独复跑：

```powershell
ctest --test-dir build --output-on-failure
```

本次恢复基线的最终记录：前端 TypeScript/Vite 构建成功、Release 编译成功、CTest **59/59 通过**、`git diff --check` 通过。该记录不表示真机 DoD 通过。

## 6. 下一步建议

先解决输入集成架构，再恢复常规验收；不要继续微调已经正确的引擎规则。

### 可评估但尚未批准或验证的方向

- **Mac 端辅助转换原型**：Windows 使用不具本地系统含义的保留键作为 Command 标记，Mac Companion 再通过 macOS 事件 API 转换。目标是同时避开 Moonlight 捕获冲突和 Windows Shell 抢占。
- 该方向会新增 macOS 事件拦截、权限和生命周期要求，超出当前“仅 Windows 改动”的 M2 实施范围。应先做最小原型和设计评审，不能直接视为既定方案。
- 另一条路径是调研 Moonlight 官方是否已有或计划提供原生键位映射/公开输入接口。遵守 `AGENTS.md`：不得下载、引入或修改其源码，不得注入 DLL，也不得捆绑修改版二进制。

### 任何后续候选的最低验收要求

- 重新执行 `docs/MILESTONE_2_PLAN.md` §4.2 的全部 DoD，而不是只看引擎输出日志。
- 同时验证本地 Shell 不被触发、Mac 功能准确、失焦无卡键、鼠标行为无回归。
- 使用本地可撤销的空白文本草稿，不要在聊天、发送框、终端或含现有内容的文档中试验。
- 若改动引擎，先在与真实调用方式一致的接缝添加回归测试；若缺陷位于 Moonlight/Win32 集成层，必须保留真实 A/B 验证，不能用纯单元测试代替。

## 7. Suggested skills

- `diagnose`：继续排查输入链路时使用，维持可重复反馈回路，避免凭熟悉错误直接下结论。
- `prototype`：用于最小化验证 Mac 辅助转换或其他新输入架构，先证明链路再改正式实现。
- `research`：仅针对 Moonlight 官方文档和 Windows 官方 API 资料调研能力边界，仍受 GPL 隔离约束。
- `tdd`：引擎或协议行为确定后，用测试先行固化状态机和松键语义。
- `code-review`：真机 DoD 最终通过后、提交前，对照 `AGENTS.md` 和 M2 范围审查。
- `handoff`：下次交接时更新现场状态，特别检查未跟踪源码和真机验证结论。

---

本文基于实际会话状态生成；没有假定任何未执行的真机测试已经通过。
