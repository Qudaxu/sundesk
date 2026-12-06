# SunDeck 商业化离线授权签发与双端签名公证手册

> **安全红线**：Ed25519 生产签名**私钥**必须在离线冷存储机器或硬件加密介质中生成与保管，**严禁提交到任何 Git 仓库、CI 日志或打包产物中**。仓库中仅允许存放 32 字节（64 位十六进制）公钥。

---

## 1. 离线生成生产 Ed25519 密钥对（在离线机执行）

使用 Python（`cryptography` 或 `PyNaCl`）或 OpenSSL 在离线环境生成 32 字节 Ed25519 密钥对：

```bash
# 示例：使用 OpenSSL 生成 Ed25519 私钥并导出 32 字节原始公钥 Hex
openssl genpkey -algorithm ED25519 -out sundeck_prod_private.pem
chmod 600 sundeck_prod_private.pem
openssl pkey -in sundeck_prod_private.pem -pubout -outform DER | tail -c 32 | xxd -p -c 32
```

输出为 64 位小写十六进制字符串（即 32 字节原始 Ed25519 公钥）。将 `sundeck_prod_private.pem` 离线冷存备份，仅复制公钥 Hex 到开发机。

---

## 2. 替换双端公钥并校验一致性

### 方式 A：源码替换（正式发版推荐）
将 64 位小写公钥 Hex 同步更新至以下两处：
1. Mac 端：`apps/mac-companion/Core/License/Ed25519LicenseVerifier.swift` → `defaultPublicKeyHex`
2. Win 端：`apps/win-companion/src/license/LicenseVerifier.hpp` → `kDefaultPublicKeyHex`

随后执行一致性检查与双端回归：
```bash
python3 scripts/verify-license-pubkey-sync.py
```

### 方式 B：Windows 构建期临时覆盖（CI / 灰度发版）
Windows 端支持通过 CMake 参数 `-DSUNDECK_LICENSE_PUBKEY_HEX=<64-hex>` 或同名环境变量覆盖默认公钥。两者都设置时，CMake 参数优先。

---

## 3. 离线签发 `SUNDECK1` Pro 授权码

授权码格式严格遵循 `packages/protocol-schemas/license.schema.json`：
- 格式：`SUNDECK1.<payload_b64url_nopad>.<sig_b64url_nopad>`
- 签名消息：UTF-8 字节串 `SUNDECK1.<payload_b64url_nopad>`
- Payload JSON 字段：
  ```json
  {
    "license_id": "<uuid-v4>",
    "tier": "pro",
    "issued_at": 1765000000,
    "expires_at": null,
    "max_mac_hosts": 1,
    "max_controllers": null
  }
  ```
- 激活后，Mac 端通过配对/状态接口自动同步给已配对的 Windows 端，双端分别使用本地原生加密库（Mac `CryptoKit` / Win `libsodium`）独立验签。

---

## 4. macOS Developer ID 签名与公证（Website DMG 分发）

> 因使用 `CGVirtualDisplay` 私有框架，**严禁提交 Mac App Store**，仅通过官网 DMG + Apple Developer ID + Hardened Runtime + Notarization 分发。

1. 在钥匙串导入 `Developer ID Application: <Your Name> (<TEAM_ID>)` 证书，并配置公证 Profile：
   ```bash
   xcrun notarytool store-credentials "SunDeckNotary" \
     --apple-id "<apple-id>" \
     --team-id "<TEAM_ID>" \
     --password "<app-specific-password>"
   ```
2. 预检本地签名与公证环境：
   ```bash
   ./scripts/build-mac.sh --notarize-preflight
   ```
3. 一键构建、测试、签名、打包拖放式 DMG 并公证装订：
   ```bash
   APPLE_DEVELOPER_IDENTITY="Developer ID Application: <Your Name> (<TEAM_ID>)" \
   APPLE_NOTARY_PROFILE="SunDeckNotary" \
   SUNDECK_VERSION="1.0.0-beta.1" \
   ./scripts/build-mac.sh --dmg
   ```

---

## 5. Windows 安装包构建（Inno Setup）

1. 在 Windows 构建机安装 Python 3 和 [Inno Setup 6](https://jrsoftware.org/isinfo.php)，确保 `python` 与 `ISCC.exe` 可用。如果 Inno Setup 的 `Languages` 子目录缺少 `ChineseSimplified.isl`，从 [Inno Setup 官方语言页](https://jrsoftware.org/inno-setup/translations) 下载简体中文文件并放入该目录。
2. 一键完成前端编译、MSVC Release 编译、Catch2 全量 CTest 与 Inno Setup 打包：
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\package-win.ps1 -VcpkgRoot D:\software\vcpkg
   ```
3. 产物位于 `dist\SunDeck-Setup-1.0.0-beta.1-x64.exe`。安装包包含 SunDeck 程序、WebView2 Loader、程序依赖的 vcpkg DLL 及其许可声明，以及当前前端资源。
4. 目标电脑需要 Edge WebView2 Runtime 和与构建工具链兼容的 x64 Microsoft Visual C++ Redistributable。WebView2 的用户数据保存在 `%LOCALAPPDATA%\SunDeck\WebView2`。
