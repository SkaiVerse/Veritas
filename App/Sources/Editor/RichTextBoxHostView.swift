import SwiftUI
import UIKit
import DocumentModel

/// UIKit UITextView wrapper for the Type (`Tt`) tool ensuring iPadOS virtual keyboard opens automatically,
/// hardware keyboard typing works seamlessly, and a Notability-style formatting bar attaches above the keyboard.
public struct RichTextBoxHostView: UIViewRepresentable {
    @Binding public var text: String
    @Binding public var fontSize: Double
    @Binding public var isRTL: Bool
    @Binding public var narrowMargins: Bool
    @Binding public var color: ColorRGBA
    public let isEditing: Bool
    public let zoom: CGFloat
    public let displayTextColor: ColorRGBA
    public let onCommit: () -> Void
    public let onEndEditing: () -> Void

    public init(
        text: Binding<String>,
        fontSize: Binding<Double>,
        isRTL: Binding<Bool>,
        narrowMargins: Binding<Bool>,
        color: Binding<ColorRGBA>,
        isEditing: Bool,
        zoom: CGFloat,
        displayTextColor: ColorRGBA,
        onCommit: @escaping () -> Void,
        onEndEditing: @escaping () -> Void
    ) {
        self._text = text
        self._fontSize = fontSize
        self._isRTL = isRTL
        self._narrowMargins = narrowMargins
        self._color = color
        self.isEditing = isEditing
        self.zoom = zoom
        self.displayTextColor = displayTextColor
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
        tv.isScrollEnabled = true
        tv.autocorrectionType = .default
        tv.autocapitalizationType = .sentences
        tv.inputAccessoryView = context.coordinator.buildAccessoryToolbar(for: tv)
        applyProperties(to: tv)
        return tv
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

    private func applyProperties(to tv: UITextView) {
        tv.font = UIFont.systemFont(ofSize: max(10, CGFloat(fontSize) * zoom), weight: .regular)
        tv.textColor = UIColor(rgba: displayTextColor)
        tv.textAlignment = isRTL ? .right : .left
        tv.semanticContentAttribute = isRTL ? .forceRightToLeft : .forceLeftToRight
        let pad: CGFloat = narrowMargins ? 3 : 10
        tv.textContainerInset = UIEdgeInsets(top: pad, left: pad, bottom: pad, right: pad)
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
            parent.onCommit()
        }

        public func textViewDidEndEditing(_ textView: UITextView) {
            parent.onEndEditing()
        }

        func buildAccessoryToolbar(for textView: UITextView) -> UIView {
            self.attachedTextView = textView
            let toolbar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
            toolbar.autoresizingMask = .flexibleWidth

            let smaller = UIBarButtonItem(title: "A-", style: .plain, target: self, action: #selector(decreaseFont))
            let larger = UIBarButtonItem(title: "A+", style: .plain, target: self, action: #selector(increaseFont))
            let rtl = UIBarButtonItem(title: "RTL/LTR", style: .plain, target: self, action: #selector(toggleRTL))
            let margin = UIBarButtonItem(title: "Margins", style: .plain, target: self, action: #selector(toggleMargins))
            let flex = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
            let done = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(doneTapped))

            toolbar.items = [smaller, larger, rtl, margin, flex, done]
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

        @objc private func toggleRTL() {
            parent.isRTL.toggle()
            parent.onCommit()
        }

        @objc private func toggleMargins() {
            parent.narrowMargins.toggle()
            parent.onCommit()
        }

        @objc private func doneTapped() {
            attachedTextView?.resignFirstResponder()
            parent.onEndEditing()
        }
    }
}
