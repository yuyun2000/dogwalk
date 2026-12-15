import Foundation

public enum QuickStartProfile {
    public static func name(_ proposed: String) -> String {
        let trimmed = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "我的狗狗" : String(trimmed.prefix(32))
    }
}

public extension AgentUILayoutSpec {
    /// Keep explicit layouts intact, including custom action bars.
    var supportsSimpleHome: Bool {
        phoneHomeModules == Self.defaultPhoneModules && phoneChrome == nil && customGreeting == nil &&
        (customCards ?? []).isEmpty && agentBriefing == nil
    }
}
