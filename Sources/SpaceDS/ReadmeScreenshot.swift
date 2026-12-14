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
        panel.ignoresMouseEvents = true
        panel.setContentSize(NSSize(width: 584, height: 584))

        Task {
            do {
                let light = try await captureTheme(panel: panel, content: content, dark: false)
                let dark = try await captureTheme(panel: panel, content: content, dark: true)
                let bitmap = NSBitmapImageRep(cgImage: try splitPreview(light, dark))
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

    private static func captureTheme(panel: NSPanel, content: some View, dark: Bool) async throws -> CGImage {
        panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let colors = dark
            ? [Color(red: 0.13, green: 0.21, blue: 0.37), Color(red: 0.06, green: 0.08, blue: 0.16)]
            : [Color(red: 0.89, green: 0.94, blue: 0.99), Color(red: 0.78, green: 0.85, blue: 0.95)]
        panel.contentView = NSHostingView(rootView: content
            .padding(32)
            .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)))
        panel.center()
        panel.orderFrontRegardless()

        try await waitForTranscript(in: panel, dark: dark)
        let windows = try await SCShareableContent.currentProcess.windows
        guard let window = windows.first(where: { $0.windowID == CGWindowID(panel.windowNumber) }) else {
            throw AppError.message("SpaceDS preview window is unavailable for capture.")
        }
        let configuration = SCStreamConfiguration()
        configuration.width = Int(panel.frame.width * 2)
        configuration.height = Int(panel.frame.height * 2)
        configuration.ignoreShadowsSingleWindow = true
        return try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration
        )
    }

    private static func splitPreview(_ light: CGImage, _ dark: CGImage) throws -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: light.width, height: light.height,
                                     bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw AppError.message("Could not assemble the appearance preview.")
        }
        let bounds = CGRect(x: 0, y: 0, width: light.width, height: light.height)
        let halves = bounds.divided(atDistance: bounds.midX, from: .minXEdge)
        for (image, half) in [(light, halves.slice), (dark, halves.remainder)] {
            canvas.saveGState()
            canvas.clip(to: half)
            canvas.draw(image, in: bounds)
            canvas.restoreGState()
        }
        guard let image = canvas.makeImage() else {
            throw AppError.message("Could not assemble the appearance preview.")
        }
        return image
    }

    private static func waitForTranscript(in panel: NSPanel, dark: Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        let theme = dark ? "dark" : "light"
        while ContinuousClock.now < deadline {
            if let view = webView(in: panel.contentView),
               let ready = try? await view.evaluateJavaScript(
                   """
                   document.querySelector('.answer')?.textContent.includes('dispersion') &&
                   document.fonts.status === 'loaded' &&
                   matchMedia('(prefers-color-scheme: \(theme))').matches
                   """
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
