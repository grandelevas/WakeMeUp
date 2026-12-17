import XCTest
@testable import WakeMeUp

final class SubscriptionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var offered: Set<String> { Set(SubscriptionCatalog.offeredProductIDs) }

    func testProductIDsAreTheThreeAgreedPlans() {
        XCTAssertEqual(
            SubscriptionCatalog.offeredProductIDs,
            [
                "com.grandelevas.wakemeup.subscription.annual.early",
                "com.grandelevas.wakemeup.subscription.annual",
                "com.grandelevas.wakemeup.subscription.monthly"
            ]
        )
        XCTAssertEqual(Set(SubscriptionCatalog.offeredProductIDs).count, 3)
        XCTAssertEqual(SubscriptionCatalog.trialDays, 7)
    }

    func testPreviewShowsEveryPlanWithThePlannedPrices() {
        let presentation = SubscriptionCatalog.presentation(loaded: [])
        XCTAssertEqual(presentation.catalog, .unconfigured)
        XCTAssertTrue(presentation.isPreview)
        XCTAssertEqual(presentation.offers.map(\.kind), [.earlyAnnual, .standardAnnual, .monthly])
        XCTAssertEqual(presentation.offers.map(\.displayPrice), ["3 €", "12 €", "3 €"])
        XCTAssertEqual(presentation.offers.map(\.period), [.year(1), .year(1), .month(1)])
        XCTAssertEqual(presentation.offers.map(\.trialDays), [7, 7, 7])
        XCTAssertEqual(presentation.offers.map(\.isEarlyOffer), [true, false, false])
        XCTAssertTrue(presentation.offers.allSatisfy(\.isPreview))
        XCTAssertEqual(SubscriptionCatalog.preferredProductID(in: presentation.offers), SubscriptionCatalog.earlyAnnualID)
    }

    func testUnknownProductsStayOnThePreview() {
        let presentation = SubscriptionCatalog.presentation(loaded: [
            LoadedSubscriptionProduct(productID: "com.example.other", displayPrice: "1 €", period: .year(1), introductoryTrialDays: 7)
        ])
        XCTAssertEqual(presentation.catalog, .unconfigured)
        XCTAssertTrue(presentation.isPreview)
        XCTAssertEqual(presentation.offers.count, 3)
    }

    func testLivePricesReplaceThePreviewForWhateverSubsetLoaded() {
        let presentation = SubscriptionCatalog.presentation(loaded: [
            LoadedSubscriptionProduct(
                productID: SubscriptionCatalog.earlyAnnualID,
                displayPrice: "2,99 €",
                period: .year(1),
                introductoryTrialDays: 7
            ),
            LoadedSubscriptionProduct(
                productID: SubscriptionCatalog.monthlyID,
                displayPrice: "2,99 €",
                period: .month(1),
                introductoryTrialDays: nil
            )
        ])
        XCTAssertEqual(presentation.catalog, .ready)
        XCTAssertFalse(presentation.isPreview)
        XCTAssertEqual(presentation.offers.map(\.productID), [SubscriptionCatalog.earlyAnnualID, SubscriptionCatalog.monthlyID])
        XCTAssertEqual(presentation.offers[0].displayPrice, "2,99 €")
        XCTAssertEqual(presentation.offers[0].trialDays, 7)
        XCTAssertTrue(presentation.offers[0].isEarlyOffer)
        XCTAssertNil(presentation.offers[1].trialDays)
        XCTAssertFalse(presentation.offers[1].isPreview)
        XCTAssertEqual(SubscriptionCatalog.preferredProductID(in: presentation.offers), SubscriptionCatalog.earlyAnnualID)
    }

    func testDisablingTheEarlyPlanLeavesTheYearAndTheMonth() {
        let presentation = SubscriptionCatalog.presentation(loaded: [
            LoadedSubscriptionProduct(
                productID: SubscriptionCatalog.standardAnnualID,
                displayPrice: "12,00 €",
                period: .year(1),
                introductoryTrialDays: 7
            ),
            LoadedSubscriptionProduct(
                productID: SubscriptionCatalog.monthlyID,
                displayPrice: "3,00 €",
                period: .month(1),
                introductoryTrialDays: 7
            )
        ])
        XCTAssertEqual(presentation.offers.map(\.kind), [.standardAnnual, .monthly])
        XCTAssertFalse(presentation.offers.contains(where: \.isEarlyOffer))
        XCTAssertEqual(SubscriptionCatalog.preferredProductID(in: presentation.offers), SubscriptionCatalog.standardAnnualID)
        XCTAssertEqual(SubscriptionPriceCopy.formatKey(for: .year(1)), "subscription.price.year")
        XCTAssertEqual(SubscriptionPriceCopy.formatKey(for: .month(1)), "subscription.price.month")
        XCTAssertEqual(SubscriptionPriceCopy.formatKey(for: .year(2)), "subscription.price.generic")
    }

    func testASingleLivePlanIsEnoughToLeaveThePreview() {
        let presentation = SubscriptionCatalog.presentation(loaded: [
            LoadedSubscriptionProduct(
                productID: SubscriptionCatalog.monthlyID,
                displayPrice: "3,00 €",
                period: .month(1),
                introductoryTrialDays: 7
            )
        ])
        XCTAssertEqual(presentation.catalog, .ready)
        XCTAssertEqual(presentation.offers.map(\.kind), [.monthly])
        XCTAssertEqual(SubscriptionCatalog.preferredProductID(in: presentation.offers), SubscriptionCatalog.monthlyID)
    }

    func testGateStaysOpenUntilALiveCatalogSaysThePersonIsNotSubscribed() {
        let access = SubscriptionAccess(
            productID: SubscriptionCatalog.earlyAnnualID,
            expiration: now.addingTimeInterval(86_400),
            isIntroductoryTrial: true
        )
        let cases: [(SubscriptionCatalogStatus, SubscriptionEntitlement, Bool, SubscriptionGateDecision)] = [
            (.loading, .inactive, false, .unlocked),
            (.loading, .unknown, false, .unlocked),
            (.unconfigured, .inactive, false, .unlocked),
            (.unconfigured, .active(access), false, .unlocked),
            (.ready, .unknown, false, .unlocked),
            (.ready, .failed, false, .unlocked),
            (.ready, .active(access), false, .unlocked),
            (.ready, .inactive, false, .presentPaymentScreen),
            (.ready, .inactive, true, .unlocked)
        ]
        for (catalog, entitlement, demo, expected) in cases {
            XCTAssertEqual(
                SubscriptionGate.decision(catalog: catalog, entitlement: entitlement, demoMode: demo),
                expected,
                "catalog \(catalog) entitlement \(entitlement) demo \(demo)"
            )
        }
    }

    func testActiveTrialAndActivePaidSubscriptionBothUnlock() {
        let trial = facts(
            productID: SubscriptionCatalog.earlyAnnualID,
            expiration: now.addingTimeInterval(6 * 86_400),
            payment: .freeTrial,
            introductory: true
        )
        let paid = facts(
            productID: SubscriptionCatalog.standardAnnualID,
            expiration: now.addingTimeInterval(300 * 86_400),
            payment: nil,
            introductory: false
        )
        let trialOnly = SubscriptionEntitlementEvaluator.evaluate(transactions: [trial], offeredProductIDs: offered, now: now)
        guard case .active(let trialAccess) = trialOnly else {
            XCTFail("Expected an active trial")
            return
        }
        XCTAssertTrue(trialAccess.isIntroductoryTrial)
        XCTAssertEqual(trialAccess.productID, SubscriptionCatalog.earlyAnnualID)
        XCTAssertEqual(
            SubscriptionGate.decision(catalog: .ready, entitlement: trialOnly, demoMode: false),
            .unlocked
        )

        let both = SubscriptionEntitlementEvaluator.evaluate(transactions: [trial, paid], offeredProductIDs: offered, now: now)
        guard case .active(let latest) = both else {
            XCTFail("Expected the later subscription")
            return
        }
        XCTAssertEqual(latest.productID, SubscriptionCatalog.standardAnnualID)
        XCTAssertFalse(latest.isIntroductoryTrial)
    }

    func testExpiredRevokedAndForeignTransactionsDoNotUnlock() {
        let expired = facts(
            productID: SubscriptionCatalog.monthlyID,
            expiration: now.addingTimeInterval(-1),
            payment: .freeTrial,
            introductory: true
        )
        let endingNow = facts(
            productID: SubscriptionCatalog.monthlyID,
            expiration: now,
            payment: nil,
            introductory: false
        )
        let revoked = facts(
            productID: SubscriptionCatalog.standardAnnualID,
            expiration: now.addingTimeInterval(86_400),
            payment: nil,
            introductory: false,
            revoked: true
        )
        let foreign = facts(
            productID: "com.example.other",
            expiration: now.addingTimeInterval(86_400),
            payment: .freeTrial,
            introductory: true
        )
        let missingExpiration = SubscriptionTransactionFacts(
            productID: SubscriptionCatalog.earlyAnnualID,
            expirationDate: nil,
            revocationDate: nil,
            offerPayment: .freeTrial,
            isIntroductory: true
        )
        for transactions in [[expired], [endingNow], [revoked], [foreign], [missingExpiration]] {
            XCTAssertEqual(
                SubscriptionEntitlementEvaluator.evaluate(transactions: transactions, offeredProductIDs: offered, now: now),
                .inactive
            )
        }
        XCTAssertEqual(
            SubscriptionEntitlementEvaluator.evaluate(transactions: [], offeredProductIDs: offered, now: now),
            .inactive
        )
    }

    func testAPaidIntroductoryOfferIsActiveButNotATrial() {
        let intro = facts(
            productID: SubscriptionCatalog.standardAnnualID,
            expiration: now.addingTimeInterval(86_400),
            payment: .payUpFront,
            introductory: true
        )
        guard case .active(let access) = SubscriptionEntitlementEvaluator.evaluate(
            transactions: [intro],
            offeredProductIDs: offered,
            now: now
        ) else {
            XCTFail("Expected an active subscription")
            return
        }
        XCTAssertFalse(access.isIntroductoryTrial)
    }

    func testAnUnverifiedReceiptDoesNotCountAsInactive() {
        let expired = facts(
            productID: SubscriptionCatalog.monthlyID,
            expiration: now.addingTimeInterval(-10),
            payment: nil,
            introductory: false
        )
        XCTAssertEqual(
            SubscriptionEntitlementEvaluator.resolve(
                verified: [],
                sawUnverified: true,
                offeredProductIDs: offered,
                now: now
            ),
            .failed
        )
        XCTAssertEqual(
            SubscriptionEntitlementEvaluator.resolve(
                verified: [expired],
                sawUnverified: true,
                offeredProductIDs: offered,
                now: now
            ),
            .failed
        )
        let active = facts(
            productID: SubscriptionCatalog.monthlyID,
            expiration: now.addingTimeInterval(10),
            payment: .freeTrial,
            introductory: true
        )
        guard case .active = SubscriptionEntitlementEvaluator.resolve(
            verified: [active],
            sawUnverified: true,
            offeredProductIDs: offered,
            now: now
        ) else {
            XCTFail("A verified trial still wins")
            return
        }
    }

    func testTrialDayCountUsesDaysAndWeeksOnly() {
        XCTAssertEqual(SubscriptionPeriodMath.trialDays(unit: .day, value: 7, periodCount: 1), 7)
        XCTAssertEqual(SubscriptionPeriodMath.trialDays(unit: .day, value: 1, periodCount: 7), 7)
        XCTAssertEqual(SubscriptionPeriodMath.trialDays(unit: .week, value: 1, periodCount: 1), 7)
        XCTAssertNil(SubscriptionPeriodMath.trialDays(unit: .month, value: 1, periodCount: 1))
        XCTAssertNil(SubscriptionPeriodMath.trialDays(unit: .year, value: 1, periodCount: 1))
        XCTAssertNil(SubscriptionPeriodMath.trialDays(unit: .day, value: 0, periodCount: 1))
    }

    func testSearchOpensTheSubscriptionScreen() {
        let entry = AppSearchCatalog.entries.first { $0.id == "settings.subscription" }
        XCTAssertEqual(entry?.titleKey, "settings.subscription")
        XCTAssertEqual(entry?.destination, .settings(.page(.subscription)))
        let manage = AppSearchCatalog.entries.first { $0.id == "settings.subscription.manage" }
        XCTAssertEqual(manage?.destination, .settings(.page(.subscription)))
        let hits = AppSearch.results(query: "subskrypcja", localize: { _ in [] })
        XCTAssertEqual(hits.first?.id, "settings.subscription")
        XCTAssertEqual(
            AppSearch.results(query: "subscription", localize: { _ in [] }).first?.id,
            "settings.subscription"
        )
    }

    func testLegalLinksUseTheRepoPrivacyPolicyAndApplesEULA() {
        XCTAssertEqual(
            SubscriptionLegal.privacyPolicyURL.absoluteString,
            "https://github.com/grandelevas/WakeMeUp/blob/main/docs/privacy-policy.md"
        )
        XCTAssertEqual(
            SubscriptionLegal.termsOfUseURL.absoluteString,
            "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/"
        )
        XCTAssertEqual(
            SubscriptionLegal.manageSubscriptionsURL.absoluteString,
            "https://apps.apple.com/account/subscriptions"
        )
    }

    private func facts(
        productID: String,
        expiration: Date,
        payment: SubscriptionOfferPayment?,
        introductory: Bool,
        revoked: Bool = false
    ) -> SubscriptionTransactionFacts {
        SubscriptionTransactionFacts(
            productID: productID,
            expirationDate: expiration,
            revocationDate: revoked ? now : nil,
            offerPayment: payment,
            isIntroductory: introductory
        )
    }
}
