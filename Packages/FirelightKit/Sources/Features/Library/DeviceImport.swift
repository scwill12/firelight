import SwiftUI
import UniformTypeIdentifiers

/// Presents the file picker for the on-device library and imports what is
/// chosen. A modifier, because the library has two places that offer it (the
/// Home empty state and Browse) and neither should own the result handling.
private struct DeviceFileImporter: ViewModifier {
    @Binding var isPresented: Bool
    @Environment(AppEnvironment.self) private var environment

    func body(content: Content) -> some View {
        content
            // Any file, then sorted out by what the importer recognises: the
            // system has no content type for a `.cbz` or a `.m4b` that all
            // devices agree on, and a picker that greys out a file the app
            // can open is worse than one that explains why it cannot.
            .fileImporter(
                isPresented: $isPresented,
                allowedContentTypes: [.item],
                allowsMultipleSelection: true
            ) { result in
                guard case .success(let urls) = result, !urls.isEmpty else { return }
                Task { await environment.importFiles(urls) }
            }
    }
}

extension View {
    func deviceFileImporter(isPresented: Binding<Bool>) -> some View {
        modifier(DeviceFileImporter(isPresented: isPresented))
    }
}
