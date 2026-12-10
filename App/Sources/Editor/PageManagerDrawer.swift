import SwiftUI
import UIKit
import PDFKit
import DocumentModel

/// Slide-out Page & Embedded Media Manager drawer on the right edge.
/// Automatically locks page creation on Infinite Canvas whiteboards and surfaces Images, Stickers, and Article/Video embeds.
public struct PageManagerDrawer: View {
    @Binding public var document: VeritasDocument
    @Binding public var currentPageIndex: Int
    @Binding public var isPresented: Bool
    public let palette: VeritasThemePalette
    public let assetDirectory: URL?
    public let stickersDirectory: URL?
    public let onSelectPage: (Int) -> Void
    public let onJumpToCanvasRect: ((RectD) -> Void)?
    public let onSelectItemID: ((UUID, String) -> Void)?
    public let onSaveDocument: (() -> Void)?

    @State private var showBookmarksOnly = false

    public init(
        document: Binding<VeritasDocument>,
        currentPageIndex: Binding<Int>,
        isPresented: Binding<Bool>,
        palette: VeritasThemePalette,
        assetDirectory: URL? = nil,
        stickersDirectory: URL? = nil,
        onSelectPage: @escaping (Int) -> Void,
        onJumpToCanvasRect: ((RectD) -> Void)? = nil,
        onSelectItemID: ((UUID, String) -> Void)? = nil,
        onSaveDocument: (() -> Void)? = nil
    ) {
        self._document = document
        self._currentPageIndex = currentPageIndex
        self._isPresented = isPresented
        self.palette = palette
        self.assetDirectory = assetDirectory
        self.stickersDirectory = stickersDirectory
        self.onSelectPage = onSelectPage
        self.onJumpToCanvasRect = onJumpToCanvasRect
        self.onSelectItemID = onSelectItemID
        self.onSaveDocument = onSaveDocument
    }

    private var isWhiteboard: Bool { document.layoutMode == .whiteboard }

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
                Text(isWhiteboard ? "Canvas Media" : "Pages (\(document.pages.count))")
                    .font(.headline)
                    .foregroundStyle(palette.primaryText)
                Spacer()
                if !isWhiteboard {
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
                if !isWhiteboard {
                    Section("Pages") {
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
                                            Text(page.pdfAssetFilename != nil ? "PDF Page \(page.index + 1)" : "Page \(page.index + 1)")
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
                } else {
                    Section {
                        Label("Infinite Whiteboard Canvas", systemImage: "scribble.variable")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(palette.secondaryText)
                    }
                    .listRowBackground(palette.cardBackground)
                }

                let whiteboardPDFPages = isWhiteboard
                    ? document.pages.enumerated().filter { $0.element.pdfAssetFilename != nil }
                    : []
                let mediaCount = whiteboardPDFPages.count + document.images.count + document.stickers.count + document.mediaEmbeds.count

                Section("Embedded Media (\(mediaCount))") {
                    if mediaCount == 0 {
                        Text("No embedded PDFs, photos, stickers, articles, or videos yet.")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                            .listRowBackground(palette.cardBackground)
                    } else {
                        ForEach(whiteboardPDFPages, id: \.element.id) { idx, pdfPage in
                            let pdfRect = whiteboardPDFRect(for: pdfPage)
                            let pdfThumb = pdfThumbnail(for: pdfPage)
                            mediaRow(
                                icon: "doc.richtext",
                                thumbnail: pdfThumb,
                                title: "PDF Page \((pdfPage.pdfPageIndex ?? idx) + 1)",
                                subtitle: "\(Int(pdfPage.width.rounded()))×\(Int(pdfPage.height.rounded())) • Tap to select",
                                rect: pdfRect,
                                onTap: {
                                    onSelectItemID?(pdfPage.id, "pdf")
                                    onJumpToCanvasRect?(pdfRect)
                                },
                                onDelete: {
                                    document.pages.removeAll { $0.id == pdfPage.id }
                                    reindexPages()
                                    document.modifiedAt = Date()
                                    onSaveDocument?()
                                }
                            )
                        }
                        ForEach(Array(document.images.enumerated()), id: \.element.id) { idx, img in
                            let thumb = assetDirectory.flatMap {
                                UIImage(contentsOfFile: $0.appendingPathComponent(img.assetFilename).path)
                            }
                            mediaRow(
                                icon: "photo",
                                thumbnail: thumb,
                                title: "Image \(idx + 1)",
                                subtitle: isWhiteboard ? "Canvas Image • Tap to jump" : "Page \(img.pageIndex + 1) • Tap to jump",
                                rect: img.rect,
                                onTap: {
                                    onSelectItemID?(img.id, "image")
                                    onJumpToCanvasRect?(img.rect)
                                },
                                onDelete: {
                                    document.images.removeAll { $0.id == img.id }
                                    document.modifiedAt = Date()
                                    onSaveDocument?()
                                }
                            )
                        }
                        ForEach(document.stickers) { st in
                            let thumb: UIImage? = st.customAssetFilename.flatMap { fn in
                                assetDirectory.flatMap { UIImage(contentsOfFile: $0.appendingPathComponent(fn).path) }
                                    ?? stickersDirectory.flatMap { UIImage(contentsOfFile: $0.appendingPathComponent(fn).path) }
                            }
                            mediaRow(
                                icon: "sparkles",
                                thumbnail: thumb,
                                title: st.stickerKind.replacingOccurrences(of: "_", with: " ").capitalized,
                                subtitle: isWhiteboard ? "Sticker on Canvas" : "Sticker • Page \(st.pageIndex + 1)",
                                rect: st.rect,
                                onTap: {
                                    onSelectItemID?(st.id, "sticker")
                                    onJumpToCanvasRect?(st.rect)
                                },
                                onDelete: {
                                    document.stickers.removeAll { $0.id == st.id }
                                    document.modifiedAt = Date()
                                    onSaveDocument?()
                                }
                            )
                        }
                        ForEach(document.mediaEmbeds) { emb in
                            let thumb: UIImage? = emb.thumbnailFilename.flatMap { fn in
                                assetDirectory.flatMap { UIImage(contentsOfFile: $0.appendingPathComponent(fn).path) }
                            }
                            mediaRow(
                                icon: emb.kind == .webArticle ? "globe" : "play.rectangle.fill",
                                thumbnail: thumb,
                                title: emb.title,
                                subtitle: emb.kind == .webArticle ? (emb.urlString ?? "Web Article") : "Video",
                                rect: emb.rect,
                                onTap: {
                                    onSelectItemID?(emb.id, "media")
                                    onJumpToCanvasRect?(emb.rect)
                                },
                                onDelete: {
                                    NotificationCenter.default.post(name: .veritasStopMediaEmbed, object: Set([emb.id]))
                                    document.mediaEmbeds.removeAll { $0.id == emb.id }
                                    document.modifiedAt = Date()
                                    onSaveDocument?()
                                }
                            )
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .frame(width: 260)
        .background(palette.sidebarBackground)
        .overlay(Rectangle().fill(palette.cardBorder).frame(width: 1), alignment: .leading)
        .shadow(color: .black.opacity(0.28), radius: 14, x: -6)
    }

    private func mediaRow(
        icon: String,
        thumbnail: UIImage? = nil,
        title: String,
        subtitle: String,
        rect: RectD,
        onTap: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Button {
                onTap()
            } label: {
                HStack(spacing: 8) {
                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 28, height: 28)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    } else {
                        Image(systemName: icon)
                            .foregroundStyle(palette.accentBlue)
                            .frame(width: 28, height: 28)
                            .background(palette.accentBlue.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer()
                }
            }
            .buttonStyle(.plain)

            Button(role: .destructive) {
                onDelete()
            } label: {
                Image(systemName: "trash")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
        }
        .listRowBackground(palette.cardBackground)
    }

    private func duplicatePage(_ page: VeritasPage) {
        guard !isWhiteboard else { return }
        let copy = VeritasPage(index: page.index + 1, width: page.width, height: page.height, isBookmarked: page.isBookmarked)
        document.pages.insert(copy, at: min(document.pages.count, page.index + 1))
        reindexPages()
    }

    private func deletePage(_ page: VeritasPage) {
        guard !isWhiteboard else { return }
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

    private func whiteboardPDFRect(for page: VeritasPage) -> RectD {
        RectD(x: page.originX ?? 0.0, y: page.originY ?? 0.0, width: page.width, height: page.height)
    }

    private static let pdfThumbCache = NSCache<NSString, UIImage>()

    private func pdfThumbnail(for page: VeritasPage) -> UIImage? {
        guard let assetDirectory,
              let filename = page.pdfAssetFilename,
              let pageIdx = page.pdfPageIndex else { return nil }
        let key = "\(assetDirectory.path)/\(filename)#\(pageIdx)" as NSString
        if let cached = Self.pdfThumbCache.object(forKey: key) {
            return cached
        }
        guard let pdfDoc = PDFDocument(url: assetDirectory.appendingPathComponent(filename)),
              let pdfPage = pdfDoc.page(at: pageIdx) else { return nil }
        let img = pdfPage.thumbnail(of: CGSize(width: 56, height: 72), for: .cropBox)
        Self.pdfThumbCache.setObject(img, forKey: key)
        return img
    }
}
