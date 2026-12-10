import SwiftUI
import DocumentModel

/// Renders interactive Pins on the canvas (tap to edit, drag to move) + Pins List Panel & Edit Pin Popover.
public struct CanvasPinsOverlayLayer: View {
    @Binding public var document: VeritasDocument
    public let viewport: CanvasViewportTransform
    public let palette: VeritasThemePalette
    @Binding public var editingPinID: UUID?
    public let onPushUndo: () -> Void
    public let onSave: () -> Void

    @State private var dragStartPos: [UUID: Vec2] = [:]

    public init(
        document: Binding<VeritasDocument>,
        viewport: CanvasViewportTransform,
        palette: VeritasThemePalette,
        editingPinID: Binding<UUID?>,
        onPushUndo: @escaping () -> Void,
        onSave: @escaping () -> Void
    ) {
        self._document = document
        self.viewport = viewport
        self.palette = palette
        self._editingPinID = editingPinID
        self.onPushUndo = onPushUndo
        self.onSave = onSave
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(document.pins, id: \.id) { pin in
                let screenPos = viewport.canvasToView(pin.position)
                let col = Color(rgba: pin.color)
                let isEditing = (editingPinID == pin.id)

                VStack(spacing: 3) {
                    Image(systemName: pin.iconName)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(pinContrastForeground(for: pin.color))
                        .frame(width: 28, height: 28)
                        .background(col, in: Circle())
                        .overlay(Circle().stroke(isEditing ? Color.white : Color.black.opacity(0.22), lineWidth: isEditing ? 2.5 : 1))
                        .shadow(color: .black.opacity(0.28), radius: 4, y: 2)

                    if pin.showTitle && !pin.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(pin.title)
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(col)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.black.opacity(0.45), in: Capsule())
                            .lineLimit(1)
                    }
                }
                .position(screenPos)
                .contentShape(Rectangle().size(width: 60, height: 52))
                .onTapGesture {
                    editingPinID = pin.id
                }
                .gesture(
                    DragGesture(minimumDistance: 4, coordinateSpace: .named("EditorCanvasSpace"))
                        .onChanged { val in
                            if dragStartPos[pin.id] == nil {
                                onPushUndo()
                                dragStartPos[pin.id] = pin.position
                            }
                            if let base = dragStartPos[pin.id],
                               let idx = document.pins.firstIndex(where: { $0.id == pin.id }) {
                                document.pins[idx].position = Vec2(
                                    base.x + Double(val.translation.width / viewport.zoom),
                                    base.y + Double(val.translation.height / viewport.zoom)
                                )
                            }
                        }
                        .onEnded { _ in
                            dragStartPos.removeValue(forKey: pin.id)
                            document.modifiedAt = Date()
                            onSave()
                        }
                )
                .popover(isPresented: Binding(
                    get: { editingPinID == pin.id },
                    set: { if !$0 { editingPinID = nil } }
                )) {
                    if let idx = document.pins.firstIndex(where: { $0.id == pin.id }) {
                        EditPinPopoverCard(
                            pin: $document.pins[idx],
                            palette: palette,
                            onRemove: {
                                onPushUndo()
                                document.pins.removeAll { $0.id == pin.id }
                                editingPinID = nil
                                document.modifiedAt = Date()
                                onSave()
                            },
                            onDone: {
                                editingPinID = nil
                                document.modifiedAt = Date()
                                onSave()
                            }
                        )
                    }
                }
            }
        }
    }

    private func pinContrastForeground(for color: ColorRGBA) -> Color {
        let lum = 0.2126 * color.r + 0.7152 * color.g + 0.0722 * color.b
        return lum > 0.68 ? .black : .white
    }
}

/// Floating Pins navigator panel (`... -> Pin`): search saved pins, tap any pin to jump & center it on screen.
public struct PinsFloatingPanel: View {
    @Binding public var isPresented: Bool
    public let pins: [VeritasPinObject]
    public let palette: VeritasThemePalette
    public let onAddPinAtCenter: () -> Void
    public let onJumpToPin: (VeritasPinObject) -> Void
    public let onEditPin: (UUID) -> Void

    @State private var searchText = ""

    public init(
        isPresented: Binding<Bool>,
        pins: [VeritasPinObject],
        palette: VeritasThemePalette,
        onAddPinAtCenter: @escaping () -> Void,
        onJumpToPin: @escaping (VeritasPinObject) -> Void,
        onEditPin: @escaping (UUID) -> Void
    ) {
        self._isPresented = isPresented
        self.pins = pins
        self.palette = palette
        self.onAddPinAtCenter = onAddPinAtCenter
        self.onJumpToPin = onJumpToPin
        self.onEditPin = onEditPin
    }

    public var body: some View {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = trimmed.isEmpty
            ? pins
            : pins.filter { $0.title.localizedCaseInsensitiveContains(trimmed) }

        VStack(spacing: 12) {
            HStack {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { isPresented = false }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(palette.pillIcon)
                        .frame(width: 28, height: 28)
                        .background(palette.cardBorder.opacity(0.35), in: Circle())
                }
                .buttonStyle(.plain)

                Spacer()
                Text("Pin")
                    .font(.headline)
                    .foregroundStyle(palette.primaryText)
                Spacer()

                Button {
                    onAddPinAtCenter()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(palette.accentBlue)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.secondaryText)
                TextField("Search", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.subheadline)
                    .foregroundStyle(palette.primaryText)
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(palette.cardBorder.opacity(0.25), in: RoundedRectangle(cornerRadius: 10))

            if filtered.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "pin.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(palette.secondaryText)
                    Text("Pin")
                        .font(.headline)
                        .foregroundStyle(palette.primaryText)
                    Text("Touch and hold anywhere on the screen to add a magic pin")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                    Spacer()
                }
                .frame(maxWidth: .infinity, minHeight: 210)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(filtered) { pin in
                            HStack(spacing: 10) {
                                Button {
                                    onJumpToPin(pin)
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: pin.iconName)
                                            .font(.system(size: 12, weight: .bold))
                                            .foregroundStyle(Color(rgba: pin.color))
                                            .frame(width: 24, height: 24)
                                        Text(pin.title.isEmpty ? "Pin" : pin.title)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(palette.primaryText)
                                            .lineLimit(1)
                                        Spacer()
                                        if pin.zoomLock {
                                            Text("\(Int((pin.savedZoom * 100).rounded()))%")
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(palette.secondaryText)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    onEditPin(pin.id)
                                } label: {
                                    Image(systemName: "slider.horizontal.3")
                                        .font(.caption)
                                        .foregroundStyle(palette.secondaryText)
                                        .frame(width: 26, height: 26)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(palette.cardBorder.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                }
                .frame(maxHeight: 260)
            }
        }
        .padding(14)
        .frame(width: 290)
        .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(palette.cardBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
    }
}

public struct EditPinPopoverCard: View {
    @Binding public var pin: VeritasPinObject
    public let palette: VeritasThemePalette
    public let onRemove: () -> Void
    public let onDone: () -> Void

    private static let pinColorHexes: [String] = [
        "#FF9F0A", "#FFD60A", "#30D158", "#64D2FF",
        "#006FFF", "#AF52DE", "#FF375F", "#FFFFFF"
    ]

    private static let pinIcons: [String] = [
        "pin.fill", "star.fill", "bookmark.fill", "flag.fill",
        "checkmark", "plus", "exclamationmark", "number",
        "heart.fill", "bolt.fill", "mappin", "tag.fill"
    ]

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Spacer()
                Text("Edit Pin")
                    .font(.headline)
                Spacer()
                Button {
                    onDone()
                } label: {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(palette.accentBlue)
                }
            }

            VStack(spacing: 10) {
                TextField("Pin title", text: $pin.title)
                    .textFieldStyle(.roundedBorder)
                Toggle("Show Title", isOn: $pin.showTitle)
                    .font(.subheadline)
            }

            HStack(spacing: 8) {
                ForEach(Self.pinColorHexes, id: \.self) { hex in
                    let rgba = ColorRGBA(hex: hex)
                    let selected = abs(pin.color.r - rgba.r) < 0.05 && abs(pin.color.g - rgba.g) < 0.05 && abs(pin.color.b - rgba.b) < 0.05
                    Button {
                        pin.color = rgba
                    } label: {
                        Circle()
                            .fill(Color(rgba: rgba))
                            .frame(width: 24, height: 24)
                            .overlay(
                                Circle()
                                    .stroke(selected ? palette.accentBlue : Color.gray.opacity(0.35), lineWidth: selected ? 2.5 : 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
                ForEach(Self.pinIcons, id: \.self) { icon in
                    let isSel = (pin.iconName == icon)
                    Button {
                        pin.iconName = icon
                    } label: {
                        Image(systemName: icon)
                            .font(.system(size: 14, weight: .semibold))
                            .frame(width: 34, height: 34)
                            .background(isSel ? palette.accentBlue.opacity(0.20) : Color.secondary.opacity(0.12), in: Circle())
                            .foregroundStyle(isSel ? palette.accentBlue : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(spacing: 8) {
                HStack {
                    Text("Position")
                        .font(.subheadline)
                    Spacer()
                    Text("x: \(Int(pin.position.x.rounded())), y: \(Int(pin.position.y.rounded()))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Toggle("Zoom Lock (\(Int((pin.savedZoom * 100).rounded()))%)", isOn: $pin.zoomLock)
                    .font(.subheadline)
            }
            .padding(10)
            .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))

            Button(role: .destructive) {
                onRemove()
            } label: {
                HStack {
                    Spacer()
                    Label("Remove Pin", systemImage: "trash")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                }
                .padding(.vertical, 8)
                .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(width: 310)
    }
}
