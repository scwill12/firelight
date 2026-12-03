import DesignSystem
import SwiftUI

/// Pairing one kind of reader, and whether to offer to connect it when a book
/// plays. The same two sections for an X4 and a Kindle, which differ only in
/// what the person is told to do on the device.
struct ReaderPairingSection: View {
    let kind: X4Radio.Kind

    @Environment(AppEnvironment.self) private var environment

    private var x4: X4ReadAlongController { environment.x4 }
    private var saved: X4Radio.Reader? { x4.radio.saved(for: kind) }

    var body: some View {
        Section {
            if let saved {
                LabeledContent(L("Paired"), value: saved.name)
                Button(L("Forget this reader"), role: .destructive) { x4.radio.forget(kind) }
            } else {
                Button {
                    x4.radio.scan(for: kind)
                } label: {
                    Label(L("Look for a reader"), systemImage: "dot.radiowaves.left.and.right")
                }
                if x4.radio.state == .scanning, x4.radio.discovered.isEmpty {
                    HStack(spacing: Spacing.s) {
                        ProgressView()
                        Text(L("Looking for the reader…"))
                            .foregroundStyle(Palette.secondaryText)
                    }
                }
                ForEach(x4.radio.discovered) { reader in
                    Button(reader.name) { x4.radio.pair(reader) }
                }
                if case .unavailable(let reason) = x4.radio.state {
                    Text(reason == .notAllowed
                         ? L("Allow Bluetooth for Firelight in Settings to find the reader.")
                         : L("Turn Bluetooth on to find the reader."))
                        .font(.footnote)
                        .foregroundStyle(Palette.secondaryText)
                }
            }
        } header: {
            Text(L("Bluetooth"))
        } footer: {
            Text(kind == .kindle
                 ? L("On the Kindle, open a book in Shelfbound and turn on Read along from its menu. It shows up here while the book is open.")
                 : L("On the reader, turn on Read Along in Settings and open a book. It shows up here while the book is open."))
        }
        .onDisappear { x4.radio.stopScan() }

        Section {
            Toggle(isOn: Binding(
                get: { x4.offersConnections },
                set: { x4.offersConnections = $0 }
            )) {
                Text(L("Offer to connect when I play"))
            }
        } footer: {
            Text(L("When a paired reader is around and the book playing has an ebook, Firelight asks whether to connect. You can also connect and disconnect from the player at any time."))
        }
    }
}
