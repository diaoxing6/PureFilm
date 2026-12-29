import Foundation
import ImageIO
import UniformTypeIdentifiers

struct RollEntry: Identifiable, Codable, Sendable, Equatable {
    let id: UUID
    let date: Date
    let stockID: String
    let aspectID: String
    let zoom: String
    let imported: Bool
    let keptOriginal: Bool

    init(id: UUID = UUID(), date: Date, stockID: String, aspectID: String,
         zoom: String, imported: Bool, keptOriginal: Bool) {
        self.id = id
        self.date = date
        self.stockID = stockID
        self.aspectID = aspectID
        self.zoom = zoom
        self.imported = imported
        self.keptOriginal = keptOriginal && !imported
    }

    fileprivate var folder: URL { RollStore.root.appending(path: id.uuidString, directoryHint: .isDirectory) }
    var previewURL: URL { folder.appending(path: "preview.jpg") }
    var thumbnailURL: URL { folder.appending(path: "thumbnail.jpg") }
}

/// Only PhotoStore accesses this index. Every entry has a self-contained folder;
/// losing the aggregate index never costs a picture or requires photo-library reads.
enum RollStore {
    static let root = URL.applicationSupportDirectory.appending(path: "Roll", directoryHint: .isDirectory)
    private static let index = root.appending(path: "index.json")

    static func prepareDirectory(_ directory: URL) throws {
        var url = directory
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    static func readEntry(at directory: URL) throws -> RollEntry {
        try JSONDecoder().decode(RollEntry.self, from: Data(contentsOf: directory.appending(path: "entry.json")))
    }

    static func writeEntry(_ entry: RollEntry, at directory: URL) throws {
        try JSONEncoder().encode(entry).write(to: directory.appending(path: "entry.json"), options: .atomic)
    }

    static func prepareImages(_ jpeg: Data, at directory: URL) throws {
        try autoreleasepool {
            guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            for (name, edge, quality) in [("preview.jpg", 1600, 0.88), ("thumbnail.jpg", 240, 0.80)] {
                let url = directory.appending(path: name)
                let settings: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: edge
                ]
                let data = NSMutableData()
                guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, settings as CFDictionary),
                      let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
                else { throw CocoaError(.fileReadCorruptFile) }
                CGImageDestinationAddImage(destination, image, [
                    kCGImageDestinationLossyCompressionQuality: quality
                ] as CFDictionary)
                guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
                try (data as Data).write(to: url, options: .atomic)
            }
        }
    }

    /// A nil staging folder is possible for legacy JPEGs and low-storage direct saves.
    static func commit(_ entry: RollEntry, staged: URL?, jpeg: Data?) throws {
        let fm = FileManager.default
        if contains(entry) { return }
        try prepareDirectory(root)
        let work = staged ?? root.appending(path: ".new-" + entry.id.uuidString, directoryHint: .isDirectory)
        if staged == nil {
            try prepareDirectory(work)
            try writeEntry(entry, at: work)
        }
        defer { if staged == nil { try? fm.removeItem(at: work) } }
        if !fm.fileExists(atPath: work.appending(path: "preview.jpg").path) ||
           !fm.fileExists(atPath: work.appending(path: "thumbnail.jpg").path) {
            guard let jpeg else { throw CocoaError(.fileReadNoSuchFile) }
            try prepareImages(jpeg, at: work)
        }
        try fm.moveItem(at: work, to: entry.folder)
        // A crash before updating the cache is harmless. entries() checks the folder IDs.
        if var cached = readIndex() {
            cached.append(entry)
            writeIndex(cached)
        }
    }

    static func contains(_ entry: RollEntry) -> Bool {
        FileManager.default.fileExists(atPath: entry.folder.appending(path: "entry.json").path)
    }

    private static func readIndex() -> [RollEntry]? {
        guard let data = try? Data(contentsOf: index) else { return nil }
        return try? JSONDecoder().decode([RollEntry].self, from: data)
    }

    private static func writeIndex(_ entries: [RollEntry]) {
        try? JSONEncoder().encode(entries).write(to: index, options: .atomic)
    }

    static func entries() -> [RollEntry] {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                       options: .skipsHiddenFiles) else { return [] }
        let ids = Set(contents.compactMap { UUID(uuidString: $0.lastPathComponent) })
        let result: [RollEntry]
        if let cached = readIndex(), cached.count == ids.count, Set(cached.map(\.id)) == ids {
            result = cached
        } else {
            result = contents.compactMap { folder in
                guard let id = UUID(uuidString: folder.lastPathComponent),
                      let entry = try? readEntry(at: folder), entry.id == id else { return nil }
                return entry
            }
            writeIndex(result)
        }
        return result.sorted { $0.date == $1.date ? $0.id.uuidString > $1.id.uuidString : $0.date > $1.date }
    }

    static func remove(_ entry: RollEntry) throws {
        try FileManager.default.removeItem(at: entry.folder)
        if let cached = readIndex() { writeIndex(cached.filter { $0.id != entry.id }) }
    }
}
