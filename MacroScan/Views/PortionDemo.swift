import SwiftUI

// Local, illustrative nutrition for the SharedPlate photo only. The viewer's
// 402 x 402 region map has one byte per pixel: 0 for background, six ingredient
// IDs per taco (tortilla, chicken, avocado, tomato, onion, cilantro), 19 for lime.
struct TacoSelection {
    static let centers: [CGFloat] = [104, 200, 298]
    static let side = 402
    private static let regions = [UInt8](NSDataAsset(name: "SharedPlateRegions")?.data ?? Data())
    private static let totals = regions.reduce(into: [Int](repeating: 0, count: 20)) { $0[Int($1)] += 1 }
    private static let nutrients: [SIMD4<Double>] = [
        [82, 2, 14, 2], [88, 11.3, 0, 3.9], [32, 0.4, 1.6, 3.1], [5, 0.2, 0.9, 0],
        [2, 0.06, 0.42, 0], [1, 0.04, 0.08, 0], [4, 0.1, 1.3, 0]
    ]
    // A selection owns exactly one food. A freehand sample can select any
    // fraction of its ingredients, but can never add a second food.
    let item: Int
    let path: Path
    private var sample: [Int]?
    var isFreehand: Bool { sample != nil }
    private var counts: [Int] { sample ?? Self.totals }

    private static func ids(for item: Int) -> Range<Int> {
        (1 + item * 6)..<min(7 + item * 6, 20)
    }

    var amounts: SIMD4<Double> {
        var value = SIMD4<Double>.zero
        for i in Self.ids(for: item) where counts[i] > 0 {
            value += Self.nutrients[i == 19 ? 6 : (i - 1) % 6] * (Double(counts[i]) / Double(Self.totals[i]))
        }
        return value
    }

    static let example = preset(1)

    // Hand-placed pen samples in the photo's coordinate space. Trace each with
    // the same smoothing as a finger stroke and let the pen overrun the join.
    private static let loops: [Path] = [
        loop([
            (86, 107), (108, 97), (126, 103), (145, 121), (154, 149), (159, 194),
            (157, 232), (146, 275), (126, 290), (104, 297), (81, 287), (58, 261),
            (42, 232), (34, 191), (43, 153), (57, 132), (71, 116), (95, 105),
            (118, 107),
        ]),
        loop([
            (225, 109), (206, 98), (180, 105), (156, 129), (147, 151), (140, 186),
            (145, 233), (156, 264), (182, 293), (203, 301), (221, 294), (241, 272),
            (255, 229), (258, 199), (254, 166), (244, 133), (230, 114), (216, 107),
            (194, 106),
        ]),
        loop([
            (346, 238), (336, 266), (310, 287), (287, 296), (265, 288), (246, 263),
            (241, 221), (242, 177), (250, 139), (268, 116), (283, 108), (301, 103),
            (319, 108), (346, 130), (358, 154), (364, 192), (357, 227), (341, 256),
            (323, 270),
        ]),
        loop([
            (185, 310), (200, 297), (237, 279), (257, 277), (270, 285), (272, 309),
            (259, 331), (241, 344), (213, 350), (194, 344), (181, 332), (181, 318),
            (193, 301), (213, 294),
        ]),
    ]

    private static func loop(_ points: [(CGFloat, CGFloat)]) -> Path {
        trace(points.map { CGPoint(x: $0.0, y: $0.1) }, closed: false)
    }

    // Tight food contours are only used for trimming a multi-food gesture.
    private static let outlines: [Path] = [
        Path { p in
            p.move(to: .init(x: 139, y: 111))
            p.addCurve(to: .init(x: 39, y: 195), control1: .init(x: 96, y: 95), control2: .init(x: 44, y: 130))
            p.addCurve(to: .init(x: 138, y: 288), control1: .init(x: 34, y: 259), control2: .init(x: 79, y: 304))
            p.addCurve(to: .init(x: 152, y: 222), control1: .init(x: 161, y: 283), control2: .init(x: 158, y: 256))
            p.addCurve(to: .init(x: 139, y: 111), control1: .init(x: 146, y: 181), control2: .init(x: 165, y: 124))
        },
        Path { p in
            p.move(to: .init(x: 205, y: 110))
            p.addCurve(to: .init(x: 154, y: 198), control1: .init(x: 155, y: 106), control2: .init(x: 150, y: 143))
            p.addCurve(to: .init(x: 197, y: 294), control1: .init(x: 155, y: 246), control2: .init(x: 157, y: 293))
            p.addCurve(to: .init(x: 250, y: 199), control1: .init(x: 244, y: 294), control2: .init(x: 250, y: 251))
            p.addCurve(to: .init(x: 205, y: 110), control1: .init(x: 250, y: 151), control2: .init(x: 248, y: 109))
        },
        Path { p in
            p.move(to: .init(x: 269, y: 111))
            p.addCurve(to: .init(x: 246, y: 195), control1: .init(x: 250, y: 115), control2: .init(x: 241, y: 136))
            p.addCurve(to: .init(x: 272, y: 289), control1: .init(x: 250, y: 239), control2: .init(x: 233, y: 282))
            p.addCurve(to: .init(x: 353, y: 155), control1: .init(x: 335, y: 298), control2: .init(x: 384, y: 213))
            p.addCurve(to: .init(x: 269, y: 111), control1: .init(x: 333, y: 115), control2: .init(x: 289, y: 106))
        },
        Path { p in
            p.move(to: .init(x: 187, y: 315))
            p.addQuadCurve(to: .init(x: 255, y: 280), control: .init(x: 222, y: 303))
            p.addCurve(to: .init(x: 187, y: 315), control1: .init(x: 290, y: 327), control2: .init(x: 207, y: 369))
        }
    ]

    static func item(at point: CGPoint) -> Int? {
        let x = Int(point.x), y = Int(point.y)
        guard (0..<side).contains(x), (0..<side).contains(y), regions.count == side * side else { return nil }
        let id = Int(regions[y * side + x])
        return id == 0 ? nil : (id - 1) / 6
    }

    static func preset(_ item: Int) -> Self {
        Self(item: item, path: loops[item])
    }

    // Use the same quadratic segments under the finger and in the finished selection.
    static func trace(_ points: [CGPoint], closed: Bool) -> Path {
        guard let first = points.first, let last = points.last else { return Path() }
        func middle(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        }
        var path = Path()
        path.move(to: closed ? middle(last, first) : first)
        for (previous, point) in zip(points, points.dropFirst()) {
            path.addQuadCurve(to: middle(previous, point), control: previous)
        }
        if closed {
            path.addQuadCurve(to: middle(last, first), control: last)
            path.closeSubpath()
        } else {
            path.addLine(to: last)
        }
        return path
    }

    static func drawn(_ points: [CGPoint]) -> Self? {
        guard let start = points.first, regions.count == side * side else { return nil }
        if points.allSatisfy({ hypot($0.x - start.x, $0.y - start.y) < 7 }) {
            return item(at: start).map(preset)
        }
        guard points.count >= 3 else { return nil }
        let path = trace(points, closed: true)
        // Rasterize just once at lift-off. The live stroke never runs the portion calculation.
        var pixels = [UInt8](repeating: 0, count: side * side)
        pixels.withUnsafeMutableBytes { storage in
            guard let ctx = CGContext(data: storage.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return }
            // Match the top-left origin used by the gesture, image and row-major region map.
            ctx.translateBy(x: 0, y: CGFloat(side))
            ctx.scaleBy(x: 1, y: -1)
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.addPath(path.cgPath)
            ctx.fillPath(using: .evenOdd)
        }
        var counts = [Int](repeating: 0, count: 20)
        for i in pixels.indices where pixels[i] > 127 { counts[Int(regions[i])] += 1 }
        // If a loop crosses a boundary, keep the food with the most
        // enclosed pixels. Trim the highlight too, not just the macros.
        let areas = outlines.indices.map { counts[ids(for: $0)].reduce(0, +) }
        guard let item = areas.indices.max(by: { areas[$0] < areas[$1] }), areas[item] > 0 else { return nil }
        var highlight = path
        if areas.indices.contains(where: { $0 != item && areas[$0] > 0 }) {
            highlight = Path(path.cgPath.intersection(outlines[item].cgPath, using: .evenOdd))
            guard !highlight.isEmpty else { return nil }
        }
        return Self(item: item, path: highlight, sample: counts)
    }

    // Use the visible loop as the anchor, including for a hand-drawn partial serving.
    // The photo is cropped by 34 points on the left and 35 points at the top.
    var portionBounds: CGRect {
        path.boundingRect.offsetBy(dx: -34, dy: -35).intersection(CGRect(x: 0, y: 0, width: 332, height: 332))
    }

    func badgeCenter(_ index: Int) -> CGPoint {
        let box = portionBounds
        let x = box.midX, y = box.midY
        let rx = box.width / 2, ry = box.height / 2
        // A quarter turn between nutrients. Change the starting angle with the
        // food and how it was circled, keeping the same layout on undo.
        let start: CGFloat = [-130, -113, -141, -122][item]
        let angle = (start + (isFreehand ? -12 : 0) + CGFloat(index * 90)) * .pi / 180
        let dx = cos(angle), dy = sin(angle)
        let radius = 1 / hypot(dx / (rx + 66), dy / (ry + 42))
        let side: CGFloat = dx < 0 ? -1 : 1
        let row: CGFloat = dy < 0 ? -1 : 1
        // When the screen edge blocks one direction, clear the loop in the
        // other direction. Leave space between neighbors even on tiny lassos.
        let column = min(241, max(91, x))
        let band = min(277, max(65, y))
        var px = x + dx * radius
        var py = y + dy * radius
        if abs(min(298, max(34, px)) - x) < 57 { py = y + row * (ry + 32) }
        if abs(min(309, max(33, py)) - y) < 42 { px = x + side * (rx + 61) }
        return CGPoint(
            x: dx < 0 ? max(34, min(column - 57, px)) : min(298, max(column + 57, px)),
            y: dy < 0 ? max(33, min(band - 32, py)) : min(309, max(band + 32, py))
        )
    }

    var name: String {
        guard item != 3 else { return String(localized: "Lime wedge") }
        let ids = Self.ids(for: item)
        if counts[ids] == Self.totals[ids] { return String(localized: "1 chicken taco") }
        let mix = counts[ids]
        guard let dominant = mix.indices.max(by: { mix[$0] < mix[$1] }),
              Double(mix[dominant]) > Double(mix.reduce(0, +)) * 0.58 else {
            return String(localized: "Chicken taco portion")
        }
        let ingredients = [String(localized: "Tortilla"), String(localized: "Chicken"), String(localized: "Avocado"),
                           String(localized: "Tomato"), String(localized: "Onion"), String(localized: "Cilantro")]
        return ingredients[dominant - ids.lowerBound]
    }
}

struct PortionDemo: View {
    let scale: CGFloat
    let goals: DailyGoals
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.offerEntered) private var entered
    @State private var selection = TacoSelection.example
    @State private var history: [TacoSelection] = []
    @GestureState private var drawing = false
    @State private var points: [CGPoint] = []
    @State private var hasInteracted = false
    @State private var missOffset: CGFloat = 0
    private var fresh: Bool { history.isEmpty }

    private func apply(_ next: TacoSelection?) {
        guard let next else {
            Haptics.impact(.soft)
            if !reduced {
                missOffset = -4
                withAnimation(.interpolatingSpring(stiffness: 420, damping: 11)) { missOffset = 0 }
            }
            return
        }
        if history.count >= 32 { history.remove(at: 1) }
        history.append(selection)
        selection = next
        hasInteracted = true
        Haptics.play(.portion)
    }

    private func select(_ item: Int) {
        guard fresh || selection.isFreehand || selection.item != item else { return }
        apply(.preset(item))
    }

    private func drag(_ s: CGFloat) -> some Gesture {
        func point(_ p: CGPoint) -> CGPoint { .init(x: min(402, max(0, p.x / s + 34)), y: min(402, max(0, p.y / s + 35))) }
        return DragGesture(minimumDistance: 0)
            .updating($drawing) { _, state, _ in state = true }
            .onChanged { value in
                let next = point(value.location)
                if let previous = points.last {
                    guard hypot(next.x - previous.x, next.y - previous.y) >= (points.count == 1 ? 7 : 1.6) else { return }
                    if points.count == 2 { Haptics.tick() }
                } else { Haptics.prepare() }
                points.append(next)
            }
            .onEnded { value in
                defer { points.removeAll(keepingCapacity: true) }
                let start = point(value.startLocation)
                points.append(point(value.location))
                if points.allSatisfy({ hypot($0.x - start.x, $0.y - start.y) < 7 }) {
                    if let id = TacoSelection.item(at: start) { select(id) }
                } else if points.count >= 4 {
                    apply(TacoSelection.drawn(points))
                }
            }
    }

    private func adjust(_ direction: AccessibilityAdjustmentDirection) {
        let next = selection.item + (direction == .increment ? 1 : -1)
        guard (0...3).contains(next) else { return }
        select(next)
    }

    // The label and loop start together, once the offer has settled.
    private var penDelay: Double { hasInteracted ? 0.04 : 0.76 }

    private var plate: some View {
        let s = scale
        return ZStack {
            Image("SharedPlate").resizable()
            if points.count < 2 {
                Path { path in
                    path.addRect(CGRect(x: 0, y: 0, width: 402, height: 402))
                    path.addPath(selection.path)
                }
                .fill(Color(red: 0.094, green: 0.063, blue: 0.016), style: FillStyle(eoFill: true))
                .opacity(!entered || selection.path.isEmpty ? 0 : 0.24)
                .animation(reduced ? nil : .easeOut(duration: 0.32).delay(penDelay + 0.21), value: entered)
            }
            if points.count >= 2 {
                IngredientStroke(ink: TacoSelection.trace(points, closed: false), immediate: true)
                    .transition(.identity)
            } else if entered {
                IngredientStroke(ink: selection.path, delay: fresh ? penDelay : 0, immediate: selection.isFreehand)
                    .id(fresh ? -1 : selection.isFreehand ? -2 : selection.item)
                    .transition(.identity)
            }
        }
        .frame(width: 402, height: 402)
        .offset(x: 1)
        .frame(width: 332, height: 332)
        .clipShape(Circle())
        .scaleEffect(s)
        .frame(width: 332 * s, height: 332 * s)
        .background {
            // The shadow follows the fixed rim, independent of the changing ink.
            Circle().fill(.white).shadow(color: .brown.opacity(0.19), radius: 9 * s, y: 8 * s)
        }
        .contentShape(Circle())
        .highPriorityGesture(drag(s))
        .onChange(of: drawing) { if !$0 { points.removeAll(keepingCapacity: true) } }
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("offer.demo")
        .accessibilityLabel("Circle to Scan")
        .accessibilityValue(selection.name)
        .accessibilityAdjustableAction(adjust)
        .accessibilityAction(named: "Lime wedge") { select(3) }
    }

    private struct PortionName: View {
        let name: String
        let size: CGFloat
        let delay: Double
        @Environment(\.offerEntered) private var entered
        @Environment(\.accessibilityReduceMotion) private var reduced
        @State private var ready = false

        var body: some View {
            HandwrittenIngredientName(name: name, size: size, revealed: reduced || (entered && ready), delay: delay)
                .onAppear { ready = true }
        }
    }

    private var tools: some View {
        HStack(spacing: 0) {
            if !fresh {
                Button {
                    if let last = history.popLast() { selection = last; Haptics.selection() }
                } label: { tool("arrow.uturn.backward") }
                .accessibilityLabel("Undo last selection").accessibilityIdentifier("offer.undo")
            }
            PortionName(name: selection.name, size: 26 * scale, delay: penDelay)
                .id(selection.name)
                .transition(.identity)
                .lineLimit(1).minimumScaleFactor(0.62)
                .dynamicTypeSize(...DynamicTypeSize.large)
                .contentTransition(.identity)
                .foregroundStyle(Color(red: 0.12, green: 0.075, blue: 0.045))
                .rotationEffect(.degrees(-4))
                .padding(.horizontal, 8)
                .allowsHitTesting(false)
            if !fresh {
                Button {
                    history.removeAll()
                    selection = .example
                    Haptics.play(.unfold)
                } label: { tool("arrow.counterclockwise") }
                .accessibilityLabel("Replay").accessibilityIdentifier("offer.replay")
            }
        }.padding(.horizontal, 8).frame(height: 44)
    }

    private func tool(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 15, weight: .semibold))
            .frame(width: 31, height: 31).background(Color(white: 0.94), in: Circle())
            .frame(width: 44, height: 44).contentShape(Circle())
    }

    private func badge(_ i: Int) -> some View {
        let colors: [Color] = [.black, MacroPalette.protein, MacroPalette.carbs, MacroPalette.fat]
        let symbols = ["flame.fill", MacroPalette.proteinIcon, MacroPalette.carbsIcon, MacroPalette.fatIcon]
        let labels = [String(localized: "Calories"), String(localized: "Protein"), String(localized: "Carbs"), String(localized: "Fat")]
        let targets = [goals.calories, goals.proteins, goals.carbohydrates, goals.fats]
        let value = selection.amounts[i]
        let ratio = targets[i] > 0 ? min(1, value / Double(targets[i])) : 0
        let small = i == 0 ? 1.0 : 0.05
        let number = value > 0 && value < small ? (i == 0 ? "<1" : "<0.1") :
            value.formatted(.number.precision(.fractionLength(0...(i != 0 && value < 10 ? 1 : 0))))
        let s = max(0.86, scale)
        return HStack(spacing: 6 * s) {
            ZStack {
                Circle().stroke(colors[i].opacity(0.16), lineWidth: 3.2 * s)
                Circle().trim(from: 0, to: ratio).stroke(colors[i], style: .init(lineWidth: 3.2 * s, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: symbols[i]).foregroundStyle(colors[i]).font(.system(size: 15 * s))
            }.frame(width: 29 * s, height: 29 * s)
            VStack(alignment: .leading, spacing: 0) {
                Text(number + (i == 0 ? "" : "g"))
                    .contentTransition(.identity)
                    .roundedFont(18 * s, weight: .heavy)
                Text(labels[i]).roundedFont(11 * s, weight: .semibold).foregroundStyle(.secondary)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.65)
        .padding(.horizontal, 11 * s).frame(height: 48 * s)
        .background(.white, in: Capsule()).overlay(Capsule().strokeBorder(.black.opacity(0.1)))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("offer.macro.\(i)")
        .animation(reduced ? nil : .easeInOut(duration: 0.28), value: ratio)
        .opacity(entered || reduced ? 1 : 0)
        .scaleEffect(entered || reduced ? 1 : 0.9)
        .offset(y: entered || reduced ? 0 : 6 * s)
        .animation(reduced ? nil : .spring(response: 0.36, dampingFraction: 0.9)
            .delay(0.86 + 0.038 * Double(i)), value: entered)
    }

    var body: some View {
        let s = scale
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                plate.padding(.top, 20 * s)
                    .offset(x: missOffset)
                ZStack {
                    ForEach(0..<4, id: \.self) { index in
                        let center = selection.badgeCenter(index)
                        badge(index)
                            .frame(width: 106 * s)
                            .position(x: center.x * s, y: center.y * s)
                            .animation(reduced ? nil : .easeInOut(duration: 0.32), value: center)
                    }
                }
                .frame(width: 332 * s, height: 332 * s)
                .offset(y: 20 * s)
                .opacity(points.count >= 2 ? 0.13 : 1)
                .animation(reduced ? nil : .easeOut(duration: 0.14), value: points.count >= 2)
                .allowsHitTesting(false)
                tools.offset(y: 2 * s - 22)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 352 * s, alignment: .top)
            .environment(\.layoutDirection, .leftToRight)
            Text("Tap a taco or circle any portion")
                .roundedFont(textSize.isAccessibilitySize ? 19 : 14 * max(s, 0.95), weight: .semibold)
                .foregroundStyle(Color(white: 0.39)).padding(.horizontal)
                .padding(.top, 15 * s)
        }
        .animation(reduced ? nil : .spring(response: 0.36, dampingFraction: 0.9), value: fresh)
    }
}
