import SwiftUI

struct SubscriptionView: View {
    var isGate = false
    @Environment(SubscriptionStore.self) private var store
    @Environment(\.appAccent) private var appAccent
    @State private var selectedProductID: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if case .active(let access) = store.entitlement {
                    status(access)
                }
                if store.catalog == .loading {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("subscription-loading")
                }
                plans
                actions
                if store.isPreview, store.catalog != .loading {
                    Text("subscription.preview.note")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("subscription-preview-note")
                }
                if let statusMessage = store.statusMessage {
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("subscription-status")
                }
                legal
            }
            .padding(20)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .background(.background)
        .navigationTitle("subscription.title")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("subscription-screen")
        .interactiveDismissDisabled(isGate)
        .onAppear(perform: alignSelection)
        .onChange(of: store.offers) { _, _ in
            alignSelection()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(headline)
                .font(.title2.weight(.semibold))
            Text(detail)
                .font(.body)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var headline: String {
        if let days = selected?.trialDays {
            String(format: String(localized: "subscription.trial.headline"), days)
        } else {
            String(localized: "subscription.choose")
        }
    }

    private var detail: LocalizedStringKey {
        selected?.trialDays == nil ? "subscription.choose.detail" : "subscription.trial.detail"
    }

    @ViewBuilder
    private var plans: some View {
        VStack(spacing: 12) {
            ForEach(store.offers) { offer in
                planButton(offer)
            }
        }
    }

    private func planButton(_ offer: SubscriptionPlanOffer) -> some View {
        let selected = offer.productID == selectedProductID
        return Button {
            selectedProductID = offer.productID
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(LocalizedStringKey(offer.nameKey))
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    if offer.isRecommended {
                        planBadge("subscription.badge.recommended")
                    }
                    if offer.isEarlyOffer {
                        planBadge("subscription.badge.early")
                    }
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(appAccent)
                            .accessibilityHidden(true)
                    }
                }
                if offer.isEarlyOffer {
                    Text("subscription.plan.early.locked")
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .accessibilityIdentifier("subscription-early-rate")
                }
                if let days = offer.trialDays {
                    Text(String(format: String(localized: "subscription.trial.days"), days))
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                }
                Text(priceLine(offer))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(offer.isRecommended ? appAccent.opacity(0.12) : Color.primary.opacity(0.05))
            )
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(selected ? appAccent : Color.primary.opacity(0.12), lineWidth: selected ? 2 : 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("subscription-plan-\(offer.kind.rawValue)")
        .accessibilityAddTraits(selected ? .isSelected : AccessibilityTraits())
    }

    private func planBadge(_ key: LocalizedStringKey) -> some View {
        Text(key)
            .font(.caption.weight(.semibold))
            .foregroundStyle(appAccent)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(appAccent.opacity(0.15), in: Capsule())
    }

    private var actions: some View {
        VStack(spacing: 12) {
            Button {
                guard let selected else { return }
                Task { await store.purchase(productID: selected.productID) }
            } label: {
                Group {
                    if store.busyAction == .purchase {
                        ProgressView()
                    } else {
                        Text(purchaseTitle)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!store.canPurchase || selected == nil || selectedIsCurrent)
            .accessibilityIdentifier("subscription-purchase")

            Button {
                Task { await store.restore() }
            } label: {
                Group {
                    if store.busyAction == .restore {
                        ProgressView()
                    } else {
                        Text("subscription.restore")
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(store.isBusy)
            .accessibilityIdentifier("subscription-restore")

            Button {
                Task { await store.manage() }
            } label: {
                Group {
                    if store.busyAction == .manage {
                        ProgressView()
                    } else {
                        Text("subscription.manage")
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(store.isBusy)
            .accessibilityIdentifier("subscription-manage")
        }
    }

    private var legal: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(disclosure)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("subscription-disclosure")
            VStack(alignment: .leading, spacing: 8) {
                Link(destination: SubscriptionLegal.privacyPolicyURL) {
                    Text("subscription.privacy")
                }
                .accessibilityIdentifier("subscription-privacy")
                Link(destination: SubscriptionLegal.termsOfUseURL) {
                    Text("subscription.terms")
                }
                .accessibilityIdentifier("subscription-terms")
            }
            .font(.footnote)
        }
    }

    private var selected: SubscriptionPlanOffer? {
        store.offers.first { $0.productID == selectedProductID }
    }

    private var selectedIsCurrent: Bool {
        guard case .active(let access) = store.entitlement else { return false }
        return access.productID == selectedProductID
    }

    private var purchaseTitle: String {
        if selectedIsCurrent {
            return String(localized: "subscription.current")
        }
        if let days = selected?.trialDays {
            return String(format: String(localized: "subscription.startTrial"), days)
        }
        return String(localized: "subscription.subscribe")
    }

    private var disclosure: LocalizedStringKey {
        selected?.trialDays == nil ? "subscription.disclosure.renew" : "subscription.disclosure.trial"
    }

    private func status(_ access: SubscriptionAccess) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(access.isIntroductoryTrial ? "subscription.status.trial" : "subscription.status.active")
                .font(.subheadline.weight(.semibold))
            Text(String(
                format: String(localized: "subscription.status.until"),
                access.expiration.formatted(date: .abbreviated, time: .omitted)
            ))
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .accessibilityIdentifier("subscription-active")
    }

    private func priceLine(_ offer: SubscriptionPlanOffer) -> String {
        switch offer.period {
        case .year(1):
            String(format: String(localized: "subscription.price.year"), offer.displayPrice)
        case .month(1):
            String(format: String(localized: "subscription.price.month"), offer.displayPrice)
        case .week(1):
            String(format: String(localized: "subscription.price.week"), offer.displayPrice)
        case .day(1):
            String(format: String(localized: "subscription.price.day"), offer.displayPrice)
        default:
            String(format: String(localized: "subscription.price.generic"), offer.displayPrice)
        }
    }

    private func alignSelection() {
        let ids = store.offers.map(\.productID)
        if let selectedProductID, ids.contains(selectedProductID) { return }
        selectedProductID = SubscriptionCatalog.preferredProductID(in: store.offers)
    }
}
