import DesignSystem
import Persistence
import ReaderKit
import SwiftUI

/// The Kindles in the house, each with a name on it.
///
/// Managed here rather than in the export sheet because you set a Kindle up
/// once and send to it for years; typing an address every time was the old
/// behaviour and it only ever fitted a household of one.
struct KindleDevicesView: View {
    @State private var devices: [KindleDevice] = []
    @State private var editing: KindleDevice?
    @State private var isAdding = false

    private let store = KindleDeviceStore()

    var body: some View {
        List {
            Section {
                if devices.isEmpty {
                    Text(L("No Kindles yet."))
                        .foregroundStyle(Palette.secondaryText)
                } else {
                    ForEach(devices) { device in
                        Button {
                            editing = device
                        } label: {
                            VStack(alignment: .leading, spacing: Spacing.hair) {
                                Text(verbatim: device.displayName)
                                    .foregroundStyle(Palette.primaryText)
                                Text(verbatim: device.address)
                                    .font(Typography.caption)
                                    .foregroundStyle(Palette.secondaryText)
                            }
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets { store.remove(id: devices[index].id) }
                        reload()
                    }
                }

                Button {
                    isAdding = true
                } label: {
                    Label(L("Add a Kindle"), systemImage: "plus")
                }
            } footer: {
                Text(L("Saved on this device only. Firelight hands the book to your own mail app and never sends it anywhere itself."))
            }

            Section {
                Text(verbatim: KindleDelivery.approvedSenderNotice)
                    .font(Typography.caption)
                    .foregroundStyle(Palette.secondaryText)
            } header: {
                Text(L("Before you send"))
            }
        }
        .firelightPage()
        .navigationTitle(Text(L("Kindles")))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $isAdding) {
            KindleDeviceEditor(device: nil) { saved in
                store.save(saved)
                reload()
            }
        }
        .sheet(item: $editing) { device in
            KindleDeviceEditor(device: device) { saved in
                store.save(saved)
                reload()
            }
        }
        .task {
            // An address saved before this screen existed becomes the first
            // entry, so nobody has to type it again.
            store.adoptLegacyAddress(named: L("My Kindle"))
            reload()
        }
    }

    private func reload() { devices = store.devices() }
}

/// Adding or renaming one Kindle.
struct KindleDeviceEditor: View {
    let device: KindleDevice?
    let onSave: (KindleDevice) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var address = ""

    private var trimmedAddress: String {
        address.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The same rule the send path uses, so the sheet cannot save something
    /// the export screen would then refuse.
    private var addressProblem: String? {
        guard !trimmedAddress.isEmpty else { return nil }
        return KindleDelivery.isValidKindleAddress(trimmedAddress)
            ? nil
            : L("That doesn't look like a Kindle address. It should end in @kindle.com.")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(L("Name"), text: $name)
                        .textInputAutocapitalization(.words)
                } footer: {
                    Text(L("Whose Kindle this is, so you can tell them apart when you send."))
                }

                Section {
                    TextField(L("Kindle email address"), text: $address)
                        .textContentType(.emailAddress)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    if let addressProblem {
                        Text(verbatim: addressProblem)
                            .font(Typography.caption)
                            .foregroundStyle(Palette.notice)
                    }
                }
            }
            .firelightPage()
            .navigationTitle(Text(device == nil ? L("Add a Kindle") : L("Edit Kindle")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Save")) {
                        onSave(KindleDevice(
                            id: device?.id ?? UUID(),
                            name: name,
                            address: trimmedAddress
                        ))
                        dismiss()
                    }
                    .disabled(trimmedAddress.isEmpty || addressProblem != nil)
                }
            }
            .onAppear {
                name = device?.name ?? ""
                address = device?.address ?? ""
            }
        }
    }
}
