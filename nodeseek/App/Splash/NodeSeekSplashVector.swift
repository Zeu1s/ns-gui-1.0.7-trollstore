//
//  NodeSeekSplashVector.swift
//  nodeseek
//

import UIKit

/// 启动动画的品牌色。旧描边路径（N/S 字形描边揭示）已下线，
/// 现行品牌图层动画只用背景色与字标色。
enum NodeSeekSplashVector {
    static func backgroundColor(for traitCollection: UITraitCollection) -> UIColor {
        traitCollection.userInterfaceStyle == .dark ? .black : .white
    }

    static func wordmarkColor(for traitCollection: UITraitCollection) -> UIColor {
        if traitCollection.userInterfaceStyle == .dark {
            return .white
        }
        return UIColor(red: 0x1A / 255.0, green: 0x1F / 255.0, blue: 0x24 / 255.0, alpha: 1)
    }
}
