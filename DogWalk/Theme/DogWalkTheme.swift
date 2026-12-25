import DogWalkCore
import SwiftUI

struct DogWalkThemePalette {
    let preset: AppThemePreset
    let themeDisplayName: String
    let canvas: Color
    let canvasGradientEnd: Color?
    let card: Color
    let innerChip: Color
    let cardBorder: Color
    let shadowColor: Color
    let shadowIntensity: Double
    let accent: Color
    let onAccent: Color
    let secondaryAccent: Color
    let primaryText: Color
    let secondaryText: Color
    let cardRadius: CGFloat
    let surfaceStyle: AgentSurfaceStyle
    let typography: AgentTypographyStyle
    let density: AgentLayoutDensity
    let isDarkCanvas: Bool

    var fontDesign: Font.Design {
        switch typography {
        case .rounded: .rounded
        case .editorialSerif: .serif
        case .modernSans: .default
        case .technicalMono: .monospaced
        }
    }

    var sectionSpacing: CGFloat {
        CGFloat(density.sectionSpacing)
    }

    var defaultCardPadding: CGFloat {
        CGFloat(density.cardPadding)
    }

    static func preferredColorScheme(for spec: AgentUILayoutSpec) -> ColorScheme? {
        if let appearance = spec.themeTokens?.appearance {
            switch appearance {
            case .system: return nil
            case .light: return .light
            case .dark: return .dark
            }
        }
        return spec.theme == .ultraNight ? .dark : nil
    }

    static func resolve(spec: AgentUILayoutSpec, systemScheme: ColorScheme) -> DogWalkThemePalette {
        let tokens = spec.themeTokens
        let effectiveDark: Bool = {
            if let app = tokens?.appearance {
                switch app {
                case .dark: return true
                case .light: return false
                case .system: return systemScheme == .dark
                }
            }
            return spec.theme == .ultraNight || systemScheme == .dark
        }()

        let base = basePresetPalette(preset: spec.theme, isDark: effectiveDark)
        let override = effectiveDark ? (tokens?.darkPalette ?? tokens?.lightPalette) : tokens?.lightPalette

        let resolvedAccentHex = override?.accentHex ?? spec.customAccentHex
        let resolvedAccent = resolvedAccentHex.flatMap { Color(hex: $0) } ?? base.accent
        let resolvedOnAccent: Color = {
            if let explicit = override?.onAccentHex.flatMap({ Color(hex: $0) }) {
                return explicit
            }
            if let hex = resolvedAccentHex, let auto = contrastingForeground(forHex: hex) {
                return auto
            }
            return base.onAccent
        }()

        let radius = CGFloat(tokens?.cardCornerRadius ?? spec.cornerStyle.radius)
        let surface = tokens?.surfaceStyle ?? .warmPaper
        let typography = tokens?.typography ?? .modernSans
        let density = tokens?.density ?? .comfortable
        let shadowIntensity = tokens?.shadowIntensity ?? 1.0
        let displayName = tokens?.customThemeName ?? spec.theme.displayName

        return DogWalkThemePalette(
            preset: spec.theme,
            themeDisplayName: displayName,
            canvas: override?.canvasHex.flatMap { Color(hex: $0) } ?? base.canvas,
            canvasGradientEnd: override?.canvasGradientEndHex.flatMap { Color(hex: $0) },
            card: override?.cardHex.flatMap { Color(hex: $0) } ?? base.card,
            innerChip: override?.innerChipHex.flatMap { Color(hex: $0) } ?? base.innerChip,
            cardBorder: override?.cardBorderHex.flatMap { Color(hex: $0) } ?? base.cardBorder,
            shadowColor: base.shadowColor,
            shadowIntensity: shadowIntensity,
            accent: resolvedAccent,
            onAccent: resolvedOnAccent,
            secondaryAccent: override?.secondaryAccentHex.flatMap { Color(hex: $0) } ?? base.secondaryAccent,
            primaryText: override?.primaryTextHex.flatMap { Color(hex: $0) } ?? base.primaryText,
            secondaryText: override?.secondaryTextHex.flatMap { Color(hex: $0) } ?? base.secondaryText,
            cardRadius: radius,
            surfaceStyle: surface,
            typography: typography,
            density: density,
            isDarkCanvas: effectiveDark
        )
    }

    private struct BaseColors {
        let canvas: Color
        let card: Color
        let innerChip: Color
        let cardBorder: Color
        let shadowColor: Color
        let accent: Color
        let onAccent: Color
        let secondaryAccent: Color
        let primaryText: Color
        let secondaryText: Color
    }

    private static func basePresetPalette(preset: AppThemePreset, isDark: Bool) -> BaseColors {
        switch preset {
        case .sunlitMeadow:
            if isDark {
                return BaseColors(
                    canvas: Color(hex: "#151916")!,
                    card: Color(hex: "#1F2621")!,
                    innerChip: Color(hex: "#28322B")!,
                    cardBorder: Color(hex: "#324036")!,
                    shadowColor: .black.opacity(0.32),
                    accent: Color(hex: "#3CC484")!,
                    onAccent: Color(hex: "#0F1A14")!,
                    secondaryAccent: Color(hex: "#F2915C")!,
                    primaryText: Color(hex: "#F5F3EE")!,
                    secondaryText: Color(hex: "#A8B2AA")!
                )
            }
            return BaseColors(
                canvas: Color(hex: "#FAF6EE")!,
                card: Color(hex: "#FFFDF9")!,
                innerChip: Color(hex: "#F3ECE0")!,
                cardBorder: Color(hex: "#EAE0CE")!,
                shadowColor: Color(hex: "#7A5D3A")!.opacity(0.08),
                accent: Color(hex: "#27855B")!,
                onAccent: .white,
                secondaryAccent: Color(hex: "#E87A48")!,
                primaryText: Color(hex: "#26211B")!,
                secondaryText: Color(hex: "#6B6155")!
            )

        case .oatLatte:
            if isDark {
                return BaseColors(
                    canvas: Color(hex: "#191513")!,
                    card: Color(hex: "#251F1C")!,
                    innerChip: Color(hex: "#322A25")!,
                    cardBorder: Color(hex: "#423630")!,
                    shadowColor: .black.opacity(0.35),
                    accent: Color(hex: "#CFA687")!,
                    onAccent: Color(hex: "#191513")!,
                    secondaryAccent: Color(hex: "#EC94A7")!,
                    primaryText: Color(hex: "#FAF4EE")!,
                    secondaryText: Color(hex: "#B8AAA0")!
                )
            }
            return BaseColors(
                canvas: Color(hex: "#F8F2EC")!,
                card: Color(hex: "#FFFDFA")!,
                innerChip: Color(hex: "#F1E7DC")!,
                cardBorder: Color(hex: "#E7DACA")!,
                shadowColor: Color(hex: "#785840")!.opacity(0.09),
                accent: Color(hex: "#7D5B42")!,
                onAccent: .white,
                secondaryAccent: Color(hex: "#DF7C91")!,
                primaryText: Color(hex: "#2C221B")!,
                secondaryText: Color(hex: "#6F5E52")!
            )

        case .ultraNight:
            // Ultra stays dark by default. An explicit light appearance or a
            // light AI palette still needs matching chips, borders and captions.
            if !isDark {
                return BaseColors(
                    canvas: Color(hex: "#F4F6FA")!,
                    card: Color(hex: "#FFFFFF")!,
                    innerChip: Color(hex: "#E8EDF5")!,
                    cardBorder: Color(hex: "#D5DDE8")!,
                    shadowColor: Color(hex: "#213148")!.opacity(0.08),
                    accent: Color(hex: "#AE410C")!,
                    onAccent: .white,
                    secondaryAccent: Color(hex: "#167849")!,
                    primaryText: Color(hex: "#171D29")!,
                    secondaryText: Color(hex: "#4A5568")!
                )
            }
            return BaseColors(
                canvas: Color(hex: "#101319")!,
                card: Color(hex: "#1A1F28")!,
                innerChip: Color(hex: "#242B37")!,
                cardBorder: Color(hex: "#2F3747")!,
                shadowColor: .black.opacity(0.42),
                accent: Color(hex: "#FF6B2B")!,
                onAccent: Color(hex: "#101319")!,
                secondaryAccent: Color(hex: "#34C77B")!,
                primaryText: Color(hex: "#F5F7FA")!,
                secondaryText: Color(hex: "#9BA5B5")!
            )

        case .sunsetCoast:
            if isDark {
                return BaseColors(
                    canvas: Color(hex: "#191423")!,
                    card: Color(hex: "#251E34")!,
                    innerChip: Color(hex: "#322845")!,
                    cardBorder: Color(hex: "#43365B")!,
                    shadowColor: .black.opacity(0.38),
                    accent: Color(hex: "#FF7058")!,
                    onAccent: Color(hex: "#191423")!,
                    secondaryAccent: Color(hex: "#F8B34C")!,
                    primaryText: Color(hex: "#FBF5F2")!,
                    secondaryText: Color(hex: "#B7AAC8")!
                )
            }
            return BaseColors(
                canvas: Color(hex: "#FCF3EE")!,
                card: Color(hex: "#FFFBF9")!,
                innerChip: Color(hex: "#F7E6DE")!,
                cardBorder: Color(hex: "#EED6CA")!,
                shadowColor: Color(hex: "#8F4D3E")!.opacity(0.08),
                accent: Color(hex: "#C9412F")!,
                onAccent: .white,
                secondaryAccent: Color(hex: "#F2A23C")!,
                primaryText: Color(hex: "#2C1E1C")!,
                secondaryText: Color(hex: "#6E5652")!
            )
        }
    }

    /// 根据 WCAG 2.1 相对亮度为自定义主色自动选择深/浅前景色，确保按钮文字对比度 >= 4.5:1。
    static func contrastingForeground(forHex hex: String) -> Color? {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return nil }
        func linearize(_ c: Double) -> Double {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let r = linearize(Double((value >> 16) & 0xFF) / 255.0)
        let g = linearize(Double((value >> 8) & 0xFF) / 255.0)
        let b = linearize(Double(value & 0xFF) / 255.0)
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let contrastWhite = (1.0 + 0.05) / (luminance + 0.05)
        let contrastDark = (luminance + 0.05) / (0.01 + 0.05)
        return contrastDark > contrastWhite ? Color(hex: "#121212")! : .white
    }

    static func defaultGreeting(dogName: String, now: Date = .now) -> (headline: String, subtitle: String) {
        let hour = ChineseFormat.calendar.component(.hour, from: now)
        switch hour {
        case 5..<11:
            return ("早上好", "带 \(dogName) 出门闻闻清晨的草香吧")
        case 11..<14:
            return ("午安", "正午路面升温快，优先走树荫或在家歇一会")
        case 14..<18:
            return ("下午好", "阳光刚好，准备带 \(dogName) 出去转一圈吗")
        case 18..<22:
            return ("傍晚好", "晚风舒服，正是遛狗和社交的好时候")
        default:
            return ("夜深了", "别忘了睡前带 \(dogName) 完成最后一次排泄")
        }
    }
}

extension Color {
    init?(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return nil }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}

/// Shared by the live dashboard and the import preview. A capsule is
/// bounded on tall cards so its corners never overrun the text inset.
struct PhoneModuleOutline: Shape {
    let shape: PhoneHomeModuleShape?
    let fallbackRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let half = min(rect.width, rect.height) / 2
        switch shape {
        case .square:
            return Path(rect)
        case .chamfered:
            let cut = min(17, half * 0.55)
            var p = Path()
            p.move(to: CGPoint(x: rect.minX + cut, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - cut))
            p.addLine(to: CGPoint(x: rect.maxX - cut, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + cut))
            p.closeSubpath()
            return p
        case .capsule:
            return RoundedRectangle(cornerRadius: min(half, 36), style: .circular).path(in: rect)
        case .rounded, nil:
            let radius = shape == .rounded ? min(half * 0.48, 18) : fallbackRadius
            return RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect)
        }
    }
}

struct WarmCardModifier: ViewModifier {
    let palette: DogWalkThemePalette
    var padding: CGFloat? = nil
    var customBackground: Color? = nil
    var outline: PhoneHomeModuleShape? = nil

    func body(content: Content) -> some View {
        let shape = PhoneModuleOutline(shape: outline, fallbackRadius: palette.cardRadius)
        let effectivePadding = max(outline == .capsule ? 14 : 0, padding ?? palette.defaultCardPadding)
        let shadowAlpha = max(0, min(1.5, palette.shadowIntensity))

        content
            .padding(effectivePadding)
            .background {
                if let customBackground {
                    shape.fill(customBackground)
                } else {
                    switch palette.surfaceStyle {
                    case .warmPaper:
                        shape.fill(palette.card)
                    case .liquidGlass:
                        shape.fill(.ultraThinMaterial)
                            .overlay(shape.fill(palette.card.opacity(palette.isDarkCanvas ? 0.35 : 0.55)))
                    case .softElevated:
                        shape.fill(palette.card)
                    case .outlinedMinimal:
                        shape.fill(palette.card)
                    case .tintedGradient:
                        shape.fill(
                            LinearGradient(
                                colors: [palette.card, palette.accent.opacity(palette.isDarkCanvas ? 0.14 : 0.08)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    }
                }
            }
            .overlay {
                switch palette.surfaceStyle {
                case .softElevated:
                    EmptyView()
                case .outlinedMinimal:
                    shape.stroke(palette.cardBorder, lineWidth: 1.3)
                case .liquidGlass:
                    shape.stroke(Color.white.opacity(palette.isDarkCanvas ? 0.18 : 0.65), lineWidth: 1)
                case .warmPaper, .tintedGradient:
                    shape.stroke(palette.cardBorder, lineWidth: 1)
                }
            }
            .shadow(
                color: palette.surfaceStyle == .outlinedMinimal ? .clear : palette.shadowColor.opacity(shadowAlpha),
                radius: palette.surfaceStyle == .softElevated ? 18 : 13,
                x: 0,
                y: palette.surfaceStyle == .softElevated ? 9 : 6
            )
    }
}

struct DogWalkCanvasBackgroundModifier: ViewModifier {
    let palette: DogWalkThemePalette

    func body(content: Content) -> some View {
        content
            .fontDesign(palette.fontDesign)
            .background {
                if let end = palette.canvasGradientEnd {
                    LinearGradient(
                        colors: [palette.canvas, end],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea()
                } else {
                    palette.canvas.ignoresSafeArea()
                }
            }
    }
}

extension View {
    func warmCard(_ palette: DogWalkThemePalette, padding: CGFloat? = nil, customBackground: Color? = nil, shape: PhoneHomeModuleShape? = nil) -> some View {
        modifier(WarmCardModifier(palette: palette, padding: padding, customBackground: customBackground, outline: shape))
    }

    func dogWalkCanvas(_ palette: DogWalkThemePalette) -> some View {
        modifier(DogWalkCanvasBackgroundModifier(palette: palette))
    }
}

struct WarmRingGauge: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    let progress: Double
    let primaryValue: String
    let unitLabel: String
    let accent: Color
    let secondaryAccent: Color
    let trackColor: Color
    var size: CGFloat = 94

    var body: some View {
        let amount = reduceMotion || appeared ? min(1, max(0, progress)) : 0
        ZStack {
            Circle()
                .stroke(trackColor, lineWidth: 10)
            Circle()
                .trim(from: 0, to: amount)
                .stroke(
                    AngularGradient(
                        gradient: Gradient(colors: [accent, secondaryAccent, accent]),
                        center: .center
                    ),
                    style: StrokeStyle(lineWidth: 10, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .smooth(duration: 0.65), value: amount)
                .onAppear { appeared = true }

            VStack(spacing: 1) {
                Text(primaryValue)
                    .walkNumber(primaryValue)
                    .font(.system(.title2, design: .rounded, weight: .bold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(unitLabel)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .padding(.horizontal, 12)
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("今日遛狗时长进度")
        .accessibilityValue("\(primaryValue) \(unitLabel)，已完成 \(Int((min(1, max(0, progress)) * 100).rounded()))%")
    }
}

struct WalkPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.77 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(reduceMotion ? nil : .spring(duration: configuration.isPressed ? 0.13 : 0.29, bounce: 0.2),
                       value: configuration.isPressed)
    }
}

private struct WalkNumber<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let value: Value

    func body(content: Content) -> some View {
        content
            .contentTransition(reduceMotion ? .identity : .numericText())
            .animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: value)
    }
}

extension View {
    func walkNumber<Value: Equatable>(_ value: Value) -> some View {
        modifier(WalkNumber(value: value))
    }
}

struct WalkMapBadge: View {
    let symbol: String
    let tint: Color
    var foreground: Color = .white
    var size: CGFloat = 25

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.35, style: .continuous)
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .bold))
            .foregroundStyle(foreground)
            .frame(width: size, height: size)
            .background(tint, in: shape)
            .overlay(shape.strokeBorder(.white, lineWidth: 1.6))
            .shadow(color: .black.opacity(0.19), radius: 3, y: 2)
    }
}

extension WalkEventType {
    var mapTint: Color {
        switch self {
        case .pee: .blue
        case .poop: .brown
        case .social: .purple
        case .photo: .orange
        case .note: .cyan
        }
    }
}
