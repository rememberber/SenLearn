import Foundation
import CryptoKit
import ImageIO

/// A local, versioned, streaming archive. Metadata is the exact book snapshot, never a live SQLite copy.
/// The format is a fixed magic, big-endian manifest length, UTF-8 JSON, 32-byte manifest SHA-256, and ordered exact file bytes.
actor LibraryBackup {
    static let magic = Data("SENLEARN-BACKUP-1\n".utf8)
    static let maxManifest = 16 * 1_024 * 1_024
    static let maxFile = 100 * 1_024 * 1_024
    static let maxTotal: UInt64 = 2 * 1_024 * 1_024 * 1_024
    static let maxFiles = 10_000
    struct Entry: Codable, Sendable, Equatable {
        enum Kind: String, Codable, Sendable { case image, source }
        let kind: Kind
        let filename: String
        let bytes: UInt64
        let sha256: String
    }
    struct Manifest: Codable, Sendable {
        let format: Int
        let createdAt: Date
        let books: [Book]
        let files: [Entry]
        // Optional to maintain compatibility with P0/P1 local archives.
        var learning: LearningCollection? = nil
    }
    struct Recovery: Sendable { let manifest: Manifest; let directory: URL }
    enum BackupError: LocalizedError {
        case invalid, limit, changed, unsafe, existing
        var errorDescription: String? {
            switch self {
            case .invalid: "备份文件不完整、格式错误或校验不通过。"
            case .limit: "备份超过支持的大小或文件数量。"
            case .changed: "原资料在备份期间发生变化，请重试。"
            case .unsafe: "不支持此文件或目录，请选择安全的本机位置。"
            case .existing: "目标已存在，请另存为新文件。"
            }
        }
    }
    private func validName(_ name: String) -> Bool {
        let parts=name.split(separator: ".",omittingEmptySubsequences:false)
        return parts.count == 2 && UUID(uuidString:String(parts[0])) != nil && (1...12).contains(parts[1].count) && parts[1].allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }
    private func validated(_ manifest: Manifest) throws {
        guard manifest.format == 1, manifest.files.count <= Self.maxFiles, manifest.books.count <= Self.maxFiles,
              Set(manifest.books.map(\.id)).count == manifest.books.count,
              manifest.learning?.isValid ?? true else { throw BackupError.invalid }
        var expected=Set<String>(),folded=Set<String>()
        for book in manifest.books {
            guard !book.title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, !book.pages.isEmpty,
                  book.pages.indices.contains(book.currentPageIndex), Set(book.pages.map(\.id)).count == book.pages.count else { throw BackupError.invalid }
            for page in book.pages {
                guard validName(page.imageFilename), page.pixelWidth > 0, page.pixelHeight > 0, page.pixelWidth <= 16_384, page.pixelHeight <= 16_384,
                      UInt64(page.pixelWidth) * UInt64(page.pixelHeight) <= 64_000_000,
                      expected.insert("image/"+page.imageFilename).inserted,folded.insert("image/"+page.imageFilename.lowercased()).inserted else { throw BackupError.invalid }
            }
            for name in book.sourceFilenames {
                guard validName(name), expected.insert("source/"+name).inserted,folded.insert("source/"+name.lowercased()).inserted else { throw BackupError.invalid }
            }
        }
        var found=Set<String>(), total: UInt64=0
        for entry in manifest.files {
            guard validName(entry.filename),entry.bytes>0,entry.bytes<=UInt64(Self.maxFile),
                  entry.sha256.count==64,entry.sha256.allSatisfy({"0123456789abcdef".contains($0)}),
                  found.insert(entry.kind.rawValue+"/"+entry.filename).inserted else { throw BackupError.invalid }
            guard entry.bytes<=Self.maxTotal-total else { throw BackupError.limit };total += entry.bytes
        }
        guard found==expected else {throw BackupError.invalid}
    }
    private func hex(_ digest: SHA256.Digest)->String {digest.map {String(format:"%02x",$0)}.joined()}
    private func source(_ root:URL,_ kind:Entry.Kind,_ name:String)->URL {
        root.appendingPathComponent(kind == .image ? "Images" : "Sources",isDirectory:true).appendingPathComponent(name)
    }
    private func transfer(_ input:FileHandle,bytes:UInt64,to output:FileHandle?) throws -> String {
        var left=bytes,hash=SHA256()
        while left>0 {
            try Task.checkCancellation()
            guard let chunk=try input.read(upToCount:Int(min(left,1_024*1_024))), !chunk.isEmpty else {throw BackupError.invalid}
            left-=UInt64(chunk.count);hash.update(data:chunk);try output?.write(contentsOf:chunk)
        }
        return hex(hash.finalize())
    }
    private func fileInfo(_ url:URL) throws -> UInt64 {
        let flags=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard flags.isRegularFile==true,flags.isSymbolicLink==false,let size=flags.fileSize, size>0, size<=Self.maxFile else {throw BackupError.unsafe}
        return UInt64(size)
    }
    func create(books:[Book],root:URL,destination:URL,learning:LearningCollection? = nil) async throws -> Manifest {
        let fm=FileManager.default
        guard !fm.fileExists(atPath:destination.path) else {throw BackupError.existing}
        var entries:[Entry]=[]
        for book in books {
            for (kind,name) in book.pages.map({(Entry.Kind.image,$0.imageFilename)})+book.sourceFilenames.map({(Entry.Kind.source,$0)}) {
                guard validName(name),entries.count<Self.maxFiles else {throw BackupError.limit}
                let url=source(root,kind,name);let size=try fileInfo(url);let input=try FileHandle(forReadingFrom:url)
                defer {try? input.close()}
                let checksum=try transfer(input,bytes:size,to:nil)
                guard (try input.read(upToCount:1) ?? Data()).isEmpty else {throw BackupError.changed}
                entries.append(Entry(kind:kind,filename:name,bytes:size,sha256:checksum))
            }
        }
        let manifest=Manifest(format:1,createdAt:Date(),books:books,files:entries,learning:learning);try validated(manifest)
        let data=try JSONEncoder().encode(manifest);guard data.count<=Self.maxManifest else {throw BackupError.limit}
        let temporary=destination.deletingLastPathComponent().appendingPathComponent(".senlearn-\(UUID().uuidString).partial")
        guard fm.createFile(atPath:temporary.path,contents:nil,attributes:[.posixPermissions:0o600]) else {throw BackupError.unsafe}
        defer {try? fm.removeItem(at:temporary)}
        let output=try FileHandle(forWritingTo:temporary);defer {try? output.close()}
        try output.write(contentsOf:Self.magic)
        var count=UInt64(data.count).bigEndian;try output.write(contentsOf:withUnsafeBytes(of:&count){Data($0)})
        try output.write(contentsOf:data)
        try output.write(contentsOf:Data(SHA256.hash(data:data)))
        for entry in entries {
            let url=source(root,entry.kind,entry.filename)
            guard try fileInfo(url)==entry.bytes else {throw BackupError.changed}
            let input=try FileHandle(forReadingFrom:url);defer {try? input.close()}
            guard try transfer(input,bytes:entry.bytes,to:output)==entry.sha256,(try input.read(upToCount:1) ?? Data()).isEmpty else {throw BackupError.changed}
        }
        try output.synchronize();try Task.checkCancellation()
        // Atomic exclusive publication: an existing file/symlink is never replaced.
        try fm.linkItem(at:temporary,to:destination)
        return manifest
    }
    func recover(from archive:URL,into parent:URL) async throws -> Recovery {
        let access=archive.startAccessingSecurityScopedResource();defer{if access{archive.stopAccessingSecurityScopedResource()}}
        let fm=FileManager.default;let metadata=try archive.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard metadata.isRegularFile==true,metadata.isSymbolicLink==false,let length=metadata.fileSize,UInt64(length)<=Self.maxTotal+UInt64(Self.maxManifest+64) else {throw BackupError.limit}
        let input=try FileHandle(forReadingFrom:archive);defer{try? input.close()}
        guard try input.read(upToCount:Self.magic.count)==Self.magic,let size=try input.read(upToCount:8),size.count==8 else {throw BackupError.invalid}
        let lengthOfManifest=size.reduce(UInt64(0)){($0<<8)|UInt64($1)}
        guard lengthOfManifest>0,lengthOfManifest<=UInt64(Self.maxManifest),let bytes=try input.read(upToCount:Int(lengthOfManifest)),UInt64(bytes.count)==lengthOfManifest else {throw BackupError.invalid}
        guard let checksum=try input.read(upToCount:32),checksum==Data(SHA256.hash(data:bytes)) else {throw BackupError.invalid}
        let manifest=try JSONDecoder().decode(Manifest.self,from:bytes);try validated(manifest)
        let stage=parent.appendingPathComponent("recovered-\(UUID().uuidString)",isDirectory:true)
        try fm.createDirectory(at:stage,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        do{
            for name in ["Images","Sources"]{try fm.createDirectory(at:stage.appendingPathComponent(name),withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])}
            for entry in manifest.files {
                let url=source(stage,entry.kind,entry.filename);guard fm.createFile(atPath:url.path,contents:nil,attributes:[.posixPermissions:0o600]) else {throw BackupError.unsafe}
                let output=try FileHandle(forWritingTo:url);defer{try? output.close()}
                guard try transfer(input,bytes:entry.bytes,to:output)==entry.sha256 else {throw BackupError.invalid}
                try output.synchronize()
            }
            guard (try input.read(upToCount:1) ?? Data()).isEmpty else {throw BackupError.invalid}
            // Do not decode full bitmaps during recovery. Verify real embedded geometry before preview.
            for book in manifest.books {
                for page in book.pages {
                    try Task.checkCancellation()
                    let url=source(stage,.image,page.imageFilename)
                    guard let image=CGImageSourceCreateWithURL(url as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary),
                          CGImageSourceGetCount(image)==1,
                          let kind=CGImageSourceGetType(image) as String?, ["public.jpeg","public.png"].contains(kind),
                          let properties=CGImageSourceCopyPropertiesAtIndex(image,0,[kCGImageSourceShouldCache:false] as CFDictionary) as? [CFString:Any],
                          let width=properties[kCGImagePropertyPixelWidth] as? Int, let height=properties[kCGImagePropertyPixelHeight] as? Int,
                          width==page.pixelWidth,height==page.pixelHeight,
                          (properties[kCGImagePropertyOrientation] as? Int ?? 1)==1 else {throw BackupError.invalid}
                }
            }
            try Task.checkCancellation()
            try JSONEncoder().encode(manifest).write(to:stage.appendingPathComponent("manifest.json"),options:.atomic)
            return Recovery(manifest:manifest,directory:stage)
        }catch{try? fm.removeItem(at:stage);throw error}
    }
}
