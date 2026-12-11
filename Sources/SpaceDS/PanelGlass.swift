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
                        Color(nsColor: .windowBackgroundColor).opacity(colorScheme == .dark ? 0.48 : 0.42)
                        RadialGradient(colors: [.accentColor.opacity(0.07), .clear],
                                       center: .top, startRadius: 0, endRadius: 240)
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
        var motion = RimMotion(at: ProcessInfo.processInfo.systemUptime)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60,
                                paused: reduceMotion || !appearsActive || !presented)) { _ in
            let frame = animation.motion.sample(at: ProcessInfo.processInfo.systemUptime)
            rim(angle: .degrees(reduceMotion ? 0 : frame.angle), glow: reduceMotion ? 0 : frame.glow)
        }
        .onChange(of: responding, initial: true) { _, active in
            animation.motion.setResponding(active && !reduceMotion, at: ProcessInfo.processInfo.systemUptime)
        }
        .onChange(of: reduceMotion) { _, reduced in
            animation.motion.setResponding(responding && !reduced, at: ProcessInfo.processInfo.systemUptime)
        }
        .onChange(of: freshOpening, initial: true) { _, time in
            let now = ProcessInfo.processInfo.systemUptime
            if let time, !reduceMotion, presented, now - time < RimMotion.welcomeDuration {
                animation.motion.welcome(at: now)
            }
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
                .init(color: Color(red: 0.59, green: 0.43, blue: 1), location: 0.65),
                .init(color: Color(red: 1, green: 0.50, blue: 0.69), location: 0.75),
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
        .opacity(0.44 + 0.38 * glow)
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

struct SpaceDSEmblem: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let showsHighlights = !reduceTransparency && contrast != .increased
        Image(systemName: "sparkle")
            .font(.system(size: 30, weight: .medium))
            .foregroundStyle(
                LinearGradient(colors: [Color.primary.opacity(0.92), Color.accentColor],
                               startPoint: .top, endPoint: .bottom)
            )
            .frame(width: 72, height: 72)
            .glassEffect(.regular.tint(Color.accentColor.opacity(0.14)), in: .circle)
            .overlay {
                Circle().strokeBorder(
                    LinearGradient(colors: [.white.opacity(colorScheme == .dark ? 0.30 : 0.80),
                                            Color.primary.opacity(0.10)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
            }
            .shadow(color: Color.accentColor.opacity(showsHighlights ? 0.16 : 0), radius: 20, y: 6)
            .accessibilityHidden(true)
    }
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

/// Fill and top sheen shared by the panel's small controls. Light and shadow
/// separate them from the glass; nothing is outlined.
struct ControlSurface<S: InsettableShape>: View {
    var shape: S
    /// 0 draws a quiet surface, 1 a fully accent-tinted one.
    var tint: Double
    var pressed = false
    var hovered = false
    var accent: Color

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var dark: Bool { colorScheme == .dark }
    private var pressLift: Double { pressed ? (dark ? 0.06 : 0.045) : 0 }
    private var hoverLift: Double { hovered ? (dark ? 0.025 : 0.02) : 0 }
    private var contrastLift: Double { contrast == .increased ? 0.09 : 0 }

    private var top: Color {
        if tint > 0 { return accent.opacity((dark ? 0.30 : 0.18) + pressLift + contrastLift) }
        return .primary.opacity((dark ? 0.10 : 0.06) + hoverLift + pressLift + contrastLift)
    }

    private var bottom: Color {
        if tint > 0 { return accent.opacity((dark ? 0.15 : 0.09) + pressLift * 0.6 + contrastLift) }
        return .primary.opacity((dark ? 0.05 : 0.03) + hoverLift * 0.6 + pressLift * 0.6 + contrastLift)
    }

    private var sheen: Double {
        dark ? (tint > 0 ? 0.13 : 0.07) : (tint > 0 ? 0.55 : 0.34)
    }

    var body: some View {
        shape
            .fill(LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom))
            .overlay {
                shape.fill(LinearGradient(stops: [
                    .init(color: .white.opacity(sheen), location: 0),
                    .init(color: .clear, location: 0.55),
                    .init(color: .clear, location: 1),
                ], startPoint: .top, endPoint: .bottom))
            }
    }
}

enum ComposerGeometry {
    static let padding: CGFloat = 8
    static let outerRadius: CGFloat = 23
    static let trackRadius = outerRadius - padding
    static let controlRadius = trackRadius - 4
}

/// Neutral inset shared by both rows of the composer.
struct PanelInsetSurface<S: InsettableShape>: View {
    var shape: S

    @Environment(\.colorScheme) private var colorScheme

    private var dark: Bool { colorScheme == .dark }

    var body: some View {
        ZStack {
            shape.fill(Color.primary.opacity(dark ? 0.12 : 0.07))
            shape.fill(LinearGradient(
                colors: [.white.opacity(dark ? 0.04 : 0.12), .clear],
                startPoint: .top, endPoint: .bottom
            ))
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
                .foregroundStyle(selected ? Color.primary : Color.secondary)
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
                .frame(width: 35, height: 35)
                .foregroundStyle(Color.primary.opacity(enabled ? 0.88 : 0.32))
                .background {
                    if enabled && (pressed || hover.inside) {
                        Circle().fill(Color.primary.opacity(pressed ? 0.16 : 0.08))
                    }
                }
                .scaleEffect(pressed ? 0.90 : 1)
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
        let shape = RoundedRectangle(cornerRadius: ComposerGeometry.controlRadius)
        configuration.label
            .foregroundStyle(Color.primary)
            .opacity(enabled ? 0.91 : 0.32)
            .animation(animate ? .easeInOut(duration: 0.28) : nil, value: enabled)
            .frame(width: 34, height: 34)
            .glassEffect(.regular.interactive(), in: shape)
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
