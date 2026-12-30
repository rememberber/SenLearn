import Foundation

/// The model uses an English pronunciation lexicon, rather than eSpeak. Normalize only
/// ordinary standalone ASCII numbers on English passages, leaving Chinese FST and identifiers intact.
enum KokoroTextNormalization {
    static func englishNumbers(_ text: String) -> String {
        guard let expression = try? NSRegularExpression(pattern: #"(?<![\p{L}\p{N}])([0-9]{1,9})(?:\.([0-9]{1,6}))?(?![\p{L}\p{N}]|\.[0-9])"#) else { return text }
        let source = text as NSString
        let number = NumberFormatter()
        number.locale = Locale(identifier: "en_US")
        number.numberStyle = .spellOut
        let decimal = ["zero","one","two","three","four","five","six","seven","eight","nine"]
        let result = NSMutableString(string: text)
        for match in expression.matches(in:text,range:NSRange(location:0,length:source.length)).reversed() {
            let integer = source.substring(with:match.range(at:1))
            let spoken: String
            if integer.count > 1 && integer.first == "0" {
                spoken = integer.compactMap { $0.wholeNumberValue.map { decimal[$0] } }.joined(separator:" ")
            } else {
                guard let value=Int(integer),let words=number.string(from:NSNumber(value:value)) else { continue }
                spoken = words
            }
            var normalized=spoken
            let fraction=match.range(at:2)
            if fraction.location != NSNotFound {
                let digits=source.substring(with:fraction).compactMap { $0.wholeNumberValue.map { decimal[$0] } }
                normalized += " point " + digits.joined(separator:" ")
            }
            result.replaceCharacters(in:match.range,with:normalized)
        }
        return result as String
    }
}
