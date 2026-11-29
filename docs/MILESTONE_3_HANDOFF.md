# SunDeck Milestone 3 交接：Windows Phase 2 & 3 已完成开发与功能验证

> **更新日期**：2026-11-29
> **适用分支**：`main`
> **当前状态**：Mac Phase 1、Windows Phase 2 与 Phase 3 均已完成；用户确认 Windows Phase 2/3 的开发与功能验证已完成。
> **下一阶段**：M3 Phase 4 收尾审查与验收记录整理，不要重复实现 Phase 2/3。
> **本文取代本文件此前的“Windows 尚未开始 Phase 2”状态。**

## 1. 必读权威资料

接手时按顺序阅读，不要重复抄写其中的协议与实现清单：

1. `AGENTS.md`：合规红线、许可证白名单、日志与 Windows 进程边界。
2. `docs/MILESTONE_3_PLAN.md`：§4 的 Phase 2/3 文件清单、§5.3 的 DoD、§6 的四项最终决策。
3. `docs/PROTOCOL.md`：§1、§3、§4、§5、§7。
4. `packages/protocol-schemas/`：`pairing`、`clipboard`、`file-upload`、`common-error` 四个 Schema。
5. `docs/MILESTONE_3_RESEARCH.md` 与 `docs/SunDeck_PRD.md` §6.3、§7 Milestone 3。

严禁下载、查看或引用 Sunshine/Moonlight 源码。

## 2. 已完成的范围

### Mac Phase 1

Mac 同步服务端、配对窗口与既有 XCTest 已完成；此前的验证结果为 Mac Companion 47/47、Mac CLI 3/3。实现入口为 `apps/mac-companion/Core/SyncServer/` 和 `apps/mac-companion/UI/PairingWindow.swift`。

### Windows Phase 2

- 已彻底移除本地键盘钩子、输入注入、`src/keymap/` 及对应旧测试；这些删除是有意变更，不要恢复。
- 保留只读 `FocusMonitor`、异步脱敏日志、托盘和 WebView2 底座。
- `sundeck_sync_core` 与协议核心、Catch2 测试已落地，构建定义见 `apps/win-companion/CMakeLists.txt`。
- `vcpkg.json` 仅新增 `boost-beast` 与 `openssl`，没有 `libsodium` 或 M4 授权/向导实现。

### Windows Phase 3

按原计划完成 TLS/TOFU/Pinning、DPAPI、Beast HTTPS/WSS、独立上传队列、WIC 双向剪贴板、三种文件入口和 React 设置页。代码位置以 `docs/MILESTONE_3_PLAN.md` §4 Phase 3 为准，实际实现位于：

- `apps/win-companion/src/sync/`
- `apps/win-companion/src/clipboard/`
- `apps/win-companion/src/ui/`
- `apps/win-companion/frontend/src/`

`Ctrl+Alt+U` 仍使用 `RegisterHotKey`，默认关闭并支持自定义；没有引入键盘钩子或 `SendInput`。

## 3. 原计划之外的重要修复

这些行为已经落地，后续审查或重构必须保留：

1. **多块文件上传修复**
   真机曾出现 `need buffer [beast.http:5]`。根因是把 Beast `buffer_body` 的正常“请求下一块”信号作为异常抛出。`SyncHttpClient.cpp` 现在使用 `error_code` 重载，仅将 `http::error::need_buffer` 作为流控处理，其他错误仍失败。
2. **真实回环回归测试**
   `apps/win-companion/tests/SyncHttpClientTests.cpp` 启动本机 TLS 服务端，经公开 `UploadFile` 路径验证 50 MiB 多块 Multipart、请求头、响应和 SHA-256。修复前多块用例会红，修复后通过。
3. **前端资源每次构建都复制**
   原 `POST_BUILD` 仅在 exe 重链接时复制 UI，纯前端改动可能继续显示旧页面。CMake 现使用 `SunDeckFrontendAssets ALL` 目标，每次构建同步 `frontend/dist` 到运行目录。
4. **三种文件入口的操作说明已明确**
   React 文件快传卡片现在分“方式 1 设置页拖放 / 方式 2 Drop Pill / 方式 3 Explorer 快捷键”逐步说明，并明确选择后立即上传、无需再次点击发送。
5. **平台兼容性补强**
   WIC 编码兼容常见 32 位 `BI_BITFIELDS` DIB；OpenSSL 验证回调使用专用 ex-data 索引，避免与 Boost/OpenSSL 内部状态冲突。

## 4. 当前验证结论

最终 Windows 构建已执行完整流程：

- React/TypeScript/Tailwind 构建通过。
- CMake/vcpkg/MSVC Release 编译与链接通过。
- Catch2 v3：**34/34 通过，0 失败**；其中包含 50 MiB TLS 回环上传测试。
- `SunDeckWinCompanion.exe --settings` 启动和 WebView2 页面加载通过。
- 局域网配对、WSS 安全连接与功能验收已完成；用户本轮确认 Phase 2/3 功能验证完成，无需仅因早期交接记录而重复验收。

构建产物：`apps/win-companion/build/SunDeckWinCompanion.exe`。

## 5. 构建与测试命令

必须从 `apps/win-companion` 目录运行，使 preset 正确解析：

```powershell
cd apps\win-companion
powershell -NoProfile -ExecutionPolicy Bypass `
  -File ..\..\scripts\build-win.ps1 `
  -VcpkgRoot <本机-vcpkg-root>
```

依赖已安装时可加 `-SkipInstall`，但不要跳过前端或测试。脚本包含 `npm run build`、CMake/vcpkg Release 构建、前端资源复制和 `ctest --output-on-failure`。

若修改了正在运行的应用，先正常结束旧进程再构建，随后用 `--settings` 启动新版；不要删除 DPAPI 凭据或要求用户无必要地重新配对。

## 6. 仓库与工作区注意事项

- Windows Phase 2/3 的大量修改和新增文件目前**尚未提交**，不要通过重置或清理命令丢弃。
- 旧键位源码和测试的删除属于交付内容。
- `build/`、`frontend/dist/`、`node_modules/` 等为构建产物，不要作为源码交接。
- `.vscode/settings.json` 是工作区中已有的未跟踪用户文件，与本次实现无关，保持不动。
- 不要执行 commit/push，除非用户明确要求。

## 7. 建议的后续工作

1. 先检查 `git status` 和完整 diff，确认当前工作区与本文一致。
2. 对照 `AGENTS.md`、M3 Plan 和 Schema 做最终范围/合规审查，不重新实现已通过验证的模块。
3. 整理 Phase 4 的实际验收记录与最终状态；如发现回归，先建立可重复反馈回路再修复。
4. 修改代码后重跑完整 Windows 构建与 34 项 Catch2；Mac 侧如有改动，再运行对应 Swift 测试。
5. 严格保持 M4 隔离：`src/license/` 等目录不提前实现授权逻辑，不引入 `libsodium`。

## 8. Suggested skills

- `code-review`：对当前未提交 diff 做 Standards/Spec 双轴收尾审查。
- `diagnosing-bugs`：若真机或回环出现回归，按“复现→最小化→假设→验证→回归测试”处理。
- `neat-freak`：最终核对计划、交接文档、代码和工作区规则是否一致。
- `handoff`：M3 收尾或切换到其他平台时更新交接状态。
