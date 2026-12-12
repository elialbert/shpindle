// Purpose: Task 0153 — the app icon is opaque 1024px with a near-black
// gradient (so it looks the same in light and dark home-screen modes), and
// the library spool mark ships in the asset catalogue.
//
// @coordinates-with: LibraryNavBar.swift, scripts/make-appicon.swift

import Testing
import UIKit
import ImageIO
@testable import Shpindle

@Suite("BrandAssets — task 0153")
@MainActor
struct BrandAssetsTests {

    /// The AppIcon set's PNG, located relative to this test file in the repo.
    private static var iconURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Shpindle/Assets.xcassets/AppIcon.appiconset/icon-1024.png")
    }

    private func decodeRGBA(_ url: URL) throws -> (w: Int, h: Int, hasAlpha: Bool, px: [UInt8]) {
        let src = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let img = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        let info = img.alphaInfo
        let hasAlpha = !(info == .none || info == .noneSkipLast || info == .noneSkipFirst)
        var px = [UInt8](repeating: 0, count: img.width * img.height * 4)
        let ctx = try #require(CGContext(
            data: &px, width: img.width, height: img.height, bitsPerComponent: 8,
            bytesPerRow: img.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return (img.width, img.height, hasAlpha, px)
    }

    @Test("App icon is 1024 px and has no alpha channel")
    func iconSizeAndOpacity() throws {
        let icon = try decodeRGBA(Self.iconURL)
        #expect(icon.w == 1024 && icon.h == 1024)
        #expect(!icon.hasAlpha)
        #expect(stride(from: 3, to: icon.px.count, by: 4).allSatisfy { icon.px[$0] == 255 })
    }

    @Test("App icon corners are near-black, darker at the bottom")
    func iconCornersDark() throws {
        let icon = try decodeRGBA(Self.iconURL)
        func lum(_ x: Int, _ y: Int) -> Int {
            let i = (y * icon.w + x) * 4
            return max(Int(icon.px[i]), Int(icon.px[i + 1]), Int(icon.px[i + 2]))
        }
        let top = [lum(0, 0), lum(1023, 0)]
        let bottom = [lum(0, 1023), lum(1023, 1023)]
        #expect((top + bottom).allSatisfy { $0 < 40 })
        #expect(zip(top, bottom).allSatisfy { $0 > $1 }, "gradient should be visible, lighter at top")
    }

    @Test("Library spool mark exists in the asset catalogue with transparency")
    func libraryMarkAsset() throws {
        let image = try #require(UIImage(named: LibraryNavBar.markAssetName, in: Bundle(for: LibraryNavBarMarker.self), with: nil)
            ?? UIImage(named: LibraryNavBar.markAssetName))
        #expect(image.size.width > 0 && image.size.height > 0)
        let alpha = image.cgImage?.alphaInfo
        #expect(alpha != CGImageAlphaInfo.none && alpha != .noneSkipLast)
    }
}

private final class LibraryNavBarMarker {}
