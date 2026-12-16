import Foundation

/// Counts blinks from how open the eyes look (height over width), a dozen or so times a second.
///
/// How open an eye looks depends on the person, the camera and where they look, so nothing is
/// compared with a fixed number: a blink is a short dip below that person's own recent level.
public struct BlinkDetector: Sendable {
    /// An eye below this share of its usual openness is shut.
    public var shutShare = 0.74
    /// The blink ends once the eye has come back this much of the way. Not all of it: people often
    /// look somewhere else as they blink, and the eye reopens a little narrower.
    public var rebound = 0.4
    /// Longer than this is not a blink: eyes closed, or looking down at the keyboard.
    public var longestBlink: TimeInterval = 0.6
    /// No eye is this round. The outline has slipped, usually because a hand is in the way.
    public var impossible = 0.8

    /// The level 70% of the last few seconds stayed under. Higher than the middle, so that blinking
    /// fast does not make half-shut look normal; not the top, so that glitches do not count.
    public private(set) var usual: Double?
    private var recent: [(time: TimeInterval, openness: Double)] = []
    private var shutSince: TimeInterval?
    private var narrowest = 0.0
    private static let memory: TimeInterval = 4

    public init() {}

    /// Returns true on the sample where a blink ends.
    public mutating func add(openness: Double, at now: TimeInterval) -> Bool {
        guard openness > 0, openness < impossible else {
            shutSince = nil
            return false
        }
        if let last = recent.last, now - last.time > 1 || now <= last.time {
            // The eyes were out of view: start over.
            recent = []
            shutSince = nil
        }
        recent.append((now, openness))
        recent.removeAll { now - $0.time > Self.memory }
        guard recent.count >= 10 else { return false }
        let sorted = recent.map(\.openness).sorted()
        let level = sorted[min(sorted.count - 1, sorted.count * 7 / 10)]
        usual = level

        if let since = shutSince {
            narrowest = min(narrowest, openness)
            if openness >= narrowest + (level - narrowest) * rebound {
                shutSince = nil
                return now - since <= longestBlink
            }
        } else if openness < level * shutShare {
            shutSince = now
            narrowest = openness
        }
        return false
    }
}

/// Watches the eyes over the day: how often they blink, and how long since they last rested.
public struct EyeCare: Sendable {
    public struct Config: Equatable, Sendable {
        /// Screen time before a reminder to look far away. Nil turns it off.
        public var breakAfter: TimeInterval? = 20 * 60
        /// Seconds away from the screen that rest the eyes.
        public var restSeconds: TimeInterval = 20
        /// How long to wait before asking again after a break was ignored.
        public var snooze: TimeInterval = 5 * 60
        /// The blink rate is taken over this much watched time.
        public var rateWindow: TimeInterval = 120
        /// Watched time needed before the person's own usual rate is trusted.
        public var learnSeconds: TimeInterval = 15 * 60
        /// Blinking at less than this share of the usual rate is staring.
        public var stareShare = 0.5
        /// Seconds between staring reminders.
        public var stareRepeat: TimeInterval = 10 * 60

        public init() {}
    }

    public enum Event: Equatable, Sendable {
        case lookAway
        case staring
        /// The eyes got their rest.
        case rested
    }

    public var config = Config()
    /// Screen time since the eyes last rested.
    public private(set) var screenSeconds: TimeInterval = 0
    /// Blinks a minute over the last two watched minutes. Nil until enough was watched.
    public private(set) var blinksPerMinute: Double?
    /// The person's own usual rate, kept between launches.
    public private(set) var usualRate: Double?
    public private(set) var learnedSeconds: TimeInterval

    private var awayFor: TimeInterval = 0
    private var askAgainAt: TimeInterval?
    private var sinceStare: TimeInterval = .infinity
    /// Watched time and blinks, in ten-second slices, newest last.
    private var slices: [(seconds: TimeInterval, blinks: Int)] = []

    public init(usualRate: Double? = nil, learnedSeconds: TimeInterval = 0) {
        self.usualRate = usualRate
        self.learnedSeconds = usualRate == nil ? 0 : learnedSeconds
    }

    /// - Parameters:
    ///   - atScreen: a face is turned to one of the screens.
    ///   - eyesWatched: the eyes were visible well enough to count blinks.
    ///   - blinks: blinks since the last update.
    public mutating func update(atScreen: Bool, eyesWatched: Bool, blinks: Int, dt: TimeInterval) -> [Event] {
        guard dt > 0 else { return [] }
        var events: [Event] = []
        sinceStare += dt

        if atScreen {
            awayFor = 0
            screenSeconds += dt
            if let after = config.breakAfter, screenSeconds >= (askAgainAt ?? after) {
                events.append(.lookAway)
                askAgainAt = screenSeconds + config.snooze
            }
        } else {
            awayFor += dt
            if awayFor >= config.restSeconds, screenSeconds > 0 {
                // Only a rest after a real stretch is worth counting.
                if screenSeconds >= 5 * 60 { events.append(.rested) }
                noteRested()
            }
        }

        guard eyesWatched else { return events }
        if let last = slices.last, last.seconds < 10 {
            slices[slices.count - 1] = (last.seconds + dt, last.blinks + blinks)
        } else {
            slices.append((dt, blinks))
        }
        while slices.count > 1, slices.dropFirst().reduce(0, { $0 + $1.seconds }) >= config.rateWindow { slices.removeFirst() }
        let watched = slices.reduce(0) { $0 + $1.seconds }
        guard watched >= config.rateWindow * 0.75 else { return events }
        let rate = Double(slices.reduce(0) { $0 + $1.blinks }) / watched * 60
        blinksPerMinute = rate

        // Learn the usual rate: quickly at first, then over about an hour of watching.
        learnedSeconds += dt
        let memory = min(max(learnedSeconds, 60), 3600)
        usualRate = usualRate.map { $0 + (rate - $0) * min(1, dt / memory) } ?? rate

        if let usualRate, learnedSeconds >= config.learnSeconds, usualRate >= 4,
           rate < usualRate * config.stareShare, sinceStare >= config.stareRepeat {
            sinceStare = 0
            events.append(.staring)
        }
        return events
    }

    /// The eyes have rested: the clock starts again.
    public mutating func noteRested() {
        screenSeconds = 0
        askAgainAt = nil
    }
}
