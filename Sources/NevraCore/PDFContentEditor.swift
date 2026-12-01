import Foundation
import AppKit
import PDFKit
import CoreText
import Vision

public enum PDFEditElementKind: String, Codable, Sendable {
    case text
    case image
    case erase
}

public enum PDFEditSource: String, Codable, Sendable {
    case detected
    case ocr
    case cutRegion
    case userAdded
}

public struct PDFEditTextStyle: Codable, Sendable, Equatable {
    public var fontFamily: String
    public var fontSize: Double
    public var color: String
    public var bold: Bool
    public var italic: Bool
    public var alignment: String

    public init(fontFamily: String, fontSize: Double, color: String, bold: Bool, italic: Bool, alignment: String) {
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        self.color = color
        self.bold = bold
        self.italic = italic
        self.alignment = alignment
    }
}

public struct PDFEditElement: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    public var pageIndex: Int
    public var kind: PDFEditElementKind
    public var source: PDFEditSource
    public var originalRect: EditRect?
    public var originalText: String?
    public var originalStyle: PDFEditTextStyle?
    public var rect: EditRect
    public var text: String
    public var fontFamily: String
    public var fontSize: Double
    public var color: String
    public var bold: Bool
    public var italic: Bool
    public var alignment: String
    public var patchColor: String?
    public var imageURL: URL?
    public var imagePNGData: Data?
    public var rotation: Int
    public var opacity: Double
    public var isDeleted: Bool

    public init(
        id: UUID = UUID(),
        pageIndex: Int,
        kind: PDFEditElementKind,
        source: PDFEditSource = .detected,
        originalRect: EditRect? = nil,
        originalText: String? = nil,
        originalStyle: PDFEditTextStyle? = nil,
        rect: EditRect,
        text: String = "",
        fontFamily: String = "Helvetica",
        fontSize: Double = 14,
        color: String = "#000000",
        bold: Bool = false,
        italic: Bool = false,
        alignment: String = "left",
        patchColor: String? = nil,
        imageURL: URL? = nil,
        imagePNGData: Data? = nil,
        rotation: Int = 0,
        opacity: Double = 1,
        isDeleted: Bool = false
    ) {
        self.id = id
        self.pageIndex = pageIndex
        self.kind = kind
        self.source = source
        self.originalRect = originalRect
        self.originalText = originalText
        self.originalStyle = originalStyle
        self.rect = rect
        self.text = text
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        self.color = color
        self.bold = bold
        self.italic = italic
        self.alignment = alignment
        self.patchColor = patchColor
        self.imageURL = imageURL
        self.imagePNGData = imagePNGData
        self.rotation = rotation
        self.opacity = opacity
        self.isDeleted = isDeleted
    }

    public var isModifiedFromOriginal: Bool {
        if source == .userAdded || source == .cutRegion || kind == .erase { return true }
        if isDeleted { return true }
        if let originalRect, !rectsAlmostEqual(originalRect, rect) { return true }
        if kind == .text {
            if let originalText, originalText != text { return true }
            if let originalStyle {
                let currentStyle = PDFEditTextStyle(fontFamily: fontFamily, fontSize: fontSize, color: color, bold: bold, italic: italic, alignment: alignment)
                if originalStyle != currentStyle { return true }
            }
        }
        if kind == .image, (imageURL != nil || rotation % 360 != 0 || opacity < 0.999) { return true }
        return false
    }

    private func rectsAlmostEqual(_ a: EditRect, _ b: EditRect) -> Bool {
        abs(a.x - b.x) < 0.25 && abs(a.y - b.y) < 0.25 && abs(a.width - b.width) < 0.25 && abs(a.height - b.height) < 0.25
    }
}

public struct PDFContentEditPlan: Codable, Sendable, Equatable {
    public var elements: [PDFEditElement]
    public var pageBackgroundColors: [Int: String]

    public init(elements: [PDFEditElement] = [], pageBackgroundColors: [Int: String] = [:]) {
        self.elements = elements
        self.pageBackgroundColors = pageBackgroundColors
    }

    public func elements(for pageIndex: Int) -> [PDFEditElement] {
        elements.filter { $0.pageIndex == pageIndex }
    }

    public var hasChanges: Bool {
        elements.contains { $0.isModifiedFromOriginal }
    }
}

public struct PDFPageInspection: Sendable {
    public var pageIndex: Int
    public var pageSize: CGSize
    public var backgroundColor: String
    public var hasNativeText: Bool
    public var elements: [PDFEditElement]

    public init(pageIndex: Int, pageSize: CGSize, backgroundColor: String, hasNativeText: Bool, elements: [PDFEditElement]) {
        self.pageIndex = pageIndex
        self.pageSize = pageSize
        self.backgroundColor = backgroundColor
        self.hasNativeText = hasNativeText
        self.elements = elements
    }
}

public enum PDFContentEditor {
    public static func visualSize(of page: PDFPage) -> CGSize {
        PDFOfficeCodec.visualBounds(page).size
    }

    public static func pdfToBottomLeftTransform(for page: PDFPage) -> CGAffineTransform {
        let size = visualSize(of: page)
        let target = CGRect(origin: .zero, size: size)
        guard let cgPage = page.pageRef else { return .identity }
        let delta = Int32(page.rotation) - cgPage.rotationAngle
        return cgPage.getDrawingTransform(.mediaBox, rect: target, rotate: delta, preserveAspectRatio: true)
    }

    public static func topLeftRect(fromMediaRect rect: CGRect, on page: PDFPage) -> EditRect {
        let size = visualSize(of: page)
        let bl = rect.applying(pdfToBottomLeftTransform(for: page))
        let clipped = bl.intersection(CGRect(origin: .zero, size: size))
        let r = clipped.isNull ? bl : clipped
        return EditRect(x: r.minX, y: size.height - r.maxY, width: max(1, r.width), height: max(1, r.height))
    }

    public static func bottomLeftRect(fromTopLeft rect: EditRect, pageSize: CGSize) -> CGRect {
        CGRect(x: rect.x, y: pageSize.height - rect.y - rect.height, width: rect.width, height: rect.height)
    }

    public static func renderPreviewImage(_ page: PDFPage, dpi: Int = 144, token: CancellationToken = .init()) throws -> CGImage {
        let size = visualSize(of: page)
        let scale = CGFloat(max(36, min(400, dpi))) / 72
        let width = max(1, Int(ceil(size.width * scale)))
        let height = max(1, Int(ceil(size.height * scale)))
        guard width <= 16000, height <= 16000,
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw NevraError.failed("The PDF page is too large to preview.")
        }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.scaleBy(x: scale, y: scale)
        drawOriginalPage(page, in: ctx)
        try token.check()
        guard let image = ctx.makeImage() else {
            throw NevraError.failed("Could not render PDF page preview.")
        }
        return image
    }

    public static func cropVisualRegion(_ topLeft: EditRect, on page: PDFPage, dpi: Int = 300, token: CancellationToken = .init()) throws -> Data {
        try token.check()
        let size = visualSize(of: page)
        let scale = CGFloat(max(72, min(600, dpi))) / 72
        let pixelW = max(1, Int(ceil(topLeft.width * scale)))
        let pixelH = max(1, Int(ceil(topLeft.height * scale)))
        guard pixelW <= 16000, pixelH <= 16000,
              let ctx = CGContext(data: nil, width: pixelW, height: pixelH, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw NevraError.failed("Selected region is too large to extract.")
        }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))
        ctx.scaleBy(x: scale, y: scale)
        let bl = bottomLeftRect(fromTopLeft: topLeft, pageSize: size)
        ctx.translateBy(x: -bl.minX, y: -bl.minY)
        drawOriginalPage(page, in: ctx)
        try token.check()
        guard let cg = ctx.makeImage(),
              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
            throw NevraError.failed("Could not extract region from PDF page.")
        }
        return png
    }

    public static func inspect(page: PDFPage, at pageIndex: Int, includeOCRIfEmpty: Bool = false, token: CancellationToken = .init()) throws -> PDFPageInspection {
        try token.check()
        let size = visualSize(of: page)
        let preview = try renderPreviewImage(page, dpi: 72, token: token)
        let pageBackground = dominantBorderColor(in: preview)
        let nativeText = !(page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        var elements: [PDFEditElement] = []

        // 1. Placed images (exclude full-page background wrappers > 88% area)
        let imageRegions = try PDFPlacedImages.regions(page, token: token)
        let pageArea = max(1, size.width * size.height)
        for mediaRect in imageRegions {
            try token.check()
            let rect = topLeftRect(fromMediaRect: mediaRect, on: page)
            let area = rect.width * rect.height
            if area / pageArea > 0.88 { continue }
            if rect.width < 6 || rect.height < 6 { continue }
            let png = try cropVisualRegion(rect, on: page, dpi: 240, token: token)
            let patch = sampleBorderColor(around: rect, in: preview, fallback: pageBackground)
            elements.append(PDFEditElement(
                pageIndex: pageIndex,
                kind: .image,
                source: .detected,
                originalRect: rect,
                rect: rect,
                patchColor: patch,
                imagePNGData: png
            ))
        }

        // 2. Native text blocks
        if nativeText {
            elements += try extractNativeTextElements(from: page, pageIndex: pageIndex, preview: preview, fallbackBackground: pageBackground, token: token)
        } else if includeOCRIfEmpty {
            elements += try extractOCRTextElements(from: page, pageIndex: pageIndex, preview: preview, fallbackBackground: pageBackground, token: token)
        }

        return PDFPageInspection(
            pageIndex: pageIndex,
            pageSize: size,
            backgroundColor: pageBackground,
            hasNativeText: nativeText,
            elements: elements
        )
    }

    public static func recognizeTextElements(from page: PDFPage, pageIndex: Int, token: CancellationToken = .init()) throws -> [PDFEditElement] {
        let preview = try renderPreviewImage(page, dpi: 72, token: token)
        let background = dominantBorderColor(in: preview)
        return try extractOCRTextElements(from: page, pageIndex: pageIndex, preview: preview, fallbackBackground: background, token: token)
    }

    public static func sampleBackgroundHex(for topLeft: EditRect, on page: PDFPage) -> String {
        guard let preview = try? renderPreviewImage(page, dpi: 72) else { return "#FFFFFF" }
        let fallback = dominantBorderColor(in: preview)
        return sampleBorderColor(around: topLeft, in: preview, fallback: fallback)
    }

    public static func export(_ input: URL, plan: PDFContentEditPlan, options: OperationOptions, token: CancellationToken = .init(), progress: ProgressHandler = { _, _ in }) throws -> [URL] {
        let pdf = try PDFEngine.open(input, password: options.password)
        let output = OutputFiles.unique(for: input, extension: "pdf", suffix: " - Edited", directory: options.outputDirectory)
        guard let consumer = CGDataConsumer(url: output as CFURL),
              let ctx = CGContext(consumer: consumer, mediaBox: nil, nil) else {
            throw NevraError.failed("Could not create the edited PDF file.")
        }

        let total = max(1, pdf.pageCount)
        for pageIndex in 0..<pdf.pageCount {
            try token.check()
            progress(Double(pageIndex) / Double(total), "Saving page \(pageIndex + 1) of \(total)…")
            guard let page = pdf.page(at: pageIndex) else { continue }
            let size = visualSize(of: page)
            var mediaBox = CGRect(origin: .zero, size: size)
            let boxData = Data(bytes: &mediaBox, count: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox: boxData] as CFDictionary)

            let pageElements = plan.elements(for: pageIndex)
            let modified = pageElements.filter { $0.isModifiedFromOriginal }
            let fallbackBackground = plan.pageBackgroundColors[pageIndex] ?? "#FFFFFF"

            if options.pdfFlattenEditedPages && !modified.isEmpty {
                let raster = try renderFlattenedPage(page, pageSize: size, modified: modified, fallbackBackground: fallbackBackground, dpi: options.dpi, token: token)
                ctx.draw(raster, in: mediaBox)
                // Re-draw vector text edits on top so edited/added text remains crisp and selectable
                for element in modified where element.kind == .text && !element.isDeleted {
                    drawTextElement(element, pageSize: size, in: ctx)
                }
            } else {
                drawOriginalPage(page, in: ctx)
                drawPatchLayers(modified: modified, pageSize: size, fallbackBackground: fallbackBackground, in: ctx)
                drawVisibleElements(modified: modified, pageSize: size, in: ctx)
            }

            ctx.endPDFPage()
        }
        ctx.closePDF()
        try token.check()
        progress(1, "Saved edited PDF")
        return [output]
    }

    // MARK: - Drawing & Rendering

    private static func drawOriginalPage(_ page: PDFPage, in ctx: CGContext) {
        guard let cgPage = page.pageRef else { return }
        ctx.saveGState()
        ctx.concatenate(pdfToBottomLeftTransform(for: page))
        ctx.drawPDFPage(cgPage)
        ctx.restoreGState()
        for annotation in page.annotations {
            ctx.saveGState()
            annotation.draw(with: .mediaBox, in: ctx)
            ctx.restoreGState()
        }
    }

    private static func renderFlattenedPage(_ page: PDFPage, pageSize: CGSize, modified: [PDFEditElement], fallbackBackground: String, dpi: Int, token: CancellationToken) throws -> CGImage {
        let scale = CGFloat(max(144, min(400, dpi))) / 72
        let w = max(1, Int(ceil(pageSize.width * scale)))
        let h = max(1, Int(ceil(pageSize.height * scale)))
        guard w <= 16000, h <= 16000,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw NevraError.failed("The PDF page is too large to flatten.")
        }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        drawOriginalPage(page, in: ctx)
        drawPatchLayers(modified: modified, pageSize: pageSize, fallbackBackground: fallbackBackground, in: ctx)
        for element in modified where element.kind == .image && !element.isDeleted {
            drawImageElement(element, pageSize: pageSize, in: ctx)
        }
        try token.check()
        guard let cg = ctx.makeImage() else {
            throw NevraError.failed("Could not render flattened PDF page.")
        }
        return cg
    }

    private static func drawPatchLayers(modified: [PDFEditElement], pageSize: CGSize, fallbackBackground: String, in ctx: CGContext) {
        for element in modified {
            if element.kind == .erase {
                let rect = bottomLeftRect(fromTopLeft: element.rect, pageSize: pageSize)
                ctx.setFillColor(ImageEngine.color(element.patchColor ?? element.color).copy(alpha: 1) ?? CGColor(gray: 1, alpha: 1))
                ctx.fill(rect)
                continue
            }
            if let original = element.originalRect {
                let pad: Double = element.kind == .text ? 1.5 : 1.0
                let padded = EditRect(
                    x: max(0, original.x - pad),
                    y: max(0, original.y - pad),
                    width: min(pageSize.width - max(0, original.x - pad), original.width + pad * 2),
                    height: min(pageSize.height - max(0, original.y - pad), original.height + pad * 2)
                )
                let rect = bottomLeftRect(fromTopLeft: padded, pageSize: pageSize)
                let hex = element.patchColor ?? fallbackBackground
                ctx.setFillColor(ImageEngine.color(hex).copy(alpha: 1) ?? CGColor(gray: 1, alpha: 1))
                ctx.fill(rect)
            }
        }
    }

    private static func drawVisibleElements(modified: [PDFEditElement], pageSize: CGSize, in ctx: CGContext) {
        for element in modified where !element.isDeleted && element.kind != .erase {
            switch element.kind {
            case .image:
                drawImageElement(element, pageSize: pageSize, in: ctx)
            case .text:
                drawTextElement(element, pageSize: pageSize, in: ctx)
            case .erase:
                break
            }
        }
    }

    private static func drawImageElement(_ element: PDFEditElement, pageSize: CGSize, in ctx: CGContext) {
        let cgImage: CGImage?
        if let url = element.imageURL {
            cgImage = try? ImageEngine.load(url)
        } else if let data = element.imagePNGData,
                  let ns = NSImage(data: data),
                  let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            cgImage = cg
        } else {
            cgImage = nil
        }
        guard let cgImage else { return }
        let bl = bottomLeftRect(fromTopLeft: element.rect, pageSize: pageSize)
        ctx.saveGState()
        ctx.setAlpha(CGFloat(max(0, min(1, element.opacity))))
        let turns = ((element.rotation % 360) + 360) % 360
        if turns != 0 {
            ctx.translateBy(x: bl.midX, y: bl.midY)
            ctx.rotate(by: -CGFloat(turns) * .pi / 180)
            let drawRect = CGRect(x: -bl.width / 2, y: -bl.height / 2, width: bl.width, height: bl.height)
            ctx.draw(cgImage, in: drawRect)
        } else {
            ctx.draw(cgImage, in: bl)
        }
        ctx.restoreGState()
    }

    private static func drawTextElement(_ element: PDFEditElement, pageSize: CGSize, in ctx: CGContext) {
        guard !element.text.isEmpty else { return }
        let bl = bottomLeftRect(fromTopLeft: element.rect, pageSize: pageSize)
        let font = resolveNSFont(family: element.fontFamily, size: CGFloat(max(4, element.fontSize)), bold: element.bold, italic: element.italic)
        let paragraph = NSMutableParagraphStyle()
        switch element.alignment {
        case "center": paragraph.alignment = .center
        case "right": paragraph.alignment = .right
        default: paragraph.alignment = .left
        }
        paragraph.lineSpacing = max(0, CGFloat(element.fontSize) * 0.12)
        let cgColor = ImageEngine.color(element.color).copy(alpha: 1) ?? CGColor(gray: 0, alpha: 1)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(cgColor: cgColor) ?? NSColor.black,
            .paragraphStyle: paragraph
        ]
        let attributed = NSAttributedString(string: element.text, attributes: attrs)
        let framesetter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)
        // Give vertical breathing room slightly below bottom edge so descenders don't clip
        let drawBox = CGRect(x: bl.minX, y: bl.minY - max(4, bl.height * 0.15), width: max(12, bl.width + 4), height: max(12, bl.height * 1.3 + 8))
        let path = CGPath(rect: drawBox, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        ctx.saveGState()
        ctx.textMatrix = .identity
        CTFrameDraw(frame, ctx)
        ctx.restoreGState()
    }

    public static func resolveNSFont(family: String, size: CGFloat, bold: Bool, italic: Bool) -> NSFont {
        let baseName: String
        switch family.lowercased() {
        case "system", "sans": baseName = NSFont.systemFont(ofSize: size).fontName
        case "rounded":
            let descriptor = NSFont.systemFont(ofSize: size).fontDescriptor.withDesign(.rounded)
            let base = descriptor.flatMap { NSFont(descriptor: $0, size: size) } ?? NSFont.systemFont(ofSize: size)
            var traits: NSFontDescriptor.SymbolicTraits = []
            if bold { traits.insert(.bold) }
            if italic { traits.insert(.italic) }
            if !traits.isEmpty, let styled = NSFont(descriptor: base.fontDescriptor.withSymbolicTraits(traits), size: size) { return styled }
            return base
        case "serif": baseName = "Times New Roman"
        case "monospaced", "mono": baseName = "Menlo"
        default: baseName = family
        }
        let manager = NSFontManager.shared
        var font = NSFont(name: baseName, size: size) ?? NSFont.systemFont(ofSize: size)
        if bold { font = manager.convert(font, toHaveTrait: .boldFontMask) }
        if italic { font = manager.convert(font, toHaveTrait: .italicFontMask) }
        return font
    }

    // MARK: - Text Extraction

    private struct GlyphBox {
        var text: String
        var rect: EditRect
        var family: String
        var fontSize: Double
        var color: String
        var bold: Bool
        var italic: Bool
    }

    private struct LineBox {
        var text: String
        var rect: EditRect
        var family: String
        var fontSize: Double
        var color: String
        var bold: Bool
        var italic: Bool
    }

    private static func extractNativeTextElements(from page: PDFPage, pageIndex: Int, preview: CGImage, fallbackBackground: String, token: CancellationToken) throws -> [PDFEditElement] {
        guard let attributed = page.attributedString, attributed.length > 0 else { return [] }
        let ns = attributed.string as NSString
        var glyphs: [GlyphBox] = []
        var index = 0
        while index < ns.length {
            if index % 256 == 0 { try token.check() }
            let range = ns.rangeOfComposedCharacterSequence(at: index)
            let value = ns.substring(with: range)
            let attrs = attributed.attributes(at: index, effectiveRange: nil)
            index = NSMaxRange(range)
            if value == "\n" || value == "\r" || value == "\u{0c}" { continue }
            guard let selection = page.selection(for: range) else { continue }
            let mediaRect = selection.bounds(for: page)
            if mediaRect.isNull || mediaRect.isInfinite || mediaRect.width <= 0 || mediaRect.height <= 0 { continue }
            let visual = topLeftRect(fromMediaRect: mediaRect, on: page)
            let meta = extractStyle(attrs)
            glyphs.append(GlyphBox(text: value, rect: visual, family: meta.family, fontSize: meta.size, color: meta.color, bold: meta.bold, italic: meta.italic))
        }

        // Group glyphs into horizontal lines (in top-left coordinates: smaller y is higher)
        var rowGroups: [[GlyphBox]] = []
        for g in glyphs.sorted(by: { ($0.rect.y + $0.rect.height / 2) < ($1.rect.y + $1.rect.height / 2) }) {
            let cy = g.rect.y + g.rect.height / 2
            if let rowIdx = rowGroups.indices.reversed().first(where: { idx in
                guard let first = rowGroups[idx].first else { return false }
                let fy = first.rect.y + first.rect.height / 2
                return abs(fy - cy) < max(3, min(first.rect.height, g.rect.height) * 0.45)
            }) {
                rowGroups[rowIdx].append(g)
            } else {
                rowGroups.append([g])
            }
        }

        var lines: [LineBox] = []
        for group in rowGroups {
            let sorted = group.sorted { $0.rect.x < $1.rect.x }
            var current: LineBox?
            var prev: GlyphBox?
            for g in sorted {
                let isSpace = g.text.trimmingCharacters(in: .whitespaces).isEmpty
                if isSpace && g.rect.width > max(12, g.fontSize * 0.9) {
                    if let c = current, !c.text.trimmingCharacters(in: .whitespaces).isEmpty { lines.append(c) }
                    current = nil; prev = nil; continue
                }
                if let prev {
                    let gap = g.rect.x - (prev.rect.x + prev.rect.width)
                    let styleChanged = prev.color != g.color || abs(prev.fontSize - g.fontSize) > 2
                    if gap > max(14, g.fontSize * 1.05) || (styleChanged && gap > 4) {
                        if let c = current, !c.text.trimmingCharacters(in: .whitespaces).isEmpty { lines.append(c) }
                        current = nil
                    } else if gap > g.fontSize * 0.18, let cur = current, !cur.text.hasSuffix(" "), g.text != " " {
                        current?.text += " "
                    }
                }
                if current == nil {
                    current = LineBox(text: g.text, rect: g.rect, family: g.family, fontSize: g.fontSize, color: g.color, bold: g.bold, italic: g.italic)
                } else if let cur = current {
                    let minX = min(cur.rect.x, g.rect.x)
                    let minY = min(cur.rect.y, g.rect.y)
                    let maxX = max(cur.rect.x + cur.rect.width, g.rect.x + g.rect.width)
                    let maxY = max(cur.rect.y + cur.rect.height, g.rect.y + g.rect.height)
                    current?.rect = EditRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                    current?.text += g.text
                }
                prev = g
            }
            if let c = current, !c.text.trimmingCharacters(in: .whitespaces).isEmpty { lines.append(c) }
        }

        // Merge vertically adjacent lines that share same style & column into natural paragraphs
        lines.sort { abs($0.rect.y - $1.rect.y) > 2 ? $0.rect.y < $1.rect.y : $0.rect.x < $1.rect.x }
        var used = [Bool](repeating: false, count: lines.count)
        var elements: [PDFEditElement] = []

        for i in lines.indices where !used[i] {
            used[i] = true
            var block = [lines[i]]
            while let last = block.last {
                let nextIdx = lines.indices.first { j in
                    guard !used[j] else { return false }
                    let cand = lines[j]
                    let dy = cand.rect.y - (last.rect.y + last.rect.height)
                    let sameX = abs(cand.rect.x - last.rect.x) < 14
                    let sameStyle = abs(cand.fontSize - last.fontSize) < 1.2 && cand.color == last.color && cand.bold == last.bold
                    return sameX && sameStyle && dy >= -2 && dy < last.fontSize * 1.45
                }
                guard let j = nextIdx else { break }
                used[j] = true
                block.append(lines[j])
            }

            let minX = block.map(\.rect.x).min() ?? 0
            let minY = block.map(\.rect.y).min() ?? 0
            let maxX = block.map { $0.rect.x + $0.rect.width }.max() ?? 0
            let maxY = block.map { $0.rect.y + $0.rect.height }.max() ?? 0
            let combinedRect = EditRect(x: minX, y: minY, width: max(8, maxX - minX), height: max(8, maxY - minY))
            let combinedText = block.map { $0.text.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
            let first = block[0]
            let patch = sampleBorderColor(around: combinedRect, in: preview, fallback: fallbackBackground)

            let style = PDFEditTextStyle(
                fontFamily: first.family,
                fontSize: max(6, first.fontSize),
                color: first.color,
                bold: first.bold,
                italic: first.italic,
                alignment: "left"
            )
            elements.append(PDFEditElement(
                pageIndex: pageIndex,
                kind: .text,
                source: .detected,
                originalRect: combinedRect,
                originalText: combinedText,
                originalStyle: style,
                rect: combinedRect,
                text: combinedText,
                fontFamily: style.fontFamily,
                fontSize: style.fontSize,
                color: style.color,
                bold: style.bold,
                italic: style.italic,
                alignment: style.alignment,
                patchColor: patch
            ))
        }
        return elements
    }

    private static func extractOCRTextElements(from page: PDFPage, pageIndex: Int, preview: CGImage, fallbackBackground: String, token: CancellationToken) throws -> [PDFEditElement] {
        let size = visualSize(of: page)
        let cg = try renderPreviewImage(page, dpi: 180, token: token)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try VNImageRequestHandler(cgImage: cg).perform([request])
        try token.check()

        var elements: [PDFEditElement] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let box = observation.boundingBox // normalized bottom-left origin
            let rect = EditRect(
                x: box.minX * size.width,
                y: (1 - box.maxY) * size.height,
                width: max(8, box.width * size.width),
                height: max(8, box.height * size.height)
            )
            let patch = sampleBorderColor(around: rect, in: preview, fallback: fallbackBackground)
            let textColor = sampleDominantInkColor(inside: rect, backgroundHex: patch, in: preview)
            let style = PDFEditTextStyle(
                fontFamily: "system",
                fontSize: max(8, (rect.height * 0.78).rounded()),
                color: textColor,
                bold: false,
                italic: false,
                alignment: "left"
            )
            elements.append(PDFEditElement(
                pageIndex: pageIndex,
                kind: .text,
                source: .ocr,
                originalRect: rect,
                originalText: candidate.string,
                originalStyle: style,
                rect: rect,
                text: candidate.string,
                fontFamily: style.fontFamily,
                fontSize: style.fontSize,
                color: style.color,
                bold: style.bold,
                italic: style.italic,
                alignment: style.alignment,
                patchColor: patch
            ))
        }
        return elements
    }

    private static func extractStyle(_ attrs: [NSAttributedString.Key: Any]) -> (family: String, size: Double, color: String, bold: Bool, italic: Bool) {
        let font = attrs[.font] as? NSFont ?? NSFont.systemFont(ofSize: 12)
        let traits = font.fontDescriptor.symbolicTraits
        let family = (font.familyName ?? font.fontName).replacingOccurrences(of: "^[A-Z]{6}\\+", with: "", options: .regularExpression)
        let color = (attrs[.foregroundColor] as? NSColor)?.usingColorSpace(.deviceRGB)
        let hex = color.map { c -> String in
            let r = Int((max(0, min(1, c.redComponent)) * 255).rounded())
            let g = Int((max(0, min(1, c.greenComponent)) * 255).rounded())
            let b = Int((max(0, min(1, c.blueComponent)) * 255).rounded())
            return String(format: "#%02X%02X%02X", r, g, b)
        } ?? "#000000"
        return (family, (Double(font.pointSize) * 10).rounded() / 10, hex, traits.contains(.bold), traits.contains(.italic))
    }

    // MARK: - Color Sampling

    private static func dominantBorderColor(in image: CGImage) -> String {
        guard let provider = image.dataProvider, let data = provider.data, let ptr = CFDataGetBytePtr(data) else {
            return "#FFFFFF"
        }
        let w = image.width, h = image.height, bpp = image.bitsPerPixel / 8, bpr = image.bytesPerRow
        guard w > 4, h > 4, bpp >= 3 else { return "#FFFFFF" }
        var buckets: [Int: Int] = [:]
        for x in stride(from: 2, to: w - 2, by: max(1, w / 24)) {
            for y in [2, h - 3] {
                let offset = y * bpr + x * bpp
                let key = ((Int(ptr[offset]) >> 3) << 10) | ((Int(ptr[offset + 1]) >> 3) << 5) | (Int(ptr[offset + 2]) >> 3)
                buckets[key, default: 0] += 1
            }
        }
        guard let best = buckets.max(by: { $0.value < $1.value })?.key else { return "#FFFFFF" }
        let r = min(255, ((best >> 10) & 31) << 3 + 4)
        let g = min(255, ((best >> 5) & 31) << 3 + 4)
        let b = min(255, (best & 31) << 3 + 4)
        if r > 246 && g > 246 && b > 246 { return "#FFFFFF" }
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    private static func sampleBorderColor(around rect: EditRect, in image: CGImage, fallback: String) -> String {
        guard let provider = image.dataProvider, let data = provider.data, let ptr = CFDataGetBytePtr(data) else {
            return fallback
        }
        let w = image.width, h = image.height, bpp = image.bitsPerPixel / 8, bpr = image.bytesPerRow
        guard w > 4, h > 4, bpp >= 3 else { return fallback }
        let minX = max(0, Int(rect.x.rounded(.down)) - 2)
        let maxX = min(w - 1, Int((rect.x + rect.width).rounded(.up)) + 2)
        let minY = max(0, Int(rect.y.rounded(.down)) - 2)
        let maxY = min(h - 1, Int((rect.y + rect.height).rounded(.up)) + 2)

        var rSum = 0, gSum = 0, bSum = 0, count = 0
        let stepX = max(1, (maxX - minX) / 8)
        for x in stride(from: minX, through: maxX, by: stepX) {
            for y in [minY, maxY] {
                let off = y * bpr + x * bpp
                let r = Int(ptr[off]), g = Int(ptr[off + 1]), b = Int(ptr[off + 2])
                if r + g + b > 450 { rSum += r; gSum += g; bSum += b; count += 1 }
            }
        }
        guard count > 0 else { return fallback }
        let r = rSum / count, g = gSum / count, b = bSum / count
        if r > 246 && g > 246 && b > 246 { return "#FFFFFF" }
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    private static func sampleDominantInkColor(inside rect: EditRect, backgroundHex: String, in image: CGImage) -> String {
        guard let provider = image.dataProvider, let data = provider.data, let ptr = CFDataGetBytePtr(data) else {
            return "#000000"
        }
        let w = image.width, h = image.height, bpp = image.bitsPerPixel / 8, bpr = image.bytesPerRow
        guard bpp >= 3 else { return "#000000" }
        let minX = max(0, Int(rect.x)), maxX = min(w - 1, Int(rect.x + rect.width))
        let minY = max(0, Int(rect.y)), maxY = min(h - 1, Int(rect.y + rect.height))
        var bestLum = 999, bestHex = "#000000"
        for y in stride(from: minY, through: maxY, by: max(1, (maxY - minY) / 6)) {
            for x in stride(from: minX, through: maxX, by: max(1, (maxX - minX) / 10)) {
                let off = y * bpr + x * bpp
                let r = Int(ptr[off]), g = Int(ptr[off + 1]), b = Int(ptr[off + 2])
                let lum = r + g + b
                if lum < bestLum && lum < 520 {
                    bestLum = lum
                    bestHex = String(format: "#%02X%02X%02X", r, g, b)
                }
            }
        }
        return bestLum < 80 ? "#000000" : bestHex
    }
}
