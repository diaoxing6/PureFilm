import SwiftUI

struct EffectsEditor: View {
    @Binding var effects: FilmEffects
    let gold: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            slider("胶卷强度", symbol: "circle.lefthalf.filled", value: $effects.intensity)
            slider("黑柔镜", symbol: "sun.haze", value: $effects.mist)
            HStack {
                Label("胶片颗粒", systemImage: "circle.dotted")
                Spacer()
                Button("恢复默认") { effects = FilmEffects() }
                    .font(.footnote).foregroundStyle(gold)
                    .accessibilityLabel("恢复默认胶片效果")
            }
            Picker("胶片颗粒", selection: $effects.grain) {
                ForEach(GrainLevel.allCases) { level in
                    Text(level.title).tag(level)
                }
            }.pickerStyle(.segmented)
            Toggle(isOn: $effects.dateStamp) {
                Label("日期水印", systemImage: "calendar")
            }
        }
        .font(.subheadline.weight(.medium))
        .tint(gold)
    }

    private func slider(_ label: String, symbol: String, value: Binding<Double>) -> some View {
        HStack(spacing: 12) {
            Label(label, systemImage: symbol)
                .frame(width: 102, alignment: .leading).lineLimit(1).minimumScaleFactor(0.8)
            Slider(value: value, in: 0...1, step: 0.01)
                .accessibilityLabel(label)
                .accessibilityValue("\(Int((value.wrappedValue * 100).rounded()))%")
            Text("\(Int((value.wrappedValue * 100).rounded()))%")
                .font(.footnote.monospacedDigit()).foregroundStyle(gold)
                .frame(width: 44, alignment: .trailing)
        }
    }
}

struct CaptureSettings: View {
    @ObservedObject var model: CameraModel
    let gold: Color
    @Environment(\.dismiss) private var dismiss
    @State private var tab = 0

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 16) {
                Picker("设置", selection: $tab) {
                    Text("胶片效果").tag(0)
                    Text("拍摄辅助").tag(1)
                }.pickerStyle(.segmented)
                Button("完成") { dismiss() }.font(.callout.bold()).frame(height: 44)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if tab == 0 {
                        EffectsEditor(effects: $model.effects, gold: gold)
                        Text("黑柔镜让高光周围的光线更柔和。水印会在成片右下角印上橙色年月日。长按取景器可对比原色。")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Toggle(isOn: $model.grid) { Label("九宫格", systemImage: "grid") }
                        Toggle(isOn: $model.level) { Label("水平仪", systemImage: "level") }
                        Divider()
                        Toggle(isOn: $model.keepOriginal) {
                            Label("同时保留原图", systemImage: "photo.on.rectangle")
                        }
                        Text("开启后，拍一次会保存两张照片。原图保留相机返回的画幅，不加胶卷、裁切和日期。导入时只另存成片。")
                            .font(.footnote).foregroundStyle(.secondary)
                        Divider()
                        Text("轻点对焦和测光。上下滑动调曝光，点 EV 归零。点焦段栏末端的双箭头，可切换倍率和经典等效焦距。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 28)
            }
        }
        .padding(.horizontal, 22).padding(.top, 16)
        .foregroundStyle(.white).tint(gold)
        .presentationDetents([.height(365), .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(white: 0.105))
        .preferredColorScheme(.dark)
    }
}
