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

    var periodPriceText: String {
        "\(displayPrice)/\(isYearly ? "year" : "month")"
    }

    var trialPillText: String? {
        trialDuration.map { "Free for \($0)" }
    }

    static func freeTrial(_ product: Product) async -> String? {
        guard let subscription = product.subscription,
              let offer = subscription.introductoryOffer, offer.paymentMode == .freeTrial,
              await subscription.isEligibleForIntroOffer else { return nil }
        let value = offer.period.value * offer.periodCount
        let unit: String
        switch offer.period.unit {
        case .day: unit = "day"
        case .week: unit = "week"
        case .month: unit = "month"
        case .year: unit = "year"
        @unknown default: return nil
        }
        return "\(value) \(unit)\(value == 1 ? "" : "s")"
    }
}

@MainActor
final class SubscriptionManager: ObservableObject {
    static let monthlyID = "macroscan_unlimited"
    static let yearlyID = "unlimited_yearly"
    static let plusID = "macroscan_plus"
    static let allPlanIDs = [
        monthlyID,
        yearlyID,
        "macroscan_plusplus_yearly",
        "macroscan_plusplus",
        plusID
    ]

    @Published var options: [PlanOption] = []
    @Published var isLoadingOffers = false
    @Published var isPurchasing = false
    @Published var isRestoring = false
    @Published var activeProductID: String?
    @Published var jwsToken: String?

    @Published var paywallPresented = false
    @Published var paywallPlacement = "fortune"
    @Published var alertMessage: String?

    private var onPaywallDismiss: ((Bool) -> Void)?
    private var updatesTask: Task<Void, Never>?

    var isUnlimited: Bool {
        guard let id = activeProductID else { return false }
        return id != Self.plusID
    }

    var isPlus: Bool {
        activeProductID == Self.plusID
    }

    var planLabel: String {
        if isUnlimited { return "MacroScan Unlimited" }
        if isPlus { return "MacroScan Plus" }
        return "MacroScan Free"
    }

    init() {
        updatesTask = Task { [weak self] in
            for await result in Transaction.updates {
                if case let .verified(tx) = result, Self.allPlanIDs.contains(tx.productID) {
                    await self?.refreshEntitlements()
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
        }
    }

    deinit {
        updatesTask?.cancel()
    }

    func presentPaywall(placement: String = "fortune", onDismiss: ((Bool) -> Void)? = nil) {
        guard !isUnlimited, !paywallPresented else { return }
        self.paywallPlacement = placement
        self.onPaywallDismiss = onDismiss
        LocalMetrics.record(.paywall)
        self.paywallPresented = true
        Task { await loadOffers() }
    }

    func dismissPaywall(didPurchase: Bool = false) {
        paywallPresented = false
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

    func refreshEntitlements() async {
        var matchedID: String?
        var matchedJWS: String?

        for await result in Transaction.currentEntitlements {
            guard case let .verified(tx) = result else { continue }
            guard Self.allPlanIDs.contains(tx.productID) else { continue }
            if tx.isUpgraded || tx.revocationDate != nil { continue }
            if let exp = tx.expirationDate, exp <= Date() { continue }

            // Prioritize Unlimited over Plus
            if matchedID == nil || matchedID == Self.plusID {
                matchedID = tx.productID
                matchedJWS = result.jwsRepresentation
            }
        }

        self.activeProductID = matchedID
        self.jwsToken = matchedJWS
    }

    func purchase(_ option: PlanOption) async {
        guard !isPurchasing, !isRestoring, !isUnlimited else { return }
        LocalMetrics.record(.purchaseStarted)
        isPurchasing = true
        defer { isPurchasing = false }

        do {
            let result = try await option.product.purchase()
            switch result {
            case let .success(verification):
                if case let .verified(tx) = verification, tx.productID == option.id {
                    await refreshEntitlements()
                    guard isUnlimited else {
                        alertMessage = "Your plan is not active yet. Try Restore Purchases once the App Store confirms it."
                        return
                    }
                    await tx.finish()
                    Haptics.success()
                    LocalMetrics.record(.purchased)
                    dismissPaywall(didPurchase: true)
                } else {
                    LocalMetrics.record(.purchaseFailed)
                    alertMessage = "Could not verify this App Store purchase."
                }
            case .pending:
                LocalMetrics.record(.purchasePending)
                alertMessage = "Purchase is pending approval."
            case .userCancelled:
                LocalMetrics.record(.purchaseCancelled)
            @unknown default:
                break
            }
        } catch {
            LocalMetrics.record(.purchaseFailed)
            alertMessage = "Purchase could not be completed. Please try again."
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
                alertMessage = "Your MacroScan subscription has been restored."
            } else {
                LocalMetrics.record(.restoreEmpty)
                alertMessage = "No active MacroScan subscription was found."
            }
        } catch {
            LocalMetrics.record(.restoreFailed)
            alertMessage = "Could not restore purchases. Check your App Store account and try again."
        }
    }

    func openManageSubscriptions() {
        if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
            UIApplication.shared.open(url)
        }
    }
}
