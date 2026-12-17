import StoreKit
import SwiftUI

struct PaywallView: View {
    @EnvironmentObject private var subscription: SubscriptionManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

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
            : Color(red: 0.16, green: 0.15, blue: 0.12).opacity(0.62)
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

                // 4 Individually Floating 3D Foods — sized and layered to match the reference scale,
                // with lower foods softly glowing right through the translucent frosted plan card.
                FloatingFoodStage(
                    size: geo.size,
                    isCompactHeight: isCompactHeight,
                    reduceMotion: reduceMotion,
                    colorScheme: colorScheme
                )
                .allowsHitTesting(false)

                VStack(spacing: 0) {
                    topHeader
                        .padding(.top, isCompactHeight ? 4 : 8)

                    unlimitedCapsule
                        .padding(.top, isCompactHeight ? 12 : 16)

                    twinLaurelsRow
                        .padding(.top, isCompactHeight ? 10 : 16)

                    Spacer(minLength: isCompactHeight ? 110 : 165)

                    headlineView
                        .padding(.bottom, isCompactHeight ? 12 : 16)

                    planSelectorCard
                        .padding(.horizontal, 18)

                    ctaButton
                        .padding(.horizontal, 18)
                        .padding(.top, isCompactHeight ? 12 : 16)

                    footerView
                        .padding(.horizontal, 22)
                        .padding(.top, isCompactHeight ? 10 : 12)
                        .padding(.bottom, isCompactHeight ? 4 : 8)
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

                Text("macroscan")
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

    private var closeButton: some View {
        Button {
            Haptics.selection()
            subscription.dismissPaywall(didPurchase: false)
            dismiss()
        } label: {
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
        .accessibilityLabel("Close paywall")
    }

    // MARK: - 3. Wide Frosted Liquid Glass `Unlimited +` Capsule (Exact Mockup Proportions)

    private var unlimitedCapsule: some View {
        return HStack(spacing: 2) {
            Text("Unlimited")
                .font(.system(size: 31, weight: .heavy, design: .rounded))
                .tracking(-0.6)
            Text("+")
                .font(.system(size: 31, weight: .heavy, design: .rounded))
        }
        .frame(width: 282, height: 58)
        .modifier(UnlimitedPillStyle())
    }

    // MARK: - 4. Twin Botanical Laurels (Larger Mockup Scale)

    private var twinLaurelsRow: some View {
        HStack(spacing: 14) {
            LaurelBadge(
                title: "5.0 Rated",
                subtitle: "on the App Store",
                colorScheme: colorScheme
            )

            LaurelBadge(
                title: "2,000+",
                subtitle: "App Store Downloads",
                colorScheme: colorScheme
            )
        }
        .padding(.horizontal, 14)
    }

    // MARK: - 5. Headline

    private var headlineView: some View {
        Text("Unlock all features and unlimited\nmeal scans")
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
                    if !option.isYearly && option.isTrialEligible {
                        Text("FREE")
                            .font(.system(size: 24, weight: .heavy, design: .rounded))
                            .tracking(-0.3)
                            .foregroundStyle(primaryInk)

                        Text(option.dailyPriceText)
                            .strikethrough(true, color: secondaryInk)
                            .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(secondaryInk)
                    } else if !option.isYearly {
                        Text("Monthly")
                            .font(.system(size: 22, weight: .bold, design: .rounded))
                            .tracking(-0.2)
                            .foregroundStyle(primaryInk)

                        Text("\(option.periodPriceText) · \(option.dailyPriceText)")
                            .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(secondaryInk)
                    } else {
                        Text("Yearly")
                            .font(.system(size: 22, weight: .bold, design: .rounded))
                            .tracking(-0.2)
                            .foregroundStyle(primaryInk)

                        Text(option.periodPriceText)
                            .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(secondaryInk)
                    }
                }

                Spacer(minLength: 8)

                if !option.isYearly, let trialText = option.trialPillText {
                    planBadgePill(
                        text: trialText,
                        isGlossyDark: isSelected,
                        glowOpacity: isSelected ? 0.55 : 0.25
                    )
                } else if option.isYearly, let savings = option.savingsPercent {
                    planBadgePill(
                        text: "SAVE \(savings)%",
                        isGlossyDark: isSelected,
                        glowOpacity: isSelected ? 0.55 : 0.30
                    )
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 18)
            .opacity(isSelected ? 1.0 : 0.66)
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
                    Color(red: 0.60, green: 0.51, blue: 0.43),
                    Color(red: 0.52, green: 0.44, blue: 0.37)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

        return Text(text)
            .font(.system(size: 15, weight: .bold, design: .rounded))
            .foregroundStyle(Color.white)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 16)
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

    // MARK: - 7. Tall Luminous Milky-Ivory Frosted Liquid Glass CTA Pill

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
                        .tint(Color(red: 0.07, green: 0.07, blue: 0.06))
                } else {
                    Text(ctaTitle)
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .tracking(-0.3)
                        .foregroundStyle(Color(red: 0.07, green: 0.07, blue: 0.06))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 64)
            .background {
                ZStack {
                    Capsule().fill(.ultraThinMaterial)
                    Capsule().fill(
                        colorScheme == .dark
                            ? Color(red: 0.99, green: 0.94, blue: 0.72).opacity(0.95)
                            : Color(red: 1.0, green: 0.99, blue: 0.87).opacity(0.76)
                    )
                }
            }
            .overlay(
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(colorScheme == .dark ? 0.35 : 0.82),
                                Color.white.opacity(0.10)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1.0
                    )
            )
            .macroGlass(
                in: Capsule(),
                interactive: true,
                tint: Color(red: 1.0, green: 0.97, blue: 0.74).opacity(colorScheme == .dark ? 0.20 : 0.32),
                fallbackOpacity: 0.30
            )
            .opacity(isDisabled && !subscription.isPurchasing ? 0.65 : 1.0)
        }
        .buttonStyle(ResponsivePress())
        .disabled(isDisabled)
    }

    private var ctaTitle: String {
        guard let selected = selectedOption else { return "Continue" }
        if selected.isTrialEligible {
            return "Try for $0.00"
        }
        return "Continue · \(selected.displayPrice)"
    }

    // MARK: - 8. Footer

    private var footerView: some View {
        VStack(spacing: 4) {
            Text(
                selectedOption?.isTrialEligible == true
                    ? "No payment due now"
                    : "Cancel anytime in App Store Settings"
            )
            .font(.system(size: 16, weight: .medium, design: .rounded))
            .foregroundStyle(primaryInk.opacity(0.86))

            Text(billingDisclosureText)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(secondaryInk)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)

            HStack(spacing: 8) {
                Button {
                    Haptics.selection()
                    Task { await subscription.restore() }
                } label: {
                    Text(subscription.isRestoring ? "Restoring…" : "Restore")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                }
                .buttonStyle(.plain)
                .disabled(subscription.isRestoring || subscription.isPurchasing)

                Text("·")
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))

                Button {
                    openURL(Self.termsURL)
                } label: {
                    Text("Terms")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                }
                .buttonStyle(.plain)

                Text("·")
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))

                Button {
                    openURL(Self.privacyURL)
                } label: {
                    Text("Privacy")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                }
                .buttonStyle(.plain)
            }
            .foregroundStyle(primaryInk.opacity(0.68))
            .padding(.top, 1)
        }
    }

    private var billingDisclosureText: String {
        guard let selected = selectedOption else {
            return "Auto-renewing subscription. Cancel anytime in Settings."
        }
        if selected.isTrialEligible, let days = selected.trialDays {
            return "Free for \(days) days, then \(selected.periodPriceText). Cancel anytime."
        }
        return "\(selected.periodPriceText), auto-renewing. Cancel anytime."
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

// MARK: - 4 Individually Floating 3D Food Cutouts (Mockup-Matched Scale & Glass Peek-Through)

private struct FloatingFoodStage: View {
    let size: CGSize
    let isCompactHeight: Bool
    let reduceMotion: Bool
    let colorScheme: ColorScheme

    @State private var broccoliFloat = false
    @State private var salmonFloat = false
    @State private var avocadoFloat = false
    @State private var strawberryFloat = false

    private func uplightColor(boost: Double = 1.0) -> Color {
        let base = colorScheme == .dark ? 0.24 : 0.56
        return Color(red: 0.96, green: 0.90, blue: 0.25)
            .opacity(min(0.80, base * boost))
    }

    var body: some View {
        let w = size.width
        let h = size.height
        let scale: CGFloat = isCompactHeight ? 0.80 : 1.0

        ZStack {
            // 1. Broccoli — upper-left, razor-sharp 3D render matching salmon clarity
            Image("PaywallBroccoli")
                .resizable()
                .scaledToFit()
                .frame(width: min(w * 0.32, h * 0.145) * scale)
                .rotationEffect(.degrees(broccoliFloat ? -8 : -14))
                .offset(y: broccoliFloat ? -6 : 6)
                .shadow(color: uplightColor(boost: 0.9), radius: 16, x: 0, y: 10)
                .position(
                    x: w * 0.25,
                    y: h * (isCompactHeight ? 0.34 : 0.355)
                )

            // 2. Salmon — hero focal point upper-right, cleanly ABOVE headline (ZERO text collision!)
            Image("PaywallSalmon")
                .resizable()
                .scaledToFit()
                .frame(width: min(w * 0.46, h * 0.215) * scale)
                .rotationEffect(.degrees(salmonFloat ? -7 : -3))
                .offset(y: salmonFloat ? 7 : -7)
                .shadow(color: uplightColor(boost: 1.15), radius: 20, x: 0, y: 12)
                .position(
                    x: w * 0.68,
                    y: h * (isCompactHeight ? 0.39 : 0.405)
                )

            // 3. Avocado — tucked cleanly behind the center-left of the Plan Card (ZERO sliver peeking above top edge!)
            Image("PaywallAvocado")
                .resizable()
                .scaledToFit()
                .frame(width: min(w * 0.26, h * 0.120) * scale)
                .blur(radius: 3.2)
                .rotationEffect(.degrees(avocadoFloat ? -18 : -24))
                .offset(y: avocadoFloat ? -4 : 4)
                .shadow(color: uplightColor(boost: 0.85), radius: 16, x: 0, y: 8)
                .position(
                    x: w * 0.24,
                    y: h * (isCompactHeight ? 0.725 : 0.735)
                )

            // 4. Strawberry — warmly glowing RIGHT BEHIND the translucent right side of the Plan Card
            Image("PaywallStrawberry")
                .resizable()
                .scaledToFit()
                .frame(width: min(w * 0.30, h * 0.140) * scale)
                .blur(radius: 2.8)
                .rotationEffect(.degrees(strawberryFloat ? 12 : 6))
                .offset(y: strawberryFloat ? -4 : 4)
                .shadow(color: uplightColor(boost: 0.8), radius: 16, x: 0, y: 8)
                .position(
                    x: w * 0.76,
                    y: h * (isCompactHeight ? 0.70 : 0.71)
                )
        }
        .onAppear {
            startAnimationsIfAllowed()
        }
        .onChange(of: reduceMotion) { reduced in
            if reduced {
                broccoliFloat = false
                salmonFloat = false
                avocadoFloat = false
                strawberryFloat = false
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
        withAnimation(.easeInOut(duration: 3.7).repeatForever(autoreverses: true)) {
            avocadoFloat = true
        }
        withAnimation(.easeInOut(duration: 4.5).repeatForever(autoreverses: true)) {
            strawberryFloat = true
        }
    }
}

// MARK: - Twin Botanical Laurels (Larger Mockup Scale)

private struct LaurelBadge: View {
    let title: String
    let subtitle: String
    let colorScheme: ColorScheme

    private var laurelColor: Color {
        colorScheme == .dark
            ? Color(red: 0.94, green: 0.84, blue: 0.46).opacity(0.86)
            : Color(red: 0.14, green: 0.13, blue: 0.09).opacity(0.86)
    }

    private var titleColor: Color {
        colorScheme == .dark ? Color.white : Color(red: 0.08, green: 0.08, blue: 0.06)
    }

    private var subtitleColor: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.72)
            : Color(red: 0.18, green: 0.17, blue: 0.13).opacity(0.76)
    }

    private let starGold = Color(red: 0.961, green: 0.620, blue: 0.043)

    var body: some View {
        HStack(spacing: 4) {
            LaurelBranchShape()
                .fill(laurelColor)
                .frame(width: 19, height: 46)

            VStack(spacing: 2) {
                Text(title)
                    .font(.system(size: 16, weight: .heavy, design: .rounded))
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                Text(subtitle)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(subtitleColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.74)

                HStack(spacing: 2.5) {
                    ForEach(0..<5, id: \.self) { _ in
                        Image(systemName: "star.fill")
                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                            .foregroundStyle(starGold)
                    }
                }
                .padding(.top, 1.5)
            }

            LaurelBranchShape()
                .fill(laurelColor)
                .frame(width: 19, height: 46)
                .scaleEffect(x: -1, y: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(subtitle), 5 stars")
    }
}

private struct LaurelBranchShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var path = Path()

        let p0 = CGPoint(x: w * 0.84, y: h * 0.95)
        let p1 = CGPoint(x: w * 0.14, y: h * 0.54)
        let p2 = CGPoint(x: w * 0.72, y: h * 0.07)

        func point(at t: CGFloat) -> CGPoint {
            let u = 1 - t
            let x = u * u * p0.x + 2 * u * t * p1.x + t * t * p2.x
            let y = u * u * p0.y + 2 * u * t * p1.y + t * t * p2.y
            return CGPoint(x: x, y: y)
        }

        func tangentAngle(at t: CGFloat) -> CGFloat {
            let dx = 2 * (1 - t) * (p1.x - p0.x) + 2 * t * (p2.x - p1.x)
            let dy = 2 * (1 - t) * (p1.y - p0.y) + 2 * t * (p2.y - p1.y)
            return atan2(dy, dx)
        }

        var stem = Path()
        stem.move(to: p0)
        stem.addQuadCurve(to: p2, control: p1)
        path.addPath(stem.strokedPath(StrokeStyle(lineWidth: max(1.1, w * 0.09), lineCap: .round)))

        func addLeaf(origin: CGPoint, angle: CGFloat, length: CGFloat, width leafW: CGFloat) {
            let cosA = cos(angle)
            let sinA = sin(angle)
            let tip = CGPoint(x: origin.x + cosA * length, y: origin.y + sinA * length)
            let midX = origin.x + cosA * (length * 0.5)
            let midY = origin.y + cosA * (length * 0.5)
            let perpX = -sinA * leafW
            let perpY = cosA * leafW

            let c1 = CGPoint(x: midX + perpX, y: midY + perpY)
            let c2 = CGPoint(x: midX - perpX, y: midY - perpY)

            path.move(to: origin)
            path.addQuadCurve(to: tip, control: c1)
            path.addQuadCurve(to: origin, control: c2)
            path.closeSubpath()
        }

        let leafStops: [(CGFloat, CGFloat)] = [
            (0.16, 0.85),
            (0.32, 0.96),
            (0.49, 1.00),
            (0.66, 0.94),
            (0.83, 0.82)
        ]

        for (t, sizeFactor) in leafStops {
            let pt = point(at: t)
            let baseAngle = tangentAngle(at: t)
            let leafLen = w * 0.48 * sizeFactor
            let leafW = w * 0.18 * sizeFactor

            addLeaf(origin: pt, angle: baseAngle - 0.62, length: leafLen, width: leafW)
            addLeaf(origin: pt, angle: baseAngle + 0.56, length: leafLen * 0.90, width: leafW * 0.92)
        }

        addLeaf(
            origin: p2,
            angle: tangentAngle(at: 0.98),
            length: w * 0.36,
            width: w * 0.14
        )

        return path
    }
}
