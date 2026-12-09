import SwiftUI
import DocumentModel

/// Left-edge swipe-out note switcher enabling quick jumping or Split-Screen Multi-Note viewing inside Veritas.
public struct MultiNoteSwitcherDrawer: View {
    public let summaries: [NoteCardSummary]
    public let currentPrimaryID: UUID
    public let secondaryNoteID: UUID?
    public let palette: VeritasThemePalette
    public let onOpenPrimary: (UUID) -> Void
    public let onOpenSecondary: (UUID) -> Void
    public let onCloseSecondary: () -> Void
    public let onDismiss: () -> Void

    public init(
        summaries: [NoteCardSummary],
        currentPrimaryID: UUID,
        secondaryNoteID: UUID?,
        palette: VeritasThemePalette,
        onOpenPrimary: @escaping (UUID) -> Void,
        onOpenSecondary: @escaping (UUID) -> Void,
        onCloseSecondary: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.summaries = summaries
        self.currentPrimaryID = currentPrimaryID
        self.secondaryNoteID = secondaryNoteID
        self.palette = palette
        self.onOpenPrimary = onOpenPrimary
        self.onOpenSecondary = onOpenSecondary
        self.onCloseSecondary = onCloseSecondary
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(systemName: "rectangle.split.2x1")
                    .foregroundStyle(palette.accentBlue)
                Text("Note Switcher")
                    .font(.headline)
                    .foregroundStyle(palette.primaryText)
                Spacer()
                if secondaryNoteID != nil {
                    Button("Close Split") {
                        onCloseSecondary()
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(palette.secondaryText)
                }
            }
            .padding(14)

            Divider().overlay(palette.cardBorder)

            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(summaries.filter { $0.deletedAt == nil }) { card in
                        HStack(spacing: 8) {
                            Button {
                                onOpenPrimary(card.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(card.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(palette.primaryText)
                                        .lineLimit(1)
                                    Text(card.modifiedAt, style: .date)
                                        .font(.caption2)
                                        .foregroundStyle(palette.secondaryText)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if card.id == currentPrimaryID {
                                Text("Active")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(palette.accentBlue)
                            } else {
                                Button {
                                    onOpenSecondary(card.id)
                                } label: {
                                    Label(secondaryNoteID == card.id ? "Opened" : "Split", systemImage: "rectangle.split.2x1")
                                        .font(.caption2.weight(.semibold))
                                }
                                .buttonStyle(.bordered)
                                .tint(secondaryNoteID == card.id ? palette.accentBlue : Color.secondary)
                                .controlSize(.mini)
                                .help("Open Side-by-Side Split View")
                            }
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(card.id == currentPrimaryID ? palette.sidebarSelectedRow : palette.cardBackground)
                        )
                    }
                }
                .padding(12)
            }
        }
        .frame(width: 270)
        .background(palette.sidebarBackground)
        .overlay(Rectangle().fill(palette.cardBorder).frame(width: 1), alignment: .trailing)
        .shadow(color: .black.opacity(0.32), radius: 14, x: 6)
    }
}
