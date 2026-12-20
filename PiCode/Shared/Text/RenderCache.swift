//
//  RenderCache.swift
//  PiCode
//
//  A small, bounded cache for the expensive, pure derivations the transcript asks
//  for again as it scrolls: syntax highlighting, Markdown block parsing and inline
//  attributed strings.
//
//  SwiftUI re-evaluates a row's body whenever the transcript's row list changes,
//  and the row list changes on every streaming tick. Without a cache that means
//  re-tokenizing every visible code block and re-running the Markdown parser and
//  link regex over every visible paragraph, many times a second, for text that has
//  not changed since the last time.
//
//  The derivations are deterministic functions of their input, so remembering them
//  is safe. `NSCache` is thread-safe and evicts under memory pressure. Each entry is
//  charged by character count rather than by count, so one huge file read cannot
//  evict a screenful of small blocks, and the total cap keeps the cache proportional
//  to what is on screen rather than to the length of the session.
//

import Foundation

final class RenderCache<Value> {
    /// `NSCache` stores class values only, so the cached value is boxed.
    private final class Entry: NSObject {
        let value: Value

        init(_ value: Value) {
            self.value = value
        }
    }

    private let cache = NSCache<NSString, Entry>()

    init(totalCostLimit: Int) {
        cache.totalCostLimit = totalCostLimit
    }

    /// Returns the cached value for `key`, or computes, stores and returns it.
    /// `cost` is the value's size in characters and only affects eviction.
    func value(forKey key: String, cost: Int, make: () -> Value) -> Value {
        let nsKey = key as NSString
        if let hit = cache.object(forKey: nsKey) {
            return hit.value
        }
        let value = make()
        cache.setObject(Entry(value), forKey: nsKey, cost: max(cost, 1))
        return value
    }

    /// Builds a compact, fixed-length cache key (`prefix + byteCount + 128-bit digest`)
    /// so `NSCache` does not retain duplicate copies of multi-kilobyte source strings
    /// inside its key table.
    static func compactKey(prefix: String, content: String) -> String {
        // Short strings stay inline (no hashing needed and zero collision surface).
        let utf8 = content.utf8
        if utf8.count <= 96 {
            return "\(prefix)\u{1F}\(content)"
        }
        // Dual independent 64-bit FNV-1a hashes (128-bit digest) + exact byte count.
        var h1: UInt64 = 14_695_981_039_346_656_037
        var h2: UInt64 = 0x6C62272E07BB0142
        for byte in utf8 {
            h1 ^= UInt64(byte)
            h1 &*= 1_099_511_628_211
            h2 &*= 0x100000001B3
            h2 ^= UInt64(byte) &+ 0x9E
        }
        return "\(prefix)\u{1F}#\(utf8.count):\(String(h1, radix: 16)):\(String(h2, radix: 16))"
    }
}

extension RenderCache: @unchecked Sendable where Value: Sendable {}
