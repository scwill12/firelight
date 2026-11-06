import DesignSystem
import ReaderKit
import SwiftUI

/// Following along in print: where the listener would be in their own copy.
struct FollowAlongSettingsView: View {
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        List {
            Section {
                Toggle(isOn: Binding(
                    get: { environment.followAlong.isEnabled },
                    set: { environment.followAlong.setEnabled($0) }
                )) {
                    Text(L("Show where I'd be in print"))
                }

                if environment.followAlong.isEnabled {
                    Picker(selection: Binding(
                        get: { environment.followAlong.device },
                        set: { environment.followAlong.setDevice($0) }
                    )) {
                        Text(L("Kindle")).tag(ReadingDevice.kindle)
                        Text(L("Kobo")).tag(ReadingDevice.kobo)
                        Text(L("Nook")).tag(ReadingDevice.nook)
                        Text(L("Apple Books")).tag(ReadingDevice.appleBooks)
                        Text(L("A printed book")).tag(ReadingDevice.print)
                    } label: {
                        Text(L("I read on"))
                    }

                    if environment.followAlong.device == .kindle {
                        Picker(selection: Binding(
                            get: { environment.followAlong.kindleModel },
                            set: { environment.followAlong.setKindleModel($0) }
                        )) {
                            Text(L("Kindle")).tag(KindleModel.kindle)
                            Text(L("Paperwhite")).tag(KindleModel.paperwhite)
                            Text(L("Colorsoft")).tag(KindleModel.colorsoft)
                            Text(L("Oasis")).tag(KindleModel.oasis)
                            Text(L("Scribe")).tag(KindleModel.scribe)
                            Text(L("Kindle app")).tag(KindleModel.app)
                        } label: {
                            Text(L("Which one"))
                        }
                    }
                }
            } footer: {
                if environment.followAlong.isEnabled {
                    Text(L("The player shows roughly where you'd be in your own copy. Open a book and set how long your copy is — the number differs for every edition. It's an estimate: the audio is matched to the text evenly, so a long foreword will put it out."))
                } else {
                    Text(L("Shows roughly where you'd be in your own copy of a book while you listen."))
                }
            }

            if environment.followAlong.isEnabled, environment.followAlong.device == .kindle {
                Section {
                    Text(L("A location is the same on every Kindle, so the model only changes where Firelight tells you to look. What makes it accurate is setting the first and last page, and calibrating if the audio opens with a foreword."))
                        .font(Typography.caption)
                        .foregroundStyle(Palette.secondaryText)
                }
            }
        }
        .firelightPage()
        .navigationTitle(Text(L("Follow along in print")))
        .navigationBarTitleDisplayMode(.inline)
    }
}
