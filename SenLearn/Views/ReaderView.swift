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
    @State private var lastReading: [ReadingSentence] = []
    @State private var sentences: [ReadingSentence] = []
    @State private var availableWords = 0
    @State private var showingDirectory = false
    @State private var showingForest = false
    @State private var immersive = false
    @State private var retryImage: String?
    @State private var attempt = 0
    @State private var recognizing = false
    @State private var recognitionGeneration = UUID()
    @State private var showingCorrections = false
    @State private var rotatingPage: BookPage?
    @State private var showingText = false
    @State private var confirmingRetry = false
    @State private var hunt: WordHuntSession?
    @State private var huntMessage = "先听声音，再点书页上的词。"
    @State private var showingHuntReward = false
    @State private var rewardNote = ""
    @Environment(\.scenePhase) private var scenePhase
    @State private var recognizer = TextRecognizer()

    private var theme: AppTheme { appearance.theme }
    private var book: Book? { library.book(id: bookID) }
    private var page: BookPage? {
        guard let book, book.pages.indices.contains(book.currentPageIndex) else { return nil }
        return book.pages[book.currentPageIndex]
    }
    private var word: RecognizedWord? { selectedID.flatMap { id in page?.lines.lazy.flatMap(\.words).first { $0.id == id } } }

    var body: some View {
        GeometryReader { geometry in
            let short = geometry.size.height < 540 && geometry.size.width > 570
            let wide = !short && geometry.size.width > 760
            VStack(spacing: 0) {
                if !immersive { header(wide: wide) }
                if let book, let page {
                    HStack(spacing: 18) {
                        if !immersive && appearance.parentPanel && wide {
                            thumbnails(book: book).frame(width: 104)
                        }
                        ZStack(alignment: .top) {
                            WordPageCanvas(page: page, imageURL: library.imageURL(for: page), selectedID: selectedID,
                                           highlights: speech.speakingSentence?.boxes ?? [],
                                           color: UIColor(theme.accent), reduceMotion: appearance.reduceMotion,
                                           choosingAnswer: hunt != nil, onCandidates: choose)
                                .accessibilityLabel("第 \(book.currentPageIndex + 1) 页，双指缩放书页")
                            if recognizing {
                                Label { Text("正在识别第 \(book.currentPageIndex + 1) 页") } icon: { ProgressView().tint(theme.accent) }
                                    .font(.subheadline).padding(12).background(theme.surface, in: Capsule()).padding(.top, 12)
                            }
                        }
                        if !immersive && short {
                            ScrollView {
                                huntPanel(compact: true)
                                playbackDock(page: page, book: book, narrow: true)
                            }.frame(width: min(360, geometry.size.width * 0.52))
                        } else if !immersive && geometry.size.width > 1000 {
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
                    if !immersive && !short && geometry.size.width <= 1000 {
                        huntPanel(compact: true).padding(.horizontal, 12).padding(.top, 8)
                    }
                    if immersive { focusControls(book) }
                    else if !short { playbackDock(page: page, book: book, narrow: geometry.size.width < 600) }
                } else {
                    ContentUnavailableView("没有找到这本书", systemImage: "book.closed", description: Text("请返回书架重新打开。"))
                }
            }
        }
        .foregroundStyle(theme.ink)
        .task(id: "\(page?.imageFilename ?? "")-\(attempt)-\(scenePhase == .active)") {
            guard scenePhase == .active else { return }
            await recognizeCurrentPage()
        }
        .task(id: prefetchKey, priority: .utility) { await prefetchNextPage() }
        .sheet(isPresented: $showingDirectory) { directory }
        .sheet(isPresented: $showingForest) {
            ForestView(library: library, speech: speech, theme: theme)
        }
        .onChange(of: page?.imageFilename) { _, _ in
            exitHunt(); selectedID = nil; candidates = []; lastReading = []
        }
        .onChange(of: page?.lines, initial: true) { _, lines in
            if hunt != nil { exitHunt() }
            candidates = []
            sentences = TextRecognizer.sentences(in: lines ?? [])
            availableWords = page.map { WordHuntSession.eligibleWords(on: $0).count } ?? 0
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { speech.stop(); hunt?.beginListening() }
        }
        .onChange(of: speech.statusMessage) { _, status in
            if hunt?.phase == .listening, status != nil, !speech.isSpeaking {
                huntMessage = "声音暂不可用，点「再听一次」试试。"
            }
        }
        .onDisappear { speech.stop() }
        .sheet(isPresented: $showingCorrections) {
            if let page { CorrectionView(page: page, imageURL: library.imageURL(for: page), theme: theme) { updated in
                do {
                    try library.updatePage(updated, in: bookID)
                    speech.stop(); selectedID = nil; lastReading = []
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
        } message: { Text("识别成功后会替换本页文字和校对记录。失败或取消会保留原内容。") }
    }

    private func header(wide: Bool) -> some View {
        HStack(spacing: wide ? 20 : 8) {
            if wide { LeafBrand(theme: theme); Divider().frame(height: 28) }
            Button(action: onBack) {
                Label(wide ? "返回书架" : "书架", systemImage: "chevron.left")
                    .font(.system(.body, design: .rounded, weight: .medium)).frame(minHeight: 48)
            }.accessibilityIdentifier("reader.back")
            Spacer(minLength: 4)
            VStack(spacing: 3) {
                Text(book?.title ?? "阅读").font(.system(wide ? .title3 : .subheadline, design: .serif, weight: .semibold)).lineLimit(1)
                if let book {
                    Text("\(book.currentPageIndex + 1) / \(book.pages.count)").font(.caption).foregroundStyle(theme.ink.opacity(0.6))
                        .accessibilityIdentifier("reader.pageCounter")
                }
            }
            Spacer(minLength: 4)
            if wide {
                Label("点读", systemImage: "book").font(.subheadline.bold())
                    .padding(.horizontal, 19).padding(.vertical, 10).background(theme.softAccent, in: Capsule())
            }
            Menu {
                Button("沉浸阅读", systemImage: "arrow.up.left.and.arrow.down.right") { exitHunt(); immersive = true }
                    .accessibilityIdentifier("reader.focus")
                Button("阅读森林", systemImage: "leaf") { exitHunt(); showingForest = true }
                    .accessibilityIdentifier("reader.forest")
                Button("继续添加书页", systemImage: "plus.rectangle.on.rectangle") { exitHunt(); onAppend() }
                Button("检查文字", systemImage: "text.badge.checkmark") { exitHunt(); showingCorrections = true }
                    .disabled(page?.lines.isEmpty != false || recognizing)
                Button("文字列表", systemImage: "text.alignleft") { exitHunt(); showingText = true }
                    .disabled(page?.lines.isEmpty != false)
                Button(wide && appearance.parentPanel ? "收起页目录" : "显示页目录", systemImage: "sidebar.left") {
                    if wide { appearance.parentPanel.toggle() } else { showingDirectory = true }
                }.accessibilityIdentifier("reader.directory")
                Button("旋转书页", systemImage: "rotate.right") { exitHunt(); rotatingPage = page }
                    .disabled(recognizing || page == nil).accessibilityIdentifier("reader.rotate")
                Button("重新识别本页", systemImage: "arrow.clockwise") { confirmingRetry = true }.disabled(recognizing)
            } label: {
                Image(systemName: "ellipsis").font(.title3).frame(width: 44, height: 48).contentShape(Rectangle())
            }.accessibilityLabel("家长辅助").accessibilityIdentifier("reader.more")
            RoundTool(title: "设置", symbol: "slider.horizontal.3", theme: theme, action: onSettings)
                .accessibilityIdentifier("reader.settings")
        }.padding(.horizontal, wide ? 26 : 14).padding(.vertical, 8)
            .background(theme.surface)
            .overlay(alignment: .bottom) { Rectangle().fill(theme.accent.opacity(0.08)).frame(height: 1) }
    }

    private func thumbnails(book: Book) -> some View {
        ScrollView {
            LazyVStack(spacing: 18) {
                Text("页 目 录").font(.caption).foregroundStyle(theme.ink.opacity(0.5)).padding(.top, 12)
                ForEach(Array(book.pages.enumerated()), id: \.element.id) { index, item in
                    Button { turn(to: index) } label: {
                        VStack(spacing: 7) {
                            PageThumbnail(url: library.imageURL(for: item), points: 112).padding(5)
                                .frame(width: 96, height: 112).background(.white, in: RoundedRectangle(cornerRadius: 9))
                                .overlay(RoundedRectangle(cornerRadius: 9).stroke(index == book.currentPageIndex ? theme.accent : theme.accent.opacity(0.1), lineWidth: index == book.currentPageIndex ? 2 : 1))
                            Text("\(index + 1)").font(.caption.weight(index == book.currentPageIndex ? .bold : .regular))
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
            }.frame(height: 56)
        }.padding(.horizontal, 26).padding(.top, 8)
    }

    private func playbackDock(page: BookPage, book: Book, narrow: Bool) -> some View {
        VStack(spacing: narrow ? 10 : 12) {
            HStack(spacing: 12) {
                Image(systemName: "hand.tap").foregroundStyle(theme.accent)
                if hunt?.phase == .listening {
                    Text("听一听，找一找").font(.subheadline).accessibilityIdentifier("hunt.prompt")
                } else if let word {
                    Text(word.text).font(.system(narrow ? .title3 : .title2, design: .serif, weight: .semibold)).lineLimit(1)
                        .accessibilityIdentifier("reader.selectedWord")
                    if hunt == nil { favoriteButton(word, book: book) }
                } else {
                    Text(recognizing ? "书页马上准备好" : "点一点文字，听听怎么读")
                        .font(narrow ? .caption : .subheadline).foregroundStyle(theme.ink.opacity(0.65))
                }
                Spacer(minLength: 4)
                if speech.isSpeaking {
                    Button { speech.togglePause() } label: {
                        Image(systemName: speech.isPaused ? "play.fill" : "pause.fill").frame(width: 44, height: 44)
                    }.accessibilityLabel(speech.isPaused ? "继续播放" : "暂停")
                    Button { speech.stop() } label: { Image(systemName: "stop.fill").frame(width: 44, height: 44) }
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
            HStack(spacing: narrow ? 8 : 16) {
                actionButton("听单词", symbol: "speaker.wave.2.fill", color: theme.accent, ink: theme.onAccent,
                             enabled: word != nil || hunt?.phase == .listening, narrow: narrow) {
                    if hunt?.phase == .listening { playHuntPrompt() } else if let word { speak(word.text) }
                }
                    .accessibilityIdentifier("reader.word")
                actionButton("听整句", symbol: "text.bubble", color: theme == .night ? theme.softAccent : Color(red: 0.74, green: 0.85, blue: 0.89),
                             ink: theme == .night ? theme.ink : Color(red: 0.14, green: 0.25, blue: 0.28), enabled: word != nil && hunt == nil, narrow: narrow) {
                    if let word, let sentence = sentence(for: word) { read([sentence]) }
                }.accessibilityIdentifier("reader.sentence")
                actionButton("再听一次", symbol: "arrow.counterclockwise", color: theme == .night ? theme.surface : Color(red: 0.96, green: 0.83, blue: 0.50),
                             ink: theme == .night ? theme.ink : Color(red: 0.27, green: 0.21, blue: 0.12), enabled: !lastReading.isEmpty || hunt != nil, narrow: narrow) {
                    if hunt?.phase == .listening { playHuntPrompt() }
                    else if let hunt { speak(hunt.target.text) }
                    else { read(lastReading) }
                }.accessibilityIdentifier("reader.replay")
            }
            HStack(spacing: 14) {
                Button { turn(to: book.currentPageIndex - 1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                    .disabled(book.currentPageIndex == 0).accessibilityLabel("上一页").accessibilityIdentifier("reader.previous")
                Text("\(book.currentPageIndex + 1) / \(book.pages.count)").font(.subheadline).monospacedDigit()
                Button { turn(to: book.currentPageIndex + 1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                    .disabled(book.currentPageIndex + 1 >= book.pages.count).accessibilityLabel("下一页").accessibilityIdentifier("reader.next")
                Spacer()
                Button { read(sentences) } label: { Label("听整页", systemImage: "play.circle").font(.subheadline).frame(minHeight: 44) }
                    .disabled(hunt != nil || sentences.isEmpty)
            }.foregroundStyle(theme.accent)
            if let status = speech.statusMessage {
                Text(status).font(.caption).foregroundStyle(theme.ink.opacity(0.7)).accessibilityIdentifier("reader.speechStatus")
            }
        }
        .padding(.horizontal, narrow ? 18 : 28).padding(.top, narrow ? 8 : 12).padding(.bottom, 4)
        .frame(maxWidth: 1000).frame(maxWidth: .infinity)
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
        if words.count == 1, let word = words.first { select(word) }
        else {
            if hunt == nil { speech.stop() }
            candidates = words
        }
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
    private func sentence(for word: RecognizedWord) -> ReadingSentence? {
        sentences.first { $0.wordIDs.contains(word.id) }
    }

    private func speak(_ text: String) { read([ReadingSentence(text: text)]) }
    private func read(_ parts: [ReadingSentence]) {
        lastReading = parts
        speech.speak(parts)
    }

    private func turn(to index: Int) {
        guard let book, book.pages.indices.contains(index) else { return }
        exitHunt()
        do { try library.setReadingPosition(bookID: bookID, index: index) }
        catch { library.errorMessage = error.localizedDescription }
    }

    private func retryRecognition() {
        guard let page, !recognizing else { return }
        exitHunt()
        retryImage = page.imageFilename
        attempt += 1
    }

    private func huntPanel(compact: Bool) -> some View {
        WordHuntPanel(session: hunt, availableCount: recognizing ? 0 : availableWords,
                      stickerCount: library.collection.stickers.count, message: huntMessage, theme: theme,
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
                    let isNew = try library.updateCollection { $0.collect(session: hunt, bookTitle: book?.title ?? "阅读") }
                    rewardNote = isNew ? "小贴纸已留在这台设备。阅读森林共有 \(library.collection.stickers.count) 张贴纸。" : "这一页的小贴纸已经在阅读森林里了。又一次探索，也值得开心。"
                } catch { rewardNote = error.localizedDescription }
                showingHuntReward = true
            } else { playHuntPrompt() }
        }, onExit: exitHunt)
    }

    private func startHunt() {
        guard let page, let session = WordHuntSession(page: page) else { return }
        speech.stop(); selectedID = nil; candidates = []; lastReading = []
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
        if hunt != nil { selectedID = nil; lastReading = []; candidates = [] }
        hunt = nil
        showingHuntReward = false
    }

    private func recognizeCurrentPage() async {
        guard let original = page else { return }
        let retry = original.imageFilename == retryImage
        retryImage = nil
        guard original.recognitionState == .pending || retry else { return }
        let generation = UUID()
        recognitionGeneration = generation
        recognizing = true
        defer { if recognitionGeneration == generation { recognizing = false } }
        var result = original
        do {
            let lines = try await recognizer.recognize(imageURL: library.imageURL(for: original))
            guard !lines.isEmpty else { throw RecognitionFailure.empty }
            result.lines = lines
            result.recognitionState = .ready
            result.recognitionError = nil
        } catch {
            guard !Task.isCancelled, page == original, recognitionGeneration == generation else { return }
            if !original.lines.isEmpty {
                library.errorMessage = "\(error.localizedDescription) 已保留原有文字。"
                return
            }
            result.recognitionState = .failed
            result.recognitionError = error.localizedDescription
        }
        guard !Task.isCancelled, page == original, recognitionGeneration == generation else { return }
        do {
            try library.updatePage(result, in: bookID)
            if retry { speech.stop(); selectedID = nil; candidates = []; lastReading = [] }
        } catch { library.errorMessage = error.localizedDescription }
    }

    private enum RecognitionFailure: LocalizedError {
        case empty
        var errorDescription: String? { "没有识别到文字，请尝试更清晰的书页。" }
    }

    private var nextPage: BookPage? {
        guard let book, book.pages.indices.contains(book.currentPageIndex + 1) else { return nil }
        return book.pages[book.currentPageIndex + 1]
    }

    private var prefetchKey: String? {
        guard scenePhase == .active, !recognizing, !speech.isSpeaking,
              page?.recognitionState == .ready, nextPage?.recognitionState == .pending else { return nil }
        return nextPage?.imageFilename
    }

    private func prefetchNextPage() async {
        guard let key = prefetchKey, let original = nextPage else { return }
        do {
            try await Task.sleep(for: .milliseconds(800))
            let lines = try await recognizer.recognize(imageURL: library.imageURL(for: original))
            try Task.checkCancellation()
            guard !lines.isEmpty, prefetchKey == key, nextPage == original else { return }
            var result = original
            result.lines = lines
            result.recognitionState = .ready
            try library.updatePage(result, in: bookID)
        } catch {
            // A speculative failure leaves the page pending for foreground OCR.
        }
    }
}

private extension ReaderView {
    func favoriteButton(_ word: RecognizedWord, book: Book) -> some View {
        let saved = library.collection.words.contains { $0.id == SavedWord.key(word.text) }
        return Button {
            let entry = SavedWord(text: word.text, sentence: sentence(for: word)?.text ?? word.text,
                                  bookTitle: book.title, pageNumber: book.currentPageIndex + 1)
            do { try library.updateCollection { $0.toggle(entry) } }
            catch { library.errorMessage = error.localizedDescription }
        } label: {
            Image(systemName: saved ? "star.fill" : "star").foregroundStyle(theme.accent)
                .frame(width: 44, height: 44)
        }.accessibilityLabel(saved ? "取消收藏" : "收藏单词").accessibilityIdentifier("reader.favorite")
    }

    func focusControls(_ book: Book) -> some View {
        HStack(spacing: 16) {
            Button { immersive = false } label: {
                Image(systemName: "arrow.down.right.and.arrow.up.left").frame(width: 44, height: 44)
            }.accessibilityLabel("退出沉浸阅读").accessibilityIdentifier("reader.exitFocus")
            Spacer()
            Button { turn(to: book.currentPageIndex - 1) } label: {
                Image(systemName: "chevron.left").frame(width: 44, height: 44)
            }.disabled(book.currentPageIndex == 0).accessibilityLabel("上一页")
            Text("\(book.currentPageIndex + 1) / \(book.pages.count)").monospacedDigit()
            Button { turn(to: book.currentPageIndex + 1) } label: {
                Image(systemName: "chevron.right").frame(width: 44, height: 44)
            }.disabled(book.currentPageIndex + 1 == book.pages.count).accessibilityLabel("下一页")
            Spacer()
            Button { if speech.isSpeaking { speech.stop() } else { read(sentences) } } label: {
                Image(systemName: speech.isSpeaking ? "stop.fill" : "play.fill").frame(width: 44, height: 44)
            }.disabled(sentences.isEmpty && !speech.isSpeaking).accessibilityLabel(speech.isSpeaking ? "停止" : "听整页")
        }.padding(.horizontal).foregroundStyle(theme.accent)
    }

    var directory: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    if let book {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 92))], spacing: 20) {
                            ForEach(Array(book.pages.enumerated()), id: \.element.id) { index, item in
                                Button {
                                    showingDirectory = false
                                    turn(to: index)
                                } label: {
                                    VStack {
                                        PageThumbnail(url: library.imageURL(for: item), points: 120)
                                            .frame(height: 120).padding(4).background(.white)
                                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(theme.accent, lineWidth: index == book.currentPageIndex ? 3 : 0))
                                        Text("第 \(index + 1) 页").font(.caption)
                                    }
                                }.id(index).accessibilityIdentifier("directory.\(index)")
                            }
                        }.padding().onAppear { proxy.scrollTo(book.currentPageIndex, anchor: .center) }
                    }
                }.background(theme.background).navigationTitle("页目录")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("关闭") { showingDirectory = false } }
            }
        }.presentationDetents([.medium, .large])
    }
}
