import Foundation
import LarkPredictCore

/// Generates short inline suffix completions when the user pauses typing an unsent draft in Lark.
@MainActor
final class TypingContinuationEngine {
    private var debounceTask: Task<Void, Never>?
    private var lastObservedDraft: String = ""
    private var lastChatKey: String = ""

    func cancel() {
        debounceTask?.cancel()
        debounceTask = nil
    }

    func handleDraftChanged(
        chatName: String,
        draftText: String,
        isInputFocused: Bool,
        config: LarkPredictConfig,
        owner: OwnerProfile,
        recentMessages: [ChatMessage],
        keychain: KeychainClient,
        gemini: GeminiClient,
        onContinuationReady: @escaping @MainActor (String, String) -> Void
    ) {
        let cleaned = AXTextCleaner.stripInvisible(draftText)
        let chatKey = chatName

        if chatKey != lastChatKey {
            lastChatKey = chatKey
            lastObservedDraft = cleaned
            cancel()
            return
        }

        guard config.enabled,
              config.typingContinuationEnabled,
              isInputFocused,
              cleaned.count >= 2,
              cleaned != lastObservedDraft else {
            if cleaned.isEmpty || !isInputFocused {
                lastObservedDraft = cleaned
                cancel()
            }
            return
        }

        lastObservedDraft = cleaned
        cancel()

        let pauseNs = UInt64(max(200, config.typingPauseMs)) * 1_000_000
        let expectedDraft = cleaned

        debounceTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: pauseNs)
                try Task.checkCancellation()
            } catch {
                return
            }

            guard let self else { return }

            if config.mockMode {
                await MainActor.run {
                    onContinuationReady(expectedDraft, "我马上核对一下。")
                }
                return
            }

            guard let apiKey = try? keychain.loadSecret(
                service: config.keychainService,
                account: config.keychainAccount
            ) else {
                return
            }

            let sys = PromptBuilder.buildContinuationSystemInstruction(owner: owner)
            let prompt = PromptBuilder.buildContinuationUserPrompt(
                chatName: chatName,
                messages: recentMessages,
                draftText: expectedDraft
            )

            do {
                let result = try await gemini.predictContinuation(
                    apiKey: apiKey,
                    model: config.continuationModel,
                    systemInstruction: sys,
                    userPrompt: prompt
                )
                try Task.checkCancellation()
                let suffix = AXTextCleaner.stripDraftOverlap(draft: expectedDraft, continuation: result.continuation)
                guard !suffix.isEmpty, suffix.count <= 28 else { return }
                await MainActor.run {
                    guard self.lastObservedDraft == expectedDraft else { return }
                    onContinuationReady(expectedDraft, suffix)
                }
            } catch where CancellationCheck.isCancelled(error) {
                return
            } catch {
                AppLog.error("Continuation prediction failed: \(error.localizedDescription)")
            }
        }
    }
}
