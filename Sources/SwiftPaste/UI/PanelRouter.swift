import Combine
import Foundation

/// Drives which screen the panel shows. Shared so the status-item menu and the
/// settings screen can also navigate to About.
@MainActor
final class PanelRouter: ObservableObject {
    enum Route: Equatable {
        case main
        case snippets
        case settings
        case about
    }

    @Published var route: Route = .main
    /// Bumped every time the panel is shown, so transient UI such as the search
    /// field can reset for a fresh session.
    @Published var presentationCount: UInt = 0
    /// Keyboard navigation requests, posted by the window's key monitor and
    /// consumed by the list. Each new value carries a fresh `id` so repeated
    /// commands still register as changes.
    @Published var command: KeyboardCommand?
    /// Cleared while a modal alert is up so it keeps Return/arrow keys.
    @Published var keyboardNavigationEnabled = true

    struct KeyboardCommand: Equatable {
        enum Kind: Equatable {
            case moveUp
            case moveDown
            case commit
            case quickLook
            case quickSelect(Int)
        }

        let id = UUID()
        let kind: Kind
    }
}
