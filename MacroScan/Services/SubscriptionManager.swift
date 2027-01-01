import Foundation
import StoreKit
import SwiftUI

struct PlanOption: Identifiable {
    let id: String
    let product: Product
    let isYearly: Bool
    let trialDuration: String?
    var isTrialEligible: Bool { trialDuration != nil }
    let savingsPercent: Int?

    var displayPrice: String { product.displayPrice }

    var monthlyPrice: String {
        isYearly ? (product.price / 12).formatted(product.priceFormatStyle) : displayPrice
    }

    var periodPriceText: String {
        isYearly ? String(localized: "\(displayPrice)/year") : String(localized: "\(displayPrice)/month")
    }

    // Compare both plans over the same 365-day year. StoreKit still bills the full period.
    var dailyEquivalent: Decimal { product.price * (isYearly ? 1 : 12) / 365 }

    var dailyPriceText: String {
        let style = product.priceFormatStyle
        var amount = dailyEquivalent.formatted(style)
        if amount == Decimal.zero.formatted(style), dailyEquivalent > 0 {
            amount = dailyEquivalent.formatted(style.precision(.fractionLength(2...5)))
        }
        return String(localized: "≈ \(amount)/day")
    }

    var startsFreeMonthly: Bool { !isYearly && isTrialEligible }

    var trialPillText: String? {
        trialDuration.map { String(localized: "Free for \($0)") }
    }

    static func freeTrial(_ product: Product) async -> String? {
        guard let subscription = product.subscription,
              let offer = subscription.introductoryOffer, offer.paymentMode == .freeTrial,
              await subscription.isEligibleForIntroOffer else { return nil }
        return duration(for: offer.period, count: offer.periodCount)
    }

    static func duration(for period: Product.SubscriptionPeriod, count: Int, locale: Locale = .current) -> String? {
        let value = period.value * count
        let formatter = DateComponentsFormatter()
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        formatter.calendar = calendar
        formatter.unitsStyle = .full
        switch period.unit {
        case .day: return formatter.string(from: DateComponents(day: value))
        case .week: return formatter.string(from: DateComponents(weekOfMonth: value))
        case .month: return formatter.string(from: DateComponents(month: value))
        case .year: return formatter.string(from: DateComponents(year: value))
        @unknown default: return nil
        }
    }
}

@MainActor
final class SubscriptionManager: ObservableObject {
    static let monthlyID = "macroscan_app_monthly"
    static let yearlyID = "macroscan_app_yearly"
    static let plusID = "macroscan_plus"
    static let allPlanIDs = [
        monthlyID,
        yearlyID,
        "macroscan_unlimited",
        "unlimited_yearly",
        "macroscan_plusplus_yearly",
        "macroscan_plusplus",
        plusID
    ]

    @Published var options: [PlanOption] = []
    @Published private(set) var initialStoreCheckComplete = false
    @Published var isLoadingOffers = false
    @Published var isPurchasing = false
    @Published var isRestoring = false
    @Published var activeProductID: String?
    @Published var jwsToken: String?

    @Published var paywallPresented = false
    @Published var paywallPlacement = "fortune"
    @Published var alertMessage: String?

    private(set) var offerImage: UIImage?
    private(set) var typedOffer = false
    private(set) var hasPendingMeal = false
    private var onPaywallDismiss: ((Bool) -> Void)?
    private var hasShownOnboardingOffer = false
    private var entitlementRevision = 0
    private var expirationTask: Task<Void, Never>?
    private var updatesTask: Task<Void, Never>?

    @Published private(set) var isTestFlight = false
    @Published private(set) var scanDebugMode = false
    private static let scanDebugKey = "ms_testflight_scan_debug"

    var scanDebugEnabled: Bool { isTestFlight && scanDebugMode }

    func setScanDebugMode(_ enabled: Bool) {
        scanDebugMode = enabled && isTestFlight
        UserDefaults.standard.set(scanDebugMode, forKey: Self.scanDebugKey)
    }

    #if MACROSCAN_BETA_ACCESS
    // Only the preference is persisted. Never restore access without the
    // current installation's verified, Apple-signed sandbox download.
    private static let betaKey = "ms_testflight_unlimited"
    @Published private(set) var testFlightDownload: String?
    @Published private(set) var testFlightUnlimited = false

    func setTestFlightUnlimited(_ enabled: Bool) {
        testFlightUnlimited = enabled && testFlightDownload != nil
        UserDefaults.standard.set(testFlightUnlimited, forKey: Self.betaKey)
    }
    #endif

    private func refreshTestFlightDownload() async {
        var result = try? await AppTransaction.shared
        let currentBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        if let res = result, case .verified(let dl) = res,
           dl.environment == .sandbox,
           dl.bundleID == Bundle.main.bundleIdentifier,
           let currentBuild, dl.appVersion != currentBuild,
           let refreshed = try? await AppTransaction.refresh() {
            result = refreshed
        }
        guard let result, case .verified(let download) = result,
              download.environment == .sandbox,
              download.bundleID == Bundle.main.bundleIdentifier
        else {
            isTestFlight = false
            scanDebugMode = false
            #if MACROSCAN_BETA_ACCESS
            testFlightDownload = nil
            testFlightUnlimited = false
            #endif
            return
        }
        isTestFlight = true
        scanDebugMode = UserDefaults.standard.bool(forKey: Self.scanDebugKey)
        #if MACROSCAN_BETA_ACCESS
        guard download.bundleID == "com.macroscan.app",
              download.appVersion == currentBuild
        else {
            testFlightDownload = nil
            testFlightUnlimited = false
            return
        }
        testFlightDownload = result.jwsRepresentation
        testFlightUnlimited = UserDefaults.standard.bool(forKey: Self.betaKey)
        #endif
    }

    var betaScanProof: String? {
        #if MACROSCAN_BETA_ACCESS
        return testFlightUnlimited ? testFlightDownload : nil
        #else
        return nil
        #endif
    }

    var isUnlimited: Bool {
        if betaScanProof != nil { return true }
        guard let id = activeProductID else { return false }
        return id != Self.plusID
    }

    var isPlus: Bool {
        betaScanProof == nil && activeProductID == Self.plusID
    }

    func canUse(_ mode: ScanMode) -> Bool {
        mode == .fast || isUnlimited || isPlus
    }

    func menuSymbol(for mode: ScanMode) -> String {
        canUse(mode) ? mode.symbolName : "lock.fill"
    }

    var planLabel: String {
        if isUnlimited { return String(localized: "MacroScan Unlimited") }
        if isPlus { return String(localized: "MacroScan Plus") }
        return String(localized: "MacroScan Free")
    }

    init() {
        updatesTask = Task { [weak self] in
            for await result in Transaction.updates {
                if case let .verified(tx) = result, Self.allPlanIDs.contains(tx.productID) {
                    if let self, Self.isActive(tx), tx.productID != Self.plusID || self.activeProductID == nil || self.activeProductID == Self.plusID {
                        self.apply(tx, proof: result.jwsRepresentation)
                    } else {
                        await self?.refreshEntitlements()
                    }
                    await tx.finish()
                    if self?.paywallPresented == true && self?.isUnlimited == true && self?.isPurchasing == false {
                        self?.dismissPaywall(didPurchase: true)
                    }
                }
            }
        }
        Task {
            await refreshEntitlements()
            await loadOffers()
            initialStoreCheckComplete = true
        }
    }

    deinit {
        updatesTask?.cancel()
        expirationTask?.cancel()
    }

    #if INTERNAL_TESTFLIGHT
    // Use the real StoreKit sheet, even with an active sandbox plan.
    func previewPaywall() {
        guard !paywallPresented, !isRestoring, !isPurchasing else { return }
        paywallPlacement = "testflight"
        paywallPresented = true
        Task { await loadOffers() }
    }
    #endif

    func presentPaywall(placement: String = "fortune", image: UIImage? = nil, typed: Bool = false,
                        hasPendingMeal: Bool = false, onDismiss: ((Bool) -> Void)? = nil) {
        guard !isUnlimited, !paywallPresented else { return }
        if placement == "first-meal" {
            guard initialStoreCheckComplete, !isPlus, !options.isEmpty, !isPurchasing,
                  !isRestoring, alertMessage == nil else { return }
        }
        if placement == "onboarding" {
            guard initialStoreCheckComplete, !hasShownOnboardingOffer, !isPlus, !options.isEmpty,
                  !isPurchasing, !isRestoring, alertMessage == nil else { return }
            hasShownOnboardingOffer = true
        }
        offerImage = image
        typedOffer = typed
        self.hasPendingMeal = hasPendingMeal
        self.paywallPlacement = placement
        self.onPaywallDismiss = onDismiss
        LocalMetrics.record(.paywall)
        self.paywallPresented = true
        // Onboarding already waited for the initial StoreKit results.
        if placement != "onboarding" && placement != "first-meal" { Task { await loadOffers() } }
    }

    func resetPresentation() {
        setScanDebugMode(false)
        #if MACROSCAN_BETA_ACCESS
        setTestFlightUnlimited(false)
        #endif
        onPaywallDismiss = nil
        paywallPresented = false
        offerImage = nil
        hasPendingMeal = false
        paywallPlacement = "fortune"
        hasShownOnboardingOffer = false
        alertMessage = nil
    }

    func dismissPaywall(didPurchase: Bool = false) {
        if paywallPresented && !didPurchase { LocalMetrics.offer(.closed, placement: paywallPlacement) }
        paywallPresented = false
        offerImage = nil
        hasPendingMeal = false
        let cb = onPaywallDismiss
        onPaywallDismiss = nil
        cb?(didPurchase)
    }

    func loadOffers() async {
        guard !isLoadingOffers else { return }
        isLoadingOffers = true
        defer { isLoadingOffers = false }

        do {
            let products = try await Product.products(for: [Self.monthlyID, Self.yearlyID])
            let monthlyProduct = products.first { $0.id == Self.monthlyID }
            let yearlyProduct = products.first { $0.id == Self.yearlyID }

            var built: [PlanOption] = []

            if let monthly = monthlyProduct {
                built.append(
                    PlanOption(
                        id: monthly.id,
                        product: monthly,
                        isYearly: false,
                        trialDuration: await PlanOption.freeTrial(monthly),
                        savingsPercent: nil
                    )
                )
            }

            if let yearly = yearlyProduct {
                var savings: Int?
                if let monthly = monthlyProduct, monthly.price > 0 {
                    let annualMonthly = NSDecimalNumber(decimal: monthly.price * 12).doubleValue
                    let yearlyDouble = NSDecimalNumber(decimal: yearly.price).doubleValue
                    let pct = Int(floor(100.0 * (1.0 - yearlyDouble / annualMonthly)))
                    if pct > 0 && pct < 100 { savings = pct }
                }
                built.append(
                    PlanOption(
                        id: yearly.id,
                        product: yearly,
                        isYearly: true,
                        trialDuration: await PlanOption.freeTrial(yearly),
                        savingsPercent: savings
                    )
                )
            }

            self.options = built
        } catch {
            self.options = []
        }
    }

    private static func isActive(_ tx: StoreKit.Transaction) -> Bool {
        allPlanIDs.contains(tx.productID) && !tx.isUpgraded && tx.revocationDate == nil
            && (tx.expirationDate.map { $0 > Date() } ?? false)
    }

    private func apply(_ tx: StoreKit.Transaction?, proof: String?) {
        entitlementRevision += 1
        expirationTask?.cancel()
        jwsToken = proof
        activeProductID = tx?.productID
        guard let tx, let expiry = tx.expirationDate else {
            TrialReminder.cancel()
            return
        }
        if tx.offerType != .introductory { TrialReminder.cancel() }
        TrialReminder.deliverIfRequested(product: tx.productID, introductory: tx.offerType == .introductory, expiry: expiry)
        expirationTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow) + 0.2)) }
            catch { return }
            await self?.refreshEntitlements()
        }
    }

    func refreshEntitlements() async {
        let revision = entitlementRevision
        var best: StoreKit.Transaction?
        var proof: String?
        for await result in Transaction.currentEntitlements {
            guard case let .verified(tx) = result, Self.isActive(tx) else { continue }
            if best == nil || best?.productID == Self.plusID {
                best = tx
                proof = result.jwsRepresentation
            }
        }
        // A snapshot started before a verified purchase cannot override its delivery.
        guard revision == entitlementRevision else { return }
        apply(best, proof: proof)
        await refreshTestFlightDownload()
    }

    func purchase(_ option: PlanOption, remindBeforeTrial: Bool = false) async {
        guard !isPurchasing, !isRestoring, !isUnlimited else { return }
        let placement = paywallPlacement
        LocalMetrics.offer(.started, placement: placement, yearly: option.isYearly)
        LocalMetrics.record(.purchaseStarted)
        isPurchasing = true
        TrialReminder.setIntent(remindBeforeTrial && option.freePeriod != nil ? option.id : nil)
        var pending = false
        defer {
            if !pending { TrialReminder.setIntent(nil) }
            isPurchasing = false
        }

        do {
            let result = try await option.product.purchase()
            switch result {
            case let .success(verification):
                if case let .verified(tx) = verification, tx.productID == option.id, Self.isActive(tx) {
                    // The StoreKit entitlement sequence can lag the signed purchase result.
                    apply(tx, proof: verification.jwsRepresentation)
                    await tx.finish()
                    Haptics.success()
                    LocalMetrics.offer(.verified, placement: placement, yearly: option.isYearly)
                    LocalMetrics.record(.purchased)
                    dismissPaywall(didPurchase: true)
                } else {
                    LocalMetrics.offer(.failed, placement: placement, yearly: option.isYearly)
                    LocalMetrics.record(.purchaseFailed)
                    alertMessage = String(localized: "Could not verify this App Store purchase.")
                }
            case .pending:
                pending = true
                LocalMetrics.offer(.pending, placement: placement, yearly: option.isYearly)
                LocalMetrics.record(.purchasePending)
                alertMessage = String(localized: "Purchase is pending approval.")
            case .userCancelled:
                LocalMetrics.offer(.cancelled, placement: placement, yearly: option.isYearly)
                LocalMetrics.record(.purchaseCancelled)
            @unknown default:
                break
            }
        } catch {
            LocalMetrics.offer(.failed, placement: placement, yearly: option.isYearly)
            LocalMetrics.record(.purchaseFailed)
            alertMessage = String(localized: "Purchase could not be completed. Please try again.")
        }
    }

    func restore() async {
        guard !isRestoring, !isPurchasing else { return }
        LocalMetrics.record(.restoreStarted)
        isRestoring = true
        defer { isRestoring = false }

        do {
            try await AppStore.sync()
            await refreshEntitlements()
            if activeProductID != nil {
                Haptics.success()
                if paywallPresented { dismissPaywall(didPurchase: true) }
                LocalMetrics.record(.restored)
                alertMessage = String(localized: "Your MacroScan subscription has been restored.")
            } else {
                LocalMetrics.record(.restoreEmpty)
                alertMessage = String(localized: "No active MacroScan subscription was found.")
            }
        } catch {
            LocalMetrics.record(.restoreFailed)
            alertMessage = String(localized: "Could not restore purchases. Check your App Store account and try again.")
        }
    }

    func openManageSubscriptions() {
        if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
            UIApplication.shared.open(url)
        }
    }
}
