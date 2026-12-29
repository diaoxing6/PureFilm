import AVFoundation
import ImageIO

/// Set callbacks once before start(). Session mutations and capture state live on sessionQueue.
final class CameraService: NSObject, @unchecked Sendable {
    var onFrame: ((CVPixelBuffer, CGImagePropertyOrientation) -> Void)?
    var onState: ((Bool, String?) -> Void)?
    var onPhoto: ((Result<Data, Error>) -> Void)?
    var onZoom: (([ZoomStop], ZoomStop) -> Void)?
    var onCamera: ((Bool, [FlashChoice], ClosedRange<Float>) -> Void)?

    private let sessionQueue = DispatchQueue(label: "PureFilm.capture", qos: .userInitiated)
    private let frameQueue = DispatchQueue(label: "PureFilm.frames", qos: .userInteractive)
    private let session = AVCaptureSession()
    private var photos = AVCapturePhotoOutput()
    private var previewDelegate: PreviewDelegate?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var flashObserver: NSKeyValueObservation?
    private var selectedZoom = ZoomStop.main
    private var lastRearZoom = ZoomStop.main
    private var exposure: Float = 0
    #if DEBUG
    private var didCheckZoom = false
    #endif
    private var wantsRunning = false
    private var pendingID: Int64?
    private var pendingResult: Result<Data, Error>?

    private enum Failure: String, LocalizedError {
        case camera = "没有找到后置主摄，请在 iPhone 真机上试拍。"
        case front = "暂时无法切换到前置摄像头。"
        case configuration = "无法配置相机，请关闭其他相机应用后重试。"
        case unavailable = "相机暂时不可用，请稍后再拍。"
        case zoom = "暂时无法设置相机焦段，请重新连接。"
        case busy = "上一张照片仍在拍摄中。"
        case noData = "没有收到照片数据，请重新拍摄。"

        var errorDescription: String? { rawValue }
    }

    override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(interrupted(_:)),
                           name: AVCaptureSession.wasInterruptedNotification, object: session)
        center.addObserver(self, selector: #selector(resume(_:)),
                           name: AVCaptureSession.interruptionEndedNotification, object: session)
        center.addObserver(self, selector: #selector(runtimeError(_:)),
                           name: AVCaptureSession.runtimeErrorNotification, object: session)
    }

    func start() {
        sessionQueue.async {
            self.wantsRunning = true
            self.runIfNeeded()
        }
    }

    func stop() {
        sessionQueue.async {
            self.wantsRunning = false
            if self.session.isRunning || self.session.isInterrupted {
                self.session.stopRunning()
            }
            self.publishState(false)
        }
    }

    private func runIfNeeded() {
        guard wantsRunning else { return }
        do {
            if rotation == nil {
                try configureBestCamera()
                selectPhotoSize()
            }
            try activateCamera()
        } catch {
            publishState(false, error.localizedDescription)
        }
    }

    private func activateCamera() throws {
        if !session.isRunning && !session.isInterrupted { session.startRunning() }
        guard session.isRunning, !session.isInterrupted,
              let camera = rotation?.device else { throw Failure.unavailable }
        if #available(iOS 26, *), camera.position == .front, let previewDelegate {
            // Center Stage sensors may expose a square or rotated active area. Match the
            // portrait 3:4 viewfinder before applying the user's framing in Core Image.
            let ratio: AVCaptureDevice.AspectRatio
            switch previewDelegate.orientation {
            case .upMirrored, .downMirrored: ratio = .ratio3x4
            default: ratio = .ratio4x3
            }
            if camera.activeFormat.supportedDynamicAspectRatios.contains(ratio),
               camera.dynamicAspectRatio != ratio {
                try camera.lockForConfiguration()
                defer { camera.unlockForConfiguration() }
                camera.setDynamicAspectRatio(ratio, completionHandler: nil)
            }
        }
        #if DEBUG
        checkZoomIfRequested(camera)
        #endif
        try applyExposure(exposure, to: camera)
        try applyZoom(selectedZoom, to: camera)
        publishCamera(camera)
        publishState(true)
    }

    func switchCamera() {
        sessionQueue.async {
            guard self.wantsRunning, self.session.isRunning, !self.session.isInterrupted,
                  let previous = self.rotation?.device else {
                self.publishState(false, Failure.unavailable.rawValue)
                return
            }
            guard self.pendingID == nil else {
                self.publishCamera(previous)
                self.publishState(true)
                return
            }
            self.publishState(false)
            let oldEV = self.exposure
            let oldZoom = self.selectedZoom
            do {
                if previous.position == .back {
                    guard let front = AVCaptureDevice.default(.builtInWideAngleCamera,
                                                               for: .video, position: .front)
                    else { throw Failure.front }
                    try self.configure(front)
                    self.lastRearZoom = oldZoom
                    self.selectedZoom = .main
                } else {
                    try self.configureBestCamera()
                    self.selectedZoom = self.lastRearZoom
                }
                self.exposure = 0
                self.selectPhotoSize()
                try self.activateCamera()
            } catch {
                // Retain a working camera, including its zoom and EV, when the new input fails.
                self.selectedZoom = oldZoom
                self.exposure = oldEV
                do {
                    if self.rotation?.device !== previous {
                        try self.configure(previous)
                        self.selectPhotoSize()
                    }
                    try self.activateCamera()
                } catch {
                    self.publishState(false, error.localizedDescription)
                }
            }
        }
    }

    private func configureBestCamera() throws {
        // Use one virtual input so capture and live preview follow the same lens changes.
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera
        ]
        var lastError: Error = Failure.camera
        for type in types {
            guard let camera = AVCaptureDevice.default(type, for: .video, position: .back) else { continue }
            do {
                try configure(camera)
                return
            } catch { lastError = error }
        }
        throw lastError
    }

    private func configure(_ camera: AVCaptureDevice) throws {
        let input = try AVCaptureDeviceInput(device: camera)
        // Fresh outputs avoid carrying a different sensor's photo dimensions and mirroring.
        let video = AVCaptureVideoDataOutput()
        let photos = AVCapturePhotoOutput()
        let coordinator = AVCaptureDevice.RotationCoordinator(device: camera, previewLayer: nil)
        let isFront = camera.position == .front

        session.beginConfiguration()
        session.outputs.forEach { session.removeOutput($0) }
        session.inputs.forEach { session.removeInput($0) }
        rotation = nil
        previewDelegate = nil
        flashObserver = nil
        defer {
            // Roll back a partial setup, so a retry can add the same input and outputs.
            if rotation == nil {
                session.outputs.forEach { session.removeOutput($0) }
                session.inputs.forEach { session.removeInput($0) }
            }
            session.commitConfiguration()
        }

        guard session.canSetSessionPreset(.photo), session.canAddInput(input)
        else { throw Failure.configuration }
        session.sessionPreset = .photo
        session.addInput(input)
        guard session.canAddOutput(photos) else { throw Failure.configuration }
        session.addOutput(photos)
        guard session.canAddOutput(video) else { throw Failure.configuration }
        session.addOutput(video)
        guard let connection = video.connection(with: .video),
              connection.isVideoRotationAngleSupported(0),
              let photoConnection = photos.connection(with: .video)
        else { throw Failure.configuration }

        // Keep unmirrored native buffers. Apply a single mirror in the upright portrait preview.
        connection.videoRotationAngle = 0
        try setMirrored(false, on: connection)
        try setMirrored(isFront, on: photoConnection)
        video.alwaysDiscardsLateVideoFrames = true
        video.automaticallyConfiguresOutputBufferDimensions = false
        video.deliversPreviewSizedOutputBuffers = true
        let preferred = [kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                         kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                         kCVPixelFormatType_32BGRA]
        if let format = preferred.first(where: { video.availableVideoPixelFormatTypes.contains($0) }) {
            video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: format]
        }
        let delegate = PreviewDelegate(coordinator: coordinator, mirrored: isFront, onFrame: onFrame)
        video.setSampleBufferDelegate(delegate, queue: frameQueue)
        previewDelegate = delegate
        photos.maxPhotoQualityPrioritization = .balanced
        self.photos = photos
        rotation = coordinator
        if camera.hasFlash {
            flashObserver = camera.observe(\.isFlashAvailable) { [weak self] device, _ in
                self?.sessionQueue.async { [weak self] in
                    guard let self, self.wantsRunning, self.rotation?.device === device else { return }
                    self.publishCamera(device)
                }
            }
        }
    }

    private func setMirrored(_ mirrored: Bool, on connection: AVCaptureConnection) throws {
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = mirrored
        }
        guard connection.isVideoMirrored == mirrored else { throw Failure.configuration }
    }

    // The session preset may change the device's active format when configuration commits.
    private func selectPhotoSize() {
        guard let camera = rotation?.device else { return }
        let sizes = camera.activeFormat.supportedMaxPhotoDimensions
        let fourThirds = sizes.filter { $0.width * 3 == $0.height * 4 }
        let candidates = fourThirds.isEmpty ? sizes : fourThirds
        func distance(_ size: CMVideoDimensions) -> Int {
            abs(Int(size.width) * Int(size.height) - 12_000_000)
        }
        if let size = candidates.min(by: { distance($0) < distance($1) }) {
            photos.maxPhotoDimensions = size
        }
    }

    private func zoomScale(_ camera: AVCaptureDevice) -> ZoomScale {
        if camera.position == .front {
            return ZoomScale(selfieMinimum: camera.minAvailableVideoZoomFactor,
                             maximum: min(camera.maxAvailableVideoZoomFactor, camera.activeFormat.videoMaxZoomFactor))
        }
        let switches = camera.virtualDeviceSwitchOverVideoZoomFactors
        let devices = camera.constituentDevices
        func transition(to type: AVCaptureDevice.DeviceType) -> CGFloat? {
            guard let index = devices.firstIndex(where: { $0.deviceType == type }),
                  switches.indices.contains(index - 1) else { return nil }
            return CGFloat(switches[index - 1].doubleValue)
        }
        var multiplier: CGFloat?
        if #available(iOS 18.0, *) { multiplier = camera.displayVideoZoomFactorMultiplier }
        return ZoomScale(
            minimum: camera.minAvailableVideoZoomFactor,
            maximum: min(camera.maxAvailableVideoZoomFactor, camera.activeFormat.videoMaxZoomFactor),
            displayMultiplier: multiplier, wideSwitch: transition(to: .builtInWideAngleCamera),
            teleSwitch: transition(to: .builtInTelephotoCamera),
            secondaryNative: camera.activeFormat.secondaryNativeResolutionZoomFactors
        )
    }

    /// Only called on sessionQueue. Never ramp through an intermediate factor while capturing.
    private func applyZoom(_ requested: ZoomStop, to camera: AVCaptureDevice, notify: Bool = true) throws {
        try camera.lockForConfiguration()
        defer { camera.unlockForConfiguration() }
        let scale = zoomScale(camera)
        guard let stop = scale.preferred(requested), let factor = scale[stop] else { throw Failure.zoom }
        if camera.videoZoomFactor != factor { camera.videoZoomFactor = factor }
        guard abs(camera.videoZoomFactor - factor) < 0.01 else { throw Failure.zoom }
        selectedZoom = stop
        if notify {
            let stops = scale.stops
            DispatchQueue.main.async { self.onZoom?(stops, stop) }
        }
    }

    func setZoom(_ stop: ZoomStop) {
        sessionQueue.async {
            guard self.wantsRunning else { return }
            guard self.session.isRunning, !self.session.isInterrupted,
                  self.pendingID == nil, let camera = self.rotation?.device else {
                self.publishState(false, Failure.unavailable.rawValue)
                return
            }
            do { try self.applyZoom(stop, to: camera) }
            catch { self.publishState(false, Failure.zoom.rawValue) }
        }
    }

    private func availableFlash(_ camera: AVCaptureDevice) -> [FlashChoice] {
        // The front camera can offer a display flash even without a physical LED.
        if camera.hasFlash && !camera.isFlashAvailable { return [.off] }
        let supported = photos.supportedFlashModes
        return FlashChoice.allCases.filter { supported.contains($0.mode) }
    }

    private func publishCamera(_ camera: AVCaptureDevice) {
        let front = camera.position == .front
        let flash = availableFlash(camera)
        let range = camera.minExposureTargetBias...camera.maxExposureTargetBias
        DispatchQueue.main.async { self.onCamera?(front, flash, range) }
    }

    private var adjustableCamera: AVCaptureDevice? {
        guard wantsRunning, session.isRunning, !session.isInterrupted, pendingID == nil else { return nil }
        return rotation?.device
    }

    // Coordinates are relative to the unmirrored sensor, after the UI has undone its crop.
    func focus(at point: CGPoint) {
        guard point.x.isFinite, point.y.isFinite else { return }
        let target = CGPoint(x: min(1, max(0, point.x)), y: min(1, max(0, point.y)))
        sessionQueue.async {
            guard let camera = self.adjustableCamera else { return }
            do {
                try camera.lockForConfiguration()
                defer { camera.unlockForConfiguration() }
                if camera.isFocusPointOfInterestSupported {
                    camera.focusPointOfInterest = target
                    if camera.isFocusModeSupported(.continuousAutoFocus) {
                        camera.focusMode = .continuousAutoFocus
                    } else if camera.isFocusModeSupported(.autoFocus) {
                        camera.focusMode = .autoFocus
                    }
                }
                if camera.isExposurePointOfInterestSupported {
                    camera.exposurePointOfInterest = target
                    if camera.isExposureModeSupported(.continuousAutoExposure) {
                        camera.exposureMode = .continuousAutoExposure
                    } else if camera.isExposureModeSupported(.autoExpose) {
                        camera.exposureMode = .autoExpose
                    }
                }
            } catch {
                self.publishState(false, error.localizedDescription)
            }
        }
    }

    func setExposure(_ value: Float) {
        guard value.isFinite else { return }
        sessionQueue.async {
            guard let camera = self.adjustableCamera else { return }
            do { try self.applyExposure(value, to: camera) }
            catch { self.publishState(false, error.localizedDescription) }
        }
    }

    private func applyExposure(_ requested: Float, to camera: AVCaptureDevice) throws {
        try camera.lockForConfiguration()
        defer { camera.unlockForConfiguration() }
        let bias = min(camera.maxExposureTargetBias, max(camera.minExposureTargetBias, requested))
        camera.setExposureTargetBias(bias, completionHandler: nil)
        exposure = bias
    }

    #if DEBUG
    // Explicit developer launch only. Read back zoom factors before the viewfinder
    // appears. No shutter, image data or device identifiers are involved.
    private func checkZoomIfRequested(_ camera: AVCaptureDevice) {
        guard !didCheckZoom, ProcessInfo.processInfo.arguments.contains("PureFilmCheckZoom") else { return }
        didCheckZoom = true
        let prior = selectedZoom
        let scale = zoomScale(camera)
        var lines = ["\(camera.deviceType.rawValue) / \(FilmLibrary.shared.available.count) films"]
        let selfie = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
        lines.append("front available=\(selfie != nil)")
        lines.append("focus point=\(camera.isFocusPointOfInterestSupported), metering=\(camera.isExposurePointOfInterestSupported)")
        lines.append("EV range=\(camera.minExposureTargetBias)...\(camera.maxExposureTargetBias)")
        lines.append("flash=\(availableFlash(camera).map(\.rawValue))")
        for stop in scale.stops {
            do {
                try applyZoom(stop, to: camera, notify: false)
                let ok = stop == selectedZoom
                lines.append("\(stop.title) device=\(camera.videoZoomFactor) \(ok ? "OK" : "FAIL")")
            } catch { lines.append("\(stop.title) FAIL") }
        }
        do {
            try applyZoom(prior, to: camera, notify: false)
            lines.append("restored \(selectedZoom.title)")
        } catch {
            selectedZoom = prior
            lines.append("restore failed")
        }
        let url = URL.cachesDirectory.appending(path: "PureFilmCameraCheck-v5.txt")
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
    #endif

    func capture(zoom: ZoomStop, flash: FlashChoice) {
        sessionQueue.async {
            guard self.pendingID == nil else {
                self.deliver(.failure(Failure.busy))
                return
            }
            guard self.wantsRunning, self.session.isRunning, !self.session.isInterrupted,
                  let connection = self.photos.connection(with: .video), connection.isActive,
                  let rotation = self.rotation, let camera = rotation.device else {
                self.deliver(.failure(Failure.unavailable))
                return
            }
            guard self.selectedZoom == zoom, let expected = self.zoomScale(camera)[zoom],
                  abs(camera.videoZoomFactor - expected) < 0.01 else {
                self.deliver(.failure(Failure.zoom))
                self.publishState(false, Failure.zoom.rawValue)
                return
            }

            // Sample the camera's gravity-relative angle independently of the portrait-only UI.
            let angle = rotation.videoRotationAngleForHorizonLevelCapture
            guard connection.isVideoRotationAngleSupported(angle) else {
                self.deliver(.failure(Failure.configuration))
                return
            }
            // Photo output records the orientation in EXIF. The film engine applies it only on export.
            connection.videoRotationAngle = angle
            let settings = self.photos.availablePhotoCodecTypes.contains(.jpeg)
                ? AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
                : AVCapturePhotoSettings()
            if self.availableFlash(camera).contains(flash) {
                settings.flashMode = flash.mode
            } else {
                // A thermal event can remove flash availability between selection and shutter.
                self.publishCamera(camera)
            }
            settings.photoQualityPrioritization = .balanced
            settings.maxPhotoDimensions = self.photos.maxPhotoDimensions
            self.pendingID = settings.uniqueID
            self.photos.capturePhoto(with: settings, delegate: self)
        }
    }

    @objc private func interrupted(_ note: Notification) {
        sessionQueue.async {
            guard self.wantsRunning else { return }
            self.publishState(false, "相机暂时中断，恢复后会自动继续取景。")
        }
    }

    @objc private func resume(_ note: Notification) {
        sessionQueue.async { self.runIfNeeded() }
    }

    @objc private func runtimeError(_ note: Notification) {
        let error = note.userInfo?[AVCaptureSessionErrorKey] as? AVError
        sessionQueue.async {
            guard self.wantsRunning else { return }
            if error?.code == .mediaServicesWereReset {
                self.runIfNeeded()
            } else {
                self.publishState(false, error?.localizedDescription ?? Failure.unavailable.rawValue)
            }
        }
    }

    private func publishState(_ ready: Bool, _ message: String? = nil) {
        DispatchQueue.main.async { self.onState?(ready, message) }
    }

    private func deliver(_ result: Result<Data, Error>) {
        DispatchQueue.main.async { self.onPhoto?(result) }
    }
}

/// Each delegate keeps one sensor's orientation, including during a camera transition.
private final class PreviewDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let orientation: CGImagePropertyOrientation
    let onFrame: ((CVPixelBuffer, CGImagePropertyOrientation) -> Void)?

    init(coordinator: AVCaptureDevice.RotationCoordinator, mirrored: Bool,
         onFrame: ((CVPixelBuffer, CGImagePropertyOrientation) -> Void)?) {
        self.onFrame = onFrame
        let angle: CGFloat
        if #available(iOS 27, *) {
            angle = coordinator.videoRotationAngleRelative(toDeviceOrientation: .portrait)
        } else {
            angle = 90
        }
        switch angle {
        case 0: orientation = mirrored ? .upMirrored : .up
        case 180: orientation = mirrored ? .downMirrored : .down
        case 270: orientation = mirrored ? .rightMirrored : .left
        default: orientation = mirrored ? .leftMirrored : .right
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        onFrame?(buffer, orientation)
    }
}

extension CameraService: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        let id = photo.resolvedSettings.uniqueID
        let result: Result<Data, Error>
        if let error {
            result = .failure(error)
        } else if let data = photo.fileDataRepresentation() {
            result = .success(data)
        } else {
            result = .failure(Failure.noData)
        }
        sessionQueue.async {
            guard self.pendingID == id else { return }
            self.pendingResult = result
        }
    }

    // A failed capture may skip processing. Only the final callback completes the request.
    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        let id = resolvedSettings.uniqueID
        sessionQueue.async {
            guard self.pendingID == id else { return }
            let result = self.pendingResult
            self.pendingID = nil
            self.pendingResult = nil
            if let error {
                self.deliver(.failure(error))
            } else {
                self.deliver(result ?? .failure(Failure.noData))
            }
        }
    }
}
