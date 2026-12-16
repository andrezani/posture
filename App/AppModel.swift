import AppKit
import Combine
import PostureCore
import ServiceManagement

/// Owns the sensors, runs the posture check a few times a second, and holds what the UI shows.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    enum Status: Equatable {
        case paused, needsCalibration, away, good, slipping, slouching
        /// A hand on the chin or face: the numbers mean nothing, so they are not judged.
        case thinking
    }

    /// A standing desk is a different picture for the camera and a different head angle,
    /// so each way of working has its own baseline and limits.
    enum DeskMode: String, CaseIterable {
        case sitting, standing

        fileprivate var suffix: String { self == .sitting ? "" : ".standing" }
    }

    enum CalibrationStep: Equatable {
        /// Sitting the way they want to work.
        case tall
        /// Looking straight ahead with the chin level: the zero for neck bend in degrees.
        case neutral
        /// Their usual slouch: where the limits come from.
        case slouch
    }

    enum Calibration: Equatable {
        case idle
        case collecting(step: CalibrationStep, progress: Double)
        case failed(String)
    }

    // MARK: State shown in the UI

    @Published private(set) var status: Status = .away
    @Published private(set) var issues: [PostureIssue] = []
    @Published private(set) var assessment: Assessment?
    @Published private(set) var cameraState: CameraSensor.State = .off
    @Published private(set) var headphoneState: HeadphoneSensor.State = .off
    @Published private(set) var hasFace = false
    /// AirPods are in the ears and delivering head tilt.
    @Published private(set) var hasHead = false
    /// AirPods are connected and sending data, but lying still or at an angle no head holds.
    @Published private(set) var airpodsOffHead = false
    @Published private(set) var isWalking = false
    @Published private(set) var today = DayStats()
    @Published private(set) var calibration: Calibration = .idle
    /// The baseline as last calibrated or re-synced. Slow drift is tracked privately in `liveBaseline`.
    @Published private(set) var baseline: Baseline?
    @Published private(set) var calibratedAt: Date?
    /// Whole minutes at the desk since the last real break.
    @Published private(set) var sittingMinutes = 0
    @Published private(set) var sittingOverdue = false
    /// A short message about something the app just did on its own.
    @Published private(set) var notice: String?
    @Published private(set) var insights: [Insight] = []
    /// Limits taken from the person's own slouch at calibration. Nil: the standard ones.
    @Published private(set) var personalLimits: PersonalLimits?
    /// Degrees the head is bent down from looking straight ahead. Nil until calibrated with AirPods.
    @Published private(set) var neckFlexion: Double?
    /// How many screens (directions to face) the camera has a reference for.
    @Published private(set) var knownScreens = 0

    // MARK: Settings (saved)

    @Published var paused: Bool { didSet { save(paused, Keys.paused); if paused { companion.stopEverything() }; applySensorSettings() } }
    @Published var mode: DeskMode {
        didSet {
            guard mode != oldValue else { return }
            save(mode.rawValue, Keys.mode)
            switchMode(from: oldValue)
        }
    }
    @Published var sensitivity: Sensitivity { didSet { save(sensitivity.rawValue, Keys.sensitivity) } }
    @Published var nudgeDelay: Double { didSet { save(nudgeDelay, Keys.nudgeDelay); monitor.config.nudgeDelay = nudgeDelay } }
    @Published var soundEnabled: Bool { didSet { save(soundEnabled, Keys.soundEnabled) } }
    @Published var soundName: String { didSet { save(soundName, Keys.soundName) } }
    @Published var cameraEnabled: Bool { didSet { save(cameraEnabled, Keys.cameraEnabled); applySensorSettings() } }
    @Published var airpodsEnabled: Bool { didSet { save(airpodsEnabled, Keys.airpodsEnabled); applySensorSettings() } }
    @Published var showPreview: Bool { didSet { save(showPreview, Keys.showPreview) } }
    @Published var screenGlow: Bool { didSet { save(screenGlow, Keys.screenGlow) } }
    /// Minutes at the desk before a stand-up reminder. 0 turns reminders off.
    @Published var standReminderMinutes: Int {
        didSet {
            save(standReminderMinutes, Keys.standReminderMinutes)
            sitting.config.remindAfter = standReminderMinutes > 0 ? TimeInterval(standReminderMinutes * 60) : nil
        }
    }

    static let nudgeDelayChoices: [Double] = [5, 10, 20, 30, 60]
    static let standReminderChoices = [0, 30, 45, 60, 90]

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("Posture: launch at login failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Sensors

    let camera = CameraSensor()
    private let headphones = HeadphoneSensor()
    private let lidSensor = LidSensor()
    /// Eyes, blur, stretches, focus, locking and tension.
    private(set) lazy var companion = Companion(defaults: defaults) { [weak self] change in
        guard let self, !self.isDemo else { return }
        self.history.update(on: Date(), change)
    }

    // MARK: Private state

    private enum Keys {
        static let paused = "paused"
        static let mode = "deskMode"
        static let sensitivity = "sensitivity"
        static let nudgeDelay = "nudgeDelay"
        static let soundEnabled = "soundEnabled"
        static let soundName = "soundName"
        static let cameraEnabled = "cameraEnabled"
        static let airpodsEnabled = "airpodsEnabled"
        static let showPreview = "showPreview"
        static let screenGlow = "screenGlow"
        static let standReminderMinutes = "standReminderMinutes"
        static let baseline = "baseline"
        static let personalLimits = "personalLimits"
        static let calibratedAt = "calibratedAt"
        static let history = "statsHistory"
        static let cameraFieldOfView = "cameraFieldOfView"
        static let cameraFieldOfViewMoves = "cameraFieldOfViewMoves"
    }

    /// One smoothed measurement that goes stale when its sensor stops reporting it.
    private struct Channel {
        var smoother: Smoother
        var last: TimeInterval = -.infinity

        init(_ timeConstant: TimeInterval) {
            smoother = Smoother(timeConstant: timeConstant)
        }

        mutating func add(_ value: Double?, at now: TimeInterval, staleAfter: TimeInterval) {
            guard let value else { return }
            if now - last > staleAfter { smoother.reset() }
            smoother.add(value, at: now)
            last = now
        }

        func value(at now: TimeInterval, staleAfter: TimeInterval) -> Double? {
            now - last <= staleAfter ? smoother.value : nil
        }
    }

    private let defaults: UserDefaults
    private var monitor = PostureMonitor()
    private var tuner = BaselineTuner()
    private var worn = WornDetector()
    private var earbuds = EarbudTracker()
    private var poseLearner = PoseLearner()
    private var lid = LidCompensator()
    private var lidAngle: Double?
    private var hand = HandAtFace()
    /// Which of the baseline's poses the face currently matches.
    private var currentPose: Int?
    /// Which earbud is sending head motion.
    private var headSide: String?
    private var sitting = SittingTracker()
    private var history = StatsHistory()
    /// The baseline actually judged against: `baseline` plus the slow drift the tuner applies.
    private var liveBaseline: Baseline?
    private var timer: Timer?
    private var started = false
    private var isDemo = false
    private var screenAsleep = false
    private var screenDark = false
    private var screenLocked = false
    private var openPanels = 0

    private var faceY = Channel(0.8)
    private var faceHeight = Channel(0.8)
    private var shoulderWidth = Channel(1.2)
    private var neckRatio = Channel(1.2)
    private var headSizeRatio = Channel(1.2)
    private var shoulderTilt = Channel(1.2)
    private var faceYaw = Channel(0.5)
    private var faceRoll = Channel(0.8)
    private var headPitch = Channel(0.6)
    private var headRoll = Channel(0.6)
    private var headMotion = 0.0
    private var headYaw: Double?
    private var facePitch = Channel(0.5)
    private var sittingSeconds: TimeInterval = 0
    private var slouchConfirmed = false
    private var lastRawHead: TimeInterval = -.infinity

    private var lastTick: TimeInterval = 0
    private var lastStatsSave: TimeInterval = 0
    private var lastBaselineSave: TimeInterval = 0
    private var lastSensorRetry: TimeInterval = 0
    private var lastInsights: TimeInterval = -.infinity
    private var lastDiagnostics: TimeInterval = -.infinity
    private var lastJudged: Assessment?
    private var noticeUntil: TimeInterval = 0

    private var calibrationStart: TimeInterval = 0
    private var calibrationStep: CalibrationStep = .tall
    private var pendingBaseline: Baseline?
    private var cameraSamples: [CameraReading] = []
    private var headSamples: [HeadReading] = []

    private static let tickInterval: TimeInterval = 0.25
    private static let cameraStaleAfter: TimeInterval = 3
    private static let headStaleAfter: TimeInterval = 2
    /// Neck bent further than this from neutral counts as strain (the band RULA scores highest).
    static let neckStrainDegrees = 20.0
    private static let standUpSound = "Submarine"

    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    // MARK: Lifecycle

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Keys.sensitivity: Sensitivity.normal.rawValue,
            Keys.nudgeDelay: 10.0,
            Keys.soundEnabled: true,
            Keys.soundName: Nudger.defaultSound,
            Keys.cameraEnabled: true,
            Keys.airpodsEnabled: true,
            Keys.screenGlow: true,
            Keys.standReminderMinutes: 45,
        ])
        paused = defaults.bool(forKey: Keys.paused)
        let mode = DeskMode(rawValue: defaults.string(forKey: Keys.mode) ?? "") ?? .sitting
        self.mode = mode
        sensitivity = Sensitivity(rawValue: defaults.string(forKey: Keys.sensitivity) ?? "") ?? .normal
        nudgeDelay = defaults.double(forKey: Keys.nudgeDelay)
        soundEnabled = defaults.bool(forKey: Keys.soundEnabled)
        soundName = defaults.string(forKey: Keys.soundName) ?? Nudger.defaultSound
        cameraEnabled = defaults.bool(forKey: Keys.cameraEnabled)
        airpodsEnabled = defaults.bool(forKey: Keys.airpodsEnabled)
        showPreview = defaults.bool(forKey: Keys.showPreview)
        screenGlow = defaults.bool(forKey: Keys.screenGlow)
        standReminderMinutes = defaults.integer(forKey: Keys.standReminderMinutes)

        loadCalibration(for: mode)
        lid = LidCompensator(fieldOfView: defaults.object(forKey: Keys.cameraFieldOfView) as? Double,
                             learnedMoves: defaults.integer(forKey: Keys.cameraFieldOfViewMoves))
        if let data = defaults.data(forKey: Keys.history),
           let saved = try? JSONDecoder().decode(StatsHistory.self, from: data) {
            history = saved
        }
        today = history.stats(on: Date())
        monitor.config.nudgeDelay = nudgeDelay
        sitting.config.remindAfter = standReminderMinutes > 0 ? TimeInterval(standReminderMinutes * 60) : nil
        status = paused ? .paused : (baseline == nil ? .needsCalibration : .away)
    }

    /// Starts the sensors and the posture check. Called once at launch.
    func start() {
        guard !started else { return }
        started = true

        camera.onStateChange = { [weak self] state in self?.cameraState = state }
        camera.onReading = { [weak self] reading, zone in
            guard let self else { return }
            self.ingest(reading)
            self.hand.add(handSeen: zone != nil, at: self.uptime)
            self.companion.handSeen(zone)
        }
        camera.onEyes = { [weak self] openness, time in self?.companion.eyesSeen(openness: openness, at: time) }
        companion.watchEyes = { [weak self] on in self?.camera.watchEyes(on) }
        companion.start()
        headphones.onStateChange = { [weak self] state in self?.headphoneState = state }
        headphones.onReading = { [weak self] reading, side in self?.ingest(reading, side: side) }
        lidSensor.onAngle = { [weak self] angle in self?.lidAngle = angle }

        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setScreen(dark: true) }
        }
        workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setScreen(dark: false) }
        }
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setScreen(locked: true) }
        }
        distributed.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setScreen(locked: false) }
        }

        lastTick = uptime
        let timer = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        applySensorSettings()
    }

    /// Reads the baseline, limits and calibration date saved for a way of working.
    private func loadCalibration(for mode: DeskMode) {
        baseline = nil
        liveBaseline = nil
        personalLimits = nil
        if let data = defaults.data(forKey: Keys.baseline + mode.suffix),
           let saved = try? JSONDecoder().decode(Baseline.self, from: data), !saved.isEmpty {
            baseline = saved
            liveBaseline = saved
        }
        if let data = defaults.data(forKey: Keys.personalLimits + mode.suffix),
           let saved = try? JSONDecoder().decode(PersonalLimits.self, from: data), !saved.isEmpty {
            personalLimits = saved
        }
        knownScreens = baseline?.cameraPoses.count ?? 0
        calibratedAt = defaults.object(forKey: Keys.calibratedAt + mode.suffix) as? Date
    }

    /// Sitting down or standing up at the desk: swap to the other baseline.
    private func switchMode(from old: DeskMode) {
        guard !isDemo else { return }
        saveBaseline(for: old)
        calibration = .idle
        pendingBaseline = nil
        loadCalibration(for: mode)
        monitor.reset()
        tuner.noteCalibrated()
        earbuds = EarbudTracker()
        poseLearner.reset()
        lid.reset()
        currentPose = nil
        neckFlexion = nil
        lastInsights = -.infinity
        show(status: paused ? .paused : (baseline == nil ? .needsCalibration : .away), issues: [], assessment: nil)
    }

    func shutdown() {
        companion.shutdown()
        saveStats()
        saveBaseline()
        camera.stop()
        headphones.stop()
    }

    /// The live numbers are only refreshed while a panel is on screen.
    func panelOpened() {
        openPanels += 1
        lastInsights = -.infinity
    }

    func panelClosed() { openPanels = max(0, openPanels - 1) }

    // MARK: Sensors

    /// A locked screen that wakes up is still locked: only both together mean someone is back.
    private func setScreen(dark: Bool? = nil, locked: Bool? = nil) {
        if let dark { screenDark = dark }
        if let locked { screenLocked = locked }
        let asleep = screenDark || screenLocked
        guard screenAsleep != asleep else { return }
        screenAsleep = asleep
        if asleep { companion.stopEverything() } else { companion.cameBack() }
        applySensorSettings()
    }

    /// Turns each sensor on or off to match the settings. The camera is off whenever
    /// tracking is paused or the screen is locked or asleep.
    private func applySensorSettings() {
        guard started else { return }

        let wantCamera = cameraEnabled && !paused && !screenAsleep
        if wantCamera {
            if camera.state != .running, camera.state != .starting { camera.start() }
            lidSensor.start()
        } else if camera.state != .off {
            camera.stop()
        }
        if !wantCamera {
            lidSensor.stop()
            lidAngle = nil
        }

        let wantHeadphones = airpodsEnabled && !paused
        if wantHeadphones {
            if headphones.state == .off || headphones.state == .denied { headphones.start() }
        } else if headphones.state != .off {
            headphones.stop()
        }
    }

    private func ingest(_ reading: CameraReading) {
        let now = uptime
        let stale = Self.cameraStaleAfter
        faceY.add(reading.faceCenterY, at: now, staleAfter: stale)
        faceHeight.add(reading.faceHeight, at: now, staleAfter: stale)
        shoulderWidth.add(reading.shoulderWidth, at: now, staleAfter: stale)
        neckRatio.add(reading.neckRatio, at: now, staleAfter: stale)
        headSizeRatio.add(reading.headSizeRatio, at: now, staleAfter: stale)
        shoulderTilt.add(reading.shoulderTiltDegrees, at: now, staleAfter: stale)
        faceYaw.add(reading.yawDegrees, at: now, staleAfter: stale)
        faceRoll.add(reading.rollDegrees, at: now, staleAfter: stale)
        facePitch.add(reading.pitchDegrees, at: now, staleAfter: stale)
    }

    /// Forget the smoothed camera numbers: they mix pictures from before and after the lid moved.
    private func restartCameraChannels() {
        faceY = Channel(0.8)
        faceHeight = Channel(0.8)
        shoulderWidth = Channel(1.2)
        neckRatio = Channel(1.2)
        headSizeRatio = Channel(1.2)
        shoulderTilt = Channel(1.2)
        faceYaw = Channel(0.5)
        faceRoll = Channel(0.8)
    }

    /// Runs for every AirPods sample (about 25 a second), unsmoothed, so stillness can be seen.
    private func ingest(_ reading: HeadReading, side: String?) {
        let now = uptime
        lastRawHead = now
        if side != headSide {
            // The other earbud took over. It sits at a different angle: start its numbers afresh.
            if headSide != nil {
                headPitch = Channel(0.6)
                headRoll = Channel(0.6)
                worn.reset()
            }
            headSide = side
        }
        // Earbuds lying on the desk keep sending data. Only a head counts.
        let zero = earbuds.isSettling || earbuds.side != side ? nil : liveBaseline?.head
        guard worn.add(pitch: reading.pitchDegrees, roll: reading.rollDegrees, at: now, baseline: zero) else {
            return
        }
        headPitch.add(reading.pitchDegrees, at: now, staleAfter: Self.headStaleAfter)
        headRoll.add(reading.rollDegrees, at: now, staleAfter: Self.headStaleAfter)
        headMotion = reading.motion
        headYaw = reading.yawDegrees
    }

    private func currentCamera(at now: TimeInterval) -> CameraReading? {
        let stale = Self.cameraStaleAfter
        guard cameraEnabled, let y = faceY.value(at: now, staleAfter: stale),
              let height = faceHeight.value(at: now, staleAfter: stale) else { return nil }
        var reading = CameraReading(
            faceCenterY: y,
            faceHeight: height,
            shoulderWidth: shoulderWidth.value(at: now, staleAfter: stale),
            neckRatio: neckRatio.value(at: now, staleAfter: stale),
            headSizeRatio: headSizeRatio.value(at: now, staleAfter: stale),
            shoulderTiltDegrees: shoulderTilt.value(at: now, staleAfter: stale),
            yawDegrees: faceYaw.value(at: now, staleAfter: stale),
            rollDegrees: faceRoll.value(at: now, staleAfter: stale)
        )
        reading.pitchDegrees = facePitch.value(at: now, staleAfter: stale)
        return reading
    }

    private func currentHead(at now: TimeInterval) -> HeadReading? {
        let stale = Self.headStaleAfter
        guard airpodsEnabled, worn.isWorn, let pitch = headPitch.value(at: now, staleAfter: stale),
              let roll = headRoll.value(at: now, staleAfter: stale) else { return nil }
        return HeadReading(pitchDegrees: pitch, rollDegrees: roll, motion: headMotion, yawDegrees: headYaw)
    }

    // MARK: Posture check

    private func tick() {
        let now = uptime
        let elapsed = min(max(now - lastTick, 0), 2)
        lastTick = now
        slouchConfirmed = false
        judge(now: now, elapsed: elapsed)

        guard !paused, !screenAsleep, !isCalibrating else { return }
        let cameraReading = currentCamera(at: now)
        let headReading = currentHead(at: now)
        let cameraWorks = cameraEnabled && cameraState == .running
        companion.update(.init(
            status: status,
            assessment: lastJudged,
            facingScreen: cameraWorks ? cameraReading != nil && lastJudged?.lookingAway != true : headReading != nil && !isWalking,
            present: (cameraReading != nil || headReading != nil) && !isWalking,
            cameraRunning: cameraWorks,
            camera: cameraReading,
            cameraBaseline: liveBaseline?.view(pose: currentPose).camera,
            head: headReading,
            sittingSeconds: sittingSeconds,
            slouchConfirmed: slouchConfirmed,
            elapsed: elapsed
        ))
    }

    /// Looks at the sensors, keeps the baseline current and decides whether this is a slouch.
    private func judge(now: TimeInterval, elapsed: TimeInterval) {

        // A camera that was unplugged, or access granted later in System Settings.
        if now - lastSensorRetry > 15 {
            lastSensorRetry = now
            if camera.state == .unavailable || camera.state == .denied { applySensorSettings() }
            if headphones.state == .denied { applySensorSettings() }
        }
        if notice != nil, now >= noticeUntil { notice = nil }

        var cameraReading = currentCamera(at: now)
        let headReading = currentHead(at: now)
        let present = cameraReading != nil || headReading != nil
        // Shaking with nobody at the camera is a walk. With a face in view it is just a nod to the music.
        let walking = cameraReading == nil && (headReading?.motion ?? 0) > SittingTracker.walkingMotion
        if !present || walking { lastJudged = nil }
        setIfChanged(\.hasFace, cameraReading != nil)
        setIfChanged(\.hasHead, headReading != nil)
        setIfChanged(\.airpodsOffHead, airpodsEnabled && !worn.isWorn && now - lastRawHead <= Self.headStaleAfter)
        setIfChanged(\.isWalking, walking)

        if now - lastDiagnostics > 2, defaults.bool(forKey: "diagnostics") {
            lastDiagnostics = now
            writeDiagnostics(camera: cameraReading, head: headReading, walking: walking, now: now)
        }

        if case .collecting = calibration {
            stepCalibration(now: now, camera: cameraReading, head: headReading)
            return
        }

        // Standing at the desk is a break from sitting: the clock stops and no reminder comes.
        trackSitting(present: present && !paused && mode == .sitting, walking: walking, elapsed: elapsed)

        if paused {
            show(status: .paused, issues: [], assessment: nil)
            return
        }

        guard var baseline = liveBaseline else {
            show(status: .needsCalibration, issues: [], assessment: nil)
            return
        }

        let thresholds = thresholds
        var changed: String?

        // Each earbud has its own zero.
        if earbuds.update(side: headSide, head: headReading, baseline: &baseline, dt: elapsed), !earbuds.isSettling {
            changed = ""
        }

        /// Whether the AirPods say the head is level. Nil when they cannot tell.
        let headIsLevel = PostureEvaluator.assess(
            camera: nil, head: tuner.headNeedsSync || earbuds.isSettling ? nil : headReading,
            baseline: baseline.view(pose: nil), thresholds: thresholds
        ).map { $0.worstRatio < 0.5 }

        // Tilting the screen moves the camera, not the person: move the baseline along.
        let thinking = companion.stretch.isRunning || (cameraReading != nil && hand.isActive(at: now))
        switch lid.update(lid: camera.isInLid ? lidAngle : nil, camera: thinking ? nil : cameraReading, pose: currentPose,
                          vouched: headIsLevel, baseline: &baseline, dt: elapsed) {
        case .moved?:
            restartCameraChannels()
            cameraReading = nil
            tuner.noteViewChanged()
            poseLearner.reset()
            changed = "Screen tilted. Baseline adjusted to match."
        case .refined?:
            save(lid.fieldOfView, Keys.cameraFieldOfView)
            save(lid.learnedMoves, Keys.cameraFieldOfViewMoves)
            changed = changed ?? ""
        case nil:
            break
        }

        // Chin on a hand: the face box and head tilt are off whatever the posture. Judge nothing,
        // learn nothing and count nothing until the hand is gone.
        if thinking {
            liveBaseline = baseline
            if let changed {
                self.baseline = baseline
                saveBaseline()
                if !changed.isEmpty { show(notice: changed, now: now) }
            }
            monitor.reset()
            tuner.noteViewChanged()
            poseLearner.reset()
            lastJudged = nil
            if openPanels > 0 { setIfChanged(\.neckFlexion, nil) }
            show(status: .thinking, issues: [], assessment: nil)
            return
        }

        // Which screen the face is turned to. Each one has its own camera reference.
        let hasPoses = !baseline.cameraPoses.isEmpty
        var pose = currentPose
        if let cameraReading {
            pose = baseline.poseIndex(forYaw: cameraReading.yawDegrees, current: currentPose)
            if pose != currentPose {
                currentPose = pose
                tuner.noteViewChanged()
            }
        }
        /// The face is turned somewhere the camera has no reference for.
        let unmatched = cameraReading != nil && hasPoses && (pose == nil || lid.isMoving)

        // Keep the baseline current: re-zero the AirPods, learn missing signals, follow small offsets.
        var view = baseline.view(pose: pose)
        let events = tuner.update(camera: unmatched ? nil : cameraReading, head: walking ? nil : headReading,
                                  baseline: &view, thresholds: thresholds,
                                  tunesHead: pose == 0 || !hasPoses, dt: elapsed)
        baseline.head = view.head
        if cameraReading != nil, !unmatched, var used = view.camera {
            used.usedSeconds = (used.usedSeconds ?? 0) + elapsed
            currentPose = baseline.store(pose: used, at: pose)
            pose = currentPose
        }
        if let event = events.first { changed = Self.message(for: event) }

        let judgedHead = tuner.headNeedsSync || earbuds.isSettling ? nil : headReading

        // A screen the camera has not seen them at: learn it while the AirPods say the head is level.
        if unmatched, !lid.isMoving {
            if let learned = poseLearner.update(camera: cameraReading, vouched: headIsLevel, dt: elapsed) {
                currentPose = baseline.store(pose: learned, at: nil)
                pose = currentPose
                tuner.noteViewChanged()
                changed = "Learned how you sit facing this screen."
            }
        } else {
            poseLearner.reset()
        }

        liveBaseline = baseline
        setIfChanged(\.knownScreens, baseline.cameraPoses.count)
        if let changed {
            self.baseline = baseline
            saveBaseline()
            if !changed.isEmpty { show(notice: changed, now: now) }
        } else if now - lastBaselineSave > 60 {
            saveBaseline()
        }

        var assessment = walking ? nil : PostureEvaluator.assess(
            camera: unmatched ? nil : cameraReading, head: judgedHead,
            baseline: baseline.view(pose: pose), thresholds: thresholds)
        if unmatched, !walking {
            // Someone is here, facing somewhere the camera cannot judge.
            var facingElsewhere = assessment ?? Assessment(ratios: [:])
            facingElsewhere.lookingAway = true
            assessment = facingElsewhere
        }
        let output = monitor.update(assessment: assessment, now: now)
        lastJudged = assessment

        // Neck bend in degrees from looking straight ahead, when calibration measured that.
        let flexion: Double? = if let working = baseline.workingFlexion, let delta = assessment?.headPitchDelta {
            working - delta
        } else {
            nil
        }
        if openPanels > 0 { setIfChanged(\.neckFlexion, flexion.map { $0.rounded() }) }

        // Someone is here, but only on a sensor the baseline does not cover yet.
        if assessment == nil, present, !walking {
            show(status: .needsCalibration, issues: [], assessment: nil)
            return
        }

        slouchConfirmed = output.status == .slouching
        // Deep work and calls are left in peace.
        let shouldNudge = output.shouldNudge && !companion.holdsNudges
        if shouldNudge {
            if soundEnabled { Nudger.play(soundName) }
            if screenGlow { NudgeOverlay.shared.flash(.posture) }
        }
        let date = Date()
        history.update(on: date) { day in
            day.add(seconds: elapsed, status: output.status, bucket: DayStats.bucketIndex(for: date),
                    issue: output.issues.first)
            if shouldNudge { day.nudges += 1 }
            if let flexion, flexion > Self.neckStrainDegrees { day.neckStrainSeconds += elapsed }
        }
        if now - lastStatsSave > 30 { saveStats() }

        let status: Status = switch output.status {
        case .away: .away
        case .good: .good
        case .slipping: .slipping
        case .slouching: .slouching
        }
        show(status: status, issues: output.issues, assessment: assessment)
    }

    /// Counts the time at the desk, reminds to stand up, and records breaks.
    private func trackSitting(present: Bool, walking: Bool, elapsed: TimeInterval) {
        let output = sitting.update(present: present, walking: walking, dt: elapsed)
        sittingSeconds = output.sittingSeconds
        setIfChanged(\.sittingMinutes, Int(output.sittingSeconds / 60))
        setIfChanged(\.sittingOverdue, output.isOverdue)

        if output.shouldRemind, !companion.holdsNudges {
            if soundEnabled { Nudger.play(Self.standUpSound, volume: 0.5) }
            if screenGlow { NudgeOverlay.shared.flash(.standUp) }
            _ = companion.offerStretch(minutes: Int(output.sittingSeconds / 60))
            show(notice: "\(Int(output.sittingSeconds / 60)) minutes at your desk. Time to stand up and move.", now: uptime)
        }
        if output.sittingSeconds > 0 || output.endedSit != nil {
            history.update(on: Date()) { day in
                day.longestSitSeconds = max(day.longestSitSeconds, output.sittingSeconds, output.endedSit ?? 0)
                // Getting up after a couple of minutes is not a break from anything.
                if let ended = output.endedSit, ended >= 5 * 60 { day.breaks += 1 }
            }
        }
    }

    private static func message(for event: BaselineTuner.Event) -> String {
        switch event {
        case .headSynced: "AirPods re-synced to how you're sitting."
        case .cameraLearned: "Camera added to your baseline."
        case .bodyLearned: "Now measuring your head against your shoulders."
        case .setupMoved: "Your screen seems to have moved. Baseline updated."
        }
    }

    private func show(notice text: String, now: TimeInterval) {
        notice = text
        noticeUntil = now + 10
    }

    private func show(status: Status, issues: [PostureIssue], assessment: Assessment?) {
        setIfChanged(\.status, status)
        setIfChanged(\.issues, issues)
        if openPanels > 0 {
            setIfChanged(\.assessment, assessment)
            setIfChanged(\.today, history.stats(on: Date()))
            if uptime - lastInsights > 60 {
                lastInsights = uptime
                var found = Insights.generate(history: history, now: Date())
                // Calibrated looking well down at the screen: no nudge fixes that, a higher screen does.
                if let working = liveBaseline?.workingFlexion, working >= 12 {
                    found.insert(Insight(
                        kind: .screenHeight,
                        text: "Even sitting tall you look down \(Int(working.rounded()))° at your screen. Raising it would help most"
                    ), at: 0)
                }
                setIfChanged(\.insights, found)
            }
        }
    }

    private func setIfChanged<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<AppModel, Value>, _ value: Value) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }

    // MARK: Calibration

    var isCalibrating: Bool {
        if case .collecting = calibration { return true }
        return false
    }

    /// The limits in force: the person's own where calibration measured them, scaled by sensitivity.
    private var thresholds: Thresholds { Thresholds(sensitivity: sensitivity, personal: personalLimits) }

    /// Records three poses, a few seconds each: sitting tall, looking straight ahead, and the
    /// person's usual slouch. The first is the baseline, the second the zero for neck bend in
    /// degrees, the third sets the limits.
    func calibrate() {
        guard !isCalibrating else { return }
        if paused { paused = false }
        pendingBaseline = nil
        beginCalibrationStep(.tall)
    }

    private func beginCalibrationStep(_ step: CalibrationStep) {
        cameraSamples = []
        headSamples = []
        calibrationStep = step
        calibrationStart = uptime
        calibration = .collecting(step: step, progress: 0)
        // The person may not be looking at the panel during the later steps.
        if step != .tall, soundEnabled { Nudger.play("Pop", volume: 0.5) }
    }

    private func stepCalibration(now: TimeInterval, camera: CameraReading?, head: HeadReading?) {
        let step = calibrationStep
        // Later steps allow time to get into the pose.
        let leadIn: TimeInterval = step == .tall ? 1.5 : 2.5
        let duration: TimeInterval = step == .tall ? 4 : 5
        let elapsed = now - calibrationStart
        if elapsed >= leadIn {
            if let camera { cameraSamples.append(camera) }
            if let head { headSamples.append(head) }
        }
        guard elapsed >= duration else {
            calibration = .collecting(step: step, progress: elapsed / duration)
            return
        }

        let seenCamera = Self.average(cameraSamples)
        let seenHead: HeadReading? = headSamples.count >= 4 ? HeadReading(
            pitchDegrees: Self.mean(headSamples.map(\.pitchDegrees)),
            rollDegrees: Self.mean(headSamples.map(\.rollDegrees))) : nil

        switch step {
        case .tall:
            var new = Baseline()
            new.camera = seenCamera.map { .init($0) }
            new.head = seenHead.map { .init(pitchDegrees: $0.pitchDegrees, rollDegrees: $0.rollDegrees) }
            guard !new.isEmpty else {
                cameraSamples = []
                headSamples = []
                calibration = .failed("Couldn't see you. Check the camera can see your face, or put your AirPods in, then try again.")
                return
            }
            if let side = headSide, let zero = new.head { new.headsBySide = [side: zero] }
            if self.camera.isInLid { new.lidDegrees = lidAngle }
            pendingBaseline = new
            // Neck bend needs the AirPods. Without them go straight to the slouch.
            beginCalibrationStep(new.head != nil ? .neutral : .slouch)

        case .neutral:
            if let seenHead, let working = pendingBaseline?.head {
                // Looking ahead reads higher than looking at the screen: the difference is the bend.
                pendingBaseline?.workingFlexion = min(max(seenHead.pitchDegrees - working.pitchDegrees, -10), 45)
            }
            beginCalibrationStep(.slouch)

        case .slouch:
            guard let new = pendingBaseline else {
                calibration = .idle
                return
            }
            let limits = PersonalLimits.derive(tall: new, slouchCamera: seenCamera, slouchHead: seenHead)
            finishCalibration(new, limits: limits.isEmpty ? nil : limits)
        }
    }

    private func finishCalibration(_ new: Baseline, limits: PersonalLimits?) {
        cameraSamples = []
        headSamples = []
        pendingBaseline = nil
        baseline = new
        liveBaseline = new
        knownScreens = new.cameraPoses.count
        personalLimits = limits
        calibratedAt = Date()
        saveBaseline()
        if !isDemo {
            defaults.set(calibratedAt, forKey: Keys.calibratedAt + mode.suffix)
            if let limits, let data = try? JSONEncoder().encode(limits) {
                defaults.set(data, forKey: Keys.personalLimits + mode.suffix)
            } else {
                defaults.removeObject(forKey: Keys.personalLimits + mode.suffix)
            }
        }
        monitor.reset()
        tuner.noteCalibrated()
        earbuds.noteCalibrated(side: headSide)
        poseLearner.reset()
        lid.reset()
        currentPose = new.camera == nil ? nil : 0
        lastInsights = -.infinity
        calibration = .idle
        if soundEnabled { Nudger.play("Glass", volume: 0.5) }
        show(notice: limits == nil
            ? "Baseline set. Couldn't see a clear slouch, so the standard limits stay."
            : "Baseline set, with limits from your own slouch.", now: uptime)
    }

    /// The mean reading. An optional signal counts when it was there for at least half the samples.
    private static func average(_ samples: [CameraReading]) -> CameraReading? {
        guard samples.count >= 4 else { return nil }
        func mean(_ value: (CameraReading) -> Double?) -> Double? {
            let values = samples.compactMap(value)
            return values.count * 2 >= samples.count ? Self.mean(values) : nil
        }
        return CameraReading(
            faceCenterY: Self.mean(samples.map(\.faceCenterY)),
            faceHeight: Self.mean(samples.map(\.faceHeight)),
            shoulderWidth: mean(\.shoulderWidth),
            neckRatio: mean(\.neckRatio),
            headSizeRatio: mean(\.headSizeRatio),
            shoulderTiltDegrees: mean(\.shoulderTiltDegrees),
            yawDegrees: mean(\.yawDegrees),
            rollDegrees: mean(\.rollDegrees)
        )
    }

    private static func mean(_ values: [Double]) -> Double {
        values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
    }

    // MARK: Saving

    private func save(_ value: Any, _ key: String) {
        guard !isDemo else { return }
        defaults.set(value, forKey: key)
    }

    /// The last `count` days, oldest first, ending today.
    func recentDays(_ count: Int) -> [(date: Date, stats: DayStats)] {
        let calendar = Calendar.current
        let today = Date()
        return (0..<count).reversed().compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return (date, history.stats(on: date))
        }
    }

    private func saveStats() {
        guard !isDemo else { return }
        lastStatsSave = uptime
        if let data = try? JSONEncoder().encode(history) { defaults.set(data, forKey: Keys.history) }
    }

    /// With `defaults write dev.andrea.Posture diagnostics -bool YES`, writes what the sensors and
    /// the posture check currently see to ~/Library/Caches/dev.andrea.Posture/diagnostics.json.
    /// Numbers only: no images.
    private func writeDiagnostics(camera: CameraReading?, head: HeadReading?, walking: Bool, now: TimeInterval) {
        func round3(_ value: Double?) -> Any { value.map { ($0 * 1000).rounded() / 1000 } ?? NSNull() }
        var dump: [String: Any] = [
            "time": Date().formatted(date: .omitted, time: .standard),
            "status": String(describing: status),
            "cameraState": String(describing: cameraState),
            "headphoneState": String(describing: headphoneState),
            "airpodsWorn": worn.isWorn,
            "airpodsSendingSecondsAgo": round3(lastRawHead.isFinite ? now - lastRawHead : nil),
            "headNeedsSync": tuner.headNeedsSync,
            "earbud": headSide ?? NSNull(),
            "earbudSettling": earbuds.isSettling,
            "earbudZeros": (liveBaseline?.headsBySide ?? [:]).keys.sorted(),
            "screen": currentPose ?? NSNull(),
            "screensKnown": liveBaseline?.cameraPoses.count ?? 0,
            "screenYaws": (liveBaseline?.cameraPoses ?? []).map { round3($0.yawDegrees) },
            "workingFlexion": round3(liveBaseline?.workingFlexion),
            "neckFlexion": round3(liveBaseline?.workingFlexion.flatMap { working in lastJudged?.headPitchDelta.map { working - $0 } }),
            "personalLimits": personalLimits.map { [
                "headPitchDown": round3($0.headPitchDown), "drop": round3($0.drop), "neckDrop": round3($0.neckDrop),
                "headForward": round3($0.headForward), "leanIn": round3($0.leanIn),
            ] as [String: Any] } ?? NSNull(),
            "walking": walking,
            "handAtFace": hand.isActive(at: now),
            "lid": round3(lidAngle),
            "lidBaseline": round3(liveBaseline?.lidDegrees),
            "lidMoving": lid.isMoving,
            "cameraFieldOfView": round3(lid.fieldOfView),
            "cameraFieldOfViewMoves": lid.learnedMoves,
            "sittingMinutes": sittingMinutes,
            "mode": mode.rawValue,
        ]
        dump.merge(companion.diagnostics) { $1 }
        if let camera {
            dump["camera"] = [
                "faceCenterY": round3(camera.faceCenterY), "faceHeight": round3(camera.faceHeight),
                "shoulderWidth": round3(camera.shoulderWidth), "neckRatio": round3(camera.neckRatio),
                "headSizeRatio": round3(camera.headSizeRatio), "shoulderTilt": round3(camera.shoulderTiltDegrees),
                "yaw": round3(camera.yawDegrees), "roll": round3(camera.rollDegrees),
            ]
        }
        if let head {
            dump["head"] = ["pitch": round3(head.pitchDegrees), "roll": round3(head.rollDegrees), "motion": round3(head.motion)]
        }
        if let base = liveBaseline?.view(pose: currentPose ?? 0) {
            var fields: [String: Any] = [:]
            if let c = base.camera {
                fields["camera"] = [
                    "faceCenterY": round3(c.faceCenterY), "faceHeight": round3(c.faceHeight),
                    "shoulderWidth": round3(c.shoulderWidth), "neckRatio": round3(c.neckRatio),
                    "headSizeRatio": round3(c.headSizeRatio), "shoulderTilt": round3(c.shoulderTiltDegrees),
                    "yaw": round3(c.yawDegrees), "roll": round3(c.rollDegrees),
                ]
            }
            if let h = base.head { fields["head"] = ["pitch": round3(h.pitchDegrees), "roll": round3(h.rollDegrees)] }
            dump["baseline"] = fields
        }
        if let judged = lastJudged {
            dump["ratios"] = Dictionary(uniqueKeysWithValues: judged.ratios.map { ($0.key.rawValue, round3($0.value)) })
            dump["anchorRatio"] = round3(judged.anchorRatio)
            dump["lookingAway"] = judged.lookingAway
        }
        guard let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("dev.andrea.Posture", isDirectory: true),
            let data = try? JSONSerialization.data(withJSONObject: dump, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: folder.appendingPathComponent("diagnostics.json"), options: .atomic)
        companion.tracesEyes = true
        if let trace = try? JSONSerialization.data(withJSONObject: companion.eyeTrace) {
            try? trace.write(to: folder.appendingPathComponent("eyes.json"), options: .atomic)
        }
    }

    private func saveBaseline() { saveBaseline(for: mode) }

    private func saveBaseline(for mode: DeskMode) {
        guard !isDemo, let liveBaseline else { return }
        lastBaselineSave = uptime
        if let data = try? JSONEncoder().encode(liveBaseline) { defaults.set(data, forKey: Keys.baseline + mode.suffix) }
    }
}

#if DEBUG
extension AppModel {
    /// Fills the model with made-up readings so the panel can be rendered without sensors.
    func loadDemoState(_ name: String) {
        isDemo = true
        companion.loadDemo()
        showPreview = false
        cameraState = .running
        headphoneState = .connected
        hasFace = true
        hasHead = true
        paused = false
        let demoCamera = CameraReading(faceCenterY: 0.6, faceHeight: 0.3, shoulderWidth: 0.55, neckRatio: 0.55,
                                       headSizeRatio: 0.545, shoulderTiltDegrees: 0, yawDegrees: 0, rollDegrees: 0)
        var demoBaseline = Baseline(camera: .init(demoCamera), head: .init(pitchDegrees: 0, rollDegrees: 0))
        demoBaseline.workingFlexion = 9
        baseline = demoBaseline
        knownScreens = 2
        calibratedAt = Date().addingTimeInterval(-3 * 3600)
        calibration = .idle
        sittingMinutes = 32
        sittingOverdue = false
        insights = [
            Insight(kind: .trend(up: true), text: "86% upright this week, up 6 points on last week"),
            Insight(kind: .worstHour, text: "You slump most around 15:00 (64% upright)"),
            Insight(kind: .topIssue, text: "Most common this week: head tilted down (41m)"),
        ]

        // A believable week, then a working day up to now.
        history = StatsHistory()
        let calendar = Calendar.current
        let now = Date()
        for (offset, quality) in [(6, 0.71), (5, 0.64), (4, 0.82), (3, 0.0), (2, 0.77), (1, 0.88)] {
            guard quality > 0, let date = calendar.date(byAdding: .day, value: -offset, to: now) else { continue }
            history.update(on: date) { day in
                day.uprightSeconds = 5 * 3600 * quality
                day.slouchSeconds = 5 * 3600 * (1 - quality)
            }
        }
        let current = DayStats.bucketIndex(for: now)
        history.update(on: now) { day in
            for bucket in max(0, current - 27)...current {
                let wave = 0.5 + 0.5 * sin(Double(bucket) * 0.9)
                let quality = [0.97, 0.91, 0.86, 0.94, 0.72, 0.9, 0.98, 0.83, 0.52, 0.88, 0.95][bucket % 11]
                let tracked = bucket % 13 == 5 ? 0 : 900 * (0.55 + 0.45 * wave)
                day.add(seconds: tracked * quality, status: .good, bucket: bucket)
                day.add(seconds: tracked * (1 - quality), status: .slouching, bucket: bucket)
            }
            day.nudges = 7
            day.breaks = 4
            day.eyeBreaks = 9
            day.stretches = 2
            day.focusSeconds = 5100
        }
        today = history.stats(on: now)

        var reading = (camera: demoCamera, head: HeadReading(pitchDegrees: -3, rollDegrees: 1))
        var name = name
        mode = .sitting
        if name.hasPrefix("standing-"), name != "standing-setup" {
            mode = .standing
            sittingMinutes = 0
            name.removeFirst("standing-".count)
        }
        let standing = mode == .standing
        switch name {
        case "slouch":
            reading.camera.neckRatio = 0.55 * 0.83
            reading.camera.headSizeRatio = 0.545 * 1.07
            reading.camera.shoulderWidth = 0.55 * 1.13
            reading.camera.shoulderTiltDegrees = 2
            reading.head = HeadReading(pitchDegrees: -21, rollDegrees: 3)
            status = .slouching
            sittingMinutes = standing ? 0 : 52
            sittingOverdue = !standing
        case "slipping":
            reading.camera.neckRatio = 0.55 * 0.93
            reading.camera.headSizeRatio = 0.545 * 1.14
            reading.camera.shoulderWidth = 0.55 * 1.08
            reading.head = HeadReading(pitchDegrees: -9, rollDegrees: 2)
            status = .slipping
        case "notice":
            notice = "AirPods re-synced to how you're sitting."
            status = .good
        case "setup":
            baseline = nil
            calibratedAt = nil
            assessment = nil
            issues = []
            status = .needsCalibration
            history = StatsHistory()
            today = DayStats()
            insights = []
            sittingMinutes = 0
            return
        case "away":
            hasFace = false
            hasHead = false
            airpodsOffHead = true
            assessment = nil
            issues = []
            status = .away
            sittingMinutes = 0
            return
        case "focus":
            companion.loadDemoFocus()
            status = .good
        case "thinking":
            assessment = nil
            neckFlexion = nil
            issues = []
            status = .thinking
            return
        case "paused":
            cameraState = .off
            headphoneState = .off
            hasFace = false
            hasHead = false
            paused = true
            assessment = nil
            issues = []
            status = .paused
            return
        case "standing-setup":
            mode = .standing
            baseline = nil
            calibratedAt = nil
            assessment = nil
            issues = []
            status = .needsCalibration
            sittingMinutes = 0
            return
        case "calibrating", "calibrating-neutral", "calibrating-slouch":
            cameraState = .off
            assessment = nil
            issues = []
            status = .good
            calibration = .collecting(step: name == "calibrating-slouch" ? .slouch : (name == "calibrating-neutral" ? .neutral : .tall), progress: 0.45)
            return
        default:
            reading.camera.neckRatio = 0.55 * 0.985
            reading.camera.headSizeRatio = 0.545 * 1.02
            reading.camera.shoulderTiltDegrees = 1
            status = .good
        }
        assessment = PostureEvaluator.assess(camera: reading.camera, head: reading.head, baseline: demoBaseline,
                                             thresholds: Thresholds(sensitivity: sensitivity))
        neckFlexion = assessment?.headPitchDelta.map { (9 - $0).rounded() }
        issues = status == .good ? [] : (assessment?.issues(above: 0.85) ?? [])
    }
}
#endif
