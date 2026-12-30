import XCTest
import UIKit
@testable import SenLearn

final class ThumbnailLoaderTests: XCTestCase {
    @MainActor
    func testThumbnailDownsamplesWithoutChangingOriginalAndClearsCache() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 2000, height: 1500), format: format).image { context in
            UIColor.green.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2000, height: 1500))
        }
        let data = try XCTUnwrap(image.jpegData(compressionQuality: 0.9))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url)
        let loader = ThumbnailLoader()
        let first = try await loader.load(url: url, maximumPixel: 320)
        let thumb = try XCTUnwrap(first)
        XCTAssertEqual(thumb.image.width, 320)
        XCTAssertEqual(thumb.image.height, 240)
        let larger = try await loader.load(url: url, maximumPixel: 9000)
        XCTAssertEqual(larger?.image.width, 640)
        XCTAssertEqual(try Data(contentsOf: url), data)
        await loader.clear()
        try FileManager.default.removeItem(at: url)
        let missing = try await loader.load(url: url)
        XCTAssertNil(missing)
    }
}
