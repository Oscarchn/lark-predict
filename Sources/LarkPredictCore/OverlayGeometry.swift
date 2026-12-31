import CoreGraphics
import Foundation

/// Pure coordinate conversion and overlay positioning math (CoreGraphics top-left <-> AppKit bottom-left).
public enum OverlayGeometry {
    /// Converts a CoreGraphics global rectangle (top-left origin on main display) to AppKit screen coordinates (bottom-left origin).
    public static func cgRectToAppKit(_ cgRect: CGRect, mainDisplayHeight: CGFloat) -> CGRect {
        CGRect(
            x: cgRect.origin.x,
            y: mainDisplayHeight - cgRect.maxY,
            width: cgRect.width,
            height: cgRect.height
        )
    }

    /// Computes a fallback anchor rectangle inside Lark's chat area (CG top-left coordinates)
    /// when Electron does not expose a valid `AXTextArea` bounding box.
    public static func fallbackAnchorCG(windowFrameCG: CGRect) -> CGRect {
        let sidebarOffset = max(300.0, min(windowFrameCG.width * 0.28, 380.0))
        let anchorX = windowFrameCG.minX + sidebarOffset
        let anchorWidth = max(240.0, windowFrameCG.maxX - anchorX - 24.0)
        let anchorHeight: CGFloat = 72.0
        let anchorTop = max(windowFrameCG.minY + 80.0, windowFrameCG.maxY - 140.0)
        return CGRect(x: anchorX, y: anchorTop, width: anchorWidth, height: anchorHeight)
    }

    /// Returns true if `inputBoxFrameCG` looks like a real on-screen text box inside the Lark window.
    public static func isValidInputFrame(_ inputBoxFrameCG: CGRect?, windowFrameCG: CGRect) -> Bool {
        guard let box = inputBoxFrameCG else { return false }
        guard box.width >= 120, box.height >= 18 else { return false }
        return box.intersects(windowFrameCG.insetBy(dx: -4, dy: -4))
    }

    /// Computes the AppKit frame for the floating overlay panel directly above the Lark input box (or fallback anchor),
    /// clamped inside the containing display's visible frame.
    public static func computeOverlayFrame(
        windowFrameCG: CGRect,
        inputBoxFrameCG: CGRect?,
        panelSize: CGSize,
        verticalOffset: CGFloat,
        mainDisplayHeight: CGFloat,
        screenVisibleFramesAppKit: [CGRect]
    ) -> CGRect {
        let anchorCG = isValidInputFrame(inputBoxFrameCG, windowFrameCG: windowFrameCG)
            ? inputBoxFrameCG!
            : fallbackAnchorCG(windowFrameCG: windowFrameCG)
        let anchorAppKit = cgRectToAppKit(anchorCG, mainDisplayHeight: mainDisplayHeight)

        var originX = anchorAppKit.minX
        var originY = anchorAppKit.maxY + verticalOffset

        let targetScreen = containingScreenFrame(for: anchorAppKit, in: screenVisibleFramesAppKit)
        if let bounds = targetScreen {
            let padding: CGFloat = 8
            let minX = bounds.minX + padding
            let maxX = max(minX, bounds.maxX - panelSize.width - padding)
            originX = min(max(originX, minX), maxX)

            let minY = bounds.minY + padding
            let maxY = max(minY, bounds.maxY - panelSize.height - padding)
            originY = min(max(originY, minY), maxY)
        }

        return CGRect(origin: CGPoint(x: originX, y: originY), size: panelSize)
    }

    private static func containingScreenFrame(for rect: CGRect, in screens: [CGRect]) -> CGRect? {
        guard !screens.isEmpty else { return nil }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        if let direct = screens.first(where: { $0.contains(center) }) {
            return direct
        }
        return screens.max(by: { a, b in
            let ia = a.intersection(rect)
            let ib = b.intersection(rect)
            let areaA = ia.isNull ? 0 : ia.width * ia.height
            let areaB = ib.isNull ? 0 : ib.width * ib.height
            return areaA < areaB
        }) ?? screens.first
    }
}

/// Classifies a sampled UI surface as dark or light themed, mirroring the Windows client's
/// `(R + G + B) < 380` heuristic so both platforms agree on the same pixels.
public enum ThemeClassifier {
    public static func isDarkSurface(r: Int, g: Int, b: Int) -> Bool {
        (r + g + b) < 380
    }

    public struct Pixel: Sendable {
        public let r, g, b, a: Int

        public init(r: Int, g: Int, b: Int, a: Int) {
            self.r = r
            self.g = g
            self.b = b
            self.a = a
        }
    }

    /// Votes with the opaque-enough pixels only. An empty capture is black with zero alpha, which
    /// would otherwise read as a dark theme; nil means "nothing was captured, keep the last answer".
    public static func isDark(premultiplied pixels: [Pixel]) -> Bool? {
        let votes = pixels.filter { $0.a >= 128 }.map {
            isDarkSurface(r: $0.r * 255 / $0.a, g: $0.g * 255 / $0.a, b: $0.b * 255 / $0.a)
        }
        return votes.isEmpty ? nil : majorityIsDark(votes)
    }

    /// Majority vote over sparsely sampled points; ties (or empty input) favor light,
    /// matching the most common Lark chat appearance.
    public static func majorityIsDark(_ votes: [Bool]) -> Bool {
        guard !votes.isEmpty else { return false }
        let darkCount = votes.filter { $0 }.count
        return darkCount * 2 > votes.count
    }
}
