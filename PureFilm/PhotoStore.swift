import Foundation
import ImageIO
import Photos
import UniformTypeIdentifiers

/// One outstanding frame. PhotoKit has add-only access; the roll is entirely app-local.
actor PhotoStore {
    private struct Frame {
        let jpeg: Data
        let original: Data?
        let entry: RollEntry
    }

    private let directory = URL.applicationSupportDirectory.appending(path: "Pending", directoryHint: .isDirectory)
    private var legacyURL: URL { directory.appending(path: "PureFilm.jpg") }
    private var packet: URL { directory.appending(path: "Current", directoryHint: .isDirectory) }
    private var record: URL { packet.appending(path: "Record", directoryHint: .isDirectory) }
    private var photoURL: URL { packet.appending(path: "Processed.jpg") }
    private var pending: Frame?
    private var stagedURL: URL?
    private var writing = false
    private var lastSavedID: UUID?

    func entries() -> [RollEntry] { RollStore.entries() }

    func removeFromRoll(_ entry: RollEntry) throws {
        do { try RollStore.remove(entry) }
        catch { throw StoreError("无法移除本地预览，请稍后重试。") }
    }

    func pendingPhoto() throws -> Data? { try current()?.jpeg }
    func pendingEntry() throws -> RollEntry? { try current()?.entry }

    private func current() throws -> Frame? {
        if let pending { return pending }
        do {
            if FileManager.default.fileExists(atPath: packet.path) {
                if let jpeg = try readIfPresent(photoURL) {
                    let entry = try RollStore.readEntry(at: record)
                    let original = entry.keptOriginal ? try Data(contentsOf: packet.appending(path: "Original")) : nil
                    pending = Frame(jpeg: jpeg, original: original, entry: entry)
                    stagedURL = photoURL
                    return pending
                }
                // The packet was published atomically with Processed.jpg. PhotoKit moved
                // that file, but the app stopped before finishing the local roll.
                if let entry = try? RollStore.readEntry(at: record) {
                    try? RollStore.commit(entry, staged: record, jpeg: nil)
                }
                try? FileManager.default.removeItem(at: packet)
            }

            guard let jpeg = try readIfPresent(legacyURL) else { return nil }
            let defaults = UserDefaults.standard
            let date = try? legacyURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            let entry = RollEntry(date: date ?? Date(), stockID: defaults.string(forKey: "pendingFilm") ?? "",
                                  aspectID: defaults.string(forKey: "pendingAspect") ?? "4:3", zoom: "",
                                  imported: false, keptOriginal: false)
            pending = Frame(jpeg: jpeg, original: nil, entry: entry)
            stagedURL = legacyURL
            return pending
        } catch {
            throw StoreError("无法完整读取待存照片。请解锁手机并检查储存空间后重试。")
        }
    }

    private func readIfPresent(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url, options: .uncached) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    private func stage(_ frame: Frame) throws {
        let fm = FileManager.default
        try RollStore.prepareDirectory(directory)
        let work = directory.appending(path: ".writing", directoryHint: .isDirectory)
        let metadata = work.appending(path: "Record", directoryHint: .isDirectory)
        if fm.fileExists(atPath: work.path) { try fm.removeItem(at: work) }
        defer { try? fm.removeItem(at: work) }
        try fm.createDirectory(at: metadata, withIntermediateDirectories: true)
        try RollStore.writeEntry(frame.entry, at: metadata)
        try frame.jpeg.write(to: work.appending(path: "Processed.jpg"), options: .completeFileProtectionUntilFirstUserAuthentication)
        try frame.original?.write(to: work.appending(path: "Original"), options: .completeFileProtectionUntilFirstUserAuthentication)
        try fm.moveItem(at: work, to: packet)
        stagedURL = photoURL
    }

    /// Throws only for failure to save in Photos. False means the optional roll preview failed.
    @discardableResult
    func save(_ jpeg: Data, original: Data?, entry: RollEntry) async throws -> Bool {
        guard !writing else { throw StoreError("照片正在保存，请稍候。") }
        if entry.id == lastSavedID || RollStore.contains(entry) { return RollStore.contains(entry) }
        guard (try? current()) == nil else {
            throw StoreError("上一张照片尚未存入相册，请先完成保存。")
        }
        let source = entry.keptOriginal && !entry.imported ? original : nil
        guard !entry.keptOriginal || source != nil else {
            throw StoreError("无法获取相机原图，请检查拍摄数据。")
        }
        pending = Frame(jpeg: jpeg, original: source, entry: entry)
        return try await retry()
    }

    @discardableResult
    func retry() async throws -> Bool {
        guard !writing else { throw StoreError("照片正在保存，请稍候。") }
        guard let frame = try current() else { return true }
        writing = true
        defer { writing = false }

        // Low disk space can prevent staging. Keep all bytes in memory and still try Photos.
        if stagedURL == nil { try? stage(frame) }
        let warning = stagedURL == nil ? "照片仅暂存在内存中，请勿退出。" : ""
        var status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        }
        switch status {
        case .authorized, .limited: break
        case .restricted:
            throw StoreError("设备限制了添加照片。解除限制后请重试。" + warning)
        default:
            throw StoreError("请在「设置」中允许 Pure Film 添加照片后重试。" + warning)
        }

        let file = stagedURL
        let rollFolder = file == photoURL ? record : nil
        if let rollFolder { try? RollStore.prepareImages(frame.jpeg, at: rollFolder) }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let name = "PureFilm-" + frame.entry.id.uuidString
                if let original = frame.original {
                    let originalRequest = PHAssetCreationRequest.forAsset()
                    originalRequest.creationDate = frame.entry.date
                    let options = PHAssetResourceCreationOptions()
                    options.originalFilename = name + "-Original." + Self.fileExtension(for: original)
                    originalRequest.addResource(with: .photo, data: original, options: options)
                }
                let request = PHAssetCreationRequest.forAsset()
                request.creationDate = frame.entry.date
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = name + ".jpg"
                if let file {
                    // PhotoKit removes this file only after the transaction succeeds.
                    options.shouldMoveFile = true
                    request.addResource(with: .photo, fileURL: file, options: options)
                } else {
                    request.addResource(with: .photo, data: frame.jpeg, options: options)
                }
            }
        } catch {
            throw StoreError("相册写入失败，请检查储存空间和照片权限后重试。" + warning)
        }

        // Never retry a completed Photos transaction, even when the local cache fails.
        lastSavedID = frame.entry.id
        pending = nil
        stagedURL = nil
        defer { if rollFolder != nil { try? FileManager.default.removeItem(at: packet) } }
        do {
            try RollStore.commit(frame.entry, staged: rollFolder, jpeg: frame.jpeg)
            return true
        } catch { return false }
    }

    private static func fileExtension(for data: Data) -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) else { return "jpg" }
        return UTType(type as String)?.preferredFilenameExtension ?? "jpg"
    }

    private struct StoreError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
