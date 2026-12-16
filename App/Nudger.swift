import AppKit

/// Plays the nudge through the current output device, which is the AirPods when they are in.
enum Nudger {
    static let sounds = ["Glass", "Tink", "Pop", "Purr", "Ping", "Submarine", "Hero"]
    static let defaultSound = "Glass"

    private static var playing: NSSound?

    static func play(_ name: String, volume: Double = 0.6) {
        guard let sound = (NSSound(named: name) ?? NSSound(named: defaultSound))?.copy() as? NSSound else { return }
        sound.volume = Float(volume)
        playing = sound
        sound.play()
    }
}
