import Foundation

public enum QuickStartProfile {
    public static func name(_ proposed: String) -> String {
        let trimmed = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "我的狗狗" : String(trimmed.prefix(32))
    }
}

public extension AgentUILayoutSpec {
    /// 仅换色或外观时沿用用户的简洁首页偏好。显式编排的模块和操作区使用完整布局。
    var supportsSimpleHome: Bool {
        phoneHomeModules == Self.defaultPhoneModules &&
        effectiveNavigationTabs == Self.defaultTabs &&
        (defaultTab == nil || defaultTab == .walks) &&
        phoneChrome == nil &&
        customGreeting == nil &&
        (customCards ?? []).isEmpty &&
        agentBriefing == nil
    }
}
