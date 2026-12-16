import Foundation
import IOKit.hid

/// Reads the angle between keyboard and screen. Present on most MacBooks since 2019; on other
/// Macs there is nothing to read and `onAngle` is never called.
final class LidSensor {
    /// Whole degrees, 0 = closed. Called on the main queue, about three times a second.
    var onAngle: ((Double) -> Void)?

    private let queue = DispatchQueue(label: "dev.andrea.Posture.lid", qos: .utility)
    private var manager: IOHIDManager?
    private var device: IOHIDDevice?
    private var timer: DispatchSourceTimer?

    /// Main queue only.
    func start() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 0.3, leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in
            guard let self, let angle = self.read() else { return }
            DispatchQueue.main.async { self.onAngle?(angle) }
        }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    // MARK: Sensor (lid queue)

    private func read() -> Double? {
        if manager == nil { open() }
        guard let device else { return nil }
        var report = [UInt8](repeating: 0, count: 8)
        var length = CFIndex(report.count)
        // Feature report 1: the report id, then the angle as a little-endian 16-bit number.
        guard IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, 1, &report, &length) == kIOReturnSuccess,
              length >= 3 else { return nil }
        let angle = Int(report[1]) | Int(report[2]) << 8
        return (1...360).contains(angle) ? Double(angle) : nil
    }

    private func open() {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = manager
        // Sensor page, hinge angle.
        IOHIDManagerSetDeviceMatching(manager, [
            kIOHIDPrimaryUsagePageKey: 0x20, kIOHIDPrimaryUsageKey: 0x8A,
        ] as CFDictionary)
        guard let found = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>)?.first,
              IOHIDDeviceOpen(found, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { return }
        device = found
    }
}
