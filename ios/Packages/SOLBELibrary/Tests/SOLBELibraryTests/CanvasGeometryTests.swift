#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import XCTest
@testable import SOLBELibrary

final class CanvasGeometryTests: XCTestCase {
    private let view = CGSize(width: 1000, height: 600)
    private let image = CGSize(width: 6000, height: 4000)

    func testFitsInsideTheView() {
        let fitted = CanvasGeometry.fittedSize(image: image, in: view)
        XCTAssertEqual(fitted.width, 900, accuracy: 1e-9)
        XCTAssertEqual(fitted.height, 600, accuracy: 1e-9)
    }

    func testActualSizeShowsOneImagePixelPerScreenPixel() {
        XCTAssertEqual(CanvasGeometry.actualSizeZoom(image: image, in: view, displayScale: 2), 3000.0 / 900, accuracy: 1e-9)
    }

    func testDegenerateSizesDoNotDivideByZero() {
        XCTAssertEqual(CanvasGeometry.fittedSize(image: .zero, in: view), .zero)
        XCTAssertEqual(CanvasGeometry.actualSizeZoom(image: .zero, in: view, displayScale: 2), 1)
        XCTAssertNil(CanvasGeometry.normalizedPoint(at: .zero, image: .zero, in: view, zoom: 1, offset: .zero))
    }

    func testZoomKeepsThePointUnderThePointer() throws {
        let anchor = CGPoint(x: 600, y: 350)
        let before = try XCTUnwrap(CanvasGeometry.normalizedPoint(at: anchor, image: image, in: view, zoom: 2, offset: .zero))
        let offset = CanvasGeometry.offset(zoomingFrom: 2, to: 4, anchor: anchor, offset: .zero, image: image, in: view)
        let after = try XCTUnwrap(CanvasGeometry.normalizedPoint(at: anchor, image: image, in: view, zoom: 4, offset: offset))
        XCTAssertEqual(before.x, after.x, accuracy: 1e-9)
        XCTAssertEqual(before.y, after.y, accuracy: 1e-9)
    }

    func testPanStopsAtThePhotoEdge() {
        let far = CGSize(width: 9999, height: -9999)
        let clamped = CanvasGeometry.clampedOffset(far, image: image, in: view, zoom: 2)
        XCTAssertEqual(clamped.width, 400, accuracy: 1e-9)
        XCTAssertEqual(clamped.height, -300, accuracy: 1e-9)
        XCTAssertEqual(CanvasGeometry.clampedOffset(far, image: image, in: view, zoom: 1), .zero)
    }

    func testPointRoundTrip() throws {
        let offset = CGSize(width: 40, height: -25)
        let uv = CGPoint(x: 0.3, y: 0.7)
        let point = CanvasGeometry.viewPoint(for: uv, image: image, in: view, zoom: 3, offset: offset)
        let back = try XCTUnwrap(CanvasGeometry.normalizedPoint(at: point, image: image, in: view, zoom: 3, offset: offset))
        XCTAssertEqual(back.x, uv.x, accuracy: 1e-9)
        XCTAssertEqual(back.y, uv.y, accuracy: 1e-9)
        XCTAssertNil(CanvasGeometry.normalizedPoint(at: .zero, image: image, in: view, zoom: 1, offset: .zero),
                     "the empty margin is not part of the photo")
    }
}
