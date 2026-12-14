import AppKit
import Foundation
import LarkPredictCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var coordinator: PredictionCoordinator!
    private var controlServer: LocalControlServer!
    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?
    private var evolutionWindow: NSWindow?
    private let singleInstanceNotification = Notification.Name("com.oscarchn.lark-predict.OpenSettings")
    private let singleInstanceOpenModelNotification = Notification.Name("com.oscarchn.lark-predict.OpenModelSettings")

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        coordinator = PredictionCoordinator()
        coordinator.onStateChanged = { [weak self] in
            self?.rebuildMenu()
        }
        coordinator.onOpenSettings = { [weak self] in
            self?.showSettingsWindow()
        }
        coordinator.onOpenEvolutionCenter = { [weak self] in
            self?.showEvolutionWindow()
        }

        controlServer = LocalControlServer(port: coordinator.config.controlPort)
        controlServer.statusJSONProvider = { [weak self] in
            guard let self else { return Data("{}".utf8) }
            let snapshot = DispatchQueue.main.sync {
                self.coordinator.statusSnapshot()
            }
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            return (try? enc.encode(snapshot)) ?? Data("{}".utf8)
        }
        controlServer.onTrigger = { [weak self] in
            self?.coordinator.manualTrigger(forceRefresh: true)
        }
        controlServer.onToggleEnabled = { [weak self] in
            self?.coordinator.updateConfig { $0.enabled.toggle() }
        }
        controlServer.onSetMockMode = { [weak self] active in
            self?.coordinator.updateConfig { $0.mockMode = active }
        }
        controlServer.onOpenSettings = { [weak self] in
            self?.showSettingsWindow()
        }
        controlServer.onOpenModelSettings = { [weak self] in
            self?.showSettingsWindow(tab: .modelBehavior)
        }
        controlServer.onAddCurrentToWhitelist = { [weak self] in
            self?.coordinator.addCurrentChatToWhitelist()
        }
        controlServer.onRemoveCurrentFromWhitelist = { [weak self] in
            self?.coordinator.removeCurrentChatFromWhitelist()
        }
        controlServer.onSetWhitelistOnly = { [weak self] active in
            self?.coordinator.updateConfig { $0.whitelistOnly = active }
        }
        controlServer.onReloadConfig = { [weak self] in
            self?.coordinator.reloadConfigFromDisk()
        }
        controlServer.metricsJSONProvider = { [weak self] in
            guard let self else { return Data("{}".utf8) }
            return DispatchQueue.main.sync {
                self.coordinator.telemetrySummaryJSONData()
            }
        }
        controlServer.evolutionJSONProvider = { [weak self] in
            guard let self else { return Data("{}".utf8) }
            return DispatchQueue.main.sync {
                self.coordinator.evolutionRunsSummaryJSONData()
            }
        }
        controlServer.axProbeJSONProvider = { [weak self] in
            guard let self else { return Data("{}".utf8) }
            return DispatchQueue.main.sync {
                self.coordinator.axMonitor.probeWebAreaStructureJSON()
            }
        }
        controlServer.onTriggerEvolution = { [weak self] in
            guard let self else { return }
            Task {
                await self.coordinator.reconcilePendingNow()
                _ = await self.coordinator.runStrategyEvolutionNow(triggerReason: "manual-cli")
            }
        }
        controlServer.onOpenEvolutionCenter = { [weak self] in
            self?.showEvolutionWindow()
        }
        controlServer.onRollbackPolicy = { [weak self] in
            guard let self else { return nil }
            switch self.coordinator.rollbackPolicy() {
            case .success(let p): return "v\(p.version)"
            case .failure: return nil
            }
        }

        setupStatusItem()
        coordinator.start()
        controlServer.start()

        DistributedNotificationCenter.default().addObserver(
            forName: singleInstanceNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.showSettingsWindow()
            }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: singleInstanceOpenModelNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.showSettingsWindow(tab: .modelBehavior)
            }
        }

        if CommandLine.arguments.contains("--open-model") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.showSettingsWindow(tab: .modelBehavior)
            }
        } else if CommandLine.arguments.contains("--open") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.showSettingsWindow()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        controlServer.stop()
        coordinator.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettingsWindow()
        return true
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusButton()
        rebuildMenu()
    }

    private func updateStatusButton() {
        guard let button = statusItem.button else { return }
        if !coordinator.axMonitor.isAccessibilityTrusted {
            if let image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: "LarkPredict 权限提醒") {
                image.isTemplate = true
                button.image = image
                button.alphaValue = 1.0
            }
            return
        }
        let bearIcon = Self.makeMenuBarBearTemplateIcon()
        button.image = bearIcon
        button.alphaValue = coordinator.config.enabled ? 1.0 : 0.45
    }

    /// Minimalist 18x18pt monochrome peeking-bear template icon for the macOS menu bar.
    private static func makeMenuBarBearTemplateIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()

            // Horizontal peeking rim at bottom (mirrors the peeking bear above the chat bar)
            let rim = NSBezierPath()
            rim.move(to: NSPoint(x: 1.4, y: 2.2))
            rim.line(to: NSPoint(x: 16.6, y: 2.2))
            rim.lineWidth = 1.25
            rim.lineCapStyle = .round
            rim.stroke()

            // Round ears (drawn as crisp arcs perched neatly on the head)
            let leftEar = NSBezierPath()
            leftEar.appendArc(withCenter: NSPoint(x: 4.9, y: 13.0), radius: 2.25, startAngle: 20, endAngle: 235)
            leftEar.lineWidth = 1.4
            leftEar.lineCapStyle = .round
            leftEar.stroke()

            let rightEar = NSBezierPath()
            rightEar.appendArc(withCenter: NSPoint(x: 13.1, y: 13.0), radius: 2.25, startAngle: -55, endAngle: 160)
            rightEar.lineWidth = 1.4
            rightEar.lineCapStyle = .round
            rightEar.stroke()

            // Plump bear head contour sitting cleanly above the rim
            let head = NSBezierPath()
            head.move(to: NSPoint(x: 3.1, y: 2.3))
            head.curve(to: NSPoint(x: 3.4, y: 11.4), controlPoint1: NSPoint(x: 2.3, y: 5.5), controlPoint2: NSPoint(x: 2.4, y: 9.2))
            head.curve(to: NSPoint(x: 14.6, y: 11.4), controlPoint1: NSPoint(x: 5.6, y: 14.2), controlPoint2: NSPoint(x: 12.4, y: 14.2))
            head.curve(to: NSPoint(x: 14.9, y: 2.3), controlPoint1: NSPoint(x: 15.6, y: 9.2), controlPoint2: NSPoint(x: 15.7, y: 5.5))
            head.lineWidth = 1.45
            head.lineCapStyle = .round
            head.lineJoinStyle = .round
            head.stroke()

            // Two crisp dot eyes
            NSBezierPath(ovalIn: NSRect(x: 5.9, y: 7.7, width: 1.9, height: 1.9)).fill()
            NSBezierPath(ovalIn: NSRect(x: 10.2, y: 7.7, width: 1.9, height: 1.9)).fill()

            // Cute tiny nose dot
            NSBezierPath(ovalIn: NSRect(x: 8.05, y: 5.7, width: 1.9, height: 1.35)).fill()

            // Subtle peeking paw dots resting on the rim
            NSBezierPath(ovalIn: NSRect(x: 4.3, y: 1.5, width: 2.6, height: 1.7)).fill()
            NSBezierPath(ovalIn: NSRect(x: 11.1, y: 1.5, width: 2.6, height: 1.7)).fill()

            return true
        }
        img.isTemplate = true
        return img
    }

    private func rebuildMenu() {
        updateStatusButton()
        let menu = NSMenu()
        let st = coordinator.statusSnapshot()

        let statusTitle: String
        let statusAction: Selector?
        if !st.accessibilityTrusted {
            statusTitle = "⚠️ 未开启辅助功能权限（点击授权）"
            statusAction = #selector(openAccessibility)
        } else if st.mainProvider == "openrouter" && !st.openRouterKeychainReady {
            statusTitle = "⚠️ 未配置 OpenRouter API Key（点击存入 Keychain）"
            statusAction = #selector(openModelSettingsAction)
        } else if st.mainProvider == "gemini" && !st.keychainReady {
            statusTitle = "⚠️ 未读取到 Gemini Keychain 密钥"
            statusAction = #selector(openSettingsAction)
        } else if !st.enabled {
            statusTitle = "已暂停 · \(st.model)"
            statusAction = nil
        } else if st.mockMode {
            statusTitle = "演示模式 (Mock) · 就绪"
            statusAction = nil
        } else {
            let latency = st.lastLatencyMs.map { " · \($0) ms" } ?? ""
            statusTitle = "运行中 · \(st.model)\(latency)"
            statusAction = nil
        }

        let statusEntry = NSMenuItem(
            title: statusTitle,
            action: statusAction,
            keyEquivalent: ""
        )
        statusEntry.target = self
        menu.addItem(statusEntry)

        let whitelistSummary: String
        if st.whitelistOnly {
            if st.allowedChats.isEmpty {
                whitelistSummary = "白名单模式 · 空（不消耗 Token）"
            } else {
                whitelistSummary = "白名单模式 · 已允许 \(st.allowedChats.count) 个会话"
            }
        } else {
            whitelistSummary = "全量会话模式（未开启白名单）"
        }
        let wlInfoItem = NSMenuItem(title: whitelistSummary, action: nil, keyEquivalent: "")
        menu.addItem(wlInfoItem)
        menu.addItem(.separator())

        if !st.lastObservedChatName.isEmpty {
            let shortName = st.lastObservedChatName.count > 18
                ? String(st.lastObservedChatName.prefix(18)) + "…"
                : st.lastObservedChatName
            let isAllowed = coordinator.isChatNameWhitelisted(st.lastObservedChatName)
            let chatActionTitle = isAllowed
                ? "✓ 已允许「\(shortName)」（点击移出）"
                : "＋ 允许「\(shortName)」使用预测"
            let chatItem = NSMenuItem(
                title: chatActionTitle,
                action: #selector(toggleCurrentChatWhitelistAction),
                keyEquivalent: ""
            )
            chatItem.target = self
            menu.addItem(chatItem)
        }

        let wlToggleItem = NSMenuItem(
            title: st.whitelistOnly ? "仅允许白名单会话 ✓" : "仅允许白名单会话",
            action: #selector(toggleWhitelistOnlyAction),
            keyEquivalent: ""
        )
        wlToggleItem.target = self
        menu.addItem(wlToggleItem)
        menu.addItem(.separator())

        let toggleItem = NSMenuItem(
            title: st.enabled ? "已启用预测 ✓" : "启用预测",
            action: #selector(toggleEnabled),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        let triggerItem = NSMenuItem(
            title: "立即预测当前会话 (⌃⌥P)",
            action: #selector(triggerAction),
            keyEquivalent: ""
        )
        triggerItem.target = self
        menu.addItem(triggerItem)

        let mockItem = NSMenuItem(
            title: st.mockMode ? "演示模式 (Mock) ✓" : "演示模式 (Mock)",
            action: #selector(toggleMockMode),
            keyEquivalent: ""
        )
        mockItem.target = self
        menu.addItem(mockItem)

        menu.addItem(.separator())

        let pendingSuffix = st.pendingProposalCount > 0 ? "（\(st.pendingProposalCount) 条待审批）" : ""
        let evoCenterItem = NSMenuItem(
            title: "策略进化中心 v\(st.activePolicyVersion)\(pendingSuffix)…",
            action: #selector(openEvolutionCenterAction),
            keyEquivalent: ""
        )
        evoCenterItem.target = self
        menu.addItem(evoCenterItem)

        let evolveNowItem = NSMenuItem(
            title: st.isEvolutionRunning ? "Neon 正在诊断中…" : "让 Neon 立刻体检",
            action: st.isEvolutionRunning ? nil : #selector(triggerEvolutionAction),
            keyEquivalent: ""
        )
        evolveNowItem.target = self
        menu.addItem(evolveNowItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "偏好设置…", action: #selector(openSettingsAction), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let quitItem = NSMenuItem(title: "退出 LarkPredict", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    func showSettingsWindow(tab: SettingsTab? = nil) {
        if settingsWindow == nil {
            let hosting = NSHostingController(rootView: SettingsView(coordinator: coordinator, initialTab: tab ?? .whitelist))
            let win = NSWindow(contentViewController: hosting)
            win.title = "LarkPredict 偏好设置"
            win.styleMask = [.titled, .closable, .miniaturizable]
            win.setContentSize(NSSize(width: 590, height: 720))
            win.center()
            win.isReleasedWhenClosed = false
            win.delegate = self
            settingsWindow = win
        } else if let tab {
            NotificationCenter.default.post(name: .larkPredictSelectSettingsTab, object: tab.rawValue)
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func showEvolutionWindow() {
        if evolutionWindow == nil {
            let hosting = NSHostingController(rootView: StrategyEvolutionView(coordinator: coordinator))
            let win = NSWindow(contentViewController: hosting)
            win.title = "策略进化中心 · Gemini 4 Neon"
            win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            win.setContentSize(NSSize(width: 720, height: 660))
            win.center()
            win.isReleasedWhenClosed = false
            win.delegate = self
            evolutionWindow = win
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        evolutionWindow?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        let closedWin = notification.object as? NSWindow
        if closedWin == settingsWindow || closedWin == evolutionWindow {
            let anyVisible = [settingsWindow, evolutionWindow].contains {
                $0 != nil && $0 != closedWin && $0?.isVisible == true
            }
            if !anyVisible {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    @objc private func openAccessibility() {
        coordinator.requestAccessibility()
    }

    @objc private func toggleEnabled() {
        coordinator.updateConfig { $0.enabled.toggle() }
    }

    @objc private func triggerAction() {
        coordinator.manualTrigger(forceRefresh: true)
    }

    @objc private func toggleMockMode() {
        coordinator.updateConfig { $0.mockMode.toggle() }
    }

    @objc private func toggleCurrentChatWhitelistAction() {
        coordinator.toggleCurrentChatWhitelist()
    }

    @objc private func toggleWhitelistOnlyAction() {
        coordinator.updateConfig { $0.whitelistOnly.toggle() }
    }

    @objc private func openEvolutionCenterAction() {
        showEvolutionWindow()
    }

    @objc private func triggerEvolutionAction() {
        Task {
            await coordinator.reconcilePendingNow()
            _ = await coordinator.runStrategyEvolutionNow(triggerReason: "manual-menu")
            showEvolutionWindow()
        }
    }

    @objc private func openSettingsAction() {
        showSettingsWindow()
    }

    @objc private func openModelSettingsAction() {
        showSettingsWindow(tab: .modelBehavior)
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }
}
