import Foundation
import Observation

@Observable
@MainActor
final class NavigationState {
    /// Absolute path of the directory being viewed.
    var selection: String?
    /// Paths of the expanded sidebar rows.
    var expandedIds: Set<String> = []
    var history: [String] = []
}
