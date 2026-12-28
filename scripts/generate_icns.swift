#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 4 else {
    fputs("Usage: generate_icns.swift <input-image> <output-squircle-png> <output-icns>\n", stderr)
    exit(1)
}

let inputPath = CommandLine.arguments[1]
let outputPNGPath = CommandLine.arguments[2]
let outputICNSPath = CommandLine.arguments[3]

guard let sourceImage = NSImage(contentsOfFile: inputPath),
      let sourceCG = sourceImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("Error: Unable to load input image at \(inputPath)\n", stderr)
    exit(1)
}

/// Renders a 1024x1024 Apple macOS HIG squircle icon with subtle drop shadow and top-lit glass rim.
func renderMacOSSquircle(source: CGImage, canvasSize: Int = 1024) -> CGImage {
    let size = CGFloat(canvasSize)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

    guard let ctx = CGContext(
        data: nil,
        width: canvasSize,
        height: canvasSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: bitmapInfo
    ) else {
        fatalError("Failed to create CGContext")
    }

    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // Apple macOS App Icon Grid: 824x824 squircle centered inside 1024x1024 canvas.
    let inset: CGFloat = size * (100.0 / 1024.0)
    let iconRect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let cornerRadius: CGFloat = iconRect.width * 0.225
    let squirclePath = CGPath(
        roundedRect: iconRect,
        cornerWidth: cornerRadius,
        cornerHeight: cornerRadius,
        transform: nil
    )

    // 1. Standard macOS soft drop shadow behind the squircle.
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -size * 0.014),
        blur: size * 0.028,
        color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.42)
    )
    ctx.addPath(squirclePath)
    ctx.setFillColor(CGColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Clip to squircle and draw the full-bleed icon artwork.
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.clip()
    let zoom: CGFloat = 1.04
    let drawW = iconRect.width * zoom
    let drawH = iconRect.height * zoom
    let drawRect = CGRect(
        x: iconRect.midX - drawW / 2.0,
        y: iconRect.midY - drawH / 2.0,
        width: drawW,
        height: drawH
    )
    ctx.draw(source, in: drawRect)

    // 3. Delicate glass inner rim highlight (top-lit).
    let rimInsetRect = iconRect.insetBy(dx: size * 0.002, dy: size * 0.002)
    let rimPath = CGPath(
        roundedRect: rimInsetRect,
        cornerWidth: cornerRadius - size * 0.002,
        cornerHeight: cornerRadius - size * 0.002,
        transform: nil
    )
    ctx.addPath(rimPath)
    ctx.setLineWidth(size * 0.0035)
    ctx.replacePathWithStrokedPath()
    ctx.clip()

    let rimColors = [
        CGColor(red: 1, green: 1, blue: 1, alpha: 0.26),
        CGColor(red: 1, green: 1, blue: 1, alpha: 0.06)
    ] as CFArray
    if let gradient = CGGradient(colorsSpace: colorSpace, colors: rimColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: iconRect.midX, y: iconRect.maxY),
            end: CGPoint(x: iconRect.midX, y: iconRect.minY),
            options: []
        )
    }
    ctx.restoreGState()

    return ctx.makeImage()!
}

func renderPNGData(_ cgImage: CGImage, pixelSize: Int) -> Data {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: bitmapInfo
    ) else {
        fatalError("Failed to create resize CGContext")
    }
    ctx.interpolationQuality = .high
    ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
    guard let resized = ctx.makeImage() else {
        fatalError("Failed to create resized image")
    }
    let rep = NSBitmapImageRep(cgImage: resized)
    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        fatalError("Failed to encode PNG")
    }
    return pngData
}

func appendUInt32BE(_ value: UInt32, to data: inout Data) {
    var big = value.bigEndian
    withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
}

let masterCG = renderMacOSSquircle(source: sourceCG, canvasSize: 1024)
let masterPNG = renderPNGData(masterCG, pixelSize: 1024)
try masterPNG.write(to: URL(fileURLWithPath: outputPNGPath))

// Standard Apple macOS Retina ICNS PNG chunks.
let icnsChunks: [(ostype: String, pixels: Int)] = [
    ("icp4", 16),   // 16x16
    ("ic11", 32),   // 16x16@2x
    ("icp5", 32),   // 32x32
    ("ic12", 64),   // 32x32@2x
    ("ic07", 128),  // 128x128
    ("ic13", 256),  // 128x128@2x
    ("ic08", 256),  // 256x256
    ("ic14", 512),  // 256x256@2x
    ("ic09", 512),  // 512x512
    ("ic10", 1024)  // 512x512@2x
]

var pngCache: [Int: Data] = [1024: masterPNG]
var body = Data()

for entry in icnsChunks {
    let png = pngCache[entry.pixels] ?? {
        let rendered = renderPNGData(masterCG, pixelSize: entry.pixels)
        pngCache[entry.pixels] = rendered
        return rendered
    }()
    let typeBytes = Array(entry.ostype.utf8)
    precondition(typeBytes.count == 4)
    body.append(contentsOf: typeBytes)
    appendUInt32BE(UInt32(8 + png.count), to: &body)
    body.append(png)
}

var icnsData = Data("icns".utf8)
appendUInt32BE(UInt32(8 + body.count), to: &icnsData)
icnsData.append(body)

try icnsData.write(to: URL(fileURLWithPath: outputICNSPath))

// Verify via AppKit NSImage decoder.
guard let verified = NSImage(contentsOfFile: outputICNSPath), !verified.representations.isEmpty else {
    fputs("Error: Generated ICNS failed NSImage verification\n", stderr)
    exit(1)
}
print("Generated verified ICNS (\(verified.representations.count) representations) at \(outputICNSPath)")
