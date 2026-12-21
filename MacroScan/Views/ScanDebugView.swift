import PhotosUI
import SwiftUI
import UIKit

/// Visual, TestFlight-only inspector showing LiDAR, Apple Vision (Depth Anything V2 Core ML),
/// and Apple Depth Pro 2 depth maps side-by-side, camera geometry, and every input going into a scan.
struct ScanDebugSheet: View {
    let initialRecordID: String

    @EnvironmentObject private var journal: JournalStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum DebugTab: String, CaseIterable, Identifiable {
        case depth = "Depth"
        case inputs = "Inputs"
        case payload = "Payload"
        var id: String { rawValue }
    }

    private enum ComparisonLayout: String, CaseIterable, Identifiable {
        case overlay = "Overlay"
        case split = "Split A|B"
        case compareAll = "Compare All"
        var id: String { rawValue }
    }

    private enum DepthLayerOption: String, CaseIterable, Identifiable {
        case photo = "Photo"
        case lidar = "LiDAR"
        case vision = "Vision"
        case depthPro2 = "Depth Pro 2"
        case meter = "80×60"
        case grid = "Server Grid"
        var id: String { rawValue }

        var shortLabel: String {
            switch self {
            case .photo: return "Photo"
            case .lidar: return "LiDAR"
            case .vision: return "Vision"
            case .depthPro2: return "Depth Pro 2"
            case .meter: return "80×60"
            case .grid: return "Grid"
            }
        }
    }

    @State private var activeRecordID: String
    @State private var selectedTab: DebugTab = .depth
    @State private var layoutMode: ComparisonLayout = .overlay
    @State private var overlayLayer: DepthLayerOption = .lidar
    @State private var splitLeftLayer: DepthLayerOption = .lidar
    @State private var splitRightLayer: DepthLayerOption = .depthPro2
    @State private var userCustomizedSplit: Bool = false
    @State private var useSharedMetricScale: Bool = true
    @State private var overlayOpacity: Double = 0.62
    @State private var splitPosition: CGFloat = 0.50
    @State private var showGridLines: Bool = true
    @State private var showCellValues: Bool = true
    @State private var showMeasuredBoxes: Bool = true
    @State private var probePoint: CGPoint? = nil
    @State private var copiedPayload = false

    // On-device inference progress & local photo picker
    @State private var runningVisionID: String? = nil
    @State private var runningDepthPro2ID: String? = nil
    @State private var pickedPhotoItem: PhotosPickerItem? = nil
    @State private var isLoadingPickedPhoto = false
    @State private var pickPhotoError: String? = nil
    @State private var isExportingZip = false
    @State private var exportedZipURL: URL? = nil

    init(recordID: String) {
        self.initialRecordID = recordID
        _activeRecordID = State(initialValue: recordID)
    }

    private var motion: AppMotion { AppMotion(reduceMotion) }

    private var record: ScanDebugRecord? {
        if !activeRecordID.isEmpty, let exact = journal.debugRecord(for: activeRecordID) {
            return exact
        }
        return journal.latestDebugRecord
    }

    private func availableOverlayLayers(for record: ScanDebugRecord) -> [DepthLayerOption] {
        var layers: [DepthLayerOption] = []
        if record.hiResHeatmapImage != nil || record.depthHeatmapImage != nil {
            layers.append(.lidar)
        }
        if record.photoImage != nil {
            layers.append(.vision)
            layers.append(.depthPro2)
        }
        if record.hiResHeatmapImage != nil && record.depthHeatmapImage != nil {
            layers.append(.meter)
        }
        if record.serverGrid != nil {
            layers.append(.grid)
        }
        return layers
    }

    private func availableSplitLayers(for record: ScanDebugRecord) -> [DepthLayerOption] {
        var layers: [DepthLayerOption] = []
        if record.photoImage != nil { layers.append(.photo) }
        if record.hiResHeatmapImage != nil || record.depthHeatmapImage != nil { layers.append(.lidar) }
        if record.visionDepth != nil { layers.append(.vision) }
        if record.depthPro2Depth != nil { layers.append(.depthPro2) }
        if record.serverGrid != nil { layers.append(.grid) }
        return layers
    }

    var body: some View {
        NavigationStack {
            Group {
                if let record {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 16) {
                            statusBanner(record)

                            if let pickPhotoError {
                                HStack(spacing: 8) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(MacroPalette.fat)
                                    Text(verbatim: pickPhotoError)
                                        .font(.system(size: 12.5, weight: .medium, design: .rounded))
                                        .foregroundStyle(.primary)
                                    Spacer()
                                }
                                .padding(12)
                                .macroCard(16)
                            }

                            Picker("Debug Section", selection: $selectedTab) {
                                ForEach(DebugTab.allCases) { tab in
                                    Text(verbatim: tab.rawValue).tag(tab)
                                }
                            }
                            .pickerStyle(.segmented)
                            .accessibilityIdentifier("debug.tabs")
                            .onChange(of: selectedTab) { _ in Haptics.tick() }

                            switch selectedTab {
                            case .depth:
                                depthTab(record)
                            case .inputs:
                                inputsTab(record)
                            case .payload:
                                payloadTab(record)
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.top, 8)
                        .padding(.bottom, 28)
                    }
                    .onAppear {
                        configureInitialSelection(for: record)
                    }
                    .onChange(of: activeRecordID) { _ in
                        probePoint = nil
                        userCustomizedSplit = false
                        if let rec = self.record {
                            configureInitialSelection(for: rec)
                        }
                    }
                    .onChange(of: record.visionDepth != nil) { _ in
                        syncSplitDefaultsIfNeeded(for: record)
                    }
                    .onChange(of: record.depthPro2Depth != nil) { _ in
                        syncSplitDefaultsIfNeeded(for: record)
                    }
                    .task(id: record.id) {
                        await runDepthModelsIfNeeded(for: record, force: false)
                    }
                } else {
                    emptyState
                }
            }
            .background(MacroCanvasBackground())
            .navigationTitle("Scan Inspector")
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
                                    Text(verbatim: "\(journal.debugOrder.count)")
                                        .monospacedDigit()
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
                        .accessibilityLabel("Compare depth on library photo")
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
                Task { await importPhotoForDepthComparison(item) }
            }
            .sheet(isPresented: Binding(
                get: { exportedZipURL != nil },
                set: { if !$0 { exportedZipURL = nil } }
            )) {
                if let url = exportedZipURL {
                    DebugShareSheet(items: [url])
                        .ignoresSafeArea()
                }
            }
        }
        .accessibilityIdentifier("debug.sheet")
    }

    private func exportActiveRecord(_ rec: ScanDebugRecord) {
        guard !isExportingZip else { return }
        isExportingZip = true
        pickPhotoError = nil
        let meal = journal.entries.first { $0.scanId == rec.id }
        Task {
            let result: Result<URL, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    return .success(try DebugScanExporter.buildExportZip(
                        scanId: rec.id,
                        meal: meal,
                        debugRecord: rec
                    ))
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
                pickPhotoError = "Export failed: \(err.localizedDescription)"
            }
        }
    }

    private func configureInitialSelection(for record: ScanDebugRecord) {
        if record.photoImage == nil && !record.hasAnyDepthVisual {
            selectedTab = .inputs
            return
        }
        let layers = availableOverlayLayers(for: record)
        if !layers.contains(overlayLayer) {
            overlayLayer = layers.first ?? .depthPro2
        }
        syncSplitDefaultsIfNeeded(for: record)
    }

    private func syncSplitDefaultsIfNeeded(for record: ScanDebugRecord) {
        let splitLayers = availableSplitLayers(for: record)
        guard !splitLayers.isEmpty else { return }
        if !userCustomizedSplit {
            if splitLayers.contains(.lidar) && splitLayers.contains(.depthPro2) {
                splitLeftLayer = .lidar
                splitRightLayer = .depthPro2
                return
            }
            if splitLayers.contains(.vision) && splitLayers.contains(.depthPro2) {
                splitLeftLayer = .vision
                splitRightLayer = .depthPro2
                return
            }
            if splitLayers.contains(.lidar) && splitLayers.contains(.vision) {
                splitLeftLayer = .lidar
                splitRightLayer = .vision
                return
            }
        }
        if !splitLayers.contains(splitLeftLayer) {
            splitLeftLayer = splitLayers.contains(.lidar) ? .lidar : (splitLayers.contains(.vision) ? .vision : .photo)
        }
        if !splitLayers.contains(splitRightLayer) || splitRightLayer == splitLeftLayer {
            if splitLayers.contains(.depthPro2), splitLeftLayer != .depthPro2 {
                splitRightLayer = .depthPro2
            } else if splitLayers.contains(.vision), splitLeftLayer != .vision {
                splitRightLayer = .vision
            } else if splitLayers.contains(.lidar), splitLeftLayer != .lidar {
                splitRightLayer = .lidar
            } else if let other = splitLayers.first(where: { $0 != splitLeftLayer }) {
                splitRightLayer = other
            }
        }
    }

    // MARK: - On-Device Model Execution & Photo Import

    private func runDepthModelsIfNeeded(for record: ScanDebugRecord, force: Bool) async {
        guard let photo = record.photoImage else { return }
        let recID = record.id
        let lidarRef = record.lidarComparisonMap
        let optics = record.optics
        let grid = record.serverGrid

        if force {
            journal.updateDebugDepthComparison(for: recID, clearErrors: true)
        }

        // 1. Run Apple Vision (Depth Anything V2 Small) first — fast (~30–70ms)
        let needVision = force || (record.visionDepth == nil && record.visionError == nil)
        if needVision {
            runningVisionID = recID
            let result: Result<DepthComparisonMap, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    return .success(try await DebugDepthEngine.shared.runVisionDepth(photo: photo, lidarReference: lidarRef))
                } catch {
                    return .failure(error)
                }
            }.value
            if runningVisionID == recID { runningVisionID = nil }
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let map):
                journal.updateDebugDepthComparison(for: recID, visionDepth: map)
            case .failure(let err):
                journal.updateDebugDepthComparison(for: recID, visionError: err.localizedDescription)
            }
        }

        guard !Task.isCancelled else { return }

        // 2. Run Apple Depth Pro 2 sequentially to keep peak memory low on iPhone
        let latestRec = journal.debugRecord(for: recID) ?? record
        let needDP2 = force || (latestRec.depthPro2Depth == nil && latestRec.depthPro2Error == nil)
        if needDP2 {
            runningDepthPro2ID = recID
            let result: Result<DepthComparisonMap, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    return .success(try await DebugDepthEngine.shared.runDepthPro2(
                        photo: photo, optics: optics, serverGrid: grid
                    ))
                } catch {
                    return .failure(error)
                }
            }.value
            if runningDepthPro2ID == recID { runningDepthPro2ID = nil }
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let map):
                journal.updateDebugDepthComparison(for: recID, depthPro2Depth: map)
            case .failure(let err):
                journal.updateDebugDepthComparison(for: recID, depthPro2Error: err.localizedDescription)
            }
        }
    }

    private func importPhotoForDepthComparison(_ item: PhotosPickerItem) async {
        isLoadingPickedPhoto = true
        pickPhotoError = nil
        defer {
            isLoadingPickedPhoto = false
            pickedPhotoItem = nil
        }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                pickPhotoError = "Could not load photo data from Photos."
                return
            }
            guard let decoded = await MacroScanAPI.decodeMealPhoto(data, fromGallery: true, captureDebugRaw: true) else {
                pickPhotoError = "Could not decode selected photo."
                return
            }
            let newRecord = await Task.detached(priority: .userInitiated) {
                ScanDebugPayloadFormatter.buildLocalPhotoComparisonRecord(
                    photo: decoded.image,
                    measurement: decoded.measurement,
                    rawByteCount: data.count
                )
            }.value
            if let raw = decoded.measurement?.rawDebugCapture {
                DebugCaptureStore.shared.save(raw, for: newRecord.id)
            }
            journal.storeDebugRecord(newRecord)
            activeRecordID = newRecord.id
            selectedTab = .depth
            probePoint = nil
            Haptics.success()
        } catch {
            pickPhotoError = error.localizedDescription
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "cube.transparent")
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(MacroPalette.caption)
            Text(verbatim: "Compare Depth Maps")
                .roundedFont(19, weight: .bold)
            Text(verbatim: "Take a photo, scan a meal, or pick any iPhone photo from your library to compare LiDAR, Apple Vision, and Depth Pro 2.")
                .font(.subheadline)
                .foregroundStyle(MacroPalette.caption)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)

            PhotosPicker(selection: $pickedPhotoItem, matching: .images, photoLibrary: .shared()) {
                HStack(spacing: 8) {
                    if isLoadingPickedPhoto {
                        ProgressView().controlSize(.small).tint(MacroPalette.actionInk)
                    } else {
                        Image(systemName: "photo.on.rectangle.angled")
                    }
                    Text(verbatim: "Choose Photo to Compare")
                }
                .roundedFont(14.5, weight: .bold)
                .foregroundStyle(MacroPalette.actionInk)
                .padding(.horizontal, 20)
                .frame(height: 44)
                .background(MacroPalette.actionFill, in: Capsule())
            }
            .buttonStyle(ResponsivePress())
            .padding(.top, 4)
            .accessibilityIdentifier("debug.depth.pick-photo-empty")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 24)
    }

    // MARK: - Top Summary Banner

    private func statusBanner(_ record: ScanDebugRecord) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(record.mode.accentColor.opacity(0.14))
                Image(systemName: record.outcome.state == .localOnly ? "cube.transparent" : record.mode.symbolName)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(record.mode.accentColor)
            }
            .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: record.outcome.productName ?? "\(record.mode.label) Scan")
                        .roundedFont(16, weight: .bold)
                        .lineLimit(1)
                    if record.outcome.state == .scanning || runningVisionID == record.id || runningDepthPro2ID == record.id {
                        ProgressView().controlSize(.mini)
                    }
                }
                Text(verbatim: "\(record.outcome.state == .localOnly ? "Local Compare" : record.mode.label) · \(sourceLabel(record.source)) · \(Self.timeString(record.capturedAt))")
                    .font(.system(size: 12.5, weight: .medium, design: .rounded))
                    .foregroundStyle(MacroPalette.caption)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            statusBadge(
                record.shortDepthBadge,
                tint: record.hasAnyDepthVisual ? MacroPalette.protein : MacroPalette.caption
            )
        }
        .padding(14)
        .macroCard(22)
    }

    // MARK: - Tab 1: Interactive 3-Way Depth Comparison

    @ViewBuilder
    private func depthTab(_ record: ScanDebugRecord) -> some View {
        if record.photoImage != nil || record.uprightDepth != nil || record.serverGrid != nil {
            interactiveDepthComparisonCard(record)
            depthEnginesComparisonCard(record)
            if let layers = record.relativeLayers {
                relativeLayersCard(record, layers: layers)
            }
            if record.uprightDepth != nil || record.serverGrid != nil {
                geometryMetricsCard(record)
            }
            if record.outcome.state != .localOnly {
                depthModelResultsCard(record)
            }
        } else if let layers = record.relativeLayers {
            relativeLayersCard(record, layers: layers)
            depthModelResultsCard(record)
        } else {
            noDepthDiagnosticCard(record)
            depthModelResultsCard(record)
        }
    }

    private func canvasAspect(for record: ScanDebugRecord) -> CGFloat {
        if let w = record.photoWidth, let h = record.photoHeight, w > 0, h > 0 {
            return CGFloat(w) / CGFloat(h)
        }
        if let img = record.photoImage, img.size.height > 0 {
            return img.size.width / img.size.height
        }
        if let depth = record.hiResDepth ?? record.uprightDepth, depth.height > 0 {
            return CGFloat(depth.width) / CGFloat(depth.height)
        }
        if let grid = record.serverGrid, grid.rows > 0 {
            return CGFloat(grid.columns) / CGFloat(grid.rows)
        }
        return 3.0 / 4.0
    }

    private func sharedMetricRange(for record: ScanDebugRecord, left: DepthLayerOption, right: DepthLayerOption) -> ClosedRange<Float>? {
        guard useSharedMetricScale else { return nil }
        guard let a = metricMap(for: left, in: record),
              let b = metricMap(for: right, in: record) else { return nil }
        return DepthComparisonMetrics.sharedRangeMM(a, b)
    }

    private func metricMap(for layer: DepthLayerOption, in record: ScanDebugRecord) -> DepthComparisonMap? {
        switch layer {
        case .lidar: return record.lidarComparisonMap
        case .depthPro2: return record.depthPro2Depth
        case .meter: return record.uprightDepth.flatMap { DepthComparisonMap.fromLiDAR($0, label: "80×60") }
        default: return nil
        }
    }

    private func heatmapImage(for layer: DepthLayerOption, in record: ScanDebugRecord, sharedRange: ClosedRange<Float>? = nil) -> UIImage? {
        switch layer {
        case .photo:
            return nil
        case .lidar:
            if let sharedRange, let m = record.lidarComparisonMap {
                return m.renderHeatmap(sharedRangeMM: sharedRange)
            }
            return record.hiResHeatmapImage ?? record.depthHeatmapImage ?? record.serverGridHeatmapImage
        case .vision:
            return record.visionDepth?.heatmapImage
        case .depthPro2:
            if let sharedRange, let m = record.depthPro2Depth {
                return m.renderHeatmap(sharedRangeMM: sharedRange)
            }
            return record.depthPro2Depth?.heatmapImage
        case .meter:
            if let sharedRange, let m = record.uprightDepth.flatMap({ DepthComparisonMap.fromLiDAR($0, label: "80×60") }) {
                return m.renderHeatmap(sharedRangeMM: sharedRange)
            }
            return record.depthHeatmapImage ?? record.serverGridHeatmapImage
        case .grid:
            return record.serverGridHeatmapImage ?? record.depthHeatmapImage
        }
    }

    private func interactiveDepthComparisonCard(_ record: ScanDebugRecord) -> some View {
        let aspect = canvasAspect(for: record)
        let alignmentOK = (record.aspectDriftPercent ?? 0) < 0.5
        let isRunningAny = runningVisionID == record.id || runningDepthPro2ID == record.id

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "Depth Map Comparison")
                        .roundedFont(16, weight: .bold)
                    Text(verbatim: activeHeaderSubtitle(record))
                        .font(.system(size: 12.5, weight: .medium, design: .rounded))
                        .foregroundStyle(MacroPalette.caption)
                        .fixedSize(horizontal: false, vertical: true)
                        .transaction { $0.animation = nil }
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 4) {
                    if let drift = record.aspectDriftPercent {
                        statusBadge(
                            alignmentOK ? "1:1 Aligned" : String(format: "Drift %.1f%%", drift),
                            tint: alignmentOK ? MacroPalette.carbs : .red
                        )
                    } else if record.depthPro2Depth != nil || record.visionDepth != nil {
                        statusBadge("1:1 Aligned", tint: MacroPalette.carbs)
                    }
                    if record.photoImage != nil {
                        Button {
                            Haptics.tick()
                            Task { await runDepthModelsIfNeeded(for: record, force: true) }
                        } label: {
                            HStack(spacing: 4) {
                                if isRunningAny {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 10.5, weight: .bold))
                                }
                                Text(verbatim: isRunningAny ? "Running…" : "Re-run")
                                    .font(.system(size: 11, weight: .bold, design: .rounded))
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                        }
                        .disabled(isRunningAny)
                        .buttonStyle(ResponsivePress())
                        .accessibilityIdentifier("debug.depth.rerun")
                    }
                }
            }

            // View Mode Switcher: Overlay | Split A|B | Compare All
            HStack(spacing: 6) {
                ForEach(ComparisonLayout.allCases) { mode in
                    let selected = layoutMode == mode
                    Button {
                        Haptics.tick()
                        layoutMode = mode
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: mode == .overlay ? "square.stack.3d.up" : mode == .split ? "rectangle.split.2x1" : "square.grid.2x2")
                                .font(.system(size: 11.5, weight: .bold))
                            Text(verbatim: mode.rawValue)
                                .roundedFont(12.5, weight: .semibold)
                        }
                        .foregroundStyle(selected ? MacroPalette.actionInk : .primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(
                            Capsule().fill(selected ? MacroPalette.actionFill : Color.primary.opacity(0.07))
                        )
                    }
                    .buttonStyle(ResponsivePress())
                    .accessibilityIdentifier(mode == .split ? "debug.depth.split" : "debug.depth.view.\(mode.rawValue.lowercased().replacingOccurrences(of: " ", with: "-"))")
                }
            }

            // Mode-specific Layer Toolbar
            switch layoutMode {
            case .overlay:
                overlayToolbar(record)
                singleOverlayCanvas(record, canvasAspect: aspect)
            case .split:
                splitToolbar(record)
                splitCompareCanvas(record, canvasAspect: aspect)
            case .compareAll:
                compareAllGridToolbar(record)
                compareAllGridCanvas(record, canvasAspect: aspect)
            }

            // Live 3-way tap/drag probe readout
            probeReadoutStrip(record)

            // Opacity blend slider (Overlay & Split modes)
            if record.photoImage != nil && layoutMode != .compareAll {
                HStack(spacing: 10) {
                    Button {
                        Haptics.tick()
                        withAnimation(motion.control) { overlayOpacity = 0 }
                    } label: {
                        Image(systemName: "photo")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(overlayOpacity == 0 ? Color.primary : MacroPalette.caption)
                            .frame(width: 24, height: 24)
                    }
                    .accessibilityLabel("Show photo only")

                    Slider(value: $overlayOpacity, in: 0...1)
                        .tint(.primary)
                        .accessibilityLabel("Depth overlay opacity")

                    Button {
                        Haptics.tick()
                        withAnimation(motion.control) { overlayOpacity = 1 }
                    } label: {
                        Image(systemName: "cube.transparent")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(overlayOpacity == 1 ? Color.primary : MacroPalette.caption)
                            .frame(width: 24, height: 24)
                    }
                    .accessibilityLabel("Show depth only")

                    Text(verbatim: "\(Int((overlayOpacity * 100).rounded()))%")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(MacroPalette.caption)
                        .frame(width: 36, alignment: .trailing)
                }
            }

            // Thermal color scale legend
            depthLegendBar(record)
        }
        .padding(16)
        .macroCard(24)
    }

    private func activeHeaderSubtitle(_ record: ScanDebugRecord) -> String {
        switch layoutMode {
        case .overlay:
            switch overlayLayer {
            case .lidar: return record.depthStatusNote
            case .vision: return record.visionDepth?.subtitle ?? (runningVisionID == record.id ? "Running Apple Vision Depth Anything V2…" : (record.visionError ?? "Apple Vision Depth Anything V2"))
            case .depthPro2: return record.depthPro2Depth?.subtitle ?? (runningDepthPro2ID == record.id ? "Running Apple Depth Pro 2…" : (record.depthPro2Error ?? "Apple Depth Pro 2 (metric mm)"))
            case .meter: return "80×60 calibrated LiDAR meter"
            case .grid: return record.serverGridSent ? "16×12 / 12×16 server measurement grid (sent)" : "Local measurement grid"
            case .photo: return "Original upright RGB photo"
            }
        case .split:
            return "Comparing \(splitLeftLayer.shortLabel) (left) vs \(splitRightLayer.shortLabel) (right)"
        case .compareAll:
            return "Synchronized 2×2 view — tap any tile to probe all 3 engines at once"
        }
    }

    // MARK: - Toolbars

    private func overlayToolbar(_ record: ScanDebugRecord) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(availableOverlayLayers(for: record)) { layer in
                    let selected = overlayLayer == layer
                    let isBusy = (layer == .vision && runningVisionID == record.id)
                        || (layer == .depthPro2 && runningDepthPro2ID == record.id)
                    let title: String = {
                        switch layer {
                        case .lidar:
                            return "LiDAR"
                        case .vision:
                            return "Vision"
                        case .depthPro2:
                            return "Depth Pro 2"
                        case .grid:
                            return "Grid"
                        default:
                            return layer.rawValue
                        }
                    }()
                    Button {
                        Haptics.tick()
                        withAnimation(motion.control) { overlayLayer = layer }
                    } label: {
                        HStack(spacing: 5) {
                            if isBusy {
                                ProgressView().controlSize(.mini)
                                    .tint(selected ? MacroPalette.actionInk : .primary)
                            }
                            Text(verbatim: title)
                                .roundedFont(12, weight: .semibold)
                        }
                        .foregroundStyle(selected ? MacroPalette.actionInk : .primary)
                        .padding(.horizontal, 10.5)
                        .frame(height: 32)
                        .background(
                            Capsule().fill(selected ? MacroPalette.actionFill : Color.primary.opacity(0.07))
                        )
                    }
                    .buttonStyle(ResponsivePress())
                    .accessibilityIdentifier("debug.depth.mode.\(layer.rawValue.lowercased().replacingOccurrences(of: " ", with: "-"))")
                }

                if !(record.outcome.depthDebug?.measuredRegions ?? []).isEmpty {
                    Button {
                        Haptics.tick()
                        withAnimation(motion.control) { showMeasuredBoxes.toggle() }
                    } label: {
                        Label("Boxes", systemImage: "viewfinder")
                            .roundedFont(12.5, weight: .semibold)
                            .foregroundStyle(showMeasuredBoxes ? MacroPalette.actionInk : .primary)
                            .padding(.horizontal, 11)
                            .frame(height: 32)
                            .background(
                                Capsule().fill(showMeasuredBoxes ? MacroPalette.actionFill : Color.primary.opacity(0.07))
                            )
                    }
                    .buttonStyle(ResponsivePress())
                    .accessibilityIdentifier("debug.depth.boxes")
                }

                if overlayLayer == .grid {
                    Button {
                        Haptics.tick()
                        showCellValues.toggle()
                    } label: {
                        Text(verbatim: "mm")
                            .roundedFont(12, weight: .bold)
                            .foregroundStyle(showCellValues ? MacroPalette.actionInk : .primary)
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .background(
                                Capsule().fill(showCellValues ? MacroPalette.actionFill : Color.primary.opacity(0.07))
                            )
                    }
                    .buttonStyle(ResponsivePress())
                    .accessibilityLabel("Toggle cell millimeter labels")
                    .accessibilityIdentifier("debug.depth.mm-labels")

                    Button {
                        Haptics.tick()
                        showGridLines.toggle()
                    } label: {
                        Image(systemName: showGridLines ? "grid" : "square")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 32, height: 32)
                            .background(Color.primary.opacity(0.07), in: Circle())
                    }
                    .buttonStyle(ResponsivePress())
                    .accessibilityLabel("Toggle grid lines")
                }
            }
        }
    }

    private func splitToolbar(_ record: ScanDebugRecord) -> some View {
        let options = availableSplitLayers(for: record)
        let bothMetric = metricMap(for: splitLeftLayer, in: record) != nil
            && metricMap(for: splitRightLayer, in: record) != nil

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(options) { opt in
                        Button {
                            Haptics.tick()
                            userCustomizedSplit = true
                            splitLeftLayer = opt
                        } label: {
                            Label(opt.rawValue, systemImage: opt == splitLeftLayer ? "checkmark" : "circle")
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(verbatim: "A:")
                            .font(.system(size: 11.5, weight: .heavy, design: .rounded))
                            .foregroundStyle(MacroPalette.caption)
                        Text(verbatim: splitLeftLayer.shortLabel)
                            .roundedFont(12.5, weight: .bold)
                            .foregroundStyle(.primary)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(MacroPalette.caption)
                    }
                    .padding(.horizontal, 11)
                    .frame(height: 32)
                    .background(Color.primary.opacity(0.07), in: Capsule())
                }
                .accessibilityIdentifier("debug.depth.split.left")

                Button {
                    Haptics.tick()
                    userCustomizedSplit = true
                    let tmp = splitLeftLayer
                    splitLeftLayer = splitRightLayer
                    splitRightLayer = tmp
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.primary)
                        .frame(width: 32, height: 32)
                        .background(Color.primary.opacity(0.07), in: Circle())
                }
                .buttonStyle(ResponsivePress())
                .accessibilityLabel("Swap split layers")

                Menu {
                    ForEach(options) { opt in
                        Button {
                            Haptics.tick()
                            userCustomizedSplit = true
                            splitRightLayer = opt
                        } label: {
                            Label(opt.rawValue, systemImage: opt == splitRightLayer ? "checkmark" : "circle")
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(verbatim: "B:")
                            .font(.system(size: 11.5, weight: .heavy, design: .rounded))
                            .foregroundStyle(MacroPalette.caption)
                        Text(verbatim: splitRightLayer.shortLabel)
                            .roundedFont(12.5, weight: .bold)
                            .foregroundStyle(.primary)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(MacroPalette.caption)
                    }
                    .padding(.horizontal, 11)
                    .frame(height: 32)
                    .background(Color.primary.opacity(0.07), in: Capsule())
                }
                .accessibilityIdentifier("debug.depth.split.right")

                Spacer(minLength: 0)

                if bothMetric {
                    Button {
                        Haptics.tick()
                        useSharedMetricScale.toggle()
                    } label: {
                        Text(verbatim: "Shared mm")
                            .roundedFont(11.5, weight: .bold)
                            .foregroundStyle(useSharedMetricScale ? MacroPalette.actionInk : .primary)
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .background(
                                Capsule().fill(useSharedMetricScale ? MacroPalette.actionFill : Color.primary.opacity(0.07))
                            )
                    }
                    .buttonStyle(ResponsivePress())
                    .accessibilityIdentifier("debug.depth.shared-scale")
                }
            }

            // Quick preset pairs for 1-tap switching
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    let presets: [(DepthLayerOption, DepthLayerOption, String)] = [
                        (.lidar, .depthPro2, "LiDAR | Depth Pro 2"),
                        (.lidar, .vision, "LiDAR | Vision"),
                        (.vision, .depthPro2, "Vision | Depth Pro 2"),
                        (.photo, .depthPro2, "Photo | Depth Pro 2"),
                        (.photo, .vision, "Photo | Vision"),
                        (.photo, .lidar, "Photo | LiDAR")
                    ]
                    ForEach(presets.indices, id: \.self) { idx in
                        let p = presets[idx]
                        if options.contains(p.0) && options.contains(p.1) {
                            let active = splitLeftLayer == p.0 && splitRightLayer == p.1
                            Button {
                                Haptics.tick()
                                userCustomizedSplit = true
                                splitLeftLayer = p.0
                                splitRightLayer = p.1
                            } label: {
                                Text(verbatim: p.2)
                                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                    .foregroundStyle(active ? MacroPalette.actionInk : MacroPalette.caption)
                                    .padding(.horizontal, 10)
                                    .frame(height: 26)
                                    .background(
                                        Capsule().fill(active ? MacroPalette.actionFill : Color.primary.opacity(0.055))
                                    )
                            }
                            .buttonStyle(ResponsivePress())
                        }
                    }
                }
            }
        }
    }

    private func compareAllGridToolbar(_ record: ScanDebugRecord) -> some View {
        HStack(spacing: 8) {
            if record.lidarComparisonMap != nil && record.depthPro2Depth != nil {
                Button {
                    Haptics.tick()
                    useSharedMetricScale.toggle()
                } label: {
                    Label(useSharedMetricScale ? "Shared LiDAR & DP2 mm scale" : "Per-model auto scale", systemImage: "slider.horizontal.3")
                        .roundedFont(12, weight: .semibold)
                        .foregroundStyle(useSharedMetricScale ? MacroPalette.actionInk : .primary)
                        .padding(.horizontal, 11)
                        .frame(height: 30)
                        .background(
                            Capsule().fill(useSharedMetricScale ? MacroPalette.actionFill : Color.primary.opacity(0.07))
                        )
                }
                .buttonStyle(ResponsivePress())
                .accessibilityIdentifier("debug.depth.grid.shared-scale")
            }
            Spacer()
            if probePoint != nil {
                Button {
                    Haptics.tick()
                    probePoint = nil
                } label: {
                    Text(verbatim: "Clear Pin")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(MacroPalette.caption)
                }
            }
        }
    }

    // MARK: - Canvas 1: Single Overlay

    private func singleOverlayCanvas(_ record: ScanDebugRecord, canvasAspect: CGFloat) -> some View {
        let activeOverlayImage = heatmapImage(for: overlayLayer, in: record)
        let isBusy = (overlayLayer == .vision && runningVisionID == record.id)
            || (overlayLayer == .depthPro2 && runningDepthPro2ID == record.id)

        return GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .topLeading) {
                Color.black

                if let photo = record.photoImage {
                    Image(uiImage: photo)
                        .resizable()
                        .frame(width: size.width, height: size.height)
                }

                if let heatImg = activeOverlayImage {
                    Image(uiImage: heatImg)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: size.width, height: size.height)
                        .opacity(overlayOpacity)
                }

                if overlayLayer == .grid, let grid = record.serverGrid {
                    serverGridOverlay(grid: grid, size: size)
                }

                if showMeasuredBoxes, let regions = record.outcome.depthDebug?.measuredRegions, !regions.isEmpty {
                    measuredBoxesOverlay(regions: regions, size: size)
                }

                if let norm = probePoint {
                    if overlayLayer == .grid, let grid = record.serverGrid {
                        let cw = size.width / CGFloat(grid.columns)
                        let ch = size.height / CGFloat(grid.rows)
                        let c = min(grid.columns - 1, max(0, Int((norm.x * CGFloat(grid.columns)).rounded(.down))))
                        let r = min(grid.rows - 1, max(0, Int((norm.y * CGFloat(grid.rows)).rounded(.down))))
                        Rectangle()
                            .strokeBorder(.white, lineWidth: 1.75)
                            .background(Color.white.opacity(0.10))
                            .frame(width: cw, height: ch)
                            .position(x: (CGFloat(c) + 0.5) * cw, y: (CGFloat(r) + 0.5) * ch)
                            .allowsHitTesting(false)
                    }
                    crosshairPin(at: norm, in: size)
                }

                if isBusy {
                    ZStack {
                        Color.black.opacity(0.45)
                        VStack(spacing: 8) {
                            ProgressView().tint(.white)
                            Text(verbatim: overlayLayer == .vision ? "Running Apple Vision…" : "Running Depth Pro 2…")
                                .roundedFont(13, weight: .bold)
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .frame(width: size.width, height: size.height)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                let nx = min(1, max(0, location.x / max(1, size.width)))
                let ny = min(1, max(0, location.y / max(1, size.height)))
                Haptics.tick()
                probePoint = CGPoint(x: nx, y: ny)
            }
        }
        .aspectRatio(canvasAspect, contentMode: .fit)
        .frame(maxHeight: 400)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Depth map")
        .accessibilityHint("Tap to inspect distance across LiDAR, Apple Vision, and Depth Pro 2")
        .accessibilityIdentifier("debug.depth.canvas")
    }

    // MARK: - Canvas 2: Split A|B Wipe

    private func splitCompareCanvas(_ record: ScanDebugRecord, canvasAspect: CGFloat) -> some View {
        let shared = sharedMetricRange(for: record, left: splitLeftLayer, right: splitRightLayer)
        let leftHeat = heatmapImage(for: splitLeftLayer, in: record, sharedRange: shared)
        let rightHeat = heatmapImage(for: splitRightLayer, in: record, sharedRange: shared)
        let effectiveAlpha = max(overlayOpacity, splitLeftLayer != .photo && splitRightLayer != .photo ? 0.85 : 0.72)

        return GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .topLeading) {
                Color.black

                // Left (A) full base layer
                if let photo = record.photoImage {
                    Image(uiImage: photo)
                        .resizable()
                        .frame(width: size.width, height: size.height)
                }
                if let leftHeat {
                    Image(uiImage: leftHeat)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: size.width, height: size.height)
                        .opacity(effectiveAlpha)
                }
                if splitLeftLayer == .grid, let grid = record.serverGrid {
                    serverGridOverlay(grid: grid, size: size)
                }

                // Right (B) clipped from splitPosition...1.0
                ZStack(alignment: .topLeading) {
                    if let photo = record.photoImage {
                        Image(uiImage: photo)
                            .resizable()
                            .frame(width: size.width, height: size.height)
                    }
                    if let rightHeat {
                        Image(uiImage: rightHeat)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: size.width, height: size.height)
                            .opacity(effectiveAlpha)
                    }
                    if splitRightLayer == .grid, let grid = record.serverGrid {
                        serverGridOverlay(grid: grid, size: size)
                    }
                }
                .frame(width: size.width, height: size.height)
                .clipShape(SplitWipeClip(startFraction: splitPosition))
                .animation(nil, value: splitPosition)

                // Divider line & grab handle
                let dividerX = splitPosition * size.width
                ZStack {
                    Rectangle()
                        .fill(.white)
                        .frame(width: 2, height: size.height)
                        .shadow(color: .black.opacity(0.6), radius: 2)
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                        Image(systemName: "chevron.right")
                    }
                    .font(.system(size: 10, weight: .heavy))
                    .foregroundStyle(.black)
                    .frame(width: 34, height: 26)
                    .background(.white, in: Capsule())
                    .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                }
                .position(x: dividerX, y: size.height / 2)
                .allowsHitTesting(false)

                // Top corner labels
                HStack {
                    splitPill("A · \(splitLeftLayer.shortLabel)")
                    Spacer()
                    splitPill("B · \(splitRightLayer.shortLabel)")
                }
                .padding(8)
                .frame(width: size.width)
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        splitPosition = min(1, max(0, value.location.x / max(1, size.width)))
                    }
            )
        }
        .aspectRatio(canvasAspect, contentMode: .fit)
        .frame(maxHeight: 400)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Split depth comparison")
        .accessibilityHint("Drag left or right to compare \(splitLeftLayer.shortLabel) and \(splitRightLayer.shortLabel)")
        .accessibilityIdentifier("debug.depth.canvas")
    }

    private func splitPill(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 10.5, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.black.opacity(0.62), in: Capsule())
    }

    // MARK: - Canvas 3: Synchronized 2×2 Compare All Grid

    private func compareAllGridCanvas(_ record: ScanDebugRecord, canvasAspect: CGFloat) -> some View {
        let shared = (useSharedMetricScale ? sharedMetricRange(for: record, left: .lidar, right: .depthPro2) : nil)
        let lidarImg = heatmapImage(for: .lidar, in: record, sharedRange: shared)
        let visionImg = heatmapImage(for: .vision, in: record)
        let dp2Img = heatmapImage(for: .depthPro2, in: record, sharedRange: shared)

        let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
        return LazyVGrid(columns: columns, spacing: 8) {
            compareGridTile(
                title: "Photo",
                badge: record.photoWidth.flatMap { w in record.photoHeight.map { "\(w)×\($0)" } },
                basePhoto: record.photoImage,
                heatmap: nil,
                isLoading: false,
                emptyNote: nil,
                aspect: canvasAspect,
                accessibilityID: "debug.depth.tile.photo"
            )
            compareGridTile(
                title: "LiDAR",
                badge: record.lidarComparisonMap.map { "\(Int($0.medianValue.rounded()))mm" },
                basePhoto: record.photoImage,
                heatmap: lidarImg,
                isLoading: false,
                emptyNote: lidarImg == nil ? (record.relativeLayers != nil ? "Portrait 4×4 only" : "No LiDAR") : nil,
                aspect: canvasAspect,
                accessibilityID: "debug.depth.tile.lidar"
            )
            compareGridTile(
                title: "Apple Vision",
                badge: record.visionDepth?.inferenceMS.map { "\(Int($0.rounded()))ms" },
                basePhoto: record.photoImage,
                heatmap: visionImg,
                isLoading: runningVisionID == record.id,
                emptyNote: record.visionError,
                aspect: canvasAspect,
                accessibilityID: "debug.depth.tile.vision"
            )
            compareGridTile(
                title: "Depth Pro 2",
                badge: record.depthPro2Depth.map { "\(Int($0.medianValue.rounded()))mm" },
                basePhoto: record.photoImage,
                heatmap: dp2Img,
                isLoading: runningDepthPro2ID == record.id,
                emptyNote: record.depthPro2Error,
                aspect: canvasAspect,
                accessibilityID: "debug.depth.tile.depthpro2"
            )
        }
        .accessibilityIdentifier("debug.depth.canvas")
    }

    private func compareGridTile(
        title: String,
        badge: String?,
        basePhoto: UIImage?,
        heatmap: UIImage?,
        isLoading: Bool,
        emptyNote: String?,
        aspect: CGFloat,
        accessibilityID: String
    ) -> some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .topLeading) {
                Color.black

                if let basePhoto {
                    Image(uiImage: basePhoto)
                        .resizable()
                        .frame(width: size.width, height: size.height)
                        .opacity(heatmap == nil && emptyNote != nil ? 0.35 : 1.0)
                }

                if let heatmap {
                    Image(uiImage: heatmap)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: size.width, height: size.height)
                        .opacity(0.92)
                } else if isLoading {
                    ZStack {
                        Color.black.opacity(0.45)
                        ProgressView().tint(.white)
                    }
                    .frame(width: size.width, height: size.height)
                } else if let emptyNote {
                    VStack(spacing: 4) {
                        Image(systemName: "minus.circle")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.75))
                        Text(verbatim: emptyNote)
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.85))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .padding(.horizontal, 8)
                    }
                    .frame(width: size.width, height: size.height)
                }

                if let norm = probePoint {
                    crosshairPin(at: norm, in: size, compact: true)
                }

                HStack(spacing: 4) {
                    Text(verbatim: title)
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.65), in: Capsule())
                    Spacer(minLength: 2)
                    if let badge {
                        Text(verbatim: badge)
                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.55), in: Capsule())
                    }
                }
                .padding(6)
                .frame(width: size.width)
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                let nx = min(1, max(0, location.x / max(1, size.width)))
                let ny = min(1, max(0, location.y / max(1, size.height)))
                Haptics.tick()
                probePoint = CGPoint(x: nx, y: ny)
            }
        }
        .aspectRatio(aspect, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
        )
        .accessibilityIdentifier(accessibilityID)
    }

    // MARK: - Canvas Overlays

    @ViewBuilder
    private func serverGridOverlay(grid: CameraSample.Grid, size: CGSize) -> some View {
        if showGridLines {
            Canvas { ctx, canvasSize in
                let cw = canvasSize.width / CGFloat(grid.columns)
                let ch = canvasSize.height / CGFloat(grid.rows)
                var path = Path()
                for c in 1..<grid.columns {
                    let x = CGFloat(c) * cw
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: canvasSize.height))
                }
                for r in 1..<grid.rows {
                    let y = CGFloat(r) * ch
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: canvasSize.width, y: y))
                }
                ctx.stroke(path, with: .color(.white.opacity(0.32)), lineWidth: 0.75)
            }
            .frame(width: size.width, height: size.height)
            .allowsHitTesting(false)
        }

        if showCellValues {
            Canvas { ctx, canvasSize in
                let cw = canvasSize.width / CGFloat(grid.columns)
                let ch = canvasSize.height / CGFloat(grid.rows)
                let fontSize = max(7.0, min(10.0, cw * 0.34))
                for r in 0..<grid.rows {
                    for c in 0..<grid.columns {
                        let mm = grid.zMM[r * grid.columns + c]
                        guard mm > 0 else { continue }
                        let text = Text(verbatim: "\(mm)")
                            .font(.system(size: fontSize, weight: .bold, design: .rounded))
                            .foregroundColor(.white)
                        let pt = CGPoint(x: (CGFloat(c) + 0.5) * cw, y: (CGFloat(r) + 0.5) * ch)
                        ctx.draw(text, at: pt, anchor: .center)
                    }
                }
            }
            .shadow(color: .black.opacity(0.75), radius: 1, y: 0.5)
            .frame(width: size.width, height: size.height)
            .allowsHitTesting(false)
        }
    }

    private func measuredBoxesOverlay(regions: [ScanAPIResponse.DepthModelDebug.MeasuredRegion], size: CGSize) -> some View {
        ForEach(Array(regions.enumerated()), id: \.offset) { idx, region in
            if region.regionPercent.count == 4 {
                let left = CGFloat(region.regionPercent[0]) / 100.0 * size.width
                let top = CGFloat(region.regionPercent[1]) / 100.0 * size.height
                let right = CGFloat(region.regionPercent[2]) / 100.0 * size.width
                let bottom = CGFloat(region.regionPercent[3]) / 100.0 * size.height
                let boxW = max(2, right - left)
                let boxH = max(2, bottom - top)
                let failed = region.error != nil
                let strokeColor: Color = failed ? MacroPalette.fat : Color(red: 0.16, green: 0.85, blue: 1.0)
                let tagText: String = {
                    if let err = region.error { return "R\(idx + 1): \(err)" }
                    let dims = region.surfaceSpansMM ?? region.frameWidthHeightAtMedianMM
                    let dimLabel = dims.flatMap { $0.count == 2 ? "\($0[0])×\($0[1]) mm" : nil } ?? ""
                    let medLabel = region.depthP10MedianP90MM.flatMap { $0.count == 3 ? " · \($0[1]) mm" : nil } ?? ""
                    let prefix = region.surfaceSpansMM != nil ? "3D " : ""
                    return "\(prefix)\(dimLabel)\(medLabel)"
                }()

                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(strokeColor, style: StrokeStyle(lineWidth: 2, dash: failed ? [5, 4] : []))
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(strokeColor.opacity(0.08)))
                        .frame(width: boxW, height: boxH)
                        .position(x: left + boxW / 2, y: top + boxH / 2)

                    if !tagText.isEmpty {
                        Text(verbatim: tagText)
                            .font(.system(size: 10.5, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.72), in: Capsule())
                            .overlay(Capsule().strokeBorder(strokeColor.opacity(0.8), lineWidth: 1))
                            .offset(
                                x: min(max(6, left), max(6, size.width - 155)),
                                y: top > 24 ? top - 22 : top + 6
                            )
                    }
                }
                .allowsHitTesting(false)
            }
        }
    }

    private func crosshairPin(at norm: CGPoint, in size: CGSize, compact: Bool = false) -> some View {
        let px = norm.x * size.width
        let py = norm.y * size.height
        let outer: CGFloat = compact ? 16 : 24
        let inner: CGFloat = compact ? 3 : 4
        return ZStack {
            Circle()
                .strokeBorder(.white, lineWidth: compact ? 1.5 : 2)
                .background(Circle().fill(.black.opacity(0.28)))
                .frame(width: outer, height: outer)
            Circle()
                .fill(.white)
                .frame(width: inner, height: inner)
        }
        .shadow(color: .black.opacity(0.55), radius: 3)
        .position(x: px, y: py)
        .allowsHitTesting(false)
    }

    // MARK: - 3-Way Synchronized Probe Readout Strip

    private func probeReadoutStrip(_ record: ScanDebugRecord) -> some View {
        Group {
            if let norm = probePoint {
                let lidarSample = record.lidarComparisonMap?.sample(normalizedX: norm.x, normalizedY: norm.y)
                let visionSample = record.visionDepth?.sample(normalizedX: norm.x, normalizedY: norm.y)
                let dp2Sample = record.depthPro2Depth?.sample(normalizedX: norm.x, normalizedY: norm.y)

                let lidarMM = lidarSample?.metricMM
                let dp2MM = dp2Sample?.metricMM
                let dp2Delta: String? = {
                    guard let l = lidarMM, let d = dp2MM else { return nil }
                    let diff = Int((d - l).rounded())
                    return "\(diff >= 0 ? "+" : "")\(diff) mm"
                }()

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "scope")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(MacroPalette.flame)
                        Text(verbatim: String(format: "Probe (%.0f%%, %.0f%%)", norm.x * 100, norm.y * 100))
                            .roundedFont(12.5, weight: .bold)
                            .monospacedDigit()
                        Spacer()
                        Button {
                            Haptics.tick()
                            probePoint = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(MacroPalette.caption)
                        }
                        .accessibilityLabel("Clear probe")
                    }

                    HStack(spacing: 8) {
                        probeCell(
                            title: "LiDAR",
                            value: lidarMM.map { "\(Int($0.rounded())) mm" } ?? "–",
                            sub: lidarMM.map { String(format: "%.1f cm", $0 / 10) } ?? "Unavailable",
                            tint: MacroPalette.protein
                        )
                        probeCell(
                            title: "Vision",
                            value: visionSample?.relativeNearness.map { "\(Int(($0 * 100).rounded()))%" } ?? "–",
                            sub: visionSample?.metricMM.map { "≈\(Int($0.rounded())) mm" } ?? (record.visionDepth != nil ? "Nearness" : "Pending"),
                            tint: MacroPalette.carbs
                        )
                        probeCell(
                            title: "Depth Pro 2",
                            value: dp2MM.map { "\(Int($0.rounded())) mm" } ?? "–",
                            sub: dp2Delta ?? (dp2MM.map { String(format: "%.1f cm", $0 / 10) } ?? "Pending"),
                            tint: MacroPalette.flame
                        )
                    }
                }
                .padding(11)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("debug.depth.probe")
            } else {
                HStack(spacing: 6) {
                    Image(systemName: layoutMode == .split ? "arrow.left.and.right" : "hand.tap")
                        .font(.caption.weight(.semibold))
                    Text(verbatim: layoutMode == .split
                         ? "Drag left or right across the photo to wipe between \(splitLeftLayer.shortLabel) and \(splitRightLayer.shortLabel)"
                         : "Tap anywhere on the image to compare exact readings across LiDAR, Vision & Depth Pro 2")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                }
                .foregroundStyle(MacroPalette.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
            }
        }
    }

    private func probeCell(title: String, value: String, sub: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                .foregroundStyle(tint)
            Text(verbatim: value)
                .roundedFont(14, weight: .bold)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(verbatim: sub)
                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(MacroPalette.caption)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func depthLegendBar(_ record: ScanDebugRecord) -> some View {
        let sharedRange: ClosedRange<Float>? = {
            if layoutMode == .split {
                return sharedMetricRange(for: record, left: splitLeftLayer, right: splitRightLayer)
            }
            if layoutMode == .compareAll {
                return sharedMetricRange(for: record, left: .lidar, right: .depthPro2)
            }
            return nil
        }()

        let activeMetric: DepthComparisonMap? = {
            if let shared = sharedRange {
                let mid = (shared.lowerBound + shared.upperBound) / 2
                return DepthComparisonMap(
                    source: .depthPro2, width: 3, height: 1,
                    values: [shared.lowerBound, mid, shared.upperBound],
                    isMetricMM: true, inferenceMS: nil, subtitle: ""
                )
            }
            switch overlayLayer {
            case .lidar, .meter: return record.lidarComparisonMap
            case .depthPro2: return record.depthPro2Depth
            case .vision: return nil
            case .grid: return record.lidarComparisonMap
            case .photo: return record.lidarComparisonMap ?? record.depthPro2Depth
            }
        }()

        let isRelativeOnly = layoutMode == .overlay && overlayLayer == .vision
        let lowLabel: String
        let midLabel: String
        let highLabel: String
        if isRelativeOnly {
            lowLabel = "Nearest (100%)"
            midLabel = "Mid (50%)"
            highLabel = "Farthest (0%)"
        } else if let m = activeMetric {
            lowLabel = "Near \(formatCM(Int(m.p05Value.rounded())))"
            midLabel = sharedRange != nil ? "Mid \(formatCM(Int(m.medianValue.rounded())))" : "Median \(formatCM(Int(m.medianValue.rounded())))"
            highLabel = "Far \(formatCM(Int(m.p95Value.rounded())))"
        } else {
            lowLabel = "Near"
            midLabel = "Mid"
            highLabel = "Far"
        }

        let gradient = LinearGradient(
            colors: stride(from: 0.0, through: 1.0, by: 0.1).map { t in
                let c = DepthColorMap.color(for: t)
                return Color(red: c.r, green: c.g, blue: c.b)
            },
            startPoint: .leading,
            endPoint: .trailing
        )

        return VStack(spacing: 5) {
            Capsule()
                .fill(gradient)
                .frame(height: 8)
            HStack {
                Text(verbatim: lowLabel)
                Spacer()
                Text(verbatim: midLabel)
                Spacer()
                Text(verbatim: highLabel)
            }
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(MacroPalette.caption)
        }
    }

    // MARK: - Quantitative 3-Way Depth Engine Comparison Card

    private func depthEnginesComparisonCard(_ record: ScanDebugRecord) -> some View {
        let lidarMap = record.lidarComparisonMap
        let visionMap = record.visionDepth
        let dp2Map = record.depthPro2Depth

        let pairs: [DepthPairMetrics] = [
            lidarMap.flatMap { l in dp2Map.flatMap { DepthComparisonMetrics.compare(reference: l, candidate: $0) } },
            lidarMap.flatMap { l in visionMap.flatMap { DepthComparisonMetrics.compare(reference: l, candidate: $0) } },
            dp2Map.flatMap { d in visionMap.flatMap { DepthComparisonMetrics.compare(reference: d, candidate: $0) } }
        ].compactMap { $0 }

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "3-Engine Depth Benchmark")
                        .roundedFont(16, weight: .bold)
                    Text(verbatim: "LiDAR hardware vs Apple Vision vs Apple Depth Pro 2")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(MacroPalette.caption)
                }
                Spacer()
                let readyCount = [lidarMap != nil, visionMap != nil, dp2Map != nil].filter { $0 }.count
                statusBadge("\(readyCount)/3 ready", tint: readyCount == 3 ? MacroPalette.protein : MacroPalette.carbs)
            }

            VStack(spacing: 8) {
                engineSummaryRow(
                    kind: .lidar,
                    map: lidarMap,
                    isRunning: false,
                    error: nil,
                    unavailableText: record.relativeLayers != nil ? "Portrait 4×4 disparity only (no LiDAR)" : "No LiDAR depth in this photo",
                    tint: MacroPalette.protein
                )
                engineSummaryRow(
                    kind: .vision,
                    map: visionMap,
                    isRunning: runningVisionID == record.id,
                    error: record.visionError,
                    unavailableText: "Tap Re-run to compute",
                    tint: MacroPalette.carbs
                )
                engineSummaryRow(
                    kind: .depthPro2,
                    map: dp2Map,
                    isRunning: runningDepthPro2ID == record.id,
                    error: record.depthPro2Error,
                    unavailableText: "Tap Re-run to compute",
                    tint: MacroPalette.flame
                )
            }

            if !pairs.isEmpty {
                Divider()
                Text(verbatim: "Pairwise Agreement")
                    .roundedFont(13.5, weight: .bold)

                ForEach(pairs) { pair in
                    pairMetricsRow(pair)
                }
            }
        }
        .padding(16)
        .macroCard(24)
        .accessibilityIdentifier("debug.depth.comparison-card")
    }

    private func engineSummaryRow(
        kind: DepthSourceKind,
        map: DepthComparisonMap?,
        isRunning: Bool,
        error: String?,
        unavailableText: String,
        tint: Color
    ) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(tint.opacity(0.14))
                Image(systemName: kind.symbolName)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(tint)
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: kind.title)
                        .roundedFont(13.5, weight: .bold)
                    if let map {
                        Text(verbatim: "\(map.width)×\(map.height)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(MacroPalette.caption)
                    }
                }
                if let map {
                    if map.isMetricMM {
                        Text(verbatim: "Med \(formatCM(Int(map.medianValue.rounded()))) · \(Int(map.p05Value.rounded()))–\(Int(map.p95Value.rounded())) mm")
                            .font(.system(size: 11.5, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(MacroPalette.caption)
                    } else {
                        Text(verbatim: map.lidarFitInvScale != nil ? "Relative disparity · LiDAR-calibrated fit" : "Relative disparity (0–100% nearness)")
                            .font(.system(size: 11.5, weight: .medium, design: .rounded))
                            .foregroundStyle(MacroPalette.caption)
                    }
                } else if isRunning {
                    Text(verbatim: "Running on-device Core ML inference…")
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .foregroundStyle(MacroPalette.caption)
                } else if let error {
                    Text(verbatim: error)
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.red)
                        .lineLimit(2)
                } else {
                    Text(verbatim: unavailableText)
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .foregroundStyle(MacroPalette.caption)
                }
            }

            Spacer(minLength: 4)

            if isRunning {
                ProgressView().controlSize(.small)
            } else if let map {
                let badgeText = map.inferenceMS.map { "\(Int($0.rounded())) ms" } ?? "Hardware"
                statusBadge(badgeText, tint: tint)
            } else if error != nil {
                statusBadge("Error", tint: .red)
            } else {
                statusBadge("N/A", tint: MacroPalette.caption)
            }
        }
        .padding(11)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    }

    private func pairMetricsRow(_ pair: DepthPairMetrics) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(verbatim: "\(pair.candidate.shortTitle) vs \(pair.reference.shortTitle)")
                    .roundedFont(13, weight: .bold)
                Spacer()
                if pair.isCalibratedFit {
                    statusBadge("Affine Fit", tint: MacroPalette.carbs)
                } else if pair.maeMM != nil {
                    statusBadge("Native Metric", tint: MacroPalette.protein)
                } else {
                    statusBadge("Shape Only", tint: MacroPalette.caption)
                }
            }

            HStack(spacing: 8) {
                if let r = pair.shapeCorrelation {
                    let rColor: Color = r >= 0.85 ? MacroPalette.protein : r >= 0.65 ? MacroPalette.carbs : MacroPalette.fat
                    miniStat("Shape r", value: String(format: "%.2f", r), color: rColor)
                }
                if let mae = pair.maeMM {
                    miniStat(pair.isCalibratedFit ? "Fit MAE" : "MAE", value: "\(Int(mae.rounded()))mm")
                }
                if let bias = pair.medianBiasMM, !pair.isCalibratedFit {
                    let sign = bias >= 0 ? "+" : ""
                    miniStat("Bias", value: "\(sign)\(Int(bias.rounded()))mm")
                }
                if let absRel = pair.absRelPercent {
                    miniStat("AbsRel", value: String(format: "%.1f%%", absRel))
                }
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    }

    // MARK: - Relative Layers & Diagnostics

    private func relativeLayersCard(_ record: ScanDebugRecord, layers: [String]) -> some View {
        let photoAspect = canvasAspect(for: record)

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "Embedded Portrait Layers (4×4)")
                        .roundedFont(16, weight: .bold)
                    Text(verbatim: record.depthStatusNote)
                        .font(.system(size: 12.5, weight: .medium, design: .rounded))
                        .foregroundStyle(MacroPalette.caption)
                }
                Spacer(minLength: 8)
                statusBadge(
                    record.relativeLayersSent ? "Sent" : "Local",
                    tint: record.relativeLayersSent ? MacroPalette.protein : MacroPalette.caption
                )
            }

            GeometryReader { geo in
                let size = geo.size
                ZStack(alignment: .topLeading) {
                    if let photo = record.photoImage {
                        Image(uiImage: photo)
                            .resizable()
                            .frame(width: size.width, height: size.height)
                    }
                    VStack(spacing: 0) {
                        ForEach(0..<min(4, layers.count), id: \.self) { row in
                            let chars = Array(layers[row])
                            HStack(spacing: 0) {
                                ForEach(0..<min(4, chars.count), id: \.self) { col in
                                    let sym = String(chars[col])
                                    let color: Color = sym == "N" ? MacroPalette.flame : sym == "M" ? MacroPalette.protein : sym == "F" ? MacroPalette.carbs : .gray
                                    ZStack {
                                        Rectangle()
                                            .fill(color.opacity(0.36))
                                            .overlay(
                                                Rectangle()
                                                    .strokeBorder(.white.opacity(0.45), lineWidth: 0.75)
                                            )
                                        VStack(spacing: 1) {
                                            Text(verbatim: sym)
                                                .roundedFont(16, weight: .heavy)
                                                .foregroundStyle(.white)
                                            Text(verbatim: sym == "N" ? "Near" : sym == "M" ? "Mid" : sym == "F" ? "Far" : "?")
                                                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                                .foregroundStyle(.white.opacity(0.92))
                                        }
                                        .shadow(color: .black.opacity(0.6), radius: 2)
                                    }
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                }
                            }
                        }
                    }
                    .frame(width: size.width, height: size.height)
                }
            }
            .aspectRatio(photoAspect, contentMode: .fit)
            .frame(maxHeight: 340)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
            )
        }
        .padding(16)
        .macroCard(24)
    }

    private func noDepthDiagnosticCard(_ record: ScanDebugRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "cube.transparent")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(MacroPalette.fat)
                    .frame(width: 44, height: 44)
                    .background(MacroPalette.fat.opacity(0.14), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: "No Photo Available for Depth")
                        .roundedFont(16, weight: .bold)
                    Text(verbatim: record.depthStatusNote)
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(MacroPalette.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let gridNote = record.serverGridNote, gridNote != record.depthStatusNote {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(MacroPalette.caption)
                    Text(verbatim: gridNote)
                        .font(.system(size: 12.5, weight: .medium, design: .rounded))
                        .foregroundStyle(MacroPalette.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            Text(verbatim: "Tip: Take a photo or tap the top-left photo button to pick any iPhone photo and compare LiDAR, Apple Vision, and Depth Pro 2.")
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(MacroPalette.caption)
        }
        .padding(16)
        .macroCard(24)
    }

    private func geometryMetricsCard(_ record: ScanDebugRecord) -> some View {
        let geo = record.surfaceStats
        let depth = record.uprightDepth
        let grid = record.serverGrid
        let fov = grid?.fovDegreesXY

        let medianText = (depth?.medianMM ?? geo?.medianMM).map { formatCM(Int($0.rounded())) } ?? "–"
        let rangeText: String = {
            guard let lo = depth?.minMM ?? geo?.minMM, let hi = depth?.maxMM ?? geo?.maxMM else { return "Range –" }
            return "\(Int(lo.rounded()))–\(Int(hi.rounded())) mm"
        }()
        let reliefText = geo?.reliefMM.map { "\(Int($0.rounded())) mm" } ?? "–"
        let baseText = geo?.baseMM.map { "Base \(Int($0.rounded())) mm" } ?? "Support –"
        let tiltText = geo?.tiltDegrees.map { String(format: "%.1f°", $0) } ?? "–"
        let tiltSub = geo?.tiltDegrees != nil ? "3D oblique supported" : "No surface fit"
        let fovText = fov.map { "\($0.x)° × \($0.y)°" } ?? "–"
        let fovSub = grid.map { String(format: "fx %.1f · fy %.1f", $0.fx, $0.fy) } ?? "No server grid"
        let pitchText = geo?.pitchMM.map { String(format: "%.1f mm", $0) } ?? "–"
        let covText = depth.map { "\($0.coveragePercent)%" } ?? (geo.map { "\($0.coveragePercent)%" } ?? "–")
        let covSub = grid.map { "\($0.validCellCount)/192 cells" } ?? (depth.map { "\($0.validCount)/\($0.totalCount) px" } ?? "–")

        return VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: "LiDAR Surface & Camera Geometry")
                .roundedFont(15, weight: .bold)
                .padding(.horizontal, 4)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                metricTile(icon: "ruler", color: MacroPalette.carbs, title: "Distance", value: medianText, subtitle: rangeText)
                metricTile(icon: "arrow.up.and.down", color: MacroPalette.protein, title: "Food Relief", value: reliefText, subtitle: baseText)
                metricTile(icon: "angle", color: MacroPalette.carbs, title: "Camera Tilt", value: tiltText, subtitle: tiltSub)
                metricTile(icon: "camera.metering.center.weighted", color: MacroPalette.carbs, title: "Field of View", value: fovText, subtitle: fovSub)
                metricTile(icon: "square.grid.3x3", color: .primary, title: "Pixel Pitch", value: pitchText, subtitle: "At median depth")
                metricTile(icon: "checkmark.seal", color: MacroPalette.protein, title: "Depth Coverage", value: covText, subtitle: covSub)
            }
        }
    }

    private func depthModelResultsCard(_ record: ScanDebugRecord) -> some View {
        let server = record.outcome.depthDebug

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "Depth Model Results")
                        .roundedFont(16, weight: .bold)
                    Text(verbatim: "Server 3D LiDAR measurements & visual portion check")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(MacroPalette.caption)
                }
                Spacer(minLength: 8)
                if let regions = server?.measuredRegions, !regions.isEmpty {
                    statusBadge("\(regions.count) \(regions.count == 1 ? "box" : "boxes")", tint: MacroPalette.carbs)
                } else if server?.depthToolOffered == true {
                    statusBadge("3D ready", tint: MacroPalette.protein)
                } else {
                    statusBadge("RGB only", tint: MacroPalette.caption)
                }
            }

            if let server {
                let regions = server.measuredRegions ?? []
                if !regions.isEmpty || server.depthToolOffered == true {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("Server Depth Measurements", systemImage: "viewfinder")
                                .roundedFont(13.5, weight: .bold)
                            Spacer()
                            statusBadge(
                                regions.isEmpty ? "Not called" : "\(regions.count) measured",
                                tint: regions.isEmpty ? MacroPalette.caption : MacroPalette.carbs
                            )
                        }

                        if regions.isEmpty {
                            Text(verbatim: "measure_region tool was available to the model but wasn't needed for this photo.")
                                .font(.system(size: 12.5, weight: .medium, design: .rounded))
                                .foregroundStyle(MacroPalette.caption)
                        } else {
                            ForEach(Array(regions.enumerated()), id: \.offset) { idx, region in
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(verbatim: "Region \(idx + 1)")
                                            .roundedFont(13, weight: .bold)
                                        if region.regionPercent.count == 4 {
                                            Text(verbatim: "[\(region.regionPercent[0])%, \(region.regionPercent[1])% → \(region.regionPercent[2])%, \(region.regionPercent[3])%]")
                                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                                .foregroundStyle(MacroPalette.caption)
                                        }
                                        Spacer()
                                        if region.surfaceSpansMM != nil {
                                            statusBadge("3D Plane Fit", tint: MacroPalette.protein)
                                        }
                                    }

                                    if let err = region.error {
                                        Text(verbatim: err)
                                            .font(.system(size: 12.5, weight: .medium, design: .rounded))
                                            .foregroundStyle(MacroPalette.fat)
                                    } else {
                                        if let wh = region.frameWidthHeightAtMedianMM, wh.count == 2 {
                                            kvRow("Projected Frame", value: "\(wh[0]) × \(wh[1]) mm (\(String(format: "%.1f × %.1f cm", Double(wh[0]) / 10, Double(wh[1]) / 10)))")
                                        }
                                        if let spans = region.surfaceSpansMM, spans.count == 2 {
                                            kvRow("3D Surface Spans", value: "\(spans[0]) × \(spans[1]) mm")
                                        }
                                        if let d = region.depthP10MedianP90MM, d.count == 3 {
                                            kvRow("Depth (p10 / med / p90)", value: "\(d[0]) / \(d[1]) / \(d[2]) mm")
                                        }
                                    }
                                }
                                .padding(12)
                                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .accessibilityIdentifier("debug.depth.region.\(idx)")
                            }
                        }
                    }
                }

                if let vc = server.visualCheck {
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("Independent Portion Check", systemImage: "eye")
                                .roundedFont(13.5, weight: .bold)
                            Spacer()
                            if let scene = vc.scene {
                                statusBadge(scene, tint: MacroPalette.carbs)
                            }
                        }
                        if let low = vc.lower, let likely = vc.likely, let high = vc.upper {
                            HStack(spacing: 8) {
                                miniStat("Low", value: "\(low)g")
                                miniStat("Likely", value: "\(likely)g", color: MacroPalette.carbs)
                                miniStat("High", value: "\(high)g")
                                if let kcal = vc.kcal {
                                    miniStat("Kcal", value: "\(kcal)")
                                }
                            }
                        } else if let grams = vc.grams {
                            HStack(spacing: 8) {
                                miniStat("Mass", value: "\(Int(grams.rounded()))g", color: MacroPalette.carbs)
                                if let cal = vc.calories { miniStat("Cal", value: "\(Int(cal.rounded()))") }
                                if let p = vc.protein { miniStat("P", value: "\(Int(p.rounded()))g", color: MacroPalette.protein) }
                                if let c = vc.carbs { miniStat("C", value: "\(Int(c.rounded()))g", color: MacroPalette.carbs) }
                                if let f = vc.fat { miniStat("F", value: "\(Int(f.rounded()))g", color: MacroPalette.fat) }
                            }
                        }
                        if let uncertain = vc.uncertain, uncertain != "none" {
                            kvRow("Largest Uncertainty", value: uncertain)
                        }
                    }
                }
            }
        }
        .padding(16)
        .macroCard(24)
        .accessibilityIdentifier("debug.depth.models")
    }

    // MARK: - Tab 2: Visual Prediction Inputs

    private func inputsTab(_ record: ScanDebugRecord) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            outcomeCard(record)

            if let photo = record.photoImage {
                photoInputsCard(record, photo: photo)
            }

            opticsCard(record)
            requestParametersCard(record)
        }
    }

    private func outcomeCard(_ record: ScanDebugRecord) -> some View {
        let outcome = record.outcome
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(verbatim: "Prediction Result")
                    .roundedFont(15.5, weight: .bold)
                Spacer()
                switch outcome.state {
                case .scanning:
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(verbatim: "In flight").roundedFont(12, weight: .semibold).foregroundStyle(MacroPalette.caption)
                    }
                case .succeeded:
                    statusBadge(outcome.processingTime.map { "\($0)s" } ?? "Done", tint: MacroPalette.protein)
                case .clarified:
                    statusBadge("Clarify", tint: MacroPalette.fat)
                case .failed(_, let code):
                    statusBadge(code ?? "Failed", tint: .red)
                case .localOnly:
                    statusBadge("Local Compare", tint: MacroPalette.carbs)
                }
            }

            switch outcome.state {
            case .scanning:
                Text(verbatim: "Waiting for \(record.endpointHost) response…")
                    .font(.subheadline)
                    .foregroundStyle(MacroPalette.caption)
            case .localOnly:
                Text(verbatim: "Loaded locally from Photos for on-device depth comparison. Nothing was uploaded.")
                    .font(.subheadline)
                    .foregroundStyle(MacroPalette.caption)
            case .succeeded:
                HStack(spacing: 8) {
                    miniStat("Calories", value: "\(outcome.calories ?? 0)")
                    miniStat("Protein", value: "\(outcome.protein ?? 0)g", color: MacroPalette.protein)
                    miniStat("Carbs", value: "\(outcome.carbs ?? 0)g", color: MacroPalette.carbs)
                    miniStat("Fat", value: "\(outcome.fat ?? 0)g", color: MacroPalette.fat)
                }

                if let ingGrams = outcome.ingredientGramsTotal {
                    HStack(spacing: 8) {
                        Image(systemName: "scalemass.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(MacroPalette.carbs)
                        let sumText = "\(Int(ingGrams.rounded())) g across \(outcome.ingredientCount) ingredients"
                        Text(verbatim: sumText)
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                if let model = outcome.modelUsed, !model.isEmpty {
                    kvRow("Model", value: model)
                }
                if let profile = outcome.profile, !profile.isEmpty {
                    kvRow("Profile", value: profile)
                }
                if !outcome.tools.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: "Tools Used")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(MacroPalette.caption)
                        flowChips(outcome.tools, tint: MacroPalette.carbs)
                    }
                }
            case .clarified(let prompt):
                Text(verbatim: prompt)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(MacroPalette.fat)
            case .failed(let message, _):
                Text(verbatim: message)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.red)
            }
        }
        .padding(16)
        .macroCard(24)
    }

    private func photoInputsCard(_ record: ScanDebugRecord, photo: UIImage) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(verbatim: record.outcome.state == .localOnly ? "Inspected Photo" : "Image Sent to Model")
                    .roundedFont(15.5, weight: .bold)
                Spacer()
                if let w = record.photoWidth, let h = record.photoHeight {
                    statusBadge("\(w)×\(h)", tint: MacroPalette.carbs)
                }
            }

            HStack(alignment: .top, spacing: 14) {
                Image(uiImage: photo)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 96, height: 96)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                    )

                VStack(alignment: .leading, spacing: 5) {
                    if let bytes = record.photoJPEGBytes {
                        kvRow(record.outcome.state == .localOnly ? "File Size" : "JPEG Size", value: formatBytes(bytes))
                    }
                    if let b64 = record.photoBase64Bytes {
                        kvRow("Base64 Wire", value: formatBytes(b64))
                    }
                    if let maxSide = record.maxSide {
                        kvRow("Max Side", value: "\(maxSide) px")
                    }
                    kvRow("Edit Clues", value: record.includeEditClues ? "Enabled" : "Off")
                }
                .frame(maxWidth: .infinity)
            }

            if !record.tileImages.isEmpty {
                Divider()
                HStack {
                    Text(verbatim: "4 Quadrant Tiles Sent")
                        .roundedFont(14, weight: .bold)
                    Spacer()
                    Text(verbatim: formatBytes(record.tilesTotalBase64Bytes) + " b64")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(MacroPalette.caption)
                }
                let labels = ["Top-Left", "Top-Right", "Bottom-Left", "Bottom-Right"]
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(Array(record.tileImages.prefix(4).enumerated()), id: \.offset) { idx, tile in
                        ZStack(alignment: .bottomLeading) {
                            Image(uiImage: tile)
                                .resizable()
                                .scaledToFill()
                                .frame(height: 86)
                                .frame(maxWidth: .infinity)
                                .clipped()
                            Text(verbatim: labels[idx])
                                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(.black.opacity(0.55), in: Capsule())
                                .padding(6)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
            } else if record.outcome.state != .localOnly {
                HStack(spacing: 6) {
                    Image(systemName: "square.grid.2x2")
                        .font(.caption)
                        .foregroundStyle(MacroPalette.caption)
                    Text(verbatim: record.mode == .fast ? "Quadrant tiles omitted in Fast mode" : "Quadrant tiles skipped (size budget or repeat)")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(MacroPalette.caption)
                }
            }
        }
        .padding(16)
        .macroCard(24)
    }

    private func opticsCard(_ record: ScanDebugRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(verbatim: "Camera Optics")
                    .roundedFont(15.5, weight: .bold)
                Spacer()
                if record.opticsSent {
                    statusBadge("Sent", tint: MacroPalette.protein)
                } else if record.optics != nil {
                    statusBadge(record.outcome.state == .localOnly ? "Used by DP2" : (record.mode == .fast ? "Omitted in Fast" : "Not sent"), tint: MacroPalette.carbs)
                } else {
                    statusBadge("Unavailable", tint: MacroPalette.caption)
                }
            }

            if let optics = record.optics {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    opticsBadge("35mm Eq", value: optics.equivalent35MM.map { "\($0) mm" } ?? "–")
                    opticsBadge("Focal", value: optics.focalMM.map { String(format: "%.1f mm", $0) } ?? "–")
                    opticsBadge("Aperture", value: optics.aperture.map { String(format: "ƒ/%.1f", $0) } ?? "–")
                    opticsBadge("Exposure", value: optics.exposureMS.map { String(format: "%.1f ms", $0) } ?? "–")
                    opticsBadge("ISO", value: optics.iso.map { "\($0)" } ?? "–")
                    opticsBadge("Flash", value: optics.flash.map { $0 ? "Fired" : "Off" } ?? "–")
                }
            } else {
                Text(verbatim: "No EXIF camera optics attached to this photo.")
                    .font(.system(size: 12.5, weight: .medium, design: .rounded))
                    .foregroundStyle(MacroPalette.caption)
            }
        }
        .padding(16)
        .macroCard(24)
    }

    private func requestParametersCard(_ record: ScanDebugRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: "Request Parameters & Context")
                .roundedFont(15.5, weight: .bold)

            VStack(spacing: 8) {
                kvRow("Endpoint", value: record.endpointHost)
                kvRow("Mode", value: "\(record.mode.label) (\(record.mode.rawValue))")
                kvRow("Selection", value: record.selection)
                kvRow("Locale", value: record.region.map { "\(record.language) · \($0)" } ?? record.language)
                kvRow("Access", value: record.authSummary)
                if let orient = record.exifOrientation {
                    kvRow("EXIF Orientation", value: "\(orient)")
                }
                if let barcode = record.barcode, !barcode.isEmpty {
                    kvRow("Barcode", value: barcode)
                }
                if let grams = record.componentGrams {
                    kvRow("Component Grams", value: "\(grams.formatted()) g")
                }
                if record.useSavedPortion {
                    kvRow("Saved Portion", value: "Reused locally")
                }
                if record.canClarify {
                    kvRow("Can Clarify", value: "Yes")
                }
            }

            if let desc = record.descriptionText, !desc.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "Description")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(MacroPalette.caption)
                    Text(verbatim: desc)
                        .font(.system(size: 13.5, weight: .medium, design: .rounded))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let hint = record.hintText, !hint.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "Correction Hint")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(MacroPalette.caption)
                    Text(verbatim: hint)
                        .font(.system(size: 13.5, weight: .medium, design: .rounded))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !record.homeDefaults.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: "Home Defaults")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(MacroPalette.caption)
                    flowChips(record.homeDefaults, tint: MacroPalette.protein)
                }
            }
        }
        .padding(16)
        .macroCard(24)
    }

    // MARK: - Tab 3: Formatted Redacted Wire Payload

    private func payloadTab(_ record: ScanDebugRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "POST /scan Payload")
                        .roundedFont(15.5, weight: .bold)
                    Text(verbatim: "Auth redacted · Blobs summarized")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(MacroPalette.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button {
                    UIPasteboard.general.string = record.redactedPayloadJSON
                    Haptics.success()
                    copiedPayload = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                        copiedPayload = false
                    }
                } label: {
                    Label(copiedPayload ? "Copied" : "Copy", systemImage: copiedPayload ? "checkmark" : "doc.on.doc")
                        .roundedFont(13, weight: .semibold)
                        .foregroundStyle(MacroPalette.actionInk)
                        .padding(.horizontal, 13)
                        .frame(minWidth: 94, minHeight: 34)
                        .background(MacroPalette.actionFill, in: Capsule())
                }
                .buttonStyle(ResponsivePress())
                .accessibilityIdentifier("debug.payload.copy")
            }

            ScrollView(.horizontal, showsIndicators: true) {
                Text(verbatim: record.redactedPayloadJSON)
                    .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.045), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityIdentifier("debug.payload.json")
        }
        .padding(16)
        .macroCard(24)
    }

    // MARK: - Shared UI Components

    private func statusBadge(_ text: String, tint: Color) -> some View {
        Text(verbatim: text)
            .font(.system(size: 11.5, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(tint.opacity(0.14), in: Capsule())
            .fixedSize()
    }

    private func metricTile(icon: String, color: Color, title: String, value: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(color)
                Text(verbatim: title)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(MacroPalette.caption)
                    .lineLimit(1)
            }
            Text(verbatim: value)
                .roundedFont(18, weight: .bold)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(verbatim: subtitle)
                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(MacroPalette.caption)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(13)
        .macroCard(18)
    }

    private func miniStat(_ label: String, value: String, color: Color = .primary) -> some View {
        VStack(spacing: 2) {
            Text(verbatim: value)
                .roundedFont(15, weight: .bold)
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(verbatim: label)
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .foregroundStyle(MacroPalette.caption)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .padding(.horizontal, 4)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    private func opticsBadge(_ label: String, value: String) -> some View {
        VStack(spacing: 3) {
            Text(verbatim: value)
                .roundedFont(14, weight: .bold)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(verbatim: label)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(MacroPalette.caption)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .padding(.horizontal, 6)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    private func kvRow(_ label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: label)
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(MacroPalette.caption)
            Spacer(minLength: 8)
            Text(verbatim: value)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
        }
    }

    private func flowChips(_ items: [String], tint: Color) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(items, id: \.self) { item in
                    Text(verbatim: item)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(tint.opacity(0.13), in: Capsule())
                }
            }
        }
    }

    // MARK: - Formatters

    private func formatCM(_ mm: Int) -> String {
        guard mm > 0 else { return "–" }
        return String(format: "%.1f cm", Double(mm) / 10.0)
    }

    private func formatBytes(_ bytes: Int) -> String {
        if bytes >= 1_048_576 {
            return String(format: "%.2f MB", Double(bytes) / 1_048_576.0)
        }
        return String(format: "%.1f KB", Double(bytes) / 1024.0)
    }

    private func sourceLabel(_ source: ScanSource) -> String {
        switch source {
        case .camera: return "Camera"
        case .gallery: return "Library"
        case .circle: return "Circle to Scan"
        case .barcode: return "Barcode"
        case .typed: return "Typed"
        case .edit: return "Correction"
        case .photo: return "Photo"
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .medium
        f.dateStyle = .none
        return f
    }()

    private static func timeString(_ date: Date) -> String {
        timeFormatter.string(from: date)
    }
}

private struct SplitWipeClip: Shape {
    var startFraction: CGFloat

    func path(in rect: CGRect) -> Path {
        let clamped = min(1, max(0, startFraction))
        let x = rect.width * clamped
        return Path(CGRect(x: x, y: 0, width: max(0, rect.width - x), height: rect.height))
    }
}
