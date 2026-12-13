# 指定目录的访问验证

2026-12-13 在 macOS 27.2.1 arm64 上验证真实 TLS 的配对、共享根、目录列表、预检和新建目录。两个控制端使用相同显示名。新配对为空，授权只适用于选定身份，并绑定本次配对凭据。重新配对、旧根、收窄范围、符号链接、敏感目录和路径越界均有回归。稀疏文件验证 4 GiB 加一字节可以列出，列表不泄露 Mac 上的绝对路径。

Windows 可移植 Catch2、TypeScript 和 Vite 构建通过。已新增原生目录和 TLS 测试，待 Windows 验证本地卷、目录句柄、重解析点及系统权限。G2 双栏在四入口切换前仅供内部集成。

## Mac 覆盖边界

在隔离 APFS 临时目录中保留已核对文件的打开描述符，由另一项文件操作更换目标目录项。随后调用 `renameatx_np`。合用 `RENAME_SWAP` 和 `RENAME_EXCL` 返回 `EINVAL`。仅用 `RENAME_SWAP` 成功交换，并使未经核对的新版本离开目标路径。打开旧文件只能保留旧 inode，无法约束目标路径上的替换。 [Apple 卷特性文档](https://developer.apple.com/documentation/foundation/urlresourcekey/volumesupportsswaprenamingkey)

Mac 上传服务仍拒绝明确覆盖。真实 TLS 回归核对未获共享授权返回 403，获准设备提交旧版本或当前版本的覆盖请求返回 409，目标字节与目录内容保持原样。提交仍可选择保留两者及编号名称。
