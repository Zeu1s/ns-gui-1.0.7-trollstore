//
//  NodeImageUploadClient.swift
//  nodeseek
//
//  Created by Codex on 2026/5/9.
//

import Foundation
import ImageIO
import UIKit

struct NodeImageUploadResult: Equatable, Sendable {
    let imageURL: URL
    let markdownText: String
}

nonisolated struct NodeImageUploadPayload: Equatable {
    let data: Data
    let fileName: String
    let mimeType: String
}

nonisolated enum NodeImageUploadImageCompressor {
    static let maxUploadByteCount = 1_000_000

    /// 图床只吃浏览器认的格式。**判断格式只看数据本身的魔数，不信调用方传来的 MIME**：
    /// 编辑主题页的 MIME 是按文件名后缀推的，`PHPickerResult.suggestedName` 经常是 nil，
    /// 于是默认成 `.jpg` —— 相册里那张 **HEIC** 就被贴上 `image/jpeg` 原样发了出去。
    /// 真机两次日志的字节数一模一样（`bytes=410097`）就是铁证：转码根本没跑到。
    static func compressedPayload(data: Data, fileName: String, mimeType: String) -> NodeImageUploadPayload {
        let format = detectFormat(of: data)
        let normalized: NodeImageUploadPayload
        switch format {
        case .jpeg, .png, .gif:
            // MIME 以魔数为准，文件名必须带上对得上的扩展名（见下面 fileName 的注释）。
            normalized = NodeImageUploadPayload(
                data: data,
                fileName: Self.fileName(fileName, matching: format.mimeType),
                mimeType: format.mimeType
            )
        case .other:
            if let jpeg = reencodedJPEG(from: data) {
                normalized = NodeImageUploadPayload(
                    data: jpeg,
                    fileName: jpegFileName(from: fileName),
                    mimeType: "image/jpeg"
                )
            } else {
                normalized = NodeImageUploadPayload(
                    data: data,
                    fileName: Self.fileName(fileName, matching: mimeType),
                    mimeType: mimeType
                )
            }
        }

        guard normalized.data.count > maxUploadByteCount,
              let jpegData = compressedJPEGData(from: normalized.data) else {
            return normalized
        }

        return NodeImageUploadPayload(
            data: jpegData,
            fileName: jpegFileName(from: normalized.fileName),
            mimeType: "image/jpeg"
        )
    }

    /// **文件名没有扩展名会让图床直接 500。** 真机日志抓到过一发完整的：
    /// `bytes=309765, mime=image/png, file=IMG_3738` —— 数据是货真价实的 PNG、
    /// 密钥也带上了（keyLength=64），就因为 `PHPickerResult.suggestedName`
    /// 给的是不带后缀的 `IMG_3738`，multipart 里 `filename="IMG_3738"`，
    /// 对端拿不到扩展名就在自己那侧炸了（回帖/私信自己拼的名字一定带 `.jpg`，
    /// 所以只有编辑页失败 —— 这个差异当时就是唯一线索）。
    static func fileName(_ name: String, matching mimeType: String) -> String {
        let ext = fileExtension(for: mimeType)
        guard name.isEmpty == false else { return "nodeseek-image.\(ext)" }
        let url = URL(fileURLWithPath: name)
        let base = url.deletingPathExtension().lastPathComponent
        let current = url.pathExtension.lowercased()
        let accepted: Set<String> = ext == "jpg" ? ["jpg", "jpeg"] : [ext]
        if accepted.contains(current) { return name }
        return "\(base.isEmpty ? "nodeseek-image" : base).\(ext)"
    }

    private static func fileExtension(for mimeType: String) -> String {
        switch mimeType.lowercased() {
        case "image/png": return "png"
        case "image/gif": return "gif"
        case "image/webp": return "webp"
        default: return "jpg"
        }
    }

    enum WebFormat {
        case jpeg, png, gif, other

        var mimeType: String {
            switch self {
            case .jpeg, .other: return "image/jpeg"
            case .png: return "image/png"
            case .gif: return "image/gif"
            }
        }
    }

    static func detectFormat(of data: Data) -> WebFormat {
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return .jpeg }
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return .png }
        if data.starts(with: Array("GIF8".utf8)) { return .gif }
        // HEIC/HEIF 是 `....ftypheic`、WebP 是 `RIFF…WEBP`：一律走转码。
        return .other
    }

    private static func reencodedJPEG(from data: Data) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        return image.jpegData(compressionQuality: 0.9)
    }

    private static func compressedJPEGData(from data: Data) -> Data? {
        var bestData: Data?
        for maxDimension in [2048, 1600, 1280, 1024, 800, 640, 512, 384, 256, 128] {
            guard let workingImage = downsampledImage(from: data, maxPixelSize: maxDimension) else { continue }
            for quality in stride(from: CGFloat(0.82), through: CGFloat(0.30), by: CGFloat(-0.08)) {
                guard let data = workingImage.jpegData(compressionQuality: quality) else { continue }
                if bestData == nil || data.count < bestData!.count {
                    bestData = data
                }
                if data.count <= maxUploadByteCount {
                    return data
                }
            }
        }
        return bestData
    }

    private static func downsampledImage(from data: Data, maxPixelSize: Int) -> UIImage? {
        let sourceOptions = [
            kCGImageSourceShouldCache: false
        ] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else {
            return nil
        }

        let downsampleOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, downsampleOptions) else {
            return nil
        }
        return UIImage(cgImage: image)
    }

    private static func jpegFileName(from fileName: String) -> String {
        let url = URL(fileURLWithPath: fileName)
        let baseName = url.deletingPathExtension().lastPathComponent
        return "\(baseName.isEmpty ? "nodeseek-image" : baseName).jpg"
    }
}

protocol NodeImageUploading: Sendable {
    func uploadImage(data: Data, fileName: String, mimeType: String, apiKey: String) async throws -> NodeImageUploadResult
}

enum NodeImageUploadError: LocalizedError {
    case invalidResponse
    case uploadFailed(String)
    case missingImageURL
    case missingAPIKey
    case rejectedAPIKey

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "NodeImage 返回异常。"
        case .uploadFailed(let message):
            return message
        case .missingImageURL:
            return "NodeImage 未返回图片链接。"
        case .missingAPIKey:
            return "还没有填写 NodeImage 的 API Key。去\u{201c}我的 → 设置 → NodeImage 图床\u{201d}填一次，发帖/回复/私信/编辑主题共用同一条。"
        case .rejectedAPIKey:
            // 实测：错密钥回 `401 {"error":"Invalid API key."}`，不带密钥回 401 `Missing API key`。
            // 所以 401/403 就是密钥本身不对（过期、被重置、复制漏了字符）。
            return "NodeImage 认不出这把 API Key（401）。去\u{201c}我的 → 设置 → NodeImage 图床\u{201d}重新授权一次。"
        }
    }
}

struct NodeImageUploadClient: NodeImageUploading {
    private let endpoint: URL
    private let session: URLSession

    init(
        endpoint: URL = URL(string: "https://api.nodeimage.com/api/upload")!,
        session: URLSession = .shared
    ) {
        self.endpoint = endpoint
        self.session = session
    }

    func uploadImage(data: Data, fileName: String, mimeType: String, apiKey: String) async throws -> NodeImageUploadResult {
        // 空 Key 以前会照发不误：setValue("", ...) 等于不带 X-API-Key，
        // 图床回一个 500，用户看到的是一句和"没填 Key"毫无关系的报错。
        guard apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            throw NodeImageUploadError.missingAPIKey
        }
        let boundary = "NodeSeekBoundary-\(UUID().uuidString)"
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.multipartBody(
            data: data,
            name: "image",
            fileName: fileName,
            mimeType: mimeType,
            boundary: boundary
        )

        let (responseData, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw NodeImageUploadError.invalidResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            // 状态码本身分不出"密钥不对 / 图太大 / 图床自己挂了"，所以把这一发
            // 请求的形状整个记下来：字节数、MIME、文件名、密钥长度、响应体前 200 字节。
            // 有这行就不用再猜（上一轮就是靠 bytes 从 410097 变成 130618 才确认转码生效）。
            AppLog.error(
                .image,
                "NodeImage 上传失败: status=\(httpResponse.statusCode), bytes=\(data.count), mime=\(mimeType), file=\(fileName), keyLength=\(apiKey.count), body=\(Self.bodySnippet(responseData))"
            )
            if httpResponse.statusCode == 401 || httpResponse.statusCode == 403 {
                throw NodeImageUploadError.rejectedAPIKey
            }
            // 图床正常报错会给 JSON（里面有 message）；真机日志里那次 500 回的是
            // HTML 版 `Internal Server Error`，也就是它自己挂了 —— 这时候把话说明白，
            // 别让用户以为是自己密钥错了（实测错密钥是 401，不是 500）。
            let message = NodeImageUploadResponseParser.errorMessage(from: responseData)
                ?? (httpResponse.statusCode >= 500
                    ? "NodeImage 图床服务器自己报错（HTTP \(httpResponse.statusCode)），不是你的密钥问题。过一会儿再试，或先用\u{201c}图片 → 粘贴图片地址\u{201d}。"
                    : "NodeImage 上传失败，状态码 \(httpResponse.statusCode)。")
            throw NodeImageUploadError.uploadFailed("NodeImage 官方图床：\(message)")
        }

        guard let result = NodeImageUploadResponseParser.uploadResult(from: responseData) else {
            AppLog.error(
                .image,
                "NodeImage 返回里没有图片链接: status=\(httpResponse.statusCode), body=\(Self.bodySnippet(responseData))"
            )
            throw NodeImageUploadError.missingImageURL
        }
        return result
    }

    /// 只取前 200 字节，且解不出 UTF-8 就丢掉 —— 图床偶尔回 HTML 错误页，
    /// 那玩意儿整段进日志会把这一轮日志刷满。
    private static func bodySnippet(_ data: Data) -> String {
        let head = data.prefix(200)
        guard let text = String(data: head, encoding: .utf8) else { return "<非 UTF-8 \(data.count) 字节>" }
        return text.replacingOccurrences(of: "\n", with: " ")
    }
    private static func multipartBody(
        data: Data,
        name: String,
        fileName: String,
        mimeType: String,
        boundary: String
    ) -> Data {
        var body = Data()
        body.append("--\(boundary)\r\n")
        body.append("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(fileName)\"\r\n")
        body.append("Content-Type: \(mimeType)\r\n\r\n")
        body.append(data)
        body.append("\r\n--\(boundary)--\r\n")
        return body
    }
}

enum NodeImageUploadResponseParser {
    static func uploadResult(from data: Data) -> NodeImageUploadResult? {
        guard let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        if let markdown = firstStringValue(in: object, matching: ["markdown", "md"]),
           let url = firstURL(in: object) {
            return NodeImageUploadResult(imageURL: url, markdownText: markdown)
        }
        guard let url = firstURL(in: object) else { return nil }
        return NodeImageUploadResult(imageURL: url, markdownText: "![](\(url.absoluteString))")
    }

    static func errorMessage(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return firstStringValue(in: object, matching: ["message", "error", "msg"])
    }

    private static func firstURL(in object: Any) -> URL? {
        if let string = object as? String,
           let url = URL(string: string),
           ["http", "https"].contains(url.scheme?.lowercased()) {
            return url
        }

        if let array = object as? [Any] {
            for value in array {
                if let url = firstURL(in: value) {
                    return url
                }
            }
        }

        if let dictionary = object as? [String: Any] {
            let preferredKeys = ["url", "direct", "direct_url", "image_url", "src", "link"]
            for key in preferredKeys {
                if let value = dictionary[key], let url = firstURL(in: value) {
                    return url
                }
            }
            for value in dictionary.values {
                if let url = firstURL(in: value) {
                    return url
                }
            }
        }

        return nil
    }

    private static func firstStringValue(in object: Any, matching keys: Set<String>) -> String? {
        if let dictionary = object as? [String: Any] {
            for key in keys {
                if let value = dictionary[key] as? String, value.isEmpty == false {
                    return value
                }
            }
            for value in dictionary.values {
                if let nested = firstStringValue(in: value, matching: keys) {
                    return nested
                }
            }
        }

        if let array = object as? [Any] {
            for value in array {
                if let nested = firstStringValue(in: value, matching: keys) {
                    return nested
                }
            }
        }

        return nil
    }
}

private extension Data {
    mutating func append(_ string: String) {
        append(Data(string.utf8))
    }
}
