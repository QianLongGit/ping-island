import AppKit
import Combine
import SwiftUI
import XCTest
@testable import Ping_Island

@MainActor
final class DetachedIslandWindowControllerTests: XCTestCase {
    private var originalSmartSuppression = true
    private var completionRegistries: [SessionCompletionNotificationRegistry] = []

    override func setUp() async throws {
        try await super.setUp()
        originalSmartSuppression = AppSettings.smartSuppression
        AppSettings.smartSuppression = false
    }

    override func tearDown() async throws {
        completionRegistries.removeAll()
        AppSettings.smartSuppression = originalSmartSuppression
        try await super.tearDown()
    }

    func testDetachedHostingViewStaysTransparent() throws {
        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = []

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        defer { controller.dismiss() }

        let contentView = try XCTUnwrap(controller.window?.contentView)
        XCTAssertFalse(contentView.isOpaque)
        XCTAssertTrue(contentView.wantsLayer)

        let layer = try XCTUnwrap(contentView.layer)
        XCTAssertFalse(layer.isOpaque)
        XCTAssertEqual(layer.backgroundColor, NSColor.clear.cgColor)
    }

    func testDetachedHostingViewAcceptsFirstMouse() throws {
        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = []

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        defer { controller.dismiss() }

        let contentView = try XCTUnwrap(controller.window?.contentView)
        XCTAssertTrue(contentView.acceptsFirstMouse(for: nil))
    }

    func testDetachedWindowDisablesSystemShadow() throws {
        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = []

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        defer { controller.dismiss() }

        let window = try XCTUnwrap(controller.window)
        XCTAssertFalse(window.hasShadow)
        XCTAssertFalse(window.isOpaque)
        XCTAssertEqual(window.backgroundColor, .clear)
    }

    func testDetachedWindowUsesCustomDragInsteadOfBackgroundDragging() throws {
        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = []

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        defer { controller.dismiss() }

        let window = try XCTUnwrap(controller.window)
        XCTAssertFalse(window.isMovableByWindowBackground)
    }

    func testDetachedWindowSupportsFullscreenFloatingPresentation() throws {
        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = []

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        defer { controller.dismiss() }

        let window = try XCTUnwrap(controller.window)
        XCTAssertEqual(window.level.rawValue, NSWindow.Level.statusBar.rawValue)
        XCTAssertTrue(window.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(window.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertTrue(window.collectionBehavior.contains(.ignoresCycle))
    }

    func testQuietBackgroundDimsDetachedPetUntilBubbleInteraction() throws {
        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = [
            makeSession(id: "active", phase: .processing)
        ]

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {},
            energyModePublisher: Empty<EnergyMode, Never>(completeImmediately: false).eraseToAnyPublisher()
        )
        defer { controller.dismiss() }

        controller.present(atPetAnchor: CGPoint(x: 1260, y: 180), activatesApplication: false)
        controller.applyEnergyModeForTesting(.quietBackground)

        XCTAssertEqual(try XCTUnwrap(controller.windowAlphaForTesting), 0.38, accuracy: 0.01)
        XCTAssertTrue(try XCTUnwrap(controller.window).isVisible)

        controller.presentHoverBubbleForTesting()
        controller.applyEnergyModeForTesting(.quietBackground)

        XCTAssertEqual(try XCTUnwrap(controller.windowAlphaForTesting), 1, accuracy: 0.01)

        controller.hideBubbleForTesting()
        waitForBubbleHidden(controller)
        controller.applyEnergyModeForTesting(.quietBackground)

        XCTAssertEqual(try XCTUnwrap(controller.windowAlphaForTesting), 0.38, accuracy: 0.01)

        controller.applyEnergyModeForTesting(.active)
        XCTAssertEqual(try XCTUnwrap(controller.windowAlphaForTesting), 1, accuracy: 0.01)
    }

    func testPetInteractionFrameConvertsTopAnchoredLayoutIntoWindowCoordinates() {
        let layout = DetachedIslandWindowLayout(
            containerSize: CGSize(width: 92, height: 164),
            petFrame: CGRect(x: 0, y: 36, width: 92, height: 92),
            bubbleFrame: CGRect(x: 104, y: 12, width: 280, height: 140),
            bubblePlacement: .topRight,
            petAnchorInWindow: CGPoint(x: 46, y: 82),
            bubbleContentMode: .hoverPreview
        )

        let frame = DetachedIslandWindowController.petInteractionFrame(for: layout)

        XCTAssertEqual(frame.origin.x, 0, accuracy: 0.5)
        XCTAssertEqual(frame.origin.y, 36, accuracy: 0.5)
        XCTAssertEqual(frame.width, 92, accuracy: 0.5)
        XCTAssertEqual(frame.height, 92, accuracy: 0.5)
    }

    func testFloatingDragTranslationUsesScreenCoordinates() {
        let translation = DetachedIslandWindowController.floatingDragTranslation(
            from: CGPoint(x: 400, y: 600),
            to: CGPoint(x: 438, y: 572)
        )

        XCTAssertEqual(translation.width, 38, accuracy: 0.5)
        XCTAssertEqual(translation.height, -28, accuracy: 0.5)
    }

    func testQuartzScreenCoordinatesConvertToPositiveUpwardFloatingDragTranslation() {
        let screenBounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let start = MouseEventReplay.appKitScreenLocation(
            fromQuartzScreenLocation: CGPoint(x: 400, y: 600),
            screenBounds: screenBounds
        )
        let current = MouseEventReplay.appKitScreenLocation(
            fromQuartzScreenLocation: CGPoint(x: 438, y: 572),
            screenBounds: screenBounds
        )

        let translation = DetachedIslandWindowController.floatingDragTranslation(
            from: start,
            to: current
        )

        XCTAssertEqual(translation.width, 38, accuracy: 0.5)
        XCTAssertEqual(translation.height, 28, accuracy: 0.5)
    }

    func testFloatingDragUpdatesWindowOrigin() throws {
        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = []

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        defer { controller.dismiss() }

        let window = try XCTUnwrap(controller.window)
        window.setFrame(
            NSRect(x: 180, y: 420, width: 100, height: 100),
            display: false
        )

        controller.beginFloatingDrag()
        let dragStartOrigin = window.frame.origin
        controller.updateFloatingDrag(translation: CGSize(width: 24, height: 16))
        controller.endFloatingDrag()

        XCTAssertEqual(window.frame.origin.x, dragStartOrigin.x + 24, accuracy: 0.5)
        XCTAssertEqual(window.frame.origin.y, dragStartOrigin.y + 16, accuracy: 0.5)
    }

    func testFloatingDragKeepsMouseEventsEnabled() throws {
        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = []

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        defer { controller.dismiss() }

        let window = try XCTUnwrap(controller.window)
        window.ignoresMouseEvents = false

        controller.beginFloatingDrag()

        XCTAssertFalse(window.ignoresMouseEvents)
    }

    func testFloatingDragUpdatesPetDraggingState() {
        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = []

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        defer { controller.dismiss() }

        XCTAssertFalse(controller.isPetDraggingForTesting)

        controller.beginFloatingDrag()
        XCTAssertTrue(controller.isPetDraggingForTesting)

        controller.endFloatingDrag()
        XCTAssertFalse(controller.isPetDraggingForTesting)
    }

    func testBeginFloatingDragPreservesPetAnchorWhenHoverBubbleIsVisible() throws {
        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = [
            makeSession(id: "active", phase: .processing)
        ]

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        defer { controller.dismiss() }

        controller.present(atPetAnchor: CGPoint(x: 1260, y: 180))
        controller.presentHoverBubbleForTesting()

        let beforeAnchor = try XCTUnwrap(controller.currentPetAnchor)
        controller.beginFloatingDrag()
        let afterAnchor = try XCTUnwrap(controller.currentPetAnchor)

        XCTAssertEqual(beforeAnchor.x, afterAnchor.x, accuracy: 0.5)
        XCTAssertEqual(beforeAnchor.y, afterAnchor.y, accuracy: 0.5)
        XCTAssertEqual(controller.renderedBubbleStateForTesting, .hidden)
        XCTAssertFalse(controller.isBubbleVisibleForTesting)
    }

    func testPetSecondaryClickPresentsSettingsWindow() throws {
        let settingsController = SettingsWindowController.shared
        settingsController.dismiss()

        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = []

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        defer {
            controller.dismiss()
            settingsController.dismiss()
        }

        controller.handlePetSecondaryClick()

        let window = try XCTUnwrap(settingsController.window)
        XCTAssertTrue(window.isVisible)
        XCTAssertFalse(window.isMiniaturized)
    }

    func testPresentConsumesFloatingPetSettingsHintPending() {
        let previousValue = AppSettings.floatingPetSettingsHintPending
        AppSettings.floatingPetSettingsHintPending = true
        defer { AppSettings.floatingPetSettingsHintPending = previousValue }

        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = []

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        defer { controller.dismiss() }

        controller.present(atPetAnchor: CGPoint(x: 1100, y: 180))

        XCTAssertFalse(AppSettings.floatingPetSettingsHintPending)
    }

    func testDefaultPetAnchorUsesBottomTrailingVisibleFrameInsets() {
        let originalScale = AppSettings.floatingPetScale
        AppSettings.floatingPetScale = 1
        defer { AppSettings.floatingPetScale = originalScale }
        let visibleFrame = CGRect(x: 100, y: 60, width: 960, height: 640)

        let anchor = DetachedIslandWindowController.defaultPetAnchor(in: visibleFrame)

        XCTAssertEqual(anchor.x, 982, accuracy: 0.5)
        XCTAssertEqual(anchor.y, 154, accuracy: 0.5)
    }

    func testDefaultPetAnchorCanAlignToActiveWindowBottomTrailingCorner() {
        let originalScale = AppSettings.floatingPetScale
        AppSettings.floatingPetScale = 1
        defer { AppSettings.floatingPetScale = originalScale }
        let visibleFrame = CGRect(x: 80, y: 40, width: 1200, height: 800)
        let activeWindowFrame = CGRect(x: 320, y: 180, width: 640, height: 420)

        let anchor = DetachedIslandWindowController.defaultPetAnchor(
            in: visibleFrame,
            alignedTo: activeWindowFrame
        )

        XCTAssertEqual(anchor.x, 882, accuracy: 0.5)
        XCTAssertEqual(anchor.y, 274, accuracy: 0.5)
    }

    func testFloatingPetAnchorRoundTripsThroughVisibleFrameRatios() {
        let originalScale = AppSettings.floatingPetScale
        AppSettings.floatingPetScale = 1
        defer { AppSettings.floatingPetScale = originalScale }
        let visibleFrame = CGRect(x: 40, y: 24, width: 1280, height: 720)
        let petAnchor = CGPoint(x: 1110, y: 144)

        let storedAnchor = DetachedIslandWindowController.floatingPetAnchor(
            from: petAnchor,
            in: visibleFrame
        )
        let restoredAnchor = DetachedIslandWindowController.petAnchor(
            from: storedAnchor,
            in: visibleFrame
        )

        XCTAssertEqual(restoredAnchor.x, petAnchor.x, accuracy: 0.5)
        XCTAssertEqual(restoredAnchor.y, petAnchor.y, accuracy: 0.5)
    }

    func testStoredFloatingPetAnchorClampsBackIntoVisibleFrame() {
        let originalScale = AppSettings.floatingPetScale
        AppSettings.floatingPetScale = 1
        defer { AppSettings.floatingPetScale = originalScale }
        let visibleFrame = CGRect(x: 0, y: 0, width: 400, height: 240)
        let storedAnchor = FloatingPetAnchor(xRatio: 1.4, yRatio: -0.3)

        let restoredAnchor = DetachedIslandWindowController.petAnchor(
            from: storedAnchor,
            in: visibleFrame
        )

        XCTAssertEqual(restoredAnchor.x, 354, accuracy: 0.5)
        XCTAssertEqual(restoredAnchor.y, 46, accuracy: 0.5)
    }

    func testFloatingPetUsesStandardSizeOnBaselineResolution() {
        let originalScale = AppSettings.floatingPetScale
        AppSettings.floatingPetScale = 1
        defer { AppSettings.floatingPetScale = originalScale }
        let viewModel = makeViewModel(screenRect: CGRect(x: 0, y: 0, width: 1440, height: 900))

        let layout = DetachedIslandContentModel.layout(
            for: [],
            viewModel: viewModel,
            bubbleState: .hidden,
            bubblePlacement: .topLeft
        )

        XCTAssertEqual(layout.containerSize.width, 92, accuracy: 0.5)
        XCTAssertEqual(layout.containerSize.height, 92, accuracy: 0.5)
        XCTAssertEqual(layout.petFrame.width, 92, accuracy: 0.5)
        XCTAssertEqual(layout.petFrame.height, 92, accuracy: 0.5)
    }

    func testFloatingPetUsesCustomScaleAcrossDisplays() {
        let originalScale = AppSettings.floatingPetScale
        AppSettings.floatingPetScale = 1.4
        defer { AppSettings.floatingPetScale = originalScale }
        let highResolutionFrame = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let viewModel = makeViewModel(screenRect: highResolutionFrame)
        let petMetrics = DetachedIslandPanelMetrics.petMetrics()

        let layout = DetachedIslandContentModel.layout(
            for: [],
            viewModel: viewModel,
            bubbleState: .hidden,
            bubblePlacement: .topLeft
        )

        XCTAssertEqual(petMetrics.scale, 1.4, accuracy: 0.001)
        XCTAssertEqual(layout.containerSize.width, 92 * petMetrics.scale, accuracy: 0.5)
        XCTAssertEqual(layout.containerSize.height, 92 * petMetrics.scale, accuracy: 0.5)
        XCTAssertEqual(layout.petAnchorInWindow.x, layout.containerSize.width / 2, accuracy: 0.5)
        XCTAssertEqual(layout.petAnchorInWindow.y, layout.containerSize.height / 2, accuracy: 0.5)
    }

    func testFloatingPetScaleSupportsStandardSize() {
        let petMetrics = DetachedIslandPanelMetrics.petMetrics(scale: 1)

        XCTAssertEqual(petMetrics.scale, 1, accuracy: 0.001)
        XCTAssertEqual(petMetrics.petHitFrame, 92, accuracy: 0.5)
    }

    func testFloatingPetScaleSupportsIntermediateSize() {
        let petMetrics = DetachedIslandPanelMetrics.petMetrics(scale: 1.16)

        XCTAssertEqual(petMetrics.scale, 1.16, accuracy: 0.001)
        XCTAssertEqual(petMetrics.petHitFrame, 106.72, accuracy: 0.5)
    }

    func testFloatingPetScaleSupportsMaximumSize() {
        let petMetrics = DetachedIslandPanelMetrics.petMetrics(scale: 10)

        XCTAssertEqual(petMetrics.scale, 10, accuracy: 0.001)
        XCTAssertEqual(petMetrics.mascotDisplaySize, 460, accuracy: 0.5)
        XCTAssertEqual(petMetrics.petHitFrame, 920, accuracy: 0.5)
        XCTAssertEqual(petMetrics.floatingUsageBoltFontSize, 80, accuracy: 0.5)
        XCTAssertEqual(petMetrics.activeCountFontSize(for: 1), 92, accuracy: 0.5)
    }

    func testFloatingPetOverlaySpacingDoesNotGrowWithScale() {
        let standardMetrics = DetachedIslandPanelMetrics.petMetrics(scale: 1)
        let enlargedMetrics = DetachedIslandPanelMetrics.petMetrics(scale: 6)

        XCTAssertEqual(standardMetrics.badgeOffset, CGSize(width: 4, height: 2))
        XCTAssertEqual(enlargedMetrics.badgeOffset, standardMetrics.badgeOffset)
        XCTAssertEqual(
            enlargedMetrics.floatingUsageBoltGap,
            standardMetrics.floatingUsageBoltGap,
            accuracy: 0.001
        )
        XCTAssertEqual(
            enlargedMetrics.activeCountFontSize(for: 1),
            standardMetrics.activeCountFontSize(for: 1) * 6,
            accuracy: 0.001
        )
        XCTAssertEqual(
            enlargedMetrics.floatingUsageBoltFontSize,
            standardMetrics.floatingUsageBoltFontSize * 6,
            accuracy: 0.001
        )
    }

    func testFloatingPetMetricsClampToSupportedScaleRange() {
        XCTAssertEqual(DetachedIslandPetMetrics(scale: 0.5).scale, 1, accuracy: 0.001)
        XCTAssertEqual(DetachedIslandPetMetrics(scale: 2).scale, 2, accuracy: 0.001)
        XCTAssertEqual(DetachedIslandPetMetrics(scale: 12).scale, 10, accuracy: 0.001)
    }

    func testVisibleSessionCountIncludesIdleSessions() {
        // T18：徽章=可见会话数——空闲/已结束会话与执行中一律计入
        let sessions = [
            makeSession(id: "processing", phase: .processing),
            makeSession(id: "waiting", phase: .waitingForInput),
            makeSession(id: "ended", phase: .ended)
        ]

        XCTAssertEqual(DetachedIslandContentModel.visibleSessionCount(from: sessions), 3)
    }

    func testVisibleSessionCountIsZeroWhenNoSessions() {
        // T18：0 会话得 0——上层以 count>0 隐藏徽章，语义保持
        XCTAssertEqual(DetachedIslandContentModel.visibleSessionCount(from: []), 0)
    }

    func testVisibleSessionCountSupportsDoubleDigits() {
        // T18：两位数值链不回归（≥10 走徽章收字距分支）
        let sessions = (0..<12).map { index in
            makeSession(id: "session-\(index)", phase: index == 0 ? .processing : .waitingForInput)
        }

        XCTAssertEqual(DetachedIslandContentModel.visibleSessionCount(from: sessions), 12)
    }

    func testBubblePlacementPriorityPrefersTopLeftWhenItFits() {
        XCTAssertEqual(
            DetachedIslandContentModel.preferredBubblePlacement(
                for: CGPoint(x: 980, y: 320),
                bubbleSize: CGSize(width: 280, height: 180),
                availableFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)
            ),
            .topLeft
        )
    }

    func testBubblePlacementFallsBackToTopRightWhenLeftSpaceIsTight() {
        XCTAssertEqual(
            DetachedIslandContentModel.preferredBubblePlacement(
                for: CGPoint(x: 180, y: 320),
                bubbleSize: CGSize(width: 280, height: 180),
                availableFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)
            ),
            .topRight
        )
    }

    func testBubblePlacementFallsBackToBottomLeftWhenTopRowDoesNotFit() {
        XCTAssertEqual(
            DetachedIslandContentModel.preferredBubblePlacement(
                for: CGPoint(x: 980, y: 760),
                bubbleSize: CGSize(width: 280, height: 180),
                availableFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)
            ),
            .bottomLeft
        )
    }

    func testBubblePlacementFallsBackToBottomRightWhenOnlyTrailingBottomFits() {
        XCTAssertEqual(
            DetachedIslandContentModel.preferredBubblePlacement(
                for: CGPoint(x: 180, y: 760),
                bubbleSize: CGSize(width: 280, height: 180),
                availableFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)
            ),
            .bottomRight
        )
    }

    func testBubbleShapeKeepsAllCornersRoundedForEveryPlacement() {
        let rect = CGRect(x: 0, y: 0, width: 280, height: 180)
        let cornerSamples = [
            CGPoint(x: rect.minX + 1, y: rect.minY + 1),
            CGPoint(x: rect.maxX - 1, y: rect.minY + 1),
            CGPoint(x: rect.maxX - 1, y: rect.maxY - 1),
            CGPoint(x: rect.minX + 1, y: rect.maxY - 1)
        ]

        for placement in DetachedIslandBubblePlacement.allCases {
            let path = DetachedIslandBubbleShape(placement: placement).path(in: rect)

            for sample in cornerSamples {
                XCTAssertFalse(
                    path.contains(sample),
                    "Expected \(placement) bubble to keep corner sample \(sample) transparent"
                )
            }
        }
    }

    func testBubbleContentWidthReservesRenderInsetAndPadding() {
        let frameWidth: CGFloat = 280
        let expectedWidth = frameWidth
            - (DetachedIslandPanelMetrics.bubbleRenderInset * 2)
            - (DetachedIslandPanelMetrics.bubbleHorizontalPadding * 2)

        XCTAssertEqual(
            DetachedIslandContentModel.contentWidth(for: frameWidth),
            expectedWidth,
            accuracy: 0.5
        )
    }

    func testBubbleLayoutLeavesWindowGutterAroundRenderedBubble() throws {
        let viewModel = makeViewModel()
        let session = makeSession(id: "active", phase: .processing)

        for placement in DetachedIslandBubblePlacement.allCases {
            let layout = DetachedIslandContentModel.layout(
                for: [session],
                viewModel: viewModel,
                bubbleState: .hoverPreview,
                bubblePlacement: placement
            )
            let bubbleFrame = try XCTUnwrap(layout.bubbleFrame)
            let gutter = DetachedIslandPanelMetrics.bubbleWindowGutter

            XCTAssertGreaterThanOrEqual(bubbleFrame.minX, gutter, "minX for \(placement)")
            XCTAssertGreaterThanOrEqual(bubbleFrame.minY, gutter, "minY for \(placement)")
            XCTAssertLessThanOrEqual(
                bubbleFrame.maxX,
                layout.containerSize.width - gutter,
                "maxX for \(placement)"
            )
            XCTAssertLessThanOrEqual(
                bubbleFrame.maxY,
                layout.containerSize.height - gutter,
                "maxY for \(placement)"
            )
        }
    }

    func testHoverPreviewUsesSharedAttentionRouteWhenNeeded() {
        let attention = makeSession(
            id: "attention",
            phase: .waitingForInput,
            intervention: makeIntervention(
                id: "question-1",
                kind: .question,
                message: "Need your answer"
            )
        )
        let active = makeSession(id: "active", phase: .processing)
        let interactionModel = DetachedIslandInteractionModel()
        let viewModel = makeViewModel()

        interactionModel.presentHoverPreview(canPresentBubble: true)

        XCTAssertEqual(interactionModel.bubbleContentMode, .hoverPreview)
        XCTAssertEqual(
            DetachedIslandContentModel.route(
                for: [active, attention],
                viewModel: viewModel,
                mode: .hoverPreview
            ),
            .attentionNotification(attention)
        )
    }

    func testPinnedBubbleUsesSharedSessionListRoute() {
        let active = makeSession(id: "active", phase: .processing)
        let interactionModel = DetachedIslandInteractionModel()
        let viewModel = makeViewModel()

        interactionModel.togglePinned(canPresentBubble: true)

        XCTAssertEqual(interactionModel.bubbleContentMode, .pinnedList)
        XCTAssertEqual(
            DetachedIslandContentModel.route(
                for: [active],
                viewModel: viewModel,
                mode: .pinnedList
            ),
            .sessionList
        )
    }

    func testSessionListBubbleHeightConstantAcrossSessionCount() {
        let originalMaxPanelHeight = AppSettings.maxPanelHeight
        AppSettings.maxPanelHeight = 600
        defer { AppSettings.maxPanelHeight = originalMaxPanelHeight }
        let viewModel = makeViewModel()
        let single = [makeSession(id: "active-1", phase: .processing)]
        let many = [
            makeSession(id: "active-1", phase: .processing),
            makeSession(id: "active-2", phase: .processing),
            makeSession(id: "attention", phase: .waitingForInput, intervention: makeIntervention(id: "q-1", kind: .question, message: "Need your answer")),
            makeSession(id: "idle-1", phase: .idle),
            makeSession(id: "ended-1", phase: .ended)
        ]

        // T20：完整面板高度恒等于用户上限，不随会话数伸缩
        let singleHeight = DetachedIslandContentModel.bubbleContentSize(
            for: .sessionList,
            sessions: single,
            viewModel: viewModel
        ).height
        let manyHeight = DetachedIslandContentModel.bubbleContentSize(
            for: .sessionList,
            sessions: many,
            viewModel: viewModel
        ).height

        XCTAssertEqual(singleHeight, 600, accuracy: 0.5)
        XCTAssertEqual(manyHeight, 600, accuracy: 0.5)
        XCTAssertEqual(singleHeight, manyHeight, accuracy: 0.01)
    }

    func testSessionListBubbleHeightIgnoresRowDensityMix() {
        let originalMaxPanelHeight = AppSettings.maxPanelHeight
        AppSettings.maxPanelHeight = 600
        defer { AppSettings.maxPanelHeight = originalMaxPanelHeight }
        let viewModel = makeViewModel()
        let activeOnly = [
            makeSession(id: "active-1", phase: .processing),
            makeSession(id: "active-2", phase: .processing),
            makeSession(id: "active-3", phase: .processing)
        ]
        let mixed = [
            makeSession(id: "active-1", phase: .processing),
            makeSession(id: "idle-1", phase: .idle),
            makeSession(id: "ended-1", phase: .ended)
        ]

        // T20：行密度组合（活跃/空闲/结束）不再影响面板总高
        let activeOnlyHeight = DetachedIslandContentModel.bubbleContentSize(
            for: .sessionList,
            sessions: activeOnly,
            viewModel: viewModel
        ).height
        let mixedHeight = DetachedIslandContentModel.bubbleContentSize(
            for: .sessionList,
            sessions: mixed,
            viewModel: viewModel
        ).height

        XCTAssertEqual(activeOnlyHeight, 600, accuracy: 0.5)
        XCTAssertEqual(mixedHeight, 600, accuracy: 0.5)
        XCTAssertEqual(mixedHeight, activeOnlyHeight, accuracy: 0.01)
    }

    // ═══════════════════════════════════════════════════════════════════
    // MARK: 完整面板恒定高度（Task 15 动态高度 → Task 20 翻转）
    //
    // 消费链锚点：宠物点击 → pinnedList → route .sessionList →
    // DetachedIslandContentModel.layout → bubbleContentSize(.sessionList) →
    // bubbleFrame → 气泡 .frame(height:)。
    // T20 定案：点击展开的完整面板高度恒等于 maximumOpenedHeight
    // （= min(屏高-120, maxPanelHeight)），内容多少只影响列表内部
    // 滚动——不再按行数解析式自适应。测试锁住「恒定值 → bubbleFrame」
    // 整条链（T13 教训：公式修了视图不接等于没修）。
    // ═══════════════════════════════════════════════════════════════════

    /// 完整面板高度必须恒等于用户上限（maxPanelHeight 生效于所有行数档）：
    /// 0 行 / 3 行 / 15 行全部钉在 maxPanelHeight（如 600），
    /// 而不是被 screenRect.height - 160（如 740）或内容估算放行。
    func testSessionListBubbleHeightPinnedToMaximumOpenedHeight() {
        let originalMaxPanelHeight = AppSettings.maxPanelHeight
        let originalCompactList = AppSettings.compactSessionList
        AppSettings.maxPanelHeight = 600
        AppSettings.compactSessionList = true
        defer {
            AppSettings.maxPanelHeight = originalMaxPanelHeight
            AppSettings.compactSessionList = originalCompactList
        }
        let viewModel = makeViewModel()

        // 0 行（原最小可用高 96）也必须直接展开到上限；
        // 0..<rowCount 写法保证 0 行时得到空会话数组（1...0 会 trap）
        let heights = [0, 3, 15].map { rowCount -> CGFloat in
            let sessions = (0..<rowCount).map {
                makeSession(id: "active-\($0 + 1)", phase: .processing)
            }
            return DetachedIslandContentModel.bubbleContentSize(
                for: .sessionList,
                sessions: sessions,
                viewModel: viewModel
            ).height
        }

        XCTAssertEqual(heights[0], 600, accuracy: 0.5)
        XCTAssertEqual(heights[1], 600, accuracy: 0.5)
        XCTAssertEqual(heights[2], 600, accuracy: 0.5)
    }

    /// 内容需求低于上限时，面板高度也恒为上限（不再按解析式收缩）。
    func testSessionListBubbleHeightIgnoresContentBelowCap() {
        let originalMaxPanelHeight = AppSettings.maxPanelHeight
        let originalCompactList = AppSettings.compactSessionList
        AppSettings.maxPanelHeight = 600
        AppSettings.compactSessionList = true
        defer {
            AppSettings.maxPanelHeight = originalMaxPanelHeight
            AppSettings.compactSessionList = originalCompactList
        }
        let viewModel = makeViewModel()
        let sessions = (1...3).map { makeSession(id: "active-\($0)", phase: .processing) }

        let height = DetachedIslandContentModel.bubbleContentSize(
            for: .sessionList,
            sessions: sessions,
            viewModel: viewModel
        ).height

        XCTAssertEqual(height, 600, accuracy: 0.5)
    }

    /// 面板高度不再随 compactSessionList 切换（密度只管行内排版）。
    func testSessionListBubbleHeightIgnoresCompactDensity() {
        let originalMaxPanelHeight = AppSettings.maxPanelHeight
        let originalCompactList = AppSettings.compactSessionList
        let originalContentFontSize = AppSettings.contentFontSize
        AppSettings.maxPanelHeight = 600
        AppSettings.contentFontSize = 13
        defer {
            AppSettings.maxPanelHeight = originalMaxPanelHeight
            AppSettings.compactSessionList = originalCompactList
            AppSettings.contentFontSize = originalContentFontSize
        }
        let viewModel = makeViewModel()
        let sessions = (1...3).map { makeSession(id: "active-\($0)", phase: .processing) }

        AppSettings.compactSessionList = true
        let compactHeight = DetachedIslandContentModel.bubbleContentSize(
            for: .sessionList,
            sessions: sessions,
            viewModel: viewModel
        ).height
        AppSettings.compactSessionList = false
        let relaxedHeight = DetachedIslandContentModel.bubbleContentSize(
            for: .sessionList,
            sessions: sessions,
            viewModel: viewModel
        ).height

        XCTAssertEqual(compactHeight, 600, accuracy: 0.5)
        XCTAssertEqual(relaxedHeight, 600, accuracy: 0.5)
        XCTAssertEqual(compactHeight, relaxedHeight, accuracy: 0.01)
    }

    /// usage footer 不再叠加面板总高（恒定高度内消化）。
    func testSessionListBubbleHeightIgnoresUsageFooter() {
        let originalMaxPanelHeight = AppSettings.maxPanelHeight
        let originalCompactList = AppSettings.compactSessionList
        AppSettings.maxPanelHeight = 600
        AppSettings.compactSessionList = true
        defer {
            AppSettings.maxPanelHeight = originalMaxPanelHeight
            AppSettings.compactSessionList = originalCompactList
        }
        let viewModel = makeViewModel()
        let sessions = (1...3).map { makeSession(id: "active-\($0)", phase: .processing) }

        let withoutFooter = DetachedIslandContentModel.bubbleContentSize(
            for: .sessionList,
            sessions: sessions,
            viewModel: viewModel
        ).height
        let withFooter = DetachedIslandContentModel.bubbleContentSize(
            for: .sessionList,
            sessions: sessions,
            viewModel: viewModel,
            additionalFooterHeight: DetachedIslandPanelMetrics.usageFooterReservedHeight
        ).height

        XCTAssertEqual(withoutFooter, 600, accuracy: 0.5)
        XCTAssertEqual(withFooter, 600, accuracy: 0.5)
    }

    // ═════════════════════════════════════════════════════════════
    // MARK: hover 预览气泡高度（T29：全量会话线性 + 设置上限封顶）
    //
    // 消费链锚点：宠物悬停 → route .hoverDashboard →
    // DetachedIslandContentModel.bubbleContentSize(.hoverDashboard)
    // → bubbleFrame → 气泡 .frame(height:)。高度 = 18 + 会话数 ×
    // 94（不按 3 封顶），封顶取 maximumOpenedHeight（= min(屏高
    // -120, maxPanelHeight)），与 docked 预览同源；超出部分在
    // SessionHoverDashboardView 的 ScrollView 内滚动。
    // ═════════════════════════════════════════════════════════════

    func testHoverDashboardBubbleHeightScalesWithFullSessionCount() {
        let originalMaxPanelHeight = AppSettings.maxPanelHeight
        AppSettings.maxPanelHeight = 700
        defer { AppSettings.maxPanelHeight = originalMaxPanelHeight }
        let viewModel = makeViewModel()

        // 6 会话：18 + 6×94 = 582（修复前 min(count,3) 只算 3 张 = 300）
        let sixSessions = (1...6).map { makeSession(id: "hover-\($0)", phase: .processing) }
        let sixHeight = DetachedIslandContentModel.bubbleContentSize(
            for: .hoverDashboard,
            sessions: sixSessions,
            viewModel: viewModel
        ).height
        XCTAssertEqual(sixHeight, 582, accuracy: 0.01)

        // 12 会话：18 + 12×94 = 1146 → 设置上限 700 收口
        // （旧封顶 screenRect.height - 160 = 740 会放行到 740）
        let twelveSessions = (1...12).map { makeSession(id: "hover-\($0)", phase: .processing) }
        let twelveHeight = DetachedIslandContentModel.bubbleContentSize(
            for: .hoverDashboard,
            sessions: twelveSessions,
            viewModel: viewModel
        ).height
        XCTAssertEqual(twelveHeight, 700, accuracy: 0.01)
    }

    func testHoverDashboardBubbleHeightRespectsSettingCap() {
        let originalMaxPanelHeight = AppSettings.maxPanelHeight
        AppSettings.maxPanelHeight = 480
        defer { AppSettings.maxPanelHeight = originalMaxPanelHeight }
        let viewModel = makeViewModel()

        // 6 会话需求高 582，被设置上限 480 压制（读取 maxPanelHeight）
        let sixSessions = (1...6).map { makeSession(id: "hover-\($0)", phase: .processing) }
        let sixHeight = DetachedIslandContentModel.bubbleContentSize(
            for: .hoverDashboard,
            sessions: sixSessions,
            viewModel: viewModel
        ).height
        XCTAssertEqual(sixHeight, 480, accuracy: 0.01)
    }

    func testHoverDashboardBubbleHeightKeepsLowSessionCountEstimate() {
        let originalMaxPanelHeight = AppSettings.maxPanelHeight
        AppSettings.maxPanelHeight = 700
        defer { AppSettings.maxPanelHeight = originalMaxPanelHeight }
        let viewModel = makeViewModel()

        // 2 会话：18 + 2×94 = 206（≤3 行估算不受去 cap 影响，回归保护）
        let twoSessions = (1...2).map { makeSession(id: "hover-\($0)", phase: .processing) }
        let twoHeight = DetachedIslandContentModel.bubbleContentSize(
            for: .hoverDashboard,
            sessions: twoSessions,
            viewModel: viewModel
        ).height
        XCTAssertEqual(twoHeight, 206, accuracy: 0.01)
    }

    /// 视图消费链：layout 产出的 bubbleFrame 必须原样承载
    /// bubbleContentSize(.sessionList) 的高度（含 maxPanelHeight 上限）。
    /// 这是「公式 → 窗口布局」的接线断言，防止公式修了视图不用。
    func testSessionListLayoutBubbleFrameMatchesContentSize() throws {
        let originalMaxPanelHeight = AppSettings.maxPanelHeight
        let originalCompactList = AppSettings.compactSessionList
        AppSettings.maxPanelHeight = 600
        AppSettings.compactSessionList = true
        defer {
            AppSettings.maxPanelHeight = originalMaxPanelHeight
            AppSettings.compactSessionList = originalCompactList
        }
        let viewModel = makeViewModel()
        let sessions = (1...15).map { makeSession(id: "active-\($0)", phase: .processing) }

        let contentSize = DetachedIslandContentModel.bubbleContentSize(
            for: .sessionList,
            sessions: sessions,
            viewModel: viewModel
        )
        let layout = DetachedIslandContentModel.layout(
            for: sessions,
            viewModel: viewModel,
            bubbleState: .pinned,
            bubblePlacement: .topLeft
        )
        let bubbleFrame = try XCTUnwrap(layout.bubbleFrame)

        XCTAssertEqual(bubbleFrame.height, contentSize.height, accuracy: 0.5)
        XCTAssertEqual(bubbleFrame.height, 600, accuracy: 0.5)
    }

    /// 子代理子行不再影响面板总高（Task 17 计入 → Task 20 恒定翻转）：
    /// 1 主行 + 2 挂靠子行与 1 主行同高，均为 maximumOpenedHeight。
    func testSessionListBubbleHeightIgnoresSubagentAttachmentRows() {
        let originalMaxPanelHeight = AppSettings.maxPanelHeight
        let originalCompactList = AppSettings.compactSessionList
        let originalContentFontSize = AppSettings.contentFontSize
        AppSettings.maxPanelHeight = 600
        AppSettings.compactSessionList = true
        AppSettings.contentFontSize = 13
        defer {
            AppSettings.maxPanelHeight = originalMaxPanelHeight
            AppSettings.compactSessionList = originalCompactList
            AppSettings.contentFontSize = originalContentFontSize
        }
        let viewModel = makeViewModel()

        let parent = makeSession(id: "parent", phase: .processing)
        func makeChild(_ id: String) -> SessionState {
            var child = makeSession(id: id, phase: .idle)
            child.codexParentThreadId = "parent"
            return child
        }
        let parentOnly = [parent]
        let withChildren = [parent, makeChild("child-1"), makeChild("child-2")]

        let parentOnlyHeight = DetachedIslandContentModel.bubbleContentSize(
            for: .sessionList,
            sessions: parentOnly,
            viewModel: viewModel
        ).height
        let withChildrenHeight = DetachedIslandContentModel.bubbleContentSize(
            for: .sessionList,
            sessions: withChildren,
            viewModel: viewModel
        ).height

        XCTAssertEqual(parentOnlyHeight, 600, accuracy: 0.5)
        XCTAssertEqual(withChildrenHeight, 600, accuracy: 0.5)
    }

    func testAttentionBubbleUsesMeasuredHeightBeforeFallback() {
        let viewModel = makeViewModel()
        let attention = makeSession(
            id: "approval",
            phase: .waitingForApproval(
                PermissionContext(
                    toolUseId: "tool-1",
                    toolName: "Bash",
                    toolInput: [
                        "command": AnyCodable("cat very-long-file.txt")
                    ],
                    receivedAt: Date()
                )
            )
        )

        let measuredHeight = DetachedIslandContentModel.bubbleContentSize(
            for: .attentionNotification(attention),
            sessions: [attention],
            viewModel: viewModel,
            measuredAttentionBubbleHeight: 420
        ).height
        let cappedHeight = DetachedIslandContentModel.bubbleContentSize(
            for: .attentionNotification(attention),
            sessions: [attention],
            viewModel: viewModel,
            measuredAttentionBubbleHeight: 1_200
        ).height

        XCTAssertEqual(measuredHeight, 420, accuracy: 0.5)
        XCTAssertEqual(cappedHeight, 740, accuracy: 0.5)
    }

    func testCompletionBubbleUsesMeasuredHeightBeforeFallback() {
        let viewModel = makeViewModel()
        let notification = SessionCompletionNotification(
            session: makeCompletedSession(id: "done"),
            kind: .completed
        )

        let fallbackHeight = DetachedIslandContentModel.bubbleContentSize(
            for: .completionNotification(notification),
            sessions: [notification.session],
            viewModel: viewModel
        ).height
        let measuredHeight = DetachedIslandContentModel.bubbleContentSize(
            for: .completionNotification(notification),
            sessions: [notification.session],
            viewModel: viewModel,
            measuredCompletionBubbleHeight: 190
        ).height
        let minimumHeight = DetachedIslandContentModel.bubbleContentSize(
            for: .completionNotification(notification),
            sessions: [notification.session],
            viewModel: viewModel,
            measuredCompletionBubbleHeight: 100
        ).height

        XCTAssertEqual(
            fallbackHeight,
            DetachedIslandPanelMetrics.completionBubbleFallbackHeight,
            accuracy: 0.5
        )
        XCTAssertEqual(measuredHeight, 190, accuracy: 0.5)
        XCTAssertEqual(
            minimumHeight,
            DetachedIslandPanelMetrics.completionBubbleMinimumHeight,
            accuracy: 0.5
        )
        XCTAssertLessThan(fallbackHeight, 260)
    }

    func testNewAttentionAutoOpensHoverBubble() {
        let attention = makeSession(
            id: "attention",
            phase: .waitingForApproval(
                PermissionContext(
                    toolUseId: "tool-1",
                    toolName: "Bash",
                    toolInput: nil,
                    receivedAt: Date()
                )
            )
        )
        var tracker = SessionManualAttentionTracker()
        let interactionModel = DetachedIslandInteractionModel()

        let target = tracker.consumeNewAttentionSession(from: [attention])
        interactionModel.presentHoverPreview(canPresentBubble: target != nil)

        XCTAssertEqual(target, attention)
        XCTAssertEqual(interactionModel.bubbleContentMode, .hoverPreview)
    }

    func testPresentAutoOpensAttentionBubbleForExistingNotification() {
        let viewModel = makeViewModel()
        let attention = makeSession(
            id: "attention",
            phase: .waitingForInput,
            intervention: makeIntervention(
                id: "question-1",
                kind: .question,
                message: "Need your answer"
            )
        )
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = [attention]

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        defer { controller.dismiss() }

        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220))

        let bubblePresented = expectation(description: "existing attention bubble auto-opens")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            XCTAssertEqual(controller.renderedBubbleStateForTesting, .hoverPreview)
            XCTAssertTrue(controller.isBubbleVisibleForTesting)
            XCTAssertEqual(controller.currentExpandedRoute, .attentionNotification(attention))
            bubblePresented.fulfill()
        }

        wait(for: [bubblePresented], timeout: 1.0)
    }

    func testSilentPresentPrimesExistingAttentionWithoutOpeningBubble() {
        let viewModel = makeViewModel()
        let attention = makeSession(
            id: "attention",
            phase: .waitingForInput,
            intervention: makeIntervention(
                id: "question-1",
                kind: .question,
                message: "Need your answer"
            )
        )
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = [attention]

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        defer { controller.dismiss() }

        controller.present(
            atPetAnchor: CGPoint(x: 1200, y: 220),
            activatesApplication: false,
            presentsAutomaticContent: false
        )
        controller.applySessionSnapshotForTesting([attention])

        XCTAssertEqual(controller.renderedBubbleStateForTesting, .hidden)
        XCTAssertFalse(controller.isBubbleVisibleForTesting)

        let freshAttention = makeSession(
            id: "fresh-attention",
            phase: .waitingForInput,
            intervention: makeIntervention(
                id: "question-2",
                kind: .question,
                message: "Need a new answer"
            )
        )
        controller.applySessionSnapshotForTesting([attention, freshAttention])

        XCTAssertEqual(controller.renderedBubbleStateForTesting, .hoverPreview)
        XCTAssertTrue(controller.isBubbleVisibleForTesting)
        XCTAssertEqual(controller.currentExpandedRoute, .attentionNotification(freshAttention))
    }

    func testNewAttentionSessionAutoOpensBubbleInFloatingMode() {
        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = [makeSession(id: "active", phase: .processing)]

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        defer { controller.dismiss() }

        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220))

        let attention = makeSession(
            id: "attention",
            phase: .waitingForInput,
            intervention: makeIntervention(
                id: "question-1",
                kind: .question,
                message: "Need your answer"
            )
        )
        controller.applySessionSnapshotForTesting([attention, makeSession(id: "active", phase: .processing)])

        let bubblePresented = expectation(description: "new attention bubble auto-opens")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            XCTAssertEqual(controller.renderedBubbleStateForTesting, .hoverPreview)
            XCTAssertTrue(controller.isBubbleVisibleForTesting)
            XCTAssertEqual(controller.currentExpandedRoute, .attentionNotification(attention))
            bubblePresented.fulfill()
        }

        wait(for: [bubblePresented], timeout: 1.0)
    }

    func testSuppressedAttentionDoesNotOpenOrReplayButExplicitHoverStillWorks() {
        let sessionMonitor = makeSessionMonitor()
        let suppressAutoOpen = CurrentValueSubject<Bool, Never>(true)
        let controller = DetachedIslandWindowController(
            viewModel: makeViewModel(),
            sessionMonitor: sessionMonitor,
            onClose: {},
            shouldSuppressAttentionAutoOpen: { suppressAutoOpen.value }
        )
        defer { controller.dismiss() }

        let attention = makeSession(
            id: "suppressed-attention",
            phase: .waitingForInput,
            intervention: makeIntervention(id: "question-1", kind: .question, message: "Need your answer")
        )
        controller.applySessionSnapshotForTesting([attention])
        XCTAssertEqual(controller.renderedBubbleStateForTesting, .hidden)
        XCTAssertFalse(controller.isBubbleVisibleForTesting)

        suppressAutoOpen.send(false)
        controller.applySessionSnapshotForTesting([attention])
        XCTAssertEqual(controller.renderedBubbleStateForTesting, .hidden)

        suppressAutoOpen.send(true)
        controller.presentHoverBubbleForTesting()
        XCTAssertEqual(controller.renderedBubbleStateForTesting, .hoverPreview)
        XCTAssertTrue(controller.isBubbleVisibleForTesting)
        XCTAssertEqual(controller.currentExpandedRoute, .attentionNotification(attention))
    }

    func testSuppressedExistingAttentionDoesNotOpenOnFloatingPresentation() {
        let sessionMonitor = makeSessionMonitor()
        let suppressAutoOpen = CurrentValueSubject<Bool, Never>(true)
        sessionMonitor.instances = [makeSession(
            id: "existing-attention",
            phase: .waitingForInput,
            intervention: makeIntervention(id: "question-1", kind: .question, message: "Need your answer")
        )]
        let controller = DetachedIslandWindowController(
            viewModel: makeViewModel(),
            sessionMonitor: sessionMonitor,
            onClose: {},
            shouldSuppressAttentionAutoOpen: { suppressAutoOpen.value }
        )
        defer { controller.dismiss() }

        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220), activatesApplication: false)

        XCTAssertEqual(controller.renderedBubbleStateForTesting, .hidden)
        XCTAssertFalse(controller.isBubbleVisibleForTesting)

        suppressAutoOpen.send(false)
        controller.applySessionSnapshotForTesting(sessionMonitor.instances)
        XCTAssertEqual(controller.renderedBubbleStateForTesting, .hidden)
    }

    func testAttentionSuppressionPreservesExplicitClickAndPinnedAttentionHighlight() {
        let sessionMonitor = makeSessionMonitor()
        let attention = makeSession(
            id: "suppressed-attention",
            phase: .waitingForInput,
            intervention: makeIntervention(id: "question-1", kind: .question, message: "Need your answer")
        )
        let controller = DetachedIslandWindowController(
            viewModel: makeViewModel(),
            sessionMonitor: sessionMonitor,
            onClose: {},
            shouldSuppressAttentionAutoOpen: { true }
        )
        defer { controller.dismiss() }

        controller.applySessionSnapshotForTesting([attention])
        controller.simulatePetTapForTesting()
        XCTAssertEqual(controller.renderedBubbleStateForTesting, .hoverPreview)
        XCTAssertTrue(controller.isBubbleVisibleForTesting)
        XCTAssertEqual(controller.currentExpandedRoute, .attentionNotification(attention))

        controller.togglePinnedBubbleForTesting()
        XCTAssertEqual(controller.renderedBubbleStateForTesting, .pinned)

        let nextAttention = makeSession(
            id: "next-attention",
            phase: .waitingForInput,
            intervention: makeIntervention(id: "question-2", kind: .question, message: "Another answer")
        )
        controller.applySessionSnapshotForTesting([nextAttention])
        XCTAssertEqual(controller.renderedBubbleStateForTesting, .pinned)
        XCTAssertEqual(controller.highlightedSessionStableID, nextAttention.stableId)
    }

    func testCompletedSessionAutoOpensCompletionBubbleInFloatingMode() {
        let originalAutoOpenCompletionPanel = AppSettings.autoOpenCompletionPanel
        AppSettings.autoOpenCompletionPanel = true
        defer { AppSettings.autoOpenCompletionPanel = originalAutoOpenCompletionPanel }

        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = [makeSession(id: "active", phase: .processing)]

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {},
            shouldSuppressAttentionAutoOpen: { true }
        )
        defer { controller.dismiss() }

        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220))

        let completed = makeCompletedSession(id: "completed")
        controller.applySessionSnapshotForTesting([completed])

        let bubblePresented = expectation(description: "completion bubble auto-opens")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            XCTAssertEqual(controller.renderedBubbleStateForTesting, .hoverPreview)
            XCTAssertTrue(controller.isBubbleVisibleForTesting)

            guard let notification = controller.currentActiveCompletionNotificationForTesting else {
                XCTFail("Expected active completion notification")
                bubblePresented.fulfill()
                return
            }

            XCTAssertEqual(notification.session.stableId, completed.stableId)
            XCTAssertEqual(notification.kind, .completed)
            XCTAssertEqual(
                controller.currentExpandedRoute,
                .completionNotification(notification)
            )
            bubblePresented.fulfill()
        }

        wait(for: [bubblePresented], timeout: 1.0)
    }

    func testHiddenFloatingWindowKeepsCompletionUntilPresented() {
        let originalAutoOpenCompletionPanel = AppSettings.autoOpenCompletionPanel
        AppSettings.autoOpenCompletionPanel = true
        defer { AppSettings.autoOpenCompletionPanel = originalAutoOpenCompletionPanel }

        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        let registry = SessionCompletionNotificationRegistry()
        let sessionId = "hidden-completion-\(UUID().uuidString)"
        let activityAt = Date()
        let processing = makeCodexCompletedSession(id: sessionId, phase: .processing, lastActivity: activityAt)
        let completed = makeCodexCompletedSession(id: sessionId, lastActivity: activityAt)
        sessionMonitor.instances = [processing]
        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            completionNotificationRegistry: registry,
            onClose: {}
        )
        defer { controller.dismiss() }

        controller.applySessionSnapshotForTesting([completed])
        XCTAssertNil(controller.currentActiveCompletionNotificationForTesting)
        XCTAssertEqual(registry.pendingNotifications.count, 1)

        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220))
        XCTAssertEqual(controller.currentActiveCompletionNotificationForTesting?.session.sessionId, sessionId)
        XCTAssertTrue(registry.pendingNotifications.isEmpty)
    }

    // ================================================================
    // MARK: - T23 自动完成弹窗不抢占键盘焦点
    // ================================================================

    func testHiddenFloatingWindowPresentDefaultsToNonActivatingShow() {
        // 默认参数 present = 自动展示路径：通知弹出且不得激活应用
        let originalAutoOpenCompletionPanel = AppSettings.autoOpenCompletionPanel
        AppSettings.autoOpenCompletionPanel = true
        defer { AppSettings.autoOpenCompletionPanel = originalAutoOpenCompletionPanel }

        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        let registry = SessionCompletionNotificationRegistry()
        let sessionId = "silent-present-\(UUID().uuidString)"
        let activityAt = Date()
        let processing = makeCodexCompletedSession(id: sessionId, phase: .processing, lastActivity: activityAt)
        let completed = makeCodexCompletedSession(id: sessionId, lastActivity: activityAt)
        sessionMonitor.instances = [processing]
        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            completionNotificationRegistry: registry,
            onClose: {}
        )
        defer { controller.dismiss() }

        // 窗口保持隐藏：完成通知滞留队列
        controller.applySessionSnapshotForTesting([completed])
        XCTAssertNil(controller.currentActiveCompletionNotificationForTesting)
        XCTAssertEqual(registry.pendingNotifications.count, 1)

        // 默认参数 present：通知弹出且不得激活应用抢占键盘焦点
        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220))
        XCTAssertEqual(controller.currentActiveCompletionNotificationForTesting?.session.sessionId, sessionId)
        XCTAssertTrue(registry.pendingNotifications.isEmpty)
        XCTAssertEqual(
            controller.lastShowWindowActivatedApplicationForTesting,
            false,
            "自动完成弹窗展示必须走非激活路径，不得抢占键盘焦点"
        )
    }

    func testCompletionNotificationAutoPresentationNeverActivatesApplication() {
        // ============================================================
        // T23 守卫：窗口可见时完成通知走 bubble 链自动弹出
        // 全程不触发 showWindow 激活路径（spy 保持 false）
        // 注：注入独立 registry——默认 .shared 单例会被同批先行的
        // 完成通知测试污染（同 id 通知已消费），导致本测试受批内
        // 执行顺序影响（单跑过、全类跑挂）
        // ============================================================
        let originalAutoOpenCompletionPanel = AppSettings.autoOpenCompletionPanel
        AppSettings.autoOpenCompletionPanel = true
        defer { AppSettings.autoOpenCompletionPanel = originalAutoOpenCompletionPanel }

        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = [makeSession(id: "active", phase: .processing)]
        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            // 测试隔离：注入独立 registry——默认 .shared 单例会与前序测试
            // 消费的同 id 通知去重冲突，导致本测试通知不入队（全类跑挂根因）
            completionNotificationRegistry: SessionCompletionNotificationRegistry(),
            onClose: {},
            shouldSuppressAttentionAutoOpen: { true }
        )
        defer { controller.dismiss() }

        // 静默 present：窗口可见且不激活
        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220), activatesApplication: false)
        XCTAssertEqual(controller.lastShowWindowActivatedApplicationForTesting, false)

        // 完成通知自动弹出（bubble 链，不经 showWindow 激活路径）
        let completed = makeCompletedSession(id: "completed")
        controller.applySessionSnapshotForTesting([completed])

        let bubblePresented = expectation(description: "completion bubble auto-opens silently")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            XCTAssertEqual(controller.renderedBubbleStateForTesting, .hoverPreview)
            XCTAssertEqual(
                controller.lastShowWindowActivatedApplicationForTesting,
                false,
                "完成通知自动弹出不得触发激活路径"
            )
            bubblePresented.fulfill()
        }

        wait(for: [bubblePresented], timeout: 1.0)
    }

    func testExplicitPresentStillActivatesApplication() {
        // 用户主动路径：显式请求激活必须保持抢焦点语义
        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        defer { controller.dismiss() }

        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220), activatesApplication: true)
        XCTAssertEqual(controller.lastShowWindowActivatedApplicationForTesting, true)
    }

    func testCodexCompletionBubbleOpensWhileClaudeSessionIsActive() {
        let originalAutoOpenCompletionPanel = AppSettings.autoOpenCompletionPanel
        AppSettings.autoOpenCompletionPanel = true
        defer { AppSettings.autoOpenCompletionPanel = originalAutoOpenCompletionPanel }

        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        let sessionId = "codex-completed-\(UUID().uuidString)"
        let activityAt = Date()
        let activeClaude = makeSession(id: "claude-active", phase: .processing)
        let codexProcessing = makeCodexCompletedSession(
            id: sessionId,
            phase: .processing,
            lastActivity: activityAt
        )
        let codexCompleted = makeCodexCompletedSession(id: sessionId, lastActivity: activityAt)
        sessionMonitor.instances = [activeClaude, codexProcessing]

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        defer { controller.dismiss() }

        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220))
        controller.applySessionSnapshotForTesting([activeClaude, codexCompleted])

        let presented = expectation(description: "codex completion appears despite active claude")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            XCTAssertEqual(controller.currentActiveCompletionNotificationForTesting?.session.sessionId, sessionId)
            XCTAssertEqual(controller.renderedBubbleStateForTesting, .hoverPreview)
            XCTAssertTrue(controller.isBubbleVisibleForTesting)
            presented.fulfill()
        }

        wait(for: [presented], timeout: 1.0)

        controller.applySessionSnapshotForTesting([
            makeCodexCompletedSession(id: sessionId, phase: .processing, lastActivity: activityAt)
        ])
        controller.applySessionSnapshotForTesting([
            makeCodexCompletedSession(id: sessionId, lastActivity: activityAt)
        ])

        let notDuplicated = expectation(description: "replayed codex completion is not queued twice")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            XCTAssertEqual(controller.currentActiveCompletionNotificationForTesting?.session.sessionId, sessionId)
            XCTAssertTrue(controller.pendingCompletionNotificationsForTesting.isEmpty)
            notDuplicated.fulfill()
        }

        wait(for: [notDuplicated], timeout: 1.0)
    }

    func testCodexCompletionBubbleOpensWhileAnotherCodexSessionIsActive() {
        let originalAutoOpenCompletionPanel = AppSettings.autoOpenCompletionPanel
        AppSettings.autoOpenCompletionPanel = true
        defer { AppSettings.autoOpenCompletionPanel = originalAutoOpenCompletionPanel }

        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        let completedSessionId = "codex-completed-\(UUID().uuidString)"
        let activeSessionId = "codex-active-\(UUID().uuidString)"
        let activityAt = Date()
        let activeCodex = makeCodexCompletedSession(
            id: activeSessionId,
            phase: .processing,
            lastActivity: activityAt
        )
        let codexProcessing = makeCodexCompletedSession(
            id: completedSessionId,
            phase: .processing,
            lastActivity: activityAt
        )
        let codexCompleted = makeCodexCompletedSession(
            id: completedSessionId,
            lastActivity: activityAt
        )
        sessionMonitor.instances = [activeCodex, codexProcessing]

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        defer { controller.dismiss() }

        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220))
        controller.applySessionSnapshotForTesting([activeCodex, codexCompleted])

        let presented = expectation(description: "codex completion appears despite another active codex")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            XCTAssertEqual(controller.currentActiveCompletionNotificationForTesting?.session.sessionId, completedSessionId)
            XCTAssertEqual(controller.renderedBubbleStateForTesting, .hoverPreview)
            XCTAssertTrue(controller.isBubbleVisibleForTesting)
            presented.fulfill()
        }

        wait(for: [presented], timeout: 1.0)
    }

    func testRemoteCodexEmptyStopOpensOnceAndLateReplyDoesNotReplay() throws {
        for phase in [SessionPhase.idle, .processing] {
            for pid in [nil, 4242] as [Int?] {
                try XCTContext.runActivity(named: "phase: \(phase), PID: \(String(describing: pid))") { _ in
                    try assertRemoteCodexEmptyStopOpensOnce(initialPhase: phase, hookPID: pid)
                }
            }
        }
    }

    private func assertRemoteCodexEmptyStopOpensOnce(
        initialPhase: SessionPhase,
        hookPID: Int? = nil
    ) throws {
        let sessionId = "remote-codex-late-reply-\(UUID().uuidString)"
        var initial = makeSession(id: sessionId, phase: initialPhase, clientInfo: .codexCLI())
        initial.provider = .codex
        initial.ingress = .remoteBridge
        initial.pid = initialPhase == .processing ? hookPID : nil

        try withRemoteCodexController(initial: initial) { controller in
            // Discovery snapshots omit the PID carried by real remote hooks.
            var snapshot = initial
            snapshot.pid = nil
            controller.applySessionSnapshotForTesting([snapshot])
            XCTAssertNil(controller.currentActiveCompletionNotificationForTesting)

            var emptyStop = snapshot
            emptyStop.phase = .idle
            emptyStop.pid = hookPID
            emptyStop.hasRemoteCodexTurnCompletion = true
            controller.applySessionSnapshotForTesting([emptyStop])
            let notification = try XCTUnwrap(controller.currentActiveCompletionNotificationForTesting)
            XCTAssertNil(notification.session.lastMessage)
            XCTAssertEqual(notification.kind, .completed)
            XCTAssertEqual(controller.currentExpandedRoute, .completionNotification(notification))

            var reply = makeCodexCompletedSession(id: sessionId)
            reply.clientInfo = .codexCLI()
            reply.ingress = .remoteBridge
            reply.pid = hookPID.map { $0 + 1 }
            reply.hasRemoteCodexTurnCompletion = true
            var replay = reply
            replay.pid = nil
            controller.applySessionSnapshotForTesting([replay])
            XCTAssertEqual(controller.currentActiveCompletionNotificationForTesting?.id, notification.id)
            XCTAssertNil(controller.currentActiveCompletionNotificationForTesting?.session.lastMessage)
            XCTAssertTrue(controller.pendingCompletionNotificationsForTesting.isEmpty)

            controller.applySessionSnapshotForTesting([reply])
            XCTAssertEqual(controller.currentActiveCompletionNotificationForTesting?.id, notification.id)
            let dismissed = expectation(description: "late reply notification dismisses without replay")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                XCTAssertNil(controller.currentActiveCompletionNotificationForTesting)
                controller.applySessionSnapshotForTesting([reply])
                XCTAssertNil(controller.currentActiveCompletionNotificationForTesting)
                XCTAssertTrue(controller.pendingCompletionNotificationsForTesting.isEmpty)
                dismissed.fulfill()
            }
            wait(for: [dismissed], timeout: 1.0)
        }
    }

    func testSuppressedRemoteCodexLateReplyDoesNotReplayAfterUnmuting() {
        let cases: [(pid: Int?, disconnect: Bool)] = [(nil, false), (4242, false), (4242, true)]
        for phase in [SessionPhase.idle, .processing] {
            for (pid, disconnect) in cases {
                XCTContext.runActivity(named: "phase: \(phase), PID: \(String(describing: pid)), disconnect: \(disconnect)") { _ in
                    assertSuppressedRemoteCodexStopDoesNotReplay(
                        initialPhase: phase, hookPID: pid, disconnectBeforeUnmuting: disconnect
                    )
                }
            }
        }
    }

    private func assertSuppressedRemoteCodexStopDoesNotReplay(
        initialPhase: SessionPhase,
        hookPID: Int? = nil,
        disconnectBeforeUnmuting: Bool = false
    ) {
        let originalMuteUntil = AppSettings.temporarilyMuteNotificationsUntil
        AppSettings.muteReminderNotifications(for: 60)
        defer { AppSettings.temporarilyMuteNotificationsUntil = originalMuteUntil }

        let sessionId = "remote-codex-suppressed-late-reply-\(UUID().uuidString)"
        var initial = makeSession(id: sessionId, phase: initialPhase, clientInfo: .codexCLI())
        initial.provider = .codex
        initial.ingress = .remoteBridge

        withRemoteCodexController(initial: initial) { controller in
            var emptyStop = initial
            emptyStop.phase = .idle
            emptyStop.pid = hookPID
            emptyStop.hasRemoteCodexTurnCompletion = true
            controller.applySessionSnapshotForTesting([emptyStop])
            XCTAssertNil(controller.currentActiveCompletionNotificationForTesting)

            var reply = makeCodexCompletedSession(id: sessionId)
            reply.clientInfo = .codexCLI()
            reply.ingress = .remoteBridge
            reply.pid = hookPID.map { $0 + 1 }
            reply.hasRemoteCodexTurnCompletion = true
            controller.applySessionSnapshotForTesting([reply])
            XCTAssertNil(controller.currentActiveCompletionNotificationForTesting)

            var replay = reply
            replay.pid = nil
            controller.applySessionSnapshotForTesting([replay])

            if disconnectBeforeUnmuting {
                replay.connectionState = .disconnected
                controller.applySessionSnapshotForTesting([replay])
                XCTAssertFalse(SessionCompletionStateEvaluator.isCompletedReadySession(replay))
                XCTAssertNil(SessionCompletionKey.make(for: replay))
                XCTAssertNil(controller.currentActiveCompletionNotificationForTesting)
            }

            AppSettings.clearReminderNotificationMute()
            XCTAssertFalse(AppSettings.areReminderNotificationsSuppressed)
            controller.applySessionSnapshotForTesting([reply])
            XCTAssertNil(controller.currentActiveCompletionNotificationForTesting)
            XCTAssertEqual(controller.renderedBubbleStateForTesting, .hidden)
            XCTAssertFalse(controller.isBubbleVisibleForTesting)
            XCTAssertTrue(controller.pendingCompletionNotificationsForTesting.isEmpty)

            if disconnectBeforeUnmuting {
                // The next turn must still notify after the skipped turn reconnects.
                var next = reply
                next.phase = .processing
                next.hasRemoteCodexTurnCompletion = false
                next.completionSequence += 1
                controller.applySessionSnapshotForTesting([next])
                next.phase = .idle
                next.hasRemoteCodexTurnCompletion = true
                controller.applySessionSnapshotForTesting([next])
                XCTAssertEqual(
                    controller.currentActiveCompletionNotificationForTesting?.identity,
                    SessionCompletionNotification(session: next, kind: .completed).identity
                )
            }
        }
    }

    func testPresentDoesNotReplayExistingRemoteCodexCompletion() {
        for state in [SessionConnectionState.connected, .disconnected] {
            XCTContext.runActivity(named: "initial connection: \(state)") { _ in
                assertPresentDoesNotReplayRemoteCodexCompletion(connectionState: state)
            }
        }
    }

    private func assertPresentDoesNotReplayRemoteCodexCompletion(connectionState: SessionConnectionState) {
        var completed = makeCodexCompletedSession(id: "remote-codex-existing-\(UUID().uuidString)")
        completed.ingress = .remoteBridge
        completed.connectionState = connectionState
        completed.hasRemoteCodexTurnCompletion = true
        withRemoteCodexController(initial: completed) { controller in
            for (pid, state) in [
                (nil, SessionConnectionState.connected), (4242, .disconnected),
                (nil, .connected), (4243, .connected)
            ] as [(Int?, SessionConnectionState)] {
                completed.pid = pid
                completed.connectionState = state
                controller.applySessionSnapshotForTesting([completed])

                XCTAssertNil(controller.currentActiveCompletionNotificationForTesting)
                XCTAssertTrue(controller.pendingCompletionNotificationsForTesting.isEmpty)
            }
        }
    }

    private func withRemoteCodexController(
        initial: SessionState,
        _ body: (DetachedIslandWindowController) throws -> Void
    ) rethrows {
        let originalAutoOpenCompletionPanel = AppSettings.autoOpenCompletionPanel
        AppSettings.autoOpenCompletionPanel = true
        defer { AppSettings.autoOpenCompletionPanel = originalAutoOpenCompletionPanel }

        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = [initial]
        // Keep actor-owned dependencies alive through AppKit autorelease pools;
        // release them from asynchronous teardown with a Swift task context.
        let registry = SessionCompletionNotificationRegistry()
        completionRegistries.append(registry)
        let controller = DetachedIslandWindowController(
            viewModel: makeViewModel(),
            sessionMonitor: sessionMonitor,
            completionNotificationRegistry: registry,
            onClose: {}
        )
        controller.completionNotificationDismissDelay = 0.1
        defer { controller.dismiss() }
        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220))
        try body(controller)
    }

    func testDismissedCodexCompletionDoesNotReopenAfterThreadRefresh() {
        let originalAutoOpenCompletionPanel = AppSettings.autoOpenCompletionPanel
        AppSettings.autoOpenCompletionPanel = true
        defer { AppSettings.autoOpenCompletionPanel = originalAutoOpenCompletionPanel }

        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        let sessionId = "codex-completed-\(UUID().uuidString)"
        let activityAt = Date()
        let codexCompleted = makeCodexCompletedSession(id: sessionId, lastActivity: activityAt)
        sessionMonitor.instances = [
            makeCodexCompletedSession(id: sessionId, phase: .processing, lastActivity: activityAt)
        ]

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        controller.completionNotificationDismissDelay = 0.2
        defer { controller.dismiss() }

        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220))
        controller.applySessionSnapshotForTesting([codexCompleted])

        let bubblePresented = expectation(description: "codex completion bubble auto-opens")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            XCTAssertNotNil(controller.currentActiveCompletionNotificationForTesting)
            bubblePresented.fulfill()
        }

        wait(for: [bubblePresented], timeout: 1.0)

        let bubbleDismissed = expectation(description: "codex completion bubble auto-dismisses")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            XCTAssertNil(controller.currentActiveCompletionNotificationForTesting)
            bubbleDismissed.fulfill()
        }

        wait(for: [bubbleDismissed], timeout: 1.0)

        controller.applySessionSnapshotForTesting([
            makeCodexCompletedSession(id: sessionId, phase: .processing, lastActivity: activityAt)
        ])
        controller.applySessionSnapshotForTesting([
            makeCodexCompletedSession(id: sessionId, lastActivity: activityAt)
        ])

        XCTAssertNil(controller.currentActiveCompletionNotificationForTesting)
        waitForBubbleHidden(controller)
    }

    func testDismissedCodexCompletionCanOpenForLaterActivity() {
        let originalAutoOpenCompletionPanel = AppSettings.autoOpenCompletionPanel
        AppSettings.autoOpenCompletionPanel = true
        defer { AppSettings.autoOpenCompletionPanel = originalAutoOpenCompletionPanel }

        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        let sessionId = "codex-completed-\(UUID().uuidString)"
        let firstActivityAt = Date()
        let laterActivityAt = firstActivityAt.addingTimeInterval(5)
        sessionMonitor.instances = [
            makeCodexCompletedSession(
                id: sessionId,
                phase: .processing,
                lastActivity: firstActivityAt,
                turnId: "turn-1"
            )
        ]

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        controller.completionNotificationDismissDelay = 0.2
        defer { controller.dismiss() }

        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220))
        controller.applySessionSnapshotForTesting([
            makeCodexCompletedSession(id: sessionId, lastActivity: firstActivityAt, turnId: "turn-1")
        ])

        let firstBubblePresented = expectation(description: "first codex completion opens")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            XCTAssertNotNil(controller.currentActiveCompletionNotificationForTesting)
            firstBubblePresented.fulfill()
        }

        wait(for: [firstBubblePresented], timeout: 1.0)

        let firstBubbleDismissed = expectation(description: "first codex completion dismisses")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            XCTAssertNil(controller.currentActiveCompletionNotificationForTesting)
            firstBubbleDismissed.fulfill()
        }

        wait(for: [firstBubbleDismissed], timeout: 1.0)

        controller.applySessionSnapshotForTesting([
            makeCodexCompletedSession(
                id: sessionId,
                phase: .processing,
                lastActivity: laterActivityAt,
                turnId: "turn-2"
            )
        ])
        controller.applySessionSnapshotForTesting([
            makeCodexCompletedSession(id: sessionId, lastActivity: laterActivityAt, turnId: "turn-2")
        ])

        let laterBubblePresented = expectation(description: "later codex completion opens")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            guard let notification = controller.currentActiveCompletionNotificationForTesting else {
                XCTFail("Expected later completion notification")
                laterBubblePresented.fulfill()
                return
            }

            XCTAssertEqual(notification.session.sessionId, sessionId)
            XCTAssertEqual(notification.session.lastActivity, laterActivityAt)
            laterBubblePresented.fulfill()
        }

        wait(for: [laterBubblePresented], timeout: 1.0)
    }

    func testQoderCLIEndedSessionAutoOpensCompletionBubbleAfterWaitingForInput() {
        let originalAutoOpenCompletionPanel = AppSettings.autoOpenCompletionPanel
        AppSettings.autoOpenCompletionPanel = true
        defer { AppSettings.autoOpenCompletionPanel = originalAutoOpenCompletionPanel }

        let qoderCLIClientInfo = makeQoderCLIClientInfo()
        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = [
            makeSession(
                id: "qoder-cli",
                phase: .waitingForInput,
                clientInfo: qoderCLIClientInfo
            )
        ]

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        defer { controller.dismiss() }

        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220))
        controller.applySessionSnapshotForTesting([
            makeSession(
                id: "qoder-cli",
                phase: .ended,
                clientInfo: qoderCLIClientInfo,
                conversationInfo: ConversationInfo(
                    summary: nil,
                    lastMessage: "Qoder finished",
                    lastMessageRole: "assistant",
                    lastToolName: nil,
                    firstUserMessage: "Do it",
                    lastUserMessageDate: Date()
                )
            )
        ])

        let bubblePresented = expectation(description: "qoder cli ended bubble auto-opens")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            XCTAssertEqual(controller.renderedBubbleStateForTesting, .hoverPreview)
            XCTAssertTrue(controller.isBubbleVisibleForTesting)

            guard let notification = controller.currentActiveCompletionNotificationForTesting else {
                XCTFail("Expected active completion notification")
                bubblePresented.fulfill()
                return
            }

            XCTAssertEqual(notification.session.stableId, "qoder-cli")
            XCTAssertEqual(notification.kind, .ended)
            XCTAssertEqual(
                controller.currentExpandedRoute,
                .completionNotification(notification)
            )
            bubblePresented.fulfill()
        }

        wait(for: [bubblePresented], timeout: 1.0)
    }

    func testCompletionBubbleAutoDismissesEvenWhileHoveredInFloatingMode() {
        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        let completed = makeCompletedSession(id: "completed")
        sessionMonitor.instances = [completed]

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        controller.completionNotificationDismissDelay = 1.0
        defer { controller.dismiss() }

        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220))
        controller.presentCompletionNotificationForTesting(
            SessionCompletionNotification(session: completed, kind: .completed)
        )

        let bubblePresented = expectation(description: "completion bubble becomes active")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            XCTAssertNotNil(controller.currentActiveCompletionNotificationForTesting)
            controller.simulateCompletionNotificationHoverForTesting(true)
            bubblePresented.fulfill()
        }

        wait(for: [bubblePresented], timeout: 1.0)

        let bubbleDismissed = expectation(description: "completion bubble auto-dismisses")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            XCTAssertNil(controller.currentActiveCompletionNotificationForTesting)
            XCTAssertEqual(controller.renderedBubbleStateForTesting, .hidden)
            XCTAssertFalse(controller.isBubbleVisibleForTesting)
            bubbleDismissed.fulfill()
        }

        wait(for: [bubbleDismissed], timeout: 2.0)
    }

    func testDisablingCompletionNotificationsPreventsFloatingCompletionBubble() {
        let originalAutoOpenCompletionPanel = AppSettings.autoOpenCompletionPanel
        AppSettings.autoOpenCompletionPanel = false
        defer { AppSettings.autoOpenCompletionPanel = originalAutoOpenCompletionPanel }

        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = [makeSession(id: "active", phase: .processing)]

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        defer { controller.dismiss() }

        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220))
        controller.applySessionSnapshotForTesting([makeCompletedSession(id: "completed")])

        let noBubble = expectation(description: "completion bubble stays hidden")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            XCTAssertNil(controller.currentActiveCompletionNotificationForTesting)
            XCTAssertEqual(controller.renderedBubbleStateForTesting, .hidden)
            XCTAssertFalse(controller.isBubbleVisibleForTesting)
            noBubble.fulfill()
        }

        wait(for: [noBubble], timeout: 1.0)
    }

    func testDismissAttentionBubbleHidesHoverPreview() {
        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = [makeSession(id: "active", phase: .processing)]

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        defer { controller.dismiss() }

        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220))
        controller.presentHoverBubbleForTesting()

        XCTAssertEqual(controller.renderedBubbleStateForTesting, .hoverPreview)
        XCTAssertTrue(controller.isBubbleVisibleForTesting)

        controller.dismissAttentionBubble()

        let bubbleDismissed = expectation(description: "attention bubble fully dismisses")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            XCTAssertFalse(controller.isBubbleVisibleForTesting)
            XCTAssertEqual(controller.renderedBubbleStateForTesting, .hidden)
            bubbleDismissed.fulfill()
        }

        wait(for: [bubbleDismissed], timeout: 1.0)
    }

    func testClickedBubbleAutoHidesWhenNotHoveredWithinGraceDelay() {
        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = [makeSession(id: "active", phase: .processing)]

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        controller.bubbleHoverGraceDelay = 0.1
        defer { controller.dismiss() }

        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220))
        controller.simulatePetTapForTesting()

        let bubbleDismissed = expectation(description: "clicked bubble auto hides")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            XCTAssertEqual(controller.renderedBubbleStateForTesting, .hidden)
            XCTAssertFalse(controller.isBubbleVisibleForTesting)
            bubbleDismissed.fulfill()
        }

        wait(for: [bubbleDismissed], timeout: 1.0)
    }

    func testClickedBubbleStaysVisibleAfterBubbleHover() {
        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = [makeSession(id: "active", phase: .processing)]

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        controller.bubbleHoverGraceDelay = 0.1
        defer { controller.dismiss() }

        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220))
        controller.simulatePetTapForTesting()
        controller.simulateBubbleHoverForTesting(true)

        let bubbleRemainsVisible = expectation(description: "hover cancels auto hide")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            XCTAssertEqual(controller.renderedBubbleStateForTesting, .hoverPreview)
            XCTAssertTrue(controller.isBubbleVisibleForTesting)
            bubbleRemainsVisible.fulfill()
        }

        wait(for: [bubbleRemainsVisible], timeout: 1.0)
    }

    func testOutsideBubbleClickHidesPinnedBubble() {
        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = [makeSession(id: "active", phase: .processing)]

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        defer { controller.dismiss() }

        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220))
        controller.togglePinnedBubbleForTesting()

        XCTAssertEqual(controller.renderedBubbleStateForTesting, .pinned)
        XCTAssertTrue(controller.isBubbleVisibleForTesting)

        controller.simulateOutsideBubbleClickForTesting(screenLocation: CGPoint(x: 32, y: 32))

        let bubbleDismissed = expectation(description: "outside click hides pinned bubble")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            XCTAssertEqual(controller.renderedBubbleStateForTesting, .hidden)
            XCTAssertFalse(controller.isBubbleVisibleForTesting)
            bubbleDismissed.fulfill()
        }

        wait(for: [bubbleDismissed], timeout: 1.0)
    }

    func testOutsideBubbleClickHidesHoverPreviewBubble() {
        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = [makeSession(id: "active", phase: .processing)]

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        defer { controller.dismiss() }

        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220))
        controller.presentHoverBubbleForTesting()

        XCTAssertEqual(controller.renderedBubbleStateForTesting, .hoverPreview)
        XCTAssertTrue(controller.isBubbleVisibleForTesting)

        controller.simulateOutsideBubbleClickForTesting(screenLocation: CGPoint(x: 32, y: 32))

        let bubbleDismissed = expectation(description: "outside click hides hover bubble")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            XCTAssertEqual(controller.renderedBubbleStateForTesting, .hidden)
            XCTAssertFalse(controller.isBubbleVisibleForTesting)
            bubbleDismissed.fulfill()
        }

        wait(for: [bubbleDismissed], timeout: 1.0)
    }

    func testPinnedBubbleKeepsSessionListAndHighlightStateSeparateFromRoute() {
        let active = makeSession(id: "active", phase: .processing)
        let attention = makeSession(
            id: "attention",
            phase: .waitingForInput,
            intervention: makeIntervention(
                id: "question-1",
                kind: .question,
                message: "Need your answer"
            )
        )
        var tracker = SessionManualAttentionTracker()
        let interactionModel = DetachedIslandInteractionModel()
        let bubbleViewState = DetachedIslandBubbleViewState()
        let viewModel = makeViewModel()

        interactionModel.togglePinned(canPresentBubble: true)
        _ = tracker.consumeNewAttentionSession(from: [active])
        let target = tracker.consumeNewAttentionSession(from: [active, attention])
        bubbleViewState.highlightedSessionStableID = target?.stableId

        XCTAssertEqual(interactionModel.bubbleContentMode, .pinnedList)
        XCTAssertEqual(
            DetachedIslandContentModel.route(
                for: [active, attention],
                viewModel: viewModel,
                mode: .pinnedList
            ),
            .sessionList
        )
        XCTAssertEqual(bubbleViewState.highlightedSessionStableID, attention.stableId)
    }

    func testWindowOriginPreservesPetAnchorWhenBubbleExpandsRight() {
        let hiddenLayout = DetachedIslandWindowLayout(
            containerSize: CGSize(width: 92, height: 92),
            petFrame: CGRect(x: 0, y: 0, width: 92, height: 92),
            bubbleFrame: nil,
            bubblePlacement: .topRight,
            petAnchorInWindow: CGPoint(x: 46, y: 46),
            bubbleContentMode: nil
        )
        let hiddenFrame = NSRect(origin: CGPoint(x: 220, y: 420), size: hiddenLayout.containerSize)
        let anchor = DetachedIslandWindowController.petAnchorScreenPoint(for: hiddenFrame, layout: hiddenLayout)

        let expandedLayout = DetachedIslandWindowLayout(
            containerSize: CGSize(width: 464, height: 164),
            petFrame: CGRect(x: 0, y: 36, width: 92, height: 92),
            bubbleFrame: CGRect(x: 104, y: 12, width: 360, height: 140),
            bubblePlacement: .topRight,
            petAnchorInWindow: CGPoint(x: 46, y: 82),
            bubbleContentMode: .hoverPreview
        )

        let expandedOrigin = DetachedIslandWindowController.windowOrigin(
            preservingPetAnchorAt: anchor,
            layout: expandedLayout
        )
        let expandedFrame = NSRect(origin: expandedOrigin, size: expandedLayout.containerSize)

        XCTAssertEqual(
            DetachedIslandWindowController.petAnchorScreenPoint(
                for: expandedFrame,
                layout: expandedLayout
            ).x,
            anchor.x,
            accuracy: 0.5
        )
        XCTAssertEqual(
            DetachedIslandWindowController.petAnchorScreenPoint(
                for: expandedFrame,
                layout: expandedLayout
            ).y,
            anchor.y,
            accuracy: 0.5
        )
    }

    func testWindowOriginPreservesPetAnchorWhenBubbleExpandsLeft() {
        let hiddenLayout = DetachedIslandWindowLayout(
            containerSize: CGSize(width: 92, height: 92),
            petFrame: CGRect(x: 0, y: 0, width: 92, height: 92),
            bubbleFrame: nil,
            bubblePlacement: .bottomLeft,
            petAnchorInWindow: CGPoint(x: 46, y: 46),
            bubbleContentMode: nil
        )
        let hiddenFrame = NSRect(origin: CGPoint(x: 980, y: 420), size: hiddenLayout.containerSize)
        let anchor = DetachedIslandWindowController.petAnchorScreenPoint(for: hiddenFrame, layout: hiddenLayout)

        let expandedLayout = DetachedIslandWindowLayout(
            containerSize: CGSize(width: 464, height: 164),
            petFrame: CGRect(x: 372, y: 0, width: 92, height: 92),
            bubbleFrame: CGRect(x: 0, y: 24, width: 360, height: 140),
            bubblePlacement: .bottomLeft,
            petAnchorInWindow: CGPoint(x: 418, y: 46),
            bubbleContentMode: .hoverPreview
        )

        let expandedOrigin = DetachedIslandWindowController.windowOrigin(
            preservingPetAnchorAt: anchor,
            layout: expandedLayout
        )
        let expandedFrame = NSRect(origin: expandedOrigin, size: expandedLayout.containerSize)

        XCTAssertEqual(
            DetachedIslandWindowController.petAnchorScreenPoint(
                for: expandedFrame,
                layout: expandedLayout
            ).x,
            anchor.x,
            accuracy: 0.5
        )
        XCTAssertEqual(
            DetachedIslandWindowController.petAnchorScreenPoint(
                for: expandedFrame,
                layout: expandedLayout
            ).y,
            anchor.y,
            accuracy: 0.5
        )
    }

    func testConversationPreviewBuilderPrefersInterventionSummaryForAttentionSessions() {
        let session = makeSession(
            id: "approval",
            phase: .waitingForApproval(
                PermissionContext(
                    toolUseId: "tool-1",
                    toolName: "Edit",
                    toolInput: nil,
                    receivedAt: Date()
                )
            ),
            intervention: makeIntervention(
                id: "approval-1",
                kind: .approval,
                message: "Allow editing config?"
            ),
            chatItems: [
                ChatHistoryItem(id: "user-1", type: .user("Do it"), timestamp: Date()),
                ChatHistoryItem(id: "assistant-1", type: .assistant("Working"), timestamp: Date())
            ]
        )

        XCTAssertEqual(
            SessionConversationPreviewBuilder.attentionSummary(for: session),
            "Allow editing config?"
        )
    }

    func testConversationPreviewBuilderFallsBackToConversationLastMessage() {
        let session = makeSession(
            id: "fallback",
            phase: .ended,
            conversationInfo: ConversationInfo(
                summary: nil,
                lastMessage: "Final answer",
                lastMessageRole: "assistant",
                lastToolName: nil,
                firstUserMessage: nil,
                lastUserMessageDate: nil
            )
        )

        XCTAssertEqual(
            SessionConversationPreviewBuilder.fallbackPreview(for: session),
            "Final answer"
        )
    }

    func testBubbleHideFadesBeforeCollapsingRenderedLayout() {
        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = [
            makeSession(id: "active", phase: .processing)
        ]

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        defer { controller.dismiss() }

        controller.presentHoverBubbleForTesting()
        XCTAssertEqual(controller.renderedBubbleStateForTesting, .hoverPreview)
        XCTAssertTrue(controller.isBubbleVisibleForTesting)

        controller.hideBubbleForTesting()

        XCTAssertEqual(controller.renderedBubbleStateForTesting, .hoverPreview)
        XCTAssertFalse(controller.isBubbleVisibleForTesting)

        waitForBubbleHidden(controller)
    }

    func testBubbleHideCollapsePreservesPetAnchorAfterFade() throws {
        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = [
            makeSession(id: "active", phase: .processing)
        ]

        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        defer { controller.dismiss() }

        controller.present(atPetAnchor: CGPoint(x: 1260, y: 180))
        controller.presentHoverBubbleForTesting()

        let expandedAnchor = try XCTUnwrap(controller.currentPetAnchor)
        controller.hideBubbleForTesting()
        waitForBubbleHidden(controller)
        let collapsedAnchor = try XCTUnwrap(controller.currentPetAnchor)

        XCTAssertEqual(collapsedAnchor.x, expandedAnchor.x, accuracy: 0.5)
        XCTAssertEqual(collapsedAnchor.y, expandedAnchor.y, accuracy: 0.5)
    }

    // ══════════════════════════════════════════════════════════════
    // MARK: - T30 自动弹出不拦鼠标、不抢焦点
    //
    // 指针位置与时间全部可注入：pointer 是可控 subject，scheduler
    // 是手动时钟；断言的是真实窗口状态（window.ignoresMouseEvents /
    // isKeyWindow）与真实路由，不是参数默认值。
    // ══════════════════════════════════════════════════════════════

    /// 构造带可注入指针与时钟的控制器，并走完 present + 交互抑制窗
    ///
    /// livePointerLocation 不注入时，实时位置与指针流保持一致：T32 起
    /// 穿透态会定时探测实时指针，既有用例推进手动时钟时不能把测试机
    /// 的真实鼠标位置（NSEvent.mouseLocation）读进本该可控的路由判定。
    private func makeRoutedController(
        sessions: [SessionState],
        pointer: CurrentValueSubject<CGPoint, Never>,
        scheduler: ManualDelayedWorkScheduler,
        livePointerLocation: (@MainActor () -> CGPoint?)? = nil
    ) -> DetachedIslandWindowController {
        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = sessions

        var resolvedLivePointerLocation: @MainActor () -> CGPoint? = { pointer.value }
        if let livePointerLocation {
            resolvedLivePointerLocation = livePointerLocation
        }
        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {},
            pointerLocationPublisher: pointer.eraseToAnyPublisher(),
            delayedWorkScheduler: scheduler,
            livePointerLocation: resolvedLivePointerLocation
        )
        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220), activatesApplication: false)
        controller.activateInteraction()
        // present 后 0.12s 的交互抑制窗结束，鼠标路由开始生效
        scheduler.advance(by: 0.12)
        return controller
    }

    /// 指针停在远处（既不在宠物上也不在面板上）
    private var farAwayPointerLocation: CGPoint { CGPoint(x: 10, y: 10) }

    func testAutomaticCompletionBubbleIsMouseTransparentUntilPointerMovesInside() throws {
        let pointer = CurrentValueSubject<CGPoint, Never>(farAwayPointerLocation)
        let scheduler = ManualDelayedWorkScheduler()
        let completed = makeCompletedSession(id: "completed")
        let controller = makeRoutedController(
            sessions: [completed],
            pointer: pointer,
            scheduler: scheduler
        )
        defer { controller.dismiss() }
        let window = try XCTUnwrap(controller.window)

        // 自动展示完成气泡
        controller.presentCompletionNotificationForTesting(
            SessionCompletionNotification(session: completed, kind: .completed)
        )
        XCTAssertEqual(controller.renderedBubbleStateForTesting, .hoverPreview)
        XCTAssertTrue(window.ignoresMouseEvents, "自动弹出的面板出现时必须对鼠标透明")

        // 指针在面板区域内移动
        let bubbleFrame = try XCTUnwrap(controller.bubbleScreenFrameForTesting)
        pointer.send(CGPoint(x: bubbleFrame.midX, y: bubbleFrame.midY))
        XCTAssertFalse(window.ignoresMouseEvents, "指针在面板内移动后应接受点击")

        // 指针离开面板
        pointer.send(farAwayPointerLocation)
        XCTAssertTrue(window.ignoresMouseEvents, "指针离开面板后应退回透明")
    }

    func testAutomaticPanelStaysTransparentWhenPointerWasAlreadyInsideAtAppearance() throws {
        let pointer = CurrentValueSubject<CGPoint, Never>(farAwayPointerLocation)
        let scheduler = ManualDelayedWorkScheduler()
        let controller = makeRoutedController(
            sessions: [makeSession(id: "active", phase: .processing)],
            pointer: pointer,
            scheduler: scheduler
        )
        defer { controller.dismiss() }
        let window = try XCTUnwrap(controller.window)

        // 先展开一次拿到面板位置，再收起
        controller.presentHoverBubbleForTesting()
        let bubbleFrame = try XCTUnwrap(controller.bubbleScreenFrameForTesting)
        controller.hideBubbleForTesting()

        // 指针预先停在面板位置上：面板再次出现时指针已在面板内
        pointer.send(CGPoint(x: bubbleFrame.midX, y: bubbleFrame.midY))
        controller.presentHoverBubbleForTesting()
        XCTAssertEqual(controller.renderedBubbleStateForTesting, .hoverPreview)
        XCTAssertTrue(
            window.ignoresMouseEvents,
            "面板刚出现时指针恰好在面板内：保持未就绪，这次点击必须穿透（防误点）"
        )

        // 指针真的动了（仍在面板内）
        let appearedFrame = try XCTUnwrap(controller.bubbleScreenFrameForTesting)
        pointer.send(CGPoint(x: appearedFrame.midX + 12, y: appearedFrame.midY))
        XCTAssertFalse(window.ignoresMouseEvents, "指针在面板内移动后才接受点击")
    }

    func testPetTapExpandsPanelThatIsClickableImmediately() throws {
        let pointer = CurrentValueSubject<CGPoint, Never>(farAwayPointerLocation)
        let scheduler = ManualDelayedWorkScheduler()
        let controller = makeRoutedController(
            sessions: [makeSession(id: "active", phase: .processing)],
            pointer: pointer,
            scheduler: scheduler
        )
        defer { controller.dismiss() }
        let window = try XCTUnwrap(controller.window)

        // 先展开一次拿到面板位置，再收起
        controller.simulatePetTapForTesting()
        let bubbleFrame = try XCTUnwrap(controller.bubbleScreenFrameForTesting)
        controller.simulatePetTapForTesting()

        // 指针停在面板位置上不动
        pointer.send(CGPoint(x: bubbleFrame.midX, y: bubbleFrame.midY))
        XCTAssertTrue(window.ignoresMouseEvents, "没有面板时该位置是透明的")

        // 用户主动展开（点宠物）：指针没动过，面板也必须立即可点
        controller.simulatePetTapForTesting()
        XCTAssertEqual(controller.renderedBubbleStateForTesting, .hoverPreview)
        XCTAssertFalse(window.ignoresMouseEvents, "用户主动展开的面板出现即可点击")
    }

    func testPetVisibleShapeAcceptsMouseWhileHitFrameDeadZonePassesThrough() throws {
        let pointer = CurrentValueSubject<CGPoint, Never>(farAwayPointerLocation)
        let scheduler = ManualDelayedWorkScheduler()
        let controller = makeRoutedController(sessions: [], pointer: pointer, scheduler: scheduler)
        defer { controller.dismiss() }
        let window = try XCTUnwrap(controller.window)
        let visibleFrame = try XCTUnwrap(controller.petVisibleScreenFrameForTesting)
        let hitFrame = try XCTUnwrap(controller.petInteractionScreenFrameForTesting)

        pointer.send(CGPoint(x: visibleFrame.midX, y: visibleFrame.midY))
        XCTAssertFalse(window.ignoresMouseEvents, "宠物可见形象内始终接受鼠标")

        // 死区：命中框内、可见形象外（92 与 74 之间）
        let deadZoneX = (hitFrame.minX + visibleFrame.minX) / 2
        pointer.send(CGPoint(x: deadZoneX, y: hitFrame.midY))
        XCTAssertTrue(window.ignoresMouseEvents, "命中框死区（92 与 74 之间）必须穿透")
    }

    func testPetHoverDwellShortOfThresholdDoesNotTriggerPreview() throws {
        let pointer = CurrentValueSubject<CGPoint, Never>(farAwayPointerLocation)
        let scheduler = ManualDelayedWorkScheduler()
        let controller = makeRoutedController(
            sessions: [makeSession(id: "active", phase: .processing)],
            pointer: pointer,
            scheduler: scheduler
        )
        defer { controller.dismiss() }
        let petVisibleFrame = try XCTUnwrap(controller.petVisibleScreenFrameForTesting)

        pointer.send(CGPoint(x: petVisibleFrame.midX, y: petVisibleFrame.midY))
        controller.simulatePetHoverForTesting(true)

        scheduler.advance(by: 0.24)
        XCTAssertEqual(controller.renderedBubbleStateForTesting, .hidden, "停留 0.24s 不触发悬停预览")

        scheduler.advance(by: 0.36)
        XCTAssertEqual(controller.renderedBubbleStateForTesting, .hoverPreview, "停留 0.6s 触发悬停预览")
    }

    func testLeavingPetBeforeDwellCancelsPendingPreview() throws {
        let pointer = CurrentValueSubject<CGPoint, Never>(farAwayPointerLocation)
        let scheduler = ManualDelayedWorkScheduler()
        let controller = makeRoutedController(
            sessions: [makeSession(id: "active", phase: .processing)],
            pointer: pointer,
            scheduler: scheduler
        )
        defer { controller.dismiss() }
        let petVisibleFrame = try XCTUnwrap(controller.petVisibleScreenFrameForTesting)

        pointer.send(CGPoint(x: petVisibleFrame.midX, y: petVisibleFrame.midY))
        controller.simulatePetHoverForTesting(true)
        scheduler.advance(by: 0.3)

        // 窗口穿透时收不到 SwiftUI 的悬停退出事件，靠指针位置几何兜底
        pointer.send(farAwayPointerLocation)
        scheduler.advance(by: 1.0)

        XCTAssertEqual(controller.renderedBubbleStateForTesting, .hidden, "指针离开后未触发的驻留计时必须取消")
    }

    func testHoverExpandedPreviewCollapsesAfterPointerLeavesForLongerThanGrace() throws {
        let pointer = CurrentValueSubject<CGPoint, Never>(farAwayPointerLocation)
        let scheduler = ManualDelayedWorkScheduler()
        let controller = makeRoutedController(
            sessions: [makeSession(id: "active", phase: .processing)],
            pointer: pointer,
            scheduler: scheduler
        )
        defer { controller.dismiss() }
        let petVisibleFrame = try XCTUnwrap(controller.petVisibleScreenFrameForTesting)
        let onPet = CGPoint(x: petVisibleFrame.midX, y: petVisibleFrame.midY)

        pointer.send(onPet)
        controller.simulatePetHoverForTesting(true)
        scheduler.advance(by: 0.6)
        XCTAssertEqual(controller.renderedBubbleStateForTesting, .hoverPreview)

        // 宽限内回到宠物：不收起
        pointer.send(farAwayPointerLocation)
        scheduler.advance(by: 1.0)
        pointer.send(onPet)
        scheduler.advance(by: 5.0)
        XCTAssertTrue(controller.isBubbleVisibleForTesting, "宽限内回到宠物不应收起")

        // 离开超过宽限：收起
        pointer.send(farAwayPointerLocation)
        scheduler.advance(by: 1.0)
        XCTAssertTrue(controller.isBubbleVisibleForTesting, "宽限未到不应收起")
        scheduler.advance(by: 0.6)
        XCTAssertFalse(controller.isBubbleVisibleForTesting, "离开超过 1.5s 宽限后应收起")
        waitForBubbleHidden(controller)
    }

    func testClickInsideReadyPanelDoesNotCollapseIt() throws {
        let pointer = CurrentValueSubject<CGPoint, Never>(farAwayPointerLocation)
        let scheduler = ManualDelayedWorkScheduler()
        let controller = makeRoutedController(
            sessions: [makeSession(id: "active", phase: .processing)],
            pointer: pointer,
            scheduler: scheduler
        )
        defer { controller.dismiss() }

        // 就绪面板内部的点击由面板自己消费，不收起
        controller.presentHoverBubbleForTesting()
        let bubbleFrame = try XCTUnwrap(controller.bubbleScreenFrameForTesting)
        let insidePanel = CGPoint(x: bubbleFrame.midX + 12, y: bubbleFrame.midY)
        pointer.send(insidePanel)
        XCTAssertFalse(controller.window?.ignoresMouseEvents ?? true)

        controller.simulateOutsideBubbleClickForTesting(screenLocation: insidePanel)
        XCTAssertTrue(controller.isBubbleVisibleForTesting, "就绪面板内部的点击不应收起面板")
    }

    func testClickInsideUnreadyPanelCollapsesIt() throws {
        let pointer = CurrentValueSubject<CGPoint, Never>(farAwayPointerLocation)
        let scheduler = ManualDelayedWorkScheduler()
        let controller = makeRoutedController(
            sessions: [makeSession(id: "active", phase: .processing)],
            pointer: pointer,
            scheduler: scheduler
        )
        defer { controller.dismiss() }

        controller.presentHoverBubbleForTesting()
        let bubbleFrame = try XCTUnwrap(controller.bubbleScreenFrameForTesting)

        // 未就绪面板上的点击会穿透到别的 App：同样按「点了外面」收起
        controller.simulateOutsideBubbleClickForTesting(
            screenLocation: CGPoint(x: bubbleFrame.midX, y: bubbleFrame.midY)
        )
        XCTAssertFalse(controller.isBubbleVisibleForTesting, "穿透到别的 App 的点击同样要收起面板")
    }

    func testAttentionAutoExpansionDoesNotOpenChatPanelWhenContentTypeIsChat() {
        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        let chatted = makeSession(id: "chatted", phase: .processing)
        sessionMonitor.instances = [chatted]
        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {}
        )
        defer { controller.dismiss() }
        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220), activatesApplication: false)

        // 残留的对话路由：用户点完成气泡进对话后点了外面收起
        viewModel.presentChat(for: chatted, reason: .click)
        guard case .chat = viewModel.contentType else {
            XCTFail("前置条件：contentType 应为 .chat")
            return
        }

        // 新的审批边沿：自动触发
        let attention = makeSession(
            id: "attention",
            phase: .waitingForApproval(
                PermissionContext(
                    toolUseId: "tool-1",
                    toolName: "Bash",
                    toolInput: nil,
                    receivedAt: Date()
                )
            )
        )
        controller.applySessionSnapshotForTesting([chatted, attention])

        XCTAssertEqual(controller.renderedBubbleStateForTesting, .hidden, "自动触发不得带出对话面板")
        guard case .chat(let current) = viewModel.contentType else {
            XCTFail("路由不得被自动触发改写")
            return
        }
        XCTAssertEqual(current.sessionId, chatted.sessionId, "展示后路由仍停在原对话")
    }

    func testPetHoverDoesNotOpenChatPanelWhenContentTypeIsChat() throws {
        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        let chatted = makeSession(id: "chatted", phase: .processing)
        sessionMonitor.instances = [chatted]
        let pointer = CurrentValueSubject<CGPoint, Never>(farAwayPointerLocation)
        let scheduler = ManualDelayedWorkScheduler()
        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {},
            pointerLocationPublisher: pointer.eraseToAnyPublisher(),
            delayedWorkScheduler: scheduler
        )
        defer { controller.dismiss() }
        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220), activatesApplication: false)
        controller.activateInteraction()
        scheduler.advance(by: 0.12)

        viewModel.presentChat(for: chatted, reason: .click)
        let petVisibleFrame = try XCTUnwrap(controller.petVisibleScreenFrameForTesting)
        pointer.send(CGPoint(x: petVisibleFrame.midX, y: petVisibleFrame.midY))
        controller.simulatePetHoverForTesting(true)
        scheduler.advance(by: 1.0)

        XCTAssertEqual(controller.renderedBubbleStateForTesting, .hidden, "悬停不得自动弹出对话面板")
        XCTAssertEqual(viewModel.contentType, .chat(chatted))
    }

    func testWithoutPointerSourceWindowKeepsAcceptingMouse() throws {
        // 失败开放：拿不到指针位置 → 保持现状（始终接受鼠标）
        let scheduler = ManualDelayedWorkScheduler()
        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = [makeSession(id: "active", phase: .processing)]
        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            onClose: {},
            delayedWorkScheduler: scheduler
        )
        defer { controller.dismiss() }
        let window = try XCTUnwrap(controller.window)

        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220), activatesApplication: false)
        controller.activateInteraction()
        scheduler.advance(by: 0.12)
        XCTAssertFalse(window.ignoresMouseEvents, "拿不到指针位置时窗口必须保持接受鼠标")

        controller.presentHoverBubbleForTesting()
        XCTAssertFalse(window.ignoresMouseEvents, "自动面板在失败开放下不得点不动")
    }

    func testAutomaticCompletionBubbleChainLeavesWindowNonKey() throws {
        let originalAutoOpenCompletionPanel = AppSettings.autoOpenCompletionPanel
        AppSettings.autoOpenCompletionPanel = true
        defer { AppSettings.autoOpenCompletionPanel = originalAutoOpenCompletionPanel }

        let viewModel = makeViewModel()
        let sessionMonitor = makeSessionMonitor()
        sessionMonitor.instances = [makeSession(id: "active", phase: .processing)]
        let controller = DetachedIslandWindowController(
            viewModel: viewModel,
            sessionMonitor: sessionMonitor,
            completionNotificationRegistry: SessionCompletionNotificationRegistry(),
            onClose: {},
            shouldSuppressAttentionAutoOpen: { true }
        )
        defer { controller.dismiss() }
        let window = try XCTUnwrap(controller.window)

        controller.present(atPetAnchor: CGPoint(x: 1200, y: 220), activatesApplication: false)
        XCTAssertFalse(window.isKeyWindow)

        controller.applySessionSnapshotForTesting([makeCompletedSession(id: "completed")])

        let bubblePresented = expectation(description: "completion bubble auto-opens silently")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            XCTAssertEqual(controller.renderedBubbleStateForTesting, .hoverPreview)
            XCTAssertTrue(controller.isBubbleVisibleForTesting)
            XCTAssertFalse(window.isKeyWindow, "自动气泡链跑完后窗口不得是 key")
            bubblePresented.fulfill()
        }

        wait(for: [bubblePresented], timeout: 1.0)
    }

    // ══════════════════════════════════════════════════════════════
    // MARK: - T32 穿透态指针探测 + 悬停驻留去重
    //
    // 根因：窗口进入穿透态后收不到本地鼠标事件，指针缓存只能靠全局
    // mouseMoved 流刷新；前台 App（终端）不投递 mouseMoved 时缓存永远
    // 停在远处，气泡收起后宠物就再也点不动。这里用可控的实时指针替身
    // + 手动时钟复现「缓存停在远处、用户把鼠标移回宠物」这一幕。
    // ══════════════════════════════════════════════════════════════

    /// E1 / E2 共用的前置：自动气泡出现又收起，指针缓存全程停在远处
    ///
    /// 返回时窗口处于穿透态；onPet 是宠物可见形象的中心。
    private func makePassThroughPetAfterAutomaticBubble(
        pointer: CurrentValueSubject<CGPoint, Never>,
        scheduler: ManualDelayedWorkScheduler,
        liveLocation: StubLivePointerLocation,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> (controller: DetachedIslandWindowController, window: NSWindow, onPet: CGPoint) {
        let controller = makeRoutedController(
            sessions: [makeSession(id: "active", phase: .processing)],
            pointer: pointer,
            scheduler: scheduler,
            livePointerLocation: liveLocation.closure
        )
        let window = try XCTUnwrap(controller.window, file: file, line: line)
        let petVisibleFrame = try XCTUnwrap(
            controller.petVisibleScreenFrameForTesting,
            file: file,
            line: line
        )
        let onPet = CGPoint(x: petVisibleFrame.midX, y: petVisibleFrame.midY)

        // 自动气泡走 T30 的 applyBubbleStateChange(source: .automatic)
        controller.presentHoverBubbleForTesting()
        controller.hideBubbleForTesting()
        XCTAssertTrue(
            window.ignoresMouseEvents,
            "气泡收起后缓存位置仍在远处：窗口处于穿透态",
            file: file,
            line: line
        )

        return (controller, window, onPet)
    }

    func testStalePointerDoesNotStrandPetAfterAutomaticBubbleHides() throws {
        let pointer = CurrentValueSubject<CGPoint, Never>(farAwayPointerLocation)
        let scheduler = ManualDelayedWorkScheduler()
        let liveLocation = StubLivePointerLocation()
        let scenario = try makePassThroughPetAfterAutomaticBubble(
            pointer: pointer,
            scheduler: scheduler,
            liveLocation: liveLocation
        )
        defer { scenario.controller.dismiss() }

        // 指针确实还在远处：探测读到远处，不该误翻转
        liveLocation.location = farAwayPointerLocation
        scheduler.advance(by: 0.05)
        XCTAssertTrue(scenario.window.ignoresMouseEvents, "指针确实在远处：穿透态保持不变")

        // 用户把鼠标移回宠物。前台 App 不投递全局 mouseMoved，指针流
        // 不会再有新值——只有实时位置知道这件事。
        liveLocation.location = scenario.onPet
        scheduler.advance(by: 0.05)
        XCTAssertFalse(
            scenario.window.ignoresMouseEvents,
            "穿透态必须自己探测到指针已回到宠物上，不能靠可能被饿死的指针流"
        )
    }

    func testPointerProbeStopsOnceWindowAcceptsMouse() throws {
        let pointer = CurrentValueSubject<CGPoint, Never>(farAwayPointerLocation)
        let scheduler = ManualDelayedWorkScheduler()
        let liveLocation = StubLivePointerLocation()
        let scenario = try makePassThroughPetAfterAutomaticBubble(
            pointer: pointer,
            scheduler: scheduler,
            liveLocation: liveLocation
        )
        defer { scenario.controller.dismiss() }

        // 接 E1：探测发现指针回到宠物上，窗口恢复接受鼠标
        liveLocation.location = scenario.onPet
        scheduler.advance(by: 0.05)
        XCTAssertFalse(scenario.window.ignoresMouseEvents, "前置：探测已让窗口恢复接受鼠标")

        XCTAssertFalse(scenario.controller.isPointerProbeActiveForTesting, "窗口已接受鼠标：探测必须停")

        // 继续推进时间：不再读实时指针位置，调度器里也不留探测任务
        let probesSoFar = liveLocation.callCount
        scheduler.advance(by: 1.0)
        XCTAssertEqual(liveLocation.callCount, probesSoFar, "恢复接受鼠标后不得再读实时指针位置")
        XCTAssertEqual(scheduler.pendingDelays, [], "调度器里不应留下探测任务")
    }

    func testPointerProbeToleratesMissingLiveLocation() throws {
        let pointer = CurrentValueSubject<CGPoint, Never>(farAwayPointerLocation)
        let scheduler = ManualDelayedWorkScheduler()
        let liveLocation = StubLivePointerLocation()
        let controller = makeRoutedController(
            sessions: [makeSession(id: "active", phase: .processing)],
            pointer: pointer,
            scheduler: scheduler,
            livePointerLocation: liveLocation.closure
        )
        defer { controller.dismiss() }
        let window = try XCTUnwrap(controller.window)

        // 交互抑制窗走完、指针缓存停在远处：窗口已处于穿透态，探测已在排
        XCTAssertTrue(window.ignoresMouseEvents, "前置：窗口处于穿透态")
        XCTAssertTrue(controller.isPointerProbeActiveForTesting, "前置：探测已在排")
        XCTAssertEqual(liveLocation.callCount, 0, "前置：还没有推进过时钟")

        // 推进 1 秒 = 20 个 tick。实时位置恒读不到（nil）：每个 tick
        // 照常续约下一个，状态不变，也不会卡死或自旋。
        for _ in 0..<20 {
            scheduler.advance(by: 0.05)
        }

        XCTAssertTrue(window.ignoresMouseEvents, "读不到实时位置：穿透态保持不变")
        XCTAssertTrue(controller.isPointerProbeActiveForTesting, "读不到实时位置：探测继续等下一次")
        XCTAssertEqual(liveLocation.callCount, 20, "1 秒 20 个 tick（50ms 一个），不是自旋")
        XCTAssertEqual(scheduler.pendingDelays.count, 1, "任何时刻只有一个探测 tick 在排")
    }

    func testPetHoverDwellIsScheduledOncePerEntry() throws {
        let pointer = CurrentValueSubject<CGPoint, Never>(farAwayPointerLocation)
        let scheduler = ManualDelayedWorkScheduler()
        let controller = makeRoutedController(
            sessions: [makeSession(id: "active", phase: .processing)],
            pointer: pointer,
            scheduler: scheduler
        )
        defer { controller.dismiss() }
        let petVisibleFrame = try XCTUnwrap(controller.petVisibleScreenFrameForTesting)
        pointer.send(CGPoint(x: petVisibleFrame.midX, y: petVisibleFrame.midY))

        // 进入宠物一次，之后指针在可见形象内抖动 4 次：onContinuousHover
        // 每次移动都以 true 重入，0.4s 内一共 5 次「进入宠物」回调。
        controller.simulatePetHoverForTesting(true)
        for _ in 0..<4 {
            scheduler.advance(by: 0.1)
            controller.simulatePetHoverForTesting(true)
        }
        XCTAssertEqual(
            scheduler.pendingDelays,
            [DetachedIslandPanelMetrics.petHoverActivationDelay],
            "反复重入只应留下一个驻留任务"
        )

        // 自首次进入起满 0.65s（≥ 0.6s 驻留）：驻留没有被重排，预览必须已经弹出
        scheduler.advance(by: 0.25)
        XCTAssertEqual(
            controller.renderedBubbleStateForTesting,
            .hoverPreview,
            "指针在宠物上抖动不该让 0.6s 驻留一再顺延"
        )
        XCTAssertTrue(controller.isBubbleVisibleForTesting)
    }

    func testPointerProbeSlowsDownAfterFastWindowAndPausesWhileSuspended() throws {
        let pointer = CurrentValueSubject<CGPoint, Never>(farAwayPointerLocation)
        let scheduler = ManualDelayedWorkScheduler()
        let liveLocation = StubLivePointerLocation()
        let controller = makeRoutedController(
            sessions: [makeSession(id: "active", phase: .processing)],
            pointer: pointer,
            scheduler: scheduler,
            livePointerLocation: liveLocation.closure
        )
        defer { controller.dismiss() }

        // 头 2 秒：快档，每 50ms 一个 tick，共 40 个
        XCTAssertEqual(scheduler.pendingDelays, [0.05], "刚进入穿透态：快档 50ms")
        for _ in 0..<40 {
            scheduler.advance(by: 0.05)
        }
        XCTAssertEqual(liveLocation.callCount, 40, "头 2 秒应恰好 40 个 tick")
        XCTAssertEqual(scheduler.pendingDelays, [0.1], "快档窗口过后：降到 100ms")

        // 之后每秒 10 个：半个间隔（50ms）过去不该有 tick，满 100ms 才有
        scheduler.advance(by: 0.05)
        XCTAssertEqual(liveLocation.callCount, 40, "慢档下只过了半个间隔，不应有 tick")
        for _ in 0..<10 {
            scheduler.advance(by: 0.1)
        }
        XCTAssertEqual(liveLocation.callCount, 50, "之后每秒 10 个 tick")

        // 系统休眠：屏幕睡了没人悬停，不排 tick
        controller.applyEnergyModeForTesting(.systemSuspended)
        XCTAssertFalse(controller.isPointerProbeActiveForTesting, "systemSuspended：探测必须停")
        XCTAssertEqual(scheduler.pendingDelays, [], "systemSuspended：调度器里不应留下探测")
        let ticksBeforeSuspend = liveLocation.callCount
        scheduler.advance(by: 1.0)
        XCTAssertEqual(liveLocation.callCount, ticksBeforeSuspend, "systemSuspended 下推进 1 秒应 0 个 tick")

        // 切回 active：探测重新起步，并回到快档
        controller.applyEnergyModeForTesting(.active)
        XCTAssertTrue(controller.isPointerProbeActiveForTesting, "离开 systemSuspended：探测应重新排上")
        XCTAssertEqual(scheduler.pendingDelays, [0.05], "重新起步回到快档")
        scheduler.advance(by: 0.05)
        XCTAssertEqual(liveLocation.callCount, ticksBeforeSuspend + 1, "切回 active 后恢复探测")
    }

    private func waitForBubbleHidden(
        _ controller: DetachedIslandWindowController,
        timeout: TimeInterval = 3.0,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let bubbleDismissed = expectation(description: "bubble fade completes before layout collapse")
        let deadline = Date().addingTimeInterval(timeout)

        func poll() {
            if controller.renderedBubbleStateForTesting == .hidden,
               controller.isBubbleVisibleForTesting == false {
                bubbleDismissed.fulfill()
                return
            }

            guard Date() < deadline else {
                XCTFail(
                    "Expected bubble to become hidden; got state=\(controller.renderedBubbleStateForTesting), visible=\(controller.isBubbleVisibleForTesting)",
                    file: file,
                    line: line
                )
                bubbleDismissed.fulfill()
                return
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                poll()
            }
        }

        poll()
        wait(for: [bubbleDismissed], timeout: timeout + 0.25)
    }

    private func makeViewModel(
        screenRect: CGRect = CGRect(x: 0, y: 0, width: 1440, height: 900)
    ) -> NotchViewModel {
        NotchViewModel(
            deviceNotchRect: .zero,
            screenRect: screenRect,
            windowHeight: 320,
            hasPhysicalNotch: false,
            enableEventMonitoring: false,
            observeSystemEnvironment: false,
            fullscreenActivityProvider: { _ in false }
        )
    }

    private func makeSessionMonitor() -> SessionMonitor {
        SessionMonitor(observeSharedState: false)
    }

    private func makeSession(
        id: String,
        phase: SessionPhase,
        intervention: SessionIntervention? = nil,
        clientInfo: SessionClientInfo? = nil,
        chatItems: [ChatHistoryItem] = [],
        conversationInfo: ConversationInfo = ConversationInfo(
            summary: nil,
            lastMessage: nil,
            lastMessageRole: nil,
            lastToolName: nil,
            firstUserMessage: nil,
            lastUserMessageDate: nil
        )
    ) -> SessionState {
        SessionState(
            sessionId: id,
            cwd: "/tmp/\(id)",
            clientInfo: clientInfo,
            intervention: intervention,
            phase: phase,
            chatItems: chatItems,
            conversationInfo: conversationInfo
        )
    }

    private func makeCompletedSession(id: String) -> SessionState {
        makeSession(
            id: id,
            phase: .waitingForInput,
            chatItems: [
                ChatHistoryItem(id: "\(id)-user", type: .user("Do it"), timestamp: Date()),
                ChatHistoryItem(id: "\(id)-assistant", type: .assistant("All done"), timestamp: Date())
            ],
            conversationInfo: ConversationInfo(
                summary: nil,
                lastMessage: "All done",
                lastMessageRole: "assistant",
                lastToolName: nil,
                firstUserMessage: "Do it",
                lastUserMessageDate: Date()
            )
        )
    }

    private func makeCodexCompletedSession(
        id: String,
        phase: SessionPhase = .idle,
        lastActivity: Date = Date(),
        turnId: String? = nil
    ) -> SessionState {
        SessionState(
            sessionId: id,
            cwd: "/tmp/\(id)",
            provider: .codex,
            clientInfo: SessionClientInfo.codexApp(threadId: id),
            phase: phase,
            chatItems: [
                ChatHistoryItem(
                    id: "\(id)-user",
                    type: .user("Do it"),
                    timestamp: lastActivity.addingTimeInterval(-5)
                ),
                ChatHistoryItem(
                    id: "\(id)-assistant",
                    type: .assistant("All done"),
                    timestamp: lastActivity
                )
            ],
            conversationInfo: ConversationInfo(
                summary: nil,
                lastMessage: "All done",
                lastMessageRole: "assistant",
                lastToolName: nil,
                firstUserMessage: "Do it",
                lastUserMessageDate: lastActivity.addingTimeInterval(-5)
            ),
            latestTurnId: turnId,
            lastActivity: lastActivity,
            createdAt: lastActivity.addingTimeInterval(-10)
        )
    }

    private func makeQoderCLIClientInfo() -> SessionClientInfo {
        SessionClientInfo(
            kind: .qoder,
            profileID: "qoder-cli",
            name: "Qoder CLI",
            origin: "cli"
        )
    }

    private func makeIntervention(
        id: String,
        kind: SessionInterventionKind,
        message: String
    ) -> SessionIntervention {
        SessionIntervention(
            id: id,
            kind: kind,
            title: message,
            message: message,
            options: [],
            questions: [],
            supportsSessionScope: false,
            metadata: [:]
        )
    }
}

// ═════════════════════════════════════════════════════════════════
// MARK: - 实时指针位置测试替身（T32 · 穿透态指针探测）
//
// 生产读 NSEvent.mouseLocation；测试不能依赖真实鼠标——既不确定，也
// 会把真实位置读进本该可控的路由判定。替身可切换返回值，并统计被
// 探测的次数。
// ═════════════════════════════════════════════════════════════════
@MainActor
private final class StubLivePointerLocation {
    /// 实时位置；nil = 读不到
    var location: CGPoint?
    /// 被探测（读取）的次数
    private(set) var callCount = 0

    /// 注入给控制器的闭包
    var closure: @MainActor () -> CGPoint? {
        {
            self.callCount += 1
            return self.location
        }
    }
}
