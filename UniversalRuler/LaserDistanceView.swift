import ARKit
import CoreVideo
import RealityKit
import SwiftUI
import UIKit
import simd

struct LaserDistanceView: View {
    @StateObject private var model = LaserDistanceModel()

    private let supportsLiDAR = ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)

    var body: some View {
        Group {
            if supportsLiDAR {
                measurementView
            } else {
                ContentUnavailableView(
                    "需要配备激光雷达的设备",
                    systemImage: "scope",
                    description: Text("可返回首页使用 AR 尺。")
                )
            }
        }
        .navigationTitle("激光测距")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var measurementView: some View {
        ZStack(alignment: .bottom) {
            GeometryReader { geometry in
                ZStack {
                    LaserCameraView(model: model)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)

                    Image(systemName: "scope")
                        .font(.system(size: 38, weight: .medium))
                        .foregroundStyle(model.distance == nil ? Color.white : Color.green)
                        .shadow(color: .black, radius: 3)
                        .position(
                            x: model.target.x * geometry.size.width,
                            y: model.target.y * geometry.size.height
                        )
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
                .onTapGesture { location in
                    model.aim(at: location, in: geometry.size)
                }
            }
            .ignoresSafeArea(edges: .bottom)

            VStack(spacing: 6) {
                Text("手机到准星所指表面")
                    .font(.subheadline)
                if let distance = model.distance {
                    Text("\(distance, format: .number.precision(.fractionLength(2))) 米")
                } else {
                    Text(model.status ?? "未测到距离，请靠近或换个角度")
                        .font(.subheadline)
                }
            }
            .font(.system(size: 34, weight: .semibold, design: .rounded).monospacedDigit())
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .foregroundStyle(.white)
            .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 16))
            .padding()
            .allowsHitTesting(false)
        }
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
    }
}

private final class LaserDistanceModel: ObservableObject {
    @Published private(set) var target = CGPoint(x: 0.5, y: 0.5)
    @Published private(set) var distance: Double?
    @Published private(set) var status: String?

    func aim(at point: CGPoint, in size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        target = CGPoint(x: point.x / size.width, y: point.y / size.height)
        update(distance: nil, status: status)
    }

    func update(distance meters: Float?, status: String? = nil) {
        let rounded = meters.map { (Double($0) * 100).rounded() / 100 }
        if distance != rounded { distance = rounded }
        if self.status != status { self.status = status }
    }
}

private struct LaserCameraView: UIViewRepresentable {
    let model: LaserDistanceModel

    func makeCoordinator() -> LaserCameraCoordinator {
        LaserCameraCoordinator(model: model)
    }

    func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero)
        view.automaticallyConfigureSession = false
        context.coordinator.view = view
        view.session.delegateQueue = .main
        view.session.delegate = context.coordinator
        let configuration = ARWorldTrackingConfiguration()
        configuration.frameSemantics.insert(.sceneDepth)
        view.session.run(configuration)
        return view
    }

    func updateUIView(_ uiView: ARView, context: Context) {}

    static func dismantleUIView(_ uiView: ARView, coordinator: LaserCameraCoordinator) {
        uiView.session.delegate = nil
        uiView.session.pause()
    }
}

private final class LaserCameraCoordinator: NSObject, ARSessionDelegate {
    weak var view: ARView?
    private let model: LaserDistanceModel
    private var lastSampleTime: TimeInterval = 0

    init(model: LaserDistanceModel) {
        self.model = model
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard let view, frame.timestamp - lastSampleTime >= 0.08 else { return }
        lastSampleTime = frame.timestamp
        let size = view.bounds.size
        let screenPoint = CGPoint(x: model.target.x * size.width, y: model.target.y * size.height)
        let orientation = view.window?.windowScene?.interfaceOrientation ?? .portrait
        model.update(distance: measure(frame, at: screenPoint, viewportSize: size, orientation: orientation))
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        model.update(distance: nil, status: "相机无法启动，请检查相机权限后重新打开")
    }

    func sessionWasInterrupted(_ session: ARSession) {
        model.update(distance: nil, status: "测距已暂停")
    }

    private func measure(
        _ frame: ARFrame,
        at screenPoint: CGPoint,
        viewportSize: CGSize,
        orientation: UIInterfaceOrientation
    ) -> Float? {
        guard viewportSize.width > 0, viewportSize.height > 0,
              let depthData = frame.sceneDepth else { return nil }

        let depthMap = depthData.depthMap
        let depthSize = CGSize(width: CVPixelBufferGetWidth(depthMap), height: CVPixelBufferGetHeight(depthMap))
        let transform = frame.displayTransform(for: orientation, viewportSize: viewportSize)
        guard let pixel = reticleDepthPixel(
            screenPoint: screenPoint, viewportSize: viewportSize, displayTransform: transform, depthSize: depthSize
        ), let depth = depthSample(x: Int(pixel.x.rounded()), y: Int(pixel.y.rounded()), depthData: depthData) else {
            return nil
        }

        let intrinsics = scaledDepthIntrinsics(
            cameraIntrinsics: frame.camera.intrinsics,
            imageSize: frame.camera.imageResolution,
            depthSize: depthSize
        )
        // 保留相机坐标系，取向量长度即可得到斜线距离。
        let point = unprojectDepthPoint(
            pixelX: Float(pixel.x), pixelY: Float(pixel.y), depth: depth,
            intrinsics: intrinsics, cameraTransform: matrix_identity_float4x4
        )
        let distance = simd_length(point)
        return distance.isFinite && distance > 0 ? distance : nil
    }
}
