//
//  FileTypeIcon.swift
//  PiCode
//
//  Renders file-type icons from Material Icon Theme (MIT licensed,
//  Copyright (c) 2025 Material Extensions, https://github.com/material-extensions/vscode-material-icon-theme),
//  vendored as vector SVGs under `Assets.xcassets/FileIcons`.
//

import AppKit
import SwiftUI

/// Caches rasterized Retina bitmaps for bundled Material Icon Theme SVGs so
/// scrolling large file lists (e.g. 300+ Review diff rows) reuses one shared
/// `CGImage` per `(iconName, pixelSize)` instead of re-rasterizing vector SVGs
/// on every materialized row.
@MainActor
enum FileIconBitmapCache {
    private struct Key: Hashable {
        var iconName: String
        var pixelSize: Int
    }

    private static var cache: [Key: CGImage] = [:]
    private static var missing: Set<Key> = []
    private static let maxEntries = 512

    static var displayScale: CGFloat {
        let backing = NSScreen.main?.backingScaleFactor ?? 2.0
        return min(max(ceil(backing), 2.0), 3.0)
    }

    static func rasterizedImage(iconName: String, size: CGFloat) -> (image: CGImage, scale: CGFloat)? {
        let scale = displayScale
        let pixelSize = max(1, Int((size * scale).rounded()))
        let key = Key(iconName: iconName, pixelSize: pixelSize)
        if let hit = cache[key] {
            return (hit, scale)
        }
        if missing.contains(key) {
            return nil
        }
        guard let nsImage = NSImage(named: "FileIcons/\(iconName)"),
              let rendered = rasterize(nsImage, pixelSize: pixelSize, forceNonTemplate: false) else {
            missing.insert(key)
            return nil
        }
        if cache.count >= maxEntries {
            cache.removeAll(keepingCapacity: true)
        }
        cache[key] = rendered
        return (rendered, scale)
    }

    static func rasterize(_ image: NSImage, pixelSize: Int, forceNonTemplate: Bool) -> CGImage? {
        guard pixelSize > 0,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: pixelSize,
                height: pixelSize,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        let target = CGFloat(pixelSize)
        let fitRect = aspectFitRect(sourceSize: image.size, targetSize: CGSize(width: target, height: target))
        let drawImage: NSImage
        if forceNonTemplate && image.isTemplate, let copy = image.copy() as? NSImage {
            copy.isTemplate = false
            drawImage = copy
        } else {
            drawImage = image
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        ctx.interpolationQuality = .high
        drawImage.draw(in: fitRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()

        return ctx.makeImage()
    }

    static func aspectFitRect(sourceSize: CGSize, targetSize: CGSize) -> CGRect {
        guard sourceSize.width > 0, sourceSize.height > 0,
              targetSize.width > 0, targetSize.height > 0 else {
            return CGRect(origin: .zero, size: targetSize)
        }
        let scale = min(targetSize.width / sourceSize.width, targetSize.height / sourceSize.height)
        let width = sourceSize.width * scale
        let height = sourceSize.height * scale
        return CGRect(
            x: (targetSize.width - width) * 0.5,
            y: (targetSize.height - height) * 0.5,
            width: width,
            height: height
        )
    }
}

struct FileTypeIcon: View, Equatable {
    let iconName: String
    var size: CGFloat

    init(path: String, size: CGFloat = 14) {
        self.iconName = FileIconResolver.iconName(for: path)
        self.size = size
    }

    init(iconName: String, size: CGFloat = 14) {
        self.iconName = iconName
        self.size = size
    }

    var body: some View {
        Group {
            if let cached = FileIconBitmapCache.rasterizedImage(iconName: iconName, size: size) {
                Image(decorative: cached.image, scale: cached.scale)
                    .frame(width: size, height: size)
            } else {
                Image("FileIcons/\(iconName)")
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
            }
        }
        .accessibilityHidden(true)
    }
}
