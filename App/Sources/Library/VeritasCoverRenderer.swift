import SwiftUI
import UIKit
import PhotosUI
import DocumentModel

/// Procedural Book Cover Renderer & Picker Sheet (`Cloth` bookbinding, `Riso Print`, `First Page`, and `Photo`),
/// enabling clean covers inside the Library long-press menu ("Add note cover") and thumbnails.
public enum VeritasCoverRenderer {
    public static func render(
        spec: VeritasCoverSpec,
        title: String,
        subtitle: String? = nil,
        notebookID: UUID,
        firstPageImage: CGImage? = nil,
        customCoverImage: UIImage? = nil,
        size: CGSize = CGSize(width: 280, height: 360),
        scale: CGFloat = 2.0
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            let bounds = CGRect(origin: .zero, size: size)
            switch spec.style {
            case .cloth:
                drawCloth(spec: spec, title: title, subtitle: subtitle, in: cg, bounds: bounds)
            case .print:
                drawPrint(spec: spec, title: title, notebookID: notebookID, in: cg, bounds: bounds)
            case .firstPage:
                drawFirstPage(spec: spec, image: firstPageImage, in: cg, bounds: bounds)
            case .customImage:
                drawCustomImage(image: customCoverImage, title: title, in: cg, bounds: bounds)
            }
        }
    }

    private static func drawCustomImage(
        image: UIImage?,
        title: String,
        in ctx: CGContext,
        bounds: CGRect
    ) {
        UIGraphicsPushContext(ctx)
        defer { UIGraphicsPopContext() }

        UIColor(hex: "#1E222B").setFill()
        ctx.fill(bounds)

        if let img = image, img.size.width > 0, img.size.height > 0 {
            let scale = max(bounds.width / img.size.width, bounds.height / img.size.height)
            let drawW = img.size.width * scale
            let drawH = img.size.height * scale
            let drawRect = CGRect(
                x: bounds.midX - drawW * 0.5,
                y: bounds.midY - drawH * 0.5,
                width: drawW,
                height: drawH
            )
            img.draw(in: drawRect)

            // Subtle left book spine shading so photo covers keep the notebook feel
            let spineW = bounds.width * 0.045
            ctx.setFillColor(UIColor.black.withAlphaComponent(0.20).cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: spineW, height: bounds.height))
            ctx.setFillColor(UIColor.white.withAlphaComponent(0.14).cgColor)
            ctx.fill(CGRect(x: spineW, y: 0, width: max(1.0, bounds.width * 0.006), height: bounds.height))
        } else {
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            let attr = NSAttributedString(
                string: title.isEmpty ? "Photo Cover" : title,
                attributes: [
                    .font: UIFont.systemFont(ofSize: max(13, bounds.width * 0.065), weight: .semibold),
                    .foregroundColor: UIColor.white.withAlphaComponent(0.85),
                    .paragraphStyle: para
                ]
            )
            attr.draw(in: bounds.insetBy(dx: 16, dy: bounds.height * 0.42))
        }
    }

    private static func drawCloth(
        spec: VeritasCoverSpec,
        title: String,
        subtitle: String?,
        in ctx: CGContext,
        bounds: CGRect
    ) {
        let clothColor = UIColor(hex: spec.cloth.hexRGB)
        ctx.setFillColor(clothColor.cgColor)
        ctx.fill(bounds)

        // Left bookbinding spine & subtle crease line
        let w = bounds.width
        let spineW = w * 0.085
        ctx.setFillColor(UIColor.black.withAlphaComponent(0.18).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: spineW, height: bounds.height))
        ctx.setFillColor(UIColor.white.withAlphaComponent(0.14).cgColor)
        ctx.fill(CGRect(x: spineW, y: 0, width: max(1.0, w * 0.008), height: bounds.height))

        // Fore-edge page block edge strip on right
        let edgeW = max(3.0, w * 0.025)
        ctx.setFillColor(UIColor(hex: "#F6F0E2").cgColor)
        ctx.fill(CGRect(x: bounds.width - edgeW, y: bounds.height * 0.015, width: edgeW, height: bounds.height * 0.97))

        // Cream archival bookplate label on front
        let labelRect = CGRect(
            x: spineW + w * 0.11,
            y: bounds.height * 0.16,
            width: w * 0.68,
            height: bounds.height * 0.28
        )
        ctx.saveGState()
        let rPath = UIBezierPath(roundedRect: labelRect, cornerRadius: w * 0.025).cgPath
        ctx.addPath(rPath)
        ctx.setFillColor(UIColor(hex: "#F7F1E3").cgColor)
        ctx.fillPath()
        ctx.addPath(rPath)
        ctx.setStrokeColor(UIColor(hex: "#1B2230").withAlphaComponent(0.22).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()
        ctx.restoreGState()

        let titleFont = UIFont.systemFont(ofSize: max(12, w * 0.072), weight: .bold)
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byWordWrapping
        para.lineHeightMultiple = 1.05
        let titleAttr = NSAttributedString(string: title, attributes: [
            .font: titleFont,
            .foregroundColor: UIColor(hex: "#1B2230"),
            .paragraphStyle: para
        ])
        UIGraphicsPushContext(ctx)
        titleAttr.draw(with: labelRect.insetBy(dx: w * 0.045, dy: w * 0.045), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        if let subtitle, !subtitle.isEmpty {
            let subFont = UIFont.systemFont(ofSize: max(9, w * 0.045), weight: .medium)
            let subAttr = NSAttributedString(string: subtitle, attributes: [
                .font: subFont,
                .foregroundColor: UIColor(hex: "#5A6070")
            ])
            subAttr.draw(at: CGPoint(x: labelRect.minX + w * 0.045, y: labelRect.maxY - w * 0.085))
        }
        UIGraphicsPopContext()
    }

    private static func drawPrint(
        spec: VeritasCoverSpec,
        title: String,
        notebookID: UUID,
        in ctx: CGContext,
        bounds: CGRect
    ) {
        let w = bounds.width
        let h = bounds.height
        ctx.setFillColor(UIColor(hex: "#FAF7F0").cgColor)
        ctx.fill(bounds)

        var seed = UInt64(spec.seed) ^ UInt64(abs(notebookID.uuidString.hashValue))
        func nextVal() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((seed >> 33) & 0xFFFF) / 65535.0
        }

        let ink1 = UIColor(hex: spec.primaryInk.hexRGB).withAlphaComponent(0.84)
        let ink2 = UIColor(hex: spec.secondaryInk.hexRGB).withAlphaComponent(0.76)

        ctx.saveGState()
        ctx.setBlendMode(.multiply)
        let stylePick = Int(nextVal() * 3.0) % 3
        if stylePick == 0 {
            // Bold geometric riso disc + stripe band
            ctx.setFillColor(ink1.cgColor)
            let r = w * (0.32 + 0.08 * nextVal())
            let c = CGPoint(x: w * (0.58 + 0.16 * nextVal()), y: h * (0.28 + 0.12 * nextVal()))
            ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))

            ctx.setFillColor(ink2.cgColor)
            ctx.fill(CGRect(x: 0, y: h * 0.48, width: w, height: h * 0.24))
        } else if stylePick == 1 {
            // Risograph halftone grid
            ctx.setFillColor(ink1.cgColor)
            let cell = max(12.0, w * 0.11)
            let rad = cell * 0.34
            var y = cell * 0.5
            while y < h + cell {
                var x = cell * 0.5
                while x < w + cell {
                    ctx.fillEllipse(in: CGRect(x: x - rad, y: y - rad, width: rad * 2, height: rad * 2))
                    x += cell
                }
                y += cell
            }
            ctx.setFillColor(ink2.cgColor)
            let barH = h * 0.30
            ctx.fill(CGRect(x: 0, y: h * 0.15, width: w, height: barH))
        } else {
            // Diagonal riso stripes + ring
            ctx.setFillColor(ink1.cgColor)
            ctx.saveGState()
            ctx.translateBy(x: w * 0.5, y: h * 0.5)
            ctx.rotate(by: -0.65)
            let reach = hypot(w, h)
            var x = -reach
            while x < reach {
                ctx.fill(CGRect(x: x, y: -reach, width: w * 0.06, height: reach * 2))
                x += w * 0.14
            }
            ctx.restoreGState()
            ctx.setStrokeColor(ink2.cgColor)
            ctx.setLineWidth(w * 0.09)
            ctx.strokeEllipse(in: CGRect(x: w * 0.18, y: h * 0.18, width: w * 0.64, height: w * 0.64))
        }
        ctx.restoreGState()

        ctx.setFillColor(UIColor(hex: "#1C1C21").withAlphaComponent(0.22).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w * 0.075, height: h))

        let font = UIFont.systemFont(ofSize: max(13, w * 0.095), weight: .heavy)
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byWordWrapping
        let attr = NSAttributedString(string: title.uppercased(), attributes: [
            .font: font,
            .foregroundColor: UIColor(hex: "#1C1C21"),
            .paragraphStyle: para
        ])
        let pad = w * 0.045
        let box = CGRect(x: w * 0.14, y: h * 0.66, width: w * 0.74, height: h * 0.24)
        ctx.setFillColor(UIColor(hex: "#FAF7F0").cgColor)
        ctx.fill(box)
        UIGraphicsPushContext(ctx)
        attr.draw(with: box.insetBy(dx: pad, dy: pad), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        UIGraphicsPopContext()
    }

    private static func drawFirstPage(
        spec: VeritasCoverSpec,
        image: CGImage?,
        in ctx: CGContext,
        bounds: CGRect
    ) {
        let w = bounds.width
        let spineW = w * 0.085
        let area = CGRect(x: spineW, y: 0, width: w - spineW, height: bounds.height)
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fill(area)
        if let image {
            ctx.saveGState()
            ctx.clip(to: area)
            ctx.translateBy(x: 0, y: area.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(image, in: CGRect(x: area.minX, y: 0, width: area.width, height: area.height))
            ctx.restoreGState()
        }
        ctx.setFillColor(UIColor(hex: spec.cloth.hexRGB).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: spineW, height: bounds.height))
    }
}

public struct NoteCoverPickerSheet: View {
    public let noteTitle: String
    public let notebookID: UUID
    public let assetDirectory: URL?
    public let palette: VeritasThemePalette
    @State private var draftSpec: VeritasCoverSpec
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var customImage: UIImage?
    @State private var customImageJPEGData: Data?
    public let onApply: (VeritasCoverSpec?, Data?) -> Void
    @Environment(\.dismiss) private var dismiss

    public init(
        noteTitle: String,
        notebookID: UUID,
        currentCover: VeritasCoverSpec?,
        assetDirectory: URL? = nil,
        palette: VeritasThemePalette,
        onApply: @escaping (VeritasCoverSpec?, Data?) -> Void
    ) {
        self.noteTitle = noteTitle
        self.notebookID = notebookID
        self.assetDirectory = assetDirectory
        self.palette = palette
        self._draftSpec = State(initialValue: currentCover ?? VeritasCoverSpec())
        if let dir = assetDirectory,
           let fname = currentCover?.customImageFilename,
           let data = try? Data(contentsOf: dir.appendingPathComponent(fname)),
           let loaded = UIImage(data: data) {
            self._customImage = State(initialValue: loaded)
        } else {
            self._customImage = State(initialValue: nil)
        }
        self._customImageJPEGData = State(initialValue: nil)
        self.onApply = onApply
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                let preview = VeritasCoverRenderer.render(
                    spec: draftSpec,
                    title: noteTitle,
                    subtitle: "VERITAS NOTEBOOK",
                    notebookID: notebookID,
                    customCoverImage: customImage,
                    size: CGSize(width: 180, height: 230),
                    scale: 2.0
                )
                Image(uiImage: preview)
                    .resizable()
                    .scaledToFit()
                    .frame(height: 210)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .shadow(color: .black.opacity(0.22), radius: 10, y: 4)

                Picker("Cover Style", selection: $draftSpec.style) {
                    Text("Cloth Book").tag(VeritasCoverStyle.cloth)
                    Text("Riso Print").tag(VeritasCoverStyle.print)
                    Text("First Page").tag(VeritasCoverStyle.firstPage)
                    Text("Photo").tag(VeritasCoverStyle.customImage)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                if draftSpec.style == .customImage {
                    VStack(spacing: 12) {
                        PhotosPicker(
                            selection: $selectedPhotoItem,
                            matching: .images,
                            photoLibrary: .shared()
                        ) {
                            Label(
                                customImage == nil ? "Choose Photo for Cover" : "Change Cover Photo",
                                systemImage: "photo.on.rectangle.angled"
                            )
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .background(palette.accentBlue, in: Capsule())
                            .foregroundStyle(.white)
                        }
                        if customImage == nil && draftSpec.customImageFilename == nil {
                            Text("Select an image from your iPad Photos library to use as this note's cover.")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 24)
                        }
                    }
                    .onChange(of: selectedPhotoItem) { _, newItem in
                        guard let newItem else { return }
                        Task {
                            if let data = try? await newItem.loadTransferable(type: Data.self),
                               let uiImg = UIImage(data: data) {
                                let resized = Self.downsampledCoverImage(uiImg, maxDimension: 1200)
                                let jpeg = resized.jpegData(compressionQuality: 0.88)
                                await MainActor.run {
                                    customImage = resized
                                    customImageJPEGData = jpeg
                                }
                            }
                        }
                    }
                } else if draftSpec.style == .cloth || draftSpec.style == .firstPage {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(VeritasClothColor.allCases, id: \.self) { cloth in
                                let isSel = draftSpec.cloth == cloth
                                Button {
                                    draftSpec.cloth = cloth
                                } label: {
                                    VStack(spacing: 4) {
                                        Circle()
                                            .fill(Color(hex: cloth.hexRGB))
                                            .frame(width: 34, height: 34)
                                            .overlay(
                                                Circle().stroke(isSel ? palette.accentBlue : palette.cardBorder, lineWidth: isSel ? 2.8 : 1)
                                            )
                                        Text(cloth.displayName)
                                            .font(.caption2)
                                            .foregroundStyle(palette.secondaryText)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal)
                    }
                } else {
                    VStack(spacing: 10) {
                        HStack(spacing: 12) {
                            Text("Ink 1:").font(.caption.weight(.semibold))
                            ForEach(VeritasRisoInk.allCases, id: \.self) { ink in
                                Button {
                                    draftSpec.primaryInk = ink
                                } label: {
                                    Circle()
                                        .fill(Color(hex: ink.hexRGB))
                                        .frame(width: 28, height: 28)
                                        .overlay(Circle().stroke(draftSpec.primaryInk == ink ? palette.accentBlue : Color.clear, lineWidth: 2.5))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        HStack(spacing: 12) {
                            Text("Ink 2:").font(.caption.weight(.semibold))
                            ForEach(VeritasRisoInk.allCases, id: \.self) { ink in
                                Button {
                                    draftSpec.secondaryInk = ink
                                } label: {
                                    Circle()
                                        .fill(Color(hex: ink.hexRGB))
                                        .frame(width: 28, height: 28)
                                        .overlay(Circle().stroke(draftSpec.secondaryInk == ink ? palette.accentBlue : Color.clear, lineWidth: 2.5))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        Button("Shuffle Print Pattern") {
                            draftSpec.seed &+= 1
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                Spacer()
            }
            .padding(.top, 18)
            .navigationTitle("Note Cover")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Remove Cover", role: .destructive) {
                        onApply(nil, nil)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        onApply(draftSpec, customImageJPEGData)
                        dismiss()
                    }
                    .disabled(draftSpec.style == .customImage && customImage == nil && draftSpec.customImageFilename == nil)
                }
            }
        }
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    private static func downsampledCoverImage(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let w = image.size.width
        let h = image.size.height
        guard max(w, h) > maxDimension, w > 0, h > 0 else { return image }
        let ratio = maxDimension / max(w, h)
        let targetSize = CGSize(width: w * ratio, height: h * ratio)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        return UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }
}
