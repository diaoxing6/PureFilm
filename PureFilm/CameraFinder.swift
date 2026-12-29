import SwiftUI
import CoreMotion

struct CameraFinder: View {
    @ObservedObject var model: CameraModel
    let gold: Color
    @Binding var comparing: Bool
    @State private var focusPoint: CGPoint?
    @State private var exposureStart: Float?
    @State private var dragging = false
    @State private var pressTask: Task<Void, Never>?
    @State private var hideTask: Task<Void, Never>?
    @GestureState private var touching = false

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                FilmPreview(frames: model.frames, stock: model.stock, aspect: model.aspect,
                            effects: model.effects, comparing: comparing, onFailure: model.previewFailed)
                    .accessibilityLabel("取景器，\(model.zoomStop.title)，\(model.aspect.rawValue)")
                    .accessibilityHint("轻点对焦，上下滑动调节曝光，长按对比原色")
                    .accessibilityAction(named: "中央对焦") {
                        focus(CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2), in: proxy.size)
                    }
                    .accessibilityAdjustableAction { direction in
                        model.setExposure(model.exposure + (direction == .increment ? 0.3 : -0.3))
                    }
                    .contentShape(Rectangle())
                    .gesture(input(in: proxy.size))
                if model.grid && !comparing { grid.allowsHitTesting(false) }
                if model.level && !comparing { CameraLevel().allowsHitTesting(false) }
                if let p = focusPoint, !comparing {
                    ZStack {
                        RoundedRectangle(cornerRadius: 3).stroke(gold, lineWidth: 1.5)
                            .frame(width: 64, height: 64)
                        Image(systemName: "sun.max.fill").font(.subheadline).foregroundStyle(gold)
                            .offset(x: p.x > proxy.size.width - 80 ? -47 : 47)
                    }
                    .shadow(color: .black.opacity(0.65), radius: 2)
                    .position(x: min(max(34, p.x), proxy.size.width - 34),
                              y: min(max(34, p.y), proxy.size.height - 34))
                    .transition(.opacity.combined(with: .scale(scale: 1.3)))
                    .allowsHitTesting(false)
                }
                VStack(spacing: 8) {
                    status
                    Spacer()
                    if !comparing && !model.availableZoomStops.isEmpty { zoomControls }
                }
                .padding(.vertical, 14)
                .padding(.bottom, model.effects.dateStamp ? 33 : 0)
                .padding(.horizontal, 6)
            }
        }
        .onChange(of: touching) { _, active in if !active { endTouch() } }
        .onChange(of: model.aspect) { _, _ in reset() }
        .onChange(of: model.zoomStop) { _, _ in reset() }
        .onChange(of: model.working) { _, busy in if busy { reset() } }
        .onDisappear { reset() }
    }

    @ViewBuilder private var status: some View {
        if comparing {
            Text("原色").font(.subheadline.bold()).padding(.horizontal, 15).padding(.vertical, 8)
                .background(.black.opacity(0.68), in: Capsule()).allowsHitTesting(false)
        } else if let message = model.banner {
            Text(message).font(.subheadline.weight(.medium))
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(.black.opacity(0.7), in: Capsule()).allowsHitTesting(false)
        } else if let warning = model.profileWarning {
            Text(warning).font(.footnote).foregroundStyle(gold).padding(9)
                .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 12))
                .allowsHitTesting(false)
        } else if dragging || model.exposure != 0 {
            Button { model.setExposure(0) } label: {
                HStack(spacing: 8) {
                    Text(String(format: "EV %+.1f", model.exposure)).monospacedDigit()
                    Image(systemName: "arrow.counterclockwise")
                }
                .foregroundStyle(gold).font(.subheadline.weight(.semibold))
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(.black.opacity(0.65), in: Capsule())
            }.accessibilityLabel("重置曝光补偿")
        }
    }

    private var grid: some View {
        Canvas { context, size in
            var path = Path()
            for part in [CGFloat(1) / 3, CGFloat(2) / 3] {
                path.move(to: CGPoint(x: part * size.width, y: 0))
                path.addLine(to: CGPoint(x: part * size.width, y: size.height))
                path.move(to: CGPoint(x: 0, y: part * size.height))
                path.addLine(to: CGPoint(x: size.width, y: part * size.height))
            }
            context.stroke(path, with: .color(.black.opacity(0.18)), lineWidth: 1.3)
            context.stroke(path, with: .color(.white.opacity(0.63)), lineWidth: 0.65)
        }.accessibilityHidden(true)
    }

    private func input(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .updating($touching) { _, active, _ in active = true }
            .onChanged { value in
                guard model.canChangeZoom else { return }
                if exposureStart == nil {
                    exposureStart = model.exposure
                    pressTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(360))
                        guard !Task.isCancelled, model.canChangeZoom, !dragging else { return }
                        comparing = true
                    }
                }
                guard !comparing else { return }
                let dy = value.translation.height
                if abs(dy) > 8 || dragging {
                    pressTask?.cancel()
                    dragging = true
                    model.setExposure((exposureStart ?? 0) - Float(dy / 88))
                } else if abs(value.translation.width) > 10 { pressTask?.cancel() }
            }
            .onEnded { value in
                if !dragging && !comparing && abs(value.translation.width) < 10 &&
                    abs(value.translation.height) < 10 && model.canChangeZoom {
                    focus(value.location, in: size)
                }
                endTouch()
            }
    }

    private func focus(_ point: CGPoint, in size: CGSize) {
        model.focus(at: point, size: size)
        hideTask?.cancel()
        withAnimation(.easeOut(duration: 0.14)) { focusPoint = point }
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1600))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { focusPoint = nil }
        }
    }

    private func endTouch() {
        pressTask?.cancel()
        exposureStart = nil
        dragging = false
        comparing = false
    }

    private func reset() {
        endTouch()
        hideTask?.cancel()
        focusPoint = nil
    }

    private var zoomControls: some View {
        let classic = model.zoomStop.isClassic
        let visible = model.availableZoomStops.filter { $0.isClassic == classic }
        let alternate = model.availableZoomStops.filter { $0.isClassic != classic }
        return HStack(spacing: 0) {
            ForEach(visible) { stop in
                let selected = model.zoomStop == stop
                Button { model.setZoom(stop) } label: {
                    Text(stop.title)
                        .font(.system(size: classic ? 12 : 15, weight: selected ? .bold : .semibold, design: .rounded))
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundStyle(selected ? gold : .white)
                        .frame(maxWidth: classic ? 54 : 45, minHeight: 44, maxHeight: 44)
                        .background(.white.opacity(selected ? 0.17 : 0), in: Circle().inset(by: 3))
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(stop.title.replacingOccurrences(of: "×", with: " 倍"))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            if !alternate.isEmpty {
                Divider().frame(height: 17).overlay(.white.opacity(0.28))
                Button {
                    if let next = alternate.first(where: { $0 == (classic ? .main : .mm35) }) ?? alternate.first {
                        model.setZoom(next)
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(classic ? "×" : "mm").font(.system(size: 14, weight: .bold, design: .rounded))
                        Image(systemName: "arrow.left.arrow.right").font(.system(size: 10, weight: .bold))
                    }
                    .foregroundStyle(gold).frame(width: 52, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(classic ? "切换为倍率" : "切换为经典毫米焦距")
            }
        }
        .padding(.horizontal, 2)
        .buttonStyle(.plain)
        .background(.black.opacity(0.68), in: Capsule())
        .disabled(!model.canChangeZoom)
        .sensoryFeedback(.selection, trigger: model.zoomStop)
    }
}

@MainActor
private final class LevelMeter: ObservableObject {
    private let manager = CMMotionManager()
    @Published var degrees: Double?
    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 1 / 20
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, let g = motion?.gravity else { return }
            guard hypot(g.x, g.y) > 0.24 else { self.degrees = nil; return }
            let angle = atan2(g.x, -g.y) * 180 / .pi
            self.degrees = -(angle - (angle / 90).rounded() * 90)
        }
    }
    func stop() { manager.stopDeviceMotionUpdates(); degrees = nil }
    deinit { manager.stopDeviceMotionUpdates() }
}

private struct CameraLevel: View {
    @StateObject private var level = LevelMeter()
    var body: some View {
        ZStack {
            if let angle = level.degrees {
                let straight = abs(angle) < 1.2
                HStack(spacing: 70) {
                    Capsule().frame(width: 22, height: 2)
                    Capsule().frame(width: 22, height: 2)
                }.foregroundStyle(.white.opacity(0.8))
                Capsule().fill(straight ? Color.yellow : Color.white)
                    .frame(width: 68, height: 2.5)
                    .rotationEffect(.degrees(straight ? 0 : angle))
            }
        }
        .shadow(color: .black.opacity(0.6), radius: 2)
        .onAppear { level.start() }.onDisappear { level.stop() }
        .accessibilityHidden(true)
    }
}
