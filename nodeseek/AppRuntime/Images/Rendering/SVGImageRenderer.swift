//
//  SVGImageRenderer.swift
//  nodeseek
//
//  Created by Codex on 2026/5/6.
//

import SVGKit
import UIKit

enum SVGImageRenderer {
    #if DEBUG
    /// 只给测试用：观察光栅化到底跑在哪个线程上。
    static var renderThreadObserver: ((Bool) -> Void)?
    #endif

    static func image(from data: Data, size: CGSize) -> UIImage? {
        withSVGImage(from: data) { svgImage in
            svgImage.size = size
            return svgImage.uiImage
        }
    }

    static func imageSize(from data: Data, fallbackSize: CGSize, maxPixelSide: CGFloat) -> CGSize? {
        withSVGImage(from: data) { svgImage in
            let sourceSize = svgImage.hasSize() ? svgImage.size : fallbackSize
            return normalizedSize(sourceSize, fallbackSize: fallbackSize, maxPixelSide: maxPixelSide)
        }
    }

    /// 一次解析同时定尺寸并光栅化。此前详情图路径先 `imageSize` 再 `image`，
    /// 同一份数据要被规范化（多道正则）加 SVGKit 解析整整两遍，报告类大图
    /// 一遍就是几十毫秒；且两遍都在同一条串行队列上，后面的头像跟着堵。
    static func sizedImage(
        from data: Data,
        fallbackSize: CGSize,
        maxPixelSide: CGFloat,
        maxPixelSize: Int?
    ) -> UIImage? {
        withSVGImage(from: data) { svgImage in
            let sourceSize = svgImage.hasSize() ? svgImage.size : fallbackSize
            var size = normalizedSize(sourceSize, fallbackSize: fallbackSize, maxPixelSide: maxPixelSide)
            if let maxPixelSize, maxPixelSize > 0 {
                let maxSide = max(size.width, size.height)
                if maxSide > CGFloat(maxPixelSize) {
                    let scale = CGFloat(maxPixelSize) / maxSide
                    size = CGSize(width: size.width * scale, height: size.height * scale)
                }
            }
            svgImage.size = size
            return svgImage.uiImage
        }
    }

    /// SVGKit 的解析/光栅化不是线程安全的（内部有共享缓存和 CALayer 树），
    /// 但没有任何证据要求它跑在主线程上。
    ///
    /// 之前这里把非主线程的调用一律 `DispatchQueue.main.sync` 弹回主线程，
    /// 等于"异步解码"是假的：头像、贴纸、表情图标在后台线程解码时，
    /// 真正干活的是主线程，滚动列表里每个未缓存的 SVG 都要在主线程排一次队 ——
    /// 这就是掉帧的来源。
    ///
    /// 换成一条专用串行队列：并发照样被收成一个（SVGKit 的线程隐患仍然碰不到），
    /// 但主线程不再被借走。
    private static let renderQueue = DispatchQueue(
        label: "com.zeu1s.nodeseek.svg-render",
        qos: .userInitiated
    )

    private static func withSVGImage<Result>(
        from data: Data,
        _ body: @escaping (SVGKImage) -> Result?
    ) -> Result? {
        renderQueue.sync {
            #if DEBUG
            renderThreadObserver?(Thread.isMainThread)
            #endif
            guard let svgImage = SVGKImage(data: SVGImageNormalizer.normalizedData(from: data)) else {
                return nil
            }
            return body(svgImage)
        }
    }

    private static func normalizedSize(
        _ size: CGSize,
        fallbackSize: CGSize,
        maxPixelSide: CGFloat
    ) -> CGSize {
        let sourceWidth = size.width.isFinite && size.width > 0 ? size.width : fallbackSize.width
        let sourceHeight = size.height.isFinite && size.height > 0 ? size.height : fallbackSize.height

        guard max(sourceWidth, sourceHeight) > maxPixelSide else {
            return CGSize(width: sourceWidth, height: sourceHeight)
        }

        let scale = maxPixelSide / max(sourceWidth, sourceHeight)
        return CGSize(width: sourceWidth * scale, height: sourceHeight * scale)
    }
}

enum SVGImageNormalizer {
    static func normalizedData(from data: Data) -> Data {
        guard var svgText = String(data: data, encoding: .utf8) else {
            return data
        }

        svgText = removingUnsupportedPatterns(in: svgText)
        svgText = replacingRGBAColors(in: svgText)
        svgText = replacingTemplateNumericExpressions(in: svgText)
        svgText = replacingQuotedCSSLengths(in: svgText)
        svgText = removingTerminalReportHighlightBlocks(in: svgText)
        svgText = normalizingReportCanvas(in: svgText)
        svgText = replacingFontRelativeLengths(in: svgText)

        return Data(svgText.utf8)
    }

    private static func removingUnsupportedPatterns(in svgText: String) -> String {
        var normalizedText = svgText
        let fullRange = NSRange(normalizedText.startIndex ..< normalizedText.endIndex, in: normalizedText)
        let matches = patternElementRegex.matches(in: normalizedText, options: [], range: fullRange)
        var patternIDs: [String] = []

        for match in matches.reversed() {
            if let idRange = Range(match.range(at: 1), in: normalizedText) {
                patternIDs.append(String(normalizedText[idRange]))
            }
            if let replaceRange = Range(match.range, in: normalizedText) {
                normalizedText.removeSubrange(replaceRange)
            }
        }

        for patternID in patternIDs {
            normalizedText = replacingPaintServerReferences(
                in: normalizedText,
                id: patternID,
                attribute: "fill"
            )
            normalizedText = replacingPaintServerReferences(
                in: normalizedText,
                id: patternID,
                attribute: "stroke"
            )
        }

        return normalizedText
    }

    private static func replacingPaintServerReferences(
        in svgText: String,
        id: String,
        attribute: String
    ) -> String {
        let escapedAttribute = NSRegularExpression.escapedPattern(for: attribute)
        let escapedPaintServer = NSRegularExpression.escapedPattern(for: "url(#\(id))")
        let pattern = #"\b"# + escapedAttribute + #"\s*=\s*(["'])"# + escapedPaintServer + #"\1"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return svgText
        }
        let fullRange = NSRange(svgText.startIndex ..< svgText.endIndex, in: svgText)
        return regex.stringByReplacingMatches(
            in: svgText,
            options: [],
            range: fullRange,
            withTemplate: "\(attribute)=\"none\""
        )
    }

    private static func replacingRGBAColors(in svgText: String) -> String {
        var normalizedText = svgText
        let fullRange = NSRange(normalizedText.startIndex ..< normalizedText.endIndex, in: normalizedText)
        let matches = rgbaAttributeRegex.matches(in: normalizedText, options: [], range: fullRange)

        for match in matches.reversed() {
            guard let attributeRange = Range(match.range(at: 1), in: normalizedText),
                  let quoteRange = Range(match.range(at: 2), in: normalizedText),
                  let redRange = Range(match.range(at: 3), in: normalizedText),
                  let greenRange = Range(match.range(at: 4), in: normalizedText),
                  let blueRange = Range(match.range(at: 5), in: normalizedText),
                  let alphaRange = Range(match.range(at: 6), in: normalizedText),
                  let replaceRange = Range(match.range, in: normalizedText),
                  let red = Double(normalizedText[redRange]),
                  let green = Double(normalizedText[greenRange]),
                  let blue = Double(normalizedText[blueRange]),
                  let alpha = Double(normalizedText[alphaRange])
            else {
                continue
            }

            let attribute = String(normalizedText[attributeRange])
            let quote = String(normalizedText[quoteRange])
            let replacement = replacementColorAttribute(
                name: attribute,
                quote: quote,
                red: red,
                green: green,
                blue: blue,
                alpha: alpha
            )
            normalizedText.replaceSubrange(replaceRange, with: replacement)
        }

        return normalizedText
    }

    private static func replacementColorAttribute(
        name: String,
        quote: String,
        red: Double,
        green: Double,
        blue: Double,
        alpha: Double
    ) -> String {
        let opacityAttribute: String
        switch name.lowercased() {
        case "stroke":
            opacityAttribute = "stroke-opacity"
        case "stop-color":
            opacityAttribute = "stop-opacity"
        default:
            opacityAttribute = "fill-opacity"
        }

        return "\(name)=\(quote)rgb(\(clampedColorComponent(red)),\(clampedColorComponent(green)),\(clampedColorComponent(blue)))\(quote) \(opacityAttribute)=\(quote)\(numberString(clampedAlpha(alpha)))\(quote)"
    }

    /// 终端报告类 SVG 的两处几何修正。只认"根画布用 ch/em 声明"这种形状，
    /// 也就是 IPQuality / CheckPlace 那类终端截图转出来的图；px 画布说明作者自己算过，不动。
    ///
    /// 1. 画布宽度是生成器按列数写死的（`width="74ch"`），但正文行有可能比画布还宽。
    ///    浏览器让那一行溢出显示，SVGKit 是直接裁掉 —— 对应"报告图右边不完整"。
    ///    这里只放大、绝不缩小，画布本来就够宽时是空操作。
    /// 2. 把 `width="100%"` / `height="100%"` 换成显式尺寸。这类 SVG 根节点没有 viewBox，
    ///    百分比要靠它来解析；换成显式值就不再依赖 SVGKit 对百分比的支持，
    ///    那块铺满画布的黑色底矩形至少不会因为解不出来而没画（"报告图白底"）。
    ///    两处都需要真机看一张真实报告图来确认，代码层面只能保证不会更差。
    private static func normalizingReportCanvas(in svgText: String) -> String {
        guard let rootWidth = rootFontRelativeAttribute(named: "width", in: svgText),
              let rootHeight = rootFontRelativeAttribute(named: "height", in: svgText) else {
            return svgText
        }

        var columns = rootWidth.value
        if rootWidth.unit == "ch" {
            let widest = widestReportLine(in: svgText)
            if Double(widest) > columns {
                columns = Double(widest) + 1
            }
        }

        var normalizedText = svgText
        if columns != rootWidth.value {
            normalizedText = normalizedText.replacingOccurrences(
                of: "width=\"\(rootWidth.literal)\"",
                with: "width=\"\(numberString(columns))\(rootWidth.unit)\""
            )
        }
        normalizedText = normalizedText.replacingOccurrences(
            of: #"width="100%""#,
            with: "width=\"\(numberString(columns))\(rootWidth.unit)\""
        )
        normalizedText = normalizedText.replacingOccurrences(
            of: #"height="100%""#,
            with: "height=\"\(rootHeight.literal)\""
        )
        return normalizedText
    }

    /// 从根 `<svg>` 开标签里取一个字体相对长度（`74ch`、`47em`）。
    /// 只看根标签那一段，避免把子元素的 width 当成画布。
    private static func rootFontRelativeAttribute(
        named name: String,
        in svgText: String
    ) -> (literal: String, value: Double, unit: String)? {
        guard let tagRange = svgText.range(of: #"<svg\b[^>]*>"#, options: [.regularExpression, .caseInsensitive]) else {
            return nil
        }
        let tag = String(svgText[tagRange])
        let pattern = #"\b\#(name)\s*=\s*"([0-9.]+)(ch|em)""#
        guard let match = tag.range(
            of: pattern,
            options: [.regularExpression, .caseInsensitive]
        ) else {
            return nil
        }
        let text = String(tag[match])
        guard let quote = text.firstIndex(of: "\""),
              let closing = text.lastIndex(of: "\""),
              quote < closing else { return nil }
        let literal = String(text[text.index(after: quote) ..< closing])   // "74ch"
        guard literal.count > 2 else { return nil }
        let unit = String(literal.suffix(2)).lowercased()
        guard let value = Double(literal.dropLast(2)) else { return nil }
        return (literal, value, unit)
    }

    /// 报告正文最长那一行有多少个字符：把每个 `<text>` 里的标签剥掉再数。
    private static func widestReportLine(in svgText: String) -> Int {
        let fullRange = NSRange(svgText.startIndex ..< svgText.endIndex, in: svgText)
        var widest = 0
        for match in reportTextBlockRegex.matches(in: svgText, options: [], range: fullRange) {
            guard let bodyRange = Range(match.range(at: 1), in: svgText) else { continue }
            let body = String(svgText[bodyRange])
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&amp;", with: "&")
            widest = max(widest, body.count)
        }
        return widest
    }

    private static func replacingFontRelativeLengths(in svgText: String) -> String {
        var normalizedText = svgText
        let fontSize = baseFontSize(in: normalizedText)
        let chWidth = fontSize * 0.6
        let fullRange = NSRange(normalizedText.startIndex ..< normalizedText.endIndex, in: normalizedText)
        let matches = fontRelativeLengthRegex.matches(in: normalizedText, options: [], range: fullRange)

        for match in matches.reversed() {
            guard let valueRange = Range(match.range(at: 1), in: normalizedText),
                  let unitRange = Range(match.range(at: 2), in: normalizedText),
                  let value = Double(normalizedText[valueRange]),
                  let replaceRange = Range(match.range, in: normalizedText)
            else {
                continue
            }

            let factor = normalizedText[unitRange].lowercased() == "ch" ? chWidth : fontSize
            normalizedText.replaceSubrange(replaceRange, with: "\(numberString(value * factor))px")
        }

        return normalizedText
    }

    /// NodeQuality 终端报告的彩色块按字符宽度定位。移除这些装饰块后，
    /// 即使不同系统字体的字符宽度略有差异，正文也不会显得错位。
    private static func removingTerminalReportHighlightBlocks(in svgText: String) -> String {
        guard svgText.contains("<g class=\"bg\"") || svgText.contains("<g class='bg'") else {
            return svgText
        }
        let fullRange = NSRange(svgText.startIndex ..< svgText.endIndex, in: svgText)
        return terminalReportBackgroundGroupRegex.stringByReplacingMatches(
            in: svgText,
            options: [],
            range: fullRange,
            withTemplate: ""
        )
    }

    private static func clampedColorComponent(_ value: Double) -> Int {
        Int(min(max(value.rounded(), 0), 255))
    }

    private static func clampedAlpha(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }

    private static func replacingTemplateNumericExpressions(in svgText: String) -> String {
        var normalizedText = svgText
        let fullRange = NSRange(normalizedText.startIndex ..< normalizedText.endIndex, in: normalizedText)
        let matches = templateNumericExpressionRegex.matches(in: normalizedText, options: [], range: fullRange)

        for match in matches.reversed() {
            guard let lhsRange = Range(match.range(at: 1), in: normalizedText),
                  let operatorRange = Range(match.range(at: 2), in: normalizedText),
                  let rhsRange = Range(match.range(at: 3), in: normalizedText),
                  let replaceRange = Range(match.range, in: normalizedText),
                  let lhs = Double(normalizedText[lhsRange]),
                  let rhs = Double(normalizedText[rhsRange])
            else {
                continue
            }

            let value: Double?
            switch normalizedText[operatorRange] {
            case "+":
                value = lhs + rhs
            case "-":
                value = lhs - rhs
            case "*":
                value = lhs * rhs
            case "/":
                value = rhs == 0 ? nil : lhs / rhs
            default:
                value = nil
            }

            guard let value, value.isFinite else { continue }
            normalizedText.replaceSubrange(replaceRange, with: numberString(value))
        }

        return normalizedText
    }

    private static func replacingQuotedCSSLengths(in svgText: String) -> String {
        var normalizedText = svgText
        let fullRange = NSRange(normalizedText.startIndex ..< normalizedText.endIndex, in: normalizedText)
        let matches = quotedCSSLengthRegex.matches(in: normalizedText, options: [], range: fullRange)

        for match in matches.reversed() {
            guard let prefixRange = Range(match.range(at: 1), in: normalizedText),
                  let valueRange = Range(match.range(at: 2), in: normalizedText),
                  let replaceRange = Range(match.range, in: normalizedText)
            else {
                continue
            }
            normalizedText.replaceSubrange(
                replaceRange,
                with: "\(normalizedText[prefixRange])\(normalizedText[valueRange])"
            )
        }

        return normalizedText
    }

    private static func baseFontSize(in svgText: String) -> Double {
        let fullRange = NSRange(svgText.startIndex ..< svgText.endIndex, in: svgText)
        guard let match = fontSizeRegex.firstMatch(in: svgText, options: [], range: fullRange),
              let valueRange = Range(match.range(at: 1), in: svgText),
              let fontSize = Double(svgText[valueRange]),
              fontSize.isFinite,
              fontSize > 0
        else {
            return 14
        }
        return fontSize
    }

    private static func numberString(_ value: Double) -> String {
        let rounded = (value * 1000).rounded() / 1000
        if rounded.rounded() == rounded {
            return String(Int(rounded))
        }
        return String(rounded)
    }

    private static let fontRelativeLengthRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z])(-?\d+(?:\.\d+)?)(ch|em)\b"#,
        options: [.caseInsensitive]
    )

    private static let fontSizeRegex = try! NSRegularExpression(
        pattern: #"font-size\s*:\s*(\d+(?:\.\d+)?)px\b"#,
        options: [.caseInsensitive]
    )

    private static let templateNumericExpressionRegex = try! NSRegularExpression(
        pattern: #"\{\s*(-?\d+(?:\.\d+)?)\s*([+\-*/])\s*(-?\d+(?:\.\d+)?)\s*\}"#,
        options: []
    )

    private static let quotedCSSLengthRegex = try! NSRegularExpression(
        pattern: #"(:\s*)"(-?\d+(?:\.\d+)?(?:px|pt|em|ch|%)?)""#,
        options: [.caseInsensitive]
    )

    private static let patternElementRegex = try! NSRegularExpression(
        pattern: #"<pattern\b[^>]*\bid\s*=\s*['"]([^'"]+)['"][^>]*>[\s\S]*?</pattern>"#,
        options: [.caseInsensitive]
    )

    private static let rgbaAttributeRegex = try! NSRegularExpression(
        pattern: #"\b(fill|stroke|stop-color)\s*=\s*(["'])rgba\(\s*(\d+(?:\.\d+)?)\s*,\s*(\d+(?:\.\d+)?)\s*,\s*(\d+(?:\.\d+)?)\s*,\s*(\d?(?:\.\d+)?)\s*\)\2"#,
        options: [.caseInsensitive]
    )

    private static let terminalReportBackgroundGroupRegex = try! NSRegularExpression(
        pattern: #"<g\b[^>]*\bclass\s*=\s*([\"'])\s*bg\s*\1[^>]*>[\s\S]*?</g>"#,
        options: [.caseInsensitive]
    )

    /// 终端报告里的一行文字：`<text ...>…<tspan>a</tspan><tspan>b</tspan>…</text>`。
    private static let reportTextBlockRegex = try! NSRegularExpression(
        pattern: #"<text\b[^>]*>([\s\S]*?)</text>"#,
        options: [.caseInsensitive]
    )
}
