import Foundation

public enum QuickStartProfile {
    public static func name(_ proposed: String) -> String {
        let trimmed = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "我的狗狗" : String(trimmed.prefix(32))
    }
}

public extension AgentUILayoutSpec {
    /// Keep explicit layouts and custom AI themes intact, including custom action bars and tokens.
    var supportsSimpleHome: Bool {
        theme == .sunlitMeadow &&
        cornerStyle == .cozy &&
        themeTokens == nil &&
        customAccentHex == nil &&
        designedBy == nil &&
        phoneHomeModules == Self.defaultPhoneModules &&
        effectiveNavigationTabs == Self.defaultTabs &&
        (defaultTab == nil || defaultTab == .walks) &&
        phoneChrome == nil &&
        customGreeting == nil &&
        (customCards ?? []).isEmpty &&
        agentBriefing == nil
    }
}
