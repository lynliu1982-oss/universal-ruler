import SwiftUI

/// AR 尺占位壳：AR 由另一位代理随后用 ARKit + RealityKit 原生重写本文件
/// 与 ARMeasureModel.swift；此处只留能编译的最小 stub，不写 AR 逻辑。
struct ARMeasureView: View {
    @StateObject private var model = ARMeasureModel()

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "view.in.ar")
                .font(.system(size: 64))
            Text("AR 尺即将上线")
                .font(.system(size: 20, weight: .bold))
            Text("正在用原生 ARKit 重做，敬请期待。")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
        }
        .navigationTitle("AR 尺")
        .navigationBarTitleDisplayMode(.inline)
    }
}
