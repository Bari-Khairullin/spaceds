import SwiftUI

struct PanelGlass: ViewModifier {
    let responding: Bool
    let freshOpening: TimeInterval?
    let presented: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.appearsActive) private var appearsActive

    private let shape = RoundedRectangle(cornerRadius: 28)

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    if reduceTransparency {
                        Color(nsColor: .windowBackgroundColor)
                    } else {
                        PanelBackdrop()
                        Color(nsColor: .windowBackgroundColor).opacity(colorScheme == .dark ? 0.54 : 0.46)
                        RadialGradient(colors: [.orange.opacity(0.15), .clear],
                                       center: .topTrailing, startRadius: 0, endRadius: 345)
                        RadialGradient(colors: [.accentColor.opacity(0.13), .clear],
                                       center: .bottomLeading, startRadius: 0, endRadius: 370)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .clipShape(shape)
            .overlay {
                ZStack {
                    if !reduceTransparency && contrast != .increased {
                        PanelRim(shape: shape, responding: responding, freshOpening: freshOpening, presented: presented)
                            .opacity(appearsActive ? 1 : 0.46)
                    }
                    shape.strokeBorder(
                        LinearGradient(colors: contrast == .increased ? [.primary.opacity(0.55)] :
                            [.white.opacity(colorScheme == .dark ? 0.26 : 0.85), .primary.opacity(0.12)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}

private struct PanelRim: View {
    let shape: RoundedRectangle
    let responding: Bool
    let freshOpening: TimeInterval?
    let presented: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var appearsActive
    @StateObject private var animation = AnimationState()

    private final class AnimationState: ObservableObject {
        @Published var coastUntil: TimeInterval = 0
        var motion = RimMotion(at: ProcessInfo.processInfo.systemUptime)
    }

    var body: some View {
        let idle = !responding && animation.coastUntil == 0
        TimelineView(.animation(minimumInterval: 1.0 / 30,
                                paused: idle || reduceMotion || !appearsActive || !presented)) { _ in
            let frame = animation.motion.sample(at: ProcessInfo.processInfo.systemUptime)
            rim(angle: .degrees(reduceMotion ? 0 : frame.angle), glow: reduceMotion ? 0 : frame.glow)
        }
        .onChange(of: responding && !reduceMotion, initial: true) { previous, active in
            let now = ProcessInfo.processInfo.systemUptime
            animation.motion.setResponding(active, at: now)
            if previous && !active && !reduceMotion {
                animation.coastUntil = now + RimMotion.coastDuration
            }
        }
        .onChange(of: freshOpening, initial: true) { _, time in
            let now = ProcessInfo.processInfo.systemUptime
            if let time, !reduceMotion, presented, now - time < RimMotion.welcomeDuration {
                animation.motion.welcome(at: now)
                animation.coastUntil = max(animation.coastUntil, now + RimMotion.welcomeDuration)
            }
        }
        .task(id: animation.coastUntil) {
            guard animation.coastUntil > 0 else { return }
            let remaining = animation.coastUntil - ProcessInfo.processInfo.systemUptime
            if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }
            if !Task.isCancelled { animation.coastUntil = 0 }
        }
    }

    private func rim(angle: Angle, glow: Double) -> some View {
        let gradient = AngularGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .accentColor.opacity(0.85), location: 0.14),
                .init(color: Color(red: 0.43, green: 0.79, blue: 1), location: 0.24),
                .init(color: .clear, location: 0.38),
                .init(color: .clear, location: 0.53),
                .init(color: Color(red: 0.97, green: 0.35, blue: 0.20), location: 0.65),
                .init(color: Color(red: 1, green: 0.62, blue: 0.26), location: 0.75),
                .init(color: Color(red: 1, green: 0.75, blue: 0.48), location: 0.86),
                .init(color: .clear, location: 1),
            ],
            center: .center, angle: angle
        )
        return ZStack {
            gradient.mask { shape.strokeBorder(lineWidth: 4) }
                .blur(radius: 3)
            gradient.mask { shape.inset(by: 1).strokeBorder(lineWidth: 1 + 0.5 * glow) }
        }
        .mask { shape.strokeBorder(lineWidth: 9) }
        .opacity(0.40 + 0.42 * glow)
    }
}

private struct PanelBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

struct FreshChatLight: View {
    let opening: TimeInterval?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let animate = !reduceMotion && !reduceTransparency && contrast != .increased
        RadialGradient(colors: [.white.opacity(0.30), Color.accentColor.opacity(0.11), .clear],
                       center: .center, startRadius: 4, endRadius: 175)
            .keyframeAnimator(initialValue: 0.0, trigger: animate ? opening : nil) { light, intensity in
                light.opacity(animate ? intensity : 0)
            } keyframes: { _ in
                CubicKeyframe(1, duration: 0.12, startVelocity: 0, endVelocity: 0)
                CubicKeyframe(0, duration: 0.42, startVelocity: 0, endVelocity: 0)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

enum ComposerGeometry {
    static let padding: CGFloat = 8
    static let outerRadius: CGFloat = 23
    static let trackRadius = outerRadius - padding
    static let controlRadius = trackRadius - 4
}

struct ComposerSurface: View {
    let focused: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ComposerGeometry.trackRadius)
        let highlight = contrast == .increased ? 0.88 : 0.38
        shape.fill(Color(nsColor: .textBackgroundColor).opacity(opaque ? 1 : scheme == .dark ? 0.58 : 0.78))
            .overlay {
                shape.strokeBorder(focused ? Color.accentColor.opacity(highlight) :
                    Color.primary.opacity(contrast == .increased ? 0.5 : 0.10), lineWidth: focused ? 1.5 : 1)
            }
    }
}

struct ModeSelectionGlass: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private let shape = RoundedRectangle(cornerRadius: ComposerGeometry.controlRadius)
    private var dark: Bool { colorScheme == .dark }

    var body: some View {
        Group {
            if reduceTransparency {
                shape.fill(Color(nsColor: .controlBackgroundColor))
            } else {
                Color.clear
                    .glassEffect(.regular.tint(Color.accentColor.opacity(dark ? 0.30 : 0.18)), in: shape)
                    .overlay {
                        shape.fill(LinearGradient(
                            colors: [.white.opacity(dark ? 0.15 : 0.28), .clear],
                            startPoint: .top, endPoint: .center
                        ))
                    }
            }
        }
        .overlay {
            shape.strokeBorder(LinearGradient(
                stops: [
                    .init(color: .white.opacity(dark ? 0.45 : 0.72), location: 0),
                    .init(color: .white.opacity(0.08), location: 0.55),
                    .init(color: .primary.opacity(contrast == .increased ? 0.58 : 0.18), location: 1),
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ), lineWidth: contrast == .increased ? 1 : 0.75)
        }
    }
}

struct PanelChipStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        Chip(label: configuration.label, selected: selected,
             pressed: configuration.isPressed)
    }

    private struct Chip: View {
        let label: ButtonStyleConfiguration.Label
        let selected: Bool
        let pressed: Bool

        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @StateObject private var hover = Hover()

        private final class Hover: ObservableObject {
            @Published var inside = false
        }

        var body: some View {
            label
                .foregroundStyle(selected ? Color.primary : Color.primary.opacity(0.77))
                .background(
                    Color.primary.opacity(pressed ? 0.09 : !selected && hover.inside ? 0.05 : 0),
                    in: .rect(cornerRadius: ComposerGeometry.controlRadius)
                )
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.17), value: pressed)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.20), value: selected)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hover.inside)
                .onHover { hover.inside = $0 }
                .contentShape(.rect(cornerRadius: ComposerGeometry.controlRadius))
        }
    }
}

struct PanelIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Icon(label: configuration.label, pressed: configuration.isPressed)
    }

    private final class Hover: ObservableObject {
        @Published var inside = false
    }

    private struct Icon: View {
        let label: ButtonStyleConfiguration.Label
        let pressed: Bool

        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @StateObject private var hover = Hover()

        var body: some View {
            label
                .font(.system(size: 14, weight: .medium))
                .frame(width: 32, height: 32)
                .foregroundStyle(Color.primary.opacity(enabled ? 0.88 : 0.32))
                .background {
                    if enabled && (pressed || hover.inside) {
                        Circle().fill(Color.primary.opacity(pressed ? 0.16 : 0.08))
                    }
                }
                .scaleEffect(pressed && !reduceMotion ? 0.94 : 1)
                .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.50),
                           value: pressed)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hover.inside)
                .contentShape(Circle())
                .onHover { hover.inside = $0 }
        }
    }
}

struct PanelSendStyle: ButtonStyle {
    let enabled: Bool
    let sentID: UUID?

    func makeBody(configuration: Configuration) -> some View {
        let animate = !reduceMotion
        let shape = Circle()
        configuration.label
            .foregroundStyle(enabled ? Color.white : Color(nsColor: .secondaryLabelColor))
            .frame(width: 30, height: 30)
            .background(enabled ? Color.accentColor : Color.primary.opacity(0.08), in: shape)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(animate ? .easeInOut(duration: 0.16) : nil, value: enabled)
            .contentShape(shape)
            .keyframeAnimator(initialValue: 1.0, trigger: animate ? sentID : nil) { key, scale in
                key.scaleEffect(animate ? scale : 1)
            } keyframes: { _ in
                CubicKeyframe(0.94, duration: 0.09, startVelocity: 0, endVelocity: 0)
                CubicKeyframe(1, duration: 0.21, startVelocity: 0, endVelocity: 0)
            }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
}
