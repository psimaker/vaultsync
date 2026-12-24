import SwiftUI

/// The actions the released home screen draws as filled buttons, several of
/// them at once. The redesign fills only the most important one.
enum HomeAction: Hashable {
    /// Selecting Obsidian's folder: access is lost, a vault is not where it
    /// was, or Obsidian cannot show vaults from the selected one.
    case chooseFolder(for: String)
    case acceptShare(id: String)
    case resolveIssue(id: String)
    case answerAsk(String)

    /// A share is accepted into the selected folder, so a folder that has to
    /// be selected again comes before it. An ask is never urgent.
    private var rank: Int {
        switch self {
        case .chooseFolder: 0
        case .acceptShare: 1
        case .resolveIssue: 2
        case .answerAsk: 3
        }
    }

    /// The action that is filled, of those on the screen in their order
    /// there: the first of the most important kind.
    static func filled(of offered: [HomeAction]) -> HomeAction? {
        offered.min { $0.rank < $1.rank }
    }

    func buttonKind(filled: HomeAction?, in revision: DesignRevision = .current) -> VaultButtonStyle.Kind {
        revision == .classic || self == filled ? .primary : .tinted
    }
}
