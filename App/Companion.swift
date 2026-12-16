import AppKit
import PostureCore

/// Everything beyond judging posture: eyes, blur, prediction, stretches, focus, locking and
/// tension. `AppModel` hands it what the sensors saw four times a second.
@MainActor
final class Companion: ObservableObject {
    struct Moment {
        var status: AppModel.Status
        var assessment: Assessment?
        /// A face turned to a known screen, or a head in AirPods when there is no camera.
        var facingScreen: Bool
        /// Anyone at the desk at all.
        var present: Bool
        var cameraRunning: Bool
        var camera: CameraReading?
        var cameraBaseline: Baseline.Camera?
        var head: HeadReading?
        var sittingSeconds: TimeInterval
        var slouchConfirmed: Bool
        var elapsed: TimeInterval
    }

    // MARK: Shown in the UI

    @Published private(set) var blinksPerMinute: Int?
    @Published private(set) var usualBlinks: Int?
    /// Whole minutes until the next reminder to look away.
    @Published private(set) var minutesToEyeBreak: Int?
    @Published private(set) var isDeepWork = false
    @Published private(set) var isInCall = false

    // MARK: Settings

    @Published var eyeCare: Bool { didSet { save(eyeCare, "eyeCare"); eyes.config.breakAfter = eyeCare ? 20 * 60 : nil; watchEyes?(eyeCare) } }
    @Published var blurEnabled: Bool { didSet { save(blurEnabled, "blurScreen"); if !blurEnabled { blur.set(0) } } }
    @Published var predictEnabled: Bool { didSet { save(predictEnabled, "predictSlouch") } }
    @Published var stretchEnabled: Bool { didSet { save(stretchEnabled, "offerStretch") } }
    @Published var focusEnabled: Bool {
        didSet {
            save(focusEnabled, "focusGuard")
            if !focusEnabled { focus.reset(); setDeepWork(false) }
        }
    }
    @Published var lockEnabled: Bool { didSet { save(lockEnabled, "walkAwayLock"); walkAway.reset(); PromptPill.shared.dismiss(.lock) } }
    @Published var musicEnabled: Bool { didSet { save(musicEnabled, "pauseMusic"); if musicEnabled { music.askPermission() } } }
    @Published var tensionEnabled: Bool { didSet { save(tensionEnabled, "tensionRadar") } }

    let stretch = StretchSession()
    let doNotDisturb = DoNotDisturb()

    // MARK: Private

    private let defaults: UserDefaults
    private let record: (@escaping (inout DayStats) -> Void) -> Void
    private let blur = ScreenBlur()
    private let music = MusicPauser()

    private var blinkDetector = BlinkDetector()
    private var eyes: EyeCare
    private var ramp = ScreenBlurRamp()
    private var predictor: SlouchPredictor
    private var focus = FocusGuard()
    private var walkAway = WalkAwayLock()
    private var tension = TensionRadar()

    private var newBlinks = 0
    private var lastEyes: TimeInterval = -.infinity
    private var eyeSamples = 0
    private var eyeRate = 0.0
    private var lastOpenness: Double?
    var tracesEyes = false
    private(set) var eyeTrace: [[Double]] = []
    private var handZone: (kind: TensionKind, at: TimeInterval)?
    /// Seconds of the 20-second eye rest done so far, and since it was asked for.
    private var eyeRest: (done: TimeInterval, asked: TimeInterval)?
    private var lastSlowCheck: TimeInterval = -.infinity
    private var lastSave: TimeInterval = 0
    private var sitting: TimeInterval = 0
    var isDemo = false

    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Sounds, glows and reminders wait while this is true.
    var holdsNudges: Bool { isDeepWork || isInCall }

    init(defaults: UserDefaults, record: @escaping (@escaping (inout DayStats) -> Void) -> Void) {
        self.defaults = defaults
        self.record = record
        let names = ["eyeCare", "blurScreen", "predictSlouch", "offerStretch", "focusGuard", "walkAwayLock", "pauseMusic", "tensionRadar"]
        defaults.register(defaults: Dictionary(uniqueKeysWithValues: names.map { ($0, true) }))
        eyeCare = defaults.bool(forKey: "eyeCare")
        blurEnabled = defaults.bool(forKey: "blurScreen")
        predictEnabled = defaults.bool(forKey: "predictSlouch")
        stretchEnabled = defaults.bool(forKey: "offerStretch")
        focusEnabled = defaults.bool(forKey: "focusGuard")
        lockEnabled = defaults.bool(forKey: "walkAwayLock")
        musicEnabled = defaults.bool(forKey: "pauseMusic")
        tensionEnabled = defaults.bool(forKey: "tensionRadar")
        eyes = EyeCare(usualRate: defaults.object(forKey: "usualBlinkRate.v2") as? Double,
                       learnedSeconds: defaults.double(forKey: "blinkLearnedSeconds.v2"))
        predictor = SlouchPredictor(onsets: defaults.array(forKey: "slouchOnsets") as? [Double] ?? [])
        eyes.config.breakAfter = eyeCare ? 20 * 60 : nil
    }

    /// Tells the camera whether to follow the eyes.
    var watchEyes: ((Bool) -> Void)? { didSet { watchEyes?(eyeCare) } }

    func start() {
        doNotDisturb.refresh()
        if musicEnabled { music.askPermission() }
    }

    private func save(_ value: Any, _ key: String) {
        guard !isDemo else { return }
        defaults.set(value, forKey: key)
    }

    // MARK: Sensor input

    func eyesSeen(openness: Double, at time: TimeInterval) {
        lastEyes = uptime
        lastOpenness = openness
        eyeSamples += 1
        let blinked = blinkDetector.add(openness: openness, at: time)
        if blinked { newBlinks += 1 }
        // For checking the blink count: the last few minutes of numbers, only while diagnostics are on.
        if tracesEyes {
            eyeTrace.append([time, openness, blinkDetector.usual ?? 0, blinked ? 1 : 0])
            if eyeTrace.count > 4000 { eyeTrace.removeFirst(1000) }
        } else if !eyeTrace.isEmpty {
            eyeTrace = []
        }
    }

    func handSeen(_ zone: TensionKind?) {
        if let zone { handZone = (zone, uptime) }
    }

    /// The screen locked, slept or tracking was paused.
    func stopEverything() {
        blur.set(0)
        ramp = ScreenBlurRamp()
        walkAway.reset()
        focus.reset()
        setDeepWork(false)
        eyeRest = nil
        stretch.end()
        PromptPill.shared.dismiss()
    }

    func cameBack() {
        music.resume()
        eyes.noteRested()
    }

    func shutdown() {
        stopEverything()
        saveLearned()
    }

    // MARK: Four times a second

    func update(_ m: Moment) {
        let now = uptime, dt = m.elapsed
        if now - lastSlowCheck >= 2 {
            let span = now - lastSlowCheck
            if span < 10 { eyeRate = Double(eyeSamples) / span }
            eyeSamples = 0
            lastSlowCheck = now
            set(\.isInCall, MacControl.microphoneInUse)
        }
        let idle = MacControl.inputIdle
        sitting = m.sittingSeconds
        // Out of view or turned away but still typing is still screen time.
        let atScreen = m.facingScreen || (m.present && idle < 10)

        updateEyes(m, atScreen: atScreen, idle: idle, now: now)
        updateStretch(m)

        // Focus
        if focusEnabled {
            focus.update(atScreen: atScreen, inputIdle: idle, dt: dt)
            setDeepWork(focus.isDeep)
            if focus.isDeep { record { $0.focusSeconds += dt } }
        }

        // Blur
        let bad = m.status == .slipping || m.status == .slouching
        blur.set(ramp.update(isBad: bad && !stretch.isRunning, allowed: blurEnabled && !holdsNudges, dt: dt))

        // Prediction
        let warning = predictor.update(sitting: m.sittingSeconds, ratio: m.assessment?.worstRatio,
                                       slouchConfirmed: m.slouchConfirmed, dt: dt)
        if predictEnabled, let warning, !holdsNudges, PromptPill.shared.kind == nil, !stretch.isRunning {
            switch warning {
            case .usualTime(let minutes):
                pill(.posture, "You usually sink after \(minutes) minutes", "Sit tall for a moment", for: 6)
            case .sinking:
                pill(.posture, "You're slowly sinking", "Sit tall before it becomes a slouch", for: 6)
            }
        }

        updateLock(m, idle: idle)
        updateTension(m, atScreen: atScreen, now: now)

        if now - lastSave > 60 {
            lastSave = now
            saveLearned()
        }
    }

    private func saveLearned() {
        if let rate = eyes.usualRate {
            save(rate, "usualBlinkRate.v2")
            save(eyes.learnedSeconds, "blinkLearnedSeconds.v2")
        }
        save(predictor.onsets, "slouchOnsets")
    }

    private func set<Value: Equatable>(_ key: ReferenceWritableKeyPath<Companion, Value>, _ value: Value) {
        if self[keyPath: key] != value { self[keyPath: key] = value }
    }

    private func pill(_ kind: PromptPill.Content.Kind, _ title: String, _ detail: String? = nil, progress: Double? = nil,
                      for seconds: TimeInterval?, onStart: (() -> Void)? = nil) {
        PromptPill.shared.show(.init(kind: kind, title: title, detail: detail, progress: progress), for: seconds, onStart: onStart)
    }

    // MARK: Eyes

    private func updateEyes(_ m: Moment, atScreen: Bool, idle: TimeInterval, now: TimeInterval) {
        let blinks = newBlinks
        newBlinks = 0
        // A hand on the chin leaves the eyes in view; one higher up does not.
        let covered = handZone.map { $0.kind == .face && now - $0.at < 1 } ?? false
        let watched = now - lastEyes < 0.5 && !covered && !stretch.isRunning
        if watched {
            record { day in
                day.blinks += blinks
                day.blinkWatchSeconds += m.elapsed
            }
        }
        let events = eyes.update(atScreen: atScreen, eyesWatched: watched, blinks: watched ? blinks : 0, dt: m.elapsed)
        set(\.blinksPerMinute, eyeCare ? eyes.blinksPerMinute.map { Int($0.rounded()) } : nil)
        set(\.usualBlinks, eyes.learnedSeconds >= eyes.config.learnSeconds ? eyes.usualRate.map { Int($0.rounded()) } : nil)
        set(\.minutesToEyeBreak, eyes.config.breakAfter.map { max(0, Int((($0 - eyes.screenSeconds) / 60).rounded(.up))) })

        if events.contains(.rested) { record { $0.eyeBreaks += 1 } }
        guard eyeCare else {
            eyeRest = nil
            return
        }
        // These still come through in deep work, but without a sound. Not during calls.
        if events.contains(.lookAway), !isInCall, !stretch.isRunning {
            eyeRest = (0, 0)
            if !isDeepWork { Nudger.play("Tink", volume: 0.35) }
        } else if events.contains(.staring), !isInCall, eyeRest == nil, PromptPill.shared.kind == nil {
            pill(.blink, "You're staring", "Blink slowly a few times", for: 5)
        }

        guard var rest = eyeRest else { return }
        rest.asked += m.elapsed
        // Hands off the Mac is the best sign that the eyes are off it too.
        if idle > 1 || !m.facingScreen { rest.done += m.elapsed }
        let goal = eyes.config.restSeconds
        if rest.done >= goal {
            eyeRest = nil
            eyes.noteRested()
            record { $0.eyeBreaks += 1 }
            pill(.praise, "Eyes rested", "Next one in 20 minutes", for: 2.5)
            if !isDeepWork { Nudger.play("Pop", volume: 0.4) }
        } else if rest.asked > 60 {
            // Ignored. The tracker asks again in five minutes.
            eyeRest = nil
            PromptPill.shared.dismiss(.eyes)
        } else {
            eyeRest = rest
            if PromptPill.shared.kind != .lock {
                pill(.eyes, "Look at something far away", "\(Int((goal - rest.done).rounded(.up))) seconds, hands off the Mac",
                     progress: rest.done / goal, for: nil)
            }
        }
    }

    // MARK: Stretching

    /// Called with the stand-up reminder. Returns false when the plain reminder should do.
    func offerStretch(minutes: Int) -> Bool {
        guard stretchEnabled, !stretch.isRunning else { return false }
        pill(.stretch, "\(minutes) minutes at your desk", "One minute of neck stretches?", for: 20) { [weak self] in self?.startStretch() }
        return true
    }

    func startStretch() {
        PromptPill.shared.dismiss()
        eyeRest = nil
        stretch.start { [weak self] reps in
            guard let self, reps > 0 else { return }
            self.record { $0.stretches += 1 }
            self.pill(.praise, "Nice. \(reps) \(reps == 1 ? "stretch" : "stretches") done", "Stand up and walk a little too", for: 4)
        }
    }

    private func updateStretch(_ m: Moment) {
        guard stretch.isRunning else { return }
        var pose: HeadPose?
        if let head = m.head, let yaw = head.yawDegrees {
            pose = HeadPose(roll: head.rollDegrees, yaw: yaw, pitch: head.pitchDegrees)
        } else if let camera = m.camera, let yaw = camera.yawDegrees, let roll = camera.rollDegrees {
            pose = HeadPose(roll: roll, yaw: yaw, pitch: camera.pitchDegrees ?? 0)
        }
        stretch.update(pose: pose, dt: m.elapsed)
    }

    // MARK: Focus

    private func setDeepWork(_ on: Bool) {
        guard isDeepWork != on else { return }
        isDeepWork = on
        doNotDisturb.set(on)
    }

    // MARK: Walking away

    private func updateLock(_ m: Moment, idle: TimeInterval) {
        guard lockEnabled, m.cameraRunning else {
            walkAway.reset()
            return
        }
        let output = walkAway.update(present: m.present, inputIdle: idle,
                                     keepAwake: !m.present && (isInCall || MacControl.displayKeptAwake), dt: m.elapsed)
        switch output {
        case .stay:
            PromptPill.shared.dismiss(.lock)
        case .warn(let seconds):
            if PromptPill.shared.kind != .lock { Nudger.play("Tink", volume: 0.4) }
            pill(.lock, "Locking in \(seconds)", "Move the mouse to stay", progress: Double(seconds) / walkAway.warnSeconds, for: nil)
        case .lock:
            PromptPill.shared.dismiss(.lock)
            if musicEnabled { music.pause() }
            MacControl.lockScreen()
        }
    }

    // MARK: Tension

    private func updateTension(_ m: Moment, atScreen: Bool, now: TimeInterval) {
        guard tensionEnabled else { return }
        let app = isInCall ? "Calls" : (NSWorkspace.shared.frontmostApplication?.localizedName ?? "Other")
        if atScreen { record { $0.appSeconds[app, default: 0] += m.elapsed } }

        var active: Set<TensionKind> = []
        if let handZone, now - handZone.at < 0.8 { active.insert(handZone.kind) }
        if let camera = m.camera, let base = m.cameraBaseline, m.facingScreen,
           TensionRadar.shouldersRaised(camera: camera, baseline: base) {
            active.insert(.shoulders)
        }
        let output = tension.update(active: active, dt: m.elapsed)
        guard !output.seconds.isEmpty || !output.started.isEmpty else { return }
        let longest = output.seconds.values.max() ?? 0
        record { day in
            for (kind, seconds) in output.seconds { day.tensionSeconds[kind.rawValue, default: 0] += seconds }
            for kind in output.started { day.tensionCounts[kind.rawValue, default: 0] += 1 }
            day.tensionByApp[app, default: 0] += longest
        }
    }

    // MARK: Diagnostics and demo

    var diagnostics: [String: Any] {
        func round3(_ value: Double?) -> Any { value.map { ($0 * 1000).rounded() / 1000 } ?? NSNull() }
        return [
            "eyeSamplesPerSecond": round3(eyeRate), "eyeOpenness": round3(lastOpenness), "eyeUsualOpenness": round3(blinkDetector.usual),
            "blinksPerMinute": round3(eyes.blinksPerMinute), "usualBlinks": round3(eyes.usualRate),
            "eyeScreenMinutes": round3(eyes.screenSeconds / 60), "deepWork": isDeepWork, "inCall": isInCall,
            "blur": round3(ramp.level), "slouchOnsets": predictor.onsets.count,
            "handZone": handZone.map { uptime - $0.at < 2 ? $0.kind.rawValue as Any : NSNull() } ?? NSNull(),
            "inputIdle": round3(MacControl.inputIdle),
        ]
    }

    #if DEBUG
    func loadDemo() {
        isDemo = true
        blinksPerMinute = 13
        usualBlinks = 15
        minutesToEyeBreak = 8
        isDeepWork = false
    }
    func loadDemoFocus() { isDeepWork = true }
    #endif
}
