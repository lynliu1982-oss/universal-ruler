import ARKit
import RealityKit
import SwiftUI
import Vision
import simd

// MARK: - 视觉识别物体尺寸（单独模块，不复用 ARMeasureView 的界面）
//
// 手机对着一个物体（椅子、沙发、电视、杯子），自动认成一个长方体
// （包围盒），标出长、宽、高，线框画在物体上。单视角、不绕圈：
// Vision 找物体轮廓 → 折线简化成边缘线 → 按三个主方向分组
// （竖直=高，另外两个水平方向=宽、深）→ 每个方向的线拼出一个
// 横截面，三个截面合起来就是长方体；真实长度靠激光雷达深度
// （角点反投影成三维点）。
// 老实处理看不见的那面：正对着拍只能量到两个数，就只显示两个数，
// 第三个数写“斜一点拍才能量”，绝不凭空编数。电视这种薄板：正面量
// 高宽，厚度从侧面边缘量，侧面看不到就写“厚度量不到”。
// 杯子按圆柱包围盒算：杯口顶面是椭圆、侧面看得见，深度用杯口直径
// （界面上写明这个假设）；玻璃杯、亮面杯激光雷达测不准时不硬出数。

struct ObjectMeasureView: View {
    @StateObject private var model = ObjectMeasureModel()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            ObjectARViewContainer(model: model)

            ForEach(model.labelOverlays) { overlay in
                Text(overlay.text)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(labelColor(for: overlay.tint))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.55))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .position(overlay.point)
            }

            VStack {
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(Color.black.opacity(0.55))
                            .clipShape(Circle())
                    }
                    Spacer()
                    Button(model.unit == .cm ? "厘米" : "英寸") {
                        model.toggleUnit()
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(Color.black.opacity(0.55))
                    .clipShape(Capsule())
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                Spacer()

                if let hint = model.hint {
                    Text(hint)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.65))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .padding(.bottom, 8)
                }

                VStack(spacing: 6) {
                    Text(bottomTitle)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(bottomSubtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .padding(.horizontal, 16)
                .background(Color.black.opacity(0.55))
            }
        }
        .navigationBarHidden(true)
        .background(Color.black)
    }

    private var bottomTitle: String {
        if let cylinder = model.cylinder {
            return "直径 \(formatArDistance(Double(cylinder.diameterMeters), unit: model.unit)) · 高 \(formatArDistance(Double(cylinder.heightMeters), unit: model.unit))"
        }
        if let cuboid = model.cuboid {
            var parts: [String] = []
            if let h = cuboid.heightMeters {
                parts.append("高 \(formatArDistance(Double(h), unit: model.unit))")
            }
            if let w = cuboid.widthMeters {
                parts.append("宽 \(formatArDistance(Double(w), unit: model.unit))")
            }
            if let d = cuboid.depthMeters {
                parts.append("深 \(formatArDistance(Double(d), unit: model.unit))")
            }
            return parts.isEmpty ? "对准物体，慢慢斜一点拍" : parts.joined(separator: " · ")
        }
        return "对准物体，慢慢斜一点拍"
    }

    private var bottomSubtitle: String {
        if model.cylinder != nil {
            return "圆柱包围盒：深按杯口直径算"
        }
        if let cuboid = model.cuboid {
            if cuboid.isComplete { return "长方体包围盒" }
            var missing: [String] = []
            if cuboid.heightMeters == nil { missing.append("高") }
            if cuboid.widthMeters == nil { missing.append("宽") }
            if cuboid.depthMeters == nil { missing.append("深") }
            // 薄板（电视）：只差厚度时直说厚度量不到。
            if missing == ["深"], cuboid.heightMeters != nil, cuboid.widthMeters != nil {
                return "厚度量不到：斜一点拍，让侧面露出来"
            }
            return "只量到一部分：斜一点拍才能量\(missing.joined(separator: "、"))"
        }
        return "小于 5 厘米的物体不认；轮廓要跟背景分得清才认得出来"
    }

    /// 标签颜色：绿（长方体/圆柱线框的数字），与 AR 尺的白/琥珀/青/紫区分开。
    private func labelColor(for tint: LabelTint) -> Color {
        switch tint {
        case .white: return .white
        case .amber: return Color(red: 0.95, green: 0.65, blue: 0.1)
        case .cyan: return Color(red: 0.35, green: 0.85, blue: 1.0)
        case .purple: return Color(red: 0.8, green: 0.6, blue: 1.0)
        }
    }
}

// MARK: - AR 容器（独立会话，与 AR 尺互不干扰）

private struct ObjectARViewContainer: UIViewRepresentable {
    let model: ObjectMeasureModel

    func makeCoordinator() -> ObjectCoordinator {
        ObjectCoordinator(model: model)
    }

    func makeUIView(context: Context) -> ARView {
        let arView = ARView(frame: .zero)
        arView.automaticallyConfigureSession = false

        let configuration = ARWorldTrackingConfiguration()
        configuration.planeDetection = [.horizontal, .vertical]
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            configuration.sceneReconstruction = .mesh
        }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            configuration.frameSemantics.insert(.sceneDepth)
        }

        context.coordinator.arView = arView
        arView.session.delegateQueue = .main
        arView.session.delegate = context.coordinator
        arView.session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
        return arView
    }

    func updateUIView(_ uiView: ARView, context: Context) {}

    static func dismantleUIView(_ uiView: ARView, coordinator: ObjectCoordinator) {
        uiView.session.delegate = nil
        uiView.session.pause()
    }
}

// MARK: - 协调器：每帧管线（轮廓 → 线 → 分组 → 长方体）

private final class ObjectCoordinator: NSObject, ARSessionDelegate {
    weak var arView: ARView?
    let model: ObjectMeasureModel

    private var rootAnchor: AnchorEntity?
    private var lastBuiltSignature = ""

    // 轮廓检测：每 0.10 秒扫一次（构建 18，目标 10Hz；in-flight
    // 标志防重叠，处理跟不上时自动降速），后台队列跑，结果带时间戳存下来。
    private let detectQueue = DispatchQueue(label: "UniversalRuler.objectDetect", qos: .userInitiated)
    private var detectionInFlight = false
    private var nextDetectionTime: TimeInterval = 0
    private var darkOnLight = true
    private var segments3D: [ArSegment] = []
    private var segmentsAt: TimeInterval = 0
    private var circleCandidates: [AutoCircleCandidate] = []
    private var circlesAt: TimeInterval = 0
    private var screenCircleSeenAt: TimeInterval = 0
    private var lastGlassHintAt: TimeInterval = 0

    init(model: ObjectMeasureModel) {
        self.model = model
    }

    // MARK: 每帧

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard let arView else { return }
        let viewSize = arView.bounds.size
        guard viewSize != .zero else { return }
        guard case .normal = frame.camera.trackingState else {
            model.updateCuboid(nil, now: frame.timestamp)
            model.updateCylinder(nil, now: frame.timestamp)
            return
        }

        let camera = frame.camera
        let cameraPosition = SIMD3<Float>(camera.transform.columns.3.x, camera.transform.columns.3.y, camera.transform.columns.3.z)
        let center = CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)
        let orientation = arView.window?.windowScene?.interfaceOrientation ?? .portrait
        let displayTransform = frame.displayTransform(for: orientation, viewportSize: viewSize)

        // 正面法线：画面中心像素的激光雷达深度梯度法线（拿不到就 nil，
        // 方向分组退到最长水平线段 / 相机朝向）。
        let frontNormal = frontNormalAtCenter(frame: frame, center: center, viewSize: viewSize, displayTransform: displayTransform, cameraPosition: cameraPosition)
        // 平面后备：只取已检测平面的实际几何。
        let geometryHits = arView.raycast(from: center, allowing: .existingPlaneGeometry, alignment: .any)
            .map(hitCandidate(type: .existingPlaneGeometry, cameraPosition: cameraPosition))
        let plane = selectPlaceableHit(geometryHits)

        runContourDetection(
            frame: frame, arView: arView,
            orientation: orientation, displayTransform: displayTransform, plane: plane
        )
        evaluate(
            frame: frame, arView: arView, center: center,
            frontNormal: frontNormal, cameraPosition: cameraPosition
        )
        updateLabelOverlays(arView: arView)
        rebuildSceneIfNeeded(arView: arView)
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        model.setHint("AR 会话出错：\(error.localizedDescription)")
    }

    // MARK: 轮廓检测（Vision）

    /// 每 0.10 秒扫一次画面：VNDetectContoursRequest 找轮廓，深浅两种
    /// 极性轮流扫。轮廓点先折线简化成边缘线段，再用激光雷达深度
    /// 反投影成三维线段（深度优先，平面后备；都拿不到就丢掉）。
    /// 同一批轮廓里顺手拟圆（杯口）：拟合在屏幕点数里做。
    private func runContourDetection(
        frame: ARFrame, arView: ARView,
        orientation: UIInterfaceOrientation, displayTransform: CGAffineTransform, plane: HitCandidate?
    ) {
        guard !detectionInFlight, frame.timestamp >= nextDetectionTime else { return }
        detectionInFlight = true
        nextDetectionTime = frame.timestamp + 0.10
        let dark = darkOnLight
        darkOnLight.toggle()
        let pixels = frame.capturedImage
        let camera = frame.camera
        let depthData = frame.sceneDepth
        let timestamp = frame.timestamp
        let size = arView.bounds.size
        let cameraPosition = SIMD3<Float>(camera.transform.columns.3.x, camera.transform.columns.3.y, camera.transform.columns.3.z)
        detectQueue.async { [weak self] in
            guard let self else { return }
            let request = VNDetectContoursRequest()
            request.detectsDarkOnLight = dark
            try? VNImageRequestHandler(cvPixelBuffer: pixels, orientation: .up).perform([request])
            var segments: [ArSegment] = []
            var circles: [AutoCircleCandidate] = []
            var screenCircleSeen = false
            if let observation = request.results?.first {
                for contour in observation.topLevelContours.prefix(8) {
                    let rawPoints = contour.normalizedPoints
                    guard rawPoints.count >= 16 else { continue }
                    let screenPoints = rawPoints.map { np -> CGPoint in
                        let view = CGPoint(x: CGFloat(np.x), y: 1 - CGFloat(np.y)).applying(displayTransform)
                        return CGPoint(x: view.x * size.width, y: view.y * size.height)
                    }
                    // 拟圆（杯口）：拟合在屏幕点数里做（保长宽比）。
                    if let fit = fitCircle2D(points: screenPoints),
                       isValidCircleFit(fit, points: screenPoints) {
                        screenCircleSeen = true
                        if let circle = self.circleCandidate(
                            fit: fit, viewSize: size, displayTransform: displayTransform,
                            depthData: depthData, camera: camera, plane: plane,
                            orientation: orientation, cameraPosition: cameraPosition
                        ) {
                            circles.append(circle)
                        }
                    }
                    // 边缘线：折线简化 + 三维化。
                    for (from2D, to2D) in contourSegments(screenPoints) {
                        guard let from = resolveSurfacePoint(
                            screenPoint: from2D, viewSize: size, displayTransform: displayTransform,
                            depthData: depthData, camera: camera, plane: plane, orientation: orientation
                        ), let to = resolveSurfacePoint(
                            screenPoint: to2D, viewSize: size, displayTransform: displayTransform,
                            depthData: depthData, camera: camera, plane: plane, orientation: orientation
                        ), from.point.distance(to: to.point) >= 0.01 else { continue }
                        segments.append(ArSegment(id: 0, from: from.point, to: to.point))
                        if segments.count >= 200 { break }
                    }
                    if segments.count >= 200 { break }
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.detectionInFlight = false
                self.segments3D = segments
                self.segmentsAt = timestamp
                self.circleCandidates = circles
                self.circlesAt = timestamp
                if screenCircleSeen {
                    self.screenCircleSeenAt = timestamp
                }
            }
        }
    }

    /// 圆候选（杯口）：圆心 + 4 个圆周点取三维点（深度优先，平面后备），
    /// 法线优先深度梯度法线，其次平面法线，再其次圆周点自拟。
    private func circleCandidate(
        fit: CircleFit, viewSize: CGSize, displayTransform: CGAffineTransform,
        depthData: ARDepthData?, camera: ARCamera, plane: HitCandidate?,
        orientation: UIInterfaceOrientation, cameraPosition: ArPoint
    ) -> AutoCircleCandidate? {
        let angles: [CGFloat] = [0, .pi / 2, .pi, 3 * .pi / 2]
        let screenSamples = [fit.center] + angles.map { angle in
            CGPoint(x: fit.center.x + fit.radius * cos(angle),
                    y: fit.center.y + fit.radius * sin(angle))
        }
        var worldPoints: [ArPoint] = []
        var allDepth = true
        for sample in screenSamples {
            guard let resolved = resolveSurfacePoint(
                screenPoint: sample, viewSize: viewSize, displayTransform: displayTransform,
                depthData: depthData, camera: camera, plane: plane, orientation: orientation
            ) else { return nil }
            if resolved.source != .depth { allDepth = false }
            worldPoints.append(resolved.point)
        }
        guard worldPoints.count == 5 else { return nil }
        let center = worldPoints[0]
        let rim = Array(worldPoints[1...])
        let normal: ArPoint?
        if let depthNormal = circleDepthNormal(
            centerScreenPoint: screenSamples[0], viewSize: viewSize,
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
        guard let normal else { return nil }
        return AutoCircleCandidate(
            center: center, rimPoints: rim, normal: normal,
            source: allDepth ? .depth : .plane
        )
    }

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

    // MARK: 每帧评估

    /// 只用新鲜结果（0.5 秒内）：线按三个主方向分组拼长方体；圆在画面
    /// 中央附近且有杯身边线时按圆柱算（圆柱优先）；都没对上就隐藏。
    private func evaluate(
        frame: ARFrame, arView: ARView, center: CGPoint,
        frontNormal: ArPoint?, cameraPosition: ArPoint
    ) {
        let now = frame.timestamp
        let fresh = now - segmentsAt < kAutoDetectCandidateFreshSeconds
        let segments = fresh ? segments3D : []
        let forward = SIMD3<Float>(
            -frame.camera.transform.columns.2.x,
            -frame.camera.transform.columns.2.y,
            -frame.camera.transform.columns.2.z
        )
        let axes = computeObjectAxes(frontNormal: frontNormal, segments: segments, fallbackForward: forward)
        let groups = groupSegmentsByDirection(segments, axes: axes)
        let cuboid = assembleCuboid(vertical: groups.vertical, axisA: groups.axisA, axisB: groups.axisB, axes: axes)

        // 圆柱（杯子）：圆心在画面中央附近（1/4 屏内）才认，避免把
        // 背景里的圆当成杯子。
        var cylinder: DetectedCylinder?
        if now - circlesAt < kAutoDetectCandidateFreshSeconds {
            let limit = min(arView.bounds.width, arView.bounds.height) * 0.25
            for cand in circleCandidates {
                guard let centerScreen = arView.project(cand.center),
                      hypot(centerScreen.x - center.x, centerScreen.y - center.y) <= limit,
                      let measured = measureCircle3D(center: cand.center, rimPoints: cand.rimPoints, normal: cand.normal) else { continue }
                let circle = DetectedCircle(center: cand.center, radius: measured.radius, normal: cand.normal, source: cand.source)
                if let c = measureCylinder(circle: circle, verticalSegments: groups.vertical, up: axes.up) {
                    cylinder = c
                    break
                }
            }
        }

        if let cylinder {
            model.updateCylinder(cylinder, now: now)
            model.updateCuboid(nil, now: now)
        } else {
            model.updateCylinder(nil, now: now)
            model.updateCuboid(cuboid, now: now)
        }

        // 玻璃杯、亮面杯：屏幕上明明拟出了圆，但 1 秒了都没拿到三维圆，
        // 说明激光雷达测不准，提示一声（最多每 3 秒一次）。
        if cylinder == nil, cuboid == nil,
           screenCircleSeenAt > 0, now - screenCircleSeenAt > 1.0,
           now - lastGlassHintAt > 3.0 {
            lastGlassHintAt = now
            model.setHint("这个面反光，激光测不准，换个角度试试")
        }
    }

    /// 画面中心像素的激光雷达深度梯度法线（±6px 对角线法）。
    private func frontNormalAtCenter(
        frame: ARFrame, center: CGPoint, viewSize: CGSize,
        displayTransform: CGAffineTransform, cameraPosition: ArPoint
    ) -> ArPoint? {
        guard let depthData = frame.sceneDepth else { return nil }
        let depthMap = depthData.depthMap
        let depthSize = CGSize(width: CVPixelBufferGetWidth(depthMap), height: CVPixelBufferGetHeight(depthMap))
        guard let pixel = reticleDepthPixel(screenPoint: center, viewportSize: viewSize, displayTransform: displayTransform, depthSize: depthSize) else { return nil }
        let intrinsics = scaledDepthIntrinsics(cameraIntrinsics: frame.camera.intrinsics, imageSize: frame.camera.imageResolution, depthSize: depthSize)
        return depthSurfaceNormal(
            depthMap: depthMap, intrinsics: intrinsics,
            cameraTransform: frame.camera.transform, cameraPosition: cameraPosition,
            sampleX: Int(pixel.x.rounded()), sampleY: Int(pixel.y.rounded())
        )
    }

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

    // MARK: 标签投影

    private func projectIfVisible(arView: ARView, world: ArPoint) -> CGPoint? {
        guard let point = arView.project(world) else { return nil }
        let bounds = arView.bounds
        guard bounds.contains(point) else { return nil }
        return point
    }

    private func updateLabelOverlays(arView: ARView) {
        var overlays: [LabelOverlay] = []
        if let cuboid = model.cuboid {
            // 每条边的长度标在对应面的中心。
            if let h = cuboid.heightMeters, let w = cuboid.widthMeters,
               let point = projectIfVisible(arView: arView, world: cuboid.center + cuboid.up * (h / 2)) {
                overlays.append(LabelOverlay(
                    id: "cuboid-hw",
                    text: "高 \(formatArDistance(Double(h), unit: model.unit)) · 宽 \(formatArDistance(Double(w), unit: model.unit))",
                    point: point,
                    tint: .white
                ))
            }
            if let d = cuboid.depthMeters,
               let point = projectIfVisible(arView: arView, world: cuboid.center + cuboid.axisB * (d / 2)) {
                overlays.append(LabelOverlay(
                    id: "cuboid-d",
                    text: "深 \(formatArDistance(Double(d), unit: model.unit))",
                    point: point,
                    tint: .white
                ))
            }
        }
        if let cylinder = model.cylinder {
            if let point = projectIfVisible(arView: arView, world: cylinder.center) {
                overlays.append(LabelOverlay(
                    id: "cylinder-d",
                    text: "直径 \(formatArDistance(Double(cylinder.diameterMeters), unit: model.unit))",
                    point: point,
                    tint: .white
                ))
            }
            let side = cylinder.center - cylinder.up * (cylinder.heightMeters / 2)
            if let point = projectIfVisible(arView: arView, world: side) {
                overlays.append(LabelOverlay(
                    id: "cylinder-h",
                    text: "高 \(formatArDistance(Double(cylinder.heightMeters), unit: model.unit))",
                    point: point,
                    tint: .white
                ))
            }
        }
        model.setLabelOverlays(overlays)
    }

    // MARK: RealityKit 实体

    private func rebuildSceneIfNeeded(arView: ARView) {
        let signature = [
            model.cuboid?.dwellKey ?? "-",
            model.cylinder?.dwellKey ?? "-",
        ].joined(separator: "|")
        guard signature != lastBuiltSignature else { return }
        lastBuiltSignature = signature
        rebuildScene(arView: arView)
    }

    private func rebuildScene(arView: ARView) {
        if rootAnchor == nil {
            let anchor = AnchorEntity(world: SIMD3<Float>(0, 0, 0))
            arView.scene.addAnchor(anchor)
            rootAnchor = anchor
        }
        guard let rootAnchor else { return }
        for child in Array(rootAnchor.children) {
            child.removeFromParent()
        }
        // 长方体/圆柱线框用绿色，与 AR 尺的白/琥珀/青/紫区分开。
        let green = UnlitMaterial(color: UIColor(red: 0.3, green: 0.9, blue: 0.4, alpha: 1))
        if let cuboid = model.cuboid {
            for edge in cuboid.wireframeEdges() {
                rootAnchor.addChild(lineEntity(from: edge.from, to: edge.to, material: green))
            }
            for edge in cuboid.wireframeEdges() {
                rootAnchor.addChild(sphereEntity(at: edge.from, radius: 0.005, material: green))
            }
        }
        if let cylinder = model.cylinder {
            // 杯口圆环（48 段）+ 4 条杯身边线 + 直径线。
            let up = cylinder.up.normalized
            let ref = abs(up.y) < 0.9 ? SIMD3<Float>(0, 1, 0) : SIMD3<Float>(1, 0, 0)
            let u = simd_normalize(simd_cross(up, ref))
            let v = simd_cross(up, u)
            let steps = 48
            var prev = cylinder.center + u * cylinder.radius
            for i in 1...steps {
                let angle = Float(i) / Float(steps) * 2 * Float.pi
                let point = cylinder.center + (u * cos(angle) + v * sin(angle)) * cylinder.radius
                rootAnchor.addChild(lineEntity(from: prev, to: point, material: green))
                prev = point
            }
            rootAnchor.addChild(lineEntity(
                from: cylinder.center - u * cylinder.radius,
                to: cylinder.center + u * cylinder.radius, material: green
            ))
            for i in 0..<4 {
                let angle = Float(i) * Float.pi / 2
                let rim = cylinder.center + (u * cos(angle) + v * sin(angle)) * cylinder.radius
                rootAnchor.addChild(lineEntity(from: rim, to: rim - up * cylinder.heightMeters, material: green))
            }
            rootAnchor.addChild(sphereEntity(at: cylinder.center, radius: 0.006, material: green))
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
