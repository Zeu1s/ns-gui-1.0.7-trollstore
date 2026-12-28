//
//  ComposerLinkNormalizer.swift
//  nodeseek
//

import Foundation

/// 把用户手输的地址整理成可以提交的链接。
///
/// 之前这里直接 `URL(string:)?.scheme` 判空，用户输入 `nodeseek.com/post-1-1`
/// 这种不带协议的地址会被判成非法、点了"插入"什么都不发生 ——
/// 看起来就是"链接功能坏了"。这里补上协议、容忍常见写法，只在真的不成地址时才拒绝。
enum ComposerLinkNormalizer {
    /// 把 `nodeseek.com/x`、`www.a.com`、`//a.com`、`https://a.com` 统一成带协议的绝对地址。
    /// 返回 nil 表示确实不是 http/https 地址。
    static func destination(from raw: String) -> String? {
        var candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard candidate.isEmpty == false else { return nil }

        // 从整段粘贴里抠出地址：`[文字](地址)`、`<地址>`、`地址（备注）` 都取第一段像地址的。
        if let extracted = extractURL(from: candidate) {
            candidate = extracted
        }

        if candidate.hasPrefix("//") {
            candidate = "https:" + candidate
        } else if candidate.lowercased().hasPrefix("http://") == false,
                  candidate.lowercased().hasPrefix("https://") == false {
            candidate = "https://" + candidate
        }

        // 地址里带中文或空格时，URLComponents 会直接判非法，先做一次百分号编码。
        let encoded = candidate.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? candidate
        guard let components = URLComponents(string: encoded),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              host.isEmpty == false,
              host.contains(".") || host.lowercased() == "localhost"
        else { return nil }

        return candidate
    }

    /// 输入框里如果粘进来的是 `[文字](地址)` 或 `<地址>`，把地址和文字分别取出来。
    static func splitPastedLink(_ raw: String) -> (label: String, url: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let open = trimmed.firstIndex(of: "["),
              let close = trimmed.firstIndex(of: "]"),
              open < close
        else { return nil }

        let label = String(trimmed[trimmed.index(after: open) ..< close])
        let rest = trimmed[trimmed.index(after: close)...]
        guard rest.hasPrefix("("), rest.hasSuffix(")") else { return nil }
        let url = String(rest.dropFirst().dropLast())
        guard url.isEmpty == false else { return nil }
        return (label, url)
    }

    /// 选中/粘贴的内容本身像一个地址（而不是要显示的文字）。
    static func looksLikeURL(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false, trimmed.contains(where: \.isWhitespace) == false else { return false }
        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            return true
        }
        return destination(from: trimmed) != nil && trimmed.contains(".")
    }

    private static func extractURL(from text: String) -> String? {
        guard let range = text.range(of: #"https?://[^\s)\]]+"#, options: .regularExpression) else {
            return nil
        }
        return String(text[range])
    }
}
