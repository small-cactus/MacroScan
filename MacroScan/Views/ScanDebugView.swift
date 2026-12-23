import Metal
import PhotosUI
import QuartzCore
import SwiftUI
import UIKit
import simd

/// Visual, TestFlight-only Spatial & Neural Telemetry Inspector showing ONLY the live signals
/// powering MacroScan's 2026 pipeline: RGB-guided 3D LiDAR topography, on-device MacroNet-2026
/// calorie-density saliency, 16×12 server depth grid, 3-signal reconciler fusion, and wire payload.
struct ScanDebugSheet: View {
    let initialRecordID: String

    @EnvironmentObject private var journal: JournalStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum DebugTab: String, CaseIterable, Identifiable {
        case spatial = "Spatial"
        case pipeline = "Pipeline"
        case payload = "Payload"
        var id: String { rawValue }
    }

    private enum SpatialLayer: String, CaseIterable, Identifiable {
        case model3D = "3D Model"
        case topo = "3D Topo"
        case macroNet = "MacroNet"
        case lidar = "LiDAR"
        case grid = "16×12 Grid"
        var id: String { rawValue }

        var icon: String {
            switch self {
            case .model3D: return "cube.fill"
            case .topo: return "mountain.2.fill"
            case .macroNet: return "brain.head.profile"
            case .lidar: return "cube.transparent.fill"
            case .grid: return "grid"
            }
        }

        var accent: Color {
            switch self {
            case .model3D: return Color(red: 0.28, green: 0.72, blue: 1.00)
            case .topo: return Color(red: 0.22, green: 0.85, blue: 0.96)
            case .macroNet: return Color(red: 0.98, green: 0.56, blue: 0.22)
            case .lidar: return Color(red: 0.30, green: 0.78, blue: 0.54)
            case .grid: return Color(red: 0.62, green: 0.52, blue: 0.98)
            }
        }
    }

    private enum InspectMode: String, CaseIterable, Identifiable {
        case overlay = "Overlay"
        case split = "Split A|B"
        var id: String { rawValue }
    }

    @State private var activeRecordID: String
    @State private var selectedTab: DebugTab = .spatial
    @State private var activeLayer: SpatialLayer = .model3D
    @State private var inspectMode: InspectMode = .overlay
    @State private var overlayOpacity: Double = 0.88
    @State private var splitPosition: CGFloat = 0.52
    @State private var showMeasuredBoxes = true
    @State private var show3DTable = true
    @State private var orbitYaw: Float = 0
    @State private var orbitPitch: Float = 0
    @State private var dragStartYaw: Float = 0
    @State private var dragStartPitch: Float = 0
    @State private var probePoint: CGPoint? = nil
    @State private var copiedPayload = false

    @State private var computingVisualsForID: String? = nil
    @State private var pickedPhotoItem: PhotosPickerItem? = nil
    @State private var isLoadingPickedPhoto = false
    @State private var errorBanner: String? = nil
    @State private var isExportingZip = false
    @State private var exportedZipURL: URL? = nil

    init(recordID: String) {
        self.initialRecordID = recordID
        _activeRecordID = State(initialValue: recordID)
    }

    private var record: ScanDebugRecord? {
        if !activeRecordID.isEmpty, let exact = journal.debugRecord(for: activeRecordID) {
            return exact
        }
        return journal.latestDebugRecord
    }

    private func availableLayers(for rec: ScanDebugRecord) -> [SpatialLayer] {
        var list: [SpatialLayer] = []
        if rec.photoImage != nil && rec.activeDepthMap != nil {
            list.append(.model3D)
        }
        if rec.photoImage != nil {
            list.append(.topo)
            list.append(.macroNet)
        }
        if rec.activeDepthMap != nil {
            list.append(.lidar)
        }
        if rec.serverGrid != nil {
            list.append(.grid)
        }
        return list
    }

    var body: some View {
        NavigationStack {
            Group {
                if let rec = record {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 16) {
                            telemetryHeader(rec)

                            if let errorBanner {
                                HStack(spacing: 8) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(MacroPalette.fat)
                                    Text(verbatim: errorBanner)
                                        .font(.system(size: 12.5, weight: .medium, design: .rounded))
                                        .foregroundStyle(.primary)
                                    Spacer()
                                }
                                .padding(12)
                                .macroCard(16)
                            }

                            Picker("Section", selection: $selectedTab) {
                                ForEach(DebugTab.allCases) { tab in
                                    Text(verbatim: tab.rawValue).tag(tab)
                                }
                            }
                            .pickerStyle(.segmented)
                            .accessibilityIdentifier("debug.tabs")
                            .onChange(of: selectedTab) { _ in Haptics.tick() }

                            switch selectedTab {
                            case .spatial:
                                spatialTab(rec)
                            case .pipeline:
                                pipelineTab(rec)
                            case .payload:
                                payloadTab(rec)
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.top, 8)
                        .padding(.bottom, 30)
                    }
                    .onAppear {
                        configureInitialLayer(for: rec)
                    }
                    .onChange(of: activeRecordID) { _ in
                        probePoint = nil
                        orbitYaw = 0; orbitPitch = 0
                        dragStartYaw = 0; dragStartPitch = 0
                        if let current = self.record {
                            configureInitialLayer(for: current)
                        }
                    }
                    .task(id: rec.id) {
                        await computeActiveVisualsIfNeeded(for: rec)
                    }
                } else {
                    emptyState
                }
            }
            .background(MacroCanvasBackground())
            .navigationTitle("Spatial Telemetry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 6) {
                        if journal.debugOrder.count > 1 {
                            Menu {
                                ForEach(journal.debugOrder, id: \.self) { id in
                                    if let item = journal.debugRecord(for: id) {
                                        Button {
                                            Haptics.selection()
                                            activeRecordID = id
                                        } label: {
                                            Label(
                                                "\(item.outcome.productName ?? item.mode.label) · \(item.shortDepthBadge)",
                                                systemImage: id == (record?.id ?? activeRecordID) ? "checkmark" : item.mode.symbolName
                                            )
                                        }
                                    }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "clock.arrow.circlepath")
                                    Text(verbatim: "\(journal.debugOrder.count)").monospacedDigit()
                                }
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .padding(.horizontal, 10)
                                .frame(height: 32)
                                .macroSurface(in: Capsule())
                            }
                            .accessibilityIdentifier("debug.history")
                        }

                        PhotosPicker(selection: $pickedPhotoItem, matching: .images, photoLibrary: .shared()) {
                            Group {
                                if isLoadingPickedPhoto {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "photo.badge.plus")
                                        .font(.system(size: 13, weight: .semibold))
                                }
                            }
                            .frame(width: 32, height: 32)
                            .macroSurface(in: Circle())
                        }
                        .accessibilityLabel("Inspect library photo")
                        .accessibilityIdentifier("debug.depth.pick-photo")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 6) {
                        if let rec = record {
                            Button {
                                Haptics.selection()
                                exportActiveRecord(rec)
                            } label: {
                                Group {
                                    if isExportingZip {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Image(systemName: "square.and.arrow.up")
                                            .font(.system(size: 13.5, weight: .bold))
                                    }
                                }
                                .frame(width: 32, height: 32)
                            }
                            .disabled(isExportingZip)
                            .accessibilityLabel("Export Raw Scan & LiDAR")
                            .accessibilityIdentifier("debug.export")
                        }

                        Button {
                            Haptics.selection()
                            dismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 14, weight: .bold))
                                .frame(width: 32, height: 32)
                        }
                        .accessibilityLabel("Close")
                        .accessibilityIdentifier("debug.close")
                    }
                }
            }
            .onChange(of: pickedPhotoItem) { item in
                guard let item else { return }
                Task { await importLocalPhoto(item) }
            }
            .sheet(isPresented: Binding(
                get: { exportedZipURL != nil },
                set: { if !$0 { exportedZipURL = nil } }
            )) {
                if let url = exportedZipURL {
                    DebugShareSheet(items: [url]).ignoresSafeArea()
                }
            }
        }
        .accessibilityIdentifier("debug.sheet")
    }

    // MARK: - Actions & Visual Computation

    private func configureInitialLayer(for rec: ScanDebugRecord) {
        let layers = availableLayers(for: rec)
        if !layers.contains(activeLayer), let first = layers.first {
            activeLayer = first
        }
    }

    private func computeActiveVisualsIfNeeded(for rec: ScanDebugRecord) async {
        guard let photo = rec.photoImage else { return }
        guard rec.saliency12 == nil || rec.realityOverlayImage == nil else { return }
        let recID = rec.id
        computingVisualsForID = recID
        let depthMap = rec.activeDepthMap

        let stillGeo6: [Float]? = {
            guard let d = depthMap, d.width >= 8, d.height >= 8 else { return nil }
            let baseZ = max(d.p95MM, d.medianMM + 30.0)
            let heights = d.distancesMM.map { z -> Float in
                guard z >= 120 && z <= 1500 else { return 0 }
                return min(250.0, max(0.0, baseZ - z))
            }
            let fovTan: SIMD2<Float> = if let g = rec.serverGrid {
                SIMD2<Float>(
                    Float(tan(Double(g.fovDegreesXY.x) * .pi / 360.0)),
                    Float(tan(Double(g.fovDegreesXY.y) * .pi / 360.0))
                )
            } else {
                SIMD2<Float>(0.555, 0.74)
            }
            return PortionNeuralEstimator.buildGeo6(
                uprightWidth: d.width,
                uprightHeight: d.height,
                heightsMM: heights,
                zMM: d.distancesMM,
                tanHalfFOV: fovTan
            )
        }()

        let denseField: PortionNeuralEstimator.DenseCalorieField?
        let sal12: [Float]?
        if let existing = rec.denseCalorieField {
            denseField = existing
            sal12 = rec.saliency12 ?? existing.saliency12
        } else if let computed = await PortionNeuralEstimator.shared.liveDenseCalorieField(from: photo, liveGeo6: stillGeo6) {
            denseField = computed
            sal12 = computed.saliency12
        } else {
            denseField = nil
            sal12 = if let existing = rec.saliency12 {
                existing
            } else {
                await PortionNeuralEstimator.shared.liveSaliencyMap(from: photo)
            }
        }

        let photoW = max(1, Int(photo.size.width.rounded()))
        let photoH = max(1, Int(photo.size.height.rounded()))
        let (salImg, topoImg): (UIImage?, UIImage?) = await Task.detached(priority: .userInitiated) {
            let sImg: UIImage?
            if let denseField {
                sImg = RealityPerceptionFrame.renderDenseCalorieOverlay(
                    field: denseField,
                    aspectWidth: photoW,
                    aspectHeight: photoH
                )
            } else {
                sImg = sal12.flatMap { RealityPerceptionFrame.renderSaliencyOverlay(saliency12: $0) }
            }
            let tImg = RealityPerceptionFrame.renderStillTopoOverlay(
                photo: photo,
                uprightDepth: depthMap,
                saliency12: sal12
            )
            return (sImg, tImg)
        }.value

        if computingVisualsForID == recID { computingVisualsForID = nil }
        journal.updateDebugTelemetry(
            for: recID,
            saliency12: sal12,
            denseCalorieField: denseField,
            saliencyHeatmap: salImg,
            realityOverlay: topoImg
        )
    }

    private func importLocalPhoto(_ item: PhotosPickerItem) async {
        isLoadingPickedPhoto = true
        errorBanner = nil
        defer {
            isLoadingPickedPhoto = false
            pickedPhotoItem = nil
        }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let mealPhoto = await MacroScanAPI.decodeMealPhoto(data, fromGallery: true, captureDebugRaw: true) else {
                errorBanner = "Could not load selected photo."
                return
            }
            let image = mealPhoto.image
            let sample = mealPhoto.measurement
            let prior = await PortionNeuralEstimator.shared.estimate(image: image, sample: sample)
            let localRec = ScanDebugPayloadFormatter.buildLocalPhotoComparisonRecord(
                photo: image,
                measurement: sample,
                neuralPrior: prior,
                rawByteCount: data.count
            )
            if let raw = sample?.rawDebugCapture {
                DebugCaptureStore.shared.save(raw, for: localRec.id)
            }
            journal.storeDebugRecord(localRec)
            activeRecordID = localRec.id
            Haptics.success()
        } catch {
            errorBanner = "Photo import failed: \(error.localizedDescription)"
        }
    }

    private func exportActiveRecord(_ rec: ScanDebugRecord) {
        guard !isExportingZip else { return }
        isExportingZip = true
        errorBanner = nil
        let meal = journal.entries.first { $0.scanId == rec.id }
        Task {
            let result: Result<URL, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    return .success(try DebugScanExporter.buildExportZip(scanId: rec.id, meal: meal, debugRecord: rec))
                } catch {
                    return .failure(error)
                }
            }.value
            isExportingZip = false
            switch result {
            case .success(let url):
                Haptics.success()
                exportedZipURL = url
            case .failure(let err):
                errorBanner = "Export failed: \(err.localizedDescription)"
            }
        }
    }

    // MARK: - Top Telemetry Header

    private func telemetryHeader(_ rec: ScanDebugRecord) -> some View {
        let isWorking = rec.outcome.state == .scanning || computingVisualsForID == rec.id
        let title = rec.outcome.productName ?? rec.mode.label
        return HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.16, green: 0.78, blue: 0.96).opacity(0.26),
                                Color(red: 0.98, green: 0.56, blue: 0.22).opacity(0.22)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 40, height: 40)
                if isWorking {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: rec.activeDepthMap != nil ? "viewfinder.circle.fill" : "brain.head.profile")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color(red: 0.22, green: 0.85, blue: 0.96))
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: title)
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .lineLimit(1)
                    if let cal = rec.outcome.calories {
                        Text(verbatim: "\(cal) kcal")
                            .font(.system(size: 12, weight: .heavy, design: .rounded))
                            .monospacedDigit()
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                    }
                }
                Text(verbatim: "\(rec.mode.label) · \(rec.shortDepthBadge)\(rec.usedParallax ? " · Parallax" : "")")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(MacroPalette.caption)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .macroCard(22)
    }

    // MARK: - Spatial Tab

    @ViewBuilder
    private func spatialTab(_ rec: ScanDebugRecord) -> some View {
        if rec.photoImage != nil {
            spatialProjectionCard(rec)
        }
        threeSignalFusionCard(rec)
        geometryAndOpticsCard(rec)
    }

    private func canvasAspect(for rec: ScanDebugRecord) -> CGFloat {
        if let photo = rec.photoImage, photo.size.height > 0 {
            return max(0.55, min(1.5, photo.size.width / photo.size.height))
        }
        if let d = rec.activeDepthMap, d.height > 0 {
            return CGFloat(d.width) / CGFloat(d.height)
        }
        return 0.75
    }

    private func overlayImage(for layer: SpatialLayer, in rec: ScanDebugRecord) -> UIImage? {
        switch layer {
        case .model3D: return nil
        case .topo: return rec.realityOverlayImage
        case .macroNet: return rec.saliencyHeatmapImage
        case .lidar: return rec.hiResHeatmapImage ?? rec.depthHeatmapImage
        case .grid: return rec.serverGridHeatmapImage
        }
    }

    private func spatialProjectionCard(_ rec: ScanDebugRecord) -> some View {
        let layers = availableLayers(for: rec)
        let aspect = canvasAspect(for: rec)
        let currentOverlay = overlayImage(for: activeLayer, in: rec)
        let isComputingLayer = computingVisualsForID == rec.id && (activeLayer == .topo || activeLayer == .macroNet) && currentOverlay == nil

        return VStack(alignment: .leading, spacing: 12) {
            // Header + Inspect mode toggle
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "LIVE SPATIAL PROJECTION")
                        .font(.system(size: 11, weight: .heavy, design: .rounded))
                        .tracking(0.9)
                        .foregroundStyle(activeLayer.accent)
                    Text(verbatim: layerSubtitle(activeLayer, for: rec))
                        .font(.system(size: 12.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if activeLayer == .model3D {
                    Button {
                        Haptics.tick()
                        orbitYaw = 0
                        orbitPitch = 0
                        dragStartYaw = 0
                        dragStartPitch = 0
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "scope")
                                .font(.system(size: 11, weight: .bold))
                            Text(verbatim: "Phone POV")
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                    }
                    .buttonStyle(.plain)
                } else {
                    Picker("View", selection: $inspectMode) {
                        ForEach(InspectMode.allCases) { m in
                            Text(verbatim: m.rawValue).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 146)
                    .onChange(of: inspectMode) { _ in Haptics.tick() }
                }
            }

            // Layer chips
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(layers) { layer in
                        let selected = activeLayer == layer
                        Button {
                            Haptics.selection()
                            activeLayer = layer
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: layer.icon)
                                    .font(.system(size: 11, weight: .bold))
                                Text(verbatim: layer.rawValue)
                                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .foregroundStyle(selected ? Color.white : .primary)
                            .background(
                                selected
                                    ? AnyShapeStyle(
                                        LinearGradient(
                                            colors: [layer.accent, layer.accent.opacity(0.72)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                    : AnyShapeStyle(Color.primary.opacity(0.06)),
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Interactive Spatial Canvas
            if activeLayer == .model3D, let photo = rec.photoImage, let depth = rec.activeDepthMap {
                ZStack {
                    LinearGradient(
                        colors: [Color(red: 0.05, green: 0.06, blue: 0.09), Color(red: 0.02, green: 0.02, blue: 0.04)],
                        startPoint: .top,
                        endPoint: .bottom
                    )

                    Debug3DMetalView(
                        recordID: rec.id,
                        photo: photo,
                        depth: depth,
                        fovDegreesXY: rec.serverGrid.map { ($0.fovDegreesXY.x, $0.fovDegreesXY.y) },
                        yaw: orbitYaw,
                        pitch: orbitPitch,
                        showTable: show3DTable
                    )
                    .gesture(
                        DragGesture(minimumDistance: 1)
                            .onChanged { value in
                                orbitYaw = dragStartYaw + Float(value.translation.width) * 0.011
                                orbitPitch = max(-1.15, min(1.15, dragStartPitch + Float(value.translation.height) * 0.011))
                            }
                            .onEnded { _ in
                                dragStartYaw = orbitYaw
                                dragStartPitch = orbitPitch
                            }
                    )
                    .onTapGesture(count: 2) {
                        Haptics.tick()
                        orbitYaw = 0; orbitPitch = 0
                        dragStartYaw = 0; dragStartPitch = 0
                    }

                    VStack {
                        Spacer()
                        HStack {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(activeLayer.accent)
                                    .frame(width: 6, height: 6)
                                Text(verbatim: "3D LiDAR · Drag to orbit · Double-tap POV")
                                    .font(.system(size: 11, weight: .bold, design: .rounded))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.black.opacity(0.62), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.75))
                            Spacer()
                        }
                        .padding(10)
                    }
                    .allowsHitTesting(false)
                }
                .aspectRatio(aspect, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(activeLayer.accent.opacity(0.32), lineWidth: 1)
                )

                Toggle("Show 5 cm Metric Grid in 3D", isOn: $show3DTable)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .tint(activeLayer.accent)
            } else {
                ZStack {
                    Color.black

                    if let photo = rec.photoImage {
                        Image(uiImage: photo)
                            .resizable()
                            .scaledToFill()
                    }

                if let overlay = currentOverlay {
                    if inspectMode == .overlay {
                        Image(uiImage: overlay)
                            .resizable()
                            .interpolation(activeLayer == .grid ? .none : .high)
                            .scaledToFill()
                            .opacity(activeLayer == .topo ? min(1.0, overlayOpacity + 0.12) : overlayOpacity)
                    } else {
                        GeometryReader { geo in
                            Image(uiImage: overlay)
                                .resizable()
                                .interpolation(activeLayer == .grid ? .none : .high)
                                .scaledToFill()
                                .frame(width: geo.size.width, height: geo.size.height)
                                .clipped()
                                .mask(
                                    HStack(spacing: 0) {
                                        Color.clear.frame(width: max(0, geo.size.width * splitPosition))
                                        Color.white
                                    }
                                )
                        }
                    }
                }

                // Server 16×12 grid lines & VLM measured region boxes
                if activeLayer == .grid, let grid = rec.serverGrid {
                    serverGridOverlay(grid: grid, regions: showMeasuredBoxes ? (rec.outcome.depthDebug?.measuredRegions ?? []) : [])
                }

                // Split wipe divider handle
                if inspectMode == .split {
                    GeometryReader { geo in
                        let x = max(24, min(geo.size.width - 24, geo.size.width * splitPosition))
                        ZStack {
                            Rectangle()
                                .fill(Color.white.opacity(0.9))
                                .frame(width: 2)
                                .shadow(color: .black.opacity(0.6), radius: 3)
                            Circle()
                                .fill(.ultraThinMaterial)
                                .frame(width: 32, height: 32)
                                .overlay(
                                    Image(systemName: "arrow.left.and.right")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundStyle(.white)
                                )
                                .overlay(Circle().strokeBorder(.white.opacity(0.6), lineWidth: 1))
                                .shadow(color: .black.opacity(0.45), radius: 6)
                        }
                        .position(x: x, y: geo.size.height * 0.5)
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    splitPosition = max(0.06, min(0.94, value.location.x / max(1, geo.size.width)))
                                }
                        )
                    }
                } else {
                    // Precision crosshair probe gesture
                    GeometryReader { geo in
                        Color.clear
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        let nx = max(0, min(1, value.location.x / max(1, geo.size.width)))
                                        let ny = max(0, min(1, value.location.y / max(1, geo.size.height)))
                                        probePoint = CGPoint(x: nx, y: ny)
                                    }
                            )
                        if let pt = probePoint {
                            let px = pt.x * geo.size.width
                            let py = pt.y * geo.size.height
                            ZStack {
                                Circle()
                                    .strokeBorder(Color.white, lineWidth: 1.8)
                                    .background(Circle().fill(activeLayer.accent.opacity(0.32)))
                                    .frame(width: 24, height: 24)
                                Circle()
                                    .fill(Color.white)
                                    .frame(width: 4, height: 4)
                            }
                            .shadow(color: .black.opacity(0.7), radius: 4)
                            .position(x: px, y: py)
                            .allowsHitTesting(false)
                        }
                    }
                }

                if isComputingLayer {
                    VStack(spacing: 8) {
                        ProgressView().tint(.white)
                        Text(verbatim: "Computing \(activeLayer.rawValue)…")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                }

                // Subtle bottom-left HUD telemetry chip
                VStack {
                    Spacer()
                    HStack {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(activeLayer.accent)
                                .frame(width: 6, height: 6)
                            Text(verbatim: activeLayer.rawValue)
                                .font(.system(size: 11, weight: .bold, design: .rounded))
                            if inspectMode == .split {
                                Text(verbatim: "· Photo | Map")
                                    .font(.system(size: 11, weight: .medium, design: .rounded))
                                    .opacity(0.8)
                            } else if let pt = probePoint {
                                Text(verbatim: probeSummary(at: pt, in: rec))
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            }
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.62), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.75))
                        Spacer()
                        if probePoint != nil && inspectMode == .overlay {
                            Button {
                                probePoint = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 24, height: 24)
                                    .background(Color.black.opacity(0.62), in: Circle())
                            }
                        }
                    }
                    .padding(10)
                }
            }
            .aspectRatio(aspect, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(activeLayer.accent.opacity(0.32), lineWidth: 1)
            )

            // Opacity slider or split hint
            if inspectMode == .overlay {
                HStack(spacing: 10) {
                    Image(systemName: "circle.lefthalf.filled")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Slider(value: $overlayOpacity, in: 0.15...1.0)
                        .tint(activeLayer.accent)
                    Text(verbatim: "\(Int((overlayOpacity * 100).rounded()))%")
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 38, alignment: .trailing)
                }
            } else {
                Text(verbatim: "Drag the divider left or right to compare the raw photo against \(activeLayer.rawValue).")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }

            if activeLayer != .model3D && activeLayer == .grid, !(rec.outcome.depthDebug?.measuredRegions ?? []).isEmpty {
                Toggle("Show VLM Measured Region Boxes", isOn: $showMeasuredBoxes)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .tint(activeLayer.accent)
            }
            } // end else non-3D canvas
        }
        .padding(15)
        .macroCard(24)
    }

    private func layerSubtitle(_ layer: SpatialLayer, for rec: ScanDebugRecord) -> String {
        switch layer {
        case .model3D:
            if let d = rec.activeDepthMap {
                return "Phone-POV 3D LiDAR food + tabletop (\(d.width)×\(d.height))"
            }
            return "Phone-POV 3D reconstruction"
        case .topo:
            if let d = rec.activeDepthMap {
                return "RGB-guided LiDAR \(d.width)×\(d.height) · 10mm / 5mm contours"
            }
            return "Vision silhouette + MacroNet-2026 contours"
        case .macroNet:
            let gridLabel = rec.denseCalorieField.map { "\($0.width)×\($0.height) kcal/g neural field" } ?? "12×12 energy field"
            if let np = rec.neuralPrior {
                return "MacroNet-2026 \(gridLabel) · \(Int(np.calories.rounded())) kcal · \(Int(np.grams.rounded())) g"
            }
            return "MacroNet-2026 \(gridLabel)"
        case .lidar:
            if let d = rec.activeDepthMap {
                return "\(d.width)×\(d.height) absolute depth · \(Int(d.p05MM.rounded()))–\(Int(d.p95MM.rounded())) mm"
            }
            return "Hardware depth map"
        case .grid:
            if let g = rec.serverGrid {
                return "\(g.columns)×\(g.rows) calibrated grid \(rec.serverGridSent ? "sent to Worker" : "(local)")"
            }
            return "Calibrated server grid"
        }
    }

    private func probeSummary(at pt: CGPoint, in rec: ScanDebugRecord) -> String {
        var bits: [String] = []
        if let d = rec.activeDepthMap, let mm = d.sample(normalizedX: pt.x, normalizedY: pt.y).mm {
            bits.append("\(Int(mm.rounded()))mm")
        }
        if let dense = rec.denseCalorieField {
            let s = dense.sample(normalizedX: pt.x, normalizedY: pt.y)
            if s.foodProb >= 0.25 {
                bits.append(String(format: "%.2f kcal/g", s.kcalPerGram))
            } else {
                bits.append("Background")
            }
        } else if let sal = rec.saliency12, sal.count == 144 {
            let col = min(11, max(0, Int(pt.x * 12)))
            let row = min(11, max(0, Int(pt.y * 12)))
            let val = Int((sal[row * 12 + col] * 100).rounded())
            bits.append("Energy \(val)%")
        }
        return bits.isEmpty ? "Tap to probe" : "· " + bits.joined(separator: " · ")
    }

    private func serverGridOverlay(grid: CameraSample.Grid, regions: [ScanAPIResponse.DepthModelDebug.MeasuredRegion]) -> some View {
        GeometryReader { geo in
            let cellW = geo.size.width / CGFloat(max(1, grid.columns))
            let cellH = geo.size.height / CGFloat(max(1, grid.rows))
            ZStack(alignment: .topLeading) {
                Path { path in
                    for c in 1..<grid.columns {
                        let x = CGFloat(c) * cellW
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: geo.size.height))
                    }
                    for r in 1..<grid.rows {
                        let y = CGFloat(r) * cellH
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: geo.size.width, y: y))
                    }
                }
                .stroke(Color.white.opacity(0.22), lineWidth: 0.6)

                ForEach(Array(regions.enumerated()), id: \.offset) { idx, region in
                    if region.regionPercent.count == 4 {
                        let rx = CGFloat(region.regionPercent[0]) / 100.0 * geo.size.width
                        let ry = CGFloat(region.regionPercent[1]) / 100.0 * geo.size.height
                        let rw = CGFloat(region.regionPercent[2]) / 100.0 * geo.size.width
                        let rh = CGFloat(region.regionPercent[3]) / 100.0 * geo.size.height
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color(red: 0.30, green: 0.92, blue: 0.72), lineWidth: 1.8)
                            .frame(width: max(8, rw), height: max(8, rh))
                            .overlay(alignment: .topLeading) {
                                Text(verbatim: "R\(idx + 1)")
                                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(Color(red: 0.30, green: 0.92, blue: 0.72), in: Capsule())
                                    .padding(4)
                            }
                            .offset(x: rx, y: ry)
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: - 3-Signal Fusion Convergence Card

    private func threeSignalFusionCard(_ rec: ScanDebugRecord) -> some View {
        let nr = rec.outcome.depthDebug?.neuralReconcile
        let np = rec.neuralPrior
        let vlmK = nr?.vlmKcal
        let nnK = nr?.neuralKcal ?? np.map { Int($0.calories.rounded()) }
        let usdaVolK = nr?.usdaVolKcal
        let finalK = rec.outcome.calories ?? nr?.targetKcal
        let maxK = Double(max(100, [vlmK, nnK, usdaVolK, finalK].compactMap { $0 }.max() ?? 500))

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "3-SIGNAL FUSION ENGINE")
                        .font(.system(size: 11, weight: .heavy, design: .rounded))
                        .tracking(0.9)
                        .foregroundStyle(Color(red: 0.98, green: 0.56, blue: 0.22))
                    Text(verbatim: "VLM + On-Device MacroNet-2026 + 3D LiDAR Physics")
                        .font(.system(size: 12.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if nr?.documentedChain == true {
                    Text(verbatim: "Chain Menu")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(Color(red: 0.22, green: 0.78, blue: 0.56))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color(red: 0.22, green: 0.78, blue: 0.56).opacity(0.14), in: Capsule())
                }
            }

            VStack(spacing: 11) {
                signalBarRow(
                    title: "VLM + USDA",
                    subtitle: rec.outcome.modelUsed ?? rec.mode.label,
                    kcal: vlmK,
                    maxKcal: maxK,
                    color: Color(red: 0.42, green: 0.56, blue: 0.98)
                )
                signalBarRow(
                    title: "MacroNet-2026",
                    subtitle: macroNetSubtitle(np: np, nr: nr, parallax: rec.usedParallax),
                    kcal: nnK,
                    maxKcal: maxK,
                    color: Color(red: 0.98, green: 0.56, blue: 0.22)
                )
                if let usdaVolK {
                    signalBarRow(
                        title: "LiDAR × USDA",
                        subtitle: nr?.bulkDensity.map { String(format: "ρ = %.2f g/cm³", $0) } ?? "3D tabletop volume",
                        kcal: usdaVolK,
                        maxKcal: maxK,
                        color: Color(red: 0.22, green: 0.85, blue: 0.96)
                    )
                }
                Divider()
                signalBarRow(
                    title: "Final Reconciled",
                    subtitle: finalSubtitle(rec: rec),
                    kcal: finalK,
                    maxKcal: maxK,
                    color: Color(red: 0.22, green: 0.82, blue: 0.54),
                    bold: true
                )
            }

            // Compact diagnostic chips
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if let sig = nr?.sigma ?? np?.sigma {
                        metricChip(label: "Sigma", value: String(format: "±%.0f%%", sig * 100), color: .orange)
                    }
                    if let rho = nr?.bulkDensity {
                        metricChip(label: "Density", value: String(format: "%.2f g/cm³", rho), color: .cyan)
                    }
                    if let vol = rec.highResVolume {
                        metricChip(label: "3D Vol", value: "\(vol.volAbove10mmCM3) cm³", color: .mint)
                    }
                    if let basis = rec.outcome.basis {
                        metricChip(label: "Basis", value: basis, color: .purple)
                    }
                    if let cc = rec.outcome.confidenceCheck {
                        metricChip(label: "Risk", value: String(format: "%.0f%%", cc.riskScore * 100), color: .pink)
                    } else if rec.outcome.state == .succeeded {
                        metricChip(label: "Confidence", value: "Clean", color: .green)
                    }
                }
            }
        }
        .padding(16)
        .macroCard(24)
    }

    private func macroNetSubtitle(
        np: CameraSample.NeuralPrior?,
        nr: ScanAPIResponse.DepthModelDebug.NeuralReconcile?,
        parallax: Bool
    ) -> String {
        var bits: [String] = []
        let src = (nr?.source ?? np?.source ?? "rgb").uppercased()
        bits.append(src)
        if let g = nr?.neuralGrams ?? np.map({ Int($0.grams.rounded()) }) {
            bits.append("\(g) g")
        }
        if parallax { bits.append("2-view parallax") }
        return bits.joined(separator: " · ")
    }

    private func finalSubtitle(rec: ScanDebugRecord) -> String {
        var bits: [String] = []
        if let g = rec.outcome.ingredientGramsTotal, g > 0 {
            bits.append("\(Int(g.rounded())) g")
        }
        if let p = rec.outcome.protein, let c = rec.outcome.carbs, let f = rec.outcome.fat {
            bits.append("\(p)P · \(c)C · \(f)F")
        }
        if let t = rec.outcome.processingTime {
            bits.append("\(t)s")
        }
        return bits.isEmpty ? "Waiting for result…" : bits.joined(separator: " · ")
    }

    private func signalBarRow(
        title: String,
        subtitle: String,
        kcal: Int?,
        maxKcal: Double,
        color: Color,
        bold: Bool = false
    ) -> some View {
        let fraction = kcal.map { max(0.06, min(1.0, Double($0) / maxKcal)) } ?? 0
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: title)
                    .font(.system(size: bold ? 14 : 13, weight: bold ? .heavy : .bold, design: .rounded))
                Text(verbatim: subtitle)
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text(verbatim: kcal.map { "\($0) kcal" } ?? "—")
                    .font(.system(size: bold ? 14.5 : 13, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(kcal != nil ? (bold ? color : .primary) : .secondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.07))
                    if fraction > 0 {
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [color, color.opacity(0.65)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: geo.size.width * fraction)
                    }
                }
            }
            .frame(height: bold ? 9 : 6.5)
        }
    }

    private func metricChip(label: String, value: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Text(verbatim: label)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
            Text(verbatim: value)
                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(color.opacity(0.11), in: Capsule())
    }

    // MARK: - 3D Geometry & Optics Card

    private func geometryAndOpticsCard(_ rec: ScanDebugRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: "3D LIDAR & OPTICS TELEMETRY")
                .font(.system(size: 11, weight: .heavy, design: .rounded))
                .tracking(0.9)
                .foregroundStyle(.secondary)

            VStack(spacing: 0) {
                kvRow("Capture Source", rec.depthStatusNote)
                if let vol = rec.highResVolume {
                    Divider()
                    kvRow("Tabletop Volume (>10 mm)", "\(vol.volAbove10mmCM3) cm³ · Area \(vol.areaCM2) cm² · Peak \(vol.maxHeightMM) mm")
                }
                if let stats = rec.surfaceStats {
                    Divider()
                    let tilt = stats.tiltDegrees.map { String(format: "%.1f°", $0) } ?? "—"
                    let relief = stats.reliefMM.map { "\(Int($0.rounded())) mm" } ?? "—"
                    let med = stats.medianMM.map { "\(Int($0.rounded())) mm" } ?? "—"
                    kvRow("Surface Plane", "Median \(med) · Tilt \(tilt) · Relief \(relief)")
                }
                if let opt = rec.optics {
                    Divider()
                    let f = opt.focalMM.map { String(format: "%.2fmm", $0) } ?? "—"
                    let eq = opt.equivalent35MM.map { "\($0)mm eq" } ?? "—"
                    let ap = opt.aperture.map { String(format: "f/%.1f", $0) } ?? "—"
                    kvRow("Camera Optics", "\(f) (\(eq)) · \(ap)")
                }
                if let w = rec.photoWidth, let h = rec.photoHeight {
                    Divider()
                    let kb = rec.photoJPEGBytes.map { String(format: "%.0f KB", Double($0) / 1024.0) } ?? "—"
                    kvRow("Image Sent", "\(w)×\(h) · \(kb) · \(rec.tileImages.count) zoom tiles")
                }
            }
        }
        .padding(16)
        .macroCard(24)
    }

    // MARK: - Pipeline Tab

    private func pipelineTab(_ rec: ScanDebugRecord) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: "EXECUTION TRACE")
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .tracking(0.9)
                    .foregroundStyle(.secondary)
                kvRow("Endpoint", rec.endpointHost)
                Divider()
                kvRow("Auth Path", rec.authSummary)
                Divider()
                kvRow("Mode & Selection", "\(rec.mode.label) · \(rec.selection)")
                Divider()
                kvRow("Model / Profile", "\(rec.outcome.modelUsed ?? "—") · \(rec.outcome.profile ?? "—")")
                if !rec.outcome.tools.isEmpty {
                    Divider()
                    kvRow("Tools Invoked", rec.outcome.tools.joined(separator: ", "))
                }
                if let cc = rec.outcome.confidenceCheck {
                    Divider()
                    kvRow("Follow-Up Trigger", "Risk \(Int((cc.riskScore * 100).rounded()))% · \"\(cc.question)\"")
                }
                if let desc = rec.descriptionText, !desc.isEmpty {
                    Divider()
                    kvRow("Description", desc)
                }
                if let hint = rec.hintText, !hint.isEmpty {
                    Divider()
                    kvRow("Edit Hint", hint)
                }
                if let bc = rec.barcode {
                    Divider()
                    kvRow("Barcode", bc)
                }
            }
            .padding(16)
            .macroCard(24)

            if let regions = rec.outcome.depthDebug?.measuredRegions, !regions.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(verbatim: "VLM MEASURED 3D REGIONS (\(regions.count))")
                        .font(.system(size: 11, weight: .heavy, design: .rounded))
                        .tracking(0.9)
                        .foregroundStyle(.secondary)
                    ForEach(Array(regions.enumerated()), id: \.offset) { idx, r in
                        let box = r.regionPercent.map(String.init).joined(separator: ",")
                        let span = r.surfaceSpansMM?.map { "\($0)mm" }.joined(separator: " × ") ?? r.error ?? "—"
                        kvRow("Region R\(idx + 1) [\(box)%]", span)
                        if idx < regions.count - 1 { Divider() }
                    }
                }
                .padding(16)
                .macroCard(24)
            }

            if !rec.tileImages.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(verbatim: "HIGH-RES TILES SENT (\(rec.tileImages.count))")
                        .font(.system(size: 11, weight: .heavy, design: .rounded))
                        .tracking(0.9)
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(Array(rec.tileImages.enumerated()), id: \.offset) { idx, img in
                                Image(uiImage: img)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 96, height: 96)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .overlay(alignment: .bottomLeading) {
                                        Text(verbatim: "T\(idx + 1)")
                                            .font(.system(size: 10, weight: .heavy, design: .monospaced))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.black.opacity(0.65), in: Capsule())
                                            .padding(5)
                                    }
                            }
                        }
                    }
                }
                .padding(16)
                .macroCard(24)
            }
        }
    }

    // MARK: - Payload Tab

    private func payloadTab(_ rec: ScanDebugRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(verbatim: "REDACTED /scan WIRE PAYLOAD")
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .tracking(0.9)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    UIPasteboard.general.string = rec.redactedPayloadJSON
                    Haptics.success()
                    copiedPayload = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedPayload = false }
                } label: {
                    Label(copiedPayload ? "Copied" : "Copy JSON", systemImage: copiedPayload ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 12.5, weight: .bold, design: .rounded))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                Text(verbatim: rec.redactedPayloadJSON)
                    .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(14)
            }
            .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.04), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .padding(16)
        .macroCard(24)
    }

    // MARK: - Helpers & Empty State

    private func kvRow(_ key: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(verbatim: key)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(verbatim: value)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .multilineTextAlignment(.trailing)
                .foregroundStyle(.primary)
        }
        .padding(.vertical, 3)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "viewfinder.circle")
                .font(.system(size: 46, weight: .light))
                .foregroundStyle(Color(red: 0.22, green: 0.85, blue: 0.96))
            Text(verbatim: "No Spatial Telemetry Yet")
                .font(.system(size: 18, weight: .bold, design: .rounded))
            Text(verbatim: "Scan a meal with Scan Debug Mode enabled, or tap the photo button above to run MacroNet-2026 & LiDAR topography on any library photo.")
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Interactive Metal 3D Textured Mesh Viewer (Absolute Phone-POV LiDAR + Full-Res Photo)

private struct Debug3DMetalView: UIViewRepresentable {
    let recordID: String
    let photo: UIImage
    let depth: UprightDepthMap
    let fovDegreesXY: (x: Int, y: Int)?
    let yaw: Float
    let pitch: Float
    let showTable: Bool

    final class Coordinator {
        var renderer: Debug3DMeshRenderer?
        var loadedRecordID: String = ""
        var loadedDepthCount: Int = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Debug3DMetalUIView {
        let view = Debug3DMetalUIView()
        let renderer = Debug3DMeshRenderer(layer: view.metalLayer)
        context.coordinator.renderer = renderer
        context.coordinator.loadedRecordID = recordID
        context.coordinator.loadedDepthCount = depth.distancesMM.count
        renderer?.load(photo: photo, depth: depth, fovDegreesXY: fovDegreesXY)
        view.onLayout = { [weak renderer] in
            renderer?.render(yaw: yaw, pitch: pitch, showGrid: showTable)
        }
        return view
    }

    func updateUIView(_ uiView: Debug3DMetalUIView, context: Context) {
        guard let renderer = context.coordinator.renderer else { return }
        if context.coordinator.loadedRecordID != recordID || context.coordinator.loadedDepthCount != depth.distancesMM.count {
            context.coordinator.loadedRecordID = recordID
            context.coordinator.loadedDepthCount = depth.distancesMM.count
            renderer.load(photo: photo, depth: depth, fovDegreesXY: fovDegreesXY)
        }
        uiView.onLayout = { [weak renderer] in
            renderer?.render(yaw: yaw, pitch: pitch, showGrid: showTable)
        }
        renderer.render(yaw: yaw, pitch: pitch, showGrid: showTable)
    }
}

private final class Debug3DMetalUIView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
    var onLayout: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        metalLayer.isOpaque = false
        metalLayer.backgroundColor = UIColor.clear.cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = max(1.0, window?.screen.scale ?? traitCollection.displayScale)
        metalLayer.contentsScale = scale
        let target = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        if metalLayer.drawableSize != target {
            metalLayer.drawableSize = target
        }
        onLayout?()
    }
}

private final class Debug3DMeshRenderer {
    private struct MeshVertex {
        var posZ: SIMD4<Float>     // xyz = local 3D pos around optical pivot (mm), w = absolute depth z (mm)
        var normalElev: SIMD4<Float> // xyz = unit surface normal, w = table-grid mask (0..1)
        var uvGrid: SIMD4<Float>   // xy = upright photo UV (0..1), zw = absolute camera (px, py) in mm
    }

    private struct Uniforms {
        var rotRow0: SIMD4<Float>  // (r0.xyz, camDistMM)
        var rotRow1: SIMD4<Float>  // (r1.xyz, focalPx)
        var rotRow2: SIMD4<Float>  // (r2.xyz, showGrid)
        var viewSize: SIMD4<Float> // (viewW, viewH, pivotZMM, 0)
    }

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private weak var layer: CAMetalLayer?
    private var vertexBuffer: MTLBuffer?
    private var indexBuffer: MTLBuffer?
    private var indexCount = 0
    private var photoTexture: MTLTexture?
    private var depthTex: MTLTexture?
    private var pivotZMM: Float = 480
    private var tanHalfY: Float = 0.72
    private var tanHalfX: Float = 0.54

    init?(layer: CAMetalLayer) {
        guard let dev = MTLCreateSystemDefaultDevice(),
              let q = dev.makeCommandQueue(),
              let lib = try? dev.makeLibrary(source: Self.shaderSource, options: nil),
              let vf = lib.makeFunction(name: "vDebugMesh"),
              let ff = lib.makeFunction(name: "fDebugMesh") else { return nil }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vf
        desc.fragmentFunction = ff
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        desc.colorAttachments[0].isBlendingEnabled = false
        desc.depthAttachmentPixelFormat = .depth32Float
        let dsDesc = MTLDepthStencilDescriptor()
        dsDesc.depthCompareFunction = .lessEqual
        dsDesc.isDepthWriteEnabled = true
        guard let pso = try? dev.makeRenderPipelineState(descriptor: desc),
              let ds = dev.makeDepthStencilState(descriptor: dsDesc) else { return nil }
        self.device = dev
        self.queue = q
        self.pipeline = pso
        self.depthState = ds
        self.layer = layer
        layer.device = dev
        layer.pixelFormat = .bgra8Unorm
        layer.maximumDrawableCount = 3
    }

    func load(photo: UIImage, depth: UprightDepthMap, fovDegreesXY: (x: Int, y: Int)?) {
        guard depth.width > 4, depth.height > 4, photo.size.width > 0, photo.size.height > 0 else {
            indexCount = 0
            return
        }

        // 1. Render full-resolution upright photo into an RGBA8 MTLTexture (respects UIImage.imageOrientation!)
        let maxTexSide: CGFloat = 1024
        let photoAspect = Float(photo.size.width / max(1, photo.size.height))
        let texW: Int
        let texH: Int
        if photo.size.width >= photo.size.height {
            texW = max(64, min(Int(maxTexSide), Int(photo.size.width.rounded())))
            texH = max(64, Int((CGFloat(texW) / max(0.35, photo.size.width / photo.size.height)).rounded()))
        } else {
            texH = max(64, min(Int(maxTexSide), Int(photo.size.height.rounded())))
            texW = max(64, Int((CGFloat(texH) * max(0.35, photo.size.width / photo.size.height)).rounded()))
        }
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        let uprightImg = UIGraphicsImageRenderer(size: CGSize(width: texW, height: texH), format: fmt).image { _ in
            photo.draw(in: CGRect(x: 0, y: 0, width: texW, height: texH))
        }
        if let cg = uprightImg.cgImage {
            var rgba = [UInt8](repeating: 0, count: texW * texH * 4)
            if let ctx = CGContext(
                data: &rgba,
                width: texW,
                height: texH,
                bitsPerComponent: 8,
                bytesPerRow: texW * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ) {
                ctx.interpolationQuality = .high
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: texW, height: texH))
                let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: texW, height: texH, mipmapped: false)
                td.usage = [.shaderRead]
                td.storageMode = .shared
                if let tex = device.makeTexture(descriptor: td) {
                    tex.replace(
                        region: MTLRegionMake2D(0, 0, texW, texH),
                        mipmapLevel: 0,
                        withBytes: rgba,
                        bytesPerRow: texW * 4
                    )
                    photoTexture = tex
                }
            }
        }

        // 2. Calibrated camera FOV (exact lens optics when available, else aspect-matched iPhone 1× wide)
        if let fov = fovDegreesXY, fov.x >= 25, fov.x <= 110, fov.y >= 25, fov.y <= 110 {
            tanHalfX = tan(Float(fov.x) * .pi / 360.0)
            tanHalfY = tan(Float(fov.y) * .pi / 360.0)
        } else {
            tanHalfY = 0.72
            tanHalfX = tanHalfY * max(0.45, photoAspect)
        }

        // 3. Build dense continuous 3D mesh grid (up to 160×214 vertices) with edge-preserving bilinear LiDAR sampling
        let dw = depth.width, dh = depth.height
        let meshW = max(96, min(160, max(dw, 140)))
        let meshH = max(96, min(214, Int((Float(meshW) / max(0.45, photoAspect)).rounded())))
        let minZ: Float = 120.0
        let maxZ: Float = 2600.0

        // Sample edge-preserving depth at every mesh vertex
        var zGrid = [Float](repeating: 0, count: meshW * meshH)
        var validGrid = [Bool](repeating: false, count: meshW * meshH)

        for y in 0..<meshH {
            let v = (Float(y) + 0.5) / Float(meshH)
            let fy = v * Float(dh) - 0.5
            let y0 = max(0, min(dh - 1, Int(floor(fy))))
            let y1 = min(dh - 1, y0 + 1)
            let wy = max(0, min(1, fy - Float(y0)))
            for x in 0..<meshW {
                let u = (Float(x) + 0.5) / Float(meshW)
                let fx = u * Float(dw) - 0.5
                let x0 = max(0, min(dw - 1, Int(floor(fx))))
                let x1 = min(dw - 1, x0 + 1)
                let wx = max(0, min(1, fx - Float(x0)))

                let z00 = depth.distancesMM[y0 * dw + x0]
                let z10 = depth.distancesMM[y0 * dw + x1]
                let z01 = depth.distancesMM[y1 * dw + x0]
                let z11 = depth.distancesMM[y1 * dw + x1]
                let v00 = z00.isFinite && z00 >= minZ && z00 <= maxZ
                let v10 = z10.isFinite && z10 >= minZ && z10 <= maxZ
                let v01 = z01.isFinite && z01 >= minZ && z01 <= maxZ
                let v11 = z11.isFinite && z11 >= minZ && z11 <= maxZ

                var zLo: Float = 1e9, zHi: Float = 0
                var wSum: Float = 0, zSum: Float = 0
                let w00 = (1 - wx) * (1 - wy), w10 = wx * (1 - wy), w01 = (1 - wx) * wy, w11 = wx * wy
                if v00 { zLo = min(zLo, z00); zHi = max(zHi, z00); wSum += w00; zSum += w00 * z00 }
                if v10 { zLo = min(zLo, z10); zHi = max(zHi, z10); wSum += w10; zSum += w10 * z10 }
                if v01 { zLo = min(zLo, z01); zHi = max(zHi, z01); wSum += w01; zSum += w01 * z01 }
                if v11 { zLo = min(zLo, z11); zHi = max(zHi, z11); wSum += w11; zSum += w11 * z11 }
                guard wSum > 1e-4 else { continue }

                let idx = y * meshW + x
                if (zHi - zLo) <= max(52.0, zLo * 0.11) {
                    // Continuous surface -> silky bilinear depth interpolation
                    zGrid[idx] = zSum / wSum
                    validGrid[idx] = true
                } else {
                    // Sharp depth cliff (bottle/hand/food silhouette) -> snap cleanly to nearest valid texel
                    let nx = wx < 0.5 ? x0 : x1
                    let ny = wy < 0.5 ? y0 : y1
                    let zn = depth.distancesMM[ny * dw + nx]
                    if zn.isFinite && zn >= minZ && zn <= maxZ {
                        zGrid[idx] = zn
                        validGrid[idx] = true
                    } else {
                        zGrid[idx] = zLo
                        validGrid[idx] = true
                    }
                }
            }
        }

        // 1-pass edge-preserving bilateral smooth (eliminates 60×80 stair-stepping while preserving crisp 3D silhouettes)
        var zSmooth = zGrid
        let sigmaZ: Float = 24.0
        let inv2Sig2: Float = 1.0 / (2.0 * sigmaZ * sigmaZ)
        for y in 1..<(meshH - 1) {
            for x in 1..<(meshW - 1) {
                let idx = y * meshW + x
                guard validGrid[idx] else { continue }
                let zc = zGrid[idx]
                var acc: Float = zc * 2.0
                var wAcc: Float = 2.0
                let neighbors = [idx - 1, idx + 1, idx - meshW, idx + meshW]
                for ni in neighbors where validGrid[ni] {
                    let dz = zGrid[ni] - zc
                    if abs(dz) <= 45.0 {
                        let w = exp(-(dz * dz) * inv2Sig2)
                        acc += zGrid[ni] * w
                        wAcc += w
                    }
                }
                zSmooth[idx] = acc / wAcc
            }
        }

        // 4. Unproject into 100% ABSOLUTE camera coordinates (+X right, +Y up, +Z toward phone),
        //    pivoting strictly around the absolute optical center `(0, 0, -pivotZMM)`.
        pivotZMM = max(240.0, min(900.0, depth.medianMM))
        var pos3 = [SIMD3<Float>](repeating: .zero, count: meshW * meshH)
        var camXY = [SIMD2<Float>](repeating: .zero, count: meshW * meshH)
        for y in 0..<meshH {
            let v = (Float(y) + 0.5) / Float(meshH)
            for x in 0..<meshW {
                let idx = y * meshW + x
                guard validGrid[idx] else { continue }
                let u = (Float(x) + 0.5) / Float(meshW)
                let z = zSmooth[idx]
                let px = (2.0 * u - 1.0) * tanHalfX * z
                let py = -(2.0 * v - 1.0) * tanHalfY * z
                camXY[idx] = SIMD2<Float>(px, py)
                pos3[idx] = SIMD3<Float>(px, py, -z + pivotZMM)
            }
        }

        // Compute per-vertex smooth 3D normals for natural 3D depth shading (and optional metric grid hint)
        var vertices = [MeshVertex]()
        vertices.reserveCapacity(meshW * meshH)
        for y in 0..<meshH {
            let v = (Float(y) + 0.5) / Float(meshH)
            for x in 0..<meshW {
                let idx = y * meshW + x
                let u = (Float(x) + 0.5) / Float(meshW)
                guard validGrid[idx] else {
                    vertices.append(MeshVertex(posZ: .zero, normalElev: SIMD4<Float>(0, 0, 1, 0), uvGrid: SIMD4<Float>(u, v, 0, 0)))
                    continue
                }
                let p = pos3[idx]
                let z = zSmooth[idx]
                let il = x > 0 && validGrid[idx - 1] && abs(zSmooth[idx - 1] - z) < 48 ? idx - 1 : idx
                let ir = x + 1 < meshW && validGrid[idx + 1] && abs(zSmooth[idx + 1] - z) < 48 ? idx + 1 : idx
                let iu = y > 0 && validGrid[idx - meshW] && abs(zSmooth[idx - meshW] - z) < 48 ? idx - meshW : idx
                let id = y + 1 < meshH && validGrid[idx + meshW] && abs(zSmooth[idx + meshW] - z) < 48 ? idx + meshW : idx
                let dX = pos3[ir] - pos3[il]
                let dY = pos3[iu] - pos3[id]
                var n = simd_cross(dX, dY)
                let nLen = simd_length(n)
                n = nLen > 1e-4 ? (n / nLen) : SIMD3<Float>(0, 0, 1)
                if n.z < 0 { n = -n }
                // Highlight horizontal/tilted flat support surfaces smoothly when 5 cm grid toggle is ON
                let gridMask: Float = (z >= 180 && z <= 1350) ? 1.0 : 0.0
                let xy = camXY[idx]
                vertices.append(MeshVertex(
                    posZ: SIMD4<Float>(p.x, p.y, p.z, z),
                    normalElev: SIMD4<Float>(n.x, n.y, n.z, gridMask),
                    uvGrid: SIMD4<Float>(u, v, xy.x, xy.y)
                ))
            }
        }

        // 5. Emit crisp triangles for continuous quads; cleanly split depth cliffs so foreground separates in 3D!
        var indices = [UInt32]()
        indices.reserveCapacity((meshW - 1) * (meshH - 1) * 6)
        for y in 0..<(meshH - 1) {
            for x in 0..<(meshW - 1) {
                let i00 = y * meshW + x
                let i10 = i00 + 1
                let i01 = i00 + meshW
                let i11 = i01 + 1
                guard validGrid[i00], validGrid[i10], validGrid[i01], validGrid[i11] else { continue }
                let z00 = zSmooth[i00], z10 = zSmooth[i10], z01 = zSmooth[i01], z11 = zSmooth[i11]
                let zLo = min(min(z00, z10), min(z01, z11))
                let zHi = max(max(z00, z10), max(z01, z11))
                // Skip stretched rubber-sheet triangles across foreground/background depth jumps
                if (zHi - zLo) > max(55.0, zLo * 0.13) { continue }
                let u00 = UInt32(i00), u10 = UInt32(i10), u01 = UInt32(i01), u11 = UInt32(i11)
                indices.append(u00); indices.append(u01); indices.append(u10)
                indices.append(u10); indices.append(u01); indices.append(u11)
            }
        }

        guard !indices.isEmpty else { indexCount = 0; return }
        indexCount = indices.count
        vertexBuffer = device.makeBuffer(bytes: vertices, length: vertices.count * MemoryLayout<MeshVertex>.stride, options: .storageModeShared)
        indexBuffer = device.makeBuffer(bytes: indices, length: indices.count * MemoryLayout<UInt32>.stride, options: .storageModeShared)
    }

    func render(yaw: Float, pitch: Float, showGrid: Bool) {
        guard let layer, indexCount > 0, let vBuf = vertexBuffer, let iBuf = indexBuffer, let pTex = photoTexture else { return }
        let w = Int(layer.drawableSize.width.rounded())
        let h = Int(layer.drawableSize.height.rounded())
        guard w >= 16, h >= 16 else { return }
        if depthTex == nil || depthTex?.width != w || depthTex?.height != h {
            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: w, height: h, mipmapped: false)
            td.storageMode = .private
            td.usage = [.renderTarget]
            depthTex = device.makeTexture(descriptor: td)
        }
        guard let dTex = depthTex, let drawable = layer.nextDrawable(), let cmd = queue.makeCommandBuffer() else { return }

        // Orbit around exact captured Phone POV (yaw=0, pitch=0 = 1:1 exact lens POV; grab-to-orbit)
        let cy = cos(yaw), sy = sin(yaw)
        let cp = cos(pitch), sp = sin(pitch)
        let r0 = SIMD3<Float>(cy, 0, sy)
        let r1 = SIMD3<Float>(sp * sy, cp, -sp * cy)
        let r2 = SIMD3<Float>(-cp * sy, sp, cp * cy)

        let fW = Float(w), fH = Float(h)
        // Exact camera projection focal length matching the captured lens FOV at Phone POV
        let focalPx = min((fH * 0.5) / max(0.25, tanHalfY), (fW * 0.5) / max(0.25, tanHalfX))
        var u = Uniforms(
            rotRow0: SIMD4<Float>(r0.x, r0.y, r0.z, pivotZMM),
            rotRow1: SIMD4<Float>(r1.x, r1.y, r1.z, focalPx),
            rotRow2: SIMD4<Float>(r2.x, r2.y, r2.z, showGrid ? 1.0 : 0.0),
            viewSize: SIMD4<Float>(fW, fH, pivotZMM, 0)
        )

        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = drawable.texture
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].storeAction = .store
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        rp.depthAttachment.texture = dTex
        rp.depthAttachment.loadAction = .clear
        rp.depthAttachment.storeAction = .dontCare
        rp.depthAttachment.clearDepth = 1.0

        if let enc = cmd.makeRenderCommandEncoder(descriptor: rp) {
            enc.setRenderPipelineState(pipeline)
            enc.setDepthStencilState(depthState)
            enc.setVertexBuffer(vBuf, offset: 0, index: 0)
            enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.setFragmentTexture(pTex, index: 0)
            enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            enc.drawIndexedPrimitives(
                type: .triangle,
                indexCount: indexCount,
                indexType: .uint32,
                indexBuffer: iBuf,
                indexBufferOffset: 0
            )
            enc.endEncoding()
        }
        cmd.present(drawable)
        cmd.commit()
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct MeshVertex {
        float4 posZ;
        float4 normalElev;
        float4 uvGrid;
    };

    struct Uniforms {
        float4 rotRow0;
        float4 rotRow1;
        float4 rotRow2;
        float4 viewSize;
    };

    struct VSOut {
        float4 pos [[position]];
        float2 uv;
        float3 normal;
        float3 metricPos;
        float gridMask;
    };

    vertex VSOut vDebugMesh(
        uint vid [[vertex_id]],
        const device MeshVertex* verts [[buffer(0)]],
        constant Uniforms& u [[buffer(1)]]
    ) {
        VSOut o;
        MeshVertex v = verts[vid];
        float3 p = v.posZ.xyz;
        float vx = dot(p, u.rotRow0.xyz);
        float vy = dot(p, u.rotRow1.xyz);
        float vz = u.rotRow0.w - dot(p, u.rotRow2.xyz);

        // Perspective clip coordinates (w = vz so hardware interpolates UV & depth perspective-correctly!)
        float halfW = max(1.0f, u.viewSize.x * 0.5f);
        float halfH = max(1.0f, u.viewSize.y * 0.5f);
        float f = u.rotRow1.w;
        float zNear = 50.0f;
        float zFar = 3200.0f;
        float clipX = (vx * f) / halfW;
        float clipY = (vy * f) / halfH;
        float clipZ = (vz - zNear) * (zFar / (zFar - zNear));

        o.pos = float4(clipX, clipY, clipZ, vz);
        o.uv = v.uvGrid.xy;
        o.normal = normalize(float3(
            dot(v.normalElev.xyz, u.rotRow0.xyz),
            dot(v.normalElev.xyz, u.rotRow1.xyz),
            dot(v.normalElev.xyz, u.rotRow2.xyz)
        ));
        o.metricPos = float3(v.uvGrid.z, v.uvGrid.w, v.posZ.w);
        o.gridMask = v.normalElev.w;
        return o;
    }

    fragment half4 fDebugMesh(
        VSOut in [[stage_in]],
        texture2d<half, access::sample> photoTex [[texture(0)]],
        constant Uniforms& u [[buffer(0)]]
    ) {
        constexpr sampler s(address::clamp_to_edge, filter::linear);
        float3 rgb = float3(photoTex.sample(s, in.uv).rgb);

        // Subtle studio 3D relief shading so geometry & depth curvature pop when orbiting
        float3 n = normalize(in.normal);
        float3 keyDir = normalize(float3(0.24f, 0.36f, 0.90f));
        float ndl = clamp(abs(dot(n, keyDir)), 0.0f, 1.0f);
        float shade = 0.90f + 0.14f * ndl;
        rgb = clamp(rgb * shade, 0.0f, 1.0f);

        // Optional anti-aliased 5 cm metric reference grid lines (toggled by Show 5 cm Metric Grid)
        if (u.rotRow2.w > 0.5f && in.gridMask > 0.5f) {
            float2 g = in.metricPos.xy / 50.0f;
            float2 fw = max(fwidth(g), float2(0.002f));
            float2 dist = abs(fract(g - 0.5f) - 0.5f) / fw;
            float line = 1.0f - clamp(min(dist.x, dist.y), 0.0f, 1.0f);
            float zFade = smoothstep(1400.0f, 750.0f, in.metricPos.z);
            rgb = mix(rgb, float3(0.55f, 0.93f, 1.0f), line * 0.28f * zFade);
        }

        return half4(half3(rgb), 1.0h);
    }
    """
}
