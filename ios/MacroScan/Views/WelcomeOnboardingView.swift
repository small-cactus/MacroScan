import SwiftUI
import UIKit

// MARK: - Onboarding Data Models

private enum OnboardingGender: String, CaseIterable, Identifiable {
    case male = "Male"
    case female = "Female"
    case other = "Other"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .male: return "figure.stand"
        case .female: return "figure.stand.dress"
        case .other: return "person.fill"
        }
    }
}

private enum OnboardingActivity: String, CaseIterable, Identifiable {
    case light = "Mostly at a desk"
    case moderate = "Work out 2–4× a week"
    case active = "Active almost every day"
    case athlete = "Intense daily training"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .light: return "figure.walk"
        case .moderate: return "figure.run"
        case .active: return "figure.strengthtraining.traditional"
        case .athlete: return "flame.fill"
        }
    }

    var multiplier: Double {
        switch self {
        case .light: return 1.25
        case .moderate: return 1.48
        case .active: return 1.62
        case .athlete: return 1.78
        }
    }
}

private enum OnboardingGoal: String, CaseIterable, Identifiable {
    case lose = "Lose Weight"
    case maintain = "Maintain Weight"
    case gain = "Build & Gain"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .lose: return "arrow.down.right"
        case .maintain: return "equal"
        case .gain: return "arrow.up.right"
        }
    }
}

private struct OnboardingPaceOption: Identifiable, Hashable {
    let id: String
    let label: String
    let lbPerWeek: Double

    /// Daily kcal delta (3500 kcal ≈ 1 lb)
    var calorieDelta: Double {
        (lbPerWeek * 3500.0) / 7.0
    }

    /// Evidence-based safe weight-loss options (CDC / NIH: up to 2.0 lb/week)
    static let lossOptions: [OnboardingPaceOption] = [
        .init(id: "loss-0.5", label: "0.5 lb / week", lbPerWeek: 0.5),
        .init(id: "loss-1.0", label: "1.0 lb / week", lbPerWeek: 1.0),
        .init(id: "loss-1.5", label: "1.5 lb / week", lbPerWeek: 1.5),
        .init(id: "loss-2.0", label: "2.0 lb / week", lbPerWeek: 2.0)
    ]

    /// Evidence-based lean-gain options (up to 1.0 lb/week to minimize excess fat gain)
    static let gainOptions: [OnboardingPaceOption] = [
        .init(id: "gain-0.25", label: "0.25 lb / week", lbPerWeek: 0.25),
        .init(id: "gain-0.5", label: "0.5 lb / week", lbPerWeek: 0.5),
        .init(id: "gain-0.75", label: "0.75 lb / week", lbPerWeek: 0.75),
        .init(id: "gain-1.0", label: "1.0 lb / week", lbPerWeek: 1.0)
    ]
}

enum OnboardingStep: Hashable {
    case welcome
    case gender
    case age
    case body
    case activity
    case goal
    case pace
    case loading
    case blueprint
}

// MARK: - Full Native Multi-Step Onboarding

struct WelcomeOnboardingView: View {
    var initialStep: OnboardingStep = .welcome
    var onComplete: (() -> Void)? = nil

    @EnvironmentObject private var journal: JournalStore
    @EnvironmentObject private var subscription: SubscriptionManager
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var step: OnboardingStep
    @State private var advancing = true
    private var motion: AppMotion { AppMotion(reduceMotion) }

    // Guided user inputs
    @State private var gender: OnboardingGender? = nil
    @State private var ageInt: Int = 26
    @State private var useMetric: Bool = false
    @State private var heightInchesInt: Int = 69   // 5' 9"
    @State private var heightCmInt: Int = 175
    @State private var weightLbsInt: Int = 165
    @State private var weightKgInt: Int = 75
    @State private var activity: OnboardingActivity? = nil
    @State private var goal: OnboardingGoal? = nil
    @State private var selectedPace: OnboardingPaceOption = OnboardingPaceOption.lossOptions[1]

    init(initialStep: OnboardingStep = .welcome, onComplete: (() -> Void)? = nil) {
        self.initialStep = initialStep
        self.onComplete = onComplete
        _step = State(initialValue: initialStep)
    }

    /// Progress bar ALWAYS assumes the full 7-step flow (including Pace) up front so picking Lose/Gain
    /// never shrinks progress — and picking Maintain smoothly INCREASES progress by skipping Pace!
    private var questionSequence: [OnboardingStep] {
        if goal == .maintain {
            return [.gender, .age, .body, .activity, .goal, .blueprint]
        }
        return [.gender, .age, .body, .activity, .goal, .pace, .blueprint]
    }

    private var progressFraction: Double {
        guard let idx = questionSequence.firstIndex(of: step) else {
            return step == .loading ? 0.94 : 0.0
        }
        return Double(idx + 1) / Double(questionSequence.count)
    }

    private var activePaceOptions: [OnboardingPaceOption] {
        goal == .gain ? OnboardingPaceOption.gainOptions : OnboardingPaceOption.lossOptions
    }

    private var recommendedCalories: Double {
        let resolvedHeightCm = useMetric ? Double(heightCmInt) : Double(heightInchesInt) * 2.54
        let resolvedWeightKg = useMetric ? Double(weightKgInt) : Double(weightLbsInt) * 0.453592
        let genderOffset: Double = switch gender {
        case .male: 5
        case .female: -161
        default: -78
        }
        let bmr = 10.0 * resolvedWeightKg + 6.25 * resolvedHeightCm - 5.0 * Double(ageInt) + genderOffset
        let tdee = bmr * (activity?.multiplier ?? 1.48)
        var target = tdee
        if goal == .lose { target -= selectedPace.calorieDelta }
        else if goal == .gain { target += selectedPace.calorieDelta }
        let minFloor: Double = gender == .female ? 1200 : 1500
        return max(minFloor, (target / 10.0).rounded() * 10.0)
    }

    private var activeBlueprintGoals: DailyGoals {
        let calories = Int(recommendedCalories)
        let proteins = Int(round((Double(calories) * 0.30) / 4.0))
        let fats = Int(round((Double(calories) * 0.27) / 9.0))
        let carbs = max(40, Int(round((Double(calories) - Double(proteins * 4) - Double(fats * 9)) / 4.0)))
        return DailyGoals(calories: calories, proteins: proteins, carbohydrates: carbs, fats: fats)
    }

    private var canContinueCurrentStep: Bool {
        switch step {
        case .gender: return gender != nil
        case .activity: return activity != nil
        case .goal: return goal != nil
        default: return true
        }
    }

    var body: some View {
        ZStack {
            if step == .welcome {
                OriginalWelcomeHeroView(
                    onContinue: {
                        advancing = true
                        Haptics.impact(.medium)
                        withAnimation(motion.handoff) {
                            step = .gender
                        }
                    }
                )
                .transition(motion.blurFade)
            } else if step == .loading {
                BlackLiquidLoadingView {
                    Haptics.play(.saved)
                    withAnimation(motion.handoff) {
                        step = .blueprint
                    }
                }
                .transition(motion.blurFade)
            } else {
                guidedStepShell
                    .transition(motion.blurFade)
            }
        }
        .fontDesign(.rounded)
    }

    // MARK: - Guided steps

    private var guidedStepShell: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                backButton

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.09))
                        Capsule()
                            .fill(Color.primary)
                            .frame(width: max(12, geo.size.width * progressFraction))
                            .animation(reduceMotion ? nil : motion.handoff, value: progressFraction)
                    }
                }
                .frame(height: 8)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 16)

            Group {
                switch step {
                case .gender: genderStep
                case .age: ageStep
                case .body: bodyStep
                case .activity: activityStep
                case .goal: goalStep
                case .pace: paceStep
                case .blueprint: blueprintStep
                default: EmptyView()
                }
            }
            .id(step)
            .transition(motion.page(forward: advancing))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 22)

            // Bottom Liquid Glass Primary CTA
            liquidGlassPrimaryButton(
                title: "Continue",
                enabled: canContinueCurrentStep
            ) {
                Haptics.impact(.medium)
                advancing = true
                withAnimation(motion.handoff) {
                    goNext()
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 10)
            .padding(.bottom, 18)
        }
        .background(MacroCanvasBackground())
    }

    private var backButton: some View {
        Button {
            Haptics.impact(.soft)
            advancing = false
            withAnimation(motion.handoff) {
                goBack()
            }
        } label: {
            Image(systemName: "chevron.left")
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(ResponsivePress())
        .accessibilityLabel("Back")
    }

    @ViewBuilder
    private func liquidGlassPrimaryButton(title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        if #available(iOS 26.0, *) {
            Button(action: action) {
                Text(title)
                    .roundedFont(17.5, weight: .bold)
                    .foregroundStyle(colorScheme == .dark ? .black : .white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .tint(enabled ? (colorScheme == .dark ? .white : .black) : Color.primary.opacity(0.22))
            .disabled(!enabled)
        } else {
            Button(action: action) {
                Text(title)
                    .roundedFont(17.5, weight: .bold)
                    .foregroundStyle(colorScheme == .dark ? .black : .white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 56)
                    .background(Capsule().fill(enabled ? Color.primary : Color.primary.opacity(0.18)))
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
        }
    }

    // MARK: - Step 1: Gender

    private var genderStep: some View {
        VStack(alignment: .leading, spacing: 26) {
            Text("Choose your gender")
                .roundedFont(32, weight: .bold)
                .tracking(-0.6)

            VStack(spacing: 12) {
                ForEach(OnboardingGender.allCases) { item in
                    optionCard(
                        title: item.rawValue,
                        symbol: item.symbol,
                        selected: gender == item
                    ) {
                        gender = item
                    }
                }
            }
            Spacer()
        }
    }

    // MARK: - Step 2: Age (ZERO Container — Custom Smooth Vertical Scroll Picker, Not a Rolling Wheel!)

    private var ageStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("How old are you?")
                .roundedFont(32, weight: .bold)
                .tracking(-0.6)

            Spacer(minLength: 4)

            VerticalScrollNumberPicker(
                selection: $ageInt,
                range: 13...95,
                unitLabel: "years old"
            )
            .frame(maxWidth: .infinity)
            .frame(height: 320)

            Spacer(minLength: 4)
        }
    }

    // MARK: - Step 3: Height & Weight (Horizontal Measure Ruler Sliders with Large Deadzones!)

    private var bodyStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center) {
                Text("Height & weight")
                    .roundedFont(30, weight: .bold)
                    .tracking(-0.6)
                    .lineLimit(1).minimumScaleFactor(0.64)

                Spacer()

                HStack(spacing: 2) {
                    unitPill("US", active: !useMetric) {
                        if useMetric {
                            Haptics.selection()
                            heightInchesInt = max(48, min(86, Int(round(Double(heightCmInt) / 2.54))))
                            weightLbsInt = max(80, min(360, Int(round(Double(weightKgInt) / 0.453592))))
                            useMetric = false
                        }
                    }
                    unitPill("Metric", active: useMetric) {
                        if !useMetric {
                            Haptics.selection()
                            heightCmInt = max(125, min(220, Int(round(Double(heightInchesInt) * 2.54))))
                            weightKgInt = max(36, min(165, Int(round(Double(weightLbsInt) * 0.453592))))
                            useMetric = true
                        }
                    }
                }
                .padding(3)
                .macroSurface(in: Capsule(), fallback: Color.primary.opacity(0.07))
            }

            Spacer(minLength: 8)

            // Height Horizontal Measure Ruler
            VStack(spacing: 10) {
                Text("Height")
                    .roundedFont(14, weight: .semibold)
                    .foregroundStyle(MacroPalette.caption)

                Text(heightReadout)
                    .font(.system(size: 46, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(.primary)

                if useMetric {
                    HorizontalMeasureRuler(
                        value: $heightCmInt,
                        range: 130...220,
                        majorStep: 10,
                        mediumStep: 5,
                        tickSpacing: 18
                    )
                    .frame(height: 68)
                } else {
                    HorizontalMeasureRuler(
                        value: $heightInchesInt,
                        range: 52...84,
                        majorStep: 12,
                        mediumStep: 6,
                        tickSpacing: 22
                    )
                    .frame(height: 68)
                }
            }

            Spacer(minLength: 16)

            // Weight Horizontal Measure Ruler
            VStack(spacing: 10) {
                Text("Weight")
                    .roundedFont(14, weight: .semibold)
                    .foregroundStyle(MacroPalette.caption)

                Text(weightReadout)
                    .font(.system(size: 46, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(.primary)

                if useMetric {
                    HorizontalMeasureRuler(
                        value: $weightKgInt,
                        range: 36...165,
                        majorStep: 10,
                        mediumStep: 5,
                        tickSpacing: 18
                    )
                    .frame(height: 68)
                } else {
                    HorizontalMeasureRuler(
                        value: $weightLbsInt,
                        range: 80...350,
                        majorStep: 10,
                        mediumStep: 5,
                        tickSpacing: 18
                    )
                    .frame(height: 68)
                }
            }

            Spacer(minLength: 8)
        }
    }

    private func unitPill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .roundedFont(13, weight: .bold)
                .foregroundStyle(active ? (colorScheme == .dark ? .black : .white) : .secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background {
                    if active {
                        Capsule().fill(Color.primary)
                    }
                }
        }
        .buttonStyle(.plain)
    }

    private var heightReadout: String {
        if useMetric {
            return "\(heightCmInt) cm"
        }
        return "\(heightInchesInt / 12)′ \(heightInchesInt % 12)″"
    }

    private var weightReadout: String {
        useMetric ? "\(weightKgInt) kg" : "\(weightLbsInt) lb"
    }

    // MARK: - Step 4: Activity

    private var activityStep: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("How active is your week?")
                .roundedFont(32, weight: .bold)
                .tracking(-0.6)

            VStack(spacing: 12) {
                ForEach(OnboardingActivity.allCases) { item in
                    optionCard(
                        title: item.rawValue,
                        symbol: item.symbol,
                        selected: activity == item
                    ) {
                        activity = item
                    }
                }
            }
            Spacer()
        }
    }

    // MARK: - Step 5: Goal

    private var goalStep: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("What’s your goal?")
                .roundedFont(32, weight: .bold)
                .tracking(-0.6)

            VStack(spacing: 12) {
                ForEach(OnboardingGoal.allCases) { item in
                    optionCard(
                        title: item.rawValue,
                        symbol: item.symbol,
                        selected: goal == item
                    ) {
                        goal = item
                        if item == .gain {
                            selectedPace = OnboardingPaceOption.gainOptions[1]
                        } else if item == .lose {
                            selectedPace = OnboardingPaceOption.lossOptions[1]
                        }
                    }
                }
            }
            Spacer()
        }
    }

    // MARK: - Pace and plan

    private var paceStep: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 24) {
                Text("Choose your pace")
                    .roundedFont(32, weight: .bold)
                    .tracking(-0.6)

                VStack(spacing: 12) {
                    ForEach(activePaceOptions) { item in
                        optionCard(title: item.label, symbol: nil, selected: selectedPace == item) {
                            selectedPace = item
                        }
                    }
                }
                Text("We offer a range of gradual paces to help you reach your goal. What’s safe for you depends on your health and circumstances.")
                    .font(.subheadline)
                    .foregroundStyle(MacroPalette.caption)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var blueprintStep: some View {
        let plan = activeBlueprintGoals
        return ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Your daily plan").roundedFont(32, weight: .bold).tracking(-0.6)
                Text(goal == .maintain || goal == nil ? "Maintain weight" :
                     "\(goal == .gain ? "Gain" : "Lose") \(selectedPace.label)")
                    .font(.headline).foregroundStyle(MacroPalette.caption)
                HStack(spacing: 20) {
                    MacroRingView(progress: 1, size: 84, lineWidth: 8, color: .primary) {
                        Image(systemName: "flame.fill").font(.largeTitle)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        Text(plan.calories.formatted())
                            .roundedFont(50, weight: .bold)
                            .minimumScaleFactor(0.7).lineLimit(1)
                        Text("calories per day").font(.headline).foregroundStyle(MacroPalette.caption)
                    }
                }
                .padding(.vertical, 26)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)

                VStack(spacing: 0) {
                    planRow("Protein", plan.proteins, MacroPalette.proteinIcon, MacroPalette.protein)
                    Divider()
                    planRow("Carbs", plan.carbohydrates, MacroPalette.carbsIcon, MacroPalette.carbs)
                    Divider()
                    planRow("Fat", plan.fats, MacroPalette.fatIcon, MacroPalette.fat)
                }
                .padding(.horizontal, 18)
                .macroCard(26)
                Text("These are starting targets. You can adjust them anytime in Insights.")
                    .font(.subheadline).foregroundStyle(MacroPalette.caption)
                    .lineSpacing(2).padding(.top, 6)
            }
        }
    }

    private func planRow(_ title: String, _ grams: Int, _ symbol: String, _ color: Color) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).foregroundStyle(color)
                .frame(width: 38, height: 38).background(color.opacity(0.12), in: Circle())
            Text(title)
            Spacer()
            Text("\(grams) g").monospacedDigit()
        }
        .font(.headline).padding(.vertical, 13)
        .accessibilityElement(children: .combine)
    }

    private func optionCard(title: String, symbol: String?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            guard !selected else { return }
            Haptics.play(.settle)
            withAnimation(motion.control) {
                action()
            }
        } label: {
            optionCardLabel(title: title, symbol: symbol, selected: selected)
                .frame(minHeight: 62)
                .background(selected ? Color.primary : MacroPalette.cardSurface(for: colorScheme),
                            in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(ResponsivePress())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func optionCardLabel(title: String, symbol: String?, selected: Bool) -> some View {
        HStack(spacing: 14) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(selected ? (colorScheme == .dark ? .black : .white) : .primary)
                    .frame(width: 30)
            }

            Text(title)
                .roundedFont(17, weight: .bold)
                .foregroundStyle(selected ? (colorScheme == .dark ? .black : .white) : .primary)

            Spacer()

            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 21))
                .scaleEffect(selected || reduceMotion ? 1 : 0.88)
                .foregroundStyle(selected ? (colorScheme == .dark ? .black : .white) : Color.primary.opacity(0.24))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
    }

    private func goBack() {
        switch step {
        case .gender: step = .welcome
        case .age: step = .gender
        case .body: step = .age
        case .activity: step = .body
        case .goal: step = .activity
        case .pace: step = .goal
        case .blueprint: step = (goal == .maintain ? .goal : .pace)
        default: step = .welcome
        }
    }

    private func goNext() {
        switch step {
        case .gender: step = .age
        case .age: step = .body
        case .body: step = .activity
        case .activity: step = .goal
        case .goal:
            if goal == .maintain {
                step = .loading
            } else {
                step = .pace
            }
        case .pace:
            step = .loading
        case .blueprint:
            finishOnboardingSilently(with: activeBlueprintGoals, showPaywall: true)
        default:
            break
        }
    }

    /// Works 100% anonymously without ever asking for an Apple ID!
    private func finishOnboardingSilently(with goals: DailyGoals, showPaywall: Bool) {
        journal.saveGoals(goals)
        if journal.profile == nil {
            journal.saveProfile(name: "Guest", appleLinked: false)
        }
        if journal.weights.isEmpty {
            let unit: WeightUnit = useMetric ? .kg : .lb
            journal.logWeight(Double(useMetric ? weightKgInt : weightLbsInt), in: unit, on: Date())
        }
        Haptics.success()
        Task {
            if let result = try? await MacroScanAPI.shared.startSession(appleIdentityToken: nil),
               let intro = result.introUntil {
                await MainActor.run {
                    journal.introUntilMs = intro
                }
            }
        }
        if showPaywall && !subscription.isUnlimited {
            subscription.presentPaywall(placement: "onboarding")
        }
        onComplete?()
    }

}

// Each numeral has the same center and baseline. The fixed unit label never moves a row.
private struct VerticalScrollNumberPicker: View {
    @Binding var selection: Int
    let range: ClosedRange<Int>
    let unitLabel: String

    var body: some View {
        ZStack {
            VStack {
                Divider()
                Spacer()
                Divider()
            }
            .frame(width: 224, height: AgeScroll.rowHeight)
            AgeScroll(selection: $selection, range: range)
                .mask(LinearGradient(colors: [.clear, .black, .black, .black, .clear],
                                     startPoint: .top, endPoint: .bottom))
            Text(unitLabel).roundedFont(15, weight: .semibold).foregroundStyle(MacroPalette.caption)
                .fixedSize().offset(x: 78, y: 11)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Age")
        .accessibilityValue("\(selection) \(unitLabel)")
        .accessibilityAdjustableAction { direction in
            let next = selection + (direction == .increment ? 1 : -1)
            if range.contains(next) { selection = next }
        }
    }
}

private struct AgeScroll: UIViewRepresentable {
    static let rowHeight: CGFloat = 64
    @Binding var selection: Int
    let range: ClosedRange<Int>

    func makeUIView(context: Context) -> NumberScroll {
        let view = NumberScroll(range: range, value: selection)
        view.changed = { selection = $0 }
        return view
    }

    func updateUIView(_ view: NumberScroll, context: Context) {
        view.changed = { selection = $0 }
        if view.value != selection, !view.isDragging, !view.isDecelerating {
            view.move(to: selection, animated: false)
        }
    }

    final class NumberScroll: UIScrollView, UIScrollViewDelegate {
        let range: ClosedRange<Int>
        var value: Int
        var changed: ((Int) -> Void)?
        private var labels: [UILabel] = []
        private var lastSize = CGSize.zero

        init(range: ClosedRange<Int>, value: Int) {
            self.range = range
            self.value = value
            super.init(frame: .zero)
            showsVerticalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            decelerationRate = .fast
            delegate = self
            let font = UIFont.monospacedDigitSystemFont(ofSize: 52, weight: .bold)
            for number in range {
                let label = UILabel()
                label.text = String(number)
                label.font = UIFont(descriptor: font.fontDescriptor.withDesign(.rounded) ?? font.fontDescriptor, size: 52)
                label.textAlignment = .center
                addSubview(label)
                labels.append(label)
            }
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != lastSize, bounds.height > 0 else { return }
            lastSize = bounds.size
            let height = AgeScroll.rowHeight
            contentSize = CGSize(width: bounds.width, height: bounds.height + CGFloat(range.count - 1) * height)
            for (i, label) in labels.enumerated() {
                label.bounds.size = CGSize(width: 108, height: height)
                label.center = CGPoint(x: bounds.midX, y: bounds.height / 2 + CGFloat(i) * height)
            }
            move(to: value, animated: false)
            updateAppearance()
        }

        func move(to number: Int, animated: Bool) {
            let offset = CGFloat(number - range.lowerBound) * AgeScroll.rowHeight
            setContentOffset(CGPoint(x: 0, y: offset), animated: animated)
        }

        private func number(at offset: CGFloat) -> Int {
            let index = Int((offset / AgeScroll.rowHeight).rounded())
            return min(range.upperBound, max(range.lowerBound, range.lowerBound + index))
        }

        @objc private func tapped(_ gesture: UITapGestureRecognizer) {
            let target = number(at: gesture.location(in: self).y - bounds.height / 2)
            move(to: target, animated: !UIAccessibility.isReduceMotionEnabled)
        }

        func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                       targetContentOffset: UnsafeMutablePointer<CGPoint>) {
            let next = number(at: targetContentOffset.pointee.y)
            targetContentOffset.pointee.y = CGFloat(next - range.lowerBound) * AgeScroll.rowHeight
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            updateAppearance()
            let next = number(at: contentOffset.y)
            guard next != value else { return }
            value = next
            changed?(next)
            Haptics.tick(major: next.isMultiple(of: 5))
        }

        private func updateAppearance() {
            for label in labels {
                let distance = abs(label.center.y - bounds.midY) / AgeScroll.rowHeight
                guard distance < 4 else { continue }
                let emphasis = 1 / (1 + 2 * distance * distance)
                let scale = 0.5 + 0.5 * emphasis
                label.transform = CGAffineTransform(scaleX: scale, y: scale)
                label.alpha = 0.13 + 0.87 * emphasis
            }
        }
    }
}

// MARK: - Horizontal Measure Ruler Slider (Large Deadzones for Effortless Exact Precision!)

private struct HorizontalMeasureRuler: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    let majorStep: Int
    let mediumStep: Int
    /// Generous spacing per unit (large deadzone!) so landing on an exact number is effortless
    var tickSpacing: CGFloat = 18

    @State private var scrolledID: Int?

    var body: some View {
        GeometryReader { geo in
            let sidePad = max(0, (geo.size.width - tickSpacing) / 2.0)

            ZStack {
                if #available(iOS 17.0, *) {
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .bottom, spacing: 0) {
                                ForEach(Array(range), id: \.self) { tick in
                                    rulerTick(tick: tick)
                                        .frame(width: tickSpacing, height: 56, alignment: .bottom)
                                        .id(tick)
                                }
                            }
                            .scrollTargetLayout()
                        }
                        .contentMargins(.horizontal, sidePad, for: .scrollContent)
                        .scrollTargetBehavior(.viewAligned)
                        .scrollPosition(id: $scrolledID, anchor: .center)
                        .onAppear {
                            scrolledID = value
                            DispatchQueue.main.async {
                                proxy.scrollTo(value, anchor: .center)
                            }
                        }
                        .onChange(of: scrolledID) { _, newValue in
                            if let newValue, newValue != value {
                                value = newValue
                                Haptics.tick(major: newValue.isMultiple(of: majorStep))
                            }
                        }
                        .onChange(of: value) { _, external in
                            if scrolledID != external {
                                scrolledID = external
                                proxy.scrollTo(external, anchor: .center)
                            }
                        }
                    }
                } else {
                    Slider(
                        value: Binding(
                            get: { Double(value) },
                            set: { value = Int($0.rounded()) }
                        ),
                        in: Double(range.lowerBound)...Double(range.upperBound),
                        step: 1
                    )
                    .tint(.primary)
                }

                // Crisp centered needle indicator
                VStack(spacing: 0) {
                    Capsule()
                        .fill(Color.primary)
                        .frame(width: 3, height: 48)
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
                .allowsHitTesting(false)
            }
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .black, location: 0.14),
                        .init(color: .black, location: 0.86),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
        }
    }

    private func rulerTick(tick: Int) -> some View {
        let isMajor = tick % majorStep == 0
        let isMedium = !isMajor && tick % mediumStep == 0
        let height: CGFloat = isMajor ? 34 : (isMedium ? 24 : 14)
        let width: CGFloat = isMajor ? 2.2 : 1.5
        let opacity: Double = isMajor ? 0.55 : (isMedium ? 0.34 : 0.18)

        return Capsule()
            .fill(Color.primary.opacity(opacity))
            .frame(width: width, height: height)
    }
}

// MARK: - Shipped WelcomeScreen.js and FloatingChips.js

private struct OriginalWelcomeHeroView: View {
    let onContinue: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var revealed = false
    @State private var logo = false
    @State private var raised = false
    @State private var cardVisible = false
    @State private var buttonVisible = false

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let cardHeight = h * 0.45
            let dark = scheme == .dark
            ZStack(alignment: .bottom) {
                ZStack(alignment: .topLeading) {
                    Image("WelcomeFood").resizable().scaledToFill()
                        .frame(width: w, height: h).clipped()
                        .overlay(Color.black.opacity(0.10))
                    Color.white.opacity(revealed ? 0 : 1)
                    WelcomeChip(title: "Avocado Toast", calories: 320, delay: 2)
                        .offset(x: w * 0.36, y: h * 0.105)
                    WelcomeChip(title: "Bread", calories: 265, delay: 2.1)
                        .offset(x: w * 0.60, y: h * 0.285)
                    WelcomeChip(title: "Olive", calories: 120, delay: 2.3)
                        .offset(x: w * 0.14, y: min(h * 0.435, h - cardHeight - 95))
                }
                .frame(width: w, height: h)

                VStack(spacing: 0) {
                    WelcomeLettering("This is MacroScan", delay: 1, ink: .primary)
                        .font(.system(size: w * 0.07, weight: .heavy)).tracking(-0.5)
                    WelcomeLettering("The easiest way to track your daily macros", delay: 1.2,
                                     ink: dark ? Color(white: 0.75) : Color(white: 0.32))
                        .font(.system(size: w * 0.044, weight: .medium)).tracking(0.2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 12)
                    Spacer(minLength: 12)
                    VStack(spacing: h < 750 ? 10 : 16) {
                        Button(action: onContinue) {
                            HStack(spacing: 8) {
                                Text("Get Started").font(.system(size: w * 0.045, weight: .semibold))
                                Image(systemName: "arrow.right").font(.system(size: 16, weight: .bold))
                            }
                            .foregroundStyle(.white)
                            .padding(.vertical, h * 0.02)
                            .frame(maxWidth: 400)
                            .background(LinearGradient(
                                colors: [Color(red: 0, green: dark ? 0.52 : 0.48, blue: 1),
                                         Color(red: 0, green: dark ? 0.40 : 0.33, blue: 0.8)],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            ), in: RoundedRectangle(cornerRadius: 16))
                            .shadow(color: .black.opacity(0.20), radius: 4, y: 2)
                        }
                        .buttonStyle(ResponsivePress())
                        Text("Get ready to transform how you track nutrition")
                            .font(.system(size: w * 0.035))
                            .foregroundStyle(dark ? Color(white: 0.73) : Color(white: 0.36))
                            .padding(.vertical, 12)
                    }
                    .opacity(buttonVisible ? 1 : 0)
                    .allowsHitTesting(buttonVisible)
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .padding(.top, h < 750 ? 60 : 84)
                .padding(.bottom, h < 750 ? 22 : 34)
                .frame(width: w, height: cardHeight)
                // Keep the text measured at its final width while the sheet grows upward.
                .frame(height: raised ? cardHeight : 0, alignment: .top)
                .background {
                    MacroSurface(shape: WelcomeCardShape(radius: 35), tint: .black.opacity(0.56)) { _ in
                        ZStack(alignment: .top) {
                            (dark ? Color.cyan : Color.blue).opacity(0.40).frame(height: 35)
                            WelcomeFrost(dark: dark)
                            (dark ? Color.black.opacity(0.60) : Color.white.opacity(0.70))
                        }
                    }
                }
                .clipShape(WelcomeCardShape(radius: 35))
                .shadow(color: .black.opacity(0.32), radius: 10, y: -3)
                .opacity(cardVisible ? 1 : 0)

                Image("WelcomeAppIcon").resizable().scaledToFill()
                    .frame(width: w * 0.20, height: w * 0.20)
                    .clipShape(RoundedRectangle(cornerRadius: w * 0.047, style: .continuous))
                    .shadow(color: .black.opacity(0.4), radius: 25, y: 4)
                    .offset(y: logo ? 40 - cardHeight : -h * 0.05)
                    .opacity(logo ? 1 : 0)
            }
            .fontDesign(.default)
            .frame(width: w, height: h)
        }
        .ignoresSafeArea()
        .task(id: reduceMotion) {
            if reduceMotion {
                revealed = true
                logo = true
                cardVisible = true
                raised = true
                buttonVisible = true
                return
            }
            do {
                try await Task.sleep(for: .milliseconds(300))
                withAnimation(.easeInOut(duration: 1.2)) { revealed = true }
                try await Task.sleep(for: .milliseconds(200))
                let rise = Animation.interpolatingSpring(mass: 1, stiffness: 100, damping: 14)
                withAnimation(rise) { logo = true }
                try await Task.sleep(for: .milliseconds(200))
                withAnimation(.easeInOut(duration: 0.8)) { cardVisible = true }
                withAnimation(rise) { raised = true }
                try await Task.sleep(for: .milliseconds(800))
                withAnimation(.easeInOut(duration: 0.6)) { buttonVisible = true }
            } catch { return }
        }
    }
}

private struct WelcomeCardShape: Shape {
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(UIBezierPath(roundedRect: rect, byRoundingCorners: [.topLeft, .topRight],
                          cornerRadii: CGSize(width: radius, height: radius)).cgPath)
    }
}

// Expo's original "light" and "dark" BlurView tints use these UIKit blur styles.
private struct WelcomeFrost: UIViewRepresentable {
    let dark: Bool

    func makeUIView(context: Context) -> UIVisualEffectView {
        UIVisualEffectView(effect: UIBlurEffect(style: dark ? .dark : .light))
    }

    func updateUIView(_ view: UIVisualEffectView, context: Context) {
        if view.overrideUserInterfaceStyle != (dark ? .dark : .light) {
            view.overrideUserInterfaceStyle = dark ? .dark : .light
            view.effect = UIBlurEffect(style: dark ? .dark : .light)
        }
    }
}

private struct WelcomeLettering: View {
    let text: String
    let delay: Double
    let ink: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var started = false

    init(_ text: String, delay: Double, ink: Color) {
        self.text = text
        self.delay = delay
        self.ink = ink
    }

    var body: some View {
        let duration = 0.5 + Double(text.count - 1) * 0.02
        LetterFade(text: text, ink: ink, elapsed: started || reduceMotion ? duration : 0)
            .animation(reduceMotion ? nil : .linear(duration: duration).delay(delay), value: started)
            .onAppear { started = true }
            .accessibilityLabel(text)
    }

    // One text run preserves kerning and line breaks throughout the stagger.
    private struct LetterFade: View, Animatable {
        let text: String
        let ink: Color
        var elapsed: Double
        var animatableData: Double {
            get { elapsed }
            set { elapsed = newValue }
        }

        var body: some View {
            var result = AttributedString()
            for (index, character) in text.enumerated() {
                var glyph = AttributedString(String(character))
                let t = min(1, max(0, (elapsed - Double(index) * 0.02) / 0.5))
                glyph.foregroundColor = ink.opacity(t * t * (3 - 2 * t))
                result += glyph
            }
            return Text(result)
        }
    }
}

private struct WelcomeChip: View {
    let title: String
    let calories: Int
    let delay: Double
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false
    @State private var expanded = false

    var body: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 15, weight: .semibold))
            HStack(spacing: 4) {
                Image(systemName: "flame.fill")
                    .foregroundStyle(dark ? .orange : Color(red: 0.82, green: 0.28, blue: 0))
                Text("\(calories) kcal")
                    .monospacedDigit()
                    .opacity(expanded ? 1 : 0)
                    .offset(x: expanded || reduceMotion ? 0 : -5)
            }
            .font(.system(size: 13, weight: .medium))
        }
        .fixedSize()
        .padding(.vertical, 10).padding(.horizontal, 14)
        .background {
            MacroSurface(shape: shape, tint: .black.opacity(0.55)) { _ in
                WelcomeFrost(dark: dark)
                    .overlay(dark ? Color.black.opacity(0.46) : Color.white.opacity(0.54))
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.45), lineWidth: 0.8))
        .overlay(alignment: .bottomLeading) {
            Path { path in
                path.move(to: CGPoint(x: 35, y: 0))
                path.addLine(to: CGPoint(x: 13, y: 22))
                path.addLine(to: CGPoint(x: 0, y: 22))
            }
            .trim(from: 0, to: shown ? 1 : 0)
            .stroke(.white.opacity(0.95), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            .frame(width: 35, height: 22)
            .offset(x: -30, y: 17)
            Circle().fill(.white).frame(width: 9, height: 9)
                .overlay(Circle().stroke(.white.opacity(0.38), lineWidth: 5))
                .offset(x: -34, y: 21)
        }
        .shadow(color: .black.opacity(0.24), radius: 6, y: 3)
        .opacity(shown ? 1 : 0)
        .task(id: reduceMotion) {
            guard !reduceMotion else { shown = true; expanded = true; return }
            do {
                try await Task.sleep(for: .seconds(delay))
                withAnimation(.easeInOut(duration: 0.6)) { shown = true }
                try await Task.sleep(for: .milliseconds(600))
                withAnimation(.easeOut(duration: 0.5)) { expanded = true }
            } catch { return }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Unique Non-Linear Black Liquid Wave Loading Screen (Realistic Bursty Compute + Guaranteed 100% Completion!)

private struct BlackLiquidLoadingView: View {
    let onFinished: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startTime = Date()
    @State private var lastMilestone = 0

    private let totalDuration: TimeInterval = 2.85

    /// Realistic multi-stage non-linear progress curve with natural computation pauses & surges!
    private func organicProgress(for t: Double) -> Double {
        let u = min(1.0, max(0.0, t))
        // Keyframes: (normalized time, fill %) — quick initial burst, BMR pause, macro surge, balance check, crisp finish!
        let keys: [(Double, Double)] = [
            (0.00, 0.00),
            (0.14, 0.19),
            (0.26, 0.23), // brief compute pause
            (0.46, 0.54), // smooth surge across the digits!
            (0.60, 0.61), // macro calibration settle
            (0.80, 0.89), // surge
            (0.89, 0.93), // final verification micro-pause
            (1.00, 1.00)
        ]

        for i in 0..<(keys.count - 1) {
            let (t0, y0) = keys[i]
            let (t1, y1) = keys[i + 1]
            if u <= t1 {
                let local = (u - t0) / max(0.0001, t1 - t0)
                // Smoothstep within each phase
                let eased = local * local * (3.0 - 2.0 * local)
                return y0 + (y1 - y0) * eased
            }
        }
        return 1.0
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: reduceMotion)) { timeline in
            let elapsed = max(0, timeline.date.timeIntervalSince(startTime))
            let rawProgress = reduceMotion ? 1.0 : min(1.0, elapsed / totalDuration)
            let fill = organicProgress(for: rawProgress)
            let percent = min(100, Int(round(fill * 100)))
            let phase = reduceMotion ? 0.0 : elapsed * 4.2

            let statusText: String = if percent < 28 {
                "Calculating metabolic baseline"
            } else if percent < 65 {
                "Balancing daily macros"
            } else if percent < 95 {
                "Calibrating calorie targets"
            } else {
                "Plan ready"
            }

            ZStack {
                Color.white

                // Layer 1: Jet-black readout visible above the rising black water
                centerReadout(percent: percent, status: statusText, color: .black)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Realistic dual-crest sloshing black liquid wave
                LiquidWaveShape(progress: fill, phase: phase * 0.72 + 1.5, amplitude: reduceMotion ? 0 : 12)
                    .fill(Color.black.opacity(0.28))
                LiquidWaveShape(progress: fill, phase: phase, amplitude: reduceMotion ? 0 : 17)
                    .fill(Color.black)

                // Layer 2: Identical centered readout in pure WHITE, sharing exact full-screen wave mask!
                centerReadout(percent: percent, status: statusText, color: .white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .mask(
                        LiquidWaveShape(progress: fill, phase: phase, amplitude: reduceMotion ? 0 : 17)
                    )
            }
            .ignoresSafeArea()
            .onChange(of: percent) { p in
                if p >= 25 && lastMilestone < 25 {
                    lastMilestone = 25
                    Haptics.impact(.light)
                } else if p >= 55 && lastMilestone < 55 {
                    lastMilestone = 55
                    Haptics.impact(.light)
                } else if p >= 85 && lastMilestone < 85 {
                    lastMilestone = 85
                    Haptics.impact(.light)
                }
            }
        }
        .task(id: reduceMotion) {
            startTime = Date()
            lastMilestone = 0
            do {
                try await Task.sleep(for: .seconds(reduceMotion ? 0.4 : totalDuration + 0.18))
                onFinished()
            } catch { return }
        }
    }

    private func centerReadout(percent: Int, status: String, color: Color) -> some View {
        VStack(spacing: 10) {
            Text("\(percent)%")
                .font(.system(size: 74, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(color)

            Text(status)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundStyle(color.opacity(0.75))
        }
    }
}

private struct LiquidWaveShape: Shape {
    var progress: Double
    var phase: Double
    var amplitude: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let clamped = min(1.06, max(-0.04, progress))
        let edgeDamp = sin(min(1.0, max(0.0, progress)) * .pi)
        let effectiveAmp = amplitude * CGFloat(max(0.15, edgeDamp))
        let baseY = rect.height * CGFloat(1.0 - clamped)

        path.move(to: CGPoint(x: 0, y: rect.height))
        path.addLine(to: CGPoint(x: 0, y: baseY))

        let step: CGFloat = 4
        var x: CGFloat = 0
        while x <= rect.width + step {
            let relX = Double(x / max(1, rect.width))
            let y1 = sin(relX * .pi * 2.2 + phase) * Double(effectiveAmp)
            let y2 = cos(relX * .pi * 3.8 - phase * 1.35) * Double(effectiveAmp * 0.35)
            path.addLine(to: CGPoint(x: x, y: baseY + CGFloat(y1 + y2)))
            x += step
        }

        path.addLine(to: CGPoint(x: rect.width, y: rect.height))
        path.closeSubpath()
        return path
    }
}
