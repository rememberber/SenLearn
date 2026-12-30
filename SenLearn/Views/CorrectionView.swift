import SwiftUI

struct CorrectionView: View {
    let page: BookPage
    let imageURL: URL
    let theme: AppTheme
    let onSave: (BookPage) -> Bool
    @State private var lines: [RecognizedLine]
    @State private var acceptedRegions: [UUID: RecognizedLine] = [:]
    @State private var regionAcceptedIDs: Set<UUID> = []
    @State private var reviewLine: RecognizedLine?
    @State private var onlyNeedsReview = false
    @Environment(\.dismiss) private var dismiss

    init(page: BookPage, imageURL: URL, theme: AppTheme, onSave: @escaping (BookPage) -> Bool) {
        self.page = page; self.imageURL = imageURL; self.theme = theme; self.onSave = onSave
        _lines = State(initialValue: page.lines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section { PageThumbnail(url: imageURL).frame(maxWidth: .infinity).frame(height: 230).listRowBackground(Color.white) }
                Section {
                    Text("只修改识别文字，不改变原始书页。修改后的行可用「听整页」或「文字列表」朗读；需要重新确认真实词框时，可选择区域复核。手动校对不会被识别结果自动覆盖。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("需复核：\(lines.filter(\.needsReview).count) 行")
                        .accessibilityIdentifier("correction.reviewCount")
                    Toggle("只看低置信度行", isOn: $onlyNeedsReview)
                        .accessibilityIdentifier("correction.lowConfidenceFilter")
                }
                ForEach(lines.indices, id: \.self) { index in
                    if !onlyNeedsReview || lines[index].needsReview {
                        lineSection(index)
                    }
                }
            }
            .navigationTitle("检查文字").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.fontWeight(.semibold).accessibilityIdentifier("correction.save")
                }
            }
            .tint(theme.accent)
        }
        .sheet(item:$reviewLine) { original in
            RegionReviewView(page:page, line:original, imageURL:imageURL, theme:theme) { verified in
                guard let index = lines.firstIndex(where: {$0.id == verified.id}) else { return }
                acceptedRegions[verified.id] = verified
                regionAcceptedIDs.insert(verified.id)
                lines[index] = verified
            }
        }
    }

    @ViewBuilder
    private func lineSection(_ index: Int) -> some View {
        let line = lines[index]
        Section {
            TextField("识别文字", text: $lines[index].text, axis: .vertical).lineLimit(2...6)
                .accessibilityIdentifier("correction.line.\(line.id)")
            if let confidence = line.confidence {
                Label(line.needsReview ? "低置信度 · 建议复核" : "识别置信度 \(Int(confidence * 100))%",
                      systemImage: line.needsReview ? "exclamationmark.circle" : "checkmark.circle")
                    .font(.caption).foregroundStyle(line.needsReview ? .orange : .secondary)
            } else {
                Text("此行没有可用的置信度评分").font(.caption).foregroundStyle(.secondary)
            }
            Button("区域复核与词框确认", systemImage: "viewfinder") { reviewLine = committedDraft(line) }
                .accessibilityIdentifier("correction.region.\(line.id)")
            if line.originalText != nil {
                Button("恢复原始识别") {
                    let restored = committedDraft(line).restoringOriginalRecognition()
                    acceptedRegions[line.id] = restored
                    regionAcceptedIDs.remove(line.id)
                    lines[index] = restored
                }
            } else if let original = page.lines.first(where: { $0.id == line.id }), original.text != line.text {
                Button("撤销本次修改") {
                    acceptedRegions.removeValue(forKey:line.id)
                    regionAcceptedIDs.remove(line.id)
                    lines[index] = original
                }
            }
        }
    }

    private func committedDraft(_ draft: RecognizedLine) -> RecognizedLine {
        let before = acceptedRegions[draft.id] ?? page.lines.first(where: { $0.id == draft.id }) ?? draft
        return before.applyingCorrection(draft.text)
    }

    private func save() {
        var updated = page
        updated.lines = lines.map(committedDraft)
        if !regionAcceptedIDs.isEmpty, updated.lines != page.lines {
            // This is a targeted refresh, not a new full-page OCR result.
            if updated.recognitionSource != .vision { updated.recognitionSource = .mixed }
        }
        if onSave(updated) { dismiss() }
    }
}

/// Preview and adjust a real normalized region before performing local Vision OCR.
/// Only explicit acceptance can update the draft; cancellation never touches the book.
private struct RegionReviewView: View {
    let page: BookPage
    let line: RecognizedLine
    let imageURL: URL
    let theme: AppTheme
    let onAccept: (RecognizedLine) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var region: NormalizedRect
    @State private var candidate: RecognizedLine?
    @State private var issue: String?
    @State private var processing = false
    @State private var task: Task<Void,Never>?
    @State private var requestID = UUID()

    init(page: BookPage,line: RecognizedLine,imageURL: URL,theme: AppTheme,onAccept: @escaping(RecognizedLine)->Void) {
        self.page=page; self.line=line; self.imageURL=imageURL; self.theme=theme; self.onAccept=onAccept
        let b=line.bounds.cgRect.insetBy(dx:-0.007,dy:-0.007).intersection(CGRect(x:0,y:0,width:1,height:1))
        let w=min(0.98,max(0.03,b.isNull ? 0.5 : b.width))
        let h=min(0.98,max(0.03,b.isNull ? 0.15 : b.height))
        _region=State(initialValue:NormalizedRect(x:min(1-w,max(0,b.isNull ? 0.2:b.minX)),
            y:min(1-h,max(0,b.isNull ? 0.2:b.minY)),width:w,height:h))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("原始书页 · 选中区域") {
                    GeometryReader { geo in
                        let scale=min(geo.size.width/CGFloat(max(1,page.pixelWidth)),geo.size.height/CGFloat(max(1,page.pixelHeight)))
                        let w=CGFloat(page.pixelWidth)*scale, h=CGFloat(page.pixelHeight)*scale
                        ZStack {
                            PageThumbnail(url:imageURL,maxPixel:1200).frame(width:w,height:h)
                            Rectangle().stroke(theme.accent,style:StrokeStyle(lineWidth:2,dash:[5,3]))
                                .background(theme.accent.opacity(0.09))
                                .frame(width:w*region.width,height:h*region.height)
                                .position(x:(geo.size.width-w)/2+w*(region.x+region.width/2),
                                          y:(geo.size.height-h)/2+h*(region.y+region.height/2))
                        }.frame(maxWidth:.infinity,maxHeight:.infinity)
                    }.frame(height:240).accessibilityLabel("书页选区预览")
                    DisclosureGroup("调整识别区域") {
                        slider("横向位置", \.x, range:0...max(0.001,1-region.width), id:"region.x")
                        slider("纵向位置", \.y, range:0...max(0.001,1-region.height), id:"region.y")
                        slider("区域宽度", \.width, range:0.03...max(0.031,min(0.98,1-region.x)), id:"region.width")
                        slider("区域高度", \.height, range:0.03...max(0.031,min(0.98,1-region.y)), id:"region.height")
                    }
                }
                Section("识别预览") {
                    Text(line.text)
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button(processing ? "正在识别" : "识别选中区域",systemImage:"text.viewfinder") { recognize() }
                        .disabled(processing).accessibilityIdentifier("region.analyze")
                    if processing { ProgressView("正在设备上识别") }
                    if let issue { Text(issue).foregroundStyle(.secondary).accessibilityIdentifier("region.error") }
                    if let candidate {
                        Text(candidate.text).font(.body.weight(.semibold)).accessibilityIdentifier("region.result")
                        if let confidence=candidate.confidence { Text("识别置信度 \(Int(confidence*100))%").font(.caption) }
                        if line.applyingRegionRecognition(candidate) == nil {
                            Text("此次文字与手动校对不同，或没有可靠的真实词框。保留已有校对与词框。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("区域复核").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("取消") { dismiss() }.accessibilityIdentifier("region.cancel")
                }
                ToolbarItem(placement:.confirmationAction) {
                    Button("采用结果") {
                        guard let candidate, let updated=line.applyingRegionRecognition(candidate) else {return}
                        onAccept(updated);dismiss()
                    }.disabled(candidate.flatMap(line.applyingRegionRecognition) == nil)
                        .accessibilityIdentifier("region.apply")
                }
            }
            .tint(theme.accent)
        }
        .onDisappear { cancel() }
    }

    private func slider(_ title: String,_ key: WritableKeyPath<NormalizedRect,Double>,range:ClosedRange<Double>,id:String) -> some View {
        VStack(alignment:.leading) {
            Text("\(title)：\(Int(region[keyPath:key]*100))%").font(.caption)
            Slider(value:Binding(get:{region[keyPath:key]},set:{ value in
                cancel(); candidate=nil;issue=nil
                region[keyPath:key]=value
                region.x=min(region.x,1-region.width);region.y=min(region.y,1-region.height)
            }),in:range).accessibilityLabel(title).accessibilityIdentifier(id)
        }
    }

    private func cancel() {
        requestID=UUID();task?.cancel();task=nil;processing=false
    }

    private func recognize() {
        cancel();candidate=nil;issue=nil;processing=true
        let id=requestID, selection=region
        task=Task {
            do {
                let lines=try await TextRecognizer().recognize(imageURL:imageURL,region:selection)
                guard !Task.isCancelled,requestID==id else{return}
                // Require exactly one line. Never merge neighboring text or map
                // multiple unrelated line boxes onto a manually corrected line.
                if lines.count==1 {candidate=lines[0]}
                else {issue="选区内没有可靠的单行文字，请缩小区域后重试。"}
            } catch {
                guard !Task.isCancelled,requestID==id else{return}
                issue=error.localizedDescription
            }
            if requestID==id {processing=false;task=nil}
        }
    }
}
