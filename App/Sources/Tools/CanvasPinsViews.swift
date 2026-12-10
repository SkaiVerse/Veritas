import SwiftUI
import DocumentModel

/// Renders interactive Pins on the canvas (tap to edit, drag to move) + Pins List Panel & Edit Pin Popover.
public struct CanvasPinsOverlayLayer: View {
    @Binding public var document: VeritasDocument
    public let viewport: CanvasViewportTransform
    public let palette: VeritasThemePalette
    @Binding public var editingPinID: UUID?
    public var containerSize: CGSize = CGSize(width: 1024, height: 768)
    public var lassoShiftedPinIDs: Set<UUID> = []
    public var lassoDragTranslation: Vec2 = .zero
    public var onDuplicate: ((UUID) -> Void)? = nil
    public let onPushUndo: () -> Void
    public let onSave: () -> Void

    @State private var dragStartPos: [UUID: Vec2] = [:]

    public init(
        document: Binding<VeritasDocument>,
        viewport: CanvasViewportTransform,
        palette: VeritasThemePalette,
        editingPinID: Binding<UUID?>,
        containerSize: CGSize = CGSize(width: 1024, height: 768),
        lassoShiftedPinIDs: Set<UUID> = [],
        lassoDragTranslation: Vec2 = .zero,
        onDuplicate: ((UUID) -> Void)? = nil,
        onPushUndo: @escaping () -> Void,
        onSave: @escaping () -> Void
    ) {
        self._document = document
        self.viewport = viewport
        self.palette = palette
        self._editingPinID = editingPinID
        self.containerSize = containerSize
        self.lassoShiftedPinIDs = lassoShiftedPinIDs
        self.lassoDragTranslation = lassoDragTranslation
        self.onDuplicate = onDuplicate
        self.onPushUndo = onPushUndo
        self.onSave = onSave
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(document.pins, id: \.id) { pin in
                let isLassoSelected = lassoShiftedPinIDs.contains(pin.id)
                let livePos = isLassoSelected ? (pin.position + lassoDragTranslation) : pin.position
                let screenPos = viewport.canvasToView(livePos)
                let col = Color(rgba: pin.color)
                let isEditing = (editingPinID == pin.id)

                VStack(spacing: 3) {
                    Image(systemName: pin.iconName)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(pinContrastForeground(for: pin.color))
                        .frame(width: 28, height: 28)
                        .background(col, in: Circle())
                        .overlay(
                            Circle()
                                .stroke(
                                    isLassoSelected ? palette.accentBlue : (isEditing ? Color.white : Color.black.opacity(0.22)),
                                    lineWidth: (isLassoSelected || isEditing) ? 2.5 : 1
                                )
                        )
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
                    editingPinID = (editingPinID == pin.id) ? nil : pin.id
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
            }

            if let editID = editingPinID,
               let activePin = document.pins.first(where: { $0.id == editID }) {
                Color.black.opacity(0.001)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        editingPinID = nil
                        document.modifiedAt = Date()
                        onSave()
                    }
                    .zIndex(100_018)

                let pinScreen = viewport.canvasToView(activePin.position)
                let cardPos = smartPopoverCenter(around: pinScreen, zoomLockExpanded: activePin.zoomLock)
                EditPinPopoverCard(
                    pin: Binding(
                        get: { document.pins.first(where: { $0.id == editID }) ?? activePin },
                        set: { updated in
                            if let idx = document.pins.firstIndex(where: { $0.id == editID }) {
                                document.pins[idx] = updated
                            }
                        }
                    ),
                    palette: palette,
                    currentCanvasZoom: Double(viewport.zoom),
                    onDuplicate: onDuplicate.map { dup in { dup(editID) } },
                    onRemove: {
                        onPushUndo()
                        editingPinID = nil
                        DispatchQueue.main.async {
                            document.pins.removeAll { $0.id == editID }
                            document.modifiedAt = Date()
                            onSave()
                        }
                    },
                    onDone: {
                        editingPinID = nil
                        document.modifiedAt = Date()
                        onSave()
                    }
                )
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(palette.pillBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(palette.pillBorder, lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.32), radius: 16, y: 6)
                .position(cardPos)
                .zIndex(100_020)
            }
        }
    }

    private func smartPopoverCenter(around pinScreen: CGPoint, zoomLockExpanded: Bool) -> CGPoint {
        let cardW: CGFloat = 300
        let cardH: CGFloat = zoomLockExpanded ? 470 : 420
        let marginX: CGFloat = 14
        let marginTop: CGFloat = 62
        let marginBottom: CGFloat = 16
        let clearance: CGFloat = 28

        let viewW = max(containerSize.width, 360)
        let viewH = max(containerSize.height, 560)
        let minCenterX = marginX + cardW * 0.5
        let maxCenterX = max(minCenterX, viewW - marginX - cardW * 0.5)
        let minCenterY = marginTop + cardH * 0.5
        let maxCenterY = max(minCenterY, viewH - marginBottom - cardH * 0.5)

        let fitsRight = (pinScreen.x + clearance + cardW) <= (viewW - marginX)
        let fitsLeft = (pinScreen.x - clearance - cardW) >= marginX

        let chosenX: CGFloat
        var chosenY: CGFloat = min(max(pinScreen.y, minCenterY), maxCenterY)
        if fitsRight {
            chosenX = pinScreen.x + clearance + cardW * 0.5
        } else if fitsLeft {
            chosenX = pinScreen.x - clearance - cardW * 0.5
        } else {
            chosenX = min(max(pinScreen.x, minCenterX), maxCenterX)
            let fitsBelow = (pinScreen.y + clearance + cardH) <= (viewH - marginBottom)
            if fitsBelow {
                chosenY = pinScreen.y + clearance + cardH * 0.5
            } else {
                chosenY = max(minCenterY, pinScreen.y - clearance - cardH * 0.5)
            }
        }
        return CGPoint(
            x: min(max(chosenX, minCenterX), maxCenterX),
            y: min(max(chosenY, minCenterY), maxCenterY)
        )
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
    public var currentCanvasZoom: Double = 1.0
    public var onDuplicate: (() -> Void)? = nil
    public let onRemove: () -> Void
    public let onDone: () -> Void

    @State private var customColor: Color = .orange

    private static let pinColorHexes: [String] = [
        "#FF3B30", "#FF9F0A", "#FFD60A", "#30D158",
        "#0A84FF", "#BF5AF2", "#FFB4C8", "#FFFFFF"
    ]

    private static let pinIcons: [String] = [
        "mappin", "star.fill", "flag.fill", "checkmark", "plus", "clock", "exclamationmark", "tag.fill",
        "pin.fill", "heart.fill", "flame.fill", "xmark", "minus", "pencil", "bolt.fill", "number"
    ]

    private static let zoomPresets: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0]

    private var anchorTitle: String {
        switch pin.jumpAnchorRaw {
        case 0: return "Top Left"
        case 2: return "Top Center"
        default: return "Center"
        }
    }

    public var body: some View {
        let cardSurface = Color.primary.opacity(0.08)
        VStack(alignment: .leading, spacing: 12) {
            // Header: Duplicate | Edit Pin | Done
            HStack {
                if let onDuplicate {
                    Button {
                        onDuplicate()
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 34, height: 34)
                            .background(cardSurface, in: Circle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Color.clear.frame(width: 34, height: 34)
                }

                Spacer()
                Text("Edit Pin")
                    .font(.headline.weight(.semibold))
                Spacer()

                Button {
                    onDone()
                } label: {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(palette.accentBlue, in: Circle())
                }
                .buttonStyle(.plain)
            }

            // Card 1: Pin Name + Show Title toggle
            VStack(spacing: 0) {
                TextField("Pin", text: $pin.title)
                    .font(.body)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                Divider().padding(.leading, 12)
                Toggle("Show Title", isOn: $pin.showTitle)
                    .font(.subheadline)
                    .tint(Color.green)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
            .background(cardSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            // Card 2: Scrollable Color Swatches + Rainbow ColorPicker
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Self.pinColorHexes, id: \.self) { hex in
                        let rgba = ColorRGBA(hex: hex)
                        let selected = abs(pin.color.r - rgba.r) < 0.05 && abs(pin.color.g - rgba.g) < 0.05 && abs(pin.color.b - rgba.b) < 0.05
                        Button {
                            pin.color = rgba
                        } label: {
                            Circle()
                                .fill(Color(rgba: rgba))
                                .frame(width: 26, height: 26)
                                .overlay(
                                    Circle()
                                        .stroke(selected ? Color.white : Color.primary.opacity(0.22), lineWidth: selected ? 2.5 : 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }

                    ColorPicker("", selection: $customColor, supportsOpacity: false)
                        .labelsHidden()
                        .frame(width: 28, height: 28)
                        .onChange(of: customColor) { _, newColor in
                            let uiCol = UIColor(newColor)
                            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
                            uiCol.getRed(&r, green: &g, blue: &b, alpha: &a)
                            pin.color = ColorRGBA(r: Double(r), g: Double(g), b: Double(b), a: 1.0)
                        }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .background(cardSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            // Card 3: Icons Grid (2-row horizontal scroll matching crisp symbol tiles)
            Text("Icon")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(rows: [GridItem(.fixed(38), spacing: 8), GridItem(.fixed(38), spacing: 8)], spacing: 10) {
                    ForEach(Self.pinIcons, id: \.self) { icon in
                        let isSel = (pin.iconName == icon)
                        Button {
                            pin.iconName = icon
                        } label: {
                            Image(systemName: icon)
                                .font(.system(size: 16, weight: .medium))
                                .frame(width: 38, height: 38)
                                .background(
                                    isSel ? Color.primary.opacity(0.16) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                                .foregroundStyle(isSel ? palette.accentBlue : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(10)
            }
            .frame(height: 104)
            .background(cardSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            // Card 4: Location Alignment + Zoom Lock + Editable Zoom %
            VStack(spacing: 0) {
                HStack {
                    Text("Location")
                        .font(.subheadline)
                    Spacer()
                    Menu {
                        Button {
                            pin.jumpAnchorRaw = 0
                        } label: {
                            Label("Top Left", systemImage: pin.jumpAnchorRaw == 0 ? "checkmark" : "arrow.up.left")
                        }
                        Button {
                            pin.jumpAnchorRaw = 1
                        } label: {
                            Label("Center", systemImage: pin.jumpAnchorRaw == 1 ? "checkmark" : "scope")
                        }
                        Button {
                            pin.jumpAnchorRaw = 2
                        } label: {
                            Label("Top Center", systemImage: pin.jumpAnchorRaw == 2 ? "checkmark" : "arrow.up")
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(anchorTitle)
                                .font(.subheadline)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)

                Divider().padding(.leading, 12)

                Toggle("Zoom Lock", isOn: $pin.zoomLock)
                    .font(.subheadline)
                    .tint(Color.green)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)

                if pin.zoomLock {
                    Divider().padding(.leading, 12)
                    HStack {
                        Text("Zoom Lock")
                            .font(.subheadline)
                        Spacer()
                        Menu {
                            ForEach(Self.zoomPresets, id: \.self) { z in
                                Button("\(Int((z * 100).rounded())) %") {
                                    pin.savedZoom = z
                                }
                            }
                            Divider()
                            Button("Use Current (\(Int((currentCanvasZoom * 100).rounded()))%)") {
                                pin.savedZoom = min(max(currentCanvasZoom, 0.25), 5.0)
                            }
                        } label: {
                            Text("\(Int((pin.savedZoom * 100).rounded())) %")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
            }
            .background(cardSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            // Card 5: Remove Pin
            Button(role: .destructive) {
                onRemove()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "trash")
                        .font(.system(size: 14, weight: .semibold))
                    Text("Remove Pin")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                }
                .foregroundStyle(Color.red)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(cardSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .frame(width: 300)
        .onAppear {
            customColor = Color(rgba: pin.color)
        }
    }
}
