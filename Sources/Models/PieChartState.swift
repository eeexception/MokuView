import Foundation
import Observation

@Observable
@MainActor
final class PieChartState {
    var selectedAngle: Int64?
    /// Ids (names) of the rows selected in the table.
    var listSelection = Set<ListedItem.ID>()
    var includeFreeSpace = false
}
