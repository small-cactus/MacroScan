import StoreKit
import SwiftUI

// Keep diffuse surfaces below the peak reserved for small, bright details.
// SwiftUI maps the annotated linear whites to the display's available headroom.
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

enum PaywallDesign: Equatable {
    case feature, introduction, scanLimit

    init(placement: String) {
        switch placement {
        case "feature-showcase", "mode-limit": self = .feature
        case "last-scan", "no-scans-fortune": self = .scanLimit
        default: self = .introduction
        }
    }
}

extension PlanOption {
    // An introductory period starts at purchase, independently of first-day access.
    var freePeriod: DateComponents? {
        guard isTrialEligible, let offer = product.subscription?.introductoryOffer else { return nil }
        let n = offer.period.value * offer.periodCount
        switch offer.period.unit {
        case .day: return DateComponents(day: n)
        case .week: return DateComponents(day: n * 7)
        case .month: return DateComponents(month: n)
        case .year: return DateComponents(year: n)
        @unknown default: return nil
        }
    }

    var freeWeek: Bool { freePeriod?.day == 7 }

    func firstPayment(from now: Date, calendar: Calendar = .current) -> Date? {
        guard let freePeriod else { return nil }
        return calendar.date(byAdding: freePeriod, to: now)
    }

    var zero: String { Decimal.zero.formatted(product.priceFormatStyle.precision(.fractionLength(0))) }
}

struct PaywallView: View {
    @EnvironmentObject private var subscription: SubscriptionManager
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric private var typeScale: CGFloat = 1
    @State private var selectedID: String?
    @State private var showingPlans = false
    @State private var now = Date()

    private static let termsURL = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    private static let privacyURL = URL(string: "https://macroscan-service.antmannacho.workers.dev/privacy")!
    private var design: PaywallDesign { PaywallDesign(placement: subscription.paywallPlacement) }
    private var busy: Bool { subscription.isPurchasing || subscription.isRestoring }
    private var selected: PlanOption? {
        subscription.options.first { $0.id == selectedID }
            ?? subscription.options.first(where: \.isTrialEligible) ?? subscription.options.first
    }

    private var other: PlanOption? { subscription.options.first { $0.id != selected?.id } }
    private var isIntro: Bool { design == .introduction }
    private var isLimit: Bool { design == .scanLimit }
    private let ink = Color(red: 0.067, green: 0.067, blue: 0.075)
    private let muted = Color(white: 0.34)

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            let scale = min(width / 402, height / 874, 1.15)
            let compact = textSize.isAccessibilitySize
            let bottom = height < 700 ? 10 : (isLimit ? 31 : 34) * scale
            let top = max(geo.safeAreaInsets.top, 60 * scale)
            let inset = isLimit ? max(top, height - 674 * scale) : 0
            ZStack(alignment: .top) {
                if isLimit {
                    Color.black.opacity(0.31)
                } else if !isIntro {
                    LinearGradient(colors: [Color(red: 1, green: 0.969, blue: 0.922), .white],
                                   startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.73))
                } else {
                    Color.white
                }
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        switch design {
                        case .feature:
                            featureContent(scale, top: top)
                        case .introduction:
                            introductionContent(scale, width: width, compact: compact)
                        case .scanLimit:
                            limitContent(scale)
                        }
                        Spacer(minLength: 12 * scale)
                        checkout(scale)
                            .padding(.horizontal, 22 * scale)
                            .padding(.bottom, max(bottom, geo.safeAreaInsets.bottom))
                    }
                    .frame(maxWidth: .infinity, minHeight: height - inset)
                    .overlay(alignment: .top) {
                        header(scale).padding(.top, isLimit ? 18 * scale : top)
                    }
                    .background {
                        if isLimit {
                            LinearGradient(colors: [.white, Color(red: 1, green: 0.98, blue: 0.953), .white],
                                           startPoint: .top, endPoint: .bottom)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .clipShape(OfferTopCorners(radius: isLimit ? 43 * scale : 0))
                .padding(.top, inset)
            }
            .frame(width: width, height: height)
        }
        .ignoresSafeArea()
        .foregroundStyle(ink)
        .buttonStyle(.plain)
        .multilineTextAlignment(.center)
        .environment(\.colorScheme, .light)
        .preferredColorScheme(isIntro ? .dark : isLimit ? nil : .light)
        .presentationBackground(.clear)
        .interactiveDismissDisabled(busy)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in now = Date() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in now = Date() }
        .onChange(of: subscription.options.isEmpty) { if $0 { showingPlans = false } }
        .sheet(isPresented: $showingPlans) { planSheet }
        .alert("MacroScan", isPresented: Binding(
            get: { subscription.alertMessage != nil },
            set: { if !$0 { subscription.alertMessage = nil } }
        )) {
            Button("OK", role: .cancel) { subscription.alertMessage = nil }
        } message: { Text(subscription.alertMessage ?? "") }
    }

    private func header(_ s: CGFloat) -> some View {
        ZStack(alignment: isLimit ? .trailing : .leading) {
            if !isLimit {
                HStack(spacing: 8 * s) {
                    Image("MacroScanIcon").renderingMode(.template).resizable()
                        .frame(width: 33 * s, height: 33 * s).offset(y: -2).accessibilityHidden(true)
                    Text(verbatim: "macroscan").roundedFont(25 * s, weight: .heavy).tracking(-s)
                }
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            }
            Button {
                Haptics.selection()
                subscription.dismissPaywall()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15 * s, weight: .bold))
                    .frame(width: max(36, (isLimit ? 40 : 44) * s), height: max(36, (isLimit ? 40 : 44) * s))
                    .background(Color.black.opacity(isIntro ? 0.28 : 0.055), in: Circle())
                    .frame(minWidth: 44, minHeight: 44)
            }
            .disabled(busy)
            .accessibilityIdentifier("offer.close")
            .accessibilityLabel("Close paywall")
        }
        .foregroundStyle(isIntro ? .white : ink)
        .frame(maxWidth: .infinity, alignment: isLimit ? .trailing : .leading)
        .padding(.horizontal, 17 * s)
        .frame(height: max(44, 46 * s))
    }

    private func title(_ headline: String, _ detail: String, scale s: CGFloat) -> some View {
        VStack(spacing: 10 * s) {
            Text(headline)
                .roundedFont((design == .feature ? 37 : 35) * s * min(1.3, typeScale), weight: .heavy)
                .tracking(-1.1 * s)
                .minimumScaleFactor(0.84)
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .font(.system(size: (isLimit ? 16.5 : 17) * typeScale * max(s, 0.92), weight: .medium, design: isLimit ? .rounded : .default))
                .tracking(-0.35 * s)
                .lineSpacing(1.5)
                .foregroundStyle(muted)
                .frame(maxWidth: (isLimit ? 276 : design == .feature ? 204 : 245) * max(s, 0.94))
        }
        .padding(.horizontal, 15 * s)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func featureContent(_ s: CGFloat, top: CGFloat) -> some View {
        VStack(spacing: 0) {
            title(String(localized: "Sharing a plate?"), String(localized: "Circle your portion to see its calories and macros."), scale: s)
                .padding(.top, top + (s < 0.83 ? 54 : 65) * s)
            PortionDemo(scale: s).padding(.top, 15 * s)
        }
    }

    private func introductionContent(_ s: CGFloat, width: CGFloat, compact: Bool) -> some View {
        let height = (compact ? 265 : 350) * s
        let payment = selected?.firstPayment(from: now)
        let headline = selected?.freeWeek == true ? String(localized: "Your first week is free.")
            : selected?.trialPillText ?? String(localized: "Scan without limits.")
        return VStack(spacing: 0) {
            MealGallery(width: width, height: height + 45 * s, scale: s)
                .frame(height: height + 45 * s).clipped().accessibilityHidden(true)
            VStack(spacing: 0) {
                title(headline, String(localized: "Check calories and macros with a photo, barcode or description."), scale: s)
                if let plan = selected {
                    VStack(spacing: 0) {
                        if let date = payment {
                            scheduleRow("viewfinder", String(localized: "Today"), String(localized: "Unlimited scans"), plan.zero, first: true, s)
                            scheduleRow("creditcard", date.formatted(.dateTime.month(.abbreviated).day()),
                                        String(localized: "First payment"), plan.periodPriceText, first: false, s)
                        } else {
                            scheduleRow("lasso", String(localized: "Circle to Scan"), String(localized: "Log just the part you ate"), "", first: true, s)
                            scheduleRow("creditcard", String(localized: "Starting today"), String(localized: "Full access"),
                                        plan.periodPriceText, first: false, s)
                        }
                    }
                    .padding(.horizontal, 29 * s).padding(.top, (compact ? 15 : 30) * s)
                }
            }
            .padding(.top, 31 * s)
            .frame(maxWidth: .infinity)
            .background(.white, in: RoundedRectangle(cornerRadius: 37 * s, style: .circular))
            .padding(.top, -45 * s)
        }
    }

    private func scheduleRow(_ symbol: String, _ label: String, _ caption: String, _ price: String, first: Bool, _ s: CGFloat) -> some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3)) : AnyLayout(HStackLayout(spacing: 6))
        return HStack(spacing: 13 * s) {
            Image(systemName: symbol).font(.system(size: 18 * s, weight: .semibold))
                .overlay {
                    if symbol == "viewfinder" { Circle().stroke(lineWidth: 1.5 * s).frame(width: 6 * s, height: 6 * s) }
                }
                .foregroundStyle(first ? Color(red: 0.71, green: 0.34, blue: 0) : ink)
                .frame(width: 40 * s, height: 40 * s)
                .background(first ? Color(red: 1, green: 0.945, blue: 0.86) : Color(white: 0.94), in: Circle())
                .background {
                    if first { Rectangle().fill(Color(red: 0.92, green: 0.87, blue: 0.82)).frame(width: 2, height: 40 * s).offset(y: 35 * s) }
                }
                .accessibilityHidden(true)
            layout {
                VStack(alignment: .leading, spacing: 1) {
                    Text(label).roundedFont(18 * s * typeScale, weight: .bold)
                    Text(caption).font(.system(size: 14 * max(0.94, s) * typeScale)).foregroundStyle(muted)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if !price.isEmpty {
                    Text(price).roundedFont(21 * s * typeScale, weight: .heavy).tracking(-0.6)
                        .minimumScaleFactor(0.72).layoutPriority(1)
                }
            }
        }
        .multilineTextAlignment(.leading)
        .frame(minHeight: 70 * s)
        .accessibilityElement(children: .combine)
    }

    private func limitContent(_ s: CGFloat) -> some View {
        let detail = subscription.isPlus ? String(localized: "You’ve reached your scan limit for today.")
            : String(localized: "You’ve used your 3 free scans.\nGet unlimited scans in every mode.")
        return VStack(spacing: 24 * s) {
            HStack(spacing: -24 * s) {
                ForEach([1, 4, 3], id: \.self) { index in
                    let size = (index == 4 ? 147.0 : 118.0) * s
                    Image("OfferMeal\(index)").resizable().scaledToFill()
                        .frame(width: size, height: size)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(.white, lineWidth: 3 * s))
                        .shadow(color: Color.brown.opacity(0.19), radius: 9 * s, y: 10 * s)
                        .zIndex(index == 4 ? 1 : 0)
                }
            }
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityHidden(true)
            title(String(localized: "Keep scanning today."), detail, scale: s)
        }
        .padding(.top, max(47, 60 * s))
    }

    // MARK: - Purchase controls

    private func purchaseTitle(_ plan: PlanOption) -> String {
        if plan.freeWeek {
            switch design {
            case .feature: return String(localized: "Try free for 7 days")
            case .introduction: return String(localized: "Start my trial")
            case .scanLimit: return String(localized: "Start my 7-day free trial")
            }
        }
        if let trial = plan.trialPillText { return trial }
        if isLimit { return String(localized: "Subscribe for \(plan.periodPriceText)") }
        return plan.isYearly ? String(localized: "Subscribe yearly") : String(localized: "Subscribe monthly")
    }

    private func disclosure(_ plan: PlanOption) -> String {
        if isLimit {
            if plan.freeWeek {
                return String(localized: "Free for 7 days, then auto-renews at \(plan.periodPriceText). Cancel anytime in Settings.")
            }
            if let trial = plan.trialDuration {
                return String(localized: "Free for \(trial), then auto-renews at \(plan.periodPriceText). Cancel anytime.")
            }
            return String(localized: "Auto-renews at \(plan.periodPriceText). Cancel anytime in Settings.")
        }
        return plan.isTrialEligible
            ? String(localized: "Auto-renews. Cancel at least 24 hours before the trial ends to avoid a charge.")
            : String(localized: "Renews automatically until canceled in Settings.")
    }

    @ViewBuilder private func pricing(_ plan: PlanOption, _ s: CGFloat) -> some View {
        if isLimit {
            VStack(spacing: 4 * s) {
                Text(plan.periodPriceText).roundedFont(24 * s * typeScale, weight: .heavy).tracking(-0.7).foregroundStyle(ink)
                if plan.freeWeek && plan.isYearly {
                    Text("7 days free, then billed yearly")
                } else if let trial = plan.trialPillText {
                    Text(trial)
                } else if plan.isYearly, let savings = plan.savingsPercent {
                    Text("Save \((Double(savings) / 100).formatted(.percent)) vs. paying monthly")
                } else {
                    Text(plan.isYearly ? String(localized: "Starting today") : String(localized: "Billed monthly starting today"))
                }
            }
            .roundedFont(15 * s * typeScale, weight: .medium)
            .foregroundStyle(muted)
            .frame(minHeight: 68 * s, alignment: .bottom)

            if let other {
                Button {
                    choose(other)
                } label: {
                    HStack(spacing: 6) {
                        Text(other.freeWeek
                             ? String(localized: "Or choose 7 days free, then \(other.periodPriceText)")
                             : String(localized: "Or choose \(other.periodPriceText)"))
                        Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                    }
                    .foregroundStyle(muted)
                    .roundedFont(15 * s * typeScale, weight: .semibold)
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(busy)
                .accessibilityIdentifier("offer.alternate")
            }
        } else if !isIntro {
            let price = Text(plan.periodPriceText)
                .font(.system(size: 24 * s * typeScale, weight: .heavy, design: .rounded))
                .foregroundColor(ink)
            Group {
                if plan.isTrialEligible {
                    Text("\(price) after trial").foregroundStyle(muted)
                } else {
                    price
                }
            }
            .roundedFont(16 * s * typeScale, weight: .medium)
            .tracking(-0.45)
        }
    }

    private func checkout(_ s: CGFloat) -> some View {
        VStack(spacing: 0) {
            if let plan = selected {
                pricing(plan, s)
                    .padding(.bottom, (isIntro ? 0 : isLimit ? 12 : 20) * s)
                Button {
                    Haptics.impact()
                    Task { await subscription.purchase(plan) }
                } label: {
                    Group {
                        if subscription.isPurchasing {
                            ProgressView().tint(.white)
                        } else {
                            Text(purchaseTitle(plan)).padding(.horizontal, 16)
                        }
                    }
                    .roundedFont(20 * max(s, 0.9) * typeScale, weight: .bold)
                    .tracking(-0.45)
                    .foregroundStyle(PaywallButtonLight.highlight)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, minHeight: max(50, (isLimit ? 60 : 62) * s))
                    .background(ink, in: Capsule())
                }
                .accessibilityIdentifier("offer.purchase")
                .disabled(busy || subscription.isUnlimited)
                .opacity(subscription.isUnlimited || subscription.isRestoring ? 0.55 : 1)
                Text(disclosure(plan))
                    .font(.system(size: 13 * max(s, 0.96) * typeScale))
                    .tracking(-0.2).lineSpacing(1.4).foregroundStyle(muted)
                    .frame(maxWidth: (isLimit ? 317 : 250) * max(s, 0.98), minHeight: 34 * s)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 11 * s)
            } else if subscription.isLoadingOffers {
                ProgressView("Loading plans…").padding()
            } else {
                Text("Unable to load App Store plans").font(.headline)
                Button("Try Again") { Task { await subscription.loadOffers() } }
                    .frame(minHeight: 44)
            }
            ViewThatFits(in: .horizontal) {
                if !textSize.isAccessibilitySize {
                    HStack(spacing: isLimit ? 14 * s : 4) {
                        if !isLimit && selected != nil {
                            plansLink.fixedSize()
                            Spacer(minLength: 0)
                        }
                        restoreLink.fixedSize()
                        if !isLimit { Spacer(minLength: 0) }
                        termsLink.fixedSize()
                        if !isLimit { Spacer(minLength: 0) }
                        privacyLink.fixedSize()
                    }
                    VStack(spacing: 0) {
                        HStack(spacing: 20) {
                            if !isLimit && selected != nil { plansLink.fixedSize() }
                            restoreLink.fixedSize()
                        }
                        HStack(spacing: 20) {
                            termsLink.fixedSize()
                            privacyLink.fixedSize()
                        }
                    }.fixedSize()
                }
                VStack(spacing: 0) {
                    if !isLimit && selected != nil { plansLink }
                    restoreLink
                    termsLink
                    privacyLink
                }
            }
            .foregroundStyle(muted).roundedFont(13.5 * max(s, 0.95) * typeScale, weight: .semibold)
            .padding(.top, 4)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var plansLink: some View {
        Button {
            Haptics.selection()
            showingPlans = true
        } label: {
            Text("View all plans").foregroundStyle(ink).fontWeight(.bold).frame(minHeight: 44)
        }
        .accessibilityIdentifier("offer.plans")
        .disabled(busy)
    }

    private var restoreLink: some View {
        Button {
            Haptics.selection()
            Task { await subscription.restore() }
        } label: {
            Text(subscription.isRestoring ? String(localized: "Restoring…")
                 : isLimit ? String(localized: "Restore purchases") : String(localized: "Restore"))
                .frame(minWidth: 44, minHeight: 44)
        }.disabled(busy)
    }

    private var termsLink: some View {
        Button { openURL(Self.termsURL) } label: { Text("Terms").frame(minWidth: 44, minHeight: 44) }
    }

    private var privacyLink: some View {
        Button { openURL(Self.privacyURL) } label: { Text("Privacy").frame(minWidth: 44, minHeight: 44) }
    }

    private func choose(_ plan: PlanOption) {
        guard !busy else { return }
        Haptics.selection()
        selectedID = plan.id
        showingPlans = false
    }

    private var planSheet: some View {
        ScrollView {
            VStack(spacing: 12) {
                ZStack(alignment: .trailing) {
                    Text("Choose a plan").roundedFont(24 * typeScale, weight: .bold)
                        .padding(.horizontal, 45).frame(maxWidth: .infinity)
                    Button { showingPlans = false } label: {
                        Image(systemName: "xmark").font(.system(size: 15, weight: .bold))
                            .frame(width: 44, height: 44).background(Color(white: 0.94), in: Circle())
                    }.accessibilityLabel("Close")
                }
                .padding(.bottom, 8)
                ForEach(subscription.options.sorted { $0.isYearly && !$1.isYearly }) { plan in
                    let current = selected?.id == plan.id
                    Button { choose(plan) } label: {
                        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout(spacing: 10))
                        layout {
                            Image(systemName: current ? "checkmark.circle.fill" : "circle")
                                .font(.title2).foregroundStyle(current ? ink : .gray)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(plan.isYearly ? String(localized: "Annual") : String(localized: "Monthly"))
                                    .fontWeight(.bold)
                                Text(plan.freeWeek ? String(localized: "7 days free")
                                     : plan.trialPillText ?? String(localized: "Starts today"))
                                    .font(.subheadline).foregroundStyle(muted)
                            }
                            if !textSize.isAccessibilitySize { Spacer(minLength: 0) }
                            Text(plan.periodPriceText).fontWeight(.bold)
                        }
                        .multilineTextAlignment(.leading)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .frame(maxWidth: .infinity, minHeight: 70)
                        .background(current ? Color.white : Color(white: 0.96), in: RoundedRectangle(cornerRadius: 21))
                        .overlay(RoundedRectangle(cornerRadius: 21).strokeBorder(ink, lineWidth: current ? 2 : 0))
                    }
                    .accessibilityAddTraits(current ? .isSelected : [])
                    .accessibilityIdentifier("offer.\(plan.isYearly ? "year" : "month")")
                }
            }.padding(22)
        }
        .scrollBounceBehavior(.basedOnSize)
        .foregroundStyle(ink).fontDesign(.rounded).buttonStyle(.plain)
        .presentationDetents(textSize.isAccessibilitySize ? [.large] : [.height(292), .large])
        .presentationCornerRadius(36)
        .presentationDragIndicator(.hidden)
        .preferredColorScheme(.light)
    }
}

private struct OfferTopCorners: Shape {
    let radius: CGFloat
    func path(in rect: CGRect) -> Path {
        Path(UIBezierPath(roundedRect: rect, byRoundingCorners: [.topLeft, .topRight],
                          cornerRadii: CGSize(width: radius, height: radius)).cgPath)
    }
}

private struct MealGallery: View {
    let width: CGFloat
    let height: CGFloat
    let scale: CGFloat
    private let images = ["OfferMeal6", "OfferMeal1", "OfferMeal7", "OfferMeal5", "OfferMeal3",
                          "OfferMeal2", "CarouselSteak", "OfferMeal4", "CarouselPasta"]
    var body: some View {
        let s = max(width / 402, scale)
        let side = 190 * s
        ZStack {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: 6 * s), count: 3), spacing: 6 * s) {
                ForEach(images, id: \.self) { image in
                    Image(image).resizable().scaledToFill().frame(width: side, height: side)
                        .clipShape(RoundedRectangle(cornerRadius: 5 * s))
                }
            }
            .frame(width: 582 * s, height: 582 * s)
            .rotationEffect(.degrees(-10)).offset(x: s, y: 201 * scale - height / 2)
            LinearGradient(stops: [.init(color: .black.opacity(0.67), location: 0),
                                   .init(color: .black.opacity(0.38), location: 0.24),
                                   .init(color: .clear, location: 0.52)], startPoint: .top, endPoint: .bottom).frame(width: width, height: height)
        }
        .frame(width: width, height: height)
        .environment(\.layoutDirection, .leftToRight)
    }
}

// A reference-space template keeps drawing, hit testing and labels aligned with
// the three tacos regardless of device width. No camera, network or quota use.
struct TacoSelection {
    static let centers: [CGFloat] = [104, 200, 298]
    let path: Path
    let indices: [Int]

    static let example = TacoSelection(path: Path { p in
        p.move(to: CGPoint(x: 182, y: 108))
        p.addCurve(to: CGPoint(x: 38, y: 188), control1: CGPoint(x: 118, y: 94), control2: CGPoint(x: 44, y: 109))
        p.addCurve(to: CGPoint(x: 143, y: 293), control1: CGPoint(x: 32, y: 257), control2: CGPoint(x: 73, y: 295))
        p.addCurve(to: CGPoint(x: 247, y: 233), control1: CGPoint(x: 223, y: 296), control2: CGPoint(x: 243, y: 296))
        p.addCurve(to: CGPoint(x: 211, y: 108), control1: CGPoint(x: 251, y: 183), control2: CGPoint(x: 256, y: 113))
        p.addQuadCurve(to: CGPoint(x: 157, y: 109), control: CGPoint(x: 185, y: 104))
    }, indices: [0, 1])

    fileprivate static func preset(_ indices: [Int]) -> Self {
        guard let first = indices.first, let last = indices.last else { return .example }
        let start = centers[first]
        let end = centers[last]
        let rect = CGRect(x: start - 51, y: 109, width: end - start + 102, height: 183)
        return Self(path: Path(roundedRect: rect, cornerRadius: 51), indices: indices)
    }

    static func drawn(_ points: [CGPoint]) -> Self? {
        guard let start = points.first else { return nil }
        if points.allSatisfy({ hypot($0.x - start.x, $0.y - start.y) < 10 }) {
            guard let index = centers.firstIndex(where: { abs($0 - start.x) < 51 && abs(200 - start.y) < 90 }) else { return nil }
            return preset([index])
        }
        var path = Path()
        path.addLines(points)
        path.closeSubpath()
        let indices = centers.indices.filter { i in
            [160, 200, 240].filter { path.contains(CGPoint(x: centers[i], y: $0), eoFill: true) }.count >= 2
        }
        return indices.isEmpty ? nil : Self(path: path, indices: indices)
    }

    var labelX: CGFloat {
        let center = indices.map { Self.centers[$0] }.reduce(0, +) / CGFloat(indices.count)
        return min(259, max(143, center - 9))
    }
}

private struct PortionDemo: View {
    let scale: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection = TacoSelection.example
    @State private var points: [CGPoint] = []
    @GestureState private var drawing = false
    @State private var progress: CGFloat = 0
    @State private var replay = 0
    @State private var changed = false
    @State private var missed = false

    private var countLabel: String {
        switch selection.indices.count {
        case 1: return String(localized: "1 taco")
        case 2: return String(localized: "2 tacos")
        default: return String(localized: "3 tacos")
        }
    }

    private func apply(_ value: TacoSelection?) {
        guard let value else { missed = true; return }
        missed = false
        changed = true
        progress = 1
        selection = value
        Haptics.selection()
    }

    private var draw: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($drawing) { _, active, _ in active = true }
            .onChanged { value in
                let next = CGPoint(x: value.location.x / scale + 34, y: value.location.y / scale + 35)
                if let previous = points.last, hypot(next.x - previous.x, next.y - previous.y) < 2 { return }
                points.append(next)
            }
            .onEnded { value in
                let start = CGPoint(x: value.startLocation.x / scale + 34, y: value.startLocation.y / scale + 35)
                apply(TacoSelection.drawn(points.isEmpty ? [start] : points))
                points.removeAll(keepingCapacity: true)
            }
    }

    var body: some View {
        VStack(spacing: 10 * scale) {
            ZStack(alignment: .topLeading) {
                Image("SharedPlate").resizable()
                if points.isEmpty {
                    let stroke = selection.path.trim(from: 0, to: progress)
                    Path { path in
                        path.addRect(CGRect(x: 0, y: 0, width: 402, height: 402))
                        path.addPath(selection.path)
                    }
                    .fill(Color(red: 0.14, green: 0.086, blue: 0.02), style: FillStyle(eoFill: true))
                    .opacity(progress == 1 ? 0.19 : 0)
                    .animation(reduceMotion || progress == 0 ? nil : .easeOut(duration: 0.28).delay(0.4), value: progress)
                    stroke.stroke(.white, style: StrokeStyle(lineWidth: 5.4, lineCap: .round, lineJoin: .round))
                    stroke.stroke(Color(red: 0.14, green: 0.73, blue: 0.345),
                                  style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
                    Text(countLabel)
                        .roundedFont(15, weight: .bold)
                        .foregroundStyle(.white).padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Color.black.opacity(0.86), in: Capsule())
                        .shadow(color: .black.opacity(0.15), radius: 5, y: 3)
                        .position(x: selection.labelX, y: 77)
                        .opacity(progress == 1 ? 1 : 0)
                        .offset(y: progress == 1 ? 0 : 6)
                        .animation(reduceMotion || progress == 0 ? nil : .easeOut(duration: 0.28).delay(0.55), value: progress)
                } else {
                    Path { $0.addLines(points) }
                        .stroke(.white, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round, dash: [7, 5]))
                }
            }
            .frame(width: 402, height: 402)
            .offset(x: 1)
            .frame(width: 332, height: 332)
            .clipShape(Circle())
            .scaleEffect(scale)
            .frame(width: 332 * scale, height: 332 * scale)
            .shadow(color: .brown.opacity(0.18), radius: 9 * scale, y: 9 * scale)
            .contentShape(Circle())
            .highPriorityGesture(draw)
            .onChange(of: drawing) { active in
                if !active { points.removeAll(keepingCapacity: true) }
            }
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("offer.demo")
            .accessibilityLabel("Circle to Scan")
            .accessibilityValue(Text(countLabel))
            .accessibilityAdjustableAction { direction in
                let count = selection.indices.count + (direction == .increment ? 1 : -1)
                if (1...3).contains(count) { apply(.preset(Array(0..<count))) }
            }
            .task(id: replay) {
                guard !reduceMotion else { progress = 1; return }
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, !changed else { return }
                withAnimation(.timingCurve(0.36, 0.03, 0.31, 1, duration: 0.86)) { progress = 1 }
            }
            Button {
                Haptics.selection()
                changed = false
                missed = false
                selection = .example
                progress = reduceMotion ? 1 : 0
                replay += 1
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.counterclockwise")
                    Text(missed ? String(localized: "Circle a taco to select it")
                         : changed ? String(localized: "Reset") : String(localized: "Replay"))
                }
                .roundedFont(14 * scale, weight: .semibold)
                .frame(minWidth: 80, minHeight: 44)
                .foregroundStyle(Color(white: 0.33))
            }
        }
    }
}
