#!/usr/bin/env swift

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Renders Concept B ("Signal Shackle") AppIcons, BrandMarks, AccentColors,
// and macOS Menu Bar monochrome templates into Assets.xcassets for macOS and iOS.

struct RGBAColor {
    let r: CGFloat
    let g: CGFloat
    let b: CGFloat
    let a: CGFloat

    init(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) {
        self.r = r / 255.0
        self.g = g / 255.0
        self.b = b / 255.0
        self.a = a
    }

    var cgColor: CGColor {
        CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [r, g, b, a])!
    }
}

enum IconVariant {
    case standard
    case dark
    case tinted
}

func makeBitmapContext(pixelSize: Int) -> (CGContext, NSBitmapImageRep) {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: pixelSize, height: pixelSize)
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    return (ctx, rep)
}

func savePNG(_ rep: NSBitmapImageRep, to url: URL, opaque: Bool = false) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    if opaque {
        guard let sourceImage = rep.cgImage else {
            throw NSError(domain: "IconGen", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing CGImage"])
        }
        let width = rep.pixelsWide
        let height = rep.pixelsHigh
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            throw NSError(domain: "IconGen", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to create opaque RGB context"])
        }
        ctx.draw(sourceImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let opaqueImage = ctx.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                  url as CFURL,
                  UTType.png.identifier as CFString,
                  1,
                  nil
              )
        else {
            throw NSError(domain: "IconGen", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to initialize PNG destination"])
        }
        CGImageDestinationAddImage(destination, opaqueImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(domain: "IconGen", code: 5, userInfo: [NSLocalizedDescriptionKey: "Failed to write opaque PNG"])
        }
        return
    }
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    try data.write(to: url)
}

func writeJSON(_ object: Any, to url: URL) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    try data.write(to: url)
}

func addUpperSemicircle(to path: CGMutablePath, cx: CGFloat, cy: CGFloat, r: CGFloat) {
    let k: CGFloat = 0.5522847498 * r
    path.move(to: CGPoint(x: cx - r, y: cy))
    path.addCurve(
        to: CGPoint(x: cx, y: cy - r),
        control1: CGPoint(x: cx - r, y: cy - k),
        control2: CGPoint(x: cx - k, y: cy - r)
    )
    path.addCurve(
        to: CGPoint(x: cx + r, y: cy),
        control1: CGPoint(x: cx + k, y: cy - r),
        control2: CGPoint(x: cx + r, y: cy - k)
    )
}

func addCirclePath(to path: CGMutablePath, cx: CGFloat, cy: CGFloat, r: CGFloat) {
    path.addEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
}

func renderSignalShackleIcon(
    pixelSize: Int,
    insetRatio: CGFloat,
    cornerRadiusRatio: CGFloat,
    variant: IconVariant
) -> NSBitmapImageRep {
    let (ctx, rep) = makeBitmapContext(pixelSize: pixelSize)
    let size = CGFloat(pixelSize)

    // Flip to top-left 120x120 SVG coordinate space.
    ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))
    ctx.translateBy(x: 0, y: size)
    ctx.scaleBy(x: 1, y: -1)
    let unit = size / 120.0
    ctx.scaleBy(x: unit, y: unit)

    let boxOrigin = 120.0 * insetRatio
    let boxSpan = 120.0 - 2.0 * boxOrigin
    let boxRect = CGRect(x: boxOrigin, y: boxOrigin, width: boxSpan, height: boxSpan)
    let cornerR = boxSpan * cornerRadiusRatio
    let clipPath = CGPath(roundedRect: boxRect, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)

    ctx.saveGState()
    if insetRatio > 0 {
        ctx.setShadow(
            offset: CGSize(width: 0, height: -2.2),
            blur: 3.5,
            color: RGBAColor(0, 0, 0, 0.36).cgColor
        )
        ctx.addPath(clipPath)
        ctx.setFillColor(RGBAColor(10, 28, 64, 1).cgColor)
        ctx.fillPath()
    }
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(clipPath)
    ctx.clip()

    // Background deep-ocean sapphire gradient.
    let space = CGColorSpaceCreateDeviceRGB()
    let bgColors: [CGColor]
    switch variant {
    case .standard:
        bgColors = [
            RGBAColor(16, 47, 99).cgColor,
            RGBAColor(10, 28, 64).cgColor,
            RGBAColor(5, 14, 36).cgColor
        ]
    case .dark:
        bgColors = [
            RGBAColor(12, 33, 72).cgColor,
            RGBAColor(7, 19, 46).cgColor,
            RGBAColor(3, 8, 22).cgColor
        ]
    case .tinted:
        bgColors = [
            RGBAColor(48, 56, 70).cgColor,
            RGBAColor(24, 29, 38).cgColor,
            RGBAColor(12, 15, 22).cgColor
        ]
    }
    let bgGrad = CGGradient(colorsSpace: space, colors: bgColors as CFArray, locations: [0.0, 0.55, 1.0])!
    ctx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: 0, y: 0),
        end: CGPoint(x: 120, y: 120),
        options: []
    )

    // Subtle ambient top-center luminescence.
    let topGlow = CGGradient(
        colorsSpace: space,
        colors: [
            RGBAColor(variant == .tinted ? 200 : 52, variant == .tinted ? 210 : 211, variant == .tinted ? 225 : 153, 0.22).cgColor,
            RGBAColor(10, 28, 64, 0.0).cgColor
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(
        topGlow,
        startCenter: CGPoint(x: 60, y: 34),
        startRadius: 2,
        endCenter: CGPoint(x: 60, y: 34),
        endRadius: 56,
        options: []
    )

    // Inner scale for symbol artwork centered nicely inside squircle.
    ctx.saveGState()
    let symbolScale: CGFloat = insetRatio > 0 ? 0.90 : 0.94
    ctx.translateBy(x: 60 * (1 - symbolScale), y: 60 * (1 - symbolScale))
    ctx.scaleBy(x: symbolScale, y: symbolScale)

    // Concentric BLE proximity arcs (Sky Blue -> Signal Emerald gradient).
    let arcStartColor = variant == .tinted ? RGBAColor(226, 232, 240).cgColor : RGBAColor(96, 165, 250).cgColor
    let arcEndColor = variant == .tinted ? RGBAColor(248, 250, 252).cgColor : RGBAColor(52, 211, 153).cgColor
    let arcGradient = CGGradient(colorsSpace: space, colors: [arcStartColor, arcEndColor] as CFArray, locations: [0, 1])!

    // Outer wireless halo arc (opacity 0.44).
    let outerArc = CGMutablePath()
    addUpperSemicircle(to: outerArc, cx: 60, cy: 56, r: 30)
    ctx.saveGState()
    ctx.setAlpha(0.44)
    ctx.addPath(outerArc)
    ctx.setLineWidth(6.6)
    ctx.setLineCap(.round)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    ctx.drawLinearGradient(arcGradient, start: CGPoint(x: 28, y: 24), end: CGPoint(x: 92, y: 60), options: [])
    ctx.restoreGState()

    // Inner main signal shackle arc.
    let innerArc = CGMutablePath()
    addUpperSemicircle(to: innerArc, cx: 60, cy: 56, r: 20)
    innerArc.move(to: CGPoint(x: 80, y: 56))
    innerArc.addLine(to: CGPoint(x: 80, y: 62))
    ctx.saveGState()
    ctx.addPath(innerArc)
    ctx.setLineWidth(7.2)
    ctx.setLineCap(.round)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    ctx.drawLinearGradient(arcGradient, start: CGPoint(x: 36, y: 34), end: CGPoint(x: 84, y: 64), options: [])
    ctx.restoreGState()

    // Frosted glass lock body.
    let bodyRect = CGRect(x: 33, y: 54, width: 54, height: 40)
    let bodyPath = CGPath(roundedRect: bodyRect, cornerWidth: 13, cornerHeight: 13, transform: nil)
    ctx.saveGState()
    ctx.addPath(bodyPath)
    let bodyGrad = CGGradient(
        colorsSpace: space,
        colors: [
            RGBAColor(255, 255, 255, 0.24).cgColor,
            RGBAColor(203, 213, 225, 0.12).cgColor
        ] as CFArray,
        locations: [0, 1]
    )!
    ctx.clip()
    ctx.drawLinearGradient(bodyGrad, start: CGPoint(x: 33, y: 54), end: CGPoint(x: 87, y: 94), options: [])
    ctx.restoreGState()

    ctx.addPath(bodyPath)
    ctx.setStrokeColor(RGBAColor(255, 255, 255, 0.36).cgColor)
    ctx.setLineWidth(1.9)
    ctx.strokePath()

    // White vertical latch stem + luminous emerald core dot.
    ctx.setStrokeColor(RGBAColor(255, 255, 255, 0.96).cgColor)
    ctx.setLineWidth(5.6)
    ctx.setLineCap(.round)
    ctx.move(to: CGPoint(x: 60, y: 67))
    ctx.addLine(to: CGPoint(x: 60, y: 81))
    ctx.strokePath()

    let dotColor = variant == .tinted ? RGBAColor(255, 255, 255).cgColor : RGBAColor(52, 211, 153).cgColor
    ctx.setFillColor(dotColor)
    ctx.fillEllipse(in: CGRect(x: 54.4, y: 62.4, width: 11.2, height: 11.2))

    ctx.restoreGState()

    // Subtle specular outer rim on rounded icons.
    if insetRatio > 0 || cornerRadiusRatio > 0 {
        ctx.addPath(clipPath)
        ctx.setStrokeColor(RGBAColor(147, 197, 253, 0.26).cgColor)
        ctx.setLineWidth(1.8)
        ctx.strokePath()
    }

    ctx.restoreGState()
    return rep
}

enum MenuBarGlyphKind: String {
    case connected = "MenuBarConnected"
    case locked = "MenuBarLocked"
    case countdown = "MenuBarCountdown"
    case paused = "MenuBarPaused"
    case off = "MenuBarOff"
}

func renderMenuBarTemplate(_ kind: MenuBarGlyphKind, pixelSize: Int) -> NSBitmapImageRep {
    let (ctx, rep) = makeBitmapContext(pixelSize: pixelSize)
    let size = CGFloat(pixelSize)

    ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))
    ctx.translateBy(x: 0, y: size)
    ctx.scaleBy(x: 1, y: -1)
    let unit = size / 20.0
    ctx.scaleBy(x: unit, y: unit)

    let ink = RGBAColor(0, 0, 0, 1).cgColor
    ctx.setStrokeColor(ink)
    ctx.setFillColor(ink)
    ctx.setLineWidth(1.65)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    switch kind {
    case .connected:
        // Open latch + top signal arc.
        let arc = CGMutablePath()
        addUpperSemicircle(to: arc, cx: 10, cy: 7.4, r: 4.8)
        ctx.addPath(arc)
        ctx.strokePath()

        let shackle = CGMutablePath()
        addUpperSemicircle(to: shackle, cx: 10, cy: 9.2, r: 2.9)
        shackle.move(to: CGPoint(x: 7.1, y: 9.2))
        shackle.addLine(to: CGPoint(x: 7.1, y: 10.0))
        ctx.addPath(shackle)
        ctx.strokePath()

        let body = CGPath(roundedRect: CGRect(x: 4.2, y: 9.8, width: 11.6, height: 7.4), cornerWidth: 2.3, cornerHeight: 2.3, transform: nil)
        ctx.addPath(body)
        ctx.strokePath()
        ctx.fillEllipse(in: CGRect(x: 8.8, y: 12.3, width: 2.4, height: 2.4))

    case .locked:
        let shackle = CGMutablePath()
        addUpperSemicircle(to: shackle, cx: 10, cy: 7.5, r: 3.1)
        shackle.move(to: CGPoint(x: 6.9, y: 7.5))
        shackle.addLine(to: CGPoint(x: 6.9, y: 9.5))
        shackle.move(to: CGPoint(x: 13.1, y: 7.5))
        shackle.addLine(to: CGPoint(x: 13.1, y: 9.5))
        ctx.addPath(shackle)
        ctx.strokePath()

        let body = CGPath(roundedRect: CGRect(x: 4.2, y: 9.3, width: 11.6, height: 7.8), cornerWidth: 2.3, cornerHeight: 2.3, transform: nil)
        ctx.addPath(body)
        ctx.fillPath()

    case .countdown:
        let circle = CGMutablePath()
        addCirclePath(to: circle, cx: 10, cy: 10.2, r: 6.4)
        ctx.addPath(circle)
        ctx.strokePath()

        ctx.move(to: CGPoint(x: 10, y: 6.6))
        ctx.addLine(to: CGPoint(x: 10, y: 10.2))
        ctx.addLine(to: CGPoint(x: 12.6, y: 11.8))
        ctx.strokePath()

    case .paused:
        let shackle = CGMutablePath()
        addUpperSemicircle(to: shackle, cx: 10, cy: 7.6, r: 3.0)
        shackle.move(to: CGPoint(x: 7.0, y: 7.6))
        shackle.addLine(to: CGPoint(x: 7.0, y: 9.4))
        shackle.move(to: CGPoint(x: 13.0, y: 7.6))
        shackle.addLine(to: CGPoint(x: 13.0, y: 9.4))
        ctx.addPath(shackle)
        ctx.strokePath()

        let body = CGPath(roundedRect: CGRect(x: 4.2, y: 9.2, width: 11.6, height: 7.8), cornerWidth: 2.3, cornerHeight: 2.3, transform: nil)
        ctx.addPath(body)
        ctx.strokePath()

        ctx.move(to: CGPoint(x: 8.6, y: 11.7))
        ctx.addLine(to: CGPoint(x: 8.6, y: 14.5))
        ctx.move(to: CGPoint(x: 11.4, y: 11.7))
        ctx.addLine(to: CGPoint(x: 11.4, y: 14.5))
        ctx.strokePath()

    case .off:
        let body = CGPath(roundedRect: CGRect(x: 4.5, y: 9.2, width: 11.0, height: 7.4), cornerWidth: 2.2, cornerHeight: 2.2, transform: nil)
        ctx.addPath(body)
        ctx.strokePath()

        ctx.move(to: CGPoint(x: 3.4, y: 16.8))
        ctx.addLine(to: CGPoint(x: 16.6, y: 3.6))
        ctx.strokePath()
    }

    return rep
}

func makeAccentColorContents() -> [String: Any] {
    [
        "colors": [
            [
                "color": [
                    "color-space": "srgb",
                    "components": [
                        "alpha": "1.000",
                        "blue": "0.506",
                        "green": "0.725",
                        "red": "0.063"
                    ]
                ],
                "idiom": "universal"
            ],
            [
                "appearances": [
                    ["appearance": "luminosity", "value": "dark"]
                ],
                "color": [
                    "color-space": "srgb",
                    "components": [
                        "alpha": "1.000",
                        "blue": "0.600",
                        "green": "0.827",
                        "red": "0.204"
                    ]
                ],
                "idiom": "universal"
            ]
        ],
        "info": ["author": "xcode", "version": 1]
    ]
}

let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
let macAssets = repoRoot.appendingPathComponent("Apps/AirLatchMac/Assets.xcassets")
let iosAssets = repoRoot.appendingPathComponent("Apps/AirLatchiOS/Assets.xcassets")

do {
    // 1. Root Contents.json for both Asset Catalogs
    let rootContents: [String: Any] = ["info": ["author": "xcode", "version": 1]]
    try writeJSON(rootContents, to: macAssets.appendingPathComponent("Contents.json"))
    try writeJSON(rootContents, to: iosAssets.appendingPathComponent("Contents.json"))

    // 2. AccentColor.colorset for both platforms
    try writeJSON(
        makeAccentColorContents(),
        to: macAssets.appendingPathComponent("AccentColor.colorset/Contents.json")
    )
    try writeJSON(
        makeAccentColorContents(),
        to: iosAssets.appendingPathComponent("AccentColor.colorset/Contents.json")
    )

    // 3. macOS AppIcon.appiconset (10 standard slots with ~9% macOS squircle padding)
    let macSlots: [(sizeStr: String, scale: String, px: Int, filename: String)] = [
        ("16x16", "1x", 16, "icon_16x16.png"),
        ("16x16", "2x", 32, "icon_16x16@2x.png"),
        ("32x32", "1x", 32, "icon_32x32.png"),
        ("32x32", "2x", 64, "icon_32x32@2x.png"),
        ("128x128", "1x", 128, "icon_128x128.png"),
        ("128x128", "2x", 256, "icon_128x128@2x.png"),
        ("256x256", "1x", 256, "icon_256x256.png"),
        ("256x256", "2x", 512, "icon_256x256@2x.png"),
        ("512x512", "1x", 512, "icon_512x512.png"),
        ("512x512", "2x", 1024, "icon_512x512@2x.png")
    ]
    let macAppIconDir = macAssets.appendingPathComponent("AppIcon.appiconset")
    var macImages: [[String: Any]] = []
    for slot in macSlots {
        let rep = renderSignalShackleIcon(
            pixelSize: slot.px,
            insetRatio: 0.085,
            cornerRadiusRatio: 0.224,
            variant: .standard
        )
        try savePNG(rep, to: macAppIconDir.appendingPathComponent(slot.filename))
        macImages.append([
            "filename": slot.filename,
            "idiom": "mac",
            "scale": slot.scale,
            "size": slot.sizeStr
        ])
    }
    try writeJSON(
        ["images": macImages, "info": ["author": "xcode", "version": 1]],
        to: macAppIconDir.appendingPathComponent("Contents.json")
    )

    // 4. iOS AppIcon.appiconset (Default, Dark, and Tinted full-bleed opaque 1024px)
    let iosAppIconDir = iosAssets.appendingPathComponent("AppIcon.appiconset")
    try savePNG(
        renderSignalShackleIcon(pixelSize: 1024, insetRatio: 0.0, cornerRadiusRatio: 0.0, variant: .standard),
        to: iosAppIconDir.appendingPathComponent("icon_1024.png"),
        opaque: true
    )
    try savePNG(
        renderSignalShackleIcon(pixelSize: 1024, insetRatio: 0.0, cornerRadiusRatio: 0.0, variant: .dark),
        to: iosAppIconDir.appendingPathComponent("icon_1024_dark.png"),
        opaque: true
    )
    try savePNG(
        renderSignalShackleIcon(pixelSize: 1024, insetRatio: 0.0, cornerRadiusRatio: 0.0, variant: .tinted),
        to: iosAppIconDir.appendingPathComponent("icon_1024_tinted.png"),
        opaque: true
    )
    let iosAppIconJSON: [String: Any] = [
        "images": [
            [
                "filename": "icon_1024.png",
                "idiom": "universal",
                "platform": "ios",
                "size": "1024x1024"
            ],
            [
                "appearances": [["appearance": "luminosity", "value": "dark"]],
                "filename": "icon_1024_dark.png",
                "idiom": "universal",
                "platform": "ios",
                "size": "1024x1024"
            ],
            [
                "appearances": [["appearance": "luminosity", "value": "tinted"]],
                "filename": "icon_1024_tinted.png",
                "idiom": "universal",
                "platform": "ios",
                "size": "1024x1024"
            ]
        ],
        "info": ["author": "xcode", "version": 1]
    ]
    try writeJSON(iosAppIconJSON, to: iosAppIconDir.appendingPathComponent("Contents.json"))

    // 5. BrandMark imagesets for in-app headers on macOS & iOS
    for catalog in [macAssets, iosAssets] {
        let dir = catalog.appendingPathComponent("BrandMark.imageset")
        try savePNG(
            renderSignalShackleIcon(pixelSize: 128, insetRatio: 0.03, cornerRadiusRatio: 0.224, variant: .standard),
            to: dir.appendingPathComponent("BrandMark.png")
        )
        try savePNG(
            renderSignalShackleIcon(pixelSize: 256, insetRatio: 0.03, cornerRadiusRatio: 0.224, variant: .standard),
            to: dir.appendingPathComponent("BrandMark@2x.png")
        )
        try savePNG(
            renderSignalShackleIcon(pixelSize: 384, insetRatio: 0.03, cornerRadiusRatio: 0.224, variant: .standard),
            to: dir.appendingPathComponent("BrandMark@3x.png")
        )
        try writeJSON([
            "images": [
                ["filename": "BrandMark.png", "idiom": "universal", "scale": "1x"],
                ["filename": "BrandMark@2x.png", "idiom": "universal", "scale": "2x"],
                ["filename": "BrandMark@3x.png", "idiom": "universal", "scale": "3x"]
            ],
            "info": ["author": "xcode", "version": 1]
        ], to: dir.appendingPathComponent("Contents.json"))
    }

    // 6. Monochrome macOS Menu Bar template imagesets (18x18 @1x, 36x36 @2x)
    let glyphs: [MenuBarGlyphKind] = [.connected, .locked, .countdown, .paused, .off]
    for kind in glyphs {
        let dir = macAssets.appendingPathComponent("\(kind.rawValue).imageset")
        let f1 = "\(kind.rawValue).png"
        let f2 = "\(kind.rawValue)@2x.png"
        try savePNG(renderMenuBarTemplate(kind, pixelSize: 18), to: dir.appendingPathComponent(f1))
        try savePNG(renderMenuBarTemplate(kind, pixelSize: 36), to: dir.appendingPathComponent(f2))
        try writeJSON([
            "images": [
                ["filename": f1, "idiom": "mac", "scale": "1x"],
                ["filename": f2, "idiom": "mac", "scale": "2x"]
            ],
            "info": ["author": "xcode", "version": 1],
            "properties": ["template-rendering-intent": "template"]
        ], to: dir.appendingPathComponent("Contents.json"))
    }

    print("Generated Signal Shackle icons, BrandMarks, AccentColors, and Menu Bar templates.")
} catch {
    fputs("Error generating icons: \(error)\n", stderr)
    exit(1)
}
