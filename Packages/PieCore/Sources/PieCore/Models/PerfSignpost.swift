//
//  PerfSignpost.swift
//  PieCore
//
//  Lightweight `OSSignposter` wrapper and memory footprint helper for Instruments
//  profiling and debug performance benchmarks. Zero overhead when no tracing
//  session is attached.
//

import Darwin
import Foundation
import os

public enum PiPerfSignpost {
    public static let signposter = OSSignposter(subsystem: "xyz.hieunguyen.PiCode", category: "Performance")

    @inline(__always)
    public static func begin(_ name: StaticString) -> OSSignpostIntervalState {
        signposter.beginInterval(name)
    }

    @inline(__always)
    public static func begin(_ name: StaticString, _ message: String) -> OSSignpostIntervalState {
        signposter.beginInterval(name, "\(message, privacy: .public)")
    }

    @inline(__always)
    public static func end(_ name: StaticString, _ state: OSSignpostIntervalState) {
        signposter.endInterval(name, state)
    }

    @inline(__always)
    public static func end(_ name: StaticString, _ state: OSSignpostIntervalState, _ message: String) {
        signposter.endInterval(name, state, "\(message, privacy: .public)")
    }

    @inline(__always)
    public static func event(_ name: StaticString, _ message: String = "") {
        if message.isEmpty {
            signposter.emitEvent(name)
        } else {
            signposter.emitEvent(name, "\(message, privacy: .public)")
        }
    }

    @inline(__always)
    public static func withInterval<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
        let state = signposter.beginInterval(name)
        defer { signposter.endInterval(name, state) }
        return try body()
    }

    /// Current process physical memory footprint in bytes (matching Activity Monitor / Xcode).
    public static func currentFootprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return info.phys_footprint
    }
}
