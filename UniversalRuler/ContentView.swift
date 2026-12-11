import SwiftUI

struct ContentView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var columns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize {
            return [GridItem(.flexible())]
        }
        return Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 2)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(spacing: 14) {
                        Image("TapeMeasureLogo")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 52, height: 52)
                            .clipShape(RoundedRectangle(cornerRadius: 13))
                            .accessibilityHidden(true)

                        Text("万能尺")
                            .font(.largeTitle.bold())
                            .accessibilityAddTraits(.isHeader)
                    }

                    LazyVGrid(columns: columns, spacing: 12) {
                        tool("AR 尺", detail: "用相机量长度", icon: "view.in.ar", tint: .indigo) {
                            ARMeasureView(mode: .length)
                                .toolbar(.visible, for: .navigationBar)
                        }
                        tool("手机尺", detail: "贴着屏幕读刻度", icon: "ruler", tint: .orange) {
                            RulerView()
                        }
                        tool("量角器", detail: "测量两条边的夹角", icon: "angle", tint: .blue) {
                            ARMeasureView(mode: .angle)
                                .toolbar(.visible, for: .navigationBar)
                        }
                        tool("激光测距", detail: "量到准星所指物体的距离", icon: "scope", tint: .teal) {
                            ARMeasureView(mode: .laser)
                                .toolbar(.visible, for: .navigationBar)
                        }
                    }

                    tool("圆测量", detail: "测量直径、周长和面积", icon: "circle.dashed", tint: .purple) {
                        ARMeasureView(mode: .circle)
                            .toolbar(.visible, for: .navigationBar)
                    }
                }
                .frame(maxWidth: 560)
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity)
            }
            .background {
                LinearGradient(
                    colors: [.yellow.opacity(colorScheme == .dark ? 0.13 : 0.21),
                             Color(uiColor: .systemBackground)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .ignoresSafeArea()
            }
            .navigationTitle("万能尺")
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private func tool<Destination: View>(
        _ title: LocalizedStringKey,
        detail: LocalizedStringKey,
        icon: String,
        tint: Color,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink(destination: destination()) {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Image(systemName: icon)
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(tint)
                        .frame(width: 44, height: 44)
                        .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .accessibilityHidden(true)

                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)

                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 108, alignment: .topLeading)
            .padding(14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(tint.opacity(0.15), lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityHint(Text(detail))
    }
}
