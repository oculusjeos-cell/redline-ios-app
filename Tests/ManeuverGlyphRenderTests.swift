import SwiftUI
import XCTest
@testable import Redline

/// Renders every drawn turn arrow at the sizes the app uses (14 compact island, 23 banner, 26 expanded island),
/// semibold and bold, next to the system symbol it replaces, and attaches the sheet as capture 40 for review.
final class ManeuverGlyphRenderTests: XCTestCase {
    @MainActor
    func testEveryManeuverRendersAtEveryUsedSize() throws {
        let renderer = ImageRenderer(content: GlyphSheet())
        renderer.scale = 3
        let image = try XCTUnwrap(renderer.uiImage, "The glyph sheet did not render")
        XCTAssertGreaterThan(image.size.width, 100)
        XCTAssertGreaterThan(image.size.height, 100)
        let png = try XCTUnwrap(image.pngData())
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = "40-Maneuver glyphs"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

private struct GlyphSheet: View {
    private let sizes: [CGFloat] = [14, 23, 26]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(ManeuverArt.allCases, id: \.self) { art in
                HStack(spacing: 14) {
                    Text(art.spoken).font(.system(size: 12, weight: .medium)).frame(width: 96, alignment: .leading)
                    ForEach(sizes, id: \.self) { size in
                        ManeuverGlyph(symbol: art.symbol, size: size).frame(width: 34, height: 34)
                    }
                    ManeuverGlyph(symbol: art.symbol, size: 23, weight: .bold).frame(width: 34, height: 34)
                    // The system symbol of the same name, where one exists, for weight and size comparison.
                    Group {
                        if UIImage(systemName: art.symbol) != nil {
                            Image(systemName: art.symbol).font(.system(size: 23, weight: .semibold))
                        } else {
                            Text("none").font(.system(size: 10)).foregroundStyle(.white.opacity(0.4))
                        }
                    }
                    .frame(width: 34, height: 34)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(16)
        .background(Color(red: 0.1, green: 0.1, blue: 0.12))
    }
}
