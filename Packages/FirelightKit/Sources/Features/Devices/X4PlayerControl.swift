import DesignSystem
import ReadAlongKit
import SwiftUI

/// The X4 in the full player: one line that says where the reader stands and, a
/// tap away, what can be done about it. Shown only when a reader is paired and
/// the book playing has an ebook to read along with, so it never gets in the
/// way of a book it cannot serve.
struct X4PlayerControl: View {
    let primary: Color
    let accent: Color

    @Environment(AppEnvironment.self) private var environment

    private var x4: X4ReadAlongController { environment.x4 }

    var body: some View {
        VStack(spacing: Spacing.xs) {
            control
            if let note = x4.note {
                Text(verbatim: note)
                    .font(Typography.caption)
                    .foregroundStyle(primary.opacity(0.75))
                    .transition(.opacity)
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: x4.note)
        .sensoryFeedback(.success, trigger: x4.noteCount)
        .sensoryFeedback(.selection, trigger: x4.connection)
    }

    @ViewBuilder
    private var control: some View {
        switch x4.connection {
        case .off:
            offControl

        case .searching:
            Menu {
                Button(L("Stop looking"), role: .cancel) { x4.disconnect() }
            } label: {
                capsule(symbol: nil, text: L("Looking for your \(name)…"), tint: primary.opacity(0.7), isBusy: true)
            }

        case .notFound:
            Menu {
                Button { x4.retry() } label: { Label(L("Try again"), systemImage: "arrow.clockwise") }
                Button(L("Stop looking"), role: .cancel) { x4.disconnect() }
            } label: {
                capsule(symbol: "exclamationmark.circle", text: L("Can't find your \(name)"), tint: primary.opacity(0.7))
            }
            .accessibilityHint(L("Make sure a book is open on it, with Read Along turned on."))

        case .connected:
            Menu {
                Section {
                    Button { x4.moveReaderHere() } label: {
                        Label(L("Move the \(name) to this point"), systemImage: "arrow.right.to.line")
                    }
                    Button { x4.jumpToReader() } label: {
                        Label(L("Jump to the \(name)'s page"), systemImage: "arrow.left.to.line")
                    }
                }
                Section {
                    Button(role: .destructive) { x4.disconnect() } label: {
                        Label(L("Disconnect"), systemImage: "xmark.circle")
                    }
                }
            } label: {
                capsule(symbol: "e.square.fill", text: connectedText, tint: accent)
            }
            .accessibilityLabel(L("\(name) connected"))
            .accessibilityHint(L("Opens options for the \(name)."))
        }
    }

    private var connectedText: String {
        if let battery = x4.radio.status?.batteryPercent {
            return L("\(name) connected · \(battery)%")
        }
        return L("\(name) connected")
    }

    private var name: String { x4.readerName }

    /// One button when one reader is paired; a menu of them when there are two,
    /// so the choice is made at the moment it matters and never in Settings.
    @ViewBuilder
    private var offControl: some View {
        let kinds = x4.radio.pairedKinds
        if kinds.count > 1 {
            Menu {
                ForEach(kinds, id: \.self) { kind in
                    Button { Task { await x4.connect(on: kind) } } label: {
                        Label(kind.defaultName, systemImage: kind == .kindle ? "book.closed" : "e.square")
                    }
                }
            } label: {
                capsule(symbol: "dot.radiowaves.left.and.right", text: L("Read along on…"), tint: primary.opacity(0.7))
            }
            .accessibilityHint(L("Turns the pages on one of your readers as the audiobook plays."))
        } else if let kind = kinds.first {
            Button {
                Task { await x4.connect(on: kind) }
            } label: {
                capsule(symbol: kind == .kindle ? "book.closed" : "e.square", text: L("Connect to \(kind.defaultName)"), tint: primary.opacity(0.7))
            }
            .buttonStyle(.plain)
            .accessibilityHint(L("Turns the pages on your \(kind.defaultName) as the audiobook plays."))
        }
    }

    private func capsule(symbol: String?, text: String, tint: Color, isBusy: Bool = false) -> some View {
        HStack(spacing: Spacing.xs) {
            if isBusy {
                ProgressView().controlSize(.small).tint(tint)
            } else if let symbol {
                Image(systemName: symbol)
            }
            Text(verbatim: text)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .font(Typography.duration)
        .foregroundStyle(tint)
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.xs)
        .background(tint.opacity(0.12), in: Capsule())
        .contentShape(Capsule())
    }
}
