//
//  PostDetailViewController+FloatingDock.swift
//  nodeseek
//

import UIKit

/// 悬浮块「靠边收纳」。
///
/// 为什么不能用拖拽拉出：这台手机越狱装了左滑返回，所有横向手势都会被系统边缘手势吃掉，
/// 所以弹出只能用**点击**，热区就是停靠时露在外面的那一条（连同卡片左沿）。
///
/// 规则（和给他审查的动效稿一致）：
/// - 默认停靠：整块只留 24pt 在屏内，透明度恒定 0.12，滑动也不会变亮；
/// - 点一下 → 整块一次弹出（一段 0.28 秒位移），同时淡到全不透明；
/// - 弹出后有任何动作（滚动、点回顶部、点回帖、点赞/鸡腿/反对、回复/引用/编辑、挪位置）→ 立刻收回；
/// - 完全没操作 → 蓝条从上往下抽干（5 秒），抽干即收回。
///
/// 收纳用 `center` 而不是 `transform`：`viewDidLayoutSubviews` 每帧都会调
/// `syncFrame(with:)` 重算 frame，非单位 transform 下两者会互相错位。
extension PostDetailViewController {
    /// 贴边（未收纳）时的中心 x，收纳/弹出都以它为基准。
    /// 吸附在右边时用锚点的中点（`syncFrame` 就是按它算的）；吸附在左边时贴 x=0。
    private var floatingFlushCenterX: CGFloat? {
        guard let superview = floatingReplyButtonContainer.superview,
              superview.bounds.width >= Layout.floatingActionWidth else {
            return nil
        }
        guard floatingAdsorbedEdge != .left else {
            return Layout.floatingActionWidth / 2
        }
        let anchorFrame = replyButtonAnchorView.frame
        guard anchorFrame.width > 0 else { return nil }
        return anchorFrame.midX
    }

    /// 停靠态往外推到只剩 `floatingDockPeekWidth`；弹出态回到贴边位置。
    /// 两个状态都要显式赋值：`syncFrame` 只在布局帧跑，点一下不会触发它。
    private var floatingDockTargetCenterX: CGFloat? {
        guard let flush = floatingFlushCenterX else { return nil }
        guard isFloatingDocked else { return flush }
        let offset = Layout.floatingActionWidth - floatingDockPeekWidth
        return floatingAdsorbedEdge == .left ? flush - offset : flush + offset
    }

    /// 停靠态恒定 0.12（滑动和静止同一档），只有弹出态全不透明。
    private var floatingPanelAlpha: CGFloat {
        isFloatingDocked ? floatingControlsIdleAlpha : floatingDockedActiveAlpha
    }

    func applyFloatingDockState(animated: Bool) {
        // 蓝条压在卡片自己的左沿上（不往外探），这样它和露出的那 24pt 全都在
        // 容器边界内，点得到；探出去 2pt 的话那两条正好落在 hitTest 之外。
        floatingDockGripLeadingConstraint?.constant = floatingAdsorbedEdge == .left
            ? Layout.floatingActionWidth - 2
            : 0
        // 停靠时按键先让位给"点一下弹出"，否则点热区会顺手把回帖发出去。
        floatingReplyPanel.isUserInteractionEnabled = isFloatingDocked == false
        floatingDockTapRecognizer.isEnabled = isFloatingDocked

        if isFloatingDocked {
            cancelFloatingDockIdleTimer()
        } else if floatingDockIdleWorkItem == nil {
            // 这个方法每帧布局都会跑：已经有抽干进度在走就别重启，否则永远抽不完。
            scheduleFloatingDockIdleTimer()
        }

        // 还没挂到 view 上（init 阶段）时 superview 为空，等第一次布局再挪。
        guard let centerX = floatingDockTargetCenterX else { return }
        let target = CGPoint(x: centerX, y: floatingReplyButtonContainer.center.y)
        let panelAlpha = floatingPanelAlpha
        guard animated else {
            floatingReplyButtonContainer.center = target
            floatingReplyPanel.alpha = panelAlpha
            return
        }
        // 弹出/收回都只跑一段位移，透明度跟着同一段走，别晚一帧才变。
        UIView.animate(
            withDuration: 0.28,
            delay: 0,
            options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState],
            animations: {
                self.floatingReplyButtonContainer.center = target
                self.floatingReplyPanel.alpha = panelAlpha
            }
        )
    }

    func dockFloatingControls(reason: String) {
        guard isFloatingDocked == false else { return }
        AppLog.info(.postDetail, "PostDetail 悬浮块收回: reason=\(reason), 露出=\(Int(floatingDockPeekWidth))pt")
        isFloatingDocked = true
        applyFloatingDockState(animated: true)
    }

    func undockFloatingControls(reason: String) {
        guard isFloatingDocked else { return }
        AppLog.info(.postDetail, "PostDetail 悬浮块弹出: reason=\(reason), 露出=\(Int(floatingDockPeekWidth))pt, 空闲=\(Int(floatingDockIdleDelay))s")
        isFloatingDocked = false
        applyFloatingDockState(animated: true)
    }

    /// 停靠态下点露出的那一条（蓝条左沿 → 屏幕右边缘，整块高度）。
    @objc func floatingDockTapped() {
        undockFloatingControls(reason: "点停靠热区")
    }

    /// 「有任何动作就立刻收回」的统一入口。
    func noteFloatingUserAction(_ reason: String) {
        dockFloatingControls(reason: reason)
    }

    /// 蓝条同时是倒计时进度：弹出后从满高往下抽干，抽干即收回。
    ///
    /// 抽干用 `transform` 而不是约束常量：约束的动画在 `constraint.constant` 上
    /// 拿不到也停不掉（145/146 真机就是这个毛病 —— 收回之后蓝条反而变长，
    /// 然后继续往 0 缩），而 layer 上的动画可以一句 `removeAllAnimations` 掐干净。
    func scheduleFloatingDockIdleTimer() {
        cancelFloatingDockIdleTimer()
        guard floatingDockIdleDelay > 0 else { return }
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.isFloatingDocked == false else { return }
            self.dockFloatingControls(reason: "空闲 \(Int(self.floatingDockIdleDelay)) 秒")
        }
        floatingDockIdleWorkItem = workItem
        UIView.animate(
            withDuration: floatingDockIdleDelay,
            delay: 0,
            options: [.curveLinear, .allowUserInteraction]
        ) {
            self.floatingDockGripView.transform = CGAffineTransform(scaleX: 1, y: 0.001)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + floatingDockIdleDelay, execute: workItem)
    }

    /// 立刻把蓝条恢复成满高，并且掐掉还在跑的抽干动画。
    func restoreFloatingDockGripHeight() {
        floatingDockGripView.layer.removeAllAnimations()
        floatingDockGripView.transform = .identity
    }

    func cancelFloatingDockIdleTimer() {
        floatingDockIdleWorkItem?.cancel()
        floatingDockIdleWorkItem = nil
        restoreFloatingDockGripHeight()
    }
}
