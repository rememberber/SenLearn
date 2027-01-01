import SwiftUI

struct WordHuntPanel: View {
    let session: WordHuntSession?
    let availableCount: Int
    let stickerCount: Int
    let message: String
    let theme: AppTheme
    let compact: Bool
    let reduceMotion: Bool
    let onStart: () -> Void
    let onReplay: () -> Void
    let onHint: () -> Void
    let onNext: () -> Void
    let onExit: () -> Void
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    var body: some View {
        VStack(spacing: compact ? 8 : 22) {
            if compact {
                HStack(spacing: 10) {
                    companion.frame(width: 46, height: 48)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.subheadline.bold())
                        if session != nil {
                            Text(message).font(.caption).foregroundStyle(theme.ink.opacity(0.7))
                                .accessibilityIdentifier("hunt.feedback")
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if session == nil { startButton }
                    else {
                        Button(action: onExit) { Text("回到阅读").font(.caption).frame(minHeight: 44).contentShape(Rectangle()) }
                            .accessibilityIdentifier("hunt.exit")
                    }
                }
            } else {
                Text(session == nil ? "一起探索" : "听音寻宝").font(.caption).tracking(3).foregroundStyle(theme.accent)
                companion.frame(width: 145, height: 160)
                Text(title).font(.system(.title2, design: .serif, weight: .medium)).multilineTextAlignment(.center)
                Text(session == nil ? "和小树一起，找找刚刚听到的词。" : message)
                    .font(.subheadline).foregroundStyle(theme.ink.opacity(0.7)).multilineTextAlignment(.center)
                    .accessibilityIdentifier("hunt.feedback")
                if session == nil { startButton }
            }
            if let session, session.phase != .complete {
                if !compact { progress(session) }
                HStack(spacing: 12) {
                    if compact { progress(session) }
                    if session.phase == .found {
                        Button(action: onNext) {
                            Label(session.index + 1 == session.targets.count ? "收下小贴纸" : "找下一个", systemImage: "chevron.right")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }.buttonStyle(SoftButtonStyle(theme: theme, prominent: true)).accessibilityIdentifier("hunt.next")
                    } else {
                        Button(action: onReplay) { Label("再听一次", systemImage: "speaker.wave.2").frame(minHeight: 44).contentShape(Rectangle()) }
                            .accessibilityIdentifier("hunt.replay")
                        Button(action: onHint) { Label("提示", systemImage: "lightbulb").frame(minHeight: 44).contentShape(Rectangle()) }
                            .accessibilityIdentifier("hunt.hint")
                    }
                }.font(.subheadline)
                if !compact {
                    Text("找错也没关系，我们再听听。").font(.caption).foregroundStyle(theme.ink.opacity(0.6))
                    Button(action: onExit) { Text("回到阅读").frame(minHeight: 44).contentShape(Rectangle()) }
                        .accessibilityIdentifier("hunt.exit")
                }
            } else if session == nil {
                Text(availableCount == 0 ? "这页暂不适合寻词，仍可自由点读。" : "\(min(3, availableCount)) 个小发现 · 不计时")
                    .font(.caption).foregroundStyle(theme.ink.opacity(0.6))
                if !compact { Text("阅读森林 · \(stickerCount) 张贴纸").font(.caption).foregroundStyle(theme.accent) }
            }
        }
        .padding(compact ? 12 : 18)
        .foregroundStyle(theme.ink)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 20))
    }

    private var title: String {
        guard let session else { return "书里藏着小小的发现" }
        return session.phase == .found ? "找到 \(session.target.text) 了！" : "听到了吗？它藏在哪里？"
    }
    private var companion: some View {
        Image("tree-companion").resizable().scaledToFit()
            .overlay(alignment: .topTrailing) {
                if session?.phase == .found { Image(systemName: "leaf.fill").foregroundStyle(theme.accent).font(.title3) }
            }
            .scaleEffect(session?.phase == .found ? 1.04 : 1)
            .animation(reduceMotion || systemReduceMotion ? nil : .easeOut(duration: 0.25), value: session?.phase)
            .accessibilityHidden(true)
    }
    private var startButton: some View {
        Button("玩一小关", systemImage: "sparkles", action: onStart)
            .lineLimit(1).minimumScaleFactor(0.85).layoutPriority(1)
            .buttonStyle(SoftButtonStyle(theme: theme, prominent: true))
            .disabled(availableCount == 0).accessibilityIdentifier("hunt.start")
    }
    private func progress(_ session: WordHuntSession) -> some View {
        HStack(spacing: compact ? 4 : 12) {
            ForEach(0..<session.targets.count, id: \.self) { index in
                Image(systemName: index < session.discoveries.count ? "checkmark.circle.fill" : "leaf")
                    .foregroundStyle(theme.accent.opacity(index < session.discoveries.count ? 1 : 0.4))
            }
        }.accessibilityElement(children: .ignore)
            .accessibilityLabel("已找到 \(session.discoveries.count) 个，共 \(session.targets.count) 个词")
    }
}

struct WordHuntRewardView: View {
    let session: WordHuntSession
    let theme: AppTheme
    let note: String
    @ObservedObject var speech: SpeechPlayer
    let onReturn: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Text("一小关，大大的发现").font(.caption).tracking(3).foregroundStyle(theme.accent)
                Image("tree-companion").resizable().scaledToFit().frame(width: 150, height: 160)
                    .padding(24).background(theme.softAccent, in: Circle())
                    .overlay(alignment: .bottom) {
                        Text("森林初遇").font(.caption).tracking(3).padding(10).background(theme.surface, in: Capsule())
                    }.accessibilityHidden(true)
                Text("你的阅读森林，\n长出了一点新绿。").font(.system(.largeTitle, design: .serif)).multilineTextAlignment(.center)
                Text("今天和 \(session.discoveries.count) 个词打了招呼").foregroundStyle(theme.ink.opacity(0.7))
                ViewThatFits {
                    HStack { wordButtons }
                    VStack { wordButtons }
                }
                Button("回到书页", systemImage: "book", action: onReturn)
                    .buttonStyle(SoftButtonStyle(theme: theme, prominent: true)).accessibilityIdentifier("hunt.return")
                if speech.isSpeaking { Button("停止") { speech.stop() }.frame(minHeight: 44) }
                Text(note).font(.caption).multilineTextAlignment(.center).foregroundStyle(theme.ink.opacity(0.65))
            }.padding(32).frame(maxWidth: .infinity)
        }.background(theme.background).foregroundStyle(theme.ink)
            .onDisappear { speech.stop() }
    }
    private var wordButtons: some View {
        ForEach(session.discoveries, id: \.word) { discovery in
            Button { speech.speak(discovery.word) } label: {
                Label(discovery.word, systemImage: "checkmark").font(.system(.title3, design: .serif))
            }.buttonStyle(SoftButtonStyle(theme: theme))
        }
    }
}
