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

        let sal12: [Float]? = if let existing = rec.saliency12 {
            existing
        } else {
            await PortionNeuralEstimator.shared.liveSaliencyMap(from: photo)
        }

        let (salImg, topoImg): (UIImage?, UIImage?) = await Task.detached(priority: .userInitiated) {
            let sImg = sal12.flatMap { RealityPerceptionFrame.renderSaliencyOverlay(saliency12: $0) }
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

                Toggle("Show Tabletop Surface in 3D", isOn: $show3DTable)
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
            if let np = rec.neuralPrior {
                return "MacroNet-2026 12×12 energy field · \(Int(np.calories.rounded())) kcal · \(Int(np.grams.rounded())) g"
            }
            return "MacroNet-2026 12×12 spatial calorie-density map"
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
        if let sal = rec.saliency12, sal.count == 144 {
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

// MARK: - Interactive Metal 3D Recreation Viewer (Food + Tabletop from Phone POV)

private struct Debug3DMetalView: UIViewRepresentable {
    let recordID: String
    let photo: UIImage
    let depth: UprightDepthMap
    let yaw: Float
    let pitch: Float
    let showTable: Bool

    final class Coordinator {
        var renderer: Debug3DSplatRenderer?
        var loadedRecordID: String = ""
        var loadedShowTable: Bool = true
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Debug3DMetalUIView {
        let view = Debug3DMetalUIView()
        let renderer = Debug3DSplatRenderer(layer: view.metalLayer)
        context.coordinator.renderer = renderer
        context.coordinator.loadedRecordID = recordID
        context.coordinator.loadedShowTable = showTable
        renderer?.load(photo: photo, depth: depth, showTable: showTable)
        view.onLayout = { [weak renderer] in
            renderer?.render(yaw: yaw, pitch: pitch)
        }
        return view
    }

    func updateUIView(_ uiView: Debug3DMetalUIView, context: Context) {
        guard let renderer = context.coordinator.renderer else { return }
        if context.coordinator.loadedRecordID != recordID || context.coordinator.loadedShowTable != showTable {
            context.coordinator.loadedRecordID = recordID
            context.coordinator.loadedShowTable = showTable
            renderer.load(photo: photo, depth: depth, showTable: showTable)
        }
        uiView.onLayout = { [weak renderer] in
            renderer?.render(yaw: yaw, pitch: pitch)
        }
        renderer.render(yaw: yaw, pitch: pitch)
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

private final class Debug3DSplatRenderer {
    private struct Splat {
        var posRadius: SIMD4<Float>
        var colorElev: SIMD4<Float>
    }

    private struct Uniforms {
        var rotRow0: SIMD4<Float> // (r0, camDistMM)
        var rotRow1: SIMD4<Float> // (r1, focalPx)
        var rotRow2: SIMD4<Float> // (r2, 0)
        var viewSize: SIMD4<Float>
    }

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private weak var layer: CAMetalLayer?
    private var splatBuffer: MTLBuffer?
    private var splatCount = 0
    private var extentMM: Float = 160
    private var depthTex: MTLTexture?

    init?(layer: CAMetalLayer) {
        guard let dev = MTLCreateSystemDefaultDevice(),
              let q = dev.makeCommandQueue(),
              let lib = try? dev.makeLibrary(source: Self.shaderSource, options: nil),
              let vf = lib.makeFunction(name: "vDebugSplat"),
              let ff = lib.makeFunction(name: "fDebugSplat") else { return nil }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vf
        desc.fragmentFunction = ff
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        desc.colorAttachments[0].isBlendingEnabled = true
        desc.colorAttachments[0].sourceRGBBlendFactor = .one
        desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        desc.colorAttachments[0].sourceAlphaBlendFactor = .one
        desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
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

    func load(photo: UIImage, depth: UprightDepthMap, showTable: Bool) {
        guard let cg = photo.cgImage, depth.width > 4, depth.height > 4 else {
            splatCount = 0
            return
        }
        let gridN = 96
        let aspect = Float(cg.width) / Float(max(1, cg.height))
        let outW = gridN
        let outH = max(48, min(128, Int((Float(gridN) / max(0.45, aspect)).rounded())))
        var rgba = [UInt8](repeating: 0, count: outW * outH * 4)
        guard let ctx = CGContext(
            data: &rgba,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: outW * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { return }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: outW, height: outH))

        let dw = depth.width, dh = depth.height
        let tanY: Float = 0.72
        let tanX: Float = tanY * max(0.45, aspect)

        // Fit tabletop plane on outer border so we can cleanly separate food & tabletop with 5 cm gridlines
        var borderPts: [(u: Double, v: Double, z: Double)] = []
        for y in 0..<outH where y < outH / 6 || y >= outH - outH / 6 {
            let v = (Double(y) + 0.5) / Double(outH)
            let dy = min(dh - 1, Int(v * Double(dh)))
            for x in stride(from: 0, to: outW, by: 2) {
                let u = (Double(x) + 0.5) / Double(outW)
                let dx = min(dw - 1, Int(u * Double(dw)))
                let z = depth.distancesMM[dy * dw + dx]
                if z.isFinite && z >= 150 && z <= 1200 { borderPts.append((u, v, Double(z))) }
            }
        }
        var pa = 0.0, pb = 0.0, pc = Double(depth.medianMM)
        if borderPts.count >= 12 {
            var sXX = 0.0, sXY = 0.0, sX = 0.0, sYY = 0.0, sY = 0.0, sN = 0.0
            var sXZ = 0.0, sYZ = 0.0, sZ = 0.0
            for p in borderPts {
                sXX += p.u * p.u; sXY += p.u * p.v; sX += p.u
                sYY += p.v * p.v; sY += p.v; sN += 1.0
                sXZ += p.u * p.z; sYZ += p.v * p.z; sZ += p.z
            }
            let det = sXX * (sYY * sN - sY * sY) - sXY * (sXY * sN - sY * sX) + sX * (sXY * sY - sYY * sX)
            if abs(det) > 1e-6 {
                pa = (sXZ * (sYY * sN - sY * sY) - sXY * (sYZ * sN - sY * sZ) + sX * (sYZ * sY - sYY * sZ)) / det
                pb = (sXX * (sYZ * sN - sY * sZ) - sXZ * (sXY * sN - sY * sX) + sX * (sXY * sZ - sYZ * sX)) / det
                pc = (sXX * (sYY * sZ - sYZ * sY) - sXY * (sXY * sZ - sYZ * sX) + sXZ * (sXY * sY - sYY * sX)) / det
            }
        }

        // First pass: collect 3D points in camera POV coordinates (+X right, +Y up, +Z toward camera)
        struct RawPt {
            var p: SIMD3<Float>
            var rgb: SIMD3<Float>
            var elev: Float
            var rad: Float
            var isTable: Bool
        }
        var pts: [RawPt] = []
        pts.reserveCapacity(outW * outH)
        var centerSum = SIMD3<Float>.zero
        var centerCount: Float = 0
        let maxZ = min(Float(1200.0), depth.p05MM + 420.0)

        for y in 0..<outH {
            let v = (Float(y) + 0.5) / Float(outH)
            let dy = min(dh - 1, Int(v * Float(dh)))
            for x in 0..<outW {
                let u = (Float(x) + 0.5) / Float(outW)
                let dx = min(dw - 1, Int(u * Float(dw)))
                let z = depth.distancesMM[dy * dw + dx]
                guard z.isFinite, z >= 130, z <= maxZ else { continue }
                let planeZ = Float(pa * Double(u) + pb * Double(v) + pc)
                let elev = planeZ - z
                let isFood = elev >= 6.0 && elev <= 420.0
                let isTable = !isFood && abs(elev) <= 22.0
                guard isFood || (showTable && isTable) else { continue }

                // Phone POV 3D coordinates: +X right, +Y up, +Z toward phone (front)
                let px = (2.0 * u - 1.0) * tanX * z
                let py = -(2.0 * v - 1.0) * tanY * z
                let pz = -z
                let off = (y * outW + x) * 4
                var rgb = SIMD3<Float>(Float(rgba[off]) / 255.0, Float(rgba[off + 1]) / 255.0, Float(rgba[off + 2]) / 255.0)
                if isTable {
                    let gx = abs((px / 50.0 + 0.5).truncatingRemainder(dividingBy: 1.0))
                    let gy = abs((py / 50.0 + 0.5).truncatingRemainder(dividingBy: 1.0))
                    let dG = min(min(gx, 1.0 - gx), min(gy, 1.0 - gy))
                    if dG < 0.045 {
                        rgb = rgb * 0.72 + SIMD3<Float>(0.82, 0.96, 1.0) * 0.28
                    }
                }
                let stepMM = (2.0 * z * max(tanX / Float(outW), tanY / Float(outH))) * 1.25
                let p = SIMD3<Float>(px, py, pz)
                pts.append(RawPt(p: p, rgb: rgb, elev: max(0, elev), rad: max(1.8, min(8.5, stepMM)), isTable: isTable))
                if isFood || (u >= 0.25 && u <= 0.75 && v >= 0.25 && v <= 0.75) {
                    let w: Float = isFood ? 3.0 : 0.4
                    centerSum += p * w
                    centerCount += w
                }
            }
        }
        guard !pts.isEmpty else { splatCount = 0; return }
        let center = centerCount > 0 ? (centerSum / centerCount) : pts[pts.count / 2].p

        var minP = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var maxP = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        var outSplats: [Splat] = []
        outSplats.reserveCapacity(pts.count)
        for pt in pts {
            let local = pt.p - center
            let dist = simd_length(local)
            if pt.isTable && dist > 280.0 { continue }
            minP = simd_min(minP, local)
            maxP = simd_max(maxP, local)
            let edgeMul: Float = pt.isTable ? max(0.25, min(1.0, (280.0 - dist) / 55.0)) : 1.0
            outSplats.append(Splat(
                posRadius: SIMD4<Float>(local.x, local.y, local.z, pt.rad * edgeMul),
                colorElev: SIMD4<Float>(pt.rgb.x, pt.rgb.y, pt.rgb.z, pt.isTable ? 0 : pt.elev)
            ))
        }
        let span = maxP - minP
        extentMM = max(75.0, min(280.0, max(span.x, max(span.y, span.z)) * 0.56))
        splatCount = outSplats.count
        splatBuffer = device.makeBuffer(bytes: outSplats, length: outSplats.count * MemoryLayout<Splat>.stride, options: .storageModeShared)
    }

    func render(yaw: Float, pitch: Float) {
        guard let layer, splatCount > 0, let buf = splatBuffer else { return }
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

        // Orbit around Phone POV (yaw=0, pitch=0 = exact captured phone lens POV!)
        let cy = cos(yaw), sy = sin(yaw)
        let cp = cos(pitch), sp = sin(pitch)
        let r0 = SIMD3<Float>(cy, 0, -sy)
        let r1 = SIMD3<Float>(sp * sy, cp, sp * cy)
        let r2 = SIMD3<Float>(cp * sy, -sp, cp * cy)

        let fW = Float(w), fH = Float(h)
        let camDist = extentMM * 2.55
        var u = Uniforms(
            rotRow0: SIMD4<Float>(r0.x, r0.y, r0.z, camDist),
            rotRow1: SIMD4<Float>(r1.x, r1.y, r1.z, min(fW, fH) * 1.15),
            rotRow2: SIMD4<Float>(r2.x, r2.y, r2.z, 0),
            viewSize: SIMD4<Float>(fW, fH, 0, 0)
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
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: splatCount)
            enc.endEncoding()
        }
        cmd.present(drawable)
        cmd.commit()
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Splat {
        float4 posRadius;
        float4 colorElev;
    };

    struct Uniforms {
        float4 rotRow0;
        float4 rotRow1;
        float4 rotRow2;
        float4 viewSize;
    };

    struct VSOut {
        float4 pos [[position]];
        float2 quadUV;
        float3 color;
    };

    vertex VSOut vDebugSplat(
        uint vid [[vertex_id]],
        uint iid [[instance_id]],
        const device Splat* splats [[buffer(0)]],
        constant Uniforms& u [[buffer(1)]]
    ) {
        VSOut o;
        o.quadUV = float2(0.0f);
        o.color = float3(0.0f);
        float4 pr = splats[iid].posRadius;
        float4 ce = splats[iid].colorElev;
        float3 p = pr.xyz;
        float vx = dot(p, u.rotRow0.xyz);
        float vy = dot(p, u.rotRow1.xyz);
        float vz = u.rotRow0.w - dot(p, u.rotRow2.xyz);
        if (vz < 40.0f || vz > 1600.0f) {
            o.pos = float4(0.0f, 0.0f, 2.0f, 1.0f);
            return o;
        }
        const float2 corners[6] = {
            float2(-1.0f, -1.0f), float2( 1.0f, -1.0f), float2( 1.0f,  1.0f),
            float2(-1.0f, -1.0f), float2( 1.0f,  1.0f), float2(-1.0f,  1.0f)
        };
        float2 c = corners[vid];
        float rPx = clamp((pr.w * u.rotRow1.w) / vz, 2.0f, 11.0f);
        float ndcX = (vx * u.rotRow1.w / vz + c.x * rPx) / max(1.0f, u.viewSize.x * 0.5f);
        float ndcY = (vy * u.rotRow1.w / vz + c.y * rPx) / max(1.0f, u.viewSize.y * 0.5f);
        float depth = clamp((vz - 40.0f) / 1560.0f, 0.0f, 0.999f);
        float lift = 0.90f + 0.14f * clamp(ce.w / 100.0f, 0.0f, 1.0f);
        o.pos = float4(ndcX, ndcY, depth, 1.0f);
        o.quadUV = c;
        o.color = clamp(ce.rgb * lift, 0.0f, 1.0f);
        return o;
    }

    fragment half4 fDebugSplat(VSOut in [[stage_in]]) {
        float r2 = dot(in.quadUV, in.quadUV);
        if (r2 > 1.0f) { discard_fragment(); }
        float g = exp(-2.15f * r2);
        float a = clamp(smoothstep(0.10f, 0.40f, g), 0.0f, 1.0f);
        if (a < 0.04f) { discard_fragment(); }
        return half4(half3(in.color * a), half(a));
    }
    """
}
