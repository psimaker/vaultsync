import SwiftUI
import UIKit

/// Puts the large title of a page on the margin of its content in the
/// redesign. The system draws it on a margin of its own, 16 pt on most
/// iPhones, and only the navigation bar can change that. The bar's buttons and
/// a collapsed title keep the places the system gives them.
struct NavigationBarMargin: UIViewControllerRepresentable {
    let margin: CGFloat

    /// `nil` leaves the bar as the system sets it up.
    nonisolated static func margin(in revision: DesignRevision) -> CGFloat? {
        switch revision {
        case .classic: nil
        case .next: VaultLayoutValues.next.gutter
        }
    }

    func makeUIViewController(context: Context) -> Controller {
        Controller()
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.margin = margin
    }

    final class Controller: UIViewController {
        var margin: CGFloat = 0

        /// Before the page's first frame, so the title never moves on screen.
        override func viewIsAppearing(_ animated: Bool) {
            super.viewIsAppearing(animated)
            guard let bar = navigationController?.navigationBar else { return }
            bar.directionalLayoutMargins.leading = margin
            bar.directionalLayoutMargins.trailing = margin
        }
    }
}
