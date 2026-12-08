import Accelerate
import ARKit
import CoreVideo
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
    @StateObject private var model = ARMeasureModel()
    @State private var showSettings = false

    var body: some View {
        ZStack {
            ZStack {
                ARViewContainer(model: model)

                // 圆盘准星（2D 椭圆覆盖层）：白色圈始终画在瞄准目标
                // （屏幕中心 + 拖动偏移）上，不动；吸附点另画绿点。
                // 构建 25：以前圆盘会跟着吸附点跑、还变黄，用户分不清
                // 瞄的是哪、吸的是哪；现在白圈是瞄准位置，绿点是吸附位置。
                if let reticle = model.reticle {
                    Ellipse()
                        .stroke(.white, lineWidth: 3)
                        .frame(width: 72, height: max(72 * CGFloat(reticle.discRatio), 4))
                        .position(model.currentReticleScreenPoint())
                    if reticle.snapKind != .none {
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

                // 视觉识别调试（设置里开）：检出的直线青色、候选交点黄色、
                // 已锁定点绿色圈。哪一环出问题一眼能看出来。
                if model.visualDebugEnabled {
                    ForEach(model.debugLines.indices, id: \.self) { index in
                        let line = model.debugLines[index]
                        Path { path in
                            path.move(to: line.from)
                            path.addLine(to: line.to)
                        }
                        .stroke(.cyan, lineWidth: 2)
                        // 端点小点（构建 26）：短线段也看得见，不会只剩一条线。
                        Circle()
                            .fill(.cyan)
                            .frame(width: 5, height: 5)
                            .position(line.from)
                        Circle()
                            .fill(.cyan)
                            .frame(width: 5, height: 5)
                            .position(line.to)
                    }
                    ForEach(model.debugIntersections.indices, id: \.self) { index in
                        Circle()
                            .fill(.yellow)
                            .frame(width: 8, height: 8)
                            .position(model.debugIntersections[index])
                    }
                    if let locked = model.lockedSnapScreenPoint {
                        Circle()
                            .stroke(.green, lineWidth: 2)
                            .frame(width: 18, height: 18)
                            .position(locked)
                    }
                }

                if let edge = model.detectedEdge {
                    Path { path in
                        path.move(to: edge.screenStart)
                        path.addLine(to: edge.screenEnd)
                    }
                    .stroke(.yellow, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                }

                // 距离 / 面积标签（3D 点投影到屏幕的 SwiftUI 覆盖层）。
                ForEach(model.labelOverlays) { overlay in
                    Text(overlay.text)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(labelColor(for: overlay.tint))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.55), in: Capsule())
                        .position(overlay.point)
                }

                // 量角器圆盘（构建 28）：半圆盘 + 刻度 + 两边之间的弧 + 度数。
                // 盘贴在两条边张成的平面上，零刻度沿第一条边。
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
            .ignoresSafeArea()
            .allowsHitTesting(false)

            VStack {
                // 顶部：提示 / 落点来源。
                VStack(spacing: 4) {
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
                    if model.visualDebugEnabled {
                        Text("圈内直线 \(model.debugLinesInCircle) · 交点 \(model.debugIntersections.count) · 锁定 \(model.lockedSnap == nil ? "否" : "是")（检出 \(model.debugLines.count) 条）")
                            .font(.system(size: 11))
                            .foregroundStyle(.cyan)
                    }
                }
                .padding(.top, 8)

                Spacer()

                // 底部控制。
                VStack(spacing: 12) {
                    if let shape = model.activeShapes.first {
                        Text("\(shape.kind.label) · 面积 \(formatArArea(shape.areaSquareMeters, unit: model.unit))")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color(red: 0.95, green: 0.65, blue: 0.1))
                    }
                    if let rect = model.detectedRectangle {
                        Text("矩形 \(formatArDistance(Double(rect.longSideMeters), unit: model.unit)) × \(formatArDistance(Double(rect.shortSideMeters), unit: model.unit)) · 面积 \(formatArArea(rect.areaSquareMeters, unit: model.unit))")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color(red: 0.35, green: 0.85, blue: 1.0))
                    }
                    if let circle = model.detectedCircle {
                        Text("圆形 直径 \(formatArDistance(Double(circle.diameterMeters), unit: model.unit)) · 面积 \(formatArArea(circle.areaSquareMeters, unit: model.unit))")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color(red: 0.8, green: 0.6, blue: 1.0))
                    }
                    Text("本段 \(currentSegmentText) · 共 \(formatArDistance(model.totalMeters, unit: model.unit))")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.55), in: Capsule())

                    if let edge = model.detectedEdge {
                        Button {
                            model.selectDetectedEdge()
                        } label: {
                            VStack(spacing: 2) {
                                Text("选取此线段")
                                Text(formatArDistance(edge.meters, unit: model.unit))
                                    .font(.caption.monospacedDigit())
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    HStack(spacing: 20) {
                        Picker("单位", selection: $model.unit) {
                            Text("厘米").tag(RulerUnit.cm)
                            Text("英寸").tag(RulerUnit.inch)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 130)

                        Button {
                            model.undo()
                        } label: {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 18))
                        }
                        .disabled(!hasPendingPoint)
                        .buttonStyle(.bordered)

                        Button {
                            model.toggleEraseMode()
                        } label: {
                            Image(systemName: "eraser")
                                .font(.system(size: 18))
                        }
                        .buttonStyle(.bordered)
                        .tint(model.isEraseMode ? Color(red: 0.95, green: 0.65, blue: 0.1) : nil)

                        Button {
                            model.clearAll()
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 18))
                        }
                        .buttonStyle(.bordered)
                    }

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
                }
                .padding(.bottom, 16)
            }
        }
        .navigationTitle("AR 尺")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { showSettings = true } label: {
                    Image(systemName: "gearshape")
                }
            }
        }
        .sheet(isPresented: $showSettings) {
            ARMeasureSettingsView(model: model)
        }
        .onChange(of: model.reticle?.snapKind) { old, new in
            // 吸附震动：只在“没吸住变吸住”的瞬间轻震一次。
            if shouldVibrateOnSnapChange(wasSnapped: old != nil && old != SnapKind.none, isSnapped: new != nil && new != SnapKind.none) {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        }
    }

    private var hasPendingPoint: Bool {
        model.pendingPoint != nil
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

// MARK: - AR 尺设置（构建 19）

/// 右上角齿轮进来的设置页：两个开关，立即生效，存 UserDefaults。
private struct ARMeasureSettingsView: View {
    @ObservedObject var model: ARMeasureModel

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("自动吸附端点", isOn: $model.autoSnapEndpoints)
                    Toggle("自动识别线段", isOn: $model.autoDetectSegments)
                    Toggle("同一平面检查", isOn: $model.samePlaneCheck)
                    Toggle("视觉识别调试", isOn: $model.visualDebugEnabled)
                } footer: {
                    Text("开关立即生效，重启 App 后设置还在。")
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

// MARK: - ARView 容器

private struct ARViewContainer: UIViewRepresentable {
    let model: ARMeasureModel

    func makeCoordinator() -> ARCoordinator {
        ARCoordinator(model: model)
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
        uiView.session.delegate = nil
        uiView.session.pause()
    }
}

/// 亮度图下采样（Accelerate vImage）：取 capturedImage 的亮度面，缩到
/// 目标宽（保长宽比），返回像素数组。失败返回 nil。
/// 注意：调用方须在后台队列跑；像素缓冲只在函数内加锁，用完即解锁。
private func downscaledLuma(_ pixelBuffer: CVPixelBuffer, targetWidth: Int) -> (width: Int, height: Int, bytesPerRow: Int, bytes: [UInt8])? {
    guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else { return nil }
    let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
    let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
    let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
    guard width > 0, height > 0 else { return nil }
    let dstWidth = targetWidth
    let dstHeight = max(1, Int((CGFloat(height) * CGFloat(targetWidth) / CGFloat(width)).rounded()))
    var src = vImage_Buffer(data: base, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: bytesPerRow)
    var dstBytes = [UInt8](repeating: 0, count: dstWidth * dstHeight)
    let result = dstBytes.withUnsafeMutableBytes { dstPtr in
        var dst = vImage_Buffer(data: dstPtr.baseAddress!, height: vImagePixelCount(dstHeight), width: vImagePixelCount(dstWidth), rowBytes: dstWidth)
        return vImageScale_Planar8(&src, &dst, nil, vImage_Flags(kvImageNoFlags))
    }
    guard result == kvImageNoError else { return nil }
    return (dstWidth, dstHeight, dstWidth, dstBytes)
}

// MARK: - AR 会话协调器：每帧管线 + RealityKit 实体同步

private final class ARCoordinator: NSObject, ARSessionDelegate {
    weak var arView: ARView?
    let model: ARMeasureModel

    private var rootAnchor: AnchorEntity?
    private var lastBuiltSceneVersion = -1
    private let edgeDetectionQueue = DispatchQueue(label: "UniversalRuler.edgeDetection", qos: .userInitiated)
    private var edgeDetectionInFlight = false
    private var nextEdgeDetectionTime: TimeInterval = 0
    private var edgeFrameTime: TimeInterval = 0
    private var detectedEdges: [ArSegment] = []
    /// 画面角点（构建 17）：Vision 检出的边的端点与交点，与
    /// detectedEdges 同一批次、同 0.5 秒新鲜度。
    private var detectedCorners: [ArPoint] = []

    // 自动识别（矩形 / 圆形）：Vision 在后台队列跑，结果带时间戳存下来，
    // 每帧只取新鲜的（0.5 秒内）做准星包含判定 + 停留计时。
    private let autoDetectQueue = DispatchQueue(label: "UniversalRuler.autoDetect", qos: .userInitiated)
    private var rectangleDetectionInFlight = false
    private var nextRectangleDetectionTime: TimeInterval = 0
    private var circleDetectionInFlight = false
    private var nextCircleDetectionTime: TimeInterval = 0
    private var circleDarkOnLight = true
    private var rectangleCandidates: [AutoRectangleCandidate] = []
    private var rectangleCandidatesAt: TimeInterval = 0
    private var circleCandidates: [AutoCircleCandidate] = []
    private var circleCandidatesAt: TimeInterval = 0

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
            model.clearReticle()
            updateLabelOverlays(arView: arView)
            updateProtractorDiscs(arView: arView)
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
                    depthPoint = unprojectDepthPoint(
                        pixelX: Float(pixel.x), pixelY: Float(pixel.y), depth: depth,
                        intrinsics: intrinsics, cameraTransform: cameraTransform
                    )
                    depthNormal = depthSurfaceNormal(
                        depthMap: depthMap, intrinsics: intrinsics,
                        cameraTransform: cameraTransform, cameraPosition: cameraPosition,
                        sampleX: x, sampleY: y
                    )
                }
            }
        }

        // --- 平面命中：只取已检测平面的实际几何；估算平面另取做后备 ---
        let geometryHits = arView.raycast(from: screenPoint, allowing: .existingPlaneGeometry, alignment: .any)
            .map(hitCandidate(type: .existingPlaneGeometry, cameraPosition: cameraPosition))
        let estimatedHits = arView.raycast(from: screenPoint, allowing: .estimatedPlane, alignment: .any)
            .map(hitCandidate(type: .estimatedPlane, cameraPosition: cameraPosition))

        // Resolve the measured point and project it in the shared camera viewport.
        // 棱角吸附（构建 25）：ARKit 特征点 + 画面角点（Hough 检出的边的
        // 端点与交点，0.5 秒内新鲜）。构建 17 的画面角点曾要求与准星
        // 当前平面同一平面锚点——截图那面墙可能根本没有平面锚点，
        // 角点永远喂不进来；构建 25 起角点只认新鲜度，平面由反投影时
        // 准星所在放置面保证。
        let plane = selectPlaceableHit(geometryHits)
        let featurePoints = frame.rawFeaturePoints?.points ?? []
        let imageCornersFresh: [ArPoint] =
            frame.timestamp - edgeFrameTime < 0.5 ? detectedCorners : []
        model.resolveReticle(
            depthPoint: depthPoint,
            depthZ: depthZ,
            depthNormal: depthNormal,
            geometryHits: geometryHits,
            estimatedHits: estimatedHits,
            cameraPosition: cameraPosition,
            cameraTransform: cameraTransform,
            featurePoints: featurePoints,
            imageCorners: imageCornersFresh,
            project: { arView.project($0) }
        )

        updateLineDetection(
            frame: frame, arView: arView, target: screenPoint,
            orientation: orientation, displayTransform: displayTransform
        )
        updateDetectedEdgeSelection(frame: frame, arView: arView, target: screenPoint)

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
            frame: frame, arView: arView,
            orientation: orientation, displayTransform: displayTransform,
            plane: plane
        )
        evaluateAutoDetection(arView: arView, now: frame.timestamp, shapesActive: nearSegment != nil)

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

    /// 直线检测（构建 25）：霍夫/RANSAC 检直线，替代矩形识别做吸附主力。
    /// 每 1/15 秒扫一次画面（in-flight 标志防重叠，处理跟不上时自动降速，
    /// 不堵主线程）。流程：亮度图下采样（vImage）→ 以准星为中心裁一块区域
    /// （构建 26，只检白圈附近，区域外的线根本不检）→ Sobel 边缘 →
    /// RANSAC 拟合直线 → 2D 交点；反投影到准星所在放置面（准星位置 +
    /// 法线拼平面变换，不依赖 ARKit 平面锚点——截图那面墙可能根本没有
    /// 平面锚点，旧版要求准星与平面锚点 id 一致才跑检测，角点永远喂不进来）。
    /// 结果：3D 线段（砖缝中心线合并后）进 detectedEdges（“选取此线段”
    /// 与画面角点共用）；交点/端点/线上点进视觉候选；直线与交点进调试叠加。
    /// 检测只负责识别，不管显示——“选取此线段”药丸仍由 canDetectEdge 门控。
    private func updateLineDetection(
        frame: ARFrame, arView: ARView, target: CGPoint,
        orientation: UIInterfaceOrientation, displayTransform: CGAffineTransform
    ) {
        guard !model.isEraseMode,
              (model.autoSnapEndpoints || model.autoDetectSegments),
              let reticle = model.reticle,
              !edgeDetectionInFlight, frame.timestamp >= nextEdgeDetectionTime else { return }
        edgeDetectionInFlight = true
        nextEdgeDetectionTime = frame.timestamp + kSnapVisualIntervalSeconds
        let pixels = frame.capturedImage
        let camera = frame.camera
        let timestamp = frame.timestamp
        let size = arView.bounds.size
        let surfacePosition = reticle.position
        let surfaceNormal = reticle.normal
        edgeDetectionQueue.async { [weak self] in
            guard let gray = downscaledLuma(pixels, targetWidth: kSnapHoughDownscaleWidth) else {
                DispatchQueue.main.async { [weak self] in self?.edgeDetectionInFlight = false }
                return
            }
            // 构建 26：只检白圈附近——以准星为中心裁一块区域做检测，区域外
            // 的线根本不检（远处的门框、踢脚线不再占名额）。准星视图坐标 →
            // 图像归一化坐标（displayTransform 的逆）→ 下采样像素坐标。
            let normalizedTarget = CGPoint(x: target.x / size.width, y: target.y / size.height)
                .applying(displayTransform.inverted())
            let reticleImagePoint = CGPoint(
                x: normalizedTarget.x * CGFloat(gray.width),
                y: normalizedTarget.y * CGFloat(gray.height)
            )
            let cropRect = snapDetectionCropRect(imageWidth: gray.width, imageHeight: gray.height, reticleImagePoint: reticleImagePoint)
            let crop = cropLuma(bytes: gray.bytes, bytesPerRow: gray.bytesPerRow, rect: cropRect)
            let edgePoints = sobelEdgePoints(width: crop.width, height: crop.height, bytes: crop.bytes, bytesPerRow: crop.width)
            let seed = UInt64(Date().timeIntervalSince1970 * 1000) &+ 0x9E3779B97F4A7C15
            let cropLines = ransacLines(edgePoints: edgePoints, seed: seed)
            // 裁剪坐标 → 全图坐标：直线基准点平移裁剪原点，方向与 t 范围不变。
            let lines = cropLines.map { line in
                DetectedLine2D(
                    point: CGPoint(x: line.point.x + cropRect.minX, y: line.point.y + cropRect.minY),
                    direction: line.direction, inliers: line.inliers, tMin: line.tMin, tMax: line.tMax
                )
            }
            // 下采样像素坐标 → 视图坐标：先归一化（左上原点），再经
            // displayTransform（与矩形角点同一条转换链）→ 乘视图尺寸。
            // 方向经 displayTransform 的线性部分会转——起点终点都转过去
            // 再重建直线，方向自然就对了。
            func toView(_ p: CGPoint) -> CGPoint {
                let n = CGPoint(x: p.x / CGFloat(gray.width), y: p.y / CGFloat(gray.height)).applying(displayTransform)
                return CGPoint(x: n.x * size.width, y: n.y * size.height)
            }
            let viewLines: [DetectedLine2D] = lines.compactMap { line in
                let from = toView(line.start)
                let to = toView(line.end)
                let dx = to.x - from.x, dy = to.y - from.y
                let len = hypot(dx, dy)
                guard len > 1 else { return nil }
                return DetectedLine2D(point: from, direction: CGVector(dx: dx / len, dy: dy), inliers: line.inliers, tMin: 0, tMax: len)
            }
            let viewIntersections = lineIntersections(lines: viewLines, center: target, radius: kSnapVisualSearchRadiusPoints)
            let debugLines = viewLines.map { DebugLine(from: $0.start, to: $0.end) }
            DispatchQueue.main.async { [weak self] in
                guard let self, let arView = self.arView else { return }
                self.edgeDetectionInFlight = false
                self.edgeFrameTime = timestamp
                let transform = planeTransform(position: surfacePosition, normal: surfaceNormal)
                // 交点反投影到放置面：交点是两条连续直线的交叉点，不是轮廓端点。
                var candidates: [SnapCandidate] = []
                for (point, confidence) in viewIntersections {
                    guard let world = camera.unprojectPoint(
                        point, ontoPlane: transform,
                        orientation: orientation, viewportSize: size
                    ),
                    forwardDepth(world, cameraTransform: camera.transform) > 0,
                    world.distance(to: surfacePosition) <= 0.5 else { continue }
                    candidates.append(SnapCandidate(kind: .intersection, position: world, screenPoint: point, confidence: confidence))
                }
                // 线段反投影到放置面（≥2.5cm 才算一段）→ 砖缝中心线合并。
                let segments3D: [ArSegment] = viewLines.compactMap { line in
                    guard let from = camera.unprojectPoint(
                        line.start, ontoPlane: transform,
                        orientation: orientation, viewportSize: size
                    ),
                    let to = camera.unprojectPoint(
                        line.end, ontoPlane: transform,
                        orientation: orientation, viewportSize: size
                    ),
                    forwardDepth(from, cameraTransform: camera.transform) > 0,
                    forwardDepth(to, cameraTransform: camera.transform) > 0,
                    from.distance(to: to) >= 0.025,
                    from.distance(to: surfacePosition) <= 0.5,
                    to.distance(to: surfacePosition) <= 0.5 else { return nil }
                    return ArSegment(id: 0, from: from, to: to)
                }
                // 砖缝中心线（构建 18 保留）：同一条缝的两侧边合并成
                // 一条中心线，吸附和量长度都用中心线；单侧边保留。
                self.detectedEdges = mergeGroutCenterlines(segments3D)
                // 画面角点（P3）：边的端点 + 两条边的 3D 交点。边已反投影
                // 到放置面上，角点天然在面上；吸附时仍走同一套贴面校验。
                self.detectedCorners = imageCorners(from: self.detectedEdges)
                for corner in self.detectedCorners {
                    guard let screen = arView.project(corner) else { continue }
                    candidates.append(SnapCandidate(kind: .lineEndpoint, position: corner, screenPoint: screen, confidence: 0.6))
                }
                // 线上最近点（P4）：准星 3D 位置离哪条线最近、就取线上那点。
                if let reticle = self.model.reticle,
                   let nearest = self.detectedEdges.min(by: {
                       pointToSegmentDistance(reticle.position, $0) < pointToSegmentDistance(reticle.position, $1)
                   }) {
                    let d = pointToSegmentDistance(reticle.position, nearest)
                    if d <= 0.05 {
                        let from = nearest.from, to = nearest.to
                        let dir = to - from
                        let lenSq = simd_dot(dir, dir)
                        let t = lenSq > 1e-12 ? max(0, min(1, simd_dot(reticle.position - from, dir) / lenSq)) : 0
                        let nearestPoint = from + t * dir
                        if let screen = arView.project(nearestPoint) {
                            candidates.append(SnapCandidate(kind: .nearestOnLine, position: nearestPoint, screenPoint: screen, confidence: 0.5))
                        }
                    }
                }
                self.model.updateSnapCandidates(candidates)
                self.model.updateDebugOverlay(lines: debugLines, intersections: viewIntersections.map { $0.point })
            }
        }
    }

    /// “选取此线段”药丸选择（构建 25 从旧 updateEdgeSelection 拆出）：
    /// 新鲜的检出边里，准星 3D 位置 5cm 内、屏幕上 ≥24pt 的最近一段。
    private func updateDetectedEdgeSelection(
        frame: ARFrame, arView: ARView, target: CGPoint
    ) {
        guard model.canDetectEdge, let reticle = model.reticle,
              frame.timestamp - edgeFrameTime < 0.5 else {
            model.updateDetectedEdge(nil)
            return
        }
        var best: DetectedEdge?
        var bestDistance: CGFloat = 22
        for segment in detectedEdges {
            guard pointToSegmentDistance(reticle.position, segment) <= 0.05,
                  let from = projectIfVisible(arView: arView, world: segment.from),
                  let to = projectIfVisible(arView: arView, world: segment.to) else { continue }
            let dx = to.x - from.x
            let dy = to.y - from.y
            let squaredLength = dx * dx + dy * dy
            guard squaredLength >= 24 * 24 else { continue }
            let fraction = max(0, min(1, ((target.x - from.x) * dx + (target.y - from.y) * dy) / squaredLength))
            let distance = hypot(target.x - from.x - dx * fraction, target.y - from.y - dy * fraction)
            if distance < bestDistance {
                bestDistance = distance
                best = DetectedEdge(from: segment.from, to: segment.to, screenStart: from, screenEnd: to)
            }
        }
        model.updateDetectedEdge(best)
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
        guard !model.isEraseMode,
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
        frame: ARFrame, arView: ARView,
        orientation: UIInterfaceOrientation, displayTransform: CGAffineTransform,
        plane: HitCandidate?
    ) {
        guard !model.isEraseMode,
              !circleDetectionInFlight,
              frame.timestamp >= nextCircleDetectionTime else { return }
        circleDetectionInFlight = true
        nextCircleDetectionTime = frame.timestamp + 0.10
        let darkOnLight = circleDarkOnLight
        circleDarkOnLight.toggle()
        let pixels = frame.capturedImage
        let camera = frame.camera
        let depthData = frame.sceneDepth
        let timestamp = frame.timestamp
        let size = arView.bounds.size
        let cameraPosition = SIMD3<Float>(camera.transform.columns.3.x, camera.transform.columns.3.y, camera.transform.columns.3.z)
        autoDetectQueue.async { [weak self] in
            guard let self else { return }
            let request = VNDetectContoursRequest()
            request.detectsDarkOnLight = darkOnLight
            try? VNImageRequestHandler(cvPixelBuffer: pixels, orientation: .up).perform([request])
            var candidates: [AutoCircleCandidate] = []
            if let observation = request.results?.first {
                for contour in observation.topLevelContours {
                    let rawPoints = contour.normalizedPoints
                    guard rawPoints.count >= 16 else { continue }
                    // 降采样到 ≤64 点再拟合；拟合在屏幕点数里做（保长宽比，
                    // 归一化坐标 x、y 缩放不一致会把圆拟成椭圆）。
                    let stride = max(1, rawPoints.count / 64)
                    var screenPoints: [CGPoint] = []
                    var index = 0
                    while index < rawPoints.count {
                        let np = rawPoints[index]
                        let view = CGPoint(x: CGFloat(np.x), y: 1 - CGFloat(np.y)).applying(displayTransform)
                        screenPoints.append(CGPoint(x: view.x * size.width, y: view.y * size.height))
                        index += stride
                    }
                    guard let fit = fitCircle2D(points: screenPoints),
                          isValidCircleFit(fit, points: screenPoints) else { continue }
                    // 圆心 + 4 个圆周点（0°/90°/180°/270°）取三维点。
                    let angles: [CGFloat] = [0, .pi / 2, .pi, 3 * .pi / 2]
                    let screenSamples = [fit.center] + angles.map { angle in
                        CGPoint(x: fit.center.x + fit.radius * cos(angle),
                                y: fit.center.y + fit.radius * sin(angle))
                    }
                    var worldPoints: [ArPoint] = []
                    var allDepth = true
                    var valid = true
                    for sample in screenSamples {
                        guard let resolved = resolveSurfacePoint(
                            screenPoint: sample, viewSize: size, displayTransform: displayTransform,
                            depthData: depthData, camera: camera, plane: plane, orientation: orientation
                        ) else { valid = false; break }
                        if resolved.source != .depth { allDepth = false }
                        worldPoints.append(resolved.point)
                    }
                    guard valid, worldPoints.count == 5 else { continue }
                    let center = worldPoints[0]
                    let rim = Array(worldPoints[1...])
                    // 法线：圆心像素的深度梯度法线优先；拿不到用平面法线；
                    // 再拿不到用圆周点自己拟（两条圆周向量叉积）；都没有就跳过。
                    let normal: ArPoint?
                    if let depthNormal = self.circleDepthNormal(
                        centerScreenPoint: screenSamples[0], viewSize: size,
                        displayTransform: displayTransform, depthData: depthData, camera: camera,
                        cameraPosition: cameraPosition
                    ) {
                        normal = depthNormal
                    } else if let planeNormal = plane?.normal {
                        normal = planeNormal
                    } else {
                        let u = rim[0] - center, v = rim[1] - center
                        let n = simd_cross(u, v)
                        normal = simd_length(n) > 1e-9 ? n.normalized : nil
                    }
                    guard let normal else { continue }
                    candidates.append(AutoCircleCandidate(
                        center: center, rimPoints: rim, normal: normal,
                        source: allDepth ? .depth : .plane
                    ))
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.circleDetectionInFlight = false
                self.circleCandidates = candidates
                self.circleCandidatesAt = timestamp
            }
        }
    }

    /// 圆心像素的深度梯度法线（±6px 对角线法，见 depthSurfaceNormal）。
    /// 深度拿不到返回 nil。
    private func circleDepthNormal(
        centerScreenPoint: CGPoint, viewSize: CGSize,
        displayTransform: CGAffineTransform, depthData: ARDepthData?,
        camera: ARCamera, cameraPosition: ArPoint
    ) -> ArPoint? {
        guard let depthData else { return nil }
        let depthMap = depthData.depthMap
        let depthSize = CGSize(width: CVPixelBufferGetWidth(depthMap), height: CVPixelBufferGetHeight(depthMap))
        guard let pixel = reticleDepthPixel(screenPoint: centerScreenPoint, viewportSize: viewSize, displayTransform: displayTransform, depthSize: depthSize) else { return nil }
        let intrinsics = scaledDepthIntrinsics(cameraIntrinsics: camera.intrinsics, imageSize: camera.imageResolution, depthSize: depthSize)
        return depthSurfaceNormal(
            depthMap: depthMap, intrinsics: intrinsics,
            cameraTransform: camera.transform, cameraPosition: cameraPosition,
            sampleX: Int(pixel.x.rounded()), sampleY: Int(pixel.y.rounded())
        )
    }

    /// 每帧评估自动识别：只取新鲜候选（0.5 秒内）里包含准星的那一个
    /// （多个时取屏幕上最小的，即最里面的）；橡皮擦模式、准星附近
    /// 有已量线段（补边门控开着）、或准星没了时，全部隐藏。
    private func evaluateAutoDetection(arView: ARView, now: TimeInterval, shapesActive: Bool) {
        guard !model.isEraseMode, !shapesActive, let reticle = model.reticle else {
            model.updateAutoRectangle(nil, now: now)
            model.updateAutoCircle(nil, now: now)
            return
        }
        let target = reticle.screenPoint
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

        var bestCircle: AutoCircleCandidate?
        var bestCircleRadius = CGFloat.greatestFiniteMagnitude
        if now - circleCandidatesAt < kAutoDetectCandidateFreshSeconds {
            for cand in circleCandidates {
                guard let centerScreen = arView.project(cand.center) else { continue }
                let rimScreen = cand.rimPoints.compactMap { arView.project($0) }
                guard rimScreen.count == cand.rimPoints.count else { continue }
                let radius = rimScreen.map { hypot($0.x - centerScreen.x, $0.y - centerScreen.y) }.max() ?? 0
                guard radius > 0,
                      hypot(target.x - centerScreen.x, target.y - centerScreen.y) <= radius else { continue }
                if radius < bestCircleRadius {
                    bestCircleRadius = radius
                    bestCircle = cand
                }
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
        var overlays: [LabelOverlay] = []
        for segment in model.segments {
            if let point = projectIfVisible(arView: arView, world: segment.midpoint) {
                overlays.append(LabelOverlay(
                    id: "seg-\(segment.id)",
                    text: formatArDistance(segment.meters, unit: model.unit),
                    point: point,
                    tint: .white
                ))
            }
        }
        if let pending = model.pendingPoint, let reticle = model.reticle {
            let mid = pending.midpoint(reticle.position)
            if let point = projectIfVisible(arView: arView, world: mid) {
                overlays.append(LabelOverlay(
                    id: "pending",
                    text: formatArDistance(Double(pending.distance(to: reticle.position)), unit: model.unit),
                    point: point,
                    tint: .white
                ))
            }
        }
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
        if let rect = model.detectedRectangle {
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
        if let circle = model.detectedCircle {
            if let point = projectIfVisible(arView: arView, world: circle.center) {
                overlays.append(LabelOverlay(
                    id: "circle-diameter",
                    text: "直径 \(formatArDistance(Double(circle.diameterMeters), unit: model.unit))",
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

    // MARK: 量角器圆盘（构建 28）

    /// 每帧把角度投影成圆盘叠加层：盘心 = 顶点，零刻度沿第一条边，
    /// 半圆弧 0~180°、刻度每 10°、每 30° 标数字；盘半径按投影缩放到
    /// 屏幕约 110pt（直径 220pt）。两边近乎平行时只显示度数，不画盘。
    private func updateProtractorDiscs(arView: ARView) {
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

        let white = UnlitMaterial(color: .white)
        let amber = UnlitMaterial(color: UIColor(red: 0.95, green: 0.65, blue: 0.1, alpha: 1))
        // 自动识别的矩形（青）/ 圆形（紫），与用户白线、琥珀补边区分开。
        let cyan = UnlitMaterial(color: UIColor(red: 0.2, green: 0.75, blue: 1.0, alpha: 1))
        let purple = UnlitMaterial(color: UIColor(red: 0.65, green: 0.45, blue: 1.0, alpha: 1))

        for segment in model.segments {
            rootAnchor.addChild(lineEntity(from: segment.from, to: segment.to, material: white))
            rootAnchor.addChild(sphereEntity(at: segment.from, radius: 0.006, material: white))
            rootAnchor.addChild(sphereEntity(at: segment.to, radius: 0.006, material: white))
        }
        for shape in model.activeShapes {
            for edge in shape.missingEdges {
                rootAnchor.addChild(lineEntity(from: edge.from, to: edge.to, material: amber))
            }
        }
        if let pending = model.pendingPoint {
            rootAnchor.addChild(sphereEntity(at: pending, radius: 0.008, material: amber))
        }
        if let rect = model.detectedRectangle {
            for i in rect.corners.indices {
                rootAnchor.addChild(lineEntity(
                    from: rect.corners[i], to: rect.corners[(i + 1) % rect.corners.count], material: cyan
                ))
            }
            for corner in rect.corners {
                rootAnchor.addChild(sphereEntity(at: corner, radius: 0.005, material: cyan))
            }
        }
        if let circle = model.detectedCircle {
            // 圆环用 48 段细线逼近；直径线穿过圆心，便于一眼看出直径。
            let normal = circle.normal.normalized
            let ref = abs(normal.y) < 0.9 ? SIMD3<Float>(0, 1, 0) : SIMD3<Float>(1, 0, 0)
            let u = simd_normalize(simd_cross(normal, ref))
            let v = simd_cross(normal, u)
            let steps = 48
            var prev = circle.center + u * circle.radius
            for i in 1...steps {
                let angle = Float(i) / Float(steps) * 2 * Float.pi
                let point = circle.center + (u * cos(angle) + v * sin(angle)) * circle.radius
                rootAnchor.addChild(lineEntity(from: prev, to: point, material: purple))
                prev = point
            }
            rootAnchor.addChild(lineEntity(
                from: circle.center - u * circle.radius,
                to: circle.center + u * circle.radius, material: purple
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
}
