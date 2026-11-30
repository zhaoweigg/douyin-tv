// Draws the app icons and writes them into both asset catalogs.
//
//     swift scripts/make_icons.swift
//
// The mark is this project's own: a TV screen holding an upright video with a play symbol,
// with the previous and next videos peeking in at the sides. It is not Douyin's logo.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ red: Int, _ green: Int, _ blue: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [CGFloat(red) / 255, CGFloat(green) / 255, CGFloat(blue) / 255, alpha])!
}

let navyLight = color(34, 52, 78)
let navyDark = color(11, 18, 30)
let teal = color(137, 217, 207)
let tealDeep = color(72, 176, 165)
let ink = color(15, 24, 38)

struct Layers: OptionSet {
    let rawValue: Int
    static let background = Layers(rawValue: 1)
    static let screen = Layers(rawValue: 2)   // The TV outline and the neighbouring videos.
    static let video = Layers(rawValue: 4)    // The upright video and its play symbol.
    static let all: Layers = [.background, .screen, .video]
}

func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: min(radius, rect.width / 2), cornerHeight: min(radius, rect.height / 2), transform: nil)
}

func gradient(_ context: CGContext, _ colors: [CGColor], from start: CGPoint, to end: CGPoint) {
    let fill = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
    context.drawLinearGradient(fill, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

/// Fills `rect` with the night-blue background and a soft glow behind where the mark sits.
func drawBackground(_ context: CGContext, in rect: CGRect) {
    context.saveGState()
    context.clip(to: rect)
    gradient(context, [navyLight, navyDark], from: CGPoint(x: rect.minX, y: rect.maxY), to: CGPoint(x: rect.maxX, y: rect.minY))
    let glow = CGGradient(colorsSpace: space, colors: [color(137, 217, 207, 0.22), color(137, 217, 207, 0)] as CFArray, locations: nil)!
    let center = CGPoint(x: rect.midX, y: rect.midY)
    context.drawRadialGradient(glow, startCenter: center, startRadius: 0, endCenter: center,
                               endRadius: max(rect.width, rect.height) * 0.48, options: [])
    context.restoreGState()
}

/// Draws the mark with its TV screen filling `screen` (best at 5:3).
func drawMark(_ context: CGContext, screen: CGRect, layers: Layers) {
    let line = screen.height * 0.06
    let cardHeight = screen.height * 0.68
    let cardWidth = cardHeight * 9 / 16
    let card = CGRect(x: screen.midX - cardWidth / 2, y: screen.midY - cardHeight / 2, width: cardWidth, height: cardHeight)

    if layers.contains(.screen) {
        // Neighbouring videos, dimmer and a little smaller, clipped by the screen.
        context.saveGState()
        context.addPath(rounded(screen.insetBy(dx: line, dy: line), screen.height * 0.12))
        context.clip()
        let sideHeight = cardHeight * 0.82
        let sideWidth = cardWidth * 0.82
        for direction in [-1.0, 1.0] {
            let centerX = screen.midX + CGFloat(direction) * (cardWidth * 0.5 + sideWidth * 0.5 + screen.width * 0.045)
            let side = CGRect(x: centerX - sideWidth / 2, y: screen.midY - sideHeight / 2, width: sideWidth, height: sideHeight)
            context.addPath(rounded(side, sideWidth * 0.2))
            context.setFillColor(color(255, 255, 255, 0.16))
            context.fillPath()
        }
        context.restoreGState()

        // The TV: an outline and a short stand.
        context.addPath(rounded(screen.insetBy(dx: line / 2, dy: line / 2), screen.height * 0.16))
        context.setStrokeColor(color(255, 255, 255, 0.95))
        context.setLineWidth(line)
        context.strokePath()
        let stand = CGRect(x: screen.midX - screen.width * 0.14, y: screen.minY - screen.height * 0.15,
                           width: screen.width * 0.28, height: line)
        context.addPath(rounded(stand, line / 2))
        context.setFillColor(color(255, 255, 255, 0.95))
        context.fillPath()
    }

    if layers.contains(.video) {
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -screen.height * 0.02), blur: screen.height * 0.06,
                          color: color(0, 0, 0, 0.35))
        context.addPath(rounded(card, cardWidth * 0.2))
        context.setFillColor(teal)
        context.fillPath()
        context.restoreGState()
        context.saveGState()
        context.addPath(rounded(card, cardWidth * 0.2))
        context.clip()
        gradient(context, [teal, tealDeep], from: CGPoint(x: card.minX, y: card.maxY), to: CGPoint(x: card.maxX, y: card.minY))
        context.restoreGState()

        // Play symbol, nudged right so it looks centred.
        let size = cardWidth * 0.46
        let center = CGPoint(x: card.midX + size * 0.07, y: card.midY)
        let triangle = CGMutablePath()
        triangle.move(to: CGPoint(x: center.x - size * 0.42, y: center.y + size * 0.5))
        triangle.addLine(to: CGPoint(x: center.x + size * 0.5, y: center.y))
        triangle.addLine(to: CGPoint(x: center.x - size * 0.42, y: center.y - size * 0.5))
        triangle.closeSubpath()
        context.addPath(triangle)
        context.setFillColor(ink)
        context.setStrokeColor(ink)
        context.setLineJoin(.round)
        context.setLineWidth(size * 0.16)
        context.drawPath(using: .fillStroke)
    }
}

func render(width: Int, height: Int, opaque: Bool, _ draw: (CGContext, CGRect) -> Void) -> CGImage {
    let info = opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: info)!
    context.interpolationQuality = .high
    draw(context, CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()!
}

func write(_ image: CGImage, to path: String) {
    let url = URL(fileURLWithPath: path)
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    precondition(CGImageDestinationFinalize(destination), "Could not write \(path)")
}

func writeJSON(_ value: Any, to path: String) {
    let url = URL(fileURLWithPath: path)
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let data = try! JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
    try! data.write(to: url)
}

let info: [String: Any] = ["author": "xcode", "version": 1]

// MARK: tvOS: a layered icon (the layers shift against each other when focused) and Top Shelf images.

/// Where the TV screen sits in a canvas of the given size, centred and leaving room for the stand.
func screenRect(in canvas: CGRect, heightShare: CGFloat) -> CGRect {
    let height = canvas.height * heightShare
    let width = height * 5 / 3
    return CGRect(x: canvas.midX - width / 2, y: canvas.midY - height / 2 + height * 0.06, width: width, height: height)
}

let tv = "DouyinTV/Assets.xcassets"
let brand = "\(tv)/App Icon & Top Shelf Image.brandassets"
writeJSON(["info": info], to: "\(tv)/Contents.json")
writeJSON(["info": info, "assets": [
    ["filename": "App Icon - App Store.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "1280x768"],
    ["filename": "App Icon.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "400x240"],
    ["filename": "Top Shelf Image Wide.imageset", "idiom": "tv", "role": "top-shelf-image-wide", "size": "2320x720"],
    ["filename": "Top Shelf Image.imageset", "idiom": "tv", "role": "top-shelf-image", "size": "1920x720"],
]], to: "\(brand)/Contents.json")

let stackLayers: [(name: String, layers: Layers)] = [("Front", .video), ("Middle", .screen), ("Back", .background)]
for (stack, base, scales) in [("App Icon.imagestack", (400, 240), [1, 2]), ("App Icon - App Store.imagestack", (1280, 768), [1])] {
    writeJSON(["info": info, "layers": stackLayers.map { ["filename": "\($0.name).imagestacklayer"] }],
              to: "\(brand)/\(stack)/Contents.json")
    for layer in stackLayers {
        let folder = "\(brand)/\(stack)/\(layer.name).imagestacklayer"
        writeJSON(["info": info], to: "\(folder)/Contents.json")
        var images: [[String: String]] = []
        for scale in scales {
            let name = scale == 1 ? "\(layer.name.lowercased()).png" : "\(layer.name.lowercased())@\(scale)x.png"
            let image = render(width: base.0 * scale, height: base.1 * scale, opaque: layer.layers == .background) { context, canvas in
                if layer.layers == .background { drawBackground(context, in: canvas) }
                drawMark(context, screen: screenRect(in: canvas, heightShare: 0.56), layers: layer.layers)
            }
            write(image, to: "\(folder)/Content.imageset/\(name)")
            images.append(["filename": name, "idiom": "tv", "scale": "\(scale)x"])
        }
        writeJSON(["info": info, "images": images], to: "\(folder)/Content.imageset/Contents.json")
    }
}

for (set, base) in [("Top Shelf Image.imageset", (1920, 720)), ("Top Shelf Image Wide.imageset", (2320, 720))] {
    var images: [[String: String]] = []
    for scale in [1, 2] {
        let name = scale == 1 ? "top-shelf.png" : "top-shelf@2x.png"
        let image = render(width: base.0 * scale, height: base.1 * scale, opaque: true) { context, canvas in
            drawBackground(context, in: canvas)
            drawMark(context, screen: screenRect(in: canvas, heightShare: 0.5), layers: [.screen, .video])
        }
        write(image, to: "\(brand)/\(set)/\(name)")
        images.append(["filename": name, "idiom": "tv", "scale": "\(scale)x"])
    }
    writeJSON(["info": info, "images": images], to: "\(brand)/\(set)/Contents.json")
}

// MARK: macOS: the companion's icon, a rounded tile with the same mark.

let mac = "Companion/App/Assets.xcassets"
writeJSON(["info": info], to: "\(mac)/Contents.json")
var macImages: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        let image = render(width: pixels, height: pixels, opaque: false) { context, canvas in
            // macOS icons leave a margin around the tile for its shadow.
            let tile = canvas.insetBy(dx: canvas.width * 0.098, dy: canvas.height * 0.098)
            let shape = rounded(tile, tile.width * 0.225)
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -canvas.height * 0.012), blur: canvas.height * 0.03,
                              color: color(0, 0, 0, 0.35))
            context.addPath(shape)
            context.setFillColor(navyDark)
            context.fillPath()
            context.restoreGState()
            context.saveGState()
            context.addPath(shape)
            context.clip()
            drawBackground(context, in: tile)
            context.restoreGState()
            // Small sizes drop the neighbouring videos' detail by drawing the mark larger.
            let share: CGFloat = pixels <= 64 ? 0.5 : 0.44
            let height = tile.height * share
            let screen = CGRect(x: tile.midX - height * 5 / 6, y: tile.midY - height / 2 + height * 0.06,
                                width: height * 5 / 3, height: height)
            drawMark(context, screen: screen, layers: [.screen, .video])
        }
        write(image, to: "\(mac)/AppIcon.appiconset/\(name)")
        macImages.append(["filename": name, "idiom": "mac", "scale": "\(scale)x", "size": "\(points)x\(points)"])
    }
}
writeJSON(["info": info, "images": macImages], to: "\(mac)/AppIcon.appiconset/Contents.json")

print("Wrote the tvOS icon, the Top Shelf images and the macOS icon.")
