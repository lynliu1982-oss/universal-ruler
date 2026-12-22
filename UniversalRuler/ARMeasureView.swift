import ARKit
import CoreMotion
import CoreVideo
import Photos
import RealityKit
import SwiftUI
import UIKit
import Vision
import simd

// MARK: - AR 尺界面
//
// 圆盘实现：2D 屏幕椭圆覆盖层（见 ARMeasureModel.swift 的说明——
// Flutter 版 3D 圆环方向连反两次，根因是法线来源不可靠 + 矩阵约定
// 未经验证；2D 椭圆只依赖 |法线 · 视线方向| 一个可验证的标量，
// 是最稳的一种）。长轴固定水平，短长轴比 = discRatio：
// 正对表面是正圆，斜了是椭圆，近 90° 压成细线。
// 圆盘颜色：端点靠拢时绿色，其余为白色。
// 绝不用手机陀螺仪：圆盘只反映被测表面的状态，不是手机水平仪。

struct ARMeasureView: View {
    @StateObject private var model: ARMeasureModel
    @State private var showMenu = false
    /// 底部药丸切换：false = 测量（测距仪 / 量角器），true = 水平仪。
    @State private var showLevel = false

    init(mode: ARMeasureMode = .length) {
        _model = StateObject(wrappedValue: ARMeasureModel(mode: mode))
    }

    var body: some View {
        ZStack {
            ARViewContainer(model: model)

            // 水平仪：黑底盖住相机画面，底部药丸仍可切回测量。
            if showLevel {
                Color.black.ignoresSafeArea()
                LevelView()
            }

            // 测量覆盖层（水平仪时隐藏）：圆盘准星、黄色细虚线、药丸标签、量角器圆盘。
            if !showLevel {
                ZStack {
                    if let reticle = model.reticle {
                        // 圆盘跟点走（构建 48，用户定）：点在哪钉哪，
                        // 不钉盘心——盘心钉死逻辑是错的。
                        Ellipse()
                            .stroke(.white, lineWidth: 3)
                            .frame(width: 72, height: max(72 * CGFloat(reticle.discRatio), 4))
                            .position(reticle.screenPoint)
                        if reticle.snapKind != .none {
                            // 吸附时绿点画在被吸端点上（构建 47）：
                            // 点钉盘心会看不见吸到哪，吸附等于没了。
                            Circle()
                                .fill(.green)
                                .frame(width: 10, height: 10)
                                .position(reticle.screenPoint)
                        } else {
                            Circle()
                                .fill(.white)
                                .frame(width: 6, height: 6)
                                .position(reticle.screenPoint)
                        }
                    }

                    // 测量线：黄色细虚线（构建 31，苹果测距仪样式）。
                    ForEach(model.segmentLines) { line in
                        Path { path in
                            path.move(to: line.from)
                            path.addLine(to: line.to)
                        }
                        .stroke(.yellow, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [7, 5]))
                    }

                    // 端点圆点（构建 37）：与虚线同层同坐标，待定点
                    // 琥珀大点、已完成端点白点，永远压在线端上。
                    ForEach(model.endpointDots) { dot in
                        Circle()
                            .fill(dot.isPending
                                ? Color(red: 0.95, green: 0.65, blue: 0.1)
                                : Color.white)
                            .overlay(
                                Circle().stroke(.black.opacity(0.25), lineWidth: 1)
                            )
                            .frame(width: dot.isPending ? 14 : 10,
                                   height: dot.isPending ? 14 : 10)
                            .position(dot.point)
                    }

                    // 距离 / 面积标签：用户线段用白底黑字药丸贴在线上，
                    // 补边 / 自动识别的图形仍用深底彩字。
                    ForEach(model.labelOverlays) { overlay in
                        let light = overlay.tint == .white
                        Text(overlay.text)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(light ? .black : labelColor(for: overlay.tint))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(light ? Color.white.opacity(0.92) : .black.opacity(0.55), in: Capsule())
                            // 拉线时显数牌 70% 透明（构建 49，用户建议），
                            // 选点完成成段后实体显示。
                            .opacity(overlay.id == "pending" ? 0.7 : 1)
                            .position(overlay.point)
                    }

                    // 量角器圆盘（构建 28）：半圆盘 + 刻度 + 两边之间的弧 + 度数。
                    // 盘贴在两条边张成的平面上，零刻度沿第一条边。
                    // 长度模式不出圆盘（model 侧已拦住，discs 为空）。
                    ForEach(model.protractorDiscs) { disc in
                        if disc.rim.count >= 2 {
                            Path { path in
                                path.move(to: disc.rim[0])
                                for point in disc.rim.dropFirst() { path.addLine(to: point) }
                            }
                            .stroke(.white.opacity(0.85), lineWidth: 2)
                            if let start = disc.diameterStart, let end = disc.diameterEnd {
                                Path { path in
                                    path.move(to: start)
                                    path.addLine(to: end)
                                }
                                .stroke(.white.opacity(0.6), lineWidth: 1.5)
                            }
                            ForEach(disc.ticks.indices, id: \.self) { index in
                                let tick = disc.ticks[index]
                                Path { path in
                                    path.move(to: tick.outer)
                                    path.addLine(to: tick.inner)
                                }
                                .stroke(.white, lineWidth: 1.5)
                                if let label = tick.label {
                                    Text(label)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .position(tick.labelPoint)
                                }
                            }
                            if disc.arc.count >= 2 {
                                Path { path in
                                    path.move(to: disc.arc[0])
                                    for point in disc.arc.dropFirst() { path.addLine(to: point) }
                                }
                                .stroke(.yellow, lineWidth: 3)
                            }
                        }
                        Text(disc.degreesText)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.yellow)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.55), in: Capsule())
                            .position(disc.degreesPoint)
                    }
                }
                // 覆盖层必须和 ARView 同框（都在安全区内）：所有覆盖层
                // 坐标都是 ARView 坐标系（project 投影、准星中心）。
                // 构建 35 前这里 ignoresSafeArea，覆盖层变全屏坐标，
                // 准星/虚线/标签整体上移一个导航栏高度，与 3D 端点小球
                // 脱开——放的点看着像自己冒出来的黄点，线也连不上。
                .allowsHitTesting(false)
            }
            if !showLevel, model.mode == .circle, !model.visualRims.isEmpty {
                RimOverlay(rims: model.visualRims) { rim in model.measureRimHandler?(rim) }
            }

            VStack {
                // 顶部：左上菜单、右上清空（圆形半透明钮，苹果测距仪样式）。
                // 激光测距只读距离，不需要菜单和清空（构建 43）。
                if model.mode != .laser, model.mode != .circle {
                HStack {
                    Button {
                        showMenu = true
                    } label: {
                        Image(systemName: "list.bullet")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(.black.opacity(0.4), in: Circle())
                    }
                    Spacer()
                    Button {
                        model.clearAll()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(.black.opacity(0.4), in: Circle())
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                }

                // 提示 / 落点来源（测量时才显示）。
                if !showLevel {
                    VStack(spacing: 4) {
                        if model.isOutOfRange {
                            Text("超出测距范围，建议 5 米以内")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.red.opacity(0.85), in: Capsule())
                        }
                        if let message = model.message {
                            Text(message)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color(red: 0.95, green: 0.65, blue: 0.1).opacity(0.9), in: Capsule())
                        } else if model.reticle == nil {
                            Text("移动手机，对准平面或物体表面")
                                .font(.system(size: 14))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(.black.opacity(0.55), in: Capsule())
                        }
                        if let reticle = model.reticle {
                            Text(reticle.source.label)
                                .font(.system(size: 11))
                                .foregroundStyle(.white.opacity(0.7))
                        }
                    }
                }

                Spacer()

                // 底部控制。
                VStack(spacing: 12) {
                    if !showLevel {
                        // 激光测距读数（构建 43）：与 AR 尺同一个准星
                        // 落点，显示手机到落点的距离。
                        if model.mode == .laser {
                            VStack(spacing: 4) {
                                Text("手机到准星所指表面")
                                    .font(.subheadline)
                                if let distance = model.laserDistanceMeters {
                                    Text(String(format: "%.2f 米", distance))
                                        .font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                                    Text(String(format: "%.1f 厘米", distance * 100))
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(.white.opacity(0.8))
                                } else {
                                    Text("未测到距离，请靠近或换个角度")
                                        .font(.system(size: 20, weight: .semibold))
                                }
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 14)
                            .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 16))
                            // 锁定 / 手动三点（构建 54）
                            HStack(spacing: 12) {
                                if model.circleLocked {
                                    Button("重新测量") { model.unlockCircle() }
                                } else if model.detectedCircle != nil, !model.circleManualMode {
                                    Button("选取此圆") { model.lockCircle() }
                                }
                                if model.circleManualMode {
                                    Button("添加点 \(model.circleManualPoints.count)/3") { model.addCircleManualPoint() }
                                    Button("自动识别") { model.setCircleManualMode(false) }
                                } else if !model.circleLocked {
                                    Button("手动三点") { model.setCircleManualMode(true) }
                                }
                            }
                            .font(.headline)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(.black.opacity(0.65), in: Capsule())
                            if !model.circleDebug.isEmpty {
                                Text(model.circleDebug)
                                    .font(.caption)
                                    .foregroundStyle(.yellow)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(.black.opacity(0.55), in: Capsule())
                            }
                        }
                        // 圆测量读数（构建 50）：直径 + 周长。
                        if model.mode == .circle {
                            VStack(spacing: 4) {
                                if let circle = model.detectedCircle {
                                    Text("直径 \(formatArDistance(Double(circle.diameterMeters), unit: model.unit))")
                                        .font(.system(size: 34, weight: .bold, design: .rounded).monospacedDigit())
                                    Text("周长 \(formatArDistance(circle.circumferenceMeters, unit: model.unit)) · 面积 \(formatArArea(circle.areaSquareMeters, unit: model.unit))")
                                        .font(.system(size: 20, weight: .semibold))
                                } else {
                                    Text(model.measuringRim ? "测量中…" : (model.visualRims.isEmpty ? "对准圆形物体" : "点选黄圈测量"))
                                        .font(.system(size: 20, weight: .semibold))
                                    Text(model.visualRims.isEmpty ? "正对着拍，边缘清楚识别更准" : "也可将目标移到画面中心后点测量")
                                        .font(.subheadline)
                                        .foregroundStyle(.white.opacity(0.8))
                                }
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 14)
                            .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 16))
                            // 锁定 / 手动三点（构建 54）
                            HStack(spacing: 12) {
                                if model.circleLocked {
                                    Button("重新测量") { model.unlockCircle() }
                                } else if !model.visualRims.isEmpty, !model.circleManualMode {
                                    Button("测量") {
                                        let aim = model.currentReticleScreenPoint()
                                        if let rim = model.visualRims.first(where: { $0.contains(aim) }) {
                                            model.measureRimHandler?(rim)
                                        } else if model.visualRims.count == 1, let rim = model.visualRims.first {
                                            model.measureRimHandler?(rim)
                                        } else {
                                            model.updateCircleDebug("请点选要测量的黄圈")
                                        }
                                    }
                                }
                                if model.circleManualMode {
                                    Button("添加点 \(model.circleManualPoints.count)/3") { model.addCircleManualPoint() }
                                    Button("自动识别") { model.setCircleManualMode(false) }
                                } else if !model.circleLocked {
                                    Button("手动三点") { model.setCircleManualMode(true) }
                                }
                            }
                            .font(.headline)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(.black.opacity(0.65), in: Capsule())
                            if !model.circleDebug.isEmpty {
                                Text(model.circleDebug)
                                    .font(.caption)
                                    .foregroundStyle(.yellow)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(.black.opacity(0.55), in: Capsule())
                            }
                        }
                        if model.mode != .laser, model.mode != .circle, let shape = model.activeShapes.first {
                            Text("\(shape.kind.label) · 面积 \(formatArArea(shape.areaSquareMeters, unit: model.unit))")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color(red: 0.95, green: 0.65, blue: 0.1))
                        }
                        if model.mode != .laser, model.mode != .circle, let rect = model.detectedRectangle {
                            Text("矩形 \(formatArDistance(Double(rect.longSideMeters), unit: model.unit)) × \(formatArDistance(Double(rect.shortSideMeters), unit: model.unit)) · 面积 \(formatArArea(rect.areaSquareMeters, unit: model.unit))")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color(red: 0.35, green: 0.85, blue: 1.0))
                        }
                        if model.mode != .laser, model.mode != .circle, let circle = model.detectedCircle {
                            Text("圆形 直径 \(formatArDistance(Double(circle.diameterMeters), unit: model.unit)) · 面积 \(formatArArea(circle.areaSquareMeters, unit: model.unit))")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color(red: 0.8, green: 0.6, blue: 1.0))
                        }
                        if model.mode != .laser, model.mode != .circle {
                        Text("本段 \(currentSegmentText) · 共 \(formatArDistance(model.totalMeters, unit: model.unit))")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.black.opacity(0.55), in: Capsule())
                        }

                        // 量角模式链条激活时：断开按钮，下一段另起。
                        if model.isChainActive {
                            Button("断开") {
                                model.breakChain()
                            }
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(.black.opacity(0.55), in: Capsule())
                        }

                        // 撤销 / 放点 / 拍照（苹果测距仪样式）。激光模式不用。
                        if model.mode != .laser, model.mode != .circle {
                        HStack {
                            Button {
                                model.undo()
                            } label: {
                                Image(systemName: "arrow.uturn.backward")
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 56, height: 56)
                                    .background(.black.opacity(0.4), in: Circle())
                            }
                            .disabled(!model.canUndo)

                            Spacer()

                            // 底部圆钮：点按放点（橡皮擦模式下删线）；按住拖动可平移准星，稳住后松手放点。
                            Circle()
                                .stroke(.white, lineWidth: 3)
                                .background(
                                    Circle().fill(model.isEraseMode ? Color.red.opacity(0.25) : Color.white.opacity(0.15))
                                )
                                .frame(width: 76, height: 76)
                                .overlay(
                                    Image(systemName: model.isEraseMode ? "eraser" : "plus")
                                        .font(.system(size: 26, weight: .semibold))
                                        .foregroundStyle(.white)
                                )
                                .gesture(
                                    DragGesture(minimumDistance: 0)
                                        .onChanged { value in
                                            model.dragOffset = clampedDrag(value.translation)
                                        }
                                        .onEnded { value in
                                            model.handleReticleDragEnded(at: clampedDrag(value.translation))
                                        }
                                )

                            Spacer()

                            Button {
                                model.capturePhotoHandler?()
                            } label: {
                                Circle()
                                    .fill(.white)
                                    .frame(width: 56, height: 56)
                                    .overlay(Circle().stroke(Color(.systemGray3), lineWidth: 3))
                            }
                        }
                        .padding(.horizontal, 24)
                        }
                    }

                    // 底部药丸切换：测量 / 水平仪。激光模式不用。
                    if model.mode != .laser, model.mode != .circle {
                    HStack(spacing: 0) {
                        Button {
                            showLevel = false
                        } label: {
                            Label(model.mode == .angle ? "量角器" : "测距仪", systemImage: model.mode == .angle ? "angle" : "ruler")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(!showLevel ? Color.white.opacity(0.25) : Color.clear, in: Capsule())
                        }
                        Button {
                            showLevel = true
                        } label: {
                            Label("水平仪", systemImage: "circle.dotted")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(showLevel ? Color.white.opacity(0.25) : Color.clear, in: Capsule())
                        }
                    }
                    .padding(4)
                    .frame(width: 280)
                    .background(.black.opacity(0.55), in: Capsule())
                    }
                }
                .padding(.bottom, 16)
            }
        }
        .navigationTitle(model.mode == .angle ? "量角器" : model.mode == .laser ? "激光测距" : model.mode == .circle ? "圆测量" : "AR 尺")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showMenu) {
            ARMeasureMenuView(model: model)
        }
        .onChange(of: model.reticle?.snapKind) { old, new in
            // 吸附震动：只在“没吸住变吸住”的瞬间轻震一次。
            if shouldVibrateOnSnapChange(wasSnapped: old != nil && old != SnapKind.none, isSnapped: new != nil && new != SnapKind.none) {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        }
    }

    private var currentSegmentText: String {
        if let live = model.liveCurrentMeters {
            return formatArDistance(live, unit: model.unit)
        }
        return "—"
    }

    /// 标签颜色：白（用户线段）、琥珀（补边/图形）、青（自动识别的矩形）、紫（自动识别的圆形）。
    private func labelColor(for tint: LabelTint) -> Color {
        switch tint {
        case .white: return .white
        case .amber: return Color(red: 0.95, green: 0.65, blue: 0.1)
        case .cyan: return Color(red: 0.35, green: 0.85, blue: 1.0)
        case .purple: return Color(red: 0.8, green: 0.6, blue: 1.0)
        }
    }

    /// 拖动偏移圆形限幅 160pt（与 reticleScreenPoint 同口径）。
    private func clampedDrag(_ translation: CGSize) -> CGSize {
        let len = hypot(translation.width, translation.height)
        guard len > kReticleMaxDragPixels else { return translation }
        let scale = kReticleMaxDragPixels / len
        return CGSize(width: translation.width * scale, height: translation.height * scale)
    }
}

// MARK: - AR 尺菜单（构建 31，苹果测距仪左上菜单钮进来）

/// 左上菜单钮进来的菜单页：单位切换、橡皮擦、设置开关，立即生效，存 UserDefaults。
private struct ARMeasureMenuView: View {
    @ObservedObject var model: ARMeasureModel

    var body: some View {
        NavigationStack {
            Form {
                Section("单位") {
                    Picker("单位", selection: $model.unit) {
                        Text("厘米").tag(RulerUnit.cm)
                        Text("英寸").tag(RulerUnit.inch)
                    }
                    .pickerStyle(.segmented)
                }
                Section("工具") {
                    Toggle("橡皮擦", isOn: Binding(
                        get: { model.isEraseMode },
                        set: { newValue in if newValue != model.isEraseMode { model.toggleEraseMode() } }
                    ))
                }
                Section {
                    Toggle("自动吸附端点", isOn: $model.autoSnapEndpoints)
                    Toggle("自动识别线段", isOn: $model.autoDetectSegments)
                    Toggle("同一平面检查", isOn: $model.samePlaneCheck)
                } header: {
                    Text("设置")
                } footer: {
                    Text("开关立即生效，重启 App 后设置还在。")
                }
            }
            .navigationTitle("菜单")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

// MARK: - 水平仪（构建 31）

/// 水平仪：陀螺仪读重力方向，显示手机横滚角；|角度| < 1° 时变绿。
/// 只量横滚（顶边相对水平面的倾斜），保持简单。
private final class LevelModel: ObservableObject {
    @Published private(set) var tiltDegrees: Double = 0
    @Published private(set) var isLevel: Bool = false
    private let motion = CMMotionManager()

    /// 气泡横向偏移（pt）：顶边往右斜，气泡往左跑。
    var bubbleOffset: CGFloat {
        min(85, max(-85, CGFloat(tiltDegrees) * 3))
    }

    var degreesText: String {
        String(format: "%.1f°", abs(tiltDegrees))
    }

    func start() {
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 20.0
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let gravity = data?.gravity else { return }
            let tilt = atan2(gravity.x, -gravity.y) * 180 / .pi
            self?.tiltDegrees = tilt
            self?.isLevel = abs(tilt) < 1.0
        }
    }

    func stop() {
        motion.stopDeviceMotionUpdates()
    }
}

private struct LevelView: View {
    @StateObject private var level = LevelModel()

    var body: some View {
        VStack(spacing: 32) {
            Spacer()
            ZStack {
                Circle()
                    .stroke(.white.opacity(0.7), lineWidth: 2)
                    .frame(width: 200, height: 200)
                Rectangle()
                    .fill(.white.opacity(0.3))
                    .frame(width: 200, height: 1)
                Rectangle()
                    .fill(.white.opacity(0.3))
                    .frame(width: 1, height: 200)
                Circle()
                    .fill(level.isLevel ? .green : .white)
                    .frame(width: 28, height: 28)
                    .offset(x: level.bubbleOffset, y: 0)
            }
            VStack(spacing: 8) {
                Text(level.degreesText)
                    .font(.system(size: 48, weight: .bold))
                    .foregroundStyle(level.isLevel ? .green : .white)
                Text(level.isLevel ? "水平" : "把手机顶边放平")
                    .font(.system(size: 15))
                    .foregroundStyle(.white.opacity(0.7))
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { level.start() }
        .onDisappear { level.stop() }
    }
}

// MARK: - ARView 容器

private struct ARViewContainer: UIViewRepresentable {
    let model: ARMeasureModel

    func makeCoordinator() -> ARCoordinator {
        let coordinator = ARCoordinator(model: model)
        model.capturePhotoHandler = { [weak coordinator] in coordinator?.capturePhoto() }
        model.measureRimHandler = { [weak coordinator] rim in coordinator?.measureRim(rim) }
        return coordinator
    }

    func makeUIView(context: Context) -> ARView {
        let arView = ARView(frame: .zero)
        arView.automaticallyConfigureSession = false

        let configuration = ARWorldTrackingConfiguration()
        configuration.planeDetection = [.horizontal, .vertical]
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            configuration.sceneReconstruction = .mesh
        }
        let depthSupported = ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)
        if depthSupported {
            configuration.frameSemantics.insert(.sceneDepth)
        }
        model.setDepthSupported(depthSupported)

        context.coordinator.arView = arView
        arView.session.delegateQueue = .main
        arView.session.delegate = context.coordinator
        arView.session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
        return arView
    }

    func updateUIView(_ uiView: ARView, context: Context) {}

    static func dismantleUIView(_ uiView: ARView, coordinator: ARCoordinator) {
        coordinator.model.capturePhotoHandler = nil
        uiView.session.delegate = nil
        coordinator.model.measureRimHandler = nil
        coordinator.model.resetRimPreview()
        uiView.session.pause()
    }
}

private func visualRims(_ pixels: CVPixelBuffer, size: CGSize, display: CGAffineTransform) -> [VisualRim] {
    var result: [VisualRim] = []
    for polarity in [true, false] {
        let request = VNDetectContoursRequest()
        request.maximumImageDimension = 768
        request.detectsDarkOnLight = polarity
        try? VNImageRequestHandler(cvPixelBuffer: pixels, orientation: .up).perform([request])
        guard let observation = request.results?.first else { continue }
        func visit(_ contour: VNContour) {
            contour.childContours.forEach(visit)
            let raw = contour.normalizedPoints
            guard raw.count >= 12 else { return }
            let count = min(160, raw.count)
            let points = (0..<count).map { i -> CGPoint in
                let p = raw[i * raw.count / count]
                let q = CGPoint(x: CGFloat(p.x), y: 1-CGFloat(p.y)).applying(display)
                return CGPoint(x: q.x*size.width, y: q.y*size.height)
            }
            guard let rim = VisualRim.fit(points),
                  rim.points.allSatisfy({ CGRect(origin: .zero, size: size).contains($0) }),
                  !result.contains(where: {
                      hypot($0.center.x-rim.center.x,$0.center.y-rim.center.y) < 4 &&
                      abs($0.radius-rim.radius) < 4
                  }) else { return }
            result.append(rim)
        }
        observation.topLevelContours.forEach(visit)
    }
    return Array(result.sorted { $0.radius > $1.radius }.prefix(12))
}

private func measureSelectedRim(_ rim: VisualRim, frame: ARFrame, size: CGSize,
                                display: CGAffineTransform) -> DetectedCircle? {
    guard let data = frame.sceneDepth else { return nil }
    let map = data.depthMap
    let dimensions = CGSize(width: CVPixelBufferGetWidth(map), height: CVPixelBufferGetHeight(map))
    let camera = frame.camera
    let k = scaledDepthIntrinsics(cameraIntrinsics: camera.intrinsics,
                                  imageSize: camera.imageResolution, depthSize: dimensions)
    let samples = rim.points.compactMap { pt -> ArPoint? in
        guard let p = reticleDepthPixel(screenPoint: pt, viewportSize: size,
                                        displayTransform: display, depthSize: dimensions),
              let z = depthSample(x: Int(p.x.rounded()), y: Int(p.y.rounded()), depthData: data),
              z >= 0.05, z <= 5 else { return nil }
        return unprojectDepthPoint(pixelX: Float(p.x), pixelY: Float(p.y), depth: z,
                                   intrinsics: k, cameraTransform: camera.transform)
    }
    guard let fit = measureCircle3D(rimPoints: samples) else { return nil }
    let circle = DetectedCircle(center: fit.center, radius: fit.radius, normal: fit.normal, source: .depth)
    // Verify in the tap frame, never the current live ARView projection.
    let inverse = camera.transform.inverse
    let projected = circle.rimVertices(count: 48).compactMap { world -> CGPoint? in
        let p = inverse * SIMD4<Float>(world, 1)
        guard p.z < -0.01 else { return nil }
        let q = k * SIMD3<Float>(p.x, -p.y, -p.z)
        let uv = CGPoint(x: CGFloat(q.x/q.z)/dimensions.width,
                         y: CGFloat(q.y/q.z)/dimensions.height).applying(display)
        return CGPoint(x: uv.x*size.width, y: uv.y*size.height)
    }
    guard projected.count == 48, let check = VisualRim.fit(projected),
          check.difference(from: rim) < 0.16 else { return nil }
    return circle
}


private func checkedReticleSurface(
    data: ARDepthData, image: CVPixelBuffer, pixel: CGPoint, center: Float,
    intrinsics: simd_float3x3, transform: simd_float4x4
) -> (depth: Float, normal: ArPoint?)? {
    let map = data.depthMap
    let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map)
    guard let confidence = data.confidenceMap,
          CVPixelBufferGetWidth(confidence) == w, CVPixelBufferGetHeight(confidence) == h,
          CVPixelBufferLockBaseAddress(map, .readOnly) == kCVReturnSuccess else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
    guard CVPixelBufferLockBaseAddress(confidence, .readOnly) == kCVReturnSuccess else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(confidence, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(map),
          let quality = CVPixelBufferGetBaseAddress(confidence) else { return nil }
    let strideZ = CVPixelBufferGetBytesPerRow(map), strideQ = CVPixelBufferGetBytesPerRow(confidence)
    let x = Int(pixel.x.rounded()), y = Int(pixel.y.rounded())
    var samples: [SIMD3<Float>] = []
    var closer = 0, closest = 7, split = false
    let jump = max(Float(0.055), center * 0.045)
    for j in max(0,y-6)...min(h-1,y+6) {
        for i in max(0,x-6)...min(w-1,x+6) {
            let z = base.load(fromByteOffset: j*strideZ + i*4, as: Float.self)
            guard z.isFinite, z > 0 else { continue }
            let radius = max(abs(i-x), abs(j-y))
            if abs(z-center) > jump {
                split = true
                if z < center { closer += 1; closest = min(closest, radius) }
            }
            let q = quality.load(fromByteOffset: j*strideQ+i, as: UInt8.self)
            if q >= UInt8(ARConfidenceLevel.medium.rawValue) {
                samples.append(SIMD3(Float(i), Float(j), z))
            }
        }
    }
    if split {
        guard CVPixelBufferGetPlaneCount(image) >= 2,
              CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(image, 0) else { return nil }
        let iw = CVPixelBufferGetWidthOfPlane(image, 0), ih = CVPixelBufferGetHeightOfPlane(image, 0)
        let row = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
        func brightness(_ u: Float, _ v: Float) -> Int {
            let a = min(iw-1, Int((u * Float(iw) / Float(w)).rounded()))
            let b = min(ih-1, Int((v * Float(ih) / Float(h)).rounded()))
            return Int(luma.load(fromByteOffset: b*row+a, as: UInt8.self))
        }
        let target = brightness(Float(pixel.x), Float(pixel.y))
        var same = [Int](), other = [Int]()
        for p in samples {
            let delta = abs(brightness(p.x,p.y)-target)
            if abs(p.z-center) <= jump { same.append(delta) }
            else { other.append(delta) }
        }
        guard same.count >= 10 else { return nil }
        let a = same.sorted()[same.count/2]
        let b: Int? = other.count >= 3 ? other.sorted()[other.count/2] : nil
        guard acceptsReticleEdge(nearbyCloser: closer, closestRadius: closest,
                                  sameContrast: a, otherContrast: b) else { return nil }
        if let b, b + 12 < a { return nil }
    }

    // Inverse depth is affine on a plane. Fit around the fractional aim
    // coordinate, excluding samples across the depth step.
    var matrix = simd_float3x3(diagonal: SIMD3<Float>(repeating: 0))
    var rhs = SIMD3<Float>(repeating: 0)
    var count = 0
    for p in samples where abs(p.z-center) <= jump {
        let v = SIMD3<Float>(p.x-Float(pixel.x), p.y-Float(pixel.y), 1)
        matrix.columns.0 += v * v.x
        matrix.columns.1 += v * v.y
        matrix.columns.2 += v
        rhs += v / p.z
        count += 1
    }
    guard count >= 10, simd_determinant(matrix) > 0.01 else {
        if split { return nil }
        return (center, nil)
    }
    let fit = matrix.inverse * rhs
    let z = 1 / fit.z
    guard z.isFinite, abs(z-center) <= 0.025 else {
        if split { return nil }
        return (center, nil)
    }
    let c = fit.z - fit.x * Float(pixel.x) - fit.y * Float(pixel.y)
    let n = intrinsics.transpose * SIMD3<Float>(fit.x, fit.y, c)
    let world = transform * SIMD4<Float>(-n.x, n.y, n.z, 0)
    let normal = simd_normalize(SIMD3<Float>(world.x, world.y, world.z))
    return (split ? z : center, normal)
}

// MARK: - AR 会话协调器：每帧管线 + RealityKit 实体同步

private final class ARCoordinator: NSObject, ARSessionDelegate {
    weak var arView: ARView?
    let model: ARMeasureModel

    private var rootAnchor: AnchorEntity?
    private var lastBuiltSceneVersion = -1

    /// 已放点位的 ARAnchor（构建 36）：key 与 model.anchorSlots 对应，
    /// 把点钉在真实表面上，ARKit 修正世界坐标时点跟着修正、不滑。
    private var pointAnchors: [String: ARAnchor] = [:]

    // 自动识别（矩形 / 圆形）：Vision 在后台队列跑，结果带时间戳存下来，
    // 每帧只取新鲜的（0.5 秒内）做准星包含判定 + 停留计时。
    private let autoDetectQueue = DispatchQueue(label: "UniversalRuler.autoDetect", qos: .userInitiated)
    private var rectangleDetectionInFlight = false
    private var nextRectangleDetectionTime: TimeInterval = 0
    private var circleDetectionInFlight = false
    private var nextCircleDetectionTime: TimeInterval = 0
    private var rectangleCandidates: [AutoRectangleCandidate] = []
    private var rectangleCandidatesAt: TimeInterval = 0
    private var circleCandidates: [DetectedCircle] = []
    private var circleCandidatesAt: TimeInterval = 0

    private var previewAt: TimeInterval = -1
    private var previewPose: simd_float4x4?
    private var previewSize = CGSize.zero
    private var previewOrientation: UIInterfaceOrientation = .unknown

    private func scanRims(_ frame: ARFrame, view: ARView, orientation: UIInterfaceOrientation) {
        guard !model.circleLocked, !model.circleManualMode, !model.measuringRim else { return }
        let size = view.bounds.size
        if frame.timestamp - previewAt > 0.30 || size != previewSize || orientation != previewOrientation {
            if !model.visualRims.isEmpty { model.visualRims = [] }
        }
        guard !circleDetectionInFlight, frame.timestamp >= nextCircleDetectionTime else { return }
        circleDetectionInFlight = true
        let stamp = frame.timestamp
        nextCircleDetectionTime = stamp + 0.075
        let display = frame.displayTransform(for: orientation, viewportSize: size)
        let pixels = frame.capturedImage
        let pose = frame.camera.transform
        let generation = model.rimGeneration
        autoDetectQueue.async { [weak self] in
            let rims = visualRims(pixels, size: size, display: display)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.circleDetectionInFlight = false
                guard self.model.rimGeneration == generation, let view = self.arView,
                      view.bounds.size == size, let latest = view.session.currentFrame,
                      latest.timestamp - stamp <= 0.30,
                      case .normal = latest.camera.trackingState else { return }
                if rims.isEmpty && stamp - self.previewAt < 0.14 { return }
                self.previewAt = stamp
                self.previewSize = size
                self.previewOrientation = orientation
                self.previewPose = pose
                self.model.visualRims = rims
            }
        }
    }

    func measureRim(_ old: VisualRim) {
        guard let view = arView, let frame = view.session.currentFrame,
              !model.measuringRim, !model.circleManualMode, !model.circleLocked else { return }
        let size = view.bounds.size
        let orientation = view.window?.windowScene?.interfaceOrientation ?? .portrait
        guard case .normal = frame.camera.trackingState, frame.timestamp - previewAt <= 0.30,
              size == previewSize, orientation == previewOrientation, let pose = previewPose,
              simd_distance(pose.columns.3, frame.camera.transform.columns.3) < 0.035,
              simd_dot(pose.columns.2, frame.camera.transform.columns.2) > 0.998,
              simd_dot(pose.columns.0, frame.camera.transform.columns.0) > 0.998 else {
            model.visualRims = []
            model.updateCircleDebug("画面已移动，请重新点选")
            return
        }
        guard frame.sceneDepth != nil else {
            model.updateCircleDebug(model.depthSupported ? "暂时没有深度数据，请重试" : "此设备请使用手动三点")
            return
        }
        let display = frame.displayTransform(for: orientation, viewportSize: size)
        model.rimGeneration += 1
        let generation = model.rimGeneration
        model.measuringRim = true
        model.visualRims = []
        model.updateCircleDebug("")
        // Retain one tap frame only. Re-detect and unproject using this same frame.
        autoDetectQueue.async { [weak self] in
            let rims = visualRims(frame.capturedImage, size: size, display: display)
            let ranked = rims.map { ($0, $0.difference(from: old)) }.sorted { $0.1 < $1.1 }
            let match = ranked.first.flatMap { best -> VisualRim? in
                guard best.1 < 0.22, ranked.count == 1 || ranked[1].1 - best.1 > 0.035 else { return nil }
                return best.0
            }
            let circle = match.flatMap { measureSelectedRim($0, frame: frame, size: size, display: display) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.model.rimGeneration == generation else { return }
                self.model.measuringRim = false
                if let circle {
                    self.model.lockMeasuredRim(circle)
                } else {
                    self.model.updateCircleDebug(match == nil ? "轮廓已变化，请重新点选" : "深度不足，请换个角度再试")
                }
            }
        }
    }

    init(model: ARMeasureModel) {
        self.model = model
    }

    // MARK: 每帧

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard let arView else { return }
        let viewSize = arView.bounds.size
        if viewSize != .zero, model.viewSize != viewSize {
            model.viewSize = viewSize
        }
        guard viewSize != .zero else { return }

        let camera = frame.camera
        guard case .normal = camera.trackingState else {
            if !model.visualRims.isEmpty || model.measuringRim { model.resetRimPreview() }
            model.clearReticle()
            updateLabelOverlays(arView: arView)
            updateProtractorDiscs(arView: arView)
            return
        }
        if model.mode == .circle && !model.circleManualMode {
            let orientation = arView.window?.windowScene?.interfaceOrientation ?? .portrait
            scanRims(frame, view: arView, orientation: orientation)
            updateLabelOverlays(arView: arView)
            if model.sceneVersion != lastBuiltSceneVersion {
                rebuildScene(arView: arView)
                lastBuiltSceneVersion = model.sceneVersion
            }
            return
        }
        let cameraTransform = camera.transform
        let cameraPosition = SIMD3<Float>(cameraTransform.columns.3.x, cameraTransform.columns.3.y, cameraTransform.columns.3.z)
        let screenPoint = model.currentReticleScreenPoint()

        // Use the same viewport point for the LiDAR sample and the raycast.
        let orientation = arView.window?.windowScene?.interfaceOrientation ?? .portrait
        let displayTransform = frame.displayTransform(for: orientation, viewportSize: viewSize)
        var depthPoint: ArPoint?
        var depthZ: Float?
        var depthNormal: ArPoint?
        if let depthData = frame.sceneDepth {
            let depthMap = depthData.depthMap
            let depthSize = CGSize(
                width: CVPixelBufferGetWidth(depthMap),
                height: CVPixelBufferGetHeight(depthMap)
            )
            if let pixel = reticleDepthPixel(
                screenPoint: screenPoint, viewportSize: viewSize,
                displayTransform: displayTransform, depthSize: depthSize
            ) {
                let x = Int(pixel.x.rounded())
                let y = Int(pixel.y.rounded())
                if let depth = depthSample(x: x, y: y, depthData: depthData) {
                    let intrinsics = scaledDepthIntrinsics(
                        cameraIntrinsics: camera.intrinsics,
                        imageSize: camera.imageResolution,
                        depthSize: depthSize
                    )
                    depthZ = depth
                    if let surface = checkedReticleSurface(
                        data: depthData, image: frame.capturedImage, pixel: pixel,
                        center: depth, intrinsics: intrinsics, transform: cameraTransform
                    ) {
                        depthPoint = unprojectDepthPoint(
                            pixelX: Float(pixel.x), pixelY: Float(pixel.y), depth: surface.depth,
                            intrinsics: intrinsics, cameraTransform: cameraTransform
                        )
                        depthNormal = surface.normal
                    }
                }
            }
        }

        // --- 平面命中：只取已检测平面的实际几何；估算平面另取做后备 ---
        let geometryHits = arView.raycast(from: screenPoint, allowing: .existingPlaneGeometry, alignment: .any)
            .map(hitCandidate(type: .existingPlaneGeometry, cameraPosition: cameraPosition))
        let estimatedHits = arView.raycast(from: screenPoint, allowing: .estimatedPlane, alignment: .any)
            .map(hitCandidate(type: .estimatedPlane, cameraPosition: cameraPosition))

        // Resolve the measured point and project it in the shared camera viewport.
        // 端点吸附（构建 31）：吸附目标只剩用户自己标过的点，系统不再
        // 自动找点；特征点 / 画面角点不再喂进来。
        let plane = selectPlaceableHit(geometryHits)
        model.resolveReticle(
            depthPoint: depthPoint,
            depthZ: depthZ,
            depthNormal: depthNormal,
            geometryHits: geometryHits,
            estimatedHits: estimatedHits,
            cameraPosition: cameraPosition,
            cameraTransform: cameraTransform,
            project: { arView.project($0) }
        )

        // --- 图形门控：准星停留在某条线段上时，才展示含该线段的图形 ---
        // nearSegment 在下面自动识别的门控里复用：准星附近有已量线段时，
        // 只展示 L/U 形补边，不展示自动识别的矩形/圆形，两边互不干扰。
        // 注意：这里直接读 model 的 segments 列表做点到线段距离，不经过
        // measurement（Model 内部的 findSegmentNear 只对 coordinator
        // 暴露 segments）。
        let nearSegment: ArSegment? = model.reticle.flatMap { nearestSegment(to: $0.position, in: model.segments) }
        model.updateActiveShapes(nearSegment: nearSegment)

        // --- 自动识别：矩形 / 圆形（Vision + 激光雷达深度）---
        updateAutoRectangleDetection(
            frame: frame, arView: arView,
            orientation: orientation, displayTransform: displayTransform,
            plane: plane
        )
        updateAutoCircleDetection(
            frame: frame, arView: arView, displayTransform: displayTransform
        )
        evaluateAutoDetection(arView: arView, now: frame.timestamp, shapesActive: nearSegment != nil)

        // --- 点位锚点同步（构建 36）：先把 ARKit 修正后的点位回填，
        // 标签/虚线/小球这一帧就用修正后的位置 ---
        syncPointAnchors(session: session)

        // --- 标签投影：每段中点距离、待定段实时距离、图形中心面积 ---
        updateLabelOverlays(arView: arView)

        // --- 量角器圆盘投影（构建 28）：顶点处半圆盘 + 刻度 + 弧 + 度数 ---
        updateProtractorDiscs(arView: arView)

        // --- 实体同步：线段（白）/ 补边（琥珀）/ 待定点（琥珀球）---
        if model.sceneVersion != lastBuiltSceneVersion {
            rebuildScene(arView: arView)
            lastBuiltSceneVersion = model.sceneVersion
        }
    }

    /// 点位锚点同步（构建 36）：model 里每个已放的点对应一个
    /// ARAnchor。新点加锚、撤销/擦除/清空后撤锚；ARKit 修正锚点
    /// 位置超过 1 毫米时回填 model，虚线/标签/小球一起跟上，
    /// 点钉在真实表面上不随跟踪修正滑动。
    private func syncPointAnchors(session: ARSession) {
        let slots = model.anchorSlots
        let desiredKeys = Set(slots.map(\.key))
        for (key, anchor) in pointAnchors where !desiredKeys.contains(key) {
            session.remove(anchor: anchor)
            pointAnchors[key] = nil
        }
        for slot in slots {
            if let anchor = pointAnchors[slot.key] {
                let column = anchor.transform.columns.3
                let corrected = ArPoint(column.x, column.y, column.z)
                if corrected.distance(to: slot.position) > 0.001 {
                    model.applyAnchorPosition(key: slot.key, position: corrected)
                }
            } else {
                var transform = matrix_identity_float4x4
                transform.columns.3 = SIMD4<Float>(slot.position.x, slot.position.y, slot.position.z, 1)
                let anchor = ARAnchor(transform: transform)
                pointAnchors[slot.key] = anchor
                session.add(anchor: anchor)
            }
        }
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        model.clearReticle()
        model.setMessage("AR 会话出错，请返回重进")
    }

    func sessionWasInterrupted(_ session: ARSession) {
        model.clearReticle()
        model.setMessage("AR 会话被打断")
    }

    func sessionInterruptionEnded(_ session: ARSession) {
        model.clearMessage()
    }

    // MARK: 自动识别：矩形（Vision）+ 圆形（轮廓拟合）

    /// 矩形检测：每 0.10 秒扫一次画面（构建 18，目标 10Hz；in-flight
    /// 标志防重叠，处理跟不上时自动降速）。Vision 检出的矩形角点先用激光
    /// 雷达深度反投影（真表面点），拿不到深度退到已检测平面反投影
    /// （须在平面实测范围内）；都没拿到角点作废。没激光雷达的设备
    /// 只有平面这一路，来源记在 candidate.source 里。
    private func updateAutoRectangleDetection(
        frame: ARFrame, arView: ARView,
        orientation: UIInterfaceOrientation, displayTransform: CGAffineTransform,
        plane: HitCandidate?
    ) {
        // 量角模式不跑自动识别（构建 33）：选点时不自动出现别的点。
        guard model.mode == .length, model.autoDetectSegments, !model.isEraseMode,
              !rectangleDetectionInFlight,
              frame.timestamp >= nextRectangleDetectionTime else { return }
        rectangleDetectionInFlight = true
        nextRectangleDetectionTime = frame.timestamp + 0.10
        let pixels = frame.capturedImage
        let camera = frame.camera
        let depthData = frame.sceneDepth
        let timestamp = frame.timestamp
        let size = arView.bounds.size
        autoDetectQueue.async { [weak self] in
            guard let self else { return }
            let request = VNDetectRectanglesRequest()
            request.minimumConfidence = 0.65
            request.maximumObservations = 8
            request.minimumSize = 0.08
            try? VNImageRequestHandler(cvPixelBuffer: pixels, orientation: .up).perform([request])
            var candidates: [AutoRectangleCandidate] = []
            for observation in request.results ?? [] {
                let normalized = [observation.topLeft, observation.topRight, observation.bottomRight, observation.bottomLeft]
                var corners: [ArPoint] = []
                var allDepth = true
                var valid = true
                for corner in normalized {
                    let view = CGPoint(x: corner.x, y: 1 - corner.y).applying(displayTransform)
                    let screen = CGPoint(x: view.x * size.width, y: view.y * size.height)
                    guard let resolved = resolveSurfacePoint(
                        screenPoint: screen, viewSize: size, displayTransform: displayTransform,
                        depthData: depthData, camera: camera, plane: plane, orientation: orientation
                    ) else { valid = false; break }
                    if resolved.source != .depth { allDepth = false }
                    corners.append(resolved.point)
                }
                guard valid, corners.count == 4 else { continue }
                candidates.append(AutoRectangleCandidate(corners: corners, source: allDepth ? .depth : .plane))
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.rectangleDetectionInFlight = false
                self.rectangleCandidates = candidates
                self.rectangleCandidatesAt = timestamp
            }
        }
    }

    /// 圆形检测：每 0.10 秒扫一次画面（构建 18，目标 10Hz；in-flight
    /// 标志防重叠，轮廓检测较重、处理跟不上时自动降速）。Vision 没有圆形检测，用
    /// VNDetectContoursRequest 找轮廓再最小二乘拟圆（model 层纯函数）；
    /// 深浅两种极性轮流扫（一次深色在浅色上，下一次浅色在深色上），
    /// 两种颜色的圆都能认。圆心 + 4 个圆周点取三维点的方式与矩形
    /// 角点相同（深度优先，平面后备）。
    private func updateAutoCircleDetection(
        frame: ARFrame, arView: ARView, displayTransform: CGAffineTransform
    ) {
        guard model.mode == .length || model.mode == .circle,
              model.mode == .circle || model.autoDetectSegments, !model.isEraseMode,
              !model.circleLocked, !model.circleManualMode, !circleDetectionInFlight,
              frame.timestamp >= nextCircleDetectionTime,
              let depthData = frame.sceneDepth else { return }
        circleDetectionInFlight = true
        nextCircleDetectionTime = frame.timestamp + 0.10
        let pixels = frame.capturedImage
        let camera = frame.camera
        let timestamp = frame.timestamp
        let size = arView.bounds.size
        let map = depthData.depthMap
        let depthSize = CGSize(width: CVPixelBufferGetWidth(map), height: CVPixelBufferGetHeight(map))
        let intrinsics = scaledDepthIntrinsics(
            cameraIntrinsics: camera.intrinsics, imageSize: camera.imageResolution, depthSize: depthSize
        )
        let cameraTransform = camera.transform
        autoDetectQueue.async { [weak self] in
            var candidates: [DetectedCircle] = []
            var contourCount = 0
            for polarity in [true, false] {
                let request = VNDetectContoursRequest()
                request.detectsDarkOnLight = polarity
                try? VNImageRequestHandler(cvPixelBuffer: pixels, orientation: .up).perform([request])
                guard let observation = request.results?.first else { continue }

                func collect(_ contour: VNContour) {
                    contour.childContours.forEach(collect)
                    let rawPoints = contour.normalizedPoints
                    guard rawPoints.count >= 12 else { return }
                    let count = min(rawPoints.count, 64)
                    let screenPoints = (0..<count).map { index -> CGPoint in
                        let point = rawPoints[index * rawPoints.count / count]
                        let view = CGPoint(x: CGFloat(point.x), y: 1 - CGFloat(point.y)).applying(displayTransform)
                        return CGPoint(x: view.x * size.width, y: view.y * size.height)
                    }
                    guard let fit = fitCircle2D(points: screenPoints),
                          isValidCircleFit(fit, points: screenPoints) else { return }
                    contourCount += 1

                    // 只沿轮廓取深度，杯口和盆口中间的深度落在另一层表面。
                    let sampleCount = min(count, 32)
                    let rimPoints = (0..<sampleCount).compactMap { index -> ArPoint? in
                        let screenPoint = screenPoints[index * count / sampleCount]
                        guard let pixel = reticleDepthPixel(
                            screenPoint: screenPoint, viewportSize: size,
                            displayTransform: displayTransform, depthSize: depthSize
                        ), let depth = depthSample(x: Int(pixel.x.rounded()), y: Int(pixel.y.rounded()), depthData: depthData),
                           depth >= 0.05, depth <= 5 else { return nil }
                        return unprojectDepthPoint(
                            pixelX: Float(pixel.x), pixelY: Float(pixel.y), depth: depth,
                            intrinsics: intrinsics, cameraTransform: cameraTransform
                        )
                    }
                    guard let measured = measureCircle3D(rimPoints: rimPoints) else { return }
                    candidates.append(DetectedCircle(
                        center: measured.center, radius: measured.radius, normal: measured.normal, source: .depth
                    ))
                }

                observation.topLevelContours.forEach(collect)
            }
            let measuredCircles = candidates
            let debugText = "轮廓 \(contourCount) 个 · 三维通过 \(measuredCircles.count) 个"
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.circleDetectionInFlight = false
                self.circleCandidates = measuredCircles
                self.circleCandidatesAt = timestamp
                if self.model.mode == .circle { self.model.updateCircleDebug(debugText) }
            }
        }
    }

    private func evaluateAutoDetection(arView: ARView, now: TimeInterval, shapesActive: Bool) {
        guard model.mode == .length || model.mode == .circle, model.mode == .circle || model.autoDetectSegments,
              !model.isEraseMode, !shapesActive else {
            model.updateAutoRectangle(nil, now: now)
            model.updateAutoCircle(nil, now: now)
            return
        }
        let target = model.mode == .circle ? model.currentReticleScreenPoint() : model.reticle?.screenPoint
        guard let target else {
            model.updateAutoRectangle(nil, now: now)
            model.updateAutoCircle(nil, now: now)
            return
        }
        var bestRect: AutoRectangleCandidate?
        var bestRectArea = CGFloat.greatestFiniteMagnitude
        if now - rectangleCandidatesAt < kAutoDetectCandidateFreshSeconds {
            for cand in rectangleCandidates {
                let screen = cand.corners.compactMap { arView.project($0) }
                guard screen.count == 4, pointInPolygon(target, screen) else { continue }
                let area = polygonArea(screen)
                if area < bestRectArea {
                    bestRectArea = area
                    bestRect = cand
                }
            }
        }
        model.updateAutoRectangle(bestRect, now: now)

        var bestCircle: DetectedCircle?
        var bestCircleArea: CGFloat = 0
        if !model.circleLocked, !model.circleManualMode,
           now - circleCandidatesAt < kAutoDetectCandidateFreshSeconds {
            for candidate in circleCandidates {
                let rim = candidate.rimVertices(count: 16)
                let screen = rim.compactMap { arView.project($0) }
                guard screen.count == rim.count, pointInPolygon(target, screen) else { continue }
                let area = polygonArea(screen)
                // 圆测量优先选套叠的外圈；AR 尺仍优先选小圈。
                guard bestCircle == nil || (model.mode == .circle ? area > bestCircleArea : area < bestCircleArea)
                else { continue }
                bestCircleArea = area
                bestCircle = candidate
            }
        }
        model.updateAutoCircle(bestCircle, now: now)
    }

    // MARK: 命中转换

    private func hitCandidate(type: HitType, cameraPosition: SIMD3<Float>) -> (ARRaycastResult) -> HitCandidate {
        { result in
            let transform = result.worldTransform
            let position = SIMD3<Float>(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z)
            let normal = SIMD3<Float>(transform.columns.1.x, transform.columns.1.y, transform.columns.1.z).normalized
            let planeAnchor = result.anchor as? ARPlaneAnchor
            return HitCandidate(
                type: type,
                position: position,
                normal: normal,
                planeId: planeAnchor?.identifier,
                distance: simd_length(position - cameraPosition),
                planeCenter: planeAnchor.map { SIMD3<Float>($0.center.x, $0.center.y, $0.center.z) },
                planeExtent: planeAnchor.map { SIMD3<Float>($0.extent.x, $0.extent.y, $0.extent.z) },
                planeTransform: planeAnchor?.transform
            )
        }
    }

    private func nearestSegment(to point: ArPoint, in segments: [ArSegment]) -> ArSegment? {
        var nearest: ArSegment?
        var nearestDist = kErasePickRadiusMeters
        for s in segments {
            let d = pointToSegmentDistance(point, s)
            if d < nearestDist {
                nearestDist = d
                nearest = s
            }
        }
        return nearest
    }

    // MARK: 标签投影

    private func updateLabelOverlays(arView: ARView) {
        // 屏幕上线段的虚线（黄色细虚线，View 按它画）+ 药丸标签。
        // 构建 32：端点出屏幕/到镜头后面时贴边裁剪，线和标签照常显示
        // （此前 projectIfVisible 出界就返回 nil，整条线直接消失；
        // 用户：点跑屏幕外也要有线）。标签贴在裁剪后线段的中点。
        var lines: [SegmentLineOverlay] = []
        var overlays: [LabelOverlay] = []
        // 端点圆点与虚线同层同投影（构建 37），不再用 3D 小球，
        // 免得两路渲染差一帧、点和线端分开。
        var dots: [EndpointDotOverlay] = []
        for segment in model.segments {
            if let point = projectIfVisible(arView: arView, world: segment.from) {
                dots.append(EndpointDotOverlay(id: "seg-\(segment.id)-from", point: point, isPending: false))
            }
            if let point = projectIfVisible(arView: arView, world: segment.to) {
                dots.append(EndpointDotOverlay(id: "seg-\(segment.id)-to", point: point, isPending: false))
            }
            if let (from, to) = clippedScreenSegment(arView: arView, from: segment.from, to: segment.to) {
                lines.append(SegmentLineOverlay(id: "seg-\(segment.id)", from: from, to: to))
                overlays.append(LabelOverlay(
                    id: "seg-\(segment.id)",
                    text: formatArDistance(segment.meters, unit: model.unit),
                    point: clampedLabelPoint(
                        CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2),
                        in: arView.bounds
                    ),
                    tint: .white
                ))
            }
        }
        if let pending = model.pendingPoint, let reticle = model.reticle,
           let (from, to) = clippedScreenSegment(
               arView: arView, from: pending, to: reticle.position,
               toScreenPoint: reticle.screenPoint
           ) {
            lines.append(SegmentLineOverlay(id: "pending", from: from, to: to))
            overlays.append(LabelOverlay(
                id: "pending",
                text: formatArDistance(Double(pending.distance(to: reticle.position)), unit: model.unit),
                point: clampedLabelPoint(
                    CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2),
                    in: arView.bounds
                ),
                tint: .white
            ))
        }
        if let pending = model.pendingPoint,
           let point = projectIfVisible(arView: arView, world: pending) {
            dots.append(EndpointDotOverlay(id: "pending", point: point, isPending: true))
        }
        model.setSegmentLines(lines)
        model.setEndpointDots(dots)
        for shape in model.activeShapes {
            if let point = projectIfVisible(arView: arView, world: shape.center) {
                overlays.append(LabelOverlay(
                    id: "shape-\(shape.id)",
                    text: "\(shape.kind.label) \(formatArArea(shape.areaSquareMeters, unit: model.unit))",
                    point: point,
                    tint: .amber
                ))
            }
        }
        if model.mode != .laser, let rect = model.detectedRectangle {
            for i in rect.corners.indices {
                let from = rect.corners[i], to = rect.corners[(i + 1) % rect.corners.count]
                if let point = projectIfVisible(arView: arView, world: from.midpoint(to)) {
                    overlays.append(LabelOverlay(
                        id: "rect-side-\(i)",
                        text: formatArDistance(Double(from.distance(to: to)), unit: model.unit),
                        point: point,
                        tint: .cyan
                    ))
                }
            }
            if let point = projectIfVisible(arView: arView, world: rect.center) {
                overlays.append(LabelOverlay(
                    id: "rect-area",
                    text: "面积 \(formatArArea(rect.areaSquareMeters, unit: model.unit))",
                    point: point,
                    tint: .cyan
                ))
            }
        }
        if model.mode != .laser, let circle = model.detectedCircle {
            if let point = projectIfVisible(arView: arView, world: circle.center) {
                overlays.append(LabelOverlay(
                    id: "circle-diameter",
                    text: "直径 \(formatArDistance(Double(circle.diameterMeters), unit: model.unit)) · 周长 \(formatArDistance(circle.circumferenceMeters, unit: model.unit))",
                    point: point,
                    tint: .purple
                ))
            }
        }
        model.setLabelOverlays(overlays)
    }

    /// 世界点投影到屏幕；点在相机后方或屏幕外时返回 nil。
    private func projectIfVisible(arView: ARView, world: ArPoint) -> CGPoint? {
        guard let point = arView.project(world) else { return nil }
        let bounds = arView.bounds
        guard bounds.contains(point) else { return nil }
        return point
    }

    /// 3D 线段裁剪到屏幕内（构建 32）：端点出屏幕或到镜头后面时贴边
    /// 裁剪，屏幕内那一段照常画；整段在镜头后面/屏幕外返回 nil。
    /// toScreenPoint 非 nil 时（待定段连到准星），末端固定用它，
    /// 不投影 to，沿用原画法（线连到准星点）。
    private func clippedScreenSegment(
        arView: ARView, from: ArPoint, to: ArPoint, toScreenPoint: CGPoint? = nil
    ) -> (CGPoint, CGPoint)? {
        let bounds = arView.bounds
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        var a = from
        var b = to
        // 端点到镜头后面时，先在 3D 里裁到相机前方一小段处，
        // 否则投影会翻到对面或直接失败，整条线就没了。
        if let cameraTransform = arView.session.currentFrame?.camera.transform {
            let nearDepth: Float = 0.05
            let da = forwardDepth(a, cameraTransform: cameraTransform)
            let db = forwardDepth(b, cameraTransform: cameraTransform)
            if da < nearDepth, db < nearDepth { return nil }
            if da < nearDepth {
                a = a + (b - a) * ((nearDepth - da) / (db - da))
            } else if db < nearDepth {
                b = b + (a - b) * ((nearDepth - db) / (da - db))
            }
        }
        guard let pa = arView.project(a) else { return nil }
        let pb: CGPoint
        if let toScreenPoint {
            pb = toScreenPoint
        } else {
            guard let projected = arView.project(b) else { return nil }
            pb = projected
        }
        return clipSegmentToRect(pa, pb, rect: bounds)
    }

    /// 药丸标签位置钳制在屏幕内（留出药丸半宽/半高），贴边时不被裁掉。
    private func clampedLabelPoint(_ point: CGPoint, in bounds: CGRect) -> CGPoint {
        let inset = bounds.insetBy(dx: 44, dy: 18)
        guard !inset.isEmpty else { return point }
        return CGPoint(
            x: min(max(point.x, inset.minX), inset.maxX),
            y: min(max(point.y, inset.minY), inset.maxY)
        )
    }

    // MARK: 量角器圆盘（构建 28）

    /// 每帧把角度投影成圆盘叠加层：盘心 = 顶点，零刻度沿第一条边，
    /// 半圆弧 0~180°、刻度每 10°、每 30° 标数字；盘半径按投影缩放到
    /// 屏幕约 110pt（直径 220pt）。两边近乎平行时只显示度数，不画盘。
    private func updateProtractorDiscs(arView: ARView) {
        // 长度模式不出圆盘：尺里只量长度。
        guard model.mode == .angle else {
            model.setProtractorDiscs([])
            return
        }
        var discs: [ProtractorDiscOverlay] = []
        var angles = model.angles
        if let live = model.liveAngle { angles.append(live) }
        for angle in angles {
            guard let center = projectIfVisible(arView: arView, world: angle.vertex) else { continue }
            // 度数位置：无盘时贴顶点；有盘时放角平分线方向、盘内 0.28r 处。
            var degreesPoint = center
            var rim: [CGPoint] = []
            var diameterStart: CGPoint?
            var diameterEnd: CGPoint?
            var ticks: [ProtractorTick] = []
            var arc: [CGPoint] = []
            if let basis = protractorBasis(vertex: angle.vertex, firstEnd: angle.firstEnd, secondEnd: angle.secondEnd) {
                // 盘半径（米）：先按 0.1m 在第一条边方向上投影量出屏幕每米点数，
                // 再缩放到 110pt 半径；夹在 3cm~50cm 之间。
                var radius: Float = 0.12
                if let probe = arView.project(angle.vertex + 0.1 * basis.u) {
                    let pxPerMeter = max(1, Double(center.distance(to: probe)) / 0.1)
                    radius = Float(min(0.5, max(0.03, 110 / pxPerMeter)))
                }
                let rimPoint: (Double) -> CGPoint? = { degrees in
                    arView.project(protractorCirclePoint(
                        vertex: angle.vertex, radius: radius, angleDegrees: degrees,
                        u: basis.u, v: basis.v
                    ))
                }
                // 半圆弧：0~180°，每 6° 一个点。
                for d in stride(from: 0.0, through: 180.0, by: 6) {
                    if let p = rimPoint(d) { rim.append(p) }
                }
                if rim.count >= 10 {
                    diameterStart = rim.first
                    diameterEnd = rim.last
                } else {
                    rim = []
                }
                // 刻度：每 10° 一根，盘缘向内缩；每 30° 标数字（盘内 0.70r 处）。
                if !rim.isEmpty {
                    for dInt in stride(from: 0, through: 180, by: 10) {
                        let d = Double(dInt)
                        let isMajor = dInt % 30 == 0
                        guard let outer = rimPoint(d),
                              let inner = arView.project(protractorCirclePoint(
                                  vertex: angle.vertex, radius: radius * (isMajor ? 0.85 : 0.92),
                                  angleDegrees: d, u: basis.u, v: basis.v
                              )) else { continue }
                        var label: String?
                        var labelPoint = outer
                        if isMajor,
                           let lp = arView.project(protractorCirclePoint(
                               vertex: angle.vertex, radius: radius * 0.70,
                               angleDegrees: d, u: basis.u, v: basis.v
                           )) {
                            label = "\(dInt)"
                            labelPoint = lp
                        }
                        ticks.append(ProtractorTick(outer: outer, inner: inner, label: label, labelPoint: labelPoint))
                    }
                    // 两边之间的弧：0~θ2，半径 0.45r。
                    let step = max(2, basis.degrees / 20)
                    for d in stride(from: 0.0, through: basis.degrees, by: step) {
                        if let p = arView.project(protractorCirclePoint(
                            vertex: angle.vertex, radius: radius * 0.45,
                            angleDegrees: d, u: basis.u, v: basis.v
                        )) {
                            arc.append(p)
                        }
                    }
                    if let p = arView.project(protractorCirclePoint(
                        vertex: angle.vertex, radius: radius * 0.28,
                        angleDegrees: basis.degrees / 2, u: basis.u, v: basis.v
                    )) {
                        degreesPoint = p
                    }
                }
            }
            discs.append(ProtractorDiscOverlay(
                id: angle.id, center: center, rim: rim,
                diameterStart: diameterStart, diameterEnd: diameterEnd,
                ticks: ticks, arc: arc,
                degreesText: formatArAngle(angle.degrees), degreesPoint: degreesPoint
            ))
        }
        model.setProtractorDiscs(discs)
    }

    // MARK: RealityKit 实体

    private func rebuildScene(arView: ARView) {
        if rootAnchor == nil {
            let anchor = AnchorEntity(world: SIMD3<Float>(0, 0, 0))
            arView.scene.addAnchor(anchor)
            rootAnchor = anchor
        }
        guard let rootAnchor else { return }
        // 先拷一份再删：边遍历 children 边 removeFromParent 不安全。
        for child in Array(rootAnchor.children) {
            child.removeFromParent()
        }

        let amber = UnlitMaterial(color: UIColor(red: 0.95, green: 0.65, blue: 0.1, alpha: 1))
        // 自动识别的矩形（青）/ 圆形（紫），与用户白线、琥珀补边区分开。
        let cyan = UnlitMaterial(color: UIColor(red: 0.2, green: 0.75, blue: 1.0, alpha: 1))
        let purple = UnlitMaterial(color: UIColor(red: 0.65, green: 0.45, blue: 1.0, alpha: 1))

        // 用户线段与端点圆点都画在 SwiftUI 覆盖层（构建 37）：
        // 虚线黄色细虚线、端点圆点同层同坐标。3D 里只留补边与
        // 自动识别图形。此前端点是 3D 小球，与 2D 虚线差一帧，
        // 手机一动黄点就和线端分开。
        for shape in model.activeShapes {
            for edge in shape.missingEdges {
                rootAnchor.addChild(lineEntity(from: edge.from, to: edge.to, material: amber))
            }
        }
        if model.mode != .laser, let rect = model.detectedRectangle {
            for i in rect.corners.indices {
                rootAnchor.addChild(lineEntity(
                    from: rect.corners[i], to: rect.corners[(i + 1) % rect.corners.count], material: cyan
                ))
            }
            for corner in rect.corners {
                rootAnchor.addChild(sphereEntity(at: corner, radius: 0.005, material: cyan))
            }
        }
        if model.mode != .laser, let circle = model.detectedCircle {
            // 圆环用 48 段细线逼近；直径线穿过圆心，便于一眼看出直径。
            let rim = circle.rimVertices(count: 48)
            for index in rim.indices {
                let next = rim[(index + 1) % rim.count]
                rootAnchor.addChild(lineEntity(from: rim[index], to: next, material: purple))
            }
            rootAnchor.addChild(lineEntity(
                from: rim[0], to: rim[rim.count / 2], material: purple
            ))
            rootAnchor.addChild(sphereEntity(at: circle.center, radius: 0.006, material: purple))
        }
    }

    /// 两点之间的细长方体（长边沿 X 轴摆向两点连线方向）。
    private func lineEntity(from: ArPoint, to: ArPoint, material: UnlitMaterial) -> ModelEntity {
        let direction = to - from
        let length = simd_length(direction)
        let entity = ModelEntity(
            mesh: .generateBox(size: SIMD3<Float>(max(length, 0.001), 0.005, 0.005)),
            materials: [material]
        )
        entity.position = from.midpoint(to)
        if length > 1e-6 {
            entity.orientation = simd_quatf(from: SIMD3<Float>(1, 0, 0), to: direction.normalized)
        }
        return entity
    }

    private func sphereEntity(at position: ArPoint, radius: Float, material: UnlitMaterial) -> ModelEntity {
        let entity = ModelEntity(mesh: .generateSphere(radius: radius), materials: [material])
        entity.position = position
        return entity
    }

    // MARK: 快门拍照（构建 31）

    /// 快门：把当前带测量的 AR 画面存到相册。ARView 快照只含相机画面
    /// 与 3D 实体（端点小球），屏幕上的黄色虚线与药丸标签是 SwiftUI
    /// 覆盖层，不在快照里——按同一份屏幕坐标用 CoreGraphics 补画上去。
    /// snapshot 是异步回调（iOS 17 的 RealityKit 没有同步返回 UIImage 的版本）。
    func capturePhoto() {
        guard let arView else {
            model.setMessage("拍照失败，再试一次")
            return
        }
        arView.snapshot(saveToHDR: false) { [weak self] image in
            guard let self, let image else {
                self?.model.setMessage("拍照失败，再试一次")
                return
            }
            let finalImage = self.drawMeasurementOverlay(on: image)
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAsset(from: finalImage)
            }) { [weak self] success, _ in
                DispatchQueue.main.async {
                    self?.model.setMessage(success ? "已保存到相册" : "保存失败")
                }
            }
        }
    }

    private func drawMeasurementOverlay(on image: UIImage) -> UIImage {
        let size = image.size
        let scale = model.viewSize.width > 0 ? size.width / model.viewSize.width : 1
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
            let cg = UIGraphicsGetCurrentContext()
            guard let cg else { return }
            // 黄色细虚线：与屏幕覆盖层同一份端点坐标。
            cg.setStrokeColor(UIColor.yellow.cgColor)
            cg.setLineWidth(2 * scale)
            cg.setLineDash(phase: 0, lengths: [7 * scale, 5 * scale])
            cg.setLineCap(.round)
            for line in model.segmentLines {
                cg.move(to: CGPoint(x: line.from.x * scale, y: line.from.y * scale))
                cg.addLine(to: CGPoint(x: line.to.x * scale, y: line.to.y * scale))
                cg.strokePath()
            }
            cg.setLineDash(phase: 0, lengths: [])
            // 端点圆点：与屏幕覆盖层同一份坐标（构建 37）。
            for dot in model.endpointDots {
                let radius = (dot.isPending ? 7 : 5) * scale
                cg.setFillColor(dot.isPending
                    ? UIColor(red: 0.95, green: 0.65, blue: 0.1, alpha: 1).cgColor
                    : UIColor.white.cgColor)
                cg.fillEllipse(in: CGRect(
                    x: dot.point.x * scale - radius,
                    y: dot.point.y * scale - radius,
                    width: radius * 2, height: radius * 2
                ))
            }
            // 药丸标签：白底黑字（用户线段）/ 深底彩字（补边与自动识别）。
            for overlay in model.labelOverlays {
                drawPillLabel(
                    context: cg, text: overlay.text, at: overlay.point, scale: scale,
                    light: overlay.tint == .white, textColor: labelUIColor(for: overlay.tint)
                )
            }
            // 量角器度数：黄字深底药丸。
            for disc in model.protractorDiscs {
                drawPillLabel(
                    context: cg, text: disc.degreesText, at: disc.degreesPoint, scale: scale,
                    light: false, textColor: .yellow
                )
            }
        }
    }

    /// 标签颜色（拍照补画用，与 View 的 labelColor 同口径）。
    private func labelUIColor(for tint: LabelTint) -> UIColor {
        switch tint {
        case .white: return .white
        case .amber: return UIColor(red: 0.95, green: 0.65, blue: 0.1, alpha: 1)
        case .cyan: return UIColor(red: 0.35, green: 0.85, blue: 1.0, alpha: 1)
        case .purple: return UIColor(red: 0.8, green: 0.6, blue: 1.0, alpha: 1)
        }
    }

    /// 在照片上画一个药丸标签（圆角矩形底 + 文字），中心在 at（视图点数）。
    private func drawPillLabel(context: CGContext, text: String, at point: CGPoint, scale: CGFloat, light: Bool, textColor: UIColor) {
        let font = UIFont.systemFont(ofSize: 13 * scale, weight: .semibold)
        let textSize = (text as NSString).size(withAttributes: [.font: font])
        let padX: CGFloat = 8 * scale
        let padY: CGFloat = 4 * scale
        let center = CGPoint(x: point.x * scale, y: point.y * scale)
        let rect = CGRect(
            x: center.x - (textSize.width / 2 + padX),
            y: center.y - (textSize.height / 2 + padY),
            width: textSize.width + padX * 2,
            height: textSize.height + padY * 2
        )
        let path = UIBezierPath(roundedRect: rect, cornerRadius: rect.height / 2)
        (light ? UIColor.white.withAlphaComponent(0.92) : UIColor.black.withAlphaComponent(0.55)).setFill()
        path.fill()
        let color = light ? UIColor.black : textColor
        (text as NSString).draw(
            in: CGRect(x: rect.minX + padX, y: rect.minY + padY, width: textSize.width, height: textSize.height),
            withAttributes: [.font: font, .foregroundColor: color]
        )
    }
}

private struct RimOverlay: View {
    let rims: [VisualRim]
    let select: (VisualRim) -> Void

    var body: some View {
        Canvas { context, _ in
            for rim in rims {
                var path = Path()
                path.addLines(rim.points)
                path.closeSubpath()
                context.stroke(path, with: .color(.yellow), lineWidth: 2)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { point in
            var best: VisualRim?
            var distance = CGFloat.greatestFiniteMagnitude
            for rim in rims {
                let d = rim.points.map { hypot($0.x-point.x, $0.y-point.y) }.min() ?? .infinity
                if d < distance && (d <= 14 || rim.contains(point)) {
                    best = rim
                    distance = d
                }
            }
            if let best { select(best) }
        }
    }
}
