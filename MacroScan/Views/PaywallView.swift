import StoreKit
import SwiftUI
import UserNotifications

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
    case feature, introduction, scanLimit, firstMeal

    init(placement: String) {
        switch placement {
        case "feature-showcase": self = .feature
        case "first-meal": self = .firstMeal
        case "last-scan", "no-scans-fortune": self = .scanLimit
        default: self = .introduction
        }
    }
}

extension PlanOption {
    // A subscription trial starts only when the purchase is confirmed.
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

    var zero: String { Decimal.zero.formatted(product.priceFormatStyle) }
}

private struct OfferEntranceKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var offerEntered: Bool {
        get { self[OfferEntranceKey.self] }
        set { self[OfferEntranceKey.self] = newValue }
    }
}

// All rows read one presentation event. A StoreKit refresh, toggling a plan or
// returning from the plan picker must never run the entrance a second time.
private struct OfferReveal: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.offerEntered) private var entered
    let index: Int
    let artwork: Bool

    func body(content: Content) -> some View {
        let visible = reduced || entered
        content
            .blur(radius: visible || artwork ? 0 : 3.5)
            .opacity(visible ? 1 : 0)
            .offset(y: visible ? 0 : artwork ? 12 : 9)
            .animation(reduced ? nil : .timingCurve(0.22, 0.7, 0.25, 1, duration: 0.42)
                // Clear the underlying screen before the first line becomes legible.
                .delay(0.065 + Double(index) * 0.037), value: entered)
    }
}

private extension View {
    func offerReveal(_ index: Int, artwork: Bool = false) -> some View {
        modifier(OfferReveal(index: index, artwork: artwork))
    }
}

struct PaywallView: View {
    static let exitDuration: Double = 0.24
    private var showing: Bool { entered && subscription.paywallPresented }
    private var exit: Animation { .timingCurve(0.4, 0, 0.8, 0.6, duration: Self.exitDuration) }
    @EnvironmentObject private var journal: JournalStore
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var reminderOn = true
    @State private var blocked = false
    @State private var entered = false
    @State private var gallery: [UIImage] = []
    @State private var mealPhoto: UIImage?
    @State private var pendingMeal = false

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
            ?? subscription.options.first(where: \.isYearly) ?? subscription.options.first
    }

    private var firstMeal: Bool { design == .firstMeal }
    private var usesSheet: Bool { firstMeal || isLimit }
    private var plans: [PlanOption] { subscription.options.sorted { $0.isYearly && !$1.isYearly } }
    private var selectionMotion: Animation? { reduced ? nil : .spring(response: 0.33, dampingFraction: 0.83) }
    private var isIntro: Bool { design == .introduction }
    private var isLimit: Bool { design == .scanLimit }
    private let ink = Color(red: 0.067, green: 0.067, blue: 0.075)
    private let muted = Color(white: 0.34)

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            let scale = min(width / 402, height / 874, 1.15)
            let top = max(geo.safeAreaInsets.top, 61 * scale)
            let bottom = height < 700 ? 4 : max(geo.safeAreaInsets.bottom - 14, 20 * scale)
            // Text and 44-point controls stop shrinking before the rest of the artwork.
            let extra = max(0, 1 - scale) * (firstMeal ? 50 : 160)
            let room = (firstMeal ? 422 : 674) * scale + extra
            let inset = usesSheet ? max(top, height - room * min(1.65, max(1, typeScale))) : 0
            ZStack(alignment: .top) {
                if usesSheet {
                    Color.black.opacity(showing ? (firstMeal ? 0.32 : 0.28) : 0)
                        .animation(showing ? .easeOut(duration: reduced ? 0.15 : 0.32) : exit, value: showing)
                        .contentShape(Rectangle()).onTapGesture { dismiss() }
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
                            introductionContent(scale, width: width, compact: textSize.isAccessibilitySize || height < 730)
                        case .scanLimit:
                            limitContent(scale)
                        case .firstMeal:
                            firstMealContent(scale)
                        }
                        Spacer(minLength: (isLimit ? 36 : firstMeal ? 22 : isIntro ? 20 : 10) * scale)
                        checkout(isIntro ? min(1, scale * 0.92) : scale)
                            .padding(.horizontal, 22 * scale)
                            .padding(.bottom, bottom)
                    }
                    .frame(maxWidth: .infinity, minHeight: height - inset)
                    .overlay(alignment: .top) {
                        header(isIntro ? scale * 0.88 : scale).padding(.top, usesSheet ? 16 * scale : top)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .background {
                    if usesSheet {
                        LinearGradient(colors: [.white, firstMeal ? .white : Color(red: 1, green: 0.98, blue: 0.953), .white],
                                       startPoint: .top, endPoint: .bottom)
                    }
                }
                .clipShape(OfferTopCorners(radius: usesSheet ? (firstMeal ? 35 : 43) * scale : 0))
                .padding(.top, inset)
                // Keep Home's numbers behind solid paper for the entire handoff.
                // The content still reveals in sequence inside the moving sheet.
                .offset(y: showing ? 0 : usesSheet ? height - inset : (entered && !reduced ? 14 : 0))
                .animation(reduced && usesSheet ? nil : !showing ? exit : reduced ? .easeOut(duration: 0.15) :
                    .timingCurve(0.2, 0.78, 0.22, 1, duration: usesSheet ? 0.45 : 0.25), value: showing)
            }
            .frame(width: width, height: height)
            .opacity(usesSheet || showing ? 1 : 0)
            .animation(showing ? .easeOut(duration: 0.15) : exit, value: showing)
            .allowsHitTesting(showing)
        }
        .environment(\.offerEntered, entered)
        .ignoresSafeArea()
        .foregroundStyle(ink)
        .buttonStyle(ResponsivePress())
        .multilineTextAlignment(.center)
        .environment(\.colorScheme, .light)
        .preferredColorScheme(isIntro ? .dark : .light)
        .presentationBackground(.clear)
        .interactiveDismissDisabled(busy)
        .task {
            guard !entered else { return }
            LocalMetrics.offer(.shown, placement: subscription.paywallPlacement)
            mealPhoto = subscription.offerImage
            pendingMeal = subscription.hasPendingMeal
            Haptics.prepare()
            if isIntro {
                let tiles = await MealGallery.prepareTiles()
                guard !Task.isCancelled else { return }
                gallery = tiles
            }
            // Start after the modal's nonanimated installation transaction.
            await Task.yield()
            guard !Task.isCancelled else { return }
            entered = true
            Haptics.play(.offer)
        }
        .task(id: now) {
            guard isIntro else { return }
            blocked = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in now = Date() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in now = Date() }
        .onChange(of: subscription.options.isEmpty) { if $0 { showingPlans = false } }
        .sheet(isPresented: $showingPlans) { planSheet }
        .alert("MacroScan", isPresented: Binding(
            get: { subscription.paywallPresented && subscription.alertMessage != nil },
            set: { if !$0 { subscription.alertMessage = nil } }
        )) {
            Button("OK", role: .cancel) { subscription.alertMessage = nil }
        } message: { Text(subscription.alertMessage ?? "") }
    }

    private func dismiss() {
        guard !busy else { return }
        Haptics.play(.settle)
        subscription.dismissPaywall()
    }

    private func header(_ s: CGFloat) -> some View {
        ZStack(alignment: .trailing) {
            if !usesSheet {
                HStack(spacing: 8 * s) {
                    Image("MacroScanIcon").renderingMode(.template).resizable()
                        .frame(width: 33 * s, height: 33 * s).offset(y: -2).accessibilityHidden(true)
                    Text(verbatim: "macroscan").roundedFont(25 * s, weight: .heavy).tracking(-s)
                }
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            }
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 15 * s, weight: .bold))
                    .frame(width: max(36, (usesSheet ? 40 : 44) * s), height: max(36, (usesSheet ? 40 : 44) * s))
                    .background(isIntro ? Color(red: 0.286, green: 0.235, blue: 0.188) : Color.black.opacity(0.055), in: Circle())
                    .frame(minWidth: 44, minHeight: 44)
            }
            .disabled(busy)
            .accessibilityIdentifier("offer.close")
            .accessibilityLabel("Close paywall")
        }
        .foregroundStyle(isIntro ? .white : ink)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, 17 * s)
        .frame(height: max(44, 44 * s))
        .offerReveal(0)
    }

    private func title(_ headline: String, _ detail: String, scale s: CGFloat) -> some View {
        VStack(spacing: (isIntro ? 13 : 10) * s) {
            Text(headline)
                .roundedFont((design == .feature ? 37 : isIntro ? 30 : 35) * s * min(1.3, typeScale), weight: .heavy)
                .tracking((isIntro ? -0.8 : -1.1) * s)
                .minimumScaleFactor(0.84)
                .accessibilityAddTraits(.isHeader)
                .offerReveal(isIntro || isLimit ? 2 : 1)
            Text(detail)
                .font(.system(size: (isLimit ? 16.5 : isIntro ? 15.5 : 17) * typeScale * max(s, 0.92), weight: .medium, design: isLimit ? .rounded : .default))
                .tracking(-0.35 * s)
                .lineSpacing(1.5)
                .foregroundStyle(muted)
                .frame(maxWidth: (isLimit ? 349 : design == .feature ? 204 : 333) * max(s, 0.94))
                .offerReveal(isIntro || isLimit ? 3 : 2)
        }
        .padding(.horizontal, 15 * s)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func featureContent(_ s: CGFloat, top: CGFloat) -> some View {
        VStack(spacing: 0) {
            title(String(localized: "Sharing a plate?"), String(localized: "Circle your portion to see its calories and macros."), scale: s)
                .padding(.top, top + (s < 0.83 ? 54 : 65) * s)
            PortionDemo(scale: s, goals: journal.goals ?? .default)
                .padding(.top, 29 * s).offerReveal(3, artwork: true)
        }
    }

    private func introductionContent(_ s: CGFloat, width: CGFloat, compact: Bool) -> some View {
        let height = (textSize.isAccessibilitySize ? 225 : compact ? 276 : 306) * s
        let headline = selected?.freeWeek == true ? String(localized: "Your first week is free.")
            : selected?.trialPillText ?? String(localized: "Scan without limits.")
        let goal = journal.goals?.calories ?? 0
        let detail = goal > 0
            ? String(localized: "See how each meal fits your \(goal.formatted()) kcal plan\nwith a photo, barcode or description.")
            : String(localized: "Check calories and macros with a photo, barcode or description.")
        return VStack(spacing: 0) {
            MealGallery(width: width, height: height + 45 * s, scale: s, images: gallery)
                .frame(width: width, height: height + 45 * s).clipped().accessibilityHidden(true)
                .offerReveal(0, artwork: true)
            VStack(spacing: 0) {
                title(headline, detail, scale: s)
                if let plan = selected {
                    VStack(spacing: 0) {
                        if let date = plan.firstPayment(from: now) {
                            scheduleRow("viewfinder", String(localized: "Unlimited scans"), String(localized: "Today"), plan.zero, 0, s)
                            if let reminder = TrialReminder.date(before: date), reminder > now {
                                scheduleRow("bell", blocked ? String(localized: "Notifications off") : String(localized: "Reminder two days before"),
                                            reminder.formatted(.dateTime.month(.abbreviated).day()), "", 1, s)
                            }
                            scheduleRow("creditcard", String(localized: "First payment"),
                                        date.formatted(.dateTime.month(.abbreviated).day()), plan.periodPriceText, 2, s)
                        } else {
                            scheduleRow("viewfinder", String(localized: "Unlimited scans"), String(localized: "Fast, Accurate and Ultra Accurate"), "", 0, s)
                            scheduleRow("lasso", String(localized: "Circle to Scan"), String(localized: "Select just the part you ate"), "", 1, s)
                            scheduleRow("creditcard", String(localized: "Subscription starts"), String(localized: "Today"), plan.periodPriceText, 2, s)
                        }
                    }
                    .padding(.horizontal, 34 * s).padding(.top, (compact ? 20 : 31) * s)
                }
            }
            .padding(.top, (compact ? 26 : 34) * s)
            .frame(maxWidth: .infinity)
            .background(.white, in: RoundedRectangle(cornerRadius: 37 * s, style: .circular))
            .padding(.top, -45 * s)
        }
    }

    private func scheduleRow(_ symbol: String, _ label: String, _ caption: String, _ price: String, _ index: Int, _ s: CGFloat) -> some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3)) : AnyLayout(HStackLayout(spacing: 8 * s))
        let diameter = 34 * s
        return HStack(spacing: 14 * s) {
            Image(systemName: symbol).font(.system(size: 15 * s, weight: .medium))
                .overlay {
                    if symbol == "viewfinder" { Circle().stroke(lineWidth: 1.5 * s).frame(width: 6 * s, height: 6 * s) }
                }
                .foregroundStyle(index == 0 ? Color(red: 0.71, green: 0.34, blue: 0) : index == 1 ? .brown : ink)
                .frame(width: diameter, height: diameter)
                .background(index == 0 ? Color(red: 1, green: 0.945, blue: 0.86) : index == 1 ? Color(red: 0.965, green: 0.945, blue: 0.92) : Color(white: 0.94), in: Circle())
                .accessibilityHidden(true)
            layout {
                VStack(alignment: .leading, spacing: 3) {
                    Text(label).roundedFont(15.5 * max(0.94, s) * typeScale, weight: .bold).tracking(-0.3)
                    Text(caption).font(.system(size: 13 * max(1, s) * typeScale)).foregroundStyle(muted)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if symbol == "bell" {
                    Toggle(isOn: Binding(get: { reminderOn && !blocked }, set: {
                        reminderOn = $0
                        Haptics.play($0 ? .unfold : .settle)
                    })) { Text(label) }
                    .labelsHidden().tint(.green)
                    .accessibilityLabel(Text(label + ", " + caption))
                    .accessibilityIdentifier("offer.reminder")
                    .disabled(blocked || busy)
                } else if !price.isEmpty {
                    Text(price).roundedFont(18 * max(0.88, s) * typeScale, weight: .bold).tracking(-0.45)
                        .lineLimit(1).minimumScaleFactor(0.65).layoutPriority(1)
                }
            }
        }
        .multilineTextAlignment(.leading)
        .padding(.vertical, 3)
        .frame(minHeight: 65 * s)
        .background(alignment: .leading) {
            GeometryReader { proxy in
                let half = proxy.size.height / 2
                Rectangle().fill(Color(red: 0.92, green: 0.87, blue: 0.82))
                    .frame(width: 2, height: index == 1 ? 2 * half : half)
                    .padding(.leading, diameter / 2 - 1)
                    .padding(.top, index == 0 ? half : 0)
            }
        }
        .offerReveal(index + 4)
    }

    private func photo(_ s: CGFloat, diameter: CGFloat) -> some View {
        Group {
            if let mealPhoto { Image(uiImage: mealPhoto).resizable() }
            else { Image("PracticeBowl").resizable() }
        }
        .scaledToFill().frame(width: diameter * s, height: diameter * s)
        .clipShape(Circle()).accessibilityHidden(true)
    }

    private func limitContent(_ s: CGFloat) -> some View {
        let detail: String
        if subscription.typedOffer {
            detail = String(localized: "You’ve used your free checks for today.")
        } else if subscription.isPlus {
            detail = String(localized: "You’ve reached your scan limit for today.")
        } else if pendingMeal {
            detail = selected?.isTrialEligible == true
                ? String(localized: "You’ve used your 3 free scans.\nStart your trial to see this meal’s macros.")
                : String(localized: "You’ve used your 3 free scans.\nUnlock the calories and macros in this meal.")
        } else {
            detail = String(localized: "You’ve used your 3 free scans.\nGet unlimited scans in every mode.")
        }
        return VStack(spacing: 27 * s) {
            HStack(spacing: -24 * s) {
                ForEach([1, 4, 3], id: \.self) { index in
                    Group {
                        if index == 4 { photo(s, diameter: 152) }
                        else {
                            Image("OfferMeal\(index)").resizable().scaledToFill()
                                .frame(width: 118 * s, height: 118 * s).clipShape(Circle())
                        }
                    }
                    .overlay(Circle().stroke(.white, lineWidth: 3 * s))
                    .shadow(color: Color.brown.opacity(0.19), radius: 9 * s, y: 10 * s)
                    .zIndex(index == 4 ? 1 : 0)
                    .offerReveal(index == 4 ? 0 : 1, artwork: true)
                }
            }
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityHidden(true)
            title(subscription.typedOffer ? String(localized: "Keep logging today.") : String(localized: "Keep scanning today."), detail, scale: s)
        }
        .padding(.top, 42 * s)
    }

    private func firstMealContent(_ s: CGFloat) -> some View {
        VStack(spacing: 0) {
            photo(s, diameter: 112)
                .shadow(color: .brown.opacity(0.18), radius: 8 * s, y: 7 * s)
                .offerReveal(0, artwork: true)
            Text(subscription.typedOffer ? "Love your first log?" : "Love your first scan?" as LocalizedStringKey)
                .roundedFont(26 * s * typeScale, weight: .heavy).tracking(-0.72)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 23 * s).offerReveal(1)
            if let plan = selected {
                Group {
                    if plan.freeWeek {
                        let free = Text("7 days free").bold()
                        if subscription.typedOffer {
                            Text("Free for 7 days, then auto-renews at \(plan.periodPriceText). Cancel anytime in Settings.")
                        } else {
                            Text("Scan as much as you like for\n\(free), then \(plan.periodPriceText).")
                        }
                    } else if let duration = plan.trialDuration {
                        Text("Free for \(duration), then auto-renews at \(plan.periodPriceText). Cancel anytime.")
                    } else {
                        if subscription.typedOffer {
                            Text(verbatim: plan.periodPriceText)
                        } else {
                            Text("Scan as much as you like for \(plan.periodPriceText).")
                        }
                    }
                }
                .font(.system(size: 16 * max(0.95, s) * typeScale))
                .tracking(-0.24).foregroundStyle(muted).lineSpacing(1)
                .frame(maxWidth: 302 * s).fixedSize(horizontal: false, vertical: true)
                .padding(.top, 11 * s).offerReveal(2)
            }
        }
        .padding(.horizontal, 22 * s).padding(.top, 50 * s)
    }

    private func purchaseTitle(_ plan: PlanOption) -> String {
        if plan.isTrialEligible {
            if design == .feature {
                return plan.freeWeek ? String(localized: "Try free for 7 days") : plan.trialPillText ?? ""
            }
            return String(localized: "Continue for \(plan.zero)")
        }
        return plan.isYearly ? String(localized: "Subscribe Yearly") : String(localized: "Subscribe Monthly")
    }

    private func disclosure(_ plan: PlanOption) -> String {
        if plan.freeWeek {
            return String(localized: "Free for 7 days, then \(plan.periodPriceText).\nCancel anytime in Settings.")
        }
        if let duration = plan.trialDuration {
            return String(localized: "Free for \(duration), then auto-renews at \(plan.periodPriceText). Cancel anytime.")
        }
        return String(localized: "Auto-renews at \(plan.periodPriceText). Cancel anytime in Settings.")
    }

    private func planRow(_ plan: PlanOption, scale s: CGFloat) -> some View {
        let current = selected?.id == plan.id
        let gray = Color(red: 0.4, green: 0.4, blue: 0.43)
        let border = RoundedRectangle(cornerRadius: 20 * s, style: .circular)
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 8))
        return Button { choose(plan) } label: {
            layout {
                HStack(spacing: 13 * s) {
                    Image(systemName: current ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 23 * s, weight: .medium))
                        .foregroundStyle(current ? ink : Color(white: 0.77))
                        .scaleEffect(current ? 1 : 0.94)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(plan.isTrialEligible ? String(localized: "Free trial") :
                             plan.isYearly ? String(localized: "Yearly") : String(localized: "Monthly"))
                            .roundedFont(17 * s * typeScale, weight: .bold)
                        Text(plan.isYearly ? plan.periodPriceText : String(localized: "Billed monthly"))
                            .font(.system(size: 13.5 * s * typeScale, weight: .medium)).foregroundStyle(gray)
                    }
                    .multilineTextAlignment(.leading)
                    .minimumScaleFactor(0.84)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                let amount = Text(plan.monthlyPrice).font(.system(size: 25 * s * typeScale, weight: .heavy, design: .rounded))
                Text("\(amount)/month")
                    .font(.system(size: 15 * s * typeScale, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.66)
                    .overlay(alignment: .top) {
                        if let savings = plan.savingsPercent {
                            Text("SAVE \(savings)%")
                                .roundedFont(11.5 * s, weight: .heavy).tracking(0.1)
                                .foregroundStyle(.white).padding(.horizontal, 11 * s)
                                .frame(minHeight: 24 * s)
                                .background(current ? ink : gray, in: Capsule())
                                .fixedSize().offset(y: -29 * s)
                        }
                    }
                    .padding(.top, textSize.isAccessibilitySize && plan.savingsPercent != nil ? 26 : 0)
            }
            .tracking(-0.42)
            .foregroundStyle(current ? ink : gray)
            .padding(.horizontal, 17 * s).padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: max(56, 64 * s))
            .background {
                border.fill(current ? Color.white : Color(white: 0.948))
                    .overlay(border.strokeBorder(current ? ink : Color(white: 0.87), lineWidth: 2 * s))
            }
            .contentShape(border)
        }
        .disabled(busy)
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityIdentifier("offer.\(plan.isYearly ? "year" : "month")")
    }

    private func checkout(_ s: CGFloat) -> some View {
        VStack(spacing: 0) {
            if let plan = selected {
                if isLimit {
                    ForEach(Array(plans.enumerated()), id: \.element.id) { index, choice in
                        planRow(choice, scale: s)
                            .padding(.bottom, index == plans.count - 1 ? 16 * s : 10 * s)
                            .offerReveal(index + 4)
                    }
                } else if design == .feature {
                    HStack(alignment: .firstTextBaseline, spacing: 5 * s) {
                        Text(plan.periodPriceText).roundedFont(24 * s * typeScale, weight: .heavy).tracking(-0.75)
                        if plan.isTrialEligible {
                            Text("after trial").font(.system(size: 14 * s * typeScale, weight: .medium)).foregroundStyle(muted)
                        }
                    }
                    .padding(.bottom, 19 * s).offerReveal(5)
                }
                Button {
                    Haptics.impact()
                    Task { await subscription.purchase(plan, remindBeforeTrial: isIntro && reminderOn && !blocked) }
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
                    .frame(maxWidth: .infinity, minHeight: max(50, 62 * s))
                    .background(ink, in: Capsule())
                }
                .accessibilityIdentifier("offer.purchase")
                .disabled(busy || subscription.isUnlimited)
                .opacity(subscription.isUnlimited || subscription.isRestoring ? 0.55 : 1)
                .offerReveal(firstMeal ? 3 : 7)
                if !firstMeal {
                    Text(disclosure(plan))
                        .font(.system(size: 13 * max(s, 0.96) * typeScale))
                        .tracking(-0.2).lineSpacing(1.4).foregroundStyle(muted)
                        .frame(maxWidth: 330 * s, minHeight: 33 * s)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, (isIntro ? 15 : 11) * s).offerReveal(8)
                }
            } else if subscription.isLoadingOffers {
                ProgressView("Loading plans…").padding()
            } else {
                Text("Unable to load App Store plans").font(.headline)
                Button("Try Again") { Task { await subscription.loadOffers() } }
                    .frame(minHeight: 44)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 26 * s) {
                    restoreLink
                    termsLink
                    privacyLink
                    if !isLimit && selected != nil { plansLink }
                }.fixedSize()
                VStack(spacing: 0) {
                    HStack(spacing: 20) { restoreLink; termsLink; privacyLink }
                    if !isLimit && selected != nil { plansLink }
                }.fixedSize()
                VStack(spacing: 0) {
                    restoreLink
                    termsLink
                    privacyLink
                    if !isLimit && selected != nil { plansLink }
                }
            }
            .foregroundStyle(muted).font(.system(size: 13 * max(s, 0.95) * typeScale, weight: .medium))
            .padding(.top, firstMeal ? 9 * s : isIntro ? 5 * s : 0)
            .offerReveal(firstMeal ? 4 : 9)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var plansLink: some View {
        Button {
            Haptics.selection()
            showingPlans = true
        } label: {
            Text("View all plans").frame(minHeight: 44)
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
                 : String(localized: "Restore"))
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
        if selected?.id != plan.id { Haptics.play(.plan) }
        withAnimation(selectionMotion) { selectedID = plan.id }
        showingPlans = false
    }

    private func planDetail(_ plan: PlanOption) -> String {
        let trial = plan.freeWeek ? String(localized: "7 days free") : plan.trialPillText
        let details = plan.isYearly ? plan.savingsPercent.map { String(localized: "Save \($0)%") }
            : String(localized: "Billed monthly")
        return [trial, details].compactMap { $0 }.joined(separator: " · ")
    }

    private var planSheet: some View {
        ScrollView {
            VStack(spacing: 12) {
                ZStack(alignment: .trailing) {
                    Text("All plans").roundedFont(26 * typeScale, weight: .bold)
                        .padding(.horizontal, 45).frame(maxWidth: .infinity)
                    Button { showingPlans = false } label: {
                        Image(systemName: "xmark").font(.system(size: 15, weight: .bold))
                            .frame(width: 44, height: 44).background(Color(white: 0.94), in: Circle())
                    }.accessibilityLabel("Close")
                }
                .padding(.bottom, 8)
                ForEach(plans) { plan in
                    let current = selected?.id == plan.id
                    Button { choose(plan) } label: {
                        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout(spacing: 10))
                        layout {
                            Image(systemName: current ? "checkmark.circle.fill" : "circle")
                                .font(.title2).foregroundStyle(current ? ink : .gray)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(plan.isYearly ? String(localized: "Yearly") : String(localized: "Monthly"))
                                    .fontWeight(.bold)
                                let detail = planDetail(plan)
                                if !detail.isEmpty {
                                    Text(detail).font(.subheadline).foregroundStyle(current ? .brown : muted)
                                }
                            }
                            if !textSize.isAccessibilitySize { Spacer(minLength: 0) }
                            VStack(alignment: .trailing, spacing: 3) {
                                Text(plan.periodPriceText).fontWeight(.bold)
                                if plan.isYearly {
                                    Text("\(plan.monthlyPrice)/mo").font(.subheadline).foregroundStyle(muted)
                                }
                            }
                        }
                        .multilineTextAlignment(.leading)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .frame(maxWidth: .infinity, minHeight: 78)
                        .background(current ? Color(red: 0.985, green: 0.98, blue: 0.97) : .white, in: RoundedRectangle(cornerRadius: 21))
                        .overlay(RoundedRectangle(cornerRadius: 21).strokeBorder(current ? ink : Color(white: 0.87), lineWidth: current ? 2 : 1))
                    }
                    .accessibilityAddTraits(current ? .isSelected : [])
                    .accessibilityIdentifier("offer.\(plan.isYearly ? "year" : "month")")
                }
                if plans.count == 2 {
                    Text(subscription.typedOffer ? "Unlimited" : "Both plans include unlimited scans. Cancel anytime in Settings." as LocalizedStringKey)
                        .font(.subheadline).foregroundStyle(muted).multilineTextAlignment(.center)
                        .padding(.top, 8)
                }
            }.padding(22)
        }
        .scrollBounceBehavior(.basedOnSize)
        .foregroundStyle(ink).fontDesign(.rounded).buttonStyle(ResponsivePress())
        .presentationBackground(.white)
        .presentationDetents(textSize.isAccessibilitySize ? [.large] : [.height(354), .large])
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
    let images: [UIImage]

    // Decode off the main actor, before the reveal. A tile is at most
    // 168 pt × 1.15 at 3x on iPhone. Keep only the display-sized copies.
    nonisolated static func prepareTiles() async -> [UIImage] {
        let names = ["OfferMeal6", "OfferMeal1", "OfferMeal7", "OfferMeal5", "OfferMeal3",
                     "OfferMeal2", "CarouselSteak", "OfferMeal4", "CarouselPasta"]
        return names.map { name in
            guard let image = UIImage(named: name) else { return UIImage() }
            let size = image.size
            let factor = 660 / max(1, min(size.width, size.height))
            let target = CGSize(width: size.width * factor, height: size.height * factor)
            return image.preparingThumbnail(of: target) ?? image.preparingForDisplay() ?? image
        }
    }
    var body: some View {
        let s = max(width / 402, scale)
        let side = 168 * s
        let gap = 6 * s
        let gridSide = 3 * side + 2 * gap
        ZStack {
            // All nine tiles belong to one still. Lay them out together before the reveal.
            Grid(horizontalSpacing: gap, verticalSpacing: gap) {
                if !images.isEmpty {
                    ForEach(0..<3) { row in
                        GridRow {
                            ForEach(0..<3) { column in
                                Image(uiImage: images[row * 3 + column]).resizable().scaledToFill()
                                    .frame(width: side, height: side)
                                    .clipShape(RoundedRectangle(cornerRadius: 5 * s))
                            }
                        }
                    }
                }
            }
            .frame(width: gridSide, height: gridSide)
            .rotationEffect(.degrees(-10)).offset(x: s, y: 155 * scale - height / 2)
            LinearGradient(stops: [.init(color: Color(red: 0.094, green: 0.047, blue: 0.016).opacity(0.63), location: 0),
                                   .init(color: .black.opacity(0.36), location: 0.28),
                                   .init(color: .clear, location: 0.63)], startPoint: .top, endPoint: .bottom).frame(width: width, height: height)
        }
        .frame(width: width, height: height)
        .environment(\.layoutDirection, .leftToRight)
    }
}
