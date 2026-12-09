import XCTest
@testable import MokuView

final class DirectoryScannerTests: XCTestCase {
    private let root = URL(fileURLWithPath: "/")

    func testTotalsUseAllocatedAndLogicalSizes() async {
        let fs = MockFileSystemProvider()
        fs.addFile("/a.txt", size: 100, allocated: 4096)
        fs.addFile("/sub/b.txt", size: 10, allocated: 8192)
        fs.addDirectory("/sub/empty")

        let subtree = await DirectoryScanner(provider: fs).scanSubtree(at: root, pruneBelow: 0)

        XCTAssertEqual(subtree.totals, Totals(size: 12288, logicalSize: 110, files: 2, folders: 2))
        XCTAssertEqual(subtree.children.map(\.name), ["sub"])
        XCTAssertEqual(subtree.children.first?.totals, Totals(size: 8192, logicalSize: 10, files: 1, folders: 1))
    }

    func testSymlinksIgnoredPathsAndOtherVolumesAreSkipped() async {
        let fs = MockFileSystemProvider()
        fs.addFile("/keep/file", size: 10)
        fs.addSymlink("/link")
        fs.addFile("/.Spotlight-V100/index", size: 1_000)
        // `/.nofollow` mirrors the whole disk and would double every number.
        fs.addFile("/.nofollow/keep/file", size: 10)
        // Other mounted volumes (external disks, network shares) must not be counted into the scanned disk.
        fs.addDirectory("/Volumes/External", isVolume: true)
        fs.addFile("/Volumes/External/huge.bin", size: 1_000_000)
        fs.addFile("/Volumes/NotAVolume/x", size: 5)

        let scanner = DirectoryScanner(provider: fs)
        let subtree = await scanner.scanSubtree(at: root, pruneBelow: 0)

        XCTAssertEqual(subtree.totals.size, 15)
        XCTAssertEqual(Set(subtree.children.map(\.name)), ["keep", "Volumes"])
        let volumes = subtree.children.first { $0.name == "Volumes" }
        XCTAssertEqual(volumes?.children.map(\.name), ["NotAVolume"])

        let listed = await scanner.list(at: root)
        XCTAssertEqual(Set(listed?.map(\.name) ?? []), ["keep", "Volumes"])
    }

    // The whole point of the summary tree: small directories cost no memory but still count.
    func testSmallDirectoriesArePrunedButCounted() async {
        let fs = MockFileSystemProvider()
        fs.addFile("/big/data.bin", size: 5_000)
        fs.addFile("/big/tiny/a", size: 10)
        fs.addFile("/small1/a", size: 100)
        fs.addFile("/small2/deeper/a", size: 200)

        let subtree = await DirectoryScanner(provider: fs).scanSubtree(at: root, pruneBelow: 1_000)

        XCTAssertEqual(subtree.totals, Totals(size: 5_310, logicalSize: 5_310, files: 4, folders: 5))
        XCTAssertEqual(subtree.children.map(\.name), ["big"])
        XCTAssertEqual(subtree.prunedFolders, 2)
        let big = subtree.children[0]
        XCTAssertTrue(big.isComplete)
        XCTAssertTrue(big.children.isEmpty)
        XCTAssertEqual(big.prunedFolders, 1)
        XCTAssertEqual(big.totals.size, 5_010)
    }

    func testChildrenAreSortedBySizeAndLinkedToParent() async {
        let fs = MockFileSystemProvider()
        fs.addFile("/p/small/a", size: 1)
        fs.addFile("/p/large/a", size: 300)
        fs.addFile("/p/medium/a", size: 20)

        let subtree = await DirectoryScanner(provider: fs).scanSubtree(at: root, pruneBelow: 0)
        let p = subtree.children[0]

        XCTAssertEqual(p.children.map(\.name), ["large", "medium", "small"])
        XCTAssertTrue(p.children.allSatisfy { $0.parent === p })
    }

    func testUnreadableDirectoryIsReportedNotFatal() async {
        let fs = MockFileSystemProvider()
        fs.addFile("/ok/a", size: 10)
        fs.addFile("/secret/a", size: 999)
        fs.unreadablePaths = ["/secret"]
        let progress = ScanProgress()
        let scanner = DirectoryScanner(provider: fs)

        let subtree = await scanner.scanSubtree(at: root, pruneBelow: 0, progress: progress)

        XCTAssertEqual(subtree.totals.size, 10)
        XCTAssertEqual(progress.snapshot().unreadable, 1)
        XCTAssertEqual(progress.snapshot().files, 1)
        let listing = await scanner.list(at: URL(fileURLWithPath: "/secret"))
        XCTAssertNil(listing)
    }

    func testMeasureAndListAndShallow() async {
        let fs = MockFileSystemProvider()
        fs.addFile("/d/a.bin", size: 100, allocated: 4096)
        fs.addFile("/d/sub/b.bin", size: 7)
        let scanner = DirectoryScanner(provider: fs)
        let d = URL(fileURLWithPath: "/d")

        let measured = await scanner.measure(at: d)
        XCTAssertEqual(measured, Totals(size: 4103, logicalSize: 107, files: 2, folders: 1))

        let listed = await scanner.list(at: d)
        XCTAssertEqual(listed, [
            DirectoryEntry(name: "a.bin", isDirectory: false, size: 4096, logicalSize: 100),
            DirectoryEntry(name: "sub", isDirectory: true, size: 0, logicalSize: 0),
        ])

        let shallow = await scanner.shallow(at: d)
        XCTAssertEqual(shallow.totals, Totals(size: 4096, logicalSize: 100, files: 1, folders: 1))
        XCTAssertEqual(shallow.children.map(\.name), ["sub"])
        XCTAssertEqual(shallow.children.first?.isComplete, false)
    }
}

final class DirNodeTests: XCTestCase {
    func testPathsAndLookup() {
        let root = DirNode(rootURL: URL(fileURLWithPath: "/data"))
        let a = DirNode(name: "a"), b = DirNode(name: "b c")
        b.adopt(Subtree())
        a.adopt(Subtree(totals: Totals(), children: [b], prunedFolders: 0))
        root.adopt(Subtree(totals: Totals(), children: [a], prunedFolders: 0))

        XCTAssertEqual(root.name, "data")
        XCTAssertEqual(b.path, "/data/a/b c")
        XCTAssertEqual(b.depth, 2)
        XCTAssertTrue(root.descendant(atPath: "/data/a/b c") === b)
        XCTAssertTrue(root.descendant(atPath: "/data") === root)
        XCTAssertNil(root.descendant(atPath: "/data/a/missing"))
        XCTAssertNil(root.descendant(atPath: "/database"))
        XCTAssertTrue(root.nearestNode(atOrAbove: "/data/a/missing/deeper") === a)
        XCTAssertNil(root.nearestNode(atOrAbove: "/elsewhere"))

        let slash = DirNode(rootURL: URL(fileURLWithPath: "/"))
        let users = DirNode(name: "Users")
        slash.adopt(Subtree(totals: Totals(), children: [users], prunedFolders: 0))
        XCTAssertEqual(slash.name, "Macintosh HD")
        XCTAssertEqual(users.path, "/Users")
        XCTAssertTrue(slash.descendant(atPath: "/Users") === users)
    }

    func testPathUtil() {
        XCTAssertEqual(PathUtil.chain(from: "/", to: "/a/b"), ["/", "/a", "/a/b"])
        XCTAssertEqual(PathUtil.chain(from: "/a", to: "/a/b/c"), ["/a", "/a/b", "/a/b/c"])
        XCTAssertEqual(PathUtil.chain(from: "/a", to: "/ab"), [])
        XCTAssertTrue(PathUtil.isPath("/a/b", inside: "/a"))
        XCTAssertFalse(PathUtil.isPath("/ab", inside: "/a"))
        XCTAssertEqual(PathUtil.normalized(" /a/b/../c/ "), "/a/c")
    }

    // The tree must stay small: guard against the node growing by accident.
    func testNodeInstanceStaysCompact() {
        XCTAssertLessThanOrEqual(class_getInstanceSize(DirNode.self), 128)
    }
}
