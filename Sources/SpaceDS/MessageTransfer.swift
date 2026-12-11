import SwiftUI

@MainActor
final class MessageTransfer: ObservableObject {
    nonisolated static let duration = 0.36
    nonisolated static let easing = "cubic-bezier(0.30, 0.72, 0.24, 1)"
    nonisolated static let fadeStart = 0.88
    nonisolated static let fadeEnd = 0.98

    struct Draft {
        let id: UUID
        let text: String
        let origin: CGRect
    }

    @Published private(set) var draft: Draft?
    @Published private(set) var destination: CGPoint?
    @Published private(set) var progress = 0.0
    var fieldFrame = CGRect.zero
    var transcriptFrame = CGRect.zero

    private var timeout: Task<Void, Never>?
    private var cancelLanding: (() -> Void)?

    func begin(id: UUID, text: String, from origin: CGRect) {
        cancel()
        guard !text.isEmpty, !origin.isEmpty else { return }
        progress = 0
        draft = Draft(id: id, text: text, origin: origin)
        renewTimeout()
    }

    func move(id: UUID, to point: CGPoint, cancelLanding: @escaping () -> Void) -> CGPoint? {
        guard let draft, draft.id == id, destination == nil, !transcriptFrame.isEmpty else { return nil }
        self.cancelLanding = cancelLanding
        renewTimeout()
        destination = CGPoint(x: transcriptFrame.minX + point.x, y: transcriptFrame.minY + point.y)
        withAnimation(.timingCurve(0.30, 0.72, 0.24, 1, duration: Self.duration)) {
            progress = 1
        }
        return CGPoint(x: draft.origin.minX - transcriptFrame.minX, y: draft.origin.minY - transcriptFrame.minY)
    }

    func landed(id: UUID) {
        guard draft?.id == id else { return }
        cancelLanding = nil
        cancel()
    }

    private func renewTimeout() {
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(850))
            if !Task.isCancelled { self?.cancel() }
        }
    }

    func cancel() {
        timeout?.cancel()
        timeout = nil
        let cancelLanding = self.cancelLanding
        self.cancelLanding = nil
        draft = nil
        destination = nil
        cancelLanding?()
    }
}

struct MessageTransferView: View, Animatable {
    let draft: MessageTransfer.Draft
    let destination: CGPoint?
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let origin = draft.origin
        let target = destination ?? origin.origin
        let x = origin.minX + (target.x - origin.minX) * progress
        let y = origin.minY + (target.y - origin.minY) * progress
        // The transcript takes over before the last frames, using its own text and glass.
        let fade = min(1, max(0, (progress - MessageTransfer.fadeStart)
            / (MessageTransfer.fadeEnd - MessageTransfer.fadeStart)))
        Text(draft.text)
            .font(.system(size: 15))
            .lineLimit(5)
            .frame(width: origin.width, height: origin.height, alignment: .topLeading)
            .clipped()
            .scaleEffect(1 - progress / 15, anchor: .topLeading)
            .position(x: x + origin.width / 2, y: y + origin.height / 2)
            .opacity(1 - fade)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
