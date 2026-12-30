import SwiftUI

/// Parent-owned page management. Normal reading navigation remains one tap.
struct PageDirectoryView: View {
    @ObservedObject var library: LibraryStore
    let bookID: UUID
    let theme: AppTheme
    let onTurn: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var deletion: BookPage?
    @State private var showDelete = false
    @State private var filter = PageDirectoryFilter.all
    private var bookmarksOnly:Bool { filter == .bookmarks }
    @State private var error: String?
    private var book: Book? { library.book(id:bookID) }
    var body: some View {
        NavigationStack {
            List {
                if let book {
                    Section {
                        Picker("显示书页",selection:$filter) {
                            Text("全部书页").tag(PageDirectoryFilter.all)
                            Text("只看书签").tag(PageDirectoryFilter.bookmarks)
                        }.pickerStyle(.segmented).tint(theme.accent).accessibilityIdentifier("directory.filter")
                        Text("显示 \(filter.indices(in:book).count) 页").font(.caption)
                            .foregroundStyle(.secondary).accessibilityIdentifier("directory.visibleCount")
                    }
                    ForEach(filter.indices(in:book).map { (index:$0,page:book.pages[$0]) },id:\.page.id) { index,page in
                        HStack(spacing:12) {
                            Button { onTurn(index); dismiss() } label: {
                                HStack(spacing:12) {
                                    PageThumbnail(url:library.imageURL(for:page)).frame(width:56,height:70)
                                    VStack(alignment:.leading,spacing:4) {
                                        Text("第 \(index+1) 页").font(.headline)
                                        Text(page.recognitionState == .ready ? String(page.text.prefix(42)) : "待识别").font(.caption).lineLimit(2).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if index == book.currentPageIndex { Image(systemName:"checkmark.circle.fill").foregroundStyle(theme.accent) }
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityIdentifier("directory.page.\(index+1)")
                            Button { perform { try library.toggleBookmark(bookID:bookID,pageID:page.id) } } label: {
                                Image(systemName:(book.bookmarkedPageIDs ?? []).contains(page.id) ? "bookmark.fill" : "bookmark")
                                    .frame(width:44,height:44).foregroundStyle(theme.accent)
                            }.buttonStyle(.borderless).accessibilityLabel((book.bookmarkedPageIDs ?? []).contains(page.id) ? "移除书签" : "添加书签")
                                .accessibilityIdentifier("directory.bookmark.\(index+1)")
                            Button(role:.destructive) { deletion=page; showDelete=true } label: {
                                Image(systemName:"trash").frame(width:44,height:44)
                            }.buttonStyle(.borderless).disabled(book.pages.count<=1).accessibilityLabel("删除第 \(index+1) 页")
                        }
                    }.onMove { offsets,destination in
                        guard !bookmarksOnly else {return}
                        let expected=book.pages.map(\.id)
                        var next=expected; next.move(fromOffsets:offsets,toOffset:destination)
                        perform {try library.reorderPages(bookID:bookID,expected:expected,ordered:next)}
                    }.moveDisabled(bookmarksOnly)
                }
            }
            .scrollContentBackground(.hidden).background(theme.surface)
            .navigationTitle("书页与书签").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.navigationBarLeading) { EditButton().disabled(bookmarksOnly) }
                ToolbarItem(placement:.confirmationAction) {Button("完成"){dismiss()}}
            }
            .alert("删除这张书页？",isPresented:$showDelete) {
                Button("取消",role:.cancel){deletion=nil}
                Button("删除书页",role:.destructive){if let page=deletion{perform{try library.deletePage(bookID:bookID,expected:page)}};deletion=nil}
            } message:{Text("将删除这张页面图片及本页校对结果。原 PDF 文件不会删除。此操作不可撤销。")}
            .alert("没有保存变更",isPresented:Binding(get:{error != nil},set:{if !$0{error=nil}})) {
                Button("好",role:.cancel){error=nil}
            } message:{Text(error ?? "")}
        }
    }
    private func perform(_ action: () throws -> Void) { do {try action()} catch {self.error=error.localizedDescription} }
}
