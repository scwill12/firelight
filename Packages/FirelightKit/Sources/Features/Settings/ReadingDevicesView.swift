import DesignSystem
import SwiftUI

/// Every device a book can go to, in one list. Each row says whether the
/// device is set up and opens its own settings, so a new device is a new row
/// here and nothing else in Settings.
struct ReadingDevicesView: View {
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        List {
            Section {
                ForEach(CompanionDevice.allCases) { device in
                    NavigationLink {
                        DeviceSettings(device: device)
                    } label: {
                        LabeledContent {
                            Text(device.status(in: environment))
                                .foregroundStyle(Palette.secondaryText)
                        } label: {
                            Label(device.name, systemImage: device.symbol)
                        }
                    }
                }
                NavigationLink {
                    KindleDevicesView()
                } label: {
                    Label(L("Kindle by email"), systemImage: "paperplane")
                }
            } footer: {
                Text(L("A device appears when you send a book or read along once it is set up here. Kindle by email sends ebooks to a Kindle's address, with no pairing."))
            }
        }
        .navigationTitle(Text(L("Reading devices")))
        .navigationBarTitleDisplayMode(.inline)
    }
}
