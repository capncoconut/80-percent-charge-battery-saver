#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate-icon.swift <output-icns-path>\n", stderr)
    exit(1)
}

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])

func renderPNGData(pixelSize: Int) -> Data {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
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
        fatalError("Failed to create CGContext")
    }

    let nsContext = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsContext

    let size = CGFloat(pixelSize)
    let inset = size * 0.08
    let rect = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let cornerRadius = rect.width * 0.225

    let bgPath = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
    let gradient = NSGradient(
        starting: NSColor(srgbRed: 0.06, green: 0.16, blue: 0.14, alpha: 1.0),
        ending: NSColor(srgbRed: 0.04, green: 0.38, blue: 0.26, alpha: 1.0)
    )!
    gradient.draw(in: bgPath, angle: 65)

    NSColor.white.withAlphaComponent(0.18).setStroke()
    bgPath.lineWidth = max(1.0, size * 0.012)
    bgPath.stroke()

    let center = NSPoint(x: size / 2.0, y: size / 2.0)
    let radius = size * 0.29
    let ringWidth = max(1.5, size * 0.068)

    let trackPath = NSBezierPath()
    trackPath.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
    NSColor.white.withAlphaComponent(0.16).setStroke()
    trackPath.lineWidth = ringWidth
    trackPath.stroke()

    let arcPath = NSBezierPath()
    arcPath.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - 288, clockwise: true)
    arcPath.lineCapStyle = .round
    NSColor(srgbRed: 0.24, green: 0.90, blue: 0.56, alpha: 1.0).setStroke()
    arcPath.lineWidth = ringWidth
    arcPath.stroke()

    if pixelSize >= 32 {
        let font = NSFont.systemFont(ofSize: size * 0.25, weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white
        ]
        let text = NSAttributedString(string: "80", attributes: attrs)
        let textSize = text.size()
        let origin = NSPoint(
            x: center.x - textSize.width / 2.0,
            y: center.y - textSize.height / 2.0
        )
        text.draw(at: origin)
    }

    NSGraphicsContext.restoreGraphicsState()

    let mutableData = NSMutableData()
    guard let cgImage = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithData(mutableData, UTType.png.identifier as CFString, 1, nil)
    else {
        fatalError("Failed to create PNG image destination")
    }
    CGImageDestinationAddImage(dest, cgImage, nil)
    guard CGImageDestinationFinalize(dest) else {
        fatalError("Failed to finalize PNG data")
    }
    return mutableData as Data
}

// Standard PNG-backed Apple ICNS chunk types
let chunks: [(String, Int)] = [
    ("icp4", 16),
    ("icp5", 32),
    ("icp6", 64),
    ("ic07", 128),
    ("ic08", 256),
    ("ic09", 512),
    ("ic10", 1024),
    ("ic11", 32),
    ("ic12", 64),
    ("ic13", 256),
    ("ic14", 512)
]

var body = Data()
var cache: [Int: Data] = [:]

for (osType, px) in chunks {
    let png = cache[px] ?? {
        let d = renderPNGData(pixelSize: px)
        cache[px] = d
        return d
    }()
    body.append(contentsOf: osType.utf8)
    var chunkLen = UInt32(8 + png.count).bigEndian
    withUnsafeBytes(of: &chunkLen) { body.append(contentsOf: $0) }
    body.append(png)
}

var icns = Data()
icns.append(contentsOf: "icns".utf8)
var totalLen = UInt32(8 + body.count).bigEndian
withUnsafeBytes(of: &totalLen) { icns.append(contentsOf: $0) }
icns.append(body)

try FileManager.default.createDirectory(
    at: outputURL.deletingLastPathComponent(),
    withIntermediateDirectories: true
)
try icns.write(to: outputURL)
