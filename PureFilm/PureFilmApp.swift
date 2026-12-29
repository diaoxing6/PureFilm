import SwiftUI

@main
struct PureFilmApp: App {
    var body: some Scene {
        WindowGroup {
            CameraScreen()
                .preferredColorScheme(.dark)
                .statusBarHidden(true)
        }
    }
}

private struct CameraScreen: View {
    private enum Cover: Int, Identifiable {
        case roll, review, importing
        var id: Int { rawValue }
    }
    private enum Panel: Int, Identifiable {
        case films, settings
        var id: Int { rawValue }
    }
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @StateObject private var model = CameraModel()
    @State private var cover: Cover?
    @State private var panel: Panel?
    @State private var comparing = false
    private let gold = Color(red: 1, green: 0.76, blue: 0.34)
    private let graphite = Color(red: 0.065, green: 0.069, blue: 0.067)
    private var live: Bool { cover == nil && panel != .films }

    var body: some View {
        GeometryReader { space in
            let controlsHeight = min(190, max(140, space.size.height - 54 - space.size.width * 4 / 3))
            let area = CGSize(width: space.size.width, height: max(1, space.size.height - 54 - controlsHeight))
            let size = model.aspect.viewfinderSize(fitting: area)
            VStack(spacing: 0) {
                header.frame(height: 54)
                viewfinder
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .frame(width: area.width, height: area.height)
                controls.frame(height: controlsHeight)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(graphite.ignoresSafeArea())
        .foregroundStyle(.white)
        .onAppear { if phase == .active && live && !model.ready { model.activate() } }
        .onDisappear { model.pause() }
        .onChange(of: phase) { _, phase in
            if phase == .active && live && !model.ready { model.activate() }
            if phase == .background { model.pause() }
        }
        .onChange(of: live) { _, active in
            if !active { model.pause() }
            else if phase == .active && !model.ready { model.activate() }
        }
        .sheet(item: $panel) { item in
            switch item {
            case .films:
                FilmPicker(model: model, gold: gold)
                    .preferredColorScheme(.dark)
                    .presentationBackground(graphite)
                    .presentationDragIndicator(.visible)
            case .settings:
                CaptureSettings(model: model, gold: gold)
            }
        }
        .fullScreenCover(item: $cover) { item in
            switch item {
            case .roll: RollGallery(model: model, gold: gold)
            case .importing: ImportStudio(model: model, gold: gold)
            case .review:
                if let image = model.savedReview {
                    LastReview(image: image, entry: model.savedEntry, gold: gold)
                } else {
                    RollGallery(model: model, gold: gold)
                }
            }
        }
        .alert("未保存照片", isPresented: Binding(
            get: { cover == nil && panel == nil && model.saveFailure != nil },
            set: { if !$0 && cover == nil { model.saveFailure = nil } }
        )) {
            if model.hasPending && model.needsPhotoSettings {
                Button("打开设置") { settings() }
            } else if model.hasPending {
                Button("重试保存") { model.retry() }
            }
            Button("关闭", role: .cancel) {}
        } message: { Text(model.saveFailure ?? "") }
    }

    private var header: some View {
        HStack(spacing: 3) {
            Circle().fill(gold).frame(width: 7, height: 7).padding(.trailing, 5)
            Text("PURE FILM").font(.system(size: 15, weight: .heavy)).tracking(1.8)
                .lineLimit(1).minimumScaleFactor(0.67)
            Spacer(minLength: 1)
            flashMenu
            aspectMenu
            Button { panel = .settings } label: {
                Image(systemName: "slider.horizontal.3")
                    .foregroundStyle(model.effects != FilmEffects() || model.grid || model.level || model.keepOriginal ? gold : .white)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .disabled(!model.canEdit)
            .accessibilityLabel("胶片效果与拍摄辅助")
            Button { cover = .roll } label: {
                HStack(spacing: 5) {
                    Image(systemName: "film")
                    Text(String(format: "%02d", model.roll.count))
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .contentTransition(.numericText())
                }
                .frame(minWidth: 49, minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("胶卷相册，共 \(model.roll.count) 张")
            .disabled(model.working)
        }
        .buttonStyle(.plain)
        .font(.system(size: 17, weight: .medium))
        .padding(.horizontal, 13)
        .disabled(comparing)
    }

    private var flashMenu: some View {
        Menu {
            Picker("闪光灯", selection: Binding(get: { model.flash }, set: model.setFlash)) {
                ForEach(model.flashModes) { mode in
                    Label(mode.title, systemImage: mode.symbol).tag(mode)
                }
            }.pickerStyle(.inline)
        } label: {
            Image(systemName: model.flash.symbol)
                .foregroundStyle(model.flash == .off ? .white : gold)
                .frame(width: 42, height: 44).contentShape(Rectangle())
        }
        .disabled(!model.canChangeZoom || model.flashModes.count < 2)
        .opacity(model.flashModes.count < 2 ? 0.38 : 1)
        .accessibilityLabel("闪光灯")
        .accessibilityValue(model.flashModes.count < 2 ? "暂不可用" : model.flash.title)
    }

    private var aspectMenu: some View {
        Menu {
            Picker("画面比例", selection: Binding(get: { model.aspect }, set: model.setAspect)) {
                ForEach(PhotoAspect.allCases) { format in
                    Text("\(format.rawValue)　\(format.name)").tag(format)
                }
            }.pickerStyle(.inline)
        } label: {
            HStack(spacing: 5) {
                Text(model.aspect.rawValue).font(.system(size: 14, weight: .semibold, design: .rounded))
                    .monospacedDigit().frame(minWidth: 33)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
            }
            .foregroundStyle(gold)
            .padding(.horizontal, 9).frame(height: 31)
            .background(gold.opacity(0.11), in: Capsule()).frame(height: 44).contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .disabled(!model.canEdit)
        .sensoryFeedback(.selection, trigger: model.aspect)
        .accessibilityLabel("画面比例")
        .accessibilityValue("\(model.aspect.rawValue) \(model.aspect.name)")
    }

    private var viewfinder: some View {
        ZStack {
            Color.black
            if model.ready && model.cameraError == nil {
                CameraFinder(model: model, gold: gold, comparing: $comparing)
            } else if let message = model.cameraError {
                VStack(spacing: 16) {
                    Image(systemName: "camera").font(.system(size: 32, weight: .light)).foregroundStyle(gold)
                    Text(message).font(.callout).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    Button(model.cameraDenied ? "打开设置" : "重新连接") {
                        if model.cameraDenied { settings() } else { model.activate() }
                    }
                    .buttonStyle(.bordered).tint(gold)
                }.padding(.horizontal, 32)
            } else {
                ProgressView().tint(gold).accessibilityLabel("正在启动相机")
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 8) {
            if model.working {
                HStack(spacing: 9) {
                    ProgressView().controlSize(.small).tint(gold)
                    Text("正在冲洗").font(.subheadline)
                }.foregroundStyle(gold).frame(height: 48)
            } else if model.hasPending {
                Label("有一张照片尚未保存", systemImage: "exclamationmark.circle")
                    .font(.subheadline).foregroundStyle(gold).frame(height: 48)
            } else {
                FilmStrip(stocks: model.sortedStocks, selection: model.stock, gold: gold,
                          select: model.select, showAll: { panel = .films })
                    .frame(height: 48)
            }
            HStack(spacing: 0) {
                Button { cover = model.savedReview == nil ? .roll : .review } label: {
                    ZStack {
                        if let review = model.savedReview {
                            Image(uiImage: review).resizable().scaledToFill()
                        } else {
                            Image(systemName: "photo").font(.system(size: 20, weight: .light))
                        }
                    }
                    .frame(width: 48, height: 48).background(.white.opacity(0.05))
                    .clipShape(RoundedRectangle(cornerRadius: 11))
                    .overlay(RoundedRectangle(cornerRadius: 11).stroke(.white.opacity(0.23)))
                }
                .disabled(model.working)
                .accessibilityLabel(model.savedReview == nil ? "胶卷相册" : "回看上一张成片")
                .frame(maxWidth: .infinity)
                if model.hasPending && !model.working {
                    Button("重试保存") { model.retry() }
                        .font(.callout.bold()).tint(gold).buttonStyle(.borderedProminent)
                        .foregroundStyle(.black).buttonBorderShape(.capsule).controlSize(.large)
                    Spacer().frame(maxWidth: .infinity)
                } else {
                    tool("导入", icon: "photo.badge.plus") { cover = .importing }.disabled(!model.canImport)
                    Button(action: model.shoot) {
                        Circle().fill(.white).padding(6)
                            .overlay(Circle().strokeBorder(.white, lineWidth: 3))
                            .frame(width: 78, height: 78)
                    }
                    .buttonStyle(ShutterStyle())
                    .opacity(model.canShoot ? 1 : 0.38)
                    .disabled(!model.canShoot)
                    .accessibilityLabel("用\(model.stock.title)拍照")
                    .padding(.horizontal, 6)
                    tool(model.front ? "后置" : "前置", icon: "arrow.triangle.2.circlepath.camera") {
                        model.switchCamera()
                    }.disabled(!model.canChangeZoom)
                    tool("全部胶卷", icon: "rectangle.stack") { panel = .films }.disabled(!model.canEdit)
                }
            }
            .frame(height: 84)
            .padding(.horizontal, 10)
        }.disabled(comparing)
    }

    private func tool(_ label: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 21, weight: .medium)).frame(height: 25)
                Text(label).font(.system(size: 11, weight: .medium)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 54).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func settings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }
}

private struct ShutterStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.91 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
