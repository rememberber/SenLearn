import SwiftUI

struct ReaderView: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var appearance: AppearanceSettings
    @ObservedObject var speech: SpeechPlayer
    let bookID: UUID
    let onBack: () -> Void
    let onSettings: () -> Void
    let onAppend: () -> Void
    @State private var selectedID: UUID?
    @State private var candidates: [RecognizedWord] = []
    @State private var lastSpokenText = ""
    @State private var recognizing = false
    @State private var recognitionGeneration = UUID()
    @State private var showingCorrections = false
    @State private var showingParentTools = false
    @State private var parentAction: ParentAction?
    private enum ParentAction { case append, correction, text, directory, pages, rotate, retry }
    @State private var showingPages = false
    @State private var reading: ReadingSequence?
    @State private var readingMessage: String?
    @State private var highlightedLine: UUID?
    @State private var showExplore = true
    @State private var rotatingPage: BookPage?
    @State private var showingText = false
    @State private var confirmingRetry = false
    @State private var hunt: WordHuntSession?
    @State private var huntMessage = "先听声音，再点书页上的词。"
    @State private var showingHuntReward = false
    @State private var rewardNote = ""
    @State private var vocabularyCapture:VocabularyCapture?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let recognizer = TextRecognizer()

    private var theme: AppTheme { appearance.theme }
    private var book: Book? { library.book(id: bookID) }
    private var page: BookPage? {
        guard let book, book.pages.indices.contains(book.currentPageIndex) else { return nil }
        return book.pages[book.currentPageIndex]
    }
    private var word: RecognizedWord? { page?.lines.flatMap(\.words).first { $0.id == selectedID } }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                header(wide: geometry.size.width > 760 && !dynamicTypeSize.isAccessibilitySize)
                if let book, let page {
                    HStack(spacing: 18) {
                        if appearance.parentPanel && geometry.size.width > 760 && !dynamicTypeSize.isAccessibilitySize {
                            thumbnails(book: book).frame(width: 104)
                        }
                        ZStack(alignment: .top) {
                            WordPageCanvas(page: page, imageURL: library.imageURL(for: page), selectedID: selectedID, selectedLineID: highlightedLine,
                                           color: UIColor(theme.accent), reduceMotion: appearance.reduceMotion,
                                           choosingAnswer: hunt != nil, onCandidates: choose)
                                .accessibilityLabel("第 \(book.currentPageIndex + 1) 页，双指缩放书页")
                            if recognizing {
                                Label { Text("正在识别第 \(book.currentPageIndex + 1) 页") } icon: { ProgressView().tint(theme.accent) }
                                    .font(.subheadline).padding(12).background(theme.surface, in: Capsule()).padding(.top, 12)
                            }
                        }
                        if geometry.size.width > 1000 && showExplore && !dynamicTypeSize.isAccessibilitySize {
                            ScrollView { huntPanel(compact: false) }.frame(width: 250)
                        }
                    }.padding(.horizontal, geometry.size.width > 760 ? 26 : 12).padding(.top, 14)
                    if page.recognitionState == .failed {
                        HStack {
                            Label(page.recognitionError ?? "没有识别到文字，请尝试更清晰的页面。", systemImage: "text.magnifyingglass")
                                .font(.footnote).lineLimit(2)
                            Button("重试") { retryRecognition() }.font(.subheadline.bold())
                        }.padding(12).foregroundStyle(theme.ink)
                    }
                    if !candidates.isEmpty { candidateChooser }
                    if (geometry.size.width <= 1000 || dynamicTypeSize.isAccessibilitySize) && showExplore {
                        huntPanel(compact: true).padding(.horizontal, 12).padding(.top, 8)
                    }
                    playbackDock(page: page, book: book, narrow: geometry.size.width < 600 || dynamicTypeSize.isAccessibilitySize)
                } else {
                    ContentUnavailableView("没有找到这本书", systemImage: "book.closed", description: Text("请返回书架重新打开。"))
                }
            }
        }
        .foregroundStyle(theme.ink)
        .onAppear { if dynamicTypeSize.isAccessibilitySize { showExplore = false } }
        .onChange(of:dynamicTypeSize) { _, size in if size.isAccessibilitySize { showExplore = false } }
        .task(id: page?.imageFilename) { await recognizeCurrentPage() }
        .onChange(of: page?.imageFilename) { _, _ in
            if let reading, reading.pageID == page?.id {
                selectedID=nil; candidates=[]; highlightedLine=nil
                resumeReadingAfterPageChange()
            } else { stopReading(); exitHunt(); selectedID=nil; candidates=[]; lastSpokenText="" }
        }
        .onChange(of: page?.lines) { _, _ in
            if hunt != nil { exitHunt() }
            if let reading, reading.pageID == page?.id {
                if reading.waiting { resumeReadingAfterPageChange() } else { stopReading() }
            }
        }
        .onChange(of: page?.recognitionState) { _, state in
            if reading?.waiting == true && state == .failed {
                stopReading(); readingMessage="下一页没有识别到文字，可重新识别后再听。"
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { stopReading(); speech.stop(); hunt?.beginListening() }
        }
        .onChange(of: speech.isSpeaking) { _, speaking in
            if !speaking, let submitted=reading, !submitted.waiting {
                Task { @MainActor in
                    await Task.yield()
                    if let active=reading, active.matches(submitted), !speech.isSpeaking {
                        reading=nil; highlightedLine=nil
                    }
                }
            }
        }
        .onChange(of: speech.statusMessage) { _, status in
            if reading != nil, status != nil, !speech.isSpeaking { reading=nil; highlightedLine=nil }
            if hunt?.phase == .listening, status != nil, !speech.isSpeaking {
                huntMessage = "声音暂不可用，点「再听一次」试试。"
            }
        }
        .onDisappear { stopReading(); speech.stop() }
        .sheet(isPresented: $showingParentTools, onDismiss: applyParentAction) {
            parentToolsSheet
        }
        .sheet(isPresented: $showingCorrections) {
            if let page { CorrectionView(page: page, imageURL: library.imageURL(for: page), theme: theme) { updated in
                do {
                    try library.updatePage(updated, in: bookID, expected: page)
                    speech.stop(); selectedID = nil; lastSpokenText = ""
                    return true
                } catch { library.errorMessage = error.localizedDescription; return false }
            } }
        }
        .sheet(item: $rotatingPage) { original in
            PageRotationView(imageURL: library.imageURL(for: original), theme: theme) { replacement in
                try library.replacePageImage(replacement, for: original, in: bookID)
            }
        }
        .sheet(isPresented: $showingText) { textSheet }
        .sheet(isPresented: $showingPages) {
            PageDirectoryView(library:library,bookID:bookID,theme:theme,onTurn:turn)
        }
        .sheet(item:$vocabularyCapture){capture in
            VocabularyCaptureView(library:library,speech:speech,capture:capture,theme:theme)
        }
        .sheet(isPresented: $showingHuntReward, onDismiss: exitHunt) {
            if let hunt {
                WordHuntRewardView(session: hunt, theme: theme, note: rewardNote, speech: speech) {
                    showingHuntReward = false
                }
            }
        }
        .alert("重新识别这一页？", isPresented: $confirmingRetry) {
            Button("取消", role: .cancel) {}
            Button("重新识别", role: .destructive) { retryRecognition() }
        } message: { Text("这会替换本页的识别结果和已校对文字，原始书页保持不变。") }
    }

    /// VoiceOver announces the actual current page orientation and OCR state,
    /// without changing the visible page counter or relying on test-only state.
    private var pageAccessibilityState:String {
        guard let page else {return "未找到书页"}
        let orientation=page.pixelWidth >= page.pixelHeight ? "横向书页":"纵向书页"
        let state:String
        switch page.recognitionState {
        case .ready:state="已识别"
        case .pending:state="待识别"
        case .failed:state="识别未完成"
        }
        return orientation+"，"+state
    }

    private func header(wide: Bool) -> some View {
        HStack(spacing: wide ? 20 : 8) {
            if wide { LeafBrand(theme: theme); Divider().frame(height: 28) }
            Button(action: onBack) {
                if dynamicTypeSize.isAccessibilitySize {
                    Image(systemName:"chevron.left").frame(width:44,height:48)
                } else {
                    Label(wide ? "返回书架" : "书架", systemImage: "chevron.left")
                        .font(.system(.body, design: .rounded, weight: .medium)).frame(minHeight: 48)
                }
            }.accessibilityLabel(dynamicTypeSize.isAccessibilitySize ? "返回书架" : (wide ? "返回书架" : "书架")).accessibilityIdentifier("reader.back")
            Spacer(minLength: 4)
            VStack(spacing: 3) {
                Text(book?.title ?? "阅读").font(.system(wide ? .title3 : .subheadline, design: .serif, weight: .semibold)).lineLimit(1)
                if let book {
                    Text("\(book.currentPageIndex + 1) / \(book.pages.count)").font(.caption).foregroundStyle(theme.ink.opacity(0.6))
                        .accessibilityIdentifier("reader.pageCounter")
                        .accessibilityValue(pageAccessibilityState)
                }
            }
            Spacer(minLength: 4)
            if wide || dynamicTypeSize.isAccessibilitySize {
                Button { showExplore.toggle() } label: {
                    if dynamicTypeSize.isAccessibilitySize { Image(systemName:"leaf").frame(width:44,height:48) }
                    else { Label(showExplore ? "收起探索" : "探索", systemImage: "leaf").font(.subheadline.bold())
                        .padding(.horizontal, 12).padding(.vertical, 10).background(theme.softAccent, in: Capsule()) }
                }.buttonStyle(.plain).accessibilityLabel(showExplore ? "收起探索" : "探索").accessibilityIdentifier("reader.explore")
            }
            Button {
                parentAction = nil
                showingParentTools = true
            } label: {
                Image(systemName: "ellipsis").font(.title3).frame(width: 44, height: 48).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("家长辅助").accessibilityIdentifier("reader.more")
            RoundTool(title: "设置", symbol: "slider.horizontal.3", theme: theme, action: onSettings)
                .accessibilityIdentifier("reader.settings")
        }.padding(.horizontal, wide ? 26 : 14).padding(.vertical, 8)
            .background(theme.surface)
            .overlay(alignment: .bottom) { Rectangle().fill(theme.accent.opacity(0.08)).frame(height: 1) }
    }

    private var parentToolsSheet: some View {
        NavigationStack {
            List {
                Button("继续添加书页", systemImage: "plus.rectangle.on.rectangle") { selectParentAction(.append) }
                Button("检查文字", systemImage: "text.badge.checkmark") { selectParentAction(.correction) }
                    .disabled(page?.lines.isEmpty != false || recognizing).accessibilityIdentifier("reader.correction")
                Button("文字列表", systemImage: "text.alignleft") { selectParentAction(.text) }
                    .disabled(page?.lines.isEmpty != false)
                Button("书页与书签", systemImage:"bookmark") { selectParentAction(.pages) }
                Button(appearance.parentPanel ? "收起页目录" : "显示页目录", systemImage: "sidebar.left") { selectParentAction(.directory) }
                Button("旋转书页", systemImage: "rotate.right") { selectParentAction(.rotate) }
                    .disabled(recognizing || page == nil).accessibilityIdentifier("reader.rotate")
                Button("重新识别本页", systemImage: "arrow.clockwise") { selectParentAction(.retry) }
                    .disabled(recognizing)
            }
            .foregroundStyle(theme.ink)
            .scrollContentBackground(.hidden)
            .background(theme.surface)
            .navigationTitle("家长辅助").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showingParentTools = false } } }
        }.presentationDetents([.medium, .large])
    }

    private func selectParentAction(_ action: ParentAction) {
        parentAction = action
        showingParentTools = false
    }

    private func applyParentAction() {
        guard let action = parentAction else { return }
        parentAction = nil
        stopReading()
        switch action {
        case .append: exitHunt(); onAppend()
        case .correction: exitHunt(); showingCorrections = true
        case .text: exitHunt(); showingText = true
        case .directory: appearance.parentPanel.toggle()
        case .pages: exitHunt(); showingPages = true
        case .rotate: exitHunt(); rotatingPage = page
        case .retry: confirmingRetry = true
        }
    }

    private func thumbnails(book: Book) -> some View {
        ScrollView {
            LazyVStack(spacing: 18) {
                Text("页 目 录").font(.caption).foregroundStyle(theme.ink.opacity(0.5)).padding(.top, 12)
                ForEach(Array(book.pages.enumerated()), id: \.element.id) { index, item in
                    Button { turn(to: index) } label: {
                        VStack(spacing: 7) {
                            PageThumbnail(url: library.imageURL(for: item)).padding(5)
                                .frame(width: 96, height: 112).background(.white, in: RoundedRectangle(cornerRadius: 9))
                                .overlay(RoundedRectangle(cornerRadius: 9).stroke(index == book.currentPageIndex ? theme.accent : theme.accent.opacity(0.1), lineWidth: index == book.currentPageIndex ? 2 : 1))
                            HStack(spacing:4) {
                                Text("\(index + 1)").font(.caption.weight(index == book.currentPageIndex ? .bold : .regular))
                                if (book.bookmarkedPageIDs ?? []).contains(item.id) {Image(systemName:"bookmark.fill").font(.caption2).foregroundStyle(theme.accent)}
                            }
                        }
                    }.buttonStyle(.plain).accessibilityLabel("第 \(index + 1) 页")
                }
                Button(action: onAppend) { Image(systemName: "plus").frame(width: 80, height: 44) }
                    .buttonStyle(.bordered).accessibilityLabel("继续添加书页")
            }
        }.scrollIndicators(.hidden)
    }

    private var candidateChooser: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(hunt == nil ? "你想听哪个词？" : "你想选哪个词？").font(.caption).foregroundStyle(theme.ink.opacity(0.7))
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(candidates) { candidate in
                        Button(candidate.text) { select(candidate) }.buttonStyle(SoftButtonStyle(theme: theme))
                    }
                    Button("收起") { candidates = [] }.frame(minWidth: 44, minHeight: 44)
                }
            }
        }.padding(.horizontal, 26).padding(.top, 8)
    }

    private func playbackDock(page: BookPage, book: Book, narrow: Bool) -> some View {
        VStack(spacing: narrow ? 10 : 12) {
            HStack(spacing: 12) {
                Image(systemName: "hand.tap").foregroundStyle(theme.accent)
                if hunt?.phase == .listening {
                    Text("听一听，找一找").font(.subheadline).accessibilityIdentifier("hunt.prompt")
                } else if reading != nil {
                    Text(reading?.waiting == true ? "正在准备下一页" : "跟着声音读").font(.subheadline).accessibilityIdentifier("reader.reading")
                } else if let word {
                    Text(word.text).font(.system(narrow ? .title3 : .title2, design: .serif, weight: .semibold)).lineLimit(1)
                        .accessibilityIdentifier("reader.selectedWord")
                } else {
                    Text(recognizing ? "书页马上准备好" : "点一点文字，听听怎么读")
                        .font(narrow ? .caption : .subheadline).foregroundStyle(theme.ink.opacity(0.65))
                }
                if let word, hunt == nil, reading == nil {
                    Button {
                        if let capture=library.vocabularyCapture(bookID:bookID,pageID:page.id,wordID:word.id) {
                            speech.stop();vocabularyCapture=capture
                        }
                    } label: {
                        Image(systemName:"leaf").frame(width:44,height:44).contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(theme.accent)
                        .disabled(!library.learningAvailable).accessibilityLabel("收藏词语或短语")
                        .accessibilityIdentifier("reader.captureVocabulary")
                }
                Spacer(minLength: 4)
                if speech.isSpeaking {
                    Button { speech.togglePause() } label: {
                        Image(systemName: speech.isPaused ? "play.fill" : "pause.fill").frame(width: 44, height: 44)
                    }.accessibilityLabel(speech.isPaused ? "继续播放" : "暂停")
                    Button { stopReading(); speech.stop() } label: { Image(systemName: "stop.fill").frame(width: 44, height: 44) }
                        .accessibilityLabel("停止")
                } else {
                    Menu {
                        ForEach([0.5, 0.7, 0.8, 1.0, 1.2], id: \.self) { value in
                            Button(String(format: "%.1f×", value)) { speech.rate = value }
                        }
                    } label: {
                        Text(String(format: "%.1f×", speech.rate)).font(.subheadline.bold()).frame(minWidth: 50, minHeight: 44)
                    }.accessibilityLabel("语速")
                }
            }.frame(minHeight: 34)
            adaptiveDockRow(spacing:narrow ? 8 : 16) {
                actionButton("听单词", symbol: "speaker.wave.2.fill", color: theme.accent, ink: theme.onAccent,
                             enabled: word != nil || hunt?.phase == .listening, narrow: narrow) {
                    if hunt?.phase == .listening { playHuntPrompt() } else if let word { speak(word.text) }
                }
                    .accessibilityIdentifier("reader.word")
                actionButton("听整句", symbol: "text.bubble", color: theme == .night ? theme.softAccent : Color(red: 0.74, green: 0.85, blue: 0.89),
                             ink: theme == .night ? theme.ink : Color(red: 0.14, green: 0.25, blue: 0.28), enabled: word != nil && hunt == nil, narrow: narrow) {
                    if let word { speak(TextRecognizer.sentence(containing: word.id, in: page.lines)) }
                }.accessibilityIdentifier("reader.sentence")
                actionButton("再听一次", symbol: "arrow.counterclockwise", color: theme == .night ? theme.surface : Color(red: 0.96, green: 0.83, blue: 0.50),
                             ink: theme == .night ? theme.ink : Color(red: 0.27, green: 0.21, blue: 0.12), enabled: !lastSpokenText.isEmpty || hunt != nil, narrow: narrow) {
                    if hunt?.phase == .listening { playHuntPrompt() }
                    else if let hunt { speak(hunt.target.text) }
                    else { speak(lastSpokenText) }
                }.accessibilityIdentifier("reader.replay")
            }
            adaptiveDockRow(spacing:narrow ? 5 : 14) {
                Button { turn(to: book.currentPageIndex - 1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                    .disabled(book.currentPageIndex == 0).accessibilityLabel("上一页").accessibilityIdentifier("reader.previous")
                Text("\(book.currentPageIndex + 1) / \(book.pages.count)").font(.subheadline).monospacedDigit()
                Button { turn(to: book.currentPageIndex + 1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                    .disabled(book.currentPageIndex + 1 >= book.pages.count).accessibilityLabel("下一页").accessibilityIdentifier("reader.next")
                Spacer()
                Button { startReading(continuous:false) } label: { Label("听整页", systemImage: "play.circle").font(.subheadline).frame(minHeight: 44) }
                    .disabled(hunt != nil || page.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button { if reading != nil {stopReading()} else {startReading(continuous:true)} } label: {
                    Image(systemName: reading != nil ? "stop.circle" : "books.vertical").frame(width:44,height:44)
                }.disabled(hunt != nil || (reading == nil && page.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty))
                    .accessibilityLabel(reading != nil ? "停止连续朗读" : "连续朗读").accessibilityIdentifier("reader.continuous")
                Button {stopReading(); exitHunt(); showingPages=true} label: {
                    Image(systemName:(book.bookmarkedPageIDs ?? []).contains(page.id) ? "bookmark.fill" : "list.bullet").frame(width:44,height:44)
                }.accessibilityLabel("书页与书签").accessibilityIdentifier("reader.directory")
            }.foregroundStyle(theme.accent)
            if let readingMessage { Text(readingMessage).font(.caption).foregroundStyle(theme.ink.opacity(0.7)) }
            if let status = speech.statusMessage {
                Text(status).font(.caption).foregroundStyle(theme.ink.opacity(0.7)).accessibilityIdentifier("reader.speechStatus")
            }
        }
        .padding(.horizontal, narrow ? 18 : 28).padding(.top, narrow ? 8 : 12).padding(.bottom, 4)
        .frame(maxWidth: 1000).frame(maxWidth: .infinity)
    }

    @ViewBuilder private func adaptiveDockRow<Content:View>(spacing:CGFloat,@ViewBuilder content:()->Content)->some View {
        if dynamicTypeSize.isAccessibilitySize {
            ScrollView(.horizontal) { HStack(spacing:spacing,content:content).fixedSize(horizontal:true,vertical:false) }
        } else { HStack(spacing:spacing,content:content) }
    }

    private func actionButton(_ title: String, symbol: String, color: Color, ink: Color, enabled: Bool,
                              narrow: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: narrow ? 6 : 14) {
                Image(systemName: symbol).font(.system(size: narrow ? 18 : 26, weight: .medium))
                Text(title).font(.system(narrow ? .subheadline : .title3, design: .rounded, weight: .bold))
            }.frame(maxWidth: .infinity, minHeight: narrow ? 58 : 72)
                .foregroundStyle(ink).background(color.opacity(enabled ? 1 : 0.45), in: RoundedRectangle(cornerRadius: 24))
        }.buttonStyle(.plain).disabled(!enabled)
    }

    private var textSheet: some View {
        NavigationStack {
            List {
                Section { Text("点击一行听读。校对过的文字在这里也可以朗读。").font(.subheadline).foregroundStyle(.secondary) }
                ForEach(page?.lines ?? []) { line in
                    Button { speak(line.text) } label: {
                        HStack { Text(line.text).foregroundStyle(.primary); Spacer(); Image(systemName: "speaker.wave.2") }.padding(.vertical, 8)
                    }
                }
            }.navigationTitle("本页文字").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showingText = false } } }
        }
    }

    private func choose(_ words: [RecognizedWord]) {
        if reading != nil {stopReading()}
        if words.count == 1, let word = words.first { select(word) }
        else { speech.stop(); candidates = words }
    }

    private func select(_ word: RecognizedWord) {
        if hunt != nil {
            candidates = []
            switch hunt?.answer(word) {
            case .needsAudio: huntMessage = "先听完声音，再找找看；也可以重听。"
            case .tryAgain: huntMessage = "再听一次，或者看看提示。"
            case .found:
                speech.stop(); selectedID = word.id
                huntMessage = hunt?.usedHint == true ? "跟着提示，你找到它啦。" : "你自己找到了这个词！"
            default: break
            }
            return
        }
        selectedID = word.id; candidates = []; speak(word.text)
    }
    private func speak(_ text: String) { if reading != nil {stopReading()}; lastSpokenText = text; speech.speak(text) }

    private func stopReading() {
        if reading != nil {speech.stop()}
        reading=nil; highlightedLine=nil; readingMessage=nil
    }

    private func startReading(continuous: Bool) {
        guard let page, page.recognitionState == .ready else {return}
        stopReading(); exitHunt(); selectedID=nil; candidates=[]
        reading=ReadingSequence(pageID:page.id,continuous:continuous)
        continueReading()
    }

    private func resumeReadingAfterPageChange() {
        // Page identity and lines can change in the same SwiftUI transaction. Wait
        // until all change observers finish; only the still-waiting run may resume.
        Task { @MainActor in
            await Task.yield()
            if reading?.waiting == true, reading?.pageID == page?.id {continueReading()}
        }
    }

    private func continueReading() {
        guard var run=reading, let page, page.id==run.pageID, let book else {return}
        if page.recognitionState == .pending {run.waiting=true;reading=run;return}
        guard page.recognitionState == .ready else {stopReading();return}
        let lines=page.lines.filter{!$0.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty}
        guard lines.indices.contains(run.lineIndex) else {
            if run.continuous && book.pages.indices.contains(book.currentPageIndex+1) {
                let next=book.currentPageIndex+1
                run.pageID=book.pages[next].id;run.lineIndex=0;run.waiting=true;reading=run;highlightedLine=nil
                do {try library.setReadingPosition(bookID:bookID,index:next)}
                catch {stopReading();library.errorMessage=error.localizedDescription}
            } else {stopReading();readingMessage="这一段读完啦。"}
            return
        }
        run.waiting=false;reading=run
        let line=lines[run.lineIndex]
        highlightedLine=line.id;lastSpokenText=line.text
        speech.speak(line.text) {
            guard let active=reading,active.matches(run), highlightedLine==line.id else {return}
            reading?.lineIndex += 1
            continueReading()
        }
    }

    private func turn(to index: Int) {
        guard let book, book.pages.indices.contains(index) else { return }
        stopReading(); exitHunt()
        do { try library.setReadingPosition(bookID: bookID, index: index) }
        catch { library.errorMessage = error.localizedDescription }
    }

    private func retryRecognition() {
        guard var page else { return }
        stopReading(); exitHunt()
        page.recognitionState = .pending; page.recognitionError = nil; page.recognitionSource = nil
        page.lines = []; selectedID = nil; lastSpokenText = ""; speech.stop()
        do {
            try library.updatePage(page, in: bookID)
            Task { await recognizeCurrentPage() }
        } catch { library.errorMessage = error.localizedDescription }
    }

    private func huntPanel(compact: Bool) -> some View {
        WordHuntPanel(session: hunt, availableCount: page.map { WordHuntSession.eligibleWords(on: $0).count } ?? 0,
                      stickerCount: library.learning.keepsakes.count, message: huntMessage, theme: theme,
                      compact: compact, reduceMotion: appearance.reduceMotion,
                      onStart: startHunt, onReplay: playHuntPrompt, onHint: {
            guard hunt?.phase == .listening else { return }
            hunt?.requestHint(); selectedID = hunt?.target.id
            huntMessage = "小树帮你圈出来了，点点看。"
        }, onNext: {
            guard hunt?.phase == .found else { return }
            speech.stop(); hunt?.advance(); selectedID = nil
            if let hunt, hunt.phase == .complete {
                do {
                    let isNew = try library.collectKeepsake(session:hunt,bookID:bookID)
                    rewardNote = isNew ? "小贴纸已留在这台设备。阅读森林共有 \(library.learning.keepsakes.count) 张贴纸。" : "这一页的小贴纸已经在阅读森林里了。又一次探索，也值得开心。"
                } catch { rewardNote = error.localizedDescription }
                showingHuntReward = true
            } else { playHuntPrompt() }
        }, onExit: exitHunt)
    }

    private func startHunt() {
        guard let page, let session = WordHuntSession(page: page) else { return }
        stopReading(); speech.stop(); selectedID = nil; candidates = []; lastSpokenText = ""
        hunt = session
        playHuntPrompt()
    }

    private func playHuntPrompt() {
        guard let current = hunt, current.phase == .listening else { return }
        hunt?.beginListening()
        huntMessage = "先听声音，再点书页上的词。"
        speech.speak(WordHuntSession.normalized(current.target.text)) {
            guard hunt?.id == current.id, hunt?.index == current.index,
                  hunt?.phase == .listening else { return }
            hunt?.finishedListening()
            huntMessage = "现在，在书页上找一找。"
        }
    }

    private func exitHunt() {
        speech.stop()
        if hunt != nil { selectedID = nil; lastSpokenText = ""; candidates = [] }
        hunt = nil
        showingHuntReward = false
    }

    private func recognizeCurrentPage() async {
        guard var current = page, current.recognitionState == .pending else { return }
        let expected = current
        let generation = UUID(); recognitionGeneration = generation; recognizing = true
        defer { if recognitionGeneration == generation { recognizing = false } }
        do {
            let lines = try await recognizer.recognize(imageURL: library.imageURL(for: current), rotation: current.recognitionRotation)
            try Task.checkCancellation()
            current.lines = lines
            current.recognitionState = lines.isEmpty ? .failed : .ready
            current.recognitionSource = lines.isEmpty ? nil : .vision
            current.recognitionError = lines.isEmpty ? "没有识别到文字，请重新拍摄清晰、平整的书页。" : nil
            guard recognitionGeneration == generation else { return }
            try library.updatePage(current, in: bookID, expected: expected)
        } catch is CancellationError {
            // Leave the page pending; returning to it starts a fresh recognition request.
        } catch {
            guard !Task.isCancelled, recognitionGeneration == generation, page == expected else { return }
            current.recognitionState = .failed; current.recognitionError = error.localizedDescription
            do { try library.updatePage(current, in: bookID, expected: expected) } catch { library.errorMessage = error.localizedDescription }
        }
    }
}
