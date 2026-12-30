import XCTest
import UIKit
import ImageIO
import UniformTypeIdentifiers
@testable import SenLearn

final class TextRecognizerTests: XCTestCase {
    @MainActor
    func testPageAccessibilityRetiresOldImageTargetsBeforePublishingNewGeometry() throws {
        let canvas=PageScrollView()
        canvas.frame=CGRect(x:0,y:0,width:600,height:450)
        let firstImage=UIGraphicsImageRenderer(size:CGSize(width:1200,height:960)).image {_ in }
        let secondImage=UIGraphicsImageRenderer(size:CGSize(width:960,height:1200)).image {_ in }
        let old=RecognizedWord(text:"squirrel",bounds:NormalizedRect(x:0.1,y:0.2,width:0.2,height:0.04))
        let new=RecognizedWord(text:"squirrel",bounds:NormalizedRect(x:0.1,y:0.2,width:0.04,height:0.2))
        var selections:[UUID]=[]
        canvas.surface.onCandidates={selections.append(contentsOf:$0.map(\.id))}
        canvas.surface.geometryPending(resetIdentity:true)
        canvas.surface.image=firstImage;canvas.surface.words=[old];canvas.pageSize=firstImage.size
        canvas.needsFit=true;canvas.layoutSubviews()
        let first=try XCTUnwrap(canvas.surface.accessibilityElements?.first as? WordAccessibilityElement)
        XCTAssertTrue(first.accessibilityActivate())
        XCTAssertEqual(selections,[old.id])
        canvas.surface.geometryPending(resetIdentity:true)
        canvas.surface.image=secondImage;canvas.surface.words=[new];canvas.pageSize=secondImage.size
        canvas.needsFit=true
        canvas.surface.refreshAccessibility()
        XCTAssertTrue(canvas.surface.accessibilityElements?.isEmpty ?? true)
        XCTAssertFalse(first.accessibilityActivate(),"Old image targets cannot activate mid-layout.")
        canvas.layoutSubviews()
        let second=try XCTUnwrap(canvas.surface.accessibilityElements?.first as? WordAccessibilityElement)
        XCTAssertFalse(first === second)
        XCTAssertFalse(first.accessibilityActivate(),"Retained old accessibility object cannot select a replaced word.")
        XCTAssertEqual(second.accessibilityFrameInContainerSpace,canvas.surface.wordRect(new))
        XCTAssertTrue(second.accessibilityActivate())
        XCTAssertEqual(selections,[old.id,new.id])
    }

    func testVisionCoordinatesConvertToTopLeftAndStayWithinPage() {
        let rect = TextRecognizer.topLeftRect(from: CGRect(x: 0.1, y: 0.6, width: 0.3, height: 0.2))
        XCTAssertEqual(rect.x, 0.1, accuracy: 0.0001)
        XCTAssertEqual(rect.y, 0.2, accuracy: 0.0001)
        XCTAssertEqual(rect.width, 0.3, accuracy: 0.0001)
        XCTAssertEqual(rect.height, 0.2, accuracy: 0.0001)
        let clipped = TextRecognizer.topLeftRect(from: CGRect(x: -0.1, y: 0.8, width: 0.4, height: 0.3))
        XCTAssertEqual(clipped.x, 0, accuracy: 0.0001)
        XCTAssertEqual(clipped.y, 0, accuracy: 0.0001)
        XCTAssertEqual(clipped.width, 0.3, accuracy: 0.0001)
        XCTAssertEqual(clipped.height, 0.2, accuracy: 0.0001)
    }

    func testSentenceContinuesAcrossEnglishLineBreaks() {
        let first = line("The little fox", words: ["The", "little", "fox"])
        let second = line("runs through the forest. It is happy.", words: ["runs", "through", "the", "forest", "It", "is", "happy"])
        XCTAssertEqual(TextRecognizer.sentence(containing: first.words[2].id, in: [first, second]), "The little fox runs through the forest.")
        XCTAssertEqual(TextRecognizer.sentence(containing: second.words[5].id, in: [first, second]), "It is happy.")
    }

    func testSentenceSelectsTheCorrectRepeatedWord() {
        let text = line("Here is a fox. Here is a bird.", words: ["Here", "is", "a", "fox", "Here", "is", "a", "bird"])
        XCTAssertEqual(TextRecognizer.sentence(containing: text.words[4].id, in: [text]), "Here is a bird.")
    }

    func testDistantHeadingIsNotReadAsPartOfTappedSentence() {
        var title = line("Forest Friends", words: ["Forest", "Friends"])
        title.bounds = NormalizedRect(x: 0.1, y: 0.03, width: 0.4, height: 0.03)
        var body = line("A squirrel lives here.", words: ["A", "squirrel", "lives", "here"])
        body.bounds = NormalizedRect(x: 0.1, y: 0.75, width: 0.8, height: 0.05)
        XCTAssertEqual(TextRecognizer.sentence(containing: body.words[1].id, in: [title, body]), "A squirrel lives here.")
    }

    func testVisionRecognizesChineseWithBoundedTapTargets() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1600, height: 500), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1600, height: 500))
            ("小松鼠住在森林里。" as NSString).draw(at: CGPoint(x: 100, y: 140), withAttributes: [
                .font: UIFont.systemFont(ofSize: 88), .foregroundColor: UIColor.black
            ])
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("png")
        defer { try? FileManager.default.removeItem(at: url) }
        try XCTUnwrap(image.pngData()).write(to: url)
        let lines = try await TextRecognizer().recognize(imageURL: url)
        XCTAssertTrue(lines.map(\.text).joined().contains("森林"))
        let words = lines.flatMap(\.words)
        XCTAssertFalse(words.isEmpty)
        XCTAssertTrue(words.allSatisfy { $0.bounds.width > 0 && $0.bounds.y >= 0 && $0.bounds.y + $0.bounds.height <= 1 })
    }

    func testChineseSentenceContinuesWithoutAnInsertedSpace() {
        let first = line("小狐狸住在", words: ["小", "狐狸", "住", "在"])
        let second = line("森林里。它很快乐。", words: ["森林", "里", "它", "很", "快乐"])
        XCTAssertEqual(TextRecognizer.sentence(containing: second.words[0].id, in: [first, second]), "小狐狸住在森林里。")
        XCTAssertEqual(TextRecognizer.sentence(containing: second.words[4].id, in: [first, second]), "它很快乐。")
    }

    func testReadingOrderUsesRowsThenHorizontalPosition() {
        var left = line("left", words: ["left"])
        left.bounds = NormalizedRect(x: 0.1, y: 0.11, width: 0.2, height: 0.1)
        var right = line("right", words: ["right"])
        right.bounds = NormalizedRect(x: 0.6, y: 0.10, width: 0.2, height: 0.1)
        var below = line("below", words: ["below"])
        below.bounds = NormalizedRect(x: 0.1, y: 0.3, width: 0.2, height: 0.1)
        XCTAssertEqual(TextRecognizer.readingOrder([below, right, left]).map(\.text), ["left", "right", "below"])
    }

    func testVisionRecognizesRenderedTextWithRealWordBounds() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1_600, height: 900), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1_600, height: 900))
            let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 86, weight: .regular), .foregroundColor: UIColor.black]
            ("The little fox." as NSString).draw(at: CGPoint(x: 150, y: 140), withAttributes: attributes)
            ("The happy bird." as NSString).draw(at: CGPoint(x: 150, y: 400), withAttributes: attributes)
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        try XCTUnwrap(image.jpegData(compressionQuality: 1)).write(to: url)
        let lines = try await TextRecognizer().recognize(imageURL: url)
        XCTAssertEqual(lines.count, 2)
        let fox = try XCTUnwrap(lines.flatMap(\.words).first { $0.text.lowercased() == "fox" })
        XCTAssertEqual(TextRecognizer.sentence(containing: fox.id, in: lines), "The little fox.")
        XCTAssertLessThan(fox.bounds.y, 0.35, "Vision's bottom-left coordinates must be flipped for the page view.")
        XCTAssertGreaterThan(fox.bounds.width, 0)
        XCTAssertLessThan(fox.bounds.width, 0.2, "A single word must not use the entire line's rectangle.")
        XCTAssertLessThan(lines[0].bounds.y, lines[1].bounds.y)
    }

    func testClearColumnsReadDownBeforeCrossingAndAmbiguousLayoutsFallback() {
        var left1=line("left one",words:["left","one"]),left2=line("left two",words:["left","two"])
        var right1=line("right one",words:["right","one"]),right2=line("right two",words:["right","two"])
        left1.bounds=NormalizedRect(x:0.1,y:0.2,width:0.28,height:0.04)
        left2.bounds=NormalizedRect(x:0.1,y:0.29,width:0.28,height:0.04)
        right1.bounds=NormalizedRect(x:0.6,y:0.2,width:0.28,height:0.04)
        right2.bounds=NormalizedRect(x:0.6,y:0.29,width:0.28,height:0.04)
        let input=[right2,left2,right1,left1]
        XCTAssertEqual(TextRecognizer.readingOrder(input).map(\.text),["left one","left two","right one","right two"])
        var spanning=line("spanning",words:["spanning"])
        spanning.bounds=NormalizedRect(x:0.15,y:0.245,width:0.7,height:0.04)
        XCTAssertNil(TextRecognizer.columnOrder(input+[spanning]))
        XCTAssertTrue(TextRecognizer.hasPossibleColumns(input+[spanning]))
    }

    func testActualRegionOCRMapsWordBoxesToPageAndDoesNotReadOutside() async throws {
        let format=UIGraphicsImageRendererFormat(); format.scale=1;format.opaque=true
        let image=UIGraphicsImageRenderer(size:CGSize(width:1600,height:900),format:format).image { context in
            UIColor.white.setFill();context.fill(CGRect(x:0,y:0,width:1600,height:900))
            let a:[NSAttributedString.Key:Any]=[.font:UIFont.systemFont(ofSize:82),.foregroundColor:UIColor.black]
            ("Forest outside" as NSString).draw(at:CGPoint(x:140,y:80),withAttributes:a)
            ("Quiet rabbit" as NSString).draw(at:CGPoint(x:540,y:500),withAttributes:a)
        }
        let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".jpg")
        defer {try? FileManager.default.removeItem(at:url)}
        try XCTUnwrap(image.jpegData(compressionQuality:1)).write(to:url)
        let region=NormalizedRect(x:0.25,y:0.46,width:0.6,height:0.3)
        let lines=try await TextRecognizer().recognize(imageURL:url,region:region)
        XCTAssertEqual(lines.map(\.text),["Quiet rabbit"])
        XCTAssertNotNil(lines[0].confidence)
        XCTAssertTrue(lines.flatMap(\.words).allSatisfy{region.cgRect.insetBy(dx:-0.002,dy:-0.002).contains($0.bounds.cgRect)})
        XCTAssertGreaterThan(lines[0].bounds.y,0.46)
        do {
            _=try await TextRecognizer().recognize(imageURL:url,region:NormalizedRect(x:0.99,y:0.9,width:0.5,height:0.1))
            XCTFail("Out-of-page region accepted")
        } catch TextRecognizer.RecognitionError.invalidRegion {}
    }

    private func line(_ text: String, words: [String]) -> RecognizedLine {
        let bounds = NormalizedRect(x: 0.1, y: 0.1, width: 0.8, height: 0.1)
        return RecognizedLine(text: text, bounds: bounds, words: words.map { RecognizedWord(text: $0, bounds: bounds) })
    }
}

final class MaterialImporterTests: XCTestCase {
    func testImageOrientationIsNormalizedAndLongEdgeIsBounded() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 3_000, height: 1_000), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 3_000, height: 1_000))
        }
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(image.cgImage), [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let material = try await MaterialImporter().importPhotos([data as Data], title: "Rotated photo")
        let page = try XCTUnwrap(material.pages.first)
        XCTAssertEqual(page.pixelHeight, 2_000)
        XCTAssertLessThan(page.pixelWidth, page.pixelHeight)
        let result = try XCTUnwrap(UIImage(data: page.imageData))
        XCTAssertEqual(result.imageOrientation, .up)
        XCTAssertNil(material.originalData)
    }

    func testPDFImportsAllPagesAndPreservesOriginalBytes() async throws {
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 400)
        let source = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            for text in ["Page one", "Page two"] {
                context.beginPage()
                (text as NSString).draw(at: CGPoint(x: 30, y: 30), withAttributes: [.font: UIFont.systemFont(ofSize: 24)])
            }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try source.write(to: url)
        let progress = ImportProgressRecorder()
        let material = try await MaterialImporter().importFile(at: url) { completed, total in
            await progress.record(completed, total)
        }
        let updates = await progress.values
        XCTAssertEqual(updates, ["0/2", "1/2", "2/2"])
        XCTAssertEqual(material.pages.count, 2)
        XCTAssertEqual(material.originalData, source)
        XCTAssertEqual(material.originalExtension, "pdf")
        XCTAssertEqual(material.pages[0].pixelWidth, 1_500)
        XCTAssertEqual(material.pages[0].pixelHeight, 2_000)
        let pageURL = url.deletingPathExtension().appendingPathExtension("jpg")
        defer { try? FileManager.default.removeItem(at: pageURL) }
        try material.pages[0].imageData.write(to: pageURL)
        let lines = try await TextRecognizer().recognize(imageURL: pageURL)
        XCTAssertTrue(lines.map(\.text).joined(separator: " ").contains("Page one"), "PDF rendering must preserve upright text.")
        let firstLine = try XCTUnwrap(lines.first)
        XCTAssertLessThan(firstLine.bounds.x, 0.2, "Small PDFs must fill the raster instead of being centered at 1:1 points.")
        XCTAssertLessThan(firstLine.bounds.y, 0.2)
        XCTAssertGreaterThan(firstLine.bounds.width, 0.25)
    }

    func testPhotoLimitsFailBeforeDecoding() async throws {
        let importer = MaterialImporter()
        do {
            _ = try await importer.importPhotos([], title: "Empty")
            XCTFail("Empty imports should fail.")
        } catch MaterialImporter.ImportError.noPhotos {} catch { XCTFail("Unexpected error: \(error)") }
        do {
            _ = try await importer.importPhotos(Array(repeating: Data(), count: 31), title: "Too many")
            XCTFail("More than 30 photos should fail.")
        } catch MaterialImporter.ImportError.tooManyPhotos {} catch { XCTFail("Unexpected error: \(error)") }
    }

    func testCancellationAfterFirstPhotoDoesNotReturnPartialMaterial() async throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 40)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 30, height: 40))
        }
        let data = try XCTUnwrap(image.jpegData(compressionQuality: 0.9))
        let progress = ImportProgressRecorder()
        let task = Task {
            try await MaterialImporter().importPhotos([data, data, data], title: "Cancelled") { completed, total in
                await progress.record(completed, total)
                if completed == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            _ = try await task.value
            XCTFail("A cancelled import must not return partial material.")
        } catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
        let updates = await progress.values
        XCTAssertEqual(updates, ["0/3", "1/3"])
    }

    func testCorruptImageReturnsAnActionableError() async throws {
        do {
            _ = try await MaterialImporter().importPhotos([Data("invalid image".utf8)], title: "Invalid")
            XCTFail("Corrupt images should fail.")
        } catch MaterialImporter.ImportError.invalidImage(let number) {
            XCTAssertEqual(number, 1)
        } catch { XCTFail("Unexpected error: \(error)") }
    }
}

private actor ImportProgressRecorder {
    var values: [String] = []
    func record(_ completed: Int, _ total: Int) { values.append("\(completed)/\(total)") }
}
