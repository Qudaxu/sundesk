import AppKit
import SunDeckCore
import SwiftUI

struct SunDeckMenuBarView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate

    private func t(_ en: String, zh: String) -> String {
        SunDeckL10n.t(en, zh: zh, language: model.languagePreference.resolve())
    }

    var body: some View {
        Text(model.hostName)
        Text(model.activityHeadline)
        if let notice { Text(notice) }

        Divider()

        Button(t("Open Engine Hub…", zh: "打开引擎中枢…")) {
            delegate.openSettingsWindow()
        }
        .keyboardShortcut(",")

        if model.syncState.remoteDataPaused {
            Button(t("Resume remote data", zh: "恢复远程数据")) {
                delegate.resumeRemoteData()
            }
        } else {
            Button(!model.showsVideoActivity && model.canReclaim
                ? t("Stop remote data access", zh: "停止数据访问")
                : t("Reclaim Mac", zh: "收回本机")) {
                delegate.reclaimRemoteData()
            }
            .disabled(!model.canReclaim)
        }

        Menu(t("Help & Feedback", zh: "帮助与反馈")) {
            Button(t("Direct connection guide…", zh: "直连指南…")) {
                delegate.openHostHelp(.guide)
            }
            Button(t("Preview redacted logs…", zh: "预览脱敏日志…")) {
                delegate.openHostHelp(.logs)
            }
            if model.shouldCheckVideo {
                Button(t("Check video status…", zh: "核对画面…")) {
                    delegate.openHostHelp(.videoCheck)
                }
            }
            Button(t("Feedback on the SunDeck website…", zh: "前往 SunDeck 网站反馈…")) {
                NSWorkspace.shared.open(URL(string: "https://sundeck.app")!)
            }
        }

        Button(t("Quit SunDeck", zh: "退出 SunDeck")) {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    private var notice: String? {
        if model.controllerUpdateNeeded {
            return t("Windows controller update required", zh: "需要更新 Windows 控制伴侣")
        }
        if model.syncState.portConflictError != nil {
            return t("Sync port needs attention", zh: "同步端口发生冲突")
        }
        if !model.diagnostics.permissions.allGranted {
            return t("System permissions need attention", zh: "需要修复系统权限")
        }
        if model.licenseState.trialState.isExpired || model.licenseState.trialState.isTrialReminder {
            return model.hostEntitlementLabel
        }
        return nil
    }
}
