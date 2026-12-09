import Foundation
import Observation

/// Something the user asked to move to the Trash.
struct TrashRequest: Equatable {
    let name: String
    let isDirectory: Bool
    /// Directory that contains the item.
    let parentPath: String
    /// Space the item occupies, if known.
    let totals: Totals?

    var path: String { PathUtil.join(parentPath, name) }
    var url: URL { URL(fileURLWithPath: path, isDirectory: isDirectory) }
}

@Observable
@MainActor
final class TrashState {
    var showTrashConfirmation = false
    var requests: [TrashRequest] = []
    var trashError: String?
    var showTrashError = false
}
