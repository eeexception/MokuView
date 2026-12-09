import Foundation

struct FileSystemResourceValues: Sendable {
    var isDirectory: Bool?
    var isSymbolicLink: Bool?
    var fileSize: Int?
    var fileAllocatedSize: Int?
    var totalFileAllocatedSize: Int?
    var contentModificationDate: Date?
    var volumeName: String?
    var volumeTotalCapacity: Int?
    var volumeAvailableCapacity: Int?
    /// `true` when the item is the root of a mounted volume (a mount point).
    var isVolume: Bool?

    init(
        isDirectory: Bool? = nil,
        isSymbolicLink: Bool? = nil,
        fileSize: Int? = nil,
        fileAllocatedSize: Int? = nil,
        totalFileAllocatedSize: Int? = nil,
        contentModificationDate: Date? = nil,
        volumeName: String? = nil,
        volumeTotalCapacity: Int? = nil,
        volumeAvailableCapacity: Int? = nil,
        isVolume: Bool? = nil
    ) {
        self.isDirectory = isDirectory
        self.isSymbolicLink = isSymbolicLink
        self.fileSize = fileSize
        self.fileAllocatedSize = fileAllocatedSize
        self.totalFileAllocatedSize = totalFileAllocatedSize
        self.contentModificationDate = contentModificationDate
        self.volumeName = volumeName
        self.volumeTotalCapacity = volumeTotalCapacity
        self.volumeAvailableCapacity = volumeAvailableCapacity
        self.isVolume = isVolume
    }
}

protocol FileSystemProviderType: Sendable {
    func contentsOfDirectory(at url: URL, includingPropertiesForKeys keys: [URLResourceKey]?, options mask: FileManager.DirectoryEnumerationOptions) throws -> [URL]
    func resourceValues(for url: URL, keys: Set<URLResourceKey>) throws -> FileSystemResourceValues
    func trashItem(at url: URL, resultingItemURL outResultingURL: AutoreleasingUnsafeMutablePointer<NSURL?>?) throws
    func mountedVolumeURLs(includingResourceValuesForKeys propertyKeys: [URLResourceKey]?, options: FileManager.VolumeEnumerationOptions) -> [URL]?
    func posixPermissions(for url: URL) -> UInt16
    /// Calls `body` for every item directly inside `url`. Throws if the directory cannot be read.
    /// Has a default implementation; providers may override it to avoid materialising the whole listing.
    func enumerateDirectory(at url: URL, keys: [URLResourceKey], _ body: (URL, FileSystemResourceValues) -> Void) throws
}

extension FileSystemProviderType {
    func enumerateDirectory(at url: URL, keys: [URLResourceKey], _ body: (URL, FileSystemResourceValues) -> Void) throws {
        let keySet = Set(keys)
        for item in try contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: []) {
            if let values = try? resourceValues(for: item, keys: keySet) {
                body(item, values)
            }
        }
    }
}

struct LocalFileSystemProvider: FileSystemProviderType {
    init() {}

    func contentsOfDirectory(at url: URL, includingPropertiesForKeys keys: [URLResourceKey]?, options mask: FileManager.DirectoryEnumerationOptions) throws -> [URL] {
        return try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask)
    }

    func resourceValues(for url: URL, keys: Set<URLResourceKey>) throws -> FileSystemResourceValues {
        let res = try url.resourceValues(forKeys: keys)
        return FileSystemResourceValues(
            isDirectory: res.isDirectory,
            isSymbolicLink: res.isSymbolicLink,
            fileSize: res.fileSize,
            fileAllocatedSize: res.fileAllocatedSize,
            totalFileAllocatedSize: res.totalFileAllocatedSize,
            contentModificationDate: res.contentModificationDate,
            volumeName: res.volumeName,
            volumeTotalCapacity: res.volumeTotalCapacity,
            volumeAvailableCapacity: res.volumeAvailableCapacity,
            isVolume: res.isVolume
        )
    }

    func trashItem(at url: URL, resultingItemURL outResultingURL: AutoreleasingUnsafeMutablePointer<NSURL?>?) throws {
        try FileManager.default.trashItem(at: url, resultingItemURL: outResultingURL)
    }

    func mountedVolumeURLs(includingResourceValuesForKeys propertyKeys: [URLResourceKey]?, options: FileManager.VolumeEnumerationOptions) -> [URL]? {
        return FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: propertyKeys, options: options)
    }

    func posixPermissions(for url: URL) -> UInt16 {
        var st = stat()
        if stat(url.path, &st) == 0 {
            return UInt16(st.st_mode & 0o7777)
        }
        return 0
    }

    /// Streams the directory in small batches, so even a folder with a million
    /// entries never holds more than a few hundred URL objects in memory.
    func enumerateDirectory(at url: URL, keys: [URLResourceKey], _ body: (URL, FileSystemResourceValues) -> Void) throws {
        var failure: Error?
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: keys,
            options: [.skipsSubdirectoryDescendants],
            errorHandler: { _, error in
                failure = error
                return false
            }
        ) else {
            throw CocoaError(.fileReadUnknown)
        }

        let keySet = Set(keys)
        var count = 0
        var finished = false
        while !finished {
            autoreleasepool {
                for _ in 0..<256 {
                    guard let item = enumerator.nextObject() as? URL else {
                        finished = true
                        return
                    }
                    count += 1
                    if let values = try? resourceValues(for: item, keys: keySet) {
                        body(item, values)
                    }
                }
            }
        }
        if let failure { throw failure }

        // An unreadable directory can look exactly like an empty one to the enumerator: make sure.
        if count == 0 {
            guard let dir = opendir(url.path) else {
                throw CocoaError(.fileReadNoPermission)
            }
            closedir(dir)
        }
    }
}
