import AVFoundation
import ImageIO
import Photos
import UIKit
import Combine

@MainActor
final class CameraModel: ObservableObject {
    let frames = LatestFrame()
    private let service = CameraService()
    private let store = PhotoStore()
    private var foreground = false
    private var permissionRequest = false
    @Published private var inspectedPending = false
    private var inspecting = false
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var bannerTask: Task<Void, Never>?

    private struct Shot {
        let entry: RollEntry
        let stock: FilmStock
        let aspect: PhotoAspect?
        let effects: FilmEffects
    }
    private var shot: Shot?
    private var stagedEntry: RollEntry?
    private var stagedReview: UIImage?
    private var unprocessed: Data?

    let availableStocks = FilmLibrary.shared.available
    @Published private(set) var stock = FilmStock.classicChrome
    @Published private(set) var aspect = PhotoAspect.fourThree
    @Published private(set) var favorites = Set<String>()
    var sortedStocks: [FilmStock] {
        availableStocks.filter { favorites.contains($0.id) } + availableStocks.filter { !favorites.contains($0.id) }
    }
    @Published var effects = FilmEffects() {
        didSet {
            if let data = try? JSONEncoder().encode(effects) {
                UserDefaults.standard.set(data, forKey: "filmEffects")
            }
        }
    }
    @Published var grid = false { didSet { UserDefaults.standard.set(grid, forKey: "grid") } }
    @Published var level = false { didSet { UserDefaults.standard.set(level, forKey: "level") } }
    @Published var keepOriginal = false {
        didSet { UserDefaults.standard.set(keepOriginal, forKey: "keepOriginal") }
    }
    @Published private(set) var availableZoomStops: [ZoomStop] = []
    @Published private(set) var zoomStop = ZoomStop.main
    @Published private var zoomChanging = false
    @Published private(set) var front = false
    @Published private(set) var flash = FlashChoice.off
    @Published private(set) var flashModes: [FlashChoice] = [.off]
    @Published private(set) var exposure: Float = 0
    @Published private(set) var exposureRange: ClosedRange<Float> = -2...2
    @Published private(set) var ready = false
    @Published private(set) var cameraDenied = false
    @Published private(set) var cameraError: String?
    @Published private(set) var hasPending = false
    @Published private(set) var working = false
    @Published private(set) var banner: String?
    @Published private(set) var savedReview: UIImage?
    @Published private(set) var savedEntry: RollEntry?
    @Published private(set) var roll: [RollEntry] = []
    @Published var saveFailure: String?

    var profileWarning: String? {
        let missing = FilmStock.allCases.count - availableStocks.count
        return missing == 0 ? nil : "\(missing) 款色表未加载，请重新安装完整版本。"
    }
    var canEdit: Bool { !working && !hasPending && !zoomChanging }
    var canChangeZoom: Bool { ready && canEdit && cameraError == nil }
    var canShoot: Bool {
        canChangeZoom && inspectedPending && availableStocks.contains(stock)
            && availableZoomStops.contains(zoomStop)
    }
    var canImport: Bool { inspectedPending && canEdit && !availableStocks.isEmpty }
    var needsPhotoSettings: Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        return status == .denied || status == .restricted
    }

    init() {
        let defaults = UserDefaults.standard
        aspect = defaults.string(forKey: "selectedAspect").flatMap(PhotoAspect.init(rawValue:)) ?? .fourThree
        let chosen = defaults.string(forKey: "selectedFilm").flatMap(FilmStock.init(rawValue:)) ?? .classicChrome
        stock = availableStocks.contains(chosen) ? chosen : (availableStocks.first ?? .classicChrome)
        favorites = Set(defaults.stringArray(forKey: "favoriteFilms") ?? [])
        grid = defaults.bool(forKey: "grid")
        level = defaults.bool(forKey: "level")
        keepOriginal = defaults.bool(forKey: "keepOriginal")
        if let data = defaults.data(forKey: "filmEffects"),
           let stored = try? JSONDecoder().decode(FilmEffects.self, from: data) {
            effects = stored
        }

        service.onFrame = { [frames] buffer, orientation in
            frames.push(buffer, orientation: orientation)
        }
        service.onState = { [weak self] available, explanation in
            guard let self, self.foreground else { return }
            self.ready = available
            if !available { self.zoomChanging = false }
            self.cameraError = explanation
        }
        service.onZoom = { [weak self] stops, selected in
            guard let self, self.foreground else { return }
            self.availableZoomStops = stops
            self.zoomStop = selected
            self.zoomChanging = false
        }
        service.onCamera = { [weak self] isFront, modes, range in
            guard let self, self.foreground else { return }
            if self.front != isFront { self.exposure = 0 }
            self.front = isFront
            self.flashModes = modes.isEmpty ? [.off] : modes
            if !self.flashModes.contains(self.flash) { self.flash = .off }
            self.exposureRange = range
            self.exposure = min(range.upperBound, max(range.lowerBound, self.exposure))
        }
        service.onPhoto = { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let bytes):
                Task { await self.process(bytes) }
            case .failure(let error):
                self.shot = nil
                self.finishWork()
                self.saveFailure = "未拍到照片。\(error.localizedDescription)"
            }
        }
    }

    func activate() {
        foreground = true
        inspectPending()
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            cameraDenied = false
            cameraError = nil
            service.start()
        case .notDetermined:
            guard !permissionRequest else { return }
            permissionRequest = true
            Task {
                _ = await AVCaptureDevice.requestAccess(for: .video)
                permissionRequest = false
                if foreground { activate() }
            }
        default:
            ready = false
            cameraDenied = true
            cameraError = "请在设置中允许 Pure Film 使用相机。"
        }
    }

    func pause() {
        foreground = false
        ready = false
        zoomChanging = false
        service.stop()
        _ = frames.take()
    }

    func previewFailed() {
        pause()
        cameraError = "取景器暂时无法显示，请重试。"
    }

    func select(_ film: FilmStock) {
        guard !working, !hasPending, stock != film, availableStocks.contains(film) else { return }
        stock = film
        UserDefaults.standard.set(film.id, forKey: "selectedFilm")
    }

    func toggleFavorite(_ film: FilmStock) {
        if favorites.contains(film.id) { favorites.remove(film.id) }
        else { favorites.insert(film.id) }
        UserDefaults.standard.set(favorites.sorted(), forKey: "favoriteFilms")
    }

    func setZoom(_ stop: ZoomStop) {
        guard canChangeZoom, stop != zoomStop, availableZoomStops.contains(stop) else { return }
        zoomChanging = true
        service.setZoom(stop)
    }

    func switchCamera() {
        guard canChangeZoom else { return }
        zoomChanging = true
        _ = frames.take()
        service.switchCamera()
    }

    func setFlash(_ choice: FlashChoice) {
        guard canChangeZoom, flashModes.contains(choice) else { return }
        flash = choice
    }

    func focus(at location: CGPoint, size: CGSize) {
        guard canChangeZoom, let point = frames.sensorPoint(location, size: size, aspect: aspect) else { return }
        service.focus(at: point)
    }

    func setExposure(_ value: Float) {
        guard canChangeZoom else { return }
        let ev = min(exposureRange.upperBound, max(exposureRange.lowerBound, (value * 10).rounded() / 10))
        guard ev != exposure else { return }
        exposure = ev
        service.setExposure(ev)
    }

    func setAspect(_ selection: PhotoAspect) {
        guard canEdit, aspect != selection else { return }
        aspect = selection
        UserDefaults.standard.set(selection.rawValue, forKey: "selectedAspect")
    }

    private func inspectPending() {
        guard !inspectedPending, !inspecting else { return }
        inspecting = true
        Task {
            defer { inspecting = false }
            do {
                if let data = try await store.pendingPhoto() {
                    hasPending = true
                    stagedEntry = try await store.pendingEntry()
                    stagedReview = await Self.makeReview(data)
                    saveFailure = "有一张成片尚未写入相册。请先重试保存。"
                }
                roll = await store.entries()
                if savedReview == nil, let recent = roll.first {
                    let image = await Task.detached(priority: .utility) {
                        UIImage(contentsOfFile: recent.previewURL.path)
                    }.value
                    if roll.first?.id == recent.id {
                        savedEntry = recent
                        savedReview = image
                    }
                }
                inspectedPending = true
            } catch {
                hasPending = true
                saveFailure = "无法检查暂存的照片。\(error.localizedDescription)"
            }
        }
    }

    func removeLocal(_ entry: RollEntry) async throws {
        try await store.removeFromRoll(entry)
        roll.removeAll { $0.id == entry.id }
        if savedEntry?.id == entry.id {
            savedReview = nil
            savedEntry = nil
            if let recent = roll.first {
                let image = await Task.detached(priority: .utility) {
                    UIImage(contentsOfFile: recent.previewURL.path)
                }.value
                if roll.first?.id == recent.id {
                    savedReview = image
                    savedEntry = recent
                }
            }
        }
    }

    func shoot() {
        guard canShoot else { return }
        let entry = RollEntry(date: Date(), stockID: stock.id, aspectID: aspect.rawValue,
                              zoom: front ? "前置 " + zoomStop.title : zoomStop.title,
                              imported: false, keptOriginal: keepOriginal)
        shot = Shot(entry: entry, stock: stock, aspect: aspect, effects: effects)
        beginWork()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        service.capture(zoom: zoomStop, flash: flash)
    }

    func saveImport(_ bytes: Data, stock: FilmStock, aspect: PhotoAspect?, effects: FilmEffects, date: Date) async {
        guard canImport else { return }
        let entry = RollEntry(date: date, stockID: stock.id, aspectID: aspect?.rawValue ?? "原画幅",
                              zoom: "导入", imported: true, keptOriginal: false)
        shot = Shot(entry: entry, stock: stock, aspect: aspect, effects: effects)
        beginWork()
        await process(bytes)
    }

    func retry() {
        guard hasPending, !working else { return }
        if !inspectedPending {
            hasPending = false
            inspectPending()
            return
        }
        beginWork()
        Task {
            if let unprocessed {
                await process(unprocessed)
            } else {
                do {
                    let recorded = try await store.retry()
                    await didSave(recorded: recorded)
                } catch { reportSaveFailure(error) }
            }
        }
    }

    private func process(_ bytes: Data) async {
        guard let current = shot else {
            finishWork()
            saveFailure = "无法确定本次拍摄的胶卷，请重新拍摄。"
            return
        }
        unprocessed = bytes
        let jpeg: Data
        do {
            jpeg = try await Task.detached(priority: .userInitiated) {
                try FilmEngine.shared.develop(bytes, stock: current.stock, aspect: current.aspect,
                                              effects: current.effects, date: current.entry.date)
            }.value
        } catch {
            // A failed import still exists in Photos. Keep the editor available for another choice.
            hasPending = !current.entry.imported
            if !hasPending { unprocessed = nil; shot = nil }
            finishWork()
            saveFailure = "照片冲洗失败。\(error.localizedDescription)"
            return
        }
        unprocessed = nil
        stagedEntry = current.entry
        stagedReview = await Self.makeReview(jpeg)
        do {
            let recorded = try await store.save(jpeg, original: current.entry.keptOriginal ? bytes : nil,
                                                entry: current.entry)
            await didSave(recorded: recorded)
        } catch { reportSaveFailure(error) }
    }

    private static func makeReview(_ jpeg: Data) async -> UIImage? {
        await Task.detached(priority: .utility) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1800,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let src = CGImageSourceCreateWithData(jpeg as CFData, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
            else { return nil }
            return UIImage(cgImage: cg)
        }.value
    }

    private func beginWork() {
        working = true
        saveFailure = nil
        bannerTask?.cancel()
        banner = nil
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Finish photo") { [weak self] in
            self?.endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func finishWork() {
        working = false
        endBackgroundTask()
    }

    private func didSave(recorded: Bool) async {
        let paired = stagedEntry?.keptOriginal == true
        savedEntry = stagedEntry
        savedReview = stagedReview
        stagedReview = nil
        stagedEntry = nil
        shot = nil
        hasPending = false
        saveFailure = nil
        if recorded { roll = await store.entries() }
        finishWork()
        banner = recorded ? (paired ? "已存入成片和原图" : "已存入照片") : "照片已保存，本机预览未写入"
        bannerTask = Task {
            try? await Task.sleep(for: .seconds(2.1))
            guard !Task.isCancelled else { return }
            banner = nil
        }
    }

    private func reportSaveFailure(_ error: Error) {
        hasPending = true
        finishWork()
        saveFailure = error.localizedDescription
    }
}
