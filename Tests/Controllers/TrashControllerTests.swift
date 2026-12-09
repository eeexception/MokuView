import XCTest
@testable import MokuView

@MainActor
final class TrashControllerTests: XCTestCase {
    private var fs: MockFileSystemProvider!
    private var store: FileStore!
    private var trashState: TrashState!
    private var navigation: NavigationController!
    private var listing: ListingController!
    private var controller: TrashController!

    override func setUp() async throws {
        fs = MockFileSystemProvider()
        fs.addFile("/keep/file", size: 1_000)
        fs.addFile("/victim/inner/file", size: 300)
        fs.addFile("/victim/other", size: 50)

        store = FileStore(provider: fs, pruneThreshold: 0)
        trashState = TrashState()
        listing = ListingController(state: ListingState(), store: store)
        navigation = NavigationController(state: NavigationState(), store: store, listing: listing)
        controller = TrashController(state: trashState, store: store, navigation: navigation)

        store.startScan(url: URL(fileURLWithPath: "/"))
        await waitForScan(store)
        navigation.reset(to: "/")
        await listing.waitUntilIdle()
    }

    func testTrashingFileUpdatesTreeAndListing() async throws {
        navigation.setSelection("/victim")
        await listing.waitUntilIdle()
        let file = try XCTUnwrap(listing.state.items.first { $0.id == "other" })

        controller.requestTrash(items: [file], inDirectory: "/victim")
        XCTAssertTrue(trashState.showTrashConfirmation)
        controller.confirmTrash()
        await listing.waitUntilIdle()

        XCTAssertEqual(fs.trashedURLs.map(\.path), ["/victim/other"])
        XCTAssertFalse(trashState.showTrashConfirmation)
        XCTAssertFalse(trashState.showTrashError)
        XCTAssertEqual(store.node(atPath: "/victim")?.totals, Totals(size: 300, logicalSize: 300, files: 1, folders: 1))
        XCTAssertEqual(store.rootNode?.totals.size, 1_300)
        XCTAssertEqual(listing.state.items.map(\.id), ["inner"])
        XCTAssertEqual(navigation.state.selection, "/victim")
    }

    // Trashing a folder while something inside it is open must not leave a dangling location.
    func testTrashingAncestorOfCurrentLocationMovesUp() async throws {
        navigation.setSelection("/victim")
        navigation.setSelection("/victim/inner")
        let node = try XCTUnwrap(store.node(atPath: "/victim"))

        controller.requestTrash(node: node)
        controller.confirmTrash()
        await listing.waitUntilIdle()

        XCTAssertEqual(fs.trashedURLs.map(\.path), ["/victim"])
        XCTAssertEqual(navigation.state.selection, "/")
        XCTAssertEqual(navigation.state.history, ["/"])
        XCTAssertNil(store.node(atPath: "/victim"))
        XCTAssertEqual(store.rootNode?.totals, Totals(size: 1_000, logicalSize: 1_000, files: 1, folders: 1))
        XCTAssertEqual(listing.state.items.map(\.id), ["keep"])
    }

    func testTrashErrorIsReportedAndNothingChanges() async throws {
        fs.throwErrorOnTrash = NSError(domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Permission denied"])
        let node = try XCTUnwrap(store.node(atPath: "/victim"))

        controller.requestTrash(node: node)
        controller.confirmTrash()

        XCTAssertFalse(trashState.showTrashConfirmation)
        XCTAssertTrue(trashState.showTrashError)
        XCTAssertEqual(trashState.trashError, "victim: Permission denied")
        XCTAssertNotNil(store.node(atPath: "/victim"))
        XCTAssertEqual(store.rootNode?.totals.size, 1_350)
    }

    func testRootAndFreeSpaceCannotBeTrashed() throws {
        controller.requestTrash(node: try XCTUnwrap(store.rootNode))
        XCTAssertFalse(trashState.showTrashConfirmation)

        controller.requestTrash(items: [ListedItem(id: ListedItem.freeSpaceId, kind: .freeSpace, totals: Totals(size: 1))], inDirectory: "/")
        XCTAssertFalse(trashState.showTrashConfirmation)
        XCTAssertTrue(fs.trashedURLs.isEmpty)
    }
}
