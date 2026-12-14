import PhotosUI
import SwiftUI
import AVFoundation
import UIKit

/// 拍照、相册和短语用于对话。单独查句的「文本翻译」只在面对面页的「更多」里。
struct AddPanelView: View {
    enum Exit { case eavesdrop, bigDisplay }

    let session: ConversationSession
    /// 宽屏常驻工具栏发送后留在原处。
    var embedded = false
    /// 有上级页面的内嵌栏提供返回键。
    var onClose: (() -> Void)?
    /// 作为屏内导航栈（Duo 内屏右屏）推进来的页面：不再自己包一层 NavigationStack
    var inOuterStack = false
    /// 面板里推进了子页（短语 / 图片）时通知外层：左缘右划只退一级，不关整个面板
    var onSubpage: ((Bool) -> Void)?
    /// 关闭面板后要去的地方（同声传译 / 大字展示要整页接管，不适合放在面板里）。
    let onExit: (Exit) -> Void
    /// 弹层自己铺了底图（见 `SheetAurora`）：推进来的短语页不再各画一张
    var paintsSheet = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.inDuoPane) private var inDuoPane

    @State private var pickerItem: PhotosPickerItem?
    @State private var showingCamera = false
    @State private var pickedImage: UIImage?
    @State private var imageKind: ImageSource = .photoLibrary
    @State private var showPhoto = false
    /// 宽屏：拍 / 选了图之后，左边大图、右边文字列表（D6）
    @State private var showPhotoSplit = false
    @State private var showPhrases = false
    @State private var message: LocalizedStringKey?
    @State private var flashTask: Task<Void, Never>?
    @State private var cameraDenied = false
    /// 相册选的图正在读取（iCloud 上的大图要几秒）：按钮上转圈，别让用户以为没选上
    @State private var loadingImage = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var detent: PresentationDetent = .fraction(0.58)
    @State private var toolsDetent: PresentationDetent = .fraction(0.58)
    /// 子页开着、或刚退回还在往下收：这段时间保留整屏那一档，撤早了弹层会一帧缩回半屏
    @State private var keepsLarge = false

    enum ImageSource { case camera, photoLibrary }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// 系统「粗体文本」：系统图标会跟着变粗，自己画的相册图标也要跟
    @Environment(\.legibilityWeight) private var legibilityWeight
    @State private var addingPhrase = false

    @ViewBuilder
    private func stack<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        if inOuterStack { content() } else { NavigationStack { content() } }
    }

    var body: some View {
        stack {
            VStack(spacing: 0) {
                if embedded {
                    if let onClose {
                        PaneHeader(title: "加入对话", onBack: onClose)
                    } else {
                        Text("工具")
                            .font(.headline)
                            .foregroundStyle(Theme.fg)
                            .accessibilityAddTraits(.isHeader)
                            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                            .padding(.horizontal, 20)
                    }
                }
                panel
                    // 添加短语的输入框在独立提示框中；底层工具不应跟着键盘滚动。
                    .ignoresSafeArea(.keyboard, edges: .bottom)
                    // Duo 外屏半屏时状态栏位于面板上方，只有关闭键在右上角。
                    // 仅让下方工具与短语用满宽度，整屏和子页仍避开系统竖栏。
                    .ignoresSafeArea(.container, edges: fillsOuterSheet ? .trailing : [])
            }
            .background { if !paintsSheet { PageBackground() } }
            .containerBackground(.clear, for: .navigation)
            .navigationTitle(embedded ? "" : "加入对话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarVisibility(embedded ? .hidden : .automatic, for: .navigationBar)
            .toolbar {
                if !embedded {
                    ToolbarItem(placement: .principal) { sheetTitle }
                    if #available(iOS 27.1, *) {
                        ToolbarItem(placement: .topBarPinnedTrailing) { closeButton }
                    } else {
                        ToolbarItem(placement: .topBarTrailing) { closeButton }
                    }
                }
            }
            .phrasePrompt(language: session.me, category: .all, adding: $addingPhrase)
            .navigationDestination(isPresented: $showPhrases) {
                PhrasesView(session: session, sheetPainted: paintsSheet) { finish() }
            }
            .navigationDestination(isPresented: $showPhoto) {
                if let pickedImage {
                    TranslateLinesView(session: session, source: .image(pickedImage),
                                       title: imageKind == .camera ? "拍照翻译" : "图片文字") { finish() }
                }
            }
        }
        // 窄屏（直板）是半屏弹层；regular（Duo 内屏）是屏幕正中的表单卡片，不用 detent
        .modifier(SheetAurora(on: paintsSheet))
        .sheetDetents(detents, selection: needsFullHeight ? nil : $detent)
        // 短语和图片用整屏。返回工具时恢复用户之前的高度，不留下半页空白。
        .onChange(of: showPhrases || showPhoto) { _, on in
            if on { toolsDetent = detent; keepsLarge = true }
            // 固定半屏的屏上一律回半屏：进子页前记着的整屏可能是横屏时拉的
            detent = on ? .large : (halfOnly ? .fraction(0.58) : toolsDetent)
            onSubpage?(on)
        }
        .task(id: showPhrases || showPhoto) {
            guard !(showPhrases || showPhoto), keepsLarge else { return }
            try? await Task.sleep(for: .milliseconds(600))
            // 这段时间里又被拉上去了：先滑回半屏，再撤整屏那一档
            if !Task.isCancelled, halfOnly, detent != .fraction(0.58) {
                detent = .fraction(0.58)
                try? await Task.sleep(for: .milliseconds(600))
            }
            if !Task.isCancelled { keepsLarge = false }
        }
        // 整屏那一档撤掉时系统只改弹层高度、不改记着的值，而卡片排版跟着记的值走：要一起改回半屏
        // （横屏拉高再转回竖屏，否则半屏里还是整屏的窄排版）
        .onChange(of: staysHalf) { _, on in if on { detent = .fraction(0.58) } }
        .fullScreenCover(isPresented: $showingCamera) {
            CameraPicker { image in
                showingCamera = false
                if let image { open(image, from: .camera) }
            }
            .ignoresSafeArea()
            .preferredColorScheme(colorScheme)
        }
        .alert("需要相机权限", isPresented: $cameraDenied) {
            Button("打开系统设置") { PermissionCenter.openSystemSettings() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("请到系统设置里允许 iTrans 使用相机，才能拍照翻译。")
        }
        // 识别完回到工具页：不再留着整张原图
        // 等退场动画走完再丢：马上置空的话，页面还在滑出去，内容已经没了（空白页滑出）
        .onChange(of: showPhoto) { _, on in if !on { releaseImageSoon() } }
        .onChange(of: showPhotoSplit) { _, on in if !on { releaseImageSoon() } }
        .fullScreenCover(isPresented: $showPhotoSplit) {
            if let pickedImage {
                PhotoSplitView(image: pickedImage, session: session,
                               title: imageKind == .camera ? "拍照翻译" : "图片文字") {
                    showPhotoSplit = false
                    finish()
                } onClose: { showPhotoSplit = false }
                .preferredColorScheme(colorScheme)      // 整屏盖上的页面不继承 App 设的外观
            }
        }
        .task(id: pickerItem) {
            guard let item = pickerItem else { return }
            loadingImage = true
            defer {
                if pickerItem == item { pickerItem = nil; loadingImage = false }
            }
            let data = try? await item.loadTransferable(type: Data.self)
            guard !Task.isCancelled, pickerItem == item, !showPhrases, !showingCamera else { return }
            if let data, let image = UIImage(data: data) {
                open(image, from: .photoLibrary)
            } else {
                flash("这张图片读取失败，换一张试试。")
            }
        }
    }

    // 两排或竖列时直接给够高度，避免矮屏只露半条短语。
    private var needsFullHeight: Bool { dynamicTypeSize >= .xxLarge }

    private var detents: Set<PresentationDetent> {
        if needsFullHeight { return [.large] }
        return staysHalf ? [.fraction(0.58)] : [.fraction(0.58), .large]
    }

    /// Duo 外屏竖放的工具页固定半屏，不能往上拉：拉到整屏时系统把关闭键挪进右侧竖栏，和面板内容各走各的
    /// （拖动中压在卡片上、卡片宽度突然跳、拉满后整页偏左）。更多短语从「全部」看。推进短语 / 图片子页时仍用整屏。
    private var halfOnly: Bool {
        let window = DuoLayout.currentWindowSize
        return !embedded && paintsSheet && !needsFullHeight
            && window.height > window.width && DuoLayout.isDuoOuter(window)
    }

    /// 眼下是不是已经锁在半屏：子页开着、或刚退回还在往下收时先不锁
    private var staysHalf: Bool { halfOnly && !keepsLarge && !(showPhrases || showPhoto) }

    // 导航子页会暂时把弹层拉高；后台的短语预览保持原来的容量。
    private var isHalfSheet: Bool {
        let position = showPhrases || showPhoto ? toolsDetent : detent
        return !embedded && paintsSheet && position != .large && !needsFullHeight
    }

    private var sheetTitle: some View {
        // 竖栏默认让标题相对左侧内容居中。半屏里同时对齐上方拖动条和下方四个工具。
        let center = fillsOuterSheet ? DuoLayout.currentWindowSize.width / 2 : nil
        return Text("加入对话")
            .font(.title3.weight(.semibold))
            .foregroundStyle(Theme.fg)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .accessibilityAddTraits(.isHeader)
            .visualEffect { content, proxy in
                let frame = proxy.frame(in: .global)
                return content.offset(x: center.map { min(44, max(0, $0 - frame.midX)) } ?? 0)
            }
    }

    private var closeButton: some View {
        Button(action: finish) { Label("关闭", systemImage: "xmark").labelStyle(.iconOnly) }
            .accessibilityIdentifier("add.close")
    }

    private var fillsOuterSheet: Bool {
        let window = DuoLayout.currentWindowSize
        return isHalfSheet && window.height > window.width && DuoLayout.isDuoOuter(window)
    }

    private var panel: some View {
        GeometryReader { geo in
            let window = DuoLayout.currentWindowSize
            let layout = AddPanelLayout(size: geo.size, type: dynamicTypeSize, short: window.height < 720)
            let width = min(geo.size.width - 2 * layout.inset, 540)
            if embedded && geo.size.height >= 490 && !dynamicTypeSize.isAccessibilitySize {
                // iPad 对话流的常驻栏保留可独立滚动、侧滑管理的完整列表。
                VStack(spacing: 0) {
                    shelf(layout)
                        .padding(.horizontal, layout.inset)
                    PhrasesList(session: session, embedded: true) { finish() }
                }
            } else {
                // 默认半屏短语最多四条。拉到整屏后多出来的直接往下排。
                let tools = VStack(spacing: 0) {
                    shelf(layout)
                    QuickPhrases(session: session, expanded: !isHalfSheet, layout: layout,
                                 onAdd: { pickerItem = nil; addingPhrase = true }, onSent: finish)
                }
                .frame(width: width)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity)

                // 只用这一套，不要按放不放得下换两种写法：弹层被手指拖高一点就会换过去，
                // 玻璃卡片当成新视图重新浮现，整块糊着闪一下。
                // 有滚动视图兜着，手指从卡片上开始拖弹层时，这次按下也会被取消，不会顺带点开
                ScrollView { tools }
                    .defaultScrollAnchor(.top, for: .sizeChanges)
                    .scrollBounceBehavior(.basedOnSize)
            }
        }
    }

    private func shelf(_ layout: AddPanelLayout) -> some View {
        let hasCamera = CameraPicker.isAvailable
        let cell = GridItem(.flexible(minimum: 0), spacing: layout.spacing, alignment: .top)
        return VStack(spacing: 0) {
            // 上排看图、下排给对方。图标和标题同一个颜色：粉和青在这个应用里指「我」和「对方」，这四项不分边
            LazyVGrid(columns: Array(repeating: cell, count: layout.columns), spacing: layout.spacing) {
                Button(action: openCamera) {
                    card("camera", "拍照翻译", hasCamera ? "拍下来识别" : "此设备无相机", layout)
                }
                .disabled(!hasCamera)
                .opacity(hasCamera ? 1 : 0.52)
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    card("photo", "相册图片", loadingImage ? "正在读取…" : "选图识别", layout, loading: loadingImage)
                }
                .disabled(loadingImage)
                Button { leave(.eavesdrop) } label: {
                    card("ear", "只听不说", "边听边看译文", layout)
                }
                Button { leave(.bigDisplay) } label: {
                    card("arrow.up.left.and.arrow.down.right", "大字展示", "写给对方看", layout)
                }
            }
            .buttonStyle(ShortcutPressStyle())
            .padding(.top, layout.top)
            if let message {
                Label(message, systemImage: "info.circle")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.sub)
                    .padding(.top, 10)
                    .transition(.opacity)
            }
            Button {
                pickerItem = nil
                showPhrases = true
            } label: {
                let stacked = dynamicTypeSize.isAccessibilitySize
                let header = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                                     : AnyLayout(HStackLayout(spacing: 10))
                header {
                    HStack(spacing: 10) {
                        Image(systemName: "book").font(.title3)
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                            .padding(.leading, -2)
                        Text("常用短语").font(stacked ? .headline : .title3.weight(.semibold))
                    }
                    .layoutPriority(1)
                    if !stacked { Spacer(minLength: 2) }
                    HStack(spacing: 6) {
                        Text("全部").font(.callout)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    }
                    .foregroundStyle(Theme.sub)
                }
                .padding(.horizontal, layout.contentInset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(Theme.fg)
                .multilineTextAlignment(.leading)
                .frame(minHeight: 46)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("add.phrases")
            .padding(.top, layout.gap)
            .padding(.bottom, 2)
        }
        .animation(reduceMotion ? .reduced : .easeInOut(duration: 0.2), value: message != nil)
    }

    private func card(_ symbol: String, _ title: LocalizedStringKey, _ detail: LocalizedStringKey,
                      _ layout: AddPanelLayout, loading: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let group = layout.horizontal ? AnyLayout(HStackLayout(spacing: 12))
                                      : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
        return group {
            Group {
                if loading {
                    ProgressView().tint(Theme.fg)
                } else if symbol == "photo" {
                    // 系统的「photo」是实心块，比另外三个线条图标重很多：画一个同样粗细的线框版
                    let scale: CGFloat = layout.horizontal ? 24.0 / 28 : 1
                    let line: CGFloat = legibilityWeight == .bold ? 3 : 2.3
                    PhotoOutline()
                        .stroke(Theme.fg, style: StrokeStyle(lineWidth: line * scale, lineCap: .round, lineJoin: .round))
                        .frame(width: 30 * scale, height: 23 * scale)
                        // 系统图标两侧自带空白，下面整体左移过；自己画的没有，补回来
                        .padding(.leading, layout.horizontal ? 0 : 3)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: layout.horizontal ? 24 : 28))
                        .foregroundStyle(Theme.fg)
                }
            }
            .frame(width: 34, height: 32, alignment: layout.horizontal ? .center : .leading)
            // 图标自带一圈空白，往左挪回来，和下面的字左边对齐
            .offset(x: layout.horizontal ? 0 : -3)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.fg)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(Theme.sub)
            }
            .multilineTextAlignment(.leading)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.82)
        }
        .padding(.horizontal, layout.contentInset)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: layout.cardHeight, alignment: .leading)
        .glass(in: shape, interactive: true)
        .overlay(shape.strokeBorder(Theme.tileBorder, lineWidth: 0.65))
        .contentShape(shape)
        .accessibilityElement(children: .combine)
    }

    private func openCamera() {
        guard CameraPicker.isAvailable else { return }
        pickerItem = nil
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: showingCamera = true
        case .notDetermined:
            Task { @MainActor in
                if await AVCaptureDevice.requestAccess(for: .video) { showingCamera = true } else { cameraDenied = true }
            }
        default: cameraDenied = true
        }
    }

    /// 去整页接管的功能：面板往下收的同时，下面的页面就换过去——收完看到的已经是新页面。
    /// 原来等面板收完才换：旧页面先完整露出来闪一下，再溶解成新页面
    private func leave(_ exit: Exit) {
        onExit(exit)
        finish()
    }

    /// 弹出面板：关闭；内嵌在右栏：退回工具页（对话就在左边，不用关）。
    private func finish() {
        pickerItem = nil
        flashTask?.cancel()
        if embedded {
            message = nil
            showPhrases = false
            showPhoto = false
        } else {
            dismiss()
        }
    }

    /// 提示一条消息，几秒后自己收掉
    private func flash(_ text: LocalizedStringKey) {
        message = text
        flashTask?.cancel()          // 连着提示两条：前一条的计时器不能把后一条提前收掉
        flashTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            message = nil
        }
    }

    private func releaseImageSoon() {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            if !showPhoto, !showPhotoSplit { pickedImage = nil }
        }
    }

    private func open(_ image: UIImage, from source: ImageSource) {
        pickedImage = image
        imageKind = source
        // 左右分栏的图片页只给没有折痕的宽屏（iPad）：Duo 内屏上它是整屏盖上、图片和文字列表都跨过折痕。
        // Duo 的屏里和直板一样作为一页推进右屏（原图在上、文字列表在下），不跨折痕、动画和别的子页一样
        if embedded && !inDuoPane { showPhotoSplit = true } else { showPhoto = true }
    }
}

/// 卡片怎么排：常规两列；辅助字号单列。矮屏（Duo 外屏、SE）图标放在字的左边，省高度。
/// 高度只看窗口，不看弹层拉到哪了——拉高时卡片不跟着变大变小。
struct AddPanelLayout {
    let columns: Int
    let horizontal: Bool
    let inset: CGFloat
    let cardHeight: CGFloat
    let spacing: CGFloat
    let top: CGFloat
    let gap: CGFloat
    let short: Bool
    /// 卡片里的内容离卡片边多远。短语格子和「常用短语」标题也按它缩进，左边对成一条线
    var contentInset: CGFloat { horizontal ? 12 : 16 }

    init(size: CGSize, type: DynamicTypeSize, short: Bool) {
        self.short = short
        columns = type.isAccessibilitySize || size.width < 260 ? 1 : 2
        horizontal = short || columns == 1
        inset = size.width < 365 ? 14 : 16
        cardHeight = horizontal ? 68 : 100
        spacing = horizontal ? 10 : 12
        top = horizontal ? 4 : 8
        gap = short && columns > 1 ? 4 : 14
    }
}

/// 线框的相册图标：圆角框、太阳、两座山。按 30 × 23 画，跟着给的框缩放
private struct PhotoOutline: Shape {
    func path(in rect: CGRect) -> Path {
        let kx = rect.width / 30, ky = rect.height / 23
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * kx, y: rect.minY + y * ky) }
        var path = Path()
        path.addRoundedRect(in: rect.insetBy(dx: 1.15 * kx, dy: 1.15 * ky),
                            cornerSize: CGSize(width: 4.5 * kx, height: 4.5 * ky), style: .continuous)
        path.addEllipse(in: CGRect(origin: point(6.6, 5.6), size: CGSize(width: 3.4 * kx, height: 3.4 * ky)))
        path.move(to: point(2, 18.6))
        path.addLine(to: point(9.2, 12.6))
        path.addLine(to: point(14, 16.8))
        path.addLine(to: point(19.8, 11.4))
        path.addLine(to: point(28, 18.8))
        return path
    }
}

private struct ShortcutPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.75 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - 相机（真机才有）

struct CameraPicker: UIViewControllerRepresentable {
    static var isAvailable: Bool {
        #if DEBUG
        if DemoScript.isShot { return true }          // 商店截图：模拟器没有相机，别让磁贴灰着写「此设备无相机」
        #endif
        return UIImagePickerController.isSourceTypeAvailable(.camera)
    }

    let onFinish: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onFinish: (UIImage?) -> Void
        init(onFinish: @escaping (UIImage?) -> Void) { self.onFinish = onFinish }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            onFinish(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onFinish(nil) }
    }
}

// MARK: - D6 · 图片 / 相机（宽屏）：左边大图，右边识别和译文

/// 左屏看图，右屏同步列出识别到的文字和译文：不遮挡画面，对照着看更清楚。
struct PhotoSplitView: View {
    let image: UIImage
    let session: ConversationSession
    let title: LocalizedStringKey
    let onSent: () -> Void
    let onClose: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                imagePane
                NavigationStack {
                    TranslateLinesView(session: session, source: .image(image), title: title,
                                       onSent: onSent, showsImage: false)
                }
                .frame(width: min(360, geo.size.width * 0.55))      // 再窄的屏幕也给列表留出够用的宽度
            }
        }
        // 整屏盖上的页面必须自己有不透明的底：右栏的导航栈是透明的，不铺底的话下面的加入面板 / 对话会透出来（两个标题叠在一起）
        .background { AuroraBackground().ignoresSafeArea() }
        .background(Color.black.ignoresSafeArea())
    }

    private var imagePane: some View {
            ZStack(alignment: .topLeading) {
                Color.black.ignoresSafeArea()
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityHidden(true)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .semibold))
                        // 降低透明度时玻璃变成实色底（浅色下近白），白叉看不见
                        .foregroundStyle(reduceTransparency ? Theme.fg : .white)
                        .frame(width: 44, height: 44)
                        .glass(in: Circle())
                }
                .padding(16)
                .accessibilityLabel("关闭")
            }
            .frame(maxWidth: .infinity)
    }
}
