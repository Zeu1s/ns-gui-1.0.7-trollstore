//
//  DetailImagePayloads.swift
//  nodeseek
//
//  Created by Codex on 2026/5/10.
//

import Foundation
import UIKit

struct DetailOriginalFilePayload: Equatable {
    let data: Data
    let mimeType: String?
    let suggestedFileExtension: String
}

enum DetailOriginalFileError: Error, Equatable {
    case unavailable
}

struct DetailInlineImageResult {
    let image: UIImage?
    let resolvedKind: DetailImageKind?

    /// 内存缓存成本估算：按像素数 × 4 字节（RGBA）。
    /// 供各内存缓存按字节总量淘汰，避免只限条数时大图把内存打满。
    var memoryCostBytes: Int {
        guard let image else { return 0 }
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        guard pixelWidth.isFinite, pixelHeight.isFinite else { return 0 }
        return Int(pixelWidth * pixelHeight) * 4
    }
}

enum DetailImageLoadSource: String {
    case dataURL
    case disk
    case network
}

struct DetailOriginalDataPayload {
    let data: Data
    let mimeType: String?
    let pixelSize: CGSize
    let isFallback: Bool
    let source: DetailImageLoadSource
}

struct DetailInlineImageCacheKey: Hashable {
    let url: URL
    let maxPixelWidth: Int
    let displayScaleKey: Int
}

struct DetailThumbnailResult {
    let cacheData: Data?
    let image: UIImage
    let quality: CGFloat
    let byteCount: Int
}
