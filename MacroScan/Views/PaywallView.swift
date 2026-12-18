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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedOptionID: String?
    @State private var scanBeamActive = false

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

    private let canvas = Color(white: 0.985)
    private let ink = Color(white: 0.07)
    private let mutedInk = Color(white: 0.42)
    private let cardSurface = Color.white
    private let subtleBorder = Color.black.opacity(0.09)
    private let emerald = Color(red: 0.08, green: 0.62, blue: 0.36)
    private let emeraldGlow = Color(red: 0.16, green: 0.84, blue: 0.52)
    private let accentOrange = Color(red: 0.96, green: 0.45, blue: 0.12)
    private let accentBlue = Color(red: 0.15, green: 0.48, blue: 0.96)
    private let goldAccent = Color(red: 0.97, green: 0.76, blue: 0.28)

    private var isAlertPresented: Binding<Bool> {
        Binding(
            get: { subscription.alertMessage != nil },
            set: { if !$0 { subscription.alertMessage = nil } }
        )
    }

    var body: some View {
        GeometryReader { geo in
            let isCompact = geo.size.height < 730
            let safeTop = geo.safeAreaInsets.top

            ZStack(alignment: .top) {
                canvas.ignoresSafeArea()

                ViewThatFits(in: .vertical) {
                    if !isCompact {
                        paywallScreen(geo: geo, safeTop: safeTop, compact: false)
                    }
                    paywallScreen(geo: geo, safeTop: safeTop, compact: true)
                    ScrollView(showsIndicators: false) {
                        paywallScreen(geo: geo, safeTop: safeTop, compact: true)
                    }
                }
                .ignoresSafeArea(edges: .top)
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
            if !reduceMotion {
                withAnimation(.easeInOut(duration: 2.3).repeatForever(autoreverses: true)) {
                    scanBeamActive = true
                }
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

    // MARK: - Full Screen Layout

    private func paywallScreen(geo: GeometryProxy, safeTop: CGFloat, compact: Bool) -> some View {
        let heroHeight: CGFloat = compact ? max(150, safeTop + 112) : max(268, safeTop + 214)

        return VStack(spacing: 0) {
            heroScannerBanner(width: geo.size.width, height: heroHeight, safeTop: safeTop, compact: compact)

            VStack(spacing: 0) {
                unlimitedBadge(compact: compact)
                    .padding(.top, compact ? -14 : -17)

                headlineBlock(compact: compact)
                    .padding(.top, compact ? 4 : 8)
                    .padding(.horizontal, 22)

                Spacer(minLength: compact ? 4 : 10)

                if let selected = selectedOption, let duration = selected.trialDuration {
                    trialTimelineCard(duration: duration, priceText: selected.periodPriceText, compact: compact)
                        .padding(.horizontal, 18)
                } else {
                    valueHighlightsCard(compact: compact)
                        .padding(.horizontal, 18)
                }

                Spacer(minLength: compact ? 6 : 12)

                planPickerSection(compact: compact)
                    .padding(.horizontal, 18)

                if let selected = selectedOption {
                    reassuranceStrip(isTrial: selected.isTrialEligible, compact: compact)
                        .padding(.top, compact ? 5 : 11)
                        .padding(.horizontal, 22)

                    ctaButton(compact: compact)
                        .padding(.horizontal, 18)
                        .padding(.top, compact ? 4 : 7)
                }

                footerView(compact: compact)
                    .padding(.horizontal, 22)
                    .padding(.top, compact ? 3 : 7)
                    .padding(.bottom, compact ? 3 : 8)
            }
            .frame(maxWidth: .infinity)
        }
        .frame(minHeight: geo.size.height + safeTop, alignment: .top)
    }

    // MARK: - Striking Editorial Live-Scanner Hero

    private func heroScannerBanner(width: CGFloat, height: CGFloat, safeTop: CGFloat, compact: Bool) -> some View {
        let headerTop = max(safeTop + 2, 8)
        let headerBottom = headerTop + 44
        let availableHero = max(64, height - headerBottom - 16)
        let reticleWidth: CGFloat = compact ? 132 : 164
        let reticleHeight: CGFloat = compact ? min(68, availableHero * 0.78) : min(110, availableHero * 0.72)
        let reticleCenterY: CGFloat = headerBottom + availableHero * 0.50

        return ZStack(alignment: .top) {
            // Full-bleed studio food photograph
            Image("WelcomeBowl")
                .resizable()
                .scaledToFill()
                .frame(width: width, height: height)
                .clipped()
                .overlay {
                    // Rich editorial dark-top & luminous-bottom feather
                    LinearGradient(
                        stops: [
                            .init(color: Color.black.opacity(0.66), location: 0.0),
                            .init(color: Color.black.opacity(0.28), location: 0.34),
                            .init(color: Color.black.opacity(0.08), location: 0.64),
                            .init(color: canvas.opacity(0.75), location: 0.89),
                            .init(color: canvas, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }

            // Live AI Viewfinder + Floating Nutrition Callouts (decorative)
            ZStack {
                // Soft ambient glow behind the reticle
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(
                        RadialGradient(
                            colors: [emeraldGlow.opacity(0.24), .clear],
                            center: .center,
                            startRadius: 6,
                            endRadius: reticleWidth * 0.65
                        )
                    )
                    .frame(width: reticleWidth + 24, height: reticleHeight + 16)

                // Viewfinder corner brackets
                PaywallViewfinderShape(cornerLength: compact ? 16 : 22, cornerRadius: 12)
                    .stroke(Color.white.opacity(0.96), style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
                    .shadow(color: Color.black.opacity(0.4), radius: 6, x: 0, y: 2)
                    .frame(width: reticleWidth, height: reticleHeight)

                // Animated luminous laser scan sweep
                ZStack {
                    LinearGradient(
                        colors: [.clear, emeraldGlow.opacity(0.42), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(width: reticleWidth - 10, height: 22)

                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [.clear, .white, emeraldGlow, .white, .clear],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: reticleWidth - 8, height: 2.4)
                        .shadow(color: emeraldGlow.opacity(0.95), radius: 6)
                }
                .offset(y: reduceMotion ? 0 : (scanBeamActive ? (reticleHeight * 0.34) : -(reticleHeight * 0.34)))
                .frame(width: reticleWidth, height: reticleHeight)
                .clipped()

                // Floating live macro glass callout chips positioned outside the reticle corners
                let sideOffset = min(width * 0.31, reticleWidth * 0.66)

                heroMacroChip(
                    icon: "flame.fill",
                    iconColor: accentOrange,
                    value: "580",
                    label: String(localized: "Calories"),
                    compact: compact
                )
                .offset(x: -sideOffset, y: -(reticleHeight * 0.30))

                heroMacroChip(
                    icon: "fish.fill",
                    iconColor: emeraldGlow,
                    value: "42g",
                    label: String(localized: "Protein"),
                    compact: compact
                )
                .offset(x: sideOffset, y: -(reticleHeight * 0.24))

                heroTrustChip(compact: compact)
                    .offset(x: sideOffset * 0.94, y: reticleHeight * 0.34)

                if !compact {
                    heroMacroChip(
                        icon: "leaf.fill",
                        iconColor: Color(red: 0.42, green: 0.72, blue: 1.0),
                        value: "48g",
                        label: String(localized: "Carbs"),
                        compact: compact
                    )
                    .offset(x: -sideOffset * 0.96, y: reticleHeight * 0.34)
                }
            }
            .position(x: width / 2, y: reticleCenterY)
            .accessibilityHidden(true)

            // Header bar with high contrast over top scrim
            topHeader
                .padding(.top, headerTop)
        }
        .frame(width: width, height: height)
        .clipped()
    }

    private func heroMacroChip(icon: String, iconColor: Color, value: String, label: String, compact: Bool) -> some View {
        HStack(spacing: compact ? 4 : 5) {
            Image(systemName: icon)
                .font(.system(size: compact ? 10.5 : 12, weight: .bold))
                .foregroundStyle(iconColor)

            Text(value)
                .font(.system(size: compact ? 12 : 13.5, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)

            Text(label)
                .font(.system(size: compact ? 10.5 : 11.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.84))
        }
        .padding(.horizontal, compact ? 9 : 11)
        .padding(.vertical, compact ? 5 : 6.5)
        .background {
            Capsule()
                .fill(Color.black.opacity(0.62))
                .background(.ultraThinMaterial, in: Capsule())
        }
        .overlay {
            Capsule()
                .strokeBorder(Color.white.opacity(0.28), lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.26), radius: 10, x: 0, y: 4)
    }

    private func heroTrustChip(compact: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: compact ? 10.5 : 12, weight: .bold))
                .foregroundStyle(emeraldGlow)

            Text("USDA")
                .font(.system(size: compact ? 11 : 12.5, weight: .heavy, design: .rounded))
                .tracking(0.4)
                .foregroundStyle(.white)
        }
        .padding(.horizontal, compact ? 9 : 11)
        .padding(.vertical, compact ? 5 : 6)
        .background {
            Capsule()
                .fill(Color.black.opacity(0.68))
                .background(.ultraThinMaterial, in: Capsule())
        }
        .overlay {
            Capsule()
                .strokeBorder(emeraldGlow.opacity(0.55), lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.26), radius: 10, x: 0, y: 4)
    }

    private func unlimitedBadge(compact: Bool) -> some View {
        HStack(spacing: 6) {
            Image("PaywallInfinity")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: compact ? 16 : 18, height: compact ? 16 : 18)
                .foregroundStyle(
                    LinearGradient(
                        colors: [goldAccent, Color(red: 1.0, green: 0.90, blue: 0.56)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            Text(String(localized: "Unlimited"))
                .font(.system(size: compact ? 12.5 : 13.5, weight: .heavy, design: .rounded))
                .tracking(0.3)
                .foregroundStyle(.white)
        }
        .padding(.horizontal, compact ? 12 : 14)
        .padding(.vertical, compact ? 5.5 : 6.5)
        .background(Capsule().fill(ink))
        .overlay {
            Capsule()
                .strokeBorder(Color.white.opacity(0.85), lineWidth: 1.5)
        }
        .shadow(color: Color.black.opacity(0.16), radius: 10, x: 0, y: 4)
        .accessibilityHidden(true)
    }

    private var topHeader: some View {
        ZStack {
            MacroWordmark()
                .foregroundStyle(.white)
                .shadow(color: Color.black.opacity(0.35), radius: 6, x: 0, y: 2)
                .padding(.horizontal, 84)

            HStack {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Color.black.opacity(0.42), in: Circle())
                        .overlay {
                            Circle()
                                .strokeBorder(Color.white.opacity(0.24), lineWidth: 1)
                        }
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
                        .font(.system(size: 13.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.black.opacity(0.42), in: Capsule())
                        .overlay {
                            Capsule()
                                .strokeBorder(Color.white.opacity(0.24), lineWidth: 1)
                        }
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .disabled(subscription.isRestoring || subscription.isPurchasing)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
    }

    private func close() {
        Haptics.selection()
        subscription.dismissPaywall()
        dismiss()
    }

    // MARK: - Headline

    private func headlineBlock(compact: Bool) -> some View {
        let showTrialTitle = selectedOption?.isTrialEligible == true
        return Text(showTrialTitle
             ? String(localized: "Start your free trial")
             : String(localized: "Get unlimited scans and unlock all features"))
            .font(.system(size: compact ? 23 : 28, weight: .bold, design: .rounded))
            .tracking(-0.7)
            .multilineTextAlignment(.center)
            .foregroundStyle(ink)
            .fixedSize(horizontal: false, vertical: true)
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
                detail: String(localized: "Manage or cancel in two taps, no questions asked."),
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
        .padding(.horizontal, compact ? 13 : 18)
        .padding(.vertical, compact ? 9 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardSurface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(subtleBorder, lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.05), radius: 14, x: 0, y: 6)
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
        let iconSize: CGFloat = compact ? 28 : 34
        return HStack(alignment: .top, spacing: compact ? 11 : 13) {
            VStack(spacing: 0) {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [color.opacity(0.88), color],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: iconSize, height: iconSize)
                        .shadow(color: color.opacity(0.32), radius: 6, x: 0, y: 3)

                    Image(systemName: icon)
                        .font(.system(size: compact ? 12.5 : 14.5, weight: .bold))
                        .foregroundStyle(.white)
                }
                if !isLast, let nextColor {
                    Rectangle()
                        .fill(LinearGradient(colors: [color.opacity(0.55), nextColor.opacity(0.55)], startPoint: .top, endPoint: .bottom))
                        .frame(width: 3)
                        .frame(minHeight: compact ? 12 : 18, maxHeight: .infinity)
                        .padding(.vertical, 3)
                }
            }
            .frame(width: iconSize)

            VStack(alignment: .leading, spacing: compact ? 1 : 2) {
                Text(title)
                    .font(.system(size: compact ? 14 : 16, weight: .bold, design: .rounded))
                    .foregroundStyle(ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(.system(size: compact ? 12 : 13.5, weight: .medium, design: .rounded))
                    .foregroundStyle(mutedInk)
                    .lineSpacing(1.2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, isLast ? 0 : (compact ? 6 : 13))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func valueHighlightsCard(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 14) {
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
        .padding(.horizontal, compact ? 14 : 18)
        .padding(.vertical, compact ? 13 : 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardSurface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(subtleBorder, lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.05), radius: 14, x: 0, y: 6)
    }

    private func valueRow(icon: String, color: Color, text: String, compact: Bool) -> some View {
        HStack(spacing: 13) {
            ZStack {
                Circle()
                    .fill(color.opacity(0.14))
                    .frame(width: compact ? 32 : 36, height: compact ? 32 : 36)
                Image(systemName: icon)
                    .font(.system(size: compact ? 14.5 : 16.5, weight: .semibold))
                    .foregroundStyle(color)
            }
            Text(text)
                .font(.system(size: compact ? 14.5 : 16, weight: .semibold, design: .rounded))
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
            .frame(height: compact ? 108 : 126)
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
            .frame(height: compact ? 108 : 126)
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
            VStack(alignment: .leading, spacing: compact ? 4 : 7) {
                HStack(alignment: .center) {
                    Text(option.isYearly ? String(localized: "Yearly") : String(localized: "Monthly"))
                        .font(.system(size: compact ? 14.5 : 16, weight: .bold, design: .rounded))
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

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(option.periodPriceText)
                        .font(.system(size: compact ? 17.5 : 20.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)

                    Text(option.dailyPriceText)
                        .font(.system(size: compact ? 12 : 13, weight: .semibold, design: .rounded))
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
                        .padding(.vertical, compact ? 2.5 : 3.5)
                        .background(emerald.opacity(0.13), in: Capsule())
                } else if hasAnyTrial {
                    Text(" ")
                        .font(.system(size: 11.5, weight: .bold, design: .rounded))
                        .padding(.vertical, compact ? 2.5 : 3.5)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, compact ? 12 : 14)
            .padding(.top, compact ? 13 : 16)
            .padding(.bottom, compact ? 9 : 13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if isSelected {
                    shape.fill(
                        LinearGradient(
                            colors: [
                                Color.white,
                                option.isYearly ? emerald.opacity(0.055) : Color.white
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                } else {
                    shape.fill(Color.white.opacity(0.78))
                }
            }
            .overlay {
                shape.strokeBorder(isSelected ? ink : subtleBorder, lineWidth: isSelected ? 2.4 : 1)
            }
            .shadow(color: Color.black.opacity(isSelected ? 0.08 : 0.02), radius: isSelected ? 14 : 6, x: 0, y: 5)
            .overlay(alignment: .topLeading) {
                if option.isYearly, let savings = option.savingsPercent {
                    Text(String(localized: "Save \((Double(savings) / 100).formatted(.percent))"))
                        .font(.system(size: 11.5, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            Capsule().fill(
                                isSelected
                                ? LinearGradient(colors: [ink, Color(white: 0.18)], startPoint: .leading, endPoint: .trailing)
                                : LinearGradient(colors: [Color(white: 0.36), Color(white: 0.36)], startPoint: .leading, endPoint: .trailing)
                            )
                        )
                        .shadow(color: Color.black.opacity(0.16), radius: 5, x: 0, y: 2)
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
                .font(.system(size: compact ? 13.5 : 15, weight: .semibold))
                .foregroundStyle(emerald)
            Text(isTrial ? String(localized: "No payment due now") : String(localized: "Cancel anytime"))
                .font(.system(size: compact ? 13 : 14, weight: .semibold, design: .rounded))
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
                        .font(.system(size: compact ? 17 : 18.5, weight: .bold, design: .rounded))
                        .tracking(-0.2)
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.8)
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            .frame(height: compact ? 50 : 56)
            .background {
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [Color(white: 0.14), Color(white: 0.04)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            }
            .overlay {
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.24), Color.white.opacity(0.03)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
            }
            .shadow(color: Color.black.opacity(0.22), radius: 14, x: 0, y: 7)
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
        VStack(spacing: compact ? 1 : 3) {
            if selectedOption == nil {
                Text("You can close this screen and keep using your journal.")
                    .multilineTextAlignment(.center)
                    .font(.system(size: 13.5, weight: .medium, design: .rounded))
                    .foregroundStyle(ink.opacity(0.8))
            }

            Text(billingDisclosureText)
                .font(.system(size: compact ? 11.5 : 12.5, weight: .medium, design: .rounded))
                .foregroundStyle(mutedInk)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Button {
                    openURL(Self.termsURL)
                } label: {
                    Text("Terms")
                        .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold, design: .rounded))
                        .frame(minWidth: 44, minHeight: compact ? 24 : 30)
                }
                .buttonStyle(.plain)

                Text("·")
                    .font(.system(size: 12, weight: .bold))

                Button {
                    openURL(Self.privacyURL)
                } label: {
                    Text("Privacy")
                        .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold, design: .rounded))
                        .frame(minWidth: 44, minHeight: compact ? 24 : 30)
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

// MARK: - Viewfinder Bracket Shape

private struct PaywallViewfinderShape: Shape {
    let cornerLength: CGFloat
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let l = min(cornerLength, min(rect.width, rect.height) / 3)
        let r = min(cornerRadius, l * 0.65)

        // Top-left
        p.move(to: CGPoint(x: rect.minX, y: rect.minY + l))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + l, y: rect.minY))

        // Top-right
        p.move(to: CGPoint(x: rect.maxX - l, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + r), control: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + l))

        // Bottom-right
        p.move(to: CGPoint(x: rect.maxX, y: rect.maxY - l))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - l, y: rect.maxY))

        // Bottom-left
        p.move(to: CGPoint(x: rect.minX + l, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - r), control: CGPoint(x: rect.minX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - l))

        return p
    }
}
