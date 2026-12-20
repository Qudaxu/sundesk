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

        if shouldOfferRestartAction {
            Button(t("Restart Sunshine to align display…", zh: "重启 Sunshine 以对齐虚拟屏…")) {
                confirmAndRestartSunshine()
            }
        } else if case .sunshineNotRunning = model.sunshineSyncState.alignment,
                  !model.sunshineSyncState.isDisabledForTesting {
            Button(t("Start Sunshine", zh: "启动 Sunshine")) {
                delegate.launchSunshineManually()
            }
        } else if case .createFailed = model.sunshineSyncState.displayStatus,
                  model.licenseState.entitlements.virtualDisplayEnabled {
            Button(t("Retry virtual display creation", zh: "重试创建虚拟屏")) {
                delegate.retryCreateStandbyDisplay()
            }
        }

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

    private var shouldOfferRestartAction: Bool {
        let sync = model.sunshineSyncState
        guard !sync.isDisabledForTesting else { return false }
        guard case .singleActive = sync.sunshineInstance else { return false }
        switch sync.operationState {
        case .restarting:
            return false
        case .restartUnverified, .restartFailed:
            return true
        case .idle:
            return sync.alignment == .sunshineOlderThanDisplay
        }
    }

    private func confirmAndRestartSunshine() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = t("Restart Sunshine now?", zh: "立即重启 Sunshine？")
        alert.informativeText = t(
            "Restarting Sunshine will briefly interrupt any active remote stream. Make sure you can reach this Mac locally before continuing.",
            zh: "重启 Sunshine 会短暂中断当前正在进行的远程画面，请确认可以在本机操作这台 Mac 后再继续。"
        )
        alert.addButton(withTitle: t("Restart Sunshine", zh: "重启 Sunshine"))
        alert.addButton(withTitle: t("Cancel", zh: "取消"))
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            delegate.requestManualSunshineRestart(forceEvenIfAligned: false)
        }
    }

    private var notice: String? {
        let sync = model.sunshineSyncState
        if !sync.isDisabledForTesting {
            if case .createFailed = sync.displayStatus {
                return t("Virtual display creation failed", zh: "虚拟屏创建失败")
            }
            if case .ambiguous = sync.sunshineInstance {
                return t("Multiple Sunshine instances detected", zh: "检测到多个 Sunshine 实例")
            }
            if case .unknown = sync.sunshineInstance {
                return t("Unable to verify Sunshine status", zh: "无法确认 Sunshine 状态")
            }
            switch sync.operationState {
            case .restarting:
                return t("Restarting Sunshine to sync display…", zh: "正在同步重启 Sunshine…")
            case .restartUnverified:
                return t("Sunshine restart pending confirmation", zh: "Sunshine 重启待确认")
            case .restartFailed:
                return t("Sunshine sync restart failed", zh: "Sunshine 同步重启失败")
            case .idle:
                break
            }
            if sync.alignment == .sunshineOlderThanDisplay {
                return t("Restart Sunshine to align virtual display", zh: "需重启 Sunshine 以启用虚拟屏")
            }
            if sync.alignment == .sunshineNotRunning {
                return t("Sunshine is not running", zh: "Sunshine 未运行")
            }
        }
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
