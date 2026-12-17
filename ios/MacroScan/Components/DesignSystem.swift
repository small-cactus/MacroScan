import Combine
import CoreHaptics
import SwiftUI
import UIKit

// MARK: - Haptics

enum Haptics {
    // Short transients line up with the opening spring and the settling checkmark.
    enum Cue {
        case unfold, settle, saved
        var beats: [(time: Double, strength: Float, sharpness: Float)] {
            switch self {
            case .unfold: return [(0, 0.44, 0.22), (0.055, 0.32, 0.54), (0.105, 0.22, 0.85)]
            case .settle: return [(0, 0.24, 0.86), (0.065, 0.45, 0.26)]
            case .saved: return [(0, 0.28, 0.32), (0.065, 0.5, 0.62), (0.16, 0.62, 0.85)]
            }
        }
    }

    @MainActor private static var engine: CHHapticEngine?
    @MainActor private static var lastTick = -Double.infinity
    @MainActor private static let tickFeedback = UISelectionFeedbackGenerator()

    @MainActor static func tick(major: Bool = false) {
        let now = CACurrentMediaTime()
        guard now - lastTick > 0.045 else { return }
        lastTick = now
        if major { impact(.rigid) } else { tickFeedback.selectionChanged() }
        tickFeedback.prepare()
    }

    @MainActor static func play(_ cue: Cue) {
        guard UIApplication.shared.applicationState == .active else { return }
        if CHHapticEngine.capabilitiesForHardware().supportsHaptics {
            do {
                if engine == nil {
                    let generator = try CHHapticEngine()
                    generator.playsHapticsOnly = true
                    generator.isAutoShutdownEnabled = true
                    engine = generator
                }
                if let engine {
                    let events = cue.beats.map { beat in
                        CHHapticEvent(eventType: .hapticTransient, parameters: [
                            .init(parameterID: .hapticIntensity, value: beat.strength),
                            .init(parameterID: .hapticSharpness, value: beat.sharpness)
                        ], relativeTime: beat.time)
                    }
                    try engine.start()
                    let player = try engine.makePlayer(with: CHHapticPattern(events: events, parameters: []))
                    try player.start(atTime: CHHapticTimeImmediate)
                    return
                }
            } catch {
                engine = nil
            }
        }
        if cue == .saved { success() } else { impact(.light) }
    }

    static func selection() {
        UISelectionFeedbackGenerator().selectionChanged()
    }
    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .medium) {
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }
    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
    static func warning() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
}

struct MacroHeader<Actions: View>: View {
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 8) {
            Image("MacroScanIcon").renderingMode(.template).resizable().scaledToFit()
                .frame(width: 44, height: 44).accessibilityHidden(true)
            Text("macroscan")
                .roundedFont(29, weight: .bold)
                .tracking(-0.7)
                .lineLimit(1).minimumScaleFactor(0.58)
                .accessibilityAddTraits(.isHeader)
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

    var control: Animation { reduced ? fade : .spring(response: 0.27, dampingFraction: 0.86) }
    var handoff: Animation { reduced ? fade : .spring(response: 0.44, dampingFraction: 0.91) }
    var exit: Animation { reduced ? fade : .easeOut(duration: 0.21) }
    var fade: Animation { .easeInOut(duration: 0.16) }

    var blurFade: AnyTransition {
        if reduced { return .opacity }
        return AnyTransition.modifier(active: BlurFade(radius: 5), identity: BlurFade(radius: 0))
            .combined(with: .opacity)
    }

    var row: AnyTransition {
        reduced ? .opacity : .asymmetric(
            insertion: .offset(y: 14).combined(with: .scale(scale: 0.97, anchor: .top)).combined(with: blurFade),
            removal: blurFade.animation(exit)
        )
    }

    var tray: AnyTransition {
        reduced ? .opacity : .asymmetric(
            insertion: .offset(y: 30).combined(with: .scale(scale: 0.88, anchor: .bottom)).combined(with: blurFade),
            removal: .scale(scale: 0.94).combined(with: blurFade).animation(fade)
        )
    }

    var review: AnyTransition {
        reduced ? .opacity : .asymmetric(
            insertion: .offset(y: 76).combined(with: .scale(scale: 0.93, anchor: .bottom)).combined(with: blurFade),
            removal: .offset(y: 46).combined(with: .scale(scale: 0.96, anchor: .bottom)).combined(with: blurFade).animation(exit)
        )
    }

    func page(forward: Bool) -> AnyTransition {
        let distance: CGFloat = forward ? 18 : -18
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

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(configuration.isPressed ? .easeOut(duration: 0.09) : AppMotion(reduceMotion).control,
                       value: configuration.isPressed)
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
                let topHeight = geo.size.height * (colorScheme == .dark ? 0.40 : 0.45)
                let w = geo.size.width * 1.25

                ZStack {
                    if colorScheme == .dark {
                        // Warm charcoal fades into a hint of sage above the journal.
                        RadialGradient(
                            colors: [Color(red: 0.38, green: 0.30, blue: 0.24).opacity(0.54), .clear],
                            center: .init(x: 0.16, y: 0.05),
                            startRadius: 10,
                            endRadius: w * 0.62
                        )
                        RadialGradient(
                            colors: [Color(red: 0.27, green: 0.30, blue: 0.28).opacity(0.56), .clear],
                            center: .init(x: 0.54, y: 0.0),
                            startRadius: 10,
                            endRadius: w * 0.65
                        )
                        RadialGradient(
                            colors: [Color(red: 0.17, green: 0.36, blue: 0.26).opacity(0.49), .clear],
                            center: .init(x: 0.88, y: 0.08),
                            startRadius: 10,
                            endRadius: w * 0.58
                        )
                    } else {
                        // Soft multi-color pastel aurora (warm peach-rose + sky blue + soft mint-gold)
                        RadialGradient(
                            colors: [Color(red: 1.00, green: 0.79, blue: 0.72).opacity(0.75), .clear],
                            center: .init(x: 0.12, y: 0.02),
                            startRadius: 8,
                            endRadius: w * 0.62
                        )
                        RadialGradient(
                            colors: [Color(red: 0.72, green: 0.86, blue: 1.00).opacity(0.78), .clear],
                            center: .init(x: 0.55, y: 0.0),
                            startRadius: 8,
                            endRadius: w * 0.66
                        )
                        RadialGradient(
                            colors: [Color(red: 0.73, green: 0.95, blue: 0.85).opacity(0.72), .clear],
                            center: .init(x: 0.92, y: 0.06),
                            startRadius: 8,
                            endRadius: w * 0.56
                        )
                    }

                    // Frosted diffusion veil melting smoothly to zero ~3/4 up the screen
                    Rectangle()
                        .fill(.ultraThinMaterial)
                        .opacity(colorScheme == .dark ? 0.20 : 0.30)
                }
                .opacity(colorScheme == .dark ? 0.20 : 0.73)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0.0),
                            .init(color: .black.opacity(0.75), location: 0.46),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(height: topHeight)
            }
        }
        .ignoresSafeArea()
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
        case .search: return Color(red: 0.14, green: 0.72, blue: 0.42)   // USDA Emerald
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

// MARK: - Apple Activity-Style Circular Progress Ring (Supports Multi-Lap Over-100% Wrapping!)

/// Renders a circular progress ring that supports Apple Watch Activity-style over-100% wrapping:
/// when `progress > 1.0`, lap 2 wraps cleanly over the full base ring with a crisp leading-tip
/// lap shadow so you can immediately see how far past 100% you went without turning the ring red.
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

    private var baseLap: Double {
        min(1.0, max(0.0, progress))
    }

    private var overflowLap: Double {
        guard progress > 1.005 else { return 0.0 }
        return min(0.98, progress - 1.0)
    }

    private var overflowTipAngle: Angle {
        .degrees(-90.0 + overflowLap * 360.0)
    }

    var body: some View {
        let radius = (size - lineWidth) / 2.0

        ZStack {
            // Track
            Circle()
                .stroke(resolvedTrack, lineWidth: lineWidth)

            // Keep the arc mounted so it grows from the logged amount, then hands
            // off to the solid stroke on save. A second inset lap shows overages.
            let preview = max(progress, previewProgress ?? progress)
            let ghost = color.opacity(colorScheme == .dark ? 0.57 : 0.34)
            Circle()
                .trim(from: CGFloat(baseLap), to: CGFloat(min(1, preview)))
                .stroke(ghost, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Circle()
                .inset(by: lineWidth * 1.08)
                .trim(from: CGFloat(min(1, max(0, progress - 1))),
                      to: CGFloat(min(1, max(0, preview - 1))))
                .stroke(ghost, style: StrokeStyle(lineWidth: lineWidth * 0.55, lineCap: .round))
                .rotationEffect(.degrees(-90))

            // Lap 1 (0% -> 100%)
            Circle()
                .trim(from: 0, to: CGFloat(baseLap))
                .stroke(
                    color,
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))

            // Apple Activity-style Lap 2 (>100% overlap with distinct leading-cap shadow!)
            if overflowLap > 0.005 {
                // Subtle shadow cast by the overlapping lap 2 head onto lap 1
                let rad = overflowTipAngle.radians
                let tipX = cos(rad) * radius
                let tipY = sin(rad) * radius

                Circle()
                    .trim(from: 0, to: CGFloat(overflowLap))
                    .stroke(
                        color,
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.65 : 0.34), radius: lineWidth * 0.45, x: 0, y: 0)

                // Crisp Apple-style lap-head dot with soft inner highlight so lap 2 is unmistakably readable
                Circle()
                    .fill(color)
                    .frame(width: lineWidth, height: lineWidth)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                (colorScheme == .dark ? Color.black : Color.white).opacity(0.45),
                                lineWidth: max(1.0, lineWidth * 0.16)
                            )
                    )
                    .shadow(color: Color.black.opacity(0.42), radius: 2.5, x: 0, y: 0)
                    .offset(x: tipX, y: tipY)
            }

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

struct CalorieReadout: View {
    let label: String
    let amount: Int
    let goal: Int
    let caption: String
    let progress: Double
    var preview: Double? = nil
    var readoutOpacity: Double = 1

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        // Match the 18pt outer inset plus the 4pt hero padding on the right.
        // The readout owns the entire remaining column, independent of digit count.
        HStack(alignment: .center, spacing: 22) {
            VStack(spacing: 18) {
                Text(label)
                    .contentTransition(.opacity)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(MacroPalette.caption)

                MacroRingView(
                    progress: progress,
                    previewProgress: preview,
                    size: 94,
                    lineWidth: 9,
                    color: .primary
                ) {
                    Image(systemName: "flame.fill")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.primary)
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

            HStack(spacing: 0.5) {
                Text("\(secondsLeft)")
                    .font(.system(size: 14, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                // Center the lowercase unit against the height of the numerals.
                Text("s")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .offset(y: -1)
            }
            .fixedSize()
        }
        .frame(width: Self.diameter, height: Self.diameter)
        .accessibilityHidden(true)
    }

    private func triggerConfirm() {
        guard !fired else { return }
        fired = true
        Haptics.play(.saved)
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
