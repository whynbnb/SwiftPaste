import Combine

/// Drives which screen the panel shows. Shared so the status-item menu and the
/// settings screen can also navigate to About.
@MainActor
final class PanelRouter: ObservableObject {
    enum Route: Equatable {
        case main
        case settings
        case about
    }

    @Published var route: Route = .main
    /// Bumped every time the panel is shown, so transient UI such as the search
    /// field can reset for a fresh session.
    @Published var presentationCount: UInt = 0
}
