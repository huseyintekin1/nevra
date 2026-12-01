import XCTest
import AppKit
import PDFKit
import CoreText
@testable import NevraCore

final class PDFContentEditorTests: XCTestCase {
    var root: URL!

    override func setUpWithError() throws {
        root = try OutputFiles.temporaryDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testInspectDetectsTextAndPlacedImageOnPage() throws {
        let input = try sampleWorksheetPDF()
        let doc = try PDFEngine.open(input)
        let page = try XCTUnwrap(doc.page(at: 0))

        let inspection = try PDFContentEditor.inspect(page: page, at: 0)
        XCTAssertTrue(inspection.hasNativeText)
        XCTAssertEqual(inspection.pageSize.width, 400, accuracy: 0.5)
        XCTAssertEqual(inspection.pageSize.height, 500, accuracy: 0.5)

        let texts = inspection.elements.filter { $0.kind == .text }
        let images = inspection.elements.filter { $0.kind == .image }
        XCTAssertTrue(texts.contains { $0.text.contains("Merhaba") })
        XCTAssertEqual(images.count, 1)
        XCTAssertNotNil(images.first?.imagePNGData)
        if let imgRect = images.first?.rect {
            XCTAssertGreaterThan(imgRect.width, 40)
            XCTAssertGreaterThan(imgRect.height, 40)
        }
    }

    func testEditMoveDeleteTextAndImageExportsCleanPDF() throws {
        let input = try sampleWorksheetPDF()
        let before = try Data(contentsOf: input)
        let doc = try PDFEngine.open(input)
        let page = try XCTUnwrap(doc.page(at: 0))
        let inspection = try PDFContentEditor.inspect(page: page, at: 0)

        var plan = PDFContentEditPlan(
            elements: inspection.elements,
            pageBackgroundColors: [0: inspection.backgroundColor]
        )

        // Modify and move text
        let textIdx = try XCTUnwrap(plan.elements.firstIndex { $0.kind == .text && $0.text.contains("Merhaba") })
        plan.elements[textIdx].text = "Yeni Başlık"
        plan.elements[textIdx].rect.y += 40

        // Move placed image
        let imgIdx = try XCTUnwrap(plan.elements.firstIndex { $0.kind == .image })
        plan.elements[imgIdx].rect.x = 220

        // Add erase patch (simulating removing a footer watermark)
        plan.elements.append(PDFEditElement(
            pageIndex: 0,
            kind: .erase,
            source: .userAdded,
            rect: EditRect(x: 20, y: 450, width: 360, height: 30),
            color: "#FFFFFF",
            patchColor: "#FFFFFF"
        ))

        // Add new text block
        plan.elements.append(PDFEditElement(
            pageIndex: 0,
            kind: .text,
            source: .userAdded,
            rect: EditRect(x: 30, y: 300, width: 180, height: 24),
            text: "Eklenen Not",
            fontFamily: "system",
            fontSize: 16,
            color: "#111111"
        ))

        var options = OperationOptions()
        options.outputDirectory = root
        options.pdfContentEdits = plan
        let outputs = try PDFEngine.tool(.editPDF, inputs: [input], options: options, token: .init())
        XCTAssertEqual(outputs.count, 1)

        let outDoc = try PDFEngine.open(outputs[0])
        XCTAssertEqual(outDoc.pageCount, 1)
        let outText = outDoc.string ?? ""
        XCTAssertTrue(outText.contains("Yeni Başlık"))
        XCTAssertTrue(outText.contains("Eklenen Not"))
        XCTAssertEqual(try Data(contentsOf: input), before)
    }

    func testFlattenModePermanentlyRemovesDeletedTextWhileKeepingNewText() throws {
        let input = try sampleWorksheetPDF()
        let doc = try PDFEngine.open(input)
        let page = try XCTUnwrap(doc.page(at: 0))
        let inspection = try PDFContentEditor.inspect(page: page, at: 0)

        var plan = PDFContentEditPlan(
            elements: inspection.elements,
            pageBackgroundColors: [0: inspection.backgroundColor]
        )

        let textIdx = try XCTUnwrap(plan.elements.firstIndex { $0.kind == .text && $0.text.contains("Merhaba") })
        plan.elements[textIdx].isDeleted = true
        plan.elements.append(PDFEditElement(
            pageIndex: 0,
            kind: .text,
            source: .userAdded,
            rect: EditRect(x: 40, y: 120, width: 200, height: 28),
            text: "Güncel Metin",
            fontFamily: "Helvetica",
            fontSize: 16,
            color: "#000000"
        ))

        var options = OperationOptions()
        options.outputDirectory = root
        options.pdfContentEdits = plan
        options.pdfFlattenEditedPages = true

        let outputs = try PDFEngine.tool(.editPDF, inputs: [input], options: options, token: .init())
        let outDoc = try PDFEngine.open(outputs[0])
        let outText = outDoc.string ?? ""
        XCTAssertFalse(outText.contains("Merhaba"))
        XCTAssertTrue(outText.contains("Güncel Metin"))
    }

    func testCutAndMoveRegionProducesValidImageAndExports() throws {
        let input = try sampleWorksheetPDF()
        let doc = try PDFEngine.open(input)
        let page = try XCTUnwrap(doc.page(at: 0))

        let region = EditRect(x: 30, y: 200, width: 80, height: 80)
        let png = try PDFContentEditor.cropVisualRegion(region, on: page, dpi: 200)
        XCTAssertFalse(png.isEmpty)

        var plan = PDFContentEditPlan(pageBackgroundColors: [0: "#FFFFFF"])
        plan.elements.append(PDFEditElement(
            pageIndex: 0,
            kind: .image,
            source: .cutRegion,
            originalRect: region,
            rect: EditRect(x: 180, y: 200, width: 80, height: 80),
            patchColor: "#FFFFFF",
            imagePNGData: png
        ))

        var options = OperationOptions()
        options.outputDirectory = root
        options.pdfContentEdits = plan
        let outputs = try PDFEngine.tool(.editPDF, inputs: [input], options: options, token: .init())
        XCTAssertEqual(try PDFEngine.open(outputs[0]).pageCount, 1)
    }

    private func sampleWorksheetPDF() throws -> URL {
        let url = root.appendingPathComponent("Worksheet.pdf")
        var rect = CGRect(x: 0, y: 0, width: 400, height: 500)
        let consumer = try XCTUnwrap(CGDataConsumer(url: url as CFURL))
        let ctx = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &rect, nil))
        let boxData = Data(bytes: &rect, count: MemoryLayout<CGRect>.size)
        ctx.beginPDFPage([kCGPDFContextMediaBox: boxData] as CFDictionary)

        // White background
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(rect)

        // Text near top (PDF bottom-left y = 420 -> top-left y ~ 60)
        let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: "Merhaba Dünya",
            attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]
        ))
        ctx.textPosition = CGPoint(x: 40, y: 420)
        CTLineDraw(line, ctx)

        // Embedded image (80x80 at x=40, y=220 in PDF coords)
        let imgCG = try solidRedSquare(size: 80)
        ctx.draw(imgCG, in: CGRect(x: 40, y: 220, width: 80, height: 80))

        ctx.endPDFPage()
        ctx.closePDF()
        return url
    }

    private func solidRedSquare(size: Int) throws -> CGImage {
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(NSColor.red.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        return try XCTUnwrap(ctx.makeImage())
    }
}
