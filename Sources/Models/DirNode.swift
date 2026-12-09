import Foundation

/// Aggregated numbers for a file or for everything below a directory.
struct Totals: Sendable, Equatable {
    /// Disk-allocated size in bytes (block-aligned). Used for charts, sorting, percentages.
    var size: Int64 = 0
    /// Logical (apparent) size in bytes.
    var logicalSize: Int64 = 0
    var files: Int = 0
    /// Folders *below* the directory (the directory itself is not counted).
    var folders: Int = 0

    static func + (a: Totals, b: Totals) -> Totals {
        Totals(size: a.size + b.size, logicalSize: a.logicalSize + b.logicalSize, files: a.files + b.files, folders: a.folders + b.folders)
    }

    static func - (a: Totals, b: Totals) -> Totals {
        Totals(size: a.size - b.size, logicalSize: a.logicalSize - b.logicalSize, files: a.files - b.files, folders: a.folders - b.folders)
    }

    static func += (a: inout Totals, b: Totals) { a = a + b }

    /// Same values with negatives (possible after the disk changed behind our back) raised to zero.
    var clamped: Totals {
        Totals(size: max(0, size), logicalSize: max(0, logicalSize), files: max(0, files), folders: max(0, folders))
    }
}

/// What a scan of one directory produces: its totals and the sub-directories worth keeping.
/// `children` are **detached** nodes nobody else references yet.
struct Subtree: Sendable {
    var totals = Totals()
    var children: [DirNode] = []
    /// Direct sub-directories that were too small to keep as nodes (their sizes are still in `totals`).
    var prunedFolders = 0
}

enum PathUtil {
    static func join(_ parent: String, _ name: String) -> String {
        parent == "/" ? "/" + name : parent + "/" + name
    }

    static func parent(of path: String) -> String {
        (path as NSString).deletingLastPathComponent
    }

    static func name(of path: String) -> String {
        (path as NSString).lastPathComponent
    }

    /// `true` if `path` is `ancestor` itself or lies below it.
    static func isPath(_ path: String, inside ancestor: String) -> Bool {
        path == ancestor || path.hasPrefix(ancestor == "/" ? "/" : ancestor + "/")
    }

    /// Expands `~`, resolves `.`/`..` and drops a trailing slash.
    static func normalized(_ rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let expanded = (trimmed as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }

    /// `root`, then every directory on the way down to `path` (inclusive).
    static func chain(from root: String, to path: String) -> [String] {
        guard isPath(path, inside: root) else { return [] }
        var result = [root]
        var current = root
        let rest = path.dropFirst(root == "/" ? 1 : root.count + 1)
        for component in rest.split(separator: "/") {
            current = join(current, String(component))
            result.append(current)
        }
        return result
    }
}

/// A directory in the in-memory **summary tree**.
///
/// The tree deliberately holds very little: no files at all, and only directories
/// big enough to matter (see `DirectoryScanner.defaultPruneThreshold`). Everything
/// else is folded into the `totals` of the nearest kept ancestor. The full content
/// of a directory is read from disk on demand when it is displayed (`ListingController`).
/// A disk with ten million files therefore costs a few tens of megabytes, not gigabytes —
/// which matters for a tool meant to run when the disk (and thus swap) is full.
///
/// Nodes are addressed by **path**, so selections survive rescans and no global index is needed.
///
/// ## Threading
/// A node is either *detached* (being built by exactly one scan task) or *attached*
/// (reachable from `FileStore.rootNode`) — and attached nodes are touched only on the
/// MainActor. `@unchecked Sendable` is sound only under this ownership-transfer rule.
final class DirNode: Identifiable, @unchecked Sendable {
    let name: String
    /// Absolute path; set only for the root of a scan.
    private let rootPath: String?
    private(set) weak var parent: DirNode?
    /// Kept sub-directories, biggest first.
    private(set) var children: [DirNode] = []
    var totals = Totals()
    var prunedFolders = 0
    /// `false` while the directory's subtree is still being scanned (or the scan was cancelled).
    var isComplete = false

    init(name: String) {
        self.name = name
        self.rootPath = nil
    }

    /// Creates the root node of a scan.
    init(rootURL: URL) {
        let path = rootURL.standardizedFileURL.path
        self.rootPath = path
        self.name = path == "/" ? "Macintosh HD" : PathUtil.name(of: path)
    }

    var id: String { path }

    var path: String {
        if let rootPath { return rootPath }
        guard let parent else { return name }
        return PathUtil.join(parent.path, name)
    }

    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }

    var isRoot: Bool { rootPath != nil }

    /// Topmost ancestor (the node itself if it has no parent).
    var root: DirNode {
        var node = self
        while let p = node.parent { node = p }
        return node
    }

    var depth: Int {
        var d = 0
        var node = self
        while let p = node.parent { d += 1; node = p }
        return d
    }

    func child(named name: String) -> DirNode? {
        children.first { $0.name == name }
    }

    /// The node for an absolute path at or below this node, if it is kept in the tree.
    func descendant(atPath target: String) -> DirNode? {
        var (node, rest) = (self, Substring(""))
        guard deepestNode(towards: target, node: &node, rest: &rest), rest.isEmpty else { return nil }
        return node
    }

    /// The deepest kept node on the way to `target` (this node if nothing below matches);
    /// `nil` if `target` is not inside this node at all.
    func nearestNode(atOrAbove target: String) -> DirNode? {
        var (node, rest) = (self, Substring(""))
        guard deepestNode(towards: target, node: &node, rest: &rest) else { return nil }
        return node
    }

    private func deepestNode(towards target: String, node: inout DirNode, rest: inout Substring) -> Bool {
        let base = path
        guard PathUtil.isPath(target, inside: base) else { return false }
        var components = target.dropFirst(base == "/" ? 1 : base.count + 1).split(separator: "/")[...]
        while let next = components.first, let child = node.child(named: String(next)) {
            node = child
            components = components.dropFirst()
        }
        rest = components.isEmpty ? "" : components.joined(separator: "/")[...]
        return true
    }

    // MARK: - Mutation (detached owner, or MainActor once attached)

    /// Replaces the content of this directory with a scan result.
    func adopt(_ subtree: Subtree) {
        for child in children { child.parent = nil }
        for child in subtree.children { child.parent = self }
        children = subtree.children
        totals = subtree.totals
        prunedFolders = subtree.prunedFolders
    }

    func removeChild(_ child: DirNode) {
        guard let index = children.firstIndex(where: { $0 === child }) else { return }
        children.remove(at: index)
        child.parent = nil
    }

    func sortChildren() {
        children.sort(by: DirNode.bySizeDescending)
    }

    func markSubtreeComplete() {
        isComplete = true
        for child in children { child.markSubtreeComplete() }
    }

    /// Biggest first, name as a stable tie-breaker.
    static func bySizeDescending(_ a: DirNode, _ b: DirNode) -> Bool {
        a.totals.size != b.totals.size ? a.totals.size > b.totals.size : a.name < b.name
    }
}
