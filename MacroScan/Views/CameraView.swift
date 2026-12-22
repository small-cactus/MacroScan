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

    private let sessionQueue = DispatchQueue(label: "com.smallcactus.MacroScan.camera.session")
    private let photoOutput = AVCapturePhotoOutput()
    private let metadataOutput = AVCaptureMetadataOutput()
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
    private var pendingPhoto: (id: Int64, completion: (UIImage?, CameraSample?) -> Void)?
    private var pendingDepthNote: String?
    private var captureHighResDebugDepth = false
    private var barcodeResetWorkItem: DispatchWorkItem?

    private var active = false
    private var requestingAccess = false
    var isBarcodeModeActive = false {
        didSet {
            if oldValue != isBarcodeModeActive { clearBarcode() }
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
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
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
            if !self.session.isRunning {
                self.session.startRunning()
            }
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

        if session.canAddOutput(metadataOutput) {
            session.addOutput(metadataOutput)
            metadataOutput.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
            let desired: [AVMetadataObject.ObjectType] = [.ean8, .ean13, .upce, .code128]
            let supported = desired.filter { metadataOutput.availableMetadataObjectTypes.contains($0) }
            metadataOutput.metadataObjectTypes = supported
        }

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
        if current !== target {
            session.beginConfiguration()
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
            session.commitConfiguration()
        } else if depthInput == nil {
            let shouldEnable = wantsStereoDepth && photoOutput.isDepthDataDeliverySupported
            if photoOutput.isDepthDataDeliveryEnabled != shouldEnable {
                session.beginConfiguration()
                photoOutput.isDepthDataDeliveryEnabled = shouldEnable
                session.commitConfiguration()
            }
        }
        guard let activeInput = session.inputs.first as? AVCaptureDeviceInput else { return }
        videoDevice = activeInput.device
        let isLiDAR = activeInput.device.deviceType == .builtInLiDARDepthCamera && photoOutput.isDepthDataDeliveryEnabled
        DispatchQueue.main.async { self.lidarActive = isLiDAR }
        applyZoomFactorLocked(device: activeInput.device, displayPreset: currentPreset)
    }

    func setZoomPreset(_ preset: Double) {
        DispatchQueue.main.async {
            self.activeZoomPreset = preset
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

    func capturePhoto(captureHighResDebug: Bool = false, completion: @escaping (UIImage?, CameraSample?) -> Void) {
        guard !isCapturing else { return }
        isCapturing = true
        let requestedFlash = flashSetting.avFlashMode

        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.captureHighResDebugDepth = captureHighResDebug
            guard self.isConfigured, self.session.isRunning else {
                DispatchQueue.main.async { self.isCapturing = false; completion(nil, nil) }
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
            Task { @MainActor in
                let image: UIImage? = if let data { await MacroScanAPI.decodePhoto(data) } else { nil }
                self.isCapturing = false
                pending.completion(image, finalMeasurement)
            }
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

        controller.capturePhoto(captureHighResDebug: subscription.scanDebugEnabled) { image, measurement in
            guard visible, scenePhase != .background else { return }
            guard let image else { photoFailed = true; return }
            closeView()
            onCapture(MealPhoto(image: image, measurement: measurement), capturedBarcode, mode, useCircle)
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
