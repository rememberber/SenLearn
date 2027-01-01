import SwiftUI

struct ForestView: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var speech: SpeechPlayer
    let theme: AppTheme
    @Environment(\.dismiss) private var dismiss
    @State private var tab = 0
    @State private var issue: String?
    @State private var reviewing = false

    private var words: [SavedWord] { library.collection.words }
    private var due: [SavedWord] { words.filter { $0.nextReview <= Date() }.sorted { $0.nextReview < $1.nextReview } }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Picker("收藏", selection: $tab) {
                    Text("生词本 · \(words.count)").tag(0)
                    Text("小贴纸 · \(library.collection.stickers.count)").tag(1)
                }.pickerStyle(.segmented).padding(.horizontal).onChange(of: tab) { speech.stop() }
                if tab == 0 {
                    if words.isEmpty {
                        ContentUnavailableView("还没有收藏单词", systemImage: "star",
                                               description: Text("在书页上点一个词，再点词旁的星星。"))
                    } else {
                        wordList
                    }
                } else if library.collection.stickers.isEmpty {
                    ContentUnavailableView("第一张贴纸等着你", systemImage: "leaf",
                                           description: Text("读书时选「玩一小关」，找到词就能收集贴纸。"))
                } else {
                    stickerList
                }
                if let message = speech.statusMessage { Text(message).font(.footnote) }
            }
            .background(theme.background)
            .navigationTitle("阅读森林")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .cancellationAction) {
                    if speech.isSpeaking { Button("停止") { speech.stop() } }
                }
            }
            .navigationDestination(isPresented: $reviewing) {
                ReviewView(library: library, speech: speech, theme: theme, words: due.isEmpty ? words : due)
            }
            .alert("暂时无法保存", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("知道了", role: .cancel) {}
            } message: { Text(issue ?? "") }
        }.tint(theme.accent).onDisappear { speech.stop() }
    }

    private var wordList: some View {
        List {
            Section {
                Button { speech.stop(); reviewing = true } label: {
                    Label(due.isEmpty ? "再练一轮" : "开始复习 · \(due.count) 个词", systemImage: "rectangle.stack")
                        .frame(maxWidth: .infinity)
                }.buttonStyle(SoftButtonStyle(theme: theme, prominent: true))
                    .accessibilityIdentifier("forest.review").listRowBackground(Color.clear)
            } footer: {
                Text("点词或例句试听，向左滑动移除收藏。")
            }
            ForEach(words) { word in
                VStack(alignment: .leading, spacing: 10) {
                    Button { speech.speak(word.text) } label: {
                        Label(word.text, systemImage: "speaker.wave.2").font(.title3.bold())
                    }
                    Button { speech.speak(word.sentence) } label: {
                        Text(word.sentence).multilineTextAlignment(.leading).foregroundStyle(theme.ink)
                    }
                    Text("\(word.bookTitle) · 第 \(word.pageNumber) 页").lineLimit(1).font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical, 6).buttonStyle(.borderless).listRowBackground(theme.surface)
                    .swipeActions {
                        Button("移除", role: .destructive) {
                            do { try library.updateCollection { $0.toggle(word) } }
                            catch { issue = error.localizedDescription }
                        }
                    }
            }
        }.scrollContentBackground(.hidden)
    }

    private var stickerList: some View {
        ScrollView {
            LazyVStack(spacing: 16) {
                ForEach(library.collection.stickers.reversed()) { sticker in
                    HStack(alignment: .top, spacing: 18) {
                        Image("tree-companion").resizable().scaledToFit().padding(10)
                            .frame(width: 80, height: 80).background(theme.softAccent, in: Circle()).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(sticker.bookTitle).font(.headline)
                            Text(sticker.collectedAt, style: .date).font(.caption).foregroundStyle(.secondary)
                            ForEach(sticker.discoveries, id: \.word) { item in
                                Button { speech.speak(item.word) } label: {
                                    Label(item.word, systemImage: "speaker.wave.2").frame(minHeight: 44)
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.padding().background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius))
                }
            }.padding()
        }
    }
}

private struct ReviewView: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var speech: SpeechPlayer
    let theme: AppTheme
    @State private var deck: [SavedWord]
    @State private var index = 0
    @State private var revealed = false
    @State private var issue: String?
    @Environment(\.dismiss) private var dismiss

    init(library: LibraryStore, speech: SpeechPlayer, theme: AppTheme, words: [SavedWord]) {
        self.library = library
        self.speech = speech
        self.theme = theme
        _deck = State(initialValue: words)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                if index < deck.count {
                    let word = deck[index]
                    ProgressView(value: Double(index), total: Double(deck.count))
                    Text("第 \(index + 1) 个，共 \(deck.count) 个").font(.subheadline)
                    Button("听单词", systemImage: "speaker.wave.2") { speech.speak(word.text) }
                        .buttonStyle(SoftButtonStyle(theme: theme))
                    if revealed {
                        Text(word.text).font(.system(.largeTitle, design: .serif, weight: .semibold))
                        Button { speech.speak(word.sentence) } label: {
                            Label(word.sentence, systemImage: "play.circle").multilineTextAlignment(.leading)
                        }
                        Text("选「再练练」的词，下次复习时会再出现。").font(.footnote).foregroundStyle(.secondary)
                        HStack {
                            Button("再练练") { record(word, false) }.buttonStyle(SoftButtonStyle(theme: theme))
                            Button("记住了") { record(word, true) }.buttonStyle(SoftButtonStyle(theme: theme, prominent: true))
                                .accessibilityIdentifier("review.remember")
                        }
                    } else {
                        Text("听一听，想想它怎么拼。")
                        Button("看答案") { revealed = true }.buttonStyle(SoftButtonStyle(theme: theme, prominent: true))
                            .accessibilityIdentifier("review.reveal")
                    }
                } else {
                    Image("tree-companion").resizable().scaledToFit().frame(height: 132)
                    Text("这一轮完成啦！").font(.title2.bold())
                    Button("回到生词本") { dismiss() }.buttonStyle(SoftButtonStyle(theme: theme, prominent: true))
                }
                if let error = issue ?? speech.statusMessage { Text(error).font(.footnote) }
            }.frame(maxWidth: 500).padding(24).background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius)).padding()
        }.frame(maxWidth: .infinity).background(theme.background).navigationTitle("复习")
            .onDisappear { speech.stop() }
    }

    private func record(_ word: SavedWord, _ remembered: Bool) {
        speech.stop()
        do {
            try library.updateCollection { $0.review(word.id, remembered: remembered) }
            issue = nil
            revealed = false
            index += 1
        } catch { issue = error.localizedDescription }
    }
}
