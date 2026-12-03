import SwiftUI
import UIKit

struct DiagnosticsView: View {
    @Environment(AppModel.self) private var model
    @State private var report = ""
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(report.isEmpty ? String(localized: "diagnostics.empty") : report)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("diagnostics.copy") {
                    UIPasteboard.general.string = report
                    copied = true
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("diagnostics-copy")
                if copied {
                    Text("diagnostics.copied")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding()
        }
        .navigationTitle("diagnostics.title")
        .accessibilityIdentifier("diagnostics-screen")
        .onAppear { report = model.diagnosticsReport() }
    }
}
