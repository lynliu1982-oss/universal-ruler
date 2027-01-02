import UIKit
import SwiftUI

/// 读取当前窗口的真实安全区（灵动岛/刘海高度），外层忽略安全区时用它兜底。
private enum RulerWindowInsets {
    static var current: UIEdgeInsets {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }?.safeAreaInsets ?? .zero
    }
}

/// 直尺沿竖屏右侧长边显示。
struct RulerView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = RulerModel()
    @AppStorage(RulerUnitPreference.key) private var unitPreference = RulerUnitPreference.saved()
    private var inches: Bool { unitPreference.unit(for: .autoupdatingCurrent) == .inch }
    var body: some View {
        GeometryReader { geometry in
            let scale = model.calibration.pxPerMm
            // 真机安全区从窗口取（构建 135）：外层 ignoresSafeArea 后 geometry 的安全区是 0，
            // 之前顶到灵动岛上面就是把 0 当成了安全区高度。
            let windowInsets = RulerWindowInsets.current
            let safeTop = max(geometry.safeAreaInsets.top, windowInsets.top)
            let safeBottom = max(geometry.safeAreaInsets.bottom, windowInsets.bottom)
            let top = (safeTop > 0 ? safeTop : 47) + 16
            let bottom = safeBottom + 12
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [Color(red: 0.87, green: 0.94, blue: 0.87), .white,
                                        Color(red: 1, green: 0.96, blue: 0.85)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                RulerCanvas(pxPerMm: scale, unit: inches ? .inch : .cm, height: geometry.size.height,
                            topInset: top, bottomInset: bottom)
                    .frame(width: 90)
                    .shadow(color: .black.opacity(0.16), radius: 9, x: -2, y: 4)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                MeasurementLinesOverlay(inches: inches, pxPerMm: scale, size: geometry.size,
                                        topInset: top, bottomInset: bottom)
                HStack(spacing: 10) {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left").font(.headline)
                            .frame(width: 44, height: 44)
                            .modifier(RulerButtonGlass(shape: Circle()))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Back")

                    // Uses the same persisted preference as Settings, without
                    // changing calibration or the two physical measurement lines.
                    Button { unitPreference = inches ? .metric : .imperial } label: {
                        HStack(spacing: 6) {
                            Text(verbatim: "cm")
                                .font(.subheadline.weight(inches ? .regular : .bold))
                                .foregroundStyle(inches ? Color.secondary : Color.primary)
                            Image(systemName: "arrow.left.arrow.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(verbatim: "in")
                                .font(.subheadline.weight(inches ? .bold : .regular))
                                .foregroundStyle(inches ? Color.primary : Color.secondary)
                        }
                        .padding(.horizontal, 13)
                        .frame(minHeight: 44)
                        .modifier(RulerButtonGlass(shape: Capsule()))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Units"))
                    .accessibilityValue(Text(verbatim: inches ? "in" : "cm"))
                    .accessibilityIdentifier("screenRuler.units")
                }
                .padding(.leading, 12).padding(.top, top)
            }
        }
        .ignoresSafeArea()
        .toolbar(.hidden, for: .navigationBar)
        .environment(\.layoutDirection, .leftToRight)
        .environment(\.colorScheme, .light)
    }
}

// Match the home screen's native Liquid Glass, retaining a material fallback.
private struct RulerButtonGlass<S: InsettableShape>: ViewModifier {
    let shape: S

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(
                .regular.tint(Color(white: 0.72).opacity(0.24)).interactive(),
                in: shape
            )
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay {
                    shape.strokeBorder(.white.opacity(0.85), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .shadow(color: .black.opacity(0.09), radius: 8, x: 0, y: 3)
        }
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
                .accessibilityIdentifier("screenRuler.distance")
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
            // 把手：两条细横杠直接压在线上，不要胶囊边框（构建 123）
            VStack(spacing: 4) {
                Capsule()
                    .fill(Color.teal)
                    .frame(width: 22, height: 2.5)
                Capsule()
                    .fill(Color.teal)
                    .frame(width: 22, height: 2.5)
            }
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

/// 尺身：卡通黄色塑料直尺（对齐首页黄尺造型），深绿圆头刻度；零刻度线 = 顶部安全区下沿。
private struct RulerCanvas: View {
    let pxPerMm: Double
    let unit: RulerUnit
    let height: CGFloat
    /// 零刻度线位置：正好对齐顶部安全区下沿（构建 122）。
    let topInset: CGFloat
    /// 底边距（底部安全区 + 12pt 余量）。
    let bottomInset: CGFloat

    var body: some View {
        Canvas { context, size in
            let zeroY = topInset
            let span = max(0, size.height - topInset - bottomInset)
            let bodyWidth: CGFloat = 84
            let rightGap: CGFloat = 5
            let bodyX = size.width - rightGap - bodyWidth
            // 只向上延伸黄色尺身，保持零刻度和测量线原位。
            let bodyTop = max(0, topInset - 16)
            let bodyBottom = size.height - 6
            let bodyRect = CGRect(x: bodyX, y: bodyTop, width: bodyWidth, height: max(0, bodyBottom - bodyTop))

            // 底部厚度（卡通塑料底边）
            let bottomLayer = Path(roundedRect: bodyRect.offsetBy(dx: 2, dy: 4), cornerRadius: 22)
            context.fill(bottomLayer, with: .color(Color(red: 0.82, green: 0.57, blue: 0.03)))

            // 主体黄色渐变
            let body = Path(roundedRect: bodyRect, cornerRadius: 22)
            context.fill(body, with: .linearGradient(
                Gradient(colors: [
                    Color(red: 1.00, green: 0.90, blue: 0.36),
                    Color(red: 1.00, green: 0.82, blue: 0.16),
                    Color(red: 0.97, green: 0.74, blue: 0.08)
                ]),
                startPoint: CGPoint(x: bodyRect.minX, y: bodyRect.minY),
                endPoint: CGPoint(x: bodyRect.maxX, y: bodyRect.maxY)))

            // 左上高光条
            let glossRect = CGRect(x: bodyRect.minX + 7, y: bodyRect.minY + 14, width: 9, height: max(0, bodyRect.height - 34))
            context.fill(Path(roundedRect: glossRect, cornerRadius: 4.5), with: .linearGradient(
                Gradient(colors: [Color.white.opacity(0.6), Color.white.opacity(0.05)]),
                startPoint: CGPoint(x: glossRect.midX, y: glossRect.minY),
                endPoint: CGPoint(x: glossRect.midX, y: glossRect.maxY)))

            // 内面板描边（倒角）
            let faceRect = bodyRect.insetBy(dx: 5, dy: 5)
            context.stroke(Path(roundedRect: faceRect, cornerRadius: 17), with: .linearGradient(
                Gradient(colors: [
                    Color.white.opacity(0.7),
                    Color.white.opacity(0.0),
                    Color(red: 0.78, green: 0.52, blue: 0.0).opacity(0.5)
                ]),
                startPoint: CGPoint(x: faceRect.minX, y: faceRect.minY),
                endPoint: CGPoint(x: faceRect.maxX, y: faceRect.maxY)), lineWidth: 1.5)

            // 外描边
            context.stroke(body, with: .color(Color(red: 0.78, green: 0.53, blue: 0.02).opacity(0.75)), lineWidth: 1.2)

            // 刻度：深绿色圆头短条，从右侧向内伸；零刻度线在顶部安全区下沿。
            let green = Color(red: 0.10, green: 0.42, blue: 0.20)
            let tickRight = bodyRect.maxX - 11
            let labelX = bodyRect.minX + 10

            if unit == .cm {
                let totalMm = Int(span / pxPerMm)
                for mm in 0...totalMm {
                    let y = zeroY + CGFloat(mm) * pxPerMm
                    let isCm = mm % 10 == 0
                    let is5 = mm % 5 == 0
                    let len: CGFloat = isCm ? 42 : (is5 ? 28 : 16)
                    let thickness: CGFloat = isCm ? 3.2 : (is5 ? 2.2 : 1.4)
                    var tick = Path()
                    tick.move(to: CGPoint(x: tickRight, y: y))
                    tick.addLine(to: CGPoint(x: tickRight - len, y: y))
                    context.stroke(tick, with: .color(green), style: StrokeStyle(lineWidth: thickness, lineCap: .round))
                    if isCm {
                        context.draw(
                            Text("\(mm / 10)")
                                .font(.system(size: 15, weight: .heavy, design: .rounded))
                                .foregroundColor(green),
                            at: CGPoint(x: labelX, y: y),
                            anchor: .leading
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
                    let len: CGFloat = isInch ? 42 : (isHalf ? 32 : (isQuarter ? 24 : 15))
                    let thickness: CGFloat = isInch ? 3.2 : (isHalf ? 2.6 : (isQuarter ? 2.0 : 1.4))
                    var tick = Path()
                    tick.move(to: CGPoint(x: tickRight, y: y))
                    tick.addLine(to: CGPoint(x: tickRight - len, y: y))
                    context.stroke(tick, with: .color(green), style: StrokeStyle(lineWidth: thickness, lineCap: .round))
                    if isInch {
                        context.draw(
                            Text("\(s / 16)")
                                .font(.system(size: 15, weight: .heavy, design: .rounded))
                                .foregroundColor(green),
                            at: CGPoint(x: labelX, y: y),
                            anchor: .leading
                        )
                    }
                }
            }
        }
        .frame(height: height)
    }
}
