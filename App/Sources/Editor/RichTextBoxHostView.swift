import SwiftUI
import UIKit
import DocumentModel

/// UIKit UITextView wrapper supporting continuous Word-style line flow across canvas width,
/// automatic virtual keyboard activation, hardware keyboard typing, and full Notability text formatting.
public struct RichTextBoxHostView: UIViewRepresentable {
    @Binding public var text: String
    @Binding public var fontFamily: String
    @Binding public var fontSize: Double
    @Binding public var isBold: Bool
    @Binding public var isItalic: Bool
    @Binding public var isUnderline: Bool
    @Binding public var textAlignmentRaw: Int
    @Binding public var isRTL: Bool
    @Binding public var narrowMargins: Bool
    @Binding public var color: ColorRGBA
    public let isEditing: Bool
    public let isCentered: Bool
    public let zoom: CGFloat
    public let canvasWidth: Double
    public let displayTextColor: ColorRGBA
    public let onMeasuredCanvasHeight: ((Double) -> Void)?
    public let onCommit: () -> Void
    public let onEndEditing: () -> Void

    public init(
        text: Binding<String>,
        fontFamily: Binding<String> = .constant("Inter"),
        fontSize: Binding<Double>,
        isBold: Binding<Bool> = .constant(false),
        isItalic: Binding<Bool> = .constant(false),
        isUnderline: Binding<Bool> = .constant(false),
        textAlignmentRaw: Binding<Int> = .constant(0),
        isRTL: Binding<Bool>,
        narrowMargins: Binding<Bool>,
        color: Binding<ColorRGBA>,
        isEditing: Bool,
        isCentered: Bool = false,
        zoom: CGFloat,
        canvasWidth: Double = 540,
        displayTextColor: ColorRGBA,
        onMeasuredCanvasHeight: ((Double) -> Void)? = nil,
        onCommit: @escaping () -> Void,
        onEndEditing: @escaping () -> Void
    ) {
        self._text = text
        self._fontFamily = fontFamily
        self._fontSize = fontSize
        self._isBold = isBold
        self._isItalic = isItalic
        self._isUnderline = isUnderline
        self._textAlignmentRaw = textAlignmentRaw
        self._isRTL = isRTL
        self._narrowMargins = narrowMargins
        self._color = color
        self.isEditing = isEditing
        self.isCentered = isCentered
        self.zoom = zoom
        self.canvasWidth = canvasWidth
        self.displayTextColor = displayTextColor
        self.onMeasuredCanvasHeight = onMeasuredCanvasHeight
        self.onCommit = onCommit
        self.onEndEditing = onEndEditing
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    public func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.delegate = context.coordinator
        tv.backgroundColor = .clear
        tv.isScrollEnabled = false
        tv.clipsToBounds = true
        tv.textContainer.widthTracksTextView = true
        tv.textContainer.lineBreakMode = .byWordWrapping
        tv.textContainer.lineFragmentPadding = 0
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.setContentHuggingPriority(.defaultLow, for: .horizontal)
        tv.autocorrectionType = .default
        tv.autocapitalizationType = .sentences
        tv.inputAccessoryView = context.coordinator.buildAccessoryToolbar(for: tv)
        applyProperties(to: tv)
        return tv
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let maxCanvasScreenW = max(60, CGFloat(canvasWidth) * zoom)
        let targetW = proposal.width.map { min($0, maxCanvasScreenW) } ?? maxCanvasScreenW
        let pad: CGFloat = narrowMargins ? 2 : 6
        uiView.textContainer.size = CGSize(width: max(20, targetW - pad * 2), height: .greatestFiniteMagnitude)
        let fitted = uiView.sizeThatFits(CGSize(width: targetW, height: .greatestFiniteMagnitude))
        if let fixedH = proposal.height, fixedH > 0, onMeasuredCanvasHeight == nil {
            return CGSize(width: targetW, height: fixedH)
        }
        return CGSize(width: targetW, height: max(28, fitted.height))
    }

    public func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.parent = self
        if uiView.text != text {
            uiView.text = text
        }
        applyProperties(to: uiView)

        if isEditing && !uiView.isFirstResponder {
            DispatchQueue.main.async {
                uiView.becomeFirstResponder()
            }
        } else if !isEditing && uiView.isFirstResponder {
            uiView.resignFirstResponder()
        }
    }

    private func resolvedUIFont() -> UIFont {
        let sz = max(10, CGFloat(fontSize) * zoom)
        var baseFont: UIFont
        if fontFamily == "Inter" || fontFamily == "System" {
            baseFont = UIFont.systemFont(ofSize: sz, weight: isBold ? .bold : .regular)
        } else if let custom = UIFont(name: fontFamily, size: sz) {
            baseFont = custom
        } else {
            baseFont = UIFont.systemFont(ofSize: sz, weight: isBold ? .bold : .regular)
        }
        var traits: UIFontDescriptor.SymbolicTraits = []
        if isBold { traits.insert(.traitBold) }
        if isItalic { traits.insert(.traitItalic) }
        if !traits.isEmpty, let desc = baseFont.fontDescriptor.withSymbolicTraits(traits) {
            baseFont = UIFont(descriptor: desc, size: sz)
        }
        return baseFont
    }

    private func applyProperties(to tv: UITextView) {
        let font = resolvedUIFont()
        tv.font = font
        tv.textColor = UIColor(rgba: displayTextColor)
        if isCentered {
            tv.textAlignment = .center
        } else if isRTL {
            tv.textAlignment = .right
        } else {
            switch textAlignmentRaw {
            case 1: tv.textAlignment = .center
            case 2: tv.textAlignment = .right
            default: tv.textAlignment = .left
            }
        }
        tv.semanticContentAttribute = isRTL ? .forceRightToLeft : .forceLeftToRight
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor(rgba: displayTextColor)
        ]
        if isUnderline {
            attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        tv.typingAttributes = attrs
        if isUnderline {
            let sel = tv.selectedRange
            let m = NSMutableAttributedString(string: tv.text ?? "", attributes: attrs)
            tv.attributedText = m
            tv.selectedRange = sel
        }
        let pad: CGFloat = narrowMargins ? 2 : 6
        tv.textContainerInset = UIEdgeInsets(top: pad, left: pad, bottom: pad, right: pad)
        let maxW = max(60, CGFloat(canvasWidth) * zoom)
        let containerW = max(20, maxW - pad * 2)
        if abs(tv.textContainer.size.width - containerW) > 0.5 {
            tv.textContainer.size = CGSize(width: containerW, height: .greatestFiniteMagnitude)
        }
        tv.clipsToBounds = true
        tv.isEditable = isEditing
        tv.isSelectable = isEditing
        tv.isUserInteractionEnabled = isEditing
    }

    @MainActor
    public final class Coordinator: NSObject, UITextViewDelegate {
        var parent: RichTextBoxHostView
        private weak var attachedTextView: UITextView?

        init(parent: RichTextBoxHostView) {
            self.parent = parent
        }

        public func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text ?? ""
            let targetWidth = max(60, CGFloat(parent.canvasWidth) * parent.zoom)
            let pad: CGFloat = parent.narrowMargins ? 2 : 6
            textView.textContainer.size = CGSize(width: max(20, targetWidth - pad * 2), height: .greatestFiniteMagnitude)
            let fitted = textView.sizeThatFits(CGSize(width: targetWidth, height: .greatestFiniteMagnitude))
            let canvasH = Double(fitted.height / max(parent.zoom, 0.1))
            parent.onMeasuredCanvasHeight?(max(36, canvasH + 8))
            parent.onCommit()
        }

        public func textViewDidEndEditing(_ textView: UITextView) {
            parent.text = textView.text ?? ""
            parent.onCommit()
            parent.onEndEditing()
        }

        func buildAccessoryToolbar(for textView: UITextView) -> UIView {
            self.attachedTextView = textView
            let toolbar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 46))
            toolbar.autoresizingMask = .flexibleWidth

            let smaller = UIBarButtonItem(title: "A-", style: .plain, target: self, action: #selector(decreaseFont))
            let larger = UIBarButtonItem(title: "A+", style: .plain, target: self, action: #selector(increaseFont))
            let bold = UIBarButtonItem(title: "B", style: .plain, target: self, action: #selector(toggleBold))
            let italic = UIBarButtonItem(title: "I", style: .plain, target: self, action: #selector(toggleItalic))
            let underline = UIBarButtonItem(title: "U", style: .plain, target: self, action: #selector(toggleUnderline))
            let bullet = UIBarButtonItem(image: UIImage(systemName: "list.bullet"), style: .plain, target: self, action: #selector(insertBullet))
            let check = UIBarButtonItem(image: UIImage(systemName: "checkmark.circle"), style: .plain, target: self, action: #selector(insertChecklist))
            let rtl = UIBarButtonItem(title: "RTL", style: .plain, target: self, action: #selector(toggleRTL))
            let flex = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
            let done = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(doneTapped))

            toolbar.items = [smaller, larger, bold, italic, underline, bullet, check, rtl, flex, done]
            return toolbar
        }

        @objc private func decreaseFont() {
            parent.fontSize = max(9.0, parent.fontSize - 2.0)
            parent.onCommit()
        }

        @objc private func increaseFont() {
            parent.fontSize = min(72.0, parent.fontSize + 2.0)
            parent.onCommit()
        }

        @objc private func toggleBold() {
            parent.isBold.toggle()
            parent.onCommit()
        }

        @objc private func toggleItalic() {
            parent.isItalic.toggle()
            parent.onCommit()
        }

        @objc private func toggleUnderline() {
            parent.isUnderline.toggle()
            parent.onCommit()
        }

        @objc private func insertBullet() {
            appendPrefixToCurrentLine("• ")
        }

        @objc private func insertChecklist() {
            appendPrefixToCurrentLine("☐ ")
        }

        private func appendPrefixToCurrentLine(_ prefix: String) {
            if parent.text.isEmpty || parent.text.hasSuffix("\n") {
                parent.text += prefix
            } else {
                parent.text += "\n\(prefix)"
            }
            attachedTextView?.text = parent.text
            parent.onCommit()
        }

        @objc private func toggleRTL() {
            parent.isRTL.toggle()
            parent.onCommit()
        }

        @objc private func doneTapped() {
            attachedTextView?.resignFirstResponder()
            parent.onCommit()
            parent.onEndEditing()
        }
    }
}
