#!/usr/bin/env swift
import AppKit
import Foundation

// Renders a crisp macOS iconset for StreamSub and compiles AppIcon.icns
guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output_icns_path>\n", stderr)
    exit(1)
}

let outputICNS = CommandLine.arguments[1]
let tempIconset = FileManager.default.temporaryDirectory
    .appendingPathComponent("StreamSub-\(UUID().uuidString).iconset", isDirectory: true)
try FileManager.default.createDirectory(at: tempIconset, withIntermediateDirectories: true)

func renderIcon(size: Int) -> Data? {
    let s = CGFloat(size)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    guard let ctx = NSGraphicsContext.current?.cgContext else { return nil }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // macOS squircle-like padded icon canvas
    let pad = s * 0.08
    let rect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let radius = rect.width * 0.225
    let bgPath = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    // Deep slate studio backdrop
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bgColors = [
        CGColor(colorSpace: colorSpace, components: [0.07, 0.11, 0.19, 1.0])!,
        CGColor(colorSpace: colorSpace, components: [0.11, 0.18, 0.30, 1.0])!
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: rect.minX, y: rect.maxY),
            end: CGPoint(x: rect.maxX, y: rect.minY),
            options: []
        )
    }

    // Subtle top light rim
    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.18])!)
    ctx.setLineWidth(max(1.5, s * 0.012))
    ctx.addPath(bgPath)
    ctx.strokePath()

    // Live indicator dot top-right
    let liveDotSize = rect.width * 0.11
    let liveDotRect = CGRect(
        x: rect.maxX - rect.width * 0.22,
        y: rect.maxY - rect.height * 0.22,
        width: liveDotSize,
        height: liveDotSize
    )
    ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.95, 0.28, 0.28, 1.0])!)
    ctx.fillEllipse(in: liveDotRect)

    // Audio wave bars upper-left
    let barHeights: [CGFloat] = [0.10, 0.19, 0.14, 0.23, 0.12]
    let barW = rect.width * 0.048
    let barGap = rect.width * 0.032
    let startX = rect.minX + rect.width * 0.14
    let centerY = rect.minY + rect.height * 0.67
    ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.32, 0.74, 1.0, 0.95])!)
    for (idx, hRatio) in barHeights.enumerated() {
        let bh = rect.height * hRatio
        let bx = startX + CGFloat(idx) * (barW + barGap)
        let bRect = CGRect(x: bx, y: centerY - bh / 2, width: barW, height: bh)
        let bPath = CGPath(roundedRect: bRect, cornerWidth: barW / 2, cornerHeight: barW / 2, transform: nil)
        ctx.addPath(bPath)
        ctx.fillPath()
    }

    // Floating subtitle bar card at bottom
    let subRect = CGRect(
        x: rect.minX + rect.width * 0.11,
        y: rect.minY + rect.height * 0.15,
        width: rect.width * 0.78,
        height: rect.height * 0.34
    )
    let subPath = CGPath(
        roundedRect: subRect,
        cornerWidth: subRect.height * 0.28,
        cornerHeight: subRect.height * 0.28,
        transform: nil
    )
    ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.02, 0.04, 0.08, 0.86])!)
    ctx.addPath(subPath)
    ctx.fillPath()

    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [0.42, 0.78, 1.0, 0.55])!)
    ctx.setLineWidth(max(1.2, s * 0.01))
    ctx.addPath(subPath)
    ctx.strokePath()

    // Subtitle text bars inside floating card (top English line + bottom bright Chinese line)
    let line1 = CGRect(
        x: subRect.minX + subRect.width * 0.18,
        y: subRect.minY + subRect.height * 0.63,
        width: subRect.width * 0.64,
        height: subRect.height * 0.13
    )
    ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.50])!)
    ctx.addPath(CGPath(roundedRect: line1, cornerWidth: line1.height / 2, cornerHeight: line1.height / 2, transform: nil))
    ctx.fillPath()

    let line2 = CGRect(
        x: subRect.minX + subRect.width * 0.11,
        y: subRect.minY + subRect.height * 0.24,
        width: subRect.width * 0.78,
        height: subRect.height * 0.21
    )
    ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [1.0, 0.94, 0.60, 0.98])!)
    ctx.addPath(CGPath(roundedRect: line2, cornerWidth: line2.height / 2, cornerHeight: line2.height / 2, transform: nil))
    ctx.fillPath()

    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()

    return rep.representation(using: .png, properties: [:])
}

let sizes: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, px) in sizes {
    guard let png = renderIcon(size: px) else {
        fputs("Failed to render \(filename)\n", stderr)
        exit(1)
    }
    try png.write(to: tempIconset.appendingPathComponent(filename))
}

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", tempIconset.path, "-o", outputICNS]
try proc.run()
proc.waitUntilExit()
try? FileManager.default.removeItem(at: tempIconset)

if proc.terminationStatus != 0 {
    fputs("iconutil failed with code \(proc.terminationStatus)\n", stderr)
    exit(1)
}
print("Generated icon at \(outputICNS)")
