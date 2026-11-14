// Draws the Ignition icon's soft light layers as white-on-transparent 1024px PNGs.
// Icon Composer tints each layer with its HDR fill, so only the alpha matters here.
// Run: swift scripts/icon-glows.swift Commander/Commander.icon/Assets
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let out = CommandLine.arguments[1]

func context() -> CGContext {
    let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.translateBy(x: 0, y: CGFloat(size)); c.scaleBy(x: 1, y: -1) // SVG coordinates: y grows down
    return c
}

func save(_ c: CGContext, _ name: String) {
    let url = URL(fileURLWithPath: out).appendingPathComponent(name) as CFURL
    let dest = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, c.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(dest))
}

/// A disc of radius `r` blurred by `sigma`, as a radial gradient: alpha = peak · ½·erfc((d − r)/(σ√2)).
func blurredDisc(_ c: CGContext, center: CGPoint, r: Double, sigma: Double, peak: Double, yScale: Double = 1) {
    let reach = r + 3 * sigma
    var locs: [CGFloat] = [], comps: [CGFloat] = []
    for i in 0...48 {
        let d = reach * Double(i) / 48
        locs.append(CGFloat(d / reach))
        comps += [1, 1, 1, CGFloat(peak * 0.5 * erfc((d - r) / (sigma * 2.0.squareRoot())))]
    }
    let g = CGGradient(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colorComponents: comps, locations: locs, count: locs.count)!
    c.saveGState()
    c.translateBy(x: center.x, y: center.y); c.scaleBy(x: 1, y: yScale)
    c.drawRadialGradient(g, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: reach, options: [])
    c.restoreGState()
}

/// Light from the key falling on a panel: strongest at its inner edge beside the key, clipped to the panel.
func spill(_ c: CGContext, panel: CGRect, from: CGPoint) {
    let g = CGGradient(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                       colorComponents: [1, 1, 1, 0.75, 1, 1, 1, 0.18, 1, 1, 1, 0], locations: [0, 0.5, 1], count: 3)!
    c.saveGState()
    c.addPath(CGPath(roundedRect: panel, cornerWidth: 36, cornerHeight: 36, transform: nil)); c.clip()
    c.drawRadialGradient(g, startCenter: from, startRadius: 0, endCenter: from, endRadius: 330, options: [])
    c.restoreGState()
}

// glow.png sits above the panels: the halo round the key and the spill on both panels.
let glow = context()
spill(glow, panel: CGRect(x: 92, y: 164, width: 318, height: 696), from: CGPoint(x: 430, y: 512))
spill(glow, panel: CGRect(x: 614, y: 164, width: 318, height: 696), from: CGPoint(x: 594, y: 512))
blurredDisc(glow, center: CGPoint(x: 512, y: 512), r: 250, sigma: 90, peak: 0.55)
blurredDisc(glow, center: CGPoint(x: 512, y: 512), r: 170, sigma: 28, peak: 0.6)
save(glow, "glow.png")

// floor.png sits below the panels: the pool of light the key casts downward.
let floor = context()
blurredDisc(floor, center: CGPoint(x: 512, y: 820), r: 380, sigma: 60, peak: 0.45, yScale: 110.0 / 380.0)
save(floor, "floor.png")
