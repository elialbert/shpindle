#!/usr/bin/env swift
// Composites docs/brand/spool.png over a near-black vertical gradient and writes
// an opaque 1024px RGB PNG (no alpha) to docs/brand/spool-appicon-1024.png and the
// AppIcon set. Usage: swift scripts/make-appicon.swift [--cream]  (run from repo root)
// --cream <out.png> renders the old cream variant to <out.png> only (for comparison).
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func load(_ path: String) -> CGImage {
    guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let i = CGImageSourceCreateImageAtIndex(s, 0, nil) else { fatalError("cannot read \(path)") }
    return i
}

let args = CommandLine.arguments
let cream = args.contains("--cream")
let outputs = cream ? [args.last!] : ["docs/brand/spool-appicon-1024.png",
                                      "Shpindle/Assets.xcassets/AppIcon.appiconset/icon-1024.png"]
let size = 1024
let spool = load("docs/brand/spool.png")
let space = CGColorSpace(name: CGColorSpace.sRGB)!
// noneSkipLast: opaque pixels; PNG is written without an alpha channel.
guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                          space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { fatalError("ctx") }
if cream {
    ctx.setFillColor(CGColor(srgbRed: 0xf3/255, green: 0xec/255, blue: 0xe0/255, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
} else {
    let top = CGColor(srgbRed: 0x17/255, green: 0x19/255, blue: 0x1f/255, alpha: 1)
    let bottom = CGColor(srgbRed: 0x05/255, green: 0x05/255, blue: 0x06/255, alpha: 1)
    let g = CGGradient(colorsSpace: space, colors: [top, bottom] as CFArray, locations: [0, 1])!
    // CG origin is bottom-left: start at y = size (top) and end at y = 0.
    ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: size), end: CGPoint(x: 0, y: 0), options: [])
}
// The spool sits at 0.9x, centred (matches the original cream icon).
let spoolScale: CGFloat = 0.9
let w = CGFloat(size) * spoolScale
ctx.interpolationQuality = .high
ctx.draw(spool, in: CGRect(x: (CGFloat(size) - w) / 2, y: (CGFloat(size) - w) / 2, width: w, height: w))
let img = ctx.makeImage()!
for out in outputs {
    let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, img, nil)
    guard CGImageDestinationFinalize(d) else { fatalError("write \(out)") }
    print("wrote \(out)")
}
