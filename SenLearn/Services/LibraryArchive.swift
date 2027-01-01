import Foundation
import CryptoKit
import ImageIO

/// Versioned metadata followed by length-prefixed files in book order.
/// The trailing digest detects accidental truncation or changes, not authorship.
struct LibraryArchive: Codable, Sendable {
    var books: [Book]
    var collection: ReadingCollection

    private static let magic = Data("SenLearn-1\n".utf8)
    private static let metadataLimit = 128 * 1024 * 1024
    private static let blockSize = 1024 * 1024

    enum ArchiveError: LocalizedError {
        case invalid, tooLarge
        var errorDescription: String? {
            switch self {
            case .invalid: "备份不完整、版本不支持或内容有误。请检查文件。"
            case .tooLarge: "书架文字和学习记录超过单份备份的 128 MiB 限制。"
            }
        }
    }

    func write(to url: URL, images: URL, sources: URL) async throws {
        let header = try JSONEncoder().encode(self)
        guard header.count <= Self.metadataLimit else { throw ArchiveError.tooLarge }
        try Data().write(to: url, options: .withoutOverwriting)
        let output = try FileHandle(forWritingTo: url)
        defer { try? output.close() }
        var digest = SHA256()
        func put(_ data: Data) throws {
            try Task.checkCancellation()
            digest.update(data: data)
            try output.write(contentsOf: data)
        }
        func length(_ count: UInt64) throws {
            try withUnsafeBytes(of: count.bigEndian) { try put(Data($0)) }
        }
        func append(_ file: URL) throws {
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close() }
            var remaining = try input.seekToEnd()
            guard remaining > 0, remaining <= MaterialImporter.maximumFileBytes else { throw ArchiveError.invalid }
            try input.seek(toOffset: 0)
            try length(remaining)
            while remaining > 0 {
                guard let data = try input.read(upToCount: min(Self.blockSize, Int(remaining))), !data.isEmpty else {
                    throw ArchiveError.invalid
                }
                try put(data)
                remaining -= UInt64(data.count)
            }
        }
        try put(Self.magic)
        try length(UInt64(header.count))
        try put(header)
        for book in books {
            for page in book.pages { try append(images.appendingPathComponent(page.imageFilename)) }
            for name in book.sourceFilenames { try append(sources.appendingPathComponent(name)) }
        }
        try output.write(contentsOf: Data(digest.finalize()))
        try output.synchronize()
    }

    static func read(from url: URL, staging: URL) async throws -> LibraryArchive {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var digest = SHA256()
        func get(_ count: Int) throws -> Data {
            try Task.checkCancellation()
            guard let data = try input.read(upToCount: count), data.count == count else { throw ArchiveError.invalid }
            digest.update(data: data)
            return data
        }
        func length(maximum: Int) throws -> Int {
            let count = try get(8).reduce(UInt64.zero) { ($0 << 8) | UInt64($1) }
            guard count > 0, count <= maximum else { throw ArchiveError.invalid }
            return Int(count)
        }
        // Never use paths supplied by the archive for writes.
        func extract(_ ext: String) throws -> URL {
            var remaining = try length(maximum: MaterialImporter.maximumFileBytes)
            let file = staging.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
            try Data().write(to: file, options: .withoutOverwriting)
            let output = try FileHandle(forWritingTo: file)
            defer { try? output.close() }
            while remaining > 0 {
                let data = try get(min(remaining, blockSize))
                try output.write(contentsOf: data)
                remaining -= data.count
            }
            return file
        }
        guard try get(magic.count) == magic else { throw ArchiveError.invalid }
        let header = try get(length(maximum: metadataLimit))
        var archive = try JSONDecoder().decode(LibraryArchive.self, from: header)
        guard Set(archive.books.map(\.id)).count == archive.books.count,
              archive.collection.words.allSatisfy({ !$0.id.isEmpty && $0.streak >= 0 && $0.pageNumber > 0 }),
              archive.collection.stickers.allSatisfy({ Set($0.discoveries.map(\.word)).count == $0.discoveries.count })
        else { throw ArchiveError.invalid }
        for i in archive.books.indices {
            for j in archive.books[i].pages.indices {
                let page = archive.books[i].pages[j]
                let path = try extract(page.imageFilename.hasSuffix(".png") ? "png" : "jpg")
                guard (1...MaterialImporter.maximumImageDimension).contains(page.pixelWidth),
                      (1...MaterialImporter.maximumImageDimension).contains(page.pixelHeight),
                      let source = CGImageSourceCreateWithURL(path as CFURL, nil),
                      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                      properties[kCGImagePropertyPixelWidth] as? Int == page.pixelWidth,
                      properties[kCGImagePropertyPixelHeight] as? Int == page.pixelHeight,
                      CGImageSourceGetStatus(source) == .statusComplete else { throw ArchiveError.invalid }
                archive.books[i].pages[j].imageFilename = path.lastPathComponent
            }
            for j in archive.books[i].sourceFilenames.indices {
                archive.books[i].sourceFilenames[j] = try extract("pdf").lastPathComponent
            }
        }
        guard try input.read(upToCount: 32) == Data(digest.finalize()),
              try input.read(upToCount: 1)?.isEmpty != false else { throw ArchiveError.invalid }
        return archive
    }
}
