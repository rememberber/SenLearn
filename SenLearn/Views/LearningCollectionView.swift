import SwiftUI
import UIKit

/// Explicit word/phrase capture from the real selected page. No automatic tracking.
struct VocabularyCaptureView: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var speech: SpeechPlayer
    let capture: VocabularyCapture
    let theme: AppTheme
    @Environment(\.dismiss) private var dismiss
    @State private var selection: String
    @State private var message: String?
    @State private var saved = false

    init(library:LibraryStore,speech:SpeechPlayer,capture:VocabularyCapture,theme:AppTheme) {
        self.library=library;self.speech=speech;self.capture=capture;self.theme=theme
        _selection=State(initialValue:capture.word)
    }
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:20) {
                    Label("把喜欢的词留下",systemImage:"leaf").font(.title2.weight(.semibold))
                    Text("只保存你主动选择的词语或短语，不记录阅读次数。")
                        .font(.subheadline).foregroundStyle(theme.ink.opacity(0.7))
                    Text(capture.context).font(.system(.title3,design:.serif))
                        .frame(maxWidth:.infinity,alignment:.leading)
                        .padding(18).background(theme.surface,in:RoundedRectangle(cornerRadius:18))
                    Text("《\(capture.bookTitle)》 · 第 \(capture.pageNumber) 页")
                        .font(.caption).foregroundStyle(theme.ink.opacity(0.65))
                    Text("从原句选择词语或短语").font(.headline)
                    TextField("原句中的词语或短语",text:$selection)
                        .textFieldStyle(.roundedBorder)
                        .disabled(saved).accessibilityIdentifier("vocabulary.selection")
                    if let definition=LocalGlossary.definition(for:selection) {
                        Text(definition).font(.body)
                        Text("森学原创简释").font(.caption).foregroundStyle(theme.ink.opacity(0.6))
                    } else {
                        Text("暂时没有这条本机简释，仍可以收藏原文和发音。")
                            .font(.subheadline).foregroundStyle(theme.ink.opacity(0.7))
                    }
                    if !selection.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                        Button("听听这个词",systemImage:"speaker.wave.2") {speech.speak(selection)}
                            .buttonStyle(SoftButtonStyle(theme:theme))
                    }
                    if let message {
                        Text(message).font(.subheadline).accessibilityIdentifier(saved ? "vocabulary.saved":"vocabulary.error")
                    }
                    if !saved {
                        Button("保存词卡",systemImage:"plus") {
                            do {
                                _=try library.saveVocabulary(capture,selection:selection)
                                saved=true;message="已留在阅读森林中，可以随时再听。"
                            } catch {message=error.localizedDescription}
                        }.buttonStyle(SoftButtonStyle(theme:theme,prominent:true))
                            .accessibilityIdentifier("vocabulary.save")
                    }
                }.padding(24).frame(maxWidth:640).frame(maxWidth:.infinity,alignment:.center)
            }.background(theme.background).foregroundStyle(theme.ink)
                .navigationTitle("森间词卡").navigationBarTitleDisplayMode(.inline)
                .toolbar {ToolbarItem(placement:.confirmationAction){
                    Button(saved ? "完成":"取消"){dismiss()}.accessibilityIdentifier("vocabulary.done")
                }}
        }.tint(theme.accent).onDisappear{speech.stop()}
    }
}

struct LearningCollectionView: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var speech: SpeechPlayer
    let theme: AppTheme
    @Environment(\.dismiss) private var dismiss
    private enum Mode:String,CaseIterable,Identifiable {
        case words="词卡",favorites="喜欢",stickers="贴纸",family="共读"
        var id:String{rawValue}
    }
    private struct Detail:Identifiable{let id:UUID}
    @State private var mode:Mode = .words
    @State private var detail:Detail?
    @State private var removeSticker:ForestKeepsake?
    @State private var message:String?

    private var shownCards:[VocabularyCard] {
        let cards=library.learning.cards.sorted{$0.collectedAt>$1.collectedAt}
        if mode == .favorites {return cards.filter(\.isFavorite)}
        return cards
    }
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:18) {
                    Label("每一个小发现都值得珍藏",systemImage:"leaf.fill")
                        .font(.system(.title2,design:.serif,weight:.semibold))
                    Text("按自己的节奏读一读、听一听。不必打卡，没有排名，也没有失败惩罚。")
                        .font(.subheadline).foregroundStyle(theme.ink.opacity(0.72))
                    if !library.learningAvailable {
                        Text(library.learningError ?? "学习收藏暂不可用，原有资料已保留。")
                            .font(.subheadline)
                    } else {
                        Picker("我的阅读森林",selection:$mode) {
                            ForEach(Mode.allCases){Text($0.rawValue).tag($0)}
                        }.pickerStyle(.segmented).accessibilityIdentifier("learning.mode")
                        if mode == .stickers {stickerSection}
                        else if mode == .family {familySection}
                        else {wordsSection}
                    }
                    if let message {Text(message).font(.footnote)}
                }.padding(24).frame(maxWidth:760).frame(maxWidth:.infinity)
            }.background(theme.background).foregroundStyle(theme.ink)
                .navigationTitle("我的森林").navigationBarTitleDisplayMode(.inline)
                .toolbar {ToolbarItem(placement:.confirmationAction){Button("完成"){dismiss()}.accessibilityIdentifier("learning.done")}}
        }.tint(theme.accent)
        .sheet(item:$detail){item in VocabularyCardView(library:library,speech:speech,id:item.id,theme:theme)}
        .alert("移除这张贴纸？",isPresented:Binding(get:{removeSticker != nil},set:{if !$0{removeSticker=nil}})){
            Button("取消",role:.cancel){removeSticker=nil}
            Button("移除",role:.destructive){
                guard let item=removeSticker else{return}
                do{try library.removeKeepsake(item.id)}catch{message=error.localizedDescription}
                removeSticker=nil
            }
        } message:{Text("只移除这张本地收藏，不影响书页或已经体验过的游戏。")}
        .onDisappear{speech.stop()}
    }

    private var wordsSection:some View {
        VStack(alignment:.leading,spacing:15) {
            if mode == .words,!shownCards.isEmpty {
                Button("现在想听一个词",systemImage:"headphones") {
                    if let card=shownCards.first(where:{ $0.isDue }) ?? shownCards.first {detail=Detail(id:card.id)}
                }.buttonStyle(SoftButtonStyle(theme:theme,prominent:true))
                    .accessibilityIdentifier("learning.optionalReview")
            }
            if shownCards.isEmpty {
                empty(mode == .favorites ? "给喜欢的词点一颗星，就能在这里找到。" : "在书页上点词后，可以把原句中的词语或短语留在这里。")
            } else {
                LazyVStack(spacing:12) {ForEach(shownCards){card in cardRow(card)}}
            }
        }
    }
    private func empty(_ text:String)->some View {
        VStack(spacing:14) {
            Image("tree-companion").resizable().scaledToFit().frame(width:92,height:92).accessibilityHidden(true)
            Text(text).font(.subheadline).foregroundStyle(theme.ink.opacity(0.7)).multilineTextAlignment(.center)
        }.frame(maxWidth:.infinity).padding(28).background(theme.surface,in:RoundedRectangle(cornerRadius:22))
    }
    private func cardRow(_ card:VocabularyCard)->some View {
        Button {detail=Detail(id:card.id)} label:{
            HStack(alignment:.center){
                VStack(alignment:.leading,spacing:7){
                    Text(card.term).font(.system(.title3,design:.serif,weight:.semibold))
                    Text(card.context).font(.caption).lineLimit(2).foregroundStyle(theme.ink.opacity(0.7))
                    Text("《\(card.bookTitle)》 · 第 \(card.pageNumber) 页").font(.caption2).foregroundStyle(theme.ink.opacity(0.6))
                }
                Spacer()
                if card.isFavorite{Image(systemName:"star.fill").foregroundStyle(theme.accent)}
                Image(systemName:"chevron.right").font(.caption).foregroundStyle(theme.accent)
            }.padding(16).background(theme.surface,in:RoundedRectangle(cornerRadius:18)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("learning.card.\(card.id)")
    }
    private var familySection:some View {
        VStack(alignment:.leading,spacing:14) {
            Text("家长共读").font(.headline)
            Text("这里只看到孩子主动收藏的词与主动表达的求助意愿。不记录错误次数，也不评价掌握程度。")
                .font(.subheadline).foregroundStyle(theme.ink.opacity(0.75))
            Text("孩子喜欢的词").font(.subheadline.weight(.semibold))
            let favorites=library.learning.cards.filter(\.isFavorite)
            if favorites.isEmpty {Text("还没有标星的词。").font(.caption)}
            ForEach(favorites){card in cardRow(card)}
            Text("下次想一起听").font(.subheadline.weight(.semibold))
            let help=library.learning.cards.filter(\.wantsHelp)
            if help.isEmpty {Text("没有主动标记需要帮助的词。").font(.caption)}
            ForEach(help){card in cardRow(card)}
        }
    }
    private var stickerSection:some View {
        VStack(alignment:.leading,spacing:14){
            if library.learning.keepsakes.isEmpty {empty("小贴纸在自愿的听音找词探索中慢慢长出来。")}
            ForEach(library.learning.keepsakes.sorted{$0.collectedAt>$1.collectedAt}){item in
                HStack(alignment:.top,spacing:16){
                    Image("tree-companion").resizable().scaledToFit().frame(width:60,height:60).accessibilityHidden(true)
                    VStack(alignment:.leading,spacing:8){
                        Text(item.words.joined(separator:" · ")).font(.headline)
                        Text(item.bookTitle).font(.caption).foregroundStyle(theme.ink.opacity(0.7))
                        Button("移除贴纸",role:.destructive){removeSticker=item}.font(.caption)
                    }
                    Spacer()
                }.padding(18).frame(maxWidth:.infinity,alignment:.leading).background(theme.surface,in:RoundedRectangle(cornerRadius:22))
            }
        }
    }
}

private struct VocabularyCardView: View {
    @ObservedObject var library:LibraryStore
    @ObservedObject var speech:SpeechPlayer
    let id:UUID
    let theme:AppTheme
    @Environment(\.dismiss) private var dismiss
    @State private var askingDelete=false
    @State private var showingDictionary=false
    @State private var message:String?
    private var card:VocabularyCard?{library.learning.cards.first(where:{$0.id==id})}
    var body:some View {
        NavigationStack {
            ScrollView {
                if let card {
                    VStack(alignment:.leading,spacing:20) {
                        Text(card.term).font(.system(.largeTitle,design:.serif,weight:.semibold))
                        if let definition=LocalGlossary.definition(for:card.term) {
                            Text(definition).font(.title3)
                            Text("森学原创简释").font(.caption).foregroundStyle(theme.ink.opacity(0.6))
                        } else {Text("暂时没有这条本机简释。").foregroundStyle(theme.ink.opacity(0.7))}
                        Button("查阅设备词典",systemImage:"book"){
                            if UIReferenceLibraryViewController.dictionaryHasDefinition(forTerm:card.term) {showingDictionary=true}
                            else {message="此设备没有该词的可用系统词典释义。森学不会联网下载或查询。"}
                        }.buttonStyle(SoftButtonStyle(theme:theme))
                        Text(card.context).font(.system(.title3,design:.serif)).padding(18)
                            .frame(maxWidth:.infinity,alignment:.leading).background(theme.surface,in:RoundedRectangle(cornerRadius:18))
                        Text("《\(card.bookTitle)》 · 保存时第 \(card.pageNumber) 页").font(.caption).foregroundStyle(theme.ink.opacity(0.7))
                        Button("听词语",systemImage:"speaker.wave.2"){speech.speak(card.term)}
                            .buttonStyle(SoftButtonStyle(theme:theme,prominent:true))
                        Button("听原句",systemImage:"text.bubble"){speech.speak(card.context)}.buttonStyle(SoftButtonStyle(theme:theme))
                        Button(card.isFavorite ? "取消喜欢":"喜欢这个词",systemImage:card.isFavorite ? "star.fill":"star"){
                            perform{try library.toggleVocabularyFavorite(id)}
                        }.buttonStyle(SoftButtonStyle(theme:theme)).accessibilityIdentifier("learning.favorite")
                        Divider()
                        Text("下次还想怎么听？").font(.headline)
                        Text("选不选都没关系。").font(.caption).foregroundStyle(theme.ink.opacity(0.7))
                        Button("下次早点一起听"){perform{try library.reviewVocabulary(id,choice:.againSoon);message="已经留下共读提示，下次随心再听。"}}
                            .buttonStyle(SoftButtonStyle(theme:theme)).accessibilityIdentifier("learning.againSoon")
                        Button("过几天再听"){perform{try library.reviewVocabulary(id,choice:.comfortable);message="词卡会悄悄等着你。"}}
                            .buttonStyle(SoftButtonStyle(theme:theme)).accessibilityIdentifier("learning.comfortable")
                        if let message {Text(message).font(.footnote).accessibilityIdentifier("learning.feedback")}
                        Button("移除这张词卡",role:.destructive){askingDelete=true}.font(.subheadline)
                            .accessibilityIdentifier("learning.removeCard")
                    }.padding(24).frame(maxWidth:640).frame(maxWidth:.infinity,alignment:.center)
                }
            }.foregroundStyle(theme.ink).background(theme.background)
                .navigationTitle("词卡").navigationBarTitleDisplayMode(.inline)
                .toolbar{ToolbarItem(placement:.confirmationAction){Button("完成"){dismiss()}.accessibilityIdentifier("learning.cardDone")}}
        }.tint(theme.accent)
        .alert("移除这张词卡？",isPresented:$askingDelete){
            Button("取消",role:.cancel){}
            Button("移除",role:.destructive){perform{try library.removeVocabulary(id);dismiss()}}
        } message:{Text("只删除你收藏的这张记录，不改变原始书页。")}
        .sheet(isPresented:$showingDictionary){if let card{DeviceDictionary(term:card.term)}}
        .onDisappear{speech.stop()}
    }
    private func perform(_ action:()throws->Void){do{try action()}catch{message=error.localizedDescription}}
}

/// The operating-system reference library is used only after a user taps and
/// confirms a local available definition. No external dictionary or network call.
private struct DeviceDictionary:UIViewControllerRepresentable {
    let term:String
    func makeUIViewController(context:Context)->UIReferenceLibraryViewController{UIReferenceLibraryViewController(term:term)}
    func updateUIViewController(_ controller:UIReferenceLibraryViewController,context:Context){}
}
