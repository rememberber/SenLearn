import SwiftUI
import UIKit

/// The image, word geometry, tap testing and accessibility share one zoomed coordinate space.
struct WordPageCanvas: UIViewRepresentable {
    var page: BookPage
    var imageURL: URL
    var selectedID: UUID?
    var highlights: [NormalizedRect] = []
    var color: UIColor
    var reduceMotion: Bool = false
    var choosingAnswer: Bool = false
    var onCandidates: ([RecognizedWord]) -> Void

    func makeUIView(context: Context) -> PageScrollView { PageScrollView() }

    func updateUIView(_ view: PageScrollView, context: Context) {
        view.surface.onCandidates = onCandidates
        let surface = view.surface
        let contentChanged = view.lines != page.lines
        if contentChanged {
            view.lines = page.lines
            surface.words = page.lines.flatMap(\.words)
        }
        let accessibilityChanged = contentChanged || surface.selectedID != selectedID || surface.choosingAnswer != choosingAnswer
        let selectionChanged = accessibilityChanged || surface.highlights != highlights || surface.selectionColor != color
        surface.selectedID = selectedID
        surface.highlights = highlights
        surface.choosingAnswer = choosingAnswer
        surface.selectionColor = color
        view.reduceMotion = reduceMotion
        if view.pageID != page.id || view.imageURL != imageURL {
            view.imageURL = imageURL
            view.pageID = page.id
            view.surface.image = UIImage(contentsOfFile: imageURL.path)
            view.pageSize = CGSize(width: page.pixelWidth, height: page.pixelHeight)
            surface.setNeedsDisplay()
            view.needsFit = true
            view.setNeedsLayout()
        }
        if selectionChanged { surface.updateHighlights() }
        if accessibilityChanged { surface.refreshAccessibility() }
    }
}

final class PageScrollView: UIScrollView, UIScrollViewDelegate {
    let surface = PageSurface()
    var lines: [RecognizedLine] = []
    var pageID: UUID?
    var imageURL: URL?
    var pageSize: CGSize = .zero
    var needsFit = true
    var reduceMotion = false
    private var previousSize: CGSize = .zero

    init() {
        super.init(frame: .zero)
        delegate = self
        backgroundColor = .clear
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        bouncesZoom = true
        contentInsetAdjustmentBehavior = .never
        addSubview(surface)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        surface.tapRecognizer.require(toFail: doubleTap)
        accessibilityIdentifier = "reader.canvas"
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0, pageSize.width > 0, pageSize.height > 0 else { return }
        if needsFit || previousSize != bounds.size {
            let preserve = !needsFit && previousSize != .zero && zoomScale > minimumZoomScale * 1.01
            let relativeZoom = zoomScale / minimumZoomScale
            let center = CGPoint(x: (contentOffset.x + previousSize.width / 2) / zoomScale,
                                 y: (contentOffset.y + previousSize.height / 2) / zoomScale)
            needsFit = false
            previousSize = bounds.size
            minimumZoomScale = 0.001
            maximumZoomScale = 10
            zoomScale = 1
            surface.frame = CGRect(origin: .zero, size: pageSize)
            contentSize = pageSize
            let fit = min(bounds.width / pageSize.width, bounds.height / pageSize.height)
            minimumZoomScale = fit
            maximumZoomScale = max(fit * 5, 1)
            zoomScale = preserve ? min(maximumZoomScale, fit * relativeZoom) : fit
            centerPage()
            let x = center.x * zoomScale - bounds.width / 2
            let y = center.y * zoomScale - bounds.height / 2
            contentOffset = preserve
                ? CGPoint(x: max(-contentInset.left, min(x, contentSize.width - bounds.width + contentInset.right)),
                          y: max(-contentInset.top, min(y, contentSize.height - bounds.height + contentInset.bottom)))
                : CGPoint(x: -contentInset.left, y: -contentInset.top)
        }
        centerPage()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { surface }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerPage() }

    private func centerPage() {
        let insetX = max(0, (bounds.width - contentSize.width) / 2)
        let insetY = max(0, (bounds.height - contentSize.height) / 2)
        let target = UIEdgeInsets(top: insetY, left: insetX, bottom: insetY, right: insetX)
        if contentInset != target { contentInset = target }
    }

    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
        if zoomScale > minimumZoomScale * 1.1 {
            setZoomScale(minimumZoomScale, animated: !reduceMotion && !UIAccessibility.isReduceMotionEnabled)
        } else {
            let point = gesture.location(in: surface)
            let scale = min(minimumZoomScale * 2.5, maximumZoomScale)
            let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
            zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: !reduceMotion && !UIAccessibility.isReduceMotionEnabled)
        }
    }
}

/// Touch feedback is immediate. Audio still waits for double-tap disambiguation.
private final class WordTapRecognizer: UITapGestureRecognizer {
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard let surface = view as? PageSurface, let point = touches.first?.location(in: surface) else { return }
        surface.preview = surface.words.first { surface.wordRect($0).contains(point) }?.id
    }
    override func reset() {
        super.reset()
        (view as? PageSurface)?.preview = nil
    }
}

final class PageSurface: UIView {
    var highlights: [NormalizedRect] = []
    fileprivate var preview: UUID? { didSet { updateHighlights() } }
    private let highlightLayer = CAShapeLayer()
    var image: UIImage?
    var words: [RecognizedWord] = []
    var selectedID: UUID?
    var choosingAnswer = false
    var selectionColor: UIColor = .systemGreen
    var onCandidates: (([RecognizedWord]) -> Void)?
    private var wordElements: [UUID: WordAccessibilityElement] = [:]
    lazy var tapRecognizer: UITapGestureRecognizer = WordTapRecognizer(target: self, action: #selector(tapped(_:)))

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        backgroundColor = UIColor(red: 1, green: 0.992, blue: 0.969, alpha: 1)
        layer.cornerRadius = 10
        clipsToBounds = true
        layer.addSublayer(highlightLayer)
        addGestureRecognizer(tapRecognizer)
        isAccessibilityElement = false
        contentMode = .redraw
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        image?.draw(in: bounds)
    }

    func updateHighlights() {
        var boxes = highlights
        if let id = preview ?? (boxes.isEmpty ? selectedID : nil),
           let word = words.first(where: { $0.id == id }) { boxes = [word.bounds] }
        let path = UIBezierPath()
        for box in boxes {
            path.append(UIBezierPath(roundedRect: rect(box).insetBy(dx: -3, dy: -3), cornerRadius: 7))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        highlightLayer.frame = bounds
        highlightLayer.path = path.cgPath
        highlightLayer.fillColor = selectionColor.withAlphaComponent(0.17).cgColor
        highlightLayer.strokeColor = selectionColor.withAlphaComponent(0.8).cgColor
        highlightLayer.lineWidth = 2
        CATransaction.commit()
    }

    func wordRect(_ word: RecognizedWord) -> CGRect { rect(word.bounds) }
    private func rect(_ box: NormalizedRect) -> CGRect {
        CGRect(x: box.x * bounds.width, y: box.y * bounds.height,
               width: box.width * bounds.width, height: box.height * bounds.height)
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        let location = gesture.location(in: self)
        let exact = words.filter { wordRect($0).contains(location) }
        if !exact.isEmpty { onCandidates?(exact); return }
        let scale = (superview as? UIScrollView)?.zoomScale ?? 1
        let expansion = 18 / max(scale, 0.01)
        let candidates = words.filter { wordRect($0).insetBy(dx: -expansion, dy: -expansion).contains(location) }
        if !candidates.isEmpty { onCandidates?(candidates) }
    }

    func refreshAccessibility() {
        let currentIDs = Set(words.map(\.id))
        wordElements = wordElements.filter { currentIDs.contains($0.key) }
        accessibilityElements = words.map { word in
            // Keep identity stable while feedback or playback updates SwiftUI.
            // Replacing these objects on every update loses VoiceOver focus and
            // can invalidate a tap between its accessibility lookup and activation.
            let element = wordElements[word.id] ?? WordAccessibilityElement(accessibilityContainer: self)
            wordElements[word.id] = element
            element.accessibilityLabel = word.text
            element.accessibilityHint = choosingAnswer ? "点两下选择这个词" : "点两下听发音"
            element.accessibilityTraits = word.id == selectedID ? [.button, .selected] : [.button]
            element.accessibilityFrameInContainerSpace = wordRect(word)
            element.action = { [weak self] in self?.onCandidates?([word]) }
            return element
        }
    }
    override func layoutSubviews() { super.layoutSubviews(); updateHighlights(); refreshAccessibility() }
}

final class WordAccessibilityElement: UIAccessibilityElement {
    var action: (() -> Void)?
    override func accessibilityActivate() -> Bool { action?(); return true }
}
