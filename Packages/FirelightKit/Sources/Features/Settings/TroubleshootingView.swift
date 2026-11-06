import DesignSystem
import SwiftUI

/// What to look at when something is wrong, and a report to send.
///
/// The self-checks that used to sit in the middle of Settings are here: they
/// matter exactly when something is broken and not otherwise, so they are one
/// tap away instead of between the equalizer and the app icon.
struct TroubleshootingView: View {
    @Environment(AppEnvironment.self) private var environment

    @State private var checks: [FoundationCheck] = []
    @State private var isChecking = true
    @State private var diagnosticsURL: URL?

    var body: some View {
        List {
            Section {
                Button {
                    Task {
                        let report = await environment.diagnosticsReport()
                        diagnosticsURL = DiagnosticsReport.write(report)
                    }
                } label: {
                    Label(L("Export diagnostics"), systemImage: "square.and.arrow.up")
                }
            } footer: {
                Text(L("A report with no token, password, username or server address in it, safe to attach to a bug report."))
            }

            Section {
                LabeledContent {
                    Text(verbatim: environment.device.label).foregroundStyle(Palette.secondaryText)
                } label: {
                    Text(L("This device"))
                }
                if let version = environment.session.activeServerVersion {
                    LabeledContent {
                        Text(verbatim: version.description).foregroundStyle(Palette.secondaryText)
                    } label: {
                        Text(L("Server version"))
                    }
                }
            }

            Section {
                if isChecking {
                    HStack(spacing: Spacing.s) {
                        ProgressView()
                        Text(L("Checking…")).foregroundStyle(Palette.secondaryText)
                    }
                } else {
                    ForEach(checks) { check in
                        LabeledContent {
                            Image(systemName: check.outcome.didPass ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(check.outcome.didPass ? Palette.accent : Palette.destructive)
                                .accessibilityHidden(true)
                        } label: {
                            VStack(alignment: .leading, spacing: Spacing.hair) {
                                Text(verbatim: check.name)
                                Text(verbatim: check.outcome.detail)
                                    .font(Typography.caption)
                                    .foregroundStyle(Palette.secondaryText)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityValue(check.outcome.didPass ? Text(L("Working")) : Text(L("Not working")))
                    }
                }
            } header: {
                Text(L("Self-checks"))
            } footer: {
                Text(L("Firelight shares one container and one Keychain across the app, its widgets, the share extension and the watch app."))
            }
        }
        .firelightPage()
        .navigationTitle(Text(L("Troubleshooting")))
        .navigationBarTitleDisplayMode(.inline)
        .task { await runChecks() }
        .sheet(item: Binding(
            get: { diagnosticsURL.map { ExportFile(url: $0) } },
            set: { if $0 == nil { diagnosticsURL = nil } }
        )) { file in
            ShareSheet(items: [file.url])
        }
    }

    private func runChecks() async {
        isChecking = true
        let checker = environment.checker
        checks = await Task.detached { checker.run() }.value
        isChecking = false
    }
}
