import Foundation
import Observation
import StoreKit
import UIKit

@MainActor
@Observable
final class SubscriptionStore {
    private(set) var catalog: SubscriptionCatalogStatus = .loading
    private(set) var entitlement: SubscriptionEntitlement = .unknown
    private(set) var offers: [SubscriptionPlanOffer] = SubscriptionCatalog.previewOffers()
    private(set) var isPreview = true
    private(set) var busyAction: SubscriptionActivity?
    private(set) var statusMessage: String?

    let demoMode: Bool
    private var products: [Product] = []
    private var started = false
    private var updates: Task<Void, Never>?

    var gate: SubscriptionGateDecision {
        SubscriptionGate.decision(catalog: catalog, entitlement: entitlement, demoMode: demoMode)
    }

    var isBusy: Bool { busyAction != nil }

    var canPurchase: Bool {
        catalog == .ready && !isPreview && !isBusy
    }

    init(demoMode: Bool = LaunchConfiguration.seedDemo) {
        self.demoMode = demoMode
    }

    func start() async {
        guard !started else { return }
        started = true
        guard !demoMode else {
            catalog = .unconfigured
            return
        }
        updates = Task { [weak self] in
            await self?.observeTransactions()
        }
        await reload()
    }

    func refresh() async {
        guard started, !demoMode, !isBusy else { return }
        await reload()
    }

    func purchase(productID: String) async {
        guard canPurchase, let product = products.first(where: { $0.id == productID }) else { return }
        busyAction = .purchase
        defer { busyAction = nil }
        statusMessage = nil
        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                switch verification {
                case .verified(let transaction):
                    await transaction.finish()
                    await reload()
                case .unverified:
                    statusMessage = String(localized: "subscription.purchase.failed")
                }
            case .userCancelled:
                break
            case .pending:
                statusMessage = String(localized: "subscription.purchase.pending")
            @unknown default:
                break
            }
        } catch {
            statusMessage = String(localized: "subscription.purchase.failed")
        }
    }

    func restore() async {
        guard !isBusy else { return }
        busyAction = .restore
        defer { busyAction = nil }
        statusMessage = nil
        do {
            try await AppStore.sync()
            await reload()
            if case .active = entitlement {
                statusMessage = String(localized: "subscription.restore.found")
            } else {
                statusMessage = String(localized: "subscription.restore.empty")
            }
        } catch {
            statusMessage = String(localized: "subscription.restore.failed")
        }
    }

    func manage() async {
        guard !isBusy else { return }
        busyAction = .manage
        defer { busyAction = nil }
        let scene = Self.foregroundScene()
        if let scene {
            do {
                try await AppStore.showManageSubscriptions(in: scene)
                await reload()
                return
            } catch {
                // The system sheet can fail before products exist. The subscriptions page still opens.
            }
        }
        await UIApplication.shared.open(SubscriptionLegal.manageSubscriptionsURL)
    }

    private func reload() async {
        async let loadedTask = Self.loadProducts()
        async let readTask = Self.readEntitlements()
        async let communityTask = AchievementsContentStore.communityCount(urlString: AppConfig.communityCountURL)
        let loaded = await loadedTask
        let read = await readTask
        let community = await communityTask
        let userCount = community?.userCount
        let mapped: [LoadedSubscriptionProduct]
        switch loaded {
        case .failed:
            products = []
            mapped = []
        case .loaded(let found):
            products = found
            mapped = await Self.map(found)
        }
        let presentation = SubscriptionCatalog.presentation(loaded: mapped, userCount: userCount)
        offers = presentation.offers
        isPreview = presentation.isPreview
        catalog = presentation.catalog
        entitlement = SubscriptionEntitlementEvaluator.resolve(
            verified: read.verified,
            sawUnverified: read.sawUnverified,
            offeredProductIDs: Set(SubscriptionCatalog.offeredProductIDs),
            now: Date()
        )
    }

    nonisolated private func observeTransactions() async {
        for await result in Transaction.updates {
            if case .verified(let transaction) = result {
                await transaction.finish()
            }
            await applyUpdate()
        }
    }

    private func applyUpdate() async {
        guard !isBusy else { return }
        await reload()
    }

    private enum ProductLoad {
        case failed
        case loaded([Product])
    }

    private struct EntitlementRead {
        var verified: [SubscriptionTransactionFacts]
        var sawUnverified: Bool
    }

    private static func loadProducts() async -> ProductLoad {
        do {
            let products = try await Product.products(for: SubscriptionCatalog.offeredProductIDs)
            return .loaded(products)
        } catch {
            return .failed
        }
    }

    private static func map(_ products: [Product]) async -> [LoadedSubscriptionProduct] {
        var mapped: [LoadedSubscriptionProduct] = []
        for product in products {
            guard SubscriptionCatalog.offeredProductIDs.contains(product.id) else { continue }
            guard let subscription = product.subscription else { continue }
            guard let period = billingPeriod(subscription.subscriptionPeriod) ?? specPeriod(for: product.id) else { continue }
            let trial = await trialDays(for: subscription)
            mapped.append(LoadedSubscriptionProduct(
                productID: product.id,
                displayPrice: product.displayPrice,
                period: period,
                introductoryTrialDays: trial
            ))
        }
        return mapped
    }

    private static func trialDays(for subscription: Product.SubscriptionInfo) async -> Int? {
        guard let offer = subscription.introductoryOffer, offer.paymentMode == .freeTrial else { return nil }
        let eligible = await subscription.isEligibleForIntroOffer
        guard eligible else { return nil }
        guard let unit = periodUnit(offer.period.unit) else { return nil }
        return SubscriptionPeriodMath.trialDays(unit: unit, value: offer.period.value, periodCount: offer.periodCount)
    }

    private static func billingPeriod(_ period: Product.SubscriptionPeriod) -> SubscriptionBillingPeriod? {
        guard let unit = periodUnit(period.unit), period.value > 0 else { return nil }
        switch unit {
        case .day: return .day(period.value)
        case .week: return .week(period.value)
        case .month: return .month(period.value)
        case .year: return .year(period.value)
        }
    }

    private static func periodUnit(_ unit: Product.SubscriptionPeriod.Unit) -> SubscriptionPeriodUnit? {
        switch unit {
        case .day: .day
        case .week: .week
        case .month: .month
        case .year: .year
        @unknown default: nil
        }
    }

    private static func specPeriod(for productID: String) -> SubscriptionBillingPeriod? {
        SubscriptionCatalog.plans.first { $0.productID == productID }?.period
    }

    private static func readEntitlements() async -> EntitlementRead {
        var verified: [SubscriptionTransactionFacts] = []
        var sawUnverified = false
        for await result in Transaction.currentEntitlements {
            switch result {
            case .verified(let transaction):
                verified.append(SubscriptionTransactionFacts(transaction))
            case .unverified:
                sawUnverified = true
            }
        }
        return EntitlementRead(verified: verified, sawUnverified: sawUnverified)
    }

    private static func foregroundScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }
}

enum SubscriptionActivity: Equatable {
    case purchase
    case restore
    case manage
}

extension SubscriptionTransactionFacts {
    init(_ transaction: Transaction) {
        let payment: SubscriptionOfferPayment?
        if let mode = transaction.offer?.paymentMode {
            switch mode {
            case .freeTrial: payment = .freeTrial
            case .payUpFront: payment = .payUpFront
            case .payAsYouGo: payment = .payAsYouGo
            default: payment = .other
            }
        } else {
            payment = nil
        }
        self.init(
            productID: transaction.productID,
            expirationDate: transaction.expirationDate,
            revocationDate: transaction.revocationDate,
            offerPayment: payment,
            isIntroductory: transaction.offer?.type == .introductory
        )
    }
}
