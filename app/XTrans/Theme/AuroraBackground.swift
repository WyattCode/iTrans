import SwiftUI

/// 极光背景：三团柔和的彩色光斑叠在底色上（设计稿 --bgfx）。
/// 夜间光斑更浓，白天只有 28% 强度，保证直接落在上面的文字对比度 ≥ 7:1。
struct AuroraBackground: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if BodyCount.noAurora {
            Theme.bg.ignoresSafeArea()
        } else if DuoLayout.isDuoInner(DuoLayout.currentWindowSize) {
            // 所有屏内页面都取同一个窗口坐标的底图。不能按每张卡片 / 安全区重新计算光斑。
            GeometryReader { geo in
                let window = DuoLayout.currentWindowSize
                let frame = geo.frame(in: .global)
                aurora
                    .frame(width: window.width, height: window.height)
                    .offset(x: -frame.minX, y: -frame.minY)
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                    .clipped()
            }
            .ignoresSafeArea()
            .dismissKeyboardOnTap()
        } else {
            aurora.ignoresSafeArea().dismissKeyboardOnTap()
        }
    }

    private var aurora: some View {
        Self.layers(scheme, plain: reduceTransparency)
            // 三个椭圆渐变整体渲染成一张位图再合成：页面切换 / 推入时底下叠着好几层极光，每层都是三次渐变绘制，改成一张贴图后开销小得多
            .drawingGroup()
    }

    private static func layers(_ scheme: ColorScheme, plain: Bool, base: Color = Theme.bg) -> some View {
        ZStack {
            base
            if !plain {
                spot(scheme == .dark ? Color(hex: 0x7C5CFF, alpha: 0.42) : Color(hex: 0xBEAAFF, alpha: 0.28),
                     center: UnitPoint(x: 0.10, y: 0.04), radius: 0.62)
                spot(scheme == .dark ? Color(hex: 0x22D3EE, alpha: 0.28) : Color(hex: 0x78D7FF, alpha: 0.28),
                     center: UnitPoint(x: 0.94, y: 0.26), radius: 0.56)
                spot(scheme == .dark ? Color(hex: 0xFF5FA2, alpha: 0.34) : Color(hex: 0xFFAACD, alpha: 0.28),
                     center: UnitPoint(x: 0.26, y: 0.98), radius: 0.70)
            }
        }
    }

    @MainActor private static var fills: [String: ImagePaint] = [:]

    /// 整张底图做成能直接当填充用的样式（一张 `size` 大小的图，从左上角铺）。
    /// 系统弹层自己的底用它（`presentationBackground`）：弹层变高变矮时，里面的内容是一下子换成新高度的，
    /// 底图要是跟着内容走，从整屏落回半屏的那 0.2 秒下半截就露出系统的灰底；画在弹层自己身上就一直是完整的一张
    @MainActor
    static func fill(_ scheme: ColorScheme, plain: Bool, size: CGSize) -> AnyShapeStyle {
        guard size.width >= 1, size.height >= 1, !BodyCount.noAurora else { return AnyShapeStyle(Theme.bg) }
        let key = "\(scheme == .dark ? "d" : "l")\(plain ? "p" : "")-\(Int(size.width))x\(Int(size.height))"
        if let hit = fills[key] { return AnyShapeStyle(hit) }
        // 出图时没有界面环境：底色按这一档深浅先定下来
        let base = Color(uiColor: UIColor(Theme.bg).resolvedColor(with: UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)))
        let renderer = ImageRenderer(content: layers(scheme, plain: plain, base: base).frame(width: size.width, height: size.height))
        renderer.scale = 1          // 全是柔和的渐变，1 倍就够
        guard let image = renderer.uiImage else { return AnyShapeStyle(Theme.bg) }
        let paint = ImagePaint(image: Image(uiImage: image))
        if fills.count > 8 { fills.removeAll() }
        fills[key] = paint
        return AnyShapeStyle(paint)
    }

    private static func spot(_ color: Color, center: UnitPoint, radius: CGFloat) -> some View {
        EllipticalGradient(
            colors: [color, color.opacity(0)],
            center: center,
            startRadiusFraction: 0,
            endRadiusFraction: radius
        )
    }
}

/// 系统弹层自己铺底，切换半屏和整屏时不会露出底下的灰色。
struct SheetAurora: ViewModifier {
    let on: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var windowSize = DuoLayout.currentWindowSize

    func body(content: Content) -> some View {
        if on {
            content
                .presentationBackground(AuroraBackground.fill(colorScheme, plain: reduceTransparency, size: windowSize))
                .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
                    // 转屏后重新读取完整窗口，避免横屏的短底图在竖屏里重复平铺。
                    // 仅弹层高度或键盘变化时沿用原图。
                    let size = DuoLayout.currentWindowSize
                    if size.width > 0, size.height > 0, size != windowSize { windowSize = size }
                }
        } else {
            content
        }
    }
}
