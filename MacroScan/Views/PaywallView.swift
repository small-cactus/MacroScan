import StoreKit
import SwiftUI

struct PaywallView: View {
    @EnvironmentObject private var subscription: SubscriptionManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

    let hasFirstDayAccess: Bool
    @State private var selectedOptionID: String?

    private static let termsURL = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    private static let privacyURL = URL(string: "https://macroscan-service.antmannacho.workers.dev/privacy")!

    private var selectedOption: PlanOption? {
        if let id = selectedOptionID,
           let match = subscription.options.first(where: { $0.id == id }) {
            return match
        }
        return subscription.options.first(where: \.isTrialEligible) ?? subscription.options.first
    }

    private var primaryInk: Color {
        colorScheme == .dark
            ? Color.white
            : Color(red: 0.07, green: 0.07, blue: 0.06)
    }

    private var secondaryInk: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.68)
            : Color(red: 0.20, green: 0.19, blue: 0.15)
    }

    private var isAlertPresented: Binding<Bool> {
        Binding(
            get: { subscription.alertMessage != nil },
            set: { if !$0 { subscription.alertMessage = nil } }
        )
    }

    var body: some View {
        GeometryReader { geo in
            let isCompactHeight = geo.size.height < 730

            ZStack {
                sunlitBackdrop

                VStack(spacing: 0) {
                    topHeader
                        .padding(.top, isCompactHeight ? 4 : 8)

                    ViewThatFits(in: .vertical) {
                        offerContent(isCompactHeight: isCompactHeight)
                        ScrollView {
                            offerContent(isCompactHeight: true)
                        }
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .fontDesign(.rounded)
        .preferredColorScheme(.light) // Paywall is ALWAYS luminous sunlit Light Mode
        .animation(AppMotion(reduceMotion).fade, value: subscription.isRestoring)
        .animation(AppMotion(reduceMotion).fade, value: subscription.isPurchasing)
        .animation(AppMotion(reduceMotion).control, value: selectedOptionID)
        .interactiveDismissDisabled(subscription.isPurchasing)
        .onAppear {
            syncDefaultSelection()
            if subscription.options.isEmpty && !subscription.isLoadingOffers {
                Task { await subscription.loadOffers() }
            }
        }
        .onChange(of: subscription.options.map(\.id)) { _ in
            syncDefaultSelection()
        }
        .alert("MacroScan", isPresented: isAlertPresented) {
            Button("OK", role: .cancel) {
                subscription.alertMessage = nil
            }
        } message: {
            Text(subscription.alertMessage ?? "")
        }
    }

    // Keep the close button in reach even when translated disclosures need more space.
    private func offerContent(isCompactHeight: Bool) -> some View {
        VStack(spacing: 0) {
            unlimitedCapsule
                .padding(.top, isCompactHeight ? 12 : 16)

            Spacer(minLength: isCompactHeight ? 8 : 42)
                .frame(maxWidth: .infinity)
                .overlay {
                    GeometryReader { stage in
                        if stage.size.height >= 80 {
                            FloatingFoodStage(
                                size: stage.size,
                                reduceMotion: reduceMotion,
                                colorScheme: colorScheme
                            )
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                    }
                }

            headlineView
                .padding(.bottom, isCompactHeight ? 12 : 16)

            planSelectorCard
                .padding(.horizontal, 18)

            if selectedOption != nil {
                ctaButton
                    .padding(.horizontal, 18)
                    .padding(.top, isCompactHeight ? 12 : 16)
            }

            footerView
                .padding(.horizontal, 22)
                .padding(.top, isCompactHeight ? 10 : 12)
                .padding(.bottom, isCompactHeight ? 4 : 8)
        }
    }

    // MARK: - 1. Sunlit Radiant Yellow Uplight Backdrop (Matches Mockup)

    private var sunlitBackdrop: some View {
        ZStack {
            if colorScheme == .dark {
                LinearGradient(
                    stops: [
                        .init(color: Color(red: 0.02, green: 0.02, blue: 0.025), location: 0.00),
                        .init(color: Color(red: 0.03, green: 0.03, blue: 0.035), location: 0.45),
                        .init(color: Color(red: 0.13, green: 0.10, blue: 0.025), location: 0.78),
                        .init(color: Color(red: 0.22, green: 0.17, blue: 0.035), location: 1.00)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                RadialGradient(
                    stops: [
                        .init(color: Color(red: 0.98, green: 0.82, blue: 0.24).opacity(0.42), location: 0.00),
                        .init(color: Color(red: 0.85, green: 0.66, blue: 0.14).opacity(0.16), location: 0.50),
                        .init(color: Color.clear, location: 1.00)
                    ],
                    center: UnitPoint(x: 0.5, y: 1.05),
                    startRadius: 12,
                    endRadius: 400
                )
            } else {
                LinearGradient(
                    stops: [
                        .init(color: Color(red: 0.945, green: 0.945, blue: 0.945), location: 0.00),
                        .init(color: Color(red: 0.945, green: 0.945, blue: 0.945), location: 0.36),
                        .init(color: Color(red: 0.958, green: 0.948, blue: 0.780), location: 0.60),
                        .init(color: Color(red: 0.935, green: 0.916, blue: 0.440), location: 0.84),
                        .init(color: Color(red: 0.912, green: 0.888, blue: 0.330), location: 1.00)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                RadialGradient(
                    stops: [
                        .init(color: Color(red: 0.985, green: 0.960, blue: 0.440).opacity(0.95), location: 0.00),
                        .init(color: Color(red: 0.975, green: 0.950, blue: 0.480).opacity(0.58), location: 0.42),
                        .init(color: Color(red: 0.965, green: 0.945, blue: 0.620).opacity(0.20), location: 0.72),
                        .init(color: Color.clear, location: 1.00)
                    ],
                    center: UnitPoint(x: 0.5, y: 1.04),
                    startRadius: 10,
                    endRadius: 470
                )
            }
        }
        .ignoresSafeArea()
    }

    // MARK: - 2. Top Header (Mockup Scale: Larger Logo + Wordmark + Clean X Circle)

    private var topHeader: some View {
        ZStack {
            HStack(spacing: 10) {
                Image("PaywallInfinity")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(primaryInk)
                    .frame(width: 38, height: 38)

                Text(verbatim: "macroscan")
                    .font(.system(size: 32, weight: .heavy, design: .rounded))
                    .tracking(-0.8)
                    .foregroundStyle(primaryInk)
            }

            HStack {
                closeButton
                Spacer()
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 48)
    }

    private func close() {
        Haptics.selection()
        subscription.dismissPaywall()
        dismiss()
    }

    private var closeButton: some View {
        Button(action: close) {
            Image(systemName: "xmark")
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundStyle(primaryInk)
                .frame(width: 44, height: 44)
                .background(
                    Circle()
                        .fill(
                            colorScheme == .dark
                                ? Color.white.opacity(0.10)
                                : Color.white.opacity(0.76)
                        )
                )
                .macroGlass(
                    in: Circle(),
                    interactive: true,
                    tint: colorScheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.25),
                    fallbackOpacity: 0.30
                )
        }
        .buttonStyle(.plain)
        .disabled(subscription.isPurchasing || subscription.isRestoring)
        .accessibilityLabel("Close paywall")
    }

    // MARK: - 3. Wide Frosted Liquid Glass `Unlimited +` Capsule (Exact Mockup Proportions)

    private var unlimitedCapsule: some View {
        return HStack(spacing: 2) {
            Text("Unlimited")
                .font(.system(size: 31, weight: .heavy, design: .rounded))
                .tracking(-0.6)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text("+")
                .font(.system(size: 31, weight: .heavy, design: .rounded))
        }
        .frame(width: 282, height: 58)
        .modifier(UnlimitedPillStyle())
    }

    private var headlineView: some View {
        let title = switch subscription.paywallPlacement {
        case "onboarding" where hasFirstDayAccess:
            String(localized: "Your first day is free. Keep unlimited scans after today.")
        case "last-scan", "no-scans-fortune":
            String(localized: "You’ve used today’s scans. Go Unlimited or return tomorrow.")
        case "feature-showcase":
            String(localized: "Circle just your portion with Unlimited.")
        case "mode-limit":
            String(localized: "Keep using this mode with Unlimited or switch to Fast.")
        default:
            String(localized: "Unlock all features and unlimited meal scans")
        }
        return Text(title)
            .font(.system(size: 21, weight: .bold, design: .rounded))
            .tracking(-0.4)
            .lineSpacing(1.5)
            .multilineTextAlignment(.center)
            .foregroundStyle(primaryInk)
            .padding(.horizontal, 20)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - 6. Translucent Frosted Liquid Glass Plan Card (Zero Drop Shadow, Tall Mockup Scale)

    private var planSelectorCard: some View {
        let cardShape = RoundedRectangle(cornerRadius: 30, style: .continuous)

        return planCardContent
            .background {
                ZStack {
                    cardShape
                        .fill(.ultraThinMaterial)

                    cardShape
                        .fill(
                            colorScheme == .dark
                                ? Color.black.opacity(0.20)
                                : Color.white.opacity(0.18)
                        )
                }
            }
            .overlay(
                cardShape
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(colorScheme == .dark ? 0.22 : 0.72),
                                Color.white.opacity(colorScheme == .dark ? 0.04 : 0.14)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1.0
                    )
            )
            .macroGlass(
                in: cardShape,
                tint: colorScheme == .dark ? Color.white.opacity(0.06) : Color.white.opacity(0.18),
                fallbackOpacity: 0.20
            )
    }

    @ViewBuilder
    private var planCardContent: some View {
        if !subscription.options.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(subscription.options.enumerated()), id: \.element.id) { index, option in
                    if index > 0 {
                        Rectangle()
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.16))
                            .frame(height: 1.5)
                            .padding(.horizontal, 20)
                    }

                    planRow(for: option)
                }
            }
            .padding(.vertical, 6)
        } else if subscription.isLoadingOffers {
            HStack(spacing: 10) {
                ProgressView()
                    .tint(primaryInk)
                Text("Loading plans…")
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(secondaryInk)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 158)
        } else {
            VStack(spacing: 10) {
                Text("Unable to load App Store plans")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(secondaryInk)

                Button {
                    Haptics.selection()
                    Task { await subscription.loadOffers() }
                } label: {
                    Text("Try Again")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(Color(red: 0.14, green: 0.14, blue: 0.12)))
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 158)
        }
    }

    private func planRow(for option: PlanOption) -> some View {
        let isSelected = selectedOption?.id == option.id

        return Button {
            Haptics.selection()
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) {
                selectedOptionID = option.id
            }
        } label: {
            HStack(spacing: 14) {
                // Larger 28pt outline circle with bold checkmark (matches mockup scale)
                ZStack {
                    Circle()
                        .stroke(
                            isSelected ? primaryInk : primaryInk.opacity(0.35),
                            lineWidth: 2.2
                        )
                        .frame(width: 28, height: 28)

                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 13.5, weight: .heavy, design: .rounded))
                            .foregroundStyle(primaryInk)
                            .transition(AppMotion(reduceMotion).blurFade)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(option.isYearly ? String(localized: "Yearly") : String(localized: "Monthly"))
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .foregroundStyle(primaryInk)
                    Text(option.periodPriceText)
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(primaryInk)
                        .minimumScaleFactor(0.85)
                        .layoutPriority(1)
                }

                Spacer(minLength: 6)

                if let trialText = option.trialPillText {
                    planBadgePill(
                        text: trialText,
                        isGlossyDark: isSelected,
                        glowOpacity: isSelected ? 0.55 : 0.25
                    )
                } else if option.isYearly, let savings = option.savingsPercent {
                    planBadgePill(
                        text: String(localized: "Save \((Double(savings) / 100).formatted(.percent))"),
                        isGlossyDark: isSelected,
                        glowOpacity: isSelected ? 0.55 : 0.30
                    )
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 18)
            .opacity(isSelected ? 1 : 0.90)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }

    private func planBadgePill(text: String, isGlossyDark: Bool, glowOpacity: Double) -> some View {
        let fillGradient: LinearGradient = isGlossyDark
            ? LinearGradient(
                colors: [
                    Color(red: 0.34, green: 0.33, blue: 0.24),
                    Color(red: 0.08, green: 0.08, blue: 0.06)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            : LinearGradient(
                colors: [
                    Color(white: 0.31),
                    Color(white: 0.24)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

        return Text(text)
            .font(.system(size: 15, weight: .bold, design: .rounded))
            .foregroundStyle(Color.white)
            .lineLimit(2)
            .minimumScaleFactor(0.75)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
            .padding(.vertical, 9.5)
            .background(
                Capsule()
                    .fill(fillGradient)
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color(red: 1.0, green: 0.96, blue: 0.65).opacity(isGlossyDark ? 0.42 : 0.25),
                                Color.white.opacity(0.08)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.9
                    )
            )
            .shadow(
                color: Color(red: 0.96, green: 0.90, blue: 0.28).opacity(colorScheme == .dark ? glowOpacity * 0.45 : glowOpacity),
                radius: 10,
                x: 0,
                y: 4
            )
    }

    // MARK: - Purchase

    private var ctaButton: some View {
        let isDisabled = selectedOption == nil || subscription.isPurchasing || subscription.isRestoring

        return Button {
            guard let option = selectedOption else { return }
            Haptics.impact(.medium)
            Task { await subscription.purchase(option) }
        } label: {
            Group {
                if subscription.isPurchasing {
                    ProgressView()
                        .tint(.white)
                } else {
                    Text(ctaTitle)
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .tracking(-0.3)
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.8)
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: 60)
            .background(Capsule().fill(Color(white: 0.07)))
            .opacity(isDisabled && !subscription.isPurchasing ? 0.65 : 1.0)
        }
        .buttonStyle(ResponsivePress())
        .disabled(isDisabled)
    }

    private var ctaTitle: String {
        guard let selected = selectedOption else { return String(localized: "Continue") }
        if selected.isTrialEligible {
            return String(localized: "Start free trial")
        }
        return String(localized: "Continue · \(selected.displayPrice)")
    }

    // MARK: - 8. Footer

    private var footerView: some View {
        VStack(spacing: 4) {
            if subscription.paywallPlacement == "onboarding" {
                Button(action: close) {
                    Text("Continue free")
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(primaryInk)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .disabled(subscription.isPurchasing || subscription.isRestoring)
            } else {
                Text(selectedOption == nil ? String(localized: "You can close this screen and keep using your journal.")
                    : selectedOption?.isTrialEligible == true ? String(localized: "No payment due now")
                    : String(localized: "Cancel anytime in App Store Settings"))
                    .multilineTextAlignment(.center)
                    .font(.system(size: 16, weight: .medium, design: .rounded))
                    .foregroundStyle(primaryInk.opacity(0.86))
            }

            Text(billingDisclosureText)
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(secondaryInk)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)

            HStack(spacing: 8) {
                Button {
                    Haptics.selection()
                    Task { await subscription.restore() }
                } label: {
                    Text(subscription.isRestoring ? String(localized: "Restoring…") : String(localized: "Restore"))
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .frame(minWidth: 54, minHeight: 44)
                }
                .buttonStyle(.plain)
                .disabled(subscription.isRestoring || subscription.isPurchasing)

                Text("·")
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))

                Button {
                    openURL(Self.termsURL)
                } label: {
                    Text("Terms")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .frame(minWidth: 54, minHeight: 44)
                }
                .buttonStyle(.plain)

                Text("·")
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))

                Button {
                    openURL(Self.privacyURL)
                } label: {
                    Text("Privacy")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .frame(minWidth: 54, minHeight: 44)
                }
                .buttonStyle(.plain)
            }
            .foregroundStyle(primaryInk.opacity(0.86))
        }
    }

    private var billingDisclosureText: String {
        guard let selected = selectedOption else {
            return ""
        }
        if let duration = selected.trialDuration {
            return String(localized: "Free for \(duration), then auto-renews at \(selected.periodPriceText). Cancel anytime.")
        }
        return String(localized: "\(selected.periodPriceText), auto-renewing. Cancel anytime.")
    }

    private func syncDefaultSelection() {
        guard !subscription.options.isEmpty else { return }
        if let current = selectedOptionID,
           subscription.options.contains(where: { $0.id == current }) {
            return
        }
        selectedOptionID = (subscription.options.first(where: \.isTrialEligible) ?? subscription.options.first)?.id
    }
}

// MARK: - Food artwork

private struct FloatingFoodStage: View {
    let size: CGSize
    let reduceMotion: Bool
    let colorScheme: ColorScheme

    @State private var broccoliFloat = false
    @State private var salmonFloat = false

    private func uplightColor(boost: Double = 1.0) -> Color {
        let base = colorScheme == .dark ? 0.24 : 0.56
        return Color(red: 0.96, green: 0.90, blue: 0.25)
            .opacity(min(0.80, base * boost))
    }

    var body: some View {
        let w = size.width
        let h = size.height

        ZStack {
            Image("PaywallBroccoli")
                .resizable()
                .scaledToFit()
                .frame(width: min(w * 0.32, h * 0.60))
                .rotationEffect(.degrees(broccoliFloat ? -8 : -14))
                .offset(y: broccoliFloat ? -6 : 6)
                .shadow(color: uplightColor(boost: 0.9), radius: 16, x: 0, y: 10)
                .position(
                    x: w * 0.25,
                    y: h * 0.44
                )

            Image("PaywallSalmon")
                .resizable()
                .scaledToFit()
                .frame(width: min(w * 0.46, h * 0.78))
                .rotationEffect(.degrees(salmonFloat ? -7 : -3))
                .offset(y: salmonFloat ? 7 : -7)
                .shadow(color: uplightColor(boost: 1.15), radius: 20, x: 0, y: 12)
                .position(
                    x: w * 0.68,
                    y: h * 0.52
                )

        }
        .onAppear {
            startAnimationsIfAllowed()
        }
        .onChange(of: reduceMotion) { reduced in
            if reduced {
                broccoliFloat = false
                salmonFloat = false
            } else {
                startAnimationsIfAllowed()
            }
        }
    }

    private func startAnimationsIfAllowed() {
        guard !reduceMotion else { return }

        withAnimation(.easeInOut(duration: 3.4).repeatForever(autoreverses: true)) {
            broccoliFloat = true
        }
        withAnimation(.easeInOut(duration: 4.1).repeatForever(autoreverses: true)) {
            salmonFloat = true
        }
    }
}
