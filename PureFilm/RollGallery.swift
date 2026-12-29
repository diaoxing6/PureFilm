import SwiftUI
import ImageIO

struct RollGallery: View {
    @ObservedObject var model: CameraModel
    let gold: Color

    @Environment(\.dismiss) private var dismiss
    @State private var filter: String?
    @State private var opened: RollEntry?

    private var filmIDs: [String] {
        var seen = Set<String>()
        return model.roll.compactMap { seen.insert($0.stockID).inserted ? $0.stockID : nil }
    }

    private var visible: [RollEntry] {
        guard let filter else { return model.roll }
        return model.roll.filter { $0.stockID == filter }
    }

    var body: some View {
        let photos = visible
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("关闭胶卷相册")
                Text("胶卷相册").font(.title2.bold())
                Spacer()
                Text("\(photos.count) 张").font(.subheadline.monospacedDigit()).foregroundStyle(gold)
                    .padding(.trailing, 14)
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 55)

            if model.roll.isEmpty {
                ContentUnavailableView {
                    Label("还没有照片", systemImage: "film.stack")
                } description: {
                    Text("从这个版本开始，拍摄或导入后保存的成片，会在这里留下本机预览。")
                }
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 18) {
                        filterButton(nil, title: "全部")
                        ForEach(filmIDs, id: \.self) { id in
                            filterButton(id, title: FilmStock(rawValue: id)?.title ?? "其他胶卷")
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)

                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 3)], spacing: 3) {
                        ForEach(photos) { entry in
                            Button { opened = entry } label: {
                                Color.white.opacity(0.065)
                                    .aspectRatio(1, contentMode: .fit)
                                    .overlay { LocalPhoto(url: entry.thumbnailURL, thumbnail: true) }
                                    .clipped()
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(entry.filmTitle)，\(entry.date.formatted())")
                        }
                    }
                    .padding(.horizontal, 3)
                    Text("本机预览 · 完整照片保存在系统相册")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.62))
                        .padding(.vertical, 20)
                }
                .id(filter)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.065).ignoresSafeArea())
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .onChange(of: model.roll.count) { _, _ in
            if let filter, !filmIDs.contains(filter) { self.filter = nil }
        }
        .fullScreenCover(item: $opened) { entry in
            RollPager(photos: photos, first: entry, gold: gold, remove: model.removeLocal)
        }
    }

    private func filterButton(_ id: String?, title: String) -> some View {
        let selected = id == filter
        return Button { filter = id } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(selected ? gold : .white.opacity(0.68))
                .frame(minWidth: 44, minHeight: 48)
                .overlay(alignment: .bottom) {
                    if selected { Capsule().fill(gold).frame(width: 16, height: 3).padding(.bottom, 6) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private extension RollEntry {
    var filmTitle: String { FilmStock(rawValue: stockID)?.title ?? "其他胶卷" }
    var details: String {
        let source = imported ? "导入" : zoom
        let original = imported ? "原图未改动" : (keptOriginal ? "已另存原图" : "仅存成片")
        return [aspectID, source, original].filter { !$0.isEmpty }.joined(separator: "   ·   ")
    }
}

private struct EntryCaption: View {
    let entry: RollEntry?
    let gold: Color

    var body: some View {
        VStack(spacing: 6) {
            Text(entry?.filmTitle ?? "上次拍摄")
                .font(.headline).tracking(0.5).foregroundStyle(gold)
            if let entry {
                Text(entry.details).font(.subheadline)
                Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.footnote.monospacedDigit()).foregroundStyle(.white.opacity(0.65))
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal)
        .padding(.vertical, 15)
    }
}

struct LastReview: View {
    let image: UIImage
    let entry: RollEntry?
    let gold: Color
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ZoomPhoto(image: image).accessibilityLabel("最近一张成片")
            EntryCaption(entry: entry, gold: gold)
            Button("返回拍摄") { dismiss() }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .tint(gold)
                .padding(.bottom, 12)
        }
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
    }
}

private struct RollPager: View {
    let gold: Color
    let remove: (RollEntry) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    // Freeze the filtered order while open, including during the last deletion.
    @State private var pages: [RollEntry]
    @State private var index: Int
    @State private var confirm = false
    @State private var removing = false
    @State private var error: String?

    init(photos: [RollEntry], first: RollEntry, gold: Color,
         remove: @escaping (RollEntry) async throws -> Void) {
        self.gold = gold
        self.remove = remove
        _pages = State(initialValue: photos.isEmpty ? [first] : photos)
        _index = State(initialValue: photos.firstIndex(where: { $0.id == first.id }) ?? 0)
    }

    var body: some View {
        let current = pages[index]
        VStack(spacing: 0) {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("返回胶卷相册")
                Spacer()
                Text("\(index + 1) / \(pages.count)").font(.subheadline.monospacedDigit())
                Spacer()
                Button { confirm = true } label: {
                    Image(systemName: "trash").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("移除本机记录")
            }
            .padding(.horizontal, 10)
            TabView(selection: $index) {
                ForEach(pages.indices, id: \.self) { position in
                    Group {
                        if abs(index - position) <= 1 {
                            LocalPhoto(url: pages[position].previewURL, thumbnail: false)
                        } else {
                            Color.black
                        }
                    }
                    .tag(position)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            EntryCaption(entry: current, gold: gold)
        }
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .disabled(removing)
        .confirmationDialog("移除此照片的本机记录？", isPresented: $confirm,
                            titleVisibility: .visible, presenting: current) { entry in
            Button("移除本机记录", role: .destructive) {
                removing = true
                Task {
                    do {
                        try await remove(entry)
                        dismiss()
                    } catch {
                        self.error = error.localizedDescription
                        removing = false
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("只移除 Pure Film 中的预览和拍摄记录。系统相册中的照片会保留。")
        }
        .alert("移除失败", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }
}

/// Serial decoding bounds work during rapid scrolling. No full-resolution originals are opened.
private actor RollDecoder {
    static let shared = RollDecoder()
    func load(_ url: URL) -> UIImage? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool {
            let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, options) else { return nil }
            return UIImage(cgImage: image)
        }
    }
}

private struct LocalPhoto: View {
    let url: URL
    let thumbnail: Bool
    @State private var image: UIImage?
    @State private var missing = false

    var body: some View {
        ZStack {
            if let image {
                if thumbnail { Image(uiImage: image).resizable().scaledToFill() }
                else { ZoomPhoto(image: image).accessibilityLabel("本机成片预览") }
            } else if missing {
                if thumbnail { Image(systemName: "exclamationmark.triangle") }
                else { Text("无法读取本机预览，请查看系统相册。").font(.callout) }
            } else if !thumbnail {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: url) {
            missing = false
            let result = await RollDecoder.shared.load(url)
            guard !Task.isCancelled else { return }
            image = result
            missing = result == nil
        }
        .onDisappear { image = nil }
    }
}

private struct ZoomPhoto: UIViewRepresentable {
    let image: UIImage
    func makeUIView(context: Context) -> PhotoScroll { PhotoScroll(frame: .zero) }
    func updateUIView(_ view: PhotoScroll, context: Context) { view.display(image) }
}

private final class PhotoScroll: UIScrollView, UIScrollViewDelegate {
    private let photo = UIImageView()
    private var lastSize = CGSize.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        contentInsetAdjustmentBehavior = .never
        maximumZoomScale = 4
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        panGestureRecognizer.isEnabled = false
        addSubview(photo)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
    }

    required init?(coder: NSCoder) { nil }

    func display(_ image: UIImage) {
        guard photo.image !== image else { return }
        photo.image = image
        lastSize = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        guard size != lastSize, size.width > 0, size.height > 0, let image = photo.image else { return }
        lastSize = size
        setZoomScale(1, animated: false)
        let ratio = min(size.width / image.size.width, size.height / image.size.height)
        photo.frame = CGRect(origin: .zero, size: CGSize(width: image.size.width * ratio,
                                                       height: image.size.height * ratio))
        contentSize = photo.frame.size
        scrollViewDidZoom(self)
        contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        // When fitted, hand horizontal swipes to the enclosing page view.
        panGestureRecognizer.isEnabled = zoomScale > 1.001
        let x = max(0, (bounds.width - contentSize.width) / 2)
        let y = max(0, (bounds.height - contentSize.height) / 2)
        contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }

    @objc private func toggleZoom(_ gesture: UITapGestureRecognizer) {
        if zoomScale > 1.001 {
            setZoomScale(1, animated: true)
        } else {
            let point = gesture.location(in: photo)
            let size = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
            zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                            width: size.width, height: size.height), animated: true)
        }
    }
}
