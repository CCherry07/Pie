//
//  HugeIcon.swift
//  PiCode
//
//  Icons from Hugeicons (free "Stroke Rounded" set, MIT licensed):
//  https://hugeicons.com
//
//  Only the glyphs this app uses are vendored, as template SVGs under
//  Assets.xcassets/Hugeicons, so they tint with the surrounding foreground style.
//

import AppKit
import SwiftUI

/// Caches rasterized Retina template bitmaps for fixed-size Hugeicons SVGs so
/// list rows and toolbars share one `CGImage` per `(name, pixelSize)` without
/// subscribing every icon to `@ScaledMetric` or re-rasterizing vector SVGs.
@MainActor
enum HugeIconBitmapCache {
    private struct Key: Hashable {
        var name: String
        var pixelSize: Int
    }

    private static var cache: [Key: CGImage] = [:]
    private static var missing: Set<Key> = []
    private static let maxEntries = 512

    static func rasterizedImage(name: String, size: CGFloat) -> (image: CGImage, scale: CGFloat)? {
        let scale = FileIconBitmapCache.displayScale
        let pixelSize = max(1, Int((size * scale).rounded()))
        let key = Key(name: name, pixelSize: pixelSize)
        if let hit = cache[key] {
            return (hit, scale)
        }
        if missing.contains(key) {
            return nil
        }
        guard let nsImage = NSImage(named: "Hugeicons/\(name)"),
              let rendered = FileIconBitmapCache.rasterize(nsImage, pixelSize: pixelSize, forceNonTemplate: true) else {
            missing.insert(key)
            return nil
        }
        if cache.count >= maxEntries {
            cache.removeAll(keepingCapacity: true)
        }
        cache[key] = rendered
        return (rendered, scale)
    }
}

/// A Hugeicons glyph drawn at a consistent, Dynamic Type-aware size.
/// Fixed-size usages bypass `@ScaledMetric` and draw from `HugeIconBitmapCache`.
struct HugeIcon: View, Equatable {
    var name: String
    /// Overrides the default size for fixed-size icons and large decorative glyphs.
    var size: CGFloat?

    var body: some View {
        if let size {
            FixedHugeIcon(name: name, size: size)
        } else {
            DynamicHugeIcon(name: name)
        }
    }
}

private struct FixedHugeIcon: View, Equatable {
    var name: String
    var size: CGFloat

    var body: some View {
        if let cached = HugeIconBitmapCache.rasterizedImage(name: name, size: size) {
            Image(decorative: cached.image, scale: cached.scale)
                .renderingMode(.template)
                .frame(width: size, height: size)
        } else {
            hugeIconImage(name)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
        }
    }
}

private struct DynamicHugeIcon: View {
    var name: String

    @ScaledMetric(relativeTo: .body) private var scaledSize: CGFloat = 14

    var body: some View {
        FixedHugeIcon(name: name, size: scaledSize)
    }
}

/// The Hugeicons glyph as an `Image`. The vendored assets carry an intrinsic
/// size, so this also works inline in `Text` and as a `Label` icon AppKit draws
/// into a menu.
func hugeIconImage(_ name: String) -> Image {
    Image("Hugeicons/\(name)")
}

extension Label where Title == Text, Icon == Image {
    init(_ titleKey: LocalizedStringKey, huge name: String) {
        self.init { Text(titleKey) } icon: { hugeIconImage(name) }
    }

    init(verbatim title: String, huge name: String) {
        self.init { Text(verbatim: title) } icon: { hugeIconImage(name) }
    }
}

extension NSImage {
    /// The Hugeicons glyph as an `NSImage`, for AppKit surfaces such as menus.
    static func huge(_ name: String) -> NSImage {
        let image = NSImage(named: "Hugeicons/\(name)") ?? NSImage()
        image.isTemplate = true
        return image
    }
}
