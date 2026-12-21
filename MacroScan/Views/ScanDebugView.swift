import SwiftUI
import UIKit

/// Visual, TestFlight-only inspector showing the depth map, camera geometry,
/// on-device mass estimation, and every input going into a scan prediction.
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

    private enum DepthDisplayMode: String, CaseIterable, Identifiable {
        case lidar = "LiDAR"
        case meter = "80×60"
        case grid = "Server Grid"
        var id: String { rawValue }
    }

    @State private var activeRecordID: String
    @State private var selectedTab: DebugTab = .depth
    @State private var displayMode: DepthDisplayMode = .lidar
    @State private var overlayOpacity: Double = 0.58
    @State private var splitCompare: Bool = false
    @State private var splitPosition: CGFloat = 0.52
    @State private var showGridLines: Bool = true
    @State private var showCellValues: Bool = true
    @State private var showMeasuredBoxes: Bool = true
    @State private var probePoint: CGPoint? = nil
    @State private var copiedPayload = false

    init(recordID: String) {
        self.initialRecordID = recordID
        _activeRecordID = State(initialValue: recordID)
    }

    private var motion: AppMotion { AppMotion(reduceMotion) }

    private var record: ScanDebugRecord? {
        journal.debugRecord(for: activeRecordID) ?? journal.latestDebugRecord
    }

    private var availableModes: [DepthDisplayMode] {
        guard let record else { return [] }
        var modes: [DepthDisplayMode] = []
        if record.hiResHeatmapImage != nil {
            modes.append(.lidar)
            if record.depthHeatmapImage != nil {
                modes.append(.meter)
            }
        } else if record.depthHeatmapImage != nil {
            modes.append(.lidar)
        }
        if record.serverGrid != nil {
            modes.append(.grid)
        }
        return modes
    }

    var body: some View {
        NavigationStack {
            Group {
                if let record {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 16) {
                            statusBanner(record)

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
                        if !record.hasAnyDepthVisual {
                            selectedTab = .inputs
                        } else if !availableModes.contains(displayMode), let first = availableModes.first {
                            displayMode = first
                        }
                    }
                    .onChange(of: activeRecordID) { _ in
                        probePoint = nil
                        if !availableModes.contains(displayMode), let first = availableModes.first {
                            displayMode = first
                        }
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
                                            systemImage: id == activeRecordID ? "checkmark" : item.mode.symbolName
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
                }
                ToolbarItem(placement: .topBarTrailing) {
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
        .accessibilityIdentifier("debug.sheet")
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "cube.transparent")
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(MacroPalette.caption)
            Text(verbatim: "No scan captured yet")
                .roundedFont(18, weight: .bold)
            Text(verbatim: "Take a photo or log a meal to inspect its depth map and prediction inputs.")
                .font(.subheadline)
                .foregroundStyle(MacroPalette.caption)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 280)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Top Summary Banner

    private func statusBanner(_ record: ScanDebugRecord) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(record.mode.accentColor.opacity(0.14))
                Image(systemName: record.mode.symbolName)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(record.mode.accentColor)
            }
            .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: record.outcome.productName ?? "\(record.mode.label) Scan")
                        .roundedFont(16, weight: .bold)
                        .lineLimit(1)
                    if record.outcome.state == .scanning {
                        ProgressView().controlSize(.mini)
                    }
                }
                Text(verbatim: "\(record.mode.label) · \(sourceLabel(record.source)) · \(Self.timeString(record.capturedAt))")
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

    // MARK: - Tab 1: Interactive Depth Map & Geometry

    @ViewBuilder
    private func depthTab(_ record: ScanDebugRecord) -> some View {
        if record.uprightDepth != nil || record.serverGrid != nil {
            interactiveDepthCard(record)
            depthModelResultsCard(record)
            geometryMetricsCard(record)
        } else if let layers = record.relativeLayers {
            relativeLayersCard(record, layers: layers)
            depthModelResultsCard(record)
        } else {
            noDepthDiagnosticCard(record)
            depthModelResultsCard(record)
        }
    }

    private func interactiveDepthCard(_ record: ScanDebugRecord) -> some View {
        // Lock the entire canvas to the exact RGB photo pixel aspect ratio so
        // Photo, LiDAR depth, Server Grid, gridlines, and cell labels share
        // an identical (0, 0, W, H) optical coordinate frame with zero cropping.
        let canvasAspect: CGFloat = {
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
        }()

        let activeOverlayImage: UIImage? = {
            switch displayMode {
            case .lidar:
                return record.hiResHeatmapImage ?? record.depthHeatmapImage ?? record.serverGridHeatmapImage
            case .meter:
                return record.depthHeatmapImage ?? record.serverGridHeatmapImage
            case .grid:
                return record.serverGridHeatmapImage ?? record.depthHeatmapImage
            }
        }()

        let alignmentOK = (record.aspectDriftPercent ?? 0) < 0.5

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "Depth & LiDAR Overlay")
                        .roundedFont(16, weight: .bold)
                    Text(verbatim: record.depthStatusNote)
                        .font(.system(size: 12.5, weight: .medium, design: .rounded))
                        .foregroundStyle(MacroPalette.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 4) {
                    statusBadge(
                        record.serverGridSent ? "Sent" : "Local only",
                        tint: record.serverGridSent ? MacroPalette.protein : MacroPalette.fat
                    )
                    if let drift = record.aspectDriftPercent {
                        statusBadge(
                            alignmentOK ? "1:1 Aligned" : String(format: "Drift %.1f%%", drift),
                            tint: alignmentOK ? MacroPalette.carbs : .red
                        )
                    }
                }
            }

            // Layer & Compare toolbar
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(availableModes) { mode in
                        let selected = displayMode == mode
                        let title: String = {
                            if mode == .lidar {
                                if let hi = record.hiResDepth { return "LiDAR \(hi.width)×\(hi.height)" }
                                if let d = record.uprightDepth { return "LiDAR \(d.width)×\(d.height)" }
                            }
                            if mode == .grid, let g = record.serverGrid {
                                return "Grid \(g.columns)×\(g.rows)"
                            }
                            return mode.rawValue
                        }()
                        Button {
                            Haptics.tick()
                            withAnimation(motion.control) { displayMode = mode }
                        } label: {
                            Text(verbatim: title)
                                .roundedFont(12.5, weight: .semibold)
                                .foregroundStyle(selected ? MacroPalette.actionInk : .primary)
                                .padding(.horizontal, 12)
                                .frame(height: 32)
                                .background(
                                    Capsule().fill(selected ? MacroPalette.actionFill : Color.primary.opacity(0.07))
                                )
                        }
                        .buttonStyle(ResponsivePress())
                        .accessibilityIdentifier("debug.depth.mode.\(mode.rawValue.lowercased().replacingOccurrences(of: " ", with: "-"))")
                    }

                    if record.photoImage != nil {
                        Button {
                            Haptics.tick()
                            withAnimation(motion.control) { splitCompare.toggle() }
                        } label: {
                            Label("Split", systemImage: "rectangle.split.2x1")
                                .roundedFont(12.5, weight: .semibold)
                                .foregroundStyle(splitCompare ? MacroPalette.actionInk : .primary)
                                .padding(.horizontal, 11)
                                .frame(height: 32)
                                .background(
                                    Capsule().fill(splitCompare ? MacroPalette.actionFill : Color.primary.opacity(0.07))
                                )
                        }
                        .buttonStyle(ResponsivePress())
                        .accessibilityIdentifier("debug.depth.split")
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

                    if displayMode == .grid {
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

            // Pixel-locked Photo + Depth/Grid interactive canvas
            GeometryReader { geo in
                let size = geo.size
                let overlayAlpha = splitCompare ? max(overlayOpacity, 0.72) : overlayOpacity

                ZStack(alignment: .topLeading) {
                    Color.black

                    // Base RGB Photo — exact (0, 0, size.width, size.height) with ZERO crop
                    if let photo = record.photoImage {
                        Image(uiImage: photo)
                            .resizable()
                            .frame(width: size.width, height: size.height)
                    }

                    // Depth Heatmap + Grid + Labels group (pixel-locked to same rect; clipped in Split Wipe mode)
                    ZStack(alignment: .topLeading) {
                        if let heatImg = activeOverlayImage {
                            Image(uiImage: heatImg)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: size.width, height: size.height)
                                .opacity(overlayAlpha)
                        }

                        if displayMode == .grid, let grid = record.serverGrid {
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
                    }
                    .frame(width: size.width, height: size.height)
                    .clipShape(SplitWipeClip(startFraction: splitCompare ? splitPosition : 0))
                    .animation(nil, value: splitCompare)
                    .animation(nil, value: splitPosition)

                    // Server `measure_region` bounding boxes drawn pixel-exact in the same (0,0,W,H) frame
                    if showMeasuredBoxes, let regions = record.outcome.depthDebug?.measuredRegions, !regions.isEmpty {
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

                        if splitCompare {
                            // Clear visual clutter behind the wipe divider
                        } else if let norm = probePoint {
                            if let grid = record.serverGrid {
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

                            let px = norm.x * size.width
                            let py = norm.y * size.height
                            ZStack {
                                Circle()
                                    .strokeBorder(.white, lineWidth: 2)
                                    .background(Circle().fill(.black.opacity(0.28)))
                                    .frame(width: 24, height: 24)
                                Circle()
                                    .fill(.white)
                                    .frame(width: 4, height: 4)
                            }
                            .shadow(color: .black.opacity(0.55), radius: 3)
                            .position(x: px, y: py)
                            .allowsHitTesting(false)
                        }

                    // Split Wipe vertical divider + handle
                    if splitCompare {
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

                        // Corner labels ("Photo" left, "Depth" right)
                        HStack {
                            Text(verbatim: "Photo")
                                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.black.opacity(0.55), in: Capsule())
                            Spacer()
                            Text(verbatim: displayMode == .grid ? "Server Grid" : "LiDAR")
                                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.black.opacity(0.55), in: Capsule())
                        }
                        .padding(8)
                        .frame(width: size.width)
                        .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { location in
                    let nx = min(1, max(0, location.x / max(1, size.width)))
                    let ny = min(1, max(0, location.y / max(1, size.height)))
                    Haptics.tick()
                    probePoint = CGPoint(x: nx, y: ny)
                }
                .overlay {
                    if splitCompare {
                        Color.clear
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        splitPosition = min(1, max(0, value.location.x / max(1, size.width)))
                                    }
                            )
                    }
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
            .accessibilityHint("Tap or drag to inspect distance in millimetres")
            .accessibilityIdentifier("debug.depth.canvas")

            // Live tap/drag probe readout or gentle hint
            probeReadoutStrip(record)

            // Opacity blend slider (works for BOTH LiDAR overlay and Server Grid overlay!)
            if record.photoImage != nil {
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

    private func probeReadoutStrip(_ record: ScanDebugRecord) -> some View {
        Group {
            if let norm = probePoint {
                let hiSample = record.hiResDepth?.sample(normalizedX: norm.x, normalizedY: norm.y)
                let rawSample = record.uprightDepth?.sample(normalizedX: norm.x, normalizedY: norm.y)
                let primaryMM = hiSample?.mm ?? rawSample?.mm
                let gridSample: (col: Int, row: Int, mm: Int)? = record.serverGrid.map { grid in
                    let c = min(grid.columns - 1, max(0, Int((norm.x * CGFloat(grid.columns)).rounded(.down))))
                    let r = min(grid.rows - 1, max(0, Int((norm.y * CGFloat(grid.rows)).rounded(.down))))
                    return (c, r, grid.zMM[r * grid.columns + c])
                }
                let baseMM = record.portionDiagnostics?.geometry.baseMM

                HStack(spacing: 10) {
                    Image(systemName: "scope")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(MacroPalette.flame)

                    VStack(alignment: .leading, spacing: 2) {
                        if let mm = primaryMM {
                            let reliefText: String = baseMM.map { base in
                                let diff = Int((base - mm).rounded())
                                return " · \(diff >= 0 ? "+" : "")\(diff) mm relief"
                            } ?? ""
                            Text(verbatim: "\(Int(mm.rounded())) mm (\(String(format: "%.1f", mm / 10)) cm)\(reliefText)")
                                .roundedFont(13.5, weight: .bold)
                                .monospacedDigit()
                        } else if let gs = gridSample, gs.mm > 0 {
                            Text(verbatim: "\(gs.mm) mm (\(String(format: "%.1f", Double(gs.mm) / 10)) cm)")
                                .roundedFont(13.5, weight: .bold)
                                .monospacedDigit()
                        } else {
                            Text(verbatim: "Missing depth at this point")
                                .roundedFont(13.5, weight: .bold)
                                .foregroundStyle(MacroPalette.fat)
                        }

                        var subParts: [String] = []
                        let _ = {
                            if let raw = rawSample {
                                subParts.append("80×60 [\(raw.col),\(raw.row)]: \(raw.mm.map { "\(Int($0.rounded())) mm" } ?? "–")")
                            }
                            if let gs = gridSample {
                                subParts.append("Grid [\(gs.col),\(gs.row)]: \(gs.mm > 0 ? "\(gs.mm) mm" : "missing")")
                            }
                        }()
                        Text(verbatim: subParts.joined(separator: "  ·  "))
                            .font(.system(size: 11.5, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(MacroPalette.caption)
                    }

                    Spacer(minLength: 4)

                    Button {
                        Haptics.tick()
                        probePoint = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(MacroPalette.caption)
                    }
                    .accessibilityLabel("Clear probe")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("debug.depth.probe")
            } else {
                HStack(spacing: 6) {
                    Image(systemName: splitCompare ? "arrow.left.and.right" : "hand.tap")
                        .font(.caption.weight(.semibold))
                    Text(verbatim: splitCompare
                         ? "Drag or tap left/right across the photo to compare alignment"
                         : "Tap anywhere on the image to inspect exact LiDAR & server grid mm")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                }
                .foregroundStyle(MacroPalette.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
            }
        }
    }

    private func depthLegendBar(_ record: ScanDebugRecord) -> some View {
        let lowMM: Int
        let medMM: Int
        let highMM: Int
        if let depth = record.uprightDepth {
            lowMM = Int(depth.p05MM.rounded())
            medMM = Int(depth.medianMM.rounded())
            highMM = Int(depth.p95MM.rounded())
        } else if let grid = record.serverGrid {
            let valid = grid.zMM.filter { $0 > 0 }.sorted()
            lowMM = valid.first ?? 0
            medMM = valid.isEmpty ? 0 : valid[valid.count / 2]
            highMM = valid.last ?? 0
        } else {
            lowMM = 0; medMM = 0; highMM = 0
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
                Text(verbatim: "Near \(formatCM(lowMM))")
                Spacer()
                Text(verbatim: "Median \(formatCM(medMM))")
                Spacer()
                Text(verbatim: "Far \(formatCM(highMM))")
            }
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(MacroPalette.caption)
        }
    }

    private func relativeLayersCard(_ record: ScanDebugRecord, layers: [String]) -> some View {
        let photoAspect: CGFloat = {
            if let w = record.photoWidth, let h = record.photoHeight, w > 0, h > 0 {
                return CGFloat(w) / CGFloat(h)
            }
            if let img = record.photoImage, img.size.height > 0 {
                return img.size.width / img.size.height
            }
            return 0.75
        }()

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "Relative Depth Layers (4×4)")
                        .roundedFont(16, weight: .bold)
                    Text(verbatim: record.depthStatusNote)
                        .font(.system(size: 12.5, weight: .medium, design: .rounded))
                        .foregroundStyle(MacroPalette.caption)
                }
                Spacer(minLength: 8)
                statusBadge(
                    record.relativeLayersSent ? "Sent" : "Not sent",
                    tint: record.relativeLayersSent ? MacroPalette.protein : MacroPalette.caption
                )
            }

            // Pixel-locked 4×4 grid with zero outer padding so every tile matches exact 25% boundaries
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
            .frame(maxHeight: 380)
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
                    Text(verbatim: "No Depth Map Captured")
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

            Text(verbatim: "Tip: Use Food mode at 1× zoom with Flash Off on a LiDAR iPhone, or choose a Portrait/LiDAR photo from Photos.")
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(MacroPalette.caption)
        }
        .padding(16)
        .macroCard(24)
    }

    private func geometryMetricsCard(_ record: ScanDebugRecord) -> some View {
        let geo = record.portionDiagnostics?.geometry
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
        let tiltSub = geo?.tiltRatio.map { $0 < 0.16 ? "Level OK" : "Too steep" } ?? "Max ~9.1°"
        let fovText = fov.map { "\($0.x)° × \($0.y)°" } ?? "–"
        let fovSub = grid.map { String(format: "fx %.1f · fy %.1f", $0.fx, $0.fy) } ?? "No server grid"
        let pitchText = geo?.pitchMM.map { String(format: "%.1f mm", $0) } ?? "–"
        let covText = depth.map { "\($0.coveragePercent)%" } ?? (geo.map { "\($0.coveragePercent)%" } ?? "–")
        let covSub = grid.map { "\($0.validCellCount)/192 cells" } ?? (depth.map { "\($0.validCount)/\($0.totalCount) px" } ?? "–")

        return VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: "Surface & Camera Geometry")
                .roundedFont(15, weight: .bold)
                .padding(.horizontal, 4)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                metricTile(icon: "ruler", color: MacroPalette.carbs, title: "Distance", value: medianText, subtitle: rangeText)
                metricTile(icon: "arrow.up.and.down", color: MacroPalette.protein, title: "Food Relief", value: reliefText, subtitle: baseText)
                metricTile(icon: "angle", color: (geo?.tiltRatio ?? 0) < 0.16 ? MacroPalette.protein : MacroPalette.fat, title: "Camera Tilt", value: tiltText, subtitle: tiltSub)
                metricTile(icon: "camera.metering.center.weighted", color: MacroPalette.carbs, title: "Field of View", value: fovText, subtitle: fovSub)
                metricTile(icon: "square.grid.3x3", color: .primary, title: "Pixel Pitch", value: pitchText, subtitle: "Valid 5.0–8.5 mm")
                metricTile(icon: "checkmark.seal", color: MacroPalette.protein, title: "Depth Coverage", value: covText, subtitle: covSub)
            }
        }
    }

    private func depthModelResultsCard(_ record: ScanDebugRecord) -> some View {
        let diag = record.portionDiagnostics
        let server = record.outcome.depthDebug
        let finalGrams = record.outcome.ingredientGramsTotal

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "Depth Model Results")
                        .roundedFont(16, weight: .bold)
                    Text(verbatim: "On-device mass model & server depth measurements")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(MacroPalette.caption)
                }
                Spacer(minLength: 8)
                if let sent = record.portionGramsSent {
                    statusBadge("\(sent) g", tint: MacroPalette.protein)
                } else if let regions = server?.measuredRegions, !regions.isEmpty {
                    statusBadge("\(regions.count) \(regions.count == 1 ? "box" : "boxes")", tint: MacroPalette.carbs)
                } else {
                    statusBadge("No mass hint", tint: MacroPalette.caption)
                }
            }

            // 1. On-Device Depth + Vision Mass Model (MealMass linear + CameraMassKernel RBF)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("On-Device Mass Model", systemImage: "cpu")
                        .roundedFont(13.5, weight: .bold)
                    Spacer()
                    Text(verbatim: "PortionMeter + Kernel")
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .foregroundStyle(MacroPalette.caption)
                }

                if diag?.linearBaselineGrams != nil || record.portionGramsSent != nil || finalGrams != nil {
                    HStack(spacing: 8) {
                        miniStat(
                            "Linear",
                            value: diag?.linearRawGrams.map { "\(Int($0.rounded()))g" }
                                ?? diag?.linearBaselineGrams.map { "\($0)g" }
                                ?? "–",
                            color: .primary
                        )
                        miniStat(
                            "Kernel",
                            value: diag?.kernel?.rawGrams.map { "\(Int($0.rounded()))g" }
                                ?? diag?.grams.map { "\($0)g" }
                                ?? "–",
                            color: diag?.kernel?.applied == true ? MacroPalette.carbs : .primary
                        )
                        miniStat(
                            "Sent Hint",
                            value: record.portionGramsSent.map { "\($0)g" } ?? "–",
                            color: record.portionGramsSent != nil ? MacroPalette.protein : MacroPalette.caption
                        )
                        miniStat(
                            "Final AI",
                            value: finalGrams.map { "\(Int($0.rounded()))g" } ?? "–",
                            color: MacroPalette.flame
                        )
                    }
                }

                if let diag {
                    VStack(spacing: 0) {
                        pipelineRow(
                            label: "Geometry (52 features)",
                            value: diag.geometry.features != nil ? "Passed" : (diag.geometry.rejectionReason ?? "Failed"),
                            ok: diag.geometry.features != nil
                        )
                        Divider()
                        pipelineRow(
                            label: "Vision Similarity",
                            value: diag.visionSimilarity.map { String(format: "%.2f (min 0.55)", $0) } ?? "Skipped",
                            ok: (diag.visionSimilarity ?? 0) >= 0.55
                        )
                        if let raw = diag.linearRawGrams, let rounded = diag.linearBaselineGrams {
                            Divider()
                            pipelineRow(
                                label: "Linear Model (MealMass)",
                                value: String(format: "%.0f g → %d g", raw, rounded),
                                ok: true
                            )
                        }
                        if let kernel = diag.kernel {
                            Divider()
                            pipelineRow(
                                label: "RBF Kernel Refinement",
                                value: kernel.applied
                                    ? String(format: "%.0f g → %d g (d=%.2f, v=%.2f)", kernel.rawGrams ?? Double(kernel.grams), kernel.grams, kernel.depthMatch, kernel.visionMatch)
                                    : "Kept \(kernel.grams) g (\(kernel.skipReason ?? "skipped"))",
                                ok: kernel.applied
                            )
                        }
                    }
                    .padding(.horizontal, 12)
                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }

                if let reason = record.portionOmitReason {
                    HStack(spacing: 8) {
                        Image(systemName: "minus.circle")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(MacroPalette.fat)
                        Text(verbatim: reason)
                            .font(.system(size: 12.5, weight: .medium, design: .rounded))
                            .foregroundStyle(MacroPalette.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            // 2. Fast Mode Depth Reconciliation (reconcileMass)
            if let rec = server?.reconcile {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Fast Depth Reconciliation", systemImage: "slider.horizontal.3")
                            .roundedFont(13.5, weight: .bold)
                        Spacer()
                        statusBadge(rec.applied ? "Applied" : "Unchanged", tint: rec.applied ? MacroPalette.protein : MacroPalette.caption)
                    }
                    HStack(spacing: 8) {
                        miniStat("RGB Only", value: rec.rgbGrams.map { "\(Int($0.rounded()))g" } ?? "–")
                        miniStat("Depth Model", value: rec.cameraGrams.map { "\($0)g" } ?? "–", color: MacroPalette.carbs)
                        miniStat("Reconciled", value: rec.adjustedGrams.map { "\(Int($0.rounded()))g" } ?? "–", color: rec.applied ? MacroPalette.protein : .primary)
                    }
                    if rec.applied, let c0 = rec.rgbCalories, let c1 = rec.adjustedCalories {
                        let delta = Int((c1 - c0).rounded())
                        Text(verbatim: "Calories adjusted: \(Int(c0.rounded())) → \(Int(c1.rounded())) kcal (\(delta >= 0 ? "+" : "")\(delta))")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(MacroPalette.caption)
                    }
                }
            }

            // 3. Server measure_region 3D Geometry Results
            if let server {
                let regions = server.measuredRegions ?? []
                if !regions.isEmpty || server.depthToolOffered == true {
                    Divider()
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

                // 4. Independent Portion Cross-Check Model (visualCheck)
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
            // Outcome comparison card
            outcomeCard(record)

            // Photo & Quadrant Tiles
            if let photo = record.photoImage {
                photoInputsCard(record, photo: photo)
            }

            // Camera Optics EXIF strip
            opticsCard(record)

            // Request Parameters & Context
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
                }
            }

            switch outcome.state {
            case .scanning:
                Text(verbatim: "Waiting for \(record.endpointHost) response…")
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
                        if let hint = record.portionGramsSent {
                            let delta = Int(ingGrams.rounded()) - hint
                            Text(verbatim: "\(sumText)  (vs \(hint) g hint: \(delta >= 0 ? "+" : "")\(delta) g)")
                                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                        } else {
                            Text(verbatim: sumText)
                                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                        }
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
                Text(verbatim: "Image Sent to Model")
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
                        kvRow("JPEG Size", value: formatBytes(bytes))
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
            } else {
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
                    statusBadge(record.mode == .fast ? "Omitted in Fast" : "Not sent", tint: MacroPalette.fat)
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
                Text(verbatim: "No EXIF camera optics attached to this scan.")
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

    private func pipelineRow(label: String, value: String, ok: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: ok ? "checkmark.circle.fill" : "minus.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(ok ? MacroPalette.protein : MacroPalette.caption)
            Text(verbatim: label)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(.primary)
            Spacer(minLength: 6)
            Text(verbatim: value)
                .font(.system(size: 12.5, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(MacroPalette.caption)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 10)
    }

    private func miniStat(_ label: String, value: String, color: Color = .primary) -> some View {
        VStack(spacing: 2) {
            Text(verbatim: value)
                .roundedFont(16, weight: .bold)
                .monospacedDigit()
                .foregroundStyle(color)
            Text(verbatim: label)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(MacroPalette.caption)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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
