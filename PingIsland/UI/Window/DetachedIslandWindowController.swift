import AppKit
import os
import Combine
import SwiftUI

final class DetachedIslandWindow: NSWindow {
    var petMouseDownHandler: ((NSEvent) -> Bool)?
    var petMouseDraggedHandler: ((NSEvent) -> Bool)?
    var petMouseUpHandler: ((NSEvent) -> Bool)?
    var petRightMouseDownHandler: ((NSEvent) -> Bool)?
    var petRightMouseUpHandler: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        let handled: Bool = switch event.type {
        case .leftMouseDown:
            petMouseDownHandler?(event) ?? false
        case .leftMouseDragged:
            petMouseDraggedHandler?(event) ?? false
        case .leftMouseUp:
            petMouseUpHandler?(event) ?? false
        case .rightMouseDown:
            petRightMouseDownHandler?(event) ?? false
        case .rightMouseUp:
            petRightMouseUpHandler?(event) ?? false
        default:
            false
        }

        guard !handled else { return }
        super.sendEvent(event)
    }
}

final class TransparentHostingView<Content: View>: NSHostingView<Content> {
    override var isOpaque: Bool { false }

    required init(rootView: Content) {
        super.init(rootView: rootView)
        configureTransparency()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        configureTransparency()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    private func configureTransparency() {
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.isOpaque = false
    }
}

@MainActor
final class DetachedIslandViewController: NSViewController {
    private let viewModel: NotchViewModel
    private let sessionMonitor: SessionMonitor
    private let interactionModel: DetachedIslandInteractionModel
    private let bubbleViewState: DetachedIslandBubbleViewState
    private let onClose: () -> Void
    var onPetTap: () -> Void = {} {
        didSet { refreshRootViewIfLoaded() }
    }
    var onPetHoverChanged: (Bool) -> Void = { _ in } {
        didSet { refreshRootViewIfLoaded() }
    }
    var onPetDragStarted: () -> Void = {} {
        didSet { refreshRootViewIfLoaded() }
    }
    var onPetDragChanged: (CGSize) -> Void = { _ in } {
        didSet { refreshRootViewIfLoaded() }
    }
    var onPetDragEnded: () -> Void = {} {
        didSet { refreshRootViewIfLoaded() }
    }
    var onBubbleHoverChanged: (Bool) -> Void = { _ in } {
        didSet { refreshRootViewIfLoaded() }
    }
    var onAttentionActionCompleted: () -> Void = {} {
        didSet { refreshRootViewIfLoaded() }
    }
    var onCompletionNotificationHoverChanged: (Bool) -> Void = { _ in } {
        didSet { refreshRootViewIfLoaded() }
    }
    var onDismissCompletionNotification: () -> Void = {} {
        didSet { refreshRootViewIfLoaded() }
    }
    var onOpenCompletionNotificationSession: (SessionState) -> Void = { _ in } {
        didSet { refreshRootViewIfLoaded() }
    }
    private var hostingView: TransparentHostingView<AppLocalizedRootView<DetachedIslandPanelView>>!

    init(
        viewModel: NotchViewModel,
        sessionMonitor: SessionMonitor,
        interactionModel: DetachedIslandInteractionModel,
        bubbleViewState: DetachedIslandBubbleViewState,
        onClose: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.sessionMonitor = sessionMonitor
        self.interactionModel = interactionModel
        self.bubbleViewState = bubbleViewState
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        hostingView = TransparentHostingView(rootView: makeRootView())

        self.view = hostingView
    }

    private func makeRootView() -> AppLocalizedRootView<DetachedIslandPanelView> {
        AppLocalizedRootView {
            DetachedIslandPanelView(
                viewModel: viewModel,
                sessionMonitor: sessionMonitor,
                interactionModel: interactionModel,
                bubbleViewState: bubbleViewState,
                onClose: onClose,
                onPetTap: onPetTap,
                onPetHoverChanged: onPetHoverChanged,
                onPetDragStarted: onPetDragStarted,
                onPetDragChanged: onPetDragChanged,
                onPetDragEnded: onPetDragEnded,
                onBubbleHoverChanged: onBubbleHoverChanged,
                onAttentionActionCompleted: onAttentionActionCompleted,
                onCompletionNotificationHoverChanged: onCompletionNotificationHoverChanged,
                onDismissCompletionNotification: onDismissCompletionNotification,
                onOpenCompletionNotificationSession: onOpenCompletionNotificationSession
            )
        }
    }

    private func refreshRootViewIfLoaded() {
        guard hostingView != nil else { return }
        hostingView.rootView = makeRootView()
    }
}

@MainActor
final class DetachedIslandWindowController: NSWindowController, NSWindowDelegate {
    // ── T21 插桩：完成弹窗点击链取证通道（os_log）───────────────
    // 独立 category 便于真机 `log show` 过滤；隐私全 public。
    private static let tapTrace = Logger(
        subsystem: "com.wudanwu.pingisland",
        category: "CompletionTap"
    )

    private static let defaultTrailingInset: CGFloat = 32
    private static let defaultBottomInset: CGFloat = 48
    private static let quietBackgroundWindowAlpha: CGFloat = 0.38
    private static let interactiveWindowAlpha: CGFloat = 1

    private let viewModel: NotchViewModel
    private let sessionMonitor: SessionMonitor
    private let onClose: () -> Void
    private let onPetAnchorChanged: (CGPoint) -> Void
    private let energyModePublisher: AnyPublisher<EnergyMode, Never>
    private let shouldSuppressAttentionAutoOpen: @MainActor () -> Bool
    var onRedockRequested: (() -> Void)?
    private let interactionModel = DetachedIslandInteractionModel()
    private let bubbleViewState = DetachedIslandBubbleViewState()
    private var manualAttentionTracker = SessionManualAttentionTracker()
    private let detachedViewController: DetachedIslandViewController
    private var lastAppliedLayout: DetachedIslandWindowLayout
    private(set) var highlightedSessionStableID: String?
    private var cancellables = Set<AnyCancellable>()
    private var isWindowSizeUpdateScheduled = false
    private var isApplyingWindowSizeUpdate = false
    private var hasPendingWindowSizeUpdate = false
    private var interactionActivationToken: DetachedIslandDelayedWorkToken?
    private var bubbleVisibilityWorkItem: DispatchWorkItem?
    private var bubbleHoverGraceWorkItem: DispatchWorkItem?
    private var isPetHovered = false

    // ══════════════════════════════════════════════════════════════
    // MARK: - T30 鼠标路由与悬停时序
    //
    // 自动弹出的面板不得拦鼠标：面板出现时对指针透明，指针在面板内
    // 移动后才接受点击，指针离开后退回透明；宠物可见形象始终接受
    // 鼠标；用户主动展开的面板出现即可点击。指针位置与延时任务都
    // 做成可注入依赖，行为级测试不依赖真实鼠标与真实计时。
    // ══════════════════════════════════════════════════════════════
    /// 延时任务调度器（可注入）：生产走主队列定时器，测试注入手动时钟
    private let delayedWorkScheduler: DetachedIslandDelayedWorkScheduling
    /// 指针位置来源（可注入）：生产接全局鼠标位置流，测试注入可控 subject
    private let pointerLocationPublisher: AnyPublisher<CGPoint, Never>?
    /// 指针最近一次已知位置（AppKit 屏幕坐标）
    private var pointerLocation: CGPoint?
    /// 实时指针位置来源（可注入，T32）：生产读 NSEvent.mouseLocation；
    /// 测试注入固定值 / 序列 / 恒 nil
    private let livePointerLocation: @MainActor () -> CGPoint?
    /// 穿透态指针探测的在排 tick（nil = 当前没有探测，T32）
    private var pointerProbeToken: DetachedIslandDelayedWorkToken?
    /// 本轮探测（自进入穿透态起）已触发的 tick 数：决定当前处于快档还是慢档
    private var pointerProbeTickCount = 0
    /// 当前气泡的展示来源（nil = 气泡隐藏）
    private var bubblePresentationSource: DetachedIslandBubblePresentationSource?
    /// 自动展示的面板是否已就绪（指针在面板内移动后才接受点击）
    private var isAutoPanelReady = false
    /// 未就绪期间的移动基准位置：面板出现时指针所在处
    private var autoPanelMovementBaseline: CGPoint?
    /// present / 拖拽后的交互抑制窗（期间窗口完全不接受鼠标）
    private var isInteractionSuppressed = false
    /// 悬停驻留计时（0.6s）
    private var petHoverActivationToken: DetachedIslandDelayedWorkToken?
    /// 悬停展开预览的离开宽限计时（1.5s）
    private var hoverLeaveGraceToken: DetachedIslandDelayedWorkToken?
    private var floatingSettingsHintDismissWorkItem: DispatchWorkItem?
    private var completionNotificationDismissWorkItem: DispatchWorkItem?
    private var delayedManualAttentionWorkItem: DispatchWorkItem?
    private var outsideClickMonitor: EventMonitor?
    private var floatingDragStartOrigin: CGPoint?
    private var petMouseDownPoint: CGPoint?
    private var petMouseDownScreenPoint: CGPoint?
    private var isPetDragActive = false
    private var isPetInNotchZone = false
    private var isPetSecondaryClickArmed = false
    private var previousCompletionNotificationStates:
        [String: (phase: SessionPhase, completionKey: SessionCompletionKey?)] = [:]
    private let completionNotificationRegistry: SessionCompletionNotificationRegistry
    private var completionNotificationQueue: [SessionCompletionNotification] {
        completionNotificationRegistry.pendingNotifications
    }
    private var currentEnergyMode: EnergyMode = .quietBackground
    var bubbleHoverGraceDelay: TimeInterval = 3
    /// 悬停展开预览的离开宽限：指针离开宠物与面板后自动收起
    var hoverPreviewLeaveGraceDelay: TimeInterval = 1.5
    /// present / 拖拽后的交互抑制时长（期间窗口完全不接受鼠标）
    var interactionActivationDelay: TimeInterval = 0.12
    /// 穿透态探测的快档间隔：进入穿透态后的头 2 秒每 50ms 读一次实时
    /// 指针位置，覆盖「气泡刚消失、指针正往宠物走」（T32 F1）
    var pointerProbeFastInterval: TimeInterval = 0.05
    /// 穿透态探测的慢档间隔：快档窗口过后降到每 100ms 一次，指针长时间
    /// 不在宠物上时不白耗电
    var pointerProbeIdleInterval: TimeInterval = 0.1
    /// 快档窗口时长（2s ÷ 50ms = 40 个 tick）
    var pointerProbeFastWindow: TimeInterval = 2
    var completionNotificationDismissDelay: TimeInterval = 5
    private var activeCompletionNotification: SessionCompletionNotification? {
        didSet {
            bubbleViewState.setActiveCompletionNotification(activeCompletionNotification)
            updateQuietBackgroundWindowOpacity(animated: true)
        }
    }

    private var currentGuideBubbleSize: CGSize? {
        interactionModel.isSettingsHintVisible ? DetachedIslandPanelMetrics.settingsHintBubbleSize : nil
    }

    init(
        viewModel: NotchViewModel,
        sessionMonitor: SessionMonitor,
        completionNotificationRegistry: SessionCompletionNotificationRegistry? = nil,
        onClose: @escaping () -> Void,
        onPetAnchorChanged: @escaping (CGPoint) -> Void = { _ in },
        energyModePublisher: AnyPublisher<EnergyMode, Never>? = nil,
        shouldSuppressAttentionAutoOpen: @escaping @MainActor () -> Bool = {
            AutoOpenSuppressionPolicy.shouldSuppressAutoOpen(settings: AppSettings.shared)
        },
        pointerLocationPublisher: AnyPublisher<CGPoint, Never>? = nil,
        delayedWorkScheduler: DetachedIslandDelayedWorkScheduling? = nil,
        // ── T32：穿透态指针探测的实时位置来源 ──────────────────────
        // 闭包类型必须显式带 @MainActor：默认参数在非隔离上下文里求值，
        // 裸 () -> CGPoint? 的闭包体调不到 MainActor 隔离的
        // NSEvent.mouseLocation。
        livePointerLocation: @escaping @MainActor () -> CGPoint? = { NSEvent.mouseLocation }
    ) {
        self.viewModel = viewModel
        self.sessionMonitor = sessionMonitor
        self.completionNotificationRegistry = completionNotificationRegistry ?? .shared
        self.onClose = onClose
        self.onPetAnchorChanged = onPetAnchorChanged
        self.energyModePublisher = energyModePublisher ?? EnergyGovernor.shared.$mode.eraseToAnyPublisher()
        self.shouldSuppressAttentionAutoOpen = shouldSuppressAttentionAutoOpen
        self.pointerLocationPublisher = pointerLocationPublisher
        self.delayedWorkScheduler = delayedWorkScheduler ?? MainQueueDelayedWorkScheduler()
        self.livePointerLocation = livePointerLocation
        self.lastAppliedLayout = Self.windowLayout(
            for: viewModel,
            sessionMonitor: sessionMonitor
        )

        let initialContentSize = lastAppliedLayout.containerSize
        let hostingController = DetachedIslandViewController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            interactionModel: interactionModel,
            bubbleViewState: bubbleViewState,
            onClose: onClose
        )
        hostingController.loadViewIfNeeded()
        self.detachedViewController = hostingController

        let window = DetachedIslandWindow(
            contentRect: NSRect(origin: .zero, size: initialContentSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        hostingController.view.frame = NSRect(origin: .zero, size: initialContentSize)
        hostingController.view.autoresizingMask = [.width, .height]
        window.contentView = hostingController.view
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = .clear
        // Keep shadow rendering inside SwiftUI content; window-level shadow on a transparent
        // borderless window produces jagged outlines around the composited alpha edges.
        window.hasShadow = false
        window.isMovableByWindowBackground = false
        window.ignoresMouseEvents = true
        // Keep the detached pet visible above fullscreen apps and across spaces.
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.alphaValue = Self.quietBackgroundWindowAlpha

        super.init(window: window)

        hostingController.onPetTap = { [weak self] in
            self?.handlePetTap()
        }
        hostingController.onPetDragStarted = { [weak self] in
            self?.beginFloatingDrag()
        }
        hostingController.onPetDragChanged = { [weak self] translation in
            self?.updateFloatingDrag(translation: translation)
        }
        hostingController.onPetDragEnded = { [weak self] in
            self?.endFloatingDrag()
        }
        hostingController.onBubbleHoverChanged = { [weak self] isHovering in
            self?.handleBubbleHoverChanged(isHovering)
        }
        hostingController.onPetHoverChanged = { [weak self] isHovering in
            self?.handlePetHoverChanged(isHovering)
        }
        hostingController.onAttentionActionCompleted = { [weak self] in
            self?.dismissAttentionBubble()
        }
        hostingController.onCompletionNotificationHoverChanged = { [weak self] isHovering in
            self?.handleCompletionNotificationHover(isHovering)
        }
        hostingController.onDismissCompletionNotification = { [weak self] in
            self?.dismissActiveCompletionNotification(closeBubble: true, advanceQueue: true)
        }
        hostingController.onOpenCompletionNotificationSession = { [weak self] session in
            // ── T21 插桩：detached 宿主闭包进入 ──────────────────────
            DetachedIslandWindowController.tapTrace.notice(
                "host.detachedTap session=\(session.sessionId.prefix(8), privacy: .public)"
            )
            // ── 点谁开谁（Task 21 修正触发语义）────────────────────────
            // 消费当前弹窗（不收气泡）→ 跳该会话对话视图。
            // 点击是用户显式动作：必须以 .click 触发呈现——留在
            // .notification 触发会被 resolver 的 attention 抢占
            // 分支偷换内容，点击表现为「无反应」。
            self?.markBubbleAsUserInitiated()
            self?.dismissActiveCompletionNotification(closeBubble: false, advanceQueue: true)
            self?.viewModel.presentChat(for: session, reason: .click)
        }
        window.petMouseDownHandler = { [weak self] event in
            self?.handlePetMouseDown(event) ?? false
        }
        window.petMouseDraggedHandler = { [weak self] event in
            self?.handlePetMouseDragged(event) ?? false
        }
        window.petMouseUpHandler = { [weak self] event in
            self?.handlePetMouseUp(event) ?? false
        }
        window.petRightMouseDownHandler = { [weak self] event in
            self?.handlePetRightMouseDown(event) ?? false
        }
        window.petRightMouseUpHandler = { [weak self] event in
            self?.handlePetRightMouseUp(event) ?? false
        }

        window.delegate = self
        bindWindowSizeUpdates()
        bindPointerLocationUpdates()
        primeCompletionNotificationTracking(sessionMonitor.instances)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // ============================================================
    // MARK: - 窗口展示入口（T23：默认纯显示不抢焦点）
    // ============================================================
    /// 默认不激活应用：自动路径（如完成通知滞留后连带展示）仅
    /// orderFront 显示，绝不抢占用户当前键盘焦点；用户主动路径
    /// （拖拽 detach 等）须显式传 activatesApplication: true。
    func present(
        at origin: CGPoint,
        activatesApplication: Bool = false,
        presentsAutomaticContent: Bool = true
    ) {
        guard let window else { return }
        suppressInteraction()
        lastAppliedLayout = Self.windowLayout(
            for: viewModel,
            sessionMonitor: sessionMonitor,
            bubbleState: bubbleViewState.renderedBubbleState,
            bubblePlacement: interactionModel.bubblePlacement,
            measuredAttentionBubbleHeight: bubbleViewState.measuredAttentionBubbleHeight,
            measuredCompletionBubbleHeight: bubbleViewState.measuredCompletionBubbleHeight,
            activeCompletionNotification: activeCompletionNotification,
            guideBubbleSize: currentGuideBubbleSize
        )
        let initialFrame = NSRect(
            origin: origin,
            size: lastAppliedLayout.containerSize
        )
        window.setFrame(initialFrame, display: false)
        updateBubblePlacementForCurrentWindow()
        updateQuietBackgroundWindowOpacity(animated: false)
        showWindow(
            window,
            activatesApplication: activatesApplication
        )
        if presentsAutomaticContent {
            handleManualAttentionChange()
            maybePresentNextCompletionNotification()
            presentFloatingSettingsHintIfNeeded()
        } else {
            primeExistingAttentionTracking()
        }
    }

    /// 语义同上（T23）：默认纯显示，激活须显式请求。
    func present(
        atPetAnchor petAnchor: CGPoint,
        activatesApplication: Bool = false,
        presentsAutomaticContent: Bool = true
    ) {
        guard let window else { return }
        suppressInteraction()
        lastAppliedLayout = Self.windowLayout(
            for: viewModel,
            sessionMonitor: sessionMonitor,
            bubbleState: bubbleViewState.renderedBubbleState,
            bubblePlacement: interactionModel.bubblePlacement,
            measuredAttentionBubbleHeight: bubbleViewState.measuredAttentionBubbleHeight,
            measuredCompletionBubbleHeight: bubbleViewState.measuredCompletionBubbleHeight,
            activeCompletionNotification: activeCompletionNotification,
            guideBubbleSize: currentGuideBubbleSize,
            petAnchorScreen: petAnchor,
            availableFrame: availableFrame(for: petAnchor)
        )
        let origin = Self.windowOrigin(
            preservingPetAnchorAt: petAnchor,
            layout: lastAppliedLayout
        )
        let frame = NSRect(origin: origin, size: lastAppliedLayout.containerSize)
        window.setFrame(frame, display: false)
        updateBubblePlacementForCurrentWindow()
        updateQuietBackgroundWindowOpacity(animated: false)
        showWindow(
            window,
            activatesApplication: activatesApplication
        )
        if presentsAutomaticContent {
            handleManualAttentionChange()
            maybePresentNextCompletionNotification()
            presentFloatingSettingsHintIfNeeded()
        } else {
            primeExistingAttentionTracking()
        }
    }

    // ============================================================
    // MARK: - 窗口展示焦点策略（ForTesting 观测点）
    // ============================================================
    /// 记录最近一次 showWindow 调用的激活请求，供测试断言
    /// 「自动完成通知展示不得激活应用抢占键盘焦点」（T23）。
    private(set) var lastShowWindowActivatedApplicationForTesting: Bool?

    private func showWindow(
        _ window: NSWindow,
        activatesApplication: Bool
    ) {
        lastShowWindowActivatedApplicationForTesting = activatesApplication
        if activatesApplication {
            // ── T30 激活溯源：显式激活调用点打来源标记 ──────────────
            FocusTrace.source("detached.showWindow.activate")
            NSApp.activate(ignoringOtherApps: false)
            showWindow(nil)
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFront(nil)
        }
    }

    private func primeExistingAttentionTracking() {
        _ = manualAttentionTracker.consumeNewAttentionSession(
            from: sessionMonitor.instances
        )
    }

    var currentPetAnchor: CGPoint? {
        guard let window else { return nil }
        return Self.petAnchorScreenPoint(for: window.frame, layout: lastAppliedLayout)
    }

    var currentExpandedRoute: IslandExpandedRoute? {
        guard let bubbleContentMode = interactionModel.bubbleContentMode else { return nil }
        return DetachedIslandContentModel.route(
            for: sessionMonitor.instances,
            viewModel: viewModel,
            mode: bubbleContentMode,
            activeCompletionNotification: activeCompletionNotification
        )
    }

    func activateInteraction() {
        cancelInteractionActivation()

        interactionActivationToken = delayedWorkScheduler.schedule(
            after: interactionActivationDelay
        ) { [weak self] in
            guard let self else { return }
            self.interactionActivationToken = nil
            self.isInteractionSuppressed = false
            self.refreshMouseRouting()
        }
    }

    func updateDragPosition(
        cursorLocation: CGPoint,
        cursorWindowOffset: CGPoint
    ) {
        guard let window else { return }
        suppressInteraction()
        interactionModel.resetForDragSuppression()
        hideBubbleRenderingImmediately()
        let contentSize = window.frame.size
        let origin = Self.windowOrigin(
            for: cursorLocation,
            cursorWindowOffset: cursorWindowOffset,
            windowSize: contentSize
        )
        window.setFrameOrigin(origin)
        updateBubblePlacementForCurrentWindow()
        isPetInNotchZone = isPetAnchorInNotchZone()
    }

    func beginFloatingDrag() {
        guard floatingDragStartOrigin == nil else { return }
        cancelInteractionActivation()
        interactionModel.resetForDragSuppression()
        interactionModel.setPetDragging(true)
        updateQuietBackgroundWindowOpacity(animated: true)
        hideBubbleRenderingImmediately()
        floatingDragStartOrigin = window?.frame.origin
    }

    func updateFloatingDrag(translation: CGSize) {
        guard let window else { return }

        if floatingDragStartOrigin == nil {
            beginFloatingDrag()
        }

        guard let startOrigin = floatingDragStartOrigin else { return }
        let origin = CGPoint(
            x: startOrigin.x + translation.width,
            y: startOrigin.y + translation.height
        )
        window.setFrameOrigin(origin)
        updateBubblePlacementForCurrentWindow()
        isPetInNotchZone = isPetAnchorInNotchZone()
    }

    func endFloatingDrag() {
        floatingDragStartOrigin = nil
        interactionModel.setPetDragging(false)
        if isPetInNotchZone {
            isPetInNotchZone = false
            onRedockRequested?()
            return
        }
        if let currentPetAnchor {
            onPetAnchorChanged(currentPetAnchor)
        }
        updateQuietBackgroundWindowOpacity(animated: true)
        activateInteraction()
    }

    func endWindowDrag() {
        if isPetInNotchZone {
            isPetInNotchZone = false
            onRedockRequested?()
            return
        }
        updateQuietBackgroundWindowOpacity(animated: true)
        activateInteraction()
    }

    func handlePetSecondaryClick() {
        dismissFloatingSettingsHint()
        SettingsWindowController.shared.present()
    }

    func presentHoverBubbleForTesting() {
        let canPresentBubble = DetachedIslandContentModel.canPresentBubble(
            from: sessionMonitor.instances,
            mode: .hoverPreview,
            activeCompletionNotification: activeCompletionNotification
        )
        applyBubbleStateChange(source: .automatic) {
            interactionModel.presentHoverPreview(canPresentBubble: canPresentBubble)
        }
    }

    func togglePinnedBubbleForTesting() {
        let canPresentBubble = DetachedIslandContentModel.canPresentBubble(
            from: sessionMonitor.instances,
            mode: .pinnedList
        )
        applyBubbleStateChange(source: .userInitiated) {
            interactionModel.togglePinned(canPresentBubble: canPresentBubble)
        }
    }

    func hideBubbleForTesting() {
        applyBubbleStateChange {
            interactionModel.hidePinnedBubble()
        }
    }

    func simulatePetTapForTesting() {
        handlePetTap()
    }

    func simulateBubbleHoverForTesting(_ isHovering: Bool) {
        handleBubbleHoverChanged(isHovering)
    }

    /// 模拟宠物悬停（生产由 DetachedIslandPanelView 的 onContinuousHover 驱动）
    func simulatePetHoverForTesting(_ isHovering: Bool) {
        handlePetHoverChanged(isHovering)
    }

    /// 面板屏幕矩形（nil = 当前没有面板）
    var bubbleScreenFrameForTesting: CGRect? {
        guard let window else { return nil }
        let rect = screenBubbleFrame(for: window)
        return rect.isNull ? nil : rect
    }

    /// 宠物可见形象屏幕矩形（始终接受鼠标）
    var petVisibleScreenFrameForTesting: CGRect? {
        guard let window else { return nil }
        return screenPetVisibleFrame(for: window)
    }

    /// 宠物命中框屏幕矩形（92×scale，点击/拖拽仍按它命中）
    var petInteractionScreenFrameForTesting: CGRect? {
        guard let window else { return nil }
        return screenPetInteractionFrame(for: window)
    }

    func simulateOutsideBubbleClickForTesting(screenLocation: CGPoint) {
        handlePotentialOutsideClick(screenLocation: screenLocation)
    }

    func dismissAttentionBubble() {
        applyBubbleStateChange {
            interactionModel.hidePinnedBubble()
        }
    }

    var renderedBubbleStateForTesting: DetachedIslandBubbleState {
        bubbleViewState.renderedBubbleState
    }

    var isBubbleVisibleForTesting: Bool {
        bubbleViewState.isBubbleVisible
    }

    var isPetDraggingForTesting: Bool {
        interactionModel.isPetDragging
    }

    /// 穿透态指针探测是否在排（T32）
    var isPointerProbeActiveForTesting: Bool {
        pointerProbeToken != nil
    }

    var windowAlphaForTesting: CGFloat? {
        window?.alphaValue
    }

    func applyEnergyModeForTesting(_ mode: EnergyMode) {
        let previousEnergyMode = currentEnergyMode
        currentEnergyMode = mode
        syncPointerProbeToEnergyMode(previous: previousEnergyMode)
        updateQuietBackgroundWindowOpacity(animated: false)
    }

    func applySessionSnapshotForTesting(_ sessions: [SessionState]) {
        sessionMonitor.instances = sessions
        handleManualAttentionChange()
        handleCompletionNotificationChange(sessions)
        reconcileHighlightedSessionState()
    }

    var currentActiveCompletionNotificationForTesting: SessionCompletionNotification? {
        activeCompletionNotification
    }

    var pendingCompletionNotificationsForTesting: [SessionCompletionNotification] {
        completionNotificationRegistry.pendingNotifications
    }

    func simulateCompletionNotificationHoverForTesting(_ isHovering: Bool) {
        handleCompletionNotificationHover(isHovering)
    }

    func presentCompletionNotificationForTesting(_ notification: SessionCompletionNotification) {
        activeCompletionNotification = notification
        applyBubbleStateChange(source: .automatic) {
            interactionModel.presentHoverPreview(canPresentBubble: true)
        }
        scheduleCompletionNotificationDismissal(for: notification.id)
    }

    func dismiss() {
        cancelInteractionActivation()
        bubbleVisibilityWorkItem?.cancel()
        bubbleVisibilityWorkItem = nil
        bubbleHoverGraceWorkItem?.cancel()
        bubbleHoverGraceWorkItem = nil
        cancelPetHoverActivation()
        cancelHoverLeaveCollapse()
        cancelPointerProbe()
        isPetHovered = false
        floatingSettingsHintDismissWorkItem?.cancel()
        floatingSettingsHintDismissWorkItem = nil
        completionNotificationDismissWorkItem?.cancel()
        completionNotificationDismissWorkItem = nil
        delayedManualAttentionWorkItem?.cancel()
        delayedManualAttentionWorkItem = nil
        outsideClickMonitor?.stop()
        outsideClickMonitor = nil
        floatingDragStartOrigin = nil
        interactionModel.setPetDragging(false)
        window?.orderOut(nil)
        activeCompletionNotification = nil
        window?.alphaValue = Self.interactiveWindowAlpha
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // 窗口要关了：穿透态探测没有继续的理由（T32）
        cancelPointerProbe()
        onClose()
        return false
    }

    // MARK: - T30 激活溯源：窗口成为 key 时记一行
    func windowDidBecomeKey(_ notification: Notification) {
        FocusTrace.becameKey(window: "detached")
    }

    private func bindWindowSizeUpdates() {
        viewModel.$contentType
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.scheduleWindowSizeUpdate()
            }
            .store(in: &cancellables)

        sessionMonitor.$instances
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] instances in
                self?.handleManualAttentionChange()
                self?.handleCompletionNotificationChange(instances)
                self?.reconcileHighlightedSessionState()
                self?.reconcileBubbleStateWithAvailableContent()
                self?.scheduleWindowSizeUpdate()
            }
            .store(in: &cancellables)

        bubbleViewState.$measuredAttentionBubbleHeight
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.scheduleWindowSizeUpdate()
            }
            .store(in: &cancellables)

        bubbleViewState.$measuredCompletionBubbleHeight
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.scheduleWindowSizeUpdate()
            }
            .store(in: &cancellables)

        interactionModel.$bubbleState
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] bubbleState in
                self?.syncBubblePresentation(to: bubbleState)
                self?.syncOutsideClickMonitor()
                self?.reconcileHighlightedSessionState()
                if bubbleState == .hidden {
                    self?.maybePresentNextCompletionNotification()
                }
            }
            .store(in: &cancellables)

        interactionModel.$bubblePlacement
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.scheduleWindowSizeUpdate()
            }
            .store(in: &cancellables)

        interactionModel.$isPetDragging
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateQuietBackgroundWindowOpacity(animated: true)
            }
            .store(in: &cancellables)

        energyModePublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] mode in
                guard let self else { return }
                let previousEnergyMode = self.currentEnergyMode
                self.currentEnergyMode = mode
                self.syncPointerProbeToEnergyMode(previous: previousEnergyMode)
                self.updateQuietBackgroundWindowOpacity(animated: true)
            }
            .store(in: &cancellables)

        AppSettings.shared.$notchDisplayMode
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.reconcileHighlightedSessionState()
                self?.reconcileBubbleStateWithAvailableContent()
                self?.scheduleWindowSizeUpdate()
            }
            .store(in: &cancellables)

        AppSettings.shared.$floatingPetScale
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.scheduleWindowSizeUpdate()
            }
            .store(in: &cancellables)

        AppSettings.shared.$autoOpenCompletionPanel
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isEnabled in
                guard let self else { return }
                if !isEnabled {
                    self.removeCompletionNotifications(
                        matching: { $0 == .completed || $0 == .ended },
                        keepBubbleOpen: false
                    )
                } else {
                    self.maybePresentNextCompletionNotification()
                }
            }
            .store(in: &cancellables)

        AppSettings.shared.$autoOpenCompactedNotificationPanel
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isEnabled in
                guard let self else { return }
                if !isEnabled {
                    self.removeCompletionNotifications(
                        matching: { $0 == .compacted },
                        keepBubbleOpen: false
                    )
                } else {
                    self.maybePresentNextCompletionNotification()
                }
            }
            .store(in: &cancellables)

        AppSettings.shared.$temporarilyMuteNotificationsUntil
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] mutedUntil in
                guard let self,
                      AppSettings.isNotificationMuteActive(until: mutedUntil) else { return }
                self.clearCompletionNotifications(keepBubbleOpen: false)
            }
            .store(in: &cancellables)
    }

    // ============================================================
    // MARK: - 指针位置与鼠标路由（T30）
    //
    // 指针位置来自全局鼠标位置流（生产：EventMonitors.mouseRouting-
    // Location；测试：可控 subject，均在主线程送出）。窗口是否接受
    // 鼠标由纯函数 DetachedIslandMouseRouting 判定：宠物可见形象
    // 始终接受；面板仅在「就绪」态接受；其余透明区域一律穿透，
    // 点击与滚轮直接落到下面的窗口。
    // ============================================================
    private func bindPointerLocationUpdates() {
        guard let pointerLocationPublisher else { return }

        pointerLocationPublisher
            .sink { [weak self] location in
                self?.handlePointerLocationUpdate(location)
            }
            .store(in: &cancellables)
    }

    private func handlePointerLocationUpdate(
        _ location: CGPoint,
        trigger: MouseRoutingTrigger = .state
    ) {
        pointerLocation = location
        updatePetHoverFromPointerLocation(location)
        updateAutoPanelReadiness(pointerLocation: location)
        updateHoverLeaveCollapse(pointerLocation: location)
        refreshMouseRouting(trigger: trigger)
    }

    /// 几何兜底：指针已离开宠物可见形象时按「未悬停」处理
    ///
    /// 窗口处于鼠标穿透态时收不到 SwiftUI 的 onHover 退出事件，
    /// 只靠回调会把「指针已离开」误判成仍在宠物上，驻留计时也就
    /// 停不下来。
    private func updatePetHoverFromPointerLocation(_ location: CGPoint) {
        guard isPetHovered else { return }
        guard let window else { return }
        guard !screenPetVisibleFrame(for: window).contains(location) else { return }

        handlePetHoverChanged(false)
    }

    /// 自动展示面板的就绪态
    ///
    /// 面板刚出现时指针恰好停在面板内 → 保持未就绪（这次点击穿透，
    /// 防误点）；指针在面板内移动达到阈值 → 就绪，开始接受点击；
    /// 指针离开面板 → 退回未就绪。
    private func updateAutoPanelReadiness(pointerLocation: CGPoint) {
        switch bubblePresentationSource {
        case .userInitiated:
            isAutoPanelReady = true
            return
        case .automatic, .hoverExpanded:
            break
        case nil:
            isAutoPanelReady = false
            autoPanelMovementBaseline = nil
            return
        }

        guard let window else { return }
        let bubbleRect = screenBubbleFrame(for: window)
        guard !bubbleRect.isNull else {
            isAutoPanelReady = false
            autoPanelMovementBaseline = pointerLocation
            return
        }

        if bubbleRect.contains(pointerLocation) {
            if DetachedIslandMouseRouting.isAutoPanelReady(
                pointerLocation: pointerLocation,
                movementBaseline: autoPanelMovementBaseline
            ) {
                isAutoPanelReady = true
            }
        } else {
            isAutoPanelReady = false
            autoPanelMovementBaseline = pointerLocation
        }
    }

    /// 悬停展开的预览：指针离开「宠物 + 面板」后自动收起
    ///
    /// 只作用于悬停展开态：宠物点击展开（既有 3s 宽限）、钉住列表、
    /// 拖拽与快捷键路径都不受影响。悬停展开态下也可能显示带按钮的
    /// 审批/追问卡，因此宽限不低于 1.5s。
    private func updateHoverLeaveCollapse(pointerLocation: CGPoint) {
        guard bubblePresentationSource == .hoverExpanded else { return }
        guard let window else { return }

        let insidePet = screenPetInteractionFrame(for: window).contains(pointerLocation)
        let bubbleRect = screenBubbleFrame(for: window)
        let insideBubble = !bubbleRect.isNull && bubbleRect.contains(pointerLocation)

        if insidePet || insideBubble {
            cancelHoverLeaveCollapse()
            return
        }

        scheduleHoverLeaveCollapse()
    }

    private func scheduleHoverLeaveCollapse() {
        guard hoverLeaveGraceToken == nil else { return }

        hoverLeaveGraceToken = delayedWorkScheduler.schedule(
            after: hoverPreviewLeaveGraceDelay
        ) { [weak self] in
            guard let self else { return }
            self.hoverLeaveGraceToken = nil
            guard self.bubblePresentationSource == .hoverExpanded else { return }
            self.applyBubbleStateChange {
                self.interactionModel.hidePinnedBubble()
            }
        }
    }

    private func cancelHoverLeaveCollapse() {
        hoverLeaveGraceToken?.cancel()
        hoverLeaveGraceToken = nil
    }

    /// 按当前指针位置刷新窗口的鼠标接受状态
    ///
    /// 失败开放：拿不到指针位置时保持现状（始终接受鼠标），面板绝不
    /// 会因此点不动。
    ///
    /// T32：这里同时是穿透态指针探测的唯一接线点。窗口处于穿透态就
    /// 保证有一个探测 tick 在排（自续约）；离开穿透态、窗口不可见，或
    /// 走下面的早返回分支，都把探测撤掉。
    ///
    /// - Parameter trigger: 本次判定的触发源，只用于穿透翻转日志。
    private func refreshMouseRouting(trigger: MouseRoutingTrigger = .state) {
        guard let window else { return }
        guard window.isVisible else {
            cancelPointerProbe()
            return
        }

        if isInteractionSuppressed {
            setWindowIgnoresMouseEvents(true, trigger: trigger, pointerLocation: pointerLocation)
            cancelPointerProbe()
            return
        }

        // 拖拽期间必须保持可交互，否则宠物拖不动
        if interactionModel.isPetDragging {
            setWindowIgnoresMouseEvents(false, trigger: trigger, pointerLocation: pointerLocation)
            cancelPointerProbe()
            return
        }

        guard let pointerLocation else {
            setWindowIgnoresMouseEvents(false, trigger: trigger, pointerLocation: nil)
            cancelPointerProbe()
            return
        }

        let acceptsMouse = DetachedIslandMouseRouting.acceptsMouse(
            at: pointerLocation,
            petVisibleRect: screenPetVisibleFrame(for: window),
            bubbleRect: screenBubbleFrame(for: window),
            bubbleInteractive: isBubbleInteractive
        )
        setWindowIgnoresMouseEvents(!acceptsMouse, trigger: trigger, pointerLocation: pointerLocation)

        // T32 F2：系统休眠（屏幕睡了）期间不排探测 tick，在排的也撤掉
        if window.ignoresMouseEvents, currentEnergyMode != .systemSuspended {
            schedulePointerProbe()
        } else {
            cancelPointerProbe()
        }
    }

    /// 窗口穿透状态的唯一写入口：值变了才写窗口、才记日志
    ///
    /// T32 起穿透态下每 50ms 就会重新判定一次。同一个值反复写窗口既
    /// 没有意义，也会每秒 20 次无谓地惊动窗口服务器；翻转日志同理，
    /// 只在值真正变化时记。
    private func setWindowIgnoresMouseEvents(
        _ ignoresMouseEvents: Bool,
        trigger: MouseRoutingTrigger,
        pointerLocation: CGPoint?
    ) {
        guard let window, window.ignoresMouseEvents != ignoresMouseEvents else { return }
        window.ignoresMouseEvents = ignoresMouseEvents
        recordMouseRoutingFlip(
            ignoresMouseEvents: ignoresMouseEvents,
            trigger: trigger,
            pointerLocation: pointerLocation,
            window: window
        )
    }

    /// 面板当前是否接受点击
    private var isBubbleInteractive: Bool {
        switch bubblePresentationSource {
        case .userInitiated:
            return true
        case .automatic, .hoverExpanded:
            return isAutoPanelReady
        case nil:
            return false
        }
    }

    /// 标记当前气泡为「用户主动」展示：立即就绪，接受点击
    private func markBubbleAsUserInitiated() {
        bubblePresentationSource = .userInitiated
        isAutoPanelReady = true
        refreshMouseRouting()
    }

    /// 宠物可见形象（74×scale）屏幕矩形：始终接受鼠标
    private func screenPetVisibleFrame(for window: NSWindow) -> CGRect {
        let hitFrame = screenPetInteractionFrame(for: window)
        let metrics = DetachedIslandPanelMetrics.petMetrics()
        let inset = max(0, (metrics.petHitFrame - metrics.petVisualFrame) / 2)
        return hitFrame.insetBy(dx: inset, dy: inset)
    }

    // ══════════════════════════════════════════════════════════════
    // MARK: - T32 穿透态指针探测
    //
    // 窗口一旦进入穿透态就收不到本地鼠标事件，指针位置只能靠全局
    // mouseMoved 流刷新；而前台 App（终端、游戏）不投递 mouseMoved 时
    // 这条流会被饿死，缓存位置永远停在远处——气泡收起后宠物就再也
    // 点不动。穿透态下改为每 50ms 自己读一次实时指针位置，走同一条
    // handlePointerLocationUpdate 链路重新判定；离开穿透态即停。
    // ══════════════════════════════════════════════════════════════

    /// 排一个探测 tick；已经有在排的就不重复排
    ///
    /// 两档间隔（T32 F1）：进入穿透态后的头 2 秒走快档，之后降到慢档。
    /// 用 tick 计数而不是读时钟：时间只来自已注入的调度器，测试才能用
    /// 手动时钟确定性地验证两档。
    private func schedulePointerProbe() {
        guard pointerProbeToken == nil else { return }
        // T32 F2：系统休眠 = 屏幕睡了没人悬停，不排 tick。
        // 离开休眠时由 refreshMouseRouting 重新起步。
        guard currentEnergyMode != .systemSuspended else { return }

        pointerProbeToken = delayedWorkScheduler.schedule(
            after: pointerProbeInterval
        ) { [weak self] in
            guard let self else { return }
            self.pointerProbeToken = nil
            self.pointerProbeTickCount += 1
            self.performPointerProbe()
        }
    }

    /// 下一个 tick 该用的间隔：快档窗口内 50ms，之后 100ms
    private var pointerProbeInterval: TimeInterval {
        pointerProbeTickCount < pointerProbeFastTickLimit
            ? pointerProbeFastInterval
            : pointerProbeIdleInterval
    }

    /// 快档窗口能容纳的 tick 数
    private var pointerProbeFastTickLimit: Int {
        Int((pointerProbeFastWindow / pointerProbeFastInterval).rounded())
    }

    /// 探测 tick：读到实时位置就沿指针流的同一条链路重新判定；读不到
    /// （nil）就按缓存位置重新接线。续不续约统一由 refreshMouseRouting
    /// 末尾决定，这里不另立判断。
    private func performPointerProbe() {
        if let location = livePointerLocation() {
            handlePointerLocationUpdate(location, trigger: .probe)
        } else {
            refreshMouseRouting(trigger: .probe)
        }
    }

    private func cancelPointerProbe() {
        pointerProbeToken?.cancel()
        pointerProbeToken = nil
        // 下一轮探测从快档重新起步
        pointerProbeTickCount = 0
    }

    /// 能量模式变化后同步穿透态探测（T32 F2）
    ///
    /// 只在跨过「系统休眠」边界时动手：进入休眠 → refreshMouseRouting 会
    /// 撤掉在排的 tick；离开休眠 → 重新判定一次，探测从头起步。其余模式
    /// （active / idleVisible / quietBackground / wakeGrace）不影响探测。
    private func syncPointerProbeToEnergyMode(previous: EnergyMode) {
        guard previous == .systemSuspended || currentEnergyMode == .systemSuspended else { return }
        refreshMouseRouting()
    }

    // ══════════════════════════════════════════════════════════════
    // MARK: - T32 穿透翻转日志
    //
    // 悬浮胶囊「点不动」的故障只留下结果、不留下过程。每次翻转记一行，
    // 事后从日志就能看出窗口最后一次是因什么翻成穿透的、之后有没有被
    // 探测翻回来。
    //
    // 写 focus-debug.log（与跳转失败诊断同一个文件）：统一日志的
    // info / debug 级别不落盘，事后取证拿不到。落盘是 actor 上的磁盘
    // IO，用 Task 包一层，不占主线程，探测 tick 路径上也不 await。
    // ══════════════════════════════════════════════════════════════

    /// 鼠标路由判定的触发源
    private enum MouseRoutingTrigger {
        /// 状态变化：气泡出现 / 收起、指针流更新、窗口尺寸变化、交互抑制……
        case state
        /// 穿透态指针探测
        case probe

        /// 日志里的取值
        var logValue: String {
            switch self {
            case .state: return "state"
            case .probe: return "probe"
            }
        }
    }

    /// 记一行穿透翻转日志；只在 setWindowIgnoresMouseEvents 里值变化时被调
    private func recordMouseRoutingFlip(
        ignoresMouseEvents: Bool,
        trigger: MouseRoutingTrigger,
        pointerLocation: CGPoint?,
        window: NSWindow
    ) {
        let message = Self.mouseRoutingLogMessage(
            ignoresMouseEvents: ignoresMouseEvents,
            trigger: trigger.logValue,
            pointerLocation: pointerLocation,
            petVisibleRect: screenPetVisibleFrame(for: window),
            bubbleRect: screenBubbleFrame(for: window),
            bubbleInteractive: isBubbleInteractive
        )
        Task {
            await FocusDiagnosticsStore.shared.record(message)
        }
    }

    /// 翻转日志的正文
    ///
    ///     mouse-routing ignores=<true|false> trigger=<state|probe> pointer=<x,y>
    ///       petVisible=<bool> bubbleInteractive=<bool> bubbleContains=<bool>
    ///
    /// 指针位置取整到 pt；没有指针位置时写 nil，三个几何判定均为 false。
    /// 没有面板时 bubbleRect 是 null 矩形，contains 恒为 false。
    private static func mouseRoutingLogMessage(
        ignoresMouseEvents: Bool,
        trigger: String,
        pointerLocation: CGPoint?,
        petVisibleRect: CGRect,
        bubbleRect: CGRect,
        bubbleInteractive: Bool
    ) -> String {
        let pointer = pointerLocation.map { "\(Int($0.x.rounded())),\(Int($0.y.rounded()))" } ?? "nil"
        let petVisible = pointerLocation.map { petVisibleRect.contains($0) } ?? false
        let bubbleContains = pointerLocation.map { bubbleRect.contains($0) } ?? false
        return "mouse-routing ignores=\(ignoresMouseEvents) trigger=\(trigger) pointer=\(pointer) petVisible=\(petVisible) bubbleInteractive=\(bubbleInteractive) bubbleContains=\(bubbleContains)"
    }

    private func scheduleWindowSizeUpdate() {
        hasPendingWindowSizeUpdate = true
        guard !isWindowSizeUpdateScheduled else { return }
        isWindowSizeUpdateScheduled = true

        DispatchQueue.main.async { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isWindowSizeUpdateScheduled = false
                self.applyPendingWindowSizeUpdate()
            }
        }
    }

    private func applyPendingWindowSizeUpdate() {
        applyPendingWindowSizeUpdate(renderedBubbleState: bubbleViewState.renderedBubbleState)
    }

    private func applyPendingWindowSizeUpdate(renderedBubbleState: DetachedIslandBubbleState) {
        guard let window else { return }
        guard hasPendingWindowSizeUpdate else { return }

        if isApplyingWindowSizeUpdate {
            scheduleWindowSizeUpdate()
            return
        }

        hasPendingWindowSizeUpdate = false
        let currentFrame = window.frame
        let petAnchorScreen = Self.petAnchorScreenPoint(
            for: currentFrame,
            layout: lastAppliedLayout
        )
        let newLayout = Self.windowLayout(
            for: viewModel,
            sessionMonitor: sessionMonitor,
            bubbleState: renderedBubbleState,
            bubblePlacement: interactionModel.bubblePlacement,
            measuredAttentionBubbleHeight: bubbleViewState.measuredAttentionBubbleHeight,
            measuredCompletionBubbleHeight: bubbleViewState.measuredCompletionBubbleHeight,
            activeCompletionNotification: activeCompletionNotification,
            guideBubbleSize: currentGuideBubbleSize,
            petAnchorScreen: petAnchorScreen,
            availableFrame: availableFrame(for: petAnchorScreen)
        )
        interactionModel.setBubblePlacement(newLayout.bubblePlacement)
        let newOrigin = Self.windowOrigin(
            preservingPetAnchorAt: petAnchorScreen,
            layout: newLayout
        )
        let targetFrame = NSRect(origin: newOrigin, size: newLayout.containerSize)

        guard !Self.framesMatch(currentFrame, targetFrame) else {
            lastAppliedLayout = newLayout
            return
        }

        isApplyingWindowSizeUpdate = true
        window.setFrame(targetFrame, display: false, animate: false)
        isApplyingWindowSizeUpdate = false
        lastAppliedLayout = newLayout
        // 窗口 frame 变了：面板区域随之变化，重新判定鼠标路由
        refreshMouseRouting()

        if hasPendingWindowSizeUpdate {
            scheduleWindowSizeUpdate()
        }
    }

    static func windowLayout(
        for viewModel: NotchViewModel,
        sessionMonitor: SessionMonitor,
        bubbleState: DetachedIslandBubbleState = .hidden,
        bubblePlacement: DetachedIslandBubblePlacement = .topLeft,
        measuredAttentionBubbleHeight: CGFloat? = nil,
        measuredCompletionBubbleHeight: CGFloat? = nil,
        activeCompletionNotification: SessionCompletionNotification? = nil,
        guideBubbleSize: CGSize? = nil,
        petAnchorScreen: CGPoint? = nil,
        availableFrame: CGRect? = nil
    ) -> DetachedIslandWindowLayout {
        let additionalFooterHeight: CGFloat = {
            guard AppSettings.showUsage,
                  let mode = DetachedIslandBubbleContentMode(bubbleState: bubbleState) else {
                return 0
            }

            let providers = UsageSummaryPresenter.providers(
                claudeSnapshot: sessionMonitor.claudeUsageSnapshot,
                codexSnapshot: sessionMonitor.codexUsageSnapshot,
                mode: AppSettings.usageValueMode,
                locale: AppSettings.shared.locale
            )
            let route = DetachedIslandContentModel.route(
                for: sessionMonitor.instances,
                viewModel: viewModel,
                mode: mode,
                activeCompletionNotification: activeCompletionNotification
            )

            return UsageSummaryPresenter.shouldShowSummary(
                for: route,
                showUsage: AppSettings.showUsage,
                providers: providers
            ) ? DetachedIslandPanelMetrics.usageFooterReservedHeight : 0
        }()

        return DetachedIslandContentModel.layout(
            for: sessionMonitor.instances,
            viewModel: viewModel,
            bubbleState: bubbleState,
            bubblePlacement: bubblePlacement,
            measuredAttentionBubbleHeight: measuredAttentionBubbleHeight,
            measuredCompletionBubbleHeight: measuredCompletionBubbleHeight,
            additionalFooterHeight: additionalFooterHeight,
            activeCompletionNotification: activeCompletionNotification,
            guideBubbleSize: guideBubbleSize,
            petScreenAnchor: petAnchorScreen,
            availableFrame: availableFrame
        )
    }

    static func windowSize(
        for viewModel: NotchViewModel,
        sessionMonitor: SessionMonitor,
        bubbleState: DetachedIslandBubbleState = .hidden,
        bubblePlacement: DetachedIslandBubblePlacement = .topLeft,
        measuredAttentionBubbleHeight: CGFloat? = nil,
        measuredCompletionBubbleHeight: CGFloat? = nil,
        activeCompletionNotification: SessionCompletionNotification? = nil,
        guideBubbleSize: CGSize? = nil,
        petAnchorScreen: CGPoint? = nil,
        availableFrame: CGRect? = nil
    ) -> CGSize {
        windowLayout(
            for: viewModel,
            sessionMonitor: sessionMonitor,
            bubbleState: bubbleState,
            bubblePlacement: bubblePlacement,
            measuredAttentionBubbleHeight: measuredAttentionBubbleHeight,
            measuredCompletionBubbleHeight: measuredCompletionBubbleHeight,
            activeCompletionNotification: activeCompletionNotification,
            guideBubbleSize: guideBubbleSize,
            petAnchorScreen: petAnchorScreen,
            availableFrame: availableFrame
        ).containerSize
    }

    static func windowOrigin(
        for cursorLocation: CGPoint,
        cursorWindowOffset: CGPoint,
        windowSize: CGSize
    ) -> CGPoint {
        CGPoint(
            x: cursorLocation.x - cursorWindowOffset.x,
            y: cursorLocation.y - min(cursorWindowOffset.y, windowSize.height)
        )
    }

    static func defaultPetAnchor(
        in visibleFrame: CGRect,
        alignedTo activeWindowFrame: CGRect? = nil
    ) -> CGPoint {
        let halfPet = DetachedIslandPanelMetrics.petMetrics().petHitFrame / 2
        let referenceFrame = activeWindowFrame?
            .intersection(visibleFrame)
            .nilIfEmpty ?? visibleFrame

        return CGPoint(
            x: referenceFrame.maxX - defaultTrailingInset - halfPet,
            y: referenceFrame.minY + defaultBottomInset + halfPet
        )
    }

    static func clampedPetAnchor(
        _ petAnchor: CGPoint,
        in visibleFrame: CGRect
    ) -> CGPoint {
        let halfPet = DetachedIslandPanelMetrics.petMetrics().petHitFrame / 2
        let minX = visibleFrame.minX + halfPet
        let maxX = visibleFrame.maxX - halfPet
        let minY = visibleFrame.minY + halfPet
        let maxY = visibleFrame.maxY - halfPet

        let resolvedX = minX <= maxX
            ? min(max(petAnchor.x, minX), maxX)
            : visibleFrame.midX
        let resolvedY = minY <= maxY
            ? min(max(petAnchor.y, minY), maxY)
            : visibleFrame.midY

        return CGPoint(x: resolvedX, y: resolvedY)
    }

    static func floatingPetAnchor(
        from petAnchor: CGPoint,
        in visibleFrame: CGRect
    ) -> FloatingPetAnchor {
        let clampedAnchor = clampedPetAnchor(petAnchor, in: visibleFrame)
        let xRatio = visibleFrame.width > 0
            ? (clampedAnchor.x - visibleFrame.minX) / visibleFrame.width
            : 0.5
        let yRatio = visibleFrame.height > 0
            ? (clampedAnchor.y - visibleFrame.minY) / visibleFrame.height
            : 0.5

        return FloatingPetAnchor(
            xRatio: Double(xRatio),
            yRatio: Double(yRatio)
        )
    }

    static func petAnchor(
        from storedAnchor: FloatingPetAnchor?,
        in visibleFrame: CGRect,
        defaultWindowFrame: CGRect? = nil
    ) -> CGPoint {
        guard let storedAnchor else {
            return clampedPetAnchor(
                defaultPetAnchor(
                    in: visibleFrame,
                    alignedTo: defaultWindowFrame
                ),
                in: visibleFrame
            )
        }

        let rawAnchor = CGPoint(
            x: visibleFrame.minX + (CGFloat(storedAnchor.xRatio) * visibleFrame.width),
            y: visibleFrame.minY + (CGFloat(storedAnchor.yRatio) * visibleFrame.height)
        )
        return clampedPetAnchor(rawAnchor, in: visibleFrame)
    }

    static func petAnchorScreenPoint(
        for frame: NSRect,
        layout: DetachedIslandWindowLayout
    ) -> CGPoint {
        CGPoint(
            x: frame.minX + layout.petAnchorInWindow.x,
            y: frame.maxY - layout.petAnchorInWindow.y
        )
    }

    static func windowOrigin(
        preservingPetAnchorAt petAnchorScreen: CGPoint,
        layout: DetachedIslandWindowLayout
    ) -> CGPoint {
        CGPoint(
            x: petAnchorScreen.x - layout.petAnchorInWindow.x,
            y: petAnchorScreen.y - (layout.containerSize.height - layout.petAnchorInWindow.y)
        )
    }

    static func petInteractionFrame(
        for layout: DetachedIslandWindowLayout
    ) -> CGRect {
        CGRect(
            x: layout.petFrame.minX,
            y: layout.containerSize.height - layout.petFrame.maxY,
            width: layout.petFrame.width,
            height: layout.petFrame.height
        )
    }

    static func floatingDragTranslation(
        from start: CGPoint,
        to current: CGPoint
    ) -> CGSize {
        CGSize(
            width: current.x - start.x,
            height: current.y - start.y
        )
    }

    private static func framesMatch(_ lhs: NSRect, _ rhs: NSRect) -> Bool {
        abs(lhs.origin.x - rhs.origin.x) < 0.5 &&
        abs(lhs.origin.y - rhs.origin.y) < 0.5 &&
        abs(lhs.size.width - rhs.size.width) < 0.5 &&
        abs(lhs.size.height - rhs.size.height) < 0.5
    }

    private func suppressInteraction() {
        cancelInteractionActivation()
        isInteractionSuppressed = true
        setWindowIgnoresMouseEvents(true, trigger: .state, pointerLocation: pointerLocation)
        // 抑制期间窗口完全不接受鼠标：穿透态探测没有继续的理由
        cancelPointerProbe()
    }

    private func cancelInteractionActivation() {
        interactionActivationToken?.cancel()
        interactionActivationToken = nil
    }

    private func handlePetMouseDown(_ event: NSEvent) -> Bool {
        let point = event.locationInWindow
        guard isPointInsidePet(point) else { return false }
        petMouseDownPoint = point
        petMouseDownScreenPoint = screenPoint(for: event)
        isPetDragActive = false
        return true
    }

    private func handlePetMouseDragged(_ event: NSEvent) -> Bool {
        guard petMouseDownPoint != nil,
              let petMouseDownScreenPoint else { return false }

        let currentScreenPoint = screenPoint(for: event)
        let translation = Self.floatingDragTranslation(
            from: petMouseDownScreenPoint,
            to: currentScreenPoint
        )

        if !isPetDragActive,
           hypot(translation.width, translation.height) >= 3 {
            isPetDragActive = true
            dismissFloatingSettingsHint()
            beginFloatingDrag()
        }

        guard isPetDragActive else { return true }
        updateFloatingDrag(translation: translation)
        return true
    }

    private func handlePetMouseUp(_ event: NSEvent) -> Bool {
        defer {
            petMouseDownPoint = nil
            petMouseDownScreenPoint = nil
            isPetDragActive = false
        }

        guard petMouseDownPoint != nil else { return false }

        if isPetDragActive {
            endFloatingDrag()
            return true
        }

        guard isPointInsidePet(event.locationInWindow) else { return true }
        dismissFloatingSettingsHint()
        detachedViewController.onPetTap()
        return true
    }

    private func handlePetRightMouseDown(_ event: NSEvent) -> Bool {
        guard isPointInsidePet(event.locationInWindow) else {
            isPetSecondaryClickArmed = false
            return false
        }

        isPetSecondaryClickArmed = true
        return true
    }

    private func handlePetRightMouseUp(_ event: NSEvent) -> Bool {
        defer { isPetSecondaryClickArmed = false }
        guard isPetSecondaryClickArmed else { return false }
        guard isPointInsidePet(event.locationInWindow) else { return true }

        handlePetSecondaryClick()
        return true
    }

    private func isPointInsidePet(_ point: CGPoint) -> Bool {
        Self.petInteractionFrame(for: lastAppliedLayout).contains(point)
    }

    private func screenPoint(for event: NSEvent) -> CGPoint {
        MouseEventReplay.appKitScreenLocation(
            for: event,
            fallbackScreenLocation: NSEvent.mouseLocation
        )
    }

    private func isPetAnchorInNotchZone() -> Bool {
        guard let petAnchor = currentPetAnchor else { return false }
        let targetRect: CGRect
        if viewModel.shouldHideWindowPresentation {
            let screenRect = viewModel.screenRect
            targetRect = CGRect(
                x: screenRect.midX - 80,
                y: screenRect.maxY - 60,
                width: 160,
                height: 60
            )
        } else {
            targetRect = viewModel.closedScreenRect.insetBy(dx: -30, dy: -30)
        }
        return targetRect.contains(petAnchor)
    }

    private func syncBubblePresentation(to targetState: DetachedIslandBubbleState) {
        bubbleVisibilityWorkItem?.cancel()
        bubbleVisibilityWorkItem = nil
        updateQuietBackgroundWindowOpacity(animated: true)

        switch targetState {
        case .hidden:
            cancelBubbleHoverGraceTimer()
            hideBubblePresentation()
        case .hoverPreview, .pinned:
            showBubblePresentation(targetState)
        }
    }

    private func showBubblePresentation(_ targetState: DetachedIslandBubbleState) {
        bubbleViewState.prepareLayout(for: targetState)
        applyWindowSizeUpdateImmediately()
        withAnimation(.easeInOut(duration: bubbleViewState.bubbleFadeDuration)) {
            bubbleViewState.setBubbleVisible(true)
        }
    }

    private func hideBubbleRenderingImmediately() {
        bubbleVisibilityWorkItem?.cancel()
        bubbleVisibilityWorkItem = nil
        cancelBubbleHoverGraceTimer()
        bubbleViewState.setBubbleVisible(false)
        applyWindowSizeUpdateImmediately(renderedBubbleState: .hidden)
        bubbleViewState.prepareLayout(for: .hidden)
    }

    private func hideBubblePresentation() {
        guard bubbleViewState.renderedBubbleState != .hidden else {
            hideBubbleRenderingImmediately()
            return
        }

        withAnimation(.easeInOut(duration: bubbleViewState.bubbleFadeDuration)) {
            bubbleViewState.setBubbleVisible(false)
        }

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.bubbleVisibilityWorkItem = nil
            guard self.interactionModel.bubbleState == .hidden else { return }
            self.applyWindowSizeUpdateImmediately(renderedBubbleState: .hidden)
            self.bubbleViewState.prepareLayout(for: .hidden)
            self.updateQuietBackgroundWindowOpacity(animated: true)
        }

        bubbleVisibilityWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + bubbleViewState.bubbleFadeDuration,
            execute: workItem
        )
    }

    private func applyWindowSizeUpdateImmediately(
        renderedBubbleState: DetachedIslandBubbleState? = nil
    ) {
        hasPendingWindowSizeUpdate = true
        applyPendingWindowSizeUpdate(
            renderedBubbleState: renderedBubbleState ?? bubbleViewState.renderedBubbleState
        )
    }

    /// 变更气泡状态
    ///
    /// - Parameters:
    ///   - source: 气泡出现的原因，决定面板是否已就绪（是否立即
    ///     接受点击）；nil 表示不改变来源（收起或内容换卡）。
    ///   - change: 对 DetachedIslandInteractionModel 的状态变更。
    ///
    /// `source` 放在闭包之前：`applyBubbleStateChange(source: .automatic) { … }`
    /// 的尾随闭包才能前向匹配到最后一个参数。
    private func applyBubbleStateChange(
        source: DetachedIslandBubblePresentationSource? = nil,
        _ change: () -> Void
    ) {
        let previousState = interactionModel.bubbleState
        change()
        let currentState = interactionModel.bubbleState

        updateBubblePresentationSource(
            from: previousState,
            to: currentState,
            source: source
        )

        syncBubblePresentation(to: currentState)
        syncOutsideClickMonitor()
        reconcileHighlightedSessionState()
        recordBubbleTelemetryTransition(from: previousState, to: currentState)
        // 气泡出现/收起都会改变面板区域：重新判定鼠标路由
        refreshMouseRouting()
    }

    /// 维护气泡展示来源与就绪态
    ///
    /// 面板「新出现」时按来源重置就绪态：用户主动 → 立即就绪；自动展示 →
    /// 未就绪（指针在面板内移动后才接受点击）。面板已在屏上时内容换卡
    /// 不夺回鼠标：就绪态只由指针位置决定。
    private func updateBubblePresentationSource(
        from previousState: DetachedIslandBubbleState,
        to currentState: DetachedIslandBubbleState,
        source: DetachedIslandBubblePresentationSource?
    ) {
        guard currentState != .hidden else {
            bubblePresentationSource = nil
            isAutoPanelReady = false
            autoPanelMovementBaseline = nil
            cancelHoverLeaveCollapse()
            return
        }

        guard let source else { return }

        bubblePresentationSource = source

        guard previousState == .hidden else { return }

        switch source {
        case .userInitiated:
            isAutoPanelReady = true
        case .automatic, .hoverExpanded:
            isAutoPanelReady = false
        }
        autoPanelMovementBaseline = pointerLocation
    }

    private var shouldDimForQuietBackground: Bool {
        currentEnergyMode == .quietBackground
            && interactionModel.bubbleState == .hidden
            && !interactionModel.isPetDragging
            && activeCompletionNotification == nil
    }

    private func updateQuietBackgroundWindowOpacity(animated: Bool) {
        guard let window else { return }
        let targetAlpha = shouldDimForQuietBackground
            ? Self.quietBackgroundWindowAlpha
            : Self.interactiveWindowAlpha
        guard abs(window.alphaValue - targetAlpha) > 0.01 else { return }

        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                window.animator().alphaValue = targetAlpha
            }
        } else {
            window.alphaValue = targetAlpha
        }
    }

    private func recordBubbleTelemetryTransition(
        from previousState: DetachedIslandBubbleState,
        to currentState: DetachedIslandBubbleState
    ) {
        guard previousState != currentState else { return }

        if previousState == .hidden, currentState != .hidden {
            let openSource = currentState == .hoverPreview ? "hover" : "click"
            let contentRoute = telemetryContentRoute(for: currentState)
            Task {
                await TelemetryService.shared.recordIslandOpened(
                    openSource: openSource,
                    contentRoute: contentRoute,
                    presentation: "detached"
                )
            }
            return
        }

        if previousState != .hidden, currentState == .hidden {
            let openSource = previousState == .hoverPreview ? "hover" : "click"
            let contentRoute = telemetryContentRoute(for: previousState)
            Task {
                await TelemetryService.shared.recordIslandClosed(
                    openSource: openSource,
                    contentRoute: contentRoute,
                    presentation: "detached"
                )
            }
        }
    }

    private func telemetryContentRoute(for bubbleState: DetachedIslandBubbleState) -> String {
        if activeCompletionNotification != nil {
            return "completion_notification"
        }
        if IslandExpandedRouteResolver.highestPriorityAttentionSession(from: sessionMonitor.instances) != nil {
            return "attention"
        }

        switch bubbleState {
        case .hidden:
            return "none"
        case .hoverPreview:
            return "session_preview"
        case .pinned:
            return "session_list"
        }
    }

    private func handlePetTap() {
        let canPresentPreview = DetachedIslandContentModel.canPresentBubble(
            from: sessionMonitor.instances,
            mode: .hoverPreview,
            activeCompletionNotification: activeCompletionNotification
        )
        let canPresentPinnedBubble = DetachedIslandContentModel.canPresentBubble(
            from: sessionMonitor.instances,
            mode: .pinnedList
        )
        let previousBubbleState = interactionModel.bubbleState

        applyBubbleStateChange(source: .userInitiated) {
            interactionModel.togglePrimaryBubble(
                canPresentPreview: canPresentPreview,
                canPresentPinnedBubble: canPresentPinnedBubble
            )
        }

        handlePrimaryBubbleTapTransition(
            from: previousBubbleState,
            to: interactionModel.bubbleState
        )
    }

    private func presentExistingAttentionIfNeeded() {
        guard !shouldSuppressAttentionAutoOpen() else { return }
        guard interactionModel.bubbleState != .pinned else { return }
        // ── T30：自动触发不得带出对话面板 ──────────────────────────
        // 用户点完成气泡进对话后 contentType 会停在 .chat；此时任何
        // 自动触发（审批追问展开）都不得把整块对话面板自动弹出来。
        guard case .instances = viewModel.contentType else { return }
        guard DetachedIslandContentModel.canPresentBubble(
            from: sessionMonitor.instances,
            mode: .hoverPreview,
            activeCompletionNotification: activeCompletionNotification
        ) else {
            return
        }
        guard IslandExpandedRouteResolver.highestPriorityAttentionSession(
            from: sessionMonitor.instances
        ) != nil else {
            return
        }

        applyBubbleStateChange(source: .automatic) {
            interactionModel.presentHoverPreview(canPresentBubble: true)
        }
    }

    private func handleManualAttentionChange() {
        guard let targetSession = manualAttentionTracker.consumeNewAttentionSession(
            from: sessionMonitor.instances,
            suppressAutoOpen: interactionModel.bubbleState != .pinned && shouldSuppressAttentionAutoOpen()
        ) else {
            scheduleDelayedManualAttentionPresentationIfNeeded()
            return
        }

        scheduleDelayedManualAttentionPresentationIfNeeded()

        // 远程回放新鲜度闸门（Task 28）：过期事件的 attention 只更新
        // 状态与徽标，不再自动展开提示。tracker 的边沿已在上面
        // consume 中照常消化，之后空闲不会重放旧通知。
        if !targetSession.hasFreshNotificationActivity() {
            return
        }

        dismissActiveCompletionNotification(closeBubble: false, advanceQueue: false)

        if interactionModel.bubbleState == .pinned {
            updateHighlightedSessionStableID(targetSession.stableId)
            return
        }

        updateHighlightedSessionStableID(nil)
        presentExistingAttentionIfNeeded()
    }

    private func scheduleDelayedManualAttentionPresentationIfNeeded() {
        delayedManualAttentionWorkItem?.cancel()
        delayedManualAttentionWorkItem = nil

        guard let readyAt = manualAttentionTracker.nextDelayedAttentionDate(
            from: sessionMonitor.instances
        ) else {
            return
        }

        let delay = max(0, readyAt.timeIntervalSinceNow)
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.delayedManualAttentionWorkItem = nil
            self.handleManualAttentionChange()
        }
        delayedManualAttentionWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func reconcileHighlightedSessionState() {
        guard interactionModel.bubbleState == .pinned else {
            updateHighlightedSessionStableID(nil)
            return
        }

        guard let highlightedSessionStableID else { return }

        guard let session = sessionMonitor.instances.first(where: {
            $0.stableId == highlightedSessionStableID
        }), session.needsManualAttention else {
            updateHighlightedSessionStableID(nil)
            return
        }
    }

    private func updateHighlightedSessionStableID(_ stableID: String?) {
        guard highlightedSessionStableID != stableID else { return }
        highlightedSessionStableID = stableID
        bubbleViewState.highlightedSessionStableID = stableID
    }

    private func reconcileBubbleStateWithAvailableContent() {
        switch interactionModel.bubbleState {
        case .hidden:
            return
        case .hoverPreview:
            // 点击完成通知打开的会话面板由用户显式持有——contentType
            // 已指向 .chat，不得以「无通知/无 attention」为由收起气泡
            if case .chat = viewModel.contentType { return }
            guard DetachedIslandContentModel.canPresentBubble(
                from: sessionMonitor.instances,
                mode: .hoverPreview,
                activeCompletionNotification: activeCompletionNotification
            ) else {
                applyBubbleStateChange {
                    interactionModel.hidePinnedBubble()
                }
                return
            }
        case .pinned:
            guard DetachedIslandContentModel.canPresentBubble(
                from: sessionMonitor.instances,
                mode: .pinnedList
            ) else {
                applyBubbleStateChange {
                    interactionModel.hidePinnedBubble()
                }
                return
            }
        }
    }

    private func syncOutsideClickMonitor() {
        let shouldMonitorOutsideClicks = interactionModel.bubbleState == .pinned
            || interactionModel.bubbleState == .hoverPreview

        if shouldMonitorOutsideClicks {
            guard outsideClickMonitor == nil else { return }
            let monitor = EventMonitor(mask: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                self?.handlePotentialOutsideClick(event)
            }
            monitor.start()
            outsideClickMonitor = monitor
        } else {
            outsideClickMonitor?.stop()
            outsideClickMonitor = nil
        }
    }

    private func handlePotentialOutsideClick(_ event: NSEvent) {
        let eventLocation = MouseEventReplay.appKitScreenLocation(
            for: event,
            fallbackScreenLocation: NSEvent.mouseLocation
        )
        handlePotentialOutsideClick(screenLocation: eventLocation)
    }

    private func handlePotentialOutsideClick(screenLocation eventLocation: CGPoint) {
        guard interactionModel.bubbleState != .hidden,
              let window else { return }

        // 就绪面板内部的点击由面板自己消费，不会走到这里；
        // 未就绪面板（自动展示且指针未动过）的点击会穿透到别的 App，
        // 同样按「点了外面」收起，避免面板一直压在别人的工作区上。
        if isBubbleInteractive,
           screenBubbleFrame(for: window).contains(eventLocation) {
            return
        }

        if screenPetInteractionFrame(for: window).contains(eventLocation) {
            return
        }

        applyBubbleStateChange {
            interactionModel.hidePinnedBubble()
        }
    }

    private func handlePrimaryBubbleTapTransition(
        from previousState: DetachedIslandBubbleState,
        to currentState: DetachedIslandBubbleState
    ) {
        if currentState != .hidden {
            dismissFloatingSettingsHint()
        }

        guard previousState == .hidden else {
            cancelBubbleHoverGraceTimer()
            return
        }

        guard currentState != .hidden else {
            cancelBubbleHoverGraceTimer()
            return
        }

        scheduleBubbleHoverGraceTimer()
    }

    private func handleBubbleHoverChanged(_ isHovering: Bool) {
        guard isHovering else { return }
        cancelBubbleHoverGraceTimer()
    }

    // ══════════════════════════════════════════════════════════════
    // MARK: 宠物悬停弹出（T13 · 移除 notchOpenTrigger 门控）
    //
    // 悬停驻留后弹出活动会话预览（与 docked hover 手感一致）；
    // 点击/通知弹出保持原语义。悬停离开即取消未触发的驻留计时；
    // 弹出前复查气泡仍隐藏且存在可展示内容（活动会话/待处理通知）。
    // ══════════════════════════════════════════════════════════════
    private func handlePetHoverChanged(_ isHovering: Bool) {
        // ── T32：同态重入直接忽略 ──────────────────────────────────
        // T30 起宠物上的悬停走 onContinuousHover：指针在可见形象内每移动
        // 一下都会以 true 重入。不去重的话 0.6s 驻留会被一路重排，指针
        // 只要还在动预览就永远弹不出来（T30 之前的 onHover 只在进入时
        // 触发一次）。
        guard isHovering != isPetHovered else { return }
        isPetHovered = isHovering
        guard isHovering else {
            cancelPetHoverActivation()
            return
        }

        guard DetachedIslandContentModel.shouldPresentPetHoverPreview(
            bubbleState: interactionModel.bubbleState,
            isPetDragging: interactionModel.isPetDragging
        ) else {
            return
        }

        schedulePetHoverActivation()
    }

    private func schedulePetHoverActivation() {
        cancelPetHoverActivation()

        petHoverActivationToken = delayedWorkScheduler.schedule(
            after: DetachedIslandPanelMetrics.petHoverActivationDelay
        ) { [weak self] in
            guard let self else { return }
            self.petHoverActivationToken = nil
            guard self.isPetHovered else { return }
            guard DetachedIslandContentModel.shouldPresentPetHoverPreview(
                bubbleState: self.interactionModel.bubbleState,
                isPetDragging: self.interactionModel.isPetDragging
            ) else {
                return
            }
            // ── T30：自动触发不得带出对话面板 ──────────────────────
            guard case .instances = self.viewModel.contentType else { return }

            let canPresentBubble = DetachedIslandContentModel.canPresentBubble(
                from: self.sessionMonitor.instances,
                mode: .hoverPreview,
                activeCompletionNotification: self.activeCompletionNotification
            )
            guard canPresentBubble else { return }

            self.applyBubbleStateChange(source: .hoverExpanded) {
                self.interactionModel.presentHoverPreview(canPresentBubble: true)
            }
        }
    }

    private func cancelPetHoverActivation() {
        petHoverActivationToken?.cancel()
        petHoverActivationToken = nil
    }

    private func scheduleBubbleHoverGraceTimer() {
        cancelBubbleHoverGraceTimer()

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.bubbleHoverGraceWorkItem = nil
            guard self.interactionModel.bubbleState != .hidden else { return }
            self.applyBubbleStateChange {
                self.interactionModel.hidePinnedBubble()
            }
        }

        bubbleHoverGraceWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + bubbleHoverGraceDelay,
            execute: workItem
        )
    }

    private func cancelBubbleHoverGraceTimer() {
        bubbleHoverGraceWorkItem?.cancel()
        bubbleHoverGraceWorkItem = nil
    }

    private func presentFloatingSettingsHintIfNeeded() {
        guard AppSettings.floatingPetSettingsHintPending else { return }

        AppSettings.floatingPetSettingsHintPending = false
        floatingSettingsHintDismissWorkItem?.cancel()
        interactionModel.setSettingsHintVisible(true)
        scheduleWindowSizeUpdate()

        let workItem = DispatchWorkItem { [weak self] in
            self?.dismissFloatingSettingsHint()
        }
        floatingSettingsHintDismissWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: workItem)
    }

    private func dismissFloatingSettingsHint() {
        floatingSettingsHintDismissWorkItem?.cancel()
        floatingSettingsHintDismissWorkItem = nil
        guard interactionModel.isSettingsHintVisible else { return }
        interactionModel.setSettingsHintVisible(false)
        scheduleWindowSizeUpdate()
    }

    private func screenBubbleFrame(for window: NSWindow) -> CGRect {
        guard let bubbleFrame = lastAppliedLayout.bubbleFrame else { return .null }
        let bubbleWindowFrame = CGRect(
            x: bubbleFrame.minX,
            y: lastAppliedLayout.containerSize.height - bubbleFrame.maxY,
            width: bubbleFrame.width,
            height: bubbleFrame.height
        )
        return bubbleWindowFrame.offsetBy(
            dx: window.frame.origin.x,
            dy: window.frame.origin.y
        )
    }

    private func screenPetInteractionFrame(for window: NSWindow) -> CGRect {
        Self.petInteractionFrame(for: lastAppliedLayout).offsetBy(
            dx: window.frame.origin.x,
            dy: window.frame.origin.y
        )
    }

    private func updateBubblePlacementForCurrentWindow() {
        guard let window else { return }
        let petAnchorScreen = Self.petAnchorScreenPoint(
            for: window.frame,
            layout: lastAppliedLayout
        )
        let resolvedLayout = Self.windowLayout(
            for: viewModel,
            sessionMonitor: sessionMonitor,
            bubbleState: bubbleViewState.renderedBubbleState,
            bubblePlacement: interactionModel.bubblePlacement,
            measuredAttentionBubbleHeight: bubbleViewState.measuredAttentionBubbleHeight,
            measuredCompletionBubbleHeight: bubbleViewState.measuredCompletionBubbleHeight,
            activeCompletionNotification: activeCompletionNotification,
            guideBubbleSize: currentGuideBubbleSize,
            petAnchorScreen: petAnchorScreen,
            availableFrame: availableFrame(for: petAnchorScreen)
        )
        interactionModel.setBubblePlacement(resolvedLayout.bubblePlacement)
    }

    private func availableFrame(for petAnchor: CGPoint? = nil) -> CGRect {
        if let screen = window?.screen {
            return screen.visibleFrame
        }

        if let petAnchor,
           let matchingScreen = NSScreen.screens.first(where: {
               $0.frame.insetBy(dx: -1, dy: -1).contains(petAnchor)
           }) {
            return matchingScreen.visibleFrame
        }

        return viewModel.screenRect
    }

    private func primeCompletionNotificationTracking(_ instances: [SessionState]) {
        previousCompletionNotificationStates =
            SessionCompletionNotificationPolicy.trackingStates(for: instances)
        synchronizeCompletionNotifications()
    }

    private func handleCompletionNotificationChange(_ instances: [SessionState]) {
        synchronizeCompletionNotifications()

        if AppSettings.areReminderNotificationsSuppressed {
            if activeCompletionNotification != nil || !completionNotificationQueue.isEmpty {
                clearCompletionNotifications(keepBubbleOpen: false)
            }

            previousCompletionNotificationStates =
                SessionCompletionNotificationPolicy.trackingStates(for: instances)
            return
        }

        let currentStates = SessionCompletionNotificationPolicy.trackingStates(for: instances)

        let newNotifications = instances
            .compactMap { session -> SessionCompletionNotification? in
                completionNotificationCandidate(
                    for: session,
                    previousPhase: previousCompletionNotificationStates[
                        SessionCompletionNotificationPolicy.trackingID(for: session)
                    ]?.phase
                )
            }
            .sorted { $0.session.lastActivity < $1.session.lastActivity }

        for notification in newNotifications {
            enqueueCompletionNotification(notification)
        }

        previousCompletionNotificationStates = currentStates
        maybePresentNextCompletionNotification()
    }

    private func completionNotificationCandidate(
        for session: SessionState,
        previousPhase: SessionPhase?
    ) -> SessionCompletionNotification? {
        let kind: SessionCompletionNotification.Kind
        if shouldQueueCompactedNotification(for: session, previousPhase: previousPhase) {
            kind = .compacted
        } else if shouldQueueCompletedNotification(for: session, previousPhase: previousPhase) {
            kind = .completed
        } else if shouldQueueEndedNotification(for: session, previousPhase: previousPhase) {
            kind = .ended
        } else {
            return nil
        }

        let notification = SessionCompletionNotification(session: session, kind: kind)
        return completionNotificationRegistry.isConsumed(notification) ? nil : notification
    }

    private func shouldQueueCompletedNotification(
        for session: SessionState,
        previousPhase: SessionPhase?
    ) -> Bool {
        SessionCompletionNotificationPolicy.shouldQueueCompletedNotification(
            for: session,
            previousPhase: previousPhase,
            previousCompletionKey: previousCompletionNotificationStates[
                SessionCompletionNotificationPolicy.trackingID(for: session)
            ]?.completionKey,
            isEnabled: AppSettings.autoOpenCompletionPanel
        )
    }

    private func shouldQueueEndedNotification(
        for session: SessionState,
        previousPhase: SessionPhase?
    ) -> Bool {
        SessionCompletionNotificationPolicy.shouldQueueEndedNotification(
            for: session,
            previousPhase: previousPhase,
            isEnabled: AppSettings.autoOpenCompletionPanel
        )
    }

    private func shouldQueueCompactedNotification(
        for session: SessionState,
        previousPhase: SessionPhase?
    ) -> Bool {
        SessionCompletionNotificationPolicy.shouldQueueCompactedNotification(
            for: session,
            previousPhase: previousPhase,
            isEnabled: AppSettings.autoOpenCompactedNotificationPanel
        )
    }

    private func synchronizeCompletionNotifications() {
        // Preserve queued turn snapshots even if the live row changes or disappears.
    }

    private func enqueueCompletionNotification(_ notification: SessionCompletionNotification) {
        completionNotificationRegistry.enqueue(notification)
    }

    private func maybePresentNextCompletionNotification() {
        guard window?.isVisible == true, !interactionModel.isPetDragging else { return }
        guard !AppSettings.areReminderNotificationsSuppressed else { return }
        guard activeCompletionNotification == nil else { return }
        guard !completionNotificationQueue.isEmpty else { return }
        guard case .instances = viewModel.contentType else { return }
        guard interactionModel.bubbleState == .hidden else { return }
        guard IslandExpandedRouteResolver.highestPriorityAttentionSession(
            from: sessionMonitor.instances
        ) == nil else {
            return
        }

        guard let nextNotification = dequeueNextPresentableCompletionNotification() else {
            return
        }
        activeCompletionNotification = nextNotification
        applyBubbleStateChange(source: .automatic) {
            interactionModel.presentHoverPreview(canPresentBubble: true)
        }
        scheduleCompletionNotificationDismissal(for: nextNotification.id)
    }

    private func dequeueNextPresentableCompletionNotification() -> SessionCompletionNotification? {
        completionNotificationRegistry.dequeueNext()
    }

    private func scheduleCompletionNotificationDismissal(for notificationID: UUID) {
        completionNotificationDismissWorkItem?.cancel()

        let workItem = DispatchWorkItem { [weak self] in
            guard let self,
                  self.activeCompletionNotification?.id == notificationID else { return }
            self.dismissActiveCompletionNotification(closeBubble: true, advanceQueue: true)
        }

        completionNotificationDismissWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + completionNotificationDismissDelay,
            execute: workItem
        )
    }

    private func clearCompletionNotifications(keepBubbleOpen: Bool) {
        removeCompletionNotifications(matching: { _ in true }, keepBubbleOpen: keepBubbleOpen)
    }

    private func removeCompletionNotifications(
        matching shouldRemove: (SessionCompletionNotification.Kind) -> Bool,
        keepBubbleOpen: Bool
    ) {
        completionNotificationRegistry.removePending(matching: shouldRemove)

        if let activeCompletionNotification,
           shouldRemove(activeCompletionNotification.kind) {
            dismissActiveCompletionNotification(
                closeBubble: !keepBubbleOpen,
                advanceQueue: true
            )
        }
    }

    private func handleCompletionNotificationHover(_ isHovering: Bool) {
        _ = isHovering
        guard activeCompletionNotification != nil else {
            return
        }
    }

    private func dismissActiveCompletionNotification(
        closeBubble: Bool,
        advanceQueue: Bool
    ) {
        completionNotificationDismissWorkItem?.cancel()
        completionNotificationDismissWorkItem = nil

        guard let dismissedNotification = activeCompletionNotification else {
            if advanceQueue {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    self?.maybePresentNextCompletionNotification()
                }
            }
            return
        }

        markCompletionNotificationConsumed(dismissedNotification)
        activeCompletionNotification = nil

        if closeBubble, interactionModel.bubbleState == .hoverPreview {
            if IslandExpandedRouteResolver.highestPriorityAttentionSession(
                from: sessionMonitor.instances
            ) != nil {
                presentExistingAttentionIfNeeded()
            } else {
                applyBubbleStateChange {
                    interactionModel.hidePinnedBubble()
                }
            }
        }

        if advanceQueue {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.maybePresentNextCompletionNotification()
            }
        }
    }

    private func markCompletionNotificationConsumed(_ notification: SessionCompletionNotification) {
        completionNotificationRegistry.markConsumed(notification)
    }

}

private extension CGRect {
    var nilIfEmpty: CGRect? {
        guard !isNull, !isEmpty, width > 0, height > 0 else {
            return nil
        }

        return self
    }
}
