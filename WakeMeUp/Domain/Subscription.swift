import Foundation

/// StoreKit 2 plans for Wakito.
///
/// The app stays usable when none of these products load. That is the TestFlight
/// state before the Paid Apps agreement is signed and the products exist in
/// App Store Connect. Once any of them loads, an active subscription or an
/// active introductory free trial unlocks the app, and everyone else sees the
/// payment screen.
///
/// Product IDs, one subscription group in App Store Connect:
/// - `com.grandelevas.wakemeup.subscription.annual.early` — 3 EUR / year, 7-day trial, first 100,000 people
/// - `com.grandelevas.wakemeup.subscription.annual` — 12 EUR / year, 7-day trial
/// - `com.grandelevas.wakemeup.subscription.monthly` — 3 EUR / month, 7-day trial
enum SubscriptionCatalog {
    static let earlyAnnualID = "com.grandelevas.wakemeup.subscription.annual.early"
    static let standardAnnualID = "com.grandelevas.wakemeup.subscription.annual"
    static let monthlyID = "com.grandelevas.wakemeup.subscription.monthly"
    static let trialDays = 7

    static let plans: [SubscriptionPlanSpec] = [
        SubscriptionPlanSpec(
            kind: .earlyAnnual,
            productID: earlyAnnualID,
            fallbackPrice: "3 €",
            period: .year(1),
            fallbackTrialDays: trialDays,
            isEarlyOffer: true,
            nameKey: "subscription.plan.early"
        ),
        SubscriptionPlanSpec(
            kind: .standardAnnual,
            productID: standardAnnualID,
            fallbackPrice: "12 €",
            period: .year(1),
            fallbackTrialDays: trialDays,
            isEarlyOffer: false,
            nameKey: "subscription.plan.yearly"
        ),
        SubscriptionPlanSpec(
            kind: .monthly,
            productID: monthlyID,
            fallbackPrice: "3 €",
            period: .month(1),
            fallbackTrialDays: trialDays,
            isEarlyOffer: false,
            nameKey: "subscription.plan.monthly"
        )
    ]

    static var offeredProductIDs: [String] {
        plans.map(\.productID)
    }

    static func previewOffers() -> [SubscriptionPlanOffer] {
        plans.map { spec in
            SubscriptionPlanOffer(
                kind: spec.kind,
                productID: spec.productID,
                displayPrice: spec.fallbackPrice,
                period: spec.period,
                trialDays: spec.fallbackTrialDays,
                isEarlyOffer: spec.isEarlyOffer,
                isPreview: true,
                nameKey: spec.nameKey
            )
        }
    }

    /// `loaded` is what StoreKit returned. An empty list, or only unknown product
    /// IDs, is the unconfigured preview: all three plans, purchases disabled.
    /// A partial list is shown as-is, so disabling the early plan in App Store
    /// Connect drops that card without an app update.
    static func presentation(loaded: [LoadedSubscriptionProduct]) -> SubscriptionPresentation {
        let byID = Dictionary(loaded.map { ($0.productID, $0) }, uniquingKeysWith: { first, _ in first })
        let live: [SubscriptionPlanOffer] = plans.compactMap { spec in
            guard let product = byID[spec.productID] else { return nil }
            return SubscriptionPlanOffer(
                kind: spec.kind,
                productID: spec.productID,
                displayPrice: product.displayPrice,
                period: product.period,
                trialDays: product.introductoryTrialDays,
                isEarlyOffer: spec.isEarlyOffer,
                isPreview: false,
                nameKey: spec.nameKey
            )
        }
        if live.isEmpty {
            return SubscriptionPresentation(catalog: .unconfigured, offers: previewOffers(), isPreview: true)
        }
        return SubscriptionPresentation(catalog: .ready, offers: live, isPreview: false)
    }

    /// The early plan is the default while it is on sale. Otherwise the standard year, then the month.
    static func preferredProductID(in offers: [SubscriptionPlanOffer]) -> String? {
        if let early = offers.first(where: \.isEarlyOffer) { return early.productID }
        if let yearly = offers.first(where: { $0.kind == .standardAnnual }) { return yearly.productID }
        return offers.first?.productID
    }
}

enum SubscriptionPlanKind: String, Equatable, CaseIterable {
    case earlyAnnual
    case standardAnnual
    case monthly
}

struct SubscriptionPlanSpec: Equatable {
    var kind: SubscriptionPlanKind
    var productID: String
    var fallbackPrice: String
    var period: SubscriptionBillingPeriod
    var fallbackTrialDays: Int
    var isEarlyOffer: Bool
    var nameKey: String
}

enum SubscriptionBillingPeriod: Equatable {
    case day(Int)
    case week(Int)
    case month(Int)
    case year(Int)
}

enum SubscriptionPeriodUnit: Equatable {
    case day
    case week
    case month
    case year
}

enum SubscriptionPeriodMath {
    /// Day length of a free trial. Months and years are not converted, so the
    /// screen does not invent a day count StoreKit did not give us.
    static func trialDays(unit: SubscriptionPeriodUnit, value: Int, periodCount: Int) -> Int? {
        guard value > 0, periodCount > 0 else { return nil }
        let daysPerUnit: Int
        switch unit {
        case .day: daysPerUnit = 1
        case .week: daysPerUnit = 7
        case .month, .year: return nil
        }
        let total = daysPerUnit * value * periodCount
        return total > 0 ? total : nil
    }
}

enum SubscriptionPriceCopy {
    static func formatKey(for period: SubscriptionBillingPeriod) -> String {
        switch period {
        case .year(1): "subscription.price.year"
        case .month(1): "subscription.price.month"
        case .week(1): "subscription.price.week"
        case .day(1): "subscription.price.day"
        default: "subscription.price.generic"
        }
    }
}

struct LoadedSubscriptionProduct: Equatable {
    var productID: String
    var displayPrice: String
    var period: SubscriptionBillingPeriod
    /// Set only when StoreKit reports a free trial and this person is eligible.
    var introductoryTrialDays: Int?
}

struct SubscriptionPlanOffer: Equatable, Identifiable {
    var kind: SubscriptionPlanKind
    var productID: String
    var displayPrice: String
    var period: SubscriptionBillingPeriod
    var trialDays: Int?
    var isEarlyOffer: Bool
    var isPreview: Bool
    var nameKey: String

    var id: String { productID }
}

struct SubscriptionPresentation: Equatable {
    var catalog: SubscriptionCatalogStatus
    var offers: [SubscriptionPlanOffer]
    var isPreview: Bool
}

enum SubscriptionCatalogStatus: Equatable {
    /// StoreKit has not answered yet.
    case loading
    /// StoreKit answered and none of the offered products came back.
    case unconfigured
    /// At least one offered product loaded.
    case ready
}

enum SubscriptionEntitlement: Equatable {
    /// The receipt check has not finished.
    case unknown
    case active(SubscriptionAccess)
    /// The check finished and nothing offered is current.
    case inactive
    /// A receipt could not be verified. Stay unlocked so an alarm still rings.
    case failed
}

struct SubscriptionAccess: Equatable {
    var productID: String
    var expiration: Date
    var isIntroductoryTrial: Bool
}

enum SubscriptionOfferPayment: Equatable {
    case freeTrial
    case payUpFront
    case payAsYouGo
    case other
}

struct SubscriptionTransactionFacts: Equatable {
    var productID: String
    var expirationDate: Date?
    var revocationDate: Date?
    var offerPayment: SubscriptionOfferPayment?
    var isIntroductory: Bool
}

enum SubscriptionEntitlementEvaluator {
    static func evaluate(
        transactions: [SubscriptionTransactionFacts],
        offeredProductIDs: Set<String>,
        now: Date
    ) -> SubscriptionEntitlement {
        let active = transactions.compactMap { facts -> SubscriptionAccess? in
            guard offeredProductIDs.contains(facts.productID) else { return nil }
            guard facts.revocationDate == nil else { return nil }
            guard let expiration = facts.expirationDate, expiration > now else { return nil }
            return SubscriptionAccess(
                productID: facts.productID,
                expiration: expiration,
                isIntroductoryTrial: facts.isIntroductory && facts.offerPayment == .freeTrial
            )
        }
        guard let best = active.max(by: { $0.expiration < $1.expiration }) else {
            return .inactive
        }
        return .active(best)
    }

    /// An unverified transaction is not treated as "not subscribed". Locking on
    /// that would hide alarms from someone whose receipt failed to verify.
    static func resolve(
        verified: [SubscriptionTransactionFacts],
        sawUnverified: Bool,
        offeredProductIDs: Set<String>,
        now: Date
    ) -> SubscriptionEntitlement {
        let evaluated = evaluate(transactions: verified, offeredProductIDs: offeredProductIDs, now: now)
        if case .active = evaluated { return evaluated }
        if sawUnverified { return .failed }
        return evaluated
    }
}

enum SubscriptionGateDecision: Equatable {
    case unlocked
    case presentPaymentScreen
}

enum SubscriptionGate {
    static func decision(
        catalog: SubscriptionCatalogStatus,
        entitlement: SubscriptionEntitlement,
        demoMode: Bool
    ) -> SubscriptionGateDecision {
        if demoMode { return .unlocked }
        switch catalog {
        case .loading, .unconfigured:
            return .unlocked
        case .ready:
            switch entitlement {
            case .active, .unknown, .failed:
                return .unlocked
            case .inactive:
                return .presentPaymentScreen
            }
        }
    }
}

enum SubscriptionLegal {
    /// The policy already in this repo. A hosted copy can replace this before submission.
    static let privacyPolicyURL = URL(string: "https://github.com/grandelevas/WakeMeUp/blob/main/docs/privacy-policy.md")!
    /// No custom terms URL is in the repo.
    static let termsOfUseURL = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    static let manageSubscriptionsURL = URL(string: "https://apps.apple.com/account/subscriptions")!
}
