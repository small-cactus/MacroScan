import SwiftUI

/// Context-aware, non-assuming hidden-ingredient follow-up sheet presented only when
/// MacroScan's trained high-error risk detector flags a meal with likely hidden calorie drivers
/// (oils, sauces, mayo, creamy bases, or deep bowl layers).
///
/// Never assumes an ingredient is present:
///   - Optional Step 0 (restaurant clues): "Did you make this dish?"
///   - Step 1: Binary check ("Is there mayo or creamy dressing in this dish?") -> Yes / No / Not sure
///   - Step 2 (only on Yes): "Do you know roughly how much?" -> quick chips + custom numeric entry or Not sure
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
        case presence
        case amount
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
        _step = State(initialValue: check.isLikelyRestaurant ? .origin : .presence)
        _selectedUnit = State(initialValue: ["tbsp", "tsp", "g", "oz"].contains(check.unit) ? check.unit : "tbsp")
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(MacroPalette.carbs)
                    .frame(width: 32, height: 32)
                    .background(MacroPalette.carbs.opacity(0.14), in: Circle())

                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Quick accuracy check"))
                        .roundedFont(16, weight: .bold)
                        .foregroundStyle(.primary)
                    Text(mealName)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(MacroPalette.caption)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Button {
                    markInteracted()
                    finishWithDisclaimer()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .background(Color.primary.opacity(0.07), in: Circle())
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(ResponsivePress())
                .accessibilityLabel("Dismiss")
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)

            Divider()
                .opacity(0.45)
                .padding(.top, 10)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    switch step {
                    case .origin:
                        originStepView
                            .transition(motion.page(forward: true))
                    case .presence:
                        presenceStepView
                            .transition(motion.page(forward: true))
                    case .amount:
                        amountStepView
                            .transition(motion.page(forward: true))
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 22)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .fontDesign(.rounded)
        .background(MacroPalette.canvas(for: colorScheme).ignoresSafeArea())
        .animation(motion.control, value: step)
        .task {
            // Auto-timeout after 15 seconds if the user ignores the sheet so it never blocks logging.
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, !userInteracted else { return }
            finishWithDisclaimer()
        }
    }

    // MARK: - Step 0: Homemade vs. Restaurant context clue

    private var originStepView: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "Did you make this dish?"))
                    .roundedFont(21, weight: .bold)
                    .foregroundStyle(.primary)
                Text(String(localized: "Hidden cooking oils or sauces are hard to gauge from a photo alone—if you know what went in, we can dial this total right in."))
                    .font(.subheadline)
                    .foregroundStyle(MacroPalette.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 10) {
                primaryOptionButton(
                    title: String(localized: "Yes, I made it"),
                    subtitle: String(localized: "Answer 1 quick question to tighten accuracy"),
                    icon: "checkmark.circle.fill",
                    tint: MacroPalette.protein
                ) {
                    markInteracted()
                    Haptics.tick()
                    step = .presence
                }

                secondaryOptionButton(
                    title: String(localized: "No, restaurant or takeout"),
                    subtitle: String(localized: "Keep this estimate with a margin note"),
                    icon: "fork.knife"
                ) {
                    markInteracted()
                    finishWithDisclaimer()
                }
            }
        }
    }

    // MARK: - Step 1: Non-assuming binary ingredient check

    private var presenceStepView: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(check.question)
                    .roundedFont(21, weight: .bold)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(String(localized: "Photos can’t always tell what’s mixed underneath—a quick yes or no helps avoid guessing."))
                    .font(.subheadline)
                    .foregroundStyle(MacroPalette.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                choicePill(title: String(localized: "Yes"), icon: "checkmark", emphasized: true) {
                    markInteracted()
                    Haptics.tick()
                    step = .amount
                }

                choicePill(title: String(localized: "No"), icon: "xmark", emphasized: false) {
                    markInteracted()
                    Haptics.play(.settle)
                    dismiss()
                    onApplyHint(check.noHint)
                }
            }

            Button {
                markInteracted()
                finishWithDisclaimer()
            } label: {
                Text(String(localized: "Not sure · Keep estimate"))
                    .roundedFont(14, weight: .semibold)
                    .foregroundStyle(MacroPalette.caption)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(ResponsivePress())
        }
    }

    // MARK: - Step 2: Optional quantity (quick pills + custom number entry + Not sure)

    private var amountStepView: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "Do you know roughly how much?"))
                    .roundedFont(21, weight: .bold)
                    .foregroundStyle(.primary)
                Text(String(localized: "Tap an estimate or enter a number for \(check.ingredient)."))
                    .font(.subheadline)
                    .foregroundStyle(MacroPalette.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Quick 1-tap amounts
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 8) {
                ForEach(check.quickAmounts, id: \.self) { amount in
                    Button {
                        markInteracted()
                        applyAmount(amount)
                    } label: {
                        Text(amount)
                            .roundedFont(15, weight: .bold)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .macroSurface(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(ResponsivePress())
                }
            }

            // Custom numeric entry + unit picker
            HStack(spacing: 10) {
                TextField(String(localized: "Custom amount"), text: $customNumber)
                    .focused($numberFocused)
                    .keyboardType(.decimalPad)
                    .roundedFont(16, weight: .semibold)
                    .monospacedDigit()
                    .padding(.horizontal, 14)
                    .frame(height: 46)
                    .macroSurface(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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
                    HStack(spacing: 4) {
                        Text(selectedUnit)
                            .roundedFont(15, weight: .bold)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.bold())
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 14)
                    .frame(height: 46)
                    .macroSurface(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                Button {
                    markInteracted()
                    if let parsed = formattedCustomAmount {
                        applyAmount(parsed)
                    }
                } label: {
                    Text(String(localized: "Apply"))
                        .roundedFont(15, weight: .bold)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .frame(height: 46)
                        .background(MacroPalette.protein, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(ResponsivePress())
                .disabled(formattedCustomAmount == nil)
                .opacity(formattedCustomAmount == nil ? 0.35 : 1.0)
            }

            Button {
                markInteracted()
                finishWithDisclaimer()
            } label: {
                Text(String(localized: "Not sure · Show wider margin note"))
                    .roundedFont(14, weight: .semibold)
                    .foregroundStyle(MacroPalette.caption)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(ResponsivePress())
        }
    }

    // MARK: - Subcomponents & Helpers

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

    private func choicePill(title: String, icon: String, emphasized: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .bold))
                Text(title)
                    .roundedFont(16, weight: .bold)
            }
            .foregroundStyle(emphasized ? Color.white : Color.primary)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background {
                if emphasized {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(MacroPalette.protein)
                } else {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                        )
                }
            }
        }
        .buttonStyle(ResponsivePress())
    }

    private func primaryOptionButton(
        title: String,
        subtitle: String,
        icon: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Color.white.opacity(0.22), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).roundedFont(16, weight: .bold).foregroundStyle(.white)
                    Text(subtitle).font(.caption).foregroundStyle(Color.white.opacity(0.88))
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(Color.white.opacity(0.85))
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(tint)
            )
        }
        .buttonStyle(ResponsivePress())
    }

    private func secondaryOptionButton(
        title: String,
        subtitle: String,
        icon: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
                    .background(Color.primary.opacity(0.06), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).roundedFont(15, weight: .semibold).foregroundStyle(.primary)
                    Text(subtitle).font(.caption).foregroundStyle(MacroPalette.caption)
                }
                Spacer()
            }
            .padding(14)
            .macroSurface(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(ResponsivePress())
    }
}
