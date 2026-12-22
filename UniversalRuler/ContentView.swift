import SwiftUI
import AVKit
import StoreKit
import UIKit

struct ContentView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    @State private var showSubscriptions = false

    private var ink: Color { colorScheme == .dark ? Color(red: 0.88, green: 0.94, blue: 0.86) : Color(red: 0.08, green: 0.25, blue: 0.15) }
    private var columns: [GridItem] {
        dynamicTypeSize.isAccessibilitySize ? [GridItem(.flexible())] :
            Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 2)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment: .leading, spacing: 13) {
                        homeHeader
                            .padding(.horizontal, 8)
                            .padding(.bottom, 7)

                        NavigationLink {
                            ARMeasureView(mode: .length)
                                .toolbar(.visible, for: .navigationBar)
                        } label: {
                            ZStack(alignment: .topLeading) {
                                ARHomeAnimation()
                                    .aspectRatio(2, contentMode: .fill)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("AR Ruler").font(.title2.bold())
                                    Text("Measure with your camera")
                                        .font(.subheadline)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .foregroundStyle(Color(red: 0.10, green: 0.26, blue: 0.17))
                                .padding(17)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(height: max(185, min(geometry.size.width - 24, 560) * 0.53))
                            .clipShape(RoundedRectangle(cornerRadius: 22))
                            .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.78), lineWidth: 1) }
                            .contentShape(RoundedRectangle(cornerRadius: 22))
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text("AR Ruler"))
                        .accessibilityHint(Text("Measure with your camera"))

                        LazyVGrid(columns: columns, spacing: 11) {
                            tool("Screen Ruler", detail: "Read the on-screen scale", image: "PhoneRuler") {
                                RulerView()
                            }
                            tool("Protractor", detail: "Measure angles", image: "AngleTool") {
                                ARMeasureView(mode: .angle).toolbar(.visible, for: .navigationBar)
                            }
                            tool("Laser Distance", detail: "Measure distance to a target", image: "LaserTool") {
                                ARMeasureView(mode: .laser).toolbar(.visible, for: .navigationBar)
                            }
                            tool("Circle Measure", detail: "Diameter, circumference and area", image: "CircleTool") {
                                ARMeasureView(mode: .circle).toolbar(.visible, for: .navigationBar)
                            }
                        }
                    }
                    .frame(maxWidth: 560)
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
                    .padding(.bottom, 20)
                    .frame(maxWidth: .infinity)
                }
                .background {
                    LinearGradient(
                        colors: colorScheme == .dark ?
                        [Color(red: 0.16, green: 0.24, blue: 0.17), Color(red: 0.26, green: 0.24, blue: 0.18)] :
                        [Color(red: 0.82, green: 0.90, blue: 0.79), Color(red: 0.96, green: 0.96, blue: 0.89), Color(red: 1.0, green: 0.95, blue: 0.84)],
                        startPoint: .topLeading, endPoint: .bottomTrailing)
                        .ignoresSafeArea()
                }
            }
            .navigationTitle("Universal Ruler")
            .toolbar(.hidden, for: .navigationBar)
            .manageSubscriptionsSheet(isPresented: $showSubscriptions)
        }
    }

    @ViewBuilder
    private var homeHeader: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                headerActions.frame(maxWidth: .infinity, alignment: .trailing)
                brand
            }
        } else {
            HStack(spacing: 8) {
                brand
                Spacer(minLength: 0)
                headerActions
            }
        }
    }

    private var brand: some View {
        HStack(spacing: 8) {
            Image("TapeMeasureLogo")
                .resizable().scaledToFit()
                .frame(width: 58, height: 58)
                .accessibilityHidden(true)
            Text("Universal Ruler")
                .font(.largeTitle.bold())
                .foregroundStyle(ink)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .minimumScaleFactor(0.72)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var headerActions: some View {
        HStack(spacing: 8) {
            headerButton("crown.fill", label: "Subscriptions",
                         color: Color(red: 0.90, green: 0.61, blue: 0.05)) {
                showSubscriptions = true
            }
            headerButton("gearshape", label: "Settings", color: ink) {
                guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                openURL(url)
            }
        }
        .fixedSize()
    }

    private func headerButton(_ symbol: String, label: LocalizedStringKey, color: Color,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 44, height: 44)
                .modifier(HomeToolGlass(shape: Circle()))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }

    private func tool<Destination: View>(_ title: LocalizedStringKey, detail: LocalizedStringKey, image: String,
                                        @ViewBuilder destination: () -> Destination) -> some View {
        NavigationLink(destination: destination()) {
            VStack(spacing: 7) {
                Image(image).resizable().scaledToFit()
                    .frame(maxWidth: .infinity)
                    .frame(height: 114)
                    .padding(.horizontal, 8)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.title3.bold())
                    .foregroundStyle(ink)
                    .multilineTextAlignment(.center)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(ink.opacity(0.86))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 191)
            .modifier(HomeToolGlass(shape: RoundedRectangle(cornerRadius: 22, style: .continuous)))
            .contentShape(RoundedRectangle(cornerRadius: 22))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityHint(Text(detail))
    }
}

// Keep the four secondary tools on one neutral, softly lit glass surface.
private struct HomeToolGlass<S: InsettableShape>: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    let shape: S

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .glassEffect(
                    .regular.tint(Color(white: 0.72).opacity(colorScheme == .dark ? 0.18 : 0.24)).interactive(),
                    in: shape
                )
        } else {
            content
                .background {
                    shape.fill(.ultraThinMaterial)
                        .overlay {
                            shape.fill(
                                LinearGradient(
                                    colors: colorScheme == .dark
                                        ? [Color(white: 0.32).opacity(0.36), Color(white: 0.20).opacity(0.16)]
                                        : [Color(white: 0.90).opacity(0.27), Color(white: 0.75).opacity(0.20)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        }
                        .overlay {
                            shape.strokeBorder(
                                LinearGradient(
                                    colors: [.white.opacity(colorScheme == .dark ? 0.25 : 0.88),
                                             .gray.opacity(0.34),
                                             .white.opacity(colorScheme == .dark ? 0.14 : 0.64)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.75
                            )
                        }
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.14 : 0.07), radius: 7, x: 0, y: 3)
                }
        }
    }
}

private struct ARHomeAnimation: UIViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    final class PlayerSurface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        var looper: AVPlayerLooper?
        let queue = AVQueuePlayer()
    }

    func makeUIView(context: Context) -> PlayerSurface {
        let view = PlayerSurface()
        view.isUserInteractionEnabled = false
        view.backgroundColor = UIColor(red: 0.94, green: 0.95, blue: 0.9, alpha: 1)
        view.playerLayer.player = view.queue
        view.playerLayer.videoGravity = .resizeAspectFill
        if let url = Bundle.main.url(forResource: "ARPreview", withExtension: "mp4") {
            view.queue.isMuted = true
            view.looper = AVPlayerLooper(player: view.queue, templateItem: AVPlayerItem(url: url))
        }
        return view
    }

    func updateUIView(_ view: PlayerSurface, context: Context) {
        if scenePhase == .active && !reduceMotion { view.queue.play() }
        else { view.queue.pause() }
    }

    static func dismantleUIView(_ view: PlayerSurface, coordinator: ()) {
        view.queue.pause()
        view.looper?.disableLooping()
        view.queue.removeAllItems()
    }
}
