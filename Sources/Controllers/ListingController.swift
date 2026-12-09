import Foundation

/// Loads the content of the displayed directory from disk and merges it with the summary tree.
///
/// Files come straight from the directory listing. Sub-directory sizes come from the
/// summary tree; directories too small to have a node there are measured on demand.
@MainActor
final class ListingController {
    let state: ListingState
    let store: FileStore

    private var entries: [DirectoryEntry] = []
    /// Sizes of sub-directories that are not in the summary tree, measured for this listing.
    private var measured: [String: Totals] = [:]
    private var needsMeasure: [String] = []
    private var loadTask: Task<Void, Never>?
    private var measureTask: Task<Void, Never>?
    private var generation = 0

    private static let measureConcurrency = 8

    init(state: ListingState, store: FileStore) {
        self.state = state
        self.store = store
    }

    /// Displays the directory at `path` (or nothing for `nil`).
    func show(path: String?) {
        guard path != state.path else { return }
        state.path = path
        state.items = []
        load()
    }

    /// Re-reads the displayed directory from disk, keeping the current rows until it is done.
    func reload() {
        load()
    }

    /// Call when the summary tree or the scanning state changed: refreshes sizes without touching the disk.
    func treeDidChange() {
        guard state.path != nil, !state.isLoading, !state.isUnreadable else { return }
        rebuild()
    }

    /// Waits until the listing and all on-demand measurements are finished.
    func waitUntilIdle() async {
        while true {
            if let loadTask { await loadTask.value; continue }
            if let measureTask { await measureTask.value; continue }
            return
        }
    }

    // MARK: - Internals

    private func load() {
        generation += 1
        let gen = generation
        loadTask?.cancel()
        measureTask?.cancel()
        measureTask = nil
        measured = [:]
        needsMeasure = []

        guard let path = state.path else {
            loadTask = nil
            entries = []
            state.items = []
            state.isLoading = false
            state.isUnreadable = false
            state.directoryTotals = Totals()
            return
        }

        state.isLoading = true
        let scanner = store.scanner
        loadTask = Task { [weak self] in
            let listed = await scanner.list(at: URL(fileURLWithPath: path, isDirectory: true))
            guard let self, self.generation == gen else { return }
            self.loadTask = nil
            self.state.isLoading = false
            self.state.isUnreadable = listed == nil
            self.entries = listed ?? []
            self.rebuild()
        }
    }

    /// Turns the raw listing into rows, taking directory sizes from the summary tree.
    private func rebuild() {
        guard let path = state.path else { return }
        let node = store.node(atPath: path)
        // While a scan is running below an unfinished part of the tree, missing sizes are simply not known yet.
        let anchor = node ?? store.nearestNode(atOrAbove: path)
        let stillScanning = store.isScanning && !(anchor?.isComplete ?? false)

        var items: [ListedItem] = []
        items.reserveCapacity(entries.count)
        var sum = Totals()
        var toMeasure: [String] = []

        for entry in entries {
            var totals: Totals?
            if !entry.isDirectory {
                totals = Totals(size: entry.size, logicalSize: entry.logicalSize, files: 1, folders: 0)
            } else if let child = node?.child(named: entry.name), child.isComplete || store.isScanning {
                totals = child.totals
            } else if let known = measured[entry.name] {
                totals = known
            } else if !stillScanning {
                // Too small for the summary tree (or left over from a cancelled scan): measure it now.
                toMeasure.append(entry.name)
            }

            if let totals {
                sum += totals
                if entry.isDirectory { sum.folders += 1 }
            }
            items.append(ListedItem(id: entry.name, kind: entry.isDirectory ? .directory : .file, totals: totals))
        }
        items.sort(by: ListedItem.bySizeDescending)

        state.items = items
        if let node, node.isComplete || store.isScanning {
            state.directoryTotals = node.totals
        } else {
            state.directoryTotals = sum
        }

        needsMeasure = toMeasure
        startMeasuring(path: path)
    }

    private func startMeasuring(path: String) {
        guard measureTask == nil, !needsMeasure.isEmpty else { return }
        let names = needsMeasure
        let gen = generation
        let scanner = store.scanner

        measureTask = Task { [weak self] in
            await withTaskGroup(of: (String, Totals).self) { group in
                var iterator = names.makeIterator()
                func addNext() {
                    guard let name = iterator.next() else { return }
                    let url = URL(fileURLWithPath: PathUtil.join(path, name), isDirectory: true)
                    group.addTask { (name, await scanner.measure(at: url)) }
                }
                for _ in 0..<Self.measureConcurrency { addNext() }

                var sinceRefresh = 0
                for await (name, totals) in group {
                    guard let self, self.generation == gen, !Task.isCancelled else {
                        group.cancelAll()
                        return
                    }
                    self.measured[name] = totals
                    sinceRefresh += 1
                    if sinceRefresh >= 256 {
                        sinceRefresh = 0
                        self.rebuild()
                    }
                    addNext()
                }
            }
            guard let self, self.generation == gen, !Task.isCancelled else { return }
            self.measureTask = nil
            self.rebuild()
        }
    }
}
