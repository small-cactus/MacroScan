import SwiftUI

/// Context-aware, non-assuming hidden-ingredient multiple-choice sheet presented only when
/// MacroScan's high-error detector flags a meal with likely hidden calorie drivers
/// (oils, sauces, mayo, creamy bases, or deep bowl layers).
///
/// Matches MacroScan's native `.macroPanel` Liquid Glass bottom sheets:
///   - Single clean header (question + meal subtitle + circular close button, no divider or extra chrome)
///   - Vertical multiple-choice stack with clearly colored `Yes` choices first and `No` at the bottom
///   - Optional inline custom numeric entry (`tbsp / tsp / g / oz`)
///   - Auto-dismisses gracefully after 15 s of inactivity into a calm disclaimer note on the meal card.
struct ConfidenceCheckSheet: View {
    let mealName: String
    let check: MealConfidenceCheck
    let onApplyHint: (String) -> Void
    let onDismissWithDisclaimer: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var motion: AppMotion { AppMotion(reduceMotion) }

    private enum Step: Equatable {
        case origin
        case choices
        case customAmount
    }

    @State private var step: Step
    @State private var customNumber: String = ""
    @State private var selectedUnit: String
    @State private var userInteracted = false
    @FocusState private var numberFocused: Bool

    private let unitOptions = ["tbsp", "tsp", "g", "oz"]

    init(
        mealName: String,
        check: MealConfidenceCheck,
        onApplyHint: @escaping (String) -> Void,
        onDismissWithDisclaimer: @escaping () -> Void
    ) {
        self.mealName = mealName
        self.check = check
        self.onApplyHint = onApplyHint
        self.onDismissWithDisclaimer = onDismissWithDisclaimer
        _step = State(initialValue: check.isLikelyRestaurant ? .origin : .choices)
        _selectedUnit = State(initialValue: ["tbsp", "tsp", "g", "oz"].contains(check.unit) ? check.unit : "tbsp")
    }

    private var currentTitle: String {
        switch step {
        case .origin:
            return String(localized: "Did you make this dish?")
        case .choices:
            return check.question
        case .customAmount:
            return String(localized: "How much \(check.ingredient)?")
        }
    }

    private var currentSubtitle: String {
        switch step {
        case .origin:
            return String(localized: "\(mealName) · Helps dial in hidden oils or sauces")
        case .choices:
            return mealName
        case .customAmount:
            return String(localized: "\(mealName) · Enter an estimate")
        }
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                // Native MacroScan bottom-sheet header (matches MealQuestionSheet)
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(currentTitle)
                            .font(.system(.title3, design: .rounded, weight: .bold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        Text(currentSubtitle)
                            .font(.subheadline)
                            .foregroundStyle(MacroPalette.caption)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    Button {
                        markInteracted()
                        finishWithDisclaimer()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.bold())
                            .foregroundStyle(.primary)
                            .frame(width: 34, height: 34)
                            .background(.primary.opacity(0.07), in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ResponsivePress())
                    .accessibilityLabel("Dismiss")
                }

                switch step {
                case .origin:
                    originChoices
                        .transition(motion.page(forward: true))
                case .choices:
                    multipleChoiceList
                        .transition(motion.page(forward: true))
                case .customAmount:
                    customAmountEntry
                        .transition(motion.page(forward: true))
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)
            .padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .fontDesign(.rounded)
        .animation(motion.control, value: step)
        .task {
            // Auto-timeout after 15 seconds if ignored so it never blocks logging.
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, !userInteracted else { return }
            finishWithDisclaimer()
        }
    }

    // MARK: - Step 0: Homemade vs. Restaurant (Vertical Multiple Choice, No at Bottom)

    private var originChoices: some View {
        VStack(spacing: 10) {
            yesChoiceRow(
                title: String(localized: "Yes, I made it"),
                detail: String(localized: "Pick an amount to tighten accuracy"),
                icon: "checkmark"
            ) {
                markInteracted()
                Haptics.tick()
                step = .choices
            }

            noChoiceRow(
                title: String(localized: "No, restaurant or takeout"),
                detail: String(localized: "Keep this estimate as-is")
            ) {
                markInteracted()
                finishWithDisclaimer()
            }
        }
    }

    // MARK: - Step 1: Multiple-Choice Question (Colored Yes Options + No at Bottom)

    private var multipleChoiceList: some View {
        VStack(spacing: 9) {
            ForEach(check.quickAmounts, id: \.self) { amount in
                yesChoiceRow(
                    title: String(localized: "Yes · \(amount)"),
                    detail: nil,
                    icon: "checkmark"
                ) {
                    markInteracted()
                    applyAmount(amount)
                }
            }

            yesChoiceRow(
                title: String(localized: "Yes · Custom amount"),
                detail: nil,
                icon: "slider.horizontal.3"
            ) {
                markInteracted()
                Haptics.tick()
                step = .customAmount
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    numberFocused = true
                }
            }

            // "No" placed cleanly at the bottom of the multiple-choice stack
            noChoiceRow(
                title: String(localized: "No"),
                detail: String(localized: "None in this dish")
            ) {
                markInteracted()
                Haptics.play(.settle)
                dismiss()
                onApplyHint(check.noHint)
            }

            Button {
                markInteracted()
                finishWithDisclaimer()
            } label: {
                Text(String(localized: "Not sure · Keep estimate"))
                    .roundedFont(14, weight: .semibold)
                    .foregroundStyle(MacroPalette.caption)
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(ResponsivePress())
            .padding(.top, 2)
        }
    }

    // MARK: - Step 2: Custom Numeric Amount Entry

    private var customAmountEntry: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                TextField(String(localized: "Amount"), text: $customNumber)
                    .focused($numberFocused)
                    .keyboardType(.decimalPad)
                    .roundedFont(16, weight: .semibold)
                    .monospacedDigit()
                    .padding(.horizontal, 16)
                    .frame(height: 52)
                    .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .onChange(of: customNumber) { _ in markInteracted() }

                Menu {
                    ForEach(unitOptions, id: \.self) { unit in
                        Button(unit) {
                            markInteracted()
                            selectedUnit = unit
                            Haptics.tick()
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(selectedUnit)
                            .roundedFont(15, weight: .bold)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.bold())
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 16)
                    .frame(height: 52)
                    .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }

            let canApply = formattedCustomAmount != nil
            Button {
                markInteracted()
                if let parsed = formattedCustomAmount {
                    applyAmount(parsed)
                }
            } label: {
                Text(String(localized: "Apply"))
                    .roundedFont(16, weight: .bold)
                    .foregroundStyle(canApply ? Color.white : MacroPalette.caption)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(canApply ? MacroPalette.protein : Color.primary.opacity(0.08), in: Capsule())
            }
            .buttonStyle(ResponsivePress())
            .disabled(!canApply)

            Button {
                markInteracted()
                Haptics.tick()
                numberFocused = false
                step = .choices
            } label: {
                Text(String(localized: "Back to choices"))
                    .roundedFont(14, weight: .semibold)
                    .foregroundStyle(MacroPalette.caption)
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(ResponsivePress())
        }
    }

    // MARK: - Multiple-Choice Option Rows

    private func yesChoiceRow(
        title: String,
        detail: String?,
        icon: String,
        action: @escaping () -> Void
    ) -> some View {
        let tintFill = MacroPalette.protein.opacity(colorScheme == .dark ? 0.22 : 0.13)
        let tintStroke = MacroPalette.protein.opacity(colorScheme == .dark ? 0.45 : 0.34)
        return Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(MacroPalette.protein, in: Circle())

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .roundedFont(16, weight: .bold)
                        .foregroundStyle(.primary)
                    if let detail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(MacroPalette.caption)
                    }
                }

                Spacer(minLength: 8)

                Image(systemName: "chevron.right")
                    .font(.caption.bold())
                    .foregroundStyle(MacroPalette.protein)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(minHeight: 52)
            .background(tintFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(tintStroke, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(ResponsivePress())
    }

    private func noChoiceRow(
        title: String,
        detail: String?,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(Color.primary.opacity(0.09), in: Circle())

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .roundedFont(16, weight: .semibold)
                        .foregroundStyle(.primary)
                    if let detail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(MacroPalette.caption)
                    }
                }

                Spacer(minLength: 8)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(minHeight: 52)
            .background(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.055), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(ResponsivePress())
    }

    // MARK: - Helpers

    private var formattedCustomAmount: String? {
        let cleaned = customNumber
            .replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(cleaned), value > 0, value <= 2000 else { return nil }
        let formatted = value.rounded() == value ? String(Int(value)) : String(format: "%.1f", value)
        return "\(formatted) \(selectedUnit)"
    }

    private func applyAmount(_ amount: String) {
        Haptics.play(.settle)
        let hint = check.yesHintTemplate.replacingOccurrences(of: "{amount}", with: amount)
        dismiss()
        onApplyHint(hint)
    }

    private func finishWithDisclaimer() {
        Haptics.selection()
        dismiss()
        onDismissWithDisclaimer()
    }

    private func markInteracted() {
        userInteracted = true
    }
}
