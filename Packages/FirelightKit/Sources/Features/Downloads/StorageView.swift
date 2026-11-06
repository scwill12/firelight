import DesignSystem
import DownloadKit
import SwiftUI

/// What is on the device, and how to get rid of it.
struct StorageView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var sortBySize = true

    private var downloads: DownloadsController { environment.downloads }

    private var capChoices: [Int] { SmartDownloadRules.capChoicesGB }

    /// The stored cap snapped to a choice the picker has, so a value written
    /// by a future build still shows something selected.
    private var capChoice: Int {
        let gigabytes = Int(downloads.rules.storageCapBytes / 1_000_000_000)
        return capChoices.min { abs($0 - gigabytes) < abs($1 - gigabytes) } ?? capChoices[0]
    }

    private var sorted: [DownloadSummary] {
        sortBySize
            ? downloads.downloads.sorted { $0.bytesDownloaded > $1.bytesDownloaded }
            : downloads.downloads.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        List {
            Section {
                LabeledContent {
                    Text(verbatim: StorageFormatter.string(fromBytes: downloads.totalBytes))
                        .foregroundStyle(Palette.accent)
                } label: {
                    Text(L("Downloaded"))
                }
            } footer: {
                Text(L("Downloads live in Firelight's own storage and are excluded from iCloud backups."))
            }

            Section {
                Toggle(L("Wi-Fi only"), isOn: Binding(
                    get: { downloads.rules.wifiOnly },
                    set: { downloads.rules.wifiOnly = $0 }
                ))
                Toggle(L("Download the next book in a series"), isOn: Binding(
                    get: { downloads.rules.isAutoDownloadEnabled },
                    set: { downloads.rules.isAutoDownloadEnabled = $0 }
                ))
                Toggle(L("Remove finished books"), isOn: Binding(
                    get: { downloads.rules.isAutoRemoveEnabled },
                    set: { downloads.rules.isAutoRemoveEnabled = $0 }
                ))
                if downloads.rules.isAutoRemoveEnabled {
                    Stepper(
                        value: Binding(
                            get: { downloads.rules.removeFinishedAfterDays },
                            set: { downloads.rules.removeFinishedAfterDays = $0 }
                        ),
                        in: 1...90
                    ) {
                        Text(L("After \(downloads.rules.removeFinishedAfterDays) days"))
                    }
                }
            } header: {
                Text(L("Automatic"))
            } footer: {
                Text(L("The next book is fetched once you're 80% through the current one."))
            }

            Section {
                Toggle(L("Limit storage"), isOn: Binding(
                    get: { downloads.rules.isStorageCapEnabled },
                    set: { downloads.rules.isStorageCapEnabled = $0 }
                ))
                if downloads.rules.isStorageCapEnabled {
                    Picker(L("Keep downloads under"), selection: Binding(
                        get: { capChoice },
                        set: { downloads.rules.storageCapBytes = Int64($0) * 1_000_000_000 }
                    )) {
                        ForEach(capChoices, id: \.self) { gigabytes in
                            Text(L("\(gigabytes) GB")).tag(gigabytes)
                        }
                    }
                    if downloads.isOverStorageCap {
                        Label(L("Over the limit. Only finished books are cleared, so nothing else was removed."), systemImage: "exclamationmark.triangle")
                            .font(Typography.caption)
                            .foregroundStyle(Palette.notice)
                    }
                }
            } header: {
                Text(L("Storage limit"))
            } footer: {
                Text(L("When downloads pass the limit, the books you finished longest ago are removed first. Books you are still listening to are never removed."))
            }

            Section {
                if sorted.isEmpty {
                    Text(L("Nothing downloaded yet"))
                        .foregroundStyle(Palette.secondaryText)
                } else {
                    ForEach(sorted) { download in
                        row(download)
                            .swipeActions {
                                Button(role: .destructive) {
                                    Task { await downloads.remove(itemID: download.itemID) }
                                } label: {
                                    Label(L("Delete"), systemImage: "trash")
                                }
                            }
                    }
                }
            } header: {
                HStack {
                    Text(L("Downloads"))
                    Spacer()
                    Picker(L("Sort"), selection: $sortBySize) {
                        Text(L("Size")).tag(true)
                        Text(L("Title")).tag(false)
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 160)
                }
            }
        }
        .firelightPage()
        .navigationTitle(Text(L("Storage")))
        .navigationBarTitleDisplayMode(.inline)
        .task { await downloads.reload() }
    }

    private func row(_ download: DownloadSummary) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            LabeledContent {
                Text(verbatim: StorageFormatter.string(fromBytes: download.bytesDownloaded))
                    .font(Typography.caption)
                    .foregroundStyle(Palette.secondaryText)
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: download.title)
                        .foregroundStyle(Palette.primaryText)
                        .lineLimit(1)
                    if let author = download.author {
                        Text(verbatim: author)
                            .font(Typography.caption)
                            .foregroundStyle(Palette.secondaryText)
                            .lineLimit(1)
                    }
                }
            }

            switch download.state {
            case .downloading(let fraction), .paused(let fraction):
                ProgressView(value: max(fraction, download.fraction)).tint(Palette.accent)
            case .queued:
                Text(L("Waiting…")).font(Typography.caption).foregroundStyle(Palette.secondaryText)
            case .failed(let reason):
                Text(verbatim: reason).font(Typography.caption).foregroundStyle(Palette.destructive)
            case .downloaded, .notDownloaded:
                EmptyView()
            }
        }
        .accessibilityElement(children: .combine)
    }
}
