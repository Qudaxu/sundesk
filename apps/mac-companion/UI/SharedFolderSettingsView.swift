import AppKit
import SunDeckCore
import SwiftUI

struct SharedFolderSettingsView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate

    @State private var folder: SharedFolderStatus?
    @State private var showError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(t("Shared Folder", zh: "共享文件夹"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(SDTheme.ink)

            SDSurfaceGroup {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        SDIconBadge(systemImage: "folder")
                        VStack(alignment: .leading, spacing: 3) {
                            Text(folder?.name ?? t("No folder shared", zh: "未开放文件访问"))
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(SDTheme.ink)
                                .lineLimit(2)
                            Text(t(
                                "Choose one folder, then grant access per companion. Changing the folder clears prior grants.",
                                zh: "仅允许已授权设备读写选中的文件夹。更换文件夹会清除原有授权。"
                            ))
                            .font(.system(size: 12.5))
                            .foregroundStyle(SDTheme.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        HStack(spacing: 8) {
                            Button(t("Choose Folder…", zh: "选择目录…")) {
                                let panel = NSOpenPanel()
                                panel.canChooseFiles = false
                                panel.canChooseDirectories = true
                                panel.allowsMultipleSelection = false
                                panel.resolvesAliases = false
                                if panel.runModal() == .OK, let url = panel.url {
                                    apply { try delegate.selectSharedFolder(url) }
                                }
                            }
                            .buttonStyle(SDToneButtonStyle(role: .secondary, compact: true))

                            if folder?.name != nil {
                                Button(t("Stop Sharing", zh: "停止共享")) {
                                    apply { try delegate.selectSharedFolder(nil) }
                                }
                                .buttonStyle(SDToneButtonStyle(role: .destructive, compact: true))
                            }
                        }
                    }

                    if folder?.name != nil && !model.syncState.pairedClients.isEmpty {
                        SDDivider()
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(model.syncState.pairedClients) { client in
                                let id = client.id.lowercased()
                                HStack {
                                    Toggle(isOn: Binding(
                                            get: { folder?.allowedClientIds.contains(id) ?? false },
                                            set: { enable in
                                                var allowed = folder?.allowedClientIds ?? []
                                                if enable { allowed.insert(id) } else { allowed.remove(id) }
                                                apply { try delegate.setSharedFolderGrants(allowed) }
                                            }
                                        )
                                    ) {
                                        HStack {
                                            Text("\(client.clientName) · \(id.suffix(8).uppercased())")
                                                .font(.system(size: 13))
                                                .foregroundStyle(SDTheme.ink)
                                            Spacer()
                                        }
                                    }
                                    .toggleStyle(SDToneToggleStyle())
                                }
                            }
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear { refresh() }
        .onChange(of: model.syncState.pairedClients) { _ in refresh() }
        .alert(t("Could not update folder sharing", zh: "无法更新文件共享"), isPresented: $showError) {
            Button(t("OK", zh: "好"), role: .cancel) { }
        } message: {
            Text(t(
                "Choose a regular folder you can open on this Mac and check its permissions.",
                zh: "请选择可在这台 Mac 上打开的普通文件夹，并检查系统权限。"
            ))
        }
    }

    private func t(_ en: String, zh: String) -> String {
        SunDeckL10n.t(en, zh: zh, language: model.languagePreference.resolve())
    }

    private func refresh() { folder = delegate.sharedFolderStatus() }

    private func apply(_ change: () throws -> Void) {
        do {
            try change()
            refresh()
        } catch {
            showError = true
        }
    }
}
