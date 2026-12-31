import Foundation

#if canImport(UIKit)
import UIKit
import os
#else
import AppKit
import Darwin
#endif

/// Keeps the device awake during a long export or benchmark.
@MainActor
final class IdleSleepGuard {
    #if canImport(UIKit)
    private let wasDisabled: Bool

    init(reason: String) {
        wasDisabled = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
    }

    func end() {
        UIApplication.shared.isIdleTimerDisabled = wasDisabled
    }
    #else
    private var activity: NSObjectProtocol?

    init(reason: String) {
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: reason
        )
    }

    func end() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }
    #endif
}

/// Memory the process may still allocate, in bytes. 0 means unknown.
enum ProcessMemoryBudget {
    static func available() -> Int {
        #if canImport(UIKit)
        return Int(os_proc_available_memory())
        #else
        // macOS has no per-process limit; leave a quarter of the installed memory to everything else.
        let budget = Int(Double(ProcessInfo.processInfo.physicalMemory) * 0.75)
        return max(budget - footprint(), 1)
        #endif
    }

    #if !canImport(UIKit)
    private static func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }
    #endif
}

/// Calls the handler on the main actor when the system runs short of memory. Keep the returned token.
enum MemoryPressure {
    static func observe(_ handler: @escaping @MainActor @Sendable () -> Void) -> Any {
        #if canImport(UIKit)
        return NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { handler() }
        }
        #else
        let source = DispatchSource.makeMemoryPressureSource(eventMask: .critical, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated { handler() }
        }
        source.activate()
        return source
        #endif
    }
}

@MainActor
enum Clipboard {
    static func copy(_ text: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}
