import Foundation
import UIKit
import ImageIO
import XCTest
@testable import SenLearn

final class RepresentativeMaterialsTests: XCTestCase {
    /// Generated in test, with original bilingual text and no user material.
    @MainActor
    func testBilingualScannedWorkbookImportsBoundedPagesAndRecognizesRealText() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
        defer{try? FileManager.default.removeItem(at:root)}
        let format=UIGraphicsImageRendererFormat();format.scale=1;format.opaque=true
        let image=UIGraphicsImageRenderer(size:CGSize(width:2400,height:1600),format:format).image { context in
            UIColor.white.setFill();context.fill(CGRect(x:0,y:0,width:2400,height:1600))
            let attributes:[NSAttributedString.Key:Any]=[.font:UIFont.systemFont(ofSize:100),.foregroundColor:UIColor.black]
            ("Forest rabbit" as NSString).draw(at:CGPoint(x:150,y:100),withAttributes:attributes)
            ("The little squirrel finds a seed." as NSString).draw(at:CGPoint(x:150,y:340),withAttributes:attributes)
            ("小松鼠住在森林里。" as NSString).draw(at:CGPoint(x:150,y:750),withAttributes:attributes)
            ("我们一起读故事。" as NSString).draw(at:CGPoint(x:150,y:1090),withAttributes:attributes)
        }
        let bytes=try XCTUnwrap(image.pngData())
        let store=LibraryStore(rootDirectory:root.appendingPathComponent("library",isDirectory:true))
        let started=Date()
        let staged=try await MaterialImporter().stagePhotos(count:12,title:"原创双语扫描练习册",in:store.stagingDirectory,load:{_ in bytes})
        defer{staged.discard()}
        XCTAssertEqual(staged.manifest.pages.count,12)
        XCTAssertTrue(staged.manifest.pages.allSatisfy { max($0.pixelWidth,$0.pixelHeight)<=2000 && $0.recognitionState == .pending && $0.lines.isEmpty })
        let id=try store.commitStaged(staged,appendingTo:nil)
        let book=try XCTUnwrap(store.book(id:id));XCTAssertEqual(book.pages.count,12)
        XCTAssertEqual(Set(book.pages.map(\.imageFilename)).count,12)
        let page=book.pages[11]
        let lines=try await TextRecognizer().recognize(imageURL:store.imageURL(for:page))
        let text=lines.map(\.text).joined(separator:" ")
        XCTAssertTrue(text.lowercased().contains("squirrel"),text)
        XCTAssertTrue(text.contains("小松鼠"),text)
        XCTAssertTrue(lines.flatMap(\.words).allSatisfy { $0.bounds.isUsable })
        XCTAssertFalse(lines.flatMap(\.words).isEmpty)
        XCTAssertEqual(try XCTUnwrap(LibraryStore(rootDirectory:root.appendingPathComponent("library",isDirectory:true)).book(id:id)).pages.count,12)
        print("REPRESENTATIVE_WORKBOOK pages=12 sourceBytes=\(bytes.count) elapsed=\(Date().timeIntervalSince(started))")
    }
}
