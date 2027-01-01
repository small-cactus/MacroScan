import StoreKit
import SwiftUI
import UIKit


private struct SetupSubtitle: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    let light: Color

    func body(content: Content) -> some View {
        let gray = Color(white: contrast == .increased ? 0.74 : 0.55)
        content.foregroundStyle(scheme == .dark ? gray : light)
    }
}

private extension View {
    func setupSubtitle(light: Color = .secondary) -> some View {
        modifier(SetupSubtitle(light: light))
    }
}

// MARK: - Onboarding Data Models

private enum OnboardingGender: String, CaseIterable, Identifiable {
    case male = "Male"
    case female = "Female"
    case other = "Other"

    var localizedLabel: String {
        switch self {
        case .male: return String(localized: "Male")
        case .female: return String(localized: "Female")
        case .other: return String(localized: "Other")
        }
    }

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

    var localizedLabel: String {
        switch self {
        case .light: return String(localized: "Mostly at a desk")
        case .moderate: return String(localized: "Work out 2–4× a week")
        case .active: return String(localized: "Active almost every day")
        case .athlete: return String(localized: "Intense daily training")
        }
    }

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

    var localizedLabel: String {
        switch self {
        case .lose: return String(localized: "Lose Weight")
        case .maintain: return String(localized: "Maintain Weight")
        case .gain: return String(localized: "Build & Gain")
        }
    }

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .lose: return "arrow.down.right"
        case .maintain: return "equal"
        case .gain: return "arrow.up.right"
        }
    }
}

struct OnboardingPaceOption: Identifiable, Hashable {
    let id: String
    let lbPerWeek: Double

    func label(useMetric: Bool) -> String {
        let rate = useMetric ? WeightUnit.lb.kilograms(lbPerWeek) : lbPerWeek
        let amount = rate.formatted(.number.precision(.fractionLength(1...2)))
        return useMetric ? String(localized: "\(amount) kg / week") : String(localized: "\(amount) lb / week")
    }

    // Project the chosen pace in its original units, before display rounding.
    private func estimatedWeeks(from start: Int, to target: Int, unit: WeightUnit) -> Double? {
        guard start != target, lbPerWeek.isFinite, lbPerWeek > 0 else { return nil }
        let difference = abs(Double(target) - Double(start))
        let weeks = difference / unit.display(WeightUnit.lb.kilograms(lbPerWeek))
        return weeks < 2 ? (weeks * 10).rounded() / 10 : weeks.rounded()
    }

    func estimatedDuration(from start: Int, to target: Int, unit: WeightUnit) -> String? {
        estimatedWeeks(from: start, to: target, unit: unit).map(weekLabel)
    }

    func chartMilestones(from start: Int, to target: Int, unit: WeightUnit) -> [String] {
        guard let weeks = estimatedWeeks(from: start, to: target, unit: unit) else { return [] }
        // The two section breaks sit approximately a quarter and halfway across.
        return [0.25, 0.5, 1].map { fraction in
            let value = weeks * fraction
            return weekLabel(weeks >= 3 ? value.rounded() : value)
        }
    }

    private func weekLabel(_ weeks: Double) -> String {
        let precision = weeks == weeks.rounded() ? 0 : (weeks * 10 == (weeks * 10).rounded() ? 1 : 2)
        return Duration.seconds(weeks * 7 * 24 * 3600).formatted(
            .units(allowed: [.weeks], width: .wide, fractionalPart: .show(length: precision))
        )
    }

    /// Daily kcal delta (3500 kcal ≈ 1 lb)
    var calorieDelta: Double {
        (lbPerWeek * 3500.0) / 7.0
    }

    /// Evidence-based safe weight-loss options (CDC / NIH: up to 2.0 lb/week)
    static let lossOptions: [OnboardingPaceOption] = [
        .init(id: "loss-0.5", lbPerWeek: 0.5),
        .init(id: "loss-1.0", lbPerWeek: 1.0),
        .init(id: "loss-1.5", lbPerWeek: 1.5),
        .init(id: "loss-2.0", lbPerWeek: 2.0)
    ]

    /// Evidence-based lean-gain options (up to 1.0 lb/week to minimize excess fat gain)
    static let gainOptions: [OnboardingPaceOption] = [
        .init(id: "gain-0.25", lbPerWeek: 0.25),
        .init(id: "gain-0.5", lbPerWeek: 0.5),
        .init(id: "gain-0.75", lbPerWeek: 0.75),
        .init(id: "gain-1.0", lbPerWeek: 1.0)
    ]
}

enum OnboardingStep: String, Hashable {
    case welcome
    case accuracy
    case labels
    case practice
    case privacy
    case gender
    case age
    case body
    case activity
    case goal
    case targetWeight
    case pace
    case loading
    case blueprint
}

// MARK: - Full Native Multi-Step Onboarding

struct WelcomeOnboardingView: View {
    var initialStep: OnboardingStep = .welcome
    var onComplete: (() -> Void)? = nil

    @EnvironmentObject private var journal: JournalStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.scenePhase) private var phase
    @State private var step: OnboardingStep
    // A fast reversal can return to a step before its previous copy exits.
    // Keep the entrance local to this visit and the answers on the parent.
    @Environment(\.requestReview) private var requestReview
    @State private var openedReview = false
    @State private var visit = 0
    @State private var advancing = true
    private var motion: AppMotion { AppMotion(reduceMotion) }

    // Guided user inputs
    @State private var gender: OnboardingGender? = nil
    @Namespace private var unitSelection
    @State private var ageInt: Int = 26
    @State private var useMetric = WeightUnit.preferred() == .kg
    @State private var heightInchesInt: Int = 69   // 5' 9"
    @State private var heightCmInt: Int = 175
    @State private var weightLbsInt: Int = 165
    @State private var weightKgInt: Int = 75
    @State private var activity: OnboardingActivity? = nil
    @State private var targetKg: Double?
    @State private var confirmingTarget = false
    @State private var goal: OnboardingGoal? = nil
    @State private var selectedPace: OnboardingPaceOption = OnboardingPaceOption.lossOptions[1]

    init(initialStep: OnboardingStep = .welcome, onComplete: (() -> Void)? = nil) {
        self.initialStep = initialStep
        self.onComplete = onComplete
        _step = State(initialValue: initialStep)
    }

    // Maintenance uses the current weight and skips both target and pace.
    private var questionSequence: [OnboardingStep] {
        if goal == .maintain {
            return [.accuracy, .labels, .practice, .privacy, .gender, .age, .body, .activity, .goal, .blueprint]
        }
        return [.accuracy, .labels, .practice, .privacy, .gender, .age, .body, .activity, .goal, .targetWeight, .pace, .blueprint]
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
        let direction: GoalDirection = switch goal {
        case .lose: .lose
        case .gain: .gain
        case .maintain, nil: .maintain
        }
        return DailyGoals(calories: calories, proteins: proteins, carbohydrates: carbs, fats: fats, direction: direction)
    }

    private var canContinueCurrentStep: Bool {
        switch step {
        case .gender: return gender != nil
        case .activity: return activity != nil
        case .goal: return goal.map(canSelectGoal) ?? false
        case .targetWeight: return chosenTarget != nil
        default: return true
        }
    }

    private var continueIndex: Int {
        switch step {
        case .accuracy: 6
        case .labels: 6
        case .practice: 5
        case .privacy: 2
        case .age, .targetWeight: 3
        case .body: 4
        case .gender, .goal: 5
        case .activity: 2 + OnboardingActivity.allCases.count
        case .pace: 3 + activePaceOptions.count
        case .blueprint: 6
        case .welcome, .loading: 0
        }
    }

    @ViewBuilder private var stepActions: some View {
        if step == .privacy && !openedReview {
            VStack(spacing: 0) {
                OnboardingContinueButton(title: "Sure, I’ll rate you") {
                    guard step == .privacy, !openedReview else { return }
                    Haptics.selection()
                    openedReview = true
                    ReviewTiming.markRequested()
                    LocalMetrics.record(.reviewRequested)
                    requestReview()
                }
                Button(action: advance) {
                    Text("Build my plan")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ResponsivePress())
                .foregroundStyle(.secondary)
                .padding(.bottom, 6)
            }
        } else {
            OnboardingContinueButton(title: step == .privacy ? "Build my plan" : "Continue",
                                     enabled: canContinueCurrentStep, action: advance)
        }
    }

    private var questionTransition: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(
            insertion: .identity,
            removal: .offset(y: -10).combined(with: motion.blurFade).animation(.easeOut(duration: 0.105))
        )
    }

    var body: some View {
        ZStack {
            if step == .loading {
                BlackLiquidLoadingView {
                    Haptics.play(.saved)
                    withAnimation(motion.handoff) {
                        step = .blueprint
                    }
                }
                .transition(reduceMotion ? .opacity : .asymmetric(
                    insertion: motion.blurFade,
                    removal: .modifier(active: PlanReveal(remaining: 0), identity: PlanReveal(remaining: 1))
                        .animation(.timingCurve(0.32, 0.04, 0.23, 1, duration: 0.48))
                ))
                .zIndex(3)
            } else if step == .welcome {
                WelcomeLanding(animateEntrance: advancing, onContinue: advance)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .offset(y: -22).combined(with: .opacity),
                        removal: .offset(y: -32).combined(with: motion.blurFade).animation(.easeInOut(duration: 0.24))
                    ))
                    .zIndex(1)
            } else {
                VStack(spacing: 0) {
                    guidedStepShell
                    if step != .practice {
                        stepActions
                            .transition(motion.row)
                            .setupEntrance(continueIndex)
                            // The same Continue button stays put while the target is confirmed.
                            .id(step == .targetWeight ? nil : visit)
                            .transition(questionTransition)
                    }
                }
                .background(MacroCanvasBackground())
                .transition(motion.journal)
            }
        }
        .background(MacroPalette.canvas(for: colorScheme).ignoresSafeArea())
        .fontDesign(.rounded)
        .onAppear { LocalMetrics.reach(step) }
        .onChange(of: step) { LocalMetrics.reach($0) }
        .onChange(of: phase) { if $0 == .background { LocalMetrics.reach(step, paused: true) } }
    }

    private func advance() {
        guard canContinueCurrentStep else { return }
        if step != .blueprint { Haptics.play(step == .targetWeight && !confirmingTarget ? .saved : .unfold) }
        advancing = true
        withAnimation(step == .welcome || step == .blueprint ? motion.setupHandoff : motion.handoff) { goNext() }
    }

    // MARK: - Guided steps

    private var guidedStepShell: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                backButton
                    .padding(.leading, -5)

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
            .padding(.top, 7)
            .padding(.bottom, 11)
            .setupEntrance(0)

            Group {
                switch step {
                case .accuracy:
                    GeometryReader { geo in
                        AccuracyStep(compact: geo.size.height < 600, minHeight: geo.size.height, viewportWidth: geo.size.width)
                    }
                case .labels:
                    GeometryReader { geo in
                        FoodLabelsStep(compact: geo.size.height < 600, minHeight: geo.size.height)
                    }
                case .practice: PracticeScan(advance: advance)
                case .privacy:
                    GeometryReader { geo in
                        PromiseMessagesStep(compact: geo.size.height < 600, minHeight: geo.size.height) { [visit] in
                            step == .privacy && self.visit == visit
                        }
                    }
                case .gender: ScrollView(showsIndicators: false) { genderStep }.scrollBounceBehavior(.basedOnSize)
                case .age: ageStep
                case .body: bodyStep
                case .activity:
                    ScrollView(showsIndicators: false) { activityStep }
                        .scrollBounceBehavior(.basedOnSize)
                case .goal: ScrollView(showsIndicators: false) { goalStep }.scrollBounceBehavior(.basedOnSize)
                case .targetWeight: targetStep
                case .pace: paceStep
                case .blueprint: blueprintStep
                default: EmptyView()
                }
            }
            .id(visit)
            .transition(questionTransition)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, step == .practice ? MacroSheetStyle.inset : (step == .accuracy ? 0 : 22))
        }
    }

    private var backButton: some View {
        Button {
            Haptics.play(.settle)
            advancing = false
            withAnimation(step == .accuracy ? motion.setupHandoff : motion.handoff) {
                goBack()
            }
        } label: {
            Image(systemName: "chevron.backward")
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 54, height: 54)
                .contentShape(Rectangle())
        }
        .buttonStyle(ResponsivePress())
        .accessibilityLabel("Back")
    }

    private func planHeading(_ title: LocalizedStringKey, _ explanation: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .roundedFont(32, weight: .bold)
                .tracking(-0.6)
                .accessibilityAddTraits(.isHeader)
            planHint(explanation)
        }
        .setupEntrance(1)
    }

    private func planHint(_ explanation: LocalizedStringKey) -> some View {
        Text(explanation)
            .font(.subheadline)
            .setupSubtitle()
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Step 1: Gender

    private var genderStep: some View {
        VStack(alignment: .leading, spacing: 26) {
            planHeading("Choose your gender", "This helps us estimate how many calories you burn at rest.")

            VStack(spacing: 12) {
                ForEach(Array(OnboardingGender.allCases.enumerated()), id: \.element.id) { index, item in
                    optionCard(
                        title: item.localizedLabel,
                        symbol: item.symbol,
                        selected: gender == item
                    ) {
                        gender = item
                    }
                    .setupEntrance(index + 2)
                }
            }
            Spacer()
        }
    }

    // MARK: - Step 2: Age

    private var ageStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            planHeading("How old are you?", "Your calorie needs change with age.")

            Spacer(minLength: 4)

            VerticalScrollNumberPicker(
                selection: $ageInt,
                range: 13...95,
                unitLabel: String(localized: "years old")
            )
            .frame(maxWidth: .infinity)
            .frame(maxHeight: 352)
            .setupEntrance(2)

            Spacer(minLength: 4)
        }
    }

    // MARK: - Step 3: Height and weight

    private var bodyStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        measurementTitle.fixedSize()
                        Spacer(minLength: 0)
                        unitSwitch
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        measurementTitle
                        unitSwitch
                    }
                }
                planHint("We use both measurements to estimate your daily calorie needs.")
            }
            .setupEntrance(1)

            Spacer(minLength: 0)

            MeasurementControl(
                title: "Height", readout: heightReadout,
                value: heightBinding, range: useMetric ? 130...220 : 51...87,
                major: useMetric ? 10 : 12, spacing: useMetric ? 44 : 48
            )
            .setupEntrance(2)

            Spacer(minLength: 4)

            MeasurementControl(
                title: "Weight", readout: weightReadout,
                value: weightBinding, range: weightBounds,
                major: 10, spacing: 36
            )
            .setupEntrance(3)

            Spacer(minLength: 0)
        }
    }

    private var measurementTitle: some View {
        Text("Height & weight")
            .roundedFont(26, weight: .bold)
            .tracking(-0.6)
    }

    private var unitSwitch: some View {
        HStack(spacing: 0) {
            unitPill(String(localized: "US"), metric: false)
            unitPill(String(localized: "Metric"), metric: true)
        }
        .background(Color.primary.opacity(0.075), in: Capsule())
        .fixedSize()
        .animation(reduceMotion ? nil : motion.control, value: useMetric)
    }

    private func unitPill(_ title: String, metric: Bool) -> some View {
        let active = metric == useMetric
        return Button {
            guard !active else { return }
            Haptics.selection()
            useMetric = metric
        } label: {
            Text(title)
                .roundedFont(14, weight: .semibold)
                .foregroundStyle(active ? (colorScheme == .dark ? .black : .white) : .primary)
                .padding(.horizontal, 12)
                .frame(minWidth: 54, minHeight: 48)
                .background {
                    if active {
                        Capsule().fill(Color.primary)
                            .matchedGeometryEffect(id: "units", in: unitSelection)
                            .padding(3)
                            .transition(.identity)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(ResponsivePress())
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    // Convert only an edited measurement. Flipping units twice must not round
    // the user's original value, or change the other ruler.
    private var heightBinding: Binding<Int> {
        let metric = useMetric
        return Binding(get: { metric ? heightCmInt : heightInchesInt }, set: { value in
            if metric {
                heightCmInt = value
                heightInchesInt = Int((Double(value) / 2.54).rounded())
            } else {
                heightInchesInt = value
                heightCmInt = min(220, max(130, Int((Double(value) * 2.54).rounded())))
            }
        })
    }

    private var weightBinding: Binding<Int> {
        let metric = useMetric
        return Binding(get: { metric ? weightKgInt : weightLbsInt }, set: { value in
            if metric {
                weightKgInt = value
                weightLbsInt = Int((Double(value) / 0.453592).rounded())
            } else {
                weightLbsInt = value
                weightKgInt = Int((Double(value) * 0.453592).rounded())
            }
        })
    }

    private var heightReadout: String {
        if useMetric {
            return String(localized: "\(heightCmInt) cm")
        }
        return String(localized: "\(heightInchesInt / 12)′ \(heightInchesInt % 12)″")
    }

    private var weightReadout: String {
        useMetric ? String(localized: "\(weightKgInt) kg") : String(localized: "\(weightLbsInt) lb")
    }

    // MARK: - Step 4: Activity

    private var activityStep: some View {
        VStack(alignment: .leading, spacing: 24) {
            planHeading("How active is your week?", "We factor in the calories you burn when you move.")

            VStack(spacing: 12) {
                ForEach(Array(OnboardingActivity.allCases.enumerated()), id: \.element.id) { index, item in
                    optionCard(
                        title: item.localizedLabel,
                        symbol: item.symbol,
                        selected: activity == item
                    ) {
                        activity = item
                    }
                    .setupEntrance(index + 2)
                }
            }
            Spacer()
        }
    }

    // MARK: - Step 5: Goal

    private var goalStep: some View {
        VStack(alignment: .leading, spacing: 24) {
            planHeading("What’s your goal?", "Your goal tells us whether to raise, lower or maintain your calorie target.")

            VStack(spacing: 12) {
                ForEach(Array(OnboardingGoal.allCases.enumerated()), id: \.element.id) { index, item in
                    optionCard(
                        title: item.localizedLabel,
                        symbol: item.symbol,
                        selected: goal == item
                    ) {
                        if item != goal { targetKg = nil }
                        goal = item
                        if item == .gain {
                            selectedPace = OnboardingPaceOption.gainOptions[1]
                        } else if item == .lose {
                            selectedPace = OnboardingPaceOption.lossOptions[1]
                        }
                    }
                    .disabled(!canSelectGoal(item))
                    .opacity(canSelectGoal(item) ? 1 : 0.4)
                    .setupEntrance(index + 2)
                }
            }
            Spacer()
        }
    }

    private var weightUnit: WeightUnit { useMetric ? .kg : .lb }

    private var weightBounds: ClosedRange<Int> { useMetric ? 36...165 : 79...364 }
    private var startingWeight: Int { useMetric ? weightKgInt : weightLbsInt }

    private func canSelectGoal(_ direction: OnboardingGoal) -> Bool {
        switch direction {
        case .lose: startingWeight > weightBounds.lowerBound
        case .gain: startingWeight < weightBounds.upperBound
        case .maintain: true
        }
    }

    private var targetRange: ClosedRange<Int> {
        goal == .gain ? startingWeight...weightBounds.upperBound : weightBounds.lowerBound...startingWeight
    }

    // Preserve the physical target across Back and unit changes. If a changed
    // starting weight overtakes the target, ask for a fresh choice.
    private var chosenTarget: Int? {
        guard let targetKg else { return nil }
        let amount = Int(weightUnit.display(targetKg).rounded())
        return targetRange.contains(amount) && amount != startingWeight ? amount : nil
    }

    private func targetReadout(_ amount: Int) -> String {
        useMetric ? String(localized: "\(amount) kg") : String(localized: "\(amount) lb")
    }

    @ViewBuilder private var targetStep: some View {
        if confirmingTarget, let chosenTarget {
            let difference = abs(chosenTarget - startingWeight)
            let change = !useMetric && difference > 1 ? String(localized: "\(difference) lbs") : targetReadout(difference)
            WeightGoalConfirmation(
                start: weightReadout, target: targetReadout(chosenTarget),
                change: change, gaining: goal == .gain,
                milestones: selectedPace.chartMilestones(from: startingWeight, to: chosenTarget, unit: weightUnit)
            )
        } else {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("What weight are you aiming for?")
                        .roundedFont(32, weight: .bold).tracking(-0.6)
                        .accessibilityAddTraits(.isHeader)
                    HStack(spacing: 6) {
                        Text("Today")
                        Text(weightReadout).bold()
                    }
                    .font(.subheadline).setupSubtitle()
                    .accessibilityElement(children: .combine)
                }
                .setupEntrance(1)

                TargetWeightScale(
                    value: Binding(get: { chosenTarget ?? startingWeight }, set: { value in
                        targetKg = value == startingWeight ? nil : weightUnit.kilograms(Double(value))
                    }),
                    range: targetRange,
                    readout: targetReadout(chosenTarget ?? startingWeight)
                )
                .setupEntrance(2)
            }
        }
    }

    // MARK: - Pace and plan

    private var paceStep: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 24) {
                planHeading("Choose your pace", "Your pace sets how much we adjust your daily calories.")

                VStack(spacing: 12) {
                    ForEach(Array(activePaceOptions.enumerated()), id: \.element.id) { index, item in
                        optionCard(title: item.label(useMetric: useMetric), symbol: nil, selected: selectedPace == item) {
                            selectedPace = item
                        }
                        .setupEntrance(index + 2)
                    }
                }
                Text("We stop here because a faster pace can require bigger changes to your diet than you can realistically keep up.")
                    .font(.subheadline)
                    .setupSubtitle(light: MacroPalette.caption)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .setupEntrance(2 + activePaceOptions.count)
            }
        }
    }

    private var blueprintStep: some View {
        let plan = activeBlueprintGoals
        let pace = selectedPace.label(useMetric: useMetric)
        let objective = goal == .maintain || goal == nil ? String(localized: "Maintain weight") :
            (goal == .gain ? String(localized: "Gain \(pace)") : String(localized: "Lose \(pace)"))
        return GeometryReader { geo in
            let diameter = max(178, min(geo.size.width * 0.71, geo.size.height * 0.42))
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Your daily plan").roundedFont(32, weight: .bold).tracking(-0.6)
                        .setupEntrance(1)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(objective)
                            .font(.headline).setupSubtitle(light: MacroPalette.caption)
                        if let chosenTarget, let duration = selectedPace.estimatedDuration(
                            from: startingWeight, to: chosenTarget, unit: weightUnit
                        ) {
                            Text("\(targetReadout(chosenTarget)) in about \(duration)")
                                .font(.system(.headline, design: .rounded, weight: .semibold))
                                .accessibilityIdentifier("plan.weightTimeline")
                        }
                    }
                    .padding(.top, 8)
                    .setupEntrance(2)

                    Spacer(minLength: 24)
                    PlanEnergyRing(plan: plan, diameter: diameter)
                        .frame(maxWidth: .infinity)
                        .setupEntrance(3)
                    Spacer(minLength: 24)

                    HStack(spacing: 10) {
                        planTarget(String(localized: "Protein"), plan.proteins, MacroPalette.proteinIcon, MacroPalette.protein)
                        planTarget(String(localized: "Carbs"), plan.carbohydrates, MacroPalette.carbsIcon, MacroPalette.carbs)
                        planTarget(String(localized: "Fat"), plan.fats, MacroPalette.fatIcon, MacroPalette.fat)
                    }
                    .setupEntrance(4)
                    Text("You can adjust these targets in Insights.")
                        .font(.subheadline.weight(.medium)).setupSubtitle(light: MacroPalette.caption)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 20)
                        .padding(.bottom, 22)
                        .setupEntrance(5)
                }
                .frame(minHeight: geo.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func planTarget(_ title: String, _ grams: Int, _ symbol: String, _ color: Color) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.title2.weight(.semibold)).foregroundStyle(color)
                .frame(height: 30).padding(.bottom, 4)
            Text("\(grams)g").font(.title2.bold()).monospacedDigit()
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(MacroPalette.caption)
        }
        .lineLimit(1).minimumScaleFactor(0.66)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .macroCard(24)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(grams) grams per day")
    }

    private func optionCard(title: String, symbol: String?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            guard !selected else { return }
            Haptics.tick(major: true)
            withAnimation(motion.control) {
                action()
            }
        } label: {
            optionCardLabel(title: title, symbol: symbol, selected: selected)
                .frame(maxWidth: .infinity, minHeight: 68)
                .background(selected ? Color.primary : MacroPalette.cardSurface(for: colorScheme),
                            in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(ResponsivePress(scale: 0.985))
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
                .multilineTextAlignment(.leading)
                .lineLimit(2).minimumScaleFactor(0.8)
                .foregroundStyle(selected ? (colorScheme == .dark ? .black : .white) : .primary)

            Spacer()

            ZStack {
                Circle().strokeBorder(Color.primary.opacity(0.24), lineWidth: 1.6)
                    .opacity(selected ? 0 : 1)
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(colorScheme == .dark ? .black : .white)
                    .scaleEffect(selected || reduceMotion ? 1 : 0.65)
                    .opacity(selected ? 1 : 0)
            }
            .frame(width: 23, height: 23)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
    }

    private func goBack() {
        visit += 1
        switch step {
        case .accuracy: step = .welcome
        case .labels: step = .accuracy
        case .practice:
            step = .labels
        case .privacy:
            step = .practice
        case .gender:
            step = .privacy
        case .age: step = .gender
        case .body: step = .age
        case .activity: step = .body
        case .goal: step = .activity
        case .targetWeight:
            if confirmingTarget { confirmingTarget = false }
            else { step = .goal }
        case .pace: step = .targetWeight
        case .blueprint: step = (goal == .maintain ? .goal : .pace)
        default: step = .welcome
        }
    }

    private func goNext() {
        if step != .blueprint { visit += 1 }
        switch step {
        case .welcome: step = .accuracy
        case .accuracy: step = .labels
        case .labels: step = .practice
        case .practice: step = .privacy
        case .privacy: step = .gender
        case .gender: step = .age
        case .age: step = .body
        case .body: step = .activity
        case .activity: step = .goal
        case .goal:
            if goal == .maintain {
                step = .loading
            } else {
                step = .targetWeight
            }
        case .targetWeight:
            guard chosenTarget != nil else { return }
            if confirmingTarget {
                confirmingTarget = false
                step = .pace
            } else {
                confirmingTarget = true
            }
        case .pace:
            step = .loading
        case .blueprint:
            finishOnboarding(with: activeBlueprintGoals)
        default:
            break
        }
    }

    /// Works 100% anonymously without ever asking for an Apple ID!
    private func finishOnboarding(with goals: DailyGoals) {
        LocalMetrics.record(.onboardingComplete)
        journal.saveGoals(goals)
        if goal == .maintain {
            journal.setWeightTarget(weightUnit.kilograms(Double(startingWeight)))
        } else if let chosenTarget {
            journal.setWeightTarget(weightUnit.kilograms(Double(chosenTarget)))
        }
        if journal.profile == nil {
            journal.saveProfile(name: "Guest")
        }
        if journal.weights.isEmpty {
            let unit: WeightUnit = useMetric ? .kg : .lb
            journal.logWeight(Double(useMetric ? weightKgInt : weightLbsInt), in: unit, on: Date())
        }
        Haptics.success()
        journal.refreshUsage()
        onComplete?()
    }

}

// Signed kcal differences (estimate minus reference), sorted by value.
// December 2026 development comparison of Accurate on Nutrition5k. 32 inputs
// included depth-derived mass, 16 were image only. This is a sample, not a
// per-meal guarantee or a fixed correction applied to future meals.
enum PracticeBenchmark {
    static let differences: [Double] = [
        -354.33, -323.40, -166.94, -144.52, -124.22, -110.42, -104.52, -96.34,
        -73.20, -72.03, -60.96, -52.53, -50.47, -47.99, -44.73, -43.15,
        -31.63, -26.54, -22.50, -21.58, -18.62, -15.66, -13.44, -11.37,
        -10.92, -1.63, 0.20, 2.92, 4.16, 25.72, 36.80, 49.70,
        64.22, 70.75, 72.19, 81.57, 89.82, 123.34, 124.51, 136.71,
        145.12, 146.85, 157.79, 165.49, 166.72, 178.84, 200.00, 274.69
    ]
    static func count(within tolerance: Int) -> Int {
        differences.filter { abs($0) <= Double(tolerance) }.count
    }
}

private struct MealMarqueeRow: View {
    let images: [String]
    let speed: CGFloat
    let initialShift: CGFloat
    let cardSize: CGSize
    let viewportWidth: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var scene
    @State private var anchor = Date()
    @State private var elapsed: TimeInterval = 0

    var body: some View {
        let stride = cardSize.width + 10
        let cycle = CGFloat(images.count) * stride
        let paused = reduced || scene != .active
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: paused)) { timeline in
            let time = elapsed + (paused ? 0 : max(0, timeline.date.timeIntervalSince(anchor)))
            let offset = (initialShift * stride + CGFloat(time) * speed).truncatingRemainder(dividingBy: cycle)
            Color.clear
                .frame(width: viewportWidth, height: cardSize.height)
                .overlay(alignment: .leading) {
                    HStack(spacing: 10) {
                        ForEach(0..<(images.count * 2), id: \.self) { index in
                            Image(images[index % images.count])
                                .resizable().scaledToFill()
                                .frame(width: cardSize.width, height: cardSize.height)
                                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        }
                    }
                    .fixedSize()
                    .offset(x: offset > 0 ? offset - cycle : offset)
                }
                .clipped()
        }
        .environment(\.layoutDirection, .leftToRight)
        .onChange(of: paused) { stopped in
            let now = Date()
            if stopped { elapsed += now.timeIntervalSince(anchor) }
            anchor = now
        }
        .accessibilityHidden(true)
    }
}

private struct AccuracyStep: View {
    let compact: Bool
    let minHeight: CGFloat
    let viewportWidth: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let size = CGSize(width: viewportWidth * 0.39, height: min(viewportWidth * 0.32, minHeight * 0.19))
        ScrollView(showsIndicators: false) {
            VStack(spacing: 0) {
                Text("A photo vs. a scale")
                    .font(.system(compact ? .title : .largeTitle, design: .rounded, weight: .bold))
                    .tracking(-0.9)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22)
                    .padding(.top, compact ? 8 : 18)
                    .setupEntrance(1)

                Spacer(minLength: compact ? 16 : 24)
                VStack(spacing: 10) {
                    MealMarqueeRow(images: ["CarouselToast", "PracticeBowl", "CarouselYogurt", "CarouselPasta"],
                                   speed: -14, initialShift: -0.23, cardSize: size, viewportWidth: viewportWidth)
                    MealMarqueeRow(images: ["CarouselPizza", "CarouselSalad", "CarouselSteak"],
                                   speed: 12, initialShift: -0.68, cardSize: size, viewportWidth: viewportWidth)
                }
                .setupEntrance(2)

                Spacer(minLength: 4)
                HStack(spacing: 10) {
                    stat("Weighed ingredients", calories: 303, color: .primary)
                    Divider().frame(height: 68).accessibilityHidden(true)
                    stat("Photo scans", calories: 309, color: colorScheme == .dark ? MacroPalette.carbs : .blue)
                }
                .padding(.horizontal, 16)
                .frame(maxWidth: 400)
                .padding(.vertical, compact ? 15 : 24)
                .setupEntrance(3)

                Text("We weighted, measured, and scanned a bunch of the same dishes, and found on average, macroscan is 6 calories off!")
                    .setupSubtitle(light: .primary)
                    .font(compact ? .subheadline : .body)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 26)
                    .setupEntrance(4)
                Spacer(minLength: 4)
            }
            .multilineTextAlignment(.center)
            .frame(minHeight: minHeight)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func stat(_ label: LocalizedStringKey, calories: Int, color: Color) -> some View {
        VStack(spacing: 2) {
            Text(calories.formatted())
                .font(.system(size: compact ? 44 : 52, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(color)
            Text("calories")
                .font(.system(compact ? .footnote : .subheadline, design: .rounded, weight: .semibold))
                .foregroundStyle(color.opacity(0.82))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(MacroPalette.caption)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label) + Text(verbatim: ", ") + Text("\(calories) calories"))
    }
}

private struct LabelExplanation: View {
    let example: NutritionExample
    @AppStorage("ms_label_emphasis_seen") private var seen = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var progress: CGFloat = 0

    var body: some View {
        let copy = example.explanation
        let mark = example.isUS ? copy.range(of: String(localized: "wayyyyy")) :
            copy.range(of: #"[±%]?\p{Nd}+(?:[.,]\p{Nd}+)?\s*[%％٪]|%\p{Nd}+"#, options: .regularExpression) ??
            copy.range(of: #"\p{Nd}+(?:[.,]\p{Nd}+)?"#, options: .regularExpression)
        if let range = mark {
            let prefix = Text(verbatim: String(copy[..<range.lowerBound]))
            let emphasis = Text(verbatim: String(copy[range]))
                .font(.system(.body, design: .rounded, weight: .bold))
                .foregroundColor(.primary)
            let suffix = Text(verbatim: String(copy[range.upperBound...]))
            if #available(iOS 18, *) {
                let word = emphasis.customAttribute(EmphasisWave.Mark())
                Text("\(prefix)\(word)\(suffix)")
                    .textRenderer(EmphasisWave(progress: progress))
                    .accessibilityLabel(Text(verbatim: copy))
                    .task {
                        guard !seen, !reduced else { return }
                        do { try await Task.sleep(for: .milliseconds(520)) } catch { return }
                        seen = true
                        withAnimation(.linear(duration: 0.74)) { progress = 1 }
                    }
            } else {
                Text("\(prefix)\(emphasis)\(suffix)")
            }
        } else {
            Text(verbatim: copy)
        }
    }
}

// Move only the marked glyphs, keeping the line breaks and baseline stable.
@available(iOS 18, *)
private struct EmphasisWave: TextRenderer {
    struct Mark: TextAttribute {}
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            for run in line {
                guard run[Mark.self] != nil, progress > 0, progress < 1 else {
                    context.draw(run)
                    continue
                }
                for (index, glyph) in run.enumerated() {
                    let time = progress * 2 - CGFloat(index) / CGFloat(max(1, run.count - 1))
                    let lift = pow(sin(.pi * min(1, max(0, time))), 2)
                    var layer = context
                    layer.translateBy(x: 0, y: -3.5 * lift)
                    layer.scaleBy(x: 1, y: 1 + 0.10 * lift)
                    layer.draw(glyph)
                }
            }
        }
    }
}

private struct FoodLabelsStep: View {
    @Environment(\.locale) private var locale
    private var example: NutritionExample {
        NutritionExample(region: locale.region?.identifier, language: Bundle.main.preferredLocalizations.first ?? "en")
    }
    let compact: Bool
    let minHeight: CGFloat

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Even labels are estimates.")
                    .font(.system(compact ? .title : .largeTitle, design: .rounded, weight: .bold))
                    .tracking(-0.9)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, compact ? 8 : 18)
                    .setupEntrance(1)
                LabelExplanation(example: example)
                    .font(.body)
                    .setupSubtitle()
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 9)
                    .setupEntrance(2)

                Spacer(minLength: compact ? 14 : 22)
                NutritionLabelExample(example: example)
                    .frame(minHeight: 212, idealHeight: 212, maxHeight: min(388, max(212, minHeight * 0.56)))
                    .layoutPriority(-1)
                    .setupEntrance(3)
                Spacer(minLength: compact ? 14 : 22)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        baseline
                        Divider().frame(height: 16)
                        reference
                    }
                    .fixedSize()
                    VStack(alignment: .leading, spacing: 8) {
                        baseline
                        reference
                    }
                }
                .frame(maxWidth: .infinity)
                .setupEntrance(4)
                Spacer(minLength: 4).frame(maxHeight: compact ? 15 : 36)
            }
            // Propose the viewport as the ideal height, but allow scrolling for accessibility sizes.
            .frame(maxWidth: .infinity, minHeight: minHeight, idealHeight: minHeight)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder private var baseline: some View {
        switch example.rule {
        case .us, .energyBand, .energyCeiling, .kilojoules, .energyBelow, .canada:
            comparison(String(localized: "48-meal average"), 0.02.formatted(.percent.sign(strategy: .always())), .green)
        default:
            comparison(example.nutrient, [.sodiumStudy, .fatFree, .smallEnergy, .drink].contains(example.rule) ? example.result : example.printedAmount, .green)
        }
    }

    private var reference: some View {
        comparison(example.region == "US" ? String(localized: "FDA limit") : example.reference, example.comparison, .orange)
    }

    private func comparison(_ title: String, _ value: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title).fixedSize(horizontal: false, vertical: true)
            Text(verbatim: value).fontWeight(.bold).fixedSize()
        }
        .font(.subheadline.weight(.medium))
        .accessibilityElement(children: .combine)
    }
}

// The face and the turned corner share a curved edge. Grow both from the
// lower-right corner so that the printed type stays fixed to the flat paper.
private struct LabelPaper: Shape {
    var progress: CGFloat
    var fold = false
    var mirrored: Bool
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.maxX - rect.width * progress * (1 - x / 320),
                    y: rect.maxY - rect.width * progress * (250 - y) / 320)
        }
        var path = Path()
        path.move(to: point(320, 48))
        path.addCurve(to: point(293, 122), control1: point(320, 97), control2: point(314, 106))
        path.addLine(to: point(175, 216))
        path.addCurve(to: point(73, 250), control1: point(143, 242), control2: point(120, 250))
        if fold {
            path.addCurve(to: point(210, 130), control1: point(190, 250), control2: point(197, 176))
            path.addCurve(to: point(222, 121), control1: point(212, 122), control2: point(214, 120))
            path.addCurve(to: point(320, 48), control1: point(295, 134), control2: point(320, 127))
        } else {
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        }
        path.closeSubpath()
        if mirrored {
            return path.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: rect.midX * 2, ty: 0))
        }
        return path
    }
}

private struct NutritionLabelExample: View {
    let example: NutritionExample
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.layoutDirection) private var direction
    @State private var peeled = false
    @State private var manuallyToggled = false

    private func togglePeel() {
        manuallyToggled = true
        withAnimation(reduced ? nil : .easeInOut(duration: 0.45)) { peeled.toggle() }
    }

    var body: some View {
        GeometryReader { geo in
            let height = example.height
            let scale = min(geo.size.width * 0.88 / 286, geo.size.height / height)
            let progress: CGFloat = peeled ? 1 : 0
            let rtl = direction == .rightToLeft
            let paper = LabelPaper(progress: progress, mirrored: rtl)
            let curl = LabelPaper(progress: progress, fold: true, mirrored: rtl)
            let backing = RoundedRectangle(cornerRadius: 12, style: .continuous)
            ZStack {
                backing
                    .fill(LinearGradient(colors: [Color(red: 0.92, green: 0.52, blue: 0.07),
                                                  Color(red: 1, green: 0.78, blue: 0.32)],
                                         startPoint: UnitPoint(x: 0.60, y: 0.69), endPoint: .bottomTrailing))
                    .overlay {
                        // Only the exposed backing catches the rolled paper's shadow.
                        ZStack {
                            paper.fill(Color.brown.opacity(0.52))
                                .blur(radius: 12).offset(x: 5, y: 8)
                            paper.fill(Color.black.opacity(0.22))
                                .blur(radius: 2.5).offset(x: 1, y: 2)
                            backing.strokeBorder(.white.opacity(0.32), lineWidth: 1.2)
                        }
                        .clipShape(backing)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        VStack(alignment: .trailing, spacing: 0) {
                            Text(verbatim: example.isUS ? String(localized: "Up to") : example.printedAmount)
                                .font(.system(size: 16, weight: .medium))
                                .frame(maxWidth: 80, alignment: .trailing)
                                .lineLimit(1).minimumScaleFactor(0.52)
                            Text(verbatim: example.result)
                                .font(.system(size: 21, weight: .bold))
                                .frame(maxWidth: 95, alignment: .trailing)
                                .lineLimit(1).minimumScaleFactor(0.45)
                            if let change = example.change {
                                Text(verbatim: "(\(change))")
                                    .font(.system(size: 16, weight: .medium))
                                    .frame(maxWidth: 108, alignment: .trailing)
                                    .lineLimit(1).minimumScaleFactor(0.55)
                            }
                        }
                        .foregroundStyle(Color(red: 0.29, green: 0.15, blue: 0.01))
                        .padding(.bottom, 12).padding(.trailing, 13)
                    }
                Group {
                    if example.isUS {
                        printPanel
                    } else {
                        PrintedPackage(panel: .panel(example))
                    }
                }
                .clipShape(paper)
                // The specular strip follows the crease as it moves up the sheet.
                curl.fill(LinearGradient(stops: [
                    .init(color: Color(white: 0.94), location: 0),
                    .init(color: .white, location: 0.23),
                    .init(color: Color(white: 0.97), location: 0.47),
                    .init(color: Color(white: 0.77), location: 0.82),
                    .init(color: Color(red: 0.88, green: 0.85, blue: 0.80), location: 0.95),
                    .init(color: .white, location: 1)
                ], startPoint: UnitPoint(x: 1 - 0.36 * progress, y: 1 - 0.30 * progress),
                   endPoint: UnitPoint(x: 1 - 0.26 * progress, y: 1 - 0.20 * progress)))
                .overlay {
                    curl.stroke(.white.opacity(0.72), lineWidth: 0.8)
                }
            }
            .compositingGroup()
            .frame(width: 286, height: height)
            .contentShape(Rectangle())
            .onTapGesture { togglePeel() }
            .scaleEffect(scale)
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: example.isUS
            ? String(localized: "250 calories on the label. Up to 300 calories per serving on average.")
            : [example.nutrient, example.illustration, example.reference].joined(separator: ", ")))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { togglePeel() }
        .task {
            guard !reduced else { peeled = true; return }
            do { try await Task.sleep(for: .milliseconds(900)) } catch { return }
            guard !manuallyToggled else { return }
            withAnimation(.timingCurve(0.27, 0.72, 0.21, 1, duration: 0.85)) { peeled = true }
        }
    }

    // Leave room for marks above and below the baseline inside the printed rules.
    private var headingSize: CGFloat {
        switch Bundle.main.preferredLocalizations.first {
        case "bn", "kn", "th", "ur": 27
        default: 36
        }
    }

    // Printed type scales with the paper. VoiceOver uses the description above.
    private var printPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Nutrition Facts")
                .font(.system(size: headingSize, weight: .black))
                .minimumScaleFactor(0.46)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 42)
            Rectangle().frame(height: 1)
            Text("2 servings per container")
                .font(.system(size: 16))
                .frame(height: 21)
            HStack {
                Text("Serving size")
                Spacer(minLength: 9)
                Text("1 cup (170g)")
            }
            .font(.system(size: 18, weight: .bold))
            .frame(height: 23)
            Rectangle().frame(height: 9).padding(.vertical, 4)
            Text("Amount per serving")
                .font(.system(size: 13, weight: .bold))
                .frame(height: 17)
            HStack(alignment: .firstTextBaseline) {
                Text("Calories").font(.system(size: 30, weight: .black))
                Spacer()
                Text(250, format: .number).font(.system(size: 37, weight: .black))
            }
            .frame(height: 41)
            Rectangle().frame(height: 5)
            Text("% Daily Value*")
                .font(.system(size: 13, weight: .bold))
                .frame(maxWidth: .infinity, minHeight: 20, alignment: .trailing)
            nutrient("Total Fat", "\(10)g", 0.13)
            nutrient("Saturated Fat", "\(2)g", 0.10, indented: true)
            if example.fullUSPanel {
                printedUSRow("Trans Fat 0g")
            }
            nutrient("Cholesterol", "\(15.formatted())mg", 0.05)
            nutrient("Sodium", "\(320.formatted())mg", 0.14)
            nutrient("Total Carbohydrate", "\(30)g", 0.11)
            nutrient("Dietary Fiber", "\(3)g", 0.11, indented: true)
            if example.fullUSPanel {
                printedUSRow("Total Sugars 4g")
                printedUSRow("    Includes 2g Added Sugars", daily: "4%")
            }
            nutrient("Protein", "\(10)g")
            Rectangle().frame(height: 7)
            if example.fullUSPanel {
                printedUSRow("Vitamin D 0mcg 0%  •  Calcium 40mg 4%", inset: 0)
                printedUSRow("Iron 1mg 6%  •  Potassium 100mg 2%", inset: 0)
                Rectangle().frame(height: 3)
                Text(verbatim: "* The % Daily Value (DV) tells you how much a nutrient in a serving of food contributes to a daily diet. 2,000 calories a day is used for general nutrition advice.")
                    .font(.system(size: 9)).lineLimit(4)
            }
        }
        .fontDesign(.default)
        .lineLimit(1)
        .minimumScaleFactor(0.52)
        .foregroundStyle(.black)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(Rectangle().strokeBorder(.black, lineWidth: 2))
        .padding(7)
        .background(.white)
    }

    private func printedUSRow(_ text: String, daily: String = "", inset: CGFloat = 14) -> some View {
        VStack(spacing: 0) {
            Rectangle().frame(height: 0.8)
            HStack(spacing: 0) {
                Text(verbatim: text)
                Spacer(minLength: 0)
                Text(verbatim: daily).bold()
            }
            .font(.system(size: 13))
            .frame(height: 16)
        }
        .padding(.leading, inset)
    }

    private func nutrient(_ name: LocalizedStringKey, _ amount: LocalizedStringKey, _ dailyValue: Double? = nil, indented: Bool = false) -> some View {
        VStack(spacing: 0) {
            Rectangle().frame(height: 0.8)
            HStack(spacing: 4) {
                Text(name).fontWeight(indented ? .regular : .bold)
                Text(amount).layoutPriority(1)
                Spacer(minLength: 0)
                if let dailyValue {
                    Text(dailyValue, format: .percent).bold().layoutPriority(1)
                }
            }
            .font(.system(size: 14))
            .frame(height: example.fullUSPanel ? 15 : 20)
        }
        .padding(.leading, indented ? 14 : 0)
    }
}

private struct PromiseMessagesStep: View {
    let compact: Bool
    let minHeight: CGFloat
    let isCurrent: () -> Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var scene
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutDirection) private var direction

    private let messages: [LocalizedStringKey] = [
        "This app is made by humans, for humans.",
        "There’s never ANY ads.",
        "The app is always free.",
        "And, we never sell your data to ANYONE.",
        "Would you take a second to rate us?"
    ]
    @State private var count = 0
    @State private var typing = false
    @State private var readAt: Date?
    @State private var reacted = false
    private var instant: Bool { reduced || voiceOver }
    private var visible: Int { instant ? messages.count : count }
    private var bubbleColor: Color { scheme == .dark ? Color(white: 0.18) : Color(uiColor: .systemGray5) }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 0) {
                Text("One big favor")
                    .roundedFont(32, weight: .bold)
                    .tracking(-0.6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                    .setupEntrance(1)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(messages.indices, id: \.self) { index in
                        line(index)
                    }
                    receipt
                }
                .fontDesign(.default)
                .padding(.top, compact ? 25 : 38)
                .padding(.leading, 3)
                .padding(.trailing, compact ? 32 : 46)

                Spacer(minLength: 18)
            }
            .frame(maxWidth: .infinity, minHeight: minHeight)
        }
        .scrollBounceBehavior(.basedOnSize)
        .task(id: scene == .active && !instant) { await play() }
    }

    // Keep the transcript's final layout from the first frame. The next row
    // takes the typing indicator's place without moving previous messages.
    private func line(_ index: Int) -> some View {
        let shown = index < visible
        let privacyPromise = index == messages.count - 2
        return Text(messages[index])
            .font(compact ? .body : .title3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 15).padding(.vertical, 10)
            .background {
                RoundedRectangle(cornerRadius: 21, style: .continuous).fill(bubbleColor)
                    .overlay(alignment: .bottomLeading) {
                        MessageTail().fill(bubbleColor)
                            .frame(width: 20, height: 18)
                            .scaleEffect(x: direction == .rightToLeft ? -1 : 1)
                            .padding(.leading, -6)
                            .opacity(index == visible - 1 ? 1 : 0)
                    }
            }
            .overlay(alignment: .topTrailing) {
                if privacyPromise {
                    reaction
                        .scaleEffect(reacted || instant ? 1 : 0.01, anchor: .bottom)
                        .opacity(reacted || instant ? 1 : 0)
                        .offset(x: direction == .rightToLeft ? -16 : 16, y: -21)
                }
            }
            .scaleEffect(shown ? 1 : 0.62, anchor: .bottomLeading)
            .offset(y: shown ? 0 : 15)
            .opacity(shown ? 1 : 0)
            .accessibilityHidden(!shown)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .topLeading) {
                if !instant && typing && index == count {
                    TypingBubble(color: bubbleColor)
                        .transition(.scale(scale: 0.45, anchor: .bottomLeading).combined(with: .opacity))
                        .accessibilityHidden(true)
                }
            }
    }

    private var reaction: some View {
        Circle().fill(bubbleColor)
            .frame(width: 39, height: 39)
            .overlay(Circle().strokeBorder(scheme == .dark ? Color.black : .white, lineWidth: 2))
            .overlay(alignment: .bottomTrailing) {
                Circle().fill(bubbleColor).frame(width: 10, height: 10)
                    .overlay(Circle().fill(bubbleColor).frame(width: 5, height: 5).offset(x: 8, y: 8))
            }
            .overlay(Text(verbatim: "❤️").font(.system(size: 21)))
            .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
            .accessibilityHidden(true)
    }

    private var receipt: some View {
        ZStack(alignment: .leading) {
            if let date = readAt {
                Text("Read \(date.formatted(date: .omitted, time: .shortened))")
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                Text("Delivered").transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.leading, 8)
        .clipped()
        .opacity(visible == messages.count ? 1 : 0)
        .accessibilityHidden(true)
    }

    @MainActor private func play() async {
        guard scene == .active, readAt == nil else { return }
        guard !instant else {
            count = messages.count
            readAt = Date()
            reacted = true
            typing = false
            return
        }
        Haptics.prepare()
        do {
            for index in count..<messages.count {
                if index == messages.count - 1 && !reacted {
                    try await Task.sleep(for: .milliseconds(470))
                    guard isCurrent() else { return }
                    withAnimation(.spring(response: 0.37, dampingFraction: 0.56)) { reacted = true }
                    Haptics.play(.reaction)
                }
                try await Task.sleep(for: .milliseconds(index == 0 ? 245 : 270))
                guard isCurrent() else { return }
                withAnimation(.spring(response: 0.28, dampingFraction: 0.77)) { typing = true }
                try await Task.sleep(for: .milliseconds(index == 1 ? 390 : 605))
                guard isCurrent() else { return }
                withAnimation(.spring(response: 0.36, dampingFraction: 0.79)) {
                    typing = false
                    count = index + 1
                }
                Haptics.play(.message)
            }
            try await Task.sleep(for: .milliseconds(520))
            guard isCurrent() else { return }
            withAnimation(.easeOut(duration: 0.22)) { readAt = Date() }
        } catch { return }
    }
}

private struct MessageTail: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 6, y: 0))
        path.addCurve(to: CGPoint(x: 0, y: 18), control1: CGPoint(x: 6, y: 10), control2: CGPoint(x: 6, y: 15))
        path.addCurve(to: CGPoint(x: 20, y: 10), control1: CGPoint(x: 9, y: 18), control2: CGPoint(x: 15, y: 16))
        path.closeSubpath()
        return path
    }
}

private struct TypingBubble: View {
    let color: Color
    @Environment(\.layoutDirection) private var direction
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60)) { tick in
            let time = tick.date.timeIntervalSince(start)
            HStack(spacing: 4) {
                ForEach(0..<3) { i in
                    let lift = max(0, sin((time - 0.11 * Double(i)) * 9))
                    Circle().fill(Color.secondary).frame(width: 8, height: 8)
                        .opacity(0.44 + 0.56 * lift)
                        .offset(y: -3 * lift)
                }
            }
            .frame(width: 63, height: 38)
            .background(color, in: Capsule())
            .overlay(alignment: .bottomLeading) {
                Circle().fill(color).frame(width: 11, height: 11)
                    .overlay(Circle().fill(color).frame(width: 5, height: 5)
                        .offset(x: direction == .rightToLeft ? 8 : -8, y: 8))
            }
        }
    }
}

// The preview uses the production card and buttons. Its sample never enters
// the journal or the upload queue, even when the countdown finishes.
private struct PracticeScan: View {
    private enum Step { case camera, opening, inspecting, review }
    @State private var step = Step.camera
    @State private var demo = ScanJob(id: "practice", label: String(localized: "Salmon bowl"),
                                     thumbnail: UIImage(named: "PracticeBowl"), status: .scanning, mode: .fast)
    @Environment(\.scenePhase) private var scenePhase
    private var motion: AppMotion { AppMotion(reduceMotion) }
    let advance: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var framed = false
    @State private var details = false
    @State private var editing = false
    @State private var afterDetails: NextAction?
    @State private var sample = makeMeal()
    @State private var portion = 1.0
    @AccessibilityFocusState private var readResult: Bool
    private enum NextAction { case advance, edit }

    private static func makeMeal(scale: Double = 1) -> MealEntry {
        let foods = WelcomePhoto.Food.allCases
        let totals = foods.map(\.estimate)
        let title = String(localized: "Salmon bowl")
        func amount(_ value: Int) -> NutrientAmount { NutrientAmount(amount: (Double(value) * scale).rounded()) }
        return MealEntry(
            scanId: "practice", date: MealEntry.isoString(), productName: title,
            nutrients: FoodNutrients(
                name: title,
                calories: amount(totals.reduce(0) { $0 + $1.calories }),
                proteins: amount(totals.reduce(0) { $0 + $1.protein }),
                carbohydrates: amount(totals.reduce(0) { $0 + $1.carbs }),
                fats: amount(totals.reduce(0) { $0 + $1.fat }),
                ingredients: foods.map { MealIngredient(name: $0.name) }
            )
        )
    }

    var body: some View {
        VStack(spacing: 12) {
            if step == .review {
                Text("Your practice estimate")
                    .font(.title.bold()).accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($readResult)
                    .padding(.horizontal, 14)
                Text("Add to Today logs the meal. Just checking? Tap Not now before the 15-second timer ends.")
                    .setupSubtitle(light: .primary)
                    .padding(.horizontal, 14)
            } else {
                Text("Try a practice scan")
                    .font(.title.bold()).accessibilityAddTraits(.isHeader)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .setupEntrance(1)
                Text("Fit the whole dish in the frame, including any sides, sauces and drinks.")
                    .setupSubtitle(light: .primary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .setupEntrance(2)
            }

            photo
                .padding(.horizontal, step == .review ? 32 : 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(-1)
                .setupEntrance(3)
            if step == .review {
                Button {
                    Haptics.selection()
                    retake()
                } label: {
                    Label("Try again", systemImage: "arrow.counterclockwise")
                        .font(.subheadline.bold()).frame(minHeight: 44)
                }
                .buttonStyle(ResponsivePress())
                preview
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(motion.review)
            } else {
                Group {
                    if step == .camera {
                        shutter.transition(motion.row)
                    } else {
                        ScanProgressHeader(job: demo)
                            .scanTraySurface()
                            .accessibilityIdentifier("PracticeProgress")
                            .transition(motion.tray)
                    }
                }
                .frame(height: 94)
                .setupEntrance(4)
            }
        }
        .minimumScaleFactor(0.7)
        .multilineTextAlignment(.center)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        // The estimate floats above the physical bottom edge, just like Home.
        // Keep the shutter and processing chip above the home indicator.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, MacroSheetStyle.inset)
        .ignoresSafeArea(.container, edges: step == .review ? .bottom : [])
        .task(id: scenePhase == .active ? step : nil) {
            guard scenePhase == .active else { return }
            do { try await runStep() } catch { /* Back, backgrounding or another step cancels the delay. */ }
        }
        .sheet(isPresented: $details, onDismiss: {
            switch afterDetails {
            case .advance: advance()
            case .edit: editing = true
            case nil: break
            }
            afterDetails = nil
        }) {
            MealDetailSheet(meal: sample, isPreview: true, practiceGoals: .default,
                            onConfirm: { afterDetails = .advance },
                            onDiscard: { afterDetails = .advance },
                            onFix: { _ in afterDetails = .edit })
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(32)
        }
        .sheet(isPresented: $editing) {
            CorrectionEditor(request: MealCorrection(meal: Self.makeMeal()), practicePortion: portion) { _, scale, _, _ in
                portion = scale
                sample = Self.makeMeal(scale: scale)
                editing = false
                return nil
            }
        }
    }

    private var shutter: some View {
        Button {
            guard step == .camera else { return }
            Haptics.play(.shutter)
            demo.record(.photo)
            withAnimation(motion.handoff) { step = .opening }
        } label: {
            Circle().fill(.primary).frame(width: 62, height: 62)
                .padding(6)
                .overlay { Circle().stroke(.primary, lineWidth: 4) }
                .frame(width: 94, height: 94)
                .contentShape(Rectangle())
        }
        .buttonStyle(ResponsivePress())
        .accessibilityLabel("Take practice photo")
    }

    // Simulate the camera events locally. Only the review step owns a countdown.
    @MainActor private func runStep() async throws {
        switch step {
        case .camera:
            try await Task.sleep(for: .milliseconds(300))
            framed = true
        case .opening:
            try await Task.sleep(for: .milliseconds(480))
            demo.record(.inspect)
            demo.receive(.title(sample.productName))
            step = .inspecting
        case .inspecting:
            try await Task.sleep(for: .milliseconds(1840))
            Haptics.success()
            withAnimation(motion.handoff) { step = .review }
        case .review:
            readResult = true
        }
    }

    private var preview: some View {
        let job = ScanJob(id: sample.scanId, label: sample.productName,
                          thumbnail: UIImage(named: "PracticeBowl"), status: .preview(sample), mode: .fast)
        return MealPreviewSheet(job: job, meal: sample, onConfirm: advance, onDiscard: advance,
                                onFix: { editing = true }, onInspectDetails: { details = true },
                                paused: details || editing || afterDetails != nil || voiceOver,
                                onDismiss: retake)
            .multilineTextAlignment(.leading)
    }

    private func retake() {
        framed = false
        portion = 1.0
        sample = Self.makeMeal()
        demo = ScanJob(id: sample.scanId, label: sample.productName,
                       thumbnail: UIImage(named: "PracticeBowl"), status: .scanning, mode: .fast)
        withAnimation(motion.handoff) { step = .camera }
    }

    private var photo: some View {
        Image("PracticeBowl")
            .resizable().scaledToFit()
            .scaleEffect(framed || step != .camera || reduceMotion ? 1 : 1.84)
            .animation(reduceMotion ? nil : .timingCurve(0.34, 0, 0.18, 1, duration: 1.05), value: framed)
            .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
            .overlay {
                if step == .camera {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .padding(16)
                        .mask {
                            VStack(spacing: 0) {
                                Rectangle().frame(height: 54)
                                Spacer()
                                Rectangle().frame(height: 54)
                            }
                            .mask {
                                HStack { Rectangle().frame(width: 54); Spacer(); Rectangle().frame(width: 54) }
                            }
                        }
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                }
            }
            .accessibilityLabel("Salmon bowl")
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
            .frame(width: 268, height: ScaleScroll.rowHeight)
            .mask(LinearGradient(colors: [.clear, .black, .black, .clear],
                                 startPoint: .leading, endPoint: .trailing))
            ScaleScroll(selection: $selection, range: range, style: .age)
                .mask(LinearGradient(colors: [.clear, .black, .black, .black, .clear],
                                     startPoint: .top, endPoint: .bottom))
            GeometryReader { geometry in
                Text(unitLabel).roundedFont(16, weight: .medium).foregroundStyle(MacroPalette.caption)
                    .lineLimit(2).minimumScaleFactor(0.75)
                    .frame(width: max(0, geometry.size.width / 2 - 49), alignment: .leading)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .offset(y: 9)
            }
            .allowsHitTesting(false)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Age")
        .accessibilityValue("\(selection) \(unitLabel)")
        .accessibilityAdjustableAction { direction in
            let next = selection + (direction == .increment ? 1 : -1)
            guard range.contains(next) else { return }
            selection = next
            Haptics.selection()
        }
    }
}

private struct TargetWeightScale: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    let readout: String

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width * 0.61
            ZStack(alignment: .leading) {
                ScaleScroll(selection: $value, range: range, style: .targetWeight)
                    .id(range)
                    .mask(LinearGradient(colors: [.clear, .black, .black, .black, .black, .black, .clear],
                                         startPoint: .top, endPoint: .bottom))
                VStack(alignment: .leading, spacing: 6) {
                    Text("Target weight").font(.subheadline.weight(.semibold))
                        .foregroundStyle(MacroPalette.caption)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(value.formatted(.number.grouping(.never)))
                            .font(.system(size: 76, weight: .bold, design: .rounded))
                            .monospacedDigit().contentTransition(.numericText())
                        Text(verbatim: readout.filter { !$0.isNumber }.trimmingCharacters(in: .whitespaces))
                            .font(.system(size: 29, weight: .semibold, design: .rounded))
                    }
                    .lineLimit(1).minimumScaleFactor(0.5)
                }
                .frame(width: width, alignment: .leading)
                .offset(y: -16)
                .allowsHitTesting(false)

                HStack(spacing: 14) {
                    adjustment(-1)
                    adjustment(1)
                }
                .offset(y: min(92, geo.size.height * 0.33))

                Capsule().frame(width: min(80, geo.size.width * 0.22), height: 4)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .allowsHitTesting(false)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Target weight")
            .accessibilityValue(readout)
            .accessibilityAdjustableAction { direction in change(direction == .increment ? 1 : -1) }
        }
    }

    private func adjustment(_ delta: Int) -> some View {
        Button { change(delta) } label: {
            Image(systemName: delta > 0 ? "plus" : "minus")
                .font(.system(size: 19, weight: .semibold))
                .frame(width: 52, height: 52)
                .background(.primary.opacity(0.07), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(ResponsivePress(scale: 0.92))
        .disabled(!range.contains(value + delta))
        .opacity(range.contains(value + delta) ? 1 : 0.34)
    }

    private func change(_ delta: Int) {
        guard range.contains(value + delta) else { return }
        value += delta
        Haptics.selection()
    }
}

// Keep the time labels and shaded sections aligned, including on narrow screens.
private struct WeightGoalPlot {
    static let awardRadius: CGFloat = 32
    let inset: CGFloat
    let span: CGFloat
    let firstBreak: CGFloat
    let secondBreak: CGFloat

    init(width: CGFloat, gaining: Bool) {
        inset = min(26, width * 0.10)
        span = max(0, width - inset - Self.awardRadius - 3)
        firstBreak = gaining ? 0.27 : 0.26
        secondBreak = gaining ? 0.525 : 0.52
    }
}

private struct WeightGoalConfirmation: View {
    let start: String
    let target: String
    let change: String
    let gaining: Bool
    let milestones: [String]
    @Environment(\.layoutDirection) private var direction
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawn = false

    private var show: Bool { drawn || reduceMotion }

    private var headline: Text {
        let amount = Text(verbatim: change).foregroundColor(Color(uiColor: WeightGoalTrace.gold))
        return gaining
            ? Text("Gaining \(amount) is completely possible!")
            : Text("Losing \(amount) is completely possible!")
    }

    var body: some View {
        GeometryReader { geo in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    headline
                        .roundedFont(32, weight: .bold).tracking(-0.6)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilitySortPriority(3)
                        .setupEntrance(1)

                    Spacer(minLength: typeSize.isAccessibilitySize ? 8 : 26)
                    endpoint(isGoal: gaining)
                    habitNote
                        .frame(width: geo.size.width * (gaining ? 0.68 : typeSize.isAccessibilitySize ? 1 : 0.76))
                        .frame(maxWidth: .infinity, alignment: gaining ? .leading : .trailing)
                        .padding(.top, 3)
                        .padding(.bottom, -WeightGoalTrace.noteOverlap(gaining: gaining))
                    WeightGoalTrace(gaining: gaining, reduceMotion: reduceMotion)
                        .scaleEffect(x: direction == .rightToLeft ? -1 : 1)
                        .frame(height: graphHeight(in: geo.size))
                        .accessibilityHidden(true)
                    timeLabels(width: geo.size.width)
                    endpoint(isGoal: !gaining)
                    Spacer(minLength: typeSize.isAccessibilitySize ? 8 : 26)

                    Text("Based on what you’ve shared, this goal is well within your reach.")
                        .font(.system(.title3, design: .rounded, weight: .semibold))
                        .setupSubtitle()
                        .multilineTextAlignment(.center)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, typeSize.isAccessibilitySize ? 8 : 16)
                        .setupEntrance(3)
                }
                .frame(minHeight: geo.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .onAppear { drawn = true }
    }

    private func graphHeight(in size: CGSize) -> CGFloat {
        // Give larger text room before the confirmation needs to scroll.
        if typeSize.isAccessibilitySize { return max(116, min(132, size.height * 0.23)) }
        if gaining {
            let plot = WeightGoalPlot(width: size.width, gaining: true)
            // Reserve 31 points for the award and 10 below the fill.
            return max(132, min(41 + plot.span * 0.51, size.height * 0.38))
        }
        return max(146, min(size.width * 0.54, size.height * 0.38))
    }

    private func timeLabels(width: CGFloat) -> some View {
        let plot = WeightGoalPlot(width: width, gaining: gaining)
        let breaks: [CGFloat] = [0, plot.firstBreak, plot.secondBreak, 1]
        return HStack(spacing: 0) {
            ForEach(milestones.indices, id: \.self) { index in
                Text(verbatim: milestones[index])
                    .font(.system(.subheadline, design: .rounded, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .padding(.horizontal, 6)
                    .frame(width: plot.span * (breaks[index + 1] - breaks[index]))
                    .opacity(show ? 1 : 0)
                    .offset(y: show ? 0 : 5)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.24)
                        .delay(0.45 + Double(index) * 0.17), value: drawn)
            }
        }
        .padding(.leading, plot.inset)
        .padding(.bottom, typeSize.isAccessibilitySize ? 6 : 14)
        .accessibilityElement(children: .combine)
        .accessibilitySortPriority(1.25)
    }

    private func endpoint(isGoal: Bool) -> some View {
        let aboveChart = isGoal == gaining
        return VStack(alignment: isGoal ? .trailing : .leading, spacing: 3) {
            Text(isGoal ? "Target weight" : "Today")
                .font(.subheadline.weight(.medium)).foregroundStyle(MacroPalette.caption)
            Text(isGoal ? target : start).roundedFont(isGoal ? 38 : 27, weight: .bold)
                .lineLimit(1).minimumScaleFactor(0.64)
        }
        .accessibilityElement(children: .combine)
        .accessibilitySortPriority(isGoal ? 1 : 2)
        .offset(y: show ? 0 : (aboveChart ? -10 : 10))
        .scaleEffect(show ? 1 : 0.94, anchor: isGoal ? .trailing : .leading)
        .opacity(show ? 1 : 0)
        .animation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.84)
            .delay(isGoal ? 0.87 : 0.16), value: drawn)
        .frame(maxWidth: .infinity, alignment: isGoal ? .trailing : .leading)
    }

    private var habitNote: some View {
        let note = String(localized: "Progress starts slowly\nas you build new habits.",
                          comment: "Note on the goal chart. Keep the two lines short.")
        return Text(verbatim: note)
            .font(.system(.callout, design: .rounded, weight: .medium))
            .multilineTextAlignment(.center)
            .lineSpacing(1)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .accessibilityLabel(Text(verbatim: note.replacingOccurrences(of: "\n", with: " ")))
            .accessibilitySortPriority(1.5)
            .offset(y: show ? 0 : -8)
            .opacity(show ? 1 : 0)
            .animation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.84).delay(0.16), value: drawn)
    }
}

// Keep the pen and ink on the render server. Both animations use the same
// path, duration and easing so SwiftUI layout work can't separate them.
private struct WeightGoalTrace: UIViewRepresentable {
    // Let the note use the open side of the plot and start the arrow just below it.
    static func noteOverlap(gaining: Bool) -> CGFloat { gaining ? 38 : 9 }

    static let gold = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.86, green: 0.66, blue: 0.24, alpha: 1)
            : UIColor(red: 0.67, green: 0.45, blue: 0.04, alpha: 1)
    }

    let gaining: Bool
    let reduceMotion: Bool

    func makeUIView(context: Context) -> TraceView { TraceView() }

    func updateUIView(_ view: TraceView, context: Context) {
        view.configure(gaining: gaining, reduceMotion: reduceMotion)
    }

    final class TraceView: UIView {
        private let area = CALayer()
        private let silhouette = CAShapeLayer()
        private let shading = CAGradientLayer()
        private let reveal = CALayer()
        private let arrow = CAShapeLayer()
        private let strokeGradient = CAGradientLayer()
        private let line = CAShapeLayer()
        private let origin = CALayer()
        private let checkpoints = [CALayer(), CALayer()]
        private let pen = CALayer()
        private let trophy = CALayer()
        private let laurels = CALayer()
        private var gaining = false
        private var reduceMotion = false
        private var lastSize = CGSize.zero
        private var presented = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            layer.addSublayer(area)
            area.mask = silhouette
            area.addSublayer(shading)
            shading.mask = reveal
            reveal.backgroundColor = UIColor.black.cgColor
            reveal.anchorPoint = CGPoint(x: 1, y: 0.5)
            line.fillColor = nil
            line.lineJoin = .round
            line.lineCap = .round
            line.strokeColor = UIColor.black.cgColor
            strokeGradient.mask = line
            layer.addSublayer(strokeGradient)
            arrow.fillColor = nil
            arrow.lineWidth = 2
            arrow.lineJoin = .round
            arrow.lineCap = .round
            layer.addSublayer(arrow)
            for dot in checkpoints {
                dot.bounds = CGRect(x: 0, y: 0, width: 12, height: 12)
                dot.cornerRadius = 6
                dot.borderWidth = 2
                layer.addSublayer(dot)
            }
            for (circle, radius) in [(origin, CGFloat(10)), (pen, 16)] {
                circle.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
                circle.cornerRadius = radius
                layer.addSublayer(circle)
            }
            origin.borderWidth = 4
            trophy.frame = pen.bounds.insetBy(dx: 7, dy: 7)
            trophy.backgroundColor = UIColor.white.cgColor
            let icon = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
            let glyph = CALayer()
            glyph.frame = trophy.bounds
            glyph.contentsGravity = .resizeAspect
            glyph.contents = UIImage(systemName: "trophy.fill", withConfiguration: icon)?.cgImage
            trophy.mask = glyph
            pen.addSublayer(trophy)

            laurels.bounds = CGRect(x: 0, y: 0, width: WeightGoalPlot.awardRadius * 2, height: 42)
            laurels.position = CGPoint(x: pen.bounds.midX, y: pen.bounds.midY)
            let leaves = CALayer()
            leaves.frame = laurels.bounds
            let config = UIImage.SymbolConfiguration(pointSize: 42, weight: .semibold)
            for (name, x) in [("laurel.leading", CGFloat.zero), ("laurel.trailing", laurels.bounds.width - 17)] {
                let branch = CALayer()
                branch.frame = CGRect(x: x, y: 0, width: 17, height: laurels.bounds.height)
                branch.contents = UIImage(systemName: name, withConfiguration: config)?.cgImage
                leaves.addSublayer(branch)
            }
            laurels.mask = leaves
            pen.addSublayer(laurels)
            applyInk()
        }

        required init?(coder: NSCoder) { nil }

        private func applyInk() {
            let neutral = UIColor.label.resolvedColor(with: traitCollection)
            let ink = neutral.cgColor
            arrow.strokeColor = ink
            let warm = WeightGoalTrace.gold.resolvedColor(with: traitCollection)
            strokeGradient.colors = [ink, ink, warm.cgColor]
            shading.colors = [
                neutral.withAlphaComponent(0.045).cgColor, neutral.withAlphaComponent(0.075).cgColor,
                neutral.withAlphaComponent(0.12).cgColor, neutral.withAlphaComponent(0.085).cgColor,
                warm.withAlphaComponent(0.14).cgColor, warm.withAlphaComponent(0.32).cgColor
            ]
            origin.borderColor = ink
            origin.backgroundColor = (traitCollection.userInterfaceStyle == .dark ? UIColor.black : .white).cgColor
            for dot in checkpoints {
                dot.borderColor = ink
                dot.backgroundColor = origin.backgroundColor
            }
            laurels.backgroundColor = warm.cgColor
            pen.backgroundColor = warm.cgColor
        }

        override func traitCollectionDidChange(_ previous: UITraitCollection?) {
            super.traitCollectionDidChange(previous)
            if traitCollection.hasDifferentColorAppearance(comparedTo: previous) { applyInk() }
        }

        func configure(gaining: Bool, reduceMotion: Bool) {
            if self.gaining != gaining { lastSize = .zero }
            if reduceMotion && !self.reduceMotion { finish() }
            self.gaining = gaining
            self.reduceMotion = reduceMotion
            setNeedsLayout()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { finish() } else { setNeedsLayout() }
        }

        private func finish() {
            for part in [arrow, line, reveal, origin, pen, trophy, laurels] + checkpoints { part.removeAllAnimations() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard window != nil, bounds.width > 0, bounds.height > 62, lastSize != bounds.size else { return }
            lastSize = bounds.size
            let plot = WeightGoalPlot(width: bounds.width, gaining: gaining)
            let span = plot.span
            guard span > 0 else { return }
            let baseline = bounds.maxY - 10
            let bottom = gaining ? baseline - (baseline - 31) * 0.31 : baseline - min(span * 0.15, bounds.height * 0.25)
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: plot.inset + x * span, y: 31 + (gaining ? 1 - y : y) * (bottom - 31))
            }
            // The bends also anchor the section boundaries and the note's arrow.
            let firstBreak = plot.firstBreak
            let secondBreak = plot.secondBreak
            let early = point(firstBreak, gaining ? 0.065 : 0.055)
            let middle = point(secondBreak, 0.46)
            let path = CGMutablePath()
            path.move(to: point(0, 0))
            if gaining {
                // Shared tangents keep the rise continuous through both milestones.
                path.addCurve(to: early, control1: point(0.09, 0.012), control2: point(0.21, 0.025))
                path.addCurve(to: middle, control1: point(0.33, 0.105), control2: point(0.425, 0.31))
                path.addCurve(to: point(1, 1), control1: point(0.685, 0.70), control2: point(0.84, 0.96))
            } else {
                path.addCurve(to: early, control1: point(0.10, 0), control2: point(0.18, 0.015))
                path.addCurve(to: middle, control1: point(0.34, 0.095), control2: point(0.42, 0.32))
                path.addCurve(to: point(1, 1), control1: point(0.68, 0.684), control2: point(0.83, 1))
            }

            // Sweep back toward the slow start, then flick the tip in a second stroke.
            let tip = CGPoint(x: early.x + 2, y: early.y - (gaining ? 14 : 10))
            let tail = CGPoint(x: bounds.width * (gaining ? 0.34 : 0.62),
                               y: WeightGoalTrace.noteOverlap(gaining: gaining) + 3)
            func ink(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: tip.x + (tail.x - tip.x) * x, y: tail.y + (tip.y - tail.y) * y)
            }
            let pointer = CGMutablePath()
            pointer.move(to: tail)
            if gaining {
                // Approach the rising line from above, inside the unfilled side.
                pointer.addCurve(to: tip, control1: CGPoint(x: tail.x - 5, y: ink(0, 0.30).y),
                                 control2: CGPoint(x: tip.x - 42, y: ink(0, 0.45).y))
                pointer.move(to: CGPoint(x: tip.x - 16, y: tip.y - 5))
                pointer.addQuadCurve(to: tip, control: CGPoint(x: tip.x - 7, y: tip.y - 1))
                pointer.addQuadCurve(to: CGPoint(x: tip.x + 1, y: tip.y - 15),
                                     control: CGPoint(x: tip.x - 1, y: tip.y - 7))
            } else {
                pointer.addCurve(to: ink(0.71, 0.28), control1: ink(0.98, 0.16), control2: ink(0.83, 0.30))
                pointer.addCurve(to: ink(0.29, 0.23), control1: ink(0.55, 0.25), control2: ink(0.47, 0.10))
                pointer.addCurve(to: tip, control1: ink(0.16, 0.32), control2: ink(0.06, 0.59))
                pointer.move(to: CGPoint(x: tip.x + 5, y: tip.y - 14))
                pointer.addQuadCurve(to: tip, control: CGPoint(x: tip.x + 1, y: tip.y - 7))
                pointer.addQuadCurve(to: CGPoint(x: tip.x + 17, y: tip.y - 1),
                                     control: CGPoint(x: tip.x + 7, y: tip.y - 3))
            }

            // Resizing or changing accessibility settings must leave the
            // finished graphic in place, without replaying the arrival.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            finish()
            arrow.frame = bounds
            arrow.path = pointer
            line.frame = bounds
            line.lineWidth = gaining ? 3 : 3.5
            line.path = path
            for (dot, position) in zip(checkpoints, [early, middle]) {
                dot.isHidden = !gaining
                dot.position = position
            }
            // Reserve room for the round cap and a small gap before the leaves.
            let clearance = WeightGoalPlot.awardRadius + line.lineWidth / 2 + 2
            line.strokeEnd = max(0, 1 - clearance / span)
            // Close the exact stroke to the baseline. Paired stops separate
            // the three phases without placing markers across the line.
            let start = point(0, 0), end = point(1, 1)
            let fill = CGMutablePath()
            fill.addPath(path)
            let right = CGPoint(x: end.x, y: baseline)
            let left = CGPoint(x: start.x, y: baseline)
            let radius = min(16, (baseline - bottom) * 0.75)
            fill.addArc(tangent1End: right, tangent2End: left, radius: radius)
            fill.addArc(tangent1End: left, tangent2End: start, radius: radius)
            fill.closeSubpath()
            area.frame = bounds
            silhouette.frame = bounds
            silhouette.path = fill
            for gradient in [shading, strokeGradient] {
                gradient.frame = bounds
                gradient.startPoint = CGPoint(x: start.x / bounds.width, y: 0.5)
                gradient.endPoint = CGPoint(x: end.x / bounds.width, y: 0.5)
            }
            strokeGradient.locations = [0, firstBreak, 1].map { NSNumber(value: Double($0)) }
            shading.locations = [0, firstBreak, firstBreak, secondBreak, secondBreak, 1].map { NSNumber(value: Double($0)) }
            reveal.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height * 2)
            reveal.position = end
            origin.position = start
            pen.position = end
            guard !presented else { return }
            presented = true
            guard !reduceMotion else { return }

            let begin = layer.convertTime(CACurrentMediaTime(), from: nil) + 0.30
            let travel = 0.92
            let easing = CAMediaTimingFunction(controlPoints: 0.36, 0.04, 0.32, 1)
            let appear = CABasicAnimation(keyPath: "transform.scale")
            appear.fromValue = 0
            appear.toValue = 1
            appear.beginTime = begin - 0.16
            appear.duration = 0.16
            appear.fillMode = .backwards
            origin.add(appear, forKey: "appear")
            if gaining {
                // Reveal each ring just as the eased pen clears its center.
                for (dot, phase) in zip(checkpoints, [0.27, 0.39]) {
                    appear.beginTime = begin + travel * phase
                    appear.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    dot.add(appear, forKey: "appear")
                }
            }

            // Match the pen's travel until the cap, then hold while the pen
            // and the shaded area finish the last few points to the trophy.
            let draw = CAKeyframeAnimation(keyPath: "strokeEnd")
            let stop = NSNumber(value: Double(line.strokeEnd))
            draw.values = [0, stop, stop]
            draw.keyTimes = [0, stop, 1]
            draw.duration = travel
            draw.beginTime = begin
            draw.timingFunction = easing
            draw.fillMode = .backwards
            line.add(draw, forKey: "draw")
            let pointOut = CABasicAnimation(keyPath: "strokeEnd")
            pointOut.fromValue = 0
            pointOut.toValue = 1
            pointOut.duration = 0.44
            pointOut.beginTime = begin + 0.30
            pointOut.timingFunction = CAMediaTimingFunction(controlPoints: 0.33, 0.08, 0.57, 1)
            pointOut.fillMode = .backwards
            arrow.add(pointOut, forKey: "pointOut")

            let move = CAKeyframeAnimation(keyPath: "position")
            move.path = path
            move.calculationMode = .paced
            move.duration = travel
            move.beginTime = begin
            move.timingFunction = easing
            move.fillMode = .backwards
            // The mask's trailing edge travels with the pen, including on steep slopes.
            reveal.add(move, forKey: "travel")
            pen.add(move, forKey: "travel")
            let settle = CAKeyframeAnimation(keyPath: "transform.scale")
            settle.values = [0, 0.48, 0.48, 1.08, 1]
            settle.keyTimes = [0, 0.13, 0.76, 0.87, 1]
            settle.beginTime = begin - 0.10
            settle.duration = (travel + 0.10) / 0.76
            settle.fillMode = .backwards
            pen.add(settle, forKey: "settle")
            let award = CABasicAnimation(keyPath: "transform.scale")
            award.fromValue = 0
            award.toValue = 1
            award.beginTime = begin + travel
            award.duration = 0.16
            award.timingFunction = CAMediaTimingFunction(name: .easeOut)
            award.fillMode = .backwards
            trophy.add(award, forKey: "award")
            let unfurl = CABasicAnimation(keyPath: "transform.scale.y")
            unfurl.fromValue = 0
            unfurl.toValue = 1
            unfurl.beginTime = award.beginTime + 0.07
            unfurl.duration = 0.24
            unfurl.timingFunction = CAMediaTimingFunction(name: .easeOut)
            unfurl.fillMode = .backwards
            laurels.add(unfurl, forKey: "unfurl")
        }
    }
}

private struct MeasurementControl: View {
    let title: LocalizedStringKey
    let readout: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let major: Int
    let spacing: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 8) {
            Text(title)
                .roundedFont(15, weight: .semibold)
                .foregroundStyle(MacroPalette.caption)
            Text(readout)
                .font(.system(size: 46, weight: .bold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: range)
                .lineLimit(1).minimumScaleFactor(0.65)
                .padding(.horizontal, 56)
            Spacer(minLength: 44)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 158)
        .overlay {
            // The scroll surface covers the readout too. The needle stays fixed.
            ScaleScroll(selection: $value, range: range, style: .ruler(major: major, spacing: spacing))
                .id(range)
                .mask(LinearGradient(colors: [.clear, .black, .black, .black, .black, .black, .clear],
                                     startPoint: .leading, endPoint: .trailing))
        }
        .overlay(alignment: .top) {
            HStack {
                stepButton(-1)
                Spacer()
                stepButton(1)
            }
            .padding(.top, 29)
        }
        .overlay(alignment: .bottom) {
            Capsule().frame(width: 3, height: 48).allowsHitTesting(false)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(readout)
        .accessibilityAdjustableAction { direction in
            step(direction == .increment ? 1 : -1)
        }
    }

    private func stepButton(_ amount: Int) -> some View {
        Button { step(amount) } label: {
            Image(systemName: amount > 0 ? "plus" : "minus")
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 36, height: 36)
                .background(Color.primary.opacity(0.07), in: Circle())
                .frame(width: 52, height: 52)
                .contentShape(Rectangle())
        }
        .buttonStyle(ResponsivePress(scale: 0.92))
        .disabled(!range.contains(value + amount))
        .opacity(range.contains(value + amount) ? 1 : 0.3)
    }

    private func step(_ amount: Int) {
        let next = value + amount
        guard range.contains(next) else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { value = next }
        Haptics.selection()
    }
}

// Share UIKit's momentum and touch interruption between the wheel and both rulers.
private struct ScaleScroll: UIViewRepresentable {
    static let rowHeight: CGFloat = 74

    enum Style {
        case age
        case targetWeight
        case ruler(major: Int, spacing: CGFloat)
    }

    @Binding var selection: Int
    let range: ClosedRange<Int>
    let style: Style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction

    func makeUIView(context: Context) -> NumberScroll {
        NumberScroll(range: range, value: selection, style: style, rtl: direction == .rightToLeft)
    }

    func updateUIView(_ view: NumberScroll, context: Context) {
        view.changed = { selection = $0 }
        view.reduceMotion = reduceMotion
        if view.value != selection, !view.isTracking {
            // A one-step tap takes priority over a previous flick.
            view.select(selection, animated: !reduceMotion)
        }
    }

    final class NumberScroll: UIScrollView, UIScrollViewDelegate {
        private let range: ClosedRange<Int>
        private let verticalRuler: Bool
        private let rtl: Bool
        private let horizontal: Bool
        private let reverse: Bool
        private let spacing: CGFloat
        private let major: Int
        private var marks: [UIView] = []
        private var lastSize = CGSize.zero
        private var movingToTap = false
        private(set) var value: Int
        var reduceMotion = false
        var changed: ((Int) -> Void)?

        init(range: ClosedRange<Int>, value: Int, style: Style, rtl: Bool) {
            self.range = range
            self.value = value
            self.rtl = rtl
            if case .targetWeight = style { verticalRuler = true } else { verticalRuler = false }
            switch style {
            case .targetWeight:
                horizontal = false
                reverse = true
                spacing = 28
                major = 5
            case .age:
                horizontal = false
                reverse = false
                spacing = ScaleScroll.rowHeight
                major = 5
            case let .ruler(interval, distance):
                horizontal = true
                reverse = rtl
                spacing = distance
                major = interval
            }
            super.init(frame: .zero)
            showsHorizontalScrollIndicator = false
            showsVerticalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            decelerationRate = .normal
            delegate = self
            let font = UIFont.monospacedDigitSystemFont(ofSize: 56, weight: .bold)
            let rounded = UIFont(descriptor: font.fontDescriptor.withDesign(.rounded) ?? font.fontDescriptor, size: 56)
            for number in markRange {
                let mark: UIView
                if verticalRuler {
                    let big = number.isMultiple(of: major)
                    let line = UIView(frame: CGRect(x: 0, y: 0, width: big ? 54 : 28, height: big ? 2.6 : 1.6))
                    line.layer.cornerRadius = line.bounds.height / 2
                    line.backgroundColor = UIColor.label.withAlphaComponent(big ? 0.55 : 0.24)
                    if big && range.contains(number) {
                        let label = UILabel()
                        label.text = number.formatted(.number.grouping(.never))
                        label.font = UIFont.monospacedDigitSystemFont(ofSize: 16, weight: .medium)
                        label.textColor = .secondaryLabel
                        label.sizeToFit()
                        label.center = CGPoint(x: rtl ? 66 + label.bounds.width / 2 : -12 - label.bounds.width / 2, y: line.bounds.midY)
                        line.addSubview(label)
                    }
                    mark = line
                } else if horizontal {
                    let big = number.isMultiple(of: major)
                    let middle = number.isMultiple(of: major / 2)
                    mark = UIView(frame: CGRect(x: 0, y: 0, width: big ? 2.2 : 1.5,
                                                height: big ? 34 : middle ? 24 : 14))
                    mark.backgroundColor = UIColor.label.withAlphaComponent(big ? 0.55 : middle ? 0.34 : 0.2)
                    mark.layer.cornerRadius = mark.bounds.width / 2
                } else {
                    let label = UILabel()
                    label.text = number.formatted(.number.grouping(.never))
                    label.font = rounded
                    label.textAlignment = .center
                    label.bounds.size = CGSize(width: 108, height: spacing)
                    mark = label
                }
                mark.isUserInteractionEnabled = false
                addSubview(mark)
                marks.append(mark)
            }
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != lastSize, bounds.width > 0, bounds.height > 0 else { return }
            lastSize = bounds.size
            let length = CGFloat(range.count - 1) * spacing
            contentSize = CGSize(width: bounds.width + (horizontal ? length : 0),
                                 height: bounds.height + (horizontal ? 0 : length))
            for (number, mark) in zip(markRange, marks) {
                let offset = position(of: number)
                if verticalRuler {
                    let inset = mark.bounds.width / 2
                    mark.center = CGPoint(x: rtl ? inset : bounds.width - inset, y: bounds.height / 2 + offset)
                    continue
                }
                mark.center = horizontal
                    ? CGPoint(x: bounds.width / 2 + offset, y: bounds.height - mark.bounds.height / 2)
                    : CGPoint(x: bounds.width / 2, y: bounds.height / 2 + offset)
            }
            select(value, animated: false)
            updateAppearance()
        }

        // Decorative ticks finish the ruler at either stop, without adding
        // selectable values on the wrong side of today's measurement.
        private var markRange: ClosedRange<Int> {
            verticalRuler ? (range.lowerBound - 18)...(range.upperBound + 18) : range
        }

        private func position(of number: Int) -> CGFloat {
            CGFloat(reverse ? range.upperBound - number : number - range.lowerBound) * spacing
        }

        private func number(at offset: CGFloat) -> Int {
            let index = min(range.count - 1, max(0, Int((offset / spacing).rounded())))
            return reverse ? range.upperBound - index : range.lowerBound + index
        }

        func select(_ number: Int, animated: Bool) {
            value = number
            let offset = position(of: number)
            let point = horizontal ? CGPoint(x: offset, y: 0) : CGPoint(x: 0, y: offset)
            movingToTap = animated && point != contentOffset
            setContentOffset(point, animated: movingToTap)
        }

        @objc private func tapped(_ gesture: UITapGestureRecognizer) {
            let location = gesture.location(in: self)
            if verticalRuler && (rtl ? location.x : bounds.width - location.x) > bounds.width * 0.4 { return }
            let target = number(at: horizontal ? location.x - bounds.width / 2 : location.y - bounds.height / 2)
            // Commit at touch-up so an immediate Continue uses the tapped value.
            // During a drag the readout tracks the finger without animation lag.
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { commit(target) }
            select(target, animated: !reduceMotion)
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            movingToTap = false
        }

        func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                       targetContentOffset: UnsafeMutablePointer<CGPoint>) {
            let point = targetContentOffset.pointee
            // Preserve UIKit's normal glide on a flick. Blend out its projected
            // travel for small corrections, then snap to one complete unit.
            let speed = abs(horizontal ? velocity.x : velocity.y)
            let t = min(1, max(0, (speed - 0.18) / 0.42))
            let coast = t * t * (3 - 2 * t)
            let start = horizontal ? contentOffset.x : contentOffset.y
            let distance = (horizontal ? point.x : point.y) - start
            let target = position(of: number(at: start + distance * coast))
            if horizontal { targetContentOffset.pointee.x = target }
            else { targetContentOffset.pointee.y = target }
        }

        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            movingToTap = false
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            updateAppearance()
            guard !movingToTap, isDragging || isDecelerating || isTracking else { return }
            commit(number(at: horizontal ? contentOffset.x : contentOffset.y))
        }

        private func commit(_ next: Int) {
            guard next != value else { return }
            value = next
            changed?(next)
            Haptics.tick(major: next.isMultiple(of: major))
        }

        private func updateAppearance() {
            guard !horizontal else { return }
            if verticalRuler {
                for (number, tick) in zip(markRange, marks) {
                    let distance = abs(tick.center.y - bounds.midY)
                    guard distance <= bounds.height / 2 + spacing else { continue }
                    tick.alpha = (range.contains(number) ? 1 : 0.28) * min(1, distance / spacing)
                }
                return
            }
            for label in marks {
                let distance = abs(label.center.y - bounds.midY) / spacing
                guard distance < 4 else { continue }
                let emphasis = 1 / (1 + 2 * distance * distance)
                let scale = 0.46 + 0.54 * emphasis
                label.transform = CGAffineTransform(scaleX: scale, y: scale)
                label.alpha = 0.22 + 0.78 * emphasis
            }
        }
    }
}

// MARK: - Daily targets

private struct PlanEnergyRing: View {
    let plan: DailyGoals
    let diameter: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawn = false

    var body: some View {
        // Normalize after rounding grams so the last arc ends exactly at twelve.
        let protein = CGFloat(plan.proteins * 4)
        let carbs = CGFloat(plan.carbohydrates * 4)
        let total = max(1, protein + carbs + CGFloat(plan.fats * 9))
        let first = protein / total
        let second = (protein + carbs) / total
        ZStack {
            ZStack {
                segment(0, first, MacroPalette.protein)
                segment(first, second, MacroPalette.carbs)
                segment(second, 1, MacroPalette.fat)
            }
            .rotationEffect(.degrees(-90))
            .accessibilityHidden(true)
            VStack(spacing: 3) {
                Image(systemName: "flame.fill").font(.system(size: diameter * 0.105))
                    .accessibilityHidden(true)
                Text(plan.calories.formatted())
                    .roundedFont(diameter * 0.205, weight: .bold)
                    .lineLimit(1).minimumScaleFactor(0.75)
                Text("calories per day")
                    .roundedFont(diameter * 0.068, weight: .semibold)
                    .foregroundStyle(MacroPalette.caption)
            }
            .frame(width: diameter * 0.75)
            .opacity(drawn || reduceMotion ? 1 : 0)
            .offset(y: drawn || reduceMotion ? 0 : 8)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.34).delay(0.10), value: drawn)
            .accessibilityElement(children: .combine)
        }
        .frame(width: diameter, height: diameter)
        .onAppear { drawn = true }
    }

    private func segment(_ start: CGFloat, _ end: CGFloat, _ color: Color) -> some View {
        Circle()
            .inset(by: diameter * 0.034)
            .trim(from: start + 0.015, to: drawn || reduceMotion ? end - 0.015 : start + 0.015)
            .stroke(color, style: StrokeStyle(lineWidth: diameter * 0.068, lineCap: .round))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.58).delay(0.12 + Double(start) * 0.16), value: drawn)
    }
}

// MARK: - Welcome

private struct OnboardingContinueButton: View {
    @Environment(\.colorScheme) private var colorScheme
    var title: LocalizedStringKey = "Continue"
    var enabled = true
    let action: () -> Void

    var body: some View {
        button
            .padding(.horizontal, 22)
            .padding(.top, 10)
            .padding(.bottom, 18)
    }

    @ViewBuilder private var button: some View {
        if #available(iOS 26.0, *) {
            Button(action: action) {
                Text(title)
                    .roundedFont(17.5, weight: .bold)
                    .foregroundStyle(colorScheme == .dark ? .black : .white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 56)
                    .contentShape(Rectangle())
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
                    .frame(height: 62)
                    .contentShape(Rectangle())
                    .background(Capsule().fill(enabled ? Color.primary : Color.primary.opacity(0.18)))
            }
            .buttonStyle(ResponsivePress())
            .disabled(!enabled)
        }
    }
}

struct WelcomeLanding: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    var animateEntrance = true
    let onContinue: () -> Void

    private var revealed: Bool { appeared || reduceMotion || !animateEntrance }

    var body: some View {
        VStack(spacing: 0) {
            WelcomePhoto(animateEntrance: animateEntrance)
                .scaleEffect(revealed ? 1 : 1.045)
                .animation(.timingCurve(0.18, 0.72, 0.18, 1, duration: 0.86), value: appeared)
                .ignoresSafeArea(edges: .top)
                .padding(.bottom, -40)
            VStack(spacing: 0) {
                welcomeTitle
                OnboardingContinueButton(action: onContinue)
            }
            .frame(maxWidth: .infinity)
            .background {
                RoundedRectangle(cornerRadius: 40, style: .continuous)
                    .fill(MacroPalette.canvas(for: scheme))
                    .padding(.bottom, -50)
                    .ignoresSafeArea(edges: .bottom)
                    .shadow(color: .black.opacity(0.12), radius: 16, y: -4)
            }
            .layoutPriority(1)
            .offset(y: revealed ? 0 : 24)
            .animation(.spring(response: 0.54, dampingFraction: 0.94), value: appeared)
        }
        .onAppear { appeared = true }
        .background(MacroPalette.canvas(for: scheme).ignoresSafeArea())
        .fontDesign(.rounded)
    }

    private var welcomeTitle: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Image("MacroScanIcon").renderingMode(.template).resizable().scaledToFit()
                    .frame(width: 58, height: 58).accessibilityHidden(true)
                Text(verbatim: "macroscan")
                    .roundedFont(41, weight: .bold)
                    .tracking(-1.2)
                    .lineLimit(1).minimumScaleFactor(0.72)
                    .accessibilityAddTraits(.isHeader)
            }
            Text("Take a photo to see calories and macros.")
                .font(.system(.body, design: .rounded, weight: .medium))
                .setupSubtitle(light: .primary.opacity(0.72))
                .multilineTextAlignment(.center)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
        .padding(.horizontal, 22)
        .padding(.top, 26)
        .padding(.bottom, 20)
    }
}

private struct IngredientTrace: View {
    let diameter: CGSize
    let tilt: Double
    let lifting: Bool

    var body: some View {
        IngredientStroke(ink: IngredientLoop(), lifting: lifting)
            .frame(width: diameter.width, height: diameter.height)
            .rotationEffect(.degrees(tilt))
    }
}

// Each new note gets its own drawing state. The other two never replay.
private struct IngredientEntrance<Content: View>: View {
    let immediate: Bool
    @ViewBuilder let content: (Bool) -> Content
    @State private var drawn = false

    var body: some View {
        content(immediate || drawn)
            .onAppear { drawn = true }
    }
}

private struct WelcomePhoto: View {
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var selection: Food?

    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var cue = 0

    // Every adjacent pair, including the wrap, changes exactly one note.
    private static let sequence: [[Food]] = [
        [.rice, .salmon, .avocado],
        [.rice, .cucumber, .avocado],
        [.edamame, .cucumber, .avocado],
        [.edamame, .onion, .avocado],
        [.edamame, .onion, .scallion],
        [.sesame, .onion, .scallion],
        [.sesame, .onion, .avocado],
        [.rice, .onion, .avocado]
    ]
    private var foods: [Food] { Self.sequence[cue] }
    @State private var circled: Food?
    @State private var nextCue: Int?
    private var retiring: Food? {
        guard let nextCue else { return nil }
        return foods.first { !Self.sequence[nextCue].contains($0) }
    }
    private var playing: Bool { phase == .active && !voiceOver && !reduceMotion && selection == nil }

    private func rotate(by increment: Int) {
        selection = nil
        nextCue = (cue + increment + Self.sequence.count) % Self.sequence.count
    }

    // Keep the same SwiftUI identity while the old ink unwinds. Removing the
    // ForEach item first would also destroy the title anchor used by its arrow.
    private func finishRotation() async {
        guard let next = nextCue else { return }
        if !reduceMotion && !voiceOver {
            do { try await Task.sleep(for: .milliseconds(590)) } catch { return }
        }
        guard !Task.isCancelled, nextCue == next else { return }
        circled = Self.sequence[next].first { !foods.contains($0) }
        cue = next
        nextCue = nil
    }

    private func play() async {
        guard playing else { return }
        do {
            try await Task.sleep(for: .seconds(4.5))
            while !Task.isCancelled && playing {
                rotate(by: 1)
                try await Task.sleep(for: .seconds(3.1))
            }
        } catch { return }
    }

    fileprivate enum Food: CaseIterable {
        case rice, salmon, avocado, edamame, cucumber, onion, sesame, scallion

        var name: String {
            switch self {
            case .rice: return String(localized: "Rice")
            case .salmon: return String(localized: "Salmon")
            case .avocado: return String(localized: "Avocado")
            case .edamame: return String(localized: "Edamame")
            case .cucumber: return String(localized: "Cucumber")
            case .onion: return String(localized: "Pickled onion")
            case .sesame: return String(localized: "Sesame")
            case .scallion: return String(localized: "Scallion")
            }
        }

        // Illustrative portions for the welcome photo, independent of logged meals.
        var estimate: (protein: Int, carbs: Int, fat: Int, calories: Int) {
            switch self {
            case .rice: return (4, 34, 0, 155)
            case .salmon: return (37, 0, 22, 350)
            case .avocado: return (2, 6, 11, 120)
            case .edamame: return (5, 4, 2, 50)
            case .cucumber: return (0, 2, 0, 8)
            case .onion: return (0, 3, 0, 12)
            case .sesame: return (1, 1, 2, 23)
            case .scallion: return (0, 1, 0, 3)
            }
        }

        // All measurements are in the original photograph, before its aspect-fill crop.
        var loop: (center: CGPoint, width: CGFloat, height: CGFloat, tilt: Double) {
            switch self {
            case .rice: return (.init(x: 0.414, y: 0.254), 0.155, 0.084, -15)
            case .salmon: return (.init(x: 0.478, y: 0.48), 0.94, 0.31, 46)
            case .avocado: return (.init(x: 0.31, y: 0.628), 0.5, 0.20, 32)
            case .edamame: return (.init(x: 0.56, y: 0.298), 0.245, 0.19, 12)
            case .cucumber: return (.init(x: 0.755, y: 0.38), 0.32, 0.23, -32)
            case .onion: return (.init(x: 0.775, y: 0.485), 0.29, 0.116, 34)
            case .sesame: return (.init(x: 0.354, y: 0.382), 0.155, 0.076, 27)
            case .scallion: return (.init(x: 0.5, y: 0.48), 0.267, 0.067, 52)
            }
        }

        func anchor(shortPhoto: Bool) -> CGPoint {
            switch self {
            case .rice: return shortPhoto ? .init(x: 0.45, y: 0.264) : .init(x: 0.423, y: 0.252)
            case .salmon: return .init(x: 0.55, y: 0.516)
            case .avocado: return .init(x: 0.32, y: shortPhoto ? 0.636 : 0.655)
            case .cucumber: return .init(x: 0.784, y: 0.328)
            case .scallion: return .init(x: 0.512, y: 0.49)
            default: return loop.center
            }
        }

        var delay: Double {
            switch self {
            case .rice: return 0.03
            case .salmon: return 0.25
            default: return 0.48
            }
        }
    }

    let animateEntrance: Bool

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let width = max(size.width, size.height * 2 / 3)
            let height = width * 1.5
            let origin = CGPoint(x: (size.width - width) / 2, y: (size.height - height) / 2)
            ZStack(alignment: .topLeading) {
                Image("WelcomeBowl").resizable()
                    .frame(width: width, height: height)
                    .offset(x: origin.x, y: origin.y)
                    .accessibilityHidden(true)
                if scheme == .dark {
                    LinearGradient(colors: [.black.opacity(0.66), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 110)
                }
                if let circled, !reduceMotion {
                    let loop = circled.loop
                    let tight = size.height < 550 && (circled == .edamame || circled == .rice)
                    let scale: CGFloat = tight ? 0.69 : 1
                    IngredientTrace(diameter: CGSize(width: width * loop.width * scale, height: height * loop.height * scale),
                                    tilt: loop.tilt, lifting: nextCue != nil)
                        .position(x: origin.x + width * loop.center.x, y: origin.y + height * loop.center.y + (tight ? 9 : 0))
                        .id(circled)
                        .transition(.identity)
                }
                ForEach(foods, id: \.self) { food in
                    let anchor = food.anchor(shortPhoto: size.height < 500)
                    let point = CGPoint(x: origin.x + width * anchor.x, y: origin.y + height * anchor.y)
                    IngredientEntrance(immediate: reduceMotion || voiceOver || (!animateEntrance && circled == nil)) { drawn in
                        annotation(food, point: point, size: size, revealed: drawn && retiring != food,
                                   delay: circled == food ? 0.34 : food.delay)
                    }
                    .allowsHitTesting(retiring != food)
                    .transition(.identity)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipped()
            .environment(\.layoutDirection, .leftToRight)
        }
        .task(id: playing) { await play() }
        .task(id: nextCue) { await finishRotation() }
        .simultaneousGesture(DragGesture(minimumDistance: 32).onEnded { drag in
            guard abs(drag.translation.width) > abs(drag.translation.height) else { return }
            rotate(by: drag.translation.width < 0 ? 1 : -1)
        })
        .accessibilityScrollAction { edge in
            rotate(by: edge == .leading || edge == .top ? -1 : 1)
        }
    }

    private func annotation(_ food: Food, point: CGPoint, size: CGSize, revealed: Bool, delay: Double) -> some View {
        let compact = size.height < 550
        let width = min(184, size.width * 0.43)
        let inset = width / 2 + 14
        let top: CGFloat = compact ? (size.height < 500 ? 54 : 84) : 100
        let bottom = size.height - (compact ? 85 : 102)
        let center: CGPoint = switch food {
        case .rice, .edamame, .sesame: CGPoint(x: inset, y: top)
        case .cucumber: CGPoint(x: size.width - inset, y: top)
        case .salmon: CGPoint(x: size.width - inset, y: point.y - size.height * 0.17)
        case .onion: CGPoint(x: size.width - inset, y: bottom)
        case .avocado, .scallion: CGPoint(x: inset, y: bottom)
        }
        let values = food.estimate
        let visible = revealed || reduceMotion
        let lightInk = food == .salmon
        let ink = lightInk ? Color.white : Color(red: 0.12, green: 0.075, blue: 0.045)
        return ZStack(alignment: .topLeading) {
            Ellipse()
                .fill(lightInk ? Color(red: 0.12, green: 0.10, blue: 0.04).opacity(0.38) : Color(red: 1, green: 0.947, blue: 0.876).opacity(0.83))
                .frame(width: width + (lightInk ? 48 : 82), height: lightInk ? 94 : 126)
                .blur(radius: lightInk ? 22 : 30)
                .position(center)
                .opacity(visible ? 1 : 0)
                .animation(revealed ? .easeOut(duration: 0.22).delay(delay) : .easeIn(duration: 0.36).delay(0.19), value: revealed)
                .allowsHitTesting(false)

            Button { select(food) } label: {
                Color.clear.frame(width: 44, height: 44).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .position(point)
            .accessibilityHidden(true)

            Button { select(food) } label: {
                note(food, compact: compact, revealed: revealed, delay: delay)
                    .foregroundStyle(ink)
                    .shadow(color: lightInk ? .black.opacity(0.50) : .white.opacity(0.68), radius: lightInk ? 1 : 2, y: 1)
                    .frame(width: width, height: compact ? 64 : 80)
                    .contentShape(Rectangle())
                    .environment(\.layoutDirection, layoutDirection)
            }
            .buttonStyle(ResponsivePress())
            .accessibilityLabel("\(food.name), \(values.calories) calories")
            .accessibilityValue(spokenMacros(food))
            .accessibilityAddTraits(selection == food ? .isSelected : [])
            .position(center)
        }
        .overlayPreferenceValue(NameBounds.self) { anchor in
            if let anchor {
                GeometryReader { proxy in
                    arrow(food, name: proxy[anchor], to: point, edge: center.x + (lightInk ? -width : width) / 2)
                        .trim(from: 0, to: visible ? 1 : 0)
                        .stroke(ink, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                        .shadow(color: lightInk ? .black.opacity(0.48) : .white.opacity(0.74), radius: 2, y: 1)
                        .animation(revealed ? .timingCurve(0.4, 0, 0.2, 1, duration: 0.35).delay(delay + 0.39)
                                   : .easeInOut(duration: 0.31), value: revealed)
                }
                .allowsHitTesting(false)
            }
        }
    }

    private struct NameBounds: PreferenceKey {
        static var defaultValue: Anchor<CGRect>? { nil }
        static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
            value = nextValue() ?? value
        }
    }

    // Start at the lettering and bow around the outside of the numbers, even in translation.
    private func arrow(_ food: Food, name: CGRect, to tip: CGPoint, edge: CGFloat) -> Path {
        let start, first, last: CGPoint
        switch food {
        case .rice, .edamame, .sesame:
            start = CGPoint(x: name.maxX + 6, y: name.midY - 2)
            first = CGPoint(x: edge + (food == .edamame ? 13 : 26), y: start.y - 12)
            last = CGPoint(x: edge + (food == .edamame ? 7 : 30), y: tip.y - min(23, (tip.y - start.y) * 0.21))
        case .salmon:
            start = CGPoint(x: name.minX - 6, y: name.midY - 2)
            first = CGPoint(x: edge - 27, y: start.y - 13)
            last = CGPoint(x: edge - 52, y: tip.y - 44)
        case .cucumber:
            start = CGPoint(x: name.maxX + 4, y: name.midY - 2)
            first = CGPoint(x: edge + 26, y: start.y + 2)
            last = CGPoint(x: edge + 21, y: tip.y - 21)
        case .onion:
            start = CGPoint(x: name.midX + name.width * 0.23, y: name.minY - 4)
            first = CGPoint(x: start.x + 23, y: start.y - 24)
            last = CGPoint(x: tip.x + 47, y: tip.y + 51)
        case .avocado, .scallion:
            start = CGPoint(x: name.midX + name.width * 0.26, y: name.minY - 3)
            first = CGPoint(x: start.x - 6, y: start.y - 13)
            let bend = min(27, max(0, start.y - tip.y) * 0.42)
            last = CGPoint(x: tip.x - bend, y: tip.y + bend)
        }
        let angle = atan2(last.y - tip.y, last.x - tip.x)
        func wing(_ offset: CGFloat, _ distance: CGFloat) -> CGPoint {
            CGPoint(x: tip.x + cos(angle + offset) * distance, y: tip.y + sin(angle + offset) * distance)
        }
        return Path { p in
            p.move(to: start)
            p.addCurve(to: tip, control1: first, control2: last)
            p.move(to: wing(-0.54, 11))
            p.addQuadCurve(to: tip, control: wing(-0.68, 5))
            p.addQuadCurve(to: wing(0.54, 13), control: wing(0.39, 6))
        }
    }

    private func select(_ food: Food) {
        Haptics.tick()
        withAnimation(AppMotion(reduceMotion).control) {
            selection = selection == food ? nil : food
        }
    }

    private func spokenMacros(_ food: Food) -> Text {
        func amount(_ name: String, _ grams: Int) -> String {
            String(localized: "\(name), \(grams) grams")
        }
        let values = food.estimate
        return Text(verbatim: [
            amount(String(localized: "Protein"), values.protein),
            amount(String(localized: "Carbs"), values.carbs),
            amount(String(localized: "Fat"), values.fat)
        ].joined(separator: ", "))
    }

    private func note(_ food: Food, compact: Bool, revealed: Bool, delay: Double) -> some View {
        let values = food.estimate
        return VStack(spacing: 2) {
            HandwrittenIngredientName(name: food.name, size: compact ? 23 : 29, revealed: revealed, delay: delay)
                .rotationEffect(.degrees(food == .salmon ? 3 : -4))
                .anchorPreference(key: NameBounds.self, value: .bounds) { $0 }
            ZStack {
                if selection == food {
                    Text("\(values.calories) calories")
                        .roundedFont(compact ? 16 : 19, weight: .bold)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.84).combined(with: .offset(y: -6)).combined(with: .opacity))
                } else {
                    HStack(spacing: 5) {
                        macro("Protein", values.protein, compact)
                        Spacer(minLength: 0)
                        macro("Carbs", values.carbs, compact)
                        Spacer(minLength: 0)
                        macro("Fat", values.fat, compact)
                    }
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .offset(y: 7)).combined(with: .opacity))
                }
            }
            .frame(height: compact ? 32 : 39)
            .opacity(revealed ? 1 : 0)
            .scaleEffect(revealed ? 1 : 0.83, anchor: .top)
            .offset(y: revealed ? 0 : (retiring == food ? -10 : 6))
            .animation(revealed ? .easeOut(duration: 0.28).delay(delay + 0.33)
                       : .easeIn(duration: 0.27).delay(0.07), value: revealed)
        }
        .lineLimit(1).minimumScaleFactor(0.65)
        .dynamicTypeSize(...DynamicTypeSize.large)
    }

    private func macro(_ title: LocalizedStringKey, _ grams: Int, _ compact: Bool) -> some View {
        VStack(spacing: 0) {
            Text("\(grams)g").roundedFont(compact ? 14 : 17, weight: .bold)
            Text(title).roundedFont(compact ? 11 : 12, weight: .semibold)
        }
        .frame(minWidth: compact ? 35 : 41)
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
                String(localized: "Calculating metabolic baseline")
            } else if percent < 65 {
                String(localized: "Balancing daily macros")
            } else if percent < 95 {
                String(localized: "Calibrating calorie targets")
            } else {
                String(localized: "Plan ready")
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
            Text(Double(percent) / 100, format: .percent.precision(.fractionLength(0)))
                .font(.system(size: 74, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(color)

            Text(status)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundStyle(color.opacity(0.75))
        }
    }
}

// Lower the finished fill to uncover the plan in the same order as its rows.
private struct PlanReveal: AnimatableModifier {
    var remaining: Double
    var animatableData: Double {
        get { remaining }
        set { remaining = newValue }
    }

    func body(content: Content) -> some View {
        content.mask {
            LiquidWaveShape(progress: remaining * 1.04 - 0.02, phase: 4 * remaining, amplitude: 14)
                .ignoresSafeArea()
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
