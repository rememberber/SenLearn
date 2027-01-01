import Foundation
import NaturalLanguage
import Vision

struct ReadingSentence: Equatable, Sendable {
    var text: String
    var wordIDs: Set<UUID> = []
    var boxes: [NormalizedRect] = []
}

actor TextRecognizer {
    enum RecognitionError: LocalizedError {
        case unreadableImage
        case unsupportedLanguages

        var errorDescription: String? {
            switch self {
            case .unreadableImage: return "页面图片无法读取，请重新导入。"
            case .unsupportedLanguages: return "当前设备无法使用中英文识别，请更新系统后重试。"
            }
        }
    }

    func recognize(imageURL: URL) async throws -> [RecognizedLine] {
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
        let handler = VNImageRequestHandler(url: imageURL, orientation: .up)
        try await withTaskCancellationHandler {
            try handler.perform([request])
        } onCancel: { request.cancel() }
        try Task.checkCancellation()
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
                    words.append(RecognizedWord(text: String(candidate.string[range]), bounds: Self.topLeftRect(from: box.boundingBox)))
                }
                return true
            }
            return RecognizedLine(text: candidate.string, bounds: Self.topLeftRect(from: observation.boundingBox), words: words)
        }
        return Self.readingOrder(lines)
    }

    nonisolated static func topLeftRect(from visionRect: CGRect) -> NormalizedRect {
        let clipped = visionRect.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !clipped.isNull else { return NormalizedRect(x: 0, y: 0, width: 0, height: 0) }
        return NormalizedRect(x: clipped.minX, y: 1 - clipped.maxY, width: clipped.width, height: clipped.height)
    }

    /// Horizontal reading order: top to bottom; observations sharing a row go left to right.
    nonisolated static func readingOrder(_ lines: [RecognizedLine]) -> [RecognizedLine] {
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

    nonisolated static func sentence(containing wordID: UUID, in lines: [RecognizedLine]) -> String {
        sentences(in: lines).first { $0.wordIDs.contains(wordID) }?.text ?? ""
    }

    /// Tokenize once per paragraph. Keep UTF-16 offsets so two occurrences of
    /// the same spelling, even on the same line, retain different geometry.
    nonisolated static func sentences(in lines: [RecognizedLine]) -> [ReadingSentence] {
        var paragraphs: [[RecognizedLine]] = []
        for line in lines {
            if let prior = paragraphs.last?.last,
               line.bounds.y - prior.bounds.y - prior.bounds.height <= max(0.035, max(prior.bounds.height, line.bounds.height) * 1.5) {
                paragraphs[paragraphs.count - 1].append(line)
            } else { paragraphs.append([line]) }
        }
        return paragraphs.flatMap { paragraph -> [ReadingSentence] in
            var text = ""
            var spans: [(range: Range<Int>, word: UUID?, box: NormalizedRect)] = []
            for line in paragraph {
                if !text.isEmpty && !(text.last.map(isHanCharacter) == true && line.text.first.map(isHanCharacter) == true) {
                    text += " "
                }
                let base = text.utf16.count
                text += line.text
                if line.words.isEmpty {
                    // A corrected line still has valid line geometry, but no word geometry.
                    spans.append((base..<text.utf16.count, nil, line.bounds))
                }
                var start = line.text.startIndex
                for word in line.words {
                    guard let range = line.text.range(of: word.text, range: start..<line.text.endIndex) else { continue }
                    let offset = base + range.lowerBound.utf16Offset(in: line.text)
                    spans.append((offset..<(offset + line.text[range].utf16.count), word.id, word.bounds))
                    start = range.upperBound
                }
            }
            let tokenizer = NLTokenizer(unit: .sentence)
            tokenizer.string = text
            var result: [ReadingSentence] = []
            tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
                let value = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty else { return true }
                let offsets = range.lowerBound.utf16Offset(in: text)..<range.upperBound.utf16Offset(in: text)
                let matches = spans.filter { $0.range.overlaps(offsets) }
                result.append(ReadingSentence(text: value, wordIDs: Set(matches.compactMap(\.word)), boxes: matches.map(\.box)))
                return true
            }
            return result
        }
    }

    private nonisolated static func isHanCharacter(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            (0x3400...0x4DBF).contains(scalar.value) || (0x4E00...0x9FFF).contains(scalar.value) || (0x20000...0x323AF).contains(scalar.value)
        }
    }
}
