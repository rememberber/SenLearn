import SwiftUI
import UniformTypeIdentifiers

struct BackupView: View {
    @ObservedObject var library: LibraryStore
    let theme: AppTheme
    @Environment(\.dismiss) private var dismiss
    @State private var operation: Task<Void, Never>?
    @State private var picking = false
    @State private var exportURL: URL?
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label("\(library.books.count) 份教材", systemImage: "books.vertical")
                    Label("\(library.collection.words.count) 个生词 · \(library.collection.stickers.count) 张贴纸", systemImage: "leaf")
                } header: { Text("本机资料") }
                Section {
                    Button("导出备份", systemImage: "square.and.arrow.up", action: export)
                        .accessibilityIdentifier("backup.export")
                } footer: {
                    Text("包含全部书页、原 PDF、识别与校对结果、阅读进度、贴纸和复习记录。备份未加密，请存放在可信位置。")
                }
                Section {
                    Button("从文件合并备份", systemImage: "square.and.arrow.down") { picking = true }
                        .accessibilityIdentifier("backup.restore")
                } footer: {
                    Text("选择森学导出的 .senlearn 文件。相同书籍、单词和贴纸保留本机版本，其他资料会添加到书架和阅读森林。")
                }
                if let message { Text(message) }
            }.disabled(operation != nil)
            .overlay {
                if let operation {
                    VStack(spacing: 16) {
                        ProgressView("正在处理资料…")
                        Button("取消") { operation.cancel() }
                    }.padding(30).background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius))
                }
            }
            .navigationTitle("备份与恢复")
            .toolbar { Button("完成") { dismiss() }.disabled(operation != nil) }
            .fileImporter(isPresented: $picking, allowedContentTypes: [UTType(exportedAs: "com.senlearn.backup")]) { result in
                run {
                    let count = try await library.restoreBackup(from: result.get())
                    message = "合并完成，新增 \(count) 份教材。已有资料保持不变。"
                }
            }
            .sheet(isPresented: Binding(get: { exportURL != nil }, set: { if !$0 { clearExport() } })) {
                if let exportURL {
                    BackupExporter(url: exportURL) { saved in
                        message = saved ? "备份已导出。" : nil
                        clearExport()
                    }
                }
            }
        }.tint(theme.accent).interactiveDismissDisabled(operation != nil)
            .onDisappear { operation?.cancel(); clearExport() }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        message = nil
        operation = Task { @MainActor in
            defer { operation = nil }
            do { try await action() }
            catch is CancellationError { message = "已取消。" }
            catch { message = error.localizedDescription }
        }
    }

    private func export() {
        run {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("森学备份.senlearn")
            do {
                try await library.exportBackup(to: url)
                try Task.checkCancellation()
                exportURL = url
            } catch {
                try? FileManager.default.removeItem(at: directory)
                throw error
            }
        }
    }

    private func clearExport() {
        if let exportURL { try? FileManager.default.removeItem(at: exportURL.deletingLastPathComponent()) }
        exportURL = nil
    }
}

private struct BackupExporter: UIViewControllerRepresentable {
    let url: URL
    let finish: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finish) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let finish: (Bool) -> Void
        init(_ finish: @escaping (Bool) -> Void) { self.finish = finish }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(false) }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { finish(!urls.isEmpty) }
    }
}
