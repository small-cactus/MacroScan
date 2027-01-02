import AVFoundation
#if !targetEnvironment(simulator) && canImport(ARKit)
import ARKit
#endif
import CoreMotion
import PhotosUI
import SwiftUI
import UIKit
import Vision
import simd

// MARK: - Camera Capture Style

enum CameraCaptureStyle: String, CaseIterable, Identifiable {
    case food = "Food"
    case barcode = "Barcode"
    case circle = "Circle"

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .food: return "Food"
        case .barcode: return "Barcode"
        case .circle: return "Circle"
        }
    }

    var symbolName: String {
        switch self {
        case .food: return "camera.viewfinder"
        case .barcode: return "barcode.viewfinder"
        case .circle: return "lasso"
        }
    }
}

enum CameraFlashSetting: CaseIterable {
    case off
    case auto
    case on

    var next: CameraFlashSetting {
        switch self {
        case .off: return .auto
        case .auto: return .on
        case .on: return .off
        }
    }

    var symbolName: String {
        switch self {
        case .off: return "bolt.slash.fill"
        case .auto: return "bolt.badge.automatic.fill"
        case .on: return "bolt.fill"
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .off: return String(localized: "Flash Off")
        case .auto: return String(localized: "Flash Auto")
        case .on: return String(localized: "Flash On")
        }
    }

    var avFlashMode: AVCaptureDevice.FlashMode {
        switch self {
        case .off: return .off
        case .auto: return .auto
        case .on: return .on
        }
    }
}

enum PackageBarcode {
    static func validated(_ value: String?, compressed: Bool = false) -> String? {
        guard var code = value, [8, 12, 13, 14].contains(code.utf8.count),
              code.utf8.allSatisfy({ (48...57).contains($0) }), code.contains(where: { $0 != "0" }) else { return nil }
        if compressed {
            // Expand UPC-E to a full UPC-A before checking its digit or querying the catalog.
            let d = Array(code)
            guard d.count == 8, d[0] == "0" || d[0] == "1" else { return nil }
            switch d[6] {
            case "0", "1", "2": code = "\(String(d[0...2]))\(d[6])0000\(String(d[3...5]))\(d[7])"
            case "3": code = "\(String(d[0...3]))00000\(String(d[4...5]))\(d[7])"
            case "4": code = "\(String(d[0...4]))00000\(d[5])\(d[7])"
            default: code = "\(String(d[0...5]))0000\(d[6])\(d[7])"
            }
        }
        let checksum = code.utf8.reversed().enumerated().reduce(0) { sum, digit in
            sum + Int(digit.element - 48) * (digit.offset.isMultiple(of: 2) ? 1 : 3)
        }
        return checksum.isMultiple(of: 10) ? code : nil
    }

    static func readPhoto(_ data: Data) async -> String? {
        // The default detector can fail to initialize on devices without its compute backend.
        for revision in [VNDetectBarcodesRequest.defaultRevision, VNDetectBarcodesRequestRevision1] {
            let request = VNDetectBarcodesRequest()
            request.revision = revision
            request.symbologies = [.ean8, .ean13, .upce, .code128]
            do { try VNImageRequestHandler(data: data, options: [:]).perform([request]) }
            catch { continue }
            let codes = Set((request.results ?? []).compactMap {
                validated($0.payloadStringValue, compressed: $0.symbology == .upce)
            })
            if codes.count > 1 { return nil }
            if let code = codes.first { return code }
        }
        return nil
    }
}

// MARK: - AVFoundation Camera Controller

final class CameraSessionController: NSObject, ObservableObject {
    enum AuthorizationState {
        case unknown
        case authorized
        case denied
        case unavailable
    }

    let session = AVCaptureSession()

    @Published var authState: AuthorizationState = .unknown
    @Published var flashSetting: CameraFlashSetting = .off
    @Published var activeZoomPreset: Double = 1.0
    @Published var supportsUltraWide: Bool = false
    @Published var hasTorchOrFlash: Bool = false
    @Published var isCapturing: Bool = false
    @Published var detectedBarcode: String?
    @Published var lidarAvailable: Bool = false
    @Published var lidarActive: Bool = false

    let realityRenderer = MetalRealityRenderer()

    private let sessionQueue = DispatchQueue(label: "com.smallcactus.MacroScan.camera.session")
    private let videoQueue = DispatchQueue(label: "com.smallcactus.MacroScan.camera.video", qos: .userInteractive)
    // Both engines mutate the same clusterer. Serialize frame evaluation and resets
    // when a swipe to Barcode stops ARKit and starts AVFoundation (and vice versa).
    private let depthQueue = DispatchQueue(label: "com.smallcactus.MacroScan.camera.depth", qos: .userInteractive)
    private let fallbackQueue = DispatchQueue(label: "com.smallcactus.MacroScan.camera.fallback", qos: .utility)
    #if !targetEnvironment(simulator) && canImport(ARKit)
    private let arSession = ARSession()
    private var arDisplayLink: CADisplayLink?
    private var arKitRunning = false
    private var arRenderInFlight = false
    private var lastARFrameTimestamp: TimeInterval = 0
    private var arWorldTableYMM: Float?
    private var supportsARLiDAR: Bool {
        ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)
    }
    #endif
    private let photoOutput = AVCapturePhotoOutput()
    private let metadataOutput = AVCaptureMetadataOutput()
    private let videoDataOutput = AVCaptureVideoDataOutput()
    private let depthDataOutput = AVCaptureDepthDataOutput()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private static let sharedVisionCIContext = CIContext(options: [.useSoftwareRenderer: false])
    private let depthClusterer = LiveDepthClusterer()
    private let odometry = VisualInertialOdometry()
    private let motionManager = CMMotionManager()
    private var smoothedAttitudeQuat: simd_quatf?
    private var videoDevice: AVCaptureDevice?
    private var standardInput: AVCaptureDeviceInput?
    private var depthInput: AVCaptureDeviceInput?
    private var lensChangePending = false
    private var foodMode = false
    private var currentPreset = 1.0
    private var isConfigured = false
    private var switchOverZoom: CGFloat = 1.0
    // Only accessed on sessionQueue. The terminal delegate may be the only
    // callback on an interrupted capture.
    private var pendingPhoto: (id: Int64, completion: (UIImage?, CameraSample?, UIImage?) -> Void)?
    private var pendingDepthNote: String?
    var acceptsLiveBarcodes = false {
        didSet { if !acceptsLiveBarcodes { clearBarcode() } }
    }
    // Lightweight pre-shutter parallax buffer + motion-adaptive CalorieMap2026 density & RGB-only fallback state
    private let bufferLock = NSLock()
    private var preShutterFrames: [(time: TimeInterval, image: UIImage)] = []
    private var lastParallaxTime: TimeInterval = 0
    private var lastSaliencyTime: TimeInterval = 0
    private var saliencyInFlight = false
    private var lastVisionFallbackTime: TimeInterval = 0
    private var visionFallbackInFlight = false
    private var latestLiveDepthTime: TimeInterval = 0
    private var latestVideoUprightAspect: Float = 0.75
    private var latestGeometry: LiveOverlayGeometry?
    private var prevMotionSig = [UInt8](repeating: 0, count: 16 * 12)
    private var hasMotionSig = false
    private var lockedZoomPreset: Double = 1.0
    private var lockedFoodMode = false

    private var active = false
    private var requestingAccess = false
    private var liveDepthStreamDisabled = false
    private var liveVideoStreamDisabled = false
    private var runtimeErrorObserver: NSObjectProtocol?
    var isBarcodeModeActive = false {
        didSet {
            if oldValue != isBarcodeModeActive {
                clearBarcode()
                if isBarcodeModeActive {
                    realityRenderer?.resetState(clearDrawable: true)
                }
            }
        }
    }

    deinit {
        if motionManager.isDeviceMotionActive {
            motionManager.stopDeviceMotionUpdates()
        }
        if let observer = runtimeErrorObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func clearBarcode() {
        detectedBarcode = nil
    }

    func start() {
        #if targetEnvironment(simulator)
        authState = .unavailable
        return
        #else
        active = true
        realityRenderer?.setPaused(false)
        if motionManager.isDeviceMotionAvailable && !motionManager.isDeviceMotionActive {
            motionManager.deviceMotionUpdateInterval = 1.0 / 30.0
            motionManager.startDeviceMotionUpdates(using: .xArbitraryZVertical)
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            DispatchQueue.main.async { self.authState = .authorized }
            configureAndRun()
        case .notDetermined:
            guard !requestingAccess else { return }
            requestingAccess = true
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.requestingAccess = false
                    guard self.active else { return }
                    self.authState = granted ? .authorized : .denied
                    if granted { self.configureAndRun() }
                }
            }
        case .denied, .restricted:
            DispatchQueue.main.async { self.authState = .denied }
        @unknown default:
            DispatchQueue.main.async { self.authState = .denied }
        }
        #endif
    }

    func stop() {
        active = false
        realityRenderer?.setPaused(true)
        if motionManager.isDeviceMotionActive {
            motionManager.stopDeviceMotionUpdates()
        }
        clearBarcode()
        resetPerceptionBuffer()
        #if !targetEnvironment(simulator) && canImport(ARKit)
        stopARDisplayLink()
        #endif
        sessionQueue.async { [weak self] in
            guard let self else { return }
            #if !targetEnvironment(simulator) && canImport(ARKit)
            if self.arKitRunning {
                self.arSession.pause()
                self.arKitRunning = false
            }
            #endif
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    private func resetPerceptionBuffer() {
        bufferLock.lock()
        preShutterFrames.removeAll()
        latestLiveDepthTime = 0
        latestGeometry = nil
        lastSaliencyTime = 0
        hasMotionSig = false
        smoothedAttitudeQuat = nil
        bufferLock.unlock()
        depthQueue.async { [weak self] in
            self?.depthClusterer.reset()
        }
        videoQueue.async { [weak self] in
            self?.odometry.reset()
        }
        realityRenderer?.resetState(clearDrawable: true)
    }

    /// Reads the live 3-DoF world-fixed orthonormal camera basis (yaw + pitch + roll locked!) and hardware
    /// gyro angular velocity (`rad/s`) from `CMDeviceMotion`. Applies micro hand-tremor SLERP only when steady.
    private func currentWorldPose() -> (basis: (r: SIMD3<Float>, u: SIMD3<Float>, f: SIMD3<Float>), gyroRate: Float)? {
        guard let dm = motionManager.deviceMotion else { return nil }
        let g = dm.gravity
        let gDev = SIMD3<Float>(Float(g.x), Float(g.y), Float(g.z))
        guard simd_length(gDev) > 0.5 else { return nil }
        let rr = dm.rotationRate
        let gyroRate = Float(sqrt(rr.x * rr.x + rr.y * rr.y + rr.z * rr.z))
        let q = dm.attitude.quaternion
        let rawQuat = simd_normalize(simd_quatf(ix: Float(q.x), iy: Float(q.y), iz: Float(q.z), r: Float(q.w)))

        let finalQuat: simd_quatf = bufferLock.withLock {
            if let prev = smoothedAttitudeQuat {
                // Freeze micro hand tremor when holding steady (< 0.08 rad/s); 100% instant when rotating!
                let t = max(Float(0.0), min(Float(1.0), (gyroRate - 0.04) / 0.14))
                let slerpFactor = 0.22 + 0.78 * t
                let next = simd_slerp(prev, rawQuat, slerpFactor)
                smoothedAttitudeQuat = next
                return next
            } else {
                smoothedAttitudeQuat = rawQuat
                return rawQuat
            }
        }
        let basis = LiveDepthClusterer.worldBasis(attitudeQuat: finalQuat, gravityDev: gDev)
        return (basis, gyroRate)
    }

    private func bestParallaxFrame() -> UIImage? {
        let now = CACurrentMediaTime()
        bufferLock.lock()
        defer { bufferLock.unlock() }
        // Pick the sharpest recent pre-shutter frame captured 0.16s-0.75s before shutter tap
        // so natural hand micro-movement provides genuine multi-view parallax.
        let eligible = preShutterFrames.filter { (now - $0.time) >= 0.16 && (now - $0.time) <= 0.75 }
        return eligible.first?.image ?? preShutterFrames.first?.image
    }

    private func configureAndRun() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            // Read-only hardware capability query so UI pills know about 0.5×/flash even before AVCaptureSession opens
            let discovery = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera],
                mediaType: .video,
                position: .back
            )
            if let dev = discovery.devices.first ?? AVCaptureDevice.default(for: .video) {
                let hasUW = dev.deviceType == .builtInTripleCamera || dev.deviceType == .builtInDualWideCamera
                let hasFl = dev.hasFlash
                DispatchQueue.main.async {
                    self.supportsUltraWide = hasUW
                    self.hasTorchOrFlash = hasFl
                }
            }
            self.syncCameraEngineLocked()
        }
    }

    /// Switches seamlessly between Apple ARKit 6-DoF VIO SLAM (`Food 1× & 2×` on LiDAR iPhones) and
    /// `AVCaptureSession` (`0.5×` ultra-wide with gravity-plane depth, `Barcode`, `Circle`, and non-LiDAR iPhones).
    private func syncCameraEngineLocked() {
        guard active else { return }
        #if !targetEnvironment(simulator) && canImport(ARKit)
        let wantsAR = supportsARLiDAR && foodMode && currentPreset >= 1.0 && !isBarcodeModeActive
        if wantsAR {
            if session.isRunning {
                session.stopRunning()
            }
            if !arKitRunning {
                let config = ARWorldTrackingConfiguration()
                config.worldAlignment = .gravity
                config.planeDetection = [.horizontal]
                config.isAutoFocusEnabled = true
                if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
                    config.frameSemantics = [.sceneDepth, .smoothedSceneDepth]
                } else {
                    config.frameSemantics = [.sceneDepth]
                }
                // Pick crisp 1920×1440 (or 1440×1080) @ 60 fps 4:3 — NEVER 4K/12MP which starves ARKit's ARFrame pool!
                let formats = ARWorldTrackingConfiguration.supportedVideoFormats
                let capped = formats.filter { $0.imageResolution.width <= 1920 && $0.framesPerSecond >= 30 }
                let pool = capped.isEmpty ? formats : capped
                if let best = pool.max(by: { a, b in
                    let a60 = a.framesPerSecond >= 59
                    let b60 = b.framesPerSecond >= 59
                    if a60 != b60 { return !a60 && b60 }
                    let a43 = abs((a.imageResolution.width / max(1, a.imageResolution.height)) - (4.0 / 3.0)) < 0.08
                    let b43 = abs((b.imageResolution.width / max(1, b.imageResolution.height)) - (4.0 / 3.0)) < 0.08
                    if a43 != b43 { return !a43 && b43 }
                    return (a.imageResolution.width * a.imageResolution.height) < (b.imageResolution.width * b.imageResolution.height)
                }) {
                    config.videoFormat = best
                }
                bufferLock.withLock {
                    lastARFrameTimestamp = 0
                    arWorldTableYMM = nil
                    arRenderInFlight = false
                }
                depthQueue.async { [weak self] in self?.depthClusterer.reset() }
                // Pull arSession.currentFrame from CADisplayLink (Apple's recommended zero-starvation Metal pattern)
                arSession.delegate = nil
                arSession.run(config, options: [.resetTracking, .removeExistingAnchors])
                arKitRunning = true
                startARDisplayLink()
                DispatchQueue.main.async {
                    self.lidarAvailable = true
                    self.lidarActive = true
                }
            }
            return
        }
        if arKitRunning {
            stopARDisplayLink()
            arSession.pause()
            arKitRunning = false
            realityRenderer?.resetState(clearDrawable: true)
        }
        #endif
        if !isConfigured {
            guard configureSession() else {
                DispatchQueue.main.async { self.authState = .unavailable }
                return
            }
            isConfigured = true
        }
        selectLensLocked()
        startSessionWithFallbackLocked()
    }

    private func installRuntimeErrorObserverIfNeeded() {
        guard runtimeErrorObserver == nil else { return }
        runtimeErrorObserver = NotificationCenter.default.addObserver(
            forName: .AVCaptureSessionRuntimeError,
            object: session,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.sessionQueue.async { [weak self] in
                guard let self, self.active else { return }
                self.recoverFromSessionErrorLocked()
            }
        }
    }

    private func startSessionWithFallbackLocked() {
        guard active else { return }
        if !session.isRunning {
            session.startRunning()
        }
        // Self-heal immediately if an unsupported auxiliary output prevented the session from starting
        if !session.isRunning {
            recoverFromSessionErrorLocked()
        }
    }

    private func recoverFromSessionErrorLocked() {
        if session.outputs.contains(depthDataOutput) {
            liveDepthStreamDisabled = true
            session.beginConfiguration()
            session.removeOutput(depthDataOutput)
            session.commitConfiguration()
            bufferLock.withLock {
                latestLiveDepthTime = 0
                latestGeometry = nil
                lastSaliencyTime = 0
            }
            depthQueue.async { [weak self] in self?.depthClusterer.reset() }
            realityRenderer?.resetState(clearDrawable: true)
            if !session.isRunning { session.startRunning() }
            if session.isRunning { return }
        }
        if session.outputs.contains(videoDataOutput) {
            liveVideoStreamDisabled = true
            session.beginConfiguration()
            session.removeOutput(videoDataOutput)
            session.commitConfiguration()
            if !session.isRunning { session.startRunning() }
            if session.isRunning { return }
        }
        if !session.isRunning {
            session.startRunning()
        }
    }

    private func configureSession() -> Bool {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera],
            mediaType: .video,
            position: .back
        )
        guard let device = discovery.devices.first ?? AVCaptureDevice.default(for: .video) else {
            return false
        }

        installRuntimeErrorObserverIfNeeded()

        session.beginConfiguration()
        session.sessionPreset = .photo

        do {
            let input = try AVCaptureDeviceInput(device: device)
            if session.canAddInput(input) {
                session.addInput(input)
                standardInput = input
            } else {
                session.commitConfiguration()
                return false
            }
        } catch {
            session.commitConfiguration()
            return false
        }

        guard session.canAddOutput(photoOutput) else {
            session.inputs.forEach { session.removeInput($0) }
            session.commitConfiguration()
            return false
        }
        session.addOutput(photoOutput)

        // Barcode metadata output is only needed in barcode mode; keeping it detached during
        // LiDAR food scanning avoids AVFoundation ISP conflicts with depth streaming.
        metadataOutput.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
        if !foodMode && session.canAddOutput(metadataOutput) {
            session.addOutput(metadataOutput)
            let desired: [AVMetadataObject.ObjectType] = [.ean8, .ean13, .upce, .code128]
            let supported = desired.filter { metadataOutput.availableMetadataObjectTypes.contains($0) }
            metadataOutput.metadataObjectTypes = supported
        }

        videoDataOutput.alwaysDiscardsLateVideoFrames = true
        // Native bi-planar 420f avoids ISP BGRA conversion (~60% lower memory bandwidth) and binds zero-copy to Metal
        videoDataOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        if !liveVideoStreamDisabled && session.canAddOutput(videoDataOutput) {
            session.addOutput(videoDataOutput)
            videoDataOutput.setSampleBufferDelegate(self, queue: videoQueue)
        }

        // Depth data output is attached dynamically inside selectLensLocked() ONLY when
        // builtInLiDARDepthCamera is active in food mode, never during initial session bring-up.
        depthDataOutput.isFilteringEnabled = true
        depthDataOutput.alwaysDiscardsLateDepthData = true
        depthDataOutput.setDelegate(self, callbackQueue: depthQueue)

        session.commitConfiguration()

        self.videoDevice = device
        let hasUltraWide = device.deviceType == .builtInTripleCamera || device.deviceType == .builtInDualWideCamera
        let switchFactor: CGFloat = if hasUltraWide, let first = device.virtualDeviceSwitchOverVideoZoomFactors.first {
            CGFloat(truncating: first)
        } else {
            1.0
        }
        self.switchOverZoom = switchFactor

        // Start cleanly at 1x wide-angle lens
        if #available(iOS 17, *),
           let sensor = AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back) {
            depthInput = try? AVCaptureDeviceInput(device: sensor)
        }
        selectLensLocked()

        DispatchQueue.main.async {
            self.supportsUltraWide = hasUltraWide
            self.hasTorchOrFlash = device.hasFlash
            self.lidarAvailable = self.lidarAvailable || self.depthInput != nil
        }

        return true
    }

    func setFoodMode(_ enabled: Bool) {
        bufferLock.withLock {
            lockedFoodMode = enabled
            if !enabled {
                latestLiveDepthTime = 0
                latestGeometry = nil
                lastSaliencyTime = 0
                hasMotionSig = false
            }
        }
        if !enabled {
            depthQueue.async { [weak self] in self?.depthClusterer.reset() }
            realityRenderer?.resetState(clearDrawable: true)
        }
        sessionQueue.async { [weak self] in
            guard let self, self.foodMode != enabled else { return }
            self.foodMode = enabled
            self.syncCameraEngineLocked()
        }
    }

    private static func isMultiCameraStereoDevice(_ device: AVCaptureDevice?) -> Bool {
        guard let type = device?.deviceType else { return false }
        return type == .builtInTripleCamera || type == .builtInDualWideCamera || type == .builtInDualCamera
    }

    // Standard 1x meal shots use LiDAR on Pro iPhones and invisible multi-camera
    // hardware stereo depth on Dual/Triple-camera iPhones. Preserve the virtual
    // multi-lens camera for barcode focus and optical zoom presets.
    private func selectLensLocked() {
        guard pendingPhoto == nil else {
            lensChangePending = true
            return
        }
        lensChangePending = false
        guard let standardInput,
              let current = session.inputs.first as? AVCaptureDeviceInput else { return }
        let target = foodMode && currentPreset == 1 ? depthInput ?? standardInput : standardInput
        let wantsStereoDepth = depthInput == nil && foodMode && currentPreset == 1 &&
            Self.isMultiCameraStereoDevice(target.device)
        let wantsLiveLiDAR = !liveDepthStreamDisabled && target === depthInput && foodMode && currentPreset == 1
        let wantsMetadata = !foodMode

        session.beginConfiguration()

        // Detach depthDataOutput BEFORE swapping inputs so AVFoundation never sees an orphaned depth connection
        if !wantsLiveLiDAR && session.outputs.contains(depthDataOutput) {
            session.removeOutput(depthDataOutput)
        }
        // Detach barcode metadata output in food mode so LiDAR depth streaming doesn't hit ISP output limits
        if !wantsMetadata && session.outputs.contains(metadataOutput) {
            session.removeOutput(metadataOutput)
        }

        if current !== target {
            if photoOutput.isDepthDataDeliveryEnabled { photoOutput.isDepthDataDeliveryEnabled = false }
            session.removeInput(current)
            if session.canAddInput(target) {
                session.addInput(target)
            }
            if !session.inputs.contains(where: { $0 === target }) ||
                (target === depthInput && !photoOutput.isDepthDataDeliverySupported) {
                if session.inputs.contains(where: { $0 === target }) { session.removeInput(target) }
                if session.canAddInput(current) { session.addInput(current) }
                if target === depthInput { depthInput = nil }
            }
            if session.inputs.contains(where: { $0 === depthInput }), photoOutput.isDepthDataDeliverySupported {
                photoOutput.isDepthDataDeliveryEnabled = true
            }
        } else if depthInput == nil {
            let shouldEnable = wantsStereoDepth && photoOutput.isDepthDataDeliverySupported
            if photoOutput.isDepthDataDeliveryEnabled != shouldEnable {
                photoOutput.isDepthDataDeliveryEnabled = shouldEnable
            }
        }

        // Re-attach barcode metadata output when in barcode/circle mode
        if wantsMetadata && !session.outputs.contains(metadataOutput) && session.canAddOutput(metadataOutput) {
            session.addOutput(metadataOutput)
            let desired: [AVMetadataObject.ObjectType] = [.ean8, .ean13, .upce, .code128]
            let supported = desired.filter { metadataOutput.availableMetadataObjectTypes.contains($0) }
            metadataOutput.metadataObjectTypes = supported
        }

        // Attach live depthDataOutput ONLY on active builtInLiDARDepthCamera with a lightweight compatible depth format
        let hasActiveLiDARInput = session.inputs.contains(where: { $0 === depthInput })
        if wantsLiveLiDAR && hasActiveLiDARInput {
            if let lidarDevice = depthInput?.device {
                Self.configureLightweightDepthFormat(for: lidarDevice)
            }
            if !session.outputs.contains(depthDataOutput) && session.canAddOutput(depthDataOutput) {
                session.addOutput(depthDataOutput)
                depthDataOutput.connection(with: .depthData)?.isEnabled = true
            }
        }

        session.commitConfiguration()

        if let activeInput = session.inputs.first as? AVCaptureDeviceInput {
            videoDevice = activeInput.device
            let isLiDAR = activeInput.device.deviceType == .builtInLiDARDepthCamera && photoOutput.isDepthDataDeliveryEnabled
            DispatchQueue.main.async { self.lidarActive = isLiDAR }
            applyZoomFactorLocked(device: activeInput.device, displayPreset: currentPreset)
        }
    }

    private static func configureLightweightDepthFormat(for device: AVCaptureDevice) {
        // Prefer DepthFloat16 first: half memory bandwidth (~150 KB/frame) and native zero-conversion Metal r16Float!
        let preferredTypes: [OSType] = [
            kCVPixelFormatType_DepthFloat16,
            kCVPixelFormatType_DepthFloat32,
            kCVPixelFormatType_DisparityFloat16,
            kCVPixelFormatType_DisparityFloat32
        ]
        let formats = device.activeFormat.supportedDepthDataFormats
        guard !formats.isEmpty else { return }
        let chosen = formats.min { a, b in
            let pa = preferredTypes.firstIndex(of: CMFormatDescriptionGetMediaSubType(a.formatDescription)) ?? 99
            let pb = preferredTypes.firstIndex(of: CMFormatDescriptionGetMediaSubType(b.formatDescription)) ?? 99
            if pa != pb { return pa < pb }
            let wa = CMVideoFormatDescriptionGetDimensions(a.formatDescription).width
            let wb = CMVideoFormatDescriptionGetDimensions(b.formatDescription).width
            return wa < wb
        }
        guard let chosen else { return }
        do {
            try device.lockForConfiguration()
            device.activeDepthDataFormat = chosen
            device.unlockForConfiguration()
        } catch {
            // Keep default active depth format if lock fails
        }
    }

    func setZoomPreset(_ preset: Double) {
        let (prevPreset, isFood): (Double, Bool) = bufferLock.withLock {
            let prev = lockedZoomPreset
            lockedZoomPreset = preset
            return (prev, lockedFoodMode)
        }
        let staysInARKit = lidarAvailable && isFood && !isBarcodeModeActive && prevPreset >= 1.0 && preset >= 1.0
        if !staysInARKit {
            bufferLock.withLock {
                latestLiveDepthTime = 0
                latestGeometry = nil
                lastSaliencyTime = 0
                hasMotionSig = false
            }
            depthQueue.async { [weak self] in self?.depthClusterer.reset() }
            videoQueue.async { [weak self] in self?.odometry.reset() }
            realityRenderer?.resetState(clearDrawable: true)
        }
        DispatchQueue.main.async {
            self.activeZoomPreset = preset
        }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.currentPreset = preset
            self.syncCameraEngineLocked()
        }
    }

    private func applyZoomFactorLocked(device: AVCaptureDevice, displayPreset: Double) {
        // The UI's supportsUltraWide flag is published after configuration.
        // Use the device switch point already available on this queue.
        let rawFactor = CGFloat(displayPreset) * (device.deviceType == .builtInLiDARDepthCamera ? 1 : switchOverZoom)
        let clamped = min(
            max(rawFactor, device.minAvailableVideoZoomFactor),
            min(device.maxAvailableVideoZoomFactor, 8.0)
        )
        do {
            try device.lockForConfiguration()
            device.ramp(toVideoZoomFactor: clamped, withRate: 12.0)
            device.unlockForConfiguration()
        } catch {
            // Ignore configuration lock race
        }
    }

    func cycleFlash() {
        flashSetting = flashSetting.next
    }

    func capturePhoto(captureHighResDebug: Bool = false, completion: @escaping (UIImage?, CameraSample?, UIImage?) -> Void) {
        guard !isCapturing else { return }
        isCapturing = true
        let requestedFlash = flashSetting.avFlashMode

        sessionQueue.async { [weak self] in
            guard let self else { return }
            #if !targetEnvironment(simulator) && canImport(ARKit)
            if self.arKitRunning {
                self.captureFromARSessionLocked(completion: completion)
                return
            }
            #endif
            guard self.isConfigured, self.session.isRunning else {
                DispatchQueue.main.async { self.isCapturing = false; completion(nil, nil, nil) }
                return
            }
            let settings = AVCapturePhotoSettings()
            let isLiDARDevice = self.videoDevice?.deviceType == .builtInLiDARDepthCamera
            let isStereoDevice = Self.isMultiCameraStereoDevice(self.videoDevice)
            let canCaptureDepth = self.foodMode && self.currentPreset == 1 && requestedFlash == .off &&
                self.photoOutput.isDepthDataDeliveryEnabled && (isLiDARDevice || isStereoDevice)
            let depthNote: String
            if canCaptureDepth {
                settings.isDepthDataDeliveryEnabled = true
                settings.embedsDepthDataInPhoto = captureHighResDebug
                depthNote = isLiDARDevice ? "LiDAR 1× depth requested" : "Dual-camera 1× hardware stereo depth requested"
            } else if self.depthInput == nil && !isStereoDevice {
                depthNote = "Single-camera iPhone (RGB + optics path)"
            } else if !self.foodMode {
                depthNote = "Depth disabled outside Food mode"
            } else if self.currentPreset != 1 {
                depthNote = String(format: "Depth disabled at %.1f× zoom (requires 1×)", self.currentPreset)
            } else if requestedFlash != .off {
                depthNote = "Depth disabled when flash is On or Auto"
            } else {
                depthNote = "Hardware depth delivery unavailable"
            }
            self.pendingPhoto = (settings.uniqueID, completion)
            self.pendingDepthNote = depthNote
            if self.photoOutput.supportedFlashModes.contains(requestedFlash) {
                settings.flashMode = requestedFlash
            }
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }
}

extension CameraSessionController: AVCapturePhotoCaptureDelegate {
    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        let fileData = error == nil ? photo.fileDataRepresentation() : nil
        let meter = error == nil ? PortionMeter.from(photo.depthData) : nil
        let stereoLayers = (error == nil && meter == nil)
            ? CameraSample.relativeLayersFromLive(photo.depthData, metadata: photo.metadata)
            : nil
        let isLiDARActive = self.videoDevice?.deviceType == .builtInLiDARDepthCamera
        let sample: CameraSample?
        if error == nil {
            let origin: CameraSample.CaptureOrigin
            let note: String?
            if meter != nil {
                origin = isLiDARActive ? .lidarCamera : .dualCameraStereo
                note = isLiDARActive
                    ? "LiDAR 1× absolute depth captured (80×60)"
                    : "Dual-camera stereo 1× absolute depth captured (80×60)"
            } else if stereoLayers != nil {
                origin = .dualCameraStereo
                note = "Dual-camera stereo 1× relative depth layers (4×4)"
            } else if photo.depthData != nil {
                origin = .none
                note = isLiDARActive
                    ? "LiDAR depth rejected (accuracy/quality check)"
                    : "Stereo depth rejected (accuracy/quality check)"
            } else {
                origin = .none
                note = nil
            }
            var built = CameraSample(
                metadata: photo.metadata,
                depth: meter,
                layers: stereoLayers,
                captureOrigin: origin,
                depthDiagnosticNote: note,
                principalPointOffset: PortionMeter.principalOffset(from: photo.depthData)
            )
            if meter != nil {
                built.hiResDepth = PortionMeter.highRes(from: photo.depthData)
            }
            if let fileData {
                built.rawDebugCapture = DebugRawCapture.fromAVCapturePhoto(
                    fileData: fileData, metadata: photo.metadata, depthData: photo.depthData
                )
            }
            sample = built
        } else {
            sample = nil
        }
        finishPhoto(id: photo.resolvedSettings.uniqueID,
                    data: fileData,
                    measurement: sample)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor settings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        finishPhoto(id: settings.uniqueID, data: nil)
    }

    private func finishPhoto(id: Int64, data: Data?, measurement: CameraSample? = nil) {
        sessionQueue.async { [weak self] in
            guard let self, let pending = self.pendingPhoto, pending.id == id else { return }
            self.pendingPhoto = nil
            let fallbackNote = self.pendingDepthNote
            self.pendingDepthNote = nil
            var finalMeasurement = measurement
            if finalMeasurement?.depth == nil && (finalMeasurement?.depthDiagnosticNote ?? "").isEmpty,
               let fallbackNote, !fallbackNote.isEmpty {
                if finalMeasurement == nil {
                    finalMeasurement = CameraSample(metadata: [:], depth: nil, captureOrigin: .none,
                                                    depthDiagnosticNote: fallbackNote)
                } else {
                    finalMeasurement?.depthDiagnosticNote = fallbackNote
                }
            }
            if self.lensChangePending { self.selectLensLocked() }
            let parallax = self.bestParallaxFrame()
            Task { @MainActor in
                let image: UIImage? = if let data { await MacroScanAPI.decodePhoto(data) } else { nil }
                self.isCapturing = false
                pending.completion(image, finalMeasurement, parallax)
            }
        }
    }
}

extension CameraSessionController: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard active, !isBarcodeModeActive else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let now = CACurrentMediaTime()

        let rawW = CVPixelBufferGetWidth(pixelBuffer)
        let rawH = CVPixelBufferGetHeight(pixelBuffer)
        guard rawW > 0, rawH > 0 else { return }
        let uprightAspect: Float = rawW > rawH
            ? Float(rawH) / Float(rawW)
            : Float(rawW) / Float(rawH)

        // 1. Live 6-DoF world pose (3-DoF hardware gyro attitude + 0.07 ms gyro-gated visual-LiDAR translation)
        //    so dense micro-dots stay physically bolted onto static objects with zero drift or sliding!
        let pose = currentWorldPose()
        let liveBasis = pose?.basis
        let (depthSnap, tanSnap): ([Float]?, SIMD2<Float>) = bufferLock.withLock {
            let snapshot = latestGeometry?.matched(to: now, synchronized: false)
            return (snapshot?.zMM, snapshot?.tanHalfFOV ?? SIMD2<Float>(0.555, 0.74))
        }
        let camPosW: SIMD3<Float>
        if let pose {
            camPosW = odometry.update(
                videoPixelBuffer: pixelBuffer,
                worldBasis: pose.basis,
                tanHalfFOV: tanSnap,
                depthGridZ: depthSnap,
                depthGridW: LiveDepthAnalysis.maskWidth,
                depthGridH: LiveDepthAnalysis.maskHeight,
                gyroRateMag: pose.gyroRate
            )
        } else {
            camPosW = .zero
        }

        // 2. The ultra-wide preview uses gravity-plane depth on the same live Metal surface.
        let isUltraWide: Bool = bufferLock.withLock { lockedZoomPreset < 0.95 && lockedFoodMode }
        realityRenderer?.renderFrame(
            videoPixelBuffer: pixelBuffer,
            now: now,
            liveWorldBasis: liveBasis,
            cameraPosWorld: camPosW,
            zoomScale: 1.0,
            synthesizeWideDepth: isUltraWide,
            wideTanHalfFOV: isUltraWide ? SIMD2<Float>(0.88, 1.18) : nil
        )

        scheduleThumbWork(
            pixelBuffer: pixelBuffer,
            rawW: rawW,
            rawH: rawH,
            uprightAspect: uprightAspect,
            now: now
        )
    }

    private func scheduleThumbWork(
        pixelBuffer: CVPixelBuffer,
        rawW: Int,
        rawH: Int,
        uprightAspect: Float,
        now: TimeInterval,
        minParallaxInterval: TimeInterval = 0.40,
        minSaliencyInterval: TimeInterval = 0.55,
        synchronizedDepth: Bool = false
    ) {
        // Check if parallax snapshot, motion-gated CalorieMap2026 density,
        // or RGB-only Vision fallback is due
        let thermalOk = ProcessInfo.processInfo.thermalState != .serious &&
                        ProcessInfo.processInfo.thermalState != .critical
        let (wantParallax, wantSaliency, wantVisionFallback): (Bool, Bool, Bool) = bufferLock.withLock {
            latestVideoUprightAspect = uprightAspect
            let needParallax = (now - lastParallaxTime) >= minParallaxInterval
            if needParallax { lastParallaxTime = now }

            let hasFreshLiDAR = (now - latestLiveDepthTime) <= 0.85
            let salElapsed = now - lastSaliencyTime
            let visElapsed = now - lastVisionFallbackTime

            // Only run the 0.005 ms Y-plane motion probe when a neural update window is open
            var moved = false
            var checkedMotion = false
            func checkMoved() -> Bool {
                if !checkedMotion {
                    moved = Self.checkYPlaneMotion(pixelBuffer, prev: &prevMotionSig, hasPrev: &hasMotionSig)
                    checkedMotion = true
                }
                return moved
            }

            // Refresh more often while reframing. Keep at most one Core ML pass in flight.
            var needSal = false
            // During a brief cluster loss the mask may still be held on screen.
            // Wait for the next valid pair instead of replacing a registered
            // estimate with an RGB-only prediction pinned to the screen.
            let waitingForPair = synchronizedDepth && hasFreshLiDAR &&
                (latestGeometry?.capturedAt != now || latestGeometry?.projection == nil)
            if thermalOk && !saliencyInFlight && !waitingForPair {
                if lastSaliencyTime == 0 || (salElapsed >= minSaliencyInterval && checkMoved()) || salElapsed >= 1.8 {
                    needSal = true
                    saliencyInFlight = true
                    lastSaliencyTime = now
                }
            }

            // Vision foreground mask ONLY on non-LiDAR iPhones or 0.5×/2× zoom (0% ANE on 1× LiDAR!)
            var needVision = false
            if !hasFreshLiDAR && thermalOk && !visionFallbackInFlight {
                if visElapsed >= 0.45 && (checkMoved() || visElapsed >= 1.40) {
                    needVision = true
                    visionFallbackInFlight = true
                    lastVisionFallbackTime = now
                }
            }
            return (needParallax, needSal, needVision)
        }

        guard wantParallax || wantSaliency || wantVisionFallback else { return }

        // Render ONE tiny 384 px image shared across parallax / CalorieMap2026 density / RGB-only Vision
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer).oriented(rawW > rawH ? .right : .up)
        let extent = ciImage.extent
        guard extent.width > 0, extent.height > 0 else {
            bufferLock.withLock {
                if wantSaliency { saliencyInFlight = false }
                if wantVisionFallback { visionFallbackInFlight = false }
            }
            return
        }
        let scale = 384.0 / max(extent.width, extent.height)
        let scaled = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = ciContext.createCGImage(scaled, from: scaled.extent) else {
            bufferLock.withLock {
                if wantSaliency { saliencyInFlight = false }
                if wantVisionFallback { visionFallbackInFlight = false }
            }
            return
        }
        let thumbImage = UIImage(cgImage: cg)

        if wantParallax {
            bufferLock.withLock {
                preShutterFrames.append((time: now, image: thumbImage))
                preShutterFrames = preShutterFrames.filter { now - $0.time <= 0.85 }
                if preShutterFrames.count > 3 {
                    preShutterFrames.removeFirst(preShutterFrames.count - 3)
                }
            }
        }

        if wantSaliency {
            // ARKit supplies RGB and depth together. Never pair a new AR frame with
            // the previous frame's depth. AVFoundation delivers them independently.
            let geometry = bufferLock.withLock {
                latestGeometry?.matched(to: now, synchronized: synchronizedDepth)
            }
            Task.detached(priority: .utility) { [weak self] in
                defer {
                    self?.bufferLock.withLock { self?.saliencyInFlight = false }
                }
                guard let self, self.active, !self.isBarcodeModeActive else { return }
                let liveGeo6Snap = geometry?.geo6
                guard let dense = await PortionNeuralEstimator.shared.liveDenseCalorieField(
                    from: thumbImage, liveGeo6: liveGeo6Snap
                ) else { return }
                self.realityRenderer?.updateLiveDenseCalorieField(
                    dense, reference: thumbImage.cgImage, timestamp: now, geometry: liveGeo6Snap == nil ? nil : geometry
                )
            }
        }

        if wantVisionFallback {
            let maskW = 180
            let maskH = max(120, min(320, Int((Double(maskW) / Double(max(0.25, uprightAspect))).rounded())))
            fallbackQueue.async { [weak self] in
                defer {
                    self?.bufferLock.withLock { self?.visionFallbackInFlight = false }
                }
                guard let self, self.active, !self.isBarcodeModeActive else { return }
                let bytes = Self.extractVisionMaskBytes(from: thumbImage, width: maskW, height: maskH)
                self.realityRenderer?.updateVisionFallbackMask(bytes, width: maskW, height: maskH, timestamp: CACurrentMediaTime())
            }
        }
    }

    /// Ultra-cheap 16×12 Y-plane motion detector (< 0.005 ms) so RGB-only Vision fallback sleeps at 0.8 Hz when still.
    private static func checkYPlaneMotion(_ pb: CVPixelBuffer, prev: inout [UInt8], hasPrev: inout Bool) -> Bool {
        guard CVPixelBufferLockBaseAddress(pb, .readOnly) == kCVReturnSuccess else { return true }
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let isPlanar = CVPixelBufferGetPlaneCount(pb) >= 2
        let w = isPlanar ? CVPixelBufferGetWidthOfPlane(pb, 0) : CVPixelBufferGetWidth(pb)
        let h = isPlanar ? CVPixelBufferGetHeightOfPlane(pb, 0) : CVPixelBufferGetHeight(pb)
        let bpr = isPlanar ? CVPixelBufferGetBytesPerRowOfPlane(pb, 0) : CVPixelBufferGetBytesPerRow(pb)
        guard w >= 16, h >= 12,
              let base = isPlanar ? CVPixelBufferGetBaseAddressOfPlane(pb, 0) : CVPixelBufferGetBaseAddress(pb) else {
            return true
        }
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        let stepX = isPlanar ? 1 : 4
        var sad = 0
        var idx = 0
        for gy in 0..<12 {
            let sy = (gy * h) / 12
            let row = ptr.advanced(by: sy * bpr)
            for gx in 0..<16 {
                let sx = ((gx * w) / 16) * stepX
                let v = row[sx]
                if hasPrev {
                    sad += abs(Int(v) - Int(prev[idx]))
                }
                prev[idx] = v
                idx += 1
            }
        }
        if !hasPrev {
            hasPrev = true
            return true
        }
        return (sad / 192) >= 7
    }

    /// Extracts an 8-bit foreground instance mask using a shared GPU CIContext (zero per-call context creation).
    private static func extractVisionMaskBytes(
        from image: UIImage,
        width: Int,
        height: Int,
        rawZMM: [Float]? = nil
    ) -> [UInt8]? {
        guard #available(iOS 17.0, *), let cg = image.cgImage else { return nil }
        let req = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do {
            try handler.perform([req])
            guard let obs = req.results?.first, !obs.allInstances.isEmpty else { return nil }
            let selected = selectForegroundInstances(
                observation: obs,
                overlayWidth: width,
                overlayHeight: height,
                rawZMM: rawZMM
            )
            guard !selected.isEmpty else { return nil }
            let maskBuf = try obs.generateScaledMaskForImage(forInstances: selected, from: handler)
            let ci = CIImage(cvPixelBuffer: maskBuf)
            let sx = CGFloat(width) / max(1, ci.extent.width)
            let sy = CGFloat(height) / max(1, ci.extent.height)
            let scaled = ci.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            var bytes = [UInt8](repeating: 0, count: width * height)
            sharedVisionCIContext.render(
                scaled,
                toBitmap: &bytes,
                rowBytes: width,
                bounds: CGRect(x: 0, y: 0, width: width, height: height),
                format: .R8,
                colorSpace: nil
            )
            return bytes
        } catch {
            return nil
        }
    }

    /// Selects ONLY the closest central foreground food subject(s) from Apple Vision's instance mask,
    /// rejecting background furniture, monitors, people, and far table objects using metric LiDAR
    /// distance (when available) + center-frame focus geometry. Used by still-photo Debug Inspector.
    static func extractVisionMask(
        from image: UIImage,
        width: Int,
        height: Int,
        rawZMM: [Float]? = nil
    ) -> [Float]? {
        guard let bytes = extractVisionMaskBytes(from: image, width: width, height: height, rawZMM: rawZMM) else {
            return nil
        }
        let inv: Float = 1.0 / 255.0
        return bytes.map { Float($0) * inv }
    }

    @available(iOS 17.0, *)
    private static func selectForegroundInstances(
        observation obs: VNInstanceMaskObservation,
        overlayWidth: Int,
        overlayHeight: Int,
        rawZMM: [Float]?
    ) -> IndexSet {
        let all = obs.allInstances
        let pb = obs.instanceMask
        let mw = CVPixelBufferGetWidth(pb)
        let mh = CVPixelBufferGetHeight(pb)
        guard mw > 0, mh > 0, CVPixelBufferLockBaseAddress(pb, .readOnly) == kCVReturnSuccess else {
            return all
        }
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return all }
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        struct InstStats {
            var count = 0
            var sumX = 0.0
            var sumY = 0.0
            var centerHits = 0
            var topEdgeHits = 0
            var depths: [Float] = []
        }

        let hasDepth = rawZMM?.count == overlayWidth * overlayHeight
        var stats: [Int: InstStats] = [:]
        let stepY = max(1, mh / 96)
        let stepX = max(1, mw / 72)

        for y in stride(from: 0, to: mh, by: stepY) {
            let ny = Double(y) / Double(mh)
            let inCY = ny >= 0.18 && ny <= 0.88
            let isTop = ny < 0.07
            let rowPtr = ptr.advanced(by: y * bpr)
            let ozY = min(overlayHeight - 1, Int(ny * Double(overlayHeight)))
            let ozRow = ozY * overlayWidth
            for x in stride(from: 0, to: mw, by: stepX) {
                let id = Int(rowPtr[x])
                guard id > 0 else { continue }
                let nx = Double(x) / Double(mw)
                var s = stats[id] ?? InstStats()
                s.count += 1
                s.sumX += nx
                s.sumY += ny
                if inCY && nx >= 0.14 && nx <= 0.86 { s.centerHits += 1 }
                if isTop { s.topEdgeHits += 1 }
                if hasDepth, let zArr = rawZMM {
                    let ozX = min(overlayWidth - 1, Int(nx * Double(overlayWidth)))
                    let z = zArr[ozRow + ozX]
                    if z >= 120 && z <= 2200 { s.depths.append(z) }
                }
                stats[id] = s
            }
        }

        struct Candidate {
            let id: Int
            let cx: Double
            let cy: Double
            let area: Int
            let centerOverlap: Double
            let topFrac: Double
            let medianZ: Float?
            let score: Double
        }

        var candidates: [Candidate] = []
        for id in all {
            guard var s = stats[id], s.count >= 8 else { continue }
            let cx = s.sumX / Double(s.count)
            let cy = s.sumY / Double(s.count)
            let centerOverlap = Double(s.centerHits) / Double(s.count)
            let topFrac = Double(s.topEdgeHits) / Double(s.count)

            // Reject background items perched at the top edge or completely outside the food framing zone
            guard centerOverlap >= 0.12, cy >= 0.18, topFrac < 0.28 else { continue }

            var medZ: Float? = nil
            if s.depths.count >= 6 {
                s.depths.sort()
                // Use 35th percentile so near food face wins over background bleed at object borders
                medZ = s.depths[Int(Double(s.depths.count - 1) * 0.35)]
            }
            // Hard metric gate: food held/plated for scanning is never > 88 cm away
            if hasDepth {
                guard let z = medZ, z >= 120 && z <= 880 else { continue }
            }

            let distCenter = hypot(cx - 0.5, cy - 0.54)
            let depthBonus = medZ.map { max(0.2, 1.35 - Double($0) / 750.0) } ?? 1.0
            let score = centerOverlap * sqrt(Double(s.count)) * max(0.2, 1.0 - distCenter) * (1.0 - 0.65 * topFrac) * depthBonus
            candidates.append(Candidate(
                id: id, cx: cx, cy: cy, area: s.count,
                centerOverlap: centerOverlap, topFrac: topFrac,
                medianZ: medZ, score: score
            ))
        }

        guard !candidates.isEmpty else { return IndexSet() }

        var chosen = IndexSet()
        if hasDepth {
            // Anchor to the closest central foreground subject and keep co-planar table items within +140 mm
            let central = candidates.filter { $0.centerOverlap >= 0.25 }
            let anchorPool = central.isEmpty ? candidates : central
            guard let nearestZ = anchorPool.compactMap(\.medianZ).min() else { return IndexSet() }
            for c in candidates {
                if let z = c.medianZ, z <= nearestZ + 140.0 {
                    chosen.insert(c.id)
                }
            }
        } else {
            // RGB-only fallback: keep the primary centered foreground subject + closely adjacent table items
            let sorted = candidates.sorted { $0.score > $1.score }
            let primary = sorted[0]
            chosen.insert(primary.id)
            for c in sorted.dropFirst() {
                if hypot(c.cx - primary.cx, c.cy - primary.cy) <= 0.28 && c.topFrac < 0.03 && c.centerOverlap >= 0.25 {
                    chosen.insert(c.id)
                }
            }
        }
        return chosen
    }
}

extension CameraSessionController: AVCaptureDepthDataOutputDelegate {
    func depthDataOutput(
        _ output: AVCaptureDepthDataOutput,
        didOutput depthData: AVDepthData,
        timestamp: CMTime,
        connection: AVCaptureConnection
    ) {
        guard active, !isBarcodeModeActive else { return }
        let now = CACurrentMediaTime()
        let videoAspect = bufferLock.withLock { latestVideoUprightAspect }

        // Direct native-format analysis (< 0.08 ms CPU, ZERO depthData.converting, ZERO full-buffer rotation):
        // full 3-DoF world-fixed horizontal tabletop detection + tight 64×84 3D BFS foreground lock!
        let fmt = depthData.depthDataType
        let map = depthData.depthDataMap
        let worldBasis = currentWorldPose()?.basis

        // Exact half-FOV tangents from AVDepthData intrinsics (rotated 90° CW for upright portrait)
        var tanHalfFOV: SIMD2<Float>? = nil
        if let cal = depthData.cameraCalibrationData {
            let ref = cal.intrinsicMatrixReferenceDimensions
            let fx = cal.intrinsicMatrix.columns.0.x
            let fy = cal.intrinsicMatrix.columns.1.y
            if ref.width > 0, ref.height > 0, fx > 1, fy > 1 {
                let tanLandX = Float(ref.width * 0.5) / fx
                let tanLandY = Float(ref.height * 0.5) / fy
                let portraitTanX = ref.width > ref.height ? tanLandY : tanLandX
                let portraitTanY = ref.width > ref.height ? tanLandX : tanLandY
                if (0.28...1.25).contains(portraitTanX), (0.28...1.25).contains(portraitTanY) {
                    tanHalfFOV = SIMD2<Float>(portraitTanX, portraitTanY)
                }
            }
        }

        guard let analysis = depthClusterer.analyze(
            pixelBuffer: map,
            pixelFormat: fmt,
            videoUprightAspect: videoAspect,
            worldBasis: worldBasis,
            tanHalfFOV: tanHalfFOV
        ) else { return }

        realityRenderer?.updateLiveDepth(
            pixelBuffer: map,
            pixelFormat: fmt,
            analysis: analysis,
            clusterMask: depthClusterer.featheredMask,
            timestamp: now
        )
        cacheOverlayDepth(analysis, at: now)
    }

    // Both engines use the same atomic snapshot. All grids are copied on write
    // before the depth queue processes another frame.
    private func cacheOverlayDepth(_ analysis: LiveDepthAnalysis, at time: TimeInterval,
                                   cameraPositionMM: SIMD3<Float>? = nil) {
        let geometry = depthClusterer.overlayGeometry(analysis, at: time, cameraPositionMM: cameraPositionMM)
        bufferLock.withLock {
            latestLiveDepthTime = time
            latestGeometry = geometry
        }
    }
}

#if !targetEnvironment(simulator) && canImport(ARKit)
private final class WeakDisplayLinkTarget: NSObject {
    weak var owner: CameraSessionController?
    init(owner: CameraSessionController) { self.owner = owner }
    @objc func tick() { owner?.arDisplayLinkTick() }
}

extension CameraSessionController {
    private func startARDisplayLink() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active else { return }
            self.arDisplayLink?.invalidate()
            let proxy = WeakDisplayLinkTarget(owner: self)
            let link = CADisplayLink(target: proxy, selector: #selector(WeakDisplayLinkTarget.tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            self.arDisplayLink = link
        }
    }

    private func stopARDisplayLink() {
        if Thread.isMainThread {
            arDisplayLink?.invalidate()
            arDisplayLink = nil
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.arDisplayLink?.invalidate()
                self?.arDisplayLink = nil
            }
        }
    }

    fileprivate func arDisplayLinkTick() {
        guard active, !isBarcodeModeActive else { return }
        let canDispatch: Bool = bufferLock.withLock {
            if arRenderInFlight { return false }
            arRenderInFlight = true
            return true
        }
        guard canDispatch else { return }
        depthQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.bufferLock.withLock { self.arRenderInFlight = false }
            }
            self.renderCurrentARFrameOnARQueue()
        }
    }

    /// Vsync-locked zero-starvation ARKit render tick: pulls `arSession.currentFrame`, renders live 60 fps
    /// viewfinder + 2.1 mm micro-dots + 5 cm tabletop grid + the continuous depth lens, and drops `ARFrame`
    /// immediately so ARKit's camera buffer pool can never stall or freeze.
    private func renderCurrentARFrameOnARQueue() {
        guard active, !isBarcodeModeActive, let frame = arSession.currentFrame else { return }
        let frameTS = frame.timestamp
        let isNew: Bool = bufferLock.withLock {
            if frameTS == lastARFrameTimestamp { return false }
            lastARFrameTimestamp = frameTS
            return true
        }
        guard isNew else { return }

        let now = CACurrentMediaTime()
        let pixelBuffer = frame.capturedImage
        let rawW = CVPixelBufferGetWidth(pixelBuffer)
        let rawH = CVPixelBufferGetHeight(pixelBuffer)
        guard rawW > 0, rawH > 0 else { return }
        let uprightAspect: Float = rawW > rawH
            ? Float(rawH) / Float(rawW)
            : Float(rawW) / Float(rawH)

        // 1. Sub-millimeter Apple ARKit 6-DoF VIO SLAM pose + upright portrait FOV tangents
        let (arBasis, arCamPosMM) = LiveDepthClusterer.arKitWorldBasis(cameraTransform: frame.camera.transform)
        let res = frame.camera.imageResolution
        let fx = frame.camera.intrinsics.columns.0.x
        let fy = frame.camera.intrinsics.columns.1.y
        var tanHalfFOV: SIMD2<Float>? = nil
        if res.width > 0, res.height > 0, fx > 1, fy > 1 {
            let tanLandX = Float(res.width * 0.5) / fx
            let tanLandY = Float(res.height * 0.5) / fy
            let portraitTanX = res.width > res.height ? tanLandY : tanLandX
            let portraitTanY = res.width > res.height ? tanLandX : tanLandY
            if (0.28...1.25).contains(portraitTanX), (0.28...1.25).contains(portraitTanY) {
                tanHalfFOV = SIMD2<Float>(portraitTanX, portraitTanY)
            }
        }

        // 2. Analyze clean smoothedSceneDepth for zero-blink foreground lock & tabletop detection,
        //    The lens samples the full smoothed depth field independently of the cluster mask.
        let hasExactSLAM: Bool
        if case .normal = frame.camera.trackingState {
            hasExactSLAM = true
        } else {
            hasExactSLAM = false
        }

        if let rawDepth = frame.sceneDepth?.depthMap {
            let smoothDepth = frame.smoothedSceneDepth?.depthMap ?? rawDepth
            let smoothFmt = CVPixelBufferGetPixelFormatType(smoothDepth)
            if var analysis = depthClusterer.analyze(
                pixelBuffer: smoothDepth,
                pixelFormat: smoothFmt,
                videoUprightAspect: uprightAspect,
                worldBasis: arBasis,
                tanHalfFOV: tanHalfFOV
            ) {
                // Anchor tabletop height in ARKit's fixed world-Y coordinate (zero jump to floors or cup tops!)
                if hasExactSLAM && analysis.gravityPlaneActive {
                    let measuredWorldTableY = arCamPosMM.y + analysis.tableYMM
                    var fusedWorldY = measuredWorldTableY
                    // Gently blend a large verified horizontal ARPlaneAnchor ONLY if it agrees with LiDAR tabletop (±55 mm)
                    let camFwdW = SIMD3<Float>(arBasis.r.z, arBasis.u.z, arBasis.f.z)
                    let lookXZ = SIMD2<Float>(arCamPosMM.x + camFwdW.x * 450.0, arCamPosMM.z + camFwdW.z * 450.0)
                    var bestPlaneDist: Float = .greatestFiniteMagnitude
                    var bestPlaneY: Float? = nil
                    for anchor in frame.anchors {
                        guard let plane = anchor as? ARPlaneAnchor, plane.alignment == .horizontal else { continue }
                        guard plane.planeExtent.width >= 0.20 && plane.planeExtent.height >= 0.20 else { continue }
                        let py = plane.transform.columns.3.y * 1000.0
                        guard abs(py - measuredWorldTableY) <= 55.0 else { continue }
                        let pxz = SIMD2<Float>(plane.transform.columns.3.x * 1000.0, plane.transform.columns.3.z * 1000.0)
                        let d = simd_length(pxz - lookXZ)
                        if d < bestPlaneDist {
                            bestPlaneDist = d
                            bestPlaneY = py
                        }
                    }
                    if let anchorY = bestPlaneY {
                        fusedWorldY = measuredWorldTableY * 0.72 + anchorY * 0.28
                    }
                    let lockedWorldY: Float = bufferLock.withLock {
                        if let prev = arWorldTableYMM, abs(fusedWorldY - prev) <= 90.0 {
                            let next = prev * 0.85 + fusedWorldY * 0.15
                            arWorldTableYMM = next
                            return next
                        } else {
                            arWorldTableYMM = fusedWorldY
                            return fusedWorldY
                        }
                    }
                    analysis = analysis.withTableYMM(lockedWorldY - arCamPosMM.y)
                }

                realityRenderer?.updateLiveDepth(
                    pixelBuffer: smoothDepth,
                    pixelFormat: smoothFmt,
                    analysis: analysis,
                    clusterMask: depthClusterer.featheredMask,
                    timestamp: now
                )
                cacheOverlayDepth(analysis, at: now, cameraPositionMM: hasExactSLAM ? arCamPosMM : nil)
            }
        }

        // 3. Zero-copy 60 fps Metal render: main live camera + clean tabletop plane + food micro-dots + live depth lens
        //    Smooth GPU zoomScale keeps 1× and 2× 100% unified inside ARKit with full LiDAR & 0 ms switch latency!
        let arZoom: Float = bufferLock.withLock { Float(max(1.0, lockedZoomPreset)) }
        realityRenderer?.renderFrame(
            videoPixelBuffer: pixelBuffer,
            now: now,
            liveWorldBasis: arBasis,
            cameraPosWorld: arCamPosMM,
            drawVideoBackground: true,
            hasExactSpatialAnchors: hasExactSLAM,
            zoomScale: arZoom
        )

        // 4. Lightweight low-frequency parallax + CalorieMap2026 density after presentation
        scheduleThumbWork(
            pixelBuffer: pixelBuffer,
            rawW: rawW,
            rawH: rawH,
            uprightAspect: uprightAspect,
            now: now,
            minParallaxInterval: 0.70,
            minSaliencyInterval: 0.40,
            synchronizedDepth: true
        )
    }

    private func captureFromARSessionLocked(completion: @escaping (UIImage?, CameraSample?, UIImage?) -> Void) {
        let fallbackFrame = arSession.currentFrame
        arSession.captureHighResolutionFrame { [weak self] hiResFrame, _ in
            guard let self else { return }
            let frame = hiResFrame ?? fallbackFrame
            guard let frame else {
                DispatchQueue.main.async {
                    self.isCapturing = false
                    completion(nil, nil, nil)
                }
                return
            }

            let pb = frame.capturedImage
            let rawW = CVPixelBufferGetWidth(pb)
            let rawH = CVPixelBufferGetHeight(pb)
            let zoom: Double = self.bufferLock.withLock { max(1.0, self.lockedZoomPreset) }
            let full = CIImage(cvPixelBuffer: pb).oriented(rawW > rawH ? .right : .up)
            var ci = full
            if zoom >= 1.5 {
                let ext = ci.extent
                let cw = ext.width / CGFloat(zoom)
                let ch = ext.height / CGFloat(zoom)
                let cropRect = CGRect(
                    x: ext.midX - cw * 0.5,
                    y: ext.midY - ch * 0.5,
                    width: cw,
                    height: ch
                ).integral
                ci = ci.cropped(to: cropRect)
            }
            let image: UIImage? = self.ciContext.createCGImage(ci, from: ci.extent).map { UIImage(cgImage: $0) }

            let depthFrame = frame.sceneDepth != nil ? frame : (fallbackFrame ?? frame)
            let meter = zoom < 1.5 ? Self.portionMeter(fromARFrame: depthFrame) : nil
            let exifOrientation = rawW > rawH ? 6 : 1
            let meta: [String: Any] = [kCGImagePropertyOrientation as String: exifOrientation]
            var sample = CameraSample(
                metadata: meta,
                depth: meter,
                captureOrigin: meter != nil ? .lidarCamera : .none,
                depthDiagnosticNote: zoom >= 1.5
                    ? "ARKit 2× optical crop + LiDAR depth captured"
                    : (meter != nil ? "ARKit LiDAR 1× absolute depth captured (256×192)" : "ARKit frame captured without LiDAR depth")
            )
            sample.hiResDepth = Self.hiResDepthFrame(fromARFrame: depthFrame, zoom: Float(zoom))
            if let original = zoom >= 1.5 ? self.ciContext.createCGImage(full, from: full.extent) : image?.cgImage {
                let buffer = depthFrame.sceneDepth?.depthMap
                let w = buffer.map { CVPixelBufferGetWidth($0) } ?? 0
                let h = buffer.map { CVPixelBufferGetHeight($0) } ?? 0
                let native = buffer.flatMap { DebugRawCapture.copyFloatDepth($0) }
                let confidence = depthFrame.sceneDepth?.confidenceMap.flatMap { map -> Data? in
                    guard CVPixelBufferGetWidth(map) == w, CVPixelBufferGetHeight(map) == h else { return nil }
                    return DebugRawCapture.copyConfidence(map)
                }
                // Relative transform only. Avoid recording a world-space pose.
                let pose = frame.camera.transform.inverse * depthFrame.camera.transform
                let k = depthFrame.camera.intrinsics
                let rgbK = frame.camera.intrinsics
                let ref = depthFrame.camera.imageResolution
                let calibration: [String: Any] = [
                    "source": "ARKit", "nativeWidth": w, "nativeHeight": h,
                    "rawFloat32Format": "little-endian Float32 meters in sensor order",
                    "depthOrientation": exifOrientation, "photoUpright": true,
                    "sensorPixels": [rawW, rawH], "depthReferencePixels": [ref.width, ref.height],
                    "depthReferenceFxFyCxCy": [k.columns.0.x, k.columns.1.y, k.columns.2.x, k.columns.2.y],
                    "photoFxFyCxCy": [rgbK.columns.0.x, rgbK.columns.1.y, rgbK.columns.2.x, rgbK.columns.2.y],
                    "depthToPhotoColumnMajor": (0..<4).flatMap { column in (0..<4).map { row in pose[column][row] } },
                    "depthTimeOffsetSeconds": depthFrame.timestamp - frame.timestamp,
                    "zoom": zoom, "uprightCropXYWHBottomLeft": [ci.extent.minX, ci.extent.minY, ci.extent.width, ci.extent.height]
                ]
                sample.arArchive = ARScanFrame(image: original, depth: native, confidence: confidence, width: w, height: h,
                    orientation: exifOrientation, calibration: DebugRawCapture.encodeJSONObject(calibration))
            }
            let parallax = self.bestParallaxFrame()
            DispatchQueue.main.async {
                self.isCapturing = false
                completion(image, sample, parallax)
            }
        }
    }

    private static func hiResDepthFrame(fromARFrame frame: ARFrame, zoom: Float = 1.0) -> PortionMeter.HighResFrame? {
        guard let depthPB = frame.sceneDepth?.depthMap else { return nil }
        let srcW = CVPixelBufferGetWidth(depthPB)
        let srcH = CVPixelBufferGetHeight(depthPB)
        guard srcW >= 32, srcH >= 24,
              CVPixelBufferLockBaseAddress(depthPB, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(depthPB, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(depthPB) else { return nil }

        let strideF = CVPixelBufferGetBytesPerRow(depthPB) / MemoryLayout<Float>.size
        let ptr = base.assumingMemoryBound(to: Float.self)
        let zScale = max(Float(1.0), zoom)
        let cropW = max(32, Int((Float(srcW) / zScale).rounded()))
        let cropH = max(24, Int((Float(srcH) / zScale).rounded()))
        let x0 = (srcW - cropW) / 2
        let y0 = (srcH - cropH) / 2
        var distances = [Float](repeating: 0, count: cropW * cropH)
        var validCount = 0
        for y in 0..<cropH {
            let sRow = (y0 + y) * strideF
            let dRow = y * cropW
            for x in 0..<cropW {
                let meters = ptr[sRow + x0 + x]
                if meters.isFinite && meters >= 0.12 && meters <= 2.80 {
                    distances[dRow + x] = meters * 1000.0
                    validCount += 1
                }
            }
        }
        guard validCount >= 300 else { return nil }
        return PortionMeter.HighResFrame(width: cropW, height: cropH, distancesMM: distances)
    }

    private static func portionMeter(fromARFrame frame: ARFrame) -> PortionMeter? {
        guard let depthPB = frame.sceneDepth?.depthMap else { return nil }
        let res = frame.camera.imageResolution
        let fx = frame.camera.intrinsics.columns.0.x
        let fy = frame.camera.intrinsics.columns.1.y
        guard res.width > 0, res.height > 0, fx > 1, fy > 1 else { return nil }

        let hSpan = Float(res.width) / fx
        let vSpan = Float(res.height) / fy
        guard (0.8...1.9).contains(hSpan) else { return nil }

        let srcW = CVPixelBufferGetWidth(depthPB)
        let srcH = CVPixelBufferGetHeight(depthPB)
        guard srcW >= 32, srcH >= 24,
              CVPixelBufferLockBaseAddress(depthPB, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(depthPB, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(depthPB) else { return nil }

        let strideF = CVPixelBufferGetBytesPerRow(depthPB) / MemoryLayout<Float>.size
        let ptr = base.assumingMemoryBound(to: Float.self)
        let dstW = PortionMeter.width
        let dstH = PortionMeter.height
        var distances = [Float](repeating: 0, count: dstW * dstH)
        var validCount = 0
        for dy in 0..<dstH {
            let sy = min(srcH - 1, Int(((Float(dy) + 0.5) / Float(dstH)) * Float(srcH)))
            let sRow = sy * strideF
            let dRow = dy * dstW
            for dx in 0..<dstW {
                let sx = min(srcW - 1, Int(((Float(dx) + 0.5) / Float(dstW)) * Float(srcW)))
                let meters = ptr[sRow + sx]
                if meters.isFinite && meters >= 0.15 && meters <= 1.20 {
                    distances[dRow + dx] = meters * 1000.0
                    validCount += 1
                }
            }
        }
        guard validCount >= 600 else { return nil }
        return PortionMeter(distances: distances, horizontalSpan: hSpan, verticalSpan: vSpan).denoised()
    }
}
#endif

extension CameraSessionController: AVCaptureMetadataOutputObjectsDelegate {
    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard active, isBarcodeModeActive, acceptsLiveBarcodes, !isCapturing else { return }
        let codes = Set(metadataObjects.compactMap { object -> String? in
            guard let code = object as? AVMetadataMachineReadableCodeObject else { return nil }
            return PackageBarcode.validated(code.stringValue, compressed: code.type == .upce)
        })
        receiveBarcodes(codes)
    }

    // Called on the main queue. Ignore ambiguous frames and freeze the code while
    // its matching photo is in flight, even if more metadata callbacks arrive.
    func receiveBarcodes(_ codes: Set<String>) {
        guard isBarcodeModeActive, acceptsLiveBarcodes, !isCapturing else { return }
        let value = codes.count == 1 ? codes.first : nil
        if value != detectedBarcode { detectedBarcode = value }
    }
}

// MARK: - UIViewRepresentable Camera Preview

private final class CameraPreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer {
        // swiftlint:disable:next force_cast
        layer as! AVCaptureVideoPreviewLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        previewLayer.videoGravity = .resizeAspectFill
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> CameraPreviewUIView {
        let view = CameraPreviewUIView()
        view.previewLayer.session = session
        return view
    }

    func updateUIView(_ uiView: CameraPreviewUIView, context: Context) {
        if uiView.previewLayer.session !== session {
            uiView.previewLayer.session = session
        }
    }
}

// MARK: - Camera View

struct CameraView: View {
    @EnvironmentObject private var subscription: SubscriptionManager
    let initialUseCircle: Bool
    let guideFirstPhoto: Bool
    @State private var framingTipFinished = false
    @State private var showedDepthPreview = false
    let onCapture: (MealPhoto, String?, ScanMode, Bool) -> Void
    var onClose: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller = CameraSessionController()

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Namespace private var captureNS
    private var motion: AppMotion { AppMotion(reduceMotion) }
    @Binding private var selectedMode: ScanMode
    @State private var captureStyle: CameraCaptureStyle
    @State private var showTips = false
    @State private var showingLibrary = false
    @State private var pickedPhotoItem: PhotosPickerItem?
    @State private var shutterPressed = false
    @State private var capturePulseToken = 0
    @State private var flashPulseOpacity: Double = 0
    @State private var isLoadingLibraryPhoto = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var visible = false
    @State private var unreadableBarcode = false
    @State private var photoFailed = false

    private let zoomPresets: [Double] = [0.5, 1.0, 2.0]

    init(
        selectedMode: Binding<ScanMode>,
        initialUseCircle: Bool = false,
        guideFirstPhoto: Bool = false,
        onCapture: @escaping (MealPhoto, String?, ScanMode, Bool) -> Void,
        onClose: (() -> Void)? = nil
    ) {
        self.initialUseCircle = initialUseCircle
        self.guideFirstPhoto = guideFirstPhoto
        self.onCapture = onCapture
        self.onClose = onClose
        _selectedMode = selectedMode
        _captureStyle = State(initialValue: initialUseCircle ? .circle : .food)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if controller.authState == .denied {
                permissionDeniedView
                    .overlay(alignment: .topLeading) {
                        closeButton.padding(.leading, 18).padding(.top, 8)
                    }
            } else {
                GeometryReader { proxy in
                    // Give the live image and Metal projection identical bounds. On short
                    // screens the header floats over the image to preserve framing.
                    let size = proxy.size
                    let minimumControls: CGFloat = 78 + 52 + 8 + 10 // shutter, picker, inset and gaps
                    let height = min(size.width * 4 / 3, max(0, size.height - minimumControls))
                    let headroom = min(68, max(0, size.height - height - minimumControls - 10))
                    VStack(spacing: 0) {
                        viewfinder
                            .frame(height: height)
                            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                            .padding(.top, headroom)
                            .overlay(alignment: .top) { cameraHeader }
                        Spacer(minLength: 6)
                        shutterRow
                            .padding(.horizontal, 36)
                            .frame(maxWidth: 460)
                        Spacer(minLength: 4)
                        captureStylePicker
                            .padding(.horizontal, 16)
                            .padding(.bottom, 8)
                    }
                    .frame(width: size.width, height: size.height)
                }
            }

            if isLoadingLibraryPhoto {
                ZStack {
                    Color.black.opacity(0.45).ignoresSafeArea()
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(1.25)
                        .padding(24)
                        .macroGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
            }
        }
        .animation(reduceMotion ? nil : motion.control, value: controller.detectedBarcode)
        .animation(motion.fade, value: isLoadingLibraryPhoto)
        .animation(reduceMotion ? nil : motion.control, value: selectedMode)
        .preferredColorScheme(.dark)
        .statusBarHidden(false)
        .interactiveDismissDisabled()
        .onAppear {
            visible = true
            controller.isBarcodeModeActive = (captureStyle == .barcode)
            controller.setFoodMode(captureStyle == .food)
            controller.start()
            Task { await MacroScanAPI.shared.prewarmConnection() }
        }
        .onDisappear {
            visible = false
            controller.acceptsLiveBarcodes = false
            controller.stop()
        }
        .onChange(of: readyForBarcode) { ready in
            controller.acceptsLiveBarcodes = ready
        }
        .onChange(of: controller.detectedBarcode) { digits in
            guard readyForBarcode, let digits else { return }
            triggerCapture(barcode: digits)
        }
        .onChange(of: scenePhase) { phase in
            if visible && phase == .active { controller.start() }
            if phase == .background { controller.stop() }
        }
        .alert("Couldn’t read one barcode", isPresented: $unreadableBarcode) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Choose a clear photo with one package barcode, or switch to Food to scan the label.")
        }
        .onChange(of: captureStyle) { newStyle in
            controller.isBarcodeModeActive = (newStyle == .barcode)
            controller.setFoodMode(newStyle == .food)
        }
        .alert("Couldn’t read photo", isPresented: $photoFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try taking another photo or choose a downloaded image from your library.")
        }
        .photosPicker(isPresented: $showingLibrary, selection: $pickedPhotoItem, matching: .images, preferredItemEncoding: .current)
        .onChange(of: pickedPhotoItem) { newItem in
            guard let newItem else { return }
            loadPickedPhoto(newItem)
        }
    }

    private var viewfinder: some View {
        ZStack {
            viewfinderLayer

            if controller.authState == .authorized {
                if captureStyle == .barcode {
                    barcodeGuide
                        .transition(motion.blurFade)
                } else {
                    RealityMetalOverlayView(
                        renderer: controller.realityRenderer,
                        capturePulseToken: capturePulseToken
                    )
                }

                VStack(spacing: 8) {
                    Spacer()
                    if guideFirstPhoto && !framingTipFinished && !showTips && captureStyle == .food {
                        framingTip
                    }
                    zoomPresetPill
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 12)
                .background(alignment: .bottom) {
                    LinearGradient(colors: [.clear, .black.opacity(0.32)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 114)
                }
            }

            Color.white.opacity(flashPulseOpacity)
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { swipe in
            let delta = swipe.translation
            guard abs(delta.width) > max(44, abs(delta.height) * 1.5),
                  let current = CameraCaptureStyle.allCases.firstIndex(of: captureStyle) else { return }
            let forward = (delta.width < 0) == (layoutDirection == .leftToRight)
            let next = current + (forward ? 1 : -1)
            if CameraCaptureStyle.allCases.indices.contains(next) {
                chooseStyle(CameraCaptureStyle.allCases[next])
            }
        })
    }

    private var cameraHeader: some View {
        VStack(spacing: 10) {
            topHUD
            if showTips {
                tipBanner
                    .padding(.top, 16)
                    .transition(motion.blurFade)
            }
            if subscription.scanDebugEnabled && controller.authState == .authorized {
                lidarDebugStatusPill
                    .allowsHitTesting(false)
                    .transition(motion.blurFade)
            }
            if controller.authState == .authorized, captureStyle == .food, !showTips,
               let renderer = controller.realityRenderer {
                DepthPreviewControl(renderer: renderer, didPreview: $showedDepthPreview,
                                    canPreview: (!guideFirstPhoto || framingTipFinished) &&
                                        controller.activeZoomPreset == 1 && !controller.isCapturing &&
                                        !showingLibrary && !isLoadingLibraryPhoto)
                    .padding(.top, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
    }

    private func chooseStyle(_ style: CameraCaptureStyle) {
        guard style != captureStyle, !controller.isCapturing, !isLoadingLibraryPhoto else { return }
        Haptics.tick()
        withAnimation(reduceMotion ? nil : motion.control) {
            captureStyle = style
        }
    }

    private var framingTip: some View {
        GuideLettering(text: FirstMealStep.capture.caption, size: 24, delay: 0.09)
            .foregroundStyle(.white)
            .lineLimit(1).minimumScaleFactor(0.6)
            .padding(.horizontal, 22)
            .frame(maxWidth: .infinity)
            .shadow(color: .black, radius: 2, y: 1)
            .padding(.bottom, 6)
            .background {
                LinearGradient(colors: [.clear, .black.opacity(0.46), .clear],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 100).ignoresSafeArea(.container, edges: .horizontal)
            }
            .allowsHitTesting(false)
            .task {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                withAnimation(motion.fade) { framingTipFinished = true }
            }
    }

    private var closeButton: some View {
        Button {
            Haptics.selection()
            closeView()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .macroGlass(in: Circle(), interactive: true)
        }
        .buttonStyle(ResponsivePress())
        .accessibilityLabel("Close Camera")
    }

    // MARK: - Viewfinder States

    @ViewBuilder
    private var viewfinderLayer: some View {
        switch controller.authState {
        case .authorized:
            CameraPreviewView(session: controller.session)
        case .unknown:
            ZStack {
                Color.black
                ProgressView()
                    .tint(.white.opacity(0.75))
            }
        case .denied, .unavailable:
            Color.black
        }
    }

    private var permissionDeniedView: some View {
        ZStack {
            LinearGradient(
                colors: [Color(white: 0.10), Color(white: 0.04)],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(spacing: 18) {
                Image(systemName: "camera.fill")
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 76, height: 76)
                    .macroGlass(in: Circle())

                VStack(spacing: 8) {
                    Text("Camera Access Needed")
                        .roundedFont(22, weight: .bold)
                        .foregroundStyle(.white)
                    Text("Allow camera access in Settings to photograph meals and scan package barcodes.")
                        .font(.system(size: 15))
                        .foregroundStyle(.white.opacity(0.72))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 290)
                }

                VStack(spacing: 12) {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Text("Open Settings")
                            .roundedFont(16, weight: .bold)
                            .foregroundStyle(.black)
                            .frame(width: 220, height: 50)
                            .background(Capsule().fill(.white))
                    }
                    .buttonStyle(ResponsivePress())

                    PhotosPicker(selection: $pickedPhotoItem, matching: .images, preferredItemEncoding: .current) {
                        Label("Choose from Library", systemImage: "photo.on.rectangle")
                            .roundedFont(15, weight: .semibold)
                            .foregroundStyle(.white)
                            .frame(width: 220, height: 48)
                            .macroGlass(in: Capsule(), interactive: true)
                    }
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 20)
        }
    }

    // MARK: - Reticle Overlay

    private var barcodeGuide: some View {
        VStack(spacing: 16) {
            BarcodeCorners()
                .stroke(controller.detectedBarcode == nil ? .white : MacroPalette.protein,
                        style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .shadow(color: .black.opacity(0.55), radius: 3, y: 1)
                .aspectRatio(2.1, contentMode: .fit)
                .frame(maxWidth: 300)
            Group {
                if let code = controller.detectedBarcode {
                    barcodePill(code)
                } else {
                    Text("Align package barcode")
                        .roundedFont(14, weight: .semibold)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(.black.opacity(0.62), in: Capsule())
                }
            }
            .frame(height: 40)
        }
        .padding(.horizontal, 36)
        .accessibilityElement(children: .combine)
        .allowsHitTesting(false)
    }

    private struct BarcodeCorners: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            for dx: CGFloat in [-1, 1] {
                for dy: CGFloat in [-1, 1] {
                    let x = dx > 0 ? rect.minX : rect.maxX
                    let y = dy > 0 ? rect.minY : rect.maxY
                    path.move(to: CGPoint(x: x + 38 * dx, y: y))
                    path.addArc(tangent1End: CGPoint(x: x, y: y),
                                tangent2End: CGPoint(x: x, y: y + 38 * dy), radius: 17)
                    path.addLine(to: CGPoint(x: x, y: y + 38 * dy))
                }
            }
            return path
        }
    }

    // MARK: - Top Liquid Glass HUD

    private var topHUD: some View {
        MacroGlassContainer(spacing: 10) {
            HStack {
                closeButton

                Spacer()

                Menu {
                    ForEach(ScanMode.allCases) { mode in
                        Button {
                            Haptics.selection()
                            selectedMode = mode
                        } label: {
                            Label(mode.label, systemImage: mode == selectedMode ? "checkmark" : subscription.menuSymbol(for: mode))
                        }
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: selectedMode.symbolName)
                            .font(.system(size: 13, weight: .semibold))
                        Text(selectedMode.label)
                            .roundedFont(14, weight: .bold)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .opacity(0.75)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .frame(height: 44)
                    .macroGlass(in: Capsule(), interactive: true)
                }
                .accessibilityLabel("Scan Mode: \(selectedMode.label)")

                Spacer()

                Button {
                    Haptics.selection()
                    withAnimation(motion.control) {
                        showTips.toggle()
                    }
                } label: {
                    Image(systemName: showTips ? "lightbulb.fill" : "lightbulb")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(showTips ? MacroPalette.paywallYellowGlow : .white)
                        .frame(width: 44, height: 44)
                        .macroGlass(in: Circle(), interactive: true)
                }
                .buttonStyle(ResponsivePress())
                .accessibilityLabel("Toggle Photography Tips")
            }
        }
    }

    private var tipBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lightbulb.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(MacroPalette.paywallYellowGlow)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 3) {
                Text(tipTitle)
                    .roundedFont(13, weight: .bold)
                    .foregroundStyle(.white)
                Text(tipMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.8))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .macroGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var tipTitle: String {
        switch captureStyle {
        case .food: return String(localized: "Best results for food photos")
        case .barcode: return String(localized: "Barcode + label scan")
        case .circle: return String(localized: "Circle to Scan")
        }
    }

    private var tipMessage: String {
        switch captureStyle {
        case .food:
            return String(localized: "In good light, take a photo of the whole dish from directly above.")
        case .barcode:
            return String(localized: "Align package barcode")
        case .circle:
            return String(localized: "Take a photo of a shared table or buffet, then circle only what you ate.")
        }
    }

    private var lidarDebugStatusPill: some View {
        let ready = controller.lidarActive && captureStyle == .food &&
            controller.activeZoomPreset >= 0.95 && controller.flashSetting == .off
        let wideReady = captureStyle == .food && controller.activeZoomPreset < 0.95
        let label: String = {
            if ready {
                let z = controller.activeZoomPreset.formatted(.number.precision(.fractionLength(0...1)))
                return "LiDAR \(z)× Ready"
            }
            if wideReady { return "Wide 0.5× 3D Ready" }
            if !controller.lidarAvailable { return "No LiDAR Sensor" }
            if captureStyle != .food { return "LiDAR Off · \(captureStyle.rawValue)" }
            if controller.flashSetting != .off { return "LiDAR Off · Flash \(controller.flashSetting == .on ? "On" : "Auto")" }
            return "LiDAR Standby"
        }()
        return HStack(spacing: 7) {
            Circle()
                .fill((ready || wideReady) ? MacroPalette.protein : MacroPalette.fat)
                .frame(width: 7, height: 7)
            Image(systemName: "cube.transparent")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white.opacity(0.9))
            Text(verbatim: label)
                .roundedFont(12, weight: .semibold)
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .macroGlass(in: Capsule())
        .accessibilityIdentifier("camera.debug.lidar")
    }

    private func barcodePill(_ code: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "barcode.viewfinder")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(MacroPalette.protein)
            Text(code)
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(MacroPalette.protein)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .macroGlass(in: Capsule())
    }

    // MARK: - Bottom Liquid Glass Controls

    private var shutterRow: some View {
        MacroGlassContainer(spacing: 16) {
            HStack(spacing: 0) {
                if controller.authState != .unavailable {
                    Button {
                        Haptics.selection()
                        controller.cycleFlash()
                    } label: {
                        Image(systemName: controller.flashSetting.symbolName)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(controller.flashSetting == .on ? MacroPalette.paywallYellowGlow : .white)
                            .frame(width: 52, height: 52)
                            .contentShape(Circle())
                            .macroGlass(in: Circle(), interactive: true)
                    }
                    .buttonStyle(ResponsivePress())
                    .opacity(controller.authState == .authorized ? 1 : 0.45)
                    .disabled(controller.authState != .authorized)
                    .accessibilityLabel(controller.flashSetting.accessibilityLabel)

                    Spacer()
                }
                if captureStyle == .barcode {
                    VStack(spacing: 5) {
                        Image(systemName: "barcode.viewfinder")
                            .font(.system(size: 25, weight: .medium))
                            .foregroundStyle(controller.isCapturing ? MacroPalette.protein : .yellow)
                            .accessibilityHidden(true)
                        Text("Scans automatically")
                            .roundedFont(14, weight: .semibold)
                            .multilineTextAlignment(.center)
                            .lineLimit(2).minimumScaleFactor(0.75)
                    }
                    .frame(maxWidth: 174, minHeight: 78)
                    .padding(.horizontal, 6)
                } else {
                    shutterButton
                }
                if controller.authState != .unavailable {
                    Spacer()

                    Button {
                        showingLibrary = true
                    } label: {
                        Image(systemName: "photo.on.rectangle")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 52, height: 52)
                            .contentShape(Circle())
                            .macroGlass(in: Circle(), interactive: true)
                    }
                    .disabled(controller.isCapturing)
                    .accessibilityLabel("Choose Photo from Library")
                }
            }
        }
    }

    private var zoomPresetPill: some View {
        HStack(spacing: 0) {
            ForEach(zoomPresets.filter { $0 >= 1 || controller.supportsUltraWide }, id: \.self) { preset in
                let selected = abs(controller.activeZoomPreset - preset) < 0.05
                Button {
                    guard !selected else { return }
                    Haptics.selection()
                    controller.setZoomPreset(preset)
                } label: {
                    Text(zoomLabel(preset, selected: selected))
                        .roundedFont(selected ? 14 : 12, weight: .bold)
                        .foregroundStyle(selected ? Color.yellow : .white)
                        .frame(width: 36, height: 36)
                        .background {
                            if selected {
                                Circle().fill(.white.opacity(0.16))
                                    .matchedGeometryEffect(id: "lens", in: captureNS)
                            }
                        }
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ResponsivePress())
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .macroGlass(in: Capsule(), interactive: true, tint: .black.opacity(0.36))
        .animation(reduceMotion ? nil : motion.control, value: controller.activeZoomPreset)
    }

    private func zoomLabel(_ value: Double, selected: Bool) -> String {
        let base = value.formatted(.number.precision(.fractionLength(0...1)))
        return selected ? "\(base)×" : base
    }

    private var captureStylePicker: some View {
        HStack(spacing: 4) {
            ForEach(CameraCaptureStyle.allCases) { style in
                let active = captureStyle == style
                Button {
                    chooseStyle(style)
                } label: {
                    Text(style.title)
                        .roundedFont(15, weight: .bold)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .foregroundStyle(active ? Color.yellow : .white)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Capsule())
                        .background {
                            if active {
                                Capsule().fill(.white.opacity(0.14))
                                    .matchedGeometryEffect(id: "captureStyle", in: captureNS)
                            }
                        }
                }
                .buttonStyle(ResponsivePress())
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(4)
        .frame(maxWidth: 328)
        .macroGlass(in: Capsule(), interactive: true)
    }

    private var canCapture: Bool {
        visible && scenePhase == .active && controller.authState == .authorized &&
            !controller.isCapturing && !isLoadingLibraryPhoto && !showingLibrary && pickedPhotoItem == nil
    }

    private var readyForBarcode: Bool {
        captureStyle == .barcode && canCapture && !showTips && !photoFailed && !unreadableBarcode
    }

    private var shutterButton: some View {
        Button {
            triggerCapture()
        } label: {
            ZStack {
                Circle()
                    .strokeBorder(Color.white, lineWidth: 4)
                    .frame(width: 78, height: 78)

                Circle()
                    .fill(Color.white)
                    .frame(width: shutterPressed ? 56 : 64, height: shutterPressed ? 56 : 64)
                    .animation(reduceMotion ? nil : motion.control, value: shutterPressed)

                if controller.isCapturing {
                    ProgressView()
                        .tint(.black)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(!canCapture)
        .opacity(canCapture ? 1.0 : 0.4)
        .accessibilityLabel("Take Photo")
    }

    // MARK: - Actions

    private func triggerCapture(barcode: String? = nil) {
        guard canCapture, (captureStyle == .barcode) == (barcode != nil) else { return }
        Haptics.play(.shutter)
        shutterPressed = !reduceMotion
        capturePulseToken += 1
        withAnimation(.easeOut(duration: 0.12)) {
            flashPulseOpacity = reduceMotion ? 0 : 0.20
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            shutterPressed = false
            withAnimation(.easeOut(duration: 0.2)) {
                flashPulseOpacity = 0
            }
        }

        let mode = selectedMode
        let useCircle = (captureStyle == .circle)

        controller.capturePhoto(captureHighResDebug: subscription.scanDebugEnabled) { image, measurement, parallax in
            guard visible, scenePhase != .background else { return }
            guard let image else { photoFailed = true; return }
            closeView()
            onCapture(MealPhoto(image: image, measurement: measurement, parallaxImage: parallax), barcode, mode, useCircle)
        }
    }

    private func loadPickedPhoto(_ item: PhotosPickerItem) {
        let needsBarcode = captureStyle == .barcode
        isLoadingLibraryPhoto = true
        let mode = selectedMode
        let useCircle = (captureStyle == .circle)

        Task {
            defer {
                Task { @MainActor in
                    isLoadingLibraryPhoto = false
                    pickedPhotoItem = nil
                }
            }
            if let data = try? await item.loadTransferable(type: Data.self),
               let photo = await MacroScanAPI.decodeMealPhoto(data, captureDebugRaw: true) {
                let barcode = needsBarcode ? await PackageBarcode.readPhoto(data) : nil
                guard visible else { return }
                if needsBarcode && barcode == nil { unreadableBarcode = true; return }
                await MainActor.run {
                    Haptics.selection()
                    closeView()
                    onCapture(photo, barcode, mode, useCircle)
                }
            } else {
                photoFailed = true
            }
        }
    }

    private func closeView() {
        visible = false
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }
}

/// Expand once per session. Only the user or leaving Food mode closes it.
private struct DepthPreviewControl: View {
    let renderer: MetalRealityRenderer
    @Binding var didPreview: Bool
    let canPreview: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var phase
    @State private var available = false
    @State private var activity = MetalRealityRenderer.PreviewActivity.idle
    @State private var expanded = false
    @State private var readyToInspect = false

    private var eligible: Bool {
        canPreview && readyToInspect && available
            && !reduceMotion && !voiceOver && phase == .active
    }

    private var title: Text {
        switch activity {
        case .measuring: Text("Measuring in 3D")
        case .analyzing: Text("On-device analysis")
        case .idle: Text(verbatim: "3D")
        }
    }

    private var panel: some View {
        // A single piece of glass grows into a lens. Keep the Metal surface
        // square during the morph so the food never stretches with the label.
        ZStack {
            if expanded {
                LiveLensView(renderer: renderer)
                    .frame(width: 132, height: 132)
                    .clipShape(Circle())
                    .allowsHitTesting(false)
                    .transition(reduceMotion ? .identity : .asymmetric(
                        insertion: .opacity.animation(.easeOut(duration: 0.14).delay(0.125)),
                        removal: .opacity.animation(.easeOut(duration: 0.10))
                    ))
            } else {
                HStack(spacing: 6) {
                    Image(systemName: available ? "cube.fill" : "cpu")
                        .symbolRenderingMode(.hierarchical)
                    title.lineLimit(1).minimumScaleFactor(0.8)
                }
                .roundedFont(14, weight: .semibold)
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(minWidth: 62, minHeight: 36)
                .transition(reduceMotion ? .identity : .asymmetric(
                    insertion: .opacity.animation(.easeOut(duration: 0.13).delay(0.095)),
                    removal: .opacity.animation(.easeOut(duration: 0.07))
                ))
            }
        }
        .clipShape(Capsule())
        .macroGlass(in: Capsule(), interactive: available, tint: .black.opacity(0.21))
        .overlay {
            Capsule().strokeBorder(.white.opacity(expanded ? 0.48 : 0), lineWidth: 1.5)
                .padding(3)
                .allowsHitTesting(false)
        }
        .frame(minHeight: 44, alignment: .top)
        .contentShape(Capsule())
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if available {
                Button {
                    didPreview = true
                    if !expanded { renderer.finishInspection() }
                    Haptics.selection()
                    expanded.toggle()
                } label: { panel }
                .buttonStyle(ResponsivePress())
                .accessibilityLabel(title)
                .accessibilityAddTraits(expanded ? .isSelected : [])
                .accessibilityIdentifier("camera.depth")
            } else if activity == .analyzing {
                panel.allowsHitTesting(false)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: activity)
        .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.91), value: expanded)
        .onAppear { renderer.setPreviewReduceMotion(reduceMotion) }
        .onChange(of: reduceMotion) { renderer.setPreviewReduceMotion($0) }
        .onReceive(renderer.inspectionReady.receive(on: DispatchQueue.main)) { readyToInspect = $0 }
        .onDisappear {
            if didPreview { renderer.finishInspection() }
        }
        .onReceive(renderer.previewActivity.receive(on: DispatchQueue.main)) { activity = $0 }
        .onReceive(renderer.sceneAvailable.receive(on: DispatchQueue.main)) { ready in
            available = ready
            if !ready { expanded = false }
        }
        .task(id: eligible) {
            guard eligible, !didPreview else { return }
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            guard !didPreview, !expanded, renderer.beginInspection() else { return }
            didPreview = true
            expanded = true
        }
    }
}
