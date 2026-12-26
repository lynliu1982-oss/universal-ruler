import CoreMotion
import SwiftUI
import UIKit
import simd

// MARK: - 苹果平衡仪（构建 121，复刻 iPhone 测距仪·水平仪）

/// 握持分区：竖握（液面）/ 中间过渡（红色提示）/ 平放（双玻璃球）
enum AppleLevelZone {
    case upright
    case transition
    case flat
}

/// 重力 60Hz 采样 + 一阶低通；分区带滞回，避免边界抖动。
/// 竖握/过渡显示横滚角 roll，平放显示总倾角 tilt；非过渡区且 |角度| < 0.5° 即水平（绿）。
private final class AppleLevelModel: ObservableObject {
    @Published private(set) var g = SIMD3<Double>(0, -1, 0)
    @Published private(set) var zone: AppleLevelZone = .upright
    @Published private(set) var angle: Double = 0
    @Published private(set) var isLevel = false
    @Published private(set) var levelPulse = 0
    @Published private(set) var unavailable = false

    private let motion = CMMotionManager()
    private var seeded = false

    func start() {
        guard motion.isDeviceMotionAvailable else {
            unavailable = true
            return
        }
        guard !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 60.0
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let self, let gr = data?.gravity else { return }
            let raw = SIMD3<Double>(gr.x, gr.y, gr.z)
            if !self.seeded {
                self.seeded = true
                self.g = raw
            } else {
                self.g += (raw - self.g) * 0.25
            }
            self.refresh()
        }
    }

    func stop() { motion.stopDeviceMotionUpdates() }

    private func refresh() {
        let z = abs(g.z)
        let newZone: AppleLevelZone
        switch zone {
        case .upright:
            if z >= 0.80 { newZone = .flat }
            else if z >= 0.58 { newZone = .transition }
            else { newZone = .upright }
        case .transition:
            if z <= 0.52 { newZone = .upright }
            else if z >= 0.80 { newZone = .flat }
            else { newZone = .transition }
        case .flat:
            if z <= 0.52 { newZone = .upright }
            else if z <= 0.74 { newZone = .transition }
            else { newZone = .flat }
        }
        let newAngle: Double
        if newZone == .flat {
            newAngle = acos(min(1, z)) * 180 / .pi
        } else {
            newAngle = atan2(g.x, -g.y) * 180 / .pi
        }
        let newLevel = newZone != .transition && abs(newAngle) < 0.5
        if newLevel && !isLevel { levelPulse += 1 }
        if newZone != zone { zone = newZone }
        if abs(newAngle - angle) > 0.005 { angle = newAngle }
        if newLevel != isLevel { isLevel = newLevel }
    }
}

struct AppleLevelView: View {
    @StateObject private var level = AppleLevelModel()
    @State private var flashOpacity = 0.0

    private static let greenTop = Color(red: 56.0 / 255, green: 228.0 / 255, blue: 82.0 / 255)
    private static let greenBottom = Color(red: 40.0 / 255, green: 207.0 / 255, blue: 65.0 / 255)
    private static let redTop = Color(red: 239.0 / 255, green: 37.0 / 255, blue: 63.0 / 255)
    private static let redBottom = Color(red: 224.0 / 255, green: 34.0 / 255, blue: 59.0 / 255)

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                Canvas { ctx, canvasSize in
                    drawScene(ctx, canvasSize)
                }
                readout(size: size)
                if flashOpacity > 0 {
                    Color.white.opacity(flashOpacity).allowsHitTesting(false)
                }
                if level.unavailable {
                    Text("Motion sensor unavailable")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            .frame(width: size.width, height: size.height)
        }
        .ignoresSafeArea()
        .background(Color.black.ignoresSafeArea())
        .navigationTitle("Apple Level")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .onAppear {
            level.start()
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            level.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: level.levelPulse) { _, _ in
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
            flashOpacity = 0.22
            DispatchQueue.main.async {
                withAnimation(.easeOut(duration: 0.32)) { flashOpacity = 0 }
            }
        }
    }

    // MARK: 读数 + 两侧短横

    @ViewBuilder
    private func readout(size: CGSize) -> some View {
        ZStack {
            Text("\(Int(level.angle.rounded()))°")
                .font(.system(size: 64, weight: .light).monospacedDigit())
                .foregroundStyle(.white)
                .position(x: size.width / 2, y: size.height / 2)
        }
        .frame(width: size.width, height: size.height)
        .rotationEffect(.degrees(level.zone == .flat ? 0 : -level.angle))
    }

    // MARK: 场景绘制

    private func drawScene(_ ctx: GraphicsContext, _ size: CGSize) {
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let full = Path(CGRect(origin: .zero, size: size))

        if level.isLevel {
            if level.zone == .flat {
                ctx.fill(full, with: .linearGradient(
                    Gradient(colors: [Self.greenTop, Self.greenBottom]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: 0, y: size.height)))
            } else {
                ctx.fill(full, with: .color(Self.greenTop))
            }
        } else {
            ctx.fill(full, with: .color(.black))
            drawCenterGlow(ctx, size, c)
        }

        if level.zone == .flat {
            if !level.isLevel { drawGrid(ctx, size, c) }
            drawGlassBubbles(ctx, size, c)
        } else {
            drawLiquid(ctx, size, c)
            if !level.isLevel { drawGrid(ctx, size, c) }
        }
    }

    /// 中央椭圆柔光：黑/红态下非常淡的径向白光。
    private func drawCenterGlow(_ ctx: GraphicsContext, _ size: CGSize, _ c: CGPoint) {
        let w = size.width * 1.24
        let h = size.height * 0.84
        let rect = CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
        ctx.fill(Path(ellipseIn: rect), with: .radialGradient(
            Gradient(colors: [Color.white.opacity(0.06), Color.white.opacity(0.025), Color.white.opacity(0)]),
            center: c, startRadius: 0, endRadius: size.height * 0.42))
    }

    /// 方格 78pt，线在 中心 ± 39 + 78k；1pt 白线，黑态约 5.5%、红态约 10%。
    private func drawGrid(_ ctx: GraphicsContext, _ size: CGSize, _ c: CGPoint) {
        let pitch: CGFloat = 78
        var grid = Path()
        for k in -12...12 {
            let kk = CGFloat(k)
            let x = c.x + pitch / 2 + kk * pitch
            if x >= 0 && x <= size.width {
                grid.move(to: CGPoint(x: x, y: 0))
                grid.addLine(to: CGPoint(x: x, y: size.height))
            }
            let y = c.y + pitch / 2 + kk * pitch
            if y >= 0 && y <= size.height {
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
            }
        }
        let alpha: Double = level.zone == .transition ? 0.10 : 0.055
        ctx.stroke(grid, with: .color(Color.white.opacity(alpha)), lineWidth: 1)
    }

    /// 竖握液面：液面线在中心上方，随横滚整体旋转；线下为液体渐变，线上黑（绿态整屏绿）。
    private func drawLiquid(_ ctx: GraphicsContext, _ size: CGSize, _ c: CGPoint) {
        let isGreen = level.isLevel
        let isRed = !isGreen && level.zone == .transition
        let roll = level.angle
        let pitch = acos(min(1, max(-1, -level.g.y))) * 180 / .pi // 0 竖直到 90 平放
        let fraction = max(0.05, 0.165 - 0.10 * pitch / 90)
        let surfaceOffset = size.height * CGFloat(fraction)
        let span = hypot(size.width, size.height) * 1.2
        let halfWidth = size.width / 2

        ctx.drawLayer { layer in
            layer.translateBy(x: c.x, y: c.y)
            layer.rotate(by: .degrees(-roll))
            let y0 = -surfaceOffset
            let liquidRect = CGRect(x: -span, y: y0, width: span * 2, height: span)

            if isGreen {
                layer.fill(Path(liquidRect), with: .linearGradient(
                    Gradient(colors: [Self.greenTop, Self.greenBottom]),
                    startPoint: CGPoint(x: 0, y: y0),
                    endPoint: CGPoint(x: 0, y: y0 + size.height * 0.7)))
            } else if isRed {
                layer.fill(Path(liquidRect), with: .linearGradient(
                    Gradient(colors: [Self.redTop, Self.redBottom]),
                    startPoint: CGPoint(x: 0, y: y0),
                    endPoint: CGPoint(x: 0, y: y0 + size.height * 0.6)))
            } else {
                layer.fill(Path(liquidRect), with: .linearGradient(
                    Gradient(stops: [
                        .init(color: Color(white: 0.28), location: 0),
                        .init(color: Color(white: 0.18), location: 0.06),
                        .init(color: Color(white: 0.075), location: 0.35),
                        .init(color: Color(white: 0.06), location: 1)
                    ]),
                    startPoint: CGPoint(x: 0, y: y0),
                    endPoint: CGPoint(x: 0, y: y0 + size.height * 0.6)))
                // 液面线上方的向上柔光带
                let bandHeight: CGFloat = 60
                let band = CGRect(x: -span, y: y0 - bandHeight, width: span * 2, height: bandHeight)
                layer.fill(Path(band), with: .linearGradient(
                    Gradient(colors: [Color.white.opacity(0), Color.white.opacity(0.09)]),
                    startPoint: CGPoint(x: 0, y: y0 - bandHeight),
                    endPoint: CGPoint(x: 0, y: y0)))
            }

            // 彩虹折射边：线两端贴屏幕左右边缘（绿态不画）
            if !isGreen {
                let rainbow: [Color] = [
                    Color(red: 1.0, green: 0.25, blue: 0.25),
                    Color(red: 1.0, green: 0.65, blue: 0.15),
                    Color(red: 1.0, green: 0.95, blue: 0.30),
                    Color(red: 0.35, green: 0.95, blue: 0.45),
                    Color(red: 0.25, green: 0.75, blue: 1.0),
                    Color(red: 0.55, green: 0.40, blue: 1.0)
                ]
                let fw: CGFloat = 46
                let fh: CGFloat = 5
                let leftRect = CGRect(x: -halfWidth + 2, y: y0 + 1.5, width: fw, height: fh)
                layer.fill(Path(roundedRect: leftRect, cornerRadius: 2.5), with: .linearGradient(
                    Gradient(colors: rainbow),
                    startPoint: CGPoint(x: leftRect.minX, y: 0),
                    endPoint: CGPoint(x: leftRect.maxX, y: 0)))
                let rightRect = CGRect(x: halfWidth - 2 - fw, y: y0 + 1.5, width: fw, height: fh)
                layer.fill(Path(roundedRect: rightRect, cornerRadius: 2.5), with: .linearGradient(
                    Gradient(colors: Array(rainbow.reversed())),
                    startPoint: CGPoint(x: rightRect.minX, y: 0),
                    endPoint: CGPoint(x: rightRect.maxX, y: 0)))
            }

            // 液面线：三层叠加做发光
            var line = Path()
            line.move(to: CGPoint(x: -span, y: y0))
            line.addLine(to: CGPoint(x: span, y: y0))
            if isGreen {
                layer.stroke(line, with: .color(.white.opacity(0.35)), lineWidth: 9)
                layer.stroke(line, with: .color(.white.opacity(0.70)), lineWidth: 3)
                layer.stroke(line, with: .color(.white.opacity(0.90)), lineWidth: 1.4)
            } else {
                layer.stroke(line, with: .color(.white.opacity(0.20)), lineWidth: 9)
                layer.stroke(line, with: .color(.white.opacity(0.50)), lineWidth: 3)
                layer.stroke(line, with: .color(.white.opacity(0.95)), lineWidth: 1.4)
            }

            // 读数两侧短横（构建 136）：放进液面同一旋转层、同一高度，
            // 和液面线对齐成一条连贯的横线（之前画在屏幕中线，永远错位）。
            if !isGreen {
                let barW: CGFloat = 39
                let barH: CGFloat = 2.5
                let leftBar = CGRect(x: -halfWidth + 39.5 - barW / 2, y: y0 - barH / 2, width: barW, height: barH)
                let rightBar = CGRect(x: halfWidth - 39.5 - barW / 2, y: y0 - barH / 2, width: barW, height: barH)
                layer.fill(Path(roundedRect: leftBar, cornerRadius: barH / 2), with: .color(.white.opacity(0.95)))
                layer.fill(Path(roundedRect: rightBar, cornerRadius: barH / 2), with: .color(.white.opacity(0.95)))
            }
        }
    }

    /// 平放双玻璃球：沿屏面重力投影方向分开，越平越靠近；1.5R 内画融合颈，0 时合成单球。
    private func drawGlassBubbles(_ ctx: GraphicsContext, _ size: CGSize, _ c: CGPoint) {
        let r: CGFloat = 100
        let tilt = abs(level.angle)
        let sinT = sin(min(90, tilt) * .pi / 180)
        let maxS = max(0, size.height / 2 - r - 26)
        let s: CGFloat = level.isLevel ? 0 : min(maxS, CGFloat(sinT) * 600)
        let mag = hypot(level.g.x, level.g.y)
        let ux: CGFloat = mag > 0.0001 ? CGFloat(level.g.x / mag) : 0
        let uy: CGFloat = mag > 0.0001 ? CGFloat(-level.g.y / mag) : 1
        let c1 = CGPoint(x: c.x + ux * s, y: c.y + uy * s)
        let c2 = CGPoint(x: c.x - ux * s, y: c.y - uy * s)

        if s > 0.5 && s < r * 1.5 {
            let neckFactor = max(0, 1 - pow(Double(s / (r * 1.5)), 2))
            let w = r * CGFloat(sqrt(neckFactor)) * 0.92
            let px = -uy
            let py = ux
            let neckColor = Color(white: 0.12)
            var bridge = Path()
            bridge.move(to: CGPoint(x: c1.x + px * w, y: c1.y + py * w))
            bridge.addQuadCurve(to: CGPoint(x: c2.x + px * w, y: c2.y + py * w),
                                control: CGPoint(x: c.x + px * w * 0.55, y: c.y + py * w * 0.55))
            bridge.addLine(to: CGPoint(x: c2.x - px * w, y: c2.y - py * w))
            bridge.addQuadCurve(to: CGPoint(x: c1.x - px * w, y: c1.y - py * w),
                                control: CGPoint(x: c.x - px * w * 0.55, y: c.y - py * w * 0.55))
            bridge.closeSubpath()
            ctx.fill(bridge, with: .color(neckColor))

            // 融合颈两侧的彩虹折射
            if !level.isLevel {
                let colors: [Color] = [
                    Color(red: 1.0, green: 0.35, blue: 0.35),
                    Color(red: 1.0, green: 0.85, blue: 0.30),
                    Color(red: 0.30, green: 0.90, blue: 0.60),
                    Color(red: 0.35, green: 0.60, blue: 1.0)
                ]
                for sign in [CGFloat(1), CGFloat(-1)] {
                    let p = CGPoint(x: c.x + px * w * sign, y: c.y + py * w * sign)
                    let n = CGPoint(x: p.x + ux * 18, y: p.y + uy * 18)
                    var arc = Path()
                    arc.move(to: p)
                    arc.addQuadCurve(to: n, control: CGPoint(x: p.x + px * 7 * sign, y: p.y + py * 7 * sign))
                    ctx.stroke(arc, with: .linearGradient(
                        Gradient(colors: colors),
                        startPoint: p, endPoint: n), lineWidth: 3)
                }
            }
        }

        drawGlassSphere(ctx, at: c1, radius: r)
        if s > 0.5 {
            drawGlassSphere(ctx, at: c2, radius: r)
        }
    }

    /// 单颗玻璃球：径向渐变 + 外缘高光 + 四个椭圆反光环 + 顶部高光；绿态为亮绿玻璃。
    private func drawGlassSphere(_ ctx: GraphicsContext, at c: CGPoint, radius r: CGFloat) {
        let rect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
        if level.isLevel {
            ctx.fill(Path(ellipseIn: rect), with: .radialGradient(
                Gradient(colors: [
                    Color(red: 0.42, green: 0.94, blue: 0.52),
                    Color(red: 0.30, green: 0.87, blue: 0.40),
                    Color(red: 0.22, green: 0.80, blue: 0.34)
                ]),
                center: CGPoint(x: c.x - r * 0.22, y: c.y - r * 0.28),
                startRadius: 0, endRadius: r * 1.45))
            ctx.stroke(Path(ellipseIn: rect.insetBy(dx: 1.5, dy: 1.5)), with: .linearGradient(
                Gradient(colors: [Color.white.opacity(0.80), Color.white.opacity(0.12), Color.white.opacity(0.55)]),
                startPoint: CGPoint(x: rect.minX, y: rect.minY),
                endPoint: CGPoint(x: rect.maxX, y: rect.maxY)), lineWidth: 3)
        } else {
            ctx.fill(Path(ellipseIn: rect), with: .radialGradient(
                Gradient(colors: [Color(white: 0.20), Color(white: 0.13), Color(white: 0.07)]),
                center: CGPoint(x: c.x - r * 0.25, y: c.y - r * 0.30),
                startRadius: 0, endRadius: r * 1.5))
            ctx.stroke(Path(ellipseIn: rect), with: .linearGradient(
                Gradient(colors: [Color.white.opacity(0.40), Color.white.opacity(0.06), Color.white.opacity(0.28)]),
                startPoint: CGPoint(x: rect.minX, y: rect.minY),
                endPoint: CGPoint(x: rect.maxX, y: rect.maxY)), lineWidth: 1.6)
        }

        let ringOpacity: Double = level.isLevel ? 0.16 : 0.10
        let rings: [CGRect] = [
            CGRect(x: c.x - r * 0.50, y: c.y - r * 0.92, width: r * 1.00, height: r * 0.42),
            CGRect(x: c.x - r * 0.56, y: c.y + r * 0.50, width: r * 1.12, height: r * 0.42),
            CGRect(x: c.x - r * 0.92, y: c.y - r * 0.42, width: r * 0.42, height: r * 0.84),
            CGRect(x: c.x + r * 0.50, y: c.y - r * 0.36, width: r * 0.42, height: r * 0.72)
        ]
        for ring in rings {
            ctx.stroke(Path(ellipseIn: ring), with: .color(.white.opacity(ringOpacity)), lineWidth: 5)
        }

        let hl = CGRect(x: c.x - r * 0.42, y: c.y - r * 0.80, width: r * 0.70, height: r * 0.26)
        ctx.fill(Path(ellipseIn: hl), with: .color(.white.opacity(level.isLevel ? 0.22 : 0.10)))
    }
}

/// 首页卡片预览：无背景色 + 两颗玻璃球 + 0°；颜色对齐主页黄绿（构建 142）：
/// 黄球取卡通黄尺的黄色渐变，绿球取黄尺刻度/主页的深绿色系。
struct AppleLevelPreview: View {
    var body: some View {
        ZStack {
            HStack(spacing: -28) {
                bubble(colors: [Color(red: 1.0, green: 0.93, blue: 0.46), Color(red: 0.97, green: 0.74, blue: 0.08)])
                bubble(colors: [Color(red: 0.32, green: 0.68, blue: 0.40), Color(red: 0.10, green: 0.42, blue: 0.20)])
            }
            .offset(y: 4)
            Text("0°")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.black.opacity(0.55))
        }
        .aspectRatio(1.15, contentMode: .fit)
    }

    private func bubble(colors: [Color]) -> some View {
        Circle()
            .fill(RadialGradient(
                colors: colors,
                center: UnitPoint(x: 0.35, y: 0.3),
                startRadius: 0, endRadius: 46))
            .overlay(Circle().strokeBorder(Color.white.opacity(0.6), lineWidth: 1.5))
            .frame(width: 70, height: 70)
    }
}