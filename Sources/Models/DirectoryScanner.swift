import Foundation

/// One item of a directory as shown to the user.
struct DirectoryEntry: Sendable, Equatable {
    let name: String
    let isDirectory: Bool
    /// Allocated bytes (0 for directories — their size comes from the summary tree).
    let size: Int64
    let logicalSize: Int64
}

/// Reads the file system. Stateless and `Sendable`: every method can run concurrently,
/// and everything it returns is detached from the UI (see `DirNode` threading rules).
struct DirectoryScanner: Sendable {

    /// Directories whose whole subtree is smaller than this are not kept as nodes.
    static let defaultPruneThreshold: Int64 = 1 << 20

    static let defaultIgnoredPaths: Set<String> = [
        "/System/Volumes",
        "/.Spotlight-V100",
        "/.fseventsd",
        "/.DocumentRevisions-V100",
        "/.MobileBackups",
        "/.vol",
        // Magic path prefixes: `/.nofollow/x` resolves to `/x`, so enumerating it
        // yields a second copy of the entire disk.
        "/.nofollow",
        "/.resolve",
        "/dev",
        "/net",
        "/home"
    ]

    private static let resourceKeys: [URLResourceKey] = [
        .fileSizeKey,
        .isDirectoryKey,
        .isSymbolicLinkKey,
        .isVolumeKey,
        .totalFileAllocatedSizeKey,
        .fileAllocatedSizeKey
    ]
    private static let resourceKeySet = Set(resourceKeys)

    let provider: FileSystemProviderType
    private let ignoredPaths: Set<String>
    /// Parent directories of `ignoredPaths` — lets us skip the per-item path check elsewhere.
    private let ignoredParents: Set<String>

    init(provider: FileSystemProviderType = LocalFileSystemProvider(), ignoredPaths: Set<String> = DirectoryScanner.defaultIgnoredPaths) {
        self.provider = provider
        self.ignoredPaths = ignoredPaths
        self.ignoredParents = Set(ignoredPaths.map { PathUtil.parent(of: $0) })
    }

    // MARK: - Public API

    /// Everything directly inside `url`, or `nil` if the directory cannot be read.
    func list(at url: URL) async -> [DirectoryEntry]? {
        guard let contents = read(url, collectFiles: true) else { return nil }
        return contents.files + contents.dirs.map {
            DirectoryEntry(name: $0, isDirectory: true, size: 0, logicalSize: 0)
        }
    }

    /// One level only: totals of the direct files, and an (incomplete, empty) node per sub-directory.
    func shallow(at url: URL, progress: ScanProgress? = nil) async -> Subtree {
        guard let contents = read(url, collectFiles: false) else {
            progress?.addUnreadable()
            return Subtree()
        }
        report(contents, url: url, to: progress)
        var subtree = Subtree(totals: contents.fileTotals)
        subtree.totals.folders = contents.dirs.count
        subtree.children = contents.dirs.map { DirNode(name: $0) }
        subtree.children.sort(by: DirNode.bySizeDescending)
        return subtree
    }

    /// Recursively scans everything below `url`. Sub-directories smaller than `pruneBelow`
    /// are counted but not kept as nodes. The first `parallelDepth` levels fan out into
    /// child tasks; deeper levels are walked synchronously.
    /// If the task is cancelled the result is partial and must be discarded.
    func scanSubtree(
        at url: URL,
        pruneBelow: Int64 = DirectoryScanner.defaultPruneThreshold,
        parallelDepth: Int = 2,
        progress: ScanProgress? = nil
    ) async -> Subtree {
        guard parallelDepth > 0 else {
            return scanSync(url, pruneBelow: pruneBelow, progress: progress)
        }
        if Task.isCancelled { return Subtree() }
        guard let contents = read(url, collectFiles: false) else {
            progress?.addUnreadable()
            return Subtree()
        }
        report(contents, url: url, to: progress)

        var subtree = Subtree(totals: contents.fileTotals)
        subtree.totals.folders = contents.dirs.count
        guard !contents.dirs.isEmpty else { return subtree }

        let results = await withTaskGroup(of: (Int, Subtree).self) { group -> [(Int, Subtree)] in
            for (index, name) in contents.dirs.enumerated() {
                let dirURL = url.appendingPathComponent(name, isDirectory: true)
                group.addTask {
                    (index, await self.scanSubtree(at: dirURL, pruneBelow: pruneBelow, parallelDepth: parallelDepth - 1, progress: progress))
                }
            }
            var collected: [(Int, Subtree)] = []
            collected.reserveCapacity(contents.dirs.count)
            for await item in group { collected.append(item) }
            return collected
        }
        for (index, sub) in results {
            Self.merge(sub, of: contents.dirs[index], into: &subtree, pruneBelow: pruneBelow)
        }
        subtree.children.sort(by: DirNode.bySizeDescending)
        return subtree
    }

    /// Totals of everything below `url`, without building any nodes.
    func measure(at url: URL) async -> Totals {
        scanSync(url, pruneBelow: .max, progress: nil).totals
    }

    // MARK: - Internals

    private func scanSync(_ url: URL, pruneBelow: Int64, progress: ScanProgress?) -> Subtree {
        if Task.isCancelled { return Subtree() }
        guard let contents = read(url, collectFiles: false) else {
            progress?.addUnreadable()
            return Subtree()
        }
        report(contents, url: url, to: progress)

        var subtree = Subtree(totals: contents.fileTotals)
        subtree.totals.folders = contents.dirs.count
        for name in contents.dirs {
            let sub = scanSync(url.appendingPathComponent(name, isDirectory: true), pruneBelow: pruneBelow, progress: progress)
            Self.merge(sub, of: name, into: &subtree, pruneBelow: pruneBelow)
        }
        if subtree.children.count > 1 {
            subtree.children.sort(by: DirNode.bySizeDescending)
        }
        return subtree
    }

    /// Adds a finished sub-directory to its parent: always its totals, a node only if it is big enough.
    private static func merge(_ sub: Subtree, of name: String, into parent: inout Subtree, pruneBelow: Int64) {
        parent.totals += sub.totals
        if sub.totals.size >= pruneBelow {
            let node = DirNode(name: name)
            node.adopt(sub)
            node.isComplete = true
            parent.children.append(node)
        } else {
            parent.prunedFolders += 1
        }
    }

    private func report(_ contents: Contents, url: URL, to progress: ScanProgress?) {
        guard let progress else { return }
        progress.add(bytes: contents.fileTotals.size, files: contents.fileTotals.files, path: contents.fileTotals.files > 0 ? url.path : nil)
    }

    private static func name(of url: URL) -> String {
        // `lastPathComponent` hands back a bridged NSString; keep a compact native string instead.
        var name = url.lastPathComponent
        name.makeContiguousUTF8()
        return name
    }

    private struct Contents {
        var fileTotals = Totals()
        var files: [DirectoryEntry] = []
        /// Names only: URL objects drag their cached attributes along and would pile up along the recursion.
        var dirs: [String] = []
    }

    /// Reads one directory. Symlinks, ignored system paths and other mounted volumes are skipped.
    private func read(_ url: URL, collectFiles: Bool) -> Contents? {
        // Foundation's URL APIs autorelease heavily; without a pool a long scan
        // on a concurrency thread would hold on to all of it.
        autoreleasepool {
            var contents = Contents()
            let directoryPath = url.path
            let checkIgnored = ignoredParents.contains(directoryPath)

            do {
                try provider.enumerateDirectory(at: url, keys: Self.resourceKeys) { itemURL, resources in
                    if resources.isSymbolicLink == true { return }
                    // Build the path from the name: `URL.path` is not reliable for the magic
                    // root entries (it reports "/.nofollow/" with a trailing slash).
                    if checkIgnored, ignoredPaths.contains(PathUtil.join(directoryPath, itemURL.lastPathComponent)) { return }

                    if resources.isDirectory == true {
                        // Never cross into another mounted volume (external disks, network
                        // shares, disk images): its content does not live on the scanned disk.
                        if resources.isVolume == true { return }
                        contents.dirs.append(Self.name(of: itemURL))
                        return
                    }

                    let logicalSize = Int64(resources.fileSize ?? 0)
                    // Allocated (disk) size — block-aligned
                    let allocatedSize = Int64(resources.totalFileAllocatedSize ?? resources.fileAllocatedSize ?? Int(logicalSize))

                    contents.fileTotals.size += allocatedSize
                    contents.fileTotals.logicalSize += logicalSize
                    contents.fileTotals.files += 1
                    if collectFiles {
                        contents.files.append(DirectoryEntry(name: Self.name(of: itemURL), isDirectory: false, size: allocatedSize, logicalSize: logicalSize))
                    }
                }
            } catch {
                return nil
            }
            return contents
        }
    }
}
