import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Pure height & scroll-threshold solver for the auto-growing composer text view.
enum ChatComposerLayoutMath {
    struct Result: Equatable, Sendable {
        let height: CGFloat
        let scrollable: Bool
        let maxHeight: CGFloat
    }

    nonisolated static func resolvedHeight(
        fittingHeight: CGFloat,
        lineHeight: CGFloat,
        verticalInset: CGFloat,
        minHeight: CGFloat,
        maxLines: Int
    ) -> Result {
        let safeLines = max(1, maxLines)
        let safeLineHeight = max(16, lineHeight)
        let maxHeight = max(minHeight, ceil(safeLineHeight * CGFloat(safeLines) + verticalInset))
        let natural = max(minHeight, ceil(fittingHeight))
        let clamped = min(natural, maxHeight)
        let scrollable = natural > maxHeight + 1
        return Result(height: clamped, scrollable: scrollable, maxHeight: maxHeight)
    }
}

/// Native UIKit UITextView backing the chat composer:
/// - Smoothly auto-grows from 1 line up to `maxLines`, switching to internal vertical scrolling only past `maxLines`.
/// - Propagates height changes up to the enclosing `UIHostingController` so the bottom dock never stays locked to 1 line.
/// - Preserves Chinese IME (`markedTextRange`) composition and existing long-text paste conversion.
/// - Intercepts clipboard image paste so screenshots/copied photos land directly in the attachment strip.
final class ComposerUITextView: UITextView {
    var onPasteImage: ((Data) -> Void)?
    var onIntrinsicHeightDidChange: (() -> Void)?

    let placeholderLabel: UILabel = {
        let label = UILabel()
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.isUserInteractionEnabled = false
        label.backgroundColor = .clear
        return label
    }()

    private var lastReportedWidth: CGFloat = 0
    private var lastReportedHeight: CGFloat = 0
    private var lastScrollable: Bool = false

    var minComposerHeight: CGFloat = 36
    var maxComposerLines: Int = 6

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        backgroundColor = .clear
        isScrollEnabled = false
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = true
        alwaysBounceVertical = false
        bounces = true
        textContainer.lineFragmentPadding = 0
        textContainerInset = UIEdgeInsets(top: 7, left: 0, bottom: 7, right: 0)
        adjustsFontForContentSizeCategory = false
        keyboardDismissMode = .none
        addSubview(placeholderLabel)
    }

    func updatePlaceholderVisibility() {
        let hasContent = !(text?.isEmpty ?? true) || markedTextRange != nil
        placeholderLabel.isHidden = hasContent
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset = textContainerInset
        let availWidth = max(0, bounds.width - inset.left - inset.right)
        let lineHeight = font?.lineHeight ?? 20
        let labelHeight = max(lineHeight, ceil(placeholderLabel.intrinsicContentSize.height))
        let yOffset = max(inset.top, (bounds.height - labelHeight) * 0.5)
        let targetY = (isScrollEnabled || bounds.height > minComposerHeight + 4) ? inset.top : yOffset
        placeholderLabel.frame = CGRect(x: inset.left, y: targetY, width: availWidth, height: labelHeight)
        updatePlaceholderVisibility()

        let w = bounds.width.rounded(.down)
        if w > 0, abs(w - lastReportedWidth) > 0.5 {
            lastReportedWidth = w
            recomputeHeightIfNeeded(forWidth: w)
        }
    }

    func resolvedLayout(forWidth width: CGFloat) -> ChatComposerLayoutMath.Result {
        let targetWidth = max(80, width)
        let lineHeight = font?.lineHeight ?? 20
        let verticalInset = textContainerInset.top + textContainerInset.bottom
        let fitting = sizeThatFits(CGSize(width: targetWidth, height: .greatestFiniteMagnitude)).height
        return ChatComposerLayoutMath.resolvedHeight(
            fittingHeight: fitting,
            lineHeight: lineHeight,
            verticalInset: verticalInset,
            minHeight: minComposerHeight,
            maxLines: maxComposerLines
        )
    }

    @discardableResult
    func recomputeHeightIfNeeded(forWidth explicitWidth: CGFloat? = nil) -> ChatComposerLayoutMath.Result {
        let width = explicitWidth ?? (bounds.width > 0 ? bounds.width : 240)
        let result = resolvedLayout(forWidth: width)
        if isScrollEnabled != result.scrollable {
            isScrollEnabled = result.scrollable
            lastScrollable = result.scrollable
            if !result.scrollable && contentOffset.y != 0 {
                setContentOffset(.zero, animated: false)
            }
        }
        if abs(result.height - lastReportedHeight) > 0.5 {
            lastReportedHeight = result.height
            invalidateIntrinsicContentSize()
            invalidateEnclosingHostingView()
            onIntrinsicHeightDidChange?()
        }
        return result
    }

    override var intrinsicContentSize: CGSize {
        let measureWidth = bounds.width > 44 ? bounds.width : 240
        let result = resolvedLayout(forWidth: measureWidth)
        return CGSize(width: UIView.noIntrinsicMetric, height: result.height)
    }

    /// Walks up to the enclosing `UIHostingController`'s root view and invalidates its intrinsic size
    /// so `PassThroughBottomDockContainerView` re-measures immediately on line growth/shrink.
    func invalidateEnclosingHostingView() {
        var cursor = superview
        while let current = cursor {
            current.invalidateIntrinsicContentSize()
            let className = NSStringFromClass(type(of: current))
            if className.contains("UIHostingView") {
                current.setNeedsLayout()
                current.superview?.setNeedsLayout()
                break
            }
            cursor = current.superview
        }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(UIResponderStandardEditActions.paste(_:)),
           onPasteImage != nil,
           UIPasteboard.general.hasImages {
            return true
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        if let onPasteImage, let imageData = Self.extractClipboardImageData() {
            Haptics.tick(0.5)
            onPasteImage(imageData)
            return
        }
        super.paste(sender)
    }

    static func extractClipboardImageData(from pasteboard: UIPasteboard = .general) -> Data? {
        guard pasteboard.hasImages else { return nil }
        let preferredTypes: [String] = [
            UTType.jpeg.identifier,
            UTType.png.identifier,
            UTType.heic.identifier,
            UTType.webP.identifier,
        ]
        for typeID in preferredTypes {
            if let raw = pasteboard.data(forPasteboardType: typeID), !raw.isEmpty {
                return raw
            }
        }
        if let image = pasteboard.image {
            return image.jpegData(compressionQuality: 0.92) ?? image.pngData()
        }
        return nil
    }
}

/// Auto-growing SwiftUI bridge over `ComposerUITextView`, reusable across main chat and Casual Track.
struct ChatComposerTextView: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let font: UIFont
    let textColor: UIColor
    let placeholderColor: UIColor
    let tintColor: UIColor
    let minHeight: CGFloat
    let maxLines: Int
    @Binding var isFocused: Bool
    var accessibilityLabelText: String = "消息"
    var onTextChange: ((String, String) -> Void)? = nil
    var onPasteImage: ((Data) -> Void)? = nil
    var onHeightChanged: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> ComposerUITextView {
        let tv = ComposerUITextView()
        tv.delegate = context.coordinator
        tv.font = font
        tv.textColor = textColor
        tv.tintColor = tintColor
        tv.placeholderLabel.font = font
        tv.placeholderLabel.textColor = placeholderColor
        tv.placeholderLabel.text = placeholder
        tv.minComposerHeight = minHeight
        tv.maxComposerLines = maxLines
        tv.accessibilityLabel = accessibilityLabelText
        tv.accessibilityIdentifier = "chat-composer-text-field"
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.setContentHuggingPriority(.defaultLow, for: .horizontal)
        tv.onPasteImage = onPasteImage
        tv.onIntrinsicHeightDidChange = onHeightChanged
        tv.text = text
        tv.updatePlaceholderVisibility()
        context.coordinator.lastSyncedText = text
        return tv
    }

    func updateUIView(_ uiView: ComposerUITextView, context: Context) {
        let coord = context.coordinator
        coord.parent = self
        uiView.onPasteImage = onPasteImage
        uiView.onIntrinsicHeightDidChange = onHeightChanged
        uiView.minComposerHeight = minHeight
        uiView.maxComposerLines = maxLines

        let verticalPad = max(6, ((minHeight - font.lineHeight) * 0.5).rounded(.down))
        let desiredInset = UIEdgeInsets(top: verticalPad, left: 0, bottom: verticalPad, right: 0)
        if uiView.textContainerInset != desiredInset {
            uiView.textContainerInset = desiredInset
        }

        if uiView.font != font {
            uiView.font = font
            uiView.placeholderLabel.font = font
        }
        if uiView.textColor != textColor {
            uiView.textColor = textColor
        }
        if uiView.tintColor != tintColor {
            uiView.tintColor = tintColor
        }
        if uiView.placeholderLabel.text != placeholder {
            uiView.placeholderLabel.text = placeholder
        }
        if uiView.placeholderLabel.textColor != placeholderColor {
            uiView.placeholderLabel.textColor = placeholderColor
        }

        // Never overwrite while Chinese/Japanese IME has an active markedTextRange.
        if uiView.markedTextRange == nil && uiView.text != text {
            coord.isApplyingExternalText = true
            uiView.text = text
            coord.lastSyncedText = text
            coord.isApplyingExternalText = false
            uiView.updatePlaceholderVisibility()
            uiView.recomputeHeightIfNeeded()
        } else {
            uiView.updatePlaceholderVisibility()
        }

        if uiView.window != nil && !coord.isSyncingFocus {
            if isFocused && !uiView.isFirstResponder {
                coord.isSyncingFocus = true
                DispatchQueue.main.async {
                    if self.isFocused && !uiView.isFirstResponder && uiView.window != nil {
                        uiView.becomeFirstResponder()
                    }
                    coord.isSyncingFocus = false
                }
            } else if !isFocused && uiView.isFirstResponder {
                coord.isSyncingFocus = true
                DispatchQueue.main.async {
                    if !self.isFocused && uiView.isFirstResponder {
                        uiView.resignFirstResponder()
                    }
                    coord.isSyncingFocus = false
                }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ComposerUITextView, context: Context) -> CGSize? {
        if let proposed = proposal.width {
            if proposed == 0 {
                return CGSize(width: 44, height: uiView.minComposerHeight)
            }
            if proposed.isFinite, proposed > 0 {
                let result = uiView.resolvedLayout(forWidth: proposed)
                if uiView.isScrollEnabled != result.scrollable {
                    uiView.isScrollEnabled = result.scrollable
                    if !result.scrollable && uiView.contentOffset.y != 0 {
                        uiView.setContentOffset(.zero, animated: false)
                    }
                }
                return CGSize(width: proposed, height: result.height)
            }
        }
        let measureWidth = uiView.bounds.width > 44 ? uiView.bounds.width : 240
        let result = uiView.resolvedLayout(forWidth: measureWidth)
        if proposal.width == .infinity {
            return CGSize(width: 10_000, height: result.height)
        }
        return CGSize(width: measureWidth, height: result.height)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ChatComposerTextView
        var lastSyncedText: String = ""
        var isApplyingExternalText: Bool = false
        var isSyncingFocus: Bool = false

        init(parent: ChatComposerTextView) {
            self.parent = parent
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            if !parent.isFocused {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if !self.parent.isFocused {
                        self.parent.isFocused = true
                    }
                }
            }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if parent.isFocused {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if self.parent.isFocused {
                        self.parent.isFocused = false
                    }
                }
            }
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !isApplyingExternalText else { return }
            let composer = textView as? ComposerUITextView
            composer?.updatePlaceholderVisibility()
            let updated = textView.text ?? ""
            let previous = lastSyncedText
            if updated != previous {
                lastSyncedText = updated
                parent.text = updated
                parent.onTextChange?(previous, updated)
            }
            composer?.recomputeHeightIfNeeded()
            if textView.isScrollEnabled {
                let endRange = textView.selectedRange
                textView.scrollRangeToVisible(endRange)
            }
        }
    }
}
