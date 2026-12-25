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
        return titleWidth > width - 2 * margin ? min(margin, 16) : margin
    }

    func makeUIViewController(context: Context) -> Controller {
        Controller()
    }

    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        /// Before the page's first frame, so the title never moves on screen.
        override func viewIsAppearing(_ animated: Bool) {
            super.viewIsAppearing(animated)
            setMargin()
        }

        /// The page has another width once the device is turned or its window resized.
        override func viewWillLayoutSubviews() {
            super.viewWillLayoutSubviews()
            setMargin()
        }

        private func setMargin() {
            guard let bar = navigationController?.navigationBar else { return }
            let width = view.bounds.width > 0 ? view.bounds.width : bar.bounds.width
            guard let margin = NavigationBarMargin.margin(in: .next, width: width, titleWidth: titleWidth),
                  bar.directionalLayoutMargins.leading != margin else { return }
            bar.directionalLayoutMargins.leading = margin
            bar.directionalLayoutMargins.trailing = margin
        }

        /// At the accessibility sizes only: below them a title that is too long
        /// is a name, and one more letter of it is not worth the shift.
        private var titleWidth: CGFloat {
            guard traitCollection.preferredContentSizeCategory.isAccessibilityCategory,
                  let title = navigationController?.topViewController?.navigationItem.title else { return 0 }
            let size = UIFont.preferredFont(forTextStyle: .largeTitle, compatibleWith: traitCollection).pointSize
            return (title as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: size, weight: .bold)]).width
        }
    }
}
