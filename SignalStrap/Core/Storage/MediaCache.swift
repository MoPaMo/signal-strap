import Foundation

/// On-disk cache for decrypted attachment payloads (voice notes, images). Files
/// are addressed by an opaque generated name stored on the `Message`. Kept in
/// Caches so the system can reclaim space under pressure.
enum MediaCache {
    private static let directory: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = caches.appendingPathComponent("Attachments", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static func url(for filename: String) -> URL {
        directory.appendingPathComponent(filename)
    }

    @discardableResult
    static func store(_ data: Data, fileExtension: String) throws -> String {
        let filename = "\(UUID().uuidString).\(fileExtension)"
        try data.write(to: url(for: filename), options: .atomic)
        return filename
    }

    static func data(for filename: String) -> Data? {
        try? Data(contentsOf: url(for: filename))
    }

    static func exists(_ filename: String) -> Bool {
        FileManager.default.fileExists(atPath: url(for: filename).path)
    }

    static func wipe() {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
}
