import Combine
import CoreHaptics
import CoreText
import SwiftUI
import UIKit

// MARK: - Haptics

@MainActor
enum Haptics {
    enum Cue: Sendable {
        case unfold, settle, shutter, saved, message, reaction, offer, plan, portion, inkLaunch, inkReturn

        var beats: [(time: Double, strength: Float, sharpness: Float)] {
            switch self {
            case .inkLaunch: return [(0, 0.16, 0.29), (0.047, 0.23, 0.62)]
            case .inkReturn: return [(0, 0.12, 0.76), (0.064, 0.19, 0.54), (0.104, 0.33, 0.18)]
            case .offer: return [(0, 0.22, 0.16), (0.092, 0.34, 0.42)]
            case .plan: return [(0, 0.34, 0.77), (0.039, 0.16, 0.31)]
            case .portion: return [(0, 0.25, 0.22), (0.057, 0.44, 0.72)]
            case .unfold: return [(0, 0.4, 0.3), (0.056, 0.22, 0.76)]
            case .settle: return [(0, 0.18, 0.75), (0.043, 0.36, 0.22)]
            case .shutter: return [(0, 0.68, 0.86), (0.062, 0.32, 0.4)]
            case .message: return [(0, 0.43, 0.35), (0.075, 0.26, 0.62)]
            case .reaction: return [(0, 0.26, 0.42), (0.048, 0.47, 0.78)]
            case .saved: return [(0, 0.28, 0.24), (0.057, 0.46, 0.52), (0.131, 0.57, 0.84)]
            }
        }
    }

    private static let patterns = PatternPlayer()
    private static let selector = UISelectionFeedbackGenerator()
    private static let notification = UINotificationFeedbackGenerator()
    private static var impacts: [UIImpactFeedbackGenerator.FeedbackStyle: UIImpactFeedbackGenerator] = [:]
    private static var lastTick = -Double.infinity
    private static var lastCue = -Double.infinity
    private static var active: Bool { UIApplication.shared.applicationState == .active }

    static func prepare() {
        guard active else { return }
        selector.prepare()
        Task { await patterns.prepare() }
    }

    static func tick(major: Bool = false) {
        let now = CACurrentMediaTime()
        guard active, now - lastTick >= (major ? 0.024 : 0.052) else { return }
        lastTick = now
        if major { impact(.rigid) } else { selector.selectionChanged() }
        selector.prepare()
    }

    static func selection() { tick() }

    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .medium) {
        guard active else { return }
        let generator = impacts[style] ?? UIImpactFeedbackGenerator(style: style)
        impacts[style] = generator
        generator.impactOccurred()
        generator.prepare()
    }

    static func success() { if active { notification.notificationOccurred(.success) } }
    static func warning() { if active { notification.notificationOccurred(.warning) } }

    static func play(_ cue: Cue) {
        let now = CACurrentMediaTime()
        guard active, now - lastCue > 0.085 else { return }
        lastCue = now
        Task {
            guard active, lastCue == now else { return }
            let played = await patterns.play(cue, requested: now)
            guard !played, active, lastCue == now, CACurrentMediaTime() - now < 0.1 else { return }
            switch cue {
            case .saved: success()
            case .shutter: impact(.rigid)
            case .settle, .message, .offer, .inkLaunch, .inkReturn: impact(.soft)
            case .unfold, .reaction, .plan, .portion: impact(.light)
            }
        }
    }
}

// Engine startup and pattern compilation must not delay the first animation frame.
private actor PatternPlayer {
    private let supported = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    private var engine: CHHapticEngine?
    private var patterns: [Haptics.Cue: CHHapticPattern] = [:]

    func prepare() {
        guard supported, engine == nil else { return }
        do {
            let generator = try CHHapticEngine()
            generator.playsHapticsOnly = true
            generator.isAutoShutdownEnabled = true
            engine = generator
        } catch { engine = nil }
    }

    func play(_ cue: Haptics.Cue, requested: Double) -> Bool {
        prepare()
        guard let engine else { return false }
        do {
            let pattern: CHHapticPattern
            if let cached = patterns[cue] {
                pattern = cached
            } else {
                let events = cue.beats.map { beat in
                    CHHapticEvent(eventType: .hapticTransient, parameters: [
                        .init(parameterID: .hapticIntensity, value: beat.strength),
                        .init(parameterID: .hapticSharpness, value: beat.sharpness)
                    ], relativeTime: beat.time)
                }
                pattern = try CHHapticPattern(events: events, parameters: [])
                patterns[cue] = pattern
            }
            try engine.start()
            let player = try engine.makePlayer(with: pattern)
            guard CACurrentMediaTime() - requested < 0.1 else { return false }
            try player.start(atTime: CHHapticTimeImmediate)
            return true
        } catch {
            self.engine = nil
            return false
        }
    }
}

struct MacroWordmark: View {
    var body: some View {
        HStack(spacing: 8) {
            Image("MacroScanIcon").renderingMode(.template).resizable().scaledToFit()
                .frame(width: 44, height: 44).accessibilityHidden(true)
            Text(verbatim: "macroscan")
                .roundedFont(29, weight: .bold)
                .tracking(-0.7)
                .lineLimit(1).minimumScaleFactor(0.58)
                .accessibilityAddTraits(.isHeader)
        }
    }
}

struct MacroHeader<Actions: View>: View {
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 8) {
            MacroWordmark()
            Spacer(minLength: 0)
            HStack(spacing: 8) { actions() }.fixedSize()
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 18)
        .padding(.top, 6)
    }
}

private struct BlurFade: ViewModifier {
    let radius: CGFloat
    func body(content: Content) -> some View {
        content.blur(radius: radius)
    }
}

// Short control response, a longer handoff between surfaces, and a quiet exit.
struct AppMotion {
    let reduced: Bool

    init(_ reduced: Bool) { self.reduced = reduced }

    var press: Animation { .easeOut(duration: 0.075) }
    var release: Animation { reduced ? fade : .spring(response: 0.295, dampingFraction: 0.76) }
    var control: Animation { reduced ? fade : .spring(response: 0.30, dampingFraction: 0.88) }
    var tab: Animation { reduced ? fade : .easeInOut(duration: 0.22) }
    var handoff: Animation { reduced ? fade : .spring(response: 0.44, dampingFraction: 0.91) }
    // The dock is last on Home. Allow it to land before presenting an eligible offer.
    static let setupLead = 0.09
    static let setupInterval = 0.056
    static let setupDuration = 0.38
    var setupOfferDelay: Duration {
        reduced ? .milliseconds(160) :
            .seconds(Self.setupLead + 6 * Self.setupInterval + Self.setupDuration + 0.06)
    }

    var setupHandoff: Animation { reduced ? fade : .timingCurve(0.22, 0.78, 0.20, 1, duration: 0.54) }
    var exit: Animation { reduced ? fade : .easeOut(duration: 0.21) }
    var fade: Animation { .easeInOut(duration: 0.16) }

    var blurFade: AnyTransition {
        if reduced { return .opacity }
        return AnyTransition.modifier(active: BlurFade(radius: 3.5), identity: BlurFade(radius: 0))
            .combined(with: .opacity)
    }

    var row: AnyTransition {
        reduced ? .opacity : .asymmetric(
            insertion: .offset(y: 10).combined(with: .scale(scale: 0.986, anchor: .top)).combined(with: blurFade),
            removal: blurFade.animation(exit)
        )
    }

    var tray: AnyTransition {
        reduced ? .opacity : .asymmetric(
            insertion: .offset(y: 18).combined(with: .scale(scale: 0.95, anchor: .bottom)).combined(with: blurFade),
            removal: .scale(scale: 0.94).combined(with: blurFade).animation(fade)
        )
    }

    var review: AnyTransition {
        reduced ? .opacity : .asymmetric(
            insertion: .offset(y: 46).combined(with: .scale(scale: 0.975, anchor: .bottom)).combined(with: blurFade),
            removal: .offset(y: 26).combined(with: .scale(scale: 0.98, anchor: .bottom)).combined(with: blurFade).animation(exit)
        )
    }

    // Give the outgoing screen a shorter exit so its text clears before the next settles.
    var setup: AnyTransition {
        reduced ? .opacity : .asymmetric(
            insertion: .offset(y: 22).combined(with: .opacity),
            removal: .offset(y: -16).combined(with: blurFade).animation(.easeIn(duration: 0.17))
        )
    }

    var journal: AnyTransition {
        reduced ? .opacity : .asymmetric(
            insertion: .identity,
            removal: .scale(scale: 0.985).combined(with: .opacity).animation(exit)
        )
    }

    func page(forward: Bool) -> AnyTransition {
        let distance: CGFloat = forward ? 12 : -12
        return reduced ? .opacity : .asymmetric(
            insertion: .offset(x: distance).combined(with: blurFade),
            removal: .offset(x: -distance).combined(with: blurFade).animation(exit)
        )
    }
}

extension View {
    @ViewBuilder
    func zoomSource(_ id: String, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) {
            matchedTransitionSource(id: id, in: namespace)
        } else { self }
    }

    @ViewBuilder
    func zoomFrom(_ id: String, in namespace: Namespace.ID, reduced: Bool) -> some View {
        if #available(iOS 18.0, *), !reduced {
            navigationTransition(.zoom(sourceID: id, in: namespace))
        } else { self }
    }
}

struct ResponsivePress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var scale: CGFloat = 0.974

    func makeBody(configuration: Configuration) -> some View {
        let motion = AppMotion(reduceMotion)
        return configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
            .opacity(configuration.isPressed ? 0.86 : 1)
            .animation(configuration.isPressed ? motion.press : motion.release, value: configuration.isPressed)
    }
}

// MARK: - Hand-drawn ingredient annotations

// Trace the actual glyphs in writing order. Core Text supplies the shaped runs,
// including fallback fonts and joined glyphs for scripts such as Arabic.
private struct PenStrokes: Shape {
    let text: String
    static let face = "BradleyHandITCTT-Bold"

    func path(in rect: CGRect) -> Path {
        let font = UIFont(name: Self.face, size: 29) ?? .systemFont(ofSize: 29)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        guard width > 0, ascent + descent > 0 else { return Path() }
        let scale = min(rect.width / width, rect.height / (ascent + descent))
        let baseline = rect.midY + (ascent - descent) * scale / 2
        var result = Path()
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { return result }
        for run in runs {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let typeface = attributes[kCTFontAttributeName] as? UIFont else { continue }
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &positions)
            let rtl = CTRunGetStatus(run).contains(.rightToLeft)
            for i in glyphs.indices {
                let index = rtl ? count - i - 1 : i
                let origin = positions[index]
                var transform = CGAffineTransform(a: scale, b: 0, c: 0, d: -scale,
                    tx: rect.midX + (origin.x - width / 2) * scale, ty: baseline - origin.y * scale)
                if let outline = CTFontCreatePathForGlyph(typeface as CTFont, glyphs[index], &transform) {
                    result.addPath(Path(outline))
                }
            }
        }
        return result
    }
}

struct HandwrittenIngredientName: View {
    let name: String
    let size: CGFloat
    let revealed: Bool
    let delay: Double

    var body: some View {
        Text(name)
            .fontDesign(nil)
            .font(.custom(PenStrokes.face, size: size, relativeTo: .title2))
            .mask {
                ZStack {
                    PenStrokes(text: name)
                        .trim(from: 0, to: revealed ? 1 : 0)
                        .stroke(style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round))
                        .animation(revealed ? .timingCurve(0.24, 0.03, 0.61, 1, duration: 0.44).delay(delay)
                                   : .easeInOut(duration: 0.37).delay(0.18), value: revealed)
                    // Preserve every diacritic after the pen lifts, including bitmap fallback glyphs.
                    Rectangle().opacity(revealed ? 1 : 0)
                        .animation(.linear(duration: 0.07).delay(revealed ? delay + 0.39 : 0.13), value: revealed)
                }
            }
    }
}

// A single loose pen loop. The slight overrun and varying radius leave a visible join.
struct IngredientLoop: Shape {
    func path(in rect: CGRect) -> Path {
        var line = Path()
        for i in 0...108 {
            let t = CGFloat(i) / 100
            let angle = 2 * CGFloat.pi * t - 1.23
            let radius = 1.035 - t * 0.07 + sin(3 * angle) * 0.023 + cos(5 * angle) * 0.017
            let p = CGPoint(x: rect.midX + rect.width * 0.5 * radius * cos(angle),
                            y: rect.midY + rect.height * 0.5 * radius * sin(angle))
            if i == 0 { line.move(to: p) } else { line.addLine(to: p) }
        }
        return line
    }
}

// Animate only the two stroke endpoints on the compositor. Neither the photo
// nor the SwiftUI hierarchy needs to be rendered again for each pen sample.
struct IngredientStroke<Ink: Shape>: UIViewRepresentable {
    let ink: Ink
    var lifting = false
    var delay: Double = 0
    var immediate = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    func makeUIView(context: Context) -> PenView { PenView() }

    func updateUIView(_ view: PenView, context: Context) {
        view.outline = ink.path(in:)
        view.delay = delay
        view.lifting = lifting
        view.animate = !immediate && !reduced
        view.setNeedsLayout()
    }

    final class PenView: UIView {
        override class var layerClass: AnyClass { CAShapeLayer.self }
        private var pen: CAShapeLayer { layer as! CAShapeLayer }
        var outline: ((CGRect) -> Path)?
        var delay: Double = 0
        var lifting = false
        var animate = true
        private var started = false

        init() {
            super.init(frame: .zero)
            isOpaque = false
            isUserInteractionEnabled = false
            accessibilityElementsHidden = true
            pen.fillColor = nil
            pen.strokeColor = UIColor.white.cgColor
            pen.lineWidth = 3
            pen.lineJoin = .round
            pen.lineCap = .round
            pen.shadowColor = UIColor.black.cgColor
            pen.shadowOpacity = 0.55
            pen.shadowRadius = 2
            pen.shadowOffset = CGSize(width: 0, height: 1)
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard !bounds.isEmpty, let outline else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            pen.path = outline(bounds).cgPath
            let start: CGFloat = lifting ? 1 : 0
            if !animate {
                pen.removeAllAnimations()
            } else if !started {
                let draw = CABasicAnimation(keyPath: "strokeEnd")
                draw.fromValue = 0
                draw.toValue = 1
                draw.duration = 0.58
                draw.timingFunction = CAMediaTimingFunction(controlPoints: 0.35, 0.01, 0.22, 1)
                draw.beginTime = pen.convertTime(CACurrentMediaTime(), from: nil) + delay
                draw.fillMode = .backwards
                pen.add(draw, forKey: "draw")
            } else if pen.strokeStart != start {
                let lift = CABasicAnimation(keyPath: "strokeStart")
                lift.fromValue = pen.presentation()?.strokeStart ?? pen.strokeStart
                lift.toValue = start
                lift.duration = 0.39
                lift.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                pen.add(lift, forKey: "lift")
            }
            pen.strokeStart = start
            started = true
        }
    }
}

// MARK: - Brand & Semantic Palette (Strict B&W Chrome; Color Reserved for Macro Symbols)

enum MacroPalette {
    static let calories = Color.primary
    // Small symbols need more luminance over dark glass than on a white card.
    private static func adaptive(_ light: UIColor, _ dark: UIColor) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }

    static let caption = adaptive(.secondaryLabel, UIColor(white: 0.96, alpha: 0.73))
    static let actionFill = adaptive(.black, UIColor(white: 0.96, alpha: 1))
    static let actionInk = adaptive(.white, UIColor(white: 0.07, alpha: 1))
    static let switchTint = adaptive(.black, .systemGreen)
    static let flame = adaptive(UIColor(red: 1, green: 0.42, blue: 0, alpha: 1), .systemOrange)
    static let protein = adaptive(UIColor(red: 0.16, green: 0.75, blue: 0.35, alpha: 1),
                                  UIColor(red: 0.28, green: 0.89, blue: 0.52, alpha: 1))
    static let carbs = adaptive(UIColor(red: 0.18, green: 0.53, blue: 0.98, alpha: 1),
                                UIColor(red: 0.31, green: 0.68, blue: 1, alpha: 1))
    static let fat = adaptive(UIColor(red: 0.92, green: 0.65, blue: 0.05, alpha: 1),
                              UIColor(red: 1, green: 0.76, blue: 0.20, alpha: 1))

    static let proteinIcon = "fish.fill"
    static let carbsIcon = "leaf.fill"
    static let fatIcon = "drop.fill"

    static let chartProtein = protein
    static let chartCarbs = carbs
    static let chartFat = fat

    static func canvas(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: 0.028) : Color.white
    }

    static func cardSurface(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: 0.105) : Color(red: 0.960, green: 0.960, blue: 0.966)
    }

    static func cardBorder(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.04) : Color.black.opacity(0.05)
    }

    static let paywallTopLight = Color(red: 0.945, green: 0.945, blue: 0.945)
    static let paywallYellowGlow = Color(red: 0.945, green: 0.925, blue: 0.435)
    static let paywallYellowDeep = Color(red: 0.910, green: 0.886, blue: 0.365)
}

/// A diffuse header wash that fades into the journal canvas.
struct MacroCanvasBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack(alignment: .top) {
            MacroPalette.canvas(for: colorScheme)

            GeometryReader { geo in
                let dark = colorScheme == .dark
                let top = dark
                    ? [rgb(36, 34, 41), rgb(42, 36, 44), rgb(48, 39, 48)]
                    : [rgb(237, 243, 250), rgb(243, 237, 241), rgb(250, 232, 220)]
                let calendar = dark
                    ? [rgb(39, 41, 48), rgb(45, 43, 53), rgb(50, 44, 55)]
                    : [rgb(231, 242, 246), rgb(228, 233, 242), rgb(235, 226, 232)]

                // Blend the two rows of gray tones down to the week strip,
                // then let the journal canvas show through below it.
                ZStack {
                    LinearGradient(colors: calendar, startPoint: .leading, endPoint: .trailing)
                    LinearGradient(colors: top, startPoint: .leading, endPoint: .trailing)
                        .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .center))
                }
                .mask(LinearGradient(colors: [.black, .clear], startPoint: .center, endPoint: .bottom))
                .opacity(dark ? 0.27 : 0.84)
                .frame(height: geo.size.height * (dark ? 0.44 : 0.40))
            }
        }
        .ignoresSafeArea()
    }

    private func rgb(_ red: Double, _ green: Double, _ blue: Double) -> Color {
        Color(.sRGB, red: red / 255, green: green / 255, blue: blue / 255)
    }
}

// MARK: - True iOS 26 Native Liquid Glass with Automatic iOS 16.4–25 Fallback

/// Keep glass behind the content so that a change of appearance never
/// recreates the chart, text field, or animation hosted by a card.
struct MacroSurface<S: Shape, Fallback: View>: View {
    let shape: S
    var tint: Color? = nil
    @ViewBuilder let fallback: (ColorScheme) -> Fallback

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if #available(iOS 26.0, *), scheme == .dark, !reduceTransparency {
            Color.clear
                .glassEffect(.regular.tint(tint), in: shape)
                .background {
                    // Glass over black has little to refract. Light the upper edge
                    // of neutral cards without washing out tinted surfaces.
                    if tint == nil {
                        shape.fill(LinearGradient(
                            colors: [.white.opacity(0.105), .white.opacity(0.04)],
                            startPoint: .top, endPoint: .bottom
                        ))
                    }
                }
        } else {
            fallback(scheme)
        }
    }
}

extension View {
    func macroSurface<S: Shape>(in shape: S, fallback: Color? = nil, tint: Color? = nil) -> some View {
        background {
            MacroSurface(shape: shape, tint: tint) { scheme in
                shape.fill(fallback ?? MacroPalette.cardSurface(for: scheme))
            }
        }
    }

    func macroCard(_ radius: CGFloat) -> some View {
        macroSurface(in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

struct MacroGlassModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let interactive: Bool
    let tint: Color?
    let fallbackOpacity: Double

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            let base: Glass = interactive ? .regular.interactive() : .regular
            let styled: Glass = if let tint { base.tint(tint) } else { base }
            content
                .glassEffect(styled, in: shape)
        } else {
            content
                .background(
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        if let tint {
                            shape.fill(tint.opacity(fallbackOpacity))
                        }
                    }
                )
                .overlay(
                    shape.strokeBorder(Color.white.opacity(0.45), lineWidth: 0.75)
                )
        }
    }
}

extension View {
    func macroGlass<S: InsettableShape>(
        in shape: S = Capsule(),
        interactive: Bool = false,
        tint: Color? = nil,
        fallbackOpacity: Double = 0.32
    ) -> some View {
        modifier(
            MacroGlassModifier(
                shape: shape,
                interactive: interactive,
                tint: tint,
                fallbackOpacity: fallbackOpacity
            )
        )
    }

    func roundedFont(_ size: CGFloat, weight: Font.Weight = .regular) -> some View {
        self.font(.system(size: size, weight: weight, design: .rounded))
    }

    /// Keep native sheet gestures, keyboard avoidance and detent changes.
    @ViewBuilder
    func macroPanel(_ detents: Set<PresentationDetent>) -> some View {
        if #available(iOS 26.0, *) {
            // The native sheet already supplies its device-relative inset and glass rim.
            self
                .presentationBackground {
                    Color.clear
                        .glassEffect(.regular, in: .rect)
                        .background(Color(uiColor: .systemBackground))
                }
                .presentationDragIndicator(.visible)
                .presentationDetents(detents)
        } else {
            self
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .macroFloatingSheetSurface()
                .padding([.horizontal, .bottom], MacroSheetStyle.inset)
                .ignoresSafeArea(.container, edges: .bottom)
                .presentationBackground(.clear)
                .presentationDragIndicator(.visible)
                .presentationDetents(detents)
        }
    }

    func macroFloatingSheetSurface() -> some View {
        modifier(MacroFloatingSheetSurfaceModifier())
    }
}

extension ScanMode {
    var accentColor: Color {
        switch self {
        case .fast: return Color(red: 0.98, green: 0.60, blue: 0.06)     // Amber Bolt
        case .accurate: return Color(red: 0.16, green: 0.52, blue: 0.98) // Precision Blue
        case .ultraAccurate: return Color(red: 0.14, green: 0.72, blue: 0.42)   // USDA Emerald
        }
    }
}

enum MacroSheetStyle {
    static let inset: CGFloat = 8
}

struct MacroFloatingSheetSurfaceModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let base = colorScheme == .dark ? Color(white: 0.155) : Color.white
        if #available(iOS 26.0, *) {
            let shape = ConcentricRectangle(uniformTopCorners: .fixed(34),
                                             uniformBottomCorners: .concentric(minimum: 24))
            content
                .clipShape(shape)
                .background {
                    if reduceTransparency {
                        shape.fill(base)
                    } else {
                        // Opaque backing keeps text and images underneath from bleeding through.
                        shape.fill(base).glassEffect(.regular, in: shape)
                    }
                }
        } else {
            let shape = RoundedRectangle(cornerRadius: 32, style: .continuous)
            content.background(base, in: shape).clipShape(shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
        }
    }
}

/// Native iOS 26 GlassEffectContainer with clean fallback on iOS 16.4–25.
struct MacroGlassContainer<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat = 10, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

// MARK: - Activity rings

/// Interpolate the total turns so the leading edge stays on the same path
/// across 100%, even when a single meal adds more than one lap.
private struct RingStroke: View, Animatable {
    var progress: Double
    var projected: Double
    let color: Color
    let width: CGFloat
    @Environment(\.colorScheme) private var scheme

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(progress, projected) }
        set { progress = newValue.first; projected = newValue.second }
    }

    var body: some View {
        let style = StrokeStyle(lineWidth: width, lineCap: .round)
        let amount = max(0, progress)
        let end = max(amount, projected)
        ZStack {
            if end > amount {
                arc(amount, end, style: style)
                    .foregroundStyle(color.opacity(scheme == .dark ? 0.57 : 0.34))
            }
            if amount > 0 {
                // Leave room for a visible cap shadow even on a black ring.
                let monochrome = scheme == .light && color == .primary
                arc(0, amount, style: style)
                    .foregroundStyle(amount > 1 && monochrome ? Color(white: 0.18) : color)
            }
            if end > 1, end > amount {
                // A preview on top of an already filled track needs contrasting ink.
                arc(max(1, amount), end, style: style)
                    .foregroundStyle(Color(uiColor: .systemBackground).opacity(0.43))
            }
            if amount > 1 {
                // Only the leading cap casts a shadow. Mask the trailing seam
                // and rotate the entire cap, keeping it tangent to the circle.
                Circle().trim(from: 0.67, to: 0.90)
                    .stroke(color, style: style)
                    .shadow(color: .black.opacity(0.72), radius: width * 0.47,
                            x: width * 0.42, y: width * 0.3)
                    .mask(Circle().trim(from: 0.80, to: 1).stroke(style: style))
                    .rotationEffect(.degrees((amount - 0.9) * 360))
            }
        }
        .rotationEffect(.degrees(-90))
    }

    private func arc(_ start: Double, _ end: Double, style: StrokeStyle) -> some View {
        Circle()
            .trim(from: 0, to: min(1, end - start))
            .stroke(style: style)
            .rotationEffect(.degrees(start * 360))
    }
}

struct MacroRingView<Center: View>: View {
    /// Unclamped ratio (`eaten / goal`), e.g. `1.32` for 132% of daily goal.
    let progress: Double
    var previewProgress: Double? = nil
    let size: CGFloat
    let lineWidth: CGFloat
    let color: Color
    var trackColor: Color? = nil
    @ViewBuilder let center: () -> Center

    @Environment(\.colorScheme) private var colorScheme

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var resolvedTrack: Color {
        if let trackColor { return trackColor }
        return colorScheme == .dark ? color.opacity(0.23) : Color.primary.opacity(0.09)
    }

    var body: some View {
        ZStack {
            Circle().stroke(resolvedTrack, lineWidth: lineWidth)
            RingStroke(progress: progress, projected: previewProgress ?? progress, color: color, width: lineWidth)
            center()
        }
        .frame(width: size, height: size)
        .animation(reduceMotion ? nil : AppMotion(false).handoff, value: progress)
        .animation(reduceMotion ? nil : AppMotion(false).handoff, value: previewProgress)
    }
}

struct NutrientPages<Primary: View, Secondary: View>: View {
    @Binding var selection: Int
    let height: CGFloat
    @ViewBuilder var primary: () -> Primary
    @ViewBuilder var secondary: () -> Secondary
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 10) {
            TabView(selection: $selection) {
                primary().tag(0)
                secondary().tag(1)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: height)
            .onChange(of: selection) { _ in Haptics.tick() }

            HStack(spacing: 6) {
                ForEach(0..<2, id: \.self) { index in
                    Circle()
                        .fill(selection == index ? Color.primary : Color.primary.opacity(0.2))
                        .frame(width: 6, height: 6)
                }
            }
            .animation(AppMotion(reduceMotion).fade, value: selection)
            .accessibilityHidden(true)
        }
    }
}

// Keep every row in its final layout while it arrives. State belongs to the
// inserted view, so selecting an answer or updating a value never replays it.
private struct SetupEntrance: ViewModifier {
    let index: Int
    let enabled: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrived = false

    func body(content: Content) -> some View {
        let visible = arrived || !enabled || reduceMotion
        content
            .opacity(visible ? 1 : 0)
            .blur(radius: visible ? 0 : 2.5)
            .scaleEffect(visible ? 1 : 0.985, anchor: .top)
            .offset(y: visible ? 0 : 18)
            .animation(reduceMotion || !enabled ? nil :
                .timingCurve(0.18, 0.78, 0.24, 1, duration: AppMotion.setupDuration)
                .delay(AppMotion.setupLead + AppMotion.setupInterval * Double(index)), value: arrived)
            .onAppear { arrived = true }
    }
}

extension View {
    func setupEntrance(_ index: Int, enabled: Bool = true) -> some View {
        modifier(SetupEntrance(index: index, enabled: enabled))
    }
}

private struct MealImpactRing: View {
    let impact: MealImpact
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let style = StrokeStyle(lineWidth: 9, lineCap: .round)
        ZStack {
            Circle().stroke(Color.primary.opacity(scheme == .dark ? 0.19 : 0.09), lineWidth: 9)
            if impact.before + impact.after > 0 {
                Circle().trim(from: 0, to: min(1, impact.total))
                    .stroke(Color.primary.opacity(scheme == .dark ? 0.46 : 0.32), style: style)
                    .rotationEffect(.degrees(-90))
            }
            if impact.share > 0 {
                Circle().trim(from: 0, to: min(1, impact.share))
                    .stroke(MacroPalette.calories, style: style)
                    .rotationEffect(.degrees(360 * impact.start - 90))
            }
            Text(impact.percentage)
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.55)
                .frame(width: 76)
        }
        .frame(width: 94, height: 94)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("This meal"))
        .accessibilityValue(Text(verbatim: impact.percentage))
        .accessibilityIdentifier("meal.share")
    }
}

struct CalorieReadout: View {
    let label: String
    let amount: Int
    let goal: Int
    let caption: String
    let progress: Double
    var readoutOpacity: Double = 1
    var impact: MealImpact? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        // Match the 18pt outer inset plus the 4pt hero padding on the right.
        // The readout owns the entire remaining column, independent of digit count.
        HStack(alignment: .center, spacing: 22) {
            VStack(spacing: 18) {
                Text(label)
                    .accessibilityHidden(impact != nil && goal > 0)
                    .contentTransition(.opacity)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(impact == nil ? MacroPalette.caption : MacroPalette.calories)

                Group {
                    if let impact, impact.goal > 0 {
                        MealImpactRing(impact: impact)
                    } else {
                        MacroRingView(progress: progress,
                                      size: 94, lineWidth: 9, color: .primary) {
                            Image(systemName: "flame.fill")
                                .font(.system(size: 30, weight: .semibold))
                                .foregroundStyle(.primary)
                        }
                    }
                }
            }

            VStack(spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(amount.formatted())
                        .opacity(readoutOpacity)
                        .font(.system(size: 48, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)
                    if goal > 0 {
                        Text("/ \(goal.formatted())")
                            .font(.system(size: 20, weight: .semibold, design: .rounded))
                            .foregroundStyle(colorScheme == .dark ? MacroPalette.caption : Color.secondary.opacity(0.84))
                    }
                }
                // The ratio is a single numeric expression even when the surrounding UI mirrors.
                .environment(\.layoutDirection, .leftToRight)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.68)
                .frame(maxWidth: .infinity)
                .id(amount)
                .transition(AppMotion(reduceMotion).blurFade)

                Text(caption)
                    .font(.system(size: 17.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(MacroPalette.caption)
                    .contentTransition(.opacity)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 34)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Meal review countdown

struct AutoAddCountdownButton: View {
    static let height: CGFloat = 60
    private static let diameter: CGFloat = 40
    private static let inset = (height - diameter) / 2
    let jobId: String
    var paused: Bool = false
    let onConfirm: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private static let duration: TimeInterval = 15
    @State private var remaining = Self.duration
    @State private var fired = false
    @State private var lastTick = Date()
    @Environment(\.scenePhase) private var scenePhase

    private let timer = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()

    private var progress: Double {
        max(0, min(1, remaining / Self.duration))
    }

    private var secondsLeft: Int {
        max(1, Int(ceil(remaining)))
    }

    var body: some View {
        Button {
            triggerConfirm()
        } label: {
            HStack(spacing: Self.inset) {
                Text("Add to Today")
                    .font(.system(size: 16.5, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
                    // Balance the visual weight of the timer without moving the ring.
                    .padding(.leading, Self.diameter / 2)

                countdown
            }
            // Keep the ring concentric with the capsule's trailing end.
            .padding(.horizontal, Self.inset)
            .foregroundStyle(colorScheme == .dark ? Color(red: 0.08, green: 0.08, blue: 0.09) : Color.white)
            .frame(maxWidth: .infinity)
            .frame(height: Self.height)
            .background(
                Capsule()
                    .fill(colorScheme == .dark ? Color(red: 0.93, green: 0.93, blue: 0.95) : Color(red: 0.10, green: 0.10, blue: 0.11))
            )
        }
        .buttonStyle(ResponsivePress())
        .accessibilityLabel("Add to Today, auto-adding in \(secondsLeft) seconds")
        .onChange(of: jobId) { _ in
            fired = false
            remaining = Self.duration
            lastTick = Date()
        }
        .onAppear {
            fired = false
            remaining = Self.duration
            lastTick = Date()
        }
        .onChange(of: scenePhase) { _ in lastTick = Date() }
        .onChange(of: paused) { _ in lastTick = Date() }
        .onReceive(timer) { now in
            guard scenePhase == .active, !paused, !fired else {
                lastTick = now
                return
            }
            let delta = min(0.25, max(0, now.timeIntervalSince(lastTick)))
            lastTick = now
            remaining = max(0, remaining - delta)
            if remaining <= 0.001 {
                triggerConfirm()
            }
        }
    }

    private var countdown: some View {
        let stroke: CGFloat = 2.5
        let ink: Color = colorScheme == .dark ? .black : .white
        return ZStack {
            Circle().strokeBorder(ink.opacity(0.26), lineWidth: stroke)
            Circle()
                .inset(by: stroke / 2)
                .trim(from: 0, to: CGFloat(progress))
                .stroke(ink, style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .linear(duration: 0.05), value: progress)

            // A long translation of “seconds” must never spill outside the ring.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0.5) {
                    Text("\(secondsLeft)")
                    Text("s")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .offset(y: -1)
                }.fixedSize()
                Text("\(secondsLeft)")
            }
            .font(.system(size: 14, weight: .heavy, design: .rounded))
            .monospacedDigit()
            .frame(width: Self.diameter - 10)
        }
        .frame(width: Self.diameter, height: Self.diameter)
        .accessibilityHidden(true)
    }

    private func triggerConfirm() {
        guard !fired else { return }
        fired = true
        onConfirm()
    }
}


// Shared by the paywall wordmark and the compact trial badge on Profile.
struct UnlimitedPillStyle: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let gradientColors: [Color] = colorScheme == .dark
            ? [
                Color(red: 1.000, green: 0.960, blue: 0.780),
                Color(red: 0.960, green: 0.800, blue: 0.280)
            ]
            : [
                Color(red: 0.200, green: 0.165, blue: 0.030),
                Color(red: 0.520, green: 0.430, blue: 0.075),
                Color(red: 0.740, green: 0.600, blue: 0.095)
            ]

        return content
            .foregroundStyle(LinearGradient(colors: gradientColors, startPoint: .leading, endPoint: .trailing))
            .background(
                Capsule()
                    .fill(
                        colorScheme == .dark
                            ? Color.white.opacity(0.08)
                            : Color.white.opacity(0.76)
                    )
            )
            .macroGlass(
                in: Capsule(),
                tint: colorScheme == .dark ? Color.white.opacity(0.06) : Color.white.opacity(0.22),
                fallbackOpacity: 0.24
            )
    }
}

// The renderer owns the clock. An interrupted SwiftUI update cannot skip the
// launch or restart a word when a new ingredient arrives.
struct ScanInk: UIViewRepresentable {
    let job: ScanJob
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutDirection) private var direction

    func makeUIView(context: Context) -> InkStage { InkStage() }

    func updateUIView(_ stage: InkStage, context: Context) {
        stage.configure(labels: job.previewLabels, active: phase == .active,
                        dark: scheme == .dark, rtl: direction == .rightToLeft)
    }

    static func dismantleUIView(_ stage: InkStage, coordinator: ()) { stage.stop() }
}

final class InkStage: UIView {
    private var labels: [String] = []
    private var active = false
    private var dark = false
    private var rtl = false
    private var sequence: Task<Void, Never>?
    private let topics = [String(localized: "Serving size"), String(localized: "Protein"),
                          String(localized: "Carbs"), String(localized: "Fat"), String(localized: "Calories")]

    func configure(labels: [String], active: Bool, dark: Bool, rtl: Bool) {
        self.labels = labels
        if !active || dark != self.dark || rtl != self.rtl { stop() }
        self.active = active
        self.dark = dark
        self.rtl = rtl
        startIfNeeded()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stop() } else { startIfNeeded() }
    }

    func stop() {
        sequence?.cancel()
        sequence = nil
        layer.sublayers?.forEach { $0.removeFromSuperlayer() }
    }

    private func startIfNeeded() {
        guard active, window != nil, sequence == nil else { return }
        isUserInteractionEnabled = false
        sequence = Task { [weak self] in
            var shown = Set<String>()
            var index = 0, topic = 0
            do {
                try await Task.sleep(for: .milliseconds(260))
                while !Task.isCancelled {
                    guard let self else { return }
                    let label: String
                    if let next = labels.first(where: { !shown.contains($0) && $0.count <= 18 }) {
                        label = next
                        shown.insert(next)
                    } else {
                        label = topics[topic % topics.count]
                        topic += 1
                    }
                    launch(label, index: index)
                    if index < 4 { Haptics.play(.inkLaunch) }
                    try await Task.sleep(for: .milliseconds(1410))
                    if index < 4 { Haptics.play(.inkReturn) }
                    try await Task.sleep(for: .milliseconds(index < 6 ? 165 : 330))
                    index += 1
                }
            } catch { return }
        }
    }

    // A soft tapered ink stroke stands in for the lettering during fast travel.
    // Draw the feathered edge once, rather than blurring or sampling every glyph.
    private static func brush(_ ink: UIColor) -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(size: CGSize(width: 100, height: 28), format: format).image { image in
            let c = image.cgContext
            for i in 1...22 {
                let radius = CGFloat(i) * 0.57
                let path = CGMutablePath()
                path.move(to: CGPoint(x: 0, y: 14))
                path.addCurve(to: CGPoint(x: 99, y: 14),
                              control1: CGPoint(x: 49, y: 14 - radius * 0.4),
                              control2: CGPoint(x: 95, y: 14 - radius * 1.6))
                path.addCurve(to: CGPoint(x: 0, y: 14),
                              control1: CGPoint(x: 96, y: 14 + radius * 1.6),
                              control2: CGPoint(x: 43, y: 14 + radius * 0.4))
                c.setFillColor(ink.withAlphaComponent(0.15 * (1 - CGFloat(i) / 23)).cgColor)
                c.addPath(path)
                c.fillPath()
            }
        }.cgImage
    }

    private static let lightStroke = brush(.black)
    private static let darkStroke = brush(.white)

    private func launch(_ text: String, index: Int) {
        let font = UIFont(name: PenStrokes.face, size: 24) ?? .systemFont(ofSize: 23, weight: .semibold)
        let ink: UIColor = dark ? .white : .black
        let paper: UIColor = dark ? .black : .white
        let attr: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
        let size = (text as NSString).size(withAttributes: attr)
        let width = ceil(size.width) + 8
        let height = ceil(size.height) + 8
        guard width > 8, width < 1024, height < 128 else { return }
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height)).image { _ in
            var edge = attr
            edge[.strokeWidth] = 12
            edge[.strokeColor] = paper.withAlphaComponent(0.92)
            let origin = CGPoint(x: 4, y: 4)
            (text as NSString).draw(at: origin, withAttributes: edge)
            (text as NSString).draw(at: origin, withAttributes: attr)
        }
        let scale = min(1, 142 / width)
        let high = index.isMultiple(of: 2)
        let sign: CGFloat = rtl ? -1 : 1
        let x: CGFloat = high ? 104 : 173
        let lift: CGFloat = high ? 93 : 71
        let lean: CGFloat = high ? -0.10 : 0.063
        let duration = 1.55
        func point(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint {
            CGPoint(x: rtl ? bounds.width - dx : dx, y: bounds.height - 12 - dy)
        }
        func track(_ key: String, _ times: [NSNumber], _ values: [Any]) -> CAKeyframeAnimation {
            let a = CAKeyframeAnimation(keyPath: key)
            a.values = values
            a.keyTimes = times
            a.duration = duration
            return a
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let flight = CALayer()
        flight.frame = bounds
        // Separate curved strokes on the way out and back. Their heads catch
        // the baseline in flight, with no glyphs stretched into the thumbnail.
        for returning in [false, true] {
            let stroke = CALayer()
            stroke.bounds = CGRect(x: 0, y: 0, width: 100, height: 28)
            stroke.contents = dark ? Self.darkStroke : Self.lightStroke
            stroke.opacity = 0
            flight.addSublayer(stroke)
            var centers = [NSValue](), transforms = [NSValue]()
            let times = (0...32).map { NSNumber(value: Double($0) / 32) }
            for sample in times {
                let t = CGFloat(sample.doubleValue)
                let u = returning ? 1 - t * t : 1 - (1 - t) * (1 - t)
                let bend: CGFloat = returning ? 12 : -23
                let dx = 28 + (x - 28) * u + bend * sin(.pi * u)
                let dy = 2 + (lift - 2) * u + 9 * sin(.pi * u)
                let vx = sign * (x - 28 + bend * .pi * cos(.pi * u))
                let vy = 2 - lift - 9 * .pi * cos(.pi * u)
                let angle = atan2(vy, vx) + (returning ? .pi : 0)
                let sweep = sin(.pi * u)
                let length = 0.07 + (high ? 0.56 : 0.76) * sweep
                let pose = CGAffineTransform(rotationAngle: angle).scaledBy(x: length, y: 0.45 + 0.65 * sweep)
                centers.append(NSValue(cgPoint: point(dx, dy)))
                transforms.append(NSValue(caTransform3D: CATransform3DMakeAffineTransform(pose)))
            }
            let streak = CAAnimationGroup()
            streak.duration = 0.31
            streak.beginTime = returning ? duration - streak.duration : 0
            let alpha = track("opacity", [0, 0.15, 0.42, 0.75, 1],
                              returning ? [0, 0.22, 0.92, 1, 0] : [0, 1, 0.94, 0.3, 0])
            let paths = [track("position", times, centers), track("transform", times, transforms), alpha]
            for path in paths { path.duration = streak.duration }
            streak.animations = paths
            let clock = CAAnimationGroup()
            clock.animations = [streak]
            clock.duration = duration
            stroke.add(clock, forKey: "streak")
        }

        let word = CALayer()
        word.bounds = CGRect(x: 0, y: 0, width: width * scale, height: height * scale)
        word.contents = image.cgImage
        word.contentsScale = image.scale
        word.opacity = 0
        flight.addSublayer(word)
        // A slight overshoot, a long readable hang, then a small anticipatory lift.
        let times: [NSNumber] = [0, 0.07, 0.14, 0.24, 0.38, 0.66, 0.76, 0.85, 0.94, 1]
        let positions = [point(28, 0), point(x - 32, lift - 28), point(x - 9, lift - 3),
                         point(x, lift + 5), point(x + 2, lift), point(x + 4, lift - 2),
                         point(x + 7, lift + 4), point(x + 1, lift - 2),
                         point(x - 26, lift - 29), point(28, 0)]
        let floats = track("position", times, positions.map { NSValue(cgPoint: $0) })
        floats.calculationMode = .cubic
        let angles: [CGFloat] = [-0.22, -0.22, lean - 0.07, lean, lean, lean + 0.025,
                                 lean + 0.06, lean, 0.18, 0.18]
        let group = CAAnimationGroup()
        group.duration = duration
        group.animations = [
            floats,
            track("transform.rotation.z", times, angles.map { $0 * sign }),
            track("transform.scale", times, [0.86, 0.86, 0.96, 1.035, 1, 1, 1.02, 1, 0.92, 0.92]),
            track("opacity", times, [0, 0, 0.82, 1, 1, 1, 1, 0.88, 0, 0])
        ]
        word.add(group, forKey: "hang")
        layer.addSublayer(flight)
        CATransaction.commit()
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.16) { [weak flight] in
            flight?.removeFromSuperlayer()
        }
    }
}
