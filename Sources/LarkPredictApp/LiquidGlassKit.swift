import AppKit
import SwiftUI

/// Washi Liquid Glass (和纸液态玻璃) Design System:
/// Fuses Japanese Washi Bauhaus 6-color editorial discipline (#111111 / #333333 / #777777 / #BEB8AD / #E6E1D7 / #F6F4EE
/// + Warm Sumi Dark #1C1B18 / #F4F0E6) with native macOS 26+ Liquid Glass optical refraction & spring physics.
enum LiquidGlassTokens {
    // --- Core 6-Color Washi Bauhaus Light Palette ---
    static let washiCanvas = Color(red: 0xF6 / 255.0, green: 0xF4 / 255.0, blue: 0xEE / 255.0)       // #F6F4EE
    static let washiPaper = Color(red: 0xFB / 255.0, green: 0xF9 / 255.0, blue: 0xF5 / 255.0)        // #FBF9F5
    static let sandstone = Color(red: 0xE6 / 255.0, green: 0xE1 / 255.0, blue: 0xD7 / 255.0)         // #E6E1D7
    static let hairlineLight = Color(red: 0xDD / 255.0, green: 0xD7 / 255.0, blue: 0xCB / 255.0)     // #DDD7CB
    static let borderTaupe = Color(red: 0xBE / 255.0, green: 0xB8 / 255.0, blue: 0xAD / 255.0)       // #BEB8AD
    static let inkPrimaryLight = Color(red: 0x11 / 255.0, green: 0x11 / 255.0, blue: 0x11 / 255.0)   // #111111
    static let inkSecondaryLight = Color(red: 0x33 / 255.0, green: 0x33 / 255.0, blue: 0x33 / 255.0) // #333333
    static let inkMutedLight = Color(red: 0x77 / 255.0, green: 0x77 / 255.0, blue: 0x77 / 255.0)     // #777777

    // --- Warm Sumi Dark Companion ---
    static let sumiCanvas = Color(red: 0x1C / 255.0, green: 0x1B / 255.0, blue: 0x18 / 255.0)        // #1C1B18
    static let sumiElevated = Color(red: 0x27 / 255.0, green: 0x25 / 255.0, blue: 0x20 / 255.0)      // #272520
    static let sumiTrack = Color(red: 0x2F / 255.0, green: 0x2C / 255.0, blue: 0x27 / 255.0)         // #2F2C27
    static let sumiBorderRim = Color(red: 0x4A / 255.0, green: 0x46 / 255.0, blue: 0x3E / 255.0)     // #4A463E
    static let sumiBorderStrong = Color(red: 0x6C / 255.0, green: 0x66 / 255.0, blue: 0x5B / 255.0)  // #6C665B
    static let sumiInkPrimary = Color(red: 0xF4 / 255.0, green: 0xF0 / 255.0, blue: 0xE6 / 255.0)    // #F4F0E6
    static let sumiInkSecondary = Color(red: 0xC4 / 255.0, green: 0xBE / 255.0, blue: 0xB3 / 255.0)  // #C4BEB3
    static let sumiInkMuted = Color(red: 0x8E / 255.0, green: 0x88 / 255.0, blue: 0x7D / 255.0)      // #8E887D

    // --- Restrained Semantic Ink Accents (Zero Neon SaaS Blue) ---
    static let mossLight = Color(red: 0x3F / 255.0, green: 0x6A / 255.0, blue: 0x4F / 255.0)         // #3F6A4F
    static let mossDark = Color(red: 0x78 / 255.0, green: 0xB8 / 255.0, blue: 0x8E / 255.0)          // #78B88E
    static let ochreLight = Color(red: 0x9C / 255.0, green: 0x6B / 255.0, blue: 0x21 / 255.0)        // #9C6B21
    static let ochreDark = Color(red: 0xDF / 255.0, green: 0xAE / 255.0, blue: 0x5B / 255.0)         // #DFAE5B
    static let terracottaLight = Color(red: 0xA6 / 255.0, green: 0x3D / 255.0, blue: 0x32 / 255.0)   // #A63D32
    static let terracottaDark = Color(red: 0xD8 / 255.0, green: 0x72 / 255.0, blue: 0x66 / 255.0)    // #D87266

    // Primary signature accent: Sumi Ink / Moss hybrid (replaces old #3291FF SaaS blue)
    static let accent = mossLight
    static let accentDeep = inkPrimaryLight

    // --- Adaptive Helpers ---
    static func canvas(for scheme: ColorScheme) -> Color {
        scheme == .dark ? sumiCanvas : washiCanvas
    }

    static func paper(for scheme: ColorScheme) -> Color {
        scheme == .dark ? sumiElevated : washiPaper
    }

    static func track(for scheme: ColorScheme) -> Color {
        scheme == .dark ? sumiTrack : sandstone
    }

    static func hairline(for scheme: ColorScheme) -> Color {
        scheme == .dark ? sumiBorderRim : hairlineLight
    }

    static func rim(for scheme: ColorScheme) -> Color {
        scheme == .dark ? sumiBorderStrong : borderTaupe
    }

    static func ink(for scheme: ColorScheme) -> Color {
        scheme == .dark ? sumiInkPrimary : inkPrimaryLight
    }

    static func inkSecondary(for scheme: ColorScheme) -> Color {
        scheme == .dark ? sumiInkSecondary : inkSecondaryLight
    }

    static func inkMuted(for scheme: ColorScheme) -> Color {
        scheme == .dark ? sumiInkMuted : inkMutedLight
    }

    static func invertedInk(for scheme: ColorScheme) -> Color {
        scheme == .dark ? inkPrimaryLight : washiCanvas
    }

    static func moss(for scheme: ColorScheme) -> Color {
        scheme == .dark ? mossDark : mossLight
    }

    static func ochre(for scheme: ColorScheme) -> Color {
        scheme == .dark ? ochreDark : ochreLight
    }

    static func terracotta(for scheme: ColorScheme) -> Color {
        scheme == .dark ? terracottaDark : terracottaLight
    }

    static func defaultGlassTint(for scheme: ColorScheme) -> Color {
        scheme == .dark ? sumiCanvas.opacity(0.42) : washiCanvas.opacity(0.40)
    }

    /// Matches `PRESS = { omega: 16, zeta: 0.6 }` spring physics.
    static let pressSpring = Animation.spring(response: 0.28, dampingFraction: 0.62)
    static let lensSpring = Animation.spring(response: 0.24, dampingFraction: 0.76)
    static let morphSpring = Animation.spring(response: 0.30, dampingFraction: 0.78)
}

/// Share verb: groups sibling glass surfaces into a single compositor sampling pass on macOS 26+.
struct LiquidGlassContainer<Content: View>: View {
    private let spacing: CGFloat
    private let content: Content

    init(spacing: CGFloat = 8, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

/// Translucent Japanese Shoji-paper × Apple Liquid Glass window canvas.
struct WashiGlassCanvas: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if !reduceTransparency {
                Rectangle().fill(.ultraThinMaterial)
            }
            LiquidGlassTokens.canvas(for: colorScheme)
                .opacity(reduceTransparency ? 1.0 : (colorScheme == .dark ? 0.84 : 0.82))
        }
        .ignoresSafeArea()
    }
}

/// Crisp 1px warm editorial hairline divider.
struct WashiHairline: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Rectangle()
            .fill(LiquidGlassTokens.hairline(for: colorScheme))
            .frame(height: 1)
    }
}

/// Wide-tracked uppercase Bauhaus editorial micro-label.
struct WashiMicroLabel: View {
    @Environment(\.colorScheme) private var colorScheme
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .tracking(1.5)
            .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))
    }
}

/// Signature Washi Bauhaus `WEIGHT GAUGE` capsule progress bar fused with Liquid Glass sheen.
struct WashiCapsuleGauge: View {
    @Environment(\.colorScheme) private var colorScheme
    let ratio: Double
    var height: CGFloat = 9
    var tint: Color? = nil

    var body: some View {
        let clamped = max(0.0, min(1.0, ratio))
        let fillColor = tint ?? LiquidGlassTokens.ink(for: colorScheme)
        GeometryReader { geo in
            let innerW = max(0, (geo.size.width - 2.5) * clamped)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(LiquidGlassTokens.track(for: colorScheme))
                if innerW > 0.5 {
                    Capsule()
                        .fill(fillColor)
                        .frame(width: max(height - 2.5, innerW))
                        .padding(1.25)
                }
                Capsule()
                    .strokeBorder(LiquidGlassTokens.ink(for: colorScheme).opacity(colorScheme == .dark ? 0.78 : 0.90), lineWidth: 1.15)
            }
        }
        .frame(height: height)
    }
}

/// High-DPI Bear 2 mascot mark loaded from bundled `LarkPredictBear.png` (falls back to app icon).
struct WashiBearAvatar: View {
    @Environment(\.colorScheme) private var colorScheme
    var size: CGFloat = 40

    private static let cachedImage: NSImage? = {
        if let url = Bundle.main.url(forResource: "LarkPredictBear", withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        return NSApp.applicationIconImage
    }()

    var body: some View {
        Group {
            if let img = Self.cachedImage {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                    .fill(LiquidGlassTokens.sumiCanvas)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(colorScheme == .dark ? 0.26 : 0.45),
                            LiquidGlassTokens.ink(for: colorScheme).opacity(0.18),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.75
                )
        )
    }
}

private struct LiquidGlassSurfaceModifier<S: InsettableShape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    let shape: S
    let tint: Color?
    let interactive: Bool

    func body(content: Content) -> some View {
        let effectiveTint = tint ?? LiquidGlassTokens.defaultGlassTint(for: colorScheme)
        if #available(macOS 26.0, *) {
            if !reduceTransparency {
                content
                    .glassEffect(configuredGlass(tint: effectiveTint), in: shape)
                    .overlay(
                        shape.strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(colorScheme == .dark ? 0.22 : 0.65),
                                    LiquidGlassTokens.rim(for: colorScheme).opacity(colorScheme == .dark ? 0.55 : 0.45),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.75
                        )
                    )
            } else {
                fallbackSurface(for: content, tint: effectiveTint)
            }
        } else {
            fallbackSurface(for: content, tint: effectiveTint)
        }
    }

    @ViewBuilder
    private func fallbackSurface(for content: Content, tint: Color) -> some View {
        content
            .background {
                ZStack {
                    if reduceTransparency {
                        shape.fill(LiquidGlassTokens.paper(for: colorScheme))
                    } else {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(tint)
                    }
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(colorScheme == .dark ? 0.22 : 0.72),
                            LiquidGlassTokens.rim(for: colorScheme).opacity(colorScheme == .dark ? 0.55 : 0.55),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.85
                )
            )
    }

    @available(macOS 26.0, *)
    private func configuredGlass(tint: Color) -> Glass {
        var glass: Glass = .regular.tint(tint)
        if interactive {
            glass = glass.interactive()
        }
        return glass
    }
}

private struct LiquidGlassMorphIDModifier: ViewModifier {
    let id: String
    let namespace: Namespace.ID

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffectID(id, in: namespace)
        } else {
            content
        }
    }
}

extension View {
    func liquidGlassSurface<S: InsettableShape>(
        in shape: S = Capsule(),
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(LiquidGlassSurfaceModifier(shape: shape, tint: tint, interactive: interactive))
    }

    func liquidGlassMorphID(_ id: String, in namespace: Namespace.ID) -> some View {
        modifier(LiquidGlassMorphIDModifier(id: id, namespace: namespace))
    }
}

/// Press verb: Washi Ink-Inversion capsule button fused with Liquid Glass spring physics.
struct LiquidGlassButtonStyle: ButtonStyle {
    let prominent: Bool
    let tint: Color?

    init(prominent: Bool = false, tint: Color? = nil) {
        self.prominent = prominent
        self.tint = tint
    }

    func makeBody(configuration: Configuration) -> some View {
        LiquidGlassButtonBody(
            configuration: configuration,
            prominent: prominent,
            tint: tint
        )
    }

    private struct LiquidGlassButtonBody: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        let configuration: Configuration
        let prominent: Bool
        let tint: Color?

        var body: some View {
            let scale: CGFloat = reduceMotion
                ? 1.0
                : (configuration.isPressed ? 0.975 : (isHovered ? 1.015 : 1.0))

            let baseFill: Color = {
                if prominent {
                    if let tint { return tint.opacity(isEnabled ? 0.90 : 0.45) }
                    return LiquidGlassTokens.ink(for: colorScheme).opacity(isEnabled ? 0.94 : 0.45)
                }
                return isHovered
                    ? LiquidGlassTokens.track(for: colorScheme).opacity(0.85)
                    : LiquidGlassTokens.paper(for: colorScheme).opacity(0.70)
            }()

            let labelColor: Color = {
                if prominent {
                    return tint != nil ? Color.white : LiquidGlassTokens.invertedInk(for: colorScheme)
                }
                return tint ?? LiquidGlassTokens.ink(for: colorScheme)
            }()

            let strokeColor: Color = {
                if prominent {
                    return (tint ?? LiquidGlassTokens.ink(for: colorScheme)).opacity(0.65)
                }
                return (tint ?? LiquidGlassTokens.inkSecondary(for: colorScheme)).opacity(isHovered ? 0.72 : 0.38)
            }()

            configuration.label
                .font(.system(size: 12, weight: prominent ? .semibold : .medium))
                .foregroundStyle(labelColor)
                .padding(.horizontal, 13)
                .padding(.vertical, 6)
                .background(Capsule().fill(baseFill))
                .liquidGlassSurface(
                    in: Capsule(),
                    tint: prominent ? (tint ?? LiquidGlassTokens.ink(for: colorScheme)).opacity(0.28) : nil,
                    interactive: true
                )
                .overlay(Capsule().strokeBorder(strokeColor, lineWidth: 0.8))
                .opacity(isEnabled ? 1.0 : 0.50)
                .scaleEffect(scale)
                .animation(reduceMotion ? nil : LiquidGlassTokens.pressSpring, value: configuration.isPressed)
                .animation(reduceMotion ? nil : LiquidGlassTokens.pressSpring, value: isHovered)
                .onHover { isHovered = $0 }
        }
    }
}

/// Merge verb: Sumi Ink × Washi Liquid Glass droplet action button.
struct LiquidGlassActionDroplet: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var mergeNS

    let title: String
    let runningTitle: String
    let systemImage: String
    let isRunning: Bool
    let action: () -> Void

    var body: some View {
        let inkFill = LiquidGlassTokens.ink(for: colorScheme)
        let fg = LiquidGlassTokens.invertedInk(for: colorScheme)

        Button(action: action) {
            LiquidGlassContainer(spacing: 6) {
                HStack(spacing: isRunning ? 0 : 6) {
                    HStack(spacing: 6) {
                        if isRunning {
                            ProgressView()
                                .controlSize(.small)
                                .tint(fg)
                        }
                        Text(isRunning ? runningTitle : title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(fg)
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(inkFill.opacity(0.94)))
                    .liquidGlassSurface(in: Capsule(), tint: inkFill.opacity(0.32), interactive: true)
                    .liquidGlassMorphID("action-body", in: mergeNS)

                    if !isRunning {
                        Image(systemName: systemImage)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(fg)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(inkFill.opacity(0.94)))
                            .liquidGlassSurface(in: Circle(), tint: inkFill.opacity(0.32), interactive: true)
                            .liquidGlassMorphID("action-drop", in: mergeNS)
                    }
                }
            }
            .animation(reduceMotion ? nil : LiquidGlassTokens.morphSpring, value: isRunning)
        }
        .buttonStyle(.plain)
        .disabled(isRunning)
    }
}

/// Flow verb: restrained Washi editorial pill stamp with crisp hairline border.
struct LiquidGlassBadge: View {
    @Environment(\.colorScheme) private var colorScheme
    let text: String
    var color: Color? = nil

    var body: some View {
        let resolved = color ?? LiquidGlassTokens.inkSecondary(for: colorScheme)
        Text(text)
            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(resolved)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(Capsule().fill(resolved.opacity(colorScheme == .dark ? 0.16 : 0.10)))
            .overlay(
                Capsule()
                    .strokeBorder(resolved.opacity(0.30), lineWidth: 0.7)
            )
    }
}

/// Travel verb: sliding Sumi Ink / Washi optical lens gliding cleanly across tabs.
struct LiquidGlassTabs<Selection: Hashable>: View {
    struct Option: Identifiable {
        let id: Selection
        let title: String
        let icon: String
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var tabNS

    let options: [Option]
    @Binding var selection: Selection

    var body: some View {
        LiquidGlassContainer(spacing: 4) {
            HStack(spacing: 4) {
                ForEach(options) { option in
                    let isSelected = (selection == option.id)
                    Button {
                        if reduceMotion {
                            selection = option.id
                        } else {
                            withAnimation(LiquidGlassTokens.lensSpring) {
                                selection = option.id
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: option.icon)
                                .font(.system(size: 11, weight: .semibold))
                            Text(option.title)
                                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        }
                        .foregroundStyle(
                            isSelected
                                ? LiquidGlassTokens.invertedInk(for: colorScheme)
                                : LiquidGlassTokens.inkSecondary(for: colorScheme)
                        )
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(LiquidGlassTokens.ink(for: colorScheme).opacity(0.92))
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.28 : 0.22), lineWidth: 0.7)
                                    )
                                    .matchedGeometryEffect(id: "tab-lens", in: tabNS)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .liquidGlassSurface(in: Capsule(), interactive: false)
        }
    }
}

/// Hold verb: Editorial Washi Paper × Liquid Glass `.thinMaterial` card with 1px warm specular rim.
struct LiquidGlassCard<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    let title: String?
    let subtitle: String?
    let microLabel: String?
    private let content: Content

    init(
        _ title: String? = nil,
        subtitle: String? = nil,
        microLabel: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.microLabel = microLabel
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if (microLabel != nil && !(microLabel?.isEmpty ?? true)) || (title != nil && !(title?.isEmpty ?? true)) {
                VStack(alignment: .leading, spacing: 3) {
                    if let microLabel, !microLabel.isEmpty {
                        WashiMicroLabel(text: microLabel)
                    }
                    if let title, !title.isEmpty {
                        Text(title)
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(LiquidGlassTokens.ink(for: colorScheme))
                    }
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))
                    }
                }
            }
            content
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                if !reduceTransparency {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(.thinMaterial)
                }
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(LiquidGlassTokens.paper(for: colorScheme).opacity(reduceTransparency ? 1.0 : (colorScheme == .dark ? 0.74 : 0.78)))
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(colorScheme == .dark ? 0.18 : 0.72),
                            LiquidGlassTokens.hairline(for: colorScheme),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
        )
    }
}
