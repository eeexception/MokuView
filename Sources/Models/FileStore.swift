import Foundation
import Observation

/// Owns the summary tree (`DirNode`) and the scan life cycle. MainActor only.
///
/// Scans never touch the attached tree from the background: `DirectoryScanner` hands
/// back detached `Subtree` values and this class splices them in on the MainActor.
@Observable
@MainActor
final class FileStore {
    private(set) var rootNode: DirNode?
    private(set) var isScanning = false
    /// `true` when the last scan was stopped by the user, i.e. the tree is incomplete.
    private(set) var scanWasCancelled = false
    private(set) var currentScannedPath = ""
    private(set) var totalBytesScanned: Int64 = 0
    private(set) var totalFilesScanned = 0
    /// Directories the last scan could not read (typically: no Full Disk Access).
    private(set) var unreadableFolders = 0
    private(set) var scanProgress: Double = 0

    /// Bumped whenever the tree changes. `DirNode` is not observable, so views depend on this.
    private(set) var treeRevision = 0

    let provider: FileSystemProviderType
    let scanner: DirectoryScanner
    /// Directories below this size are folded into their parent instead of being kept as nodes.
    let pruneThreshold: Int64

    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var tickerTask: Task<Void, Never>?
    /// Identifies the current scan; results from older scans are dropped.
    @ObservationIgnored private var generation = 0
    /// Directories whose children changed size and must be re-sorted.
    @ObservationIgnored private var needsSort: [ObjectIdentifier: DirNode] = [:]
    @ObservationIgnored private var treeDirty = false
    @ObservationIgnored private var listingsInFlight = 0
    @ObservationIgnored private var unitsTotal = 0
    @ObservationIgnored private var unitsDone = 0
    /// Directories at `listedDepth` waiting to be deep-scanned by the worker pool.
    @ObservationIgnored private var pendingUnits: [DirNode] = []
    @ObservationIgnored private var nextUnit = 0
    @ObservationIgnored private var cachedModificationDate: (path: String, date: Date?)?

    /// Directories above this depth are listed and shown immediately (and never pruned);
    /// each directory at this depth is scanned off-main as one unit and attached when done.
    static let listedDepth = 4

    init(provider: FileSystemProviderType = LocalFileSystemProvider(), pruneThreshold: Int64 = DirectoryScanner.defaultPruneThreshold) {
        self.provider = provider
        self.scanner = DirectoryScanner(provider: provider)
        self.pruneThreshold = pruneThreshold
    }

    // MARK: - Scanning

    func startScan(url: URL) {
        let root = DirNode(rootURL: url)
        let gen = beginScan(path: root.path)
        rootNode = root
        treeRevision += 1

        let progress = ScanProgress()
        startTicker(progress: progress, generation: gen)
        scanTask = Task(priority: .userInitiated) { [weak self] in
            await self?.scanAttached(root, depth: 0, generation: gen, progress: progress)
            await self?.scanPendingUnits(generation: gen, progress: progress)
            guard let self, self.isCurrent(gen) else { return }
            root.markSubtreeComplete()
            self.finishScan(generation: gen, progress: progress)
        }
    }

    func cancelScan() {
        guard isScanning else { return }
        generation += 1
        scanTask?.cancel()
        scanTask = nil
        tickerTask?.cancel()
        tickerTask = nil
        pendingUnits = []
        nextUnit = 0
        isScanning = false
        scanWasCancelled = true
        scanProgress = 0
        currentScannedPath = ""
        treeDirty = true
        flushTreeChanges()
        Self.releaseFreedMemory()
    }

    /// Rescans the directory at `path` and swaps the fresh subtree in; the old numbers
    /// stay visible until then. `completion` runs once the tree has changed.
    /// Ignored while another scan runs or if the directory is not part of the tree.
    func rescan(path: String, completion: (@MainActor () -> Void)? = nil) {
        guard !isScanning, let node = node(atPath: path) else {
            completion?()
            return
        }
        if node.isRoot {
            startScan(url: node.url)
            completion?()
            return
        }

        let url = node.url
        let prunable = node.depth >= Self.listedDepth
        let gen = beginScan(path: path)
        let progress = ScanProgress()
        startTicker(progress: progress, generation: gen)
        let scanner = self.scanner
        let threshold = pruneThreshold

        scanTask = Task(priority: .userInitiated) { [weak self] in
            let subtree = await scanner.scanSubtree(at: url, pruneBelow: threshold, parallelDepth: 2, progress: progress)
            guard let self, self.isCurrent(gen) else { return }
            self.attach(subtree, to: node, complete: true, prunable: prunable)
            self.finishScan(generation: gen, progress: progress)
            completion?()
        }
    }

    // MARK: - Tree access

    /// The kept node for an absolute path, if any. Small directories have no node of their own.
    func node(atPath path: String) -> DirNode? {
        rootNode?.descendant(atPath: path)
    }

    /// The deepest kept node at or above `path`.
    func nearestNode(atOrAbove path: String) -> DirNode? {
        rootNode?.nearestNode(atOrAbove: path)
    }

    /// `true` if `path` lies inside the scanned root.
    func contains(path: String) -> Bool {
        guard let rootNode else { return false }
        return PathUtil.isPath(path, inside: rootNode.path)
    }

    /// Updates the tree after an item directly inside `directoryPath` was removed from disk.
    /// `totals` is what the item occupied (`nil` = unknown; a kept node's own totals are used if there is one).
    func itemRemoved(named name: String, isDirectory: Bool, totals: Totals?, fromDirectory directoryPath: String) {
        guard let anchor = nearestNode(atOrAbove: directoryPath) else { return }
        let directoryNode = anchor.path == directoryPath ? anchor : nil

        var removed = totals
        if isDirectory, let directoryNode {
            if let child = directoryNode.child(named: name) {
                removed = removed ?? child.totals
                directoryNode.removeChild(child)
            } else {
                directoryNode.prunedFolders = max(0, directoryNode.prunedFolders - 1)
            }
        }

        if var removed {
            if isDirectory { removed.folders += 1 }
            var current: DirNode? = anchor
            while let node = current {
                node.totals = (node.totals - removed).clamped
                if let parent = node.parent { needsSort[ObjectIdentifier(parent)] = parent }
                current = node.parent
            }
        }
        cachedModificationDate = nil
        treeDirty = true
        flushTreeChanges()
    }

    /// Modification date of a directory, read from disk on demand (shown only for the current one).
    func modificationDate(forPath path: String) -> Date? {
        if let cached = cachedModificationDate, cached.path == path { return cached.date }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let date = (try? provider.resourceValues(for: url, keys: [.contentModificationDateKey]))?.contentModificationDate
        cachedModificationDate = (path, date)
        return date
    }

    // MARK: - Scanning internals

    private func isCurrent(_ gen: Int) -> Bool {
        gen == generation && !Task.isCancelled
    }

    /// Phase 1 — lists the top levels of the tree and shows them right away.
    /// Directories at `listedDepth` are only queued; `scanPendingUnits` sizes them.
    private func scanAttached(_ node: DirNode, depth: Int, generation gen: Int, progress: ScanProgress) async {
        guard isCurrent(gen) else { return }

        if depth >= Self.listedDepth {
            pendingUnits.append(node)
            unitsTotal += 1
            return
        }

        listingsInFlight += 1
        let subtree = await scanner.shallow(at: node.url, progress: progress)
        guard isCurrent(gen) else { return }
        listingsInFlight -= 1
        attach(subtree, to: node, complete: false, prunable: false)

        let children = node.children
        guard !children.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            for child in children {
                group.addTask { @MainActor [weak self] in
                    await self?.scanAttached(child, depth: depth + 1, generation: gen, progress: progress)
                }
            }
        }
    }

    /// Phase 2 — a fixed pool of workers deep-scans the queued directories off the main
    /// thread and splices each result in when it is complete. A bounded pool (rather than
    /// one task per directory) keeps the scan's own memory use flat however big the disk is.
    private func scanPendingUnits(generation gen: Int, progress: ScanProgress) async {
        guard isCurrent(gen), !pendingUnits.isEmpty else { return }
        let workers = max(2, ProcessInfo.processInfo.activeProcessorCount)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<workers {
                group.addTask { @MainActor [weak self] in
                    while let self, self.isCurrent(gen), self.nextUnit < self.pendingUnits.count {
                        let node = self.pendingUnits[self.nextUnit]
                        self.nextUnit += 1
                        let subtree = await self.scanner.scanSubtree(at: node.url, pruneBelow: self.pruneThreshold, parallelDepth: 1, progress: progress)
                        guard self.isCurrent(gen) else { return }
                        self.unitsDone += 1
                        self.attach(subtree, to: node, complete: true, prunable: true)
                    }
                }
            }
        }
        if gen == generation {
            pendingUnits = []
            nextUnit = 0
        }
    }

    /// Splices a detached scan result into the attached tree, replacing whatever
    /// `node` contained before and propagating the size change to its ancestors.
    private func attach(_ subtree: Subtree, to node: DirNode, complete: Bool, prunable: Bool) {
        // The node may have been removed (trashed) while its scan was running.
        guard let rootNode, node.root === rootNode else { return }

        let delta = subtree.totals - node.totals
        node.adopt(subtree)
        node.isComplete = complete

        var ancestor = node.parent
        while let a = ancestor {
            a.totals += delta
            needsSort[ObjectIdentifier(a)] = a
            ancestor = a.parent
        }

        // Too small to be worth a node: its size is already part of the ancestors' totals.
        if prunable, node.totals.size < pruneThreshold, let parent = node.parent {
            parent.removeChild(node)
            parent.prunedFolders += 1
        }
        treeDirty = true
    }

    private func beginScan(path: String) -> Int {
        generation += 1
        scanTask?.cancel()
        tickerTask?.cancel()
        needsSort.removeAll()
        listingsInFlight = 0
        unitsTotal = 0
        unitsDone = 0
        pendingUnits = []
        nextUnit = 0
        totalBytesScanned = 0
        totalFilesScanned = 0
        unreadableFolders = 0
        scanProgress = 0
        isScanning = true
        scanWasCancelled = false
        currentScannedPath = path
        cachedModificationDate = nil
        return generation
    }

    private func finishScan(generation gen: Int, progress: ScanProgress) {
        guard gen == generation else { return }
        tickerTask?.cancel()
        tickerTask = nil
        scanTask = nil
        let snap = progress.snapshot()
        totalBytesScanned = snap.bytes
        totalFilesScanned = snap.files
        unreadableFolders = snap.unreadable
        isScanning = false
        scanProgress = 1.0
        currentScannedPath = ""
        treeDirty = true
        flushTreeChanges()
        Self.releaseFreedMemory()
    }

    /// A scan churns through a lot of short-lived memory. The allocator would keep those
    /// freed pages around; hand them back so the app's footprint is just the summary tree.
    private static func releaseFreedMemory() {
        Task.detached(priority: .utility) {
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    /// Publishes scan progress and batched tree changes to the UI a few times per second.
    private func startTicker(progress: ScanProgress, generation gen: Int) {
        tickerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard let self, !Task.isCancelled, self.generation == gen, self.isScanning else { return }
                self.publishProgress(progress)
                self.flushTreeChanges()
            }
        }
    }

    private func publishProgress(_ progress: ScanProgress) {
        let snap = progress.snapshot()
        totalBytesScanned = snap.bytes
        totalFilesScanned = snap.files
        unreadableFolders = snap.unreadable
        if let path = progress.lastPath() { currentScannedPath = path }

        let fraction: Double
        if unitsTotal > 0, listingsInFlight == 0 {
            fraction = 0.05 + 0.95 * Double(unitsDone) / Double(unitsTotal)
        } else if unitsTotal > 0 {
            // Still discovering the top levels: no reliable total yet.
            fraction = 0.05
        } else {
            // Single-subtree rescan: no unit count, approach 1 asymptotically.
            fraction = 1.0 - 1.0 / (1.0 + log2(1.0 + Double(snap.directories) / 10.0))
        }
        scanProgress = min(0.99, max(scanProgress, fraction))
    }

    /// Re-sorts directories whose children changed and tells the UI to redraw.
    private func flushTreeChanges() {
        if !needsSort.isEmpty {
            for node in needsSort.values { node.sortChildren() }
            needsSort.removeAll(keepingCapacity: true)
            treeDirty = true
        }
        if treeDirty {
            treeDirty = false
            treeRevision += 1
        }
    }
}
