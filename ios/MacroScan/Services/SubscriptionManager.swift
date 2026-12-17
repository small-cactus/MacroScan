import Foundation
import StoreKit
import SwiftUI

struct PlanOption: Identifiable {
    let id: String
    let product: Product
    let isYearly: Bool
    let isTrialEligible: Bool
    let trialDays: Int?
    let savingsPercent: Int?

    var displayPrice: String { product.displayPrice }

    var dailyPriceText: String {
        let days = Decimal(isYearly ? 365 : 30)
        let perDay = (product.price / days)
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.locale = product.priceFormatStyle.locale
        formatter.maximumFractionDigits = 2
        formatter.minimumFractionDigits = 2
        let formatted = formatter.string(from: NSDecimalNumber(decimal: perDay)) ?? "$0.10"
        return "\(formatted)/day"
    }

    var periodPriceText: String {
        "\(displayPrice)/\(isYearly ? "year" : "month")"
    }

    var trialPillText: String? {
        guard isTrialEligible, let days = trialDays else { return nil }
        if days == 7 { return "1 week trial" }
        return "\(days)-day trial"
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
                if case let .verified(tx) = result {
                    await tx.finish()
                    await self?.refreshEntitlements()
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
        self.paywallPlacement = placement
        self.onPaywallDismiss = onDismiss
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
        isLoadingOffers = true
        defer { isLoadingOffers = false }

        do {
            let products = try await Product.products(for: [Self.monthlyID, Self.yearlyID])
            let monthlyProduct = products.first { $0.id == Self.monthlyID }
            let yearlyProduct = products.first { $0.id == Self.yearlyID }

            var built: [PlanOption] = []

            if let monthly = monthlyProduct {
                let eligible = await monthly.subscription?.isEligibleForIntroOffer ?? false
                var trialDays: Int?
                if eligible, let intro = monthly.subscription?.introductoryOffer, intro.paymentMode == .freeTrial {
                    switch intro.period.unit {
                    case .week: trialDays = intro.period.value * 7 * intro.periodCount
                    case .day: trialDays = intro.period.value * intro.periodCount
                    case .month: trialDays = intro.period.value * 30 * intro.periodCount
                    default: trialDays = 7
                    }
                }
                built.append(
                    PlanOption(
                        id: monthly.id,
                        product: monthly,
                        isYearly: false,
                        isTrialEligible: eligible && trialDays != nil,
                        trialDays: trialDays,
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
                        isTrialEligible: false,
                        trialDays: nil,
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
            if tx.revocationDate != nil { continue }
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
        guard !isPurchasing else { return }
        isPurchasing = true
        defer { isPurchasing = false }

        do {
            let result = try await option.product.purchase()
            switch result {
            case let .success(verification):
                if case let .verified(tx) = verification {
                    await tx.finish()
                    await refreshEntitlements()
                    Haptics.success()
                    dismissPaywall(didPurchase: true)
                } else {
                    alertMessage = "Could not verify this App Store purchase."
                }
            case .pending:
                alertMessage = "Purchase is pending approval."
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch {
            alertMessage = "Purchase could not be completed. Please try again."
        }
    }

    func restore() async {
        guard !isRestoring else { return }
        isRestoring = true
        defer { isRestoring = false }

        do {
            try await AppStore.sync()
            await refreshEntitlements()
            if activeProductID != nil {
                Haptics.success()
                if paywallPresented { dismissPaywall(didPurchase: true) }
                alertMessage = "Your MacroScan subscription has been restored."
            } else {
                alertMessage = "No active MacroScan subscription was found."
            }
        } catch {
            alertMessage = "Could not restore purchases. Check your App Store account and try again."
        }
    }

    func openManageSubscriptions() {
        if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
            UIApplication.shared.open(url)
        }
    }
}
