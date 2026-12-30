import CoreGraphics
import CoreText
import PDFKit
import UIKit
import XCTest
@testable import SenLearn

final class PDFTextLayerTests: XCTestCase {
    private func fixture() throws -> Data {
        let data = NSMutableData()
        var media = CGRect(x: 0, y: 0, width:400,height:300)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &media, nil))
        var crop = CGRect(x:40,y:30,width:320,height:240)
        let cropData = withUnsafeBytes(of: &crop) { Data($0) }
        let font = CTFontCreateWithName("Helvetica" as CFString,20,nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray:0,alpha:1)
        ]
        for i in 0..<7 {
            context.beginPDFPage([kCGPDFContextCropBox as String:cropData] as CFDictionary)
            context.textMatrix = .identity
            if i < 5 || i == 6 {
                if i == 4 { context.setTextDrawingMode(.invisible) }
                for (text,x,y) in [("Forest rabbit",70,210),("quiet garden",80,150)] {
                    context.textPosition = CGPoint(x:x,y:y)
                    CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string:text,attributes:attributes)),context)
                }
                context.setTextDrawingMode(.fill)
                if i == 6 {
                    let raster=UIGraphicsImageRenderer(size:CGSize(width:200,height:55)).image { image in
                        UIColor.white.setFill();image.fill(CGRect(x:0,y:0,width:200,height:55))
                        ("Raster words" as NSString).draw(at:CGPoint(x:8,y:5),
                            withAttributes:[.font:UIFont.systemFont(ofSize:24),.foregroundColor:UIColor.black])
                    }
                    context.draw(try XCTUnwrap(raster.cgImage),in:CGRect(x:80,y:60,width:180,height:50))
                }
            } else {
                context.setFillColor(CGColor(gray:0.25,alpha:1))
                context.fill(CGRect(x:90,y:80,width:140,height:100))
            }
            context.endPDFPage()
        }
        context.closePDF()
        let pdf = try XCTUnwrap(PDFDocument(data: data as Data))
        for i in 0..<4 { pdf.page(at:i)?.rotation = i*90 }
        return try XCTUnwrap(pdf.dataRepresentation())
    }
    func testActualImportedPDFUsesVisibleTextWithRotationsAndFallsBackForInvisibleOrScannedPages() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:root) }
        let file = root.appendingPathComponent("synthetic.pdf")
        try fixture().write(to:file)
        let staged = try await MaterialImporter().stageFile(at:file,in:root)
        defer { staged.discard() }
        XCTAssertEqual(staged.manifest.pages.count,7)
        let source = try XCTUnwrap(staged.manifest.source)
        for index in 0..<7 {
            let page = staged.manifest.pages[index]
            XCTAssertEqual(page.pdfSource,PDFPageSource(filename:source,index:index))
            if index < 4 {
                XCTAssertEqual(page.recognitionSource,.pdfText)
                XCTAssertEqual(page.recognitionState,.ready)
                XCTAssertEqual(page.lines.flatMap(\.words).map(\.text),["Forest","rabbit","quiet","garden"])
                XCTAssertTrue(page.lines.flatMap(\.words).allSatisfy { CGRect(x:0,y:0,width:1,height:1).contains($0.bounds.cgRect) })
            } else {
                XCTAssertEqual(page.recognitionState,.pending)
                XCTAssertNil(page.recognitionSource)
                XCTAssertTrue(page.lines.isEmpty)
            }
        }
        // Actual mixed-page OCR must recover text from the raster content too,
        // instead of displaying only the incomplete selectable text layer.
        let mixed=staged.manifest.pages[6]
        let mixedLines=try await TextRecognizer().recognize(imageURL:staged.directory.appendingPathComponent(mixed.imageFilename))
        let mixedText=mixedLines.map(\.text).joined(separator:" ").lowercased()
        XCTAssertTrue(mixedText.contains("rabbit"),mixedText)
        XCTAssertTrue(mixedText.contains("raster"),mixedText)
        XCTAssertTrue(mixedLines.flatMap(\.words).allSatisfy{$0.bounds.isUsable})
        let journal = try JSONDecoder().decode(StagedMaterial.Manifest.self,from:Data(contentsOf:staged.directory.appendingPathComponent("manifest.json")))
        XCTAssertEqual(journal.pages.map(\.imageFilename),staged.manifest.pages.map(\.imageFilename))
        XCTAssertTrue(journal.pages.allSatisfy { $0.lines.isEmpty })
    }
}
