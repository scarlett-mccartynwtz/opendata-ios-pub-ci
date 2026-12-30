import Foundation

// MARK: - STUDIO 自适应布局预算（iPhone Duo 内外屏 / iPhone 镜像分屏 / iPad，纯宽高驱动，不依赖 idiom 或方向 API）
//
// 背景（Apple 官方 iPhone Duo 适配指南 + Tech Talk 111461）：
// 1. iPhone Duo 外屏逻辑尺寸约 466×678pt（横屏 678×466），比例约 1.45，比普通 iPhone 宽得多但矮得多；
//    竖屏 size class 仍为 compact/regular，横屏 compact/compact。
// 2. iPhone Duo 内屏逻辑尺寸约 669×951pt（横屏 951×669，右侧状态栏/安全区会再扣几十 pt）；
//    内屏两个方向 horizontalSizeClass 与 verticalSizeClass 均为 regular，且不遵守 App 方向锁定。
// 3. 因此绝不能靠 horizontalSizeClass == .regular 就断定是 iPad 横屏，也不能靠「宽 > 高」把外屏竖屏当普通 iPhone 长条屏排。
// 本文件所有函数只接收可用宽高（Double）与 horizontalRegular，输出布局模式，方便 Core 单测穷举断言：
// - 所有现售普通 iPhone（宽 375/390/393/402/430/440pt）竖屏 100% 命中原有 phonePortrait，布局一字不变；
// - 普通 iPad 横屏（Extraction 可用宽 ≥860）保持原 ipadStackedLandscape；普通 iPhone 大屏横屏保持原 compactPhoneLandscape。
public enum StudioExtractionBenchMode: String, Equatable, Sendable {
    case compactPhoneLandscape    // 原 compactLandscapeBench
    case outerCompactLandscape    // Duo 外屏横屏等矮窄横屏：全宽滑轨紧凑工作台
    case ipadStackedLandscape     // 原 ipadLandscapeBench（曲线在上 + 固定手滑大卡正下方）
    case classicLandscape         // 原 landscapeBench
    case outerCompactPortrait     // Duo 外屏竖屏：一屏紧凑纵向 + 全宽滑轨
    case widePortrait             // Duo 内屏竖屏：曲线弹性高 + 全宽手滑大卡 + 启停紧跟手滑卡
    case phonePortrait            // 原 portraitBench（普通 iPhone / iPad 竖屏全屏原样）
}

public enum StudioAdaptiveLayoutPolicy {

    // MARK: - 萃取工作台路由
    public static func extractionBenchMode(width w: Double, height h: Double, horizontalRegular: Bool) -> StudioExtractionBenchMode {
        guard w > h else {
            // 竖屏或近方屏（w <= h）
            if w >= 560 && w < 730 { return .widePortrait }
            if w >= 445 && w < 560 { return .outerCompactPortrait }
            return .phonePortrait
        }
        // 横屏（w > h）
        if h <= 500 {
            // Duo 外屏横屏扣左 rail 与安全区后宽约 482~570；mini/SE 等窄横屏进入此分支也能获得全宽手滑大卡而非 186pt 窄右栏。
            // 常规大屏 iPhone 横屏内容宽 ≥700，继续走原 compactPhoneLandscape 一字不动。
            if w >= 460 && w < 660 { return .outerCompactLandscape }
            return .compactPhoneLandscape
        }
        if horizontalRegular || w >= 700 {
            // 宽度 700~820 且高度不足 560 的窄横屏退回弹性经典横屏，避免 iPad 大卡纵向挤压
            if h < 560 && w < 820 { return .classicLandscape }
            return .ipadStackedLandscape
        }
        return .classicLandscape
    }

    // MARK: - 首页布局辅助
    /// Duo 外屏竖屏等「宽 ≥450 且矮 ≤660」的矮宽竖屏首页：改用紧凑 Hero + 双锅炉并排 + 紧凑预设一屏呈现。
    /// 普通 iPhone 首页宽度最大 440pt，永远不会命中，保持原 portraitBody。
    public static func homePortraitCompact(width w: Double, height h: Double) -> Bool {
        w >= 450 && w <= h && h <= 660
    }

    /// 横屏紧凑（h ≤ 520）且按原预算会退化成竖排 stacked 时，若可用宽 ≥495，改为「窄 Hero 与双锅炉同行 + 模式/热水 + 底部预设条」，
    /// 避免 180pt 高 Hero 独占首行把双锅炉与预设挤到屏幕外。
    public static func homeCompactLandscapeSideBySide(width w: Double, height h: Double) -> Bool {
        w > h && h <= 520 && w >= 495
    }

    /// 首页紧凑 Hero 在窄列（横屏同行）时的推荐宽度
    public static func homeNarrowHeroWidth(contentW: Double) -> Double {
        min(132.0, max(96.0, contentW * 0.24))
    }
}
