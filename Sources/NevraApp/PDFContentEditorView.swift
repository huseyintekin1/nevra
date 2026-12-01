import SwiftUI
import AppKit
import PDFKit
import NevraCore
import UniformTypeIdentifiers

enum PDFEditorToolMode: String, CaseIterable, Identifiable {
    case select
    case erase
    case cutMove
    case addText

    var id: String { rawValue }
    var title: String {
        switch self {
        case .select: return "Select / Edit"
        case .erase: return "Erase Area"
        case .cutMove: return "Cut & Move"
        case .addText: return "Add Text"
        }
    }
    var symbol: String {
        switch self {
        case .select: return "cursorarrow"
        case .erase: return "eraser"
        case .cutMove: return "scissors"
        case .addText: return "textformat"
        }
    }
}

struct PDFContentEditorWorkspace: View {
    let document: PDFDocument?
    @Binding var plan: PDFContentEditPlan
    @Binding var currentPage: Int
    @Binding var flattenEditedPages: Bool
    let isLoading: Bool
    let onError: (String) -> Void

    @State private var mode: PDFEditorToolMode = .select
    @State private var selectedElementID: UUID?
    @State private var zoom: CGFloat = 1.0
    @State private var showOriginal = false
    @State private var undoStack: [PDFContentEditPlan] = []
    @State private var pageInspections: [Int: PDFPageInspection] = [:]
    @State private var pageImages: [Int: NSImage] = [:]
    @State private var inspectingPage: Int?
    @State private var ocrBusy = false
    @State private var textSnapshotElementID: UUID?

    private var pageCount: Int { max(1, document?.pageCount ?? 1) }
    private var currentInspection: PDFPageInspection? { pageInspections[currentPage] }
    private var currentPageSize: CGSize {
        if let insp = currentInspection { return insp.pageSize }
        if let page = document?.page(at: currentPage) { return PDFContentEditor.visualSize(of: page) }
        return CGSize(width: 595, height: 842)
    }

    private var currentElements: [PDFEditElement] {
        plan.elements(for: currentPage)
    }

    private var selectedElementIndex: Int? {
        guard let selectedElementID else { return nil }
        return plan.elements.firstIndex { $0.id == selectedElementID }
    }

    var body: some View {
        HStack(spacing: 0) {
            previewColumn
            Divider()
            inspectorColumn
        }
        .onAppear {
            Task { await loadCurrentPageIfNeeded() }
        }
        .onChange(of: currentPage) { _, _ in
            selectedElementID = nil
            textSnapshotElementID = nil
            Task { await loadCurrentPageIfNeeded() }
        }
        .onChange(of: selectedElementID) { _, _ in
            textSnapshotElementID = nil
        }
        .onChange(of: document) { _, _ in
            pageInspections = [:]
            pageImages = [:]
            undoStack = []
            selectedElementID = nil
            textSnapshotElementID = nil
            Task { await loadCurrentPageIfNeeded() }
        }
    }

    // MARK: - Preview Column

    private var previewColumn: some View {
        VStack(spacing: 12) {
            toolbar
            ZStack {
                if let pageImage = pageImages[currentPage] {
                    ScrollView([.horizontal, .vertical]) {
                        PDFPageInteractiveCanvas(
                            pageImage: pageImage,
                            pageSize: currentPageSize,
                            elements: currentElements,
                            backgroundColorHex: plan.pageBackgroundColors[currentPage] ?? "#FFFFFF",
                            mode: mode,
                            selectedID: $selectedElementID,
                            zoom: zoom,
                            showOriginal: showOriginal,
                            onCommitEdit: { updated in
                                pushUndo()
                                updateElement(updated)
                            },
                            onCreateErase: { rect in
                                addEraseElement(rect)
                            },
                            onCutMoveRegion: { rect in
                                cutAndMoveRegion(rect)
                            },
                            onCreateText: { rect in
                                addTextElement(at: rect)
                            },
                            onDeleteSelected: {
                                deleteSelectedElement()
                            }
                        )
                        .padding(20)
                    }
                    .background(Color.black.opacity(0.92))
                    .cornerRadius(18)
                } else {
                    VStack(spacing: 10) {
                        ProgressView()
                        LText(isLoading || inspectingPage == currentPage ? "Inspecting PDF page…" : "Preparing page…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.opacity(0.92))
                    .cornerRadius(18)
                }
            }
            footerBar
        }
        .padding(20)
        .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
        .background(NevraPalette.inset.opacity(0.55))
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Picker("Mode", selection: $mode) {
                ForEach(PDFEditorToolMode.allCases) { item in
                    Label { LText(item.title) } icon: { Image(systemName: item.symbol) }
                        .tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Button {
                chooseAndInsertImage()
            } label: {
                Label("Add Image", systemImage: "photo.badge.plus")
            }
            .help("Insert an image onto this PDF page")

            Spacer(minLength: 6)

            Button {
                undo()
            } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            .disabled(undoStack.isEmpty)
            .help("Undo last edit")
            .accessibilityLabel("Undo")

            Toggle(isOn: $showOriginal) {
                Image(systemName: showOriginal ? "eye.slash" : "eye")
            }
            .toggleStyle(.button)
            .help("Compare with original page")
            .accessibilityLabel("Show Original")
        }
    }

    private var footerBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Button {
                    currentPage = max(0, currentPage - 1)
                } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(currentPage <= 0)
                .accessibilityLabel("Previous page")

                Text("\(currentPage + 1) / \(pageCount)")
                    .font(.caption.monospacedDigit())
                    .frame(minWidth: 46)

                Button {
                    currentPage = min(pageCount - 1, currentPage + 1)
                } label: {
                    Image(systemName: "chevron.right")
                }
                .disabled(currentPage >= pageCount - 1)
                .accessibilityLabel("Next page")
            }

            Spacer()

            LText(modeHint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            HStack(spacing: 6) {
                Button("−") { zoom = max(0.5, zoom / 1.25) }
                Text("\(Int((zoom * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .frame(width: 40)
                Button("+") { zoom = min(3.0, zoom * 1.25) }
                Button("Fit") { zoom = 1.0 }
            }
        }
    }

    private var modeHint: String {
        switch mode {
        case .select: return "Click text or image to select, drag to move, or edit on the right."
        case .erase: return "Drag over any text, logo, or area to erase it cleanly."
        case .cutMove: return "Drag around any area to cut it out and move it elsewhere."
        case .addText: return "Click or drag anywhere on the page to place new text."
        }
    }

    // MARK: - Inspector Column

    private var inspectorColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(L10n.text("MAKE IT YOURS"))
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)

                if let index = selectedElementIndex {
                    elementInspector(for: index)
                } else {
                    pageOverviewInspector
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 370)
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder
    private func elementInspector(for index: Int) -> some View {
        let element = plan.elements[index]
        HStack {
            Label(elementTitle(element), systemImage: elementSymbol(element))
                .font(.headline)
            Spacer()
            Button {
                selectedElementID = nil
            } label: {
                Image(systemName: "xmark.circle")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Deselect")
        }

        if element.kind == .text {
            textInspector(index: index)
        } else if element.kind == .image {
            imageInspector(index: index)
        } else {
            eraseInspector(index: index)
        }
    }

    private func textInspector(index: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Text content").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            TextEditor(text: Binding(
                get: { plan.elements[index].text },
                set: { newValue in
                    let id = plan.elements[index].id
                    if textSnapshotElementID != id {
                        pushUndo()
                        textSnapshotElementID = id
                    }
                    plan.elements[index].text = newValue
                }
            ))
                .font(.body)
                .frame(minHeight: 90, maxHeight: 160)
                .padding(6)
                .background(NevraPalette.canvas, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.12), lineWidth: 1))

            Picker("Font", selection: bindingForElement(index, \.fontFamily)) {
                Text("System").tag("system")
                Text("Rounded").tag("rounded")
                Text("Helvetica").tag("Helvetica")
                Text("Serif").tag("serif")
                Text("Monospaced").tag("monospaced")
            }

            HStack {
                Text("Size").font(.caption)
                Slider(value: bindingForElement(index, \.fontSize), in: 7...72)
                Text("\(Int(plan.elements[index].fontSize.rounded())) pt")
                    .font(.caption.monospacedDigit())
                    .frame(width: 44, alignment: .trailing)
            }

            HStack(spacing: 10) {
                ColorPicker("Color", selection: hexColorBinding(index: index, keyPath: \.color))
                Spacer()
                Toggle("B", isOn: bindingForElement(index, \.bold))
                    .toggleStyle(.button)
                    .font(.body.bold())
                Toggle("I", isOn: bindingForElement(index, \.italic))
                    .toggleStyle(.button)
                    .font(.body.italic())
            }

            Picker("Alignment", selection: bindingForElement(index, \.alignment)) {
                Image(systemName: "text.alignleft").tag("left")
                Image(systemName: "text.aligncenter").tag("center")
                Image(systemName: "text.alignright").tag("right")
            }
            .pickerStyle(.segmented)

            if plan.elements[index].originalRect != nil {
                ColorPicker(
                    "Background cover",
                    selection: optionalHexColorBinding(index: index, keyPath: \.patchColor, fallback: plan.pageBackgroundColors[currentPage] ?? "#FFFFFF")
                )
            }

            Divider()

            HStack {
                if plan.elements[index].source == .detected || plan.elements[index].source == .ocr {
                    Button("Restore") { restoreElement(at: index) }
                        .disabled(!plan.elements[index].isModifiedFromOriginal)
                }
                Spacer()
                Button(role: .destructive) {
                    deleteElement(at: index)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
    }

    private func imageInspector(index: Int) -> some View {
        let el = plan.elements[index]
        return VStack(alignment: .leading, spacing: 12) {
            Text("\(Int(el.rect.width.rounded())) × \(Int(el.rect.height.rounded())) pt")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button {
                    replaceImage(at: index)
                } label: {
                    Label("Replace Image…", systemImage: "arrow.triangle.2.circlepath")
                }

                Button {
                    pushUndo()
                    plan.elements[index].rotation = (plan.elements[index].rotation + 90) % 360
                } label: {
                    Label("Rotate 90°", systemImage: "rotate.right")
                }
            }

            HStack {
                Text("Opacity").font(.caption)
                Slider(value: bindingForElement(index, \.opacity), in: 0.1...1.0)
                Text("\(Int((el.opacity * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .frame(width: 40, alignment: .trailing)
            }

            if el.originalRect != nil {
                ColorPicker(
                    "Background cover",
                    selection: optionalHexColorBinding(index: index, keyPath: \.patchColor, fallback: plan.pageBackgroundColors[currentPage] ?? "#FFFFFF")
                )
            }

            Divider()

            HStack {
                if el.source == .detected {
                    Button("Restore") { restoreElement(at: index) }
                        .disabled(!el.isModifiedFromOriginal)
                }
                Spacer()
                Button(role: .destructive) {
                    deleteElement(at: index)
                } label: {
                    Label("Delete Image", systemImage: "trash")
                }
            }
        }
    }

    private func eraseInspector(index: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            LText("Covers this region cleanly using the sampled background color.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ColorPicker("Cover color", selection: hexColorBinding(index: index, keyPath: \.color))

            HStack {
                Button("Sample Page Color") {
                    guard let page = document?.page(at: currentPage) else { return }
                    pushUndo()
                    let sampled = PDFContentEditor.sampleBackgroundHex(for: plan.elements[index].rect, on: page)
                    plan.elements[index].color = sampled
                    plan.elements[index].patchColor = sampled
                }
                Spacer()
                Button(role: .destructive) {
                    deleteElement(at: index)
                } label: {
                    Label("Remove Patch", systemImage: "trash")
                }
            }
        }
    }

    private var pageOverviewInspector: some View {
        let activeImages = currentElements.filter { $0.kind == .image && !$0.isDeleted }
        let activeTexts = currentElements.filter { $0.kind == .text && !$0.isDeleted }
        let erases = currentElements.filter { $0.kind == .erase }
        let editedCount = currentElements.filter { $0.isModifiedFromOriginal }.count

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                LText("How to edit this page")
                    .font(.headline)
                VStack(alignment: .leading, spacing: 4) {
                    LText("Click any detected text or image on the page to edit, move, resize, or press Delete.")
                    LText("Use Erase Area to cover logos, watermarks, or footers.")
                    LText("Use Cut & Move to lift any graphic or heading and move it elsewhere.")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            HStack {
                Button {
                    Task { await runOCRScan() }
                } label: {
                    Label(ocrBusy ? "Scanning text…" : "Detect Text (OCR)", systemImage: "text.viewfinder")
                }
                .disabled(ocrBusy || document == nil)

                Spacer()
            }
            if currentInspection?.hasNativeText == false {
                LText("This page appears to be an image or scanned PDF. Run Detect Text (OCR) to make its text editable.")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Toggle("Flatten edited pages (permanently remove hidden text)", isOn: $flattenEditedPages)
                .font(.caption)

            Divider()

            HStack {
                Text("\(activeImages.count) images · \(activeTexts.count) text blocks · \(erases.count) patches")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if editedCount > 0 {
                    Button("Reset Page") {
                        resetCurrentPage()
                    }
                }
            }

            if !activeImages.isEmpty || !erases.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    LText("Images & Patches on Page \(currentPage + 1)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    ForEach(Array(activeImages.enumerated()), id: \.element.id) { idx, img in
                        elementListRow(
                            title: img.source == .cutRegion ? "Cut Region \(idx + 1)" : img.source == .userAdded ? "Added Image \(idx + 1)" : "Image \(idx + 1)",
                            subtitle: "\(Int(img.rect.width.rounded()))×\(Int(img.rect.height.rounded()))",
                            symbol: "photo",
                            element: img
                        )
                    }

                    ForEach(Array(erases.enumerated()), id: \.element.id) { idx, patch in
                        elementListRow(
                            title: "Erased Area \(idx + 1)",
                            subtitle: "\(Int(patch.rect.width.rounded()))×\(Int(patch.rect.height.rounded()))",
                            symbol: "eraser",
                            element: patch
                        )
                    }
                }
            }

            if !activeTexts.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    LText("Text Blocks")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    ForEach(activeTexts.prefix(24)) { item in
                        elementListRow(
                            title: item.text.replacingOccurrences(of: "\n", with: " "),
                            subtitle: "\(Int(item.fontSize.rounded())) pt",
                            symbol: "textformat",
                            element: item
                        )
                    }
                }
            }
        }
    }

    private func elementListRow(title: String, subtitle: String, symbol: String, element: PDFEditElement) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.caption)
                .foregroundStyle(Color.nevra)
                .frame(width: 16)
            Text(title.isEmpty ? "Empty" : title)
                .font(.caption)
                .lineLimit(1)
            Spacer()
            Text(subtitle)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            if element.isModifiedFromOriginal {
                Circle().fill(Color.nevra).frame(width: 6, height: 6)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(selectedElementID == element.id ? Color.nevra.opacity(0.18) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture {
            mode = .select
            selectedElementID = element.id
        }
    }

    // MARK: - Actions

    private func loadCurrentPageIfNeeded() async {
        guard let document, currentPage >= 0, currentPage < document.pageCount,
              let page = document.page(at: currentPage) else { return }

        let targetPage = currentPage
        if pageImages[targetPage] == nil {
            inspectingPage = targetPage
            do {
                let cg = try await Task.detached {
                    try PDFContentEditor.renderPreviewImage(page, dpi: 150)
                }.value
                pageImages[targetPage] = NSImage(cgImage: cg, size: .zero)
            } catch {
                onError(error.localizedDescription)
            }
        }

        if pageInspections[targetPage] == nil {
            inspectingPage = targetPage
            do {
                let inspection = try await Task.detached {
                    try PDFContentEditor.inspect(page: page, at: targetPage)
                }.value
                pageInspections[targetPage] = inspection
                plan.pageBackgroundColors[targetPage] = inspection.backgroundColor
                // Merge only if this page has no detected elements yet
                if !plan.elements.contains(where: { $0.pageIndex == targetPage && ($0.source == .detected || $0.source == .ocr) }) {
                    plan.elements.append(contentsOf: inspection.elements)
                }
            } catch {
                onError(error.localizedDescription)
            }
        }
        if inspectingPage == targetPage {
            inspectingPage = nil
        }
    }

    private func runOCRScan() async {
        guard let document, let page = document.page(at: currentPage) else { return }
        ocrBusy = true
        defer { ocrBusy = false }
        let targetPage = currentPage
        do {
            let scanned = try await Task.detached {
                try PDFContentEditor.recognizeTextElements(from: page, pageIndex: targetPage)
            }.value
            guard !scanned.isEmpty else {
                onError("No text was recognized on this page.")
                return
            }
            pushUndo()
            // Avoid duplicating existing OCR elements
            plan.elements.removeAll { $0.pageIndex == targetPage && $0.source == .ocr && !$0.isModifiedFromOriginal }
            plan.elements.append(contentsOf: scanned)
        } catch {
            onError(error.localizedDescription)
        }
    }

    private func addEraseElement(_ rect: EditRect) {
        guard let page = document?.page(at: currentPage) else { return }
        let sampled = PDFContentEditor.sampleBackgroundHex(for: rect, on: page)
        let element = PDFEditElement(
            pageIndex: currentPage,
            kind: .erase,
            source: .userAdded,
            rect: rect,
            color: sampled,
            patchColor: sampled
        )
        pushUndo()
        plan.elements.append(element)
        selectedElementID = element.id
        mode = .select
    }

    private func cutAndMoveRegion(_ rect: EditRect) {
        guard let page = document?.page(at: currentPage) else { return }
        do {
            let png = try PDFContentEditor.cropVisualRegion(rect, on: page, dpi: 300)
            let sampled = PDFContentEditor.sampleBackgroundHex(for: rect, on: page)
            let element = PDFEditElement(
                pageIndex: currentPage,
                kind: .image,
                source: .cutRegion,
                originalRect: rect,
                rect: rect,
                patchColor: sampled,
                imagePNGData: png
            )
            pushUndo()
            plan.elements.append(element)
            selectedElementID = element.id
            mode = .select
        } catch {
            onError(error.localizedDescription)
        }
    }

    private func addTextElement(at rect: EditRect) {
        let width = max(140, rect.width)
        let height = max(28, rect.height)
        let normalized = EditRect(
            x: min(max(0, rect.x), max(0, currentPageSize.width - width)),
            y: min(max(0, rect.y), max(0, currentPageSize.height - height)),
            width: width,
            height: height
        )
        let element = PDFEditElement(
            pageIndex: currentPage,
            kind: .text,
            source: .userAdded,
            rect: normalized,
            text: "New Text",
            fontFamily: "system",
            fontSize: 16,
            color: "#000000"
        )
        pushUndo()
        plan.elements.append(element)
        selectedElementID = element.id
        mode = .select
    }

    private func chooseAndInsertImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let cg = try? ImageEngine.load(url) else {
            onError("Could not load selected image.")
            return
        }
        let maxW = currentPageSize.width * 0.45
        let maxH = currentPageSize.height * 0.45
        let aspect = Double(cg.width) / max(1, Double(cg.height))
        var w = min(maxW, Double(cg.width))
        var h = w / max(0.01, aspect)
        if h > maxH {
            h = maxH
            w = h * aspect
        }
        let rect = EditRect(
            x: (currentPageSize.width - w) / 2,
            y: (currentPageSize.height - h) / 2,
            width: max(24, w),
            height: max(24, h)
        )
        let element = PDFEditElement(
            pageIndex: currentPage,
            kind: .image,
            source: .userAdded,
            rect: rect,
            imageURL: url
        )
        pushUndo()
        plan.elements.append(element)
        selectedElementID = element.id
        mode = .select
    }

    private func replaceImage(at index: Int) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        pushUndo()
        plan.elements[index].imageURL = url
        plan.elements[index].isDeleted = false
    }

    private func deleteSelectedElement() {
        guard let index = selectedElementIndex else { return }
        deleteElement(at: index)
    }

    private func deleteElement(at index: Int) {
        guard plan.elements.indices.contains(index) else { return }
        pushUndo()
        let el = plan.elements[index]
        if el.source == .userAdded || el.kind == .erase {
            plan.elements.remove(at: index)
        } else {
            plan.elements[index].isDeleted = true
        }
        selectedElementID = nil
    }

    private func restoreElement(at index: Int) {
        guard plan.elements.indices.contains(index) else { return }
        pushUndo()
        if let originalRect = plan.elements[index].originalRect {
            plan.elements[index].rect = originalRect
        }
        if let originalText = plan.elements[index].originalText {
            plan.elements[index].text = originalText
        }
        if let originalStyle = plan.elements[index].originalStyle {
            plan.elements[index].fontFamily = originalStyle.fontFamily
            plan.elements[index].fontSize = originalStyle.fontSize
            plan.elements[index].color = originalStyle.color
            plan.elements[index].bold = originalStyle.bold
            plan.elements[index].italic = originalStyle.italic
            plan.elements[index].alignment = originalStyle.alignment
        }
        plan.elements[index].imageURL = nil
        plan.elements[index].rotation = 0
        plan.elements[index].opacity = 1
        plan.elements[index].isDeleted = false
    }

    private func resetCurrentPage() {
        pushUndo()
        plan.elements.removeAll { $0.pageIndex == currentPage }
        if let inspection = pageInspections[currentPage] {
            plan.elements.append(contentsOf: inspection.elements)
        }
        selectedElementID = nil
    }

    private func updateElement(_ updated: PDFEditElement) {
        guard let idx = plan.elements.firstIndex(where: { $0.id == updated.id }) else { return }
        plan.elements[idx] = updated
    }

    private func pushUndo() {
        undoStack.append(plan)
        if undoStack.count > 40 { undoStack.removeFirst() }
    }

    private func undo() {
        guard let previous = undoStack.popLast() else { return }
        plan = previous
        if let selectedElementID, !plan.elements.contains(where: { $0.id == selectedElementID && !$0.isDeleted }) {
            self.selectedElementID = nil
        }
    }

    private func elementTitle(_ element: PDFEditElement) -> String {
        switch element.kind {
        case .text: return "Text Block"
        case .image: return element.source == .cutRegion ? "Cut Region" : "Image"
        case .erase: return "Erased Area"
        }
    }

    private func elementSymbol(_ element: PDFEditElement) -> String {
        switch element.kind {
        case .text: return "textformat"
        case .image: return "photo"
        case .erase: return "eraser"
        }
    }

    private func bindingForElement<V>(_ index: Int, _ keyPath: WritableKeyPath<PDFEditElement, V>, trackUndo: Bool = true) -> Binding<V> {
        Binding(
            get: { plan.elements[index][keyPath: keyPath] },
            set: { newValue in
                if trackUndo { pushUndo() }
                plan.elements[index][keyPath: keyPath] = newValue
            }
        )
    }

    private func hexColorBinding(index: Int, keyPath: WritableKeyPath<PDFEditElement, String>) -> Binding<Color> {
        Binding(
            get: { Color(cgColor: ImageEngine.color(plan.elements[index][keyPath: keyPath])) },
            set: { newColor in
                pushUndo()
                plan.elements[index][keyPath: keyPath] = hexString(newColor)
            }
        )
    }

    private func optionalHexColorBinding(index: Int, keyPath: WritableKeyPath<PDFEditElement, String?>, fallback: String) -> Binding<Color> {
        Binding(
            get: { Color(cgColor: ImageEngine.color(plan.elements[index][keyPath: keyPath] ?? fallback)) },
            set: { newColor in
                pushUndo()
                plan.elements[index][keyPath: keyPath] = hexString(newColor)
            }
        )
    }

    private func hexString(_ color: Color) -> String {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return "#FFFFFF" }
        return String(format: "#%02X%02X%02X", Int((rgb.redComponent * 255).rounded()), Int((rgb.greenComponent * 255).rounded()), Int((rgb.blueComponent * 255).rounded()))
    }
}

// MARK: - Interactive Canvas

private struct PDFPageInteractiveCanvas: View {
    let pageImage: NSImage
    let pageSize: CGSize
    let elements: [PDFEditElement]
    let backgroundColorHex: String
    let mode: PDFEditorToolMode
    @Binding var selectedID: UUID?
    let zoom: CGFloat
    let showOriginal: Bool
    let onCommitEdit: (PDFEditElement) -> Void
    let onCreateErase: (EditRect) -> Void
    let onCutMoveRegion: (EditRect) -> Void
    let onCreateText: (EditRect) -> Void
    let onDeleteSelected: () -> Void

    @State private var dragTarget: DragTarget?
    @State private var startingRect: EditRect?
    @State private var draftRect: EditRect?
    @State private var liveRectOverride: (UUID, EditRect)?
    @State private var hoveredID: UUID?

    typealias Handle = CropSelectionGeometry.Handle
    private enum DragTarget {
        case element(UUID, Handle?)
        case creating
    }

    private var baseScale: CGFloat { 1.0 }

    var body: some View {
        let displaySize = CGSize(width: pageSize.width * zoom, height: pageSize.height * zoom)
        ZStack(alignment: .topLeading) {
            Image(nsImage: pageImage)
                .resizable()
                .frame(width: displaySize.width, height: displaySize.height)

            if !showOriginal {
                // 1. Background cover patches for modified/deleted detected elements & erase patches
                ForEach(elements.filter { $0.isModifiedFromOriginal }) { el in
                    if el.kind == .erase {
                        let r = displayedRect(for: el)
                        Rectangle()
                            .fill(Color(cgColor: ImageEngine.color(el.color).copy(alpha: 1) ?? CGColor(gray: 1, alpha: 1)))
                            .frame(width: max(1, r.width * zoom), height: max(1, r.height * zoom))
                            .offset(x: r.x * zoom, y: r.y * zoom)
                    } else if let orig = el.originalRect {
                        let pad: Double = el.kind == .text ? 1.5 : 1.0
                        let patchHex = el.patchColor ?? backgroundColorHex
                        Rectangle()
                            .fill(Color(cgColor: ImageEngine.color(patchHex).copy(alpha: 1) ?? CGColor(gray: 1, alpha: 1)))
                            .frame(width: (orig.width + pad * 2) * zoom, height: (orig.height + pad * 2) * zoom)
                            .offset(x: max(0, orig.x - pad) * zoom, y: max(0, orig.y - pad) * zoom)
                    }
                }

                // 2. Visible modified/moved/user-added elements
                ForEach(elements.filter { !$0.isDeleted && $0.kind != .erase && $0.isModifiedFromOriginal }) { el in
                    let r = displayedRect(for: el)
                    if el.kind == .image, let nsImg = resolvedNSImage(el) {
                        Image(nsImage: nsImg)
                            .resizable()
                            .frame(width: max(1, r.width * zoom), height: max(1, r.height * zoom))
                            .rotationEffect(.degrees(Double(el.rotation)))
                            .opacity(el.opacity)
                            .offset(x: r.x * zoom, y: r.y * zoom)
                    } else if el.kind == .text {
                        textPreviewOverlay(for: el, rect: r)
                    }
                }

                // 3. Subtle bounding outlines & selection handles
                if mode == .select {
                    ForEach(elements.filter { !$0.isDeleted }) { el in
                        let r = displayedRect(for: el)
                        let isSelected = selectedID == el.id
                        let isHovered = hoveredID == el.id
                        if isSelected {
                            selectionBox(r, color: .nevra, handles: true)
                        } else if isHovered || el.kind == .erase {
                            Rectangle()
                                .strokeBorder(
                                    el.kind == .erase ? Color.red.opacity(0.65) : el.kind == .image ? Color.orange.opacity(0.65) : Color.blue.opacity(0.55),
                                    style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                                )
                                .frame(width: max(1, r.width * zoom), height: max(1, r.height * zoom))
                                .offset(x: r.x * zoom, y: r.y * zoom)
                        }
                    }
                }
            }

            if let draftRect {
                selectionBox(draftRect, color: mode == .erase ? .red : .nevra, handles: false)
            }

            Color.clear
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let loc):
                        let pt = CGPoint(x: loc.x / zoom, y: loc.y / zoom)
                        hoveredID = hitElement(at: pt, tolerance: 6 / zoom)?.0.id
                    case .ended:
                        hoveredID = nil
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            handleDragChanged(value)
                        }
                        .onEnded { value in
                            handleDragEnded(value)
                        }
                )
        }
        .frame(width: displaySize.width, height: displaySize.height)
        .background(Color.white)
        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
        .focusable()
        .onDeleteCommand {
            if selectedID != nil { onDeleteSelected() }
        }
    }

    private func displayedRect(for element: PDFEditElement) -> EditRect {
        if let override = liveRectOverride, override.0 == element.id {
            return override.1
        }
        return element.rect
    }

    private func textPreviewOverlay(for el: PDFEditElement, rect r: EditRect) -> some View {
        let font = PDFContentEditor.resolveNSFont(
            family: el.fontFamily,
            size: CGFloat(max(4, el.fontSize)) * zoom,
            bold: el.bold,
            italic: el.italic
        )
        let align: TextAlignment = el.alignment == "center" ? .center : el.alignment == "right" ? .trailing : .leading
        let frameAlign: Alignment = el.alignment == "center" ? .top : el.alignment == "right" ? .topTrailing : .topLeading
        return Text(el.text)
            .font(Font(font))
            .foregroundColor(Color(cgColor: ImageEngine.color(el.color).copy(alpha: 1) ?? CGColor(gray: 0, alpha: 1)))
            .multilineTextAlignment(align)
            .frame(width: max(8, r.width * zoom + 4), height: max(8, r.height * zoom + 8), alignment: frameAlign)
            .offset(x: r.x * zoom, y: r.y * zoom)
            .allowsHitTesting(false)
    }

    private func selectionBox(_ r: EditRect, color: Color, handles: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .stroke(color, lineWidth: 1.5)
            if handles {
                ForEach(Handle.allCases, id: \.rawValue) { h in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(color)
                        .frame(width: 8, height: 8)
                        .offset(x: r.width * zoom * h.x - 4, y: r.height * zoom * h.y - 4)
                }
            }
        }
        .frame(width: max(1, r.width * zoom), height: max(1, r.height * zoom))
        .offset(x: r.x * zoom, y: r.y * zoom)
        .allowsHitTesting(false)
    }

    private func resolvedNSImage(_ el: PDFEditElement) -> NSImage? {
        if let url = el.imageURL, let cg = try? ImageEngine.load(url) {
            return NSImage(cgImage: cg, size: .zero)
        }
        if let data = el.imagePNGData {
            return NSImage(data: data)
        }
        return nil
    }

    private func hitElement(at pt: CGPoint, tolerance: CGFloat) -> (PDFEditElement, Handle?)? {
        let active = elements.filter { !$0.isDeleted }
        // Prioritize selected element handles first
        if let selectedID, let sel = active.first(where: { $0.id == selectedID }) {
            let b = CGRect(x: sel.rect.x, y: sel.rect.y, width: sel.rect.width, height: sel.rect.height)
            let handle = Handle.allCases.min {
                hypot(pt.x - (b.minX + b.width * $0.x), pt.y - (b.minY + b.height * $0.y)) <
                hypot(pt.x - (b.minX + b.width * $1.x), pt.y - (b.minY + b.height * $1.y))
            }
            if let handle, hypot(pt.x - (b.minX + b.width * handle.x), pt.y - (b.minY + b.height * handle.y)) <= tolerance {
                return (sel, handle)
            }
            if b.insetBy(dx: -tolerance, dy: -tolerance).contains(pt) {
                return (sel, nil)
            }
        }
        // Reverse order: top-most element first; prefer non-erase/images/text on top
        for el in active.reversed() {
            let b = CGRect(x: el.rect.x, y: el.rect.y, width: el.rect.width, height: el.rect.height)
            if b.insetBy(dx: -2, dy: -2).contains(pt) {
                return (el, nil)
            }
        }
        return nil
    }

    private func pagePoint(_ loc: CGPoint) -> CGPoint {
        CGPoint(
            x: max(0, min(pageSize.width, loc.x / zoom)),
            y: max(0, min(pageSize.height, loc.y / zoom))
        )
    }

    private func handleDragChanged(_ value: DragGesture.Value) {
        let start = pagePoint(value.startLocation)
        let current = pagePoint(value.location)

        if dragTarget == nil {
            if mode == .select {
                if let hit = hitElement(at: start, tolerance: 9 / zoom) {
                    selectedID = hit.0.id
                    startingRect = hit.0.rect
                    dragTarget = .element(hit.0.id, hit.1)
                } else {
                    selectedID = nil
                    return
                }
            } else {
                dragTarget = .creating
            }
        }

        switch dragTarget {
        case .element(let id, let resize):
            guard let base = startingRect else { return }
            let moved = updatedRect(base, start: start, current: current, resize: resize, keepAspect: NSEvent.modifierFlags.contains(.shift))
            liveRectOverride = (id, moved)
        case .creating:
            draftRect = EditRect(
                x: min(start.x, current.x),
                y: min(start.y, current.y),
                width: abs(current.x - start.x),
                height: abs(current.y - start.y)
            )
        case nil:
            break
        }
    }

    private func handleDragEnded(_ value: DragGesture.Value) {
        let start = pagePoint(value.startLocation)
        let current = pagePoint(value.location)

        switch dragTarget {
        case .element(let id, _):
            if let override = liveRectOverride, override.0 == id,
               let original = elements.first(where: { $0.id == id }) {
                let movedEnough = abs(override.1.x - original.rect.x) > 0.5 ||
                                  abs(override.1.y - original.rect.y) > 0.5 ||
                                  abs(override.1.width - original.rect.width) > 0.5 ||
                                  abs(override.1.height - original.rect.height) > 0.5
                if movedEnough {
                    var updated = original
                    updated.rect = override.1
                    onCommitEdit(updated)
                }
            }
        case .creating:
            let rect = draftRect ?? EditRect(x: start.x, y: start.y, width: abs(current.x - start.x), height: abs(current.y - start.y))
            switch mode {
            case .erase:
                if rect.width >= 4 && rect.height >= 4 { onCreateErase(rect) }
            case .cutMove:
                if rect.width >= 6 && rect.height >= 6 { onCutMoveRegion(rect) }
            case .addText:
                onCreateText(EditRect(x: rect.x, y: rect.y, width: max(150, rect.width), height: max(28, rect.height)))
            case .select:
                break
            }
        case nil:
            if mode == .addText {
                onCreateText(EditRect(x: start.x, y: start.y, width: 160, height: 30))
            }
        }

        dragTarget = nil
        startingRect = nil
        draftRect = nil
        liveRectOverride = nil
    }

    private func updatedRect(_ rect: EditRect, start: CGPoint, current: CGPoint, resize: Handle?, keepAspect: Bool) -> EditRect {
        if let resize {
            var left = rect.x, right = rect.x + rect.width, top = rect.y, bottom = rect.y + rect.height
            if resize.x == 0 { left = max(0, min(right - 8, current.x)) }
            if resize.x == 1 { right = min(pageSize.width, max(left + 8, current.x)) }
            if resize.y == 0 { top = max(0, min(bottom - 8, current.y)) }
            if resize.y == 1 { bottom = min(pageSize.height, max(top + 8, current.y)) }
            var w = right - left
            var h = bottom - top
            if keepAspect && rect.height > 0 {
                let ratio = rect.width / rect.height
                if resize.x != 0.5 { h = w / max(0.05, ratio) }
                else { w = h * ratio }
                if resize.y == 0 { top = bottom - h }
                if resize.x == 0 { left = right - w }
            }
            return EditRect(x: left, y: top, width: max(8, w), height: max(8, h))
        }
        let dx = current.x - start.x
        let dy = current.y - start.y
        return EditRect(
            x: max(0, min(pageSize.width - rect.width, rect.x + dx)),
            y: max(0, min(pageSize.height - rect.height, rect.y + dy)),
            width: rect.width,
            height: rect.height
        )
    }
}
