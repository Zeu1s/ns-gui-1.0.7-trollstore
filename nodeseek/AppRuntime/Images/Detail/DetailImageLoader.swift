//
//  DetailImageLoader.swift
//  nodeseek
//
//  Created by Codex on 2026/4/28.
//

import Foundation
import UIKit

/// 详情图片加载入口：正文 inline 图、大图预览、原图 payload。
///
/// 回调线程约定：所有 completion 一律在后台队列异步回调
/// （含内存缓存命中、非法 URL），解码/降采样不在调用线程执行；
/// 调用方更新 UI 须自行切主线程（现有调用方均已如此）。
/// 同一缓存键的多个 completion 按登记顺序依次回调。
/// 没有取消接口：调用方靠 token 丢弃过期结果，语义与改前一致。
final class DetailImageLoader {
    // MARK: - Types

    private typealias OriginalDataCompletion = (DetailOriginalDataPayload) -> Void
    private typealias InlineImageCompletion = (DetailInlineImageResult) -> Void

    // MARK: - Shared Instance

    static let shared = DetailImageLoader()

    // MARK: - Dependencies

    private let imageDataLoader: ImageDataLoader
    private let thumbnailLoader: DetailThumbnailLoader
    private let optimizationModeProvider: () -> DetailImageOptimizationMode

    // MARK: - State

    private let stateQueue = DispatchQueue(label: "com.nodeseek.app.detailimage.state")
    /// 解码、降采样等重活都在这里做，不占调用线程（多为主线程）。
    private let workQueue = DispatchQueue(
        label: "com.nodeseek.app.detailimage.work",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private var inlineImageCache: [DetailInlineImageCacheKey: DetailInlineImageResult] = [:]
    private var inlineImageCallbacks: [DetailInlineImageCacheKey: [InlineImageCompletion]] = [:]

    /// inline 内存缓存上限：条数与字节成本双限，只存降采样后的展示图。
    /// 此前还有一层 decoded payload 缓存同时存原始 data 与全尺寸图，
    /// 且 inline 还要再降采样一次（双解码）；该层已移除，
    /// inline 直接由原图 data 一次降采样生成。
    private static let maximumInlineImageCacheCount = 200
    private static let maximumInlineImageCacheCostBytes = 48 * 1024 * 1024
    /// 记录插入顺序（近似 LRU：命中时不重排，够用且无需额外加锁复杂度）。
    private var inlineImageInsertionOrder: [DetailInlineImageCacheKey] = []
    private var inlineImageCacheCostBytes = 0

    // MARK: - Initialization

    /// 使用默认缓存目录和全局图片 data loader。
    convenience init() {
        let cacheDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("DetailImages", isDirectory: true)
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("DetailImages", isDirectory: true)
        self.init(
            imageDataLoader: .shared,
            cacheDirectory: cacheDirectory,
            optimizationModeProvider: { DetailImageConfig.optimizationMode }
        )
    }

    /// 测试或定制场景使用的初始化入口，可注入 URLSession 和缓存目录。
    convenience init(
        session: URLSession,
        cacheDirectory: URL,
        optimizationModeProvider: @escaping () -> DetailImageOptimizationMode = { DetailImageConfig.optimizationMode }
    ) {
        self.init(
            imageDataLoader: ImageDataLoader(
                session: session,
                diskCache: ImageDiskCache(directory: cacheDirectory.appendingPathComponent("originals", isDirectory: true))
            ),
            cacheDirectory: cacheDirectory,
            optimizationModeProvider: optimizationModeProvider
        )
    }

    /// 指定原图 data loader、缓存目录和优化配置来源。
    init(
        imageDataLoader: ImageDataLoader,
        cacheDirectory: URL,
        optimizationModeProvider: @escaping () -> DetailImageOptimizationMode = { DetailImageConfig.optimizationMode }
    ) {
        self.imageDataLoader = imageDataLoader
        self.thumbnailLoader = DetailThumbnailLoader(cacheDirectory: cacheDirectory)
        self.optimizationModeProvider = optimizationModeProvider
    }

    // MARK: - Preview Loading

    /// 加载用于大图预览的 UIImage；解码失败时返回 fallback 图，避免预览链路拿到空结果。
    func loadImageForPreview(_ imageURL: URL, completion: @escaping (UIImage?) -> Void) {
        loadOriginalDataPayload(for: imageURL) { [weak self] payload in
            guard let self else { return }
            // 全尺寸解码移出回调线程，统一在工作队列执行。
            self.workQueue.async {
                let image = ImageRenderer.image(data: payload.data, mimeType: payload.mimeType)
                self.logOptimization(
                    mode: self.optimizationModeProvider(),
                    "preview load source=\(payload.source.rawValue) fallback=\(payload.isFallback) url=\(imageURL.absoluteString) bytes=\(payload.data.count) pixelSize=\(Self.string(from: payload.pixelSize))"
                )
                completion(image ?? DetailImageFallback.image)
            }
        }
    }

    // MARK: - Original File Loading

    /// 加载原始图片 payload，用于保存、分享或写入临时文件；不可用时返回 `.unavailable`。
    func loadOriginalImagePayload(
        for imageURL: URL,
        completion: @escaping (Result<DetailOriginalFilePayload, DetailOriginalFileError>) -> Void
    ) {
        loadOriginalDataPayload(for: imageURL) { payload in
            guard payload.isFallback == false else {
                completion(.failure(.unavailable))
                return
            }

            completion(.success(DetailOriginalFilePayload(
                data: payload.data,
                mimeType: payload.mimeType,
                suggestedFileExtension: Self.suggestedFileExtension(for: imageURL, mimeType: payload.mimeType)
            )))
        }
    }

    // MARK: - Inline Image Loading

    /// 加载正文 inline 展示图，只返回 UIImage；不关心 SVG report 等额外类型信息时使用。
    func loadImageForInline(
        _ imageURL: URL,
        maxPixelWidth: CGFloat,
        displayScale: CGFloat,
        allowsOptimization: Bool = true,
        completion: @escaping (UIImage?) -> Void
    ) {
        loadImageForInlineResult(
            imageURL,
            maxPixelWidth: maxPixelWidth,
            displayScale: displayScale,
            allowsOptimization: allowsOptimization
        ) { result in
            completion(result.image)
        }
    }

    /// 加载正文 inline 展示结果；优化开启时走 thumbnail，否则按原始 data downsample。
    func loadImageForInlineResult(
        _ imageURL: URL,
        maxPixelWidth: CGFloat,
        displayScale: CGFloat,
        allowsOptimization: Bool = true,
        completion: @escaping (DetailInlineImageResult) -> Void
    ) {
        let mode = optimizationModeProvider()
        if allowsOptimization,
           isOptimizableDetailImageURL(imageURL),
           case let .enabled(maxThumbnailBytes, _) = mode
        {
            thumbnailLoader.loadThumbnail(
                imageURL: imageURL,
                maxPixelWidth: maxPixelWidth,
                maxThumbnailBytes: maxThumbnailBytes,
                mode: mode,
                loadOriginalDataPayload: { url, completion in
                    self.loadOriginalDataPayload(for: url, completion: completion)
                },
                completion: completion
            )
            return
        }

        loadInlineImageWithoutThumbnail(
            imageURL,
            maxPixelWidth: maxPixelWidth,
            displayScale: displayScale,
            completion: completion
        )
    }

    // MARK: - Cache Management

    /// 只清图片内存缓存（内存警告时调用），不动等待回调和磁盘缓存。
    func clearMemoryCache() {
        stateQueue.sync {
            inlineImageCache.removeAll()
            inlineImageInsertionOrder.removeAll()
            inlineImageCacheCostBytes = 0
        }
        thumbnailLoader.clearMemoryCache()
    }

    /// 清理详情图的内存缓存和 thumbnail 磁盘缓存，不清理通用原图 data 缓存。
    func clearDetailImageCache() throws {
        stateQueue.sync {
            inlineImageCache.removeAll()
            inlineImageCallbacks.removeAll()
            inlineImageInsertionOrder.removeAll()
            inlineImageCacheCostBytes = 0
        }
        try thumbnailLoader.clearCache()
    }

    /// 返回详情图 thumbnail 磁盘缓存大小，单位为 byte。
    func detailImageCacheByteSize() -> Int {
        thumbnailLoader.cacheByteSize()
    }

    // MARK: - Inline Pipeline

    private func loadInlineImageWithoutThumbnail(
        _ imageURL: URL,
        maxPixelWidth: CGFloat,
        displayScale: CGFloat,
        completion: @escaping InlineImageCompletion
    ) {
        let pixelWidth = max(1, Int(ceil(maxPixelWidth)))
        let imageScale = max(displayScale, 1)
        let cacheURL = ImageURLResolver.resolve(imageURL) ?? imageURL
        let key = DetailInlineImageCacheKey(
            url: cacheURL,
            maxPixelWidth: pixelWidth,
            displayScaleKey: Int((imageScale * 100).rounded())
        )

        // 先登记回调再查缓存：内存命中也异步回调，
        // 同键并发请求只解码一次，回调顺序不变。
        let shouldStartLoad = stateQueue.sync { () -> Bool in
            DetailImageCallbackQueue.enqueue(completion, for: key, in: &inlineImageCallbacks)
        }
        guard shouldStartLoad else { return }

        workQueue.async { [weak self] in
            guard let self else { return }
            if let cachedImage = self.stateQueue.sync(execute: { self.inlineImageCache[key] }) {
                self.logDiagnostics(
                    "inline cache hit url=\(cacheURL.absoluteString) maxPixelWidth=\(pixelWidth) imageSize=\(Self.string(from: cachedImage.image?.size ?? .zero))"
                )
                self.completeInlineImageLoad(for: key, result: cachedImage, cacheInMemory: false)
                return
            }

            self.logDiagnostics(
                "inline load start url=\(imageURL.absoluteString) resolved=\(cacheURL.absoluteString) maxPixelWidth=\(pixelWidth) displayScale=\(Self.numberString(imageScale))"
            )
            self.loadOriginalDataPayload(for: imageURL) { [weak self] payload in
                guard let self else { return }
                // 一次降采样解码直接得到展示图，不再先全尺寸解码。
                self.workQueue.async {
                    let image = ImageRenderer.image(
                        data: payload.data,
                        mimeType: payload.mimeType,
                        maxPixelSize: pixelWidth
                    ) ?? DetailImageFallback.image
                    let result = DetailInlineImageResult(
                        image: image,
                        resolvedKind: DetailImagePayloadFactory.resolvedKind(from: payload.data, mimeType: payload.mimeType)
                    )
                    self.logDiagnostics(
                        "inline load payload url=\(imageURL.absoluteString) fallback=\(payload.isFallback) payloadPixelSize=\(Self.string(from: payload.pixelSize)) finalImageSize=\(Self.string(from: image.size))"
                    )
                    self.completeInlineImageLoad(
                        for: key,
                        result: result,
                        cacheInMemory: payload.isFallback == false
                    )
                }
            }
        }
    }

    private func completeInlineImageLoad(
        for key: DetailInlineImageCacheKey,
        result: DetailInlineImageResult,
        cacheInMemory: Bool
    ) {
        let callbacks: [InlineImageCompletion] = stateQueue.sync {
            if cacheInMemory {
                storeInlineImageInMemoryCache(result, for: key)
            }
            return DetailImageCallbackQueue.take(for: key, from: &inlineImageCallbacks)
        }
        // 回调在 stateQueue 之外执行，避免回调重入时死锁。
        callbacks.forEach { $0(result) }
    }

    /// 写入 inline 内存缓存并按条数/成本淘汰最旧条目。必须在 stateQueue 上调用。
    private func storeInlineImageInMemoryCache(
        _ result: DetailInlineImageResult,
        for key: DetailInlineImageCacheKey
    ) {
        if let replaced = inlineImageCache[key] {
            inlineImageCacheCostBytes -= replaced.memoryCostBytes
        } else {
            inlineImageInsertionOrder.append(key)
        }
        inlineImageCache[key] = result
        inlineImageCacheCostBytes += result.memoryCostBytes

        while inlineImageInsertionOrder.isEmpty == false,
              inlineImageInsertionOrder.count > Self.maximumInlineImageCacheCount
                || inlineImageCacheCostBytes > Self.maximumInlineImageCacheCostBytes
        {
            let oldest = inlineImageInsertionOrder.removeFirst()
            if let evicted = inlineImageCache.removeValue(forKey: oldest) {
                inlineImageCacheCostBytes -= evicted.memoryCostBytes
            }
        }
    }

    // MARK: - Payload Loading

    private func loadOriginalDataPayload(for imageURL: URL, completion: @escaping OriginalDataCompletion) {
        guard let resolvedURL = ImageURLResolver.resolve(imageURL) else {
            AppLog.error(.image, "attachment URL 非法，使用兜底图 url=\(imageURL.absoluteString)")
            workQueue.async {
                completion(DetailImageFallback.originalDataPayload(source: .network))
            }
            return
        }

        imageDataLoader.loadData(for: imageURL) { [weak self] result in
            guard let self else { return }
            // 尺寸校验（SVG 需解析）移出回调线程，统一在工作队列执行。
            self.workQueue.async {
                switch result {
                case .success(let dataPayload):
                    let payload = DetailImagePayloadFactory.originalDataPayload(
                        resolvedURL: dataPayload.resolvedURL,
                        data: dataPayload.data,
                        mimeType: dataPayload.mimeType,
                        source: DetailImagePayloadFactory.loadSource(from: dataPayload.source)
                    )
                    if payload.isFallback, dataPayload.source != .dataURL {
                        // 解码/校验失败：删掉磁盘坏条目（网络刚写入的也一样），
                        // 避免坏数据每次都被磁盘命中、永远好不了。
                        self.imageDataLoader.removeCachedData(for: dataPayload.resolvedURL)
                    }
                    completion(payload)
                case .failure:
                    AppLog.error(.image, "attachment 下载失败，使用兜底图 url=\(resolvedURL.absoluteString)")
                    completion(DetailImageFallback.originalDataPayload(source: .network))
                }
            }
        }
    }

    // MARK: - Rules

    private func isOptimizableDetailImageURL(_ url: URL) -> Bool {
        if StickerImageRules.isStickerURL(url) {
            return false
        }

        switch url.pathExtension.lowercased() {
        case "mp4", "mov", "m4v", "webm":
            return false
        default:
            return true
        }
    }

    // MARK: - File Metadata

    /// 根据 URL 扩展名或 MIME 推断原图保存时使用的文件扩展名。
    static func suggestedFileExtension(for imageURL: URL, mimeType: String?) -> String {
        DetailImageFileExtension.suggested(for: imageURL, mimeType: mimeType)
    }

    // MARK: - Logging

    private func logDiagnostics(_ message: String) {
        guard NodeSeekDebugConfig.enableDetailRenderDiagnostics else { return }
        AppLog.info(.image, message)
    }

    private func logOptimization(mode: DetailImageOptimizationMode, _ message: String) {
        guard case let .enabled(_, loggingEnabled) = mode, loggingEnabled else { return }
        AppLog.info(.image, message)
    }

    // MARK: - Formatting

    private static func string(from size: CGSize) -> String {
        "\(numberString(size.width))x\(numberString(size.height))"
    }

    private static func numberString(_ value: CGFloat) -> String {
        String(format: "%.1f", Double(value))
    }
}
