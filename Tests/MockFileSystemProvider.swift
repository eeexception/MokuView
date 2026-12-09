import Foundation
@testable import MokuView

/// In-memory file system. Everything is keyed by path, so URL spelling (trailing slash) does not matter.
/// Set it up before scanning; it is only read afterwards.
final class MockFileSystemProvider: @unchecked Sendable, FileSystemProviderType {
    private var contents: [String: [URL]] = ["/": []]
    private var resources: [String: FileSystemResourceValues] = [:]
    var unreadablePaths: Set<String> = []
    var permissions: [String: UInt16] = [:]
    var mockedVolumes: [URL]? = nil
    var throwErrorOnTrash: Error?
    private(set) var trashedURLs: [URL] = []

    func addDirectory(_ path: String, isVolume: Bool = false) {
        register(path, isDirectory: true)
        contents[path] = contents[path] ?? []
        resources[path] = FileSystemResourceValues(isDirectory: true, isSymbolicLink: false, isVolume: isVolume)
    }

    func addFile(_ path: String, size: Int, allocated: Int? = nil) {
        register(path, isDirectory: false)
        resources[path] = FileSystemResourceValues(isDirectory: false, isSymbolicLink: false, fileSize: size, totalFileAllocatedSize: allocated ?? size)
    }

    func addSymlink(_ path: String) {
        register(path, isDirectory: false)
        resources[path] = FileSystemResourceValues(isSymbolicLink: true)
    }

    func setVolume(_ path: String, name: String? = nil, total: Int? = nil, available: Int? = nil) {
        var values = resources[path] ?? FileSystemResourceValues()
        values.volumeName = name
        values.volumeTotalCapacity = total
        values.volumeAvailableCapacity = available
        resources[path] = values
    }

    private func register(_ path: String, isDirectory: Bool) {
        let parent = (path as NSString).deletingLastPathComponent
        if parent != path, contents[parent] == nil { addDirectory(parent) }
        let url = URL(fileURLWithPath: path, isDirectory: isDirectory)
        if !(contents[parent] ?? []).contains(where: { $0.path == path }) {
            contents[parent, default: []].append(url)
        }
    }

    // MARK: - FileSystemProviderType

    func contentsOfDirectory(at url: URL, includingPropertiesForKeys keys: [URLResourceKey]?, options mask: FileManager.DirectoryEnumerationOptions) throws -> [URL] {
        guard !unreadablePaths.contains(url.path), let items = contents[url.path] else {
            throw CocoaError(.fileReadNoPermission)
        }
        return items
    }

    func resourceValues(for url: URL, keys: Set<URLResourceKey>) throws -> FileSystemResourceValues {
        resources[url.path] ?? FileSystemResourceValues()
    }

    func trashItem(at url: URL, resultingItemURL outResultingURL: AutoreleasingUnsafeMutablePointer<NSURL?>?) throws {
        if let error = throwErrorOnTrash { throw error }
        trashedURLs.append(url)
        // Behave like a real disk: the item is gone afterwards.
        let path = url.path
        let parent = (path as NSString).deletingLastPathComponent
        contents[parent]?.removeAll { $0.path == path }
        contents = contents.filter { !PathUtil.isPath($0.key, inside: path) }
    }

    func mountedVolumeURLs(includingResourceValuesForKeys propertyKeys: [URLResourceKey]?, options: FileManager.VolumeEnumerationOptions) -> [URL]? {
        mockedVolumes
    }

    func posixPermissions(for url: URL) -> UInt16 {
        permissions[url.path] ?? 0
    }
}

@MainActor
func waitForScan(_ store: FileStore, timeout: TimeInterval = 20) async {
    let deadline = Date().addingTimeInterval(timeout)
    while store.isScanning, Date() < deadline {
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
}
