import Foundation

/// One sector of the pie chart.
struct ChartSlice: Identifiable, Equatable {
    enum Kind { case item, other, freeSpace }
    
    let id: String
    let label: String
    let size: Int64
    let kind: Kind
    /// Name of the directory to open when the sector is clicked, if it stands for one.
    let directoryName: String?
}

@MainActor
final class PieChartController {
    let state: PieChartState
    let store: FileStore
    
    /// The chart shows at most this many individual items; the rest is merged into "Other".
    /// A directory can hold hundreds of thousands of entries — far more than a chart can draw.
    static let maxSlices = 14
    /// Never a valid file name.
    private static let otherSliceId = "/other"
    
    init(state: PieChartState, store: FileStore) {
        self.state = state
        self.store = store
    }
    
    func toggleFreeSpace(_ include: Bool) {
        state.includeFreeSpace = include
    }
    
    func setAngleSelection(_ angle: Int64?) {
        state.selectedAngle = angle
    }
    
    func setListSelection(_ selection: Set<ListedItem.ID>) {
        state.listSelection = selection
    }
    
    /// Free bytes on the volume that holds `path`.
    func freeSpace(atPath path: String) -> Int64? {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        guard let available = (try? store.provider.resourceValues(for: url, keys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity else { return nil }
        return Int64(available)
    }
    
    /// Rows for the table: the directory's items plus, if enabled, a "Free Space" pseudo-row.
    func displayItems(_ items: [ListedItem], path: String) -> [ListedItem] {
        guard state.includeFreeSpace, let free = freeSpace(atPath: path) else { return items }
        return items + [ListedItem(id: ListedItem.freeSpaceId, kind: .freeSpace, totals: Totals(size: free, logicalSize: free))]
    }
    
    /// Sectors for the chart: the biggest items, an aggregated "Other", and optionally free space.
    func chartSlices(from displayItems: [ListedItem]) -> [ChartSlice] {
        var freeSpace: ListedItem?
        var items: [ListedItem] = []
        for item in displayItems {
            if item.kind == .freeSpace {
                freeSpace = item
            } else if item.size > 0 {
                items.append(item)
            }
        }
        items.sort(by: ListedItem.bySizeDescending)
        
        var slices = items.prefix(Self.maxSlices).map {
            ChartSlice(id: $0.id, label: $0.name, size: $0.size, kind: .item, directoryName: $0.isDirectory ? $0.id : nil)
        }
        if items.count > Self.maxSlices {
            let rest = items.dropFirst(Self.maxSlices)
            slices.append(ChartSlice(
                id: Self.otherSliceId,
                label: "Other (\(rest.count) items)",
                size: rest.reduce(Int64(0)) { $0 + $1.size },
                kind: .other,
                directoryName: nil
            ))
        }
        if let freeSpace, freeSpace.size > 0 {
            slices.append(ChartSlice(id: freeSpace.id, label: freeSpace.name, size: freeSpace.size, kind: .freeSpace, directoryName: nil))
        }
        return slices
    }
    
    /// Maps the angle value picked on the chart to the name of the directory to open.
    func handleAngleSelection(slices: [ChartSlice]) -> String? {
        guard let value = state.selectedAngle else { return nil }
        
        var accumulated: Int64 = 0
        for slice in slices {
            accumulated += slice.size
            if value <= accumulated {
                if let name = slice.directoryName {
                    state.selectedAngle = nil
                    return name
                }
                break
            }
        }
        return nil
    }
    
    /// Unix-style permission string of an item, e.g. "drwxr-xr-x". Read from disk for visible rows only.
    func permissions(of item: ListedItem, inDirectory path: String) -> String {
        let url = URL(fileURLWithPath: PathUtil.join(path, item.id))
        return Self.formatPermissions(store.provider.posixPermissions(for: url), isDirectory: item.isDirectory)
    }
    
    static func formatPermissions(_ mode: UInt16, isDirectory: Bool) -> String {
        var result = isDirectory ? "d" : "-"
        let bits: [(UInt16, Character)] = [
            (0o400, "r"), (0o200, "w"), (0o100, "x"),
            (0o040, "r"), (0o020, "w"), (0o010, "x"),
            (0o004, "r"), (0o002, "w"), (0o001, "x"),
        ]
        for (mask, char) in bits {
            result.append(mode & mask != 0 ? char : "-")
        }
        return result
    }
}
