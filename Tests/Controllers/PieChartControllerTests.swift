import XCTest
@testable import MokuView

@MainActor
final class PieChartControllerTests: XCTestCase {
    private var fs: MockFileSystemProvider!
    private var state: PieChartState!
    private var controller: PieChartController!

    override func setUp() {
        fs = MockFileSystemProvider()
        fs.addDirectory("/dir")
        fs.setVolume("/dir", available: 100)
        state = PieChartState()
        controller = PieChartController(state: state, store: FileStore(provider: fs))
    }

    private func item(_ name: String, _ size: Int64, directory: Bool = false) -> ListedItem {
        ListedItem(id: name, kind: directory ? .directory : .file, totals: Totals(size: size, logicalSize: size, files: 1))
    }

    func testFreeSpaceRowIsOptional() {
        let items = [item("a", 60, directory: true), item("b", 40)]

        controller.toggleFreeSpace(false)
        XCTAssertEqual(controller.displayItems(items, path: "/dir").count, 2)

        controller.toggleFreeSpace(true)
        let withFree = controller.displayItems(items, path: "/dir")
        XCTAssertEqual(withFree.count, 3)
        XCTAssertEqual(withFree.last?.kind, .freeSpace)
        XCTAssertEqual(withFree.last?.size, 100)
        XCTAssertEqual(withFree.last?.name, "Free Space")
    }

    // A folder with thousands of entries must not become thousands of chart sectors.
    func testChartSlicesAreCappedAndAggregated() {
        let items = (1...1000).map { item("f\($0)", Int64($0)) } + [item("empty", 0), ListedItem(id: "pending", kind: .directory, totals: nil)]
        controller.toggleFreeSpace(true)

        let slices = controller.chartSlices(from: controller.displayItems(items, path: "/dir"))

        XCTAssertEqual(slices.count, PieChartController.maxSlices + 2) // top N + Other + Free Space
        XCTAssertEqual(slices.first?.label, "f1000")
        XCTAssertEqual(slices.last?.kind, .freeSpace)
        XCTAssertEqual(slices.filter { $0.kind == .other }.count, 1)
        XCTAssertEqual(slices.filter { $0.kind != .freeSpace }.reduce(0) { $0 + $1.size }, 500_500)
        XCTAssertEqual(Set(slices.map(\.id)).count, slices.count)
    }

    func testAngleSelectionOpensDirectoriesOnly() {
        // A real folder that happens to be called "Free Space" is an ordinary item.
        let slices = controller.chartSlices(from: [item("Free Space", 60, directory: true), item("file", 40)])
        XCTAssertEqual(slices.map(\.kind), [.item, .item])

        controller.setAngleSelection(50)
        XCTAssertEqual(controller.handleAngleSelection(slices: slices), "Free Space")
        XCTAssertNil(state.selectedAngle)

        controller.setAngleSelection(90)
        XCTAssertNil(controller.handleAngleSelection(slices: slices), "files cannot be opened")
    }

    func testPermissionsFormatting() {
        fs.permissions["/dir/a"] = 0o755
        XCTAssertEqual(controller.permissions(of: item("a", 1, directory: true), inDirectory: "/dir"), "drwxr-xr-x")
        XCTAssertEqual(PieChartController.formatPermissions(0o640, isDirectory: false), "-rw-r-----")
    }
}
