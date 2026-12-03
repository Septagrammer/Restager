#!/usr/bin/env swift
//
// One-shot icon generator. Draws Restager.iconset/ at all required macOS sizes,
// then runs iconutil to produce Sources/Restager/Icon.icns.
//
// Run from project root:
//   swift tools/make_icon.swift
//
// Re-run whenever you tweak the design below.

import AppKit
import Foundation

// MARK: - Design

// CONCEPT: the Windows "Restore Down" button - two overlapping squares (⧉).
// That's the exact button Windows users press to un-maximize and drag the window
// somewhere else. Since macOS hides that gesture behind a separate-Space animation,
// this app brings the gesture back. The icon literally IS the missing function.
//
// Geometrically simple → reads even at 22x22. Designed for the bundle (colorful)
// here; the menubar variant is drawn separately in MenuBar.swift as a monochrome
// template.
func drawIcon(size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()
    defer { image.unlockFocus() }
    let ctx = NSGraphicsContext.current!.cgContext

    // Colored full-bleed squircle, edge-to-edge on the canvas (no transparent corners,
    // no white outer "tray"). Same pattern Dictator uses - just a coloured squircle
    // that fills the icon canvas. macOS Tahoe renders it cleanly without padding.
    let squircleRect = CGRect(x: 0, y: 0, width: size, height: size)
    let bgRadius = size * 0.225
    let bgPath = CGPath(roundedRect: squircleRect,
                        cornerWidth: bgRadius, cornerHeight: bgRadius,
                        transform: nil)

    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let blueGrad = CGGradient(colorsSpace: colorSpace, colors: [
        NSColor(calibratedRed: 0.36, green: 0.62, blue: 0.98, alpha: 1).cgColor,
        NSColor(calibratedRed: 0.10, green: 0.27, blue: 0.62, alpha: 1).cgColor,
    ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(blueGrad,
                           start: CGPoint(x: 0, y: size),
                           end:   CGPoint(x: size, y: 0),
                           options: [])

    // ── Two overlapping squares (Windows "Restore Down" symbol) directly on the squircle
    let inner = size
    let squareSide = inner * 0.42
    let stroke = inner * 0.045

    // Offset between the two squares
    let off = inner * 0.07

    // Center the whole composite on the squircle
    let groupCenterX = inner * 0.5
    let groupCenterY = inner * 0.48

    // Bounding box of the whole ⧉ group: (squareSide + off) on each side
    let groupHalfW = (squareSide + off) / 2
    let groupHalfH = (squareSide + off) / 2

    let backX = groupCenterX - groupHalfW + off
    let backY = groupCenterY - groupHalfH + off
    let frontX = groupCenterX - groupHalfW
    let frontY = groupCenterY - groupHalfH

    let backRect  = CGRect(x: backX,  y: backY,  width: squareSide, height: squareSide)
    let frontRect = CGRect(x: frontX, y: frontY, width: squareSide, height: squareSide)

    let cornerR = inner * 0.035

    // ── Back square: stroke only (so the front square's body shows through correctly)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.92).cgColor)
    ctx.setLineWidth(stroke)
    ctx.setLineJoin(.round)
    ctx.setLineCap(.round)
    let backPath = CGPath(roundedRect: backRect,
                          cornerWidth: cornerR, cornerHeight: cornerR,
                          transform: nil)
    // Clip away the area covered by the front square so the back stroke doesn't
    // double-up inside the overlap region.
    ctx.saveGState()
    let frontMask = CGPath(roundedRect: frontRect.insetBy(dx: -stroke/2, dy: -stroke/2),
                           cornerWidth: cornerR, cornerHeight: cornerR,
                           transform: nil)
    let fullRect = CGRect(x: 0, y: 0, width: size, height: size)
    let evenOdd = CGMutablePath()
    evenOdd.addRect(fullRect)
    evenOdd.addPath(frontMask)
    ctx.addPath(evenOdd)
    ctx.clip(using: .evenOdd)
    ctx.addPath(backPath)
    ctx.strokePath()
    ctx.restoreGState()

    // ── Front square: white card body + a tiny mac-style title bar to nod at the
    // "Mac window" side of the metaphor.
    let frontBodyPath = CGPath(roundedRect: frontRect,
                               cornerWidth: cornerR, cornerHeight: cornerR,
                               transform: nil)
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.addPath(frontBodyPath)
    ctx.fillPath()

    // Title bar stripe at top of the front square
    let titleBarH = squareSide * 0.18
    let titleRect = CGRect(x: frontRect.minX,
                           y: frontRect.maxY - titleBarH,
                           width: squareSide,
                           height: titleBarH)
    ctx.saveGState()
    ctx.addPath(frontBodyPath)
    ctx.clip()
    ctx.setFillColor(NSColor(calibratedWhite: 0.93, alpha: 1).cgColor)
    ctx.fill(titleRect)
    ctx.restoreGState()

    // Three Mac traffic light dots in title bar (the only colorful detail - drives
    // the "Mac" half of the brand recognition).
    let dotR = titleBarH * 0.30
    let dotGap = dotR * 2 + squareSide * 0.04
    let dotY = titleRect.midY - dotR
    let dotsStartX = titleRect.minX + squareSide * 0.06
    let macColors: [NSColor] = [
        NSColor(calibratedRed: 0.99, green: 0.37, blue: 0.34, alpha: 1),
        NSColor(calibratedRed: 1.00, green: 0.74, blue: 0.18, alpha: 1),
        NSColor(calibratedRed: 0.16, green: 0.79, blue: 0.27, alpha: 1),
    ]
    for (i, c) in macColors.enumerated() {
        ctx.setFillColor(c.cgColor)
        let r = CGRect(x: dotsStartX + CGFloat(i) * dotGap, y: dotY,
                       width: dotR * 2, height: dotR * 2)
        ctx.fillEllipse(in: r)
    }

    // Hairline divider between title bar and content
    ctx.setStrokeColor(NSColor(calibratedWhite: 0.82, alpha: 1).cgColor)
    ctx.setLineWidth(inner * 0.005)
    ctx.move(to: CGPoint(x: titleRect.minX, y: titleRect.minY))
    ctx.addLine(to: CGPoint(x: titleRect.maxX, y: titleRect.minY))
    ctx.strokePath()

    ctx.restoreGState()
    return image
}

// MARK: - PNG export

func savePNG(image: NSImage, to url: URL, pixelSize: Int) {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize, pixelsHigh: pixelSize,
        bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    )!
    let g = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = g
    image.draw(in: NSRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
    NSGraphicsContext.restoreGraphicsState()
    let data = rep.representation(using: .png, properties: [:])!
    try! data.write(to: url)
}

// MARK: - Main

// Each size entry: logical size + scale → actual pixel size + filename + asset catalog scale.
// Same PNG layout fits both `.iconset` (for iconutil → .icns) and asset catalog
// (AppIcon.appiconset/ for actool → Assets.car).
struct Entry {
    let logical: Int    // declared size, e.g. 16
    let scale: Int      // 1 or 2
    var px: Int { logical * scale }
    var filename: String { "icon_\(logical)x\(logical)\(scale == 2 ? "@2x" : "").png" }
}

let entries: [Entry] = [
    Entry(logical: 16,  scale: 1),
    Entry(logical: 16,  scale: 2),
    Entry(logical: 32,  scale: 1),
    Entry(logical: 32,  scale: 2),
    Entry(logical: 128, scale: 1),
    Entry(logical: 128, scale: 2),
    Entry(logical: 256, scale: 1),
    Entry(logical: 256, scale: 2),
    Entry(logical: 512, scale: 1),
    Entry(logical: 512, scale: 2),
]

let fm = FileManager.default

// We emit Sources/Restager/Assets.xcassets/AppIcon.appiconset/ as the source of truth.
// build.sh later runs actool over it to produce Assets.car (what System Settings reads).
// Same PNGs are also assembled into a temp .iconset for iconutil → Icon.icns (fallback).
let assetCatalog = URL(fileURLWithPath: "Sources/Restager/Assets.xcassets")
let appIconSet = assetCatalog.appendingPathComponent("AppIcon.appiconset")
try? fm.removeItem(at: assetCatalog)
try! fm.createDirectory(at: appIconSet, withIntermediateDirectories: true)

// Empty top-level Contents.json for the asset catalog
let topContents = """
{
  "info" : {
    "author" : "restager-make_icon",
    "version" : 1
  }
}
"""
try! topContents.write(to: assetCatalog.appendingPathComponent("Contents.json"),
                       atomically: true, encoding: .utf8)

// Write each PNG into the appiconset.
for e in entries {
    let img = drawIcon(size: CGFloat(e.px))
    let url = appIconSet.appendingPathComponent(e.filename)
    savePNG(image: img, to: url, pixelSize: e.px)
    print("  wrote \(e.filename)")
}

// AppIcon.appiconset/Contents.json
struct AppIconImage: Codable {
    let idiom: String
    let scale: String
    let size: String
    let filename: String
}
let appIconImages = entries.map {
    AppIconImage(idiom: "mac",
                 scale: "\($0.scale)x",
                 size: "\($0.logical)x\($0.logical)",
                 filename: $0.filename)
}
struct AppIconContents: Codable {
    let images: [AppIconImage]
    let info: [String: String]
}
let contents = AppIconContents(images: appIconImages,
                               info: ["version": "1", "author": "restager-make_icon"])
let enc = JSONEncoder()
enc.outputFormatting = [.prettyPrinted, .sortedKeys]
let contentsURL = appIconSet.appendingPathComponent("Contents.json")
try! enc.encode(contents).write(to: contentsURL)

print("wrote AppIcon.appiconset/")

// Also build a temporary .iconset and run iconutil for the .icns fallback (Dock/Finder
// pre-Big Sur and various legacy paths still pick up .icns).
let iconsetURL = URL(fileURLWithPath: "Restager.iconset")
try? fm.removeItem(at: iconsetURL)
try! fm.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
for e in entries {
    try? fm.copyItem(at: appIconSet.appendingPathComponent(e.filename),
                     to:  iconsetURL.appendingPathComponent(e.filename))
}
print("running iconutil...")
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", "Restager.iconset",
                  "-o", "Sources/Restager/Icon.icns"]
try! task.run()
task.waitUntilExit()
if task.terminationStatus != 0 {
    print("iconutil failed with status \(task.terminationStatus)")
    exit(1)
}
try? fm.removeItem(at: iconsetURL)
print("done -> Sources/Restager/Assets.xcassets + Icon.icns")
