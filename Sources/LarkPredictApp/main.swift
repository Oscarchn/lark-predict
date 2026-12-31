import AppKit
import Foundation
import LarkPredictCore

// Headless Phase 2 verification mode (`LarkPredict --smoke-test`).
// Never prints API keys or raw message bodies.
if CommandLine.arguments.contains("--smoke-test") {
    let semaphore = DispatchSemaphore(value: 0)
    var exitCode: Int32 = 0

    Task {
        let cfg = ConfigStore.load()
        let keychain = KeychainClient()
        let owner = OwnerProfileLoader.load(from: cfg.feishuConfigPath, contextOverride: cfg.ownerContextOverride)
        let sqlite = SQLiteInboxReader(dbPath: cfg.inboxSqlitePath)
        let larkCLI = LarkCLIClient(binaryPath: cfg.larkCliPath)
        let gemini = GeminiClient()

        print("== LarkPredict Smoke Test ==")
        print("owner_profile_loaded:", !owner.selfId.isEmpty, "aliases:", owner.selfAliases.count)

        let apiKey: String
        do {
            apiKey = try keychain.loadSecret(service: cfg.keychainService, account: cfg.keychainAccount)
            print("keychain_loaded: true length=\(apiKey.count)")
        } catch {
            print("keychain_loaded: false error=\(error.localizedDescription)")
            exitCode = 1
            semaphore.signal()
            return
        }

        let sqlChat = sqlite.lookupChat(byName: "产品讨论群")
        print("sqlite_lookup_chat:", sqlChat != nil, "chat_type:", sqlChat?.chatType ?? "none")

        var targetChatId = sqlChat?.chatId
        if let searchHit = try? await larkCLI.searchGroupChat(query: "产品需求") {
            print("lark_cli_search_ok: true")
            targetChatId = searchHit.chatId
        } else {
            print("lark_cli_search_ok: false")
        }

        if let chatId = targetChatId {
            do {
                let msgs = try await larkCLI.fetchChatMessages(chatId: chatId, limit: 5)
                print("lark_cli_fetch_ok: true messages=\(msgs.count)")
            } catch {
                print("lark_cli_fetch_ok: false error=\(error.localizedDescription)")
            }
        }

        let sys = PromptBuilder.buildReplySystemInstruction(owner: owner, styleSamples: cfg.styleSamples)
        let prompt = PromptBuilder.buildReplyUserPrompt(
            chatName: "产品研发答疑群",
            messages: [
                ChatMessage(
                    id: "smoke-1",
                    chatId: sqlChat?.chatId ?? "smoke",
                    senderId: "ou_other",
                    senderName: "同事",
                    senderType: "user",
                    msgType: "text",
                    text: "首页切标准组件已经部署到测试环境了，可以一起看看。",
                    createdAt: Date().timeIntervalSince1970
                ),
            ],
            axVisibleFallback: [],
            hasVisualAttachment: false
        )

        do {
            let (suggestions, reactions, _, m1) = try await gemini.predictReplies(
                apiKey: apiKey,
                model: "gemini-4-hydrogen",
                systemInstruction: sys,
                userPrompt: prompt
            )
            print("gemini_hydrogen: http=\(m1.httpStatus) level=\(m1.thinkingLevel) ms=\(m1.elapsedMs) suggestions=\(suggestions.count) reactions=\(reactions.count) thoughts=\(m1.thoughtsTokens)")
            for (idx, s) in suggestions.enumerated() {
                print("  [\(idx + 1)] label_len=\(s.label.count) text_len=\(s.text.count)")
            }
        } catch {
            print("gemini_hydrogen_error:", error.localizedDescription)
            exitCode = 1
        }

        do {
            let contSys = PromptBuilder.buildContinuationSystemInstruction(owner: owner)
            let contPrompt = PromptBuilder.buildContinuationUserPrompt(
                chatName: "产品研发答疑群",
                messages: [],
                draftText: "收到，我这就"
            )
            let (cont, m2) = try await gemini.predictContinuation(
                apiKey: apiKey,
                model: "gemini-3.5-flash-lite",
                systemInstruction: contSys,
                userPrompt: contPrompt
            )
            print("gemini_flash_lite: http=\(m2.httpStatus) level=\(m2.thinkingLevel) ms=\(m2.elapsedMs) cont_len=\(cont.count)")
        } catch {
            print("gemini_flash_lite_error:", error.localizedDescription)
            exitCode = 1
        }

        do {
            let decRx = try await gemini.decideReactions(
                apiKey: apiKey,
                model: cfg.decisionModel,
                owner: owner,
                chatName: "产研沟通群",
                chatType: "group",
                messages: [
                    ChatMessage(
                        id: "smoke-rx-1",
                        chatId: "smoke",
                        senderId: "ou_other",
                        senderName: "研发同事",
                        senderType: "user",
                        msgType: "text",
                        text: "@Alex 重新跑完了，线上验证一切正常！",
                        createdAt: Date().timeIntervalSince1970
                    ),
                ],
                axVisibleFallback: [],
                policy: EffectiveChatPolicy()
            )
            print("gemini_decision_reactions: ms=\(decRx.elapsedMs) pShow=\(String(format: "%.2f", decRx.shouldShowProbability)) selected=\(decRx.selectedReactions.map(\.emojiType).joined(separator: ",")) inTokens=\(decRx.inputTokens)")
        } catch {
            print("gemini_decision_reactions_error:", error.localizedDescription)
            exitCode = 1
        }

        do {
            let semGrade = try await gemini.gradeReplySemantics(
                apiKey: apiKey,
                model: cfg.decisionModel,
                chatName: "私聊测试",
                chatType: "p2p",
                incomingSnippet: "头晕眼花低能量中",
                predictedPills: ["那赶紧摸鱼休息吧", "带病还要远程捞我，泪目", "行，那我先去顺了，谢啦"],
                actualSentText: "带病坚持战斗，太敬业了"
            )
            print("gemini_decision_grade: ms=\(semGrade.elapsedMs) score=\(String(format: "%.2f", semGrade.semanticScore)) noise=\(String(format: "%.2f", semGrade.noiseOrMismatchProbability)) cat=\(semGrade.category.rawValue) inTokens=\(semGrade.inputTokens)")
        } catch {
            print("gemini_decision_grade_error:", error.localizedDescription)
            exitCode = 1
        }

        semaphore.signal()
    }

    semaphore.wait()
    exit(exitCode)
}

if CommandLine.arguments.contains("--smoke-test-openrouter") {
    let semaphore = DispatchSemaphore(value: 0)
    var exitCode: Int32 = 0

    Task {
        let cfg = ConfigStore.load()
        let keychain = KeychainClient()
        let owner = OwnerProfileLoader.load(from: cfg.feishuConfigPath, contextOverride: cfg.ownerContextOverride)
        let openRouter = OpenRouterClient()

        print("== LarkPredict OpenRouter Smoke Test ==")
        print("endpoint:", OpenRouterClient.chatCompletionsURL(baseURL: cfg.openRouterBaseURL)?.absoluteString ?? "invalid")
        print("model:", LarkPredictConfig.openRouterMuseEmberFreeModel, "effort:", cfg.openRouterReasoningEffort)

        let apiKey: String
        do {
            apiKey = try keychain.loadSecret(
                service: cfg.openRouterKeychainService,
                account: cfg.openRouterKeychainAccount
            )
            print("openrouter_keychain_loaded: true length=\(apiKey.count)")
        } catch {
            print("openrouter_keychain_loaded: false error=\(error.localizedDescription)")
            exitCode = 1
            semaphore.signal()
            return
        }

        let sys = PromptBuilder.buildReplySystemInstruction(owner: owner, styleSamples: cfg.styleSamples)
        let prompt = PromptBuilder.buildReplyUserPrompt(
            chatName: "产品研发答疑群",
            messages: [
                ChatMessage(
                    id: "smoke-or-1",
                    chatId: "smoke",
                    senderId: "ou_other",
                    senderName: "同事",
                    senderType: "user",
                    msgType: "text",
                    text: "首页切标准组件已经部署到测试环境了，可以一起看看。",
                    createdAt: Date().timeIntervalSince1970
                ),
            ],
            axVisibleFallback: [],
            hasVisualAttachment: false
        )

        do {
            let (suggestions, reactions, _, m) = try await openRouter.predictReplies(
                apiKey: apiKey,
                baseURL: cfg.openRouterBaseURL,
                model: LarkPredictConfig.openRouterMuseEmberFreeModel,
                reasoningEffort: cfg.openRouterReasoningEffort,
                systemInstruction: sys,
                userPrompt: prompt
            )
            print("openrouter_muse_ember: http=\(m.httpStatus) effort=\(m.thinkingLevel) ms=\(m.elapsedMs) suggestions=\(suggestions.count) reactions=\(reactions.count) tokens(p=\(m.promptTokens),t=\(m.thoughtsTokens),c=\(m.candidateTokens))")
            for (idx, s) in suggestions.enumerated() {
                print("  [\(idx + 1)] label_len=\(s.label.count) text_len=\(s.text.count)")
            }
        } catch {
            print("openrouter_muse_ember_error:", error.localizedDescription)
            exitCode = 1
        }

        semaphore.signal()
    }

    semaphore.wait()
    exit(exitCode)
}

if CommandLine.arguments.contains("--smoke-test-evolution") {
    let semaphore = DispatchSemaphore(value: 0)
    var exitCode: Int32 = 0

    Task {
        let cfg = ConfigStore.load()
        let keychain = KeychainClient()
        let owner = OwnerProfileLoader.load(from: cfg.feishuConfigPath, contextOverride: cfg.ownerContextOverride)
        let gemini = GeminiClient()

        print("== LarkPredict Evolution Smoke Test ==")
        let apiKey: String
        do {
            apiKey = try keychain.loadSecret(service: cfg.keychainService, account: cfg.keychainAccount)
            print("keychain_loaded: true")
        } catch {
            print("keychain_loaded: false error=\(error.localizedDescription)")
            exitCode = 1
            semaphore.signal()
            return
        }

        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("lp-evo-smoke-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let tempStore = TelemetryStore(dbURL: tempRoot.appendingPathComponent("telemetry.sqlite3"))
        let baseTime = Date().addingTimeInterval(-3600)

        // 15 DM hits + 5 DM reaction misses (evaluable DM + reaction signal)
        for i in 1...15 {
            let eid = "smoke-hit-\(i)"
            tempStore.recordShown(
                eventId: eid,
                shownAt: baseTime.addingTimeInterval(Double(i * 15)),
                policyVersion: 1,
                chatId: "oc_smoke_dm",
                chatName: "测试私聊",
                chatType: "p2p",
                triggerSource: "auto-live",
                lastIncomingMsgId: "m-in-\(i)",
                incomingText: i <= 5 ? "哈哈今天差点又踩坑了" : "这个需求今天能评审完吗？",
                pills: ["我确认下排期", "等会拉会对齐", "先看下文档"],
                latencyMs: 620,
                modelName: cfg.model
            )
            if i <= 5 {
                tempStore.markReconciled(
                    eventId: eid,
                    actualSentText: nil,
                    actualUserReactions: ["LAUGH"],
                    reconciledAt: baseTime.addingTimeInterval(Double(i * 15 + 95))
                )
            } else {
                tempStore.recordPillClicked(eventId: eid, chosenIndex: 0, chosenText: "我确认下排期", shiftUsed: false)
                tempStore.markReconciled(eventId: eid, actualSentText: "我确认下排期", reconciledAt: baseTime.addingTimeInterval(Double(i * 15 + 95)))
            }
        }

        // 50 noisy group impressions with 0 hits & repeated dismisses/ignores (triggers global @ gate + quiet tuning)
        for i in 1...50 {
            let eid = "smoke-grp-noise-\(i)"
            tempStore.recordShown(
                eventId: eid,
                shownAt: baseTime.addingTimeInterval(Double(400 + i * 20)),
                policyVersion: 1,
                chatId: "oc_smoke_grp",
                chatName: "产研沟通群",
                chatType: "group",
                triggerSource: "auto-live",
                lastIncomingMsgId: "m-grp-\(i)",
                incomingText: "研发同学把分支合进 release 了",
                pills: ["好的收到", "辛苦跟进下", "没问题"],
                latencyMs: 650,
                modelName: cfg.model
            )
            if i <= 12 {
                tempStore.recordExplicitDismiss(eventId: eid)
            }
            tempStore.markReconciled(eventId: eid, actualSentText: nil, reconciledAt: baseTime.addingTimeInterval(Double(400 + i * 20 + 95)))
        }

        // Long-form noise should be isolated out of shortMiss
        let longEid = "smoke-long-1"
        tempStore.recordShown(
            eventId: longEid,
            shownAt: baseTime.addingTimeInterval(200),
            policyVersion: 1,
            chatId: "oc_smoke_grp",
            chatName: "产研沟通群",
            chatType: "group",
            triggerSource: "auto-live",
            lastIncomingMsgId: "m-long-1",
            incomingText: "详细背景同步一下",
            pills: ["收到我看下", "好的", "等会回复"],
            latencyMs: 600,
            modelName: cfg.model
        )
        tempStore.markReconciled(
            eventId: longEid,
            actualSentText: "整体背景我重新梳理了三点：\n1. 先对齐业务诉求；\n2. 灰度窗口放在周三；\n3. 详细结论见 https://example.com/doc",
            reconciledAt: baseTime.addingTimeInterval(300)
        )

        let policy = StrategyPolicy()
        let summary = tempStore.buildSummary(activePolicyVersion: policy.version)
        print("summary_impressions=\(summary.reconciledTotal) summary_short_miss=\(summary.shortMisses) summary_long_isolated=\(summary.longFormOutOfScope) hit_rate=\(String(format: "%.2f", summary.shortReplyHitRate))")

        let sysPrompt = StrategyExpertEngine.buildDiagnosisSystemInstruction()
        let userPrompt = StrategyExpertEngine.buildDiagnosisUserPrompt(
            summary: summary,
            policy: policy,
            owner: owner,
            triggerReason: "smoke-test-evolution"
        )

        do {
            let level = GeminiClient.thinkingLevel(for: cfg.strategyExpertModel)
            let res = try await gemini.diagnoseStrategy(
                apiKey: apiKey,
                model: cfg.strategyExpertModel,
                systemInstruction: sysPrompt,
                userPrompt: userPrompt
            )
            let proposal = res.report.policyProposal
            let review = proposal.map { StrategyExpertEngine.validateProposalStructure($0, current: policy, sampleSufficient: true) }
            let candidate = review?.candidate ?? policy
            print("gemini_neon: model=\(cfg.strategyExpertModel) level=\(level) ms=\(res.latencyMs) thoughts=\(res.thoughtsTokens)")
            print("report_summary_len=\(res.report.summary.count) shouldUpdate=\(proposal?.shouldUpdate ?? false) globalEdits=\(proposal?.globalEdits?.count ?? -1) chatEdits=\(proposal?.chatEdits?.count ?? -1) review_valid=\(review?.valid ?? false) review_errors=\(review?.errors.joined(separator: " ; ") ?? "none") maxReplyChars_clamped=\(candidate.promptPolicy.maxReplyChars) engineering_reqs=\(res.report.engineeringRequirements.count)")
            if let diffs = review?.differences, !diffs.isEmpty {
                print("review_differences:")
                for d in diffs { print("  - \(d)") }
            }
            if let prop = proposal, let rawData = try? JSONEncoder().encode(prop), let s = String(data: rawData, encoding: .utf8) {
                print("assembled_proposal_json=\(s)")
            }
        } catch {
            print("gemini_neon_error:", error.localizedDescription)
            exitCode = 1
        }

        semaphore.signal()
    }

    semaphore.wait()
    exit(exitCode)
}

// Cross-bundle-ID, version-aware single-instance coordination:
// - If a strictly older LarkPredict is running (even under a different path or legacy bundle ID),
//   ask it to exit cleanly (exit 0 so launchd does not respawn) and let this newer version take over.
// - If the same or a newer version is already running, open its settings window and exit cleanly.
private func acquireSingleInstanceOrExit() -> SingleInstanceLock? {
    let bundleId = Bundle.main.bundleIdentifier ?? "com.oscarchn.lark-predict"
    let currentPid = ProcessInfo.processInfo.processIdentifier
    let currentVersion = UpdateChecker.currentAppVersion()
    let cfg = ConfigStore.load()
    let lockInfo = InstanceLockInfo(
        pid: currentPid,
        version: currentVersion,
        bundleId: bundleId,
        bundlePath: Bundle.main.bundleURL.standardizedFileURL.path,
        controlPort: cfg.controlPort
    )

    let (initialLock, existingLockInfo) = SingleInstanceLock.tryAcquire(info: lockInfo)

    let matchedApps = NSWorkspace.shared.runningApplications.filter { app in
        app.processIdentifier != currentPid &&
            SingleInstancePolicy.isMatchingLarkPredictApp(
                bundleIdentifier: app.bundleIdentifier,
                bundleURL: app.bundleURL,
                executableURL: app.executableURL,
                expectedBundleId: bundleId
            )
    }

    var candidates: [RunningInstanceCandidate] = matchedApps.map { app in
        RunningInstanceCandidate(
            pid: app.processIdentifier,
            version: SingleInstancePolicy.readBundleVersion(bundleURL: app.bundleURL),
            bundleId: app.bundleIdentifier,
            bundlePath: app.bundleURL?.path,
            controlPort: nil
        )
    }
    if let existingLockInfo, existingLockInfo.pid != currentPid {
        candidates.append(
            RunningInstanceCandidate(
                pid: existingLockInfo.pid,
                version: existingLockInfo.version,
                bundleId: existingLockInfo.bundleId,
                bundlePath: existingLockInfo.bundlePath,
                controlPort: existingLockInfo.controlPort
            )
        )
    }

    let decision = SingleInstancePolicy.decide(
        currentVersion: currentVersion,
        currentPid: currentPid,
        others: candidates
    )

    switch decision {
    case .proceed:
        if let initialLock {
            return initialLock
        }
        // Brief retry if lock was just being released by an exiting process.
        for _ in 0..<10 {
            usleep(100_000)
            let (retryLock, _) = SingleInstanceLock.tryAcquire(info: lockInfo)
            if let retryLock { return retryLock }
        }
        return nil

    case .activateExisting(let target):
        initialLock?.release()
        let openModel = CommandLine.arguments.contains("--open-model")
        let controlPort = target.controlPort ?? cfg.controlPort
        _ = SingleInstancePolicy.sendLocalControlPost(
            port: controlPort,
            path: openModel ? "/open/model" : "/open"
        )
        let notifName = openModel
            ? Notification.Name("com.oscarchn.lark-predict.OpenModelSettings")
            : Notification.Name("com.oscarchn.lark-predict.OpenSettings")
        DistributedNotificationCenter.default().postNotificationName(
            notifName,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        exit(0)

    case .takeOverOlder(let olderList):
        initialLock?.release()
        let summary = olderList.map { "\($0.pid):v\($0.version ?? "?")" }.joined(separator: ",")
        AppLog.info("SingleInstance: v\(currentVersion) taking over from older instance(s): \(summary)")

        // Ask older instance(s) to exit cleanly (exit code 0 avoids LaunchAgent KeepAlive respawn).
        let portsToNotify = Set(olderList.compactMap(\.controlPort) + [cfg.controlPort])
        for port in portsToNotify {
            _ = SingleInstancePolicy.sendLocalControlPost(port: port, path: "/quit", timeoutMs: 600)
        }
        let olderPids = Set(olderList.map(\.pid))
        for app in matchedApps where olderPids.contains(app.processIdentifier) {
            _ = app.terminate()
        }

        // Wait up to 3.5s for graceful shutdown.
        let deadline = Date().addingTimeInterval(3.5)
        while Date() < deadline {
            let anyAlive = olderPids.contains { pid in
                Darwin.kill(pid, 0) == 0 || errno != ESRCH
            }
            if !anyAlive { break }
            usleep(100_000)
        }

        // Force-terminate any wedged older instance so two versions never coexist.
        for app in matchedApps where olderPids.contains(app.processIdentifier) && !app.isTerminated {
            _ = app.forceTerminate()
        }
        for _ in 0..<15 {
            let (acquired, _) = SingleInstanceLock.tryAcquire(info: lockInfo)
            if let acquired {
                return acquired
            }
            usleep(100_000)
        }
        return nil
    }
}

let activeSingleInstanceLock = acquireSingleInstanceOrExit()

MainActor.assumeIsolated {
    _ = activeSingleInstanceLock
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
