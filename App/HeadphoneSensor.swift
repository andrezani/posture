import CoreMotion
import Foundation
import PostureCore

/// Reads head tilt from AirPods that have motion sensors (Pro, Max, 3rd generation and later).
final class HeadphoneSensor: NSObject, CMHeadphoneMotionManagerDelegate {
    enum State: Equatable {
        case off, unsupported, denied, waiting, connected
    }

    /// Both callbacks run on the main queue. The second value says which earbud is sending
    /// ("left" or "right"), nil when the headphones do not say.
    var onReading: ((HeadReading, String?) -> Void)?
    var onStateChange: ((State) -> Void)?

    /// Main queue only.
    private(set) var state: State = .off

    /// Escape hatch if a headphone model reports nodding with the opposite sign:
    /// `defaults write dev.andrea.Posture invertHeadPitch -bool YES`
    private let pitchSign: Double = UserDefaults.standard.bool(forKey: "invertHeadPitch") ? -1 : 1

    private let manager = CMHeadphoneMotionManager()

    // How hard the head is being shaken about: smoothed square of the acceleration, in g squared.
    private var motionEnergy = 0.0
    private var lastTimestamp: TimeInterval?
    private static let motionTimeConstant: TimeInterval = 2

    func start() {
        guard manager.isDeviceMotionAvailable else {
            setState(.unsupported)
            return
        }
        switch CMHeadphoneMotionManager.authorizationStatus() {
        case .denied, .restricted:
            setState(.denied)
            return
        default:
            break
        }
        guard !manager.isDeviceMotionActive else { return }

        manager.delegate = self
        setState(.waiting)
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, error in
            guard let self else { return }
            if let error = error as NSError?, error.domain == CMErrorDomain,
               error.code == Int(CMErrorMotionActivityNotAuthorized.rawValue) {
                self.manager.stopDeviceMotionUpdates()
                self.setState(.denied)
                return
            }
            guard let motion, self.state != .off else { return }
            self.setState(.connected)

            let a = motion.userAcceleration
            let energy = a.x * a.x + a.y * a.y + a.z * a.z
            let dt = self.lastTimestamp.map { motion.timestamp - $0 } ?? 0
            self.lastTimestamp = motion.timestamp
            if dt > 0, dt < 1 {
                self.motionEnergy += (energy - self.motionEnergy) * (1 - exp(-dt / Self.motionTimeConstant))
            } else {
                self.motionEnergy = 0
            }

            let side: String? = switch motion.sensorLocation {
            case .headphoneLeft: "left"
            case .headphoneRight: "right"
            default: nil
            }
            self.onReading?(HeadReading(
                pitchDegrees: motion.attitude.pitch * 180 / .pi * self.pitchSign,
                rollDegrees: motion.attitude.roll * 180 / .pi,
                motion: self.motionEnergy.squareRoot(),
                yawDegrees: motion.attitude.yaw * 180 / .pi
            ), side)
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
        setState(.off)
    }

    private func setState(_ new: State) {
        guard state != new else { return }
        state = new
        onStateChange?(new)
    }

    // MARK: CMHeadphoneMotionManagerDelegate

    func headphoneMotionManagerDidConnect(_ manager: CMHeadphoneMotionManager) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.state == .waiting else { return }
            self.setState(.connected)
        }
    }

    func headphoneMotionManagerDidDisconnect(_ manager: CMHeadphoneMotionManager) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.state == .connected else { return }
            self.setState(.waiting)
        }
    }
}
