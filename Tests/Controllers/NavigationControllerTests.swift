import XCTest
@testable import MokuView

@MainActor
final class NavigationControllerTests: XCTestCase {
    private var store: FileStore!
    private var state: NavigationState!
    private var controller: NavigationController!

    override func setUp() async throws {
        let fs = MockFileSystemProvider()
        fs.addFile("/a/x/file", size: 10)
        fs.addFile("/b/file", size: 20)
        store = FileStore(provider: fs, pruneThreshold: 0)
        state = NavigationState()
        controller = NavigationController(state: state, store: store, listing: ListingController(state: ListingState(), store: store))
        store.startScan(url: URL(fileURLWithPath: "/"))
        await waitForScan(store)
        controller.reset(to: "/")
    }

    func testHistoryAndBack() {
        controller.setSelection("/a")
        XCTAssertEqual(state.history, ["/"])
        controller.setSelection("/b")
        XCTAssertEqual(state.history, ["/", "/a"])

        controller.goBack()
        XCTAssertEqual(state.selection, "/a")
        XCTAssertEqual(state.history, ["/"])
    }

    // Going back must not swallow the history entry of the next navigation.
    func testNavigationAfterGoBackIsRecorded() {
        controller.setSelection("/a")
        controller.goBack()
        XCTAssertEqual(state.selection, "/")

        controller.setSelection("/b")
        XCTAssertEqual(state.history, ["/"])
        controller.goBack()
        XCTAssertEqual(state.selection, "/")
        XCTAssertFalse(controller.canGoBack)
    }

    func testGoUpStopsAtRoot() {
        controller.setSelection("/a/x")
        XCTAssertTrue(controller.canGoUp)
        controller.goUp()
        XCTAssertEqual(state.selection, "/a")
        controller.goUp()
        XCTAssertEqual(state.selection, "/")
        XCTAssertFalse(controller.canGoUp)
        controller.goUp()
        XCTAssertEqual(state.selection, "/")
    }

    func testSelectionExpandsAncestorsAndLoadsListing() async {
        controller.setSelection("/a/x")
        XCTAssertEqual(state.expandedIds, ["/", "/a", "/a/x"])
        await controller.listing.waitUntilIdle()
        XCTAssertEqual(controller.listing.state.path, "/a/x")
        XCTAssertEqual(controller.listing.state.items.map(\.id), ["file"])
    }

    func testRemovedLocationIsLeftAndForgotten() {
        controller.setSelection("/a")
        controller.setSelection("/a/x")
        controller.setSelection("/b")
        controller.setSelection("/a/x")

        controller.locationRemoved("/a")

        XCTAssertEqual(state.selection, "/")
        XCTAssertEqual(state.history, ["/", "/b"])
        XCTAssertFalse(state.expandedIds.contains("/a"))
    }

    func testReset() {
        controller.setSelection("/a")
        controller.reset(to: "/b")
        XCTAssertEqual(state.selection, "/b")
        XCTAssertTrue(state.history.isEmpty)
        XCTAssertEqual(state.expandedIds, ["/", "/b"])
    }
}
