import SwiftUI
import Foundation
import DocumentModel

public struct CalculatorHistoryEntry: Identifiable, Codable, Hashable {
    public var id: UUID
    public var expression: String
    public var result: String
    public var date: Date

    public init(id: UUID = UUID(), expression: String, result: String, date: Date = Date()) {
        self.id = id
        self.expression = expression
        self.result = result
        self.date = date
    }
}

/// Draggable floating standard/scientific calculator with persistent History and Unit Converter.
public struct FloatingCalculatorView: View {
    @Binding public var isPresented: Bool
    public let palette: VeritasThemePalette
    public let onInsertResult: ((String) -> Void)?

    @State private var expression = ""
    @State private var displayValue = "0"
    @State private var justEvaluated = false
    @State private var isScientific = false
    @State private var isSecondMode = false
    @State private var isRadians = false
    @State private var memoryValue: Double = 0
    @State private var showHistory = false
    @State private var showConverter = false
    @State private var historySearch = ""
    @State private var history: [CalculatorHistoryEntry] = FloatingCalculatorView.loadHistory()
    @State private var cardOffset: CGSize = .zero
    @State private var dragBaseOffset: CGSize = .zero

    // Unit Converter state
    @State private var converterCategory: ConverterCategory = .length
    @State private var fromUnitIndex: Int = 0
    @State private var toUnitIndex: Int = 3
    @State private var converterInputText: String = "1"

    private static let historyDefaultsKey = "com.veritas.calculatorHistory.v1"

    public init(
        isPresented: Binding<Bool>,
        palette: VeritasThemePalette,
        onInsertResult: ((String) -> Void)? = nil
    ) {
        self._isPresented = isPresented
        self.palette = palette
        self.onInsertResult = onInsertResult
    }

    public var body: some View {
        let activePanel = showHistory || showConverter
        let panelW: CGFloat = activePanel ? max(isScientific ? 536 : 308, 308) : (isScientific ? 536 : 262)
        VStack(spacing: 10) {
            topControlsBar

            if showHistory {
                historyInlinePanel
            } else if showConverter {
                converterInlinePanel
            } else {
                // Display readout + expression
                VStack(alignment: .trailing, spacing: 2) {
                    HStack {
                        if isScientific {
                            Text(isRadians ? "RAD" : "DEG")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !expression.isEmpty {
                            Text(expression)
                                .font(.system(size: 13, weight: .medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Text(displayValue)
                        .font(.system(size: 38, weight: .regular, design: .rounded).monospacedDigit())
                        .foregroundStyle(Color.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.45)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(.horizontal, 8)
                .padding(.top, 2)

                if isScientific {
                    HStack(spacing: 8) {
                        scientificGrid
                        standardGrid
                    }
                } else {
                    standardGrid
                }
            }
        }
        .padding(14)
        .frame(width: panelW)
        .background(Color(red: 0.11, green: 0.11, blue: 0.12).opacity(0.96), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.38), radius: 18, y: 8)
        .offset(cardOffset)
        .gesture(
            DragGesture(minimumDistance: 3)
                .onChanged { val in
                    cardOffset = CGSize(
                        width: dragBaseOffset.width + val.translation.width,
                        height: dragBaseOffset.height + val.translation.height
                    )
                }
                .onEnded { _ in
                    dragBaseOffset = cardOffset
                }
        )
        .animation(.spring(response: 0.24, dampingFraction: 0.86), value: isScientific)
        .animation(.spring(response: 0.22, dampingFraction: 0.88), value: showHistory)
        .animation(.spring(response: 0.22, dampingFraction: 0.88), value: showConverter)
    }

    private var topControlsBar: some View {
        HStack {
            HStack(spacing: 6) {
                Button {
                    isScientific.toggle()
                } label: {
                    Image(systemName: "x.squareroot")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isScientific ? Color.orange : Color.white)
                        .frame(width: 32, height: 32)
                        .background(Color.white.opacity(isScientific ? 0.22 : 0.10), in: Circle())
                }
                .buttonStyle(.plain)

                HStack(spacing: 2) {
                    Button {
                        showHistory.toggle()
                        if showHistory { showConverter = false }
                    } label: {
                        Image(systemName: "clock")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(showHistory ? Color.orange : Color.white)
                            .frame(width: 34, height: 32)
                    }
                    .buttonStyle(.plain)

                    Button {
                        if let parsed = Double(displayValue), parsed.isFinite {
                            converterInputText = Self.formatNumber(parsed)
                        }
                        showConverter.toggle()
                        if showConverter { showHistory = false }
                    } label: {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(showConverter ? Color.orange : Color.white)
                            .frame(width: 34, height: 32)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 4)
                .background(Color.white.opacity(0.10), in: Capsule())
            }

            Spacer()

            HStack(spacing: 6) {
                if let onInsertResult {
                    Button {
                        onInsertResult(displayValue)
                    } label: {
                        Text("Insert")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 8)
                            .frame(height: 30)
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        UIPasteboard.general.string = displayValue
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.orange)
                            .frame(width: 28, height: 30)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        isPresented = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 6)
            .background(Color.white.opacity(0.10), in: Capsule())
        }
    }

    private var standardGrid: some View {
        let rows: [[CalcKey]] = [
            [.funcKey(expression.isEmpty && displayValue == "0" ? "AC" : "C"), .funcKey("+/-"), .funcKey("%"), .opKey("÷")],
            [.digit("7"), .digit("8"), .digit("9"), .opKey("×")],
            [.digit("4"), .digit("5"), .digit("6"), .opKey("-")],
            [.digit("1"), .digit("2"), .digit("3"), .opKey("+")],
            [.digit("0"), .digit("."), .backspace, .equals]
        ]
        return VStack(spacing: 7) {
            ForEach(0..<rows.count, id: \.self) { r in
                HStack(spacing: 7) {
                    ForEach(rows[r], id: \.id) { key in
                        calcButton(key, wide: false)
                    }
                }
            }
        }
    }

    private var scientificGrid: some View {
        let rows: [[CalcKey]] = [
            [.sci("("), .sci(")"), .sci("mc"), .sci("m+"), .sci("m-"), .sci("mr")],
            [.sci("2nd"), .sci(isSecondMode ? "x²" : "x²"), .sci("x³"), .sci("xʸ"), .sci(isSecondMode ? "2ˣ" : "eˣ"), .sci(isSecondMode ? "yˣ" : "10ˣ")],
            [.sci("1/x"), .sci("√x"), .sci("∛x"), .sci("ʸ√x"), .sci(isSecondMode ? "log₂" : "ln"), .sci("log₁₀")],
            [.sci("x!"), .sci(isSecondMode ? "sin⁻¹" : "sin"), .sci(isSecondMode ? "cos⁻¹" : "cos"), .sci(isSecondMode ? "tan⁻¹" : "tan"), .sci("e"), .sci("EE")],
            [.sci(isRadians ? "Deg" : "Rad"), .sci("sinh"), .sci("cosh"), .sci("tanh"), .sci("π"), .sci("Rand")]
        ]
        return VStack(spacing: 7) {
            ForEach(0..<rows.count, id: \.self) { r in
                HStack(spacing: 6) {
                    ForEach(rows[r], id: \.id) { key in
                        calcButton(key, compact: true)
                    }
                }
            }
        }
    }

    private func calcButton(_ key: CalcKey, wide: Bool = false, compact: Bool = false) -> some View {
        let w: CGFloat = compact ? 40 : 52
        let h: CGFloat = 42
        let bg: Color = {
            switch key.style {
            case .digit: return Color.white.opacity(0.16)
            case .function: return Color.white.opacity(0.28)
            case .operatorKey: return Color.orange.opacity(0.28)
            case .equals: return Color.orange
            case .scientific: return Color.white.opacity(0.11)
            }
        }()
        let fg: Color = (key.style == .operatorKey) ? Color.orange : Color.white
        return Button {
            handleKey(key)
        } label: {
            Group {
                if case .backspace = key {
                    Image(systemName: "delete.left")
                        .font(.system(size: 16, weight: .medium))
                } else {
                    Text(key.label)
                        .font(.system(size: compact ? 12 : 18, weight: key.style == .scientific ? .medium : .semibold, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .foregroundStyle(fg)
            .frame(width: w, height: h)
            .background(bg, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Key Handling & Math Evaluator

    private func handleKey(_ key: CalcKey) {
        switch key {
        case .digit(let ch):
            if justEvaluated {
                expression = ""
                displayValue = ch == "." ? "0." : ch
                justEvaluated = false
                return
            }
            if ch == "." {
                let lastToken = currentLastNumberToken()
                if lastToken.contains(".") { return }
                if expression.isEmpty && displayValue == "0" {
                    displayValue = "0."
                } else if displayValue == "0" && expression.isEmpty {
                    displayValue = "0."
                } else if expression.last.map({ "+-×÷(".contains($0) }) == true {
                    expression += "0."
                    displayValue = "0."
                } else {
                    expression += "."
                    displayValue = currentLastNumberToken().isEmpty ? (displayValue + ".") : currentLastNumberToken()
                }
                return
            }
            if expression.isEmpty && (displayValue == "0" || displayValue == "Error") {
                displayValue = ch
                expression = ch
            } else {
                expression += ch
                let tok = currentLastNumberToken()
                if !tok.isEmpty { displayValue = tok }
            }

        case .opKey(let op):
            justEvaluated = false
            if expression.isEmpty {
                expression = (displayValue == "Error" ? "0" : displayValue) + op
            } else if let last = expression.last, "+-×÷".contains(last) {
                expression.removeLast()
                expression.append(op)
            } else {
                expression.append(op)
            }

        case .backspace:
            if justEvaluated {
                expression = ""
                displayValue = "0"
                justEvaluated = false
                return
            }
            if !expression.isEmpty {
                expression.removeLast()
                let tok = currentLastNumberToken()
                displayValue = tok.isEmpty ? (expression.isEmpty ? "0" : expression) : tok
            } else {
                displayValue = "0"
            }

        case .funcKey(let label):
            if label == "AC" || label == "C" {
                if label == "C" && !expression.isEmpty {
                    expression = ""
                    displayValue = "0"
                } else {
                    expression = ""
                    displayValue = "0"
                }
                justEvaluated = false
            } else if label == "+/-" {
                if let val = Double(displayValue), val != 0 {
                    let toggled = Self.formatNumber(-val)
                    displayValue = toggled
                    replaceLastTokenOrExpression(with: toggled)
                }
            } else if label == "%" {
                if let val = Double(displayValue) {
                    let res = Self.formatNumber(val / 100.0)
                    displayValue = res
                    replaceLastTokenOrExpression(with: res)
                }
            }

        case .equals:
            let expr = expression.isEmpty ? displayValue : expression
            if let value = Self.evaluateExpression(expr), value.isFinite {
                let formatted = Self.formatNumber(value)
                let cleanExpr = expr
                displayValue = formatted
                expression = formatted
                justEvaluated = true
                if cleanExpr != formatted {
                    let entry = CalculatorHistoryEntry(expression: cleanExpr, result: formatted)
                    history.insert(entry, at: 0)
                    if history.count > 80 { history.removeLast(history.count - 80) }
                    Self.saveHistory(history)
                }
            } else {
                displayValue = "Error"
                justEvaluated = true
            }

        case .sci(let op):
            handleScientificKey(op)
        }
    }

    private func handleScientificKey(_ op: String) {
        let cur = Double(displayValue) ?? 0
        switch op {
        case "(", ")":
            if justEvaluated { expression = ""; justEvaluated = false }
            expression += op
        case "2nd":
            isSecondMode.toggle()
        case "Rad", "Deg":
            isRadians.toggle()
        case "mc": memoryValue = 0
        case "m+": memoryValue += cur
        case "m-": memoryValue -= cur
        case "mr":
            let s = Self.formatNumber(memoryValue)
            displayValue = s
            expression = justEvaluated ? s : (expression + s)
            justEvaluated = false
        case "π":
            let s = Self.formatNumber(Double.pi)
            displayValue = s
            expression = justEvaluated ? s : (expression + s)
            justEvaluated = false
        case "e":
            let s = Self.formatNumber(M_E)
            displayValue = s
            expression = justEvaluated ? s : (expression + s)
            justEvaluated = false
        case "Rand":
            let s = Self.formatNumber(Double.random(in: 0..<1))
            displayValue = s
            expression = justEvaluated ? s : (expression + s)
            justEvaluated = false
        case "xʸ", "yˣ":
            justEvaluated = false
            if expression.isEmpty { expression = displayValue }
            expression += "^"
        case "ʸ√x":
            justEvaluated = false
            if expression.isEmpty { expression = displayValue }
            expression += "^(1/"
        case "EE":
            justEvaluated = false
            if expression.isEmpty { expression = displayValue }
            expression += "×10^"
        default:
            let angleRad = isRadians ? cur : (cur * .pi / 180.0)
            let result: Double? = {
                switch op {
                case "x²": return cur * cur
                case "x³": return cur * cur * cur
                case "eˣ": return exp(cur)
                case "10ˣ": return pow(10.0, cur)
                case "2ˣ": return pow(2.0, cur)
                case "1/x": return cur == 0 ? nil : (1.0 / cur)
                case "√x": return cur < 0 ? nil : sqrt(cur)
                case "∛x": return cbrt(cur)
                case "ln": return cur <= 0 ? nil : log(cur)
                case "log₁₀": return cur <= 0 ? nil : log10(cur)
                case "log₂": return cur <= 0 ? nil : log2(cur)
                case "x!":
                    guard cur >= 0, cur <= 170, cur.rounded() == cur else { return nil }
                    return (1...max(1, Int(cur))).reduce(1.0) { $0 * Double($1) }
                case "sin": return sin(angleRad)
                case "cos": return cos(angleRad)
                case "tan": return tan(angleRad)
                case "sin⁻¹":
                    guard (-1.0...1.0).contains(cur) else { return nil }
                    let r = asin(cur)
                    return isRadians ? r : (r * 180.0 / .pi)
                case "cos⁻¹":
                    guard (-1.0...1.0).contains(cur) else { return nil }
                    let r = acos(cur)
                    return isRadians ? r : (r * 180.0 / .pi)
                case "tan⁻¹":
                    let r = atan(cur)
                    return isRadians ? r : (r * 180.0 / .pi)
                case "sinh": return sinh(cur)
                case "cosh": return cosh(cur)
                case "tanh": return tanh(cur)
                default: return nil
                }
            }()
            if let r = result, r.isFinite {
                let formatted = Self.formatNumber(r)
                let labelExpr = "\(op)(\(displayValue))"
                displayValue = formatted
                replaceLastTokenOrExpression(with: formatted)
                justEvaluated = true
                history.insert(CalculatorHistoryEntry(expression: labelExpr, result: formatted), at: 0)
                Self.saveHistory(history)
            } else {
                displayValue = "Error"
                justEvaluated = true
            }
        }
    }

    private func currentLastNumberToken() -> String {
        var chars: [Character] = []
        for c in expression.reversed() {
            if c.isNumber || c == "." {
                chars.append(c)
            } else {
                break
            }
        }
        return String(chars.reversed())
    }

    private func replaceLastTokenOrExpression(with replacement: String) {
        if expression.isEmpty || justEvaluated {
            expression = replacement
            return
        }
        while let last = expression.last, last.isNumber || last == "." || last == "-" {
            expression.removeLast()
            if expression.isEmpty || !expression.last!.isNumber { break }
        }
        expression += replacement
    }

    // MARK: - Recursive Descent Arithmetic Evaluator (+, -, ×, ÷, ^, parentheses)

    public static func evaluateExpression(_ raw: String) -> Double? {
        let cleaned = raw
            .replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: " ", with: "")
        guard !cleaned.isEmpty else { return nil }
        var parser = ExprParser(Array(cleaned))
        let val = parser.parseAddSub()
        return parser.isAtEnd ? val : nil
    }

    private struct ExprParser {
        let chars: [Character]
        var idx: Int = 0
        init(_ chars: [Character]) { self.chars = chars }
        var isAtEnd: Bool { idx >= chars.count }

        mutating func parseAddSub() -> Double? {
            guard var lhs = parseMulDiv() else { return nil }
            while !isAtEnd, chars[idx] == "+" || chars[idx] == "-" {
                let op = chars[idx]; idx += 1
                guard let rhs = parseMulDiv() else { return nil }
                lhs = (op == "+") ? (lhs + rhs) : (lhs - rhs)
            }
            return lhs
        }

        mutating func parseMulDiv() -> Double? {
            guard var lhs = parsePow() else { return nil }
            while !isAtEnd, chars[idx] == "*" || chars[idx] == "/" {
                let op = chars[idx]; idx += 1
                guard let rhs = parsePow() else { return nil }
                if op == "/" {
                    if rhs == 0 { return nil }
                    lhs /= rhs
                } else {
                    lhs *= rhs
                }
            }
            return lhs
        }

        mutating func parsePow() -> Double? {
            guard let base = parseUnary() else { return nil }
            if !isAtEnd && chars[idx] == "^" {
                idx += 1
                guard let expVal = parsePow() else { return nil }
                return pow(base, expVal)
            }
            return base
        }

        mutating func parseUnary() -> Double? {
            if !isAtEnd && chars[idx] == "-" {
                idx += 1
                return parseUnary().map { -$0 }
            }
            if !isAtEnd && chars[idx] == "+" {
                idx += 1
                return parseUnary()
            }
            return parsePrimary()
        }

        mutating func parsePrimary() -> Double? {
            guard !isAtEnd else { return nil }
            if chars[idx] == "(" {
                idx += 1
                guard let inner = parseAddSub() else { return nil }
                if !isAtEnd && chars[idx] == ")" { idx += 1 }
                return inner
            }
            let start = idx
            var sawDot = false
            while !isAtEnd && (chars[idx].isNumber || (!sawDot && chars[idx] == ".")) {
                if chars[idx] == "." { sawDot = true }
                idx += 1
            }
            guard idx > start else { return nil }
            return Double(String(chars[start..<idx]))
        }
    }

    public static func formatNumber(_ val: Double) -> String {
        if !val.isFinite { return "Error" }
        if abs(val) < 1e-12 { return "0" }
        if abs(val) >= 1e10 || (abs(val) > 0 && abs(val) < 1e-6) {
            return String(format: "%.6g", val)
        }
        let rounded = (val * 1_000_000_000.0).rounded() / 1_000_000_000.0
        if rounded.rounded() == rounded && abs(rounded) < 1e12 {
            return String(Int64(rounded))
        }
        var str = String(format: "%.9f", rounded)
        while str.contains(".") && (str.hasSuffix("0") || str.hasSuffix(".")) {
            let removed = str.removeLast()
            if removed == "." { break }
        }
        return str
    }

    // MARK: - Inline History & Unit Converter Panels (Always Anchored Inside Dragged Card)

    private var historyInlinePanel: some View {
        let filtered = historySearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? history
            : history.filter {
                $0.expression.localizedCaseInsensitiveContains(historySearch) ||
                $0.result.localizedCaseInsensitiveContains(historySearch)
            }
        return VStack(spacing: 10) {
            HStack {
                Menu {
                    Button("Clear History", role: .destructive) {
                        history.removeAll()
                        Self.saveHistory([])
                    }
                } label: {
                    Image(systemName: "ellipsis.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.white.opacity(0.65))
                }
                Spacer()
                Text("History")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.white)
                Spacer()
                Button {
                    showHistory = false
                } label: {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.55))
                TextField("Search", text: $historySearch)
                    .textFieldStyle(.plain)
                    .foregroundStyle(Color.white)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))

            if filtered.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "clock")
                        .font(.system(size: 26))
                        .foregroundStyle(.white.opacity(0.4))
                    Text("No History Yet")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))
                }
                .frame(maxWidth: .infinity, minHeight: 210)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(filtered) { item in
                            Button {
                                displayValue = item.result
                                expression = item.result
                                justEvaluated = true
                                showHistory = false
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.expression)
                                            .font(.caption)
                                            .foregroundStyle(.white.opacity(0.65))
                                        Text(item.result)
                                            .font(.subheadline.weight(.bold).monospacedDigit())
                                            .foregroundStyle(Color.white)
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.turn.down.left")
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(height: 220)
            }
        }
        .preferredColorScheme(.dark)
    }

    private var converterInlinePanel: some View {
        let units = converterCategory.units
        let safeFrom = min(fromUnitIndex, max(0, units.count - 1))
        let safeTo = min(toUnitIndex, max(0, units.count - 1))
        let inputVal = Double(converterInputText) ?? 0
        let convertedVal = Measurement(value: inputVal, unit: units[safeFrom].dimension).converted(to: units[safeTo].dimension).value
        let formattedOut = Self.formatNumber(convertedVal)

        return VStack(spacing: 10) {
            HStack {
                Button {
                    showConverter = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(.white.opacity(0.65))
                }
                .buttonStyle(.plain)
                Spacer()
                Text("Convert")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.white)
                Spacer()
                Button {
                    displayValue = formattedOut
                    expression = formattedOut
                    justEvaluated = true
                    showConverter = false
                } label: {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
            }

            HStack {
                Text("Type")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.75))
                Spacer()
                Picker("Type", selection: $converterCategory) {
                    ForEach(ConverterCategory.allCases, id: \.self) { cat in
                        Text(cat.rawValue).tag(cat)
                    }
                }
                .pickerStyle(.menu)
                .tint(.orange)
                .onChange(of: converterCategory) { _, newCat in
                    fromUnitIndex = 0
                    toUnitIndex = min(1, max(0, newCat.units.count - 1))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("From").font(.caption2).foregroundStyle(.white.opacity(0.6))
                    Spacer()
                    Picker("From", selection: $fromUnitIndex) {
                        ForEach(0..<units.count, id: \.self) { idx in
                            Text(units[idx].name).tag(idx)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(.orange)
                }
                TextField("0", text: $converterInputText)
                    .keyboardType(.decimalPad)
                    .font(.title3.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Color.white)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))

            Button {
                let tmp = fromUnitIndex
                fromUnitIndex = toUnitIndex
                toUnitIndex = tmp
            } label: {
                Image(systemName: "arrow.up.arrow.down.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(.orange)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("To").font(.caption2).foregroundStyle(.white.opacity(0.6))
                    Spacer()
                    Picker("To", selection: $toUnitIndex) {
                        ForEach(0..<units.count, id: \.self) { idx in
                            Text(units[idx].name).tag(idx)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(.orange)
                }
                HStack {
                    Text(formattedOut)
                        .font(.title3.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Color.white)
                    Spacer()
                    Button {
                        UIPasteboard.general.string = formattedOut
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .foregroundStyle(.orange)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
        }
        .preferredColorScheme(.dark)
    }

    private enum CalcKeyStyle {
        case digit, function, operatorKey, equals, scientific
    }

    private enum CalcKey: Hashable {
        case digit(String)
        case funcKey(String)
        case opKey(String)
        case sci(String)
        case backspace
        case equals

        var id: String {
            switch self {
            case .digit(let s): return "d_\(s)"
            case .funcKey(let s): return "f_\(s)"
            case .opKey(let s): return "o_\(s)"
            case .sci(let s): return "s_\(s)"
            case .backspace: return "bksp"
            case .equals: return "eq"
            }
        }

        var label: String {
            switch self {
            case .digit(let s), .funcKey(let s), .opKey(let s), .sci(let s): return s
            case .backspace: return "⌫"
            case .equals: return "="
            }
        }

        var style: CalcKeyStyle {
            switch self {
            case .digit: return .digit
            case .funcKey, .backspace: return .function
            case .opKey: return .operatorKey
            case .equals: return .equals
            case .sci: return .scientific
            }
        }
    }

    private enum ConverterCategory: String, CaseIterable {
        case length = "Length"
        case mass = "Weight & Mass"
        case temperature = "Temperature"
        case area = "Area"
        case volume = "Volume"
        case speed = "Speed"
        case time = "Time"
        case angle = "Angle"

        struct UnitOption {
            let name: String
            let dimension: Dimension
        }

        var units: [UnitOption] {
            switch self {
            case .length:
                return [
                    UnitOption(name: "Kilometers (km)", dimension: UnitLength.kilometers),
                    UnitOption(name: "Meters (m)", dimension: UnitLength.meters),
                    UnitOption(name: "Centimeters (cm)", dimension: UnitLength.centimeters),
                    UnitOption(name: "Nautical Miles (nmi)", dimension: UnitLength.nauticalMiles),
                    UnitOption(name: "Miles (mi)", dimension: UnitLength.miles),
                    UnitOption(name: "Feet (ft)", dimension: UnitLength.feet),
                    UnitOption(name: "Inches (in)", dimension: UnitLength.inches)
                ]
            case .mass:
                return [
                    UnitOption(name: "Kilograms (kg)", dimension: UnitMass.kilograms),
                    UnitOption(name: "Grams (g)", dimension: UnitMass.grams),
                    UnitOption(name: "Pounds (lb)", dimension: UnitMass.pounds),
                    UnitOption(name: "Ounces (oz)", dimension: UnitMass.ounces)
                ]
            case .temperature:
                return [
                    UnitOption(name: "Celsius (°C)", dimension: UnitTemperature.celsius),
                    UnitOption(name: "Fahrenheit (°F)", dimension: UnitTemperature.fahrenheit),
                    UnitOption(name: "Kelvin (K)", dimension: UnitTemperature.kelvin)
                ]
            case .area:
                return [
                    UnitOption(name: "Sq Meters (m²)", dimension: UnitArea.squareMeters),
                    UnitOption(name: "Sq Kilometers (km²)", dimension: UnitArea.squareKilometers),
                    UnitOption(name: "Sq Feet (ft²)", dimension: UnitArea.squareFeet),
                    UnitOption(name: "Acres", dimension: UnitArea.acres)
                ]
            case .volume:
                return [
                    UnitOption(name: "Liters (L)", dimension: UnitVolume.liters),
                    UnitOption(name: "Milliliters (mL)", dimension: UnitVolume.milliliters),
                    UnitOption(name: "Gallons (gal)", dimension: UnitVolume.gallons),
                    UnitOption(name: "Cups", dimension: UnitVolume.cups)
                ]
            case .speed:
                return [
                    UnitOption(name: "km/h", dimension: UnitSpeed.kilometersPerHour),
                    UnitOption(name: "m/s", dimension: UnitSpeed.metersPerSecond),
                    UnitOption(name: "mph", dimension: UnitSpeed.milesPerHour),
                    UnitOption(name: "Knots", dimension: UnitSpeed.knots)
                ]
            case .time:
                return [
                    UnitOption(name: "Seconds (s)", dimension: UnitDuration.seconds),
                    UnitOption(name: "Minutes (min)", dimension: UnitDuration.minutes),
                    UnitOption(name: "Hours (h)", dimension: UnitDuration.hours)
                ]
            case .angle:
                return [
                    UnitOption(name: "Degrees (°)", dimension: UnitAngle.degrees),
                    UnitOption(name: "Radians (rad)", dimension: UnitAngle.radians)
                ]
            }
        }
    }

    private static func loadHistory() -> [CalculatorHistoryEntry] {
        guard let data = UserDefaults.standard.data(forKey: historyDefaultsKey),
              let decoded = try? JSONDecoder().decode([CalculatorHistoryEntry].self, from: data) else {
            return []
        }
        return decoded
    }

    private static func saveHistory(_ items: [CalculatorHistoryEntry]) {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: historyDefaultsKey)
        }
    }
}
