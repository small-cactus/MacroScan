import StoreKit
import SwiftUI

struct PaywallView: View {
    @EnvironmentObject private var subscription: SubscriptionManager
    @Environment(\.dismiss) private var dismiss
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

    private let primaryInk = Color(white: 0.065)
    private let secondaryInk = Color(red: 0.23, green: 0.21, blue: 0.09)

    private var isAlertPresented: Binding<Bool> {
        Binding(
            get: { subscription.alertMessage != nil },
            set: { if !$0 { subscription.alertMessage = nil } }
        )
    }

    var body: some View {
        GeometryReader { geo in
            let isCompactHeight = geo.size.height < 700

            ZStack {
                sunlitBackdrop

                VStack(spacing: 0) {
                    topHeader
                        .padding(.top, isCompactHeight ? 4 : 8)

                    ViewThatFits(in: .vertical) {
                        if !isCompactHeight {
                            offerContent(isCompactHeight: false)
                        }
                        offerContent(isCompactHeight: true)
                        ScrollView {
                            offerContent(isCompactHeight: true)
                        }
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .preferredColorScheme(.light)
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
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

    // Keep the close button reachable when longer translations need scrolling.
    private func offerContent(isCompactHeight compact: Bool) -> some View {
        VStack(spacing: 0) {
            unlimitedCapsule
                .padding(.top, compact ? 8 : 16)
            HStack(spacing: 12) {
                feature(String(localized: "#1 app"), caption: String(localized: "for tracking macros"), compact: compact)
                feature("USDA", caption: "FoodData Central", compact: compact)
            }
            .padding(.horizontal, compact ? 16 : 24)
            .padding(.top, compact ? 8 : 24)

            VStack(spacing: 0) {
                Spacer(minLength: compact ? 74 : 128)
                headlineView(compact: compact)
                    .padding(.bottom, 10)
            }
            .frame(maxWidth: .infinity)
            .background { PaywallIllustration() }

            planSelectorCard(compact: compact)
                .padding(.horizontal, 18)
            if selectedOption != nil {
                ctaButton
                    .padding(.horizontal, 18)
                    .padding(.top, compact ? 12 : 16)
            }
            footerView
                .padding(.horizontal, 22)
                .padding(.top, 7)
                .padding(.bottom, 4)
        }
    }

    private var sunlitBackdrop: some View {
        LinearGradient(stops: [
            .init(color: Color(white: 0.945), location: 0),
            .init(color: Color(white: 0.90), location: 0.18),
            .init(color: Color(white: 0.90), location: 0.45),
            .init(color: Color(red: 0.90, green: 0.89, blue: 0.67), location: 0.72),
            .init(color: Color(red: 0.89, green: 0.86, blue: 0.30), location: 1)
        ], startPoint: .top, endPoint: .bottom)
        .ignoresSafeArea()
    }

    private var topHeader: some View {
        ZStack {
            MacroWordmark()
                .foregroundStyle(.primary)
                .padding(.horizontal, 50)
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
                .background(.white.opacity(0.65), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(subscription.isPurchasing || subscription.isRestoring)
        .accessibilityLabel("Close paywall")
    }

    private var unlimitedCapsule: some View {
        // The scan symbol ends at x=590 and the lettering begins at x=610
        // in the 2172px artwork. Space them independently of the writing direction.
        let artwork = Image("UnlimitedWordmark").resizable().scaledToFit()
        return GeometryReader { proxy in
            let width = proxy.size.width
            let symbolFraction: CGFloat = 600 / 2172
            let symbolWidth = width * 0.72
            HStack(spacing: 9) {
                artwork.frame(width: symbolWidth, height: symbolWidth / 3)
                    .frame(width: symbolWidth * symbolFraction, alignment: .leading).clipped()
                artwork.frame(width: width, height: width / 3)
                    .frame(width: width * (1 - symbolFraction), alignment: .trailing).clipped()
            }
            .position(x: width / 2, y: proxy.size.height / 2)
            .environment(\.layoutDirection, .leftToRight)
        }
        .frame(maxWidth: 202)
        .frame(height: 57)
        .frame(maxWidth: 300)
        .background(frost, in: Capsule())
        .padding(.horizontal, 38)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Unlimited")
    }

    private func feature(_ title: String, caption: String, compact: Bool) -> some View {
        HStack(spacing: 2) {
            Image(systemName: "laurel.leading").accessibilityHidden(true)
            VStack(spacing: 2) {
                Text(title)
                    .font(.system(size: compact ? 16 : 19, weight: .bold, design: .rounded))
                Text(caption)
                    .font(.system(size: compact ? 12 : 14, weight: .medium, design: .rounded))
                    .foregroundStyle(secondaryInk)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.68)
            .frame(maxWidth: .infinity)
            Image(systemName: "laurel.trailing").accessibilityHidden(true)
        }
        .font(.system(size: compact ? 27 : 36, weight: .regular))
        .foregroundStyle(primaryInk)
        .accessibilityElement(children: .combine)
    }

    private var frost: LinearGradient {
        LinearGradient(colors: [.white.opacity(0.86), .white.opacity(0.54), .white.opacity(0.58)],
                       startPoint: .top, endPoint: .bottom)
    }

    private func headlineView(compact: Bool) -> some View {
        Text("Get unlimited scans and unlock all features")
            .font(.system(size: compact ? 18 : 21, weight: .bold, design: .rounded))
            .tracking(-0.4)
            .lineSpacing(1.5)
            .multilineTextAlignment(.center)
            .foregroundStyle(primaryInk)
            .frame(maxWidth: compact ? 230 : 260)
            .padding(.horizontal, 22)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func planSelectorCard(compact: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 34, style: .continuous)
        return planCardContent(compact: compact)
            .background(.ultraThinMaterial.opacity(0.5), in: shape)
            .background(frost, in: shape)
            .overlay { shape.strokeBorder(.white.opacity(0.38), lineWidth: 1) }
    }

    @ViewBuilder
    private func planCardContent(compact: Bool) -> some View {
        if !subscription.options.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(subscription.options.enumerated()), id: \.element.id) { index, option in
                    if index > 0 {
                        Rectangle()
                            .fill(Color.black.opacity(0.21))
                            .frame(height: 2)
                            .padding(.horizontal, 20)
                    }

                    planRow(for: option, compact: compact)
                }
            }
            .padding(.vertical, 3)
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

    private func planRow(for option: PlanOption, compact: Bool) -> some View {
        let isSelected = selectedOption?.id == option.id

        return Button {
            Haptics.selection()
            selectedOptionID = option.id
        } label: {
            HStack(spacing: compact ? 8 : 12) {
                ZStack {
                    Circle()
                        .stroke(
                            isSelected ? primaryInk : primaryInk.opacity(0.35),
                            lineWidth: 2.8
                        )
                        .frame(width: 28, height: 28)

                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 13.5, weight: .heavy, design: .rounded))
                            .foregroundStyle(primaryInk)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Group {
                        if option.startsFreeMonthly {
                            Text("FREE")
                        } else {
                            Text(option.isYearly ? String(localized: "Yearly") : String(localized: "Monthly"))
                        }
                    }
                    .font(.system(size: compact ? 19 : 22, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    Text(option.dailyPriceText)
                        .strikethrough(option.startsFreeMonthly)
                        .font(.system(size: 15, weight: .medium, design: .rounded))
                        // The unselected row already fades as a whole.
                        .foregroundStyle(Color(white: isSelected ? 0.36 : 0.24))
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                }
                .foregroundStyle(primaryInk)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

                Group {
                    if let trialText = option.trialPillText {
                        planBadgePill(String(localized: "Trial"), selected: isSelected)
                            .accessibilityLabel(Text(trialText))
                    } else if option.isYearly, let savings = option.savingsPercent {
                        planBadgePill(String(localized: "Save \((Double(savings) / 100).formatted(.percent))"), selected: isSelected)
                    }
                }
                .frame(maxWidth: compact ? 118 : 142)
            }
            .padding(.horizontal, compact ? 13 : 18)
            .padding(.vertical, compact ? 8 : 13)
            .opacity(isSelected ? 1 : 0.68)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }

    private func planBadgePill(_ text: String, selected: Bool) -> some View {
        Text(text)
            .font(.system(size: 15, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .lineLimit(2)
            .minimumScaleFactor(0.75)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minWidth: 66)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background {
                Capsule().fill(LinearGradient(colors: selected
                    ? [Color(red: 0.58, green: 0.53, blue: 0.24), .black]
                    : [Color(white: 0.45), Color(white: 0.25)], startPoint: .bottom, endPoint: .top))
            }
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
                        .tint(primaryInk)
                } else {
                    Text(ctaTitle)
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .tracking(-0.3)
                        .foregroundStyle(primaryInk)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.8)
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: 64)
            .background(frost, in: Capsule())
            .opacity(isDisabled && !subscription.isPurchasing ? 0.65 : 1.0)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }

    private var ctaTitle: String {
        guard let selected = selectedOption else { return String(localized: "Continue") }
        guard selected.isTrialEligible || selected.isYearly else {
            return String(localized: "Unlock Unlimited")
        }
        let amountDue = selected.isTrialEligible
            ? Decimal.zero.formatted(selected.product.priceFormatStyle)
            : selected.displayPrice
        return String(localized: "Continue for \(amountDue)")
    }

    // MARK: - Footer

    private var footerView: some View {
        VStack(spacing: 4) {
            if selectedOption == nil {
                Text("You can close this screen and keep using your journal.")
                    .multilineTextAlignment(.center)
                    .font(.system(size: 16, weight: .medium, design: .rounded))
                    .foregroundStyle(primaryInk.opacity(0.86))
            }

            Text(billingDisclosureText)
                .font(.system(size: 15, weight: .medium, design: .rounded))
                .frame(minHeight: 32)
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

    private var billingDisclosureText: AttributedString {
        guard let selected = selectedOption else { return AttributedString() }
        let price = selected.periodPriceText
        let terms: String
        if let duration = selected.trialDuration {
            terms = String(localized: "Free for \(duration), then auto-renews at \(price). Cancel anytime.")
        } else {
            terms = String(localized: "\(price), auto-renewing. Cancel anytime.")
        }

        // Keep the actual renewal charge more prominent than the daily estimates.
        var disclosure = AttributedString(terms)
        if let range = disclosure.range(of: price) {
            disclosure[range].font = .system(size: 19, weight: .bold, design: .rounded)
            disclosure[range].foregroundColor = primaryInk
        }
        return disclosure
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

// The illustration is drawn on a 508 × 660 artboard. Its y=367 line meets
// the top edge of the plans, with the berry and egg visible through the glass.
private struct PaywallIllustration: View {
    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let scale = min(width / 508, height / 367)
            Image("PaywallFood")
                .resizable()
                .frame(width: 508 * scale, height: 660 * scale)
                .blur(radius: max(2, 3.4 * scale))
                .shadow(color: Color.yellow.opacity(0.26), radius: 24, x: -16, y: 10)
                .mask {
                    LinearGradient(stops: [
                        .init(color: .black, location: 0.73),
                        .init(color: .clear, location: 0.84)
                    ], startPoint: .top, endPoint: .bottom)
                }
                .position(x: width / 2, y: height - 37 * scale)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
