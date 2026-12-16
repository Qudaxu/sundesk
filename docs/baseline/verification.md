# T01 · 1.0.0-beta.1 复现记录

2026-12-12，基线 `0b4508a0f69db07203ddabf1dd0a2f818a90e453`，来源、草稿保留和 V2 定版见[历史索引](history.md)。以下命令从仓库根目录执行。后续版本复测旧应用请用该 SHA 的独立干净检出。夹具工具在含 T01 和基线 Git 对象的检出中运行。移除本目录不改变运行行为。

| 环境 | 操作与预期 | 本次结果 |
|---|---|---|
| macOS 27.2.1 (26B131) arm64，Swift 6.4.2 | `swift test --package-path apps/mac-companion`，覆盖虚拟屏逻辑、B2、TLS/WSS、配置临时文件 | 114 项通过，0 失败 |
| 同上 | `swift test --package-path apps/mac-cli`，环境变量及 IPC | 3 项通过，0 失败 |
| 同上 | `python3 scripts/verify-license-pubkey-sync.py` | 两端默认公钥一致 |
| 同一 Mac，Node 20.20.2，npm 10.8.2 | `cd apps/win-companion/frontend && npm ci && npm run build && node --test tests/onboarding-tailscale.test.mjs` | 构建成功，7 项通过。首次漏装依赖失败，安装后重跑通过 |
| 同一无头 Mac，已有 beta 运行 | `SUNDECK_DISABLE_ONBOARDING_AUTO=1 SUNDECK_LOG_DIR="$(mktemp -d)" bash scripts/test-m1-mac.sh`，检查 CLI 与真实显示创建、恢复 | 未通过。Swift 测试和 CLI 退出码 0 / 3 / 2 通过，第 4 步等待独立 IPC 套接字约 4 秒超时。详见[T02 诊断](stream-matrix.md#m1)。需在无现有会话的隔离机复测 |
| Windows x64，VS C++、Ninja、CMake ≥3.25、VCPKG_ROOT、Node | 先按上行前端步骤安装依赖，从仓库根执行 `powershell -File scripts/build-win.ps1 -SkipInstall`，期望构建及 Catch2/CTest 通过 | 当前只有 Mac，未测 MSVC、DPAPI、WebView2、真实焦点和跨机串流 |

## 脱敏与重放

使用隔离的 SyncServerIntegrationTests，临时 TLS 身份、配对库、收件箱、测试剪贴板和测试公钥，经指纹校验取得配对请求和响应、认证状态、WSS 初始帧。保存前替换 PIN、Token、指纹、主机名、网络配置和时间。UUID 来自原测试。license.json 是两端已有的签名测试向量 V1，payload.json 为其第二段经 Base64URL 解码的 JSON。签名由 Swift 测试验证，Schema 只检查结构。无真实授权、请求头或剪贴板数据。

Python 3.12.16，使用隔离工具环境。默认命令读取固定提交的 Draft 2020-12 Schema，离线解析引用。可选参数 `--draft /path/to/archived/packages/protocol-schemas` 仅供持有旧工作区备份者复查。两个注册表分开，避免相同 URI 覆盖。

```sh
uv run --with jsonschema==4.25.1 python docs/baseline/verify.py
```

Mac 重新取样并逐对象比较。补丁仅用于临时副本。成功或退出时清理该副本。

```sh
(
  set -eu
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  git archive 0b4508a0f69db07203ddabf1dd0a2f818a90e453 apps/mac-companion | tar xf - -C "$tmp"
  patch -d "$tmp" -p1 < docs/baseline/capture.patch
  CAPTURE_DIR="$tmp" swift test --package-path "$tmp/apps/mac-companion" --filter SyncServerIntegrationTests.testSyncServerDistributesSignedLicenseOverPairAndStatusEndpoints
  uv run --with jsonschema==4.25.1 python docs/baseline/verify.py --capture "$tmp"
)
```

## 实测解析矩阵

旧工作区未提交草稿已废弃。反向探针仅去掉响应 license_key，向响应和 WSS state 写入 license_tier=pro 与 trial_days_remaining=null，保留 4 GiB。表格只说明 Schema 接受与否。T03 定稿后须另测新版协议，T04 验证真实混版客户端。

| [样例](beta/) | beta → beta | beta → 草稿 | 草稿探针 → beta | 草稿探针 → 草稿 |
|---|---|---|---|---|
| request、license、payload | 通过 | 通过 | 同一输入 | 同一输入 |
| pair | 通过 | 拒绝 | 拒绝 | 通过 |
| status | 通过 | 拒绝 | 拒绝 | 通过 |
| initial | 通过 | 拒绝 | 拒绝 | 通过 |

草稿要求剩余天数，配对还要求等级，并禁止旧版授权下发字段。beta 禁止新增字段。即使版本字符串同为 v1，也无法从配对请求成功推出响应或初始状态兼容。
