import CryptoKit
import PDFKit

/// How a PDF looks and works, whatever its bytes: each page's picture, text and links, and the
/// outline. Two that are equal can't be told apart by reading them.
struct PDFLook: Equatable, Sendable {
    private var pages: [Data] = []
    private var outline: [String] = []

    /// Dots per point: fine enough that a move of a fraction of a point shows.
    private static let scale: CGFloat = 2

    init?(_ data: Data) {
        guard let pdf = PDFDocument(data: data) else { return nil }
        for i in 0..<pdf.pageCount {
            guard let page = pdf.page(at: i), let drawn = autoreleasepool(invoking: { Self.draw(page) }) else { return nil }
            var hash = SHA256()
            hash.update(data: drawn)
            hash.update(data: Data((page.string ?? "").utf8))
            for link in page.annotations {
                hash.update(data: Data("\(link.type ?? "") \(link.bounds) \(link.url?.absoluteString ?? "") \(Self.place(link.destination, in: pdf))".utf8))
            }
            pages.append(Data(hash.finalize()))
        }
        func add(_ item: PDFOutline, _ depth: Int) {
            for i in 0..<item.numberOfChildren {
                guard let child = item.child(at: i) else { continue }
                outline.append("\(depth) \(child.label ?? "") \(Self.place(child.destination, in: pdf))")
                add(child, depth + 1)
            }
        }
        if let root = pdf.outlineRoot { add(root, 0) }
    }

    private static func place(_ destination: PDFDestination?, in pdf: PDFDocument) -> String {
        guard let destination, let page = destination.page else { return "" }
        return "\(pdf.index(for: page)) \(destination.point)"
    }

    private static func draw(_ page: PDFPage) -> Data? {
        guard let page = page.pageRef else { return nil }
        let box = page.getBoxRect(.cropBox), width = Int((box.width * scale).rounded(.up)), height = Int((box.height * scale).rounded(.up))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.drawPDFPage(page)
        return Data(bytes: pixels, count: width * 4 * height)
    }
}
