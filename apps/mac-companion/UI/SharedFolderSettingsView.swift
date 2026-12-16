import AppKit
import SunDeckCore
import SwiftUI

struct SharedFolderSettingsView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate

    @State private var folder: SharedFolderStatus?
    @State private var showError = false

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Text(folder?.name ?? t("No folder shared", "未共享文件夹"))
                    .fontWeight(.medium)
                    .lineLimit(2)
                Text(t("Choose one folder, then grant access to each companion. Choosing another folder clears its grants.",
                       "请选择一个文件夹，然后逐台授权。更换文件夹会清除原有授权。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(t("Choose Folder…", "选择文件夹…")) {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        panel.allowsMultipleSelection = false
                        panel.resolvesAliases = false
                        if panel.runModal() == .OK, let url = panel.url {
                            apply { try delegate.selectSharedFolder(url) }
                        }
                    }
                    if folder?.name != nil {
                        Button(t("Stop Sharing", "停止共享")) {
                            apply { try delegate.selectSharedFolder(nil) }
                        }
                    }
                }
                if folder?.name != nil {
                    ForEach(model.syncState.pairedClients) { client in
                        let id = client.id.lowercased()
                        Toggle(isOn: Binding(get: { folder?.allowedClientIds.contains(id) ?? false },
                                             set: { enable in
                            var allowed = folder?.allowedClientIds ?? []
                            if enable { allowed.insert(id) } else { allowed.remove(id) }
                            apply { try delegate.setSharedFolderGrants(allowed) }
                        })) {
                            Text("\(client.clientName) · \(id.suffix(8))")
                                .lineLimit(2)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text(t("Shared Folder", "共享文件夹"))
        }
        .onAppear { refresh() }
        .onChange(of: model.syncState.pairedClients) { _ in refresh() }
        .alert(t("Could not update folder sharing", "无法更新文件共享"), isPresented: $showError) {
            Button(t("OK", "好"), role: .cancel) { }
        } message: {
            Text(t("Choose a regular folder you can open on this Mac and check its permissions.",
                   "请选择可在这台 Mac 上打开的普通文件夹，并检查系统权限。"))
        }
    }

    private func t(_ en: String, _ zh: String) -> String {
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
