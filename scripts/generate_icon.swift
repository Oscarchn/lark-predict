#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output.iconset> [master-bear.png] [optional-header-256.png]\n", stderr)
    exit(1)
}

let iconsetPath = CommandLine.arguments[1]
let scriptDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
let repoRoot = scriptDir.deletingLastPathComponent()
let masterBearPath = CommandLine.arguments.count >= 3
    ? CommandLine.arguments[2]
    : repoRoot.appendingPathComponent("assets/larkpredict-bear-1024.png").path
let headerOutPath: String? = CommandLine.arguments.count >= 4 ? CommandLine.arguments[3] : nil

let fm = FileManager.default
try? fm.removeItem(atPath: iconsetPath)
try fm.createDirectory(atPath: iconsetPath, withIntermediateDirectories: true)

let masterImage: NSImage? = NSImage(contentsOfFile: masterBearPath)
if masterImage == nil {
    fputs("Warning: master Bear image not found at \(masterBearPath), falling back to vector bear.\n", stderr)
}

let specs: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png"),
]

func renderIcon(px: Int, macInsetRatio: CGFloat = 0.095) -> Data? {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )
    guard let rep else { return nil }
    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)
    ctx?.imageInterpolation = .high
    NSGraphicsContext.current = ctx
    defer { NSGraphicsContext.restoreGraphicsState() }

    let s = CGFloat(px)
    let inset = s * macInsetRatio
    let rect = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = rect.width * 0.225
    let squircle = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)

    // Soft macOS ambient elevation shadow (only when inset > 0.04)
    if macInsetRatio > 0.04 && px >= 32 {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(calibratedRed: 0.06, green: 0.06, blue: 0.05, alpha: 0.34)
        shadow.shadowOffset = NSSize(width: 0, height: -s * 0.022)
        shadow.shadowBlurRadius = s * 0.045
        shadow.set()
        NSColor(calibratedRed: 28.0 / 255.0, green: 27.0 / 255.0, blue: 24.0 / 255.0, alpha: 1.0).setFill()
        squircle.fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    // Clip to Apple continuous squircle and render Bear 2 artwork cleanly
    NSGraphicsContext.saveGraphicsState()
    squircle.addClip()

    NSColor(calibratedRed: 28.0 / 255.0, green: 27.0 / 255.0, blue: 24.0 / 255.0, alpha: 1.0).setFill()
    NSBezierPath.fill(rect)

    if let img = masterImage {
        let pad = rect.width * 0.025
        let drawRect = NSRect(
            x: rect.minX + pad,
            y: rect.minY + pad * 1.35, // slight upward nudge so bear paws clear bottom corners
            width: rect.width - pad * 2,
            height: rect.height - pad * 2
        )
        img.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
    } else {
        // Minimal vector bear fallback
        let headRect = NSRect(x: rect.minX + rect.width * 0.18, y: rect.minY + rect.height * 0.14, width: rect.width * 0.64, height: rect.height * 0.56)
        NSColor(calibratedRed: 246.0 / 255.0, green: 244.0 / 255.0, blue: 238.0 / 255.0, alpha: 1.0).setFill()
        NSBezierPath(ovalIn: headRect).fill()
    }

    // Subtle Liquid Glass top-leading warm specular sheen + hairline rim
    let glassSheen = NSGradient(colors: [
        NSColor(calibratedRed: 246.0 / 255.0, green: 244.0 / 255.0, blue: 238.0 / 255.0, alpha: 0.14),
        NSColor(calibratedRed: 246.0 / 255.0, green: 244.0 / 255.0, blue: 238.0 / 255.0, alpha: 0.0),
    ])!
    glassSheen.draw(in: squircle, angle: -65)
    NSGraphicsContext.restoreGraphicsState()

    // Crisp warm glass rim so dark tile stands out cleanly on both dark & light macOS Docks
    let rimPath = NSBezierPath(
        roundedRect: rect.insetBy(dx: max(0.5, s * 0.004), dy: max(0.5, s * 0.004)),
        xRadius: max(1, radius - s * 0.004),
        yRadius: max(1, radius - s * 0.004)
    )
    NSColor(calibratedRed: 244.0 / 255.0, green: 240.0 / 255.0, blue: 230.0 / 255.0, alpha: 0.24).setStroke()
    rimPath.lineWidth = max(1.0, s * 0.009)
    rimPath.stroke()

    return rep.representation(using: .png, properties: [:])
}

for (px, filename) in specs {
    if let png = renderIcon(px: px, macInsetRatio: 0.095) {
        let outURL = URL(fileURLWithPath: iconsetPath).appendingPathComponent(filename)
        try png.write(to: outURL)
    }
}

if let headerOutPath, let headerPng = renderIcon(px: 256, macInsetRatio: 0.025) {
    let outURL = URL(fileURLWithPath: headerOutPath)
    try fm.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try headerPng.write(to: outURL)
}
