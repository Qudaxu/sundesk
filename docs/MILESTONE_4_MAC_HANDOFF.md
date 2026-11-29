# M4 Mac Agent 交接

> 日期：2026-11-29
> 目标：继续 Mac 端 M4 收尾，并完成双端有效 Pro 授权联调。不要重做已通过的 Windows 工作。

## 先读这些权威资料

1. `AGENTS.md`：GPL 隔离、原子配置、日志脱敏和 Mac B2 安全边界。
2. `docs/MILESTONE_4_HANDOFF.md`：§6 是最新验收状态；§6.2 列出待办，§6.3 是刚完成的 Windows Moonlight 修复。
3. `docs/MILESTONE_4_PLAN.md`：§5 共享向量、§7 DoD、§8 已定稿门控与向导决策。
4. `docs/PROTOCOL.md` §3/§6 与 `packages/protocol-schemas/license.schema.json`：配对下发及授权格式。

## 当前状态

- Mac 既有基线为 `SunDeckCoreTests` 58/58、`SunDeckCLITests` 3/3；本轮未修改 Mac 源码，也未重新运行 macOS 测试。
- Windows 已修复 MSVC 默认 `Clock` 实参编译错误，并修复自定义安装路径 Moonlight 识别、路径持久化/手动选择及向导第 2 步显式确认。最终完整构建和 CTest **39/39** 通过，实际 WebView2 交互已验证。
- 双端运行态仍使用相同的默认占位 Ed25519 公钥；测试私钥、原始 License、Token、PIN 和本机连接信息均不写入交接文档。
- Free 默认全开是定稿的软门控预览策略，不是验签失效；但严格门控尚未覆盖全部运行路径。

## Mac 端下一步（按优先级）

1. **补齐向导跳过语义**：`OnboardingWindow.swift` 目前只有“完成并记住选择”写入完成标记。按 plan §8 增加明确跳过并阻止再次自动弹出，补 UI 状态/委托回归测试。
2. **修复全新安装回滚**：`SunshineConfigManager.swift:197-225` 在原配置不存在时把修改后的内容保存成备份，导致 `restoreFromBackup()` 无法恢复初始状态。选择并测试一种明确语义：回滚时删除本次新建配置，或全新场景不提供回滚；不得破坏既有配置的原子备份/替换路径。
3. **落实 Mac 严格门控**：`SUNDECK_ENFORCE_LICENSE=1` 时，启动默认模式、菜单切换和快捷键切换都不能让 Free 重新启用 Pro UU 键位。不得改动已验证的 B2 `CGEventTap` 安全机制；默认软门控行为保持不变。Windows 图片/文件入口的同类问题仍记录于总交接文档，可由后续 Windows agent 接续。
4. **补全 V1–V7 共享矩阵**：重点补齐 87 字符签名、非法 JSON、缺失必填字段和双端额外未知字段；保持与 Windows fixture 字节级一致。
5. **完成真实 Pro 下发 DoD**：双端临时使用相同 RFC 8032 测试公钥，Mac 导入 V1 后由 Windows 通过 pair/status 同步，确认独立验签、来源 `mac_sync` 和无 Mac 连接重启后的 DPAPI 恢复。结束后恢复双端默认占位公钥并重跑完整测试。

## 验证与收尾

- Mac 标准门禁：运行 `./scripts/build-mac.sh`，报告最新 Swift 测试总数及 `.app` 组装结果。
- 配置测试使用临时目录；真实 `sunshine.conf` 操作必须保留 `.bak`、同目录临时文件、`fsync` 和 `rename(2)`。
- 若改共享协议或向量，通知 Windows agent 重跑 `scripts/build-win.ps1` 全量构建。
- 完成后更新 `docs/MILESTONE_4_HANDOFF.md`，只保留仍真实存在的限制，不宣称未实测项目已通过。

## Suggested skills

- `diagnosing-bugs`：先复现并最小化向导、回滚或授权联调问题，再修复。
- `tdd`：先为跳过、全新安装回滚和严格门控补失败测试。
- `code-review`：收尾时按 Standards / Spec 双轴检查，尤其核对 Mac B2 与配置安全红线。
- `neat-freak`：最终同步代码、测试计数和交接文档，清理临时公钥及测试产物。
