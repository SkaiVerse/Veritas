import SwiftUI
import DocumentModel

/// Slide-out Page Manager drawer on the right edge for jumping, bookmarking, duplicating, reordering & adding pages.
public struct PageManagerDrawer: View {
    @Binding public var document: VeritasDocument
    @Binding public var currentPageIndex: Int
    @Binding public var isPresented: Bool
    public let palette: VeritasThemePalette
    public let onSelectPage: (Int) -> Void

    @State private var showBookmarksOnly = false

    public init(
        document: Binding<VeritasDocument>,
        currentPageIndex: Binding<Int>,
        isPresented: Binding<Bool>,
        palette: VeritasThemePalette,
        onSelectPage: @escaping (Int) -> Void
    ) {
        self._document = document
        self._currentPageIndex = currentPageIndex
        self._isPresented = isPresented
        self.palette = palette
        self.onSelectPage = onSelectPage
    }

    private var displayedPages: [VeritasPage] {
        let enumerated = document.pages
        if showBookmarksOnly {
            return enumerated.filter { $0.isBookmarked }
        }
        return enumerated
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Pages (\(document.pages.count))")
                    .font(.headline)
                    .foregroundStyle(palette.primaryText)
                Spacer()
                Button {
                    showBookmarksOnly.toggle()
                } label: {
                    Image(systemName: showBookmarksOnly ? "bookmark.fill" : "bookmark")
                        .foregroundStyle(showBookmarksOnly ? palette.accentBlue : palette.secondaryText)
                }
                Button {
                    let sz = document.paperSize.pointSize
                    let newPage = VeritasPage(index: document.pages.count, width: sz.width, height: sz.height)
                    document.pages.append(newPage)
                } label: {
                    Image(systemName: "plus.rectangle.on.rectangle")
                        .foregroundStyle(palette.accentBlue)
                }
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { isPresented = false }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(palette.secondaryText)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider().overlay(palette.cardBorder)

            List {
                ForEach(displayedPages) { page in
                    HStack(spacing: 10) {
                        Button {
                            currentPageIndex = page.index
                            onSelectPage(page.index)
                        } label: {
                            HStack(spacing: 10) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(Color(rgba: palette.isDark ? palette.defaultPaperBackground : document.paperColor.lightColor))
                                        .frame(width: 48, height: 64)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6)
                                                .stroke(currentPageIndex == page.index ? palette.accentBlue : palette.cardBorder, lineWidth: currentPageIndex == page.index ? 2.5 : 1)
                                        )
                                    Text("\(page.index + 1)")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(palette.secondaryText)
                                }

                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Page \(page.index + 1)")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(palette.primaryText)
                                    let count = document.strokes.filter { $0.pageIndex == page.index }.count
                                    Text("\(count) strokes")
                                        .font(.caption2)
                                        .foregroundStyle(palette.secondaryText)
                                }
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)

                        Button {
                            if let idx = document.pages.firstIndex(where: { $0.id == page.id }) {
                                document.pages[idx].isBookmarked.toggle()
                            }
                        } label: {
                            Image(systemName: page.isBookmarked ? "bookmark.fill" : "bookmark")
                                .foregroundStyle(page.isBookmarked ? .orange : palette.secondaryText)
                        }
                        .buttonStyle(.plain)
                    }
                    .listRowBackground(palette.cardBackground)
                    .contextMenu {
                        Button("Duplicate Page") { duplicatePage(page) }
                        if document.pages.count > 1 {
                            Button("Delete Page", role: .destructive) { deletePage(page) }
                        }
                    }
                }
                .onMove { from, to in
                    document.pages.move(fromOffsets: from, toOffset: to)
                    reindexPages()
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .frame(width: 240)
        .background(palette.sidebarBackground)
        .overlay(Rectangle().fill(palette.cardBorder).frame(width: 1), alignment: .leading)
        .shadow(color: .black.opacity(0.28), radius: 14, x: -6)
    }

    private func duplicatePage(_ page: VeritasPage) {
        let copy = VeritasPage(index: page.index + 1, width: page.width, height: page.height, isBookmarked: page.isBookmarked)
        document.pages.insert(copy, at: min(document.pages.count, page.index + 1))
        reindexPages()
    }

    private func deletePage(_ page: VeritasPage) {
        document.pages.removeAll { $0.id == page.id }
        document.strokes.removeAll { $0.pageIndex == page.index }
        reindexPages()
        currentPageIndex = min(currentPageIndex, max(0, document.pages.count - 1))
    }

    private func reindexPages() {
        for i in 0..<document.pages.count {
            document.pages[i].index = i
        }
    }
}
