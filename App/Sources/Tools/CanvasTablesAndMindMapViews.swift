import SwiftUI
import DocumentModel

public struct VeritasTableCellSelection: Equatable, Hashable, Sendable {
    public var tableID: UUID
    public var row: Int
    public var col: Int
    public init(tableID: UUID, row: Int, col: Int) {
        self.tableID = tableID
        self.row = row
        self.col = col
    }
}

public struct VeritasMindMapNodeSelection: Equatable, Hashable, Sendable {
    public var mapID: UUID
    public var nodeID: UUID
    public init(mapID: UUID, nodeID: UUID) {
        self.mapID = mapID
        self.nodeID = nodeID
    }
}

/// Combined canvas layer for Tables, Mind Maps, and Pins so `NoteEditorView` stays compact.
public struct CanvasRichObjectsOverlayLayer: View {
    @Binding public var document: VeritasDocument
    public let viewport: CanvasViewportTransform
    public let palette: VeritasThemePalette
    public let isDarkPaper: Bool
    public let contentMatchesTheme: Bool
    @Binding public var selectedTableID: UUID?
    @Binding public var editingCell: VeritasTableCellSelection?
    @Binding public var selectedNodeRef: VeritasMindMapNodeSelection?
    @Binding public var editingPinID: UUID?
    public var containerSize: CGSize = CGSize(width: 1024, height: 768)
    public var lassoShiftedMindMapIDs: Set<UUID> = []
    public var lassoShiftedPinIDs: Set<UUID> = []
    public var lassoDragTranslation: Vec2 = .zero
    public let clampTableRect: (RectD) -> RectD
    public var onDuplicatePin: ((UUID) -> Void)? = nil
    public let onPushUndo: () -> Void
    public let onSave: () -> Void

    public init(
        document: Binding<VeritasDocument>,
        viewport: CanvasViewportTransform,
        palette: VeritasThemePalette,
        isDarkPaper: Bool,
        contentMatchesTheme: Bool,
        selectedTableID: Binding<UUID?>,
        editingCell: Binding<VeritasTableCellSelection?>,
        selectedNodeRef: Binding<VeritasMindMapNodeSelection?>,
        editingPinID: Binding<UUID?>,
        containerSize: CGSize = CGSize(width: 1024, height: 768),
        lassoShiftedMindMapIDs: Set<UUID> = [],
        lassoShiftedPinIDs: Set<UUID> = [],
        lassoDragTranslation: Vec2 = .zero,
        clampTableRect: @escaping (RectD) -> RectD = { $0 },
        onDuplicatePin: ((UUID) -> Void)? = nil,
        onPushUndo: @escaping () -> Void,
        onSave: @escaping () -> Void
    ) {
        self._document = document
        self.viewport = viewport
        self.palette = palette
        self.isDarkPaper = isDarkPaper
        self.contentMatchesTheme = contentMatchesTheme
        self._selectedTableID = selectedTableID
        self._editingCell = editingCell
        self._selectedNodeRef = selectedNodeRef
        self._editingPinID = editingPinID
        self.containerSize = containerSize
        self.lassoShiftedMindMapIDs = lassoShiftedMindMapIDs
        self.lassoShiftedPinIDs = lassoShiftedPinIDs
        self.lassoDragTranslation = lassoDragTranslation
        self.clampTableRect = clampTableRect
        self.onDuplicatePin = onDuplicatePin
        self.onPushUndo = onPushUndo
        self.onSave = onSave
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            if !document.tables.isEmpty {
                VeritasTableOverlayLayer(
                    document: $document,
                    viewport: viewport,
                    palette: palette,
                    isDarkPaper: isDarkPaper,
                    contentMatchesTheme: contentMatchesTheme,
                    selectedTableID: $selectedTableID,
                    editingCell: $editingCell,
                    clampTableRect: clampTableRect,
                    onPushUndo: onPushUndo,
                    onSave: onSave
                )
            }
            if !document.mindMaps.isEmpty {
                VeritasMindMapOverlayLayer(
                    document: $document,
                    viewport: viewport,
                    palette: palette,
                    isDarkPaper: isDarkPaper,
                    selectedNodeRef: $selectedNodeRef,
                    lassoShiftedMindMapIDs: lassoShiftedMindMapIDs,
                    lassoDragTranslation: lassoDragTranslation,
                    onPushUndo: onPushUndo,
                    onSave: onSave
                )
            }
            if !document.pins.isEmpty {
                CanvasPinsOverlayLayer(
                    document: $document,
                    viewport: viewport,
                    palette: palette,
                    editingPinID: $editingPinID,
                    containerSize: containerSize,
                    lassoShiftedPinIDs: lassoShiftedPinIDs,
                    lassoDragTranslation: lassoDragTranslation,
                    onDuplicate: onDuplicatePin,
                    onPushUndo: onPushUndo,
                    onSave: onSave
                )
            }
        }
    }
}

/// Interactive Tables and Mind Maps layer for both Paged/Whiteboard canvas notes.
public struct VeritasTableOverlayLayer: View {
    @Binding public var document: VeritasDocument
    public let viewport: CanvasViewportTransform
    public let palette: VeritasThemePalette
    public let isDarkPaper: Bool
    public let contentMatchesTheme: Bool
    @Binding public var selectedTableID: UUID?
    @Binding public var editingCell: VeritasTableCellSelection?
    public let clampTableRect: (RectD) -> RectD
    public let onPushUndo: () -> Void
    public let onSave: () -> Void

    @State private var dragStartRect: RectD?
    @State private var showCellFillPopover = false
    @State private var showFormatMenu = false

    public init(
        document: Binding<VeritasDocument>,
        viewport: CanvasViewportTransform,
        palette: VeritasThemePalette,
        isDarkPaper: Bool,
        contentMatchesTheme: Bool,
        selectedTableID: Binding<UUID?>,
        editingCell: Binding<VeritasTableCellSelection?>,
        clampTableRect: @escaping (RectD) -> RectD = { $0 },
        onPushUndo: @escaping () -> Void,
        onSave: @escaping () -> Void
    ) {
        self._document = document
        self.viewport = viewport
        self.palette = palette
        self.isDarkPaper = isDarkPaper
        self.contentMatchesTheme = contentMatchesTheme
        self._selectedTableID = selectedTableID
        self._editingCell = editingCell
        self.clampTableRect = clampTableRect
        self.onPushUndo = onPushUndo
        self.onSave = onSave
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(document.tables, id: \.id) { table in
                tableCard(for: table)
            }
        }
    }

    @ViewBuilder
    private func tableCard(for table: VeritasTableObject) -> some View {
        let tl = viewport.canvasToView(Vec2(table.rect.x, table.rect.y))
        let w = max(90, CGFloat(table.rect.width) * viewport.zoom)
        let h = max(48, CGFloat(table.rect.height) * viewport.zoom)
        let isSel = (selectedTableID == table.id)
        let isEditingThisTable = (editingCell?.tableID == table.id)
        let activeBorder = isSel ? palette.accentBlue : Color(rgba: isDarkPaper && contentMatchesTheme ? table.borderColor.invertedForDarkPaper() : table.borderColor)

        ZStack(alignment: .topLeading) {
            // Grid body
            VStack(spacing: 0) {
                ForEach(0..<max(1, table.rows), id: \.self) { r in
                    HStack(spacing: 0) {
                        ForEach(0..<max(1, table.columns), id: \.self) { c in
                            tableCellView(table: table, row: r, col: c, isSel: isSel)
                        }
                    }
                }
            }
            .frame(width: w, height: h)
            .overlay(
                Rectangle()
                    .stroke(activeBorder, lineWidth: isSel ? 2.0 : max(1.0, CGFloat(table.borderWidth) * viewport.zoom))
                    .allowsHitTesting(false)
            )
            .contentShape(Rectangle())
            .onTapGesture {
                selectedTableID = table.id
            }
            .gesture(
                DragGesture(minimumDistance: 5, coordinateSpace: .named("EditorCanvasSpace"))
                    .onChanged { val in
                        guard isSel, !table.isLocked, editingCell == nil else { return }
                        if dragStartRect == nil {
                            onPushUndo()
                            dragStartRect = table.rect
                        }
                        if let base = dragStartRect,
                           let idx = document.tables.firstIndex(where: { $0.id == table.id }) {
                            let cand = RectD(
                                x: base.x + Double(val.translation.width / viewport.zoom),
                                y: base.y + Double(val.translation.height / viewport.zoom),
                                width: base.width,
                                height: base.height
                            )
                            document.tables[idx].rect = clampTableRect(cand)
                        }
                    }
                    .onEnded { _ in
                        dragStartRect = nil
                        document.modifiedAt = Date()
                        onSave()
                    }
            )

            // Selected Handles & Floating Action Bars
            if isSel && !table.isLocked {
                // Right "+" button to add Column
                Button {
                    guard let idx = document.tables.firstIndex(where: { $0.id == table.id }) else { return }
                    onPushUndo()
                    document.tables[idx].addColumn()
                    document.tables[idx].rect = clampTableRect(document.tables[idx].rect)
                    document.modifiedAt = Date()
                    onSave()
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(palette.accentBlue, Color.white)
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                        .shadow(color: .black.opacity(0.22), radius: 3)
                }
                .buttonStyle(.plain)
                .position(x: w + 18, y: h * 0.5)

                // Bottom "+" button to add Row
                Button {
                    guard let idx = document.tables.firstIndex(where: { $0.id == table.id }) else { return }
                    onPushUndo()
                    document.tables[idx].addRow()
                    document.tables[idx].rect = clampTableRect(document.tables[idx].rect)
                    document.modifiedAt = Date()
                    onSave()
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(palette.accentBlue, Color.white)
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                        .shadow(color: .black.opacity(0.22), radius: 3)
                }
                .buttonStyle(.plain)
                .position(x: w * 0.5, y: h + 18)

                // Bottom-right corner resize knob
                ZStack {
                    Color.clear.frame(width: 44, height: 44).contentShape(Rectangle())
                    Circle()
                        .fill(Color.white)
                        .overlay(Circle().stroke(palette.accentBlue, lineWidth: 2.2))
                        .frame(width: 14, height: 14)
                        .shadow(radius: 2)
                }
                .position(x: w, y: h)
                .highPriorityGesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .named("EditorCanvasSpace"))
                        .onChanged { val in
                            guard let idx = document.tables.firstIndex(where: { $0.id == table.id }) else { return }
                            if dragStartRect == nil {
                                onPushUndo()
                                dragStartRect = table.rect
                            }
                            if let base = dragStartRect {
                                let nw = max(Double(table.columns) * 56.0, base.width + Double(val.translation.width / viewport.zoom))
                                let nh = max(Double(table.rows) * 30.0, base.height + Double(val.translation.height / viewport.zoom))
                                document.tables[idx].rect = clampTableRect(RectD(x: base.x, y: base.y, width: nw, height: nh))
                            }
                        }
                        .onEnded { _ in
                            dragStartRect = nil
                            document.modifiedAt = Date()
                            onSave()
                        }
                )

                // Contextual Pill (Table-level vs Cell-level formatting)
                if isEditingThisTable, let ec = editingCell {
                    cellFormattingPill(tableID: table.id, row: ec.row, col: ec.col)
                        .position(x: w * 0.5, y: h + 46)
                } else {
                    tableActionPill(table: table)
                        .position(x: w * 0.5, y: -28)
                }
            }
        }
        .frame(width: w, height: h, alignment: .topLeading)
        .position(x: tl.x + w * 0.5, y: tl.y + h * 0.5)
        .zIndex(isSel ? 100_005 : table.zOrder)
    }

    @ViewBuilder
    private func tableCellView(table: VeritasTableObject, row: Int, col: Int, isSel: Bool) -> some View {
        let cell = table.cell(row: row, col: col)
        let isEditingThisCell = (editingCell?.tableID == table.id && editingCell?.row == row && editingCell?.col == col)
        let borderColor = isSel ? palette.accentBlue.opacity(0.6) : Color(rgba: isDarkPaper && contentMatchesTheme ? table.borderColor.invertedForDarkPaper() : table.borderColor)
        let defaultTextColor: Color = isDarkPaper ? .white : .black
        let textCol: Color = cell.textColor.map { Color(rgba: (isDarkPaper && contentMatchesTheme) ? $0.invertedForDarkPaper() : $0) } ?? defaultTextColor
        let align: Alignment = cell.alignmentRaw == 1 ? .center : (cell.alignmentRaw == 2 ? .trailing : .leading)
        let textAlign: TextAlignment = cell.alignmentRaw == 1 ? .center : (cell.alignmentRaw == 2 ? .trailing : .leading)

        ZStack(alignment: align) {
            if let fill = cell.fillColor {
                Color(rgba: fill)
            } else {
                Color.clear
            }

            if isEditingThisCell {
                TextField(
                    "",
                    text: Binding(
                        get: {
                            document.tables.first(where: { $0.id == table.id })?.cell(row: row, col: col).text ?? ""
                        },
                        set: { newVal in
                            if let idx = document.tables.firstIndex(where: { $0.id == table.id }) {
                                var updated = document.tables[idx].cell(row: row, col: col)
                                updated.text = newVal
                                document.tables[idx].updateCell(updated)
                                document.modifiedAt = Date()
                                onSave()
                            }
                        }
                    ),
                    axis: .vertical
                )
                .font(.system(
                    size: max(10, CGFloat(cell.fontSize) * viewport.zoom),
                    weight: cell.isBold ? .bold : .regular
                ))
                .italic(cell.isItalic)
                .underline(cell.isUnderline)
                .strikethrough(cell.isStrikethrough)
                .foregroundStyle(textCol)
                .multilineTextAlignment(textAlign)
                .padding(.horizontal, 6 * viewport.zoom)
                .padding(.vertical, 4 * viewport.zoom)
            } else {
                Text(cell.text)
                    .font(.system(
                        size: max(10, CGFloat(cell.fontSize) * viewport.zoom),
                        weight: cell.isBold ? .bold : .regular
                    ))
                    .italic(cell.isItalic)
                    .underline(cell.isUnderline)
                    .strikethrough(cell.isStrikethrough)
                    .foregroundStyle(textCol)
                    .multilineTextAlignment(textAlign)
                    .padding(.horizontal, 6 * viewport.zoom)
                    .padding(.vertical, 4 * viewport.zoom)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: align)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(
            Rectangle()
                .stroke(borderColor, lineWidth: isEditingThisCell ? 2.0 : max(0.75, CGFloat(table.borderWidth) * 0.7 * viewport.zoom))
                .allowsHitTesting(false)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            selectedTableID = table.id
            if isSel {
                editingCell = VeritasTableCellSelection(tableID: table.id, row: row, col: col)
            }
        }
    }

    private func tableActionPill(table: VeritasTableObject) -> some View {
        HStack(spacing: 10) {
            Button {
                editingCell = VeritasTableCellSelection(tableID: table.id, row: 0, col: 0)
            } label: {
                Label("Edit", systemImage: "pencil")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(minHeight: 32)
            }

            Menu {
                Section("Rows") {
                    Button {
                        mutateTable(tableID: table.id) { $0.insertRow(at: 0) }
                    } label: {
                        Label("Insert Row at Top", systemImage: "arrow.up.to.line")
                    }
                    Button {
                        mutateTable(tableID: table.id) { $0.addRow() }
                    } label: {
                        Label("Add Row at Bottom", systemImage: "arrow.down.to.line")
                    }
                    if table.rows > 1 {
                        Button(role: .destructive) {
                            mutateTable(tableID: table.id) { $0.removeRow(at: $0.rows - 1) }
                        } label: {
                            Label("Delete Bottom Row", systemImage: "minus.rectangle")
                        }
                    }
                }
                Section("Columns") {
                    Button {
                        mutateTable(tableID: table.id) { $0.insertColumn(at: 0) }
                    } label: {
                        Label("Insert Column Left", systemImage: "arrow.left.to.line")
                    }
                    Button {
                        mutateTable(tableID: table.id) { $0.addColumn() }
                    } label: {
                        Label("Add Column Right", systemImage: "arrow.right.to.line")
                    }
                    if table.columns > 1 {
                        Button(role: .destructive) {
                            mutateTable(tableID: table.id) { $0.removeColumn(at: $0.columns - 1) }
                        } label: {
                            Label("Delete Rightmost Column", systemImage: "minus.rectangle.portrait")
                        }
                    }
                }
            } label: {
                Label("Rows & Cols", systemImage: "tablecells")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 8)
                    .frame(minHeight: 32)
                    .background(Color.primary.opacity(0.08), in: Capsule())
            }

            Button {
                guard let idx = document.tables.firstIndex(where: { $0.id == table.id }) else { return }
                onPushUndo()
                var copy = document.tables[idx]
                copy.id = UUID()
                copy.rect.x += 24
                copy.rect.y += 24
                copy.rect = clampTableRect(copy.rect)
                document.tables.append(copy)
                selectedTableID = copy.id
                onSave()
            } label: {
                Image(systemName: "plus.square.on.square")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 32, height: 32)
            }
            Button(role: .destructive) {
                onPushUndo()
                document.tables.removeAll { $0.id == table.id }
                selectedTableID = nil
                editingCell = nil
                onSave()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.red)
                    .frame(width: 32, height: 32)
            }
            Button {
                selectedTableID = nil
                editingCell = nil
            } label: {
                Text("Done")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(palette.accentBlue)
                    .padding(.horizontal, 6)
                    .frame(minHeight: 32)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.pillIcon)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(palette.pillBackground, in: Capsule())
        .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
        .fixedSize()
    }

    private func cellFormattingPill(tableID: UUID, row: Int, col: Int) -> some View {
        let table = document.tables.first(where: { $0.id == tableID })
        let cell = table?.cell(row: row, col: col) ?? VeritasTableCell(row: row, col: col)
        return HStack(spacing: 10) {
            Text("R\(row + 1)C\(col + 1)")
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.07), in: Capsule())

            Button {
                showCellFillPopover.toggle()
            } label: {
                Circle()
                    .fill(cell.fillColor.map { Color(rgba: $0) } ?? Color.clear)
                    .overlay(Circle().stroke(palette.pillBorder, lineWidth: 1.5))
                    .frame(width: 24, height: 24)
            }
            .popover(isPresented: $showCellFillPopover) {
                VStack(spacing: 10) {
                    Text("Cell Fill Color").font(.caption.weight(.semibold))
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(28), spacing: 8), count: 6), spacing: 8) {
                        Button {
                            mutateCell(tableID: tableID, row: row, col: col) { $0.fillColor = nil }
                            showCellFillPopover = false
                        } label: {
                            Image(systemName: "nosign")
                                .font(.system(size: 14, weight: .semibold))
                                .frame(width: 26, height: 26)
                                .background(Color.secondary.opacity(0.15), in: Circle())
                        }
                        .buttonStyle(.plain)
                        ForEach(ToolbarToolStyleState.palette24Hex.prefix(23), id: \.self) { hex in
                            Button {
                                mutateCell(tableID: tableID, row: row, col: col) { $0.fillColor = ColorRGBA(hex: hex) }
                            } label: {
                                Circle()
                                    .fill(Color(rgba: ColorRGBA(hex: hex)))
                                    .frame(width: 26, height: 26)
                                    .overlay(Circle().stroke(Color.primary.opacity(0.2), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(14)
            }

            HStack(spacing: 6) {
                Button("-") {
                    mutateCell(tableID: tableID, row: row, col: col) { $0.fontSize = max(9, $0.fontSize - 1) }
                }
                .frame(width: 26, height: 28)
                Text("\(Int(cell.fontSize.rounded()))")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .frame(minWidth: 22)
                Button("+") {
                    mutateCell(tableID: tableID, row: row, col: col) { $0.fontSize = min(48, $0.fontSize + 1) }
                }
                .frame(width: 26, height: 28)
            }

            Menu {
                Button { mutateCell(tableID: tableID, row: row, col: col) { $0.isBold.toggle() } } label: {
                    Label("Bold", systemImage: cell.isBold ? "checkmark" : "bold")
                }
                Button { mutateCell(tableID: tableID, row: row, col: col) { $0.isItalic.toggle() } } label: {
                    Label("Italic", systemImage: cell.isItalic ? "checkmark" : "italic")
                }
                Button { mutateCell(tableID: tableID, row: row, col: col) { $0.isUnderline.toggle() } } label: {
                    Label("Underline", systemImage: cell.isUnderline ? "checkmark" : "underline")
                }
                Button { mutateCell(tableID: tableID, row: row, col: col) { $0.isStrikethrough.toggle() } } label: {
                    Label("Strikethrough", systemImage: cell.isStrikethrough ? "checkmark" : "strikethrough")
                }
                Divider()
                Menu("Alignment") {
                    Button { mutateCell(tableID: tableID, row: row, col: col) { $0.alignmentRaw = 0 } } label: {
                        Label("Left-aligned", systemImage: cell.alignmentRaw == 0 ? "checkmark" : "text.alignleft")
                    }
                    Button { mutateCell(tableID: tableID, row: row, col: col) { $0.alignmentRaw = 1 } } label: {
                        Label("Centered", systemImage: cell.alignmentRaw == 1 ? "checkmark" : "text.aligncenter")
                    }
                    Button { mutateCell(tableID: tableID, row: row, col: col) { $0.alignmentRaw = 2 } } label: {
                        Label("Right-aligned", systemImage: cell.alignmentRaw == 2 ? "checkmark" : "text.alignright")
                    }
                }
            } label: {
                Text("BIU")
                    .font(.system(size: 13, weight: .bold))
                    .frame(minWidth: 32, minHeight: 32)
            }

            Menu {
                Section("Row \(row + 1)") {
                    Button {
                        mutateTable(tableID: tableID) { $0.insertRow(at: row) }
                        editingCell = VeritasTableCellSelection(tableID: tableID, row: row + 1, col: col)
                    } label: {
                        Label("Insert Row Above", systemImage: "arrow.up.to.line")
                    }
                    Button {
                        mutateTable(tableID: tableID) { $0.insertRow(at: row + 1) }
                    } label: {
                        Label("Insert Row Below", systemImage: "arrow.down.to.line")
                    }
                    if (table?.rows ?? 1) > 1 {
                        Button(role: .destructive) {
                            mutateTable(tableID: tableID) { $0.removeRow(at: row) }
                            editingCell = nil
                        } label: {
                            Label("Delete Row \(row + 1)", systemImage: "minus.rectangle")
                        }
                    }
                }
                Section("Column \(col + 1)") {
                    Button {
                        mutateTable(tableID: tableID) { $0.insertColumn(at: col) }
                        editingCell = VeritasTableCellSelection(tableID: tableID, row: row, col: col + 1)
                    } label: {
                        Label("Insert Column Left", systemImage: "arrow.left.to.line")
                    }
                    Button {
                        mutateTable(tableID: tableID) { $0.insertColumn(at: col + 1) }
                    } label: {
                        Label("Insert Column Right", systemImage: "arrow.right.to.line")
                    }
                    if (table?.columns ?? 1) > 1 {
                        Button(role: .destructive) {
                            mutateTable(tableID: tableID) { $0.removeColumn(at: col) }
                            editingCell = nil
                        } label: {
                            Label("Delete Column \(col + 1)", systemImage: "minus.rectangle.portrait")
                        }
                    }
                }
            } label: {
                Label("Row/Col", systemImage: "tablecells")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 8)
                    .frame(minHeight: 32)
                    .background(Color.primary.opacity(0.08), in: Capsule())
            }

            Button {
                mutateCell(tableID: tableID, row: row, col: col) { $0.text = "" }
            } label: {
                Image(systemName: "eraser")
                    .font(.system(size: 15))
                    .frame(width: 30, height: 32)
            }

            Button {
                editingCell = nil
            } label: {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(palette.accentBlue)
                    .frame(width: 30, height: 32)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.pillIcon)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(palette.pillBackground, in: Capsule())
        .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
        .fixedSize()
    }

    private func mutateTable(tableID: UUID, transform: (inout VeritasTableObject) -> Void) {
        guard let idx = document.tables.firstIndex(where: { $0.id == tableID }) else { return }
        onPushUndo()
        transform(&document.tables[idx])
        document.tables[idx].rect = clampTableRect(document.tables[idx].rect)
        document.modifiedAt = Date()
        onSave()
    }

    private func mutateCell(tableID: UUID, row: Int, col: Int, transform: (inout VeritasTableCell) -> Void) {
        guard let idx = document.tables.firstIndex(where: { $0.id == tableID }) else { return }
        onPushUndo()
        var cell = document.tables[idx].cell(row: row, col: col)
        transform(&cell)
        document.tables[idx].updateCell(cell)
        document.modifiedAt = Date()
        onSave()
    }
}

/// Interactive canvas Mind Map renderer and node editor (cubic Bezier connectors + draggable topic bubbles).
public struct VeritasMindMapOverlayLayer: View {
    @Binding public var document: VeritasDocument
    public let viewport: CanvasViewportTransform
    public let palette: VeritasThemePalette
    public let isDarkPaper: Bool
    @Binding public var selectedNodeRef: VeritasMindMapNodeSelection?
    public var lassoShiftedMindMapIDs: Set<UUID> = []
    public var lassoDragTranslation: Vec2 = .zero
    public let onPushUndo: () -> Void
    public let onSave: () -> Void

    @State private var dragStartPositions: [UUID: Vec2] = [:]
    @State private var descendantBasePositions: [UUID: [(id: UUID, pos: Vec2)]] = [:]
    @State private var editingNodeTitle = ""
    @State private var showEditNodeAlert = false
    @State private var showNodeColorPopover = false

    public init(
        document: Binding<VeritasDocument>,
        viewport: CanvasViewportTransform,
        palette: VeritasThemePalette,
        isDarkPaper: Bool,
        selectedNodeRef: Binding<VeritasMindMapNodeSelection?>,
        lassoShiftedMindMapIDs: Set<UUID> = [],
        lassoDragTranslation: Vec2 = .zero,
        onPushUndo: @escaping () -> Void,
        onSave: @escaping () -> Void
    ) {
        self._document = document
        self.viewport = viewport
        self.palette = palette
        self.isDarkPaper = isDarkPaper
        self._selectedNodeRef = selectedNodeRef
        self.lassoShiftedMindMapIDs = lassoShiftedMindMapIDs
        self.lassoDragTranslation = lassoDragTranslation
        self.onPushUndo = onPushUndo
        self.onSave = onSave
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            // Smooth cubic Bezier branch connectors
            Canvas { ctx, _ in
                for map in document.mindMaps {
                    let delta = lassoShiftedMindMapIDs.contains(map.id) ? lassoDragTranslation : .zero
                    let visible = visibleNodes(in: map)
                    let nodeByID = Dictionary(uniqueKeysWithValues: visible.map { ($0.id, $0) })
                    for node in visible {
                        guard let pid = node.parentId, let parent = nodeByID[pid] else { continue }
                        let p0 = viewport.canvasToView(parent.position + delta)
                        let p1 = viewport.canvasToView(node.position + delta)
                        let midX = (p0.x + p1.x) * 0.5
                        var path = Path()
                        path.move(to: p0)
                        path.addCurve(
                            to: p1,
                            control1: CGPoint(x: midX, y: p0.y),
                            control2: CGPoint(x: midX, y: p1.y)
                        )
                        ctx.stroke(
                            path,
                            with: .color(Color(rgba: node.color).opacity(0.85)),
                            style: StrokeStyle(lineWidth: max(1.8, 2.6 * viewport.zoom), lineCap: .round)
                        )
                    }
                }
            }
            .allowsHitTesting(false)

            // Interactive draggable node bubbles
            ForEach(document.mindMaps, id: \.id) { map in
                let visible = visibleNodes(in: map)
                ForEach(visible, id: \.id) { node in
                    mindMapNodeBubble(map: map, node: node)
                }
            }
        }
        .alert("Edit Mind Map Topic", isPresented: $showEditNodeAlert) {
            TextField("Topic", text: $editingNodeTitle)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                guard let sel = selectedNodeRef,
                      let mIdx = document.mindMaps.firstIndex(where: { $0.id == sel.mapID }),
                      let nIdx = document.mindMaps[mIdx].nodes.firstIndex(where: { $0.id == sel.nodeID }) else { return }
                let clean = editingNodeTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty else { return }
                onPushUndo()
                document.mindMaps[mIdx].nodes[nIdx].text = clean
                document.modifiedAt = Date()
                onSave()
            }
        }
    }

    private func visibleNodes(in map: VeritasMindMapObject) -> [VeritasMindMapNode] {
        let byID = Dictionary(uniqueKeysWithValues: map.nodes.map { ($0.id, $0) })
        func isHidden(_ node: VeritasMindMapNode) -> Bool {
            var cur = node.parentId
            var depth = 0
            while let pid = cur, let p = byID[pid], depth < 32 {
                if p.isCollapsed { return true }
                cur = p.parentId
                depth += 1
            }
            return false
        }
        return map.nodes.filter { !isHidden($0) }
    }

    @ViewBuilder
    private func mindMapNodeBubble(map: VeritasMindMapObject, node: VeritasMindMapNode) -> some View {
        let isLassoSelected = lassoShiftedMindMapIDs.contains(map.id)
        let delta = isLassoSelected ? lassoDragTranslation : .zero
        let pos = viewport.canvasToView(node.position + delta)
        let isSel = (selectedNodeRef?.mapID == map.id && selectedNodeRef?.nodeID == node.id)
        let isRoot = (node.parentId == nil)
        let nodeColor = Color(rgba: node.color)
        let childCount = map.nodes.filter { $0.parentId == node.id }.count
        let cornerR: CGFloat = node.shapeStyle == 0 ? 999 : (node.shapeStyle == 2 ? 999 : 12 * viewport.zoom)

        ZStack {
            HStack(spacing: 5) {
                Text(node.text)
                    .font(.system(
                        size: max(11, (isRoot ? 15 : 13) * viewport.zoom),
                        weight: isRoot ? .bold : .semibold,
                        design: .rounded
                    ))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                if node.isCollapsed && childCount > 0 {
                    Text("+\(childCount)")
                        .font(.caption2.bold())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.26), in: Capsule())
                        .foregroundStyle(.white)
                }
            }
            .padding(.horizontal, max(10, 14 * viewport.zoom))
            .padding(.vertical, max(6, 9 * viewport.zoom))
            .background(
                RoundedRectangle(cornerRadius: cornerR, style: .continuous)
                    .fill(nodeColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerR, style: .continuous)
                    .stroke(
                        isLassoSelected ? palette.accentBlue : (isSel ? Color.white : Color.black.opacity(0.18)),
                        lineWidth: (isLassoSelected || isSel) ? 2.5 : 1
                    )
            )
            .shadow(color: nodeColor.opacity(0.32), radius: isSel ? 8 : 4, y: 2)
            .onTapGesture(count: 2) {
                selectedNodeRef = VeritasMindMapNodeSelection(mapID: map.id, nodeID: node.id)
                editingNodeTitle = node.text
                showEditNodeAlert = true
            }
            .onTapGesture(count: 1) {
                selectedNodeRef = VeritasMindMapNodeSelection(mapID: map.id, nodeID: node.id)
            }
            .gesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .named("EditorCanvasSpace"))
                    .onChanged { val in
                        selectedNodeRef = VeritasMindMapNodeSelection(mapID: map.id, nodeID: node.id)
                        guard !map.isLocked else { return }
                        if dragStartPositions[node.id] == nil {
                            onPushUndo()
                            dragStartPositions[node.id] = node.position
                            if node.isCollapsed,
                               let currentMap = document.mindMaps.first(where: { $0.id == map.id }) {
                                let descIDs = descendantNodeIDs(of: node.id, in: currentMap)
                                descendantBasePositions[node.id] = currentMap.nodes
                                    .filter { descIDs.contains($0.id) }
                                    .map { ($0.id, $0.position) }
                            }
                        }
                        let dx = Double(val.translation.width / viewport.zoom)
                        let dy = Double(val.translation.height / viewport.zoom)
                        if let base = dragStartPositions[node.id],
                           let mIdx = document.mindMaps.firstIndex(where: { $0.id == map.id }) {
                            if let nIdx = document.mindMaps[mIdx].nodes.firstIndex(where: { $0.id == node.id }) {
                                document.mindMaps[mIdx].nodes[nIdx].position = Vec2(base.x + dx, base.y + dy)
                            }
                            if let descBases = descendantBasePositions[node.id] {
                                for entry in descBases {
                                    if let dIdx = document.mindMaps[mIdx].nodes.firstIndex(where: { $0.id == entry.id }) {
                                        document.mindMaps[mIdx].nodes[dIdx].position = Vec2(entry.pos.x + dx, entry.pos.y + dy)
                                    }
                                }
                            }
                        }
                    }
                    .onEnded { _ in
                        dragStartPositions.removeValue(forKey: node.id)
                        descendantBasePositions.removeValue(forKey: node.id)
                        document.modifiedAt = Date()
                        onSave()
                    }
            )

            if isSel {
                nodeActionBar(map: map, node: node)
                    .offset(y: -44)
            }
        }
        .position(pos)
        .zIndex(isSel ? 100_006 : map.zOrder)
    }

    private func nodeActionBar(map: VeritasMindMapObject, node: VeritasMindMapNode) -> some View {
        HStack(spacing: 10) {
            Button {
                editingNodeTitle = node.text
                showEditNodeAlert = true
            } label: {
                Image(systemName: "pencil")
            }

            Button {
                addChildNode(mapID: map.id, parentNode: node)
            } label: {
                Label("Child", systemImage: "plus.circle")
                    .labelStyle(.titleAndIcon)
                    .font(.caption.weight(.semibold))
            }

            if node.parentId != nil {
                Button {
                    addSiblingNode(mapID: map.id, siblingOf: node)
                } label: {
                    Label("Sibling", systemImage: "arrow.branch")
                        .labelStyle(.titleAndIcon)
                        .font(.caption.weight(.semibold))
                }
            }

            Button {
                showNodeColorPopover.toggle()
            } label: {
                Circle()
                    .fill(Color(rgba: node.color))
                    .frame(width: 18, height: 18)
                    .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
            }
            .popover(isPresented: $showNodeColorPopover) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 8), count: 6), spacing: 8) {
                    ForEach(ToolbarToolStyleState.palette24Hex, id: \.self) { hex in
                        Button {
                            guard let mIdx = document.mindMaps.firstIndex(where: { $0.id == map.id }),
                                  let nIdx = document.mindMaps[mIdx].nodes.firstIndex(where: { $0.id == node.id }) else { return }
                            onPushUndo()
                            document.mindMaps[mIdx].nodes[nIdx].color = ColorRGBA(hex: hex)
                            onSave()
                            showNodeColorPopover = false
                        } label: {
                            Circle()
                                .fill(Color(rgba: ColorRGBA(hex: hex)))
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(12)
            }

            if map.nodes.contains(where: { $0.parentId == node.id }) {
                Button {
                    guard let mIdx = document.mindMaps.firstIndex(where: { $0.id == map.id }),
                          let nIdx = document.mindMaps[mIdx].nodes.firstIndex(where: { $0.id == node.id }) else { return }
                    onPushUndo()
                    document.mindMaps[mIdx].nodes[nIdx].isCollapsed.toggle()
                    onSave()
                } label: {
                    Image(systemName: node.isCollapsed ? "chevron.down.circle" : "chevron.up.circle")
                }
            }

            Button(role: .destructive) {
                deleteNodeOrMap(mapID: map.id, nodeID: node.id)
            } label: {
                Image(systemName: "trash").foregroundStyle(.red)
            }

            Button {
                selectedNodeRef = nil
            } label: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(palette.accentBlue)
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(palette.pillIcon)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(palette.pillBackground, in: Capsule())
        .overlay(Capsule().stroke(palette.pillBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
        .fixedSize()
    }

    private func addChildNode(mapID: UUID, parentNode: VeritasMindMapNode) {
        guard let mIdx = document.mindMaps.firstIndex(where: { $0.id == mapID }) else { return }
        onPushUndo()
        document.mindMaps[mIdx].nodes = document.mindMaps[mIdx].nodes.map { n in
            var copy = n
            if copy.id == parentNode.id { copy.isCollapsed = false }
            return copy
        }
        let existingChildren = document.mindMaps[mIdx].nodes.filter { $0.parentId == parentNode.id }
        let rootPos = document.mindMaps[mIdx].nodes.first(where: { $0.parentId == nil })?.position ?? parentNode.position
        let goLeft = parentNode.position.x < rootPos.x - 10
        let dx = goLeft ? -160.0 : 160.0
        let dy = Double(existingChildren.count) * 56.0 - (existingChildren.isEmpty ? 0 : 28.0)
        let newNode = VeritasMindMapNode(
            parentId: parentNode.id,
            text: "Subtopic \(existingChildren.count + 1)",
            position: Vec2(parentNode.position.x + dx, parentNode.position.y + dy),
            color: parentNode.parentId == nil ? ColorRGBA(hex: "#009688") : parentNode.color
        )
        document.mindMaps[mIdx].nodes.append(newNode)
        selectedNodeRef = VeritasMindMapNodeSelection(mapID: mapID, nodeID: newNode.id)
        document.modifiedAt = Date()
        onSave()
    }

    private func addSiblingNode(mapID: UUID, siblingOf node: VeritasMindMapNode) {
        guard let pid = node.parentId,
              let mIdx = document.mindMaps.firstIndex(where: { $0.id == mapID }),
              let parent = document.mindMaps[mIdx].nodes.first(where: { $0.id == pid }) else { return }
        addChildNode(mapID: mapID, parentNode: parent)
    }

    private func deleteNodeOrMap(mapID: UUID, nodeID: UUID) {
        guard let mIdx = document.mindMaps.firstIndex(where: { $0.id == mapID }),
              let target = document.mindMaps[mIdx].nodes.first(where: { $0.id == nodeID }) else { return }
        onPushUndo()
        if target.parentId == nil {
            document.mindMaps.remove(at: mIdx)
            selectedNodeRef = nil
        } else {
            var toRemove: Set<UUID> = [nodeID]
            var changed = true
            while changed {
                changed = false
                for n in document.mindMaps[mIdx].nodes {
                    if let pid = n.parentId, toRemove.contains(pid), !toRemove.contains(n.id) {
                        toRemove.insert(n.id)
                        changed = true
                    }
                }
            }
            document.mindMaps[mIdx].nodes.removeAll { toRemove.contains($0.id) }
            selectedNodeRef = nil
        }
        document.modifiedAt = Date()
        onSave()
    }

    private func descendantNodeIDs(of rootID: UUID, in map: VeritasMindMapObject) -> Set<UUID> {
        var result: Set<UUID> = []
        var frontier: Set<UUID> = [rootID]
        while !frontier.isEmpty {
            var next: Set<UUID> = []
            for n in map.nodes {
                if let pid = n.parentId, frontier.contains(pid), !result.contains(n.id) {
                    result.insert(n.id)
                    next.insert(n.id)
                }
            }
            frontier = next
        }
        return result
    }
}
