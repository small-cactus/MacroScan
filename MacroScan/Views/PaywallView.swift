import StoreKit
import SwiftUI

enum PaywallButtonLight {
    static let surface = white(1.35)
    static let highlight = white(1.8)

    private static func white(_ level: Double) -> Color {
        if #available(iOS 26.0, *) {
            return Color(.sRGBLinear, white: level).headroom(level)
        }
        return .white
    }
}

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
        return subscription.options.first(where: \.isTrialEligible)
            ?? subscription.options.first(where: \.isYearly)
            ?? subscription.options.first
    }

    private var orderedOptions: [PlanOption] {
        // Place Monthly on the left as the price anchor and Yearly on the right as the hero bargain.
        subscription.options.sorted { !$0.isYearly && $1.isYearly }
    }

    private let ink = Color(white: 0.07)
    private let mutedInk = Color(white: 0.42)
    private let cardSurface = Color.white
    private let subtleBorder = Color.black.opacity(0.10)
    private let emerald = Color(red: 0.09, green: 0.62, blue: 0.36)
    private let accentOrange = Color(red: 0.96, green: 0.45, blue: 0.12)
    private let accentBlue = Color(red: 0.15, green: 0.48, blue: 0.96)

    private var isAlertPresented: Binding<Bool> {
        Binding(
            get: { subscription.alertMessage != nil },
            set: { if !$0 { subscription.alertMessage = nil } }
        )
    }

    var body: some View {
        GeometryReader { geo in
            let isCompact = geo.size.height < 720

            ZStack {
                paywallBackdrop

                VStack(spacing: 0) {
                    topHeader
                        .padding(.top, isCompact ? 4 : 8)

                    ViewThatFits(in: .vertical) {
                        if !isCompact {
                            paywallBody(compact: false)
                        }
                        paywallBody(compact: true)
                        ScrollView(showsIndicators: false) {
                            paywallBody(compact: true)
                        }
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .preferredColorScheme(.light)
        .fontDesign(.rounded)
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

    // MARK: - Backdrop & Header

    private var paywallBackdrop: some View {
        ZStack(alignment: .top) {
            Color(white: 0.982)
            LinearGradient(
                stops: [
                    .init(color: Color(red: 0.92, green: 0.96, blue: 1.0).opacity(0.70), location: 0.0),
                    .init(color: Color(red: 1.0, green: 0.95, blue: 0.90).opacity(0.35), location: 0.48),
                    .init(color: Color(white: 0.982).opacity(0.0), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 380)
        }
        .ignoresSafeArea()
    }

    private var topHeader: some View {
        ZStack {
            MacroWordmark()
                .foregroundStyle(ink)
                .padding(.horizontal, 84)

            HStack {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(ink.opacity(0.75))
                        .frame(width: 40, height: 40)
                        .background(Color.black.opacity(0.06), in: Circle())
                }
                .buttonStyle(.plain)
                .frame(minWidth: 44, minHeight: 44)
                .disabled(subscription.isPurchasing || subscription.isRestoring)
                .accessibilityLabel("Close paywall")

                Spacer()

                Button {
                    Haptics.selection()
                    Task { await subscription.restore() }
                } label: {
                    Text(subscription.isRestoring ? String(localized: "Restoring…") : String(localized: "Restore"))
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(mutedInk)
                        .frame(minHeight: 44)
                        .padding(.horizontal, 4)
                }
                .buttonStyle(.plain)
                .disabled(subscription.isRestoring || subscription.isPurchasing)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
    }

    private func close() {
        Haptics.selection()
        subscription.dismissPaywall()
        dismiss()
    }

    // MARK: - Main Content

    private func paywallBody(compact: Bool) -> some View {
        VStack(spacing: 0) {
            headlineBlock(compact: compact)
                .padding(.top, compact ? 4 : 16)
                .padding(.horizontal, 22)

            Spacer(minLength: compact ? 8 : 20)

            if let selected = selectedOption, let duration = selected.trialDuration {
                trialTimelineCard(duration: duration, priceText: selected.periodPriceText, compact: compact)
                    .padding(.horizontal, 20)
            } else {
                valueHighlightsCard(compact: compact)
                    .padding(.horizontal, 20)
            }

            Spacer(minLength: compact ? 10 : 24)

            planPickerSection(compact: compact)
                .padding(.horizontal, 18)

            if let selected = selectedOption {
                reassuranceStrip(isTrial: selected.isTrialEligible, compact: compact)
                    .padding(.top, compact ? 8 : 16)
                    .padding(.horizontal, 22)

                ctaButton(compact: compact)
                    .padding(.horizontal, 18)
                    .padding(.top, compact ? 6 : 10)
            }

            footerView(compact: compact)
                .padding(.horizontal, 22)
                .padding(.top, compact ? 4 : 10)
                .padding(.bottom, compact ? 4 : 10)
        }
    }

    private func headlineBlock(compact: Bool) -> some View {
        let showTrialTitle = selectedOption?.isTrialEligible == true
        return VStack(spacing: compact ? 4 : 6) {
            Text(showTrialTitle
                 ? String(localized: "Start your free trial")
                 : String(localized: "Get unlimited scans and unlock all features"))
                .font(.system(size: compact ? 25 : 30, weight: .bold, design: .rounded))
                .tracking(-0.7)
                .multilineTextAlignment(.center)
                .foregroundStyle(ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Blinkist / Superwall Trial Timeline

    private func trialTimelineCard(duration: String, priceText: String, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            timelineRow(
                icon: "lock.open.fill",
                color: accentOrange,
                title: String(localized: "Today"),
                detail: String(localized: "Unlock unlimited AI food scans, Circle to Scan, and USDA Deep Search."),
                nextColor: accentBlue,
                isLast: false,
                compact: compact
            )
            timelineRow(
                icon: "slider.horizontal.3",
                color: accentBlue,
                title: String(localized: "Cancel anytime in Apple Settings"),
                detail: String(localized: "Manage or cancel in two taps—no questions asked."),
                nextColor: emerald,
                isLast: false,
                compact: compact
            )
            timelineRow(
                icon: "crown.fill",
                color: emerald,
                title: String(localized: "After \(duration)"),
                detail: String(localized: "Billed at \(priceText) unless you cancel before then."),
                nextColor: nil,
                isLast: true,
                compact: compact
            )
        }
        .padding(.horizontal, compact ? 15 : 20)
        .padding(.vertical, compact ? 12 : 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardSurface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(subtleBorder, lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.045), radius: 14, x: 0, y: 6)
    }

    private func timelineRow(
        icon: String,
        color: Color,
        title: String,
        detail: String,
        nextColor: Color?,
        isLast: Bool,
        compact: Bool
    ) -> some View {
        let iconSize: CGFloat = compact ? 30 : 38
        return HStack(alignment: .top, spacing: compact ? 12 : 14) {
            VStack(spacing: 0) {
                ZStack {
                    Circle()
                        .fill(color)
                        .frame(width: iconSize, height: iconSize)
                    Image(systemName: icon)
                        .font(.system(size: compact ? 13 : 15.5, weight: .bold))
                        .foregroundStyle(.white)
                }
                if !isLast, let nextColor {
                    Rectangle()
                        .fill(LinearGradient(colors: [color.opacity(0.55), nextColor.opacity(0.55)], startPoint: .top, endPoint: .bottom))
                        .frame(width: 3)
                        .frame(minHeight: compact ? 14 : 22, maxHeight: .infinity)
                        .padding(.vertical, 3)
                }
            }
            .frame(width: iconSize)

            VStack(alignment: .leading, spacing: compact ? 1 : 3) {
                Text(title)
                    .font(.system(size: compact ? 14.5 : 17, weight: .bold, design: .rounded))
                    .foregroundStyle(ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(.system(size: compact ? 12.5 : 14.5, weight: .medium, design: .rounded))
                    .foregroundStyle(mutedInk)
                    .lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, isLast ? 0 : (compact ? 10 : 18))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func valueHighlightsCard(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 12 : 16) {
            valueRow(
                icon: "camera.viewfinder",
                color: accentOrange,
                text: String(localized: "Unlimited AI photo & barcode scans"),
                compact: compact
            )
            valueRow(
                icon: "scope",
                color: accentBlue,
                text: String(localized: "Circle to Scan & USDA Deep Search"),
                compact: compact
            )
            valueRow(
                icon: "checkmark.seal.fill",
                color: emerald,
                text: String(localized: "No ads, no account required"),
                compact: compact
            )
        }
        .padding(.horizontal, compact ? 16 : 20)
        .padding(.vertical, compact ? 16 : 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardSurface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(subtleBorder, lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.045), radius: 14, x: 0, y: 6)
    }

    private func valueRow(icon: String, color: Color, text: String, compact: Bool) -> some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(color.opacity(0.14))
                    .frame(width: compact ? 34 : 38, height: compact ? 34 : 38)
                Image(systemName: icon)
                    .font(.system(size: compact ? 15 : 17, weight: .semibold))
                    .foregroundStyle(color)
            }
            Text(text)
                .font(.system(size: compact ? 15 : 16.5, weight: .semibold, design: .rounded))
                .foregroundStyle(ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Side-by-Side 2-Card Plan Selector

    @ViewBuilder
    private func planPickerSection(compact: Bool) -> some View {
        if !orderedOptions.isEmpty {
            HStack(spacing: 12) {
                ForEach(orderedOptions) { option in
                    planCard(for: option, compact: compact)
                }
            }
            .padding(.top, 10)
        } else if subscription.isLoadingOffers {
            HStack(spacing: 10) {
                ProgressView()
                    .tint(ink)
                Text("Loading plans…")
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(mutedInk)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 132)
            .background(cardSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(subtleBorder, lineWidth: 1)
            }
        } else {
            VStack(spacing: 10) {
                Text("Unable to load App Store plans")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(mutedInk)

                Button {
                    Haptics.selection()
                    Task { await subscription.loadOffers() }
                } label: {
                    Text("Try Again")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(ink))
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 132)
            .background(cardSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(subtleBorder, lineWidth: 1)
            }
        }
    }

    private func planCard(for option: PlanOption, compact: Bool) -> some View {
        let isSelected = selectedOption?.id == option.id
        let hasAnyTrial = orderedOptions.contains(where: \.isTrialEligible)
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)

        return Button {
            Haptics.selection()
            selectedOptionID = option.id
        } label: {
            VStack(alignment: .leading, spacing: compact ? 5 : 8) {
                HStack(alignment: .center) {
                    Text(option.isYearly ? String(localized: "Yearly") : String(localized: "Monthly"))
                        .font(.system(size: compact ? 15 : 16.5, weight: .bold, design: .rounded))
                        .foregroundStyle(isSelected ? ink : mutedInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)

                    Spacer(minLength: 4)

                    ZStack {
                        Circle()
                            .strokeBorder(isSelected ? ink : Color.black.opacity(0.22), lineWidth: 2)
                            .background(Circle().fill(isSelected ? ink : .clear))
                            .frame(width: 22, height: 22)

                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 11, weight: .heavy))
                                .foregroundStyle(.white)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(option.periodPriceText)
                        .font(.system(size: compact ? 18 : 21, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)

                    Text(option.dailyPriceText)
                        .font(.system(size: compact ? 12.5 : 13.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(option.isYearly ? emerald : mutedInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }

                if let trialText = option.trialPillText {
                    Text(trialText)
                        .font(.system(size: 11.5, weight: .bold, design: .rounded))
                        .foregroundStyle(emerald)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 8)
                        .padding(.vertical, compact ? 3 : 4)
                        .background(emerald.opacity(0.12), in: Capsule())
                } else if hasAnyTrial {
                    // Keep both cards visually balanced in height when a sibling card displays a trial badge.
                    Text(" ")
                        .font(.system(size: 11.5, weight: .bold, design: .rounded))
                        .padding(.vertical, compact ? 3 : 4)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, compact ? 13 : 15)
            .padding(.top, compact ? 14 : 18)
            .padding(.bottom, compact ? 10 : 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? cardSurface : Color.white.opacity(0.72), in: shape)
            .overlay {
                shape.strokeBorder(isSelected ? ink : subtleBorder, lineWidth: isSelected ? 2.4 : 1)
            }
            .shadow(color: Color.black.opacity(isSelected ? 0.06 : 0.02), radius: isSelected ? 12 : 6, x: 0, y: 4)
            .overlay(alignment: .topLeading) {
                if option.isYearly, let savings = option.savingsPercent {
                    Text(String(localized: "Save \((Double(savings) / 100).formatted(.percent))"))
                        .font(.system(size: 11.5, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(isSelected ? ink : Color(white: 0.35)))
                        .offset(x: 13, y: -11)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }

    // MARK: - Reassurance & Primary CTA

    private func reassuranceStrip(isTrial: Bool, compact: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: compact ? 14 : 15, weight: .semibold))
                .foregroundStyle(emerald)
            Text(isTrial ? String(localized: "No payment due now") : String(localized: "Cancel anytime"))
                .font(.system(size: compact ? 13.5 : 14.5, weight: .semibold, design: .rounded))
                .foregroundStyle(ink.opacity(0.85))
        }
        .accessibilityElement(children: .combine)
    }

    private func ctaButton(compact: Bool) -> some View {
        let isDisabled = selectedOption == nil || subscription.isPurchasing || subscription.isRestoring || subscription.isUnlimited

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
                        .font(.system(size: compact ? 17.5 : 18.5, weight: .bold, design: .rounded))
                        .tracking(-0.2)
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.8)
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            .frame(height: compact ? 52 : 58)
            .background(Capsule().fill(ink))
            .shadow(color: Color.black.opacity(0.16), radius: 12, x: 0, y: 6)
            .opacity(isDisabled && !subscription.isPurchasing ? 0.55 : 1.0)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }

    private var ctaTitle: String {
        guard let selected = selectedOption else { return String(localized: "Continue") }
        let amountDue = selected.isTrialEligible
            ? Decimal.zero.formatted(selected.product.priceFormatStyle)
            : selected.displayPrice
        return String(localized: "Continue for \(amountDue)")
    }

    // MARK: - Footer

    private func footerView(compact: Bool) -> some View {
        VStack(spacing: compact ? 2 : 4) {
            if selectedOption == nil {
                Text("You can close this screen and keep using your journal.")
                    .multilineTextAlignment(.center)
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundStyle(ink.opacity(0.8))
            }

            Text(billingDisclosureText)
                .font(.system(size: 12.5, weight: .medium, design: .rounded))
                .foregroundStyle(mutedInk)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Button {
                    openURL(Self.termsURL)
                } label: {
                    Text("Terms")
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .frame(minWidth: 44, minHeight: compact ? 28 : 34)
                }
                .buttonStyle(.plain)

                Text("·")
                    .font(.system(size: 12, weight: .bold))

                Button {
                    openURL(Self.privacyURL)
                } label: {
                    Text("Privacy")
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .frame(minWidth: 44, minHeight: compact ? 28 : 34)
                }
                .buttonStyle(.plain)
            }
            .foregroundStyle(mutedInk)
        }
    }

    private var billingDisclosureText: String {
        guard let selected = selectedOption else { return "" }
        let price = selected.periodPriceText
        if let duration = selected.trialDuration {
            return String(localized: "Free for \(duration), then auto-renews at \(price). Cancel anytime.")
        }
        return String(localized: "\(price), auto-renewing. Cancel anytime.")
    }

    private func syncDefaultSelection() {
        guard !subscription.options.isEmpty else { return }
        if let current = selectedOptionID,
           subscription.options.contains(where: { $0.id == current }) {
            return
        }
        selectedOptionID = (subscription.options.first(where: \.isTrialEligible)
                            ?? subscription.options.first(where: \.isYearly)
                            ?? subscription.options.first)?.id
    }
}
