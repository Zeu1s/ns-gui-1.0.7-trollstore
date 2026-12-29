//
//  NodeSeekIcon.swift
//  nodeseek
//
//  站点 IconPark 图标集原版路径（2026-12-29 自 nodeseek.com icon sprite 提取），
//  本地矢量绘制为模板图，颜色由调用方 tint，深浅色与点亮态跟随。
//

import UIKit

enum NodeSeekIcon: String, CaseIterable {
    case like
    case thumbsUp
    case thumbsDown
    case badOne
    case star
    case eyes
    case comments
    case concern
    case personalCollection
    case edit
    case editTwo
    case write
    case quote
    case report
    case pushpin
    case level
    case crownTwo
    case ranking
    case badgeTwo
    case fiveStarBadge
    case vipOne
    case search
    case remind
    case messageUnread
    case user
    case settingTwo
    case sunOne
    case moon
    case chickenLeg
    case stardust


    /// 模板图：filled 时路径加填充（点亮态），与鸡腿实心做法一致。
    func image(pointSize: CGFloat, filled: Bool = false) -> UIImage? {
        let side = max(12, pointSize)
        let key = "\(rawValue)-\(Int((side * UIScreen.main.scale).rounded()))-\(filled)" as NSString
        if let cached = Self.cache.object(forKey: key) { return cached }
        var body = Self.body(for: self)
        if filled {
            body = body.replacingOccurrences(of: "stroke=\"#000000\"", with: "stroke=\"#000000\" fill=\"#000000\"")
        }
        let viewBox = self == .stardust ? "0 0 24 24" : "0 0 48 48"
        let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"\(viewBox)\" fill=\"none\">\(body)</svg>"
        guard let image = SVGImageRenderer.image(from: Data(svg.utf8), size: CGSize(width: side, height: side))?
            .withRenderingMode(.alwaysTemplate) else { return nil }
        Self.cache.setObject(image, forKey: key)
        return image
    }

    private static let cache = NSCache<NSString, UIImage>()

    private static func body(for icon: NodeSeekIcon) -> String {
        switch icon {
        case .like: return "<path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M15 8C8.925 8 4 12.925 4 19c0 11 13 21 20 23.326C31 40 44 30 44 19c0-6.075-4.925-11-11-11-3.72 0-7.01 1.847-9 4.674A10.987 10.987 0 0 0 15 8Z\"/>"
        case .thumbsUp: return "<path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M27.6 18.6v-7.2A5.4 5.4 0 0 0 22.2 6L15 22.2V42h20.916a3.6 3.6 0 0 0 3.6-3.06L42 22.74a3.6 3.6 0 0 0-3.6-4.14H27.6ZM15 22h-4.806C8.085 21.963 6.283 23.71 6 25.8v12.6a4.158 4.158 0 0 0 4.194 3.6H15V22Z\"/>"
        case .thumbsDown: return "<path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M20.38 29.4v7.2a5.4 5.4 0 0 0 5.4 5.4l7.2-16.2V6H12.062a3.6 3.6 0 0 0-3.6 3.06L5.98 25.26a3.6 3.6 0 0 0 3.6 4.14h10.8Z\"/><path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M32.98 6h4.806a4.158 4.158 0 0 1 4.194 3.6v12.6c-.283 2.09-2.086 3.838-4.194 3.8H32.98V6Z\"/>"
        case .badOne: return "<path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"m35.911 6.456 5.37 19A2 2 0 0 1 39.356 28H27.875c-.704 0-1.224.654-1.066 1.34l.5 2.164c.458 1.985.605 4.03.436 6.06l-.092 1.103A5.02 5.02 0 0 1 26.2 41.8a4.096 4.096 0 0 1-2.896 1.2h-.24a1.809 1.809 0 0 1-1.58-.93l-2.659-4.785a12.962 12.962 0 0 0-5.124-5.084l-6.659-3.633A2 2 0 0 1 6 26.814V7a2 2 0 0 1 2-2h25.987a2 2 0 0 1 1.924 1.456Z\"/>"
        case .star: return "<path stroke-linejoin=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"m23.999 5-6.113 12.478L4 19.49l10.059 9.834L11.654 43 24 36.42 36.345 43 33.96 29.325 44 19.491l-13.809-2.013L24 5Z\"/>"
        case .eyes: return "<path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M24 41c9.941 0 18-8.322 18-14 0-5.678-8.059-14-18-14S6 21.328 6 27c0 5.672 8.059 14 18 14Z\" clip-rule=\"evenodd\"/><path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M24 33a6 6 0 1 0 0-12 6 6 0 0 0 0 12Z\"/><path stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"m13.264 11.266 2.594 3.62m19.767-3.176-2.595 3.62M24.009 7v6\"/>"
        case .comments: return "<path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M33 38H22v-8h14v-8h8v16h-5l-3 3-3-3Z\"/><path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M4 6h32v24H17l-4 4-4-4H4V6Z\"/><path stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M12 22h6m-6-8h12\"/>"
        case .concern: return "<path stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M10.858 9.858A19.937 19.937 0 0 0 5 24a19.937 19.937 0 0 0 5.858 14.142m28.284 0A19.937 19.937 0 0 0 45 24a19.937 19.937 0 0 0-5.858-14.142M34.9 33.9A13.956 13.956 0 0 0 39 24a13.96 13.96 0 0 0-4.1-9.9m-19.8 0A13.956 13.956 0 0 0 11 24a13.96 13.96 0 0 0 4.1 9.9\"/><path stroke-linejoin=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M28.182 20C30.29 20 32 21.612 32 23.6c0 2.588-2.546 4.8-3.818 6-.849.8-1.91 1.6-3.182 2.4-1.273-.8-2.333-1.6-3.182-2.4-1.273-1.2-3.818-3.412-3.818-6 0-1.988 1.71-3.6 3.818-3.6 1.328 0 2.498.64 3.182 1.61.684-.97 1.854-1.61 3.182-1.61Z\"/>"
        case .personalCollection: return "<circle stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" r=\"7\" cy=\"11\" cx=\"24\"/><path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M4 41c0-8.837 8.059-16 18-16m9.85 3C29.724 28 28 30.009 28 32.486c0 4.487 4.55 8.565 7 9.514 2.45-.949 7-5.027 7-9.514C42 30.01 40.276 28 38.15 28c-1.302 0-2.453.753-3.15 1.906C34.303 28.753 33.152 28 31.85 28Z\"/>"
        case .edit: return "<path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M7 42h36\"/><path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M11 26.72V34h7.317L39 13.308 31.695 6 11 26.72Z\"/>"
        case .editTwo: return "<path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M42 26v14a2 2 0 0 1-2 2H8a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h14\"/><path stroke-linejoin=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M14 26.72V34h7.317L42 13.308 34.695 6 14 26.72Z\"/>"
        case .write: return "<path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M5.325 43.5h8.485l31.113-31.113-8.486-8.485L5.325 35.015V43.5Z\"/><path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"m27.952 12.387 8.485 8.485\"/>"
        case .quote: return "<path fill=\"#000000\" d=\"M18.853 9.116C11.323 13.952 7.14 19.58 6.303 26.003 5 36 13.94 40.893 18.47 36.497 23 32.1 20.285 26.52 17.005 24.994c-3.28-1.525-5.286-.994-4.936-3.033.35-2.038 5.016-7.69 9.116-10.322a.749.749 0 0 0 .114-1.02L20.285 9.3c-.44-.572-.862-.55-1.432-.185Zm19.826 0c-7.53 4.836-11.714 10.465-12.55 16.887-1.303 9.997 7.637 14.89 12.167 10.494 4.53-4.397 1.815-9.977-1.466-11.503-3.28-1.525-5.286-.994-4.936-3.033.35-2.038 5.017-7.69 9.117-10.322a.749.749 0 0 0 .113-1.02L40.11 9.3c-.44-.572-.862-.55-1.431-.185Z\" clip-rule=\"evenodd\" fill-rule=\"evenodd\"/>"
        case .report: return "<path stroke-linejoin=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M36 35H12V21c0-6.627 5.373-12 12-12s12 5.373 12 12v14Z\"/><path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M8 42h32M4 13l3 1m6-10 1 3m-4 3L7 7\"/>"
        case .pushpin: return "<path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M32 4H16l4 3-4 13s-6 4-6 8h10l4 16 4-16h10c0-4-4-6.833-6-8L28 7l4-3Z\"/>"
        case .level: return "<path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M24 42 4 18.5 9.695 6h28.61L44 18.5 24 42Z\"/><path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"m32 18-8 9-8-9\"/>"
        case .crownTwo: return "<path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M24 44c11.046 0 20-8.954 20-20S35.046 4 24 4 4 12.954 4 24s8.954 20 20 20Z\"/><path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M13 29V19l6 3 5-7 5 7 6-3v10H13Z\"/>"
        case .ranking: return "<path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M17 18H4v24h13V18Z\"/><path stroke-linejoin=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M30 6H17v36h13V6Z\"/><path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M43 26H30v16h13V26Z\"/>"
        case .badgeTwo: return "<path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"m16 44 8-4 8 4V24.944A11.955 11.955 0 0 1 24 28a11.955 11.955 0 0 1-8-3.056V44Z\"/><path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M36 16a11.97 11.97 0 0 1-4 8.944A11.955 11.955 0 0 1 24 28a11.955 11.955 0 0 1-8-3.056A11.97 11.97 0 0 1 12 16c0-6.627 5.373-12 12-12s12 5.373 12 12Z\"/><path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M24 21V11l-2 1m2 9h2m-2 0h-2\"/>"
        case .fiveStarBadge: return "<path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M23.103 20.817a1 1 0 0 1 1.794 0l2.985 6.048a1 1 0 0 0 .753.548l6.675.97a1 1 0 0 1 .554 1.705l-4.83 4.708a1 1 0 0 0-.288.885l1.14 6.648a1 1 0 0 1-1.45 1.054l-5.97-3.138a1 1 0 0 0-.931 0l-5.97 3.138a1 1 0 0 1-1.452-1.054l1.14-6.648a1 1 0 0 0-.287-.885l-4.83-4.708a1 1 0 0 1 .554-1.706l6.675-.97a1 1 0 0 0 .753-.547l2.985-6.048ZM36 4H12v10l12 5 12-5V4Z\"/>"
        case .vipOne: return "<path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"m4.503 16.366 8.013-8.694A2.13 2.13 0 0 1 14.082 7h19.836a2.13 2.13 0 0 1 1.566.672l8.013 8.694a1.85 1.85 0 0 1-.035 2.572L24.75 40.15a1 1 0 0 1-1.5 0L4.538 18.938a1.85 1.85 0 0 1-.035-2.572Z\"/><path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"m16 20 8 9 8-9\"/>"
        case .search: return "<path stroke-linejoin=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M21 38c9.389 0 17-7.611 17-17S30.389 4 21 4 4 11.611 4 21s7.611 17 17 17Z\"/><path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M26.657 14.343A7.975 7.975 0 0 0 21 12a7.975 7.975 0 0 0-5.657 2.343m17.879 18.879 8.485 8.485\"/>"
        case .remind: return "<path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M10 38V18c0-7.732 6.268-14 14-14s14 6.268 14 14v20M4 38h40m-20 6a5 5 0 0 0 5-5v-1H19v1a5 5 0 0 0 5 5Z\"/>"
        case .messageUnread: return "<path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M44 16v20H29l-5 5-5-5H4V6h30\"/><path stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M23 20h2.003m7.998 0H35m-21.999 0H15\"/><circle fill=\"#000000\" r=\"3\" cy=\"7\" cx=\"43\"/>"
        case .user: return "<circle stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" r=\"8\" cy=\"12\" cx=\"24\"/><path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M42 44c0-9.941-8.059-18-18-18S6 34.059 6 44\"/>"
        case .settingTwo: return "<path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M18.284 43.171a19.995 19.995 0 0 1-8.696-5.304 6 6 0 0 0-5.182-9.838A20.09 20.09 0 0 1 4 24c0-2.09.32-4.106.916-6H5a6 6 0 0 0 5.385-8.65 19.968 19.968 0 0 1 8.267-4.627A6 6 0 0 0 24 8a6 6 0 0 0 5.348-3.277 19.968 19.968 0 0 1 8.267 4.627A6 6 0 0 0 43.084 18 19.99 19.99 0 0 1 44 24c0 1.38-.14 2.728-.406 4.03a6 6 0 0 0-5.182 9.838 19.995 19.995 0 0 1-8.696 5.303 6.003 6.003 0 0 0-11.432 0Z\"/><path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M24 31a7 7 0 1 0 0-14 7 7 0 0 0 0 14Z\"/>"
        case .sunOne: return "<path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M24 37c7.18 0 13-5.82 13-13s-5.82-13-13-13-13 5.82-13 13 5.82 13 13 13Z\"/><path fill=\"#000000\" d=\"M24 6a2.5 2.5 0 1 0 0-5 2.5 2.5 0 0 0 0 5Zm14.5 6a2.5 2.5 0 1 0 0-5 2.5 2.5 0 0 0 0 5Zm6 14.5a2.5 2.5 0 1 0 0-5 2.5 2.5 0 0 0 0 5Zm-6 14.5a2.5 2.5 0 1 0 0-5 2.5 2.5 0 0 0 0 5ZM24 47a2.5 2.5 0 1 0 0-5 2.5 2.5 0 0 0 0 5ZM9.5 41a2.5 2.5 0 1 0 0-5 2.5 2.5 0 0 0 0 5Zm-6-14.5a2.5 2.5 0 1 0 0-5 2.5 2.5 0 0 0 0 5Zm6-14.5a2.5 2.5 0 1 0 0-5 2.5 2.5 0 0 0 0 5Z\"/>"
        case .moon: return "<path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M28.053 4.41c-5.47 1.427-9.508 6.4-9.508 12.317 0 7.03 5.699 12.727 12.728 12.727 5.916 0 10.89-4.037 12.316-9.507A20.05 20.05 0 0 1 44 24c0 11.046-8.954 20-20 20S4 35.046 4 24 12.954 4 24 4c1.389 0 2.744.141 4.053.41Z\"/>"
        case .chickenLeg: return "<path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"4\" stroke=\"#000000\" d=\"M33.375 33.874c4.242-4.242 1.414-18.384-4.95-24.748-2.828-2.829-10.96-8.84-19.799 0-8.839 8.838-2.828 16.97 0 19.799 6.364 6.364 20.506 9.192 24.749 4.95Z\"/><path stroke-width=\"4\" stroke=\"#000000\" d=\"m41 41-7-7\"/><circle fill=\"#000000\" r=\"2.5\" cy=\"40.071\" cx=\"42.193\"/><circle fill=\"#000000\" r=\"2.5\" cy=\"42.192\" cx=\"40.072\"/><circle fill=\"#000000\" r=\"2\" cy=\"18\" cx=\"17\"/><circle fill=\"#000000\" r=\"2\" cy=\"21\" cx=\"12\"/><circle fill=\"#000000\" r=\"2\" cy=\"24\" cx=\"17\"/>"
        case .stardust: return "<path stroke-linejoin=\"round\" stroke-linecap=\"round\" stroke-width=\"2\" stroke=\"#000000\" d=\"M11.017 2.814a1 1 0 0 1 1.966 0l1.051 5.558a2 2 0 0 0 1.594 1.594l5.558 1.051a1 1 0 0 1 0 1.966l-5.558 1.051a2 2 0 0 0-1.594 1.594l-1.051 5.558a1 1 0 0 1-1.966 0l-1.051-5.558a2 2 0 0 0-1.594-1.594l-5.558-1.051a1 1 0 0 1 0-1.966l5.558-1.051a2 2 0 0 0 1.594-1.594zM20 2v4m2-2h-4\"/><circle stroke-width=\"2\" stroke=\"#000000\" r=\"2\" cy=\"20\" cx=\"4\"/>"
        }
    }
}
