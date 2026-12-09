import UIKit
import SwiftUI

/// 直尺沿竖屏右侧长边显示。
struct RulerView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = RulerModel()
    @State private var unit: RulerUnit = .cm
    @State private var previewPxPerMm: Double?

    private var pxPerMm: Double {
        previewPxPerMm ?? model.calibration.pxPerMm
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        // 全屏后导航栏已藏，返回按钮放设置区顶部。
                        Button(action: { dismiss() }) {
                            Label("返回", systemImage: "chevron.left")
                                .font(.system(size: 16, weight: .semibold))
                        }
                        .padding(.top, 8)

                        Text("把实物贴到屏幕右沿，对着刻度读数。")
                            .font(.system(size: 14))
                            .padding(.horizontal, 12)

                        Picker("单位", selection: $unit) {
                            ForEach(RulerUnit.allCases) { unit in
                                Text(unit.title).tag(unit)
                            }
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal, 12)

                        // 当前参数
                        VStack(alignment: .leading, spacing: 4) {
                            Text("型号标识：\(model.calibration.modelIdentifier ?? "未知")")
                            Text("机型：\(model.calibration.modelName ?? "未知（不在 PPI 表里）")")
                            if let ppi = model.calibration.ppi {
                                Text("PPI：\(Int(ppi))")
                            } else {
                                Text("PPI：未知")
                            }
                            if let scale = model.calibration.devicePixelRatio {
                                Text(String(format: "scale：%.2f", scale))
                            } else {
                                Text("scale：未知")
                            }
                            Text(String(format: "每毫米逻辑点数：%.2f", pxPerMm))
                            Text("来源：\(model.calibration.source.label)")
                        }
                        .font(.system(size: 14))
                        .padding(.horizontal, 12)

                        // 银行卡校准
                        VStack(alignment: .leading, spacing: 8) {
                            Text("校准：银行卡长边 85.6mm")
                                .fontWeight(.bold)
                            Text("拖滑块，让尺上蓝线的长度等于银行卡的长边，再点保存。")
                            Slider(
                                value: Binding(
                                    get: { pxPerMm },
                                    set: { previewPxPerMm = $0 }
                                ),
                                in: 4.0...8.0,
                                step: 0.01
                            )
                            HStack(spacing: 12) {
                                Button("保存校准") {
                                    model.saveManual(pxPerMm)
                                    previewPxPerMm = nil
                                }
                                .buttonStyle(.borderedProminent)
                                .frame(maxWidth: .infinity)
                                Button("恢复自动识别") {
                                    model.clearManual()
                                    previewPxPerMm = nil
                                }
                                .buttonStyle(.bordered)
                                .frame(maxWidth: .infinity)
                            }
                        }
                        .font(.system(size: 14))
                        .padding(.horizontal, 12)
                    }
                    .padding(.vertical, 12)
                }

                // 零刻度顶边距（构建 30）：用顶部安全区高度 + 8pt 余量，
                // 零刻度落在圆角/刘海/灵动岛下面，各机型自适应；
                // 底部同样留出安全区高度 + 8pt，免得末尾刻度被底部
                // 圆角和 Home 指示条挡住。
                RulerCanvas(pxPerMm: pxPerMm, unit: unit, height: geometry.size.height, topInset: geometry.safeAreaInsets.top + 8, bottomInset: geometry.safeAreaInsets.bottom + 8)
                    .frame(width: 110)
                    .background(Color.white)
                    .border(Color.black, width: 1)
            }

            // 两条测量线（构建 40）：横贯全屏，拖动对齐实物两端，
            // 两线之间阴影带 + 距离读数。独立子视图自带拖动状态，
            // 拖线时不重绘刻度 Canvas，免得顿挫（构建 42）。
            MeasurementLinesOverlay(
                pxPerMm: pxPerMm,
                size: geometry.size,
                topInset: geometry.safeAreaInsets.top + 8,
                bottomInset: geometry.safeAreaInsets.bottom + 8
            )
            }
        }
        // 全屏尺（构建 29）：藏导航栏 + 藏状态栏 + 忽略全部安全区，
        // 刻度从屏幕最顶用到最底；返回按钮在设置区顶部。
        .toolbar(.hidden, for: .navigationBar)
        .statusBar(hidden: true)
        .ignoresSafeArea()
        .environment(\.layoutDirection, .leftToRight)
    }

}

/// 两条可拖测量线 + 中间阴影带 + 距离读数（构建 40）。
/// 独立子视图自带拖动状态（构建 42）：拖线只重绘本层，
/// 不连带重绘刻度 Canvas，拖动不顿挫。毫米为最小单位，
/// 线位置连续滑动、没有毫米格的中间地带问题。
private struct MeasurementLinesOverlay: View {
    let pxPerMm: Double
    let size: CGSize
    let topInset: CGFloat
    let bottomInset: CGFloat

    @State private var lineY1: CGFloat?
    @State private var lineY2: CGFloat?
    @State private var dragStartY1: CGFloat?
    @State private var dragStartY2: CGFloat?
    // 上次震动时的毫米刻度（构建 43）：线每经过一格毫米刻度
    // 小震一下，手上有刻度感；毫米是最小单位。
    @State private var lastHapticMm1: Int?
    @State private var lastHapticMm2: Int?

    var body: some View {
        let width = size.width
        let height = size.height
        let minY = topInset
        let maxY = height - bottomInset
        let y1 = min(max(lineY1 ?? height * 0.35, minY), maxY)
        let y2 = min(max(lineY2 ?? height * 0.60, minY), maxY)
        let distanceMm = rulerLineDistanceMm(y1: y1, y2: y2, pxPerMm: pxPerMm)

        ZStack {
            // 两线之间的阴影带。
            Rectangle()
                .fill(Color.black.opacity(0.08))
                .frame(width: width, height: abs(y2 - y1))
                .position(x: width / 2, y: (y1 + y2) / 2)
                .allowsHitTesting(false)

            // 距离读数：毫米整数为主（最小单位），厘米/英寸同显，固定在顶部。
            VStack(spacing: 2) {
                Text(String(format: "%.0f 毫米", distanceMm))
                    .font(.system(size: 22, weight: .bold))
                Text(String(format: "%.1f 厘米 · %.2f 英寸", distanceMm / 10, distanceMm / 25.4))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.white.opacity(0.92), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.black.opacity(0.15), lineWidth: 1))
            .position(x: max(90, (width - 110) / 2), y: minY + 42)
            .allowsHitTesting(false)

            measurementLine(y: y1, width: width) { translation in
                if dragStartY1 == nil { dragStartY1 = y1 }
                lineY1 = min(max((dragStartY1 ?? y1) + translation, minY), maxY)
            } onEnded: {
                dragStartY1 = nil
            }
            measurementLine(y: y2, width: width) { translation in
                if dragStartY2 == nil { dragStartY2 = y2 }
                lineY2 = min(max((dragStartY2 ?? y2) + translation, minY), maxY)
            } onEnded: {
                dragStartY2 = nil
            }
        }
    }

    /// 一条测量线：横线 + 中间圆点把手，整条 44pt 高区域可拖。
    private func measurementLine(
        y: CGFloat, width: CGFloat,
        onDrag: @escaping (CGFloat) -> Void,
        onEnded: @escaping () -> Void
    ) -> some View {
        ZStack {
            Rectangle()
                .fill(Color.black)
                .frame(width: width, height: 2)
            Circle()
                .fill(Color.black)
                .frame(width: 16, height: 16)
        }
        .frame(width: width, height: 44)
        .contentShape(Rectangle())
        .position(x: width / 2, y: y)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { onDrag($0.translation.height) }
                .onEnded { _ in onEnded() }
        )
    }
}

/// 刻度朝向右边缘，厘米和英寸的整刻度都延伸到边缘。
private struct RulerCanvas: View {
    let pxPerMm: Double
    let unit: RulerUnit
    let height: CGFloat
    /// 零刻度顶边距（顶部安全区 + 8pt 余量，构建 30）。
    let topInset: CGFloat
    /// 底边距（底部安全区 + 8pt 余量，构建 30）。
    let bottomInset: CGFloat

    var body: some View {
        Canvas { context, size in
            let baselineX = size.width - 34
            // 尺身中线也只画在安全区内，顶底不伸进圆角里。
            let zeroY = topInset
            let span = max(0, size.height - topInset - bottomInset)
            var basePath = Path()
            basePath.move(to: CGPoint(x: baselineX, y: zeroY))
            basePath.addLine(to: CGPoint(x: baselineX, y: zeroY + span))
            context.stroke(basePath, with: .color(.black), lineWidth: 2)

            let calibrationLineX: CGFloat = 16
            let calibrationLength = CGFloat(pxPerMm * kBankCardMm)
            var calibrationLine = Path()
            calibrationLine.move(to: CGPoint(x: calibrationLineX, y: zeroY))
            calibrationLine.addLine(to: CGPoint(x: calibrationLineX, y: zeroY + calibrationLength))
            context.stroke(calibrationLine, with: .color(.blue), lineWidth: 3)

            if unit == .cm {
                let totalMm = Int(span / pxPerMm)
                for mm in 0...totalMm {
                    let y = zeroY + CGFloat(mm) * pxPerMm
                    let isCm = mm % 10 == 0
                    let is5 = mm % 5 == 0
                    let len: CGFloat = isCm ? 34 : (is5 ? 24 : 14)
                    var tick = Path()
                    tick.move(to: CGPoint(x: baselineX, y: y))
                    tick.addLine(to: CGPoint(x: baselineX + len, y: y))
                    context.stroke(tick, with: .color(.black), lineWidth: 1)
                    if isCm {
                        context.draw(
                            Text("\(mm / 10)")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(.black),
                            at: CGPoint(x: baselineX - 8, y: y),
                            anchor: .trailing
                        )
                    }
                }
            } else {
                let pxPerInch = pxPerMm * 25.4
                let pxPerSixteenth = pxPerInch / 16
                let total = Int(span / pxPerSixteenth)
                for s in 0...total {
                    let y = zeroY + CGFloat(s) * pxPerSixteenth
                    let isInch = s % 16 == 0
                    let isHalf = s % 8 == 0
                    let isQuarter = s % 4 == 0
                    let len: CGFloat = isInch ? 34 : (isHalf ? 26 : (isQuarter ? 20 : 14))
                    var tick = Path()
                    tick.move(to: CGPoint(x: baselineX, y: y))
                    tick.addLine(to: CGPoint(x: baselineX + len, y: y))
                    context.stroke(tick, with: .color(.black), lineWidth: 1)
                    if isInch {
                        context.draw(
                            Text("\(s / 16)")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(.black),
                            at: CGPoint(x: baselineX - 8, y: y),
                            anchor: .trailing
                        )
                    }
                }
            }
        }
        .frame(height: height)
    }
}
