import AppKit
import CoreAudio
import IOKit.pwr_mgt

/// The few things Posture asks of macOS itself.
enum MacControl {
    /// Seconds since the keyboard, trackpad or mouse was last used, in any app.
    static var inputIdle: TimeInterval {
        guard let any = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
    }

    /// Something is keeping the display on: a film, a call, a presentation.
    static var displayKeptAwake: Bool {
        var found: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&found) == kIOReturnSuccess,
              let byProcess = found?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return false }
        return byProcess.values.joined().contains {
            let type = $0["AssertType"] as? String
            return type == "PreventUserIdleDisplaySleep" || type == "NoDisplaySleepAssertion"
        }
    }

    /// Some app is listening to the microphone, which nearly always means a call.
    static var microphoneInUse: Bool {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != 0 else { return false }
        var running = UInt32(0)
        size = UInt32(MemoryLayout<UInt32>.size)
        address.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr && running != 0
    }

    /// Locks at once. Putting the display to sleep is not enough: the password may only be asked
    /// for minutes later. There is no public call for this, so it uses the one the Apple menu uses.
    @discardableResult
    static func lockScreen() -> Bool {
        guard let library = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_NOW),
              let symbol = dlsym(library, "SACLockScreenImmediate") else { return false }
        typealias Lock = @convention(c) () -> Int32
        return unsafeBitCast(symbol, to: Lock.self)() == 0
    }
}

/// Pauses Spotify or Music when the person leaves, and carries on when they are back.
@MainActor
final class MusicPauser {
    private static let players = ["com.spotify.client", "com.apple.Music"]
    private var paused: [String] = []
    private var asked = false

    /// macOS asks once per player. Do it while the person is at the desk to answer.
    func askPermission() {
        guard !asked else { return }
        let running = Self.players.filter(Self.isRunning)
        guard !running.isEmpty else { return }
        asked = true
        DispatchQueue.global(qos: .utility).async {
            for id in running {
                let target = NSAppleEventDescriptor(bundleIdentifier: id)
                _ = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true)
            }
        }
    }

    func pause() {
        for id in Self.players where Self.isRunning(id) {
            if Self.run("tell application id \"\(id)\"\nif player state is playing then\npause\nreturn \"paused\"\nend if\nend tell") == "paused" {
                paused.append(id)
            }
        }
    }

    func resume() {
        for id in paused where Self.isRunning(id) { _ = Self.run("tell application id \"\(id)\" to play") }
        paused = []
    }

    private static func isRunning(_ id: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
    }

    private static func run(_ source: String) -> String? {
        var error: NSDictionary?
        return NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue
    }
}

/// Turns Do Not Disturb on and off. macOS only lets Shortcuts do that, so this runs two small
/// shortcuts, which the person adds once.
@MainActor
final class DoNotDisturb: ObservableObject {
    static let onName = "Posture Focus On"
    static let offName = "Posture Focus Off"

    @Published private(set) var isInstalled = false
    private var isOn = false

    func refresh() {
        Self.shortcuts(["list"]) { [weak self] output in
            let names = Set(output.split(separator: "\n").map(String.init))
            self?.isInstalled = names.contains(Self.onName) && names.contains(Self.offName)
        }
    }

    func set(_ on: Bool) {
        guard isInstalled, on != isOn else { return }
        isOn = on
        Self.shortcuts(["run", on ? Self.onName : Self.offName]) { _ in }
    }

    /// Makes both shortcuts and opens them: Shortcuts shows "Add Shortcut" for each.
    func install() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PostureShortcuts", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, on) in [(Self.onName, true), (Self.offName, false)] {
            let raw = folder.appendingPathComponent("\(name)-unsigned.shortcut")
            let signed = folder.appendingPathComponent("\(name).shortcut")
            guard let data = try? PropertyListSerialization.data(fromPropertyList: Self.workflow(on: on), format: .binary, options: 0),
                  (try? data.write(to: raw)) != nil else { continue }
            try? FileManager.default.removeItem(at: signed)
            Self.shortcuts(["sign", "--mode", "people-who-know-me", "--input", raw.path, "--output", signed.path]) { _ in
                if FileManager.default.fileExists(atPath: signed.path) { NSWorkspace.shared.open(signed) }
            }
        }
    }

    static func workflow(on: Bool) -> [String: Any] {
        var parameters: [String: Any] = [
            "Enabled": on ? 1 : 0,
            "FocusModes": ["Identifier": "com.apple.donotdisturb.mode.default", "DisplayString": "Do Not Disturb"],
        ]
        if on { parameters["AssertionType"] = "Turned Off" }
        return [
            "WFWorkflowMinimumClientVersion": 900, "WFWorkflowMinimumClientVersionString": "900",
            "WFWorkflowClientVersion": "2600.0", "WFWorkflowTypes": [String](), "WFWorkflowImportQuestions": [String](),
            "WFWorkflowInputContentItemClasses": [String](),
            "WFWorkflowIcon": ["WFWorkflowIconStartColor": 463140863, "WFWorkflowIconGlyphNumber": 59511],
            "WFWorkflowActions": [[
                "WFWorkflowActionIdentifier": "is.workflow.actions.dnd.set",
                "WFWorkflowActionParameters": parameters,
            ] as [String: Any]],
        ]
    }

    private static func shortcuts(_ arguments: [String], done: @escaping (String) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            var output = ""
            if (try? process.run()) != nil {
                output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
            }
            DispatchQueue.main.async { done(output) }
        }
    }
}
