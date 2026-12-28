//
//  ImageDataLoader.swift
//  nodeseek
//
//  Created by Codex on 2026/5/9.
//

import Foundation

struct ImageDataPayload: Equatable {
    let data: Data
    let mimeType: String?
    let resolvedURL: URL
    let source: ImageDataSource
}

enum ImageDataSource: String, Equatable {
    case dataURL
    case disk
    case network
}

enum ImageDataError: Error, Equatable {
    case invalidURL
    case unavailable
}

/// 图片原始 data 加载：磁盘缓存 + 网络下载 + 同 URL 回调合并。
///
/// 回调线程约定：所有 completion 一律在后台工作队列异步回调
/// （含磁盘命中、data URL、非法 URL），绝不在调用线程同步回调；
/// 调用方如需更新 UI 须自行切回主线程（现有调用方均已如此）。
/// 同一 URL 的多个 completion 按登记顺序依次回调。
/// 本类没有取消接口：调用方靠 token 丢弃过期结果，语义与改前一致。
final class ImageDataLoader {
    typealias Completion = (Result<ImageDataPayload, ImageDataError>) -> Void

    static let shared = ImageDataLoader()

    /// 单图字节上限：超过视为不可用，不写缓存。防止异常大文件
    /// （或伪装成图片的下载）把内存和磁盘缓存一次打满。
    static let maximumImageBytes = 50 * 1024 * 1024
    /// 失败负缓存时长：同一 URL 失败后短时间内直接返回失败，
    /// 避免坏图在滚动中被反复请求。到期后自动恢复正常加载。
    private static let failureCacheDuration: TimeInterval = 60
    private static let maximumFailureCacheCount = 256

    private let session: URLSession
    private let diskCache: ImageDiskCache
    private let stateQueue = DispatchQueue(label: "com.nodeseek.app.imageData.state")
    /// 读盘、写盘、HTML 检查等重活都在这里做，不占调用线程（多为主线程）。
    private let workQueue = DispatchQueue(
        label: "com.nodeseek.app.imageData.work",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private var callbacksByURL: [URL: [Completion]] = [:]
    /// 失败负缓存：URL -> 过期时间。只在 stateQueue 上访问。
    private var failureExpiryByURL: [URL: Date] = [:]

    convenience init() {
        let cacheDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("Images", isDirectory: true)
            .appendingPathComponent("originals", isDirectory: true)
            ?? FileManager.default.temporaryDirectory
                .appendingPathComponent("Images", isDirectory: true)
                .appendingPathComponent("originals", isDirectory: true)
        self.init(
            session: URLSession(configuration: ImageRequestFactory.makeSessionConfiguration()),
            diskCache: ImageDiskCache(directory: cacheDirectory)
        )
    }

    init(session: URLSession, diskCache: ImageDiskCache) {
        self.session = session
        self.diskCache = diskCache
    }

    func loadData(for imageURL: URL, completion: @escaping Completion) {
        // data URL 的 base64 解码可能很大，同样移出调用线程。
        if imageURL.absoluteString.lowercased().hasPrefix("data:") {
            workQueue.async {
                guard let dataURLPayload = Self.decodeDataURL(imageURL),
                      dataURLPayload.data.count <= Self.maximumImageBytes
                else {
                    completion(.failure(.unavailable))
                    return
                }
                completion(.success(ImageDataPayload(
                    data: dataURLPayload.data,
                    mimeType: dataURLPayload.mimeType,
                    resolvedURL: imageURL,
                    source: .dataURL
                )))
            }
            return
        }

        guard let resolvedURL = ImageURLResolver.resolve(imageURL) else {
            workQueue.async { completion(.failure(.invalidURL)) }
            return
        }

        // 先登记回调再查磁盘：磁盘命中也走合并通道，
        // 同 URL 并发请求只读一次盘、只发一次网络请求，回调顺序不变。
        let shouldStartLoad = stateQueue.sync { () -> Bool in
            if var callbacks = callbacksByURL[resolvedURL] {
                callbacks.append(completion)
                callbacksByURL[resolvedURL] = callbacks
                return false
            }
            callbacksByURL[resolvedURL] = [completion]
            return true
        }
        guard shouldStartLoad else { return }

        workQueue.async { [weak self] in
            guard let self else { return }
            self.loadFromDiskOrNetwork(resolvedURL: resolvedURL)
        }
    }

    /// 在工作队列上执行：先查磁盘，命中直接回调；未命中再查负缓存、发网络请求。
    private func loadFromDiskOrNetwork(resolvedURL: URL) {
        if let diskData = diskCache.data(for: resolvedURL) {
            if HTMLPayloadInspector.looksLikeHTMLPayload(diskData) == false,
               diskData.count <= Self.maximumImageBytes
            {
                complete(
                    resolvedURL: resolvedURL,
                    result: .success(ImageDataPayload(
                        data: diskData,
                        mimeType: nil,
                        resolvedURL: resolvedURL,
                        source: .disk
                    ))
                )
                return
            }
            // 磁盘里存的是 HTML 错误页或超限文件：删掉坏条目再走网络，
            // 否则每次加载都要先读一遍坏数据。
            diskCache.remove(for: resolvedURL)
        }

        if isFailureCached(resolvedURL: resolvedURL) {
            complete(resolvedURL: resolvedURL, result: .failure(.unavailable))
            return
        }

        session.dataTask(with: ImageRequestFactory.makeRequest(url: resolvedURL)) { [weak self] data, response, _ in
            guard let self else { return }
            // 写盘（含目录计总）移出 URLSession 回调队列，且保持
            // 「先落盘、再回调」的原有顺序，回调后立刻读缓存能命中。
            self.workQueue.async {
                let result: Result<ImageDataPayload, ImageDataError>
                if let data,
                   Self.isSuccessfulResponse(response),
                   data.count <= Self.maximumImageBytes,
                   HTMLPayloadInspector.looksLikeHTMLPayload(data) == false
                {
                    try? self.diskCache.store(data, for: resolvedURL)
                    result = .success(ImageDataPayload(
                        data: data,
                        mimeType: response?.mimeType,
                        resolvedURL: resolvedURL,
                        source: .network
                    ))
                } else {
                    self.recordFailure(resolvedURL: resolvedURL)
                    result = .failure(.unavailable)
                }
                self.complete(resolvedURL: resolvedURL, result: result)
            }
        }.resume()
    }

    /// HTTP 状态码校验：只有 2xx 才接受。非 HTTP 响应（如测试桩、
    /// 本地协议）没有状态码概念，按原有行为放行。
    private static func isSuccessfulResponse(_ response: URLResponse?) -> Bool {
        guard let httpResponse = response as? HTTPURLResponse else { return true }
        return (200 ..< 300).contains(httpResponse.statusCode)
    }

    /// 取出并按登记顺序回调。调用方须保证不在 stateQueue 上执行，
    /// 避免回调里同步重入本类时死锁。
    private func complete(resolvedURL: URL, result: Result<ImageDataPayload, ImageDataError>) {
        let callbacks: [Completion] = stateQueue.sync {
            callbacksByURL.removeValue(forKey: resolvedURL) ?? []
        }
        callbacks.forEach { $0(result) }
    }

    private func isFailureCached(resolvedURL: URL) -> Bool {
        stateQueue.sync {
            guard let expiry = failureExpiryByURL[resolvedURL] else { return false }
            if expiry > Date() { return true }
            failureExpiryByURL.removeValue(forKey: resolvedURL)
            return false
        }
    }

    private func recordFailure(resolvedURL: URL) {
        stateQueue.sync {
            let now = Date()
            failureExpiryByURL[resolvedURL] = now.addingTimeInterval(Self.failureCacheDuration)
            guard failureExpiryByURL.count > Self.maximumFailureCacheCount else { return }
            // 先清过期条目；仍超限则淘汰最早过期的，保持字典有界。
            failureExpiryByURL = failureExpiryByURL.filter { $0.value > now }
            while failureExpiryByURL.count > Self.maximumFailureCacheCount,
                  let earliest = failureExpiryByURL.min(by: { $0.value < $1.value })?.key
            {
                failureExpiryByURL.removeValue(forKey: earliest)
            }
        }
    }

    /// 删除某 URL 的磁盘缓存条目（解码失败时调用，避免坏数据反复命中）。
    /// 同时记入负缓存：坏图短时间内不再重试，到期后自动恢复。
    func removeCachedData(for imageURL: URL) {
        guard let resolvedURL = ImageURLResolver.resolve(imageURL) else { return }
        recordFailure(resolvedURL: resolvedURL)
        workQueue.async { [weak self] in
            self?.diskCache.remove(for: resolvedURL)
        }
    }

    /// 同步读磁盘缓存。当前无调用方；保留接口，调用方须自行保证不在主线程调用。
    func cachedData(for imageURL: URL) -> Data? {
        guard let resolvedURL = ImageURLResolver.resolve(imageURL) else { return nil }
        return diskCache.data(for: resolvedURL)
    }

    func cacheByteSize() -> Int {
        diskCache.byteSize()
    }

    func clearCache() throws {
        stateQueue.sync {
            failureExpiryByURL.removeAll()
        }
        try diskCache.clear()
    }

    private static func decodeDataURL(_ url: URL) -> (data: Data, mimeType: String?)? {
        let raw = url.absoluteString
        guard raw.lowercased().hasPrefix("data:"),
              let commaIndex = raw.firstIndex(of: ",")
        else {
            return nil
        }

        let header = String(raw[raw.startIndex ..< commaIndex]).lowercased()
        let payloadStart = raw.index(after: commaIndex)
        let payload = String(raw[payloadStart...])

        guard header.contains(";base64"),
              let data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
        else {
            return nil
        }

        let mimeType = header
            .replacingOccurrences(of: "data:", with: "")
            .components(separatedBy: ";")
            .first
        return (data, mimeType)
    }
}
