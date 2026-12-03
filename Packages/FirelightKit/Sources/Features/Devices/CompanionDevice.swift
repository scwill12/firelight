import Persistence
import ReadAlongKit
import SwiftUI

/// A companion reading device that Firelight can hand a book to and read along with.
/// Not `ReadingDevice`, which is the print follow-along's idea of a Kindle model.
///
/// The book page and Settings ask this type, never the X4 directly, so a new
/// device is one case here, one switch arm in each property, and one content
/// view in `CompanionSheet`. Nothing else in the lists needs to grow.
enum CompanionDevice: String, CaseIterable, Identifiable {
    case x4
    case kindle

    var id: String { rawValue }

    var name: String {
        switch self {
        case .x4: L("X4 Pro")
        case .kindle: L("Kindle")
        }
    }

    var symbol: String {
        switch self {
        case .x4: "e.square"
        case .kindle: "book.closed"
        }
    }

    /// A device the person has done something about: paired it, or pointed
    /// Firelight at its address. Only these appear when sending or reading
    /// along, so someone with no device never sees one in a menu.
    @MainActor
    func isSetUp(in environment: AppEnvironment) -> Bool {
        switch self {
        case .x4:
            environment.x4.radio.saved(for: .x4) != nil || environment.x4.host != X4Uploader.defaultHost
        case .kindle:
            environment.x4.radio.saved(for: .kindle) != nil
        }
    }

    /// One short phrase for where the device stands: its paired name, how it is
    /// reached when it is not paired, or that nothing has been done yet.
    @MainActor
    func status(in environment: AppEnvironment) -> String {
        guard isSetUp(in: environment) else { return L("Not set up") }
        switch self {
        case .x4: return environment.x4.radio.saved(for: .x4)?.name ?? L("Wi-Fi")
        case .kindle: return environment.x4.radio.saved(for: .kindle)?.name ?? L("Not set up")
        }
    }

    /// The Bluetooth kind this device is, for the radio.
    var radioKind: X4Radio.Kind {
        switch self {
        case .x4: .x4
        case .kindle: .kindle
        }
    }

    /// Whether this device can do `purpose` with this book. The Kindle takes a
    /// page map for a book it already has from the server, so it needs both
    /// formats for either.
    func accepts(_ purpose: CompanionPurpose, edition: EditionSet) -> Bool {
        guard edition.ebook != nil else { return false }
        switch (self, purpose) {
        case (.x4, .send): return true
        case (.x4, .readAlong), (.kindle, _): return edition.audio != nil
        }
    }

    @MainActor
    static func setUp(in environment: AppEnvironment) -> [CompanionDevice] {
        allCases.filter { $0.isSetUp(in: environment) }
    }
}

/// What a book is being taken to a device for.
enum CompanionPurpose: String, Sendable {
    /// Put the ebook (and its page map) on the device.
    case send
    /// Have the device turn its pages while the audiobook plays.
    case readAlong
}

/// One request to open a device's sheet, so the book page needs a single
/// `sheet(item:)` however many devices there are.
struct CompanionRequest: Identifiable {
    let device: CompanionDevice
    let purpose: CompanionPurpose

    var id: String { "\(device.id).\(purpose.rawValue)" }
}

/// A device's own settings screen. One place that knows which screen goes
/// with which device, so the list, the sheet and the book page agree.
struct DeviceSettings: View {
    let device: CompanionDevice

    var body: some View {
        switch device {
        case .x4: X4SettingsView()
        case .kindle: KindleSettingsView()
        }
    }
}
