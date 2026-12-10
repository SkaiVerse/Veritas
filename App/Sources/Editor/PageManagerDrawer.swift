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
                        let pageYOffsets = computePageYOffsets()
                        ForEach(displayedPages) { page in
                            let yOff = pageYOffsets[page.index] ?? (Double(page.index) * (page.height + 16.0))
                            HStack(spacing: 10) {
                                Button {
                                    currentPageIndex = page.index
                                    onSelectPage(page.index)
                                } label: {
                                    HStack(spacing: 10) {
                                        PageDrawerThumbnailView(
                                            document: document,
                                            page: page,
                                            pageYOffset: yOff,
                                            assetDirectory: assetDirectory,
                                            isCurrentPage: currentPageIndex == page.index,
                                            palette: palette
                                        )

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

    private func computePageYOffsets() -> [Int: Double] {
        var map: [Int: Double] = [:]
        map.reserveCapacity(document.pages.count)
        var runY = 0.0
        for p in document.pages {
            map[p.index] = runY
            runY += p.height + 16.0
        }
        return map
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
        guard let pdfDoc = PageDrawerThumbnailCache.shared.pdfDocument(at: assetDirectory.appendingPathComponent(filename)),
              let pdfPage = pdfDoc.page(at: pageIdx) else { return nil }
        let img = pdfPage.thumbnail(of: CGSize(width: 56, height: 72), for: .cropBox)
        Self.pdfThumbCache.setObject(img, forKey: key)
        return img
    }
}

// MARK: - Async Cached Page Preview Thumbnail (Fast even on 300+ Page PDFs)

private final class PageDrawerThumbnailCache: @unchecked Sendable {
    static let shared = PageDrawerThumbnailCache()
    private let thumbCache = NSCache<NSString, UIImage>()
    private let pdfCache = NSCache<NSString, PDFDocument>()
    private let pdfLock = NSLock()

    private init() {
        thumbCache.countLimit = 220
        pdfCache.countLimit = 8
    }

    func thumbnail(for key: String) -> UIImage? {
        thumbCache.object(forKey: key as NSString)
    }

    func storeThumbnail(_ img: UIImage, for key: String) {
        thumbCache.setObject(img, forKey: key as NSString)
    }

    func pdfDocument(at url: URL) -> PDFDocument? {
        pdfLock.lock()
        defer { pdfLock.unlock() }
        let k = url.path as NSString
        if let cached = pdfCache.object(forKey: k) {
            return cached
        }
        guard let doc = PDFDocument(url: url) else { return nil }
        pdfCache.setObject(doc, forKey: k)
        return doc
    }

    func drawLockedPDFPage(url: URL, pageIndex: Int, in cg: CGContext, pixelSize: CGSize) -> Bool {
        pdfLock.lock()
        defer { pdfLock.unlock() }
        let k = url.path as NSString
        let pdfDoc: PDFDocument?
        if let cached = pdfCache.object(forKey: k) {
            pdfDoc = cached
        } else if let loaded = PDFDocument(url: url) {
            pdfCache.setObject(loaded, forKey: k)
            pdfDoc = loaded
        } else {
            pdfDoc = nil
        }
        guard let pdfPage = pdfDoc?.page(at: pageIndex) else { return false }
        let crop = pdfPage.bounds(for: .cropBox)
        let isRotated = (pdfPage.rotation % 180 != 0)
        let uW = max(1.0, isRotated ? crop.height : crop.width)
        let uH = max(1.0, isRotated ? crop.width : crop.height)
        let sx = pixelSize.width / uW
        let sy = pixelSize.height / uH
        let fitScale = min(sx, sy)
        let dx = (pixelSize.width - uW * fitScale) * 0.5
        let dy = (pixelSize.height - uH * fitScale) * 0.5
        cg.saveGState()
        cg.translateBy(x: dx, y: pixelSize.height - dy)
        cg.scaleBy(x: fitScale, y: -fitScale)
        pdfPage.draw(with: .cropBox, to: cg)
        cg.restoreGState()
        return true
    }
}

private struct PageDrawerThumbnailView: View {
    let document: VeritasDocument
    let page: VeritasPage
    let pageYOffset: Double
    let assetDirectory: URL?
    let isCurrentPage: Bool
    let palette: VeritasThemePalette

    @State private var renderedThumb: UIImage?

    private var strokeCount: Int {
        document.strokes.reduce(0) { $0 + ($1.pageIndex == page.index ? 1 : 0) }
    }

    private var shapeCount: Int {
        document.shapes.reduce(0) { $0 + ($1.pageIndex == page.index ? 1 : 0) }
    }

    private var cacheKey: String {
        let pdfTag = page.pdfAssetFilename ?? "none"
        let pdfIdx = page.pdfPageIndex ?? -1
        return "\(document.id.uuidString)|\(page.id.uuidString)|\(pdfTag)|\(pdfIdx)|\(document.paperColor.rawValue)|\(document.paperPattern.rawValue)|s\(strokeCount)|sh\(shapeCount)|y\(Int(pageYOffset))"
    }

    var body: some View {
        let thumbSize = CGSize(width: 52, height: 68)
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let img = renderedThumb ?? PageDrawerThumbnailCache.shared.thumbnail(for: cacheKey) {
                    Image(uiImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(rgba: document.paperColor.lightColor))
                }
            }
            .frame(width: thumbSize.width, height: thumbSize.height)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(
                        isCurrentPage ? palette.accentBlue : palette.cardBorder,
                        lineWidth: isCurrentPage ? 2.5 : 1
                    )
            )
            .shadow(color: .black.opacity(0.18), radius: 2, y: 1)

            Text("\(page.index + 1)")
                .font(.system(size: 9, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(
                    isCurrentPage ? palette.accentBlue : Color.black.opacity(0.62),
                    in: Capsule()
                )
                .padding(3)
        }
        .task(id: cacheKey) {
            if let hit = PageDrawerThumbnailCache.shared.thumbnail(for: cacheKey) {
                if renderedThumb == nil { renderedThumb = hit }
                return
            }
            let keySnapshot = cacheKey
            let docSnapshot = document
            let pageSnapshot = page
            let yOffSnapshot = pageYOffset
            let assetDirSnapshot = assetDirectory
            let img = await Task.detached(priority: .utility) {
                Self.renderThumbnailImage(
                    document: docSnapshot,
                    page: pageSnapshot,
                    pageYOffset: yOffSnapshot,
                    assetDirectory: assetDirSnapshot,
                    pixelSize: CGSize(width: 104, height: 136)
                )
            }.value
            if !Task.isCancelled, let img {
                PageDrawerThumbnailCache.shared.storeThumbnail(img, for: keySnapshot)
                renderedThumb = img
            }
        }
    }

    private static func renderThumbnailImage(
        document: VeritasDocument,
        page: VeritasPage,
        pageYOffset: Double,
        assetDirectory: URL?,
        pixelSize: CGSize
    ) -> UIImage? {
        let pageW = max(1.0, page.width)
        let pageH = max(1.0, page.height)
        let isDarkPaper = document.paperColor.isDarkPaper
        let bgRGBA = document.paperColor.lightColor
        let hasPDF = (page.pdfAssetFilename != nil && page.pdfPageIndex != nil)

        let pageStrokes = document.strokes.filter { $0.pageIndex == page.index }
        let pageShapes = document.shapes.filter { $0.pageIndex == page.index }
        let pageImages = document.images.filter { $0.pageIndex == page.index }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: pixelSize, format: format)

        return renderer.image { ctx in
            let cg = ctx.cgContext
            let rect = CGRect(origin: .zero, size: pixelSize)

            // 1. Paper Background or PDF Page Background
            var drewPDF = false
            if hasPDF,
               let assetDirectory,
               let pdfName = page.pdfAssetFilename,
               let pdfIdx = page.pdfPageIndex {
                cg.setFillColor(UIColor.white.cgColor)
                cg.fill(rect)
                drewPDF = PageDrawerThumbnailCache.shared.drawLockedPDFPage(
                    url: assetDirectory.appendingPathComponent(pdfName),
                    pageIndex: pdfIdx,
                    in: cg,
                    pixelSize: pixelSize
                )
            }
            if !drewPDF {
                cg.setFillColor(UIColor(rgba: bgRGBA).cgColor)
                cg.fill(rect)

                if document.paperPattern != .blank {
                    let patCol = UIColor(rgba: document.paperColor.patternColor)
                    cg.saveGState()
                    cg.setStrokeColor(patCol.cgColor)
                    cg.setFillColor(patCol.cgColor)
                    cg.setLineWidth(0.6)

                    switch document.paperPattern {
                    case .blank:
                        break
                    case .dotsSmall, .dotsMedium:
                        let step: CGFloat = (document.paperPattern == .dotsSmall) ? 8.0 : 11.0
                        var y: CGFloat = 8.0
                        while y < pixelSize.height - 4 {
                            var x: CGFloat = 8.0
                            while x < pixelSize.width - 4 {
                                cg.fillEllipse(in: CGRect(x: x - 0.65, y: y - 0.65, width: 1.3, height: 1.3))
                                x += step
                            }
                            y += step
                        }
                    case .gridSmall, .gridEngineering, .isometric:
                        let step: CGFloat = 10.0
                        var x: CGFloat = step
                        while x < pixelSize.width {
                            cg.move(to: CGPoint(x: x, y: 0))
                            cg.addLine(to: CGPoint(x: x, y: pixelSize.height))
                            x += step
                        }
                        var y: CGFloat = step
                        while y < pixelSize.height {
                            cg.move(to: CGPoint(x: 0, y: y))
                            cg.addLine(to: CGPoint(x: pixelSize.width, y: y))
                            y += step
                        }
                        cg.strokePath()
                    default:
                        let step: CGFloat = 10.0
                        var y: CGFloat = 14.0
                        while y < pixelSize.height - 4 {
                            cg.move(to: CGPoint(x: 0, y: y))
                            cg.addLine(to: CGPoint(x: pixelSize.width, y: y))
                            y += step
                        }
                        cg.strokePath()
                    }
                    cg.restoreGState()
                }
            }

            let sx = Double(pixelSize.width) / pageW
            let sy = Double(pixelSize.height) / pageH
            let scale = min(sx, sy)

            // 2. Embedded Images on this page
            if let assetDirectory {
                for im in pageImages {
                    let url = assetDirectory.appendingPathComponent(im.assetFilename)
                    if let uiImg = UIImage(contentsOfFile: url.path) {
                        let r = CGRect(
                            x: im.rect.x * scale,
                            y: (im.rect.y - pageYOffset) * scale,
                            width: im.rect.width * scale,
                            height: im.rect.height * scale
                        )
                        uiImg.draw(in: r)
                    }
                }
            }

            // 3. Shapes on this page
            for sh in pageShapes {
                let r = CGRect(
                    x: sh.rect.x * scale,
                    y: (sh.rect.y - pageYOffset) * scale,
                    width: sh.rect.width * scale,
                    height: sh.rect.height * scale
                )
                if let fill = sh.fillColor {
                    let col = (!hasPDF && isDarkPaper) ? fill.invertedForDarkPaper() : fill
                    cg.setFillColor(UIColor(rgba: col).cgColor)
                    if sh.kind == .circle { cg.fillEllipse(in: r) } else { cg.fill(r) }
                }
                let col = (!hasPDF && isDarkPaper) ? sh.strokeColor.invertedForDarkPaper() : sh.strokeColor
                cg.setStrokeColor(UIColor(rgba: col).cgColor)
                cg.setLineWidth(max(0.75, CGFloat(sh.strokeWidth * scale)))
                if sh.kind == .circle { cg.strokeEllipse(in: r) } else { cg.stroke(r) }
            }

            // 4. Ink Strokes on this page
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            for st in pageStrokes.prefix(250) {
                let col = (!hasPDF && isDarkPaper && st.tool != .highlighter) ? st.color.invertedForDarkPaper() : st.color
                cg.setStrokeColor(UIColor(rgba: col).cgColor)
                cg.setLineWidth(max(0.8, CGFloat(st.baseWidth * scale)))
                cg.beginPath()
                for seg in st.segments {
                    cg.move(to: CGPoint(x: seg.p0.x * scale, y: (seg.p0.y - pageYOffset) * scale))
                    cg.addCurve(
                        to: CGPoint(x: seg.p1.x * scale, y: (seg.p1.y - pageYOffset) * scale),
                        control1: CGPoint(x: seg.cp1.x * scale, y: (seg.cp1.y - pageYOffset) * scale),
                        control2: CGPoint(x: seg.cp2.x * scale, y: (seg.cp2.y - pageYOffset) * scale)
                    )
                }
                cg.strokePath()
            }
        }
    }
}
