import AppKit
import ScreenCaptureKit
import SwiftUI
import WebKit

@MainActor
enum ReadmeScreenshot {
    static var chat: Chat {
        Chat(turns: [Turn(
            question: "Why does a prism split white light into colors?",
            answer: """
            A prism separates white light because glass bends each wavelength by a different amount. This is called **dispersion**.

            - **Red** light bends the least.
            - **Violet** light bends the most.

            The prism’s angled faces spread those wavelengths apart, so you see a spectrum instead of a single white beam.
            """
        )])
    }

    static func capture(panel: NSPanel, content: some View, to output: URL) {
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.ignoresMouseEvents = true
        panel.setContentSize(NSSize(width: 584, height: 584))
        panel.contentView = NSHostingView(rootView: content
            .padding(32)
            .background(LinearGradient(
                colors: [Color(red: 0.13, green: 0.21, blue: 0.37), Color(red: 0.06, green: 0.08, blue: 0.16)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )))
        panel.center()
        panel.orderFrontRegardless()

        Task {
            do {
                try await waitForTranscript(in: panel)
                let windows = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true).windows
                guard let window = windows.first(where: { $0.windowID == CGWindowID(panel.windowNumber) }) else {
                    throw AppError.message("SpaceDS preview window is unavailable for capture.")
                }
                let configuration = SCStreamConfiguration()
                configuration.width = Int(panel.frame.width * 2)
                configuration.height = Int(panel.frame.height * 2)
                configuration.ignoreShadowsSingleWindow = true
                let image = try await SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration
                )
                let bitmap = NSBitmapImageRep(cgImage: image)
                guard let png = bitmap.representation(using: .png, properties: [:]) else {
                    throw AppError.message("Could not encode the SpaceDS preview as PNG.")
                }
                try png.write(to: output, options: .atomic)
                exit(EXIT_SUCCESS)
            } catch {
                fputs("README screenshot: \(error.localizedDescription)\n", stderr)
                exit(EXIT_FAILURE)
            }
        }
    }

    private static func waitForTranscript(in panel: NSPanel) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if let view = webView(in: panel.contentView),
               let ready = try? await view.evaluateJavaScript(
                   "document.querySelector('.answer')?.textContent.includes('dispersion') && document.fonts.status === 'loaded'"
               ) as? Bool, ready {
                try await Task.sleep(for: .milliseconds(150))
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw AppError.message("The demo transcript did not finish rendering.")
    }

    private static func webView(in view: NSView?) -> WKWebView? {
        if let webView = view as? WKWebView { return webView }
        return view?.subviews.lazy.compactMap { webView(in: $0) }.first
    }
}
