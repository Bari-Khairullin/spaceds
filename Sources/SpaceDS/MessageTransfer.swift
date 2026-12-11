import SwiftUI

@MainActor
final class MessageTransfer: ObservableObject {
    struct Draft {
        let id: UUID
        let text: String
        let origin: CGRect
    }

    @Published private(set) var draft: Draft?
    @Published private(set) var destination: CGRect?
    @Published private(set) var opacity = 1.0
    var fieldFrame = CGRect.zero
    var transcriptFrame = CGRect.zero

    private var destinationTimeout: Task<Void, Never>?
    private var finish: (() -> Void)?

    func begin(id: UUID, text: String, from origin: CGRect) {
        cancel()
        guard !text.isEmpty, !origin.isEmpty else { return }
        opacity = 1
        draft = Draft(id: id, text: text, origin: origin)
        destinationTimeout = Task {
            try? await Task.sleep(for: .milliseconds(850))
            if !Task.isCancelled { cancel() }
        }
    }

    func move(id: UUID, to rect: CGRect, reveal: @escaping () -> Void, finish: @escaping () -> Void) {
        guard draft?.id == id, destination == nil, !transcriptFrame.isEmpty else {
            finish()
            return
        }
        destinationTimeout?.cancel()
        destinationTimeout = nil
        self.finish = finish
        withAnimation(.timingCurve(0.30, 0.72, 0.24, 1, duration: 0.36), completionCriteria: .removed) {
            destination = rect.offsetBy(dx: transcriptFrame.minX, dy: transcriptFrame.minY)
        } completion: { [weak self] in
            guard let self, self.draft?.id == id else { return }
            reveal()
            withAnimation(.easeOut(duration: 0.08), completionCriteria: .removed) {
                self.opacity = 0
            } completion: { [weak self] in
                if self?.draft?.id == id { self?.cancel() }
            }
        }
    }

    func cancel() {
        destinationTimeout?.cancel()
        destinationTimeout = nil
        let finish = self.finish
        draft = nil
        self.finish = nil
        destination = nil
        finish?()
    }
}

struct MessageTransferView: View {
    let draft: MessageTransfer.Draft
    let destination: CGRect?
    let opacity: Double

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let frame = destination ?? draft.origin
        let arrived = destination != nil
        let inset = arrived ? 14.0 : 0
        let dark = colorScheme == .dark
        Text(draft.text)
            .font(.system(size: arrived ? 14 : 15))
            .lineLimit(5)
            .frame(width: max(1, frame.width - 2 * inset), alignment: .leading)
            .padding(.horizontal, inset)
            .padding(.top, arrived ? 10 : 0)
            .frame(height: frame.height, alignment: .topLeading)
            .clipped()
            .background {
                UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 18,
                                       bottomTrailingRadius: 7, topTrailingRadius: 18)
                    .fill(LinearGradient(colors: [.accentColor.opacity(dark ? 0.30 : 0.23),
                                                  .accentColor.opacity(dark ? 0.19 : 0.14)],
                                         startPoint: .top, endPoint: .bottom))
                    .opacity(arrived ? 1 : 0)
            }
            .position(x: frame.midX, y: frame.midY)
            .opacity(opacity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
