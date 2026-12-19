import Foundation

enum ZLibraryDownloadFiles {
    private static let prefix = "zlib_"

    static func destination() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(prefix + UUID().uuidString)
    }

    struct CleanupResult: Sendable {
        var removed = 0
        var bytes: Int64 = 0
        var failed = 0
    }

    static func clean(in directory: URL = FileManager.default.temporaryDirectory) throws -> CleanupResult {
        let manager = FileManager.default
        let files = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        var result = CleanupResult()
        for file in files {
            let name = file.lastPathComponent
            guard name.hasPrefix(prefix), UUID(uuidString: String(name.dropFirst(prefix.count))) != nil else { continue }
            do {
                // removeItem also removes directories recursively. Only unlink regular downloads.
                let attributes = try manager.attributesOfItem(atPath: file.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular else { continue }
                let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
                try manager.removeItem(at: file)
                result.removed += 1
                result.bytes += size
            } catch {
                result.failed += 1
            }
        }
        return result
    }
}
