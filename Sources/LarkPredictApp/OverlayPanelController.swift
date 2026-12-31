import AppKit
import CoreGraphics
import Foundation
import LarkPredictCore
import SwiftUI

/// Non-activating borderless floating panel that never steals key focus from Lark.
private final class NonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Hosting view accepting first-mouse clicks immediately without requiring window activation.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Persistent view model owned by `OverlayPanelController` so SwiftUI keeps one view identity across morphs.
@MainActor
final class OverlayViewModel: ObservableObject {
    @Published var displayState: OverlayDisplayState = .hidden
    @Published var sendsOnClick: Bool = false
    var onSelectSuggestion: ((ReplySuggestion, Bool) -> Void)?
    var onSelectReaction: ((ReactionSuggestion) -> Void)?
    var onUndoReaction: (() -> Void)?
    var onAcceptContinuation: ((String) -> Void)?
    var onAcceptDraftRewrite: (() -> Void)?
    var onRefresh: (() -> Void)?
    var onDismiss: (() -> Void)?
}

/// Controls the floating Washi Liquid Glass prediction bar anchored above the Lark message input area.
@MainActor
final class OverlayPanelController {
    var onSelectSuggestion: ((ReplySuggestion, Bool) -> Void)? {
        didSet { viewModel.onSelectSuggestion = onSelectSuggestion }
    }
    var onSelectReaction: ((ReactionSuggestion) -> Void)? {
        didSet { viewModel.onSelectReaction = onSelectReaction }
    }
    var onUndoReaction: (() -> Void)? {
        didSet { viewModel.onUndoReaction = onUndoReaction }
    }
    var onAcceptContinuation: ((String) -> Void)? {
        didSet { viewModel.onAcceptContinuation = onAcceptContinuation }
    }
    var onAcceptDraftRewrite: (() -> Void)? {
        didSet { viewModel.onAcceptDraftRewrite = onAcceptDraftRewrite }
    }
    var onRefreshRequested: (() -> Void)? {
        didSet { viewModel.onRefresh = onRefreshRequested }
    }
    var onDismissRequested: (() -> Void)? {
        didSet { viewModel.onDismiss = onDismissRequested }
    }

    var displayState: OverlayDisplayState { viewModel.displayState }
    var isVisible: Bool {
        viewModel.displayState != .hidden && (panel?.isVisible ?? false)
    }

    private let viewModel = OverlayViewModel()
    private let panelBreathingMargin: CGFloat = 3
    private var panel: NonActivatingPanel?
    private var hostingView: FirstMouseHostingView<OverlayBarView>?
    private var lastWindowFrameCG: CGRect = .zero
    private var lastInputFrameCG: CGRect?
    private var verticalOffset: CGFloat = 3
    private let themeSampler = OverlayThemeSampler()
    private var detectedIsDark: Bool?
    private var themeSampleInFlight = false
    private var lastThemeSampleAt = Date.distantPast

    func updateVerticalOffset(_ offset: CGFloat) {
        verticalOffset = offset
        repositionIfVisible()
    }

    func updateSendsOnClick(_ on: Bool) {
        viewModel.sendsOnClick = on
    }

    func updateGeometry(windowFrameCG: CGRect, inputBoxFrameCG: CGRect?) {
        lastWindowFrameCG = windowFrameCG
        lastInputFrameCG = inputBoxFrameCG
        repositionIfVisible()
        requestThemeSampleIfDue()
    }

    /// Re-samples the Lark surface theme at most every few seconds. Sampling piggybacks on
    /// geometry updates because those arrive right after chat switches — seconds before the
    /// prediction returns — so the overlay practically never flashes the wrong theme.
    private func requestThemeSampleIfDue(force: Bool = false) {
        guard !themeSampleInFlight else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastThemeSampleAt) > 4 else { return }
        guard lastWindowFrameCG.width > 50, lastWindowFrameCG.height > 50 else { return }
        themeSampleInFlight = true
        lastThemeSampleAt = now
        let winFrame = lastWindowFrameCG
        let inputFrame = lastInputFrameCG
        Task { [weak self] in
            guard let self else { return }
            let isDark = await themeSampler.sampleTheme(windowFrameCG: winFrame, inputBoxFrameCG: inputFrame)
            themeSampleInFlight = false
            if let isDark {
                applyDetectedTheme(isDark)
            }
        }
    }

    private func applyDetectedTheme(_ isDark: Bool) {
        guard detectedIsDark != isDark else { return }
        detectedIsDark = isDark
        let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        hostingView?.appearance = appearance
        panel?.appearance = appearance
        AppLog.info("Overlay theme sample isDark=\(isDark)")
    }

    func show(_ state: OverlayDisplayState, windowFrameCG: CGRect? = nil, inputBoxFrameCG: CGRect? = nil) {
        if let windowFrameCG {
            lastWindowFrameCG = windowFrameCG
            lastInputFrameCG = inputBoxFrameCG
        }

        if case .hidden = state {
            hide()
            return
        }

        if detectedIsDark == nil {
            requestThemeSampleIfDue(force: true)
        }

        let panel = ensurePanel()
        let wasVisible = panel.isVisible

        viewModel.displayState = state

        hostingView?.invalidateIntrinsicContentSize()
        hostingView?.layoutSubtreeIfNeeded()

        let fittingSize = hostingView?.fittingSize ?? NSSize(width: 540, height: 60)
        let targetSize = NSSize(
            width: min(max(fittingSize.width, 140), 980),
            height: max(fittingSize.height, 30)
        )

        let frame = computeTargetFrame(size: targetSize)
        if !frameApproximatelyEqual(panel.frame, frame) {
            panel.setFrame(frame, display: true)
        }
        hostingView?.frame = NSRect(origin: .zero, size: frame.size)
        hostingView?.layoutSubtreeIfNeeded()

        if !wasVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.05
                panel.animator().alphaValue = 1
            }
        } else {
            panel.orderFrontRegardless()
        }
    }

    func hide() {
        viewModel.displayState = .hidden
        panel?.orderOut(nil)
    }

    private func repositionIfVisible() {
        guard isVisible, let panel else { return }
        let frame = computeTargetFrame(size: panel.frame.size)
        if !frameApproximatelyEqual(panel.frame, frame) {
            panel.setFrame(frame, display: true)
        }
    }

    private func computeTargetFrame(size: NSSize) -> CGRect {
        guard lastWindowFrameCG.width > 50, lastWindowFrameCG.height > 50 else {
            let fallbackScreen = NSScreen.main?.visibleFrame ?? NSRect(x: 100, y: 100, width: 1200, height: 760)
            return NSRect(x: fallbackScreen.midX - size.width / 2, y: fallbackScreen.minY + 120, width: size.width, height: size.height)
        }
        let mainHeight = CGDisplayBounds(CGMainDisplayID()).height
        let visibleFrames = NSScreen.screens.map { $0.visibleFrame }
        return OverlayGeometry.computeOverlayFrame(
            windowFrameCG: lastWindowFrameCG,
            inputBoxFrameCG: lastInputFrameCG,
            panelSize: size,
            verticalOffset: verticalOffset - panelBreathingMargin,
            mainDisplayHeight: mainHeight,
            screenVisibleFramesAppKit: visibleFrames
        )
    }

    private func frameApproximatelyEqual(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.origin.x - b.origin.x) < 0.5 &&
            abs(a.origin.y - b.origin.y) < 0.5 &&
            abs(a.size.width - b.size.width) < 0.5 &&
            abs(a.size.height - b.size.height) < 0.5
    }

    private func ensurePanel() -> NonActivatingPanel {
        if let panel { return panel }
        let created = NonActivatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 60),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        created.level = .floating
        created.isOpaque = false
        created.backgroundColor = .clear
        if #available(macOS 26.0, *) {
            created.hasShadow = false
        } else {
            created.hasShadow = true
        }
        created.hidesOnDeactivate = false
        created.isFloatingPanel = true
        created.becomesKeyOnlyIfNeeded = false
        created.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]

        let hv = FirstMouseHostingView(rootView: OverlayBarView(viewModel: viewModel))
        if let detectedIsDark {
            let appearance = NSAppearance(named: detectedIsDark ? .darkAqua : .aqua)
            hv.appearance = appearance
            created.appearance = appearance
        }
        created.contentView = hv
        self.hostingView = hv
        self.panel = created
        return created
    }
}

/// Glass picks its own light or dark look from what is behind it, and hands that look to the views
/// inside it. Text placed on glass has to read it there; the bar's own scheme can be the opposite.
private struct OnGlass<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder let content: (ColorScheme) -> Content

    var body: some View { content(scheme) }
}

private struct OverlayBarView: View {
    @ObservedObject var viewModel: OverlayViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var hoverNS
    @State private var hoveredSuggestionId: String?
    @State private var hoveredReactionId: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if case .suggestions(_, _, _, _, let ask?) = viewModel.displayState {
                askLine(ask)
            }
            bar
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
        .fixedSize()
    }

    private func askLine(_ ask: String) -> some View {
        OnGlass { scheme in
            HStack(spacing: 5) {
                Text("要你")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(LiquidGlassTokens.terracotta(for: scheme))
                Text(ask)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(LiquidGlassTokens.ink(for: scheme))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
        .liquidGlassSurface(in: Capsule(), interactive: false)
        .accessibilityElement(children: .combine)
    }

    private var bar: some View {
        HStack(spacing: 8) {
            switch viewModel.displayState {
            case .hidden:
                EmptyView()

            case .loading:
                loadingBody

            case .loadingWithReactions(let reactions):
                if !reactions.isEmpty {
                    reactionDropletCluster(reactions: Array(reactions.prefix(3)))
                }
                loadingBody
                actionCluster(showRefresh: false)

            case .suggestions(let items, let reactions, let usedVisual, let reactionsLoading, _):
                if !reactions.isEmpty {
                    reactionDropletCluster(reactions: Array(reactions.prefix(3)))
                } else if reactionsLoading {
                    reactionLoadingPlaceholder
                }
                if !items.isEmpty {
                    suggestionsBody(items: Array(items.prefix(3)), usedVisual: usedVisual)
                }
                actionCluster(showRefresh: true)

            case .continuation(let suffix):
                continuationBody(suffix: suffix)
                actionCluster(showRefresh: false)

            case .draftRewrite(let rewrite):
                draftRewriteBody(rewrite)
                actionCluster(showRefresh: false)

            case .reactionFeedback(let feedback):
                reactionFeedbackBody(feedback)
                actionCluster(showRefresh: false)
            }
        }
    }

    private func reactionDropletCluster(reactions: [ReactionSuggestion]) -> some View {
        HStack(spacing: 3) {
            ForEach(reactions) { reaction in
                let isHovered = (hoveredReactionId == reaction.id)
                ReactionDropletItem(
                    reaction: reaction,
                    isHovered: isHovered
                ) {
                    viewModel.onSelectReaction?(reaction)
                }
                .onHover { hovering in
                    if reduceMotion {
                        hoveredReactionId = hovering ? reaction.id : (hoveredReactionId == reaction.id ? nil : hoveredReactionId)
                    } else {
                        withAnimation(LiquidGlassTokens.pressSpring) {
                            if hovering {
                                hoveredReactionId = reaction.id
                            } else if hoveredReactionId == reaction.id {
                                hoveredReactionId = nil
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .liquidGlassSurface(in: Capsule(), interactive: true)
    }

    /// Fixed-width placeholder while the decoupled reaction track is still running after text arrived first,
    /// preventing text pills from shifting horizontally when reaction droplets land.
    private var reactionLoadingPlaceholder: some View {
        HStack(spacing: 6) {
            WashiThinkingDots()
            Text("表情")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(LiquidGlassTokens.inkMuted(for: colorScheme))
                .lineLimit(1)
        }
        .frame(width: 96)
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .liquidGlassSurface(in: Capsule(), interactive: false)
    }

    @ViewBuilder
    private func reactionFeedbackBody(_ feedback: ReactionFeedbackState) -> some View {
        switch feedback {
        case .sending(_, let glyph):
            HStack(spacing: 8) {
                WashiThinkingDots()
                Text("正在表态 \(glyph)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(LiquidGlassTokens.inkSecondary(for: colorScheme))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 2)
            .liquidGlassSurface(in: Capsule(), interactive: false)

        case .applied(_, _, _, let glyph, _):
            let moss = LiquidGlassTokens.moss(for: colorScheme)
            HStack(spacing: 8) {
                Circle()
                    .fill(moss)
                    .frame(width: 6, height: 6)
                Text("已表态 \(glyph)")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(LiquidGlassTokens.ink(for: colorScheme))
                Button {
                    viewModel.onUndoReaction?()
                } label: {
                    Text("撤销")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(LiquidGlassTokens.invertedInk(for: colorScheme))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule()
                                .fill(LiquidGlassTokens.ink(for: colorScheme).opacity(0.90))
                        )
                }
                .buttonStyle(.plain)
                .help("撤回刚才添加的表情表态")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 2)
            .liquidGlassSurface(in: Capsule(), interactive: true)

        case .failed(let message):
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(LiquidGlassTokens.terracotta(for: colorScheme))
                Text(message.isEmpty ? "表态发送失败" : message)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(LiquidGlassTokens.ink(for: colorScheme))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 260, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 2)
            .liquidGlassSurface(in: Capsule(), interactive: true)
        }
    }

    private var loadingBody: some View {
        HStack(spacing: 9) {
            WashiThinkingDots()
            Text("正在思考回复")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LiquidGlassTokens.inkSecondary(for: colorScheme))
            LoadingPulsePill(width: 74)
            LoadingPulsePill(width: 62)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 2)
        .liquidGlassSurface(in: Capsule(), interactive: false)
    }

    private func suggestionsBody(items: [ReplySuggestion], usedVisual: Bool) -> some View {
        HStack(spacing: 2) {
            if viewModel.sendsOnClick {
                Image(systemName: "paperplane")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(LiquidGlassTokens.inkSecondary(for: colorScheme))
                    .help("点击即直接发送（按住 ⇧ 只填入）")
                    .padding(.leading, 8)
                    .padding(.trailing, 2)
            }

            if usedVisual {
                Image(systemName: "eye")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(LiquidGlassTokens.moss(for: colorScheme))
                    .help("已结合屏幕视觉上下文")
                    .padding(.leading, 8)
                    .padding(.trailing, 2)
            }

            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    Rectangle()
                        .fill(LiquidGlassTokens.hairline(for: colorScheme))
                        .frame(width: 1, height: 15)
                }
                let isHovered = (hoveredSuggestionId == item.id)
                SuggestionGlassItem(
                    index: index + 1,
                    suggestion: item,
                    sendsOnClick: viewModel.sendsOnClick,
                    isHovered: isHovered,
                    hoverNS: hoverNS
                ) {
                    let shiftHeld = NSEvent.modifierFlags.contains(.shift)
                    viewModel.onSelectSuggestion?(item, shiftHeld)
                }
                .onHover { hovering in
                    if reduceMotion {
                        hoveredSuggestionId = hovering ? item.id : (hoveredSuggestionId == item.id ? nil : hoveredSuggestionId)
                    } else {
                        withAnimation(LiquidGlassTokens.lensSpring) {
                            if hovering {
                                hoveredSuggestionId = item.id
                            } else if hoveredSuggestionId == item.id {
                                hoveredSuggestionId = nil
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .liquidGlassSurface(in: Capsule(), interactive: true)
    }

    @ViewBuilder
    private func draftRewriteBody(_ rewrite: DraftRewriteState) -> some View {
        switch rewrite {
        case .working:
            OnGlass { scheme in
                HStack(spacing: 9) {
                    WashiThinkingDots()
                    Text("正在连成一句")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(LiquidGlassTokens.inkSecondary(for: scheme))
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 3)
            .liquidGlassSurface(in: Capsule(), interactive: false)
        case .ready(let sentence):
            tabPill(label: "替换", text: sentence, maxTextWidth: 460, lineLimit: 3) { viewModel.onAcceptDraftRewrite?() }
        case .note(let note):
            OnGlass { scheme in
                Text(note)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(LiquidGlassTokens.inkSecondary(for: scheme))
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 3)
            .liquidGlassSurface(in: Capsule(), interactive: false)
        }
    }

    private func continuationBody(suffix: String) -> some View {
        tabPill(label: "续写", text: suffix, maxTextWidth: 320, lineLimit: 1) { viewModel.onAcceptContinuation?(suffix) }
    }

    private func tabPill(label: String, text: String, maxTextWidth: CGFloat, lineLimit: Int, action: @escaping () -> Void) -> some View {
        // The panel sizes itself to the ideal size, and text with only a maximum width reports one
        // line there. A definite width makes it report every line it wraps to.
        let natural = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12.5)]).width
        let textWidth = min(ceil(natural) + 2, maxTextWidth)
        return Button(action: action) {
            OnGlass { scheme in
                HStack(spacing: 7) {
                    Text("Tab")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .fixedSize()
                        .foregroundStyle(LiquidGlassTokens.ink(for: scheme))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(LiquidGlassTokens.track(for: scheme))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(LiquidGlassTokens.rim(for: scheme), lineWidth: 0.6)
                        )
                    Text(label)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(LiquidGlassTokens.inkMuted(for: scheme))
                        .fixedSize()
                    Text(text)
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(LiquidGlassTokens.ink(for: scheme))
                        .lineLimit(lineLimit)
                        .truncationMode(.tail)
                        .frame(width: textWidth, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, natural > maxTextWidth && lineLimit > 1 ? 6 : 2)
            .liquidGlassSurface(in: Capsule(), interactive: true)
        }
        .buttonStyle(.plain)
    }

    private func actionCluster(showRefresh: Bool) -> some View {
        HStack(spacing: 2) {
            if showRefresh {
                OverlayCircleActionButton(systemName: "arrow.clockwise", help: "重新生成") {
                    viewModel.onRefresh?()
                }
            }
            OverlayCircleActionButton(systemName: "xmark", help: "隐藏 (Esc)") {
                viewModel.onDismiss?()
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .liquidGlassSurface(in: Capsule(), interactive: true)
    }
}

private struct OverlayCircleActionButton: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    let systemName: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(
                    isHovered
                        ? LiquidGlassTokens.invertedInk(for: colorScheme)
                        : LiquidGlassTokens.inkSecondary(for: colorScheme)
                )
                .frame(width: 20, height: 20)
                .background {
                    if isHovered {
                        Circle().fill(LiquidGlassTokens.ink(for: colorScheme).opacity(0.92))
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(help)
    }
}

/// Suggestion pill combining sliding Liquid Glass lens (`matchedGeometryEffect`) with Washi Ink Inversion on hover.
private struct SuggestionGlassItem: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    let index: Int
    let suggestion: ReplySuggestion
    let sendsOnClick: Bool
    let isHovered: Bool
    let hoverNS: Namespace.ID
    let action: () -> Void

    var body: some View {
        let fgPrimary = isHovered
            ? LiquidGlassTokens.invertedInk(for: colorScheme)
            : LiquidGlassTokens.ink(for: colorScheme)
        let fgMuted = isHovered
            ? LiquidGlassTokens.invertedInk(for: colorScheme).opacity(0.72)
            : LiquidGlassTokens.inkMuted(for: colorScheme)
        let keycapBg = isHovered
            ? LiquidGlassTokens.invertedInk(for: colorScheme).opacity(0.18)
            : LiquidGlassTokens.track(for: colorScheme).opacity(0.85)

        Button(action: action) {
            HStack(spacing: 6) {
                Text("⌘\(index)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(fgMuted)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1.5)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(keycapBg)
                    )
                if !suggestion.label.isEmpty {
                    Text(suggestion.label)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(fgMuted)
                    Rectangle()
                        .fill(fgMuted.opacity(0.35))
                        .frame(width: 1, height: 10)
                }
                Text(suggestion.text)
                    .font(.system(size: 12.5, weight: isHovered ? .medium : .regular))
                    .foregroundStyle(fgPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 220, alignment: .leading)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 1.5)
            .background {
                if isHovered {
                    Capsule()
                        .fill(LiquidGlassTokens.ink(for: colorScheme).opacity(0.92))
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.25 : 0.22), lineWidth: 0.7)
                        )
                        .matchedGeometryEffect(id: "hover-lens", in: hoverNS)
                }
            }
            .scaleEffect((!reduceMotion && isHovered) ? 1.012 : 1.0)
            .animation(reduceMotion ? nil : LiquidGlassTokens.pressSpring, value: isHovered)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(
            sendsOnClick
                ? "\(suggestion.text)\n⌘\(index) 直接发送 · ⇧⌘\(index) 只填入"
                : "\(suggestion.text)\n⌘\(index) 填入输入框 · ⇧⌘\(index) 切换发送"
        )
    }
}

/// Bauhaus 3-dot sequential ink indicator (`● ○ ○`) replacing generic spinners.
private struct WashiThinkingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var activeIndex = 0

    var body: some View {
        HStack(spacing: 3.5) {
            ForEach(0..<3, id: \.self) { idx in
                Circle()
                    .fill(LiquidGlassTokens.ink(for: colorScheme))
                    .frame(width: 5, height: 5)
                    .opacity(reduceMotion ? 0.65 : (idx == activeIndex ? 0.95 : 0.22))
            }
        }
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 280_000_000)
                activeIndex = (activeIndex + 1) % 3
            }
        }
    }
}

private struct LoadingPulsePill: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    let width: CGFloat
    @State private var dimmed = false

    var body: some View {
        Capsule()
            .fill(LiquidGlassTokens.track(for: colorScheme).opacity(0.75))
            .frame(width: width, height: 18)
            .opacity(dimmed ? 0.40 : 0.92)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                    dimmed = true
                }
            }
    }
}

private struct ReactionDropletItem: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    let reaction: ReactionSuggestion
    let isHovered: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Text(reaction.displayGlyph)
                    .font(.system(size: 13.5))
                if !reaction.label.isEmpty {
                    Text(reaction.label)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(
                            isHovered
                                ? LiquidGlassTokens.invertedInk(for: colorScheme)
                                : LiquidGlassTokens.inkSecondary(for: colorScheme)
                        )
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 7.5)
            .padding(.vertical, 1.5)
            .background {
                if isHovered {
                    Capsule()
                        .fill(LiquidGlassTokens.ink(for: colorScheme).opacity(0.92))
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.6)
                        )
                }
            }
            .scaleEffect((!reduceMotion && isHovered) ? 1.06 : 1.0)
            .animation(reduceMotion ? nil : LiquidGlassTokens.pressSpring, value: isHovered)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("一键表态「\(reaction.label.isEmpty ? reaction.emojiType : reaction.label)」(\(reaction.emojiType))")
    }
}
