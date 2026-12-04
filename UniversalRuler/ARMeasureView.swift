import ARKit
import CoreVideo
import RealityKit
import SwiftUI
import UIKit
import simd

// MARK: - AR 尺界面
//
// 圆盘实现：2D 屏幕椭圆覆盖层（见 ARMeasureModel.swift 的说明——
// Flutter 版 3D 圆环方向连反两次，根因是法线来源不可靠 + 矩阵约定
// 未经验证；2D 椭圆只依赖 |法线 · 视线方向| 一个可验证的标量，
// 是最稳的一种）。长轴固定水平，短长轴比 = discRatio：
// 正对表面是正圆，斜了是椭圆，近 90° 压成细线。
// 圆盘颜色：棱角吸附黄、端点靠拢绿、无吸附白。
// 绝不用手机陀螺仪：圆盘只反映被测表面的状态，不是手机水平仪。

struct ARMeasureView: View {
    @StateObject private var model = ARMeasureModel()

    var body: some View {
        ZStack {
            ARViewContainer(model: model)
                .ignoresSafeArea()

            // 圆盘准星（2D 椭圆覆盖层），画在准星屏幕位置上。
            if let reticle = model.reticle {
                Ellipse()
                    .stroke(discColor(for: reticle.snapKind), lineWidth: 3)
                    .frame(width: 72, height: max(72 * CGFloat(reticle.discRatio), 4))
                    .position(reticle.screenPoint)
                Circle()
                    .fill(discColor(for: reticle.snapKind))
                    .frame(width: 6, height: 6)
                    .position(reticle.screenPoint)
            }

            // 距离 / 面积标签（3D 点投影到屏幕的 SwiftUI 覆盖层）。
            ForEach(model.labelOverlays) { overlay in
                Text(overlay.text)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(overlay.amber ? Color(red: 0.95, green: 0.65, blue: 0.1) : .white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.55), in: Capsule())
                    .position(overlay.point)
            }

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
                    Text("本段 \(currentSegmentText) · 共 \(formatArDistance(model.totalMeters, unit: model.unit))")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.55), in: Capsule())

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

                    // 底部圆钮：点按放点（橡皮擦模式下删线）；按住拖动可平移准星，松手回中央。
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
                                    let wasTap = hypot(value.translation.width, value.translation.height) < 12
                                    model.handleReticleDragEnded(wasTap: wasTap)
                                }
                        )
                }
                .padding(.bottom, 16)
            }
        }
        .navigationTitle("AR 尺")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: model.reticle?.snapKind) { old, new in
            // 吸附震动：只在“没吸住变吸住”的瞬间轻震一次。
            if shouldVibrateOnSnapChange(wasSnapped: old != nil && old != .none, isSnapped: new != nil && new != .none) {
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

    private func discColor(for snapKind: SnapKind) -> Color {
        switch snapKind {
        case .corner: return .yellow
        case .endpoint: return .green
        case .none: return .white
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
        arView.session.delegate = context.coordinator
        arView.session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
        return arView
    }

    func updateUIView(_ uiView: ARView, context: Context) {}
}

// MARK: - AR 会话协调器：每帧管线 + RealityKit 实体同步

private final class ARCoordinator: NSObject, ARSessionDelegate {
    weak var arView: ARView?
    let model: ARMeasureModel

    private var rootAnchor: AnchorEntity?
    private var lastBuiltSceneVersion = -1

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
        let cameraTransform = camera.transform
        let cameraPosition = SIMD3<Float>(cameraTransform.columns.3.x, cameraTransform.columns.3.y, cameraTransform.columns.3.z)
        let screenPoint = model.currentReticleScreenPoint()

        // --- 激光雷达深度：中心像素（拖动 ≤60pt 时才与本射线对应）---
        var depthPoint: ArPoint?
        var depthNormal: ArPoint?
        var depthIntrinsics = camera.intrinsics
        if let depthData = frame.sceneDepth {
            // 深度图自己的内参（已按深度图分辨率缩放）；拿不到时把相机内参
            // 按深度图尺寸 / 图像分辨率的比例缩放。
            if let calib = depthData.cameraCalibrationData {
                depthIntrinsics = calib.intrinsics
            } else {
                let depthSize = CGSize(
                    width: CVPixelBufferGetWidth(depthData.depthMap),
                    height: CVPixelBufferGetHeight(depthData.depthMap)
                )
                let imageSize = camera.imageResolution
                if imageSize.width > 0, imageSize.height > 0, depthSize.width > 0 {
                    let sx = Float(depthSize.width / imageSize.width)
                    let sy = Float(depthSize.height / imageSize.height)
                    var scaled = camera.intrinsics
                    // K_depth = diag(sx, sy, 1) * K：列 0、列 1 按 sx/sy 缩，
                    // 列 2 的主点 (cx, cy, 1) 也要按 (sx, sy) 缩。
                    scaled.columns.0 *= SIMD3<Float>(sx, sx, sx)
                    scaled.columns.1 *= SIMD3<Float>(sy, sy, sy)
                    scaled.columns.2 = SIMD3<Float>(scaled.columns.2.x * sx, scaled.columns.2.y * sy, 1)
                    depthIntrinsics = scaled
                }
            }
            if model.dragMagnitude <= kDepthCheckMaxDragPixels {
                let width = CVPixelBufferGetWidth(depthData.depthMap)
                let height = CVPixelBufferGetHeight(depthData.depthMap)
                if let depth = depthValueAtCenter(depthData.depthMap) {
                    depthPoint = unprojectDepthPoint(
                        pixelX: width / 2, pixelY: height / 2, depth: depth,
                        intrinsics: depthIntrinsics, cameraTransform: cameraTransform
                    )
                    depthNormal = depthSurfaceNormal(
                        depthMap: depthData.depthMap,
                        intrinsics: depthIntrinsics,
                        cameraTransform: cameraTransform,
                        cameraPosition: cameraPosition
                    )
                }
            }
        }

        // --- 平面命中：只取已检测平面的实际几何；估算平面另取做后备 ---
        let geometryHits = arView.raycast(from: screenPoint, allowing: .existingPlaneGeometry, alignment: .any)
            .map(hitCandidate(type: .existingPlaneGeometry))
        let estimatedHits = arView.raycast(from: screenPoint, allowing: .estimatedPlane, alignment: .any)
            .map(hitCandidate(type: .estimatedPlane))
        let featurePoints = frame.rawFeaturePoints?.points ?? []

        // --- 解析准星（深度优先 → 平面 → 估算平面后备；见 Model 说明）---
        model.resolveReticle(
            depthPoint: depthPoint,
            depthNormal: depthNormal,
            geometryHits: geometryHits,
            estimatedHits: estimatedHits,
            featurePoints: featurePoints,
            cameraPosition: cameraPosition
        )

        // --- 图形门控：准星停留在某条线段上时，才展示含该线段的图形 ---
        if let reticle = model.reticle {
            // 找离准星最近的已完成线段（10cm 内）；注意：这里直接读 model
            // 的 segments 列表做点到线段距离，不经过 measurement（Model
            // 内部的 findSegmentNear 只对 coordinator 暴露 segments）。
            let near = nearestSegment(to: reticle.position, in: model.segments)
            model.updateActiveShapes(nearSegment: near)
        } else {
            model.updateActiveShapes(nearSegment: nil)
        }

        // --- 标签投影：每段中点距离、待定段实时距离、图形中心面积 ---
        updateLabelOverlays(arView: arView)

        // --- 实体同步：线段（白）/ 补边（琥珀）/ 待定点（琥珀球）---
        if model.sceneVersion != lastBuiltSceneVersion {
            rebuildScene(arView: arView)
            lastBuiltSceneVersion = model.sceneVersion
        }
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        model.setMessage("AR 会话出错，请返回重进")
    }

    func sessionWasInterrupted(_ session: ARSession) {
        model.setMessage("AR 会话被打断")
    }

    func sessionInterruptionEnded(_ session: ARSession) {
        model.clearMessage()
    }

    // MARK: 命中转换

    private func hitCandidate(type: HitType) -> (ARRaycastResult) -> HitCandidate {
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
                distance: result.distance,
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
                    amber: false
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
                    amber: false
                ))
            }
        }
        for shape in model.activeShapes {
            if let point = projectIfVisible(arView: arView, world: shape.center) {
                overlays.append(LabelOverlay(
                    id: "shape-\(shape.id)",
                    text: "\(shape.kind.label) \(formatArArea(shape.areaSquareMeters, unit: model.unit))",
                    point: point,
                    amber: true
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
