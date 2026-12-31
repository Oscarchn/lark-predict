import AppKit
import CoreGraphics
import Foundation
import LarkPredictCore
import ScreenCaptureKit

/// Samples a thin strip of the Lark window just above the input text line — the exact surface
/// the floating pill rests on — and classifies it as dark or light themed. The overlay then
/// follows Lark's own theme rather than the macOS system appearance, since the two often differ.
/// Mirrors the Windows client, which samples the chat background for the same purpose.
@MainActor
final class OverlayThemeSampler {
    /// Horizontal sample positions across the strip (fractions of width); spread out so the
    /// overlay pill itself can cover at most a minority of points when already visible.
    private let sampleFractions: [CGFloat] = [0.15, 0.32, 0.5, 0.68, 0.85]

    func sampleTheme(windowFrameCG: CGRect, inputBoxFrameCG: CGRect?) async -> Bool? {
        guard CGPreflightScreenCaptureAccess() else { return nil }
        guard windowFrameCG.width > 100, windowFrameCG.height > 100 else { return nil }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let target = content.windows.first(where: { win in
                abs(win.frame.minX - windowFrameCG.minX) < 3 &&
                    abs(win.frame.minY - windowFrameCG.minY) < 3 &&
                    abs(win.frame.width - windowFrameCG.width) < 3 &&
                    abs(win.frame.height - windowFrameCG.height) < 3
            }) else { return nil }

            // Strip center: inside the composer top padding band (~14pt above the input text line).
            // Fallback: near the bottom of the window, still on Lark chrome.
            let stripCenterY: CGFloat
            if let box = inputBoxFrameCG, box.minY > windowFrameCG.minY + 20 {
                stripCenterY = box.minY - 14
            } else {
                stripCenterY = windowFrameCG.maxY - 52
            }
            let stripHeight: CGFloat = 5
            let insetX: CGFloat = 24

            // Convert global CG coordinates into window-relative points for the capture filter.
            let rel = CGRect(
                x: insetX,
                y: stripCenterY - windowFrameCG.minY - stripHeight / 2,
                width: windowFrameCG.width - insetX * 2,
                height: stripHeight
            )
            guard rel.minY >= 0, rel.maxY <= windowFrameCG.height, rel.width > 80 else { return nil }

            let filter = SCContentFilter(desktopIndependentWindow: target)
            let cfg = SCStreamConfiguration()
            cfg.sourceRect = rel
            // Same shape as the strip: a mismatched size leaves part of the image empty.
            cfg.width = Int(rel.width)
            cfg.height = Int(stripHeight)
            cfg.showsCursor = false

            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            return classify(image: image)
        } catch {
            return nil
        }
    }

    private func classify(image: CGImage) -> Bool? {
        let w = image.width
        let h = image.height
        guard w >= 20, h >= 1 else { return nil }
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return nil }
        let ptr = data.bindMemory(to: UInt8.self, capacity: w * h * 4)

        // Sample the middle scanline to average away borders.
        let row = h / 2
        let pixels = sampleFractions.map { frac in
            let x = min(w - 1, max(0, Int(frac * CGFloat(w))))
            let off = (row * w + x) * 4
            return ThemeClassifier.Pixel(r: Int(ptr[off]), g: Int(ptr[off + 1]), b: Int(ptr[off + 2]), a: Int(ptr[off + 3]))
        }
        return ThemeClassifier.isDark(premultiplied: pixels)
    }
}
