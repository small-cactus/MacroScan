import AVFoundation
import PhotosUI
import SwiftUI
import UIKit
import Vision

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
    @Published var realityFrame: RealityPerceptionFrame = RealityPerceptionFrame()

    private let sessionQueue = DispatchQueue(label: "com.smallcactus.MacroScan.camera.session")
    private let perceptionQueue = DispatchQueue(label: "com.smallcactus.MacroScan.camera.perception", qos: .utility)
    private let photoOutput = AVCapturePhotoOutput()
    private let metadataOutput = AVCaptureMetadataOutput()
    private let videoDataOutput = AVCaptureVideoDataOutput()
    private let depthDataOutput = AVCaptureDepthDataOutput()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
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
    private var captureHighResDebugDepth = false
    private var barcodeResetWorkItem: DispatchWorkItem?
    // Pre-shutter multi-frame ring buffer & live pixel-locked perception state (accessed on perceptionQueue)
    private let bufferLock = NSLock()
    private var preShutterFrames: [(time: TimeInterval, image: UIImage)] = []
    private var lastPerceptionTime: TimeInterval = 0
    private var perceptionInFlight = false
    private var smoothedSaliency: [Float] = []
    private var latestLiveElevationMM: [Float]?
    private var latestLiveRawZMM: [Float]?
    private var latestLiveDepthSize: (w: Int, h: Int) = (360, 480)
    private var latestLiveDepthTime: TimeInterval = 0
    private var latestOverlaySize: (w: Int, h: Int) = (360, 480)

    private var active = false
    private var requestingAccess = false
    private var liveDepthStreamDisabled = false
    private var liveVideoStreamDisabled = false
    private var runtimeErrorObserver: NSObjectProtocol?
    var isBarcodeModeActive = false {
        didSet {
            if oldValue != isBarcodeModeActive { clearBarcode() }
        }
    }

    deinit {
        if let observer = runtimeErrorObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func clearBarcode() {
        barcodeResetWorkItem?.cancel()
        barcodeResetWorkItem = nil
        detectedBarcode = nil
    }

    func start() {
        #if targetEnvironment(simulator)
        authState = .unavailable
        return
        #else
        active = true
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
        clearBarcode()
        resetPerceptionBuffer()
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    private func resetPerceptionBuffer() {
        bufferLock.lock()
        preShutterFrames.removeAll()
        smoothedSaliency.removeAll()
        latestLiveElevationMM = nil
        latestLiveRawZMM = nil
        latestLiveDepthTime = 0
        bufferLock.unlock()
        DispatchQueue.main.async {
            self.realityFrame = RealityPerceptionFrame()
        }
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
            if !self.isConfigured {
                guard self.configureSession() else {
                    DispatchQueue.main.async { self.authState = .unavailable }
                    return
                }
                self.isConfigured = true
            }
            self.startSessionWithFallbackLocked()
        }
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
                latestLiveElevationMM = nil
                latestLiveDepthTime = 0
            }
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
        videoDataOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        if !liveVideoStreamDisabled && session.canAddOutput(videoDataOutput) {
            session.addOutput(videoDataOutput)
            videoDataOutput.setSampleBufferDelegate(self, queue: perceptionQueue)
        }

        // Depth data output is attached dynamically inside selectLensLocked() ONLY when
        // builtInLiDARDepthCamera is active in food mode, never during initial session bring-up.
        depthDataOutput.isFilteringEnabled = true
        depthDataOutput.alwaysDiscardsLateDepthData = true
        depthDataOutput.setDelegate(self, callbackQueue: perceptionQueue)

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
            self.activeZoomPreset = 1.0
            self.lidarAvailable = self.depthInput != nil
        }

        return true
    }

    func setFoodMode(_ enabled: Bool) {
        sessionQueue.async { [weak self] in
            guard let self, self.foodMode != enabled else { return }
            self.foodMode = enabled
            self.selectLensLocked()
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
        let preferredTypes: [OSType] = [
            kCVPixelFormatType_DepthFloat32,
            kCVPixelFormatType_DepthFloat16,
            kCVPixelFormatType_DisparityFloat32,
            kCVPixelFormatType_DisparityFloat16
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
        bufferLock.withLock {
            latestLiveElevationMM = nil
            latestLiveDepthTime = 0
            smoothedSaliency.removeAll()
        }
        DispatchQueue.main.async {
            self.activeZoomPreset = preset
            self.realityFrame = RealityPerceptionFrame()
        }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.currentPreset = preset
            self.selectLensLocked()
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
            self.captureHighResDebugDepth = captureHighResDebug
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
            if captureHighResDebugDepth {
                if meter != nil {
                    built.hiResDepth = PortionMeter.highRes(from: photo.depthData)
                }
                if let fileData {
                    built.rawDebugCapture = DebugRawCapture.fromAVCapturePhoto(
                        fileData: fileData,
                        metadata: photo.metadata,
                        depthData: photo.depthData
                    )
                }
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
        let now = CACurrentMediaTime()
        let hasFreshLiDAR = bufferLock.withLock { (now - latestLiveDepthTime) <= 0.85 }
        // Fast ~9 Hz tracking with LiDAR (0 ANE load) or ~5.5 Hz on RGB-only iPhones for minimal hand-motion lag
        let minInterval: TimeInterval = hasFreshLiDAR ? 0.11 : 0.18
        guard now - lastPerceptionTime >= minInterval else { return }
        lastPerceptionTime = now

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer).oriented(.right)
        let extent = ciImage.extent
        guard extent.width > 0, extent.height > 0 else { return }

        // Keep full upright camera sensor frame with exact square pixels (ZERO hardcoded screen crop!)
        // so RealityPerceptionHUD (.aspectRatio(.fill)) matches AVCaptureVideoPreviewLayer (.resizeAspectFill) 1:1
        // on every iPhone screen aspect ratio and zoom level!
        let overlayW = 360
        let overlayH = max(240, min(720, Int((Double(overlayW) * Double(extent.height) / Double(extent.width)).rounded())))

        let scale = 384.0 / max(extent.width, extent.height)
        let scaled = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = ciContext.createCGImage(scaled, from: scaled.extent) else { return }
        let frameImage = UIImage(cgImage: cg)

        let sx = CGFloat(overlayW) / extent.width
        let sy = CGFloat(overlayH) / extent.height
        let vScaled = ciImage.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        let hudImage = ciContext.createCGImage(vScaled, from: CGRect(x: 0, y: 0, width: overlayW, height: overlayH)).map { UIImage(cgImage: $0) } ?? frameImage
        let guideField = Self.extractRGBGuideField(from: hudImage, width: overlayW, height: overlayH)

        let (lockStrength, busy, skipSaliency, liveRawZ): (Double, Bool, Bool, [Float]?) = bufferLock.withLock {
            latestOverlaySize = (overlayW, overlayH)
            preShutterFrames.append((time: now, image: frameImage))
            preShutterFrames = preShutterFrames.filter { now - $0.time <= 0.85 }
            if preShutterFrames.count > 3 {
                preShutterFrames.removeFirst(preShutterFrames.count - 3)
            }
            let lock = min(1.0, Double(preShutterFrames.count) / 2.0)
            let isBusy = perceptionInFlight
            if !isBusy { perceptionInFlight = true }
            let freshDepth = (now - latestLiveDepthTime <= 0.85) && latestLiveElevationMM != nil && latestLiveDepthSize == (overlayW, overlayH)
            return (lock, isBusy, freshDepth, freshDepth ? latestLiveRawZMM : nil)
        }

        guard !busy else { return }
        Task.detached(priority: .utility) { [weak self] in
            async let maskTask = Self.extractVisionMask(from: hudImage, width: overlayW, height: overlayH, rawZMM: liveRawZ)
            let rawSaliency: [Float]?
            if skipSaliency {
                rawSaliency = nil
            } else {
                rawSaliency = await PortionNeuralEstimator.shared.liveSaliencyMap(from: hudImage)
            }
            let visionMask = await maskTask
            guard let self else { return }

            let (blended, liveElev): ([Float]?, [Float]?) = self.bufferLock.withLock {
                self.perceptionInFlight = false
                var sal: [Float]? = nil
                if let rawSaliency, rawSaliency.count == 144 {
                    if self.smoothedSaliency.count == 144 {
                        sal = zip(self.smoothedSaliency, rawSaliency).map { 0.62 * $0 + 0.38 * $1 }
                    } else {
                        sal = rawSaliency
                    }
                    self.smoothedSaliency = sal ?? []
                }
                let elev: [Float]? = (CACurrentMediaTime() - self.latestLiveDepthTime <= 0.85 &&
                                      self.latestLiveDepthSize == (overlayW, overlayH))
                    ? self.latestLiveElevationMM
                    : nil
                return (sal, elev)
            }

            let frame = RealityPerceptionFrame.renderOverlay(
                width: overlayW,
                height: overlayH,
                guideField: guideField,
                visionMask: visionMask,
                elevationMM: liveElev,
                saliency12: blended,
                lockStrength: lockStrength
            )
            await MainActor.run {
                if self.active && !self.isBarcodeModeActive {
                    self.realityFrame = frame
                }
            }
        }
    }

    private static func extractRGBGuideField(from image: UIImage, width: Int, height: Int) -> [Float]? {
        guard let cg = image.cgImage else { return nil }
        let bytesPerRow = width * 4
        var rgba = [UInt8](repeating: 0, count: height * bytesPerRow)
        guard let ctx = CGContext(
            data: &rgba,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))

        let count = width * height
        var guide = [Float](repeating: 0, count: count)
        let inv255: Float = 1.0 / 255.0
        rgba.withUnsafeBufferPointer { src in
            guide.withUnsafeMutableBufferPointer { dst in
                guard let s = src.baseAddress, let d = dst.baseAddress else { return }
                for i in 0..<count {
                    let off = i &* 4
                    let r = Float(s[off]) * inv255
                    let g = Float(s[off &+ 1]) * inv255
                    let b = Float(s[off &+ 2]) * inv255
                    let luma = 0.299 * r + 0.587 * g + 0.114 * b
                    let chroma = max(r, max(g, b)) - min(r, min(g, b))
                    d[i] = 0.72 * luma + 0.28 * chroma
                }
            }
        }
        return guide
    }

    /// Selects ONLY the closest central foreground food subject(s) from Apple Vision's instance mask,
    /// rejecting background furniture, monitors, people, and far table objects using live metric LiDAR
    /// distance (when available) + center-frame focus geometry.
    static func extractVisionMask(
        from image: UIImage,
        width: Int,
        height: Int,
        rawZMM: [Float]? = nil
    ) -> [Float]? {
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
            let ctx = CIContext(options: [.useSoftwareRenderer: false])
            var bytes = [UInt8](repeating: 0, count: width * height)
            ctx.render(
                scaled,
                toBitmap: &bytes,
                rowBytes: width,
                bounds: CGRect(x: 0, y: 0, width: width, height: height),
                format: .R8,
                colorSpace: nil
            )
            let inv: Float = 1.0 / 255.0
            return bytes.map { Float($0) * inv }
        } catch {
            return nil
        }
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
        let (stale, targetSize): (Bool, (w: Int, h: Int)) = bufferLock.withLock {
            ((now - latestLiveDepthTime) >= 0.10, latestOverlaySize)
        }
        guard stale else { return }

        // Read FULL native Float32 AVDepthData buffer (e.g. 320×240 / 640×480 on iPhone Pro LiDAR!),
        // rotate landscape sensor 90° CW into upright portrait, fit a RANSAC tabletop plane, and
        // resample 1:1 into the exact live camera frame grid (targetSize.w × targetSize.h).
        let converted = depthData.depthDataType == kCVPixelFormatType_DepthFloat32
            ? depthData
            : depthData.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)
        let map = converted.depthDataMap
        let srcW = CVPixelBufferGetWidth(map)
        let srcH = CVPixelBufferGetHeight(map)
        guard srcW >= 32, srcH >= 24 else { return }

        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(map) else { return }
        let strideF = CVPixelBufferGetBytesPerRow(map) / MemoryLayout<Float>.size
        let ptr = base.assumingMemoryBound(to: Float.self)

        // Rotate 90° CW (.right / EXIF 6) into upright portrait grid (rotW = srcH, rotH = srcW)
        let rotW = srcH
        let rotH = srcW
        var zMM = [Float](repeating: 0, count: rotW * rotH)
        for ry in 0..<rotH {
            let sx = ry
            let dstRow = ry * rotW
            for rx in 0..<rotW {
                let sy = srcH - 1 - rx
                let m = ptr[sy * strideF + sx]
                guard m.isFinite, m > 0.10, m < 2.20 else { continue }
                zMM[dstRow + rx] = m * 1000.0
            }
        }

        // Subsample outer perimeter ring & run 36-triplet deterministic RANSAC + 2-pass IRLS
        // so the tabletop plane locks cleanly onto flat tables even right at a restaurant table edge!
        let borderX = max(6, rotW / 8), borderY = max(6, rotH / 8)
        let step = max(1, min(rotW, rotH) / 48)
        var bPts = [(x: Double, y: Double, z: Double)]()
        bPts.reserveCapacity(600)
        for ry in stride(from: 0, to: rotH, by: step) {
            let isBY = ry < borderY || ry >= rotH - borderY
            let row = ry * rotW
            for rx in stride(from: 0, to: rotW, by: step) {
                if !isBY && rx >= borderX && rx < rotW - borderX { continue }
                let mm = zMM[row + rx]
                if mm >= 150.0 && mm <= 1200.0 {
                    bPts.append((Double(rx), Double(ry), Double(mm)))
                }
            }
        }
        guard bPts.count >= 24 else { return }

        func solveLivePlane(_ pts: [(x: Double, y: Double, z: Double)], filter: ((Double, Double, Double) -> Bool)? = nil) -> (Double, Double, Double)? {
            var sXX = 0.0, sXY = 0.0, sX = 0.0, sYY = 0.0, sY = 0.0, sN = 0.0
            var sXZ = 0.0, sYZ = 0.0, sZ = 0.0
            for p in pts {
                if let filter, !filter(p.x, p.y, p.z) { continue }
                sXX += p.x * p.x; sXY += p.x * p.y; sX += p.x
                sYY += p.y * p.y; sY += p.y; sN += 1.0
                sXZ += p.x * p.z; sYZ += p.y * p.z; sZ += p.z
            }
            guard sN >= 3 else { return nil }
            let det = sXX * (sYY * sN - sY * sY) - sXY * (sXY * sN - sY * sX) + sX * (sXY * sY - sYY * sX)
            guard abs(det) > 1e-6 else { return nil }
            let a = (sXZ * (sYY * sN - sY * sY) - sXY * (sYZ * sN - sY * sZ) + sX * (sYZ * sY - sYY * sZ)) / det
            let b = (sXX * (sYZ * sN - sY * sZ) - sXZ * (sXY * sN - sY * sX) + sX * (sXY * sZ - sYZ * sX)) / det
            let c = (sXX * (sYY * sZ - sYZ * sY) - sXY * (sXY * sZ - sYZ * sX) + sXZ * (sXY * sY - sYY * sX)) / det
            return (a, b, c)
        }

        var bestPlane: (Double, Double, Double)? = nil
        var bestInliers = 0
        var rng: UInt64 = 0x5EED_CAFE_1234_5678
        let nB = bPts.count
        for _ in 0..<36 {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            let i0 = Int((rng >> 33) % UInt64(nB))
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            let i1 = Int((rng >> 33) % UInt64(nB))
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            let i2 = Int((rng >> 33) % UInt64(nB))
            if i0 == i1 || i1 == i2 || i0 == i2 { continue }
            guard let cand = solveLivePlane([bPts[i0], bPts[i1], bPts[i2]]) else { continue }
            var inl = 0
            for p in bPts where abs((cand.0 * p.x + cand.1 * p.y + cand.2) - p.z) <= 16.0 { inl += 1 }
            if inl > bestInliers { bestInliers = inl; bestPlane = cand }
        }
        guard var (a, b, c) = bestPlane ?? solveLivePlane(bPts) else { return }
        for _ in 0..<2 {
            if let refined = solveLivePlane(bPts, filter: { x, y, z in abs((a * x + b * y + c) - z) <= 18.0 }) {
                (a, b, c) = refined
            }
        }

        // Compute closest central foreground subject distance so background items (> subjectZ + 210 mm
        // or > 920 mm) are strictly masked out BEFORE elevation projection!
        var centerZ = [Float]()
        centerZ.reserveCapacity(512)
        let czY0 = rotH * 26 / 100, czY1 = rotH * 80 / 100
        let czX0 = rotW * 24 / 100, czX1 = rotW * 76 / 100
        for ry in stride(from: czY0, to: czY1, by: max(1, rotH / 64)) {
            let row = ry * rotW
            for rx in stride(from: czX0, to: czX1, by: max(1, rotW / 48)) {
                let mm = zMM[row + rx]
                if mm >= 120.0 && mm <= 950.0 { centerZ.append(mm) }
            }
        }
        guard centerZ.count >= 12 else { return }
        centerZ.sort()
        let subjectZ = centerZ[Int(Float(centerZ.count - 1) * 0.30)]
        let maxSubjectZ = min(Float(920.0), subjectZ + 210.0)
        let topCutRow = rotH * 8 / 100

        var hRot = [Float](repeating: 0, count: rotW * rotH)
        for ry in 0..<rotH {
            let row = ry * rotW
            let isTopBand = ry < topCutRow
            for rx in 0..<rotW {
                let mm = zMM[row + rx]
                guard mm >= 120.0, mm <= maxSubjectZ else { continue }
                if isTopBand && mm > subjectZ + 110.0 { continue }
                let plane = Float(a * Double(rx) + b * Double(ry) + c)
                hRot[row + rx] = max(0, min(220, plane - mm))
            }
        }

        // Aspect-match upright depth 1:1 to the exact live video stream dimensions (NO 9:19.5 distortion!)
        let outW = targetSize.w, outH = targetSize.h
        let targetAspect = Float(outW) / Float(max(1, outH))
        let currentAspect = Float(rotW) / Float(rotH)
        let cropW: Float
        let cropH: Float
        let cropX0: Float
        let cropY0: Float
        if currentAspect > targetAspect + 0.005 {
            cropH = Float(rotH)
            cropW = cropH * targetAspect
            cropX0 = (Float(rotW) - cropW) * 0.5
            cropY0 = 0
        } else if targetAspect > currentAspect + 0.005 {
            cropW = Float(rotW)
            cropH = cropW / targetAspect
            cropX0 = 0
            cropY0 = (Float(rotH) - cropH) * 0.5
        } else {
            cropW = Float(rotW)
            cropH = Float(rotH)
            cropX0 = 0
            cropY0 = 0
        }
        var elev = [Float](repeating: 0, count: outW * outH)
        var rawZ = [Float](repeating: 0, count: outW * outH)
        let scaleX = (cropW - 1) / Float(max(1, outW - 1))
        let scaleY = (cropH - 1) / Float(max(1, outH - 1))
        for y in 0..<outH {
            let gy = cropY0 + Float(y) * scaleY
            let y0 = max(0, min(rotH - 1, Int(gy))), y1 = min(rotH - 1, y0 + 1)
            let fy = gy - Float(y0)
            let r0 = y0 * rotW, r1 = y1 * rotW
            let dstRow = y * outW
            for x in 0..<outW {
                let gx = cropX0 + Float(x) * scaleX
                let x0 = max(0, min(rotW - 1, Int(gx))), x1 = min(rotW - 1, x0 + 1)
                let fx = gx - Float(x0)
                let top = hRot[r0 + x0] + (hRot[r0 + x1] - hRot[r0 + x0]) * fx
                let bot = hRot[r1 + x0] + (hRot[r1 + x1] - hRot[r1 + x0]) * fx
                elev[dstRow + x] = top + (bot - top) * fy
                rawZ[dstRow + x] = zMM[r0 + x0]
            }
        }
        bufferLock.withLock {
            latestLiveElevationMM = elev
            latestLiveRawZMM = rawZ
            latestLiveDepthSize = (outW, outH)
            latestLiveDepthTime = now
        }
    }
}

extension CameraSessionController: AVCaptureMetadataOutputObjectsDelegate {
    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard active, isBarcodeModeActive else { return }
        let codes = Set(metadataObjects.compactMap { object -> String? in
            guard let code = object as? AVMetadataMachineReadableCodeObject else { return nil }
            return PackageBarcode.validated(code.stringValue, compressed: code.type == .upce)
        })
        if codes.count > 1 { clearBarcode(); return }
        guard let digits = codes.first else { return }

        if detectedBarcode != digits {
            detectedBarcode = digits
            Task { @MainActor in Haptics.tick(major: true) }
        }

        barcodeResetWorkItem?.cancel()
        let reset = DispatchWorkItem { [weak self] in
            self?.detectedBarcode = nil
        }
        barcodeResetWorkItem = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: reset)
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
    let onCapture: (MealPhoto, String?, ScanMode, Bool) -> Void
    var onClose: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller = CameraSessionController()

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var captureNS
    private var motion: AppMotion { AppMotion(reduceMotion) }
    @Binding private var selectedMode: ScanMode
    @State private var captureStyle: CameraCaptureStyle
    @State private var showTips = false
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
        onCapture: @escaping (MealPhoto, String?, ScanMode, Bool) -> Void,
        onClose: (() -> Void)? = nil
    ) {
        self.initialUseCircle = initialUseCircle
        self.onCapture = onCapture
        self.onClose = onClose
        _selectedMode = selectedMode
        _captureStyle = State(initialValue: initialUseCircle ? .circle : .food)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Live viewfinder
            viewfinderLayer
                .ignoresSafeArea()

            // Minimal FSD-style continuous neural surface projection directly from MacroNet2026
            if controller.authState == .authorized && captureStyle != .barcode {
                RealityPerceptionHUD(
                    frame: controller.realityFrame,
                    capturePulseToken: capturePulseToken
                )
                .ignoresSafeArea()
            }

            // Subtle shutter flash pulse
            Color.white
                .opacity(flashPulseOpacity)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            // Center barcode reticle or framing guides
            if controller.authState == .authorized {
                reticleOverlay
                    .allowsHitTesting(false)
            }

            // Top & Bottom Liquid Glass HUD
            VStack(spacing: 0) {
                topHUD
                    .padding(.horizontal, 18)
                    .padding(.top, 12)

                if showTips {
                    tipBanner
                        .padding(.horizontal, 18)
                        .padding(.top, 12)
                        .transition(motion.blurFade)
                }

                if subscription.scanDebugEnabled && controller.authState == .authorized {
                    lidarDebugStatusPill
                        .padding(.top, 10)
                        .allowsHitTesting(false)
                        .transition(motion.blurFade)
                }

                if let barcode = controller.detectedBarcode {
                    barcodePill(barcode)
                        .padding(.top, 14)
                        .transition(motion.blurFade)
                }

                Spacer()

                bottomControls
                    .padding(.horizontal, 20)
                    .padding(.bottom, 22)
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
        .animation(motion.control, value: controller.detectedBarcode)
        .animation(motion.fade, value: isLoadingLibraryPhoto)
        .animation(motion.control, value: selectedMode)
        .preferredColorScheme(.dark)
        .statusBarHidden(false)
        .onAppear {
            visible = true
            controller.isBarcodeModeActive = (captureStyle == .barcode)
            controller.setFoodMode(captureStyle == .food)
            controller.start()
        }
        .onDisappear {
            visible = false
            controller.stop()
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
        .onChange(of: pickedPhotoItem) { newItem in
            guard let newItem else { return }
            loadPickedPhoto(newItem)
        }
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
        case .denied:
            permissionDeniedView
        case .unavailable:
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
            .padding(.bottom, 70)
        }
    }

    // MARK: - Reticle Overlay

    @ViewBuilder
    private var reticleOverlay: some View {
        if captureStyle == .barcode {
            VStack {
                Spacer()
                ZStack {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(
                            controller.detectedBarcode != nil ? MacroPalette.protein : Color.white.opacity(0.75),
                            lineWidth: controller.detectedBarcode != nil ? 2.5 : 1.75
                        )
                        .frame(width: 280, height: 156)

                    if controller.detectedBarcode == nil {
                        Text("Align package barcode")
                            .roundedFont(13, weight: .semibold)
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .macroGlass(in: Capsule())
                            .offset(y: 102)
                    }
                }
                Spacer()
                Spacer()
            }
        }
    }

    // MARK: - Top Liquid Glass HUD

    private var topHUD: some View {
        MacroGlassContainer(spacing: 10) {
            HStack {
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
            return String(localized: "Hold the package barcode steady in the frame, then tap shutter to attach the label.")
        case .circle:
            return String(localized: "Take a photo of a shared table or buffet, then circle only what you ate.")
        }
    }

    private var lidarDebugStatusPill: some View {
        let ready = controller.lidarActive && captureStyle == .food &&
            abs(controller.activeZoomPreset - 1.0) < 0.05 && controller.flashSetting == .off
        let label: String = {
            if ready { return "LiDAR 1× Ready" }
            if !controller.lidarAvailable { return "No LiDAR Sensor" }
            if captureStyle != .food { return "LiDAR Off · \(captureStyle.rawValue)" }
            if abs(controller.activeZoomPreset - 1.0) >= 0.05 {
                let z = controller.activeZoomPreset.formatted(.number.precision(.fractionLength(0...1)))
                return "LiDAR Off · \(z)× Zoom"
            }
            if controller.flashSetting != .off { return "LiDAR Off · Flash \(controller.flashSetting == .on ? "On" : "Auto")" }
            return "LiDAR Standby"
        }()
        return HStack(spacing: 7) {
            Circle()
                .fill(ready ? MacroPalette.protein : MacroPalette.fat)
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

    private var bottomControls: some View {
        VStack(spacing: 16) {
            // Zoom presets (only when physical camera is active)
            if controller.authState == .authorized {
                zoomPresetPill
            }

            // 3-option mode capsule: Food | Barcode | Circle
            captureStyleCapsule

            // Shutter row: Flash | Apple Shutter | Photo Library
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
                    shutterButton
                    if controller.authState != .unavailable {
                        Spacer()

                        PhotosPicker(selection: $pickedPhotoItem, matching: .images, preferredItemEncoding: .current) {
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
            .padding(.horizontal, 14)
        }
    }

    private var zoomPresetPill: some View {
        HStack(spacing: 4) {
            ForEach(zoomPresets, id: \.self) { preset in
                let isSelected = abs(controller.activeZoomPreset - preset) < 0.05
                let isAvailable = preset >= 1.0 || controller.supportsUltraWide
                Button {
                    guard isAvailable else { return }
                    Haptics.selection()
                    withAnimation(motion.control) {
                        controller.setZoomPreset(preset)
                    }
                } label: {
                    Text(zoomLabel(preset, selected: isSelected))
                        .roundedFont(12, weight: .bold)
                        .foregroundStyle(isSelected ? Color.black : Color.white.opacity(isAvailable ? 0.88 : 0.35))
                        .frame(width: 38, height: 32)
                        .background(
                            Circle()
                                .fill(isSelected ? Color.white : Color.clear)
                        )
                }
                .buttonStyle(ResponsivePress())
                .disabled(!isAvailable)
            }
        }
        .padding(4)
        .macroGlass(in: Capsule())
    }

    private func zoomLabel(_ value: Double, selected: Bool) -> String {
        let base = value.formatted(.number.precision(.fractionLength(0...1)))
        return selected ? "\(base)×" : base
    }

    private var captureStyleCapsule: some View {
        HStack(spacing: 4) {
            ForEach(CameraCaptureStyle.allCases) { style in
                let active = captureStyle == style
                Button {
                    guard !active else { return }
                    Haptics.tick()
                    withAnimation(motion.control) {
                        captureStyle = style
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: style.symbolName)
                            .font(.system(size: 12, weight: .semibold))
                        Text(style.title)
                            .roundedFont(13, weight: .bold)
                    }
                    .foregroundStyle(active ? Color.black : Color.white.opacity(0.88))
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .background {
                        if active {
                            Capsule().fill(.white)
                                .matchedGeometryEffect(id: "captureStyle", in: captureNS)
                        }
                    }
                }
                .buttonStyle(ResponsivePress())
            }
        }
        .padding(4)
        .macroGlass(in: Capsule())
    }

    private var canCapture: Bool {
        visible && controller.authState == .authorized && !controller.isCapturing && !isLoadingLibraryPhoto &&
            (captureStyle != .barcode || controller.detectedBarcode != nil)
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
        .accessibilityLabel(captureStyle == .barcode ? String(localized: "Scan package barcode") : String(localized: "Take Photo"))
    }

    // MARK: - Actions

    private func triggerCapture() {
        guard canCapture else { return }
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

        let capturedBarcode = captureStyle == .barcode ? controller.detectedBarcode : nil
        let mode = selectedMode
        let useCircle = (captureStyle == .circle)

        controller.capturePhoto(captureHighResDebug: subscription.scanDebugEnabled) { image, measurement, parallax in
            guard visible, scenePhase != .background else { return }
            guard let image else { photoFailed = true; return }
            closeView()
            onCapture(MealPhoto(image: image, measurement: measurement, parallaxImage: parallax), capturedBarcode, mode, useCircle)
        }
    }

    private func loadPickedPhoto(_ item: PhotosPickerItem) {
        let needsBarcode = captureStyle == .barcode
        isLoadingLibraryPhoto = true
        let mode = selectedMode
        let useCircle = (captureStyle == .circle)
        let captureRaw = subscription.scanDebugEnabled

        Task {
            defer {
                Task { @MainActor in
                    isLoadingLibraryPhoto = false
                    pickedPhotoItem = nil
                }
            }
            if let data = try? await item.loadTransferable(type: Data.self),
               let photo = await MacroScanAPI.decodeMealPhoto(data, captureDebugRaw: captureRaw) {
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
