import SwiftUI
import UIKit

// MARK: - Polygon Stroke Model

enum CircleMaskKind: String, CaseIterable, Identifiable {
    case include = "Include"
    case exclude = "Exclude"

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .include: return "Include"
        case .exclude: return "Exclude"
        }
    }

    var strokeColor: Color {
        switch self {
        case .include: return MacroPalette.protein
        case .exclude: return Color.red
        }
    }

    var symbolName: String {
        switch self {
        case .include: return "plus.circle.fill"
        case .exclude: return "minus.circle.fill"
        }
    }
}

struct NormalizedPolygon: Identifiable {
    let id = UUID()
    let kind: CircleMaskKind
    /// Points normalized to 0...1 relative to the rendered image bounds.
    var points: [CGPoint]
}

// MARK: - Circle To Scan View

struct CircleToScanView: View {
    let image: UIImage
    let onSubmit: (_ flattenedBase64: String, _ selection: String) -> Void
    let onCancel: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var maskNS
    private var motion: AppMotion { AppMotion(reduceMotion) }
    @State private var normalizedImage: UIImage
    @State private var activeKind: CircleMaskKind = .include
    @State private var polygons: [NormalizedPolygon] = []
    @State private var draftPoints: [CGPoint] = []
    @State private var isFlattening = false
    @State private var canceled = false

    private static let charcoalColor = Color(red: 0x16 / 255.0, green: 0x16 / 255.0, blue: 0x18 / 255.0)
    private static let charcoalUIColor = UIColor(red: 0x16 / 255.0, green: 0x16 / 255.0, blue: 0x18 / 255.0, alpha: 1.0)

    init(
        image: UIImage,
        onSubmit: @escaping (_ flattenedBase64: String, _ selection: String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.image = image
        self.onSubmit = onSubmit
        self.onCancel = onCancel
        _normalizedImage = State(initialValue: Self.normalizeOrientation(image))
    }

    private var hasIncludePolygons: Bool {
        polygons.contains { $0.kind == .include && $0.points.count >= 3 }
    }

    private var hasExcludePolygons: Bool {
        polygons.contains { $0.kind == .exclude && $0.points.count >= 3 }
    }

    private var selectionSummary: String {
        if hasIncludePolygons && hasExcludePolygons {
            return String(localized: "Analyzing circled items minus excluded areas")
        } else if hasIncludePolygons {
            return String(localized: "Only circled food will be analyzed")
        } else if hasExcludePolygons {
            return String(localized: "Red areas will be hidden from analysis")
        } else {
            return String(localized: "Circle food to include, or switch to Exclude")
        }
    }

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.06, blue: 0.07)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topHeader
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                    .padding(.bottom, 10)

                // Interactive Photo + Polygon Drawing Canvas
                GeometryReader { geo in
                    let fitRect = aspectFitRect(imageSize: normalizedImage.size, in: geo.size)

                    ZStack {
                        Image(uiImage: normalizedImage)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: fitRect.width, height: fitRect.height)
                            .position(x: fitRect.midX, y: fitRect.midY)

                        Canvas { context, _ in
                            drawPolygons(in: &context, imageRect: fitRect)
                        }
                        .allowsHitTesting(false)
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard fitRect.width > 1, fitRect.height > 1 else { return }
                                let pt = normalizePoint(value.location, in: fitRect)
                                if let last = draftPoints.last {
                                    let dx = (pt.x - last.x) * fitRect.width
                                    let dy = (pt.y - last.y) * fitRect.height
                                    if hypot(dx, dy) >= 4 {
                                        draftPoints.append(pt)
                                    }
                                } else {
                                    draftPoints = [pt]
                                }
                            }
                            .onEnded { _ in
                                if draftPoints.count >= 3 {
                                    polygons.append(NormalizedPolygon(kind: activeKind, points: draftPoints))
                                    Haptics.selection()
                                }
                                draftPoints = []
                            }
                    )
                }
                .padding(.horizontal, 12)

                // Subtle live status caption
                Text(selectionSummary)
                    .roundedFont(13, weight: .medium)
                    .foregroundStyle(.white.opacity(0.76))
                    .padding(.top, 12)
                    .padding(.bottom, 10)
                    .contentTransition(.opacity)
                    .animation(motion.fade, value: selectionSummary)

                bottomControlPill
                    .padding(.horizontal, 16)
                    .padding(.bottom, 22)
            }

            if isFlattening {
                ZStack {
                    Color.black.opacity(0.45).ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(1.2)
                        Text("Preparing selection…")
                            .roundedFont(14, weight: .semibold)
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
                    .macroGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
            }
        }
        .animation(motion.fade, value: isFlattening)
        .preferredColorScheme(.dark)
    }

    // MARK: - Top Liquid Glass Header

    private var topHeader: some View {
        MacroGlassContainer(spacing: 10) {
            HStack {
                Button {
                    Haptics.selection()
                    canceled = true
                    onCancel()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .macroGlass(in: Circle(), interactive: true)
                }
                .buttonStyle(ResponsivePress())
                .accessibilityLabel("Cancel Circle to Scan")

                Spacer()

                HStack(spacing: 7) {
                    Image(systemName: "lasso")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(MacroPalette.protein)
                    Text("Circle to Scan")
                        .roundedFont(16, weight: .bold)
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 16)
                .frame(height: 44)
                .macroGlass(in: Capsule())

                Spacer()

                Button {
                    confirmSelection()
                } label: {
                    Image(systemName: "checkmark")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(Color.white))
                }
                .buttonStyle(ResponsivePress())
                .disabled(isFlattening)
                .accessibilityLabel("Confirm Selection")
            }
        }
    }

    // MARK: - Bottom Liquid Glass Control Pill

    private var bottomControlPill: some View {
        HStack(spacing: 6) {
            // Include button
            modeButton(for: .include)

            // Exclude button
            modeButton(for: .exclude)

            Rectangle()
                .fill(Color.white.opacity(0.18))
                .frame(width: 1, height: 22)
                .padding(.horizontal, 2)

            // Undo
            Button {
                guard !polygons.isEmpty else { return }
                Haptics.selection()
                polygons.removeLast()
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(polygons.isEmpty ? 0.3 : 0.92))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(ResponsivePress())
            .disabled(polygons.isEmpty)
            .accessibilityLabel("Undo Last Stroke")

            // Clear
            Button {
                guard !polygons.isEmpty else { return }
                Haptics.impact(.light)
                polygons.removeAll()
                draftPoints.removeAll()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(polygons.isEmpty ? 0.3 : 0.92))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(ResponsivePress())
            .disabled(polygons.isEmpty)
            .accessibilityLabel("Clear All Strokes")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .macroGlass(in: Capsule())
    }

    private func modeButton(for kind: CircleMaskKind) -> some View {
        let selected = activeKind == kind
        return Button {
            Haptics.selection()
            withAnimation(motion.control) {
                activeKind = kind
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: kind.symbolName)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(selected ? .black : kind.strokeColor)
                Text(kind.title)
                    .roundedFont(13, weight: .bold)
                    .foregroundStyle(selected ? .black : .white)
            }
            .padding(.horizontal, 14)
            .frame(height: 38)
            .background {
                if selected {
                    Capsule().fill(.white)
                        .matchedGeometryEffect(id: "mask", in: maskNS)
                }
            }
        }
        .buttonStyle(ResponsivePress())
    }

    // MARK: - Canvas Drawing

    private func drawPolygons(in context: inout GraphicsContext, imageRect: CGRect) {
        let includePolys = polygons.filter { $0.kind == .include && $0.points.count >= 3 }
        let excludePolys = polygons.filter { $0.kind == .exclude && $0.points.count >= 3 }

        // Dim areas outside Include polygons so the user clearly previews what will be kept
        if !includePolys.isEmpty {
            // Clear each included region from a separate dimming layer so
            // overlaps stay visible regardless of which way they were drawn.
            context.drawLayer { layer in
                layer.fill(Path(imageRect), with: .color(Self.charcoalColor.opacity(0.62)))
                layer.blendMode = .destinationOut
                for poly in includePolys {
                    layer.fill(swiftUIPath(from: poly.points, in: imageRect, closed: true), with: .color(.white))
                }
            }
        }

        // Draw completed Include strokes
        for poly in includePolys {
            let path = swiftUIPath(from: poly.points, in: imageRect, closed: true)
            context.stroke(path, with: .color(.white.opacity(0.95)), style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
            context.stroke(path, with: .color(MacroPalette.protein), style: StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round))
        }

        // Draw completed Exclude masks
        for poly in excludePolys {
            let path = swiftUIPath(from: poly.points, in: imageRect, closed: true)
            context.fill(path, with: .color(Self.charcoalColor.opacity(0.76)))
            context.fill(path, with: .color(Color.red.opacity(0.24)))
            context.stroke(path, with: .color(Color.red), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
        }

        // Draw active in-progress stroke
        if draftPoints.count >= 2 {
            let livePath = swiftUIPath(from: draftPoints, in: imageRect, closed: false)
            let dashStyle = StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round, dash: [8, 6])
            context.stroke(livePath, with: .color(activeKind == .include ? .white : Color.red), style: dashStyle)
        }
    }

    private func swiftUIPath(from normalizedPoints: [CGPoint], in rect: CGRect, closed: Bool) -> Path {
        var path = Path()
        guard let first = normalizedPoints.first else { return path }
        path.move(to: denormalizePoint(first, in: rect))
        for pt in normalizedPoints.dropFirst() {
            path.addLine(to: denormalizePoint(pt, in: rect))
        }
        if closed {
            path.closeSubpath()
        }
        return path
    }

    // MARK: - Coordinate Helpers

    private func aspectFitRect(imageSize: CGSize, in containerSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else {
            return .zero
        }
        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(
            x: (containerSize.width - w) / 2.0,
            y: (containerSize.height - h) / 2.0,
            width: w,
            height: h
        )
    }

    private func normalizePoint(_ point: CGPoint, in rect: CGRect) -> CGPoint {
        let nx = min(max((point.x - rect.minX) / rect.width, 0), 1)
        let ny = min(max((point.y - rect.minY) / rect.height, 0), 1)
        return CGPoint(x: nx, y: ny)
    }

    private func denormalizePoint(_ normalized: CGPoint, in rect: CGRect) -> CGPoint {
        CGPoint(
            x: rect.minX + normalized.x * rect.width,
            y: rect.minY + normalized.y * rect.height
        )
    }

    // MARK: - Flattening & Submission

    private func confirmSelection() {
        guard !isFlattening else { return }
        Haptics.play(.settle)
        isFlattening = true

        let source = normalizedImage
        let snapshot = polygons
        let includes = snapshot.filter { $0.kind == .include && $0.points.count >= 3 }
        let excludes = snapshot.filter { $0.kind == .exclude && $0.points.count >= 3 }

        let selection: String = switch (!includes.isEmpty, !excludes.isEmpty) {
        case (true, true): "exclude+include"
        case (true, false): "include"
        case (false, true): "exclude"
        case (false, false): "all"
        }

        Task.detached(priority: .userInitiated) {
            let flattenedBase64 = Self.renderFlattenedJPEG(
                image: source,
                includes: includes,
                excludes: excludes
            )
            await MainActor.run {
                isFlattening = false
                guard !canceled else { return }
                if let flattenedBase64 {
                    onSubmit(flattenedBase64, selection)
                } else {
                    onCancel()
                }
            }
        }
    }

    nonisolated static func renderFlattenedJPEG(
        image: UIImage,
        includes: [NormalizedPolygon],
        excludes: [NormalizedPolygon]
    ) -> String? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }

        let maxSide: CGFloat = 1280
        let scale = min(1.0, maxSide / max(size.width, size.height))
        let targetSize = CGSize(width: max(1, floor(size.width * scale)), height: max(1, floor(size.height * scale)))
        let canvasRect = CGRect(origin: .zero, size: targetSize)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true

        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let rendered = renderer.image { ctx in
            let cg = ctx.cgContext

            if !includes.isEmpty {
                // Fill everything with solid charcoal #161618, then clip to Include polygons
                charcoalUIColor.setFill()
                cg.fill(canvasRect)

                // Nonzero winding cancels the intersection of clockwise
                // and counterclockwise strokes. Clip each region separately.
                for poly in includes {
                    cg.saveGState()
                    bezierPath(from: poly.points, in: targetSize).addClip()
                    image.draw(in: canvasRect)
                    cg.restoreGState()
                }
            } else {
                image.draw(in: canvasRect)
            }

            if !excludes.isEmpty {
                charcoalUIColor.setFill()
                for poly in excludes {
                    bezierPath(from: poly.points, in: targetSize).fill()
                }
            }
        }

        return MacroScanAPI.prepareJPEG(from: rendered, maxSide: maxSide)
    }

    private nonisolated static func bezierPath(from normalizedPoints: [CGPoint], in size: CGSize) -> UIBezierPath {
        let path = UIBezierPath()
        guard let first = normalizedPoints.first else { return path }
        path.move(to: CGPoint(x: first.x * size.width, y: first.y * size.height))
        for pt in normalizedPoints.dropFirst() {
            path.addLine(to: CGPoint(x: pt.x * size.width, y: pt.y * size.height))
        }
        path.close()
        return path
    }

    private nonisolated static func normalizeOrientation(_ image: UIImage) -> UIImage {
        if image.imageOrientation == .up { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }
}
