import SwiftUI

struct ContentView: View {
    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                NavigationLink {
                    ARMeasureView(mode: .length)
                } label: {
                    EntryCard(
                        systemImage: "view.in.ar",
                        title: "AR 尺",
                        subtitle: "打开摄像头，点一点量长度"
                    )
                }
                .buttonStyle(.plain)

                NavigationLink {
                    ARMeasureView(mode: .angle)
                } label: {
                    EntryCard(
                        systemImage: "angle",
                        title: "量角器",
                        subtitle: "量两面墙的夹角，自动出角度"
                    )
                }
                .buttonStyle(.plain)

                NavigationLink {
                    ARMeasureView(mode: .laser)
                } label: {
                    EntryCard(
                        systemImage: "scope",
                        title: "激光测距",
                        subtitle: "测量手机到准星所指物体的距离"
                    )
                }
                .buttonStyle(.plain)

                NavigationLink {
                    ARMeasureView(mode: .circle)
                } label: {
                    EntryCard(
                        systemImage: "circle",
                        title: "圆测量",
                        subtitle: "对准圆形物体，自动量直径和周长"
                    )
                }
                .buttonStyle(.plain)

                NavigationLink {
                    RulerView()
                } label: {
                    EntryCard(
                        systemImage: "ruler",
                        title: "手机尺",
                        subtitle: "把实物贴到屏幕上，对着刻度读数"
                    )
                }
                .buttonStyle(.plain)
            }
            .padding(16)
            .navigationTitle("万能尺")
        }
    }
}

private struct EntryCard: View {
    let systemImage: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 64))
            Text(title)
                .font(.system(size: 24, weight: .bold))
            Text(subtitle)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}
