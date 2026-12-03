import DesignSystem
import SwiftUI

/// Pairing a Kindle running Shelfbound. There is no Wi-Fi route and no page
/// sync setting here: the Kindle downloads the book itself, and the map is
/// built by the same check as the X4's, which lives on the book's own page.
struct KindleSettingsView: View {
    var body: some View {
        Form {
            ReaderPairingSection(kind: .kindle)
        }
        .navigationTitle(Text(L("Kindle")))
        .navigationBarTitleDisplayMode(.inline)
    }
}
