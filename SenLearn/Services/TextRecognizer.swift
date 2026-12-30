import Foundation
import ImageIO
import NaturalLanguage
import Vision

actor TextRecognizer {
    enum RecognitionError: LocalizedError {
        case unreadableImage
        case unsupportedLanguages
        case invalidRegion

        var errorDescription: String? {
            switch self {
            case .unreadableImage: return "页面图片无法读取，请重新导入。"
            case .unsupportedLanguages: return "当前设备无法使用中英文识别，请更新系统后重试。"
            case .invalidRegion: return "选区太小或超出书页，请调整后重试。"
            }
        }
    }

    func recognize(imageURL: URL, region: NormalizedRect? = nil, rotation: RecognitionRotation? = nil) throws -> [RecognizedLine] {
        try Task.checkCancellation()
        guard FileManager.default.isReadableFile(atPath: imageURL.path) else { throw RecognitionError.unreadableImage }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.revision = VNRecognizeTextRequestRevision3
        let supported = try request.supportedRecognitionLanguages()
        let languages = ["en-US", "zh-Hans"].filter { supported.contains($0) }
        guard languages.count == 2 else { throw RecognitionError.unsupportedLanguages }
        request.recognitionLanguages = languages
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = true
        // Cropping is explicit rather than relying on Vision ROI coordinate
        // conventions. Remap from the real integer pixel crop to the original page.
        let effectiveRotation = region == nil ? (rotation ?? .upright) : .upright
        let orientation: CGImagePropertyOrientation
        switch effectiveRotation {
        case .upright: orientation = .up
        case .clockwise: orientation = .left
        case .upsideDown: orientation = .down
        case .counterclockwise: orientation = .right
        }
        let handler: VNImageRequestHandler
        var actualRegion: NormalizedRect?
        if let region {
            guard region.isUsable,
                  let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw RecognitionError.invalidRegion }
            let full = CGRect(x:0,y:0,width:image.width,height:image.height)
            let pixels = CGRect(x:region.x * full.width,y:region.y * full.height,
                                width:region.width * full.width,height:region.height * full.height).integral.intersection(full)
            guard !pixels.isNull, pixels.width >= 12, pixels.height >= 12,
                  let cropped = image.cropping(to: pixels) else { throw RecognitionError.invalidRegion }
            actualRegion = NormalizedRect(x:pixels.minX/full.width,y:pixels.minY/full.height,
                                          width:pixels.width/full.width,height:pixels.height/full.height)
            handler = VNImageRequestHandler(cgImage: cropped, orientation: .up)
        } else {
            handler = VNImageRequestHandler(url: imageURL, orientation: orientation)
        }
        try handler.perform([request])
        try Task.checkCancellation()
        func pageRect(_ rect: CGRect) -> NormalizedRect {
            let local = Self.topLeftRect(from: rect)
            return actualRegion.map { local.mapped(in: $0) } ?? local
        }
        let lines = (request.results ?? []).compactMap { observation -> RecognizedLine? in
            guard let candidate = observation.topCandidates(1).first,
                  !candidate.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let tokenizer = NLTokenizer(unit: .word)
            tokenizer.string = candidate.string
            var words: [RecognizedWord] = []
            tokenizer.enumerateTokens(in: candidate.string.startIndex..<candidate.string.endIndex) { range, _ in
                // Never infer word geometry from character counts: Chinese and proportional text
                // need the actual Vision range bounds for reliable tap targets.
                if let box = try? candidate.boundingBox(for: range), box.boundingBox.width > 0, box.boundingBox.height > 0 {
                    words.append(RecognizedWord(text: String(candidate.string[range]), bounds: pageRect(box.boundingBox)))
                }
                return true
            }
            return RecognizedLine(text: candidate.string, bounds: pageRect(observation.boundingBox), words: words,
                                  confidence: Double(candidate.confidence))
        }
        return Self.readingOrder(lines).map { line in
            var result = line
            result.bounds = effectiveRotation.mapToStoredPage(line.bounds)
            result.words = line.words.map { word in
                var mapped = word
                mapped.bounds = effectiveRotation.mapToStoredPage(word.bounds)
                return mapped
            }
            return result
        }
    }

    nonisolated static func topLeftRect(from visionRect: CGRect) -> NormalizedRect {
        let clipped = visionRect.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !clipped.isNull else { return NormalizedRect(x: 0, y: 0, width: 0, height: 0) }
        return NormalizedRect(x: clipped.minX, y: 1 - clipped.maxY, width: clipped.width, height: clipped.height)
    }

    /// Detect only a clear two-column gutter with overlapping vertical ranges,
    /// multiple rows on both sides, and no spanning material through the columns.
    /// Ambiguous/mixed layouts keep the original conservative horizontal row order.
    nonisolated static func readingOrder(_ lines: [RecognizedLine]) -> [RecognizedLine] {
        columnOrder(lines) ?? rowOrder(lines)
    }

    nonisolated static func columnOrder(_ lines: [RecognizedLine]) -> [RecognizedLine]? {
        var best: (gap: Double, ordered: [RecognizedLine])?
        if lines.count >= 4 && lines.count <= 500 {
            for step in 12...28 {
                let split = Double(step) / 40
                let left = lines.filter { $0.bounds.cgRect.maxX <= split - 0.018 }
                let right = lines.filter { $0.bounds.cgRect.minX >= split + 0.018 }
                guard left.count >= 2, right.count >= 2,
                      let lx = left.map({ $0.bounds.cgRect.maxX }).max(),
                      let rx = right.map({ $0.bounds.cgRect.minX }).min(),
                      rx-lx >= 0.045,
                      let lt = left.map({ $0.bounds.cgRect.minY }).min(),
                      let lb = left.map({ $0.bounds.cgRect.maxY }).max(),
                      let rt = right.map({ $0.bounds.cgRect.minY }).min(),
                      let rb = right.map({ $0.bounds.cgRect.maxY }).max(),
                      min(lb,rb)-max(lt,rt) >= 0.045,
                      lb-lt >= 0.065, rb-rt >= 0.065,
                      left.contains(where: {$0.bounds.width >= 0.12}), right.contains(where: {$0.bounds.width >= 0.12}) else { continue }
                let ids = Set((left+right).map(\.id))
                let spanning = lines.filter { !ids.contains($0.id) }
                let top = spanning.filter { $0.bounds.cgRect.maxY <= min(lt,rt)+0.005 }
                let bottom = spanning.filter { $0.bounds.cgRect.minY >= max(lb,rb)-0.005 }
                guard top.count+bottom.count == spanning.count else { continue }
                let gap = Double(rx-lx)
                if best == nil || gap > best!.gap {
                    best = (gap, rowOrder(top)+rowOrder(left)+rowOrder(right)+rowOrder(bottom))
                }
            }
        }
        return best?.ordered
    }

    /// Several widely separated, aligned pairs indicate a potentially multi-column
    /// page. If no clean gutter can be proved, do not promote an ambiguous PDF layer.
    nonisolated static func hasPossibleColumns(_ lines: [RecognizedLine]) -> Bool {
        guard lines.count >= 4, lines.count <= 500 else { return false }
        var separatedRows: [Double] = []
        for left in lines {
            let a = left.bounds.cgRect
            guard lines.contains(where: { right in
                let b = right.bounds.cgRect
                return b.minX-a.maxX > 0.08 && abs(a.midY-b.midY) <= min(a.height,b.height)*0.5
            }) else { continue }
            if !separatedRows.contains(where: { abs($0-a.midY) < 0.025 }) { separatedRows.append(a.midY) }
            if separatedRows.count >= 2 { return true }
        }
        return false
    }

    private nonisolated static func rowOrder(_ lines: [RecognizedLine]) -> [RecognizedLine] {
        let sorted = lines.enumerated().sorted { lhs, rhs in
            if lhs.element.bounds.y != rhs.element.bounds.y { return lhs.element.bounds.y < rhs.element.bounds.y }
            if lhs.element.bounds.x != rhs.element.bounds.x { return lhs.element.bounds.x < rhs.element.bounds.x }
            return lhs.offset < rhs.offset
        }
        var rows: [[(offset: Int, element: RecognizedLine)]] = []
        for item in sorted {
            if let rowIndex = rows.lastIndex(where: { row in
                guard let anchor = row.first?.element else { return false }
                let a = anchor.bounds.cgRect
                let b = item.element.bounds.cgRect
                return abs(a.midY - b.midY) <= min(a.height, b.height) * 0.5
            }) {
                rows[rowIndex].append(item)
            } else {
                rows.append([item])
            }
        }
        return rows.flatMap { row in
            row.sorted {
                if $0.element.bounds.x != $1.element.bounds.x { return $0.element.bounds.x < $1.element.bounds.x }
                return $0.offset < $1.offset
            }.map(\.element)
        }
    }

    /// Looks up the occurrence by word ID so repeated words select the right sentence.
    nonisolated static func sentence(containing wordID: UUID, in lines: [RecognizedLine]) -> String {
        guard let targetLine = lines.firstIndex(where: { $0.words.contains { $0.id == wordID } }) else { return "" }
        // A distant heading or caption is not part of the tapped paragraph.
        func separated(_ before: RecognizedLine, _ after: RecognizedLine) -> Bool {
            let gap = after.bounds.y - before.bounds.y - before.bounds.height
            // A column reset moves backward vertically and horizontally;
            // never join the end of a column to the next column's first sentence.
            let separateColumns = before.bounds.cgRect.maxX < after.bounds.cgRect.minX - 0.04 &&
                after.bounds.y < before.bounds.y - 0.025
            return separateColumns || gap > max(0.035, max(before.bounds.height, after.bounds.height) * 1.5)
        }
        var start = targetLine
        var end = targetLine
        while start > 0 && !separated(lines[start - 1], lines[start]) { start -= 1 }
        while end + 1 < lines.count && !separated(lines[end], lines[end + 1]) { end += 1 }
        var documentText = ""
        var targetOffset: Int?
        var fallback = ""
        for line in lines[start...end] {
            if !documentText.isEmpty {
                let joinsChinese = documentText.last.map(isHanCharacter) == true && line.text.first.map(isHanCharacter) == true
                if !joinsChinese { documentText += " " }
            }
            let lineOffset = documentText.utf16.count
            var searchStart = line.text.startIndex
            for word in line.words {
                guard let range = line.text.range(of: word.text, range: searchStart..<line.text.endIndex) else {
                    if word.id == wordID { fallback = line.text }
                    continue
                }
                if word.id == wordID {
                    targetOffset = lineOffset + range.lowerBound.utf16Offset(in: line.text)
                    fallback = line.text
                }
                searchStart = range.upperBound
            }
            documentText += line.text
        }
        guard let targetOffset, targetOffset < documentText.utf16.count else { return fallback }
        let targetIndex = String.Index(utf16Offset: targetOffset, in: documentText)
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = documentText
        var result = fallback
        tokenizer.enumerateTokens(in: documentText.startIndex..<documentText.endIndex) { range, _ in
            guard range.contains(targetIndex) else { return true }
            result = String(documentText[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            return false
        }
        return result
    }

    private nonisolated static func isHanCharacter(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            (0x3400...0x4DBF).contains(scalar.value) || (0x4E00...0x9FFF).contains(scalar.value) || (0x20000...0x323AF).contains(scalar.value)
        }
    }
}
