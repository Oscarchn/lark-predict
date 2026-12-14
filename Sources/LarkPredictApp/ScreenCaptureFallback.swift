import AppKit
import CoreGraphics
import Foundation
import ImageIO
import LarkPredictCore
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Captures a cropped, downscaled JPEG of the bottom-right Lark chat message pane in memory
/// when recent messages contain images, files, cards, or lack fresh text context.
@MainActor
final class ScreenCaptureFallback {
    var hasPermission: Bool {
        CGPreflightScreenCaptureAccess()
    }

    func requestPermissionIfNeeded() {
        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
        }
    }

    func captureBottomChatJPEG(larkPid: pid_t) async -> Data? {
        guard CGPreflightScreenCaptureAccess() else {
            return nil
        }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let targetWindow = content.windows.first(where: { win in
                win.owningApplication?.processID == larkPid && win.frame.width > 320 && win.frame.height > 320
            }) else {
                return nil
            }

            let w = targetWindow.frame.width
            let h = targetWindow.frame.height
            // Crop strictly inside the right chat pane & lower message region (excludes sidebar and outer watermark border)
            let cropRect = CGRect(
                x: floor(w * 0.28),
                y: floor(h * 0.42),
                width: floor(w * 0.67),
                height: floor(h * 0.42)
            )

            let filter = SCContentFilter(desktopIndependentWindow: targetWindow)
            let cfg = SCStreamConfiguration()
            cfg.sourceRect = cropRect
            let maxEdge: CGFloat = 1024
            let scale = min(1.0, maxEdge / max(cropRect.width, cropRect.height))
            cfg.width = max(120, Int(cropRect.width * scale))
            cfg.height = max(120, Int(cropRect.height * scale))
            cfg.showsCursor = false

            let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            return encodeJPEG(cgImage: cgImage, quality: 0.72)
        } catch {
            AppLog.error("ScreenCaptureKit fallback failed: \(error.localizedDescription)")
            return nil
        }
    }

    private func encodeJPEG(cgImage: CGImage, quality: CGFloat) -> Data? {
        let rep = NSBitmapImageRep(cgImage: cgImage)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: quality])
    }
}
