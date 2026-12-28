//
//  WeakWKScriptMessageHandler.swift
//  nodeseek
//

import Foundation
import WebKit

/// 弱引用转发 `WKScriptMessageHandler` 的包装。
///
/// `WKUserContentController.add(_:name:)` 会强引用 handler。若把持有
/// WebView 的控制器或 Cell 直接传进去，就会形成
/// 持有者 -> WebView -> 配置 -> userContentController -> 持有者 的循环，
/// 两边都无法释放，`deinit` 里的移除逻辑也永远执行不到。
/// 包装本身被 userContentController 强引用，但只弱引用真正的处理者，
/// 消息到达时再转发过去；处理者释放后消息静默丢弃。
///
/// 命名特意与图床授权页文件内的私有 `WeakScriptMessageHandler` 区分，
/// 避免同模块内重名或引用歧义；那处实现保持不动。
final class WeakWKScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var delegate: WKScriptMessageHandler?

    init(delegate: WKScriptMessageHandler) {
        self.delegate = delegate
        super.init()
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}
