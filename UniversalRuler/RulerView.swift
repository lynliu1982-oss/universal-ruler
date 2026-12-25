import UIKit
import SwiftUI

/// 直尺沿竖屏右侧长边显示。
struct RulerView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = RulerModel()
    @AppStorage("screenRulerUsesInches") private var inches = false
    var body: some View {
        GeometryReader { geometry in
            let scale = model.calibration.pxPerMm
            let top = geometry.safeAreaInsets.top
            let bottom = geometry.safeAreaInsets.bottom + 12
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [Color(red: 0.87, green: 0.94, blue: 0.87), .white,
                                        Color(red: 1, green: 0.96, blue: 0.85)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                RulerCanvas(pxPerMm: scale, unit: inches ? .inch : .cm, height: geometry.size.height,
                            topInset: top, bottomInset: bottom)
                    .frame(width: 90)
                    .background(LinearGradient(colors: [Color(red: 1.0, green: 0.87, blue: 0.25), Color(red: 0.98, green: 0.78, blue: 0.12)], startPoint: .top, endPoint: .bottom))
                    .frame(maxWidth: .infinity, alignment: .trailing)
                MeasurementLinesOverlay(inches: inches, pxPerMm: scale, size: geometry.size,
                                        topInset: top, bottomInset: bottom)
                HStack(spacing: 8) {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left").font(.headline)
                            .frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
                    }.accessibilityLabel("Back")
                    Picker("Units", selection: $inches) {
                        Text("cm").tag(false)
                        Text("in").tag(true)
                    }.pickerStyle(.segmented).frame(maxWidth: 148)
                }
                .padding(.leading, 12).padding(.top, top)
                .frame(width: max(1, geometry.size.width - 96), alignment: .leading)
            }
        }
        .ignoresSafeArea(edges: .bottom)
        .toolbar(.hidden, for: .navigationBar)
        .environment(\.layoutDirection, .leftToRight)
        .environment(\.colorScheme, .light)
    }
}

/// 两条可拖测量线 + 中间阴影带 + 距离读数（构建 40）。
/// 独立子视图自带拖动状态（构建 42）：拖线只重绘本层，
/// 不连带重绘刻度 Canvas，拖动不顿挫。毫米为最小单位，
/// 线位置连续滑动、没有毫米格的中间地带问题。
private struct MeasurementLinesOverlay: View {
    let inches: Bool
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
                .fill(Color.mint.opacity(0.16))
                .frame(width: width, height: abs(y2 - y1))
                .position(x: width / 2, y: (y1 + y2) / 2)
                .allowsHitTesting(false)

            // 距离读数：毫米整数为主（最小单位），厘米/英寸同显，固定在顶部。
            Text(inches ? String(format: "%.2f in", distanceMm / 25.4)
                        : String(format: "%.1f cm", distanceMm / 10))
                .font(.system(size: 28, weight: .semibold, design: .rounded))
                .monospacedDigit().foregroundStyle(.black)
                .lineLimit(1).minimumScaleFactor(0.65)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.white.opacity(0.92), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.black.opacity(0.15), lineWidth: 1))
                .frame(maxWidth: max(1, width - 108))
                .position(x: (width - 90) / 2, y: max(minY + 84, min(maxY - 24, (y1 + y2) / 2)))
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
                .fill(Color.teal)
                .frame(width: width, height: 2)
            Circle()
                .fill(Color.teal)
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
            context.stroke(basePath, with: .color(Color(red: 0.05, green: 0.35, blue: 0.18)), lineWidth: 2)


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
                    context.stroke(tick, with: .color(Color(red: 0.05, green: 0.35, blue: 0.18)), lineWidth: 2)
                    if isCm {
                        context.draw(
                            Text("\(mm / 10)")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(Color(red: 0.05, green: 0.35, blue: 0.18)),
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
                    context.stroke(tick, with: .color(Color(red: 0.05, green: 0.35, blue: 0.18)), lineWidth: 2)
                    if isInch {
                        context.draw(
                            Text("\(s / 16)")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(Color(red: 0.05, green: 0.35, blue: 0.18)),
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
