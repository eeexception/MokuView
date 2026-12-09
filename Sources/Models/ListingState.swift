import Foundation
import Observation

/// One row of the directory being displayed.
struct ListedItem: Identifiable, Equatable, Sendable {
    enum Kind: Sendable { case file, directory, freeSpace }

    /// Never a valid file name, so it cannot clash with a real item.
    static let freeSpaceId = "/free-space"

    /// The item's name — unique within its directory.
    let id: String
    let kind: Kind
    /// `nil` while the size of a sub-directory is still being worked out.
    var totals: Totals?

    var name: String { kind == .freeSpace ? "Free Space" : id }
    var isDirectory: Bool { kind == .directory }
    var size: Int64 { totals?.size ?? 0 }

    /// Biggest first; items without a size yet go last.
    static func bySizeDescending(_ a: ListedItem, _ b: ListedItem) -> Bool {
        if (a.totals == nil) != (b.totals == nil) { return a.totals != nil }
        return a.size != b.size ? a.size > b.size : a.id < b.id
    }
}

/// The content of the directory currently shown in the right-hand pane.
/// Read live from disk, so it holds every file — but only for this one directory.
@Observable
@MainActor
final class ListingState {
    /// Absolute path of the displayed directory.
    var path: String?
    var items: [ListedItem] = []
    var isLoading = false
    /// The directory could not be read (no permission, or it no longer exists).
    var isUnreadable = false
    /// Totals of the displayed directory itself.
    var directoryTotals = Totals()
}
