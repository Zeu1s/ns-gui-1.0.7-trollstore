//
//  CommentEditAutomationScript.swift
//  nodeseek
//

import Foundation

/// 编辑自己楼层的站点接口：POST /api/content/edit-comment。
/// 在页面上下文里发同源 fetch，Origin、cookie 由 WebKit 自己带上，
/// 与站内编辑器（markdownEditor bundle）的请求形状一致。
enum CommentEditAutomationScript {
    static let source = """
    return await new Promise(async (resolve) => {
      let resolved = false;
      let timer = null;

      const finish = (payload) => {
        if (resolved) return;
        resolved = true;
        if (timer) window.clearTimeout(timer);
        resolve(payload);
      };

      const readMessage = (body) => {
        try {
          const json = JSON.parse(body || "{}");
          return json.message || json.msg || json.error || null;
        } catch (_) {
          return null;
        }
      };

      try {
        timer = window.setTimeout(() => {
          finish({ ok: false, reason: "submit_timeout" });
        }, timeoutMs);

        const response = await window.fetch("/api/content/edit-comment", {
          method: "POST",
          credentials: "include",
          headers: {
            "Accept": "application/json",
            "Content-Type": "application/json",
            "csrf-token": csrfToken
          },
          body: JSON.stringify({
            content,
            mode: "edit-comment",
            commentId: commentID
          })
        });

        const body = await response.text();
        let success = null;
        try {
          success = JSON.parse(body || "{}").success;
        } catch (_) {}
        const ok = response.status >= 200 && response.status < 300 && success !== false;

        finish({
          ok,
          statusCode: response.status,
          message: readMessage(body),
          reason: ok ? "submitted" : "server_error",
          body
        });
      } catch (error) {
        finish({
          ok: false,
          reason: "network_error",
          message: String(error && error.message ? error.message : error)
        });
      }
    });
    """
}
