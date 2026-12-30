import PDFKit
import SwiftUI

/// Snapshot only the visible columns. Counted quantities, expected stock,
/// costs, variances and free-form notes never enter the PDF rendering path.
struct InventoryCountSheet {
    struct Row {
        let sku, tire, size, position: String
    }

    let title, scope, location, created: String
    let rows: [Row]
    let chinese: Bool

    init(count: InventoryCountDetail, chinese: Bool) {
        self.chinese = chinese
        title = (chinese ? "库存盘点表 #" : "Inventory count #") + (count.ref?.nilIfBlank ?? count.id)
        scope = [count.scopeCategory, count.scopePosition].compactMap { $0?.nilIfBlank }
            .joined(separator: " · ").nilIfBlank ?? (chinese ? "全部" : "All")
        location = count.location
        created = AppFormat.dateTime(count.createdAt)
        rows = count.lines.map { line in
            Row(sku: line.sku.sku, tire: "\(line.sku.brand) \(line.sku.model)", size: line.sku.size, position: line.sku.position)
        }
    }

    private static let paper = CGRect(x: 0, y: 0, width: 612, height: 792)
    private let edges: [CGFloat] = [32, 63, 185, 354, 411, 580]

    private func string(_ value: String, font: UIFont) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byCharWrapping
        return NSAttributedString(string: value, attributes: [
            .font: font, .foregroundColor: UIColor.black, .paragraphStyle: style
        ])
    }

    private func draw(_ value: String, _ rect: CGRect, _ font: UIFont) {
        string(value, font: font).draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    }

    private func guide(x: CGFloat, y: CGFloat, end: CGFloat) {
        let rule = UIBezierPath()
        rule.move(to: CGPoint(x: x, y: y))
        rule.addLine(to: CGPoint(x: end, y: y))
        rule.lineWidth = 0.5
        UIColor(white: 0.60, alpha: 1).setStroke()
        rule.stroke()
    }

    private func header(page: Int) {
        let meta = UIFont.systemFont(ofSize: 10)
        draw(title, CGRect(x: 32, y: 25, width: 470, height: 25), .boldSystemFont(ofSize: 18))
        draw((chinese ? "第 \(page) 页" : "Page \(page)"), CGRect(x: 508, y: 30, width: 72, height: 18), meta)
        draw((chinese ? "范围  " : "Scope  ") + scope, CGRect(x: 32, y: 55, width: 209, height: 26), meta)
        draw((chinese ? "仓库  " : "Location  ") + location, CGRect(x: 245, y: 55, width: 130, height: 26), meta)
        draw((chinese ? "创建于  " : "Created  ") + created, CGRect(x: 378, y: 55, width: 202, height: 26), meta)
        draw(chinese ? "盘点人" : "Counted by", CGRect(x: 32, y: 83, width: 70, height: 18), meta)
        guide(x: 98, y: 95, end: 340)
        draw(chinese ? "日期" : "Date", CGRect(x: 372, y: 83, width: 43, height: 18), meta)
        guide(x: 410, y: 95, end: 580)

        let labels = chinese ? ["#", "SKU", "轮胎", "位置", "实盘"] : ["#", "SKU", "Tire", "Pos", "Count"]
        UIColor(white: 0.94, alpha: 1).setFill()
        UIRectFill(CGRect(x: 32, y: 109, width: 548, height: 23))
        for (index, label) in labels.enumerated() {
            cell(index, y: 109, height: 23)
            draw(label, CGRect(x: edges[index] + 5, y: 114, width: edges[index + 1] - edges[index] - 9, height: 16),
                 .boldSystemFont(ofSize: 10))
        }
    }

    private func cell(_ column: Int, y: CGFloat, height: CGFloat) {
        let border = UIBezierPath(rect: CGRect(x: edges[column], y: y,
                                              width: edges[column + 1] - edges[column], height: height))
        UIColor(white: 0.45, alpha: 1).setStroke()
        border.lineWidth = 0.6
        border.stroke()
    }

    func render() -> Data {
        let regular = UIFont.systemFont(ofSize: 9)
        let bold = UIFont.boldSystemFont(ofSize: 10)
        let mono = UIFont.monospacedSystemFont(ofSize: 9, weight: .regular)
        func height(_ text: String, column: Int, font: UIFont) -> CGFloat {
            let size = CGSize(width: edges[column + 1] - edges[column] - 10, height: 600)
            return ceil(string(text, font: font).boundingRect(with: size, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height)
        }
        return UIGraphicsPDFRenderer(bounds: Self.paper).pdfData { context in
            var page = 1
            var y: CGFloat = 132
            context.beginPage()
            header(page: page)
            for (index, row) in rows.enumerated() {
                let nameHeight = height(row.tire, column: 2, font: bold)
                let tireHeight = nameHeight + height(row.size, column: 2, font: regular) + 3
                let content = max(height(row.sku, column: 1, font: mono), tireHeight, height(row.position, column: 3, font: regular))
                let rowHeight = min(624, max(52, content + 12))
                if y + rowHeight > 756 {
                    context.beginPage()
                    page += 1
                    header(page: page)
                    y = 132
                }
                for column in 0..<5 { cell(column, y: y, height: rowHeight) }
                draw(String(index + 1), CGRect(x: 35, y: y + 6, width: 26, height: 20), regular)
                draw(row.sku, CGRect(x: 68, y: y + 6, width: 112, height: rowHeight - 10), mono)
                draw(row.tire, CGRect(x: 190, y: y + 6, width: 159, height: min(nameHeight + 1, rowHeight - 9)), bold)
                draw(row.size, CGRect(x: 190, y: y + 9 + nameHeight, width: 159, height: max(0, rowHeight - nameHeight - 9)), regular)
                draw(row.position, CGRect(x: 359, y: y + 6, width: 47, height: rowHeight - 10), regular)
                guide(x: 411, y: y + rowHeight / 2, end: 580)
                y += rowHeight
            }
        }
    }
}

private final class CountSheetFile: Identifiable {
    let url: URL
    init(_ data: Data) throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try data.write(to: scratch, options: [.atomic, .completeFileProtection])
        url = try TemporaryDownloadStore.move(scratch, fileName: "Inventory-count.pdf", preserveFileName: true)
    }
    deinit { TemporaryDownloadStore.remove(url) }
}

struct InventoryCountPrintButton: View {
    @EnvironmentObject private var i18n: I18nStore
    let count: InventoryCountDetail
    @State private var file: CountSheetFile?
    @State private var working = false
    @State private var failed = false

    var body: some View {
        Button {
            guard !working else { return }
            working = true
            let snapshot = InventoryCountSheet(count: count, chinese: i18n.language == .zh)
            Task {
                defer { working = false }
                do {
                    let bytes = await Task.detached(priority: .userInitiated) { snapshot.render() }.value
                    file = try CountSheetFile(bytes)
                } catch { failed = true }
            }
        } label: {
            if working { ProgressView() }
            else { Label(i18n.shop("Print count sheet", "打印盘点表"), systemImage: "printer") }
        }
        .disabled(working || count.lines.isEmpty)
        .sheet(item: $file) { item in
            CountSheetPreview(file: item, job: count.ref ?? count.id)
        }
        .alert(i18n.shop("Could not prepare the count sheet.", "无法创建盘点表。"), isPresented: $failed) {
            Button(i18n.t("common.ok")) {}
        }
    }
}

private struct CountSheetPreview: View {
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var presentation: ScenePresentationContext
    @Environment(\.dismiss) private var dismiss
    let file: CountSheetFile
    let job: String

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                Text(i18n.shop("Write each pile separately, such as 40+50+10. Expected quantities are hidden.",
                               "可分堆相加，如 40+50+10。盘点表不显示账面数量。"))
                    .font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
                CountSheetPDF(url: file.url)
            }
            .navigationTitle(i18n.shop("Count sheet", "盘点表"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(i18n.t("common.done")) { dismiss() } }
                ToolbarItemGroup(placement: .bottomBar) {
                    ShareLink(item: file.url) { Label(i18n.shop("Share", "分享"), systemImage: "square.and.arrow.up") }
                    Spacer()
                    Button {
                        let controller = UIPrintInteractionController.shared
                        let info = UIPrintInfo(dictionary: nil)
                        info.jobName = job
                        info.outputType = .grayscale
                        controller.printInfo = info
                        controller.printingItem = file.url
                        guard let view = presentation.topViewController?.view else { return }
                        let rect = CGRect(x: view.bounds.midX, y: view.bounds.maxY - 55, width: 1, height: 1)
                        controller.present(from: rect, in: view, animated: true) { _, _, _ in
                            withExtendedLifetime(file) {}
                        }
                    } label: {
                        Label(i18n.shop("Print", "打印"), systemImage: "printer")
                    }.disabled(!UIPrintInteractionController.isPrintingAvailable)
                }
            }
        }
    }
}

private struct CountSheetPDF: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        view.document = PDFDocument(url: url)
        view.autoScales = true
        return view
    }
    func updateUIView(_ view: PDFView, context: Context) {}
}
