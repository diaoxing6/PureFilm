import ImageIO
import PhotosUI
import SwiftUI

/// Edits only the local copy. Choosing a film here never changes the camera.
struct ImportStudio: View {
    @ObservedObject var model: CameraModel
    let gold: Color

    @Environment(\.dismiss) private var dismiss
    @State private var stock: FilmStock
    @State private var effects: FilmEffects
    @State private var aspect: PhotoAspect?
    @State private var picking = false
    @State private var openedPicker = false
    @State private var selection: PhotosPickerItem?
    @State private var source: ImportedPhoto?
    @State private var preview: StudioPreview?
    @State private var failedRequest: StudioRequest?
    @State private var worker = ImportWorker()
    @State private var loading = false
    @State private var saving = false
    @State private var errorMessage: String?
    @GestureState private var pressing = false
    @State private var accessibleOriginal = false

    init(model: CameraModel, gold: Color) {
        self.model = model
        self.gold = gold
        _stock = State(initialValue: model.stock)
        _effects = State(initialValue: model.effects)
    }

    private var request: StudioRequest? {
        guard let source else { return nil }
        return StudioRequest(id: source.id, stock: stock, aspect: aspect, effects: effects)
    }

    private var comparing: Bool { pressing || accessibleOriginal }
    private var canSave: Bool {
        model.canImport && !loading && !saving && preview != nil && preview?.request == request
    }

    var body: some View {
        let current = request
        VStack(spacing: 0) {
            header
            if source != nil {
                GeometryReader { area in
                    VStack(spacing: 0) {
                        imageArea
                            .frame(height: max(165, area.size.height - 354, area.size.height * 0.40))
                        tools
                        Divider()
                        ScrollView {
                            VStack(spacing: 10) {
                                stockStrip
                                EffectsEditor(effects: $effects, gold: gold)
                                    .padding(.horizontal, 20)
                            }
                            .padding(.vertical, 10)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                    }
                }
                .disabled(loading || saving || model.working)
            } else {
                Spacer()
                if !loading {
                    Button(action: choosePhoto) {
                        VStack(spacing: 15) {
                            Image(systemName: "photo.badge.plus")
                                .font(.system(size: 38, weight: .light)).foregroundStyle(gold)
                            Text("选择照片").font(.headline)
                        }
                        .padding(22).contentShape(Rectangle())
                    }
                    Text("冲洗后另存一张，原图不变。").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .foregroundStyle(.white)
        .tint(gold)
        .background(Color(white: 0.065).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .overlay {
            if loading || saving {
                ProgressView(saving ? "正在冲洗" : "正在读取照片")
                    .padding(22).background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .interactiveDismissDisabled(saving)
        .photosPicker(isPresented: $picking, selection: $selection, matching: .images,
                      preferredItemEncoding: .current)
        .onAppear {
            if !openedPicker { openedPicker = true; choosePhoto() }
        }
        .task(id: selection) { [selection] in
            guard let selection else { return }
            await load(selection)
        }
        .task(id: current) {
            guard let current, let source, source.id == current.id else { return }
            await update(source, for: current)
        }
        .alert("照片冲洗", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    private var header: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.body.weight(.medium))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("取消导入").disabled(saving)
            Text("照片冲洗").font(.headline)
            Spacer()
            Button("保存新照片") { Task { await save() } }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(canSave ? gold : .white.opacity(0.35))
                .frame(minHeight: 44)
                .disabled(!canSave)
        }
        .padding(.leading, 6).padding(.trailing, 18).padding(.vertical, 5)
    }

    private var imageArea: some View {
        ZStack {
            Color.black
            if let preview, preview.request.id == source?.id {
                Image(decorative: comparing ? preview.original : preview.film, scale: 1)
                    .resizable().scaledToFit()
            }
            if let failedRequest, failedRequest == request {
                Text("预览失败，请换照片或重新调整画幅。")
                    .font(.footnote).padding(12)
                    .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 12))
            } else if preview == nil || preview?.request.aspect != aspect {
                ProgressView().padding(12).background(.black.opacity(0.65), in: Circle())
            }
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).updating($pressing) { _, active, _ in active = true })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(comparing ? "原色照片" : "\(stock.title) 成片预览")
        .accessibilityHint("轻点两下切换原色和成片")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { accessibleOriginal.toggle() }
    }

    private var tools: some View {
        HStack {
            Button(action: choosePhoto) {
                Label("换照片", systemImage: "photo.on.rectangle").frame(minHeight: 44)
            }
            Spacer()
            Text(comparing ? "原色" : "按住看原色").foregroundStyle(comparing ? gold : .secondary)
            Spacer()
            Menu {
                Picker("画幅", selection: $aspect) {
                    Text("原画幅").tag(PhotoAspect?.none)
                    ForEach(PhotoAspect.allCases) { ratio in
                        Text(ratio.rawValue).tag(Optional(ratio))
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "crop")
                    Text(aspect?.rawValue ?? "原画幅").monospacedDigit()
                    Image(systemName: "chevron.down").font(.caption2)
                }
                .frame(minHeight: 44)
            }
            .accessibilityLabel("画幅，\(aspect?.rawValue ?? "原画幅")")
        }
        .font(.footnote.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75)
        .padding(.horizontal, 16)
    }

    private var stockStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 7) {
                    ForEach(model.sortedStocks) { film in
                        let selected = film == stock
                        Button {
                            stock = film
                            withAnimation(.snappy) { proxy.scrollTo(film.id, anchor: .center) }
                        } label: {
                            Text(film.title).font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14).frame(height: 36)
                                .foregroundStyle(selected ? Color.black : .white.opacity(0.82))
                                .background(selected ? gold : .white.opacity(0.085), in: Capsule())
                                .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .id(film.id)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
            .onAppear { proxy.scrollTo(stock.id, anchor: .center) }
        }
    }

    private func choosePhoto() {
        selection = nil  // Re-selecting the same Photos item should also trigger a load.
        picking = true
    }

    private func load(_ item: PhotosPickerItem) async {
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            guard let data = try await item.loadTransferable(type: Data.self), !data.isEmpty else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try Task.checkCancellation()
            let imported = try await worker.read(data)
            try Task.checkCancellation()
            source = imported
            aspect = nil
            preview = nil
            accessibleOriginal = false
        } catch {
            if !Task.isCancelled { errorMessage = "无法读取所选照片，请检查下载状态或换一张照片。" }
        }
    }

    private func update(_ input: ImportedPhoto, for key: StudioRequest) async {
        let previous = preview
        do {
            // Coalesce slider movement. The worker checks cancellation again at the
            // head of its serial queue so stale full-photo decodes cannot pile up.
            if previous != nil { try await Task.sleep(for: .milliseconds(95)) }
            let result = try await worker.render(input, key: key, previous: previous)
            try Task.checkCancellation()
            guard key == request else { return }
            failedRequest = nil
            preview = result
        } catch {
            guard !Task.isCancelled, key == request else { return }
            failedRequest = key
            errorMessage = "预览失败，请换一张照片或调整画幅。\(error.localizedDescription)"
        }
    }

    private func save() async {
        guard let source, canSave else { return }
        saving = true
        defer { saving = false }
        await model.saveImport(source.bytes, stock: stock, aspect: aspect, effects: effects, date: source.date)
        if model.hasPending { dismiss(); return }
        if let failure = model.saveFailure {
            model.saveFailure = nil
            errorMessage = failure
        } else {
            dismiss()
        }
    }
}

private struct ImportedPhoto: Sendable {
    let id = UUID()
    let bytes: Data
    let date: Date
}

private struct StudioRequest: Equatable, Sendable {
    let id: UUID
    let stock: FilmStock
    let aspect: PhotoAspect?
    let effects: FilmEffects
}

private struct StudioPreview: Sendable {
    let request: StudioRequest
    let original: CGImage
    let film: CGImage
}

private actor ImportWorker {
    func read(_ bytes: Data) throws -> ImportedPhoto {
        try Task.checkCancellation()
        guard let image = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let metadata = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any]
        else { throw CocoaError(.fileReadCorruptFile) }
        var date = Date()
        if let exif = metadata[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let original = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            // Use the photographer's calendar date as written, without shifting it
            // across midnight when a photo from a different time zone is imported.
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.calendar = Calendar(identifier: .gregorian)
            parser.timeZone = .current
            parser.dateFormat = "yyyy:MM:dd HH:mm:ss"
            date = parser.date(from: original) ?? date
        }
        return ImportedPhoto(bytes: bytes, date: date)
    }

    func render(_ source: ImportedPhoto, key: StudioRequest, previous: StudioPreview?) throws -> StudioPreview {
        func thumbnail(original: Bool) throws -> CGImage {
            try Task.checkCancellation()
            return try FilmEngine.shared.previewForImport(source.bytes, stock: key.stock, aspect: key.aspect,
                                                          effects: key.effects, date: source.date, original: original)
        }
        let before: CGImage
        if let previous, previous.request.id == key.id, previous.request.aspect == key.aspect {
            before = previous.original
        } else {
            before = try thumbnail(original: true)
        }
        return StudioPreview(request: key, original: before, film: try thumbnail(original: false))
    }
}
