//
//  DetailThumbnailLoader.swift
//  nodeseek
//
//  Created by Codex on 2026/5/10.
//

import Foundation
import UIKit

/// 正文 thumbnail 加载：内存缓存 -> 磁盘缩略图 -> 原图降采样生成。
///
/// 回调线程约定：completion 一律在后台工作队列异步回调
/// （含内存/磁盘命中、非法 URL），读盘、解码、JPEG 编码、写缓存
/// 都不在调用线程执行；调用方更新 UI 须自行切主线程。
/// 同一 URL 的多个 completion 按登记顺序依次回调。
/// 没有取消接口：调用方靠 token 丢弃过期结果，语义与改前一致。
final class DetailThumbnailLoader {
    typealias Completion = (DetailInlineImageResult) -> Void
    typealias OriginalDataProvider = (URL, @escaping (DetailOriginalDataPayload) -> Void) -> Void

    /// 内存缓存上限：条数与字节成本双限。原来字典无上限，
    /// 浏览图片多的帖子只涨不跌。
    private static let maximumMemoryCacheCount = 120
    private static let maximumMemoryCacheCostBytes = 32 * 1024 * 1024

    private let cacheFiles: DetailImageCacheFiles
    private let stateQueue = DispatchQueue(label: "com.nodeseek.app.detailimage.thumbnail")
    private let workQueue = DispatchQueue(
        label: "com.nodeseek.app.detailimage.thumbnail.work",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private var thumbnailCallbacks: [URL: [Completion]] = [:]
    private var thumbnailImageCache: [URL: DetailInlineImageResult] = [:]
    /// 插入顺序（近似 LRU：命中不重排）与总成本，只在 stateQueue 上访问。
    private var thumbnailInsertionOrder: [URL] = []
    private var thumbnailCacheCostBytes = 0

    /// 使用详情图缓存目录初始化 thumbnail 缓存管理。
    init(cacheDirectory: URL) {
        self.cacheFiles = DetailImageCacheFiles(cacheDirectory: cacheDirectory)
    }

    /// 加载正文展示用 thumbnail；原图 data 由调用方提供，避免 thumbnail 路径单独发起网络请求。
    func loadThumbnail(
        imageURL: URL,
        maxPixelWidth: CGFloat,
        maxThumbnailBytes: Int,
        mode: DetailImageOptimizationMode,
        loadOriginalDataPayload: @escaping OriginalDataProvider,
        completion: @escaping Completion
    ) {
        let pixelSide = max(1, Int(ceil(maxPixelWidth)))
        guard let resolvedURL = ImageURLResolver.resolve(imageURL) else {
            AppLog.error(.image, "attachment URL 非法，使用兜底图 url=\(imageURL.absoluteString)")
            workQueue.async {
                completion(DetailInlineImageResult(image: DetailImageFallback.image, resolvedKind: nil))
            }
            return
        }

        // 先登记回调再查缓存：内存/磁盘命中也走合并通道并异步回调，
        // 同 URL 并发请求只做一遍读盘/生成，回调顺序不变。
        let shouldStartLoad = stateQueue.sync { () -> Bool in
            DetailImageCallbackQueue.enqueue(completion, for: resolvedURL, in: &thumbnailCallbacks)
        }
        guard shouldStartLoad else { return }

        workQueue.async { [weak self] in
            guard let self else { return }
            if let cachedThumbnail = self.cachedThumbnailResult(for: resolvedURL, mode: mode) {
                self.completeThumbnailLoad(for: resolvedURL, result: cachedThumbnail, cacheInMemory: false)
                return
            }
            self.loadOriginalAndGenerateThumbnail(
                imageURL: imageURL,
                resolvedURL: resolvedURL,
                pixelSide: pixelSide,
                maxThumbnailBytes: maxThumbnailBytes,
                mode: mode,
                loadOriginalDataPayload: loadOriginalDataPayload
            )
        }
    }

    /// 原图到位后在工作队列上降采样、编码、写缓存，再回调。
    /// 原图回调本身已在后台队列，这里仍显式派发，保证不依赖上游线程约定。
    private func loadOriginalAndGenerateThumbnail(
        imageURL: URL,
        resolvedURL: URL,
        pixelSide: Int,
        maxThumbnailBytes: Int,
        mode: DetailImageOptimizationMode,
        loadOriginalDataPayload: @escaping OriginalDataProvider
    ) {
        loadOriginalDataPayload(imageURL) { [weak self] payload in
            guard let self else { return }
            self.workQueue.async {
                self.generateThumbnail(
                    payload: payload,
                    resolvedURL: resolvedURL,
                    pixelSide: pixelSide,
                    maxThumbnailBytes: maxThumbnailBytes,
                    mode: mode
                )
            }
        }
    }

    /// 必须在 workQueue 上调用。
    private func generateThumbnail(
        payload: DetailOriginalDataPayload,
        resolvedURL: URL,
        pixelSide: Int,
        maxThumbnailBytes: Int,
        mode: DetailImageOptimizationMode
    ) {
        if DetailImagePayloadFactory.resolvedKind(from: payload.data, mimeType: payload.mimeType) == .report {
            let image = ImageRenderer.image(data: payload.data, mimeType: payload.mimeType) ?? DetailImageFallback.image
            let result = DetailInlineImageResult(image: image, resolvedKind: .report)
            try? FileManager.default.removeItem(at: cacheFiles.thumbnailCacheURL(for: resolvedURL))
            logOptimization(
                mode: mode,
                "report svg inline original url=\(resolvedURL.absoluteString) source=\(payload.source.rawValue) bytes=\(payload.data.count) imageSize=\(Self.string(from: image.size))"
            )
            completeThumbnailLoad(for: resolvedURL, result: result, cacheInMemory: false)
            return
        }

        let downsampled = ImageRenderer.image(
            data: payload.data,
            mimeType: payload.mimeType,
            maxPixelSize: min(pixelSide, Int(DetailImageLimits.maxPixelSide))
        ) ?? DetailImageFallback.image
        let thumbnail = DetailThumbnailBuilder.makeBoundedThumbnail(
            from: downsampled,
            maxBytes: maxThumbnailBytes
        )
        let result = DetailInlineImageResult(image: thumbnail.image, resolvedKind: nil)
        if payload.isFallback == false, let cacheData = thumbnail.cacheData {
            try? cacheFiles.writeData(cacheData, to: cacheFiles.thumbnailCacheURL(for: resolvedURL))
        }

        logOptimization(
            mode: mode,
            "thumbnail generated url=\(resolvedURL.absoluteString) source=\(payload.source.rawValue) originalBytes=\(payload.data.count) originalPixels=\(Self.string(from: payload.pixelSize)) thumbnailBytes=\(thumbnail.byteCount) thumbnailCached=\(thumbnail.cacheData != nil) thumbnailPixels=\(Self.string(from: thumbnail.image.size)) quality=\(Self.numberString(thumbnail.quality)) targetPixelSide=\(pixelSide) maxBytes=\(maxThumbnailBytes)"
        )

        completeThumbnailLoad(
            for: resolvedURL,
            result: result,
            cacheInMemory: payload.isFallback == false && thumbnail.cacheData != nil
        )
    }

    /// 只清内存缓存（内存警告时调用），不动等待回调和磁盘缓存。
    func clearMemoryCache() {
        stateQueue.sync {
            thumbnailImageCache.removeAll()
            thumbnailInsertionOrder.removeAll()
            thumbnailCacheCostBytes = 0
        }
    }

    /// 清理 thumbnail 内存缓存、等待回调和磁盘缓存。
    func clearCache() throws {
        stateQueue.sync {
            thumbnailCallbacks.removeAll()
            thumbnailImageCache.removeAll()
            thumbnailInsertionOrder.removeAll()
            thumbnailCacheCostBytes = 0
        }
        try cacheFiles.clearThumbnails()
    }

    /// 返回 thumbnail 磁盘缓存大小，单位为 byte。
    func cacheByteSize() -> Int {
        cacheFiles.thumbnailByteSize()
    }

    /// 查内存与磁盘缩略图缓存。读盘与解码较重，必须在 workQueue 上调用。
    private func cachedThumbnailResult(
        for resolvedURL: URL,
        mode: DetailImageOptimizationMode
    ) -> DetailInlineImageResult? {
        if let cachedImage = stateQueue.sync(execute: { thumbnailImageCache[resolvedURL] }) {
            logOptimization(
                mode: mode,
                "thumbnail memory hit url=\(resolvedURL.absoluteString) imageSize=\(Self.string(from: cachedImage.image?.size ?? .zero))"
            )
            return cachedImage
        }

        guard shouldInspectOriginalBeforeUsingThumbnailDiskCache(for: resolvedURL) == false else {
            return nil
        }
        let thumbnailURL = cacheFiles.thumbnailCacheURL(for: resolvedURL)
        guard let diskData = try? Data(contentsOf: thumbnailURL) else {
            return nil
        }
        guard let diskImage = UIImage(data: diskData) else {
            // 磁盘缩略图解码失败：删坏条目，走原图重新生成，
            // 否则每次都要白读一遍坏数据。
            try? FileManager.default.removeItem(at: thumbnailURL)
            return nil
        }

        let result = DetailInlineImageResult(image: diskImage, resolvedKind: nil)
        stateQueue.sync {
            storeInMemoryCache(result, for: resolvedURL)
        }
        logOptimization(
            mode: mode,
            "thumbnail disk hit url=\(resolvedURL.absoluteString) bytes=\(diskData.count) imageSize=\(Self.string(from: diskImage.size))"
        )
        return result
    }

    private func completeThumbnailLoad(
        for resolvedURL: URL,
        result: DetailInlineImageResult,
        cacheInMemory: Bool
    ) {
        let callbacks: [Completion] = stateQueue.sync {
            if cacheInMemory {
                storeInMemoryCache(result, for: resolvedURL)
            }
            return DetailImageCallbackQueue.take(for: resolvedURL, from: &thumbnailCallbacks)
        }
        // 回调在 stateQueue 之外执行，避免回调重入时死锁。
        callbacks.forEach { $0(result) }
    }

    /// 写入内存缓存并按条数/成本淘汰最旧条目。必须在 stateQueue 上调用。
    private func storeInMemoryCache(_ result: DetailInlineImageResult, for resolvedURL: URL) {
        if let replaced = thumbnailImageCache[resolvedURL] {
            thumbnailCacheCostBytes -= replaced.memoryCostBytes
        } else {
            thumbnailInsertionOrder.append(resolvedURL)
        }
        thumbnailImageCache[resolvedURL] = result
        thumbnailCacheCostBytes += result.memoryCostBytes

        while thumbnailInsertionOrder.isEmpty == false,
              thumbnailInsertionOrder.count > Self.maximumMemoryCacheCount
                || thumbnailCacheCostBytes > Self.maximumMemoryCacheCostBytes
        {
            let oldest = thumbnailInsertionOrder.removeFirst()
            if let evicted = thumbnailImageCache.removeValue(forKey: oldest) {
                thumbnailCacheCostBytes -= evicted.memoryCostBytes
            }
        }
    }

    private func shouldInspectOriginalBeforeUsingThumbnailDiskCache(for resolvedURL: URL) -> Bool {
        if resolvedURL.pathExtension.lowercased() == "svg" {
            return true
        }

        if resolvedURL.pathExtension.isEmpty,
           DetailImageURLRules.isLikelyImageURL(resolvedURL)
        {
            return true
        }

        return resolvedURL.absoluteString.lowercased().hasPrefix("data:image/svg")
    }

    private func logOptimization(mode: DetailImageOptimizationMode, _ message: String) {
        guard case let .enabled(_, loggingEnabled) = mode, loggingEnabled else { return }
        AppLog.info(.image, message)
    }

    private static func string(from size: CGSize) -> String {
        "\(numberString(size.width))x\(numberString(size.height))"
    }

    private static func numberString(_ value: CGFloat) -> String {
        String(format: "%.1f", Double(value))
    }
}
