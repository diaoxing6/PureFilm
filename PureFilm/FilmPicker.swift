import SwiftUI

/// The model owns the selected ID, including when returning from the full list.
struct FilmStrip: View {
    let stocks: [FilmStock]
    let selection: FilmStock
    let gold: Color
    let select: (FilmStock) -> Void
    let showAll: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var centeredID: Binding<String?> {
        Binding(
            get: { selection.id },
            set: { id in
                guard let id, id != selection.id, let stock = stocks.first(where: { $0.id == id })
                else { return }
                select(stock)
            }
        )
    }

    var body: some View {
        GeometryReader { space in
            let slot = min(150, max(120, space.size.width * 0.36))
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(stocks) { stock in
                        let selected = selection == stock
                        Button {
                            if selected { showAll() }
                            else {
                                withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
                                    select(stock)
                                }
                            }
                        } label: {
                            Text(stock.title)
                                .font(.system(size: selected ? 14 : 12, weight: .semibold))
                                .tracking(selected ? 0.55 : 0.2)
                                .lineLimit(1)
                                .minimumScaleFactor(0.72)
                                .padding(.horizontal, 5)
                                .frame(width: slot, height: 48)
                                .foregroundStyle(selected ? gold : .white.opacity(0.65))
                                .overlay(alignment: .bottom) {
                                    if selected {
                                        Capsule().fill(gold).frame(width: 17, height: 3)
                                            .padding(.bottom, 4)
                                    }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue(stock.subtitle)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityHint(selected ? "打开全部胶卷" : "切换胶卷")
                    }
                }
                .scrollTargetLayout()
            }
            .safeAreaPadding(.horizontal, max(0, (space.size.width - slot) / 2))
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: centeredID, anchor: .center)
            .scrollIndicators(.hidden)
            .mask {
                LinearGradient(
                    stops: [.init(color: .clear, location: 0), .init(color: .white, location: 0.09),
                            .init(color: .white, location: 0.91), .init(color: .clear, location: 1)],
                    startPoint: .leading, endPoint: .trailing
                )
            }
        }
        .sensoryFeedback(.selection, trigger: selection)
    }
}

struct FilmPicker: View {
    @ObservedObject var model: CameraModel
    let gold: Color
    @State private var favoritesOnly = false
    private var stocks: [FilmStock] {
        favoritesOnly ? model.availableStocks.filter { model.favorites.contains($0.id) } : model.availableStocks
    }
    private var selection: FilmStock { model.stock }

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("全部胶卷").font(.title2.bold())
                Text(String(format: "%02d", stocks.count))
                    .font(.system(.footnote, design: .monospaced)).foregroundStyle(gold)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.body.weight(.medium))
                        .frame(width: 44, height: 44)
                        .background(.white.opacity(0.08), in: Circle().inset(by: 4))
                        .contentShape(Circle())
                }
                .accessibilityLabel("关闭")
            }
            .padding(.leading, 24).padding(.trailing, 16)
            .padding(.top, 24).padding(.bottom, 12)
            Picker("胶卷列表", selection: $favoritesOnly) {
                Text("全部").tag(false)
                Text("收藏 \(model.favorites.count)").tag(true)
            }
            .pickerStyle(.segmented).padding(.horizontal, 24).padding(.bottom, 10)
            Text("点星标收藏，取景时优先显示。")
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24).padding(.bottom, 12)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if let warning = model.profileWarning {
                            Label(warning, systemImage: "exclamationmark.triangle")
                                .font(.footnote).foregroundStyle(gold)
                                .padding(.vertical, 16)
                        }
                        if stocks.isEmpty && favoritesOnly {
                            ContentUnavailableView("还没有收藏", systemImage: "star",
                                                   description: Text("在全部胶卷中轻点星标即可收藏。"))
                        }
                        ForEach(Array(stocks.enumerated()), id: \.element.id) { index, stock in
                            HStack(spacing: 4) {
                                row(stock, number: index + 1)
                                let favorite = model.favorites.contains(stock.id)
                                Button { model.toggleFavorite(stock) } label: {
                                    Image(systemName: favorite ? "star.fill" : "star")
                                        .foregroundStyle(favorite ? gold : .white.opacity(0.55))
                                        .frame(width: 44, height: 48).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel((favorite ? "取消收藏 " : "收藏 ") + stock.title)
                                .sensoryFeedback(.selection, trigger: favorite)
                            }.id(stock.id)
                            Divider().padding(.leading, 43)
                        }
                        credits
                    }
                    .padding(.horizontal, 24)
                }
                .onAppear {
                    if let index = stocks.firstIndex(of: selection), index >= 5 {
                        proxy.scrollTo(selection.id, anchor: .center)
                    }
                }
            }
        }
        .foregroundStyle(.white)
        .tint(gold)
    }

    private func row(_ stock: FilmStock, number: Int) -> some View {
        let selected = selection == stock
        return Button {
            if !selected { model.select(stock) }
            dismiss()
        } label: {
            HStack(spacing: 13) {
                Text(String(format: "%02d", number))
                    .font(.system(.footnote, design: .monospaced).weight(.medium))
                    .foregroundStyle(selected ? gold : .secondary)
                    .frame(width: 30, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    Text(stock.title).font(.headline).tracking(0.4)
                        .foregroundStyle(selected ? gold : .white)
                    Text(stock.subtitle).font(.subheadline).foregroundStyle(.white.opacity(0.68))
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 2)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold)).foregroundStyle(gold)
                }
            }
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var credits: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("色表来源与许可").font(.footnote.weight(.semibold))
            Text("[abpy/FujifilmCameraProfiles · Aaron Buchler](https://github.com/abpy/FujifilmCameraProfiles)")
            Text("本应用的胶卷色表来自上述项目，经 iPhone SDR 适配，仅供个人非商业使用。适配后的色表沿用 [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/) 许可。")
            Text("本应用与富士胶片无官方关联。")
        }
        .font(.footnote)
        .lineSpacing(3)
        .foregroundStyle(.white.opacity(0.72))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 24).padding(.bottom, 30)
    }
}
