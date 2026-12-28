//
//  DetailImagePayloadFactory.swift
//  nodeseek
//
//  Created by Codex on 2026/5/10.
//

import Foundation
import UIKit

enum DetailImagePayloadFactory {
    /// 只校验像素尺寸、不做全尺寸解码：展示图由调用方按目标宽度
    /// 一次降采样解码，避免「全尺寸解码 + 再降采样」的双解码，
    /// 也避免内存缓存同时存原始 data 和全尺寸图。
    static func originalDataPayload(
        resolvedURL: URL,
        data: Data,
        mimeType: String?,
        source: DetailImageLoadSource
    ) -> DetailOriginalDataPayload {
        guard let imageSize = ImageRenderer.pixelSize(data: data, mimeType: mimeType) else {
            AppLog.error(.image, "attachment 图片解码失败，使用兜底图 url=\(resolvedURL.absoluteString), bytes=\(data.count), mime=\(mimeType ?? "unknown")")
            return DetailImageFallback.originalDataPayload(source: source)
        }

        guard isValidImageSize(imageSize) else {
            AppLog.error(.image, "attachment 图片尺寸异常，使用兜底图 url=\(resolvedURL.absoluteString), size=\(NSCoder.string(for: imageSize)), bytes=\(data.count), mime=\(mimeType ?? "unknown")")
            return DetailImageFallback.originalDataPayload(source: source)
        }

        if let mimeType, mimeType.lowercased().hasPrefix("image/") == false {
            AppLog.warning(.image, "attachment MIME非image但已校验通过，继续展示 url=\(resolvedURL.absoluteString), mime=\(mimeType)")
        }

        return DetailOriginalDataPayload(
            data: data,
            mimeType: mimeType,
            pixelSize: imageSize,
            isFallback: false,
            source: source
        )
    }

    static func loadSource(from source: ImageDataSource) -> DetailImageLoadSource {
        switch source {
        case .dataURL:
            return .dataURL
        case .disk:
            return .disk
        case .network:
            return .network
        }
    }

    static func resolvedKind(from data: Data, mimeType: String?) -> DetailImageKind? {
        DetailSVGContentRules.isReportLikeSVG(data, mimeType: mimeType) ? .report : nil
    }

    private static func isValidImageSize(_ imageSize: CGSize) -> Bool {
        imageSize.width.isFinite
            && imageSize.height.isFinite
            && imageSize.width > 0
            && imageSize.height > 0
            && imageSize.width <= DetailImageLimits.maxPixelSide
            && imageSize.height <= DetailImageLimits.maxPixelSide
    }
}
