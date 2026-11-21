import Foundation
import ReadiumAdapterGCDWebServer
import ReadiumNavigator
import ReadiumShared
import ReadiumStreamer
import SwiftUI

/// Opens EPUB and CBZ files with Readium.
///
/// One opener and one HTTP server for the whole app: Readium serves a
/// publication's resources over a local server, and standing one up per book
/// would leak ports and sockets.
@MainActor
public final class EPUBPublicationOpener {
    public static let shared = EPUBPublicationOpener()

    /// Readium serves a publication's resources over a local HTTP server, and
    /// the navigator needs it on the main actor. One for the whole app:
    /// standing one up per book would leak ports.
    public let httpServer: HTTPServer

    private init() {
        self.httpServer = GCDHTTPServer(assetRetriever: AssetRetriever(httpClient: DefaultHTTPClient()))
    }

    /// Opens a file from disk.
    ///
    /// The retriever and opener are built per call rather than held: neither
    /// is `Sendable`, so sharing them across the `await` would be a data race
    /// under Swift 6. Building them is cheap compared with parsing a book.
    public nonisolated static func open(fileURL: URL) async throws -> Publication {
        guard let url = FileURL(url: fileURL) else {
            throw ReaderError.fileUnreadable
        }
        let httpClient = DefaultHTTPClient()
        let assetRetriever = AssetRetriever(httpClient: httpClient)
        let opener = PublicationOpener(
            parser: DefaultPublicationParser(
                httpClient: httpClient,
                assetRetriever: assetRetriever,
                pdfFactory: DefaultPDFDocumentFactory()
            )
        )
        let asset = try await assetRetriever.retrieve(url: url).get()
        return try await opener.open(asset: asset, allowUserInteraction: false).get()
    }
}

/// Asks the reader to turn to a place. `id` is what makes a repeat request for
/// the same place a request, not a no-op.
public struct NavigationRequest: Sendable, Equatable {
    public let id = UUID()
    public let locator: Locator
    public let animated: Bool

    public init(locator: Locator, animated: Bool = true) {
        self.locator = locator
        self.animated = animated
    }
}

/// The EPUB reading surface.
public struct EPUBReaderView: UIViewControllerRepresentable {
    private let publication: Publication
    private let initialLocator: Locator?
    private let settings: ReaderSettings
    private let onLocatorChange: (Locator) -> Void
    private let onSelection: (String, Locator) -> Void
    private let navigationRequest: NavigationRequest?
    private let onTap: () -> Void
    private let highlightTitle: String

    /// `highlightTitle` is the name of the item added to the selection menu.
    /// It is passed in because this module has no string catalog of its own.
    public init(
        publication: Publication,
        initialLocator: Locator?,
        settings: ReaderSettings,
        navigationRequest: NavigationRequest? = nil,
        onLocatorChange: @escaping (Locator) -> Void,
        onSelection: @escaping (String, Locator) -> Void = { _, _ in },
        onTap: @escaping () -> Void = {},
        highlightTitle: String = "Highlight"
    ) {
        self.highlightTitle = highlightTitle
        self.onTap = onTap
        self.publication = publication
        self.initialLocator = initialLocator
        self.navigationRequest = navigationRequest
        self.settings = settings
        self.onLocatorChange = onLocatorChange
        self.onSelection = onSelection
    }

    public func makeUIViewController(context: Context) -> UIViewController {
        do {
            var config = EPUBNavigatorViewController.Configuration(
                preferences: Self.preferences(from: settings)
            )
            config.editingActions.append(EditingAction(
                title: highlightTitle,
                action: #selector(EPUBHostViewController.highlightSelection(_:))
            ))
            let navigator = try EPUBNavigatorViewController(
                publication: publication,
                initialLocation: initialLocator,
                config: config,
                httpServer: EPUBPublicationOpener.shared.httpServer
            )
            navigator.delegate = context.coordinator
            context.coordinator.navigator = navigator
            let host = EPUBHostViewController(navigator: navigator)
            host.onHighlight = { [weak coordinator = context.coordinator] text, locator in
                coordinator?.onSelection?(text, locator)
            }
            return host
        } catch {
            // A book Readium cannot open is a real state, not a crash.
            return UIHostingController(rootView: ReaderFailureView())
        }
    }

    public func updateUIViewController(_ controller: UIViewController, context: Context) {
        context.coordinator.onLocatorChange = onLocatorChange
        context.coordinator.onSelection = onSelection
        context.coordinator.onTap = onTap
        guard let navigator = context.coordinator.navigator else { return }
        navigator.submitPreferences(Self.preferences(from: settings))

        if let request = navigationRequest, request.id != context.coordinator.lastRequestID {
            context.coordinator.lastRequestID = request.id
            Task { @MainActor in
                _ = await navigator.go(to: request.locator, options: NavigatorGoOptions(animated: request.animated))
            }
        }
    }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    /// Maps Firelight's settings onto Readium's.
    static func preferences(from settings: ReaderSettings) -> EPUBPreferences {
        EPUBPreferences(
            backgroundColor: Self.color(settings.theme.colors?.background, only: settings.theme == .fireside),
            columnCount: settings.allowsTwoColumns ? nil : .one,
            fontFamily: settings.font.familyName.map { FontFamily(rawValue: $0) },
            fontSize: settings.fontScale,
            hyphens: settings.isHyphenated,
            lineHeight: settings.lineHeight,
            pageMargins: max(0.5, settings.margin / 20),
            scroll: settings.pageTurn == .scroll,
            textAlign: settings.isJustified ? .justify : .start,
            textColor: Self.color(settings.theme.colors?.text, only: settings.theme == .fireside),
            theme: Self.theme(from: settings.theme)
        )
    }

    /// Readium's themes are light, dark and sepia. Fireside is a dark theme
    /// with its own page and text colours, which have to be set outright.
    static func color(
        _ components: (r: Double, g: Double, b: Double)?,
        only applies: Bool
    ) -> ReadiumNavigator.Color? {
        guard applies, let components else { return nil }
        return ReadiumNavigator.Color(uiColor: UIColor(
            red: components.r, green: components.g, blue: components.b, alpha: 1
        ))
    }

    static func theme(from theme: ReaderTheme) -> ReadiumNavigator.Theme? {
        switch theme {
        case .white: .light
        case .sepia: .sepia
        case .grey, .trueBlack, .fireside: .dark
        case .system: nil
        }
    }

    public final class Coordinator: NSObject, EPUBNavigatorDelegate {
        var navigator: EPUBNavigatorViewController?
        var onLocatorChange: ((Locator) -> Void)?
        var onSelection: ((String, Locator) -> Void)?
        var lastRequestID: UUID?
        var onTap: (() -> Void)?

        /// The book's web view takes every touch for itself, so a tap never
        /// reached the SwiftUI gesture laid over it: the bars appeared once
        /// at opening and could not be brought back. Readium reports taps that
        /// were not a link, a selection or a page-edge turn.
        public func navigator(_ navigator: VisualNavigator, didTapAt point: CGPoint) {
            onTap?()
        }

        public func navigator(_ navigator: Navigator, locationDidChange locator: Locator) {
            onLocatorChange?(locator)
        }

        public func navigator(_ navigator: VisualNavigator, didFailToLoadResourceAt href: RelativeURL, withError error: ReadError) {
            // A missing resource inside a book is not worth interrupting a
            // reader for; the page simply renders without it.
        }

        public func navigator(_ navigator: any Navigator, presentError error: NavigatorError) {
            // Readium asks us to present this. Nothing here is actionable by a
            // reader mid-page, so it is swallowed rather than shown.
        }
    }
}

/// Holds the EPUB navigator, and answers the item added to its selection menu.
///
/// A custom `EditingAction` is delivered by selector along the responder
/// chain, and Readium's own initialisers cannot be subclassed, so the handler
/// lives on the controller that wraps the navigator, which is where its
/// documentation says to put it. The selection is read at the moment of the
/// tap, so it can never highlight something other than what was selected.
final class EPUBHostViewController: UIViewController {
    private let navigator: EPUBNavigatorViewController
    var onHighlight: ((String, Locator) -> Void)?

    init(navigator: EPUBNavigatorViewController) {
        self.navigator = navigator
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(navigator)
        navigator.view.frame = view.bounds
        navigator.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(navigator.view)
        navigator.didMove(toParent: self)
    }

    @objc func highlightSelection(_ sender: Any?) {
        guard let selection = navigator.currentSelection,
              let text = Self.passage(from: selection.locator)
        else { return }
        navigator.clearSelection()
        onHighlight?(text, selection.locator)
    }

    /// The selected words, or nil when the selection holds none.
    static func passage(from locator: Locator) -> String? {
        let text = locator.text.highlight?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }
}

struct ReaderFailureView: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "book.closed")
                .font(.largeTitle)
            Text("This book couldn't be opened.")
                .multilineTextAlignment(.center)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
