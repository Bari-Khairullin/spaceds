import SwiftUI

struct SpaceDSEmblem: View {
    var width: CGFloat = 172

    private static let artwork: NSImage = {
        let url = Bundle.spaceDSResources.url(forResource: "Emblem", withExtension: "png")
        return url.flatMap(NSImage.init(contentsOf:)) ?? menuIcon
    }()

    var body: some View {
        Image(nsImage: Self.artwork)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(maxWidth: width, maxHeight: width * 2 / 3)
            .accessibilityHidden(true)
    }

    /// A template silhouette stays legible at menu-bar size on any wallpaper.
    static let menuIcon: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            let whale = NSBezierPath()
            whale.move(to: .init(x: 3.5, y: 7))
            whale.curve(to: .init(x: 0.3, y: 4.7), controlPoint1: .init(x: 3, y: 5.3), controlPoint2: .init(x: 1.8, y: 4.7))
            whale.curve(to: .init(x: 2.7, y: 9.2), controlPoint1: .init(x: 0, y: 7), controlPoint2: .init(x: 1, y: 8.6))
            whale.curve(to: .init(x: 17, y: 10), controlPoint1: .init(x: 3.1, y: 19.8), controlPoint2: .init(x: 17, y: 16.8))
            whale.curve(to: .init(x: 5.1, y: 10), controlPoint1: .init(x: 16.8, y: 2), controlPoint2: .init(x: 8.7, y: 12.5))
            whale.curve(to: .init(x: 6.9, y: 4.7), controlPoint1: .init(x: 3.2, y: 8.7), controlPoint2: .init(x: 7.3, y: 9.6))
            whale.curve(to: .init(x: 3.5, y: 7), controlPoint1: .init(x: 5.1, y: 4.7), controlPoint2: .init(x: 4, y: 5.4))
            whale.close()
            whale.appendOval(in: NSRect(x: 12.5, y: 8.6, width: 1.7, height: 1.7))
            whale.windingRule = .evenOdd
            NSColor.black.setFill()
            whale.fill()

            let star = NSBezierPath()
            star.move(to: .init(x: 10, y: 0.5))
            for point: NSPoint in [.init(x: 10.9, y: 2.6), .init(x: 13, y: 3.5), .init(x: 10.9, y: 4.4),
                                   .init(x: 10, y: 6.5), .init(x: 9.1, y: 4.4), .init(x: 7, y: 3.5),
                                   .init(x: 9.1, y: 2.6)] {
                star.line(to: point)
            }
            star.close()
            star.fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "SpaceDS"
        return image
    }()
}
