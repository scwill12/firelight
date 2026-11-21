import DesignSystem
import ReaderKit
import SwiftUI

/// "Where was I?" — a short recap of the book up to the reader's place.
///
/// The text is cut before it reaches the model, so the recap cannot spoil what
/// comes next, and the model is Apple's on-device one, so nothing leaves the
/// phone. Both are said on the sheet itself, because they are why a reader
/// would trust it.
struct CatchMeUpSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    private enum Phase: Equatable {
        case reading
        case writing
        case done(String)
        case nothingYet
        case unavailable(String)
        case failed
    }

    @State private var phase: Phase = .reading
    private let service = CatchMeUpService()

    private var reader: ReaderController { environment.reader }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    header
                    content
                    Label(
                        L("Written on this device, from the pages before your place only."),
                        systemImage: "lock"
                    )
                    .font(Typography.caption)
                    .foregroundStyle(Palette.secondaryText)
                }
                .padding(Spacing.l)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Palette.background)
            .navigationTitle(L("Catch me up"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Done")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task { await run() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Image(systemName: "flame.fill")
                .font(.largeTitle)
                .foregroundStyle(Palette.ember)
                .symbolEffect(.pulse, isActive: isWorking)
                .accessibilityHidden(true)
            Text(verbatim: reader.title)
                .font(Typography.detailTitle)
            Text(L("Pull up a log. Here's the story so far."))
                .font(Typography.itemSubtitle)
                .foregroundStyle(Palette.secondaryText)
            if let chapter = reader.chapterTitle {
                Text(verbatim: chapter)
                    .font(Typography.itemSubtitle)
                    .foregroundStyle(Palette.secondaryText)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .reading:
            progress(L("Pulling up a log…"))
        case .writing:
            progress(L("Stoking the fire…"))
        case .done(let recap):
            Text(verbatim: recap)
                .font(Typography.body)
                .textSelection(.enabled)
        case .nothingYet:
            Text(L("You've only just begun, so there's nothing to catch up on yet."))
                .font(Typography.body)
                .foregroundStyle(Palette.secondaryText)
        case .unavailable(let message):
            VStack(alignment: .leading, spacing: Spacing.s) {
                Text(verbatim: message)
                    .font(Typography.body)
                Text(L("Catch me up needs Apple Intelligence, which writes the recap on this device."))
                    .font(Typography.caption)
                    .foregroundStyle(Palette.secondaryText)
            }
        case .failed:
            VStack(alignment: .leading, spacing: Spacing.m) {
                Text(L("Couldn't write a recap this time."))
                    .font(Typography.body)
                Button(L("Try again")) {
                    phase = .reading
                    Task { await run() }
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private func progress(_ title: String) -> some View {
        HStack(spacing: Spacing.m) {
            ProgressView()
            Text(verbatim: title)
                .font(Typography.body)
                .foregroundStyle(Palette.secondaryText)
        }
        .accessibilityElement(children: .combine)
    }

    private var isWorking: Bool {
        phase == .reading || phase == .writing
    }

    // MARK: - Running

    @MainActor
    private func run() async {
        // Say so before doing any reading: a device that cannot write the
        // recap should not spend time gathering text for one.
        let availability = service.availability
        guard availability.canRun else {
            phase = .unavailable(availability.message ?? L("Catch me up isn't available on this device."))
            return
        }

        let text = await reader.textSoFar()
        guard !text.isEmpty else {
            phase = .nothingYet
            return
        }

        phase = .writing
        do {
            let recap = try await service.summarise(text)
            phase = recap.isEmpty ? .nothingYet : .done(recap)
        } catch is CancellationError {
            // The sheet went away; nothing to show.
        } catch {
            phase = .failed
        }
    }
}
