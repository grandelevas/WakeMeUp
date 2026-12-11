import SwiftUI

struct NapView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSearchRouter.self) private var router
    @Environment(\.appAccent) private var appAccent
    @State private var guideExpanded = false
    @State private var factsExpanded = false

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 28) {
                    lengthPicker
                        .padding(.top, 24)
                        .id(NapSearchAnchor.length.rawValue)

                    Group {
                        if let fire = model.activeNapFireDate {
                            running(until: fire)
                        } else {
                            startButton
                        }
                    }
                    .id(NapSearchAnchor.start.rawValue)

                    if let failure = model.scheduleFailure, !failure.isEmpty, model.activeNapFireDate == nil {
                        Text(failure)
                            .font(.subheadline)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                    }

                    education
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .navigationTitle("nap.title")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    OpenSettingsLink()
                }
            }
            .appSearch(tab: .nap)
            .onChange(of: router.napAnchor) { _, _ in consumeNapSearch(proxy) }
            .onChange(of: model.selectedTab) { _, _ in consumeNapSearch(proxy) }
            }
        }
        .accessibilityIdentifier("nap-screen")
    }

    private func consumeNapSearch(_ proxy: ScrollViewProxy) {
        guard model.selectedTab == .nap, let anchor = router.napAnchor else { return }
        router.napAnchor = nil
        switch anchor {
        case .guide: guideExpanded = true
        case .facts: factsExpanded = true
        case .length, .start: break
        }
        DispatchQueue.main.async {
            proxy.scrollTo(anchor.rawValue, anchor: .top)
        }
    }

    private var lengthPicker: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("nap.length")
                .font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(NapSettings.presets, id: \.self) { minutes in
                    Button {
                        model.setNapMinutes(minutes)
                    } label: {
                        Text(String(format: String(localized: "nap.minutes"), minutes))
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .foregroundStyle(model.napMinutes == minutes ? Color.white : Color.primary)
                            .background(
                                model.napMinutes == minutes ? appAccent : Color.secondary.opacity(0.15),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(model.activeNapFireDate != nil)
                    .accessibilityIdentifier("nap-preset-\(minutes)")
                }
            }
            Stepper(
                value: Binding(
                    get: { model.napMinutes },
                    set: { model.setNapMinutes($0) }
                ),
                in: NapSettings.minimumMinutes...NapSettings.maximumMinutes,
                step: NapSettings.stepMinutes
            ) {
                Text(String(format: String(localized: "nap.customMinutes"), model.napMinutes))
            }
            .disabled(model.activeNapFireDate != nil)
        }
    }

    private var startButton: some View {
        VStack(spacing: 8) {
            Button {
                Task { await model.startNap() }
            } label: {
                Text("😴")
                    .font(.system(size: 128))
                    .frame(width: 220, height: 220)
                    .background(appAccent.opacity(0.16), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("nap.start")
            .accessibilityIdentifier("start-nap")
            Text("nap.start")
                .font(.headline)
        }
    }

    private func running(until fire: Date) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = NapCountdown.remaining(until: fire, now: context.date)
            VStack(spacing: 16) {
                Text("😴")
                    .font(.system(size: 72))
                Text(NapCountdown.clock(left))
                    .font(.system(size: 72, weight: .thin, design: .rounded))
                    .monospacedDigit()
                    .accessibilityIdentifier("nap-countdown")
                Text(String(format: String(localized: "nap.running"), fire.formatted(date: .omitted, time: .shortened)))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("nap.cancel") {
                    Task { await model.cancelNap() }
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("cancel-nap")
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var education: some View {
        VStack(spacing: 12) {
            educationSection(
                title: "nap.guide.title",
                intro: "nap.guide.intro",
                items: [
                    "nap.guide.short",
                    "nap.guide.early",
                    "nap.guide.quiet",
                    "nap.guide.alarm",
                    "nap.guide.after"
                ],
                isExpanded: $guideExpanded,
                id: NapSearchAnchor.guide.rawValue
            )
            educationSection(
                title: "nap.facts.title",
                intro: "nap.facts.intro",
                items: [
                    "nap.facts.coffee",
                    "nap.facts.legs",
                    "nap.facts.famous",
                    "nap.facts.rest"
                ],
                isExpanded: $factsExpanded,
                id: NapSearchAnchor.facts.rawValue
            )
        }
    }

    private func educationSection(
        title: LocalizedStringKey,
        intro: LocalizedStringKey,
        items: [String],
        isExpanded: Binding<Bool>,
        id: String
    ) -> some View {
        DisclosureGroup(isExpanded: isExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                Text(intro)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(items, id: \.self) { item in
                    HStack(alignment: .top, spacing: 8) {
                        Text("•")
                        Text(LocalizedStringKey(item))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.top, 8)
        } label: {
            Text(title)
                .font(.headline)
                .foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.bar, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .id(id)
    }
}
