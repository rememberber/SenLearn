import UIKit
import XCTest
@testable import SenLearn

final class PageRotatorTests: XCTestCase {
    func testKnownRotationRunsActualVisionAndMapsWordsBackToStoredPixels() async throws {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1000, height: 600),format:format).image { context in
            UIColor.white.setFill(); context.fill(CGRect(x:0,y:0,width:1000,height:600))
            let style: [NSAttributedString.Key:Any] = [.font:UIFont.systemFont(ofSize:64),.foregroundColor:UIColor.black]
            ("Quiet rabbit" as NSString).draw(at:CGPoint(x:80,y:110),withAttributes:style)
            ("Forest squirrel" as NSString).draw(at:CGPoint(x:80,y:300),withAttributes:style)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let originalURL=root.appendingPathComponent("original.png")
        try XCTUnwrap(image.pngData()).write(to:originalURL)
        let recognizer=TextRecognizer()
        let original=try await recognizer.recognize(imageURL:originalURL)
        let source=BookPage(imageFilename:"original.png",pixelWidth:1000,pixelHeight:600,lines:original,recognitionState:.ready,recognitionSource:.vision)
        let reference=try XCTUnwrap(original.flatMap(\.words).first { $0.text.lowercased()=="rabbit" })
        for turns in [1,3] {
            let rotated=try await PageRotator().rotate(imageURL:originalURL,quarterTurns:turns)
            let orientation=try XCTUnwrap(source.recognitionRotation(after:rotated.rotationQuarterTurns))
            let url=root.appendingPathComponent("rotation-\(turns).png");try rotated.imageData.write(to:url)
            let actual=try await recognizer.recognize(imageURL:url,rotation:orientation)
            let rabbit=try XCTUnwrap(actual.flatMap(\.words).first { $0.text.lowercased()=="rabbit" })
            XCTAssertTrue(actual.contains { $0.text.lowercased().contains("squirrel") })
            let expected=orientation.mapToStoredPage(reference.bounds)
            XCTAssertTrue(rabbit.bounds.isUsable)
            XCTAssertLessThan(abs(rabbit.bounds.x-expected.x),0.06)
            XCTAssertLessThan(abs(rabbit.bounds.y-expected.y),0.06)
            XCTAssertLessThan(abs(rabbit.bounds.width-expected.width),0.06)
            XCTAssertLessThan(abs(rabbit.bounds.height-expected.height),0.06)
            XCTAssertEqual(orientation.adding(4-turns),.upright)
        }
        var unknown=source;unknown.lines=[];unknown.recognitionState = .pending
        XCTAssertNil(unknown.recognitionRotation(after:1))
    }

    func testClockwiseAndCounterclockwiseRotationPreservePixelsAndDimensions() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 120), format: format).image { context in
            UIColor.blue.setFill(); context.fill(CGRect(x: 0, y: 0, width: 80, height: 120))
            UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 40, height: 60))
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        try XCTUnwrap(image.pngData()).write(to: url)
        let originalBytes = try Data(contentsOf: url)
        for turns in [1, -1, 2] {
            let result = try await PageRotator().rotate(imageURL: url, quarterTurns: turns)
            XCTAssertEqual(result.pixelWidth, turns == 2 ? 80 : 120)
            XCTAssertEqual(result.pixelHeight, turns == 2 ? 120 : 80)
            // Sample the red quadrant after rotation to catch mirrors and wrong rotation direction.
            let cgImage = try XCTUnwrap(UIImage(data: result.imageData)?.cgImage)
            let x = turns == -1 ? 20 : result.pixelWidth - 20
            let y = turns == 1 ? 20 : result.pixelHeight - 20
            var pixel = [UInt8](repeating: 0, count: 4)
            let context = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8,
                                                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let crop = try XCTUnwrap(cgImage.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
            context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            XCTAssertGreaterThan(pixel[0], 240)
            XCTAssertLessThan(pixel[2], 15)
        }
        XCTAssertEqual(try Data(contentsOf: url), originalBytes, "Rotation must not mutate the input file.")
    }
}
