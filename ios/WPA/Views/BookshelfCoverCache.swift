import Foundation
import UIKit

@MainActor
final class BookshelfCoverCache: ObservableObject {
    static let shared = BookshelfCoverCache()

    @Published private(set) var images: [String: UIImage] = [:]
    private var inFlight: Set<String> = []
    private var missingKeys: Set<String> = []

    private init() {}

    func image(for bookKey: String) -> UIImage? {
        images[bookKey]
    }

    func requestCover(for book: Book, baseURL: String, epubStore: EpubLocalStore) {
        let key = book.bookKey
        guard book.isEpub else { return }
        if images[key] != nil || inFlight.contains(key) || missingKeys.contains(key) {
            return
        }
        if epubStore.isCoverMarkedMissing(bookKey: key) {
            missingKeys.insert(key)
            return
        }
        inFlight.insert(key)

        let coverURL = epubStore.coverFileURL(for: key)
        let epubURL = epubStore.epubFileURL(for: key)
        let hasLocalCover = epubStore.hasLocalCover(bookKey: key)
        let hasLocalEpub = epubStore.hasLocalEpub(bookKey: key)

        Task {
            defer { inFlight.remove(key) }

            // 1) 磁盘封面缓存
            if hasLocalCover, let ui = await Self.loadDownsampledImage(from: coverURL) {
                images[key] = ui
                return
            }

            // 2) 本机未解压 EPUB 单条目按需提取
            if hasLocalEpub {
                let extracted: Data? = await Task.detached(priority: .utility) {
                    EpubZipExtractor.extractCoverImage(epubURL: epubURL)
                }.value
                if let data = extracted, let ui = await Self.downsampleImage(data: data) {
                    epubStore.saveCoverData(data, bookKey: key)
                    images[key] = ui
                    return
                }
            }

            // 3) 服务端封面接口兜底（支持未下载到本机的 EPUB）
            if !baseURL.isEmpty, let data = await APIClient.shared.downloadEpubCover(baseURL: baseURL, bookKey: key) {
                if let ui = await Self.downsampleImage(data: data) {
                    epubStore.saveCoverData(data, bookKey: key)
                    images[key] = ui
                    return
                }
            }

            // 本机有 EPUB 且远程也无封面时才标记缺失，避免离线时误标
            if hasLocalEpub {
                epubStore.markCoverMissing(bookKey: key)
                missingKeys.insert(key)
            }
        }
    }

    func invalidate(bookKey: String) {
        images.removeValue(forKey: bookKey)
        missingKeys.remove(bookKey)
    }

    private nonisolated static func loadDownsampledImage(from url: URL, maxPixel: CGFloat = 420) async -> UIImage? {
        await Task.detached(priority: .utility) {
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
            return makeDownsampledUIImage(data: data, maxPixel: maxPixel)
        }.value
    }

    private nonisolated static func downsampleImage(data: Data, maxPixel: CGFloat = 420) async -> UIImage? {
        await Task.detached(priority: .utility) {
            makeDownsampledUIImage(data: data, maxPixel: maxPixel)
        }.value
    }

    private nonisolated static func makeDownsampledUIImage(data: Data, maxPixel: CGFloat) -> UIImage? {
        guard let image = UIImage(data: data) else { return nil }
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > maxPixel, longest > 0 else { return image }
        let scale = maxPixel / longest
        let targetSize = CGSize(width: round(size.width * scale), height: round(size.height * scale))
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }
}
