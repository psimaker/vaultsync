import SwiftUI
import UIKit

/// Puts the large title of a page on the margin of its content in the
/// redesign. The system draws it on a margin of its own, 16 pt on most
/// iPhones, and only the navigation bar can change that. The bar's buttons and
/// a collapsed title keep the places the system gives them.
struct NavigationBarMargin: UIViewControllerRepresentable {
    /// `nil` leaves the bar as the system sets it up. On a wide page the title
    /// stands on the edge of its content's column. A title that this margin would
    /// cut off keeps the system's one, which cuts off less of it.
    nonisolated static func margin(in revision: DesignRevision, width: CGFloat, titleWidth: CGFloat = 0) -> CGFloat? {
        guard revision == .next else { return nil }
        let margin = VaultFlatList<EmptyView>.margin(in: width)
        return titleWidth > width - 2 * margin ? min(margin, systemMargin) : margin
    }

    /// A large title is one line that never shrinks. One that even the system's
    /// margin cuts off stands in the bar, where the word is whole.
    nonisolated static func putsTitleInBar(width: CGFloat, titleWidth: CGFloat) -> Bool {
        titleWidth > width - 2 * systemMargin
    }

    private nonisolated static let systemMargin: CGFloat = 16

    func makeUIViewController(context: Context) -> Controller {
        Controller()
    }

    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        /// Before the page's first frame, so the title never moves on screen.
        override func viewIsAppearing(_ animated: Bool) {
            super.viewIsAppearing(animated)
            setTitle()
            // A device's page takes a new name as its title while it is shown. After
            // the page's own update, and with a layout: else the bar draws the large
            // title over the page until the next scroll.
            titleChange = page?.navigationItem.observe(\.title) { [weak self] _, _ in
                Task { @MainActor in
                    self?.setTitle()
                    self?.navigationController?.view.setNeedsLayout()
                    self?.navigationController?.view.layoutIfNeeded()
                }
            }
            // An update of the page writes the page's own mode again.
            modeChange = page?.navigationItem.observe(\.largeTitleDisplayMode) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.setTitle() }
            }
        }

        /// The page has another width once the device is turned or its window resized.
        override func viewWillLayoutSubviews() {
            super.viewWillLayoutSubviews()
            setTitle()
        }

        private func setTitle() {
            guard let bar = navigationController?.navigationBar else { return }
            let width = view.bounds.width > 0 ? view.bounds.width : bar.bounds.width
            if let item = page?.navigationItem {
                if NavigationBarMargin.putsTitleInBar(width: width, titleWidth: titleWidth(of: item)) {
                    if item.largeTitleDisplayMode != .never {
                        modeOfPage = item.largeTitleDisplayMode
                        item.largeTitleDisplayMode = .never
                    }
                } else if let mode = modeOfPage {
                    modeOfPage = nil
                    item.largeTitleDisplayMode = mode
                }
            }
            // The bar belongs to the page on top, also when a covered one is laid out.
            let shown = titleWidth(of: navigationController?.topViewController?.navigationItem)
            guard let margin = NavigationBarMargin.margin(in: .next, width: width, titleWidth: shown),
                  bar.directionalLayoutMargins.leading != margin else { return }
            bar.directionalLayoutMargins.leading = margin
            bar.directionalLayoutMargins.trailing = margin
        }

        private var titleChange: NSKeyValueObservation?
        private var modeChange: NSKeyValueObservation?

        /// What the page asked for, while its large title stands in the bar. A
        /// page that has none by itself is left alone.
        private var modeOfPage: UINavigationItem.LargeTitleDisplayMode?

        /// The page this controller stands in, also while another one covers it.
        private var page: UIViewController? {
            sequence(first: self, next: \.parent).first { $0.parent is UINavigationController }
        }

        /// At the accessibility sizes only: below them a title that is too long
        /// is a name, and one more letter of it is not worth the shift.
        private func titleWidth(of item: UINavigationItem?) -> CGFloat {
            guard traitCollection.preferredContentSizeCategory.isAccessibilityCategory, let title = item?.title else { return 0 }
            let size = UIFont.preferredFont(forTextStyle: .largeTitle, compatibleWith: traitCollection).pointSize
            return (title as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: size, weight: .bold)]).width
        }
    }
}
