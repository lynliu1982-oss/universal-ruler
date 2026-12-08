import ARKit
import Combine
import CoreGraphics
import CoreVideo
import Foundation
import simd

// MARK: - AR 尺纯逻辑层
//
// 本文件放全部可脱离 ARKit 会话单独推理的逻辑（点/向量运算、吸附、
// 同平面判定、图形识别、落点平滑与稳定、深度图采样与反投影）。
// ARMeasureView.swift 只负责：ARView 会话、每帧 raycast / 深度采样、
// RealityKit 实体同步、SwiftUI 覆盖层与手势。
//
// 内部距离统一用米；角度用度。

// MARK: 点与向量（SIMD3<Float> 即 ArPoint）

/// 世界坐标点（米）。直接用 SIMD3<Float>，与 ARKit / RealityKit 同构，
/// 不再另包一层结构体，避免两套坐标来回换算出错。
typealias ArPoint = SIMD3<Float>

extension SIMD3 where Scalar == Float {
    /// 到另一点的欧氏距离（米）。
    func distance(to other: SIMD3<Float>) -> Float {
        simd_distance(self, other)
    }

    /// 与另一点的中点。
    func midpoint(_ other: SIMD3<Float>) -> SIMD3<Float> {
        (self + other) * 0.5
    }

    /// 单位向量；零向量退回朝上，避免除零。
    var normalized: SIMD3<Float> {
        let l = simd_length(self)
        guard l > 1e-9 else { return SIMD3<Float>(0, 1, 0) }
        return self / l
    }
}

/// 两个向量之间的夹角（度，0~180）。
func angleBetween(_ a: ArPoint, _ b: ArPoint) -> Double {
    let denom = simd_length(a) * simd_length(b)
    guard denom > 1e-9 else { return 0 }
    let cosValue = min(1, max(-1, simd_dot(a, b) / denom))
    return Double(acos(cosValue)) * 180 / Double.pi
}

// MARK: 单位与格式化

/// 按当前单位格式化距离（苹果测距仪的写法：厘米一位小数，英寸两位小数）。
func formatArDistance(_ meters: Double, unit: RulerUnit) -> String {
    switch unit {
    case .cm:
        return String(format: "%.1f 厘米", meters * 100)
    case .inch:
        return String(format: "%.2f 英寸", meters * 100 / 2.54)
    }
}

/// 面积格式化（苹果测距仪的写法）：厘米一位小数，英寸两位小数。
func formatArArea(_ sqMeters: Double, unit: RulerUnit) -> String {
    switch unit {
    case .cm:
        return String(format: "%.1f 平方厘米", sqMeters * 10_000)
    case .inch:
        return String(format: "%.2f 平方英寸", sqMeters * 1550.0031)
    }
}

// MARK: 线段与测量状态

/// 两个点之间的一段距离。
struct ArSegment: Identifiable {
    /// 线段编号（量完一条加一），橡皮擦按它删。
    let id: Int
    let from: ArPoint
    let to: ArPoint

    var meters: Double { Double(from.distance(to: to)) }
    var midpoint: ArPoint { from.midpoint(to) }
}

func pointToSegmentDistance(_ p: ArPoint, _ s: ArSegment) -> Float {
    let v = s.to - s.from
    let lenSq = simd_dot(v, v)
    guard lenSq > 1e-12 else { return p.distance(to: s.from) }
    var t = simd_dot(p - s.from, v) / lenSq
    t = min(1, max(0, t))
    return p.distance(to: s.from + t * v)
}

// MARK: 夹角（构建 28）

/// 两段共用一个端点时自动出的夹角：顶点是共用端点，两条边
/// 分别指向两段的另一端；角度 0~180°。
struct ArAngle: Identifiable, Equatable {
    /// "angle-<小段号>-<大段号>"；实时预览固定为 "live"。
    let id: String
    let vertex: ArPoint
    let firstEnd: ArPoint
    let secondEnd: ArPoint
    let degrees: Double
    let firstSegmentId: Int
    let secondSegmentId: Int

    /// 第一条边的方向（顶点 → 另一端），单位向量。
    var firstDirection: ArPoint { (firstEnd - vertex).normalized }
    /// 第二条边的方向，单位向量。
    var secondDirection: ArPoint { (secondEnd - vertex).normalized }
}

/// 共用端点的判定距离（米）：端点吸附把新点精确放到已有端点上，
/// 共用端点本来就是同一个坐标；1cm 容差只防浮点/投影抖动。
let kSharedEndpointToleranceMeters: Float = 0.01
/// 构成角度的边最短长度（米）：短于它不算角，放点抖动会造出假角。
let kMinAngleRayMeters: Float = 0.01

/// 从已完成线段里算出全部共用端点夹角（0~180°）。
/// 每对共用端点的线段出一个角；连着量一圈，每个拐点都出角。
func anglesFromSegments(_ segments: [ArSegment]) -> [ArAngle] {
    var out: [ArAngle] = []
    for i in segments.indices {
        for j in (i + 1)..<segments.count {
            let a = segments[i], b = segments[j]
            // 四种端点组合里找共用端点（一段抵两段的重复边只算一次）。
            let combos: [(ArPoint, ArPoint, ArPoint, ArPoint)] = [
                (a.from, a.to, b.from, b.to),
                (a.from, a.to, b.to, b.from),
                (a.to, a.from, b.from, b.to),
                (a.to, a.from, b.to, b.from),
            ]
            for (sharedA, otherA, sharedB, otherB) in combos {
                guard sharedA.distance(to: sharedB) <= kSharedEndpointToleranceMeters else { continue }
                let vertex = sharedA.midpoint(sharedB)
                let rayA = otherA - vertex, rayB = otherB - vertex
                guard simd_length(rayA) >= kMinAngleRayMeters,
                      simd_length(rayB) >= kMinAngleRayMeters else { break }
                let degrees = angleBetween(rayA, rayB)
                let first = a.id < b.id ? (end: otherA, id: a.id) : (end: otherB, id: b.id)
                let second = a.id < b.id ? (end: otherB, id: b.id) : (end: otherA, id: a.id)
                out.append(ArAngle(
                    id: "angle-\(min(a.id, b.id))-\(max(a.id, b.id))",
                    vertex: vertex, firstEnd: first.end, secondEnd: second.end,
                    degrees: degrees, firstSegmentId: first.id, secondSegmentId: second.id
                ))
                break
            }
        }
    }
    return out
}

/// 角度格式化：一位小数 + 度（和长度一位小数同一口径）。
func formatArAngle(_ degrees: Double) -> String {
    String(format: "%.1f°", degrees)
}

/// 两点成一段；旧线段全保留；撤销只撤未成段的待定点。
final class ArMeasurement {
    private(set) var completed: [ArSegment] = []
    private(set) var current: [ArPoint] = []
    private var nextSegmentId = 1

    /// 已完成线段的全部端点，供端点靠拢用（不含正在量的第一个点，
    /// 否则第二点靠回起点会量出一条长度为 0 的线段）。
    var completedEndpoints: [ArPoint] {
        completed.flatMap { [$0.from, $0.to] }
    }

    var hasPendingPoint: Bool { !current.isEmpty }
    var isEmpty: Bool { completed.isEmpty && current.isEmpty }

    var totalMeters: Double { completed.reduce(0) { $0 + $1.meters } }
    var lastSegmentMeters: Double? { completed.last?.meters }

    /// 放一个点：没有待定点时记为新线段的起点；已有待定点时与它成段。
    /// 成段时返回那条线段，否则返回 nil。
    @discardableResult
    func addPoint(_ point: ArPoint) -> ArSegment? {
        guard let first = current.first else {
            current.append(point)
            return nil
        }
        current.removeAll()
        return addSegment(from: first, to: point)
    }

    @discardableResult
    func addSegment(from: ArPoint, to: ArPoint) -> ArSegment {
        let segment = ArSegment(id: nextSegmentId, from: from, to: to)
        nextSegmentId += 1
        completed.append(segment)
        return segment
    }

    /// 撤销上一个还没成段的点；没有待定点时什么都不做。
    func undo() {
        if !current.isEmpty { current.removeLast() }
    }

    /// 橡皮擦：删掉一条已完成的整条线段，其他线段不动。
    func removeSegment(id: Int) {
        completed.removeAll { $0.id == id }
    }

    /// 找到离 point 最近的线段，在 maxDistance 内返回它，否则返回 nil。
    func findSegmentNear(_ point: ArPoint, maxDistance: Float = kErasePickRadiusMeters) -> ArSegment? {
        var nearest: ArSegment?
        var nearestDist = maxDistance
        for s in completed {
            let d = pointToSegmentDistance(point, s)
            if d < nearestDist {
                nearestDist = d
                nearest = s
            }
        }
        return nearest
    }

    func clear() {
        completed.removeAll()
        current.removeAll()
    }
}

// MARK: 命中候选与落点选择

/// raycast 命中的类型。只认已检测平面的实际几何/实际范围；
/// 估算平面只做后备；特征点本身不当落点，只做吸附参考。
enum HitType {
    case existingPlaneGeometry
    case existingPlaneInfinite
    case estimatedPlane
    case featurePoint
}

/// 一次 raycast 命中的一个候选落点（纯数据）。
struct HitCandidate {
    let type: HitType
    let position: ArPoint
    /// 命中平面的单位法线（平面类命中才有，取自命中变换的 Y 轴）。
    let normal: ArPoint?
    /// 已检测平面的锚点标识（只有 existingPlane 类命中才有）。
    let planeId: UUID?
    /// 相机到命中点的距离（米）。
    let distance: Float
    /// 已检测平面锚点的中心 / 范围 / 变换（范围校验用；平面在局部 XZ 面上）。
    let planeCenter: ArPoint?
    let planeExtent: ArPoint?
    let planeTransform: simd_float4x4?
}

/// 命中类型优先级：已检测平面（范围内/几何）> 已检测平面（无限延伸）
/// > 估算平面 > 特征点。
private let kHitTypePriority: [HitType] = [
    .existingPlaneGeometry,
    .existingPlaneInfinite,
    .estimatedPlane,
    .featurePoint,
]

func selectBestHitIndex(_ types: [HitType]) -> Int {
    var bestIndex = -1
    var bestPriority = kHitTypePriority.count
    for (i, t) in types.enumerated() {
        if let p = kHitTypePriority.firstIndex(of: t), p < bestPriority {
            bestPriority = p
            bestIndex = i
        }
    }
    return bestIndex
}

/// 平面范围校验容差：命中点落在实测矩形外 5 厘米内还算在范围内。
let kPlaneExtentToleranceMeters: Float = 0.05

/// 命中点是否落在已检测平面的实测矩形内：把命中点换到锚点局部坐标，
/// 看 x/z 是否在 center ± extent/2（+ 容差）里。平面在局部 XZ 面上，y 不管。
func isHitWithinPlaneExtent(
    hit: ArPoint,
    planeCenter: ArPoint,
    planeExtent: ArPoint,
    planeTransform: simd_float4x4,
    tolerance: Float = kPlaneExtentToleranceMeters
) -> Bool {
    let local4 = planeTransform.inverse * SIMD4<Float>(hit.x, hit.y, hit.z, 1)
    let dx = abs(local4.x - planeCenter.x)
    let dz = abs(local4.z - planeCenter.z)
    return dx <= planeExtent.x / 2 + tolerance
        && dz <= planeExtent.z / 2 + tolerance
}

/// 这个命中不靠深度验证、直接就能当落点吗：
/// - existingPlaneGeometry：ARKit 已保证命中在实测几何内，有锚点数据时
///   再过一道矩形校验；
/// - existingPlaneInfinite（无限延伸）：必须有锚点数据且命中在实测矩形内，
///   超出范围的不算落点；没锚点数据就没法校验，也不认；
/// - 估算平面：无限延伸、没有实测范围，预览里不认，只做放点时的后备。
func isPlaceableWithoutDepth(_ h: HitCandidate) -> Bool {
    switch h.type {
    case .existingPlaneGeometry:
        if let c = h.planeCenter, let e = h.planeExtent, let t = h.planeTransform {
            return isHitWithinPlaneExtent(hit: h.position, planeCenter: c, planeExtent: e, planeTransform: t)
        }
        return true
    case .existingPlaneInfinite:
        guard let c = h.planeCenter, let e = h.planeExtent, let t = h.planeTransform else {
            return false
        }
        return isHitWithinPlaneExtent(hit: h.position, planeCenter: c, planeExtent: e, planeTransform: t)
    default:
        return false
    }
}

/// 从命中结果里挑真正能落点的那个（只认实测范围内的平面命中）；没有返回 nil。
func selectPlaceableHit(_ hits: [HitCandidate]) -> HitCandidate? {
    let placeable = hits.filter(isPlaceableWithoutDepth)
    let best = selectBestHitIndex(placeable.map(\.type))
    guard best >= 0 else { return nil }
    return placeable[best]
}

/// 估算平面里的最稳命中（放点时的后备）；没有返回 nil。
func bestEstimatedHit(_ hits: [HitCandidate]) -> HitCandidate? {
    let estimated = hits.filter { $0.type == .estimatedPlane }
    let best = selectBestHitIndex(estimated.map(\.type))
    guard best >= 0 else { return nil }
    return estimated[best]
}

// MARK: 激光雷达深度（sceneDepth）
//
/// View coordinates account for the rotation and crop of the camera preview.
func reticleDepthPixel(
    screenPoint: CGPoint,
    viewportSize: CGSize,
    displayTransform: CGAffineTransform,
    depthSize: CGSize
) -> CGPoint? {
    guard viewportSize.width > 0, viewportSize.height > 0,
          depthSize.width > 0, depthSize.height > 0 else { return nil }
    let imagePoint = CGPoint(
        x: screenPoint.x / viewportSize.width,
        y: screenPoint.y / viewportSize.height
    ).applying(displayTransform.inverted())
    let x = imagePoint.x * depthSize.width
    let y = imagePoint.y * depthSize.height
    guard x >= 0, x.rounded() < depthSize.width,
          y >= 0, y.rounded() < depthSize.height else { return nil }
    return CGPoint(x: x, y: y)
}

/// Median of neighboring samples on the center pixel's surface.
func depthSample(x: Int, y: Int, depthData: ARDepthData) -> Float? {
    let depth = depthData.depthMap
    guard let center = depthValue(atPixelX: x, y: y, depthMap: depth),
          let confidence = depthData.confidenceMap,
          CVPixelBufferLockBaseAddress(confidence, .readOnly) == kCVReturnSuccess else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(confidence, .readOnly) }

    guard let confidenceBase = CVPixelBufferGetBaseAddress(confidence) else { return nil }
    let width = CVPixelBufferGetWidth(confidence)
    let height = CVPixelBufferGetHeight(confidence)
    let stride = CVPixelBufferGetBytesPerRow(confidence)
    let minimum = UInt8(ARConfidenceLevel.medium.rawValue)

    func isReliable(_ x: Int, _ y: Int) -> Bool {
        guard x >= 0, x < width, y >= 0, y < height else { return false }
        return confidenceBase.load(fromByteOffset: y * stride + x, as: UInt8.self) >= minimum
    }

    guard isReliable(x, y) else { return nil }
    var samples = [center]
    for row in (y - 1)...(y + 1) {
        for column in (x - 1)...(x + 1) where row != y || column != x {
            if isReliable(column, row),
               let sample = depthValue(atPixelX: column, y: row, depthMap: depth),
               abs(sample - center) <= 0.025 {
                samples.append(sample)
            }
        }
    }
    return samples.sorted()[samples.count / 2]
}

let kDepthAgreementToleranceMeters: Float = 0.08

/// 深度图某像素的深度（米）：拿不到 / 无效（≤0 / 非有限）返回 nil。
func depthValue(atPixelX x: Int, y: Int, depthMap: CVPixelBuffer) -> Float? {
    let width = CVPixelBufferGetWidth(depthMap)
    let height = CVPixelBufferGetHeight(depthMap)
    guard width > 0, height > 0, x >= 0, x < width, y >= 0, y < height else {
        return nil
    }
    guard CVPixelBufferLockBaseAddress(depthMap, .readOnly) == kCVReturnSuccess else {
        return nil
    }
    defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(depthMap) else { return nil }
    let bytesPerRow = CVPixelBufferGetBytesPerRow(depthMap)
    let offset = y * bytesPerRow + x * MemoryLayout<Float>.size
    let value = base.load(fromByteOffset: offset, as: Float.self)
    guard value.isFinite, value > 0 else { return nil }
    return value
}

/// 把相机内参缩放到深度图分辨率：K_depth = diag(sx, sy, 1) * K，
/// 其中 sx = 深度图宽 / 图像宽，sy = 深度图高 / 图像高。
/// 深度图与相机图像同一视场、同一朝向，只是分辨率低（256x192），
/// 所以内参按比例缩放即可；主点也要跟着缩（cx*sx, cy*sy）。
/// （构建 11 审计结论：缩放这一步数学是对的，200 个随机点往返误差 5e-16 米；
/// 但反投影下一步旧版缺了 Y、Z 轴翻转（见 unprojectDepthPoint），那才是
/// 偏差的主因；吸附与法线估计是次因，见 snapToFeaturePoint 与
/// depthSurfaceNormal 的注释。）
func scaledDepthIntrinsics(
    cameraIntrinsics: simd_float3x3,
    imageSize: CGSize,
    depthSize: CGSize
) -> simd_float3x3 {
    guard imageSize.width > 0, imageSize.height > 0,
          depthSize.width > 0, depthSize.height > 0 else {
        return cameraIntrinsics
    }
    let sx = Float(depthSize.width / imageSize.width)
    let sy = Float(depthSize.height / imageSize.height)
    var scaled = cameraIntrinsics
    scaled.columns.0 *= SIMD3<Float>(sx, sx, sx)
    scaled.columns.1 *= SIMD3<Float>(sy, sy, sy)
    scaled.columns.2 = SIMD3<Float>(scaled.columns.2.x * sx, scaled.columns.2.y * sy, 1)
    return scaled
}

/// 点在相机坐标系下沿光轴的深度（正值）：深度图的值就是这个 Z，
/// 不是到相机的欧氏距离。准星拖离光轴时，欧氏距离会比 Z 大，
/// 拿欧氏距离跟深度值比会误判对不上。
func forwardDepth(_ point: ArPoint, cameraTransform: simd_float4x4) -> Float {
    let local = cameraTransform.inverse * SIMD4<Float>(point, 1)
    return -local.z
}

/// 激光雷达深度和平面命中距离对得上吗：depth 为 nil（没拿到深度）算没法确认，返回 false。
func depthAgreesWithHit(hitDistance: Float, depth: Float?, tolerance: Float = kDepthAgreementToleranceMeters) -> Bool {
    guard let depth else { return false }
    return abs(hitDistance - depth) <= tolerance
}

/// 屏幕点取三维点（自动识别共用）：激光雷达深度优先（中心像素
/// 深度采样 + 反投影，真表面点），拿不到退到已检测平面反投影
/// （须在平面实测范围内）；都拿不到返回 nil。
/// 没激光雷达的设备只有平面这一路，来源记在返回值里。
/// depthData / camera / plane 全是调用方当帧的快照，纯函数，可测试
/// （除 ARKit 类型外不依赖会话状态）。
func resolveSurfacePoint(
    screenPoint: CGPoint, viewSize: CGSize, displayTransform: CGAffineTransform,
    depthData: ARDepthData?, camera: ARCamera, plane: HitCandidate?,
    orientation: UIInterfaceOrientation
) -> (point: ArPoint, source: ReticleSource)? {
    if let depthData {
        let depthMap = depthData.depthMap
        let depthSize = CGSize(width: CVPixelBufferGetWidth(depthMap), height: CVPixelBufferGetHeight(depthMap))
        if let pixel = reticleDepthPixel(screenPoint: screenPoint, viewportSize: viewSize, displayTransform: displayTransform, depthSize: depthSize) {
            let x = Int(pixel.x.rounded()), y = Int(pixel.y.rounded())
            if let depth = depthSample(x: x, y: y, depthData: depthData), depth >= 0.05, depth <= 5.0 {
                let intrinsics = scaledDepthIntrinsics(cameraIntrinsics: camera.intrinsics, imageSize: camera.imageResolution, depthSize: depthSize)
                let point = unprojectDepthPoint(pixelX: Float(pixel.x), pixelY: Float(pixel.y), depth: depth, intrinsics: intrinsics, cameraTransform: camera.transform)
                if forwardDepth(point, cameraTransform: camera.transform) > 0 {
                    return (point, .depth)
                }
            }
        }
    }
    if let plane, let transform = plane.planeTransform,
       let center = plane.planeCenter, let extent = plane.planeExtent,
       let world = camera.unprojectPoint(screenPoint, ontoPlane: transform, orientation: orientation, viewportSize: viewSize),
       forwardDepth(world, cameraTransform: camera.transform) > 0,
       isHitWithinPlaneExtent(hit: world, planeCenter: center, planeExtent: extent, planeTransform: transform) {
        return (world, .plane)
    }
    return nil
}

/// 把深度图像素 (x, y, depth) 反投影成世界坐标点。
/// depth 是沿光轴的 Z 距离；intrinsics 须是与深度图同分辨率的那组内参。
/// 关键一步（构建 11 审计主因）：内参反投影给出的是 OpenCV 相机坐标
/// （x 右、y 下、z 朝前），而 ARKit 相机变换是 OpenGL 约定（x 右、y 上、
/// z 朝后，相机看向局部 −Z，前方点局部 z 为负），两者差一个 Y、Z 轴翻转
/// （绕相机 X 轴转 180°）。旧版直接把反投影点乘相机变换，等于把深度点
/// 以相机 X 轴为轴镜像 180°，落到手机背后、上下颠倒；单段不动手机量时
/// 长度碰巧守恒（旋转保距），一挪手机两点镜像轴不同，偏差可达几十厘米。
/// 依据：ARKit 相机看向 −Z（forward = −columns.2）；NeRF 惯例
/// C2W_colmap = C2W_arkit @ diag(1,−1,−1)；ARKit 激光雷达点云教程
/// "flip Y and Z axes to align with ARKit's camera coordinate system"。
func unprojectDepthPoint(
    pixelX: Int,
    pixelY: Int,
    depth: Float,
    intrinsics: simd_float3x3,
    cameraTransform: simd_float4x4
) -> ArPoint {
    unprojectDepthPoint(
        pixelX: Float(pixelX), pixelY: Float(pixelY), depth: depth,
        intrinsics: intrinsics, cameraTransform: cameraTransform
    )
}

func unprojectDepthPoint(
    pixelX: Float,
    pixelY: Float,
    depth: Float,
    intrinsics: simd_float3x3,
    cameraTransform: simd_float4x4
) -> ArPoint {
    let pixel = SIMD3<Float>(pixelX, pixelY, 1)
    let cameraPointCV = intrinsics.inverse * pixel * depth
    // OpenCV（x 右、y 下、z 朝前）→ ARKit OpenGL（x 右、y 上、z 朝后）。
    let cameraPoint = SIMD3<Float>(cameraPointCV.x, -cameraPointCV.y, -cameraPointCV.z)
    let world4 = cameraTransform * SIMD4<Float>(cameraPoint, 1)
    return SIMD3<Float>(world4.x, world4.y, world4.z)
}

/// 从深度图局部梯度估计表面法线：中心 ±6px 四角反投影，
/// 两条对角线向量叉积。步长 6px（1 米处基线约 4.7cm）。
/// 旧版 ±2px 三点法在激光雷达 ±1cm 噪声下法线误差中位数 53°（实测），
/// 同平面判定和圆盘全跟着错；对角线法中位数约 10°。
/// 法线朝向相机。退化时返回 nil。
func depthSurfaceNormal(
    depthMap: CVPixelBuffer,
    intrinsics: simd_float3x3,
    cameraTransform: simd_float4x4,
    cameraPosition: ArPoint,
    sampleX: Int? = nil,
    sampleY: Int? = nil
) -> ArPoint? {
    let width = CVPixelBufferGetWidth(depthMap)
    let height = CVPixelBufferGetHeight(depthMap)
    let cx = sampleX ?? width / 2
    let cy = sampleY ?? height / 2
    let step = 6
    guard
        let d1 = depthValue(atPixelX: cx - step, y: cy - step, depthMap: depthMap),
        let d2 = depthValue(atPixelX: cx + step, y: cy + step, depthMap: depthMap),
        let d3 = depthValue(atPixelX: cx + step, y: cy - step, depthMap: depthMap),
        let d4 = depthValue(atPixelX: cx - step, y: cy + step, depthMap: depthMap)
    else {
        return nil
    }
    let p1 = unprojectDepthPoint(pixelX: cx - step, pixelY: cy - step, depth: d1, intrinsics: intrinsics, cameraTransform: cameraTransform)
    let p2 = unprojectDepthPoint(pixelX: cx + step, pixelY: cy + step, depth: d2, intrinsics: intrinsics, cameraTransform: cameraTransform)
    let p3 = unprojectDepthPoint(pixelX: cx + step, pixelY: cy - step, depth: d3, intrinsics: intrinsics, cameraTransform: cameraTransform)
    let p4 = unprojectDepthPoint(pixelX: cx - step, pixelY: cy + step, depth: d4, intrinsics: intrinsics, cameraTransform: cameraTransform)
    let diag1 = p2 - p1
    let diag2 = p4 - p3
    let n = simd_cross(diag1, diag2)
    guard simd_length(n) > 1e-9 else { return nil }
    var normal = n.normalized
    // 法线朝向相机。
    let toCamera = (cameraPosition - p1).normalized
    if simd_dot(normal, toCamera) < 0 {
        normal = -normal
    }
    return normal
}

// MARK: 吸附

/// 棱角吸附半径：只在 8 厘米内小幅挪点，超过就当没吸住，避免落点乱跳。
/// 迟滞：吸住之后要到 10 厘米才脱开，边界上来回跳不起来。
let kSnapRadiusMeters: Float = 0.08
let kSnapExitRadiusMeters: Float = 0.10

/// 端点靠拢半径：新点离已有端点 5 厘米内就靠过去，共用端点。
/// 迟滞：靠上之后要到 7 厘米才脱开，边界上来回跳不起来。
let kEndpointSnapRadiusMeters: Float = 0.05
let kEndpointExitRadiusMeters: Float = 0.07

/// 吸附种类（准星颜色用：棱角黄、端点绿、无吸附白）。
enum SnapKind: Equatable {
    case none
    case corner
    case endpoint
}

/// 中心命中 + 吸附的结果；nil 表示射线什么都没打到。
struct SnapResult {
    let position: ArPoint
    /// true 表示落点已贴在特征点（角点）上。
    let snapped: Bool
    /// 落点所在平面的单位法线（没有平面命中时默认朝上 +Y）。
    let normal: ArPoint
    /// 落点所在已检测平面的锚点标识（估算平面没有）。
    let planeId: UUID?
}

/// 棱角吸附贴面容差：特征点到落点所在表面的垂直距离 ≤2cm 才认；
/// 超过就是别的面上的点，或飘在空中的点，不认。
let kSnapPerpendicularToleranceMeters: Float = 0.02

/// 把平面落点向附近的特征点吸附（角点吸附）：特征点聚在墙边、桌角、
/// 物体边缘，正好是人想量的角点。特征点本身不当落点，只做吸附参考。
/// 迟滞：没吸住时进 8 厘米才吸，吸住后要到 10 厘米才脱开。
/// 贴面约束（构建 11 审计，主因）：激光雷达深度点本身是准的（反投影
/// 数学已验证无系统误差），但旧版把落点直接换成 8cm 内最近的原始
/// 特征点——特征点是视觉三角测量的结果，噪声厘米级，还可能飘在
/// 表面之外；杂乱桌面上几乎每帧都有特征点在 8cm 内（实测 99% 帧会吸），
/// 每端点误差中位数 3.9cm、最大 8cm，两端一加测量偏差可达十几厘米。
/// 新版只认落在同一表面上的特征点（垂直距离 ≤2cm），吸附点取它在
/// 表面上的投影（去掉垂直分量，只留横向），落点永不离面；朝角点横
/// 向拉是本意，保留 8/10cm 迟滞半径。
/// 画面角点（构建 17）：平地上特征点本来就少，地砖缝交叉点这种视觉
/// 上很明显的角，特征点里不一定有——所以 05d857e 删掉特征点接线后
/// 棱角吸附彻底死了（snapToFeaturePoint 无调用方）。构建 17 把接线
/// 恢复，并加一路画面角点（Vision 检出的边的端点与交点）做补充：
/// 两路走同一套贴面校验（≤2cm、投影到面上），最近的赢。
func snapToFeaturePoint(
    base: ArPoint,
    normal: ArPoint,
    planeId: UUID?,
    featurePoints: [ArPoint],
    imageCorners: [ArPoint] = [],
    wasCornerSnapped: Bool = false
) -> SnapResult {
    let radius = wasCornerSnapped ? kSnapExitRadiusMeters : kSnapRadiusMeters
    let n = normal.normalized
    var nearest: ArPoint?
    var nearestLateral = radius
    // 两路候选（ARKit 特征点 + 画面角点）走同一套贴面校验。
    for p in featurePoints + imageCorners {
        let offset = p - base
        let perpendicular = simd_dot(offset, n)
        // 不在同一表面上：不认。
        guard abs(perpendicular) <= kSnapPerpendicularToleranceMeters else { continue }
        // 投到表面上：去掉垂直分量，只留横向。
        let projected = p - perpendicular * n
        let lateral = projected.distance(to: base)
        if lateral < nearestLateral {
            nearestLateral = lateral
            nearest = projected
        }
    }
    if let nearest {
        return SnapResult(position: nearest, snapped: true, normal: normal, planeId: planeId)
    }
    return SnapResult(position: base, snapped: false, normal: normal, planeId: planeId)
}

/// 新点非常趋近已有端点时返回那个端点（靠过去共用端点，方便量闭合
/// 形状、量相邻的边），否则返回 nil。
func findEndpointSnapTarget(
    point: ArPoint,
    existing: [ArPoint],
    wasEndpointSnapped: Bool = false
) -> ArPoint? {
    let radius = wasEndpointSnapped ? kEndpointExitRadiusMeters : kEndpointSnapRadiusMeters
    var nearest: ArPoint?
    var nearestDist = radius
    for p in existing {
        let d = p.distance(to: point)
        if d < nearestDist {
            nearestDist = d
            nearest = p
        }
    }
    return nearest
}

// MARK: 画面角点（构建 17）

/// 两条 3D 线段之间的最近点（Ericson 夹逼迭代）。纯函数，可测试。
/// 退化线段（长度 ~0）退化成点处理。
func closestPointsBetweenSegments(_ a: ArSegment, _ b: ArSegment) -> (ArPoint, ArPoint) {
    let d1 = a.to - a.from
    let d2 = b.to - b.from
    let r = a.from - b.from
    let a11 = simd_dot(d1, d1)
    let a12 = simd_dot(d1, d2)
    let a22 = simd_dot(d2, d2)
    let b1 = simd_dot(d1, r)
    let b2 = simd_dot(d2, r)
    var s: Float = 0
    var t: Float = 0
    if a11 <= 1e-12, a22 <= 1e-12 {
        // 两条都退化成点。
        return (a.from, b.from)
    }
    if a11 <= 1e-12 {
        // a 是点，取 b 上离它最近的点。
        t = a22 > 1e-12 ? min(1, max(0, -b2 / a22)) : 0
        return (a.from, b.from + t * d2)
    }
    if a22 <= 1e-12 {
        // b 是点，取 a 上离它最近的点。
        s = min(1, max(0, -b1 / a11))
        return (a.from + s * d1, b.from)
    }
    let denom = a11 * a22 - a12 * a12
    if abs(denom) > 1e-12 {
        s = min(1, max(0, (a12 * b2 - a22 * b1) / denom))
    }
    t = min(1, max(0, (b2 + a12 * s) / a22))
    s = min(1, max(0, (a12 * t - b1) / a11))
    return (a.from + s * d1, b.from + t * d2)
}

/// 从 Vision 检出的边（已反投影到放置面上）取角点：每条边的两个端点
/// 本身就是矩形角点；再加两条边相交的交点（夹角 ≥20°、最近点距离
/// ≤1cm——地砖缝十字交叉就是这种交点）。1cm 内去重。纯函数，可测试。
/// 注意：交点只认线段范围内的相交，不外延——外延会把没量到的缝
/// 凭空拼成角。
func imageCorners(from segments: [ArSegment]) -> [ArPoint] {
    var corners: [ArPoint] = []
    func add(_ p: ArPoint) {
        guard !corners.contains(where: { $0.distance(to: p) <= 0.01 }) else { return }
        corners.append(p)
    }
    for s in segments {
        add(s.from)
        add(s.to)
    }
    for i in segments.indices {
        for j in (i + 1)..<segments.count {
            let a = segments[i], b = segments[j]
            let dirA = (a.to - a.from).normalized
            let dirB = (b.to - b.from).normalized
            // 平行（夹角 <20°）的边不产生交点角：同一条缝两次检出、
            // 或两条平行缝，交点是伪影。
            let angle = angleBetween(dirA, dirB)
            guard min(angle, 180 - angle) >= 20 else { continue }
            let (p, q) = closestPointsBetweenSegments(a, b)
            guard p.distance(to: q) <= 0.01 else { continue }
            add(p.midpoint(q))
        }
    }
    return corners
}

// MARK: 砖缝中心线（构建 18）

/// 砖缝中心线合并的容差：两条边夹角 ≤10°、横向间距 ≤2cm、
/// 沿向重叠 ≥ 较短边 40% 时，认为是同一条砖缝的两侧边。
/// 相邻两条平行砖缝相距一块砖（几十厘米），2cm 不会误并；
/// 同一条砖缝的两侧边只差一条缝宽（几毫米），检出噪声下
/// 反投影后也在 2cm 内。
let kGroutMergeMaxAngleDegrees = 10.0
let kGroutMergeMaxLateralMeters: Float = 0.02
let kGroutMergeMinOverlapRatio: Float = 0.4

/// 同一条砖缝的两侧边合并成一条中心线：Vision 检出的矩形边是砖块
/// 的边，相邻两块砖的边会检出两条平行、只差一条缝宽的边；直接拿
/// 其中一条当边量，量出来偏半条缝宽。合并后吸附和量长度都用中心线。
/// 单条边（另一侧没检出）保留兜底。纯函数，可测试。
func mergeGroutCenterlines(_ segments: [ArSegment]) -> [ArSegment] {
    var used = [Bool](repeating: false, count: segments.count)
    var merged: [ArSegment] = []
    for i in segments.indices where !used[i] {
        var bestPartner: Int?
        var bestLateral: Float = .greatestFiniteMagnitude
        for j in segments.indices where j != i && !used[j] {
            guard let lateral = groutPairLateral(segments[i], segments[j]) else { continue }
            if lateral < bestLateral {
                bestLateral = lateral
                bestPartner = j
            }
        }
        if let j = bestPartner {
            used[i] = true
            used[j] = true
            merged.append(centerline(of: segments[i], and: segments[j]))
        } else {
            used[i] = true
            merged.append(segments[i])
        }
    }
    return merged
}

/// 两条边能不能并成同一条缝的中心线：平行、横向间距 ≤2cm、
/// 沿向重叠 ≥ 较短边 40%。能并返回横向间距（越小越像同一条缝），
/// 不能并返回 nil。纯函数，可测试。
private func groutPairLateral(_ a: ArSegment, _ b: ArSegment) -> Float? {
    let dirA = (a.to - a.from).normalized
    let dirB = (b.to - b.from).normalized
    let angle = angleBetween(dirA, dirB)
    guard min(angle, 180 - angle) <= kGroutMergeMaxAngleDegrees else { return nil }
    // 横向间距：各自端点到对方所在直线的垂直距离，取最大。
    func lateralDistance(point: ArPoint, lineFrom: ArPoint, lineDir: ArPoint) -> Float {
        let offset = point - lineFrom
        let perpendicular = offset - simd_dot(offset, lineDir) * lineDir
        return simd_length(perpendicular)
    }
    let lateral = max(
        lateralDistance(point: a.from, lineFrom: b.from, lineDir: dirB),
        lateralDistance(point: a.to, lineFrom: b.from, lineDir: dirB),
        lateralDistance(point: b.from, lineFrom: a.from, lineDir: dirA),
        lateralDistance(point: b.to, lineFrom: a.from, lineDir: dirA)
    )
    guard lateral <= kGroutMergeMaxLateralMeters else { return nil }
    // 沿向重叠：把 b 的端点投影到 a 的方向上，重叠长度 ≥ 较短边 40%。
    let lenA = a.from.distance(to: a.to)
    let lenB = b.from.distance(to: b.to)
    let t1 = simd_dot(b.from - a.from, dirA)
    let t2 = simd_dot(b.to - a.from, dirA)
    let overlap = min(max(t1, t2), lenA) - max(min(t1, t2), 0)
    guard overlap >= kGroutMergeMinOverlapRatio * min(lenA, lenB) else { return nil }
    return lateral
}

/// 两条侧边的中心线：端点按就近配对（a.from 配 b 两端中较近的），
/// 各取中点。纯函数，可测试。
private func centerline(of a: ArSegment, and b: ArSegment) -> ArSegment {
    let (bStart, bEnd) = b.from.distance(to: a.from) <= b.to.distance(to: a.from)
        ? (b.from, b.to) : (b.to, b.from)
    return ArSegment(id: a.id, from: a.from.midpoint(bStart), to: a.to.midpoint(bEnd))
}

// MARK: - 视觉直线吸附（构建 25）
//
// 背景：用户截图实测——瓷砖缝十字交点非常清晰、已进白圈，圆盘还是白
// 色，没吸附。根因定位（读码确认）：画面角点（imageCorners）完全依赖
// VNDetectRectanglesRequest——瓷砖只进半屏就检不出完整矩形 → 没有边
// → 没有角点 → 棱角吸附只剩平墙上本来就稀疏的 ARKit 特征点；交点上
// 正好没特征点就不吸。激光雷达也帮不上忙：同一平面上的砖缝和砖面
// 深度一样，分不清。
// 新方案：局部视觉扫描 + 直线交点计算 + AR 空间定位。
// 主力改成自己实现的概率霍夫（RANSAC）直线检测：原始画面 → Sobel
// 边缘 → RANSAC 拟合直线 → 算交点 → 反投影到放置面。矩形识别不再
// 是吸附主力（自动识别矩形/圆形的展示功能不动）。
// 关键区别：瓷砖交点是两条连续直线的交叉点，不是图像轮廓的端点；
// 只找线段端点的话，即使砖缝识别成功也找不到交点。

/// 吸附搜索区 = 白色瞄准圈（屏幕点数，提案口径）：交点进白圈（60pt）
// 就参与吸附；顶点 40pt 内吸、线上点 25pt 内吸；锁定后 55pt 才脱开；
// 视觉 15Hz、光标 60Hz；连续 3 帧确认才锁定（构建 27：交点例外——
// 一出现就锁定，不等 3 帧；交点锁的脱开半径是白圈 60pt + 15pt 余量）。
let kSnapVisualSearchRadiusPoints: CGFloat = 60
let kSnapVertexRadiusPoints: CGFloat = 40
let kSnapLineRadiusPoints: CGFloat = 25
let kSnapVertexExitRadiusPoints: CGFloat = 55
/// 交点锁定脱开半径（构建 27）：60pt 白圈 + 15pt 余量。锁定后交点
/// 离开白圈、但还在 75pt 内时先保住锁，别在圈边上来回跳；超出才脱开。
let kSnapIntersectionExitRadiusPoints: CGFloat = 75
let kSnapConfirmFrames = 3
let kSnapVisualIntervalSeconds: TimeInterval = 1.0 / 15.0
let kSnapCandidateFreshSeconds: TimeInterval = 0.5

/// 霍夫直线检测参数：最多 6 条线、每条 120 次采样、内点容差 1.5px、
// 最少 25 个内点、最短 40px；Sobel 幅值阈值 160；下采样宽 480px；
// 边缘点上限 3000（多了按步长抽稀）。
let kSnapHoughMaxLines = 10
let kSnapHoughIterations = 120
let kSnapHoughMinInliers = 25
let kSnapHoughMinLengthPoints: CGFloat = 40
let kSnapHoughInlierTolerancePoints: CGFloat = 1.5
let kSnapHoughEdgeMagnitudeThreshold = 160
let kSnapHoughDownscaleWidth = 480
let kSnapHoughMaxEdgePoints = 3000

/// 检测只扫白圈附近（构建 26）：以准星图像坐标为中心裁一块区域做检测，
/// 区域外的线根本不检——远处的线对吸附没用，名额和算力都省给白圈里。
/// 裁剪半边长（下采样图像像素）。
let kSnapHoughROIImageHalfSize: CGFloat = 170
/// （构建 26 的交点外推容差已废弃：构建 27 起圈内交点改用无限直线
/// 求交，不再设跨度/外推限制；线段版 lineIntersection 仍保留
/// extrapolation 参数供旧测试与跨度内求交使用。）

extension CGPoint {
    /// 到另一点的屏幕距离（pt）。
    func distance(to other: CGPoint) -> CGFloat {
        hypot(x - other.x, y - other.y)
    }
}

/// Sobel 边缘像素：位置 + 梯度（梯度方向 ⊥ 边缘线方向）。
struct EdgePixel {
    let x: CGFloat
    let y: CGFloat
    let gx: CGFloat
    let gy: CGFloat
}

/// 2D 直线：过 point、方向 direction（单位向量，屏幕/像素坐标）。
/// tMin/tMax 是内点沿方向的参数范围（端点 = point + direction * t）。
struct DetectedLine2D: Equatable {
    let point: CGPoint
    let direction: CGVector
    let inliers: Int
    let tMin: CGFloat
    let tMax: CGFloat

    var start: CGPoint { CGPoint(x: point.x + direction.dx * tMin, y: point.y + direction.dy * tMin) }
    var end: CGPoint { CGPoint(x: point.x + direction.dx * tMax, y: point.y + direction.dy * tMax) }
    var length: CGFloat { tMax - tMin }

    /// 点是否在线段范围内（沿向在 [tMin, tMax]、横向 ≤ tolerance）。
    func contains(_ p: CGPoint, tolerance: CGFloat = 4) -> Bool {
        let t = (p.x - point.x) * direction.dx + (p.y - point.y) * direction.dy
        guard t >= tMin - tolerance, t <= tMax + tolerance else { return false }
        let dist = abs((p.x - point.x) * direction.dy - (p.y - point.y) * direction.dx)
        return dist <= tolerance
    }

    /// 点是否在线段范围内，允许沿直线方向外推 extrapolation（交点靠近准星
    /// 时用：两条线都从准星附近经过、交点在准星搜索半径内就成立，别只认
    /// 检测到的片段跨度）。横向容差仍为 4pt。
    func containsWithExtrapolation(_ p: CGPoint, extrapolation: CGFloat) -> Bool {
        let t = (p.x - point.x) * direction.dx + (p.y - point.y) * direction.dy
        guard t >= tMin - extrapolation, t <= tMax + extrapolation else { return false }
        let dist = abs((p.x - point.x) * direction.dy - (p.y - point.y) * direction.dx)
        return dist <= 4
    }
}

/// Sobel 边缘点提取（下采样亮度图上跑）：幅值 |gx|+|gy| ≥ 阈值才算边缘点，
// 梯度方向一并存下（RANSAC 用它滤掉纹理噪声：边缘梯度 ⊥ 边缘线）。
// 超过上限按步长抽稀。纯函数，可测试。
func sobelEdgePoints(width: Int, height: Int, bytes: [UInt8], bytesPerRow: Int, threshold: Int = kSnapHoughEdgeMagnitudeThreshold, maxPoints: Int = kSnapHoughMaxEdgePoints) -> [EdgePixel] {
    guard width >= 3, height >= 3, bytes.count >= bytesPerRow * height else { return [] }
    var points: [EdgePixel] = []
    points.reserveCapacity(1024)
    for y in 1..<(height - 1) {
        for x in 1..<(width - 1) {
            let i = y * bytesPerRow + x
            let gx = Int(bytes[i - bytesPerRow + 1]) + 2 * Int(bytes[i + 1]) + Int(bytes[i + bytesPerRow + 1])
                - Int(bytes[i - bytesPerRow - 1]) - 2 * Int(bytes[i - 1]) - Int(bytes[i + bytesPerRow - 1])
            let gy = Int(bytes[i + bytesPerRow - 1]) + 2 * Int(bytes[i + bytesPerRow]) + Int(bytes[i + bytesPerRow + 1])
                - Int(bytes[i - bytesPerRow - 1]) - 2 * Int(bytes[i - bytesPerRow]) - Int(bytes[i - bytesPerRow + 1])
            guard abs(gx) + abs(gy) >= threshold else { continue }
            points.append(EdgePixel(x: CGFloat(x), y: CGFloat(y), gx: CGFloat(gx), gy: CGFloat(gy)))
        }
    }
    if points.count > maxPoints {
        let stride = (points.count + maxPoints - 1) / maxPoints
        points = points.enumerated().filter { $0.offset % stride == 0 }.map { $0.element }
    }
    return points
}

/// 最小二乘拟合直线（主成分方向）：质心 + 协方差最大特征向量方向。
/// 纯函数，可测试。
func fitLineLeastSquares(_ points: [CGPoint]) -> DetectedLine2D? {
    guard points.count >= 2 else { return nil }
    let n = CGFloat(points.count)
    let cx = points.reduce(0) { $0 + $1.x } / n
    let cy = points.reduce(0) { $0 + $1.y } / n
    var sxx: CGFloat = 0, sxy: CGFloat = 0, syy: CGFloat = 0
    for p in points {
        let dx = p.x - cx, dy = p.y - cy
        sxx += dx * dx; sxy += dx * dy; syy += dy * dy
    }
    let angle = 0.5 * atan2(2 * sxy, sxx - syy)
    let dir = CGVector(dx: cos(angle), dy: sin(angle))
    var tMin = CGFloat.greatestFiniteMagnitude, tMax = -CGFloat.greatestFiniteMagnitude
    for p in points {
        let t = (p.x - cx) * dir.dx + (p.y - cy) * dir.dy
        tMin = min(tMin, t); tMax = max(tMax, t)
    }
    return DetectedLine2D(point: CGPoint(x: cx, y: cy), direction: dir, inliers: points.count, tMin: tMin, tMax: tMax)
}

/// 概率霍夫直线检测（RANSAC）：随机取两点定直线、数内点（横向 ≤ 容差
/// 且梯度方向与直线近似垂直，滤掉纹理噪声），取内点最多的那条，
/// 最小二乘重拟合、去掉内点、再找下一条。种子确定时结果可复现
/// （测试用固定种子，真机用时间种子）。纯函数，可测试。
func ransacLines(edgePoints: [EdgePixel], seed: UInt64, maxLines: Int = kSnapHoughMaxLines, iterations: Int = kSnapHoughIterations, inlierTolerance: CGFloat = kSnapHoughInlierTolerancePoints, minInliers: Int = kSnapHoughMinInliers, minLength: CGFloat = kSnapHoughMinLengthPoints) -> [DetectedLine2D] {
    var remaining = edgePoints
    var lines: [DetectedLine2D] = []
    var state = seed
    func nextRandom(_ n: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 33) % UInt64(max(1, n)))
    }
    while lines.count < maxLines, remaining.count >= minInliers {
        var bestInliers: [Int] = []
        for _ in 0..<iterations {
            let i = nextRandom(remaining.count)
            let j = nextRandom(remaining.count)
            guard j != i else { continue }
            let a = remaining[i], b = remaining[j]
            let dx = b.x - a.x, dy = b.y - a.y
            let len = hypot(dx, dy)
            guard len >= 12 else { continue }
            let dir = CGVector(dx: dx / len, dy: dy / len)
            var inliers: [Int] = []
            for (idx, p) in remaining.enumerated() {
                let rx = p.x - a.x, ry = p.y - a.y
                let dist = abs(rx * dir.dy - ry * dir.dx)
                guard dist <= inlierTolerance else { continue }
                let gLen = hypot(p.gx, p.gy)
                guard gLen > 1e-6 else { continue }
                // 边缘梯度应 ⊥ 直线方向；纹理点的梯度方向乱，借此滤掉。
                guard abs((p.gx * dir.dx + p.gy * dir.dy) / gLen) <= 0.6 else { continue }
                inliers.append(idx)
            }
            if inliers.count > bestInliers.count {
                bestInliers = inliers
            }
            if bestInliers.count >= 300 { break }
        }
        guard bestInliers.count >= minInliers else { break }
        let pts = bestInliers.map { CGPoint(x: remaining[$0].x, y: remaining[$0].y) }
        guard let fitted = fitLineLeastSquares(pts) else { break }
        let inlierSet = Set(bestInliers)
        remaining = remaining.enumerated().filter { !inlierSet.contains($0.offset) }.map { $0.element }
        guard fitted.length >= minLength else { continue }
        lines.append(fitted)
    }
    return lines
}

/// 两条直线的交点：夹角 <20° 视为平行不算交点；交点必须落在两条
/// 线段范围内，允许沿直线方向外推 extrapolation（默认 4pt，与旧版一致；
/// 交点靠近准星时传 40pt——外推只认准星附近的交点，远处的不拼）。
/// 纯函数，可测试。
func lineIntersection(_ a: DetectedLine2D, _ b: DetectedLine2D, minAngleDegrees: Double = 20, extrapolation: CGFloat = 4) -> CGPoint? {
    let cross = a.direction.dx * b.direction.dy - a.direction.dy * b.direction.dx
    let angle = asin(min(1, abs(cross))) * 180 / .pi
    guard angle >= minAngleDegrees else { return nil }
    let rx = b.point.x - a.point.x, ry = b.point.y - a.point.y
    let t = (rx * b.direction.dy - ry * b.direction.dx) / cross
    let p = CGPoint(x: a.point.x + a.direction.dx * t, y: a.point.y + a.direction.dy * t)
    guard a.containsWithExtrapolation(p, extrapolation: extrapolation),
          b.containsWithExtrapolation(p, extrapolation: extrapolation) else { return nil }
    return p
}

/// 两条无限直线的交点（构建 27，用户定）：只拦近似平行
/// （夹角 <10° 不算交点），不设线段跨度/外推限制——圈内两条直线
/// 交汇就成立，哪怕交点落在检测到的片段跨度外。纯函数，可测试。
func lineIntersectionInfinite(_ a: DetectedLine2D, _ b: DetectedLine2D, minAngleDegrees: Double = 10) -> CGPoint? {
    let cross = a.direction.dx * b.direction.dy - a.direction.dy * b.direction.dx
    let angle = asin(min(1, abs(cross))) * 180 / .pi
    guard angle >= minAngleDegrees else { return nil }
    let rx = b.point.x - a.point.x, ry = b.point.y - a.point.y
    let t = (rx * b.direction.dy - ry * b.direction.dx) / cross
    return CGPoint(x: a.point.x + a.direction.dx * t, y: a.point.y + a.direction.dy * t)
}

/// 全部两两交点（带置信度：两条线支持度较小者 / 60）：只取搜索半径内
/// 的。构建 27：无限直线求交（不要跨度/外推限制），不去重——
/// 同一十字由两条缝的双侧边可交出多个近重点，都算有效候选，
/// 选最优时按优先级 + 离准星最近取。纯函数，可测试。
func lineIntersections(lines: [DetectedLine2D], center: CGPoint, radius: CGFloat) -> [(point: CGPoint, confidence: Double)] {
    var out: [(point: CGPoint, confidence: Double)] = []
    for i in lines.indices {
        for j in (i + 1)..<lines.count {
            guard let p = lineIntersectionInfinite(lines[i], lines[j]),
                  p.distance(to: center) <= radius else { continue }
            let confidence = min(1, Double(min(lines[i].inliers, lines[j].inliers)) / 60)
            out.append((point: p, confidence: confidence))
        }
    }
    return out
}

/// 以准星图像坐标为中心的检测裁剪框（构建 26）：只检白圈附近，区域外的
/// 线根本不检。返回裁剪框（图像像素坐标，已夹到图内）。
func snapDetectionCropRect(imageWidth: Int, imageHeight: Int, reticleImagePoint: CGPoint, halfSize: CGFloat = kSnapHoughROIImageHalfSize) -> CGRect {
    let w = CGFloat(imageWidth), h = CGFloat(imageHeight)
    let halfW = min(halfSize, w / 2), halfH = min(halfSize, h / 2)
    let x = min(max(reticleImagePoint.x - halfW, 0), max(0, w - 2 * halfW))
    let y = min(max(reticleImagePoint.y - halfH, 0), max(0, h - 2 * halfH))
    return CGRect(x: x, y: y, width: 2 * halfW, height: 2 * halfH)
}

/// 从下采样亮度图里裁一块（行优先，返回 bytesPerRow = 裁剪宽）。
/// 纯函数，可测试。
func cropLuma(bytes: [UInt8], bytesPerRow: Int, rect: CGRect) -> (width: Int, height: Int, bytes: [UInt8]) {
    let x0 = Int(rect.minX), y0 = Int(rect.minY)
    let w = Int(rect.width), h = Int(rect.height)
    var out = [UInt8](repeating: 0, count: w * h)
    for y in 0..<h {
        let srcStart = (y0 + y) * bytesPerRow + x0
        out.replaceSubrange(y * w..<(y + 1) * w, with: bytes[srcStart..<(srcStart + w)])
    }
    return (w, h, out)
}

/// 点到线段的距离（屏幕坐标，纯函数，可测试）。
func distancePointToSegment2D(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
    let dx = b.x - a.x, dy = b.y - a.y
    let lenSq = dx * dx + dy * dy
    guard lenSq > 1e-12 else { return p.distance(to: a) }
    let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
    return hypot(p.x - (a.x + dx * t), p.y - (a.y + dy * t))
}

/// 由放置面上的点 + 法线拼一个平面变换（供 camera.unprojectPoint 用）：
// 旋转列为 (t, b, n)，t、b 是面内一对正交切向量，平移为 position。
// 右手系：t × b = n。纯函数，可测试。
func planeTransform(position: ArPoint, normal: ArPoint) -> simd_float4x4 {
    let n = normal.normalized
    let up: ArPoint = abs(n.y) < 0.9 ? SIMD3<Float>(0, 1, 0) : SIMD3<Float>(1, 0, 0)
    let t = simd_cross(n, up).normalized
    let b = simd_cross(n, t)
    var m = simd_float4x4()
    m.columns.0 = SIMD4<Float>(t, 0)
    m.columns.1 = SIMD4<Float>(b, 0)
    m.columns.2 = SIMD4<Float>(n, 0)
    m.columns.3 = SIMD4<Float>(position, 1)
    return m
}

/// 吸附候选：按优先级排序（提案口径）——
// ① 两条直线的有效交点 ② 特征点/轮廓顶点 ③ 线段端点 ④ 线段上离光标
// 最近的点；⑤ 普通平面定位、⑥ 激光雷达深度定位是落点后备，不是候选。
enum SnapCandidateKind: Equatable {
    case intersection
    case featureCorner
    case lineEndpoint
    case nearestOnLine
}

struct SnapCandidate: Equatable {
    let kind: SnapCandidateKind
    let position: ArPoint
    let screenPoint: CGPoint
    /// 0...1：交点取两条线支持度较小者归一化，其余固定值。
    let confidence: Double

    var priority: Int {
        switch kind {
        case .intersection: return 1
        case .featureCorner: return 2
        case .lineEndpoint: return 3
        case .nearestOnLine: return 4
        }
    }

    static func == (lhs: SnapCandidate, rhs: SnapCandidate) -> Bool {
        lhs.kind == rhs.kind && lhs.position == rhs.position
    }
}

/// 吸附半径（屏幕点数）：交点 60pt（构建 27：交点进白圈就成立，
// 半径与搜索半径一致）、顶点/端点 40pt、线上点 25pt。
func snapCandidateRadius(for kind: SnapCandidateKind) -> CGFloat {
    switch kind {
    case .intersection: return kSnapVisualSearchRadiusPoints
    case .featureCorner, .lineEndpoint: return kSnapVertexRadiusPoints
    case .nearestOnLine: return kSnapLineRadiusPoints
    }
}

/// 吸附置信度门：交点不设门（构建 27：圈内有交点就吸）、其余 0.3。
func snapCandidateMinConfidence(for kind: SnapCandidateKind) -> Double {
    switch kind {
    case .intersection: return 0.0
    case .featureCorner: return 0.3
    case .lineEndpoint: return 0.3
    case .nearestOnLine: return 0.3
    }
}

/// 锁定脱开半径（屏幕点数）：交点 75pt（白圈 60pt + 15pt 余量，
// 构建 27 解锁迟滞）、其余 55pt。
func snapExitRadius(for kind: SnapCandidateKind) -> CGFloat {
    switch kind {
    case .intersection: return kSnapIntersectionExitRadiusPoints
    case .featureCorner, .lineEndpoint, .nearestOnLine: return kSnapVertexExitRadiusPoints
    }
}

/// 从候选里选最优：锁定保持优先（同类候选仍在 1cm 内、且锁定点屏幕距
/// ≤ 脱开半径时继续锁定——交点 75pt、其余 55pt，构建 27）；否则按
/// 优先级、再按屏幕距离取最近；半径与置信度门按种类区分。纯函数，可测试。
func selectSnapCandidate(
    _ candidates: [SnapCandidate],
    locked: SnapCandidate?,
    lockedScreenPoint: CGPoint?,
    target: CGPoint
) -> SnapCandidate? {
    if let locked, let lockedScreenPoint,
       lockedScreenPoint.distance(to: target) <= snapExitRadius(for: locked.kind),
       candidates.contains(where: { $0.kind == locked.kind && $0.position.distance(to: locked.position) <= 0.01 }) {
        return locked
    }
    let gated = candidates.filter { candidate in
        candidate.screenPoint.distance(to: target) <= snapCandidateRadius(for: candidate.kind)
            && candidate.confidence >= snapCandidateMinConfidence(for: candidate.kind)
    }
    return gated.sorted { a, b in
        if a.priority != b.priority { return a.priority < b.priority }
        return a.screenPoint.distance(to: target) < b.screenPoint.distance(to: target)
    }.first
}

/// 调试图叠加的一条直线（屏幕坐标，调试开关开时才画）。
struct DebugLine: Equatable {
    let from: CGPoint
    let to: CGPoint
}

/// 调试行“圈内直线数”（构建 26）：线段离准星 ≤ 搜索半径（60pt）就算在圈内。
/// 纯函数，可测试。
func linesInCircle(_ lines: [DebugLine], center: CGPoint, radius: CGFloat = kSnapVisualSearchRadiusPoints) -> Int {
    lines.filter { distancePointToSegment2D(center, $0.from, $0.to) <= radius }.count
}

// MARK: 落点平滑与放点稳定

/// 准星落点平滑：指数滑动平均系数；原始落点一次跳动超过
/// kReticleSmoothingJumpMeters 算用户真的挪了手机，直接跟过去，不拖尾巴。
/// 确认放点使用屏幕上当前显示的平滑落点。
let kReticleSmoothingAlpha: Float = 0.6
let kReticleSmoothingJumpMeters: Float = 0.01

/// 准星落点平滑器：对每帧的命中点做指数滑动平均，杀掉屏幕抖、跳点；
/// 手机真的挪动时（一次跳 2 厘米以上）直接跟过去，不拖尾巴。
/// 射线打空时调用 reset，避免用旧位置重现时跳一下。
final class ReticleSmoother {
    private var last: ArPoint?

    func smooth(_ point: ArPoint) -> ArPoint {
        guard let last else {
            self.last = point
            return point
        }
        if point.distance(to: last) > kReticleSmoothingJumpMeters {
            self.last = point
            return point
        }
        let smoothed = last + kReticleSmoothingAlpha * (point - last)
        self.last = smoothed
        return smoothed
    }

    func reset() { last = nil }
}

/// 放点多帧稳定门：同一个落点连续几帧位置稳定了才确认，
/// 别一帧的跳变就放点。配合 ReticleSmoother 用。
/// 构建 19：空白墙上落点会飘，4 个样本两两互比 1cm 的门永远过不去；
/// 改成取中位数、离中位数 2cm 内算稳，单个跳变样本不再一票否决。
/// 构建 21：2cm 还是太容易拦，提示“落点还在漂移”跳得太勤；
/// 再放宽到离中位数 3cm 内算稳（别一下放太宽，真漂移仍要拦）。
let kPlacementStabilitySamples = 4
let kPlacementStabilitySpreadMeters: Float = 0.03

/// 若干点的分量中位数（中位数点比均值抗跳变）。
func medianPoint(_ points: [ArPoint]) -> ArPoint {
    func median(_ values: [Float]) -> Float {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
    return ArPoint(
        median(points.map(\.x)),
        median(points.map(\.y)),
        median(points.map(\.z))
    )
}

final class PlacementStability {
    private var recent: [ArPoint] = []

    func add(_ point: ArPoint) {
        recent.append(point)
        if recent.count > kPlacementStabilitySamples {
            recent.removeFirst()
        }
    }

    /// 最近 4 次落点都有、且离中位数都在 3 厘米内，才算稳住了。
    var isStable: Bool {
        guard recent.count >= kPlacementStabilitySamples else { return false }
        let median = medianPoint(recent)
        return recent.allSatisfy { $0.distance(to: median) <= kPlacementStabilitySpreadMeters }
    }

    func reset() { recent.removeAll() }
}

// MARK: 同平面约束

/// 同平面判定容差：法线夹角 ≤10°，第二点到第一个点所在平面的距离 ≤2cm。
let kSamePlaneNormalAngleDegrees = 10.0
let kSamePlaneDistanceMeters: Float = 0.02

/// 一次放点的平面信息：落点 + 平面标识 + 平面法线。
/// normalReliable 表示法线是不是实测的：false 表示法线是“正对相机”
/// 的猜测值（深度梯度退化时的显示兜底），不能用来判定同平面。
struct PlacedPoint {
    let position: ArPoint
    let planeId: UUID?
    let normal: ArPoint?
    let normalReliable: Bool
}

/// 同平面判定结果。
enum PlaneCheck: Equatable {
    case samePlane
    case differentPlane
    case noPlane
}

/// 判定两个放点是否在同一个平面上：
/// - 任一方法线不可靠（“正对相机”的猜测值）或没有法线：算无法判定，
///   调用方必须拦住，不许悄悄放行（构建 12）；
/// - 几何判定：法线夹角 ≤10°（法线无朝向，取夹角与补角的较小值），
///   且第二点到第一个点所在平面的距离 ≤2cm 才算同一平面
///   （平面锚点会分裂/合并，不能只认 id，同一桌面两次命中可能拿到
///   不同的锚点 id）；
/// - 注意：锚点 id 相同不再直接放行。构建 12 根因：05d857e 删门之前，
///   这里的 id 快捷通道会跳过几何校验，而深度点可能借来别的面的
///   平面 id；几何校验必须每次都跑。
func checkSamePlane(_ first: PlacedPoint, _ second: PlacedPoint) -> PlaneCheck {
    guard first.normalReliable, second.normalReliable else {
        return .noPlane
    }
    guard let n1 = first.normal, let n2 = second.normal else {
        return .noPlane
    }
    let angle = angleBetween(n1, n2)
    let effectiveAngle = min(angle, 180 - angle)
    if effectiveAngle > kSamePlaneNormalAngleDegrees {
        return .differentPlane
    }
    let dist = abs(simd_dot(second.position - first.position, n1.normalized))
    if dist > kSamePlaneDistanceMeters {
        return .differentPlane
    }
    return .samePlane
}

// MARK: 同一平面投影（构建 18）

/// 射线与平面求交：射线 origin + t·direction 与过 planePoint、法线
/// planeNormal 的平面相交；射线平行平面、或交点在相机身后时返回 nil。
/// 纯函数，可测试（ChatGPT 方案 §3.6 的 intersectPlane）。
func intersectPlane(
    origin: ArPoint, direction: ArPoint,
    planePoint: ArPoint, planeNormal: ArPoint
) -> ArPoint? {
    let n = planeNormal.normalized
    let denom = simd_dot(direction, n)
    guard abs(denom) > 1e-6 else { return nil }
    let t = simd_dot(planePoint - origin, n) / denom
    guard t > 0 else { return nil }
    return origin + direction * t
}

/// 把一个落点沿它与相机的连线投影到指定平面上：落点已在平面上时
/// 原样返回；射线平行平面时返回 nil（调用方用原点，不硬算）。
/// 两端各读各的深度时高度误差直接进长度；投影后两端严格共面。
/// 纯函数，可测试。
func projectPointOntoPlane(
    _ point: ArPoint, cameraPosition: ArPoint,
    planePoint: ArPoint, planeNormal: ArPoint
) -> ArPoint? {
    let direction = point - cameraPosition
    guard simd_length(direction) > 1e-9 else { return nil }
    return intersectPlane(
        origin: cameraPosition, direction: direction.normalized,
        planePoint: planePoint, planeNormal: planeNormal
    )
}

// MARK: 圆盘准星（2D 屏幕椭圆）
//
// 选 2D 覆盖层椭圆，不用 RealityKit 3D 圆环实体，原因见构建 9 根因分析：
// Flutter 版 3D 圆环方向连反两次——第一次以为插件把矩阵转置了而预转置，
// 实证矩阵原样到达（平移一直是对的，转置会把平移挪走）；真正的错在法线
// 来源：中心射线对着光面显示器时 ARKit 检不出垂直平面，命中的是无限延伸
// 的估算水平面（法线恒 +Y）或特征点，圆环于是恒水平躺着。3D 朝向依赖
// 未经验证的矩阵约定与不可靠的法线来源，2D 椭圆只依赖一个可验证的标量。
// 圆代表的是被观测物体的表面状态，不是手机水平仪：形状只取
// |法线 · 视线方向|，法线只取 ARKit 平面法线 / 激光雷达深度法线，
// 绝不用手机陀螺仪。
// 短长轴比 = |法线 · 视线方向|，视线方向指从被测点指向相机。
// 法线与视线平行（表面正对手机）→ 1，正圆；夹角 45° → 约 0.71 的椭圆；
// 法线与视线垂直（表面与视线平行）→ 0，细线。
// 已知局限：长轴固定画成水平的；侧向掠过墙面时真实长轴该是竖直的，
// 这里先按水平处理（构建 9 已验证过的形态）。

/// 圆盘在屏幕上的形状：短长轴比。
func discScreenRatio(normal: ArPoint, viewDirection: ArPoint) -> Double {
    Double(abs(simd_dot(normal.normalized, viewDirection.normalized)))
}

// MARK: 准星拖动 + 吸附震动

/// 准星拖动上限：手指最多把准星从屏幕中央挪开 160 逻辑像素。
let kReticleMaxDragPixels: Double = 160.0

/// 准星在屏幕上的位置：中央 + 手指拖动的偏移（圆形限幅，松手后回到中央）。
/// 返回的点钳在视图内。
func reticleScreenPoint(viewSize: CGSize, dragOffset: CGSize) -> CGPoint {
    var dx = dragOffset.width
    var dy = dragOffset.height
    let len = hypot(dx, dy)
    if len > kReticleMaxDragPixels {
        let scale = kReticleMaxDragPixels / len
        dx *= scale
        dy *= scale
    }
    let x = min(max(viewSize.width / 2 + dx, 0), viewSize.width)
    let y = min(max(viewSize.height / 2 + dy, 0), viewSize.height)
    return CGPoint(x: x, y: y)
}

/// 吸附震动触发：只有从“没吸住”变“吸住”的瞬间震一次；
/// 一直吸住、一直没吸住、两种吸住之间切换，都不震。
func shouldVibrateOnSnapChange(wasSnapped: Bool, isSnapped: Bool) -> Bool {
    !wasSnapped && isSnapped
}

/// 橡皮擦选中半径：十字对准的点离某条线段 10 厘米内就选中它擦掉。
let kErasePickRadiusMeters: Float = 0.10

// MARK: 图形识别：矩形 / 平行四边形自动补齐

/// 识别容差（按真机实测手感定，别太松以免把普通几条线硬凑成图形）：
/// 最短边 5 厘米；直角容差 ±10°；平行容差 10°；邻边夹角 30°~150°；
/// 对边长度差不超过 2 厘米或 10%；四点共面容差 3 厘米；同一点判定 1 毫米。
let kShapeMinEdgeMeters: Float = 0.05
let kShapeRightAngleToleranceDegrees = 10.0
let kShapeParallelToleranceDegrees = 10.0
let kShapeMinAdjacentAngleDegrees = 30.0
let kShapeMaxAdjacentAngleDegrees = 150.0
let kShapeLengthToleranceMeters: Float = 0.02
let kShapeLengthToleranceRatio: Float = 0.10
let kShapeCoplanarToleranceMeters: Float = 0.03
let kShapePointMatchMeters: Float = 0.001

enum ShapeKind {
    case rectangle
    case parallelogram

    var label: String {
        switch self {
        case .rectangle: return "矩形"
        case .parallelogram: return "平行四边形"
        }
    }
}

/// 识别出的一个图形：矩形或平行四边形。
struct ArShape: Identifiable {
    var id: String {
        corners.map { String(format: "%.3f,%.3f,%.3f", $0.x, $0.y, $0.z) }
            .sorted().joined(separator: "|")
    }

    let kind: ShapeKind
    /// 按顺序的四个角点。
    let corners: [ArPoint]
    /// 面积（平方米）= 相邻边向量叉积的模。
    let areaSquareMeters: Double
    /// 构成这个图形的用户线段 id。
    let sourceSegmentIds: [Int]
    /// 需要系统补的边（每条都是 from→to）；id 为 -1，表示不是用户量的。
    let missingEdges: [ArSegment]

    var center: ArPoint {
        corners.reduce(SIMD3<Float>(0, 0, 0), +) / Float(corners.count)
    }
}

private func samePoint(_ a: ArPoint, _ b: ArPoint) -> Bool {
    a.distance(to: b) <= kShapePointMatchMeters
}

private func hasSegment(_ segments: [ArSegment], _ a: ArPoint, _ b: ArPoint) -> Bool {
    segments.contains {
        (samePoint($0.from, a) && samePoint($0.to, b))
            || (samePoint($0.from, b) && samePoint($0.to, a))
    }
}

private func lengthsClose(_ a: Float, _ b: Float) -> Bool {
    abs(a - b) <= max(kShapeLengthToleranceMeters, kShapeLengthToleranceRatio * max(a, b))
}

private func isRightAngle(_ degrees: Double) -> Bool {
    abs(degrees - 90) <= kShapeRightAngleToleranceDegrees
}

private func isPlausibleAdjacentAngle(_ degrees: Double) -> Bool {
    degrees >= kShapeMinAdjacentAngleDegrees && degrees <= kShapeMaxAdjacentAngleDegrees
}

private func areParallel(_ a: ArPoint, _ b: ArPoint) -> Bool {
    let angle = angleBetween(a, b)
    return angle <= kShapeParallelToleranceDegrees || angle >= 180 - kShapeParallelToleranceDegrees
}

/// 两条线段共有的端点（0 个、1 个或 2 个；2 个表示两条线段重合）。
private func sharedEndpoints(_ a: ArSegment, _ b: ArSegment) -> [ArPoint] {
    var shared: [ArPoint] = []
    for p in [a.from, a.to] {
        if samePoint(p, b.from) || samePoint(p, b.to) {
            shared.append(p)
        }
    }
    return shared
}

/// U 形链 P0-P1-P2-P3：对边平行等长、四点共面、闭合边还没量过，
/// 就认作平行四边形（四个角都是直角时认作矩形），补最后一条边。
private func tryUChain(ids: [Int], pts: [ArPoint], segments: [ArSegment]) -> ArShape? {
    let p0 = pts[0], p1 = pts[1], p2 = pts[2], p3 = pts[3]
    let e1 = p1 - p0, e2 = p2 - p1, e3 = p3 - p2
    guard simd_length(e1) >= kShapeMinEdgeMeters,
          simd_length(e2) >= kShapeMinEdgeMeters,
          simd_length(e3) >= kShapeMinEdgeMeters else {
        return nil
    }
    let angle1 = angleBetween(e1, e2)
    let angle2 = angleBetween(e2, e3)
    guard isPlausibleAdjacentAngle(angle1), isPlausibleAdjacentAngle(angle2) else {
        return nil
    }
    guard areParallel(e1, e3), lengthsClose(simd_length(e1), simd_length(e3)) else {
        return nil
    }
    // 共面：P3 到平面 P0P1P2 的距离。
    let normal = simd_cross(e1, e2)
    guard simd_length(normal) > 1e-9 else { return nil }
    let dist = abs(simd_dot(p3 - p0, normal) / simd_length(normal))
    guard dist <= kShapeCoplanarToleranceMeters else { return nil }
    // 闭合边已经量过，说明图形量满了，没什么可补。
    guard !hasSegment(segments, p3, p0) else { return nil }
    let closing = p0 - p3
    guard simd_length(closing) >= kShapeMinEdgeMeters else { return nil }
    guard isPlausibleAdjacentAngle(angleBetween(e3, closing)),
          isPlausibleAdjacentAngle(angleBetween(closing, e1)) else {
        return nil
    }
    let isRectangle = isRightAngle(angle1) && isRightAngle(angle2)
    return ArShape(
        kind: isRectangle ? .rectangle : .parallelogram,
        corners: [p0, p1, p2, p3],
        areaSquareMeters: Double(simd_length(simd_cross(e1, e2))),
        sourceSegmentIds: ids,
        missingEdges: [ArSegment(id: -1, from: p3, to: p0)]
    )
}

/// 从已量的线段里识别矩形 / 平行四边形。
/// 只认一种够格的情况：三条边连成的链（U 形）。
/// L 形补全（构建 21 删掉）：两条共端点的邻边不再自动补边拼矩形、
/// 不再显示面积——用户说删掉。
/// 两条互不相接的平行线不认——容易把不同物体的边硬凑成图形。
/// 已经量满四条边的闭合图形不认，没什么可补的。
/// 单线、夹角过小（<30° 或 >150°）、边 <5cm 的都不认。
func recognizeShapes(_ segments: [ArSegment]) -> [ArShape] {
    guard segments.count >= 2 else { return [] }
    var shapes: [ArShape] = []

    // 先认 U 形：以每条线段为中间边，找两边各接一条的链。
    for s2 in segments {
        for s1 in segments where s1.id != s2.id {
            let shared12 = sharedEndpoints(s1, s2)
            guard shared12.count == 1 else { continue }
            let p1 = shared12[0]
            let p0 = samePoint(s1.from, p1) ? s1.to : s1.from
            let p2 = samePoint(s2.from, p1) ? s2.to : s2.from
            for s3 in segments where s3.id != s2.id && s3.id != s1.id {
                let shared23 = sharedEndpoints(s2, s3)
                guard shared23.count == 1, samePoint(shared23[0], p2) else { continue }
                let p3 = samePoint(s3.from, p2) ? s3.to : s3.from
                if let shape = tryUChain(ids: [s1.id, s2.id, s3.id], pts: [p0, p1, p2, p3], segments: segments) {
                    shapes.append(shape)
                }
            }
        }
    }

    // 去重：同一组角点只留一个图形（U 形正反两个方向会各认一次）。
    var seen = Set<String>()
    return shapes.filter { seen.insert($0.id).inserted }
}

// MARK: 自动识别：矩形 / 圆形
//
// 准星放到一个还没量的矩形/圆形上停 0.5 秒，自动认出来显示尺寸，
// 不用先量两条边。触发与 L/U 形补边分开：补边只在准星停在“已量的
// 线段”上时触发；自动识别只在准星停在“还没量的图形”上时触发——
// coordinator 在准星附近有已量线段或橡皮擦模式下不送候选，
// 两边互不干扰。
// 候选角点/圆心/圆周点由 coordinator 用 Vision 检出、再用激光雷达
// 深度反投影成三维点（没激光雷达的设备降级为平面命中：已检测平面
// 反投影；来源记在 source 里）。判定全是纯函数，可测试。
// 不规则形状不做（用户 2026-12-07 定：构建 16 只做矩形和圆形）。
// 椅子立体尺寸不做（用户 2026-12-07 定：先不进代码）。

/// 自动识别的最小尺寸：矩形最短边、圆形直径 <5cm 不认。
let kAutoDetectMinSizeMeters: Float = 0.05
/// 自动识别的停留时间：准星在同一图形上稳定 0.5 秒才显示。
let kAutoDetectDwellSeconds: TimeInterval = 0.5
/// 候选新鲜度：Vision 结果超过 0.5 秒没更新就当没了。
let kAutoDetectCandidateFreshSeconds: TimeInterval = 0.5
/// 候选匹配容差：新候选的角点/圆心与上一个相差在这个范围内才算同一个图形。
let kAutoDetectMatchMeters: Float = 0.03
/// 矩形直角容差：四个内角须在 90°±15° 内（比补边的 ±10° 松一档，
/// 因为深度噪声会让角点抖）。
let kAutoRectRightAngleToleranceDegrees = 15.0
/// 圆形拟合容差（屏幕点数）：均方根误差 ≤ 半径的 5%（至少 2pt），且 ≤ 12pt。
let kAutoCircleFitRMSToleranceRatio: CGFloat = 0.05
let kAutoCircleFitRMSMinPoints: CGFloat = 2.0
let kAutoCircleFitRMSMaxPoints: CGFloat = 12.0
/// 圆形轮廓长宽比：外接框长宽比须在 0.75~1.33 内，否则是椭圆/长条。
let kAutoCircleAspectMin: CGFloat = 0.75
let kAutoCircleAspectMax: CGFloat = 1.33

/// coordinator 送来的矩形候选：Vision 角点经深度/平面反投影的三维点。
struct AutoRectangleCandidate {
    /// 循环顺序的四个角点。
    let corners: [ArPoint]
    let source: ReticleSource
}

/// coordinator 送来的圆形候选：圆心 + 圆周点（世界坐标）+ 法线。
struct AutoCircleCandidate {
    let center: ArPoint
    let rimPoints: [ArPoint]
    let normal: ArPoint
    let source: ReticleSource
}

/// 自动识别出的矩形（已校验）。
struct DetectedRectangle {
    let corners: [ArPoint]
    let longSideMeters: Float
    let shortSideMeters: Float
    let areaSquareMeters: Double
    let normal: ArPoint
    let source: ReticleSource

    var center: ArPoint {
        corners.reduce(SIMD3<Float>(0, 0, 0), +) / Float(max(corners.count, 1))
    }

    /// 停留键：角点取整到厘米，抖动 1cm 内算同一个矩形。
    var dwellKey: String {
        corners.map { String(format: "%.2f,%.2f,%.2f", $0.x, $0.y, $0.z) }.joined(separator: "|")
    }

    /// 同一个矩形吗：角点逐一对上、差 ≤ 容差。
    func isSameAs(_ other: DetectedRectangle, tolerance: Float = kAutoDetectMatchMeters) -> Bool {
        guard corners.count == other.corners.count else { return false }
        return zip(corners, other.corners).allSatisfy { $0.distance(to: $1) <= tolerance }
    }
}

/// 自动识别出的圆形（已校验）。
struct DetectedCircle {
    let center: ArPoint
    let radius: Float
    let normal: ArPoint
    let source: ReticleSource

    var diameterMeters: Float { radius * 2 }
    var areaSquareMeters: Double { Double.pi * Double(radius * radius) }

    /// 停留键：圆心 + 半径取整到厘米。
    var dwellKey: String {
        String(format: "%.2f,%.2f,%.2f|%.2f", center.x, center.y, center.z, radius)
    }

    /// 同一个圆吗：圆心差 ≤ 容差且半径差 ≤ 容差。
    func isSameAs(_ other: DetectedCircle, tolerance: Float = kAutoDetectMatchMeters) -> Bool {
        center.distance(to: other.center) <= tolerance && abs(radius - other.radius) <= tolerance
    }
}

/// 四个角点量矩形：返回长边、短边、面积、法线；不合格返回 nil。
/// 要求：4 个点；四条边 ≥5cm；对边长度对得上（2cm 或 10% 内）；
/// 四个内角 90°±15°；第四点到前三点所在平面的距离 ≤2cm
/// （沿用同平面容差）。
func measureRectangleCorners(_ corners: [ArPoint]) -> (longSide: Float, shortSide: Float, area: Double, normal: ArPoint)? {
    guard corners.count == 4 else { return nil }
    let a = corners[0], b = corners[1], c = corners[2], d = corners[3]
    let ab = b - a, bc = c - b, cd = d - c, da = a - d
    let lens = [simd_length(ab), simd_length(bc), simd_length(cd), simd_length(da)]
    guard lens.allSatisfy({ $0 >= kAutoDetectMinSizeMeters }) else { return nil }
    guard lengthsClose(lens[0], lens[2]), lengthsClose(lens[1], lens[3]) else { return nil }
    // 四个内角：A 用 AB 与 AD，B 用 BA 与 BC，C 用 CB 与 CD，D 用 DC 与 DA。
    let angles = [
        angleBetween(ab, d - a),
        angleBetween(a - b, bc),
        angleBetween(b - c, cd),
        angleBetween(c - d, da),
    ]
    guard angles.allSatisfy({ abs($0 - 90) <= kAutoRectRightAngleToleranceDegrees }) else { return nil }
    // 共面：第四点到前三点所在平面的距离 ≤2cm。
    let n = simd_cross(ab, bc)
    guard simd_length(n) > 1e-9 else { return nil }
    let normal = n.normalized
    guard abs(simd_dot(d - a, normal)) <= kSamePlaneDistanceMeters else { return nil }
    let area = Double(simd_length(simd_cross(ab, d - a)))
    let side1 = simd_length(ab), side2 = simd_length(d - a)
    return (max(side1, side2), min(side1, side2), area, normal)
}

/// 最小二乘拟圆（Kasa 代数拟合）：解 xi²+yi² = 2a·xi + 2b·yi + (r²−a²−b²)。
/// 至少 12 个点；退化（点共线、正规方程奇异）返回 nil。
/// 点须在同一坐标系里（屏幕点数，保长宽比；归一化坐标 x、y 缩放
/// 不一致会把圆拟成椭圆，所以别直接拿 Vision 归一化坐标来拟）。
/// 纯函数，可测试。
struct CircleFit {
    let center: CGPoint
    let radius: CGFloat
    let rmsError: CGFloat
}

func fitCircle2D(points: [CGPoint]) -> CircleFit? {
    guard points.count >= 12 else { return nil }
    var sxx = 0.0, sxy = 0.0, sx = 0.0, syy = 0.0, sy = 0.0
    var sxz = 0.0, syz = 0.0, sz = 0.0
    let n = Double(points.count)
    for p in points {
        let x = Double(p.x), y = Double(p.y)
        let z = x * x + y * y
        sxx += x * x; sxy += x * y; sx += x
        syy += y * y; sy += y
        sxz += x * z; syz += y * z; sz += z
    }
    // 高斯消元（列主元），奇异返回 nil。
    var m = [
        [sxx, sxy, sx, sxz],
        [sxy, syy, sy, syz],
        [sx, sy, n, sz],
    ]
    for col in 0..<3 {
        var pivot = col
        for row in (col + 1)..<3 where abs(m[row][col]) > abs(m[pivot][col]) {
            pivot = row
        }
        guard abs(m[pivot][col]) > 1e-12 else { return nil }
        if pivot != col { m.swapAt(pivot, col) }
        for row in (col + 1)..<3 {
            let factor = m[row][col] / m[col][col]
            for k in col..<4 { m[row][k] -= factor * m[col][k] }
        }
    }
    var sol = [0.0, 0.0, 0.0]
    for row in (0..<3).reversed() {
        var sum = m[row][3]
        for k in (row + 1)..<3 { sum -= m[row][k] * sol[k] }
        sol[row] = sum / m[row][row]
    }
    let a = sol[0] / 2, b = sol[1] / 2
    let rSq = sol[2] + a * a + b * b
    guard rSq > 0 else { return nil }
    let r = sqrt(rSq)
    var sumSq = 0.0
    for p in points {
        let d = hypot(Double(p.x) - a, Double(p.y) - b)
        sumSq += (d - r) * (d - r)
    }
    return CircleFit(center: CGPoint(x: a, y: b), radius: r, rmsError: sqrt(sumSq / n))
}

/// 拟合圆够不够格：外接框近正方形、半径与外接框对得上、
/// 均方根误差 ≤ 半径 5%（至少 2pt）且 ≤ 12pt。
func isValidCircleFit(_ fit: CircleFit, points: [CGPoint]) -> Bool {
    guard points.count >= 12 else { return false }
    var minX = CGFloat.greatestFiniteMagnitude, maxX = -CGFloat.greatestFiniteMagnitude
    var minY = CGFloat.greatestFiniteMagnitude, maxY = -CGFloat.greatestFiniteMagnitude
    for p in points {
        minX = min(minX, p.x); maxX = max(maxX, p.x)
        minY = min(minY, p.y); maxY = max(maxY, p.y)
    }
    let w = maxX - minX, h = maxY - minY
    guard w > 0, h > 0 else { return false }
    let aspect = w / h
    guard aspect >= kAutoCircleAspectMin && aspect <= kAutoCircleAspectMax else { return false }
    let expected = (w + h) / 4
    guard abs(fit.radius - expected) <= 0.25 * expected else { return false }
    guard fit.rmsError <= max(kAutoCircleFitRMSToleranceRatio * fit.radius, kAutoCircleFitRMSMinPoints),
          fit.rmsError <= kAutoCircleFitRMSMaxPoints else { return false }
    return true
}

/// 圆心 + 圆周点量圆：圆周点先投影到过圆心、法线为 normal 的平面上，
/// 取面内到圆心的平均距离为半径。要求：直径 ≥5cm；每个圆周点到
/// 平面的距离 ≤2cm（沿用同平面容差）；每个面内半径与平均半径差
/// ≤ max(10%, 2cm)，否则不是圆、是椭圆或抖出来的。
func measureCircle3D(center: ArPoint, rimPoints: [ArPoint], normal: ArPoint) -> (radius: Float, area: Double)? {
    guard rimPoints.count >= 3 else { return nil }
    let n = normal.normalized
    var radii: [Float] = []
    for p in rimPoints {
        let offset = p - center
        let perp = simd_dot(offset, n)
        guard abs(perp) <= kSamePlaneDistanceMeters else { return nil }
        let inPlane = offset - perp * n
        radii.append(simd_length(inPlane))
    }
    let mean = radii.reduce(0, +) / Float(radii.count)
    guard mean * 2 >= kAutoDetectMinSizeMeters else { return nil }
    for r in radii {
        guard abs(r - mean) <= max(0.10 * mean, 0.02) else { return nil }
    }
    return (mean, Double.pi * Double(mean * mean))
}

/// 屏幕点在多边形内吗（射线法；落在边界上也算在内）。纯函数，可测试。
func pointInPolygon(_ point: CGPoint, _ polygon: [CGPoint]) -> Bool {
    guard polygon.count >= 3 else { return false }
    var inside = false
    var j = polygon.count - 1
    for i in polygon.indices {
        let pi = polygon[i], pj = polygon[j]
        if (pi.y > point.y) != (pj.y > point.y),
           point.x < (pj.x - pi.x) * (point.y - pi.y) / (pj.y - pi.y) + pi.x {
            inside.toggle()
        }
        j = i
    }
    return inside
}

/// 多边形面积（鞋带公式，屏幕点数，取绝对值）。纯函数，可测试。
func polygonArea(_ polygon: [CGPoint]) -> CGFloat {
    guard polygon.count >= 3 else { return 0 }
    var sum: CGFloat = 0
    for i in polygon.indices {
        let p = polygon[i], q = polygon[(i + 1) % polygon.count]
        sum += p.x * q.y - q.x * p.y
    }
    return abs(sum) / 2
}

/// 自动识别停留计时：同一图形连续在准星下出现满 0.5 秒才显示；
/// 图形换了、没了就重计。纯逻辑，可测试。
struct AutoDetectDwell {
    private(set) var currentKey: String?
    private var since: TimeInterval = 0

    mutating func update(key: String?, now: TimeInterval, required: TimeInterval = kAutoDetectDwellSeconds) -> Bool {
        guard let key else {
            currentKey = nil
            return false
        }
        if key != currentKey {
            currentKey = key
            since = now
            return false
        }
        return now - since >= required
    }

    mutating func reset() {
        currentKey = nil
    }
}

// MARK: - ARMeasureModel：会话状态机（ObservableObject）
//
/// 准星落点的数据来源（顶部小字如实显示，供核验）。
enum ReticleSource: Equatable {
    /// 激光雷达深度点（平面法线对得上 / 仅深度法线两种子情况不区分显示）。
    case depth
    /// 已检测平面实际几何内的命中。
    case plane
    /// 估算平面（仅无激光雷达设备上的后备）。
    case estimatedPlane

    var label: String {
        switch self {
        case .depth: return "激光雷达深度"
        case .plane: return "平面"
        case .estimatedPlane: return "估算平面"
        }
    }
}

/// 准星当前状态（每帧由 coordinator 的 resolveReticle 更新）。
struct ReticleState: Equatable {
    let position: ArPoint
    let normal: ArPoint
    /// 法线是不是实测的：false 表示 normal 是“正对相机”的显示兜底，
    /// 不能用来判定同平面（构建 12）。
    let normalReliable: Bool
    let planeId: UUID?
    let snapKind: SnapKind
    let screenPoint: CGPoint
    /// 圆盘短长轴比 = |法线 · 视线方向|：1 正圆，0 细线。
    let discRatio: Double
    let source: ReticleSource

    static func == (lhs: ReticleState, rhs: ReticleState) -> Bool {
        lhs.position == rhs.position
            && lhs.normal == rhs.normal
            && lhs.normalReliable == rhs.normalReliable
            && lhs.planeId == rhs.planeId
            && lhs.snapKind == rhs.snapKind
            && lhs.screenPoint == rhs.screenPoint
            && lhs.discRatio == rhs.discRatio
            && lhs.source == rhs.source
    }
}

struct DetectedEdge: Equatable {
    let from: ArPoint
    let to: ArPoint
    let screenStart: CGPoint
    let screenEnd: CGPoint

    var meters: Double { Double(from.distance(to: to)) }

    func matches(_ segment: ArSegment, tolerance: Float = 0.015) -> Bool {
        (from.distance(to: segment.from) <= tolerance && to.distance(to: segment.to) <= tolerance)
            || (from.distance(to: segment.to) <= tolerance && to.distance(to: segment.from) <= tolerance)
    }
}

/// 标签颜色：白（用户线段）、琥珀（补边/图形）、青（自动识别的矩形）、紫（自动识别的圆形）。
enum LabelTint {
    case white
    case amber
    case cyan
    case purple
}

/// 3D 场景覆盖层的标识（线段 / 补边 / 待定点 / 自动识别的图形）。
struct LabelOverlay: Identifiable, Equatable {
    let id: String
    let text: String
    let point: CGPoint
    let tint: LabelTint
}

// MARK: 量角器圆盘（构建 28）

/// 量角器圆盘的平面基：两条边张成的平面法线 = 两边叉乘；
/// u 沿第一条边（零刻度方向），v = n × u，第二条边落在 +v 一侧
/// （θ2 ∈ [0, 180]）。两边近乎平行（夹角 < 1° 或 > 179°）时法线
/// 不可靠，返回 nil——只显示度数，不画盘。
func protractorBasis(vertex: ArPoint, firstEnd: ArPoint, secondEnd: ArPoint)
-> (normal: ArPoint, u: ArPoint, v: ArPoint, degrees: Double)? {
    let d1 = firstEnd - vertex, d2 = secondEnd - vertex
    let len1 = simd_length(d1), len2 = simd_length(d2)
    guard len1 >= kMinAngleRayMeters, len2 >= kMinAngleRayMeters else { return nil }
    let u = d1 / len1
    let d2n = d2 / len2
    let degrees = angleBetween(d1, d2)
    guard degrees >= 1, degrees <= 179 else { return nil }
    var n = simd_cross(u, d2n)
    let nLen = simd_length(n)
    guard nLen > 1e-6 else { return nil }
    n /= nLen
    // v = n × u：与 d2 同侧，保证第二条边落在 +v 方向。
    var v = simd_cross(n, u)
    if simd_dot(v, d2n) < 0 { v = -v; n = -n }
    return (normal: n, u: u, v: v.normalized, degrees: degrees)
}

/// 圆盘上角度 θ（度，0 = 第一条边方向）处的三维点：
/// vertex + r·(cosθ·u + sinθ·v)。
func protractorCirclePoint(vertex: ArPoint, radius: Float, angleDegrees: Double, u: ArPoint, v: ArPoint) -> ArPoint {
    let t = Float(angleDegrees) * Float.pi / 180
    return vertex + radius * (cos(t) * u + sin(t) * v)
}

/// 量角器圆盘上的一根刻度：外端在盘缘，内端向盘心缩进；
/// 每 30° 的刻度带数字，数字画在 labelPoint 处。
struct ProtractorTick: Equatable {
    let outer: CGPoint
    let inner: CGPoint
    let label: String?
    let labelPoint: CGPoint
}

/// 每帧由 coordinator 投影后填入的量角器圆盘（SwiftUI 叠加层画）。
/// 盘是半圆（0~180°，和实体量角器一样）：rim 是半圆弧点列，
/// diameter 是 0°/180° 两端的盘缘点；basis 为 nil（两边近乎平行）
/// 时 rim/ticks/arc 为空，只显示度数。
struct ProtractorDiscOverlay: Identifiable, Equatable {
    let id: String
    let center: CGPoint
    let rim: [CGPoint]
    let diameterStart: CGPoint?
    let diameterEnd: CGPoint?
    let ticks: [ProtractorTick]
    let arc: [CGPoint]
    let degreesText: String
    let degreesPoint: CGPoint
}

final class ARMeasureModel: ObservableObject {
    // MARK: 发布给 View 的状态

    @Published var unit: RulerUnit = .cm
    @Published private(set) var reticle: ReticleState?
    @Published private(set) var detectedEdge: DetectedEdge?
    @Published private(set) var segments: [ArSegment] = []
    @Published private(set) var pendingPoint: ArPoint?
    /// 正在量的本段实时长度（有待定点时 = 待定点到准星的距离；否则为最后一段）。
    @Published private(set) var liveCurrentMeters: Double?
    @Published private(set) var activeShapes: [ArShape] = []
    @Published private(set) var labelOverlays: [LabelOverlay] = []
    /// 共用端点夹角（构建 28）：两段共用一个端点时自动出现，
    /// 撤销 / 擦除 / 清空时相关的角一起消失。
    @Published private(set) var angles: [ArAngle] = []
    /// 实时预览角（构建 28）：放第二段时准星移动，角度实时变；
    /// 放下第二点就锁定、变成正式角，预览清掉。
    @Published private(set) var liveAngle: ArAngle?
    /// 量角器圆盘（构建 28）：coordinator 每帧投影后填入。
    @Published private(set) var protractorDiscs: [ProtractorDiscOverlay] = []
    /// 自动识别出的矩形 / 圆形（准星停留 0.5 秒后才出现；准星挪开即消失）。
    @Published private(set) var detectedRectangle: DetectedRectangle?
    @Published private(set) var detectedCircle: DetectedCircle?
    @Published private(set) var message: String?
    @Published private(set) var isEraseMode = false

    /// 设置开关（构建 19）：默认开，存 UserDefaults，重启 App 后还在。
    /// 自动吸附端点：棱角吸附（特征点 + 画面角点）+ 端点吸附；关掉后
    /// 落点就是准星当前位置。
    @Published var autoSnapEndpoints: Bool = true {
        didSet {
            defaults.set(autoSnapEndpoints, forKey: Self.autoSnapEndpointsKey)
            if !autoSnapEndpoints {
                wasCornerSnapped = false
                wasEndpointSnapped = false
            }
        }
    }
    /// 自动识别线段：检出的边显示 +“选取此线段”；关掉后不显示、不出按钮。
    @Published var autoDetectSegments: Bool = true {
        didSet {
            defaults.set(autoDetectSegments, forKey: Self.autoDetectSegmentsKey)
            if !autoDetectSegments {
                updateDetectedEdge(nil, force: true)
            }
        }
    }
    /// 同一平面检查（构建 21）：默认关，存 UserDefaults，重启 App 后还在。
    /// 关掉后放点不再拦跨面、也不再把第二点投影到待定点所在平面上，
    /// 量的是两点之间的直线距离（和苹果测距仪一样）；开时门和投影
    /// 全部恢复（先拦后投影）。法线估计误差大时这道门常把同一个面
    /// 误判成不在同一面，所以先默认关掉。
    @Published var samePlaneCheck: Bool = false {
        didSet {
            defaults.set(samePlaneCheck, forKey: Self.samePlaneCheckKey)
        }
    }
    /// 视觉识别调试（构建 25）：默认关，存 UserDefaults，重启 App 后还在。
    /// 开时画面上叠加显示检出的直线、候选交点、已锁定点，一眼能判断
    /// 是没识别到砖缝、没算出交点、坐标转换错，还是吸附后没用吸附坐标。
    @Published var visualDebugEnabled: Bool = false {
        didSet {
            defaults.set(visualDebugEnabled, forKey: Self.visualDebugKey)
        }
    }
    /// 已锁定的吸附候选：三维坐标锁定（手机挪动时只重投影，不重新算）。
    @Published private(set) var lockedSnap: SnapCandidate?
    /// 锁定点的当前屏幕位置（每帧由 resolveReticle 重投影）。
    @Published private(set) var lockedSnapScreenPoint: CGPoint?
    /// 调试图叠加：检出的直线（屏幕坐标）、候选交点。
    @Published private(set) var debugLines: [DebugLine] = []
    @Published private(set) var debugIntersections: [CGPoint] = []
    /// 调试行圈内直线数（构建 26）：白圈（60pt）里有几条线；检出数放后面
    /// 当次要信息（构建 27：后面那个数是裁剪区里检出的线数，不是全局数）。
    @Published private(set) var debugLinesInCircle: Int = 0
    private static let autoSnapEndpointsKey = "ar.autoSnapEndpoints"
    private static let autoDetectSegmentsKey = "ar.autoDetectSegments"
    private static let samePlaneCheckKey = "ar.samePlaneCheck"
    private static let visualDebugKey = "ar.visualDebug"
    private let defaults: UserDefaults
    @Published var dragOffset: CGSize = .zero
    @Published var viewSize: CGSize = .zero
    /// 场景实体版本号：线段 / 补边 / 待定点变化时 +1，coordinator 据此重建实体。
    @Published private(set) var sceneVersion = 0
    /// 本设备是否支持逐像素深度（静态能力查询结果，非本帧状态）。
    @Published private(set) var depthSupported = false

    /// 全部已量长度（米）。
    var totalMeters: Double { segments.reduce(0) { $0 + $1.meters } }

    // MARK: 内部状态

    private let measurement = ArMeasurement()
    private let smoother = ReticleSmoother()
    private let stability = PlacementStability()
    /// 待定点（第一点）的平面信息：同平面门以它为准（构建 12 恢复）。
    private var pendingPlaced: PlacedPoint?
    private var detectedEdgeUpdatedAt: TimeInterval = 0
    private var automaticSegmentIDs: Set<Int> = []
    private var lastResolvedTime: TimeInterval = 0
    /// 最近一帧的相机位置：放点时第二点沿它与相机的连线投影到
    /// 待定点所在平面上（构建 18 同一平面投影）。
    private var lastCameraPosition: ArPoint?
    private var lastTarget: CGPoint?
    private var wasCornerSnapped = false
    private var wasEndpointSnapped = false
    private var lastNearSegmentId: Int?
    private var lastShapeSegmentVersion = -1
    private var segmentsVersion = 0
    private var messageToken = 0
    /// 自动识别的停留计时（矩形 / 圆形各一个）。
    private var rectangleDwell = AutoDetectDwell()
    private var circleDwell = AutoDetectDwell()
    /// 直线检测最新一批视觉候选（P1 交点 / P3 端点 / P4 线上点）+ 到达时间。
    private var visualCandidates: [SnapCandidate] = []
    private var visualCandidatesAt: TimeInterval = 0
    /// 3 帧确认：同一候选（同类、3D 位置 1cm 内）连续最优的帧数。
    private var snapConfirmKey: String?
    private var snapConfirmCount = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        autoSnapEndpoints = defaults.object(forKey: Self.autoSnapEndpointsKey) as? Bool ?? true
        autoDetectSegments = defaults.object(forKey: Self.autoDetectSegmentsKey) as? Bool ?? true
        samePlaneCheck = defaults.object(forKey: Self.samePlaneCheckKey) as? Bool ?? false
        visualDebugEnabled = defaults.object(forKey: Self.visualDebugKey) as? Bool ?? false
    }

    // MARK: 会话配置

    func setDepthSupported(_ supported: Bool) {
        depthSupported = supported
    }

    /// 直线检测完成时由 coordinator 调：存下最新一批视觉候选；
    /// resolveReticle 每帧取 0.5 秒内的新鲜候选参与吸附。
    func updateSnapCandidates(_ candidates: [SnapCandidate]) {
        visualCandidates = candidates
        visualCandidatesAt = ProcessInfo.processInfo.systemUptime
    }

    /// 调试图叠加数据：检出的直线 + 候选交点（均为屏幕坐标）。
    func updateDebugOverlay(lines: [DebugLine], intersections: [CGPoint]) {
        debugLines = Array(lines.prefix(12))
        debugIntersections = intersections
        // 圈内直线数（构建 26）：调试行只看白圈里有几条线，检出数放后面。
        if let center = reticle?.screenPoint {
            debugLinesInCircle = linesInCircle(debugLines, center: center)
        } else {
            debugLinesInCircle = 0
        }
    }

    /// 清掉视觉锁定（放点完成 / 撤销 / 全清 / 准星丢失 / 关吸附时调）。
    private func clearSnapLock() {
        lockedSnap = nil
        lockedSnapScreenPoint = nil
        snapConfirmKey = nil
        snapConfirmCount = 0
    }

    /// 新鲜视觉候选（0.5 秒内）：每帧把三维坐标重投影成当前屏幕位置，
    /// 投不出去的丢掉。resolveReticle 内调。
    private func freshVisualCandidates(project: (ArPoint) -> CGPoint?) -> [SnapCandidate] {
        guard ProcessInfo.processInfo.systemUptime - visualCandidatesAt < kSnapCandidateFreshSeconds else { return [] }
        return visualCandidates.compactMap { candidate in
            guard let screen = project(candidate.position) else { return nil }
            return SnapCandidate(kind: candidate.kind, position: candidate.position, screenPoint: screen, confidence: candidate.confidence)
        }
    }

    // MARK: 准星解析（每帧由 coordinator 调用）

    /// 准星在屏幕上的位置：中央 + 手指拖动偏移（圆形限幅 160pt）。
    func currentReticleScreenPoint() -> CGPoint {
        reticleScreenPoint(viewSize: viewSize, dragOffset: dragOffset)
    }

    func resolveReticle(
        depthPoint: ArPoint?,
        depthZ: Float?,
        depthNormal: ArPoint?,
        geometryHits: [HitCandidate],
        estimatedHits: [HitCandidate],
        cameraPosition: ArPoint,
        cameraTransform: simd_float4x4,
        featurePoints: [ArPoint] = [],
        imageCorners: [ArPoint] = [],
        project: (ArPoint) -> CGPoint?
    ) {
        let target = currentReticleScreenPoint()
        let plane = selectPlaceableHit(geometryHits)
        let position: ArPoint
        let surfaceNormal: ArPoint?
        let planeID: UUID?
        let source: ReticleSource

        // 落点来源（构建 19）：激光雷达深度优先。深度是逐像素直接测的，
        // 不依赖视觉特征，空白墙上比平面锚点稳——平面锚点在特征少的墙上
        // 会飘，截图里“平面”来源 + 稳定门永远过不去就是这么来的。
        // 深度与平面差 2cm 以内才认（差多了说明深度打到了前景东西上，
        // 用平面）；深度法线拿不到时借平面法线（同一面，深度已对上）。
        let depthMatchesPlane = plane.map {
            depthAgreesWithHit(
                hitDistance: forwardDepth($0.position, cameraTransform: cameraTransform),
                depth: depthZ, tolerance: 0.02
            )
        } ?? true
        if let depthPoint, depthMatchesPlane {
            position = depthPoint
            surfaceNormal = depthNormal ?? plane?.normal
            planeID = plane?.planeId
            source = .depth
        } else if let plane {
            position = plane.position
            surfaceNormal = plane.normal
            planeID = plane.planeId
            source = .plane
        } else if !depthSupported, let estimated = bestEstimatedHit(estimatedHits) {
            position = estimated.position
            surfaceNormal = estimated.normal
            planeID = nil
            source = .estimatedPlane
        } else {
            clearReticle()
            return
        }

        let normal = surfaceNormal ?? (cameraPosition - position).normalized
        // 法线是否实测：surfaceNormal 为 nil 时 normal 是“正对相机”
        // 的显示兜底，不可靠——不能拿它去判定同平面（构建 12）。
        let normalReliable = surfaceNormal != nil
        let eligibleEndpoints = measurement.completedEndpoints.filter { endpoint in
            guard forwardDepth(endpoint, cameraTransform: cameraTransform) > 0,
                  let projected = project(endpoint) else { return false }
            return screenDistance(projected, target) <= 8 && endpoint.distance(to: position) <= 0.02
        }
        // 锁定点屏幕位置：每帧重投影（锁定的是三维坐标，屏幕位置跟着相机走）。
        if let locked = lockedSnap {
            lockedSnapScreenPoint = project(locked.position)
            if lockedSnapScreenPoint == nil {
                // 锁定点已出屏：脱开。
                clearSnapLock()
            }
        }
        // 吸附（构建 25 统一选）：视觉候选按优先级——P1 直线交点 >
        // P2 特征点角 > P3 线段端点 > P4 线上最近点；3 帧确认后锁定
        // （构建 27：交点一出现就锁定，不等 3 帧），锁定后落点就是
        // 锁定坐标。端点靠拢（已有端点）优先覆盖一切视觉吸附（现有行为），
        // 靠上时视觉锁定作废。
        // 设置开关（构建 19）：关掉自动吸附端点后，落点就是准星当前
        // 位置，不吸棱角也不吸端点；迟滞状态与视觉锁定清掉，重开不带旧状态。
        var point = position
        var snapKind: SnapKind = .none
        var endpoint: ArPoint?
        if autoSnapEndpoints {
            // 视觉候选：新鲜的直线检测结果（P1/P3/P4）+ 特征点角（P2）。
            var candidates = freshVisualCandidates(project: project)
            let cornerSnap = snapToFeaturePoint(
                base: position, normal: normal, planeId: planeID,
                featurePoints: featurePoints, imageCorners: [],
                wasCornerSnapped: wasCornerSnapped
            )
            if cornerSnap.snapped, let screen = project(cornerSnap.position) {
                candidates.append(SnapCandidate(kind: .featureCorner, position: cornerSnap.position, screenPoint: screen, confidence: 0.7))
            }
            wasCornerSnapped = cornerSnap.snapped
            // 画面角点（P3）：矩形/Hough 边的端点与 3D 交点；仍走同一套
            // 贴面校验（≤2cm、投影到面上）。
            let n = normal.normalized
            for corner in imageCorners {
                let offset = corner - position
                let perpendicular = simd_dot(offset, n)
                guard abs(perpendicular) <= kSnapPerpendicularToleranceMeters else { continue }
                let projectedCorner = corner - perpendicular * n
                guard let screen = project(projectedCorner) else { continue }
                candidates.append(SnapCandidate(kind: .lineEndpoint, position: projectedCorner, screenPoint: screen, confidence: 0.6))
            }
            let best = selectSnapCandidate(candidates, locked: lockedSnap, lockedScreenPoint: lockedSnapScreenPoint, target: target)
            if let best {
                if let locked = lockedSnap,
                   best.kind == locked.kind,
                   best.position.distance(to: locked.position) <= 0.01 {
                    // 已锁定，保持。
                } else if best.kind == .intersection {
                    // 构建 27（用户定）：圈内交点一出现就锁定，不用等 3 帧确认。
                    lockedSnap = best
                    lockedSnapScreenPoint = best.screenPoint
                    snapConfirmKey = nil
                    snapConfirmCount = 0
                } else {
                    // 新候选：连续 3 帧最优才锁定（非交点种类不变）。
                    let key = "\(best.kind)-\(Int((best.position.x * 100).rounded()))-\(Int((best.position.y * 100).rounded()))-\(Int((best.position.z * 100).rounded()))"
                    if key == snapConfirmKey { snapConfirmCount += 1 } else { snapConfirmKey = key; snapConfirmCount = 1 }
                    if snapConfirmCount >= kSnapConfirmFrames {
                        lockedSnap = best
                        lockedSnapScreenPoint = best.screenPoint
                        snapConfirmKey = nil
                        snapConfirmCount = 0
                    }
                }
            } else {
                snapConfirmKey = nil
                snapConfirmCount = 0
                // 构建 27：无候选时丢锁，必须连 lockedSnapScreenPoint 一起清——
                // 旧代码只清 lockedSnap，绿圈残留在上一帧位置，状态写“锁定 否”
                // 却还画着绿圈。解锁迟滞：交点锁在 75pt 脱开半径内时（检测丢帧、
                // 准星微挪），先保住锁，别在圈边上来回跳；超出才脱开。
                if let locked = lockedSnap, locked.kind == .intersection,
                   let lockedScreen = lockedSnapScreenPoint,
                   lockedScreen.distance(to: target) <= kSnapIntersectionExitRadiusPoints {
                    // 保住锁：锁定点仍在脱开半径内，不清除。
                } else {
                    clearSnapLock()
                }
            }
            if let locked = lockedSnap {
                point = locked.position
                snapKind = .corner
            } else if let best {
                point = best.position
                snapKind = .corner
            }
            endpoint = findEndpointSnapTarget(
                point: point, existing: eligibleEndpoints, wasEndpointSnapped: wasEndpointSnapped
            )
            if let endpoint {
                point = endpoint
                snapKind = .endpoint
                clearSnapLock()
            }
        } else {
            wasCornerSnapped = false
            wasEndpointSnapped = false
            clearSnapLock()
        }
        if let previous = reticle, let lastTarget,
           previous.source != source || previous.planeId != planeID ||
           previous.snapKind != snapKind || screenDistance(lastTarget, target) > 2 {
            stability.reset()
            smoother.reset()
        }
        stability.add(point)
        // 锁定后落点就是锁定坐标，不再经过平滑（锁定点在世界坐标里不动）。
        let displayed = endpoint ?? (lockedSnap != nil ? point : smoother.smooth(point))
        let projected = project(displayed) ?? target
        lastTarget = target
        lastResolvedTime = ProcessInfo.processInfo.systemUptime
        lastCameraPosition = cameraPosition
        wasEndpointSnapped = endpoint != nil

        reticle = ReticleState(
            position: displayed, normal: normal, normalReliable: normalReliable,
            planeId: planeID, snapKind: snapKind,
            screenPoint: projected, discRatio: discScreenRatio(
                normal: normal, viewDirection: (cameraPosition - displayed).normalized
            ),
            source: source
        )
        // 实时长度：门开时，有待定点时用投影到待定点所在平面上的点算
        // （与最终成段一致，预览和结果不差那 2cm 内的高度误差）；
        // 门关时（构建 21）不投影，直接算两点之间的直线距离；
        // 靠上已有端点时不投影（共享端点不能挪走）。
        let liveTarget: ArPoint
        if samePlaneCheck, let pending = pendingPlaced, snapKind != .endpoint,
           let normal = pending.normal,
           let projectedPoint = projectPointOntoPlane(
               displayed, cameraPosition: cameraPosition,
               planePoint: pending.position, planeNormal: normal
           ) {
            liveTarget = projectedPoint
        } else {
            liveTarget = displayed
        }
        liveCurrentMeters = pendingPoint.map { Double($0.distance(to: liveTarget)) }
            ?? measurement.lastSegmentMeters
        // 实时预览角（构建 28）：放第二段时准星移动，角度实时变。
        updateLiveAngle(liveTarget: liveTarget, snapKind: snapKind)
    }

    func clearReticle() {
        smoother.reset()
        stability.reset()
        updateDetectedEdge(nil)
        clearSnapLock()
        lastTarget = nil
        wasCornerSnapped = false
        wasEndpointSnapped = false
        liveAngle = nil
        if reticle != nil {
            reticle = nil
            liveCurrentMeters = pendingPoint == nil ? measurement.lastSegmentMeters : nil
        }
    }

    private func screenDistance(_ first: CGPoint, _ second: CGPoint) -> CGFloat {
        hypot(first.x - second.x, first.y - second.y)
    }

    // MARK: 放点 / 撤销 / 擦除 / 清除

    /// 圆钮点按：放点；橡皮擦模式下改为删准星对准的线段。
    func handleRoundButtonTap() {
        if isEraseMode {
            eraseSegmentAtReticle()
        } else {
            placePoint()
        }
    }

    /// Confirm against the position shown just before the release.
    func handleReticleDragEnded(at offset: CGSize) {
        dragOffset = hypot(offset.width, offset.height) < 12 ? .zero : offset
        defer { dragOffset = .zero }
        guard let lastTarget, screenDistance(lastTarget, currentReticleScreenPoint()) <= 3 else {
            setMessage("稳住准星再松手")
            return
        }
        handleRoundButtonTap()
    }

    var canDetectEdge: Bool { !isEraseMode && pendingPoint == nil && autoDetectSegments }

    /// 检出的线段至少停留 1 秒（构建 18）：显示出来后，最后一次检到
    /// 起 1 秒内，检测丢帧、准星稍微挪开也继续显示；超过 1 秒没再
    /// 检到才消失。detectedEdgeUpdatedAt 只在真检到时更新，
    /// 选取新鲜度与停留时长用同一个窗口。
    /// 用户明确按下的清除（放点、选段、清除、切橡皮擦）走 force，立即清。
    let kDetectedEdgeHoldSeconds: TimeInterval = 1.0

    func updateDetectedEdge(_ edge: DetectedEdge?, force: Bool = false) {
        updateDetectedEdge(edge, now: ProcessInfo.processInfo.systemUptime, force: force)
    }

    func updateDetectedEdge(_ edge: DetectedEdge?, now: TimeInterval, force: Bool = false) {
        let candidate: DetectedEdge? = canDetectEdge ? edge.flatMap { edge in
            segments.contains(where: { edge.matches($0) }) ? nil : edge
        } : nil
        if let candidate {
            if candidate != detectedEdge { detectedEdge = candidate }
            detectedEdgeUpdatedAt = now
            return
        }
        if !force, detectedEdge != nil, now - detectedEdgeUpdatedAt < kDetectedEdgeHoldSeconds {
            return
        }
        detectedEdge = nil
    }

    func selectDetectedEdge() {
        guard let edge = detectedEdge, canDetectEdge,
              ProcessInfo.processInfo.systemUptime - detectedEdgeUpdatedAt < kDetectedEdgeHoldSeconds else {
            updateDetectedEdge(nil, force: true)
            return
        }
        let segment = measurement.addSegment(from: edge.from, to: edge.to)
        automaticSegmentIDs.insert(segment.id)
        updateDetectedEdge(nil, force: true)
        didComplete(segment)
    }

    private func didComplete(_ segment: ArSegment) {
        pendingPoint = nil
        pendingPlaced = nil
        clearSnapLock()
        updateDetectedEdge(nil, force: true)
        segments = measurement.completed
        segmentsVersion += 1
        sceneVersion += 1
        liveCurrentMeters = segment.meters
        liveAngle = nil
        recomputeAngles()
        recomputeActiveShapes(force: true)
    }

    func placePoint() {
        guard let current = reticle else {
            setMessage("先对准平面或物体表面")
            return
        }
        guard stability.isStable, ProcessInfo.processInfo.systemUptime - lastResolvedTime < 0.2 else {
            setMessage("落点还在漂移，稍等一下")
            return
        }
        // 加号取点（构建 25）：测量点 = 已锁定的吸附世界坐标 ?? 手动世界坐标。
        // 吸附成功后，实际测量坐标、绿色光标位置和最终添加的测量点完全一致；
        // 锁定时 reticle.position 本来就是锁定坐标，这里再显式取一次，
        // 防止以后改动 resolveReticle 时悄悄用回屏幕中心坐标。
        let position = lockedSnap?.position ?? current.position
        if measurement.hasPendingPoint {
            // 同平面门（构建 12 恢复，构建 21 加开关：默认关）：
            // 开时第二点必须和待定点在同一平面上，否则不成段。
            // 05d857e 重写放点流程时把这道门删了，17.5 厘米那条线就是
            // 这样横跨台面边沿量出来的——门删了之后，checkSamePlane
            // 只剩死代码，一个调用方都没有。
            // 关时整道门跳过（checkSamePlane 那路和靠上已有端点时只查
            // 端点到待定点平面距离那路都跳过），第二点直接放——法线
            // 估计误差大时这道门常把同一个面误判成不在同一面。
            if samePlaneCheck, let pending = pendingPlaced {
                let check: PlaneCheck
                if current.snapKind == .endpoint {
                    // 靠上已有端点：只看端点到待定点所在平面的距离；
                    // 待定点法线不可靠时无法验证，不放行。
                    if !pending.normalReliable {
                        check = .noPlane
                    } else {
                        let dist = abs(simd_dot(current.position - pending.position, pending.normal?.normalized ?? SIMD3<Float>(0, 1, 0)))
                        check = dist <= kSamePlaneDistanceMeters ? .samePlane : .differentPlane
                    }
                } else {
                    let placed = PlacedPoint(position: position, planeId: current.planeId, normal: current.normal, normalReliable: current.normalReliable)
                    check = checkSamePlane(pending, placed)
                }
                switch check {
                case .differentPlane:
                    setMessage("两点不在同一平面，挪一下再试")
                    return
                case .noPlane:
                    setMessage("无法确认两点在同一平面，换个角度再试")
                    return
                case .samePlane:
                    break
                }
            }
            // 同一平面投影（构建 18，构建 21 加开关：门关时停）：
            // 开时第二点沿它与相机的连线投影到待定点所在平面上再成段
            // ——两端各读各的深度时，高度误差直接进长度；投影后两端
            // 严格共面。待定点的射线与平面相交就是它自己（它就在平面
            // 上），所以只投影第二点。
            // 关时跳过投影：门关了就没法再保证两点共面，继续投影会把
            // 跨面的真距离悄悄压扁，数字是错的还看不出来；关时量的是
            // 两点之间的直线距离（和苹果测距仪一样）。
            // 靠上已有端点时不投影（共享端点不能挪走）；
            // 射线平行平面时投影失败，用原点（门已保证在 2cm 内）。
            var finalPosition = position
            if samePlaneCheck, current.snapKind != .endpoint,
               let pending = pendingPlaced, let normal = pending.normal,
               let camera = lastCameraPosition,
               let projected = projectPointOntoPlane(
                   position, cameraPosition: camera,
                   planePoint: pending.position, planeNormal: normal
               ) {
                finalPosition = projected
            }
            if let segment = measurement.addPoint(finalPosition) {
                didComplete(segment)
            }
        } else {
            measurement.addPoint(position)
            pendingPoint = position
            pendingPlaced = PlacedPoint(position: position, planeId: current.planeId, normal: current.normal, normalReliable: current.normalReliable)
            clearSnapLock()
            updateDetectedEdge(nil, force: true)
            sceneVersion += 1
        }
    }

    /// 撤销：只撤未成段的待定点。
    func undo() {
        guard measurement.hasPendingPoint else { return }
        measurement.undo()
        pendingPoint = nil
        pendingPlaced = nil
        clearSnapLock()
        sceneVersion += 1
    }

    /// 橡皮擦：对准线段按圆钮，删整条用户线段（补边不是用户线段，不参与）。
    func eraseSegmentAtReticle() {
        guard let current = reticle else {
            setMessage("先对准一条线")
            return
        }
        guard let target = measurement.findSegmentNear(current.position) else {
            setMessage("对准一条线再按")
            return
        }
        measurement.removeSegment(id: target.id)
        automaticSegmentIDs.remove(target.id)
        segments = measurement.completed
        segmentsVersion += 1
        sceneVersion += 1
        recomputeAngles()
        recomputeActiveShapes(force: true)
    }

    /// 清除：全清，并退出擦除模式。
    func clearAll() {
        measurement.clear()
        automaticSegmentIDs.removeAll()
        updateDetectedEdge(nil, force: true)
        clearSnapLock()
        pendingPoint = nil
        pendingPlaced = nil
        segments = []
        activeShapes = []
        angles = []
        liveAngle = nil
        protractorDiscs = []
        segmentsVersion += 1
        sceneVersion += 1
        isEraseMode = false
        liveCurrentMeters = nil
        lastNearSegmentId = nil
    }

    func toggleEraseMode() {
        isEraseMode.toggle()
        updateDetectedEdge(nil, force: true)
    }

    func toggleUnit() {
        unit = unit == .cm ? .inch : .cm
    }

    // MARK: 图形识别门控

    /// 图形识别只在准星停留在某条线段上时展示：只认包含该线段的图形
    /// （U 形三条边链，见 recognizeShapes；L 形补全构建 21 已删）。
    /// 准星离开线段时图形隐藏；线段变化时强制重算。
    func updateActiveShapes(nearSegment: ArSegment?) {
        let nearId = nearSegment?.id
        if nearId == lastNearSegmentId, lastShapeSegmentVersion == segmentsVersion {
            return
        }
        lastNearSegmentId = nearId
        lastShapeSegmentVersion = segmentsVersion
        recomputeActiveShapes(force: false)
    }

    private func recomputeActiveShapes(force: Bool) {
        let all = recognizeShapes(measurement.completed.filter { !automaticSegmentIDs.contains($0.id) })
        let filtered: [ArShape]
        if let nearId = lastNearSegmentId {
            filtered = all.filter { $0.sourceSegmentIds.contains(nearId) }
        } else {
            filtered = []
        }
        if force || filtered.map(\.id) != activeShapes.map(\.id) {
            activeShapes = filtered
            sceneVersion += 1
        }
    }

    // MARK: 自动识别：矩形 / 圆形

    /// 矩形候选（coordinator 每帧送来；nil 表示本帧没检到，或被门控拦住）。
    /// 校验 + 同一矩形停留满 0.5 秒后才发布；准星挪开、矩形换了就隐藏重计。
    func updateAutoRectangle(_ candidate: AutoRectangleCandidate?, now: TimeInterval) {
        guard !isEraseMode, let candidate,
              let measured = measureRectangleCorners(candidate.corners) else {
            rectangleDwell.reset()
            hideAutoRectangle()
            return
        }
        let rect = DetectedRectangle(
            corners: candidate.corners,
            longSideMeters: measured.longSide, shortSideMeters: measured.shortSide,
            areaSquareMeters: measured.area, normal: measured.normal,
            source: candidate.source
        )
        if rectangleDwell.currentKey != rect.dwellKey {
            hideAutoRectangle()
        }
        if rectangleDwell.update(key: rect.dwellKey, now: now) {
            if let current = detectedRectangle, current.isSameAs(rect) {
                // 同一个矩形，角点挪动超过 1cm 才更新显示，避免每帧重建实体。
                if !current.isSameAs(rect, tolerance: 0.01) {
                    detectedRectangle = rect
                    sceneVersion += 1
                }
            } else {
                detectedRectangle = rect
                sceneVersion += 1
            }
        }
    }

    private func hideAutoRectangle() {
        if detectedRectangle != nil {
            detectedRectangle = nil
            sceneVersion += 1
        }
    }

    /// 圆形候选（coordinator 每帧送来；nil 表示本帧没检到，或被门控拦住）。
    /// 校验 + 同一个圆停留满 0.5 秒后才发布；准星挪开、圆换了就隐藏重计。
    func updateAutoCircle(_ candidate: AutoCircleCandidate?, now: TimeInterval) {
        guard !isEraseMode, let candidate,
              let measured = measureCircle3D(center: candidate.center, rimPoints: candidate.rimPoints, normal: candidate.normal) else {
            circleDwell.reset()
            hideAutoCircle()
            return
        }
        let circle = DetectedCircle(
            center: candidate.center, radius: measured.radius,
            normal: candidate.normal, source: candidate.source
        )
        if circleDwell.currentKey != circle.dwellKey {
            hideAutoCircle()
        }
        if circleDwell.update(key: circle.dwellKey, now: now) {
            if let current = detectedCircle, current.isSameAs(circle) {
                if !current.isSameAs(circle, tolerance: 0.01) {
                    detectedCircle = circle
                    sceneVersion += 1
                }
            } else {
                detectedCircle = circle
                sceneVersion += 1
            }
        }
    }

    private func hideAutoCircle() {
        if detectedCircle != nil {
            detectedCircle = nil
            sceneVersion += 1
        }
    }

    // MARK: 标签覆盖层（coordinator 每帧投影后填入）

    func setLabelOverlays(_ overlays: [LabelOverlay]) {
        if overlays != labelOverlays {
            labelOverlays = overlays
        }
    }

    /// 量角器圆盘（coordinator 每帧投影后填入）。
    func setProtractorDiscs(_ discs: [ProtractorDiscOverlay]) {
        if discs != protractorDiscs {
            protractorDiscs = discs
        }
    }

    // MARK: 夹角（构建 28）

    /// 从已完成线段重算全部共用端点夹角；线段变化时调。
    private func recomputeAngles() {
        let next = anglesFromSegments(measurement.completed)
        if next != angles {
            angles = next
        }
    }

    /// 放第二段时的实时预览角：待定点是共用端点（情形一），或准星
    /// 正吸在已有端点上（情形二）时才有；否则为 nil。
    /// 只在角度变化超过 0.05° 时才发布，避免每帧抖动重画。
    private func updateLiveAngle(liveTarget: ArPoint, snapKind: SnapKind) {
        var preview: ArAngle?
        if let pending = pendingPoint {
            // 情形一：待定点本身就是已有端点——第二段从它出发，
            // 另一条边是待定点所在已完成线段的另一端。
            if let host = measurement.completed.last(where: { segment in
                segment.from.distance(to: pending) <= kSharedEndpointToleranceMeters
                    || segment.to.distance(to: pending) <= kSharedEndpointToleranceMeters
            }) {
                let otherEnd = host.from.distance(to: pending) <= kSharedEndpointToleranceMeters ? host.to : host.from
                let rayLive = liveTarget - pending
                if simd_length(rayLive) >= kMinAngleRayMeters,
                   otherEnd.distance(to: pending) >= kMinAngleRayMeters {
                    let degrees = angleBetween(otherEnd - pending, rayLive)
                    preview = ArAngle(
                        id: "live", vertex: pending, firstEnd: otherEnd, secondEnd: liveTarget,
                        degrees: degrees, firstSegmentId: host.id, secondSegmentId: -1
                    )
                }
            }
            // 情形二：待定点是新点，准星正吸在已有端点上——
            // 第二点落上去就成段、共用那个端点。
            if preview == nil, snapKind == .endpoint,
               let vertex = reticle?.position,
               let host = measurement.completed.last(where: { segment in
                   segment.from.distance(to: vertex) <= kSharedEndpointToleranceMeters
                       || segment.to.distance(to: vertex) <= kSharedEndpointToleranceMeters
               }) {
                let otherEnd = host.from.distance(to: vertex) <= kSharedEndpointToleranceMeters ? host.to : host.from
                if otherEnd.distance(to: vertex) >= kMinAngleRayMeters,
                   pending.distance(to: vertex) >= kMinAngleRayMeters {
                    let degrees = angleBetween(otherEnd - vertex, pending - vertex)
                    preview = ArAngle(
                        id: "live", vertex: vertex, firstEnd: otherEnd, secondEnd: pending,
                        degrees: degrees, firstSegmentId: host.id, secondSegmentId: -1
                    )
                }
            }
        }
        if let preview {
            if let current = liveAngle, abs(current.degrees - preview.degrees) <= 0.05,
               current.vertex.distance(to: preview.vertex) <= 0.001 {
                return
            }
            liveAngle = preview
        } else if liveAngle != nil {
            liveAngle = nil
        }
    }

    // MARK: 提示

    func setMessage(_ text: String) {
        message = text
        messageToken += 1
        let token = messageToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, self.messageToken == token else { return }
            self.message = nil
        }
    }

    func clearMessage() {
        messageToken += 1
        message = nil
    }
}
