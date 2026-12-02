import AppKit
import SwiftUI

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowManager: WindowManager?
    private var screenObserver: ScreenObserver?
    private let launchConfiguration = AppLaunchConfiguration()
    private let startupSessionMonitor = SessionMonitor()
    private let globalShortcutManager = GlobalShortcutManager.shared
    private var shouldPresentSettingsAfterOnboarding = false
    private var shouldRunHookWalkthroughAfterOnboarding = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        ExperienceThemeFontRegistry.registerBundledFonts()

        if launchConfiguration.shouldEnforceSingleInstance && !ensureSingleInstance() {
            NSApplication.shared.terminate(nil)
            return
        }

        // Touch the settings store early so the bridge runtime config is on disk
        // before any hook fires.
        _ = AppSettings.shared
        // ── T30 激活溯源：App 被激活时记事件类型与调用栈 ──────────────
        // 只在状态跃迁时记一行；排查「谁把 Ping Island 拉到前台」时读
        // category == "FocusTrace" 即可，不用再靠推测。
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationDidBecomeActiveForFocusTrace(_:)),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
#if APP_STORE
        HookInstaller.restoreAppStoreHookDirectoryAuthorizationIfAvailable()
#endif

        if !launchConfiguration.isRunningTests {
            UpdateManager.shared.start()
            UserIdleAutoProtection.shared.start()
            SessionKeepAwakeController.shared.start()
            Task {
                await SoundPackCatalog.shared.refreshInBackground()
            }
            Task {
                await TelemetryService.shared.start()
            }
        }

        if launchConfiguration.shouldInstallIntegrations {
            HookInstaller.installIfNeeded(
                markPresentationOnboardingPending: {
                    AppSettings.presentationModeOnboardingPending = true
                },
                markHookInstallOnboardingPending: {
                    AppSettings.hookInstallOnboardingPending = true
                }
            )
            IDEExtensionInstaller.cleanupLegacyTraeExtension()
            NotchDetachmentHintExperience.prepareForLaunch(
                previousVersion: HookInstaller.getVersionMetadata()?["previousVersion"] as? String,
                markHintsPending: {
                    AppSettings.notchDetachmentHintPending = true
                    AppSettings.floatingPetSettingsHintPending = true
                }
            )
        }

        NSApplication.shared.setActivationPolicy(launchConfiguration.activationPolicy)

        let launchFlow = AppLaunchFlow(
            configuration: launchConfiguration,
            presentationModeOnboardingPending: AppSettings.presentationModeOnboardingPending
        )
        shouldPresentSettingsAfterOnboarding = launchFlow.shouldPresentSettingsWindowAfterOnboarding
        shouldRunHookWalkthroughAfterOnboarding = launchFlow.shouldPresentSurfaceModeOnboarding

        if launchFlow.shouldStartMonitoringImmediately {
            // Keep hook and app-server ingestion alive even when first-run onboarding
            // defers the initial Island window.
            startupSessionMonitor.startMonitoring()
        }

        if launchFlow.shouldCreateInitialIslandWindow {
            startWindowManagerIfNeeded()
        }

        if launchConfiguration.shouldObserveScreens {
            screenObserver = ScreenObserver { [weak self] in
                self?.handleScreenChange()
            }
        }

        globalShortcutManager.start()

        if launchFlow.shouldPresentSurfaceModeOnboarding {
            PresentationModeWelcomeWindowController.shared.present { [weak self] selectedMode in
                self?.completePresentationModeOnboarding(with: selectedMode)
            }
        } else if launchFlow.shouldPresentSettingsWindowImmediately {
            SettingsWindowController.shared.present()
        } else {
            presentHookInstallOnboardingIfNeeded()
        }

        // Route launch feedback through the selected experience and sound mode.
        Task { @MainActor in
            AppSettings.playClientStartupSound()
        }

        if !launchConfiguration.isRunningTests {
            Task {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                await TelemetryService.shared.recordAppLaunch()
                await TelemetryService.shared.recordIntegrationSnapshot()
            }
        }
    }

    @MainActor
    @discardableResult
    private func presentHookInstallOnboardingIfNeeded() -> Bool {
        guard AppSettings.hookInstallOnboardingPending else {
            startHookWalkthroughAfterOnboardingIfNeeded()
            return false
        }
        HookInstallWelcomeWindowController.shared.present { decision in
            switch decision {
            case .installDefaults:
#if APP_STORE
                let didInstall = HookInstaller.performFirstRunDefaultInstallWithUserAuthorization()
                AppSettings.hookInstallOnboardingPending = !didInstall
                if didInstall {
                    self.startHookWalkthroughAfterOnboardingIfNeeded()
                }
#else
                HookInstaller.performFirstRunDefaultInstall()
                AppSettings.hookInstallOnboardingPending = false
                self.startHookWalkthroughAfterOnboardingIfNeeded()
#endif
            case .customize:
#if APP_STORE
                AppSettings.hookInstallOnboardingPending = true
                self.shouldRunHookWalkthroughAfterOnboarding = false
                SettingsWindowController.shared.present(category: .integration)
#else
                HookInstaller.performFirstRunDefaultInstall()
                AppSettings.hookInstallOnboardingPending = false
                self.shouldRunHookWalkthroughAfterOnboarding = false
                SettingsWindowController.shared.present()
#endif
            case .skip:
                AppSettings.hookInstallOnboardingPending = false
                self.startHookWalkthroughAfterOnboardingIfNeeded()
            }
        }
        return true
    }

    @MainActor
    private func handleScreenChange() {
        guard !AppSettings.presentationModeOnboardingPending else { return }
        startWindowManagerIfNeeded()
    }

    @MainActor
    private func completePresentationModeOnboarding(with selectedMode: IslandSurfaceMode) {
        AppSettings.surfaceMode = selectedMode
        AppSettings.presentationModeOnboardingPending = false
        AppSettings.notchDetachmentHintPending = false
        AppSettings.floatingPetSettingsHintPending = false
        startWindowManagerIfNeeded()

        if shouldRunHookWalkthroughAfterOnboarding {
#if APP_STORE
            shouldRunHookWalkthroughAfterOnboarding = false
            _ = presentHookInstallOnboardingIfNeeded()
#else
            if AppSettings.hookInstallOnboardingPending {
                HookInstaller.performFirstRunDefaultInstall()
            }
            AppSettings.hookInstallOnboardingPending = false
            shouldPresentSettingsAfterOnboarding = false
            startHookWalkthroughAfterOnboardingIfNeeded()
#endif
            return
        }

        if shouldPresentSettingsAfterOnboarding {
            SettingsWindowController.shared.present()
            shouldPresentSettingsAfterOnboarding = false
        } else {
            presentHookInstallOnboardingIfNeeded()
        }
    }

    @MainActor
    private func startHookWalkthroughAfterOnboardingIfNeeded() {
        guard shouldRunHookWalkthroughAfterOnboarding else { return }
        shouldRunHookWalkthroughAfterOnboarding = false
        HookWalkthroughDemoRunner.shared.start()
    }

    @MainActor
    private func startWindowManagerIfNeeded() {
        if windowManager == nil {
            windowManager = WindowManager()
        }
        _ = windowManager?.setupNotchWindow()
    }

    func applicationWillTerminate(_ notification: Notification) {
        screenObserver = nil
        UserIdleAutoProtection.shared.stop()
        SessionKeepAwakeController.shared.stop()
        if !launchConfiguration.isRunningTests {
            startupSessionMonitor.stopMonitoring()
        }
        Task {
            await TelemetryService.shared.stop()
        }
        // ── T32 D5：退出前把待写的用量落盘 ──────────────────────────
        // 用量存盘是 0.5s 防抖：最后一次事件之后的 500ms 内进程直接退出，
        // 这段增量就丢了。这里等它写完再放行终止。
        //
        // 封顶 1 秒：applicationWillTerminate 是同步回调，不能让一次本地
        // 统计的落盘（正常是几毫秒的原子写）无限期卡住退出；超过 1 秒说明
        // 磁盘异常，宁可丢这一段统计也要按时退出。
        //
        // 测试宿主跳过：XCTest 进程的用量不该在宿主退出时写进真实的
        // agent-usage.json，也不该为它多等这 1 秒。
        if !launchConfiguration.isRunningTests {
            let usageFlushed = DispatchSemaphore(value: 0)
            Task.detached(priority: .utility) {
                await AgentUsageStore.shared.flushNow()
                usageFlushed.signal()
            }
            _ = usageFlushed.wait(timeout: .now() + 1)
        }
        NotificationCenter.default.removeObserver(
            self,
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    /// T30 激活溯源：应用被激活（事件类型 + 触发栈落到 FocusTrace）
    @objc private func applicationDidBecomeActiveForFocusTrace(_ notification: Notification) {
        FocusTrace.activation(source: "app")
    }
    private func ensureSingleInstance() -> Bool {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.wudanwu.PingIsland"
        let runningApps = NSWorkspace.shared.runningApplications.filter {
            $0.bundleIdentifier == bundleID
        }

        if runningApps.count > 1 {
            if let existingApp = runningApps.first(where: { $0.processIdentifier != getpid() }) {
                existingApp.activate()
            }
            return false
        }

        return true
    }
}
