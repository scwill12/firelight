import SwiftUI
import UIKit

public extension View {
    /// A sideways scroller that behaves.
    ///
    /// Two things made a row of shelves feel loose. A row that already fits
    /// the screen — a shelf with one book on it — still rubber-banded sideways
    /// under a thumb; and a drag that was meant to scroll the page, but
    /// wandered a few degrees off vertical, was taken as a sideways swipe and
    /// dragged the whole row. So: no bounce unless there is something to
    /// scroll to, and once a drag has chosen an axis it keeps it.
    ///
    /// SwiftUI has a modifier for the first and none for the second, which is
    /// why the second reaches into the `UIScrollView` underneath.
    func steadyHorizontalScroll() -> some View {
        scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .background(DirectionalLock())
    }
}

/// Switches on `isDirectionalLockEnabled` for the scroll view it sits inside.
private struct DirectionalLock: UIViewRepresentable {
    func makeUIView(context: Context) -> LockView { LockView() }
    func updateUIView(_ view: LockView, context: Context) { view.lock() }

    final class LockView: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isHidden = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            lock()
        }

        func lock() {
            var candidate = superview
            while let view = candidate {
                if let scroll = view as? UIScrollView {
                    scroll.isDirectionalLockEnabled = true
                    return
                }
                candidate = view.superview
            }
        }
    }
}
