import XCTest
@testable import MokuView

/// End-to-end tests of `FileStore` against a real temporary directory tree.
@MainActor
final class FileStoreScanTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MokuViewScan_\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    /// Builds `depth` nested levels; every directory gets `dirs` sub-directories and `files` files.
    @discardableResult
    private func makeTree(at url: URL, depth: Int, dirs: Int, files: Int) throws -> Int {
        var created = 0
        for f in 0..<files {
            try Data(repeating: 7, count: 1000 + f).write(to: url.appendingPathComponent("file_\(f).bin"))
            created += 1
        }
        guard depth > 0 else { return created }
        for d in 0..<dirs {
            let sub = url.appendingPathComponent("dir_\(d)")
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            created += try makeTree(at: sub, depth: depth - 1, dirs: dirs, files: files)
        }
        return created
    }

    /// Independent ground truth straight from the file system.
    private func groundTruth(_ url: URL) -> Totals {
        var totals = Totals()
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .totalFileAllocatedSizeKey]
        let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys)!
        for case let item as URL in enumerator {
            let values = try! item.resourceValues(forKeys: Set(keys))
            if values.isDirectory == true {
                totals.folders += 1
            } else {
                totals.files += 1
                totals.size += Int64(values.totalFileAllocatedSize ?? 0)
                totals.logicalSize += Int64(values.fileSize ?? 0)
            }
        }
        return totals
    }

    /// Every kept node must be complete, sorted, correctly parented and agree with the disk.
    private func verify(_ node: DirNode, file: StaticString = #filePath, line: UInt = #line) -> Int {
        XCTAssertTrue(node.isComplete, "\(node.path) left incomplete", file: file, line: line)
        XCTAssertEqual(node.totals, groundTruth(node.url), "totals of \(node.path)", file: file, line: line)
        var count = 1
        var previous = Int64.max
        for child in node.children {
            XCTAssertTrue(child.parent === node, file: file, line: line)
            XCTAssertLessThanOrEqual(child.totals.size, previous, "children of \(node.path) not sorted", file: file, line: line)
            previous = child.totals.size
            count += verify(child, file: file, line: line)
        }
        return count
    }

    // Deep enough to exercise both the "listed" levels and the detached units below them.
    func testFullScanMatchesDisk() async throws {
        let fileCount = try makeTree(at: tempDir, depth: 6, dirs: 2, files: 3)

        let store = FileStore(pruneThreshold: 0)
        store.startScan(url: tempDir)
        await waitForScan(store)

        let root = try XCTUnwrap(store.rootNode)
        let nodes = verify(root)
        XCTAssertEqual(nodes, 127, "with no pruning every directory is a node — and no file is")
        XCTAssertEqual(root.totals.files, fileCount)
        XCTAssertEqual(store.totalFilesScanned, fileCount)
        XCTAssertEqual(store.scanProgress, 1.0)
        XCTAssertFalse(store.scanWasCancelled)
        XCTAssertEqual(store.unreadableFolders, 0)
        XCTAssertTrue(store.node(atPath: tempDir.path + "/dir_1/dir_0/dir_1") != nil)
    }

    func testPruningKeepsTotalsButDropsSmallDirectories() async throws {
        try makeTree(at: tempDir, depth: 6, dirs: 2, files: 3)
        // One big file deep down: only the chain leading to it is worth keeping below the listed levels.
        let deep = tempDir.appendingPathComponent("dir_0/dir_0/dir_0/dir_0/dir_0/dir_0")
        try Data(repeating: 1, count: 3_000_000).write(to: deep.appendingPathComponent("big.bin"))

        let store = FileStore(pruneThreshold: 1 << 20)
        store.startScan(url: tempDir)
        await waitForScan(store)

        let root = try XCTUnwrap(store.rootNode)
        XCTAssertEqual(root.totals, groundTruth(tempDir))
        XCTAssertNotNil(store.node(atPath: deep.path))
        // Levels above `listedDepth` are always kept: 1 + 2 + 4 + 8 = 15, plus the chain of 3 to the big file.
        XCTAssertEqual(verify(root), 18)
        let level4 = try XCTUnwrap(store.node(atPath: tempDir.path + "/dir_0/dir_0/dir_0"))
        XCTAssertEqual(level4.children.map(\.name), ["dir_0"])
        XCTAssertEqual(level4.prunedFolders, 1)
        XCTAssertNil(store.node(atPath: tempDir.path + "/dir_1/dir_1/dir_1/dir_1"))
        XCTAssertTrue(store.nearestNode(atOrAbove: tempDir.path + "/dir_1/dir_1/dir_1/dir_1")?.name == "dir_1")
    }

    // A scan that is superseded must not publish into (or finish) the newer one.
    func testRestartingScanDropsTheOldOne() async throws {
        let first = tempDir.appendingPathComponent("first")
        let second = tempDir.appendingPathComponent("second")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        try makeTree(at: first, depth: 5, dirs: 3, files: 2)
        let secondFiles = try makeTree(at: second, depth: 3, dirs: 2, files: 2)

        let store = FileStore(pruneThreshold: 0)
        store.startScan(url: first)
        store.startScan(url: second)
        XCTAssertTrue(store.isScanning)
        await waitForScan(store)

        let root = try XCTUnwrap(store.rootNode)
        XCTAssertEqual(root.name, "second")
        _ = verify(root)
        XCTAssertEqual(store.totalFilesScanned, secondFiles, "progress of the dropped scan leaked in")
    }

    func testCancelScanStopsAndFlagsPartialResult() async throws {
        try makeTree(at: tempDir, depth: 6, dirs: 3, files: 2)

        let store = FileStore()
        store.startScan(url: tempDir)
        store.cancelScan()

        XCTAssertFalse(store.isScanning)
        XCTAssertTrue(store.scanWasCancelled)
        // Give any straggling scan task the chance to (wrongly) publish.
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(store.isScanning)
        let root = try XCTUnwrap(store.rootNode)
        XCTAssertFalse(root.isComplete)
        XCTAssertTrue(root.children.isEmpty, "a cancelled scan must not attach results afterwards")
    }

    func testRescanPicksUpChangesAndUpdatesAncestors() async throws {
        try makeTree(at: tempDir, depth: 3, dirs: 2, files: 2)
        let store = FileStore(pruneThreshold: 0)
        store.startScan(url: tempDir)
        await waitForScan(store)

        let dirURL = tempDir.appendingPathComponent("dir_0")
        try Data(repeating: 1, count: 500_000).write(to: dirURL.appendingPathComponent("big.bin"))
        try FileManager.default.removeItem(at: dirURL.appendingPathComponent("dir_1"))

        var completed = false
        store.rescan(path: dirURL.path) { completed = true }
        XCTAssertTrue(store.isScanning)
        await waitForScan(store)

        XCTAssertTrue(completed)
        let root = try XCTUnwrap(store.rootNode)
        _ = verify(root)
        XCTAssertNil(store.node(atPath: dirURL.path + "/dir_1"))
        XCTAssertEqual(root.children.first?.name, "dir_0", "ancestors must be re-sorted after a rescan")
    }

    func testItemRemovedUpdatesAncestors() async throws {
        try makeTree(at: tempDir, depth: 3, dirs: 2, files: 2)
        let store = FileStore(pruneThreshold: 0)
        store.startScan(url: tempDir)
        await waitForScan(store)
        let root = try XCTUnwrap(store.rootNode)
        let before = root.totals

        // A directory that has a node: its own totals are used.
        let victim = try XCTUnwrap(store.node(atPath: tempDir.path + "/dir_0/dir_1"))
        let victimTotals = victim.totals
        try FileManager.default.removeItem(at: victim.url)
        store.itemRemoved(named: "dir_1", isDirectory: true, totals: nil, fromDirectory: tempDir.path + "/dir_0")

        XCTAssertNil(store.node(atPath: tempDir.path + "/dir_0/dir_1"))
        XCTAssertEqual(root.totals.size, before.size - victimTotals.size)
        XCTAssertEqual(root.totals.folders, before.folders - victimTotals.folders - 1)

        // A file: the caller supplies what it occupied.
        let fileURL = tempDir.appendingPathComponent("dir_1/file_0.bin")
        let allocated = Int64(try fileURL.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize ?? 0)
        try FileManager.default.removeItem(at: fileURL)
        store.itemRemoved(named: "file_0.bin", isDirectory: false, totals: Totals(size: allocated, logicalSize: 1000, files: 1), fromDirectory: tempDir.path + "/dir_1")

        _ = verify(root)
    }
}

/// The real provider streams directories instead of loading them whole; check it against the disk.
final class LocalFileSystemProviderTests: XCTestCase {
    func testEnumerateDirectoryStreamsAllItemsAndReportsUnreadable() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("MokuViewEnum_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub/nested"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("empty"), withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.appendingPathComponent("locked").path)
            try? FileManager.default.removeItem(at: dir)
        }
        for i in 0..<700 { // more than one streaming batch
            try Data(repeating: 1, count: 10).write(to: dir.appendingPathComponent("f\(i)"))
        }
        try Data(repeating: 1, count: 10).write(to: dir.appendingPathComponent("sub/nested/deep"))

        let provider = LocalFileSystemProvider()
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
        var names = Set<String>()
        var fileBytes = 0
        try provider.enumerateDirectory(at: dir, keys: keys) { url, values in
            names.insert(url.lastPathComponent)
            if values.isDirectory != true { fileBytes += values.fileSize ?? 0 }
        }
        XCTAssertEqual(names.count, 702, "700 files + 2 directories, and nothing from deeper levels")
        XCTAssertTrue(names.contains("sub") && names.contains("empty") && !names.contains("deep"))
        XCTAssertEqual(fileBytes, 7_000)

        var emptyCount = 0
        try provider.enumerateDirectory(at: dir.appendingPathComponent("empty"), keys: keys) { _, _ in emptyCount += 1 }
        XCTAssertEqual(emptyCount, 0)

        XCTAssertThrowsError(try provider.enumerateDirectory(at: dir.appendingPathComponent("missing"), keys: keys) { _, _ in })

        let locked = dir.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 10).write(to: locked.appendingPathComponent("secret"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        XCTAssertThrowsError(try provider.enumerateDirectory(at: locked, keys: keys) { _, _ in })
    }

    // `/.nofollow` enumerates as a full mirror of the disk (and its URL reports the path
    // "/.nofollow/"), which once doubled every size. It must never show up in a scan of "/".
    func testRootScanSkipsMagicMirrorDirectories() async throws {
        let scanner = DirectoryScanner()
        let root = URL(fileURLWithPath: "/", isDirectory: true)

        let names = Set((await scanner.list(at: root) ?? []).map(\.name))
        XCTAssertTrue(names.contains("Users"), "sanity: the root listing works")
        XCTAssertFalse(names.contains(".nofollow"))
        XCTAssertFalse(names.contains(".resolve"))

        let shallow = await scanner.shallow(at: root)
        XCTAssertFalse(shallow.children.contains { $0.name == ".nofollow" || $0.name == ".resolve" })
    }
}
