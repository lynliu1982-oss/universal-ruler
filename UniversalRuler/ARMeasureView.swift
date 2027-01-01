import ARKit
import CoreMotion
import OSLog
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
    @AppStorage("developerMode") private var showDiagnostics = false
    @StateObject private var model: ARMeasureModel

    init(mode: ARMeasureMode = .length) {
        _model = StateObject(wrappedValue: ARMeasureModel(mode: mode))
    }

    var body: some View {
        ZStack {
            ZStack {
                ARViewContainer(model: model)
                ZStack {
                    ARReticleOverlayView(reticle: model.reticle, aimScreenPoint: model.aimScreenPoint,
                                          disc: model.lengthDisc, previewOnly: model.previewOnly)
                    ARSegmentLinesCanvas(lines: model.segmentLines)
                    AREndpointDotsOverlayView(dots: model.endpointDots)
                    ARLabelOverlaysView(overlays: model.labelOverlays)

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

                .allowsHitTesting(false)
            }.ignoresSafeArea()

            VStack {
                if model.mode != .laser {
                    MeasurementTopBar(clear: { model.clearAll() })
                if showDiagnostics && model.mode == .length {
                    Text(verbatim: model.diagnosticReport)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.green).padding(6)
                        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 8))
                        .allowsHitTesting(false)
                }
                }

                // 提示 / 落点来源（测量时才显示）。

                    VStack(spacing: 4) {
                        if model.mode == .length, model.pendingPoint != nil, let radians = model.startDirection {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.right").rotationEffect(.radians(radians))
                                Text("Start point")
                            }
                            .font(.subheadline.bold()).foregroundStyle(.yellow)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(.black.opacity(0.65), in: Capsule())
                        }
                        if model.isOutOfRange {
                            Text(LocalizedStringKey(model.rangeWarning))
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.red.opacity(0.85), in: Capsule())
                        }
                        if let message = model.message {
                            Text(LocalizedStringKey(message))
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color(red: 0.95, green: 0.65, blue: 0.1).opacity(0.9), in: Capsule())
                        } else if model.reticle == nil && !model.previewOnly && model.mode != .laser {
                            // 激光尺瞄点丢失时不切提示，底部距离框直接变灰（构建 124）。
                            Text("Move your phone and aim at a surface")
                                .font(.system(size: 14))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(.black.opacity(0.55), in: Capsule())
                        }
                        if let reticle = model.reticle {
                            Text(LocalizedStringKey(reticle.source.label))
                                .font(.system(size: 11))
                                .foregroundStyle(.white.opacity(0.7))
                        }
                    }


                Spacer()

                // 底部控制。
                VStack(spacing: 12) {

                        // 激光测距读数（构建 43）：与 AR 尺同一个准星
                        // 落点，显示手机到落点的距离。
                        if model.mode == .laser {
                            // 瞄点丢失时不换提示文案，只把距离框整体变灰（构建 124），
                            // 框大小固定，避免来回切提示导致晃。
                            let hasDistance = model.laserDistanceMeters != nil
                            VStack(spacing: 4) {
                                Text("Distance to target")
                                    .font(.subheadline)
                                if let distance = model.laserDistanceMeters {
                                    Text(verbatim: model.unit == .inch
                                         ? String(format: "%.2f ft", distance / 0.3048)
                                         : String(format: "%.2f m", distance))
                                        .font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                                    Text(verbatim: formatArDistance(distance, unit: model.unit))
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(.white.opacity(0.8))
                                } else {
                                    Text(verbatim: model.unit == .inch ? "-- ft" : "-- m")
                                        .font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                                    Text(verbatim: model.unit == .inch ? "-- in" : "-- cm")
                                        .font(.system(size: 16, weight: .semibold))
                                }
                            }
                            .foregroundStyle(.white)
                            .opacity(hasDistance ? 1 : 0.38)
                            .frame(minWidth: 190)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 14)
                            .modifier(LaserReadoutGlass(available: hasDistance))
                        }
                        if model.mode != .laser, let shape = model.activeShapes.first {
                            Text(formatArArea(shape.areaSquareMeters, unit: model.unit))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color(red: 0.95, green: 0.65, blue: 0.1))
                        }
                        if model.mode != .laser, let rect = model.detectedRectangle {
                            Text("\(formatArDistance(Double(rect.longSideMeters), unit: model.unit)) × \(formatArDistance(Double(rect.shortSideMeters), unit: model.unit)) · \(formatArArea(rect.areaSquareMeters, unit: model.unit))")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color(red: 0.35, green: 0.85, blue: 1.0))
                        }
                        if model.mode == .angle {
                            Text(LocalizedStringKey(model.pendingPoint == nil ? "Select the vertex first" :
                                model.isChainActive ? "Select the second endpoint" : "Select the first endpoint"))
                                .font(.headline).foregroundStyle(.black)
                                .multilineTextAlignment(.center).padding(.horizontal, 16).padding(.vertical, 10)
                                .background(.yellow, in: Capsule())
                        }
                        if model.mode == .length {
                        HStack(spacing: 6) {
                            Text("Segment")
                            Text(verbatim: currentSegmentText)
                            Text("Total").padding(.leading, 8)
                            Text(verbatim: formatArDistance(model.totalMeters, unit: model.unit))
                        }
                            .lineLimit(1).minimumScaleFactor(0.65)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.black.opacity(0.55), in: Capsule())
                        }

                        // 量角模式链条激活时：断开按钮，下一段另起。
                        if model.isChainActive {
                            Button("End segment") {
                                model.breakChain()
                            }
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(.black.opacity(0.55), in: Capsule())
                        }

                        // 撤销 / 放点 / 拍照（苹果测距仪样式）。激光模式不用。
                        if model.mode != .laser {
                        HStack {
                            MeasurementUndo(enabled: model.canUndo) { model.undo() }
                            Spacer()

                            // 点按放点，按住拖动平移准星。
                            MeasurementPoint()
                                .opacity(model.previewOnly ? 0.55 : 1)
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

                            MeasurementShutter(saving: false) { model.capturePhotoHandler?() }
                        }
                        .padding(.horizontal, 24)
                        }

                }
                .padding(.bottom, 16)
            }
        }
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .navigationTitle(LocalizedStringKey(model.mode == .angle ? "Protractor" : model.mode == .laser ? "Laser Distance" : "AR Ruler"))
        .navigationBarTitleDisplayMode(.inline)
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

    /// 拖动偏移圆形限幅 160pt（与 reticleScreenPoint 同口径）。
    private func clampedDrag(_ translation: CGSize) -> CGSize {
        let len = hypot(translation.width, translation.height)
        guard len > kReticleMaxDragPixels else { return translation }
        let scale = kReticleMaxDragPixels / len
        return CGSize(width: translation.width * scale, height: translation.height * scale)
    }
}

// MARK: - AR 尺菜单（构建 31，苹果测距仪左上菜单钮进来）


private struct ARViewContainer: UIViewRepresentable {
    let model: ARMeasureModel

    func makeCoordinator() -> ARCoordinator {
        let coordinator = ARCoordinator(model: model)
        model.capturePhotoHandler = { [weak coordinator] in coordinator?.capturePhoto() }
        if model.mode == .length {
            model.pinsChanged = { [weak coordinator] in coordinator?.syncPinMembership() }
        }
        return coordinator
    }

    func makeUIView(context: Context) -> ARView {
        let arView = ARView(frame: .zero)
        arView.automaticallyConfigureSession = false

        // Manual length uses the captured frame's depth, not a temporal blend across an edge.
        let (configuration, depthSupported) = makeARLengthConfiguration(includeSmoothedDepth: false)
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
        coordinator.model.pinsChanged = nil
        coordinator.model.suspendLengthTracking()
        uiView.session.delegate = nil
        uiView.session.pause()
    }
}

private func checkedReticleSurface(
    data: ARDepthData, image: CVPixelBuffer, pixel: CGPoint, center: Float,
    intrinsics: simd_float3x3, transform: simd_float4x4
) -> (depth: Float, normal: ArPoint?, edge: Bool)? {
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
        return (center, nil, false)
    }
    let fit = matrix.inverse * rhs
    let z = 1 / fit.z
    guard z.isFinite, abs(z-center) <= 0.025 else {
        if split { return nil }
        return (center, nil, false)
    }
    let c = fit.z - fit.x * Float(pixel.x) - fit.y * Float(pixel.y)
    let n = intrinsics.transpose * SIMD3<Float>(fit.x, fit.y, c)
    let world = transform * SIMD4<Float>(-n.x, n.y, n.z, 0)
    let normal = simd_normalize(SIMD3<Float>(world.x, world.y, world.z))
    return (split ? z : center, normal, split)
}

// One immutable camera snapshot for rays, reticle, line clipping, dots and labels.
// This value lives only for the duration of the delegate callback.
struct RulerProjection {
    let camera: ARCamera
    let orientation: UIInterfaceOrientation
    let size: CGSize

    func project(_ world: ArPoint) -> CGPoint? {
        guard forwardDepth(world, cameraTransform: camera.transform) > 0 else { return nil }
        let p = camera.projectPoint(world, orientation: orientation, viewportSize: size)
        return p.x.isFinite && p.y.isFinite ? p : nil
    }

    func ray(_ target: CGPoint, display: CGAffineTransform) -> (ArPoint, ArPoint)? {
        let image = camera.imageResolution
        guard let pixel = reticleDepthPixel(screenPoint: target, viewportSize: size,
                                            displayTransform: display, depthSize: image) else { return nil }
        let c = camera.transform.columns.3
        let origin = ArPoint(c.x, c.y, c.z)
        let aim = unprojectDepthPoint(pixelX: Float(pixel.x), pixelY: Float(pixel.y),
                                      depth: 1, intrinsics: camera.intrinsics, cameraTransform: camera.transform)
        return (origin, (aim - origin).normalized)
    }
}

private func manualLengthDepth(frame: ARFrame, target: CGPoint, size: CGSize,
                               display: CGAffineTransform, lidar: Bool)
    -> (point: ArPoint?, depth: Float?, normal: ArPoint?, evidence: RulerEvidence) {
    guard lidar else { return (nil, nil, nil, .plain) }
    guard let data = frame.sceneDepth else { return (nil, nil, nil, .ambiguous) }
    let map = data.depthMap
    let dimensions = CGSize(width: CVPixelBufferGetWidth(map), height: CVPixelBufferGetHeight(map))
    guard let pixel = reticleDepthPixel(screenPoint: target, viewportSize: size,
                                        displayTransform: display, depthSize: dimensions) else {
        return (nil, nil, nil, .ambiguous)
    }
    let x = Int(pixel.x.rounded()), y = Int(pixel.y.rounded())
    guard let center = depthSample(x: x, y: y, depthData: data) else {
        // Never promote a lone floor ray behind a missing foreground sample.
        var nearby: [Float] = []
        for dy in -2...2 {
            for dx in -2...2 where dx != 0 || dy != 0 {
                if let z = depthValue(atPixelX: x + dx, y: y + dy, depthMap: map) {
                    nearby.append(z)
                }
            }
        }
        guard nearby.count >= 6 else { return (nil, nil, nil, .ambiguous) }
        // A low confidence center may veto the floor but never supplies a point.
        if let raw = depthValue(atPixelX: x, y: y, depthMap: map) { nearby.append(raw) }
        return (nil, nil, nil, .missingCenter(near: nearby.min(), far: nearby.max()))
    }
    let camera = frame.camera
    let k = scaledDepthIntrinsics(cameraIntrinsics: camera.intrinsics,
                                  imageSize: camera.imageResolution, depthSize: dimensions)
    guard let fit = checkedReticleSurface(data: data, image: frame.capturedImage, pixel: pixel,
                                          center: center, intrinsics: k, transform: camera.transform) else {
        return (nil, center, nil, .ambiguous)
    }
    let point = unprojectDepthPoint(pixelX: Float(pixel.x), pixelY: Float(pixel.y),
                                   depth: fit.depth, intrinsics: k, cameraTransform: camera.transform)
    return (point, fit.depth, fit.normal, fit.edge ? .edge : .plain)
}

/// Read the raw (not temporally smoothed) depth and confidence from one frame.
private func measuredForegroundEdge(frame: ARFrame, aim: CGPoint, size: CGSize,
                                    display: CGAffineTransform, hint: RulerEdgeHint?) -> (ArPoint, RulerEdgePixel)? {
    guard let data = frame.sceneDepth, let quality = data.confidenceMap else { return nil }
    let map = data.depthMap
    let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map)
    guard CVPixelBufferGetWidth(quality) == w, CVPixelBufferGetHeight(quality) == h,
          CVPixelBufferLockBaseAddress(map, .readOnly) == kCVReturnSuccess else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
    guard CVPixelBufferLockBaseAddress(quality, .readOnly) == kCVReturnSuccess else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(quality, .readOnly) }
    guard let z = CVPixelBufferGetBaseAddress(map),
          let q = CVPixelBufferGetBaseAddress(quality) else { return nil }
    let zs = CVPixelBufferGetBytesPerRow(map), qs = CVPixelBufferGetBytesPerRow(quality)
    guard let pixel = foregroundEdgePixel(aim: aim, viewport: size, display: display,
                                         width: w, height: h, hint: hint, read: { x, y in
        let depth = z.load(fromByteOffset: y*zs + x*4, as: Float.self)
        let confidence = q.load(fromByteOffset: y*qs + x, as: UInt8.self)
        return (depth, confidence >= UInt8(ARConfidenceLevel.medium.rawValue))
    }) else { return nil }
    let camera = frame.camera
    let k = scaledDepthIntrinsics(cameraIntrinsics: camera.intrinsics,
                                  imageSize: camera.imageResolution, depthSize: CGSize(width: w, height: h))
    // Also bound the lateral offset at long range, where 12 pt can span many centimeters.
    guard let center = reticleDepthPixel(screenPoint: aim, viewportSize: size, displayTransform: display,
                                         depthSize: CGSize(width: w, height: h)) else { return nil }
    let dx = (Float(pixel.x) - Float(center.x)) / k.columns.0.x
    let dy = (Float(pixel.y) - Float(center.y)) / k.columns.1.y
    guard simd_length(SIMD2<Float>(dx, dy)) * pixel.depth <= 0.04 else { return nil }
    let point = unprojectDepthPoint(pixelX: pixel.x, pixelY: pixel.y, depth: pixel.depth,
                                    intrinsics: k, cameraTransform: camera.transform)
    return (point, pixel)
}

// MARK: - AR 会话协调器：每帧管线 + RealityKit 实体同步

private final class ARCoordinator: NSObject, ARSessionDelegate {
    weak var arView: ARView?
    let model: ARMeasureModel

    private var rootAnchor: AnchorEntity?
    private var lastBuiltSceneVersion = -1
    /// 拍照存相册进行中（含权限弹窗等待），防止连点重复提交（构建 120）。
    private var isSavingPhoto = false

    // The stored instance is for removal only. Live poses come exclusively from frame.anchors.
    private var rulerAnchors: [UUID: ARAnchor] = [:]
    private var pointAnchors: [String: ARAnchor] = [:]  // protractor
    private var missingSince: TimeInterval?
    private var checkReason = ""
    private var surfaceTrack = RulerSurfaceTrack()

    private func supportedSurface(_ frame: ARFrame, target: CGPoint, size: CGSize,
                                display: CGAffineTransform, geometry: [HitCandidate],
                                estimated: [HitCandidate], conflict: inout Bool) -> HitCandidate? {
        checkReason = "No surface"
        let real = geometry.min(by: { $0.distance < $1.distance })
        guard let floor = real ?? estimated.min(by: { $0.distance < $1.distance }),
              let normal = floor.normal, floor.distance <= 5 else { return nil }
        checkReason = "Closer foreground"
        if estimated.contains(where: { $0.distance < floor.distance - 0.035 }) {
            conflict = true
            return nil
        }
        checkReason = "No depth / confidence"
        guard let data = frame.sceneDepth, let quality = data.confidenceMap else { return nil }
        let map = data.depthMap
        let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map)
        let dims = CGSize(width: w, height: h)
        guard CVPixelBufferGetWidth(quality) == w, CVPixelBufferGetHeight(quality) == h,
              let pixel = reticleDepthPixel(screenPoint: target, viewportSize: size,
                  displayTransform: display, depthSize: dims),
              CVPixelBufferLockBaseAddress(map, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        guard CVPixelBufferLockBaseAddress(quality, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(quality, .readOnly) }
        guard let z = CVPixelBufferGetBaseAddress(map),
              let q = CVPixelBufferGetBaseAddress(quality) else { return nil }
        let camera = frame.camera
        let k = scaledDepthIntrinsics(cameraIntrinsics: camera.intrinsics,
            imageSize: camera.imageResolution, depthSize: dims).inverse
        let t = camera.transform
        let origin = SIMD3<Float>(t.columns.3.x, t.columns.3.y, t.columns.3.z)
        let offset = simd_dot(normal, floor.position - origin)
        checkReason = "Grazing angle"
        guard abs(offset) > 0.08 else { return nil }
        let x = Int(pixel.x.rounded()), y = Int(pixel.y.rounded())
        let zs = CVPixelBufferGetBytesPerRow(map), qs = CVPixelBufferGetBytesPerRow(quality)
        var support = FloorSupport()
        for j in max(0, y-6)...min(h-1, y+6) {
            for i in max(0, x-6)...min(w-1, x+6) {
                let ray = k * SIMD3<Float>(Float(i), Float(j), 1)
                let world = t * SIMD4<Float>(ray.x, -ray.y, -1, 0)
                let direction = SIMD3<Float>(world.x, world.y, world.z)
                guard let expected = surfaceDepth(normal: normal, offset: offset, ray: direction) else { return nil }
                let depth = z.load(fromByteOffset: j*zs + i*4, as: Float.self)
                let confidence = q.load(fromByteOffset: j*qs + i, as: UInt8.self)
                support.add(dx: i-x, dy: j-y, depth: depth, expected: expected,
                            trusted: confidence >= UInt8(ARConfidenceLevel.medium.rawValue))
            }
        }
        checkReason = support.report
        conflict = support.hasConflict
        if real == nil {
            // No known geometry: require both a measured center and full support.
            return support.verified && support.compactVerified ? floor : nil
        }
        let vertical = abs(normal.y) < 0.15
        return support.verified || (vertical && support.compactVerified) ? floor : nil
    }

    private var lastDiagnostic: TimeInterval = 0
    private var previousFrameTime: TimeInterval?
    private var maxIntervalMS = 0
    private let diagnostics = Logger(subsystem: "com.lennywang1331.universalruler", category: "ARLength")

    // 自动识别（矩形）：Vision 在后台队列跑，结果带时间戳存下来，
    // 每帧只取新鲜的（0.5 秒内）做准星包含判定 + 停留计时。
    private let autoDetectQueue = DispatchQueue(label: "UniversalRuler.autoDetect", qos: .userInitiated)
    private var rectangleDetectionInFlight = false
    private var nextRectangleDetectionTime: TimeInterval = 0
    private var rectangleCandidates: [AutoRectangleCandidate] = []
    private var rectangleCandidatesAt: TimeInterval = 0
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
            surfaceTrack = RulerSurfaceTrack()
            if model.mode == .length && UserDefaults.standard.bool(forKey: "developerMode") {
                let message = String(describing: camera.trackingState)
                if model.diagnosticReport != message { model.diagnosticReport = message }
                ARMeasureModel.lastDiagnosticReport = message
            }
            if model.mode == .length {
                model.suspendLengthTracking()
                rootAnchor?.isEnabled = false
                return
            }
            model.clearReticle()
            updateLabelOverlays(arView: arView)
            updateProtractorDiscs(arView: arView)
            return
        }
        if let previousFrameTime, frame.timestamp > previousFrameTime {
            maxIntervalMS = max(maxIntervalMS, Int((frame.timestamp - previousFrameTime) * 1000))
        }
        previousFrameTime = frame.timestamp
        let cameraTransform = camera.transform
        let cameraPosition = SIMD3<Float>(cameraTransform.columns.3.x, cameraTransform.columns.3.y, cameraTransform.columns.3.z)
        let screenPoint = model.currentReticleScreenPoint()

        // Use the same viewport point for the LiDAR sample and the raycast.
        let orientation = arView.window?.windowScene?.interfaceOrientation ?? .portrait
        let displayTransform = frame.displayTransform(for: orientation, viewportSize: viewSize)
        let projection = model.mode == .length
            ? RulerProjection(camera: camera, orientation: orientation, size: viewSize) : nil
        if let projection {
            guard syncPointAnchors(frame: frame, projection: projection) else {
                surfaceTrack = RulerSurfaceTrack()
                rootAnchor?.isEnabled = false
                if model.previewingPins {
                    updateLabelOverlays(arView: arView, projection: projection)
                }
                if UserDefaults.standard.bool(forKey: "developerMode") {
                    let state = model.previewingPins ? "Anchor preview" : "Anchor unavailable"
                    let report = "\(state) · max Δt \(maxIntervalMS) ms"
                    if model.diagnosticReport != report { model.diagnosticReport = report }
                    ARMeasureModel.lastDiagnosticReport = report
                }
                return
            }
            rootAnchor?.isEnabled = true
        }
        var evidence: RulerEvidence = .plain
        var depthPoint: ArPoint?
        var depthZ: Float?

        var depthNormal: ArPoint?
        if model.mode == .length {
            let sampled = manualLengthDepth(frame: frame, target: screenPoint, size: viewSize,
                                            display: displayTransform, lidar: model.depthSupported)
            depthPoint = sampled.point
            depthZ = sampled.depth
            depthNormal = sampled.normal
            evidence = sampled.evidence
        } else if let depthData = frame.smoothedSceneDepth ?? frame.sceneDepth {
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
        let aimRay = projection?.ray(screenPoint, display: displayTransform)
        func hits(_ target: ARRaycastQuery.Target) -> [ARRaycastResult] {
            if let (origin, direction) = aimRay {
                return session.raycast(ARRaycastQuery(origin: origin, direction: direction,
                                                     allowing: target, alignment: .any))
            }
            if projection != nil { return [] }
            return arView.raycast(from: screenPoint, allowing: target, alignment: .any)
        }
        let geometryHits = hits(.existingPlaneGeometry)
            .map(hitCandidate(type: .existingPlaneGeometry, cameraPosition: cameraPosition))
        var estimatedHits = hits(.estimatedPlane)
            .map(hitCandidate(type: .estimatedPlane, cameraPosition: cameraPosition))

        checkReason = String(describing: evidence)
        let nearest = (geometryHits + estimatedHits).min { $0.distance < $1.distance }
        var conflict = false
        if projection != nil, depthPoint == nil, let nearest,
           !evidence.permits(forwardDepth(nearest.position, cameraTransform: cameraTransform)),
           let surface = supportedSurface(frame, target: screenPoint, size: viewSize,
                                          display: displayTransform, geometry: geometryHits,
                                          estimated: estimatedHits, conflict: &conflict) {
            // Draw verified geometry immediately. Only the third consecutive observation
            // can enter the usual placement stability and endpoint checks.
            estimatedHits = geometryHits.isEmpty ? [surface] : []
            evidence = surfaceTrack.observe(surface, time: frame.timestamp)
        } else {
            if conflict { evidence = .conflict }
            surfaceTrack = RulerSurfaceTrack()
        }

        // Compare the foreground with the center before committing to either.
        // A successful center fit can be the floor on the far side of a corner.
        if let projection, model.depthSupported {
            let hint = model.foregroundHint(at: frame.timestamp, cameraTransform: cameraTransform,
                                            project: projection.project)
            let rayZ = nearest.map { forwardDepth($0.position, cameraTransform: cameraTransform) }
            let fallback = evidence.needsEdgeSearch(rayDepth: rayZ)
            let splitCenter = depthPoint != nil && evidence == .edge
            if fallback || splitCenter || hint != nil,
               let (point, pixel) = measuredForegroundEdge(frame: frame, aim: screenPoint, size: viewSize,
                                                          display: displayTransform, hint: hint),
               pixel.preferred(over: fallback ? nil : (depthZ ?? rayZ), aim: screenPoint, hint: hint) {
                depthPoint = point
                depthZ = pixel.depth
                depthNormal = nil
                evidence = .foregroundEdge(screen: pixel.screen)
                let state = pixel.confirmedWithoutBackground ? "Reconfirmed" :
                    (hint?.matches(pixel) == true ? "Lock" : "Acquire")
                checkReason = state + String(format: " edge %.1f pt · ", Double(pixel.screen.distance(to: screenPoint))) + checkReason
            }
        }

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
            frameTime: projection == nil ? nil : frame.timestamp,
            evidence: evidence,
            project: { point in
                if let projection { return projection.project(point) }
                return arView.project(point)
            }
        )
        if projection != nil, frame.timestamp - lastDiagnostic > 0.20 {
            lastDiagnostic = frame.timestamp
            defer { maxIntervalMS = 0 }
            let lag = Int((ProcessInfo.processInfo.systemUptime - frame.timestamp) * 1000)
            let source = model.reticle?.source.label ?? "unresolved"
            let rayZ = (geometryHits + estimatedHits).map { forwardDepth($0.position, cameraTransform: cameraTransform) }.min() ?? 0
            let snapped = model.reticle?.snapKind == .endpoint
            if UserDefaults.standard.bool(forKey: "developerMode") {
                let values = String(format: "Z %.3f m · ray %.3f m · %d ms", depthZ ?? 0, rayZ, lag)
                let report = "\(model.placementStatus) · \(source) · \(surfaceTrack.count)/3\n\(values) · Δmax \(maxIntervalMS) ms\n\(checkReason)"
                model.diagnosticReport = report
                ARMeasureModel.lastDiagnosticReport = report
            }
            diagnostics.debug("frame=\(frame.timestamp) ageMs=\(lag) z=\(depthZ ?? 0) rayZ=\(rayZ) source=\(source, privacy: .public) snap=\(snapped)")
        }

        // --- 图形门控：准星停留在某条线段上时，才展示含该线段的图形 ---
        // nearSegment 在下面自动识别的门控里复用：准星附近有已量线段时，
        // 只展示 L/U 形补边，不展示自动识别的矩形，两边互不干扰。
        let nearSegment: ArSegment? = model.reticle.flatMap { nearestSegment(to: $0.position, in: model.segments) }
        model.updateActiveShapes(nearSegment: nearSegment)

        // --- 自动识别：矩形（Vision + 激光雷达深度）---
        updateAutoRectangleDetection(
            frame: frame, arView: arView,
            orientation: orientation, displayTransform: displayTransform,
            plane: plane
        )
        evaluateAutoDetection(arView: arView, now: frame.timestamp, shapesActive: nearSegment != nil)

        if model.mode == .angle { syncAngleAnchors(session: session) }
        updateLabelOverlays(arView: arView, projection: projection)

        // --- 量角器圆盘投影（构建 28）：顶点处半圆盘 + 刻度 + 弧 + 度数 ---
        updateProtractorDiscs(arView: arView)

        // --- 实体同步：线段（白）/ 补边（琥珀）/ 待定点（琥珀球）---
        if model.sceneVersion != lastBuiltSceneVersion {
            rebuildScene(arView: arView)
            lastBuiltSceneVersion = model.sceneVersion
        }
    }

    // Only user actions create/remove anchors. A missing observation never creates a new point.
    func syncPinMembership() {
        guard model.mode == .length, let session = arView?.session else { return }
        let roots = model.lengthPins.roots
        for (id, anchor) in rulerAnchors where roots[id] == nil {
            session.remove(anchor: anchor)
            rulerAnchors[id] = nil
        }
        for (id, root) in roots where rulerAnchors[id] == nil {
            let anchor = ARAnchor(transform: root.accepted)
            rulerAnchors[id] = anchor
            session.add(anchor: anchor)
        }
        if roots.isEmpty { missingSince = nil }
    }

    private func syncPointAnchors(frame: ARFrame, projection: RulerProjection) -> Bool {
        var poses: [UUID: simd_float4x4] = [:]
        if !rulerAnchors.isEmpty {
            let ids = Dictionary(uniqueKeysWithValues: rulerAnchors.map { ($0.value.identifier, $0.key) })
            for current in frame.anchors {
                guard let id = ids[current.identifier] else { continue }
                poses[id] = current.transform
                if frame.timestamp - lastDiagnostic > 0.5, let original = rulerAnchors[id] {
                    let a = original.transform.columns.3, b = current.transform.columns.3
                    if let before = projection.project(ArPoint(a.x, a.y, a.z)),
                       let after = projection.project(ArPoint(b.x, b.y, b.z)) {
                        let shift = Double(before.distance(to: after))
                        diagnostics.debug("anchor frame=\(frame.timestamp) shiftPt=\(shift) deltaM=\(simd_distance(a, b))")
                    }
                }
            }
        }
        let valid = model.syncLengthPoses(poses, time: frame.timestamp)
        if valid {
            if missingSince != nil && model.message == "Wait for the point to settle" { model.clearMessage() }
            missingSince = nil
        } else {
            if missingSince == nil { missingSince = frame.timestamp }
            if frame.timestamp - (missingSince ?? frame.timestamp) > 0.20, model.message == nil {
                model.setMessage("Wait for the point to settle")
            }
        }
        return valid
    }

    private func syncAngleAnchors(session: ARSession) {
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
        surfaceTrack = RulerSurfaceTrack()
        model.suspendLengthTracking()
        model.clearReticle()
        model.setMessage("Reopen AR to try again")
    }

    func sessionWasInterrupted(_ session: ARSession) {
        surfaceTrack = RulerSurfaceTrack()
        model.suspendLengthTracking()
        model.clearReticle()
        model.setMessage("AR interrupted")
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
        guard model.mode == .length, model.autoDetectSegments,
              !rectangleDetectionInFlight,
              frame.timestamp >= nextRectangleDetectionTime else { return }
        rectangleDetectionInFlight = true
        nextRectangleDetectionTime = frame.timestamp + 0.10
        let pixels = frame.capturedImage
        let camera = frame.camera
        let depthData = frame.smoothedSceneDepth ?? frame.sceneDepth
        let timestamp = frame.timestamp
        let size = arView.bounds.size
        autoDetectQueue.async { [weak self] in
            guard let self else { return }
            let request = VNDetectRectanglesRequest()
            request.minimumConfidence = 0.45
            request.quadratureTolerance = 35
            request.maximumObservations = 24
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
                // If noisy corner depths fail, retry on the tracked surface
                // only when every hit agrees with that surface.
                if measureRectangleCorners(corners) == nil,
                   let plane, let normal = plane.normal,
                   corners.allSatisfy({ abs(simd_dot($0 - plane.position, normal)) <= 0.04 }) {
                    let projected = normalized.compactMap { corner -> ArPoint? in
                        let uv = CGPoint(x: corner.x, y: 1 - corner.y).applying(displayTransform)
                        let point = CGPoint(x: uv.x * size.width, y: uv.y * size.height)
                        return resolveSurfacePoint(
                            screenPoint: point, viewSize: size, displayTransform: displayTransform,
                            depthData: nil, camera: camera, plane: plane, orientation: orientation
                        )?.point
                    }
                    corners = projected
                    allDepth = false
                }
                guard measureRectangleCorners(corners) != nil else { continue }
                candidates.append(AutoRectangleCandidate(corners: corners, source: allDepth ? .depth : .plane))
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.rectangleDetectionInFlight = false
                // Bridge a brief missed detection without refreshing its timestamp.
                if candidates.isEmpty && timestamp - self.rectangleCandidatesAt < 0.25 { return }
                self.rectangleCandidates = candidates
                self.rectangleCandidatesAt = timestamp
            }
        }
    }

    private func evaluateAutoDetection(arView: ARView, now: TimeInterval, shapesActive: Bool) {
        guard model.mode == .length, model.autoDetectSegments,
              !shapesActive else {
            model.updateAutoRectangle(nil, now: now)
            return
        }
        let target = model.reticle?.screenPoint
        guard let target else {
            model.updateAutoRectangle(nil, now: now)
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

    }

    // MARK: 命中转换

    private func hitCandidate(type: HitType, cameraPosition: SIMD3<Float>) -> (ARRaycastResult) -> HitCandidate {
        makeARHitCandidate(type: type, cameraPosition: cameraPosition)
    }

    private func nearestSegment(to point: ArPoint, in segments: [ArSegment]) -> ArSegment? {
        var nearest: ArSegment?
        var nearestDist = kSegmentProximityMeters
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

    private func updateLabelOverlays(arView: ARView, projection: RulerProjection? = nil) {
        let cameraForOverlay = projection?.camera ?? arView.session.currentFrame?.camera
        func project(_ point: ArPoint) -> CGPoint? {
            if let projection { return projection.project(point) }
            return arView.project(point)
        }
        func visible(_ point: ArPoint) -> CGPoint? {
            guard let p = project(point), arView.bounds.contains(p) else { return nil }
            return p
        }
        // 屏幕上线段的虚线（黄色细虚线，View 按它画）+ 药丸标签。
        // 构建 32：端点出屏幕/到镜头后面时贴边裁剪，线和标签照常显示
        // （此前 projectIfVisible 出界就返回 nil，整条线直接消失；
        // 用户：点跑屏幕外也要有线）。标签贴在裁剪后线段的中点。
        var lines: [SegmentLineOverlay] = []
        var overlays: [LabelOverlay] = []
        // 端点圆点与虚线同层同投影（构建 37），不再用 3D 小球，
        // 免得两路渲染差一帧、点和线端分开。
        var dots: [EndpointDotOverlay] = []
        func dotScale(_ world: ArPoint) -> CGFloat {
            guard model.mode == .length, let camera = cameraForOverlay else { return 1 }
            return SegmentLineOverlay.scale(1 / CGFloat(max(0.05, forwardDepth(world, cameraTransform: camera.transform))))
        }
        for segment in model.segments {
            if let (from, to, start, end) = clippedScreenSegment(arView: arView, from: segment.from, to: segment.to, projection: projection) {
                // Only actual endpoints of a visible stroke can have white dots.
                if let pose = cameraForOverlay?.transform {
                    func appendDot(_ world: ArPoint, _ tip: CGPoint, _ suffix: String, _ scale: CGFloat) {
                        guard visibleSegmentTip(world, cameraTransform: pose, tip: tip,
                                                otherTip: suffix == "from" ? to : from,
                                                bounds: arView.bounds, project: project) else { return }
                        dots.append(EndpointDotOverlay(id: "seg-\(segment.id)-\(suffix)", point: tip,
                                                       isPending: false, scale: scale))
                    }
                    appendDot(segment.from, from, "from", start)
                    appendDot(segment.to, to, "to", end)
                }
                lines.append(SegmentLineOverlay(id: "seg-\(segment.id)", from: from, to: to, startScale: start, endScale: end))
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
           let (from, to, start, end) = clippedScreenSegment(
               arView: arView, from: pending, to: reticle.position,
               toScreenPoint: reticle.screenPoint, projection: projection
           ) {
            lines.append(SegmentLineOverlay(id: "pending", from: from, to: to, startScale: start, endScale: end))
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
        var direction: Double?
        if model.mode == .length, let pending = model.pendingPoint,
           let camera = cameraForOverlay, case .normal = camera.trackingState {
            let local = camera.viewMatrix(for: projection?.orientation ?? .portrait) * SIMD4<Float>(pending, 1)
            if local.z >= 0 || visible(pending) == nil {
                direction = startBearing(x: local.x, y: local.y)
            }
        }
        if model.startDirection != direction { model.startDirection = direction }
        if let pending = model.pendingPoint, direction == nil,
           let point = visible(pending) {
            dots.append(EndpointDotOverlay(id: "pending", point: point, isPending: true, scale: dotScale(pending)))
        }
        if model.previewingPins {
            model.publishOverlay(RulerOverlay(lines: lines, dots: dots, labels: overlays))
            return
        }
        for shape in model.activeShapes {
            if let point = visible(shape.center) {
                overlays.append(LabelOverlay(
                    id: "shape-\(shape.id)",
                        text: formatArArea(shape.areaSquareMeters, unit: model.unit),
                    point: point,
                    tint: .amber
                ))
            }
        }
        if model.mode != .laser, let rect = model.detectedRectangle {
            for i in rect.corners.indices {
                let from = rect.corners[i], to = rect.corners[(i + 1) % rect.corners.count]
                if let point = visible(from.midpoint(to)) {
                    overlays.append(LabelOverlay(
                        id: "rect-side-\(i)",
                        text: formatArDistance(Double(from.distance(to: to)), unit: model.unit),
                        point: point,
                        tint: .cyan
                    ))
                }
            }
            if let point = visible(rect.center) {
                overlays.append(LabelOverlay(
                    id: "rect-area",
                        text: formatArArea(rect.areaSquareMeters, unit: model.unit),
                    point: point,
                    tint: .cyan
                ))
            }
        }
        model.publishOverlay(RulerOverlay(lines: lines, dots: dots, labels: overlays))
    }

    /// 世界点投影到屏幕；点在相机后方或屏幕外时返回 nil。
    private func projectIfVisible(arView: ARView, world: ArPoint) -> CGPoint? {
        arProjectIfVisible(arView: arView, world: world)
    }

    /// 3D 线段裁剪到屏幕内（构建 32）：端点出屏幕或到镜头后面时贴边
    /// 裁剪，屏幕内那一段照常画；整段在镜头后面/屏幕外返回 nil。
    /// toScreenPoint 非 nil 时（待定段连到准星），末端固定用它，
    /// 不投影 to，沿用原画法（线连到准星点）。
    private func clippedScreenSegment(
        arView: ARView, from: ArPoint, to: ArPoint, toScreenPoint: CGPoint? = nil,
        projection: RulerProjection? = nil
    ) -> (CGPoint, CGPoint, CGFloat, CGFloat)? {
        arClippedScreenSegment(
            arView: arView, from: from, to: to,
            toScreenPoint: toScreenPoint, usePerspectiveScale: model.mode == .length,
            projection: projection
        )
    }

    /// 药丸标签位置钳制在屏幕内（留出药丸半宽/半高），贴边时不被裁掉。
    private func clampedLabelPoint(_ point: CGPoint, in bounds: CGRect) -> CGPoint {
        arClampedLabelPoint(point, in: bounds)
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
        guard !isSavingPhoto else { return }
        guard let arView else {
            model.setMessage("Capture failed. Try again.")
            return
        }
        isSavingPhoto = true
        let capturedOverlay = model.mode == .length ? model.overlay : nil
        let capturedSize = model.viewSize
        arView.snapshot(saveToHDR: false) { [weak self] image in
            DispatchQueue.main.async {
                guard let self else { return }
                guard let image else {
                    self.isSavingPhoto = false
                    self.model.setMessage("Capture failed. Try again.")
                    return
                }
                let finalImage = self.drawMeasurementOverlay(on: image, overlay: capturedOverlay ?? self.model.overlay,
                                                              viewSize: capturedOverlay == nil ? self.model.viewSize : capturedSize)
                self.saveToPhotos(finalImage)
            }
        }
    }

    /// 存相册前先确认「添加照片」权限（构建 120）：以前直接 performChanges，
    /// 权限被拒/受限时系统不会再弹窗，回调只给 success=false，界面永远只显示
    /// 「保存失败」，用户也不知道去设置里开。现在按授权状态分流：
    /// 未决定 → 主动申请 addOnly；被拒 → 直接提示去设置；允许 → 保存并把真实错误打进日志。
    private func saveToPhotos(_ image: UIImage) {
        switch PHPhotoLibrary.authorizationStatus(for: .addOnly) {
        case .authorized, .limited:
            performPhotoSave(image)
        case .notDetermined:
            // 没问过就直接弹系统「允许添加照片」弹窗（构建 134）。
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if status == .authorized || status == .limited {
                        self.performPhotoSave(image)
                    } else {
                        self.handlePhotoDenied()
                    }
                }
            }
        case .denied, .restricted:
            handlePhotoDenied()
        @unknown default:
            isSavingPhoto = false
            model.setMessage("Save failed")
        }
    }

    /// 相册权限被拒：弹不出系统允许框了，直接跳到本 App 的设置页让用户把照片权限打开（构建 134）。
    private func handlePhotoDenied() {
        isSavingPhoto = false
        model.setMessage("Allow photo access in Settings")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        }
    }

    private func performPhotoSave(_ image: UIImage) {
        PHPhotoLibrary.shared().performChanges({
            PHAssetChangeRequest.creationRequestForAsset(from: image)
        }) { [weak self] success, error in
            if !success {
                NSLog("UniversalRuler: save photo failed: %@", error?.localizedDescription ?? "unknown error")
            }
            let nsError = error as NSError?
            let permissionError = nsError?.domain == PHPhotosErrorDomain && (nsError?.code == 3311 || nsError?.code == 3312)
            DispatchQueue.main.async {
                guard let self else { return }
                if success {
                    self.isSavingPhoto = false
                    self.model.setMessage("Saved to Photos")
                } else if permissionError {
                    // 保存时才暴露权限问题，同样直接跳设置页（构建 134）。
                    self.handlePhotoDenied()
                } else {
                    self.isSavingPhoto = false
                    self.model.setMessage("Save failed")
                }
            }
        }
    }

    private func drawMeasurementOverlay(on image: UIImage, overlay: RulerOverlay, viewSize: CGSize) -> UIImage {
        let size = image.size
        let scale = viewSize.width > 0 ? size.width / viewSize.width : 1
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
            let cg = UIGraphicsGetCurrentContext()
            guard let cg else { return }
            // 黄色细虚线：与屏幕覆盖层同一份端点坐标。
            cg.setStrokeColor(UIColor.yellow.cgColor)
        cg.setLineCap(.round)
        for line in overlay.lines {
            line.forEachDash { a, b, width in
                cg.setLineWidth(width * scale)
                cg.move(to: CGPoint(x: a.x * scale, y: a.y * scale))
                cg.addLine(to: CGPoint(x: b.x * scale, y: b.y * scale))
                cg.strokePath()
            }
        }
            // 端点圆点：与屏幕覆盖层同一份坐标（构建 37）。
            for dot in overlay.dots {
            let radius = dot.diameter * scale / 2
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
            for overlay in overlay.labels {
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

// MARK: - 共享 AR 尺视觉覆盖层与会话辅助（AR 尺 / 测物体统一标准）

func arLabelColor(for tint: LabelTint) -> Color {
    switch tint {
    case .white: return .white
    case .amber: return Color(red: 0.95, green: 0.65, blue: 0.1)
    case .cyan: return Color(red: 0.35, green: 0.85, blue: 1.0)
    }
}

/// AR 尺标准瞄点覆盖层：贴面椭圆圆盘 + 白点/吸附绿点，无目标时灰圈 50% 透明。
struct ARReticleOverlayView: View {
    let reticle: ReticleState?
    let aimScreenPoint: CGPoint

    var disc: RulerDisc? = nil
    var previewOnly = false

    var body: some View {
        if let shape = disc ?? reticle.map({ RulerDisc(diameter: $0.diameter, ratio: $0.discRatio, rotation: $0.rotation) }) {
            let center = reticle?.screenPoint ?? aimScreenPoint
            Ellipse()
                .stroke(.white, lineWidth: 3)
                .shadow(color: .black.opacity(0.85), radius: 2)
                .frame(width: shape.diameter, height: max(shape.diameter * CGFloat(shape.ratio), 4))
                .rotationEffect(.radians(shape.rotation))
                .position(center)
            if previewOnly {
                let edge = reticle?.source == .foregroundEdge && reticle?.snapKind == SnapKind.none
                Circle().strokeBorder(edge ? Color.yellow : Color.white, lineWidth: edge ? 2 : 1.5)
                    .frame(width: edge ? 9 : 7, height: edge ? 9 : 7)
                    .shadow(color: .black, radius: 1)
                    .position(center)
            } else if let reticle, reticle.source == .foregroundEdge, reticle.snapKind == .none {
                Circle()
                    .fill(.yellow)
                    .frame(width: 9, height: 9)
                    .overlay(Circle().stroke(.black.opacity(0.7), lineWidth: 1))
                    .position(center)
            } else if let reticle, reticle.snapKind != .none {
                Circle()
                    .fill(.green)
                    .frame(width: 10, height: 10)
                    .position(center)
            } else {
                Circle()
                    .fill(.white)
                    .frame(width: 8, height: 8)
                    .overlay(Circle().stroke(.black.opacity(0.65), lineWidth: 1))
                    .position(center)
            }
        } else {
            ZStack {
                Circle().stroke(.gray, lineWidth: 2).frame(width: 48, height: 48)
                Circle().fill(.gray).frame(width: 8, height: 8)
            }
            .opacity(0.5)
            .shadow(color: .black, radius: 2)
            .position(aimScreenPoint)
        }
    }
}

/// AR 尺标准黄色细虚线（带透视缩放，与苹果测距仪同款）。
struct ARSegmentLinesCanvas: View {
    let lines: [SegmentLineOverlay]

    var body: some View {
        Canvas { context, _ in
            for line in lines {
                line.forEachDash { a, b, width in
                    var path = Path()
                    path.move(to: a)
                    path.addLine(to: b)
                    context.stroke(path, with: .color(.yellow),
                                   style: StrokeStyle(lineWidth: width, lineCap: .round))
                }
            }
        }
    }
}

/// AR 尺标准端点圆点（同层同投影，待定点琥珀大点、已完成白点）。
struct AREndpointDotsOverlayView: View {
    let dots: [EndpointDotOverlay]

    var body: some View {
        ForEach(dots) { dot in
            Circle()
                .fill(dot.isPending
                    ? Color(red: 0.95, green: 0.65, blue: 0.1)
                    : Color.white)
                .overlay(
                    Circle().stroke(.black.opacity(0.25), lineWidth: 1)
                )
                .frame(width: dot.diameter, height: dot.diameter)
                .position(dot.point)
        }
    }
}

/// AR 尺标准药丸尺寸标签（用户线段白底黑字，实时拉线 70% 透明）。
struct ARLabelOverlaysView: View {
    let overlays: [LabelOverlay]

    var body: some View {
        ForEach(overlays) { overlay in
            let light = overlay.tint == .white
            Text(overlay.text)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(light ? .black : arLabelColor(for: overlay.tint))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(light ? Color.white.opacity(0.92) : .black.opacity(0.55), in: Capsule())
                .opacity(overlay.id == "pending" ? 0.7 : 1)
                .position(overlay.point)
        }
    }
}

/// 构造与 AR 尺完全一致的 ARWorldTrackingConfiguration（含 LiDAR 深度与网格）。
func makeARLengthConfiguration(includeSmoothedDepth: Bool) -> (configuration: ARWorldTrackingConfiguration, depthSupported: Bool) {
    let configuration = ARWorldTrackingConfiguration()
    configuration.planeDetection = [.horizontal, .vertical]
    if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
        configuration.sceneReconstruction = .mesh
    }
    let depthSupported = ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)
    if depthSupported {
        // 只请求一路深度（构建 127）：能用平滑深度就只要平滑深度，
        // 不再同时请求原始+平滑两份深度图，省一份深度处理的算力和内存。
        if includeSmoothedDepth,
           ARWorldTrackingConfiguration.supportsFrameSemantics([.sceneDepth, .smoothedSceneDepth]) {
            configuration.frameSemantics.insert(.smoothedSceneDepth)
        } else {
            configuration.frameSemantics.insert(.sceneDepth)
        }
    }
    return (configuration, depthSupported)
}

/// 按 AR 尺长度模式完全一致的方式采样中心点 LiDAR 深度与表面法线。
func sampleARLengthDepth(
    frame: ARFrame,
    screenPoint: CGPoint,
    viewSize: CGSize,
    displayTransform: CGAffineTransform,
    cameraPosition: ArPoint
) -> (depthPoint: ArPoint?, depthZ: Float?, depthNormal: ArPoint?) {
    let camera = frame.camera
    let cameraTransform = camera.transform
    for candidate in [frame.smoothedSceneDepth, frame.sceneDepth] {
        guard let data = candidate else { continue }
        let map = data.depthMap
        let depthSize = CGSize(width: CVPixelBufferGetWidth(map), height: CVPixelBufferGetHeight(map))
        guard let pixel = reticleDepthPixel(screenPoint: screenPoint, viewportSize: viewSize,
                                            displayTransform: displayTransform, depthSize: depthSize) else { continue }
        let x = Int(pixel.x.rounded()), y = Int(pixel.y.rounded())
        guard let z = depthSample(x: x, y: y, depthData: data) else { continue }
        let k = scaledDepthIntrinsics(cameraIntrinsics: camera.intrinsics,
                                      imageSize: camera.imageResolution, depthSize: depthSize)
        let depthPoint = unprojectDepthPoint(pixelX: Float(pixel.x), pixelY: Float(pixel.y), depth: z,
                                             intrinsics: k, cameraTransform: cameraTransform)
        let depthNormal = depthSurfaceNormal(depthMap: map, intrinsics: k, cameraTransform: cameraTransform,
                                             cameraPosition: cameraPosition, sampleX: x, sampleY: y)
        return (depthPoint, z, depthNormal)
    }
    return (nil, nil, nil)
}

func makeARHitCandidate(type: HitType, cameraPosition: SIMD3<Float>) -> (ARRaycastResult) -> HitCandidate {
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

func arProjectIfVisible(arView: ARView, world: ArPoint) -> CGPoint? {
    guard let point = arView.project(world) else { return nil }
    guard arView.bounds.contains(point) else { return nil }
    return point
}

func arClippedScreenSegment(
    arView: ARView,
    from: ArPoint,
    to: ArPoint,
    toScreenPoint: CGPoint? = nil,
    usePerspectiveScale: Bool = true,
    projection: RulerProjection? = nil
) -> (CGPoint, CGPoint, CGFloat, CGFloat)? {
    guard let edge = arProjectedEdge(arView: arView, from: from, to: to, toScreenPoint: toScreenPoint,
                                     projection: projection) else { return nil }
    guard usePerspectiveScale, let z = edge.inverseDepth else { return (edge.from, edge.to, 1, 1) }
    return (edge.from, edge.to, SegmentLineOverlay.scale(z.start), SegmentLineOverlay.scale(z.end))
}

// 裁剪后保留真实逆深度；线宽比例有上下限，不能用来倒推遮挡深度。
func arProjectedEdge(
    arView: ARView, from: ArPoint, to: ArPoint, toScreenPoint: CGPoint? = nil,
    projection: RulerProjection? = nil
) -> (from: CGPoint, to: CGPoint, inverseDepth: (start: CGFloat, end: CGFloat)?)? {
    let bounds = arView.bounds
    guard bounds.width > 0, bounds.height > 0 else { return nil }
    var a = from
    var b = to
    let cameraTransform = projection?.camera.transform ?? arView.session.currentFrame?.camera.transform
    func project(_ point: ArPoint) -> CGPoint? {
        if let projection { return projection.project(point) }
        return arView.project(point)
    }
    if let cameraTransform {
        let nearDepth = segmentNearDepth
        let da = forwardDepth(a, cameraTransform: cameraTransform)
        let db = forwardDepth(b, cameraTransform: cameraTransform)
        if da < nearDepth, db < nearDepth { return nil }
        if da < nearDepth {
            a = a + (b - a) * ((nearDepth - da) / (db - da))
        } else if db < nearDepth {
            b = b + (a - b) * ((nearDepth - db) / (da - db))
        }
    }
    guard let pa = project(a) else { return nil }
    let pb: CGPoint
    if let toScreenPoint {
        pb = toScreenPoint
    } else {
        guard let projected = project(b) else { return nil }
        pb = projected
    }
    guard let (p, q) = clipSegmentToRect(pa, pb, rect: bounds) else { return nil }
    guard let cameraTransform else { return (p, q, nil) }
    let inverseA = 1 / CGFloat(max(segmentNearDepth, forwardDepth(a, cameraTransform: cameraTransform)))
    let inverseB = 1 / CGFloat(max(segmentNearDepth, forwardDepth(b, cameraTransform: cameraTransform)))
    let span = max(0.001, pa.distance(to: pb))
    func inverseDepth(at pixel: CGPoint) -> CGFloat {
        let t = min(1, pa.distance(to: pixel) / span)
        return (1 - t) * inverseA + t * inverseB
    }
    return (p, q, (inverseDepth(at: p), inverseDepth(at: q)))
}

func arClampedLabelPoint(_ point: CGPoint, in bounds: CGRect) -> CGPoint {
    let inset = bounds.insetBy(dx: 44, dy: 18)
    guard !inset.isEmpty else { return point }
    return CGPoint(
        x: min(max(point.x, inset.minX), inset.maxX),
        y: min(max(point.y, inset.minY), inset.maxY)
    )
}

private struct LaserReadoutGlass: ViewModifier {
    let available: Bool
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.tint(Color.black.opacity(available ? 0.40 : 0.24)), in: shape)
        } else {
            content.background(.ultraThinMaterial, in: shape)
                .background(Color.black.opacity(0.42), in: shape)
                .overlay(shape.strokeBorder(.white.opacity(0.32), lineWidth: 1))
        }
    }
}
