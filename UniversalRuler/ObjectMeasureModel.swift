import CoreGraphics
import Foundation
import simd

// MARK: - 视觉识别物体尺寸（单独模块，不复用 AR 尺的自动识别）
//
// 思路（用户 2026-12-07 定）：用线识别物体长宽高的横截面，再拼成立方体。
// 1. 检出物体的边缘线（Vision 轮廓 → 折线简化成线段），按三个主方向
//    分组（竖直 = 高；另外两个水平方向 = 长、宽）。
// 2. 每个方向的线对应一个横截面：正面一组线拼出高×宽截面，侧面一组
//    线拼出高×深截面，三个截面合起来就是长方体。
// 3. 线在画面里没有尺寸，真实长度靠激光雷达深度（角点反投影成三维点）。
// 4. 看不见的边按直角关系从可见边推，但推不出来的不硬编：正对着拍、
//    某个方向一组线都没有时，那个数就不出，提示斜一点拍。
// 局限：轮廓要跟背景有明显边界才认得出来；背面、椅腿这些看不见的
// 部分靠可见边推，精度不如平面图形；光线暗、地面反光、物体贴墙时
// 误差会大。
// 不规则形状不做（用户 2026-12-07 定：构建 16 只做矩形和圆形自动识别
// + 这个长方体模块）；椅子绕着扫算高宽深不做（同日定：先不进代码）。

// MARK: 折线简化

/// 折线简化（Douglas–Peucker）：轮廓点太多时压成少数几个拐点，
/// 相邻拐点连起来就是边缘线。tolerance 用屏幕点数。纯函数，可测试。
func simplifyPolyline(_ points: [CGPoint], tolerance: CGFloat) -> [CGPoint] {
    guard points.count > 2, tolerance > 0 else { return points }
    var keep = [Bool](repeating: false, count: points.count)
    keep[0] = true
    keep[points.count - 1] = true
    var stack = [(0, points.count - 1)]
    while let (first, last) = stack.popLast() {
        guard last - first > 1 else { continue }
        let a = points[first], b = points[last]
        let dx = b.x - a.x, dy = b.y - a.y
        let len = hypot(dx, dy)
        var maxDist: CGFloat = 0
        var maxIndex = first
        for i in (first + 1)..<last {
            let p = points[i]
            let dist: CGFloat
            if len < 1e-9 {
                dist = hypot(p.x - a.x, p.y - a.y)
            } else {
                dist = abs(dy * p.x - dx * p.y + b.x * a.y - b.y * a.x) / len
            }
            if dist > maxDist {
                maxDist = dist
                maxIndex = i
            }
        }
        if maxDist > tolerance {
            keep[maxIndex] = true
            stack.append((first, maxIndex))
            stack.append((maxIndex, last))
        }
    }
    return points.enumerated().compactMap { keep[$0.offset] ? $0.element : nil }
}

/// 闭合轮廓点转边缘线段：简化后相邻拐点连线（含首尾相连），
/// 太短的（<8pt）不要。纯函数，可测试。
func contourSegments(_ points: [CGPoint], tolerance: CGFloat = 4, minLengthPoints: CGFloat = 8) -> [(CGPoint, CGPoint)] {
    let simplified = simplifyPolyline(points, tolerance: tolerance)
    guard simplified.count >= 2 else { return [] }
    var segments: [(CGPoint, CGPoint)] = []
    for i in simplified.indices {
        let from = simplified[i]
        let to = simplified[(i + 1) % simplified.count]
        if hypot(to.x - from.x, to.y - from.y) >= minLengthPoints {
            segments.append((from, to))
        }
    }
    return segments
}

// MARK: 三个主方向

/// 物体的三个主方向：up（竖直 = 高）、axisA（正面横向 = 宽）、
/// axisB（深度方向，与 up、axisA 正交）。
struct ObjectAxes {
    let up: ArPoint
    let axisA: ArPoint
    let axisB: ArPoint
}

/// 方向分组容差：线段方向与主方向夹角 ≤15° 归入该组。
let kObjectDirectionToleranceDegrees = 15.0

/// 定三个主方向：up 取世界竖直 (0,1,0)；axisA 取正面法线的水平垂直
/// 方向（正面横向）；axisB = up × axisA（深度方向）。
/// 正面法线拿不到时，axisA 取最长水平线段的方向；再没有就取相机
/// 朝向的水平垂直方向（调用方给 fallbackForward，朝向相机前方）。
func computeObjectAxes(
    frontNormal: ArPoint?,
    segments: [ArSegment],
    fallbackForward: ArPoint
) -> ObjectAxes {
    let up = SIMD3<Float>(0, 1, 0)
    var axisA: ArPoint?
    if let frontNormal {
        // 正面法线去掉竖直分量，剩下的水平方向就是正面朝向；
        // axisA 与它垂直（沿正面横向）。
        let horizontal = SIMD3<Float>(frontNormal.x, 0, frontNormal.z)
        if simd_length(horizontal) > 0.2 {
            axisA = simd_cross(up, horizontal).normalized
        }
    }
    if axisA == nil {
        // 最长水平线段的方向（与竖直夹角 >75° 才算水平）。
        var longest: ArSegment?
        var longestLen: Float = 0
        for s in segments {
            let dir = (s.to - s.from).normalized
            let angleToUp = angleBetween(dir, up)
            guard angleToUp > 75 && angleToUp < 105 else { continue }
            let len = simd_length(s.to - s.from)
            if len > longestLen {
                longestLen = len
                longest = s
            }
        }
        if let longest {
            let dir = (longest.to - longest.from).normalized
            let horizontal = SIMD3<Float>(dir.x, 0, dir.z)
            if simd_length(horizontal) > 1e-6 {
                axisA = horizontal.normalized
            }
        }
    }
    if axisA == nil {
        let forward = SIMD3<Float>(fallbackForward.x, 0, fallbackForward.z)
        axisA = simd_length(forward) > 1e-6
            ? simd_cross(up, forward).normalized
            : SIMD3<Float>(1, 0, 0)
    }
    let a = axisA!
    let b = simd_cross(up, a).normalized
    return ObjectAxes(up: up, axisA: a, axisB: b)
}

/// 按三个主方向给 3D 线段分组：线段方向与主方向夹角 ≤15° 归入该组；
/// 哪个都不贴的丢掉（斜线、噪声）。
func groupSegmentsByDirection(
    _ segments: [ArSegment],
    axes: ObjectAxes,
    toleranceDegrees: Double = kObjectDirectionToleranceDegrees
) -> (vertical: [ArSegment], axisA: [ArSegment], axisB: [ArSegment]) {
    var vertical: [ArSegment] = []
    var axisA: [ArSegment] = []
    var axisB: [ArSegment] = []
    for s in segments {
        let dir = (s.to - s.from).normalized
        func angleTo(_ axis: ArPoint) -> Double {
            let angle = angleBetween(dir, axis)
            return min(angle, 180 - angle)
        }
        let angles = [
            (angleTo(axes.up), 0),
            (angleTo(axes.axisA), 1),
            (angleTo(axes.axisB), 2),
        ]
        let best = angles.min(by: { $0.0 < $1.0 })!
        guard best.0 <= toleranceDegrees else { continue }
        switch best.1 {
        case 0: vertical.append(s)
        case 1: axisA.append(s)
        default: axisB.append(s)
        }
    }
    return (vertical, axisA, axisB)
}

/// 一组线段沿某个方向轴的跨度（米）：端点投影到轴上，取最大减最小。
/// 空组返回 nil。
func axisExtent(segments: [ArSegment], axis: ArPoint) -> Float? {
    guard !segments.isEmpty else { return nil }
    let a = axis.normalized
    var minValue = Float.greatestFiniteMagnitude
    var maxValue = -Float.greatestFiniteMagnitude
    for s in segments {
        for p in [s.from, s.to] {
            let t = simd_dot(p, a)
            minValue = min(minValue, t)
            maxValue = max(maxValue, t)
        }
    }
    return maxValue - minValue
}

// MARK: 长方体

/// 长方体测量结果：三个数都可能缺（没看到那个方向的线）。
/// 缺的数界面显示“斜一点拍才能量”，绝不编数。
/// 整体太小（三个数里最大的 <5cm）时整个物体不认，返回 nil。
struct DetectedCuboid {
    let center: ArPoint
    let up: ArPoint
    let axisA: ArPoint
    let axisB: ArPoint
    let heightMeters: Float?
    let widthMeters: Float?
    let depthMeters: Float?

    var maxDimensionMeters: Float {
        [heightMeters, widthMeters, depthMeters].compactMap { $0 }.max() ?? 0
    }

    var isComplete: Bool {
        heightMeters != nil && widthMeters != nil && depthMeters != nil
    }

    /// 停留键：中心 + 三个数取整到厘米。
    var dwellKey: String {
        let dims = [heightMeters, widthMeters, depthMeters]
            .map { $0.map { String(format: "%.2f", $0) } ?? "-" }
            .joined(separator: "|")
        return String(format: "%.2f,%.2f,%.2f|%@", center.x, center.y, center.z, dims)
    }

    /// 同一个长方体吗：中心差 ≤ 容差且各维差 ≤ 容差（缺失状态也要一致）。
    func isSameAs(_ other: DetectedCuboid, tolerance: Float = kAutoDetectMatchMeters) -> Bool {
        guard center.distance(to: other.center) <= tolerance else { return false }
        for (a, b) in [(heightMeters, other.heightMeters), (widthMeters, other.widthMeters), (depthMeters, other.depthMeters)] {
            switch (a, b) {
            case (nil, nil): continue
            case let (x?, y?): guard abs(x - y) <= tolerance else { return false }
            default: return false
            }
        }
        return true
    }

    /// 线框边：缺失的维按 0 算，只画能量到的面（正对着拍只有高×宽
    /// 的正面；斜着拍三面全有时画完整 12 条边）。
    func wireframeEdges() -> [(from: ArPoint, to: ArPoint)] {
        let h = (heightMeters ?? 0) / 2
        let w = (widthMeters ?? 0) / 2
        let d = (depthMeters ?? 0) / 2
        func corner(_ sy: Float, _ sx: Float, _ sz: Float) -> ArPoint {
            center + up * (sy * h) + axisA * (sx * w) + axisB * (sz * d)
        }
        // 8 个角点：y=高，x=宽，z=深。
        let c000 = corner(-1, -1, -1), c001 = corner(-1, -1, 1)
        let c010 = corner(-1, 1, -1), c011 = corner(-1, 1, 1)
        let c100 = corner(1, -1, -1), c101 = corner(1, -1, 1)
        let c110 = corner(1, 1, -1), c111 = corner(1, 1, 1)
        var edges: [(ArPoint, ArPoint)] = []
        // 前后面（高×宽）：宽已知时画。
        if widthMeters != nil, heightMeters != nil {
            edges += [(c000, c010), (c010, c110), (c110, c100), (c100, c000)]
        }
        // 侧面（高×深）：深已知时画。
        if depthMeters != nil, heightMeters != nil {
            edges += [(c000, c001), (c001, c101), (c101, c100)]
            if widthMeters != nil {
                edges += [(c010, c011), (c011, c111), (c111, c110)]
            }
        }
        // 顶底连线：三面全有时补齐。
        if isComplete {
            edges += [(c001, c011), (c101, c111)]
        }
        return edges
    }
}

/// 三个截面拼长方体：每组线段沿各自方向轴的跨度就是那个维度的长度。
/// 某组没有线、或跨度 <1cm，那个数记缺（不硬编）；三个数里最大的
/// <5cm 时整个物体不认，返回 nil。中心取三组端点的包围盒中心。
func assembleCuboid(
    vertical: [ArSegment], axisA: [ArSegment], axisB: [ArSegment], axes: ObjectAxes
) -> DetectedCuboid? {
    func dim(_ segments: [ArSegment], _ axis: ArPoint) -> Float? {
        guard let extent = axisExtent(segments: segments, axis: axis), extent >= 0.01 else { return nil }
        return extent
    }
    let height = dim(vertical, axes.up)
    let width = dim(axisA, axes.axisA)
    let depth = dim(axisB, axes.axisB)
    guard height != nil || width != nil || depth != nil else { return nil }
    let maxDim = [height, width, depth].compactMap { $0 }.max() ?? 0
    guard maxDim >= kAutoDetectMinSizeMeters else { return nil }
    // 包围盒中心：三组端点在各自轴上的中点合成。
    let allPoints = (vertical + axisA + axisB).flatMap { [$0.from, $0.to] }
    func axisCenter(_ axis: ArPoint) -> Float {
        let ts = allPoints.map { simd_dot($0, axis.normalized) }
        guard let lo = ts.min(), let hi = ts.max() else { return 0 }
        return (lo + hi) / 2
    }
    // 参考点取端点质心，再沿各轴挪到包围盒中点。
    let centroid = allPoints.reduce(SIMD3<Float>(0, 0, 0), +) / Float(max(allPoints.count, 1))
    var center = centroid
    for (axis, _) in [(axes.up, height), (axes.axisA, width), (axes.axisB, depth)] {
        let a = axis.normalized
        let current = simd_dot(centroid, a)
        center += a * (axisCenter(a) - current)
    }
    return DetectedCuboid(
        center: center, up: axes.up, axisA: axes.axisA, axisB: axes.axisB,
        heightMeters: height, widthMeters: width, depthMeters: depth
    )
}

// MARK: 圆柱（杯子）

/// 圆柱包围盒（杯子）：杯口圆直径 = 深度（单视角假设，界面上写明
/// “深按杯口直径算”，因为单视角看不到杯底前后）；高 = 杯身竖直
/// 线段的跨度。玻璃杯、亮面杯激光雷达测不准（深度置信度不够、
/// 取不到点）时，调用方根本拿不到圆，就不硬出数。
struct DetectedCylinder {
    let center: ArPoint
    let radius: Float
    let heightMeters: Float
    let up: ArPoint

    var diameterMeters: Float { radius * 2 }
    /// 深度按杯口直径算（单视角假设）。
    var depthMeters: Float { diameterMeters }
    var areaSquareMeters: Double { Double.pi * Double(radius * radius) }

    /// 停留键：圆心 + 半径 + 高取整到厘米。
    var dwellKey: String {
        String(format: "%.2f,%.2f,%.2f|%.2f|%.2f", center.x, center.y, center.z, radius, heightMeters)
    }

    func isSameAs(_ other: DetectedCylinder, tolerance: Float = kAutoDetectMatchMeters) -> Bool {
        center.distance(to: other.center) <= tolerance
            && abs(radius - other.radius) <= tolerance
            && abs(heightMeters - other.heightMeters) <= tolerance
    }
}

/// 杯口圆 + 杯身边线量圆柱：竖直线段里、水平方向离圆心轴 ≤ 直径的
/// 那些，沿 up 轴的跨度就是杯高。直径 ≥5cm、高 ≥3cm 才认。
func measureCylinder(
    circle: DetectedCircle, verticalSegments: [ArSegment], up: ArPoint
) -> DetectedCylinder? {
    guard circle.diameterMeters >= kAutoDetectMinSizeMeters else { return nil }
    let axis = up.normalized
    let near = verticalSegments.filter { s in
        let mid = s.from.midpoint(s.to)
        let offset = mid - circle.center
        let lateral = offset - simd_dot(offset, axis) * axis
        return simd_length(lateral) <= circle.diameterMeters
    }
    guard let height = axisExtent(segments: near, axis: axis), height >= 0.03 else { return nil }
    return DetectedCylinder(center: circle.center, radius: circle.radius, heightMeters: height, up: axis)
}

// MARK: - ObjectMeasureModel：视觉识别会话状态机

/// 视觉识别物体尺寸的会话状态（ObservableObject）。
/// 圆柱优先：杯口圆 + 杯身边线都对得上时显示圆柱，否则显示长方体；
/// 两者都没有时什么都不显示。停留 0.5 秒才显示，抖一下不跳数字。
final class ObjectMeasureModel: ObservableObject {
    @Published var unit: RulerUnit = .cm
    @Published private(set) var cuboid: DetectedCuboid?
    @Published private(set) var cylinder: DetectedCylinder?
    @Published private(set) var labelOverlays: [LabelOverlay] = []
    /// 提示（比如玻璃杯面反光测不准）；2.5 秒后自动消失。
    @Published private(set) var hint: String?

    private var cuboidDwell = AutoDetectDwell()
    private var cylinderDwell = AutoDetectDwell()
    private var hintToken = 0

    func toggleUnit() {
        unit = unit == .cm ? .inch : .cm
    }

    func updateCuboid(_ candidate: DetectedCuboid?, now: TimeInterval) {
        guard let candidate else {
            cuboidDwell.reset()
            hideCuboid()
            return
        }
        if cuboidDwell.currentKey != candidate.dwellKey {
            hideCuboid()
        }
        if cuboidDwell.update(key: candidate.dwellKey, now: now) {
            if let current = cuboid, current.isSameAs(candidate) {
                if !current.isSameAs(candidate, tolerance: 0.01) {
                    cuboid = candidate
                }
            } else {
                cuboid = candidate
            }
        }
    }

    private func hideCuboid() {
        if cuboid != nil {
            cuboid = nil
        }
    }

    func updateCylinder(_ candidate: DetectedCylinder?, now: TimeInterval) {
        guard let candidate else {
            cylinderDwell.reset()
            hideCylinder()
            return
        }
        if cylinderDwell.currentKey != candidate.dwellKey {
            hideCylinder()
        }
        if cylinderDwell.update(key: candidate.dwellKey, now: now) {
            if let current = cylinder, current.isSameAs(candidate) {
                if !current.isSameAs(candidate, tolerance: 0.01) {
                    cylinder = candidate
                }
            } else {
                cylinder = candidate
            }
        }
    }

    private func hideCylinder() {
        if cylinder != nil {
            cylinder = nil
        }
    }

    func setLabelOverlays(_ overlays: [LabelOverlay]) {
        if overlays != labelOverlays {
            labelOverlays = overlays
        }
    }

    func setHint(_ text: String) {
        hint = text
        hintToken += 1
        let token = hintToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, self.hintToken == token else { return }
            self.hint = nil
        }
    }
}
