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
    let path: Path
    private let counts: [Int]
    private var freehand = false

    private static func counts(for items: [Int]) -> [Int] {
        totals.indices.map { $0 > 0 && items.contains(($0 - 1) / 6) ? totals[$0] : 0 }
    }

    var indices: [Int] {
        (0..<4).filter { item in
            let start = item * 6 + 1
            return counts[start..<min(start + 6, 20)].contains { $0 > 0 }
        }
    }

    var amounts: SIMD4<Double> {
        var value = SIMD4<Double>.zero
        for i in 1...19 where counts[i] > 0 {
            value += Self.nutrients[i == 19 ? 6 : (i - 1) % 6] * (Double(counts[i]) / Double(Self.totals[i]))
        }
        return value
    }

    static let example = TacoSelection(
        path: IngredientLoop().path(in: CGRect(x: 39, y: 91, width: 220, height: 214)),
        counts: counts(for: [0, 1])
    )

    var isFreehand: Bool { freehand }

    static let outlines: [Path] = [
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

    static func preset(_ items: [Int]) -> Self {
        var path = Path()
        for i in items { path.addPath(outlines[i]); path.closeSubpath() }
        return Self(path: path, counts: counts(for: items))
    }

    func toggling(_ item: Int) -> Self {
        let range = (1 + 6 * item)..<min(7 + 6 * item, 20)
        let remove = counts[range] == Self.totals[range]
        guard freehand else {
            return .preset(remove ? indices.filter { $0 != item } : indices + [item])
        }
        var next = counts
        for id in range { next[id] = remove ? 0 : Self.totals[id] }
        let outline = Self.outlines[item].cgPath
        let merged = remove ? path.cgPath.subtracting(outline, using: .evenOdd)
                            : path.cgPath.union(outline, using: .evenOdd)
        return Self(path: next.dropFirst().contains(where: { $0 != 0 }) ? Path(merged) : Path(),
                    counts: next, freehand: true)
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
            return item(at: start).map { preset([$0]) }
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
        guard counts.dropFirst().contains(where: { $0 > 0 }) else { return nil }
        return Self(path: path, counts: counts, freehand: true)
    }

    var name: String {
        let tacos = indices.filter { $0 != 3 }
        let lime = counts[19] > 0
        guard !tacos.isEmpty else { return lime ? String(localized: "Lime wedge") : String(localized: "Circle your portion") }
        let full = tacos.filter { item in
            let r = (1 + item * 6)..<(7 + item * 6)
            return counts[r] == Self.totals[r]
        }
        let name: String
        if full.count == tacos.count {
            name = [String(localized: "1 chicken taco"), String(localized: "2 chicken tacos"), String(localized: "3 chicken tacos")][full.count - 1]
        } else if !full.isEmpty {
            name = String(localized: "Chicken taco portions")
        } else {
            var mix = [Int](repeating: 0, count: 6)
            for id in 1...18 { mix[(id - 1) % 6] += counts[id] }
            let dominant = mix.indices.max { mix[$0] < mix[$1] } ?? 0
            if counts[19] > mix[dominant] { return String(localized: "Lime wedge") }
            let ingredients = [String(localized: "Tortilla"), String(localized: "Chicken"), String(localized: "Avocado"),
                               String(localized: "Tomato"), String(localized: "Onion"), String(localized: "Cilantro")]
            name = Double(mix[dominant]) > Double(mix.reduce(counts[19], +)) * 0.58 ? ingredients[dominant] : String(localized: "Chicken taco portion")
        }
        return lime ? String(localized: "\(name) + lime") : name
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

    private func toggle(_ i: Int) {
        apply(fresh ? .preset([i]) : selection.toggling(i))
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
                    if let id = TacoSelection.item(at: start) { toggle(id) }
                } else if points.count >= 4 {
                    apply(TacoSelection.drawn(points))
                }
            }
    }

    private func adjust(_ direction: AccessibilityAdjustmentDirection) {
        let n: Int = selection.indices.count + (direction == .increment ? 1 : -1)
        guard n >= 1, n <= 4 else { return }
        apply(TacoSelection.preset(Array(0..<n)))
    }

    private var plate: some View {
        let s = scale
        // Give the drawing its own beat after the last row settles. Replay and
        // direct touches don't need to wait for the original entrance.
        let penDelay = hasInteracted ? 0.04 : 0.76
        return ZStack {
            Image("SharedPlate").resizable()
            if points.count < 2 {
                Path { path in
                    path.addRect(CGRect(x: 0, y: 0, width: 402, height: 402))
                    path.addPath(selection.path)
                }
                .fill(Color(red: 0.094, green: 0.063, blue: 0.016), style: FillStyle(eoFill: true))
                .opacity(!entered || selection.path.isEmpty ? 0 : 0.18)
                .animation(reduced ? nil : .easeOut(duration: 0.32).delay(penDelay + 0.21), value: entered)
            }
            if points.count >= 2 {
                IngredientStroke(ink: TacoSelection.trace(points, closed: false), immediate: true)
                    .transition(.identity)
            } else if entered {
                if fresh {
                    IngredientStroke(ink: selection.path, delay: penDelay)
                        .transition(.identity)
                } else if selection.isFreehand {
                    IngredientStroke(ink: selection.path, immediate: true)
                        .transition(.identity)
                } else {
                    // Keep existing strokes alive when another item is tapped.
                    ForEach(selection.indices, id: \.self) { index in
                        IngredientStroke(ink: TacoSelection.outlines[index])
                            .transition(.identity)
                    }
                }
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
        .accessibilityAction(named: "Lime wedge") { toggle(3) }
    }

    private var tools: some View {
        HStack(spacing: 0) {
            if !fresh {
                Button {
                    if let last = history.popLast() { selection = last; Haptics.selection() }
                } label: { tool("arrow.uturn.backward") }
                .accessibilityLabel("Undo last selection").accessibilityIdentifier("offer.undo")
            }
            Text(selection.name)
                // Move the capsule as one piece. Don't dissolve two labels at
                // different positions when the first selection reveals the tools.
                .contentTransition(.identity)
                .roundedFont(14.5 * max(0.92, scale), weight: .bold)
                .tracking(-0.23).lineLimit(1).minimumScaleFactor(0.72)
                .foregroundStyle(.white).padding(.horizontal, 14 * scale).padding(.vertical, 7 * scale)
                .background(Color(white: 0.12), in: Capsule())
                .allowsHitTesting(false)
            if !fresh {
                Button {
                    history.removeAll()
                    selection = .example
                    Haptics.play(.unfold)
                } label: { tool("arrow.counterclockwise") }
                .accessibilityLabel("Replay").accessibilityIdentifier("offer.replay")
            }
        }.padding(.horizontal, 8)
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
        .animation(reduced ? nil : .easeInOut(duration: 0.28), value: ratio)
        .transition(reduced ? .opacity : .scale(scale: 0.9).combined(with: .opacity)
            .animation(.spring(response: 0.36, dampingFraction: 0.86).delay(0.028 * Double(i))))
    }

    var body: some View {
        let s = scale
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                plate.padding(.top, fresh ? 0 : 20 * s)
                    .offset(x: missOffset)
                if !fresh && !selection.path.isEmpty {
                    VStack {
                        HStack { badge(0); Spacer(); badge(1) }
                        Spacer()
                        HStack { badge(2); Spacer(); badge(3) }
                    }
                    .frame(width: 370 * s, height: 300 * s)
                    .offset(y: 40 * s)
                    .opacity(points.count >= 2 ? 0.13 : 1)
                    .animation(reduced ? nil : .easeOut(duration: 0.14), value: points.count >= 2)
                    .allowsHitTesting(false)
                }
                tools.offset(x: fresh ? -44 * s : 0, y: fresh ? 17 * s : -7 * s)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 352 * s, alignment: .top)
            .environment(\.layoutDirection, .leftToRight)
            Text("Tap a taco or circle any portion")
                .roundedFont(textSize.isAccessibilitySize ? 19 : 14 * max(s, 0.95), weight: .semibold)
                .foregroundStyle(Color(white: 0.39)).padding(.horizontal)
                .padding(.top, fresh ? -5 * s : 15 * s)
        }
        .animation(reduced ? nil : .spring(response: 0.36, dampingFraction: 0.9), value: fresh)
    }
}
