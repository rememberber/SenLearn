import SwiftUI
import UniformTypeIdentifiers

struct LibraryBackupView: View {
    @ObservedObject var library: LibraryStore
    let theme: AppTheme
    @Environment(\.dismiss) private var dismiss
    @State private var task: Task<Void, Never>?
    @State private var exported: LibraryStore.BackupExport?
    @State private var preview: LibraryStore.BackupPreview?
    @State private var picking = false
    @State private var confirming = false
    @State private var message: String?
    @State private var working = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Label("让每一本书都安心留下来", systemImage: "books.vertical")
                        .font(.title2.weight(.semibold))
                    Text("创建带 SHA-256 完整性校验的本地书架备份。文件包含教材、校对、主动收藏的词卡与贴纸，未加密，请妥善保存，仅在你明确选择保存位置后才离开应用。")
                        .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    Button("创建完整备份") { startExport() }
                        .buttonStyle(SoftButtonStyle(theme: theme)).disabled(working)
                        .accessibilityIdentifier("backup.create")
                    if let exported {
                        Text("备份已完成 · \(exported.manifest.books.count) 本书 · \(exported.manifest.files.count) 个文件")
                        Text("学习收藏 · \(exported.manifest.learning?.cards.count ?? 0) 张词卡 · \(exported.manifest.learning?.keepsakes.count ?? 0) 张贴纸").font(.caption)
                        ShareLink(item: exported.file) { Label("存储到文件或共享…", systemImage: "square.and.arrow.up") }
                            .buttonStyle(SoftButtonStyle(theme: theme))
                            .accessibilityIdentifier("backup.share")
                    }
                    Divider()
                    Text("从备份恢复").font(.headline)
                    Text("先校验，再预览；确认后全部作为新副本导入。原书架、原有文件和本机词卡、喜欢、复习记录不会被覆盖；只补充缺少的学习收藏。").font(.subheadline)
                    Button("选择备份文件") {
                        clearPreview()
                        picking = true
                    }.buttonStyle(SoftButtonStyle(theme: theme)).disabled(working)
                        .accessibilityIdentifier("backup.pick")
                    if let preview {
                        Text("校验通过 · \(preview.recovery.manifest.books.count) 本书 · \(preview.recovery.manifest.files.count) 个文件")
                            .font(.headline).accessibilityIdentifier("backup.verified")
                        Text("学习收藏 · \(preview.recovery.manifest.learning?.cards.count ?? 0) 张词卡 · \(preview.recovery.manifest.learning?.keepsakes.count ?? 0) 张贴纸").font(.caption)
                        Text(preview.recovery.manifest.createdAt.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                        ForEach(Array(preview.recovery.manifest.books.prefix(20))) { book in
                            Label("\(book.title) · \(book.pages.count) 页", systemImage: "book.closed").font(.subheadline)
                        }
                        if preview.recovery.manifest.books.count > 20 { Text("其余书本也将一并恢复。").font(.caption) }
                        HStack {
                            Button("恢复为新副本") { confirming = true }
                                .buttonStyle(SoftButtonStyle(theme: theme))
                                .disabled(working || (preview.recovery.manifest.books.isEmpty && (preview.recovery.manifest.learning?.isEmpty ?? true)))
                                .accessibilityIdentifier("backup.restoreCopies")
                            Button("取消预览") { clearPreview() }.disabled(working)
                        }
                    }
                    if working {
                        ProgressView("正在处理备份…")
                        Button("取消处理") { task?.cancel() }.buttonStyle(SoftButtonStyle(theme: theme))
                    }
                    if let message { Text(message).font(.footnote).accessibilityIdentifier("backup.status") }
                }.padding(24).frame(maxWidth: 720).frame(maxWidth: .infinity, alignment: .center)
            }
            .background(theme.background)
            .foregroundStyle(theme.ink)
            .navigationTitle("书架备份")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.disabled(working) } }
        }
        .tint(theme.accent)
        .preferredColorScheme(theme == .night ? .dark : .light)
        .interactiveDismissDisabled(working)
        .fileImporter(isPresented: $picking, allowedContentTypes: [UTType(exportedAs: "com.rememberber.senlearn.backup", conformingTo: .data)]) { result in
            switch result {
            case .success(let url): startPreview(url)
            case .failure(let error): message = error.localizedDescription
            }
        }
        .confirmationDialog("恢复为新副本？", isPresented: $confirming, titleVisibility: .visible) {
            Button("确认新增副本") { restore() }
            Button("取消", role: .cancel) {}
        } message: { Text("不会替换现有书架和收藏。请确保设备有足够的存储空间。") }
        .onDisappear {
            // The explicit Done action dismisses only when the operation has ended.
            task?.cancel()
            if let exported { library.discardBackup(exported) }
            clearPreview()
        }
    }

    private func clearPreview() {
        if let preview { library.discardBackup(preview) }
        preview = nil
    }
    private func startExport() {
        if let exported { library.discardBackup(exported) }
        exported = nil; message = nil; working = true
        task = Task { @MainActor in
            defer { working = false; task = nil }
            do { exported = try await library.createBackup() }
            catch is CancellationError { message = "已取消，书架未改变。" }
            catch { message = error.localizedDescription }
        }
    }
    private func startPreview(_ url: URL) {
        clearPreview(); message = nil; working = true
        task = Task { @MainActor in
            defer { working = false; task = nil }
            do { preview = try await library.previewBackup(url) }
            catch is CancellationError { message = "已取消，书架未改变。" }
            catch { message = error.localizedDescription }
        }
    }
    private func restore() {
        guard let preview else { return }
        working = true; message = nil
        task = Task { @MainActor in
            defer { working = false; task = nil }
            do {
                let ids = try library.restoreAsCopies(preview)
                self.preview = nil
                message = "已恢复 \(ids.count) 本书的新副本及缺少的学习收藏。原有书架与收藏已保留。"
            } catch {
                clearPreview()
                message = error.localizedDescription
            }
        }
    }
}
