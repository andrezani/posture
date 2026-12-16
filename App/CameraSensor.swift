import AVFoundation
import PostureCore
import SwiftUI
import Vision

/// Watches the Mac camera and reports where the face and shoulders are.
/// Frames are analysed in memory and dropped; nothing is stored.
final class CameraSensor: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    enum State: Equatable {
        case off, starting, running, denied, unavailable
    }

    let session = AVCaptureSession()

    /// Both callbacks run on the main queue.
    /// The second value says where on the face a hand is, nil without one.
    var onReading: ((CameraReading, TensionKind?) -> Void)?
    /// How open the eyes are and when, about 15 times a second while they can be seen.
    var onEyes: ((Double, TimeInterval) -> Void)?
    var onStateChange: ((State) -> Void)?

    /// Main queue only.
    private(set) var state: State = .off
    /// The camera in use is the one in the Mac's lid, so it moves when the screen is tilted. Main queue only.
    private(set) var isInLid = false
    private var wantsRunning = false

    private let sessionQueue = DispatchQueue(label: "dev.andrea.Posture.camera.session")
    private let videoQueue = DispatchQueue(label: "dev.andrea.Posture.camera.frames", qos: .utility)

    // Video queue only.
    private var lastProcessed: CFTimeInterval = 0
    private let faceRequest = VNDetectFaceRectanglesRequest()
    private let bodyRequest = VNDetectHumanBodyPoseRequest()
    private let handRequest: VNDetectHumanHandPoseRequest = {
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 2
        return request
    }()

    /// Seconds between analysed frames. Posture changes slowly; this keeps CPU low.
    private let analysisInterval: CFTimeInterval = 0.3

    // Blinks last a tenth of a second or so, hence the faster pace. Only the area of the last
    // face found is looked at, which keeps it cheap.
    private let eyeInterval: CFTimeInterval = 0.062
    private var eyesWanted = true
    private let eyeRequest = VNDetectFaceLandmarksRequest()
    private var lastEyes: CFTimeInterval = 0
    private var lastFace: (observation: VNFaceObservation, at: CFTimeInterval)?
    /// Turned further than this, one eye is hidden and the other foreshortened.
    private static let eyeMaxYaw = 35.0

    override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sessionFailed), name: AVCaptureSession.runtimeErrorNotification, object: session)
        center.addObserver(self, selector: #selector(sessionFailed), name: AVCaptureDevice.wasDisconnectedNotification, object: nil)
    }

    // MARK: Start and stop (main queue)

    func start() {
        wantsRunning = true
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            startSession()
        case .notDetermined:
            setState(.starting)
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self, self.wantsRunning else { return }
                    if granted { self.startSession() } else { self.setState(.denied) }
                }
            }
        default:
            setState(.denied)
        }
    }

    func stop() {
        wantsRunning = false
        sessionQueue.async { [session] in
            if session.isRunning { session.stopRunning() }
        }
        setState(.off)
    }

    /// Following the eyes is the costliest part, so it only runs when someone wants the result.
    func watchEyes(_ on: Bool) {
        videoQueue.async { self.eyesWanted = on }
    }

    private func startSession() {
        setState(.starting)
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let ok = self.configure()
            if ok, !self.session.isRunning { self.session.startRunning() }
            let running = ok && self.session.isRunning
            DispatchQueue.main.async {
                guard self.wantsRunning else {
                    // Stopped while we were starting.
                    self.sessionQueue.async { if self.session.isRunning { self.session.stopRunning() } }
                    return
                }
                self.setState(running ? .running : .unavailable)
            }
        }
    }

    private func setState(_ new: State) {
        guard state != new else { return }
        state = new
        onStateChange?(new)
    }

    @objc private func sessionFailed(_ note: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.wantsRunning else { return }
            self.sessionQueue.async { [session = self.session] in
                let alive = session.isRunning
                DispatchQueue.main.async {
                    if !alive, self.wantsRunning { self.setState(.unavailable) }
                }
            }
        }
    }

    // MARK: Session setup (session queue)

    private func configure() -> Bool {
        guard let device = Self.pickCamera(), let input = try? AVCaptureDeviceInput(device: device) else {
            return false
        }
        let inLid = device.deviceType == .builtInWideAngleCamera
        DispatchQueue.main.async { self.isInLid = inLid }
        // Center Stage pans and zooms to follow the face, which would hide every slouch. Off for this app only.
        AVCaptureDevice.centerStageControlMode = .app
        AVCaptureDevice.isCenterStageEnabled = false
        if let current = session.inputs.first as? AVCaptureDeviceInput, current.device.uniqueID == device.uniqueID,
           !session.outputs.isEmpty {
            return true
        }

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.inputs.forEach(session.removeInput)
        session.outputs.forEach(session.removeOutput)
        if session.canSetSessionPreset(.vga640x480) {
            session.sessionPreset = .vga640x480
        } else {
            session.sessionPreset = .medium
        }

        guard session.canAddInput(input) else { return false }
        session.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: videoQueue)
        guard session.canAddOutput(output) else { return false }
        session.addOutput(output)
        return true
    }

    /// The Mac's own camera first, so an iPhone in Continuity Camera range is not grabbed.
    private static func pickCamera() -> AVCaptureDevice? {
        for types in [[AVCaptureDevice.DeviceType.builtInWideAngleCamera], [.external]] {
            let found = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified)
                .devices
                .first { !$0.isSuspended }
            if let found { return found }
        }
        return AVCaptureDevice.default(for: .video)
    }

    // MARK: Frames (video queue)

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = CACurrentMediaTime()
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        if eyesWanted, now - lastEyes >= eyeInterval {
            lastEyes = now
            readEyes(in: pixelBuffer, at: now)
        }
        guard now - lastProcessed >= analysisInterval else { return }
        lastProcessed = now

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        do {
            try handler.perform([faceRequest, bodyRequest, handRequest])
        } catch {
            return
        }

        // The biggest face is the person at the keyboard; ignore small background faces.
        let faces = faceRequest.results ?? []
        guard let face = faces.max(by: { $0.boundingBox.height < $1.boundingBox.height }),
              face.boundingBox.height > 0.08 else { return }
        lastFace = (face, now)

        let box = face.boundingBox
        let aspect = Double(CVPixelBufferGetWidth(pixelBuffer)) / Double(max(CVPixelBufferGetHeight(pixelBuffer), 1))
        var reading = CameraReading(faceCenterY: box.midY, faceHeight: box.height)
        reading.yawDegrees = face.yaw.map { $0.doubleValue * 180 / .pi }
        reading.rollDegrees = face.roll.map { $0.doubleValue * 180 / .pi }
        reading.pitchDegrees = face.pitch.map { $0.doubleValue * 180 / .pi }

        // With the shoulders in view the head can be measured against the body, not the frame.
        if let shoulders = Self.shoulders(in: bodyRequest.results ?? [], faceX: box.midX, aspect: aspect),
           box.midY > shoulders.midY {
            reading.shoulderTiltDegrees = shoulders.tilt
            reading.shoulderWidth = shoulders.width
            reading.neckRatio = (box.midY - shoulders.midY) / shoulders.width
            reading.headSizeRatio = box.height / shoulders.width
        }
        let hand = (handRequest.results ?? []).lazy.compactMap { hand -> TensionKind? in
            let joints = ((try? hand.recognizedPoints(.all)) ?? [:]).filter { $0.value.confidence > 0.3 }
            let tips: Set<VNHumanHandPoseObservation.JointName> = [.thumbTip, .indexTip, .middleTip, .ringTip, .littleTip]
            func points(_ these: some Sequence<VNRecognizedPoint>) -> [HandAtFace.Point] {
                these.map { .init(x: $0.location.x, y: $0.location.y) }
            }
            return HandAtFace.zone(joints: points(joints.values), tips: points(joints.filter { tips.contains($0.key) }.values),
                                   faceX: box.midX, faceWidth: box.width, faceBottom: box.minY, faceHeight: box.height)
        }.first
        DispatchQueue.main.async { [weak self] in
            self?.onReading?(reading, hand)
        }
    }

    /// Measures how open the eyes are, from the outline of each.
    private func readEyes(in pixelBuffer: CVPixelBuffer, at now: CFTimeInterval) {
        guard let face = lastFace, now - face.at < 1,
              abs((face.observation.yaw?.doubleValue ?? 0) * 180 / .pi) < Self.eyeMaxYaw else { return }
        eyeRequest.inputFaceObservations = [face.observation]
        guard (try? VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:]).perform([eyeRequest])) != nil,
              let landmarks = eyeRequest.results?.first?.landmarks else { return }
        let size = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        let open = [landmarks.leftEye, landmarks.rightEye].compactMap { eye -> Double? in
            guard let points = eye?.pointsInImage(imageSize: size), points.count >= 6 else { return nil }
            let xs = points.map(\.x), ys = points.map(\.y)
            let width = xs.max()! - xs.min()!
            return width > 4 ? Double((ys.max()! - ys.min()!) / width) : nil
        }
        guard !open.isEmpty else { return }
        let openness = open.reduce(0, +) / Double(open.count)
        DispatchQueue.main.async { [weak self] in self?.onEyes?(openness, now) }
    }

    struct Shoulders {
        /// Angle of the shoulder line, in degrees, folded into -90...90.
        var tilt: Double
        /// Distance between the shoulders, as a fraction of the frame height.
        var width: Double
        /// Height of the middle of the shoulder line in the frame (0 = bottom).
        var midY: Double
    }

    /// The shoulders of the body under the face.
    static func shoulders(in bodies: [VNHumanBodyPoseObservation], faceX: Double, aspect: Double) -> Shoulders? {
        var best: (distance: Double, shoulders: Shoulders)?
        for body in bodies {
            guard let left = try? body.recognizedPoint(.leftShoulder),
                  let right = try? body.recognizedPoint(.rightShoulder),
                  left.confidence > 0.3, right.confidence > 0.3 else { continue }
            let dx = (right.location.x - left.location.x) * aspect
            let dy = right.location.y - left.location.y
            let width = hypot(dx, dy)
            guard abs(dx) > 0.05, width > 0.1 else { continue }
            var angle = atan2(dy, dx) * 180 / .pi
            if angle > 90 { angle -= 180 } else if angle < -90 { angle += 180 }
            let distance = abs((left.location.x + right.location.x) / 2 - faceX)
            if best == nil || distance < best!.distance {
                best = (distance, Shoulders(tilt: angle, width: width, midY: (left.location.y + right.location.y) / 2))
            }
        }
        return best?.shoulders
    }
}

/// Live, mirrored view of what the camera sees.
struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> PreviewView { PreviewView(session: session) }
    func updateNSView(_ view: PreviewView, context: Context) {}

    final class PreviewView: NSView {
        private let previewLayer: AVCaptureVideoPreviewLayer

        init(session: AVCaptureSession) {
            previewLayer = AVCaptureVideoPreviewLayer(session: session)
            super.init(frame: .zero)
            wantsLayer = true
            layer = CALayer()
            layer?.backgroundColor = NSColor.black.cgColor
            previewLayer.videoGravity = .resizeAspectFill
            layer?.addSublayer(previewLayer)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            previewLayer.frame = bounds
            CATransaction.commit()
            if let connection = previewLayer.connection, connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = true
            }
        }
    }
}
