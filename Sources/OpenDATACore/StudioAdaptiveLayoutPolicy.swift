import Foundation

// MARK: - STUDIO 自适应布局预算（iPhone Duo 内外屏 / 镜像分屏 / iPad，纯宽高与安全区驱动，不依赖 idiom 或方向 API）
//
// 依据 Apple iOS 27.1 SDK Duo 实机/模拟器截图几何实测：
// - Duo 外屏竖屏（iOS 27.1 SDK）：右侧竖向系统状态栏占据约 90~96pt 宽（geo.safeAreaInsets.right ≥ 30），
//   App 实际可用宽度约 370pt（与普通窄屏手机宽度接近），可用高度约 480~540pt，比普通 iPhone 矮很多。
// - Duo 外屏横屏：左侧有较大的圆角/摄像头安全区，RootView 宽度约 580~590pt，通过 useRail 走紧凑左 rail 后，
//   工作台可用宽度约 470~490pt、可用高度约 410~445pt。
// - Duo 内屏：逻辑分辨率约 669×951pt（内屏两个方向 size class 均为 regular 且不遵守方向锁定），
//   内屏状态栏主要位于顶部边缘，竖屏工作台可用宽约 669pt、高约 700~760pt（扣 shellStatusBar 与 bottomBar 后）；
//   内屏横屏扣左 rail 后宽约 780pt、高约 630pt（实测 iPad 布局一屏完整呈现无遮挡）。
//
// 普通 iPhone 保护承诺：
// - 普通 iPhone 竖屏 `safeAreaInsets.right == 0` 且宽度 ≤ 440pt，所有新分支均不命中，100% 保持原 portraitBench / portraitBody；
// - 普通 iPhone 横屏工作台可用宽 ≥ 690pt（`w > h` 横屏下 `>= 660` 保持原 compactLandscapeBench）；
// - 普通 iPad 竖屏全屏宽 ≥ 744pt（保持原 portraitBench），横屏保持原 ipadLandscapeBench。
public enum StudioExtractionBenchMode: String, Equatable, Sendable {
    case compactPhoneLandscape    // 原 compactLandscapeBench
    case outerCompactLandscape    // Duo 外屏横屏等窄横屏：上方曲线+右侧启停，下方全宽手滑大卡
    case ipadStackedLandscape     // 原 ipadLandscapeBench（曲线在上 + 固定手滑大卡正下方）
    case classicLandscape         // 原 landscapeBench
    case outerCompactPortrait     // Duo 外屏竖屏：全宽滑轨紧凑纵向一屏（适配含右状态栏后的窄宽）
    case widePortrait             // Duo 内屏竖屏：曲线弹性高 + 全宽手滑大卡 + 启停紧跟卡底
    case phonePortrait            // 原 portraitBench（普通 iPhone / iPad 竖屏原样）
}

public enum StudioAdaptiveLayoutPolicy {

    // MARK: - 萃取工作台路由
    public static func extractionBenchMode(
        width w: Double,
        height h: Double,
        horizontalRegular: Bool,
        rightSafeInset: Double = 0
    ) -> StudioExtractionBenchMode {
        guard w > h else {
            // 竖屏或近方屏（w <= h）
            if w >= 560 && w < 730 { return .widePortrait }
            // Duo 外屏竖屏特征：右侧竖向状态栏安全区 ≥30pt（普通 iPhone 竖屏 rightSafeInset 恒为 0，绝不误伤）
            if rightSafeInset >= 30.0 && h <= 640.0 { return .outerCompactPortrait }
            if w >= 445 && w < 560 && rightSafeInset >= 20.0 { return .outerCompactPortrait }
            return .phonePortrait
        }
        // 横屏（w > h）
        if h <= 500 {
            // Duo 外屏横屏（扣左紧凑 rail 后宽约 470~490pt）与 mini 等窄横屏（含安全区）均给全宽手滑大卡；
            // 常规大屏 iPhone 横屏内容宽 ≥690pt，继续走原 compactPhoneLandscape 不变。
            if w >= 420 && w < 660 { return .outerCompactLandscape }
            return .compactPhoneLandscape
        }
        if horizontalRegular || w >= 700 {
            if h < 560 && w < 820 { return .classicLandscape }
            return .ipadStackedLandscape
        }
        return .classicLandscape
    }

    // MARK: - 首页布局辅助
    /// Duo 外屏竖屏首页：右侧竖向状态栏安全区 ≥30pt 且高度 ≤640 时命中（普通 iPhone 右侧安全区为 0，永不命中）。
    public static func homePortraitCompact(width w: Double, height h: Double, rightSafeInset: Double = 0) -> Bool {
        if rightSafeInset >= 30.0 && h <= 640.0 && w <= h { return true }
        return w >= 450 && w <= h && h <= 660
    }

    /// 首页是否走竖屏骨架：标准 w<=h 走竖屏；Duo 内屏竖屏扣除顶/底 chrome 后可用框约为 669×655（宽略大于高），
    /// 若按 w>h 误判为宽横屏会推入「左大 Hero + 右大锅炉」溢出右侧，故对 560..<730 宽的近方形框强制走竖屏骨架。
    /// 普通 iPhone 宽 ≤440、普通 iPad 竖屏宽 ≥744 均不在 560..<730 区间，100% 不受影响。
    public static func homePreferPortraitLayout(width w: Double, height h: Double) -> Bool {
        if w <= h { return true }
        return w >= 560.0 && w < 680.0 && h >= 600.0
    }

    /// 紧凑横幅 Hero + 双紧凑锅炉并排 + 模式底栏 + 紧凑预设条的专属窗口：
    /// ① Duo 外屏横屏（实测 HomeView 可用宽约 486、高约 376）：440..<520 且 h<=520（普通手机横屏 HomeView 宽 SE 559 / mini 584 / 大屏 ≥616 均不命中）；
    /// ② Duo 内屏横屏过渡框（实测 HomeView 可用宽约 699、高约 570）：w ∈ [600,860) 且 h ∈ (520,700]（普通手机横屏 h≤400 不满足，普通 iPad 横屏 w≥960 不满足）。
    public static func homeCompactLandscapeSideBySide(width w: Double, height h: Double) -> Bool {
        guard w > h else { return false }
        if w >= 440.0 && w < 520.0 && h <= 520.0 { return true }
        if w >= 600.0 && w < 860.0 && h > 520.0 && h <= 700.0 { return true }
        return false
    }

    /// Duo 外屏竖屏右侧竖向导航模式：右侧系统竖向状态栏安全区 ≥50pt（实测约 84pt）且视口为竖屏且高度 ≥560。
    /// 命中后底部横向 tab 栏移除、主内容直通底部，主导航以液态玻璃胶囊形式放入右侧状态栏下方空白带。
    /// 普通 iPhone 竖屏 rightSafeInset == 0、Duo 内屏竖屏 rightSafeInset == 0，均不会命中。
    public static func shouldUseTrailingSideNav(width w: Double, height h: Double, rightSafeInset: Double) -> Bool {
        return rightSafeInset >= 50.0 && w < h && h >= 560.0
    }

    /// 首页紧凑 Hero 在窄列时的推荐宽度
    public static func homeNarrowHeroWidth(contentW: Double) -> Double {
        min(132.0, max(96.0, contentW * 0.24))
    }
}
