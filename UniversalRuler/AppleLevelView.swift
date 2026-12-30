import CoreMotion
import SwiftUI
import UIKit
import simd

// MARK: - 水平仪

/// 握持分区：竖握（液面）/ 中间过渡（红色提示）/ 平放（双玻璃球）
enum AppleLevelZone {
    case upright
    case transition
    case flat
}

/// 重力 60Hz 采样 + 一阶低通；分区带滞回，避免边界抖动。
/// 竖握时接近 0°、±90°、±180° 变绿；平放时仅总倾角接近 0° 变绿。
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
        let newLevel = newZone != .transition && rulerLevelAligned(angle: newAngle, allowsQuarterTurns: newZone == .upright)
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
                if level.zone == .flat {
                    glassScene(size: size)
                } else {
                    scene(size: size)
                }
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
        .navigationTitle("Level")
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

    private func scene(size: CGSize) -> some View {
        ZStack {
            Canvas { ctx, canvasSize in
                drawScene(ctx, canvasSize)
            }
            readout(size: size)
        }
        .frame(width: size.width, height: size.height)
    }

    private func glassScene(size: CGSize) -> some View {
        let radius = min(size.width, size.height) * (100.0 / 390.0)
        let x = CGFloat(level.g.x)
        let y = CGFloat(-level.g.y)
        let magnitude = max(0.0001, hypot(x, y))
        // Ease out of the joined shape without changing the sensor reading.
        let blend = CGFloat(min(1, max(0, (level.angle - 16) / 6)))
        let gain = 3 + 3 * blend * blend * (3 - 2 * blend)
        let travel = level.isLevel ? 0 : min(size.height / 2 - radius - 12,
                                             CGFloat(sin(level.angle * .pi / 180)) * radius * gain)
        let offset = CGPoint(x: x / magnitude * travel, y: y / magnitude * travel)
        // Only the scene is refracted. Keep navigation and sensor warnings clear.
        return scene(size: size)
            .drawingGroup(opaque: true)
            .layerEffect(ShaderLibrary.levelGlass(
                .float2(size),
                .float2(offset), .float(Float(radius))),
                maxSampleOffset: CGSize(width: radius + 3, height: radius + 3))
    }

    private var readoutRotation: Double {
        guard level.zone == .flat else { return -level.angle }
        let x = level.g.x
        let y = -level.g.y
        let tilt = abs(level.angle)
        // Keep the digits upright when the two lenses exchange sides.
        let axis = atan2(-x, y) * 180 / .pi
        let folded = axis > 90 ? axis - 180 : (axis < -90 ? axis + 180 : axis)
        let weight = min(1, max(0, (tilt - 1) / 4)) * min(1, abs(y) * 14)
        return folded * weight
    }

    // MARK: 角度读数

    @ViewBuilder
    private func readout(size: CGSize) -> some View {
        ZStack {
            let degrees = Int(level.angle.rounded())
            Text("\(degrees == -180 ? 180 : degrees)°")
                .font(.system(size: 64, weight: .light).monospacedDigit())
                .foregroundStyle(.white)
                .position(x: size.width / 2, y: size.height / 2 + (level.zone == .flat ? 0 : 64))
        }
        .frame(width: size.width, height: size.height)
        .rotationEffect(.degrees(readoutRotation))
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

    /// 竖握液面：液面线穿过屏幕中心，随横滚整体旋转；线下为液体渐变，线上黑（绿态整屏绿）。
    private func drawLiquid(_ ctx: GraphicsContext, _ size: CGSize, _ c: CGPoint) {
        let isGreen = level.isLevel
        let isRed = !isGreen && level.zone == .transition
        let roll = level.angle
        let span = hypot(size.width, size.height) * 1.2
        let halfWidth = size.width / 2

        ctx.drawLayer { layer in
            layer.translateBy(x: c.x, y: c.y)
            layer.rotate(by: .degrees(-roll))
            let y0: CGFloat = 0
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