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
        applyProperties(to: tv, coordinator: context.coordinator, forceApply: true)
        return tv
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let maxCanvasScreenW = max(40, CGFloat(canvasWidth) * zoom)
        let targetW = proposal.width.map { min($0, maxCanvasScreenW) } ?? maxCanvasScreenW
        let fitted = uiView.sizeThatFits(CGSize(width: max(36, targetW), height: .greatestFiniteMagnitude))
        if let fixedH = proposal.height, fixedH > 0, onMeasuredCanvasHeight == nil {
            return CGSize(width: targetW, height: fixedH)
        }
        return CGSize(width: targetW, height: max(24, fitted.height))
    }

    public func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.parent = self
        applyProperties(to: uiView, coordinator: context.coordinator, forceApply: false)

        if isEditing != context.coordinator.lastRequestedEditing {
            context.coordinator.lastRequestedEditing = isEditing
            if isEditing {
                DispatchQueue.main.async { [weak uiView] in
                    guard let uiView, uiView.window != nil, !uiView.isFirstResponder else { return }
                    _ = uiView.becomeFirstResponder()
                }
            } else if uiView.isFirstResponder {
                DispatchQueue.main.async { [weak uiView] in
                    guard let uiView, uiView.isFirstResponder else { return }
                    uiView.resignFirstResponder()
                }
            }
        }
    }

    private func resolvedUIFont() -> UIFont {
        let sz = max(4.0, CGFloat(fontSize) * max(zoom, 0.1))
        var baseFont: UIFont
        if fontFamily == "Inter" || fontFamily == "System" {
            baseFont = UIFont.systemFont(ofSize: sz, weight: isBold ? .bold : .regular)
        } else if let direct = UIFont(name: fontFamily, size: sz) {
            baseFont = direct
        } else if let faceName = UIFont.fontNames(forFamilyName: fontFamily).first,
                  let familyFont = UIFont(name: faceName, size: sz) {
            baseFont = familyFont
        } else {
            let desc = UIFontDescriptor(fontAttributes: [.family: fontFamily])
            baseFont = UIFont(descriptor: desc, size: sz)
        }
        var traits: UIFontDescriptor.SymbolicTraits = []
        if isBold { traits.insert(.traitBold) }
        if isItalic { traits.insert(.traitItalic) }
        if !traits.isEmpty, let desc = baseFont.fontDescriptor.withSymbolicTraits(traits) {
            baseFont = UIFont(descriptor: desc, size: sz)
        }
        return baseFont
    }

    private func applyProperties(to tv: UITextView, coordinator: Coordinator, forceApply: Bool) {
        let pad: CGFloat = narrowMargins ? 2 : 6
        tv.textContainerInset = UIEdgeInsets(top: pad, left: pad, bottom: pad, right: pad)
        tv.isEditable = isEditing
        tv.isSelectable = isEditing
        tv.isUserInteractionEnabled = isEditing
        tv.textColor = UIColor(rgba: displayTextColor)

        if tv.text != text && tv.markedTextRange == nil && !tv.isFirstResponder {
            tv.text = text
        }

        let styleSig = "\(fontFamily)|\(Int((fontSize * 10).rounded()))|\(Int((zoom * 100).rounded()))|\(Int(canvasWidth.rounded()))|\(isBold)|\(isItalic)|\(isUnderline)|\(textAlignmentRaw)|\(isRTL)|\(narrowMargins)|\(displayTextColor.r),\(displayTextColor.g),\(displayTextColor.b)"
        guard forceApply || coordinator.lastStyleSignature != styleSig else { return }
        coordinator.lastStyleSignature = styleSig

        let font = resolvedUIFont()
        tv.font = font
        tv.textColor = UIColor(rgba: displayTextColor)
        tv.tintColor = UIColor.systemBlue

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

        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byWordWrapping
        para.alignment = tv.textAlignment
        para.baseWritingDirection = isRTL ? .rightToLeft : .leftToRight
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor(rgba: displayTextColor),
            .paragraphStyle: para
        ]
        if isUnderline {
            attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        tv.typingAttributes = attrs

        if tv.markedTextRange == nil && !(tv.text ?? "").isEmpty {
            let sel = tv.selectedRange
            let m = NSMutableAttributedString(string: tv.text ?? "", attributes: attrs)
            tv.attributedText = m
            let len = (tv.text as NSString?)?.length ?? 0
            let safeLoc = min(sel.location, len)
            let safeLen = min(sel.length, max(0, len - safeLoc))
            tv.selectedRange = NSRange(location: safeLoc, length: safeLen)
        }
    }

    @MainActor
    public final class Coordinator: NSObject, UITextViewDelegate {
        var parent: RichTextBoxHostView
        var lastRequestedEditing: Bool?
        var lastStyleSignature: String = ""
        var lastReportedHeight: Double = 0
        private weak var attachedTextView: UITextView?

        init(parent: RichTextBoxHostView) {
            self.parent = parent
        }

        public func textViewDidChange(_ textView: UITextView) {
            let latest = textView.text ?? ""
            let targetWidth = max(40, CGFloat(parent.canvasWidth) * max(parent.zoom, 0.1))
            let fitted = textView.sizeThatFits(CGSize(width: targetWidth, height: .greatestFiniteMagnitude))
            let canvasH = max(36.0, Double(fitted.height / max(parent.zoom, 0.1)) + 8.0)

            DispatchQueue.main.async { [weak self] in
                guard let self, self.parent.isEditing else { return }
                if self.parent.text != latest {
                    self.parent.text = latest
                }
                if abs(self.lastReportedHeight - canvasH) > 3.0 {
                    self.lastReportedHeight = canvasH
                    self.parent.onMeasuredCanvasHeight?(canvasH)
                }
                self.parent.onCommit()
            }
        }

        public func textViewDidEndEditing(_ textView: UITextView) {
            let latest = textView.text ?? ""
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.parent.text != latest {
                    self.parent.text = latest
                }
                self.parent.onCommit()
                self.parent.onEndEditing()
            }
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
