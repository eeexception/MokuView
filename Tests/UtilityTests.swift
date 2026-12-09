import XCTest
@testable import MokuView

final class UtilityTests: XCTestCase {
    func testByteCountFormatter() {
        XCTAssertEqual(ByteCountFormatter.formattedSize(0), "0 KB")
        XCTAssertFalse(ByteCountFormatter.formattedSize(1024).isEmpty)
    }

    func testScanProgress() {
        let progress = ScanProgress()
        progress.add(bytes: 100, files: 1, path: "/a")
        progress.add(bytes: 200, files: 2)
        progress.addUnreadable()

        XCTAssertEqual(progress.snapshot(), ScanProgress.Snapshot(bytes: 300, files: 3, directories: 2, unreadable: 1))
        XCTAssertEqual(progress.lastPath(), "/a")
    }

    func testTotalsArithmetic() {
        let a = Totals(size: 10, logicalSize: 8, files: 2, folders: 1)
        let b = Totals(size: 4, logicalSize: 3, files: 1, folders: 0)
        XCTAssertEqual(a + b, Totals(size: 14, logicalSize: 11, files: 3, folders: 1))
        XCTAssertEqual(a - b, Totals(size: 6, logicalSize: 5, files: 1, folders: 1))
        XCTAssertEqual((b - a).clamped, Totals())
    }
}

final class VolumesHelperTests: XCTestCase {
    func testGetMountedVolumes() {
        let fs = MockFileSystemProvider()
        fs.mockedVolumes = ["/Volumes/Data", "/Volumes/Update", "/Volumes/Recovery"].map { URL(fileURLWithPath: $0) }
        fs.setVolume("/Volumes/Data", name: "Data", total: 1000, available: 400)
        fs.setVolume("/Volumes/Update", name: "Update", total: 500, available: 200)
        fs.setVolume("/Volumes/Recovery", name: "Recovery", total: 500, available: 200)

        let volumes = VolumesHelper.getMountedVolumes(provider: fs)

        XCTAssertEqual(volumes.count, 1)
        XCTAssertEqual(volumes.first?.name, "Data")
        XCTAssertEqual(volumes.first?.totalCapacity, 1000)
        XCTAssertEqual(volumes.first?.availableCapacity, 400)
        XCTAssertEqual(volumes.first?.usedCapacity, 600)
        XCTAssertEqual(volumes.first?.percentageFree, 0.4)
    }
}
