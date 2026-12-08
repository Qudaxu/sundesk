import Foundation

public enum SunDeckResolvedLanguage: String, Equatable, Sendable {
    case en
    case zhHans = "zh-Hans"
}

public enum SunDeckLanguagePreference: String, CaseIterable, Identifiable, Sendable {
    case system
    case en
    case zhHans = "zh-Hans"

    public static let defaultsKey = "SunDeckLanguagePreference"

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .system:
            return SunDeckL10n.t("System", zh: "跟随系统")
        case .en:
            return "English"
        case .zhHans:
            return "中文"
        }
    }

    public static func load(defaults: UserDefaults = .standard) -> SunDeckLanguagePreference {
        guard let raw = defaults.string(forKey: defaultsKey),
              let pref = SunDeckLanguagePreference(rawValue: raw) else {
            return .system
        }
        return pref
    }

    public func save(defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }

    public func resolve(preferredLanguages: [String] = Locale.preferredLanguages) -> SunDeckResolvedLanguage {
        switch self {
        case .en:
            return .en
        case .zhHans:
            return .zhHans
        case .system:
            return Self.detectSystemLanguage(preferredLanguages: preferredLanguages)
        }
    }

    /// English is first priority and fallback; only Chinese locales resolve to Simplified Chinese.
    public static func detectSystemLanguage(
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> SunDeckResolvedLanguage {
        guard let primary = preferredLanguages.first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !primary.isEmpty else {
            return .en
        }
        if primary == "zh" || primary.hasPrefix("zh-") || primary.hasPrefix("zh_") {
            return .zhHans
        }
        return .en
    }
}

public enum SunDeckL10n {
    private static let lock = NSLock()
    private static var testOverride: SunDeckResolvedLanguage?

    public static var currentLanguage: SunDeckResolvedLanguage {
        lock.lock()
        let override = testOverride
        lock.unlock()
        if let override {
            return override
        }
        return SunDeckLanguagePreference.load().resolve()
    }

    public static func setOverrideForTesting(_ language: SunDeckResolvedLanguage?) {
        lock.lock()
        testOverride = language
        lock.unlock()
    }

    public static func t(
        _ en: String,
        zh: String,
        language: SunDeckResolvedLanguage? = nil
    ) -> String {
        switch language ?? currentLanguage {
        case .en:
            return en
        case .zhHans:
            return zh
        }
    }
}

public enum VirtualDisplayStatusFormatter {
    public static func menuBarStatusLine(
        for state: VirtualDisplayStateSnapshot,
        language: SunDeckResolvedLanguage? = nil
    ) -> String {
        let lang = language ?? SunDeckL10n.currentLanguage
        guard state.activeDisplayId != nil else {
            return SunDeckL10n.t(
                "Virtual Display: Standby · Ready for Moonlight",
                zh: "虚拟屏：待机 · 等待 Moonlight 连接",
                language: lang
            )
        }

        if state.isStandby {
            if let w = state.logicalWidth, let h = state.logicalHeight {
                let hz = state.refreshRate.map { " @ \($0)Hz" } ?? ""
                return SunDeckL10n.t(
                    "Virtual Display: Standby (\(w)×\(h)\(hz))",
                    zh: "虚拟屏：待机 (\(w)×\(h)\(hz))",
                    language: lang
                )
            }
            return SunDeckL10n.t(
                "Virtual Display: Standby",
                zh: "虚拟屏：待机中",
                language: lang
            )
        }

        if let w = state.logicalWidth, let h = state.logicalHeight {
            let hz = state.refreshRate.map { " @ \($0)Hz" } ?? ""
            if state.hiDPI,
               let pw = state.physicalWidth,
               let ph = state.physicalHeight,
               (pw != w || ph != h) {
                return SunDeckL10n.t(
                    "Virtual Display: \(pw)×\(ph)\(hz) HiDPI (\(w)×\(h))",
                    zh: "虚拟屏：\(pw)×\(ph)\(hz) HiDPI (\(w)×\(h))",
                    language: lang
                )
            }
            let hiDPI = state.hiDPI ? " HiDPI" : ""
            return SunDeckL10n.t(
                "Virtual Display: \(w)×\(h)\(hz)\(hiDPI)",
                zh: "虚拟屏：\(w)×\(h)\(hz)\(hiDPI)",
                language: lang
            )
        }

        return SunDeckL10n.t(
            "Virtual Display: Active",
            zh: "虚拟屏：已激活",
            language: lang
        )
    }

    public static func settingsDisplaySummary(
        for state: VirtualDisplayStateSnapshot,
        language: SunDeckResolvedLanguage? = nil
    ) -> String {
        let lang = language ?? SunDeckL10n.currentLanguage
        if let w = state.logicalWidth, let h = state.logicalHeight {
            let hz = state.refreshRate.map { " @ \($0)Hz" } ?? ""
            if state.isStandby {
                return SunDeckL10n.t(
                    "Standby \(w)×\(h)\(hz)",
                    zh: "待机虚拟屏 \(w)×\(h)\(hz)",
                    language: lang
                )
            }
            if state.hiDPI,
               let pw = state.physicalWidth,
               let ph = state.physicalHeight,
               (pw != w || ph != h) {
                return "\(pw)×\(ph)\(hz) HiDPI (\(w)×\(h))"
            }
            let tag = state.hiDPI ? "HiDPI" : "1x"
            return "\(w)×\(h)\(hz) (\(tag))"
        }
        return SunDeckL10n.t("Standby (Inactive)", zh: "待机未激活", language: lang)
    }
}

public enum SunshinePinValidator {
    public static func sanitizedDigits(_ raw: String) -> String {
        String(raw.unicodeScalars.filter { $0.value >= 48 && $0.value <= 57 }.prefix(4))
    }

    public static func isValidPin(_ pin: String) -> Bool {
        pin.count == 4 && pin.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
    }

    public static func resolvedClientName(_ raw: String, fallback: String = "Moonlight Device") -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : String(trimmed.prefix(128))
    }
}
