import DogWalkCore
import SwiftUI

struct HomeActions: View {
    let config: PhoneHomeModuleConfig
    let buttons: [AgentQuickActionButtonSpec]?
    let palette: DogWalkThemePalette
    let dogName: String?
    let recording: Bool
    let perform: (AgentAppActionKind) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    private var visibleButtons: [AgentQuickActionButtonSpec] {
        let defaults: [AgentQuickActionButtonSpec] = [
            .init(id: "start", action: .startWalk, prominent: true),
            .init(id: "pee", action: .logPee),
            .init(id: "poop", action: .logPoop)
        ]
        let actions = buttons.flatMap { $0.isEmpty ? nil : $0 } ?? defaults
        return actions.filter { button in
            switch button.action {
            case .logPee: !config.isElementHidden("pee")
            case .logPoop: !config.isElementHidden("poop")
            default: true
            }
        }
    }

    var body: some View {
        let buttons = visibleButtons
        let secondary = buttons.filter { !$0.prominent }
        let single = config.columnSpan == 1 || typeSize.isAccessibilitySize || secondary.count == 1
        let spacing: CGFloat = config.styleVariant == "compact" ? 6 : 10
        VStack(spacing: spacing) {
            if let title = config.customTitle {
                Text(title).font(.subheadline.bold()).foregroundStyle(palette.primaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(buttons.filter(\.prominent)) { button($0) }
            if !secondary.isEmpty {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: spacing), count: single ? 1 : 2),
                    spacing: spacing
                ) {
                    ForEach(secondary) { button($0) }
                }
            }
        }
    }

    private func title(_ item: AgentQuickActionButtonSpec) -> String {
        if item.action == .startWalk && recording { return "回到正在进行的遛狗" }
        if let title = item.title { return title }
        if item.action == .startWalk, let dogName, config.styleVariant != "minimal" {
            return "带 \(dogName) 出门遛狗"
        }
        return item.action.defaultTitle
    }

    private func button(_ item: AgentQuickActionButtonSpec) -> some View {
        let main = item.prominent
        let minimal = config.styleVariant == "minimal"
        let hero = main && config.styleVariant == "hero"
        let outline = PhoneModuleOutline(
            shape: item.shape ?? config.shape,
            fallbackRadius: main ? palette.cardRadius : max(12, palette.cardRadius - 6)
        )
        let tint = item.tintHex.flatMap { Color(hex: $0) } ?? (main ? palette.accent : secondaryTint(item.action))
        let onTint = item.tintHex.flatMap { DogWalkThemePalette.contrastingForeground(forHex: $0) } ?? palette.onAccent
        let symbol = item.action == .startWalk && recording ? "record.circle" : (item.icon ?? item.action.defaultSymbol)

        return Button { perform(item.action) } label: {
            HStack(spacing: 7) {
                if !minimal { Image(systemName: symbol).foregroundStyle(main ? onTint : tint) }
                Text(title(item)).multilineTextAlignment(.center)
            }
            .font(hero ? .title3.bold() : (main ? .headline : .subheadline.weight(.semibold)))
            .foregroundStyle(main ? onTint : (item.tintHex == nil ? palette.primaryText : tint))
            .padding(.horizontal, 13)
            .padding(.vertical, main && !minimal && config.styleVariant != "compact" ? (hero ? 22 : 16) : 9)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(main ? tint : palette.card, in: outline)
            .overlay { if !main { outline.stroke(palette.cardBorder, lineWidth: 1) } }
            .contentShape(outline)
            .shadow(color: main && !minimal ? tint.opacity(0.18) : .clear, radius: 7, y: 3)
        }
        .buttonStyle(WalkPressStyle())
        .accessibilityLabel(title(item))
    }

    private func secondaryTint(_ action: AgentAppActionKind) -> Color {
        switch action {
        case .logPee: .blue
        case .logPoop: .brown
        case .logWater: .teal
        default: palette.accent
        }
    }
}
