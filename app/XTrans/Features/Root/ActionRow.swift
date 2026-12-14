import SwiftUI
import UIKit

/// 一次只有一行展开。划动只露出操作，必须再点按钮才能执行。
struct RowReveal: Equatable {
    enum Side { case leading, trailing }
    let id: UUID
    let side: Side

    /// 反向划先收起；触发区域固定，不随手指把整行划出屏幕。
    static func target(start: Side?, distance: CGFloat, velocity: CGFloat) -> Side? {
        let travel = distance + max(-16, min(16, velocity * 0.04))
        if let start {
            if start == .leading && travel < -20 || start == .trailing && travel > 20 { return nil }
            return start
        }
        guard abs(travel) >= 28 else { return nil }
        return travel > 0 ? .leading : .trailing
    }
}

/// 只认横向拖动。纵向交给列表，屏幕左缘留给系统的上一级返回手势。
private struct HorizontalRowPan: UIGestureRecognizerRepresentable {
    let update: (UIGestureRecognizer.State, CGFloat, CGFloat) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: nil)
            let startX = pan.location(in: nil).x - pan.translation(in: nil).x
            return startX > 24 && abs(velocity.x) > abs(velocity.y) * 1.35
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }
    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }
    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        update(pan.state, pan.translation(in: nil).x, pan.velocity(in: nil).x)
    }
}

/// 历史和短语共用。圆角底和正文可用宽度固定，左右操作复用「更多」的 48pt，避免标题、时间或译文被切掉。
struct ActionRow<Content: View, Actions: View>: View {
    let id: UUID
    @Binding var revealed: RowReveal?
    var selected = false
    let quickTitle: LocalizedStringKey
    let quickIcon: String
    let onQuick: () -> Void
    let onDelete: () -> Void
    let onOpen: () -> Void
    @ViewBuilder let content: () -> Content
    @ViewBuilder let actions: () -> Actions

    @State private var drag: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction

    private var side: RowReveal.Side? { revealed?.id == id ? revealed?.side : nil }
    private var amount: CGFloat {
        let base: CGFloat = side == .leading ? 1 : side == .trailing ? -1 : 0
        return min(1, max(-1, base + (drag ?? 0) / 48))
    }
    private var motion: Animation { reduceMotion ? .easeOut(duration: 0.1) : .snappy(duration: 0.23) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let progress = amount
        ZStack {
            Button {
                if revealed != nil { close() } else { onOpen() }
            } label: {
                content()
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .padding(.vertical, 11)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityAction(named: Text(quickTitle), quick)
            .accessibilityAction(named: Text("删除"), requestDeletion)
            .padding(.leading, 16)
            .padding(.trailing, 56)
            .offset(x: (direction == .leftToRight ? 1 : -1) * 48 * max(0, progress))

            HStack(spacing: 0) {
                if progress > 0 {
                    actionButton(quickTitle, icon: quickIcon, color: Theme.control, action: quick)
                        .opacity(progress)
                        .allowsHitTesting(side == .leading)
                }
                Spacer(minLength: 0)
                if progress < 0 {
                    actionButton("删除", icon: "trash", color: Theme.dynamic(light: 0xB3261E, dark: 0xC93238), action: requestDeletion)
                        .opacity(-progress)
                        .allowsHitTesting(side == .trailing)
                }
            }
            .padding(.horizontal, 10)

            Menu { menuItems } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Theme.sub)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .accessibilityLabel("更多")
            .opacity(1 - abs(progress))
            .allowsHitTesting(side == nil && drag == nil)
            .accessibilityHidden(side != nil)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 10)
        }
        .background {
            CardRowBackground()
            if selected { Theme.control.opacity(0.16) }
        }
        .clipShape(shape)
        .contentShape(shape)
        .contentShape(.contextMenuPreview, shape)
        .contextMenu { menuItems }
        .gesture(HorizontalRowPan(update: pan))
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    @ViewBuilder private var menuItems: some View {
        Button(action: quick) { Label(quickTitle, systemImage: quickIcon) }
        actions()
        Button(role: .destructive, action: requestDeletion) { Label("删除", systemImage: "trash") }
    }

    private func actionButton(_ title: LocalizedStringKey, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(color, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier("row.action.\(icon)")
    }

    private func close() { withAnimation(motion) { revealed = nil } }
    private func quick() { close(); onQuick() }
    private func requestDeletion() { close(); onDelete() }

    private func pan(_ state: UIGestureRecognizer.State, _ dx: CGFloat, _ velocity: CGFloat) {
        let sign: CGFloat = direction == .leftToRight ? 1 : -1
        switch state {
        case .began, .changed:
            if state == .began && side == nil && revealed != nil { close() }
            let travel = dx * sign
            drag = reduceMotion ? 0 : side == .leading ? max(-48, travel) : side == .trailing ? min(48, travel) : travel
        case .ended:
            let target = RowReveal.target(start: side, distance: dx * sign, velocity: velocity * sign)
            withAnimation(motion) {
                drag = nil
                revealed = target.map { RowReveal(id: id, side: $0) }
            }
        default:
            withAnimation(motion) { drag = nil }
        }
    }
}

/// 空结果也只能占列表的可用空间。极大字号或键盘出现时可单独滚动，不能把返回按钮挤出屏幕。
struct RowListPlaceholder<Content: View>: View {
    var pinned = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                content()
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, pinned ? min(72, geo.size.height * 0.12) : 0)
                    .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: pinned ? .top : .center)
            }
            .scrollBounceBehavior(.basedOnSize)
            .dismissKeyboardInScrollArea()
        }
    }
}

/// 还有下一行时柔化卡片与底部搜索栏的交界，滑到底则完整显示末行。
private struct RowListEnd: ViewModifier {
    @State private var moreBelow = false

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { geo in
                geo.visibleRect.maxY + 2 < geo.contentSize.height
            } action: { _, value in
                moreBelow = value
            }
            .mask {
                VStack(spacing: 0) {
                    Rectangle()
                    if moreBelow {
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: 14)
                    }
                }
            }
    }
}

extension View {
    func softenRowListEnd() -> some View { modifier(RowListEnd()) }
}
