#!/usr/bin/env swift
import Cocoa
import CoreGraphics

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output.iconset>\n", stderr)
    exit(1)
}

let iconsetPath = CommandLine.arguments[1]
let fm = FileManager.default
try? fm.removeItem(atPath: iconsetPath)
try fm.createDirectory(atPath: iconsetPath, withIntermediateDirectories: true)

func renderIcon(pixelSize: Int) -> Data? {
    let s = CGFloat(pixelSize)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // macOS standard icon inset (~10% padding) + rounded squircle
    let pad = s * 0.095
    let rect = CGRect(x: pad, y: pad, width: s - 2 * pad, height: s - 2 * pad)
    let cornerRadius = rect.width * 0.225
    let squircle = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Soft drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.018), blur: s * 0.035, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35))
    ctx.addPath(squircle)
    ctx.setFillColor(CGColor(red: 0.07, green: 0.09, blue: 0.16, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Background gradient (deep space indigo -> rich cobalt-teal)
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    let bgColors = [
        CGColor(red: 0.055, green: 0.085, blue: 0.175, alpha: 1.0),
        CGColor(red: 0.095, green: 0.175, blue: 0.345, alpha: 1.0),
        CGColor(red: 0.065, green: 0.285, blue: 0.445, alpha: 1.0)
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.58, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: rect.minX, y: rect.minY),
            end: CGPoint(x: rect.maxX, y: rect.maxY),
            options: []
        )
    }

    // Subtle radial cyan glow in center
    let glowColors = [
        CGColor(red: 0.22, green: 0.82, blue: 0.98, alpha: 0.26),
        CGColor(red: 0.22, green: 0.82, blue: 0.98, alpha: 0.0)
    ] as CFArray
    if let rad = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
        let center = CGPoint(x: rect.midX, y: rect.midY + rect.height * 0.04)
        ctx.drawRadialGradient(rad, startCenter: center, startRadius: 0, endCenter: center, endRadius: rect.width * 0.48, options: [])
    }

    // Top glossy rim highlight
    ctx.addPath(squircle)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.20))
    ctx.setLineWidth(max(1.0, s * 0.012))
    ctx.strokePath()

    // --- Left Device: Galaxy Tablet (landscape card) ---
    let tabW = rect.width * 0.35
    let tabH = rect.height * 0.265
    let tabX = rect.minX + rect.width * 0.115
    let tabY = rect.midY - tabH * 0.48
    let tabRect = CGRect(x: tabX, y: tabY, width: tabW, height: tabH)
    let tabPath = CGPath(roundedRect: tabRect, cornerWidth: s * 0.032, cornerHeight: s * 0.032, transform: nil)

    ctx.setFillColor(CGColor(red: 0.92, green: 0.97, blue: 1.0, alpha: 0.15))
    ctx.addPath(tabPath)
    ctx.fillPath()
    ctx.setStrokeColor(CGColor(red: 0.56, green: 0.92, blue: 1.0, alpha: 0.95))
    ctx.setLineWidth(max(1.5, s * 0.022))
    ctx.addPath(tabPath)
    ctx.strokePath()

    // --- Right Device: MacBook (screen + base) ---
    let macW = rect.width * 0.35
    let macH = rect.height * 0.245
    let macX = rect.maxX - rect.width * 0.115 - macW
    let macY = rect.midY - macH * 0.40
    let macRect = CGRect(x: macX, y: macY, width: macW, height: macH)
    let macPath = CGPath(roundedRect: macRect, cornerWidth: s * 0.026, cornerHeight: s * 0.026, transform: nil)

    ctx.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.14))
    ctx.addPath(macPath)
    ctx.fillPath()
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.95))
    ctx.setLineWidth(max(1.5, s * 0.022))
    ctx.addPath(macPath)
    ctx.strokePath()

    // MacBook base lip
    let baseRect = CGRect(x: macX - rect.width * 0.035, y: macY - s * 0.032, width: macW + rect.width * 0.07, height: max(2.0, s * 0.020))
    let basePath = CGPath(roundedRect: baseRect, cornerWidth: s * 0.01, cornerHeight: s * 0.01, transform: nil)
    ctx.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.90))
    ctx.addPath(basePath)
    ctx.fillPath()

    // --- Glowing Bridge / Glide Swap Arrows between Mac & Tablet ---
    let arrowMidY = rect.midY + rect.height * 0.02
    let leftX = tabRect.midX + tabRect.width * 0.05
    let rightX = macRect.midX - macRect.width * 0.05
    let lineW = max(1.8, s * 0.032)
    let headSize = s * 0.068

    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(lineW)
    ctx.setStrokeColor(CGColor(red: 0.35, green: 0.93, blue: 1.0, alpha: 1.0))

    // Main horizontal glide bar
    ctx.move(to: CGPoint(x: leftX, y: arrowMidY))
    ctx.addLine(to: CGPoint(x: rightX, y: arrowMidY))
    ctx.strokePath()

    // Left arrowhead (pointing onto Tablet)
    ctx.move(to: CGPoint(x: leftX + headSize, y: arrowMidY + headSize * 0.85))
    ctx.addLine(to: CGPoint(x: leftX, y: arrowMidY))
    ctx.addLine(to: CGPoint(x: leftX + headSize, y: arrowMidY - headSize * 0.85))
    ctx.strokePath()

    // Right arrowhead (pointing back to Mac)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.98))
    ctx.move(to: CGPoint(x: rightX - headSize, y: arrowMidY + headSize * 0.85))
    ctx.addLine(to: CGPoint(x: rightX, y: arrowMidY))
    ctx.addLine(to: CGPoint(x: rightX - headSize, y: arrowMidY - headSize * 0.85))
    ctx.strokePath()

    // Crisp pointer dot inside Tablet screen
    let dotR = s * 0.022
    let dotCenter = CGPoint(x: tabRect.minX + tabRect.width * 0.28, y: tabRect.maxY - tabRect.height * 0.32)
    ctx.setFillColor(CGColor(red: 0.35, green: 0.95, blue: 1.0, alpha: 0.95))
    ctx.fillEllipse(in: CGRect(x: dotCenter.x - dotR, y: dotCenter.y - dotR, width: dotR * 2, height: dotR * 2))

    ctx.restoreGState()

    guard let cgImage = ctx.makeImage() else { return nil }
    let rep = NSBitmapImageRep(cgImage: cgImage)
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
    guard let png = renderIcon(pixelSize: px) else {
        fputs("Failed to render \(filename)\n", stderr)
        exit(1)
    }
    let outURL = URL(fileURLWithPath: iconsetPath).appendingPathComponent(filename)
    try png.write(to: outURL)
}
print("Generated iconset at \(iconsetPath)")
