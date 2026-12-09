import XCTest
@testable import MokuView

@MainActor
final class ListingControllerTests: XCTestCase {
    private var fs: MockFileSystemProvider!
    private var store: FileStore!
    private var state: ListingState!
    private var controller: ListingController!

    override func setUp() async throws {
        fs = MockFileSystemProvider()
        fs.addFile("/top.bin", size: 50)
        fs.addFile("/big/data.bin", size: 5_000)
        fs.addFile("/big/note.txt", size: 7)
        fs.addFile("/big/tiny/a", size: 10)
        fs.addFile("/big/tiny/b", size: 20)
        // Deep enough to be scanned as a detached unit, where pruning applies.
        fs.addFile("/l1/l2/l3/l4/huge.bin", size: 9_000)
        fs.addFile("/l1/l2/l3/l4/crumbs/x", size: 3)
        fs.addFile("/l1/l2/l3/small/y", size: 4)

        store = FileStore(provider: fs, pruneThreshold: 1_000)
        state = ListingState()
        controller = ListingController(state: state, store: store)
        store.startScan(url: URL(fileURLWithPath: "/"))
        await waitForScan(store)
    }

    private func show(_ path: String) async {
        controller.show(path: path)
        await controller.waitUntilIdle()
    }

    // Files are never stored in the tree — they come from the live listing, with exact sizes.
    func testListingShowsEveryFileAndDirectorySizesFromTree() async {
        await show("/big")

        XCTAssertEqual(state.items.map(\.id), ["data.bin", "tiny", "note.txt"])
        XCTAssertEqual(state.items.map(\.size), [5_000, 30, 7])
        XCTAssertEqual(state.items[1].totals, Totals(size: 30, logicalSize: 30, files: 2, folders: 0))
        XCTAssertEqual(state.directoryTotals, Totals(size: 5_037, logicalSize: 5_037, files: 4, folders: 1))
        XCTAssertFalse(state.isLoading)
        XCTAssertFalse(state.isUnreadable)
    }

    func testPrunedDirectoriesAreMeasuredOnDemand() async {
        XCTAssertNil(store.node(atPath: "/l1/l2/l3/small"), "precondition: too small for the tree")
        XCTAssertNil(store.node(atPath: "/l1/l2/l3/l4/crumbs"))

        await show("/l1/l2/l3/l4")
        XCTAssertEqual(state.items.map(\.id), ["huge.bin", "crumbs"])
        XCTAssertEqual(state.items[1].totals, Totals(size: 3, logicalSize: 3, files: 1, folders: 0))
        XCTAssertEqual(state.directoryTotals.size, 9_003)

        // A directory that has no node itself can still be opened.
        await show("/l1/l2/l3/l4/crumbs")
        XCTAssertEqual(state.items.map(\.id), ["x"])
        XCTAssertEqual(state.directoryTotals, Totals(size: 3, logicalSize: 3, files: 1, folders: 0))
    }

    func testUnreadableAndMissingDirectories() async {
        fs.unreadablePaths = ["/big"]
        await show("/big")
        XCTAssertTrue(state.isUnreadable)
        XCTAssertTrue(state.items.isEmpty)

        await show("/does/not/exist")
        XCTAssertTrue(state.isUnreadable)
    }

    func testSwitchingDirectoryDropsTheOldListing() async {
        controller.show(path: "/big")
        controller.show(path: "/l1")
        await controller.waitUntilIdle()

        XCTAssertEqual(state.path, "/l1")
        XCTAssertEqual(state.items.map(\.id), ["l2"])
        XCTAssertEqual(state.items.first?.size, 9_007)
    }

    func testTreeChangeRefreshesSizesWithoutRelisting() async {
        await show("/")
        XCTAssertEqual(state.items.first { $0.id == "big" }?.size, 5_037)

        store.itemRemoved(named: "data.bin", isDirectory: false, totals: Totals(size: 5_000, logicalSize: 5_000, files: 1), fromDirectory: "/big")
        controller.treeDidChange()

        XCTAssertEqual(state.items.first { $0.id == "big" }?.size, 37)
        XCTAssertEqual(state.items.first?.id, "l1", "rows are re-sorted")
    }
}
