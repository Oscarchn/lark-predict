# LarkPredict Self-Evolution Strategy Layer Design

**Date**: 2026-12-07  
**Workspace**: `<repo-root>/lark-predict`  
**Owner**: Oscarchn

---

## 1. Architecture Overview (3-Tier Gemini Roles)

LarkPredict separates **real-time user-facing inference** from **offline strategy diagnosis**:

1. **Tier 1 — Fast Reply Predictor (`gemini-4-hydrogen`, `thinkingLevel: "LOW"`)**  
   Reads recent chat context, active `StrategyPolicy` (`~/.config/lark-predict/policy.json`), and per-chat overrides to generate 3 crisp candidate pills (`<= maxReplyChars`, hard-clamped `8...35`).
2. **Tier 2 — Inline Continuation Predictor (`gemini-3.5-flash-lite`, `thinkingLevel: "MINIMAL"`)**  
   Completes the sentence the user is currently typing in Lark after a configurable pause (`typingPauseMs`).
3. **Tier 3 — Offline Strategy Operations Expert (`gemini-4-neon`, `thinkingLevel: "HIGH"`)**  
   Acts strictly as an **offline strategy diagnostician and requirement drafter**:
   - Inspects aggregated local telemetry metrics + compact anonymized/truncated diagnostic excerpts.
   - Proposes **Class A (Hot-Updatable Policy)** patches against `StrategyPolicy` JSON fields.
   - Drafts **Class B (Engineering Requirements)** into `docs/strategy-proposals/backlog.md` (or configured `strategyProposalsDir`) for development review.

**Strict Safety Boundary**:
- `Gemini 4 Neon` NEVER modifies Swift code, NEVER edits Xcode/SwiftPM targets, NEVER auto-deploys `policy.json`, and NEVER triggers auto-send in Lark.
- All Class A changes require explicit 1-click user confirmation in the local **策略进化中心 (Strategy Evolution Center)** and create a versioned snapshot in `~/.config/lark-predict/policy-history/vN.json` for 1-click rollback.
- `shiftClickSendEnabled` remains strictly outside `StrategyPolicy` and can only be toggled manually in Settings.

---

## 2. Phase A — Telemetry & Ground-Truth Reconciliation (T0 / T1 / T2)

Telemetry lives in SQLite WAL at `~/.config/lark-predict/telemetry.sqlite3` (`0600` permissions, bounded retention: max 30 days or 2,000 rows).

### Lifecycle Events
- **T0 (`prediction_shown`)**: Logged when pills appear, storing `event_id`, `shown_at`, `policy_version`, `chat_id`, `chat_name`, `chat_type` (`p2p` / `group`), `trigger_source`, `last_incoming_msg_id`, `incoming_snippet` (<=160 chars), `pills_json` (3 pills), `latency_ms`, and `model_name`.
- **T1 (`user_action`)**: Immediately updated when the user adopts a pill (`pill_clicked`, recording `chosen_index`, `chosen_text`, `shift_used`) or dismisses/switches away (`dismissed` / `escaped`).
- **T2 (`reconciliation`, +90s)**: Background reconciler fetches the user's real sent messages in `chat_id` after `shown_at` via `ContextProvider.fetchRecentMessagesDirect(chatId:limit:)` (or SQLite fallback when local IDs match) and settles ground truth:

### Ground-Truth Outcome Classification & Long-Form ("小作文") Isolation
To prevent multi-paragraph long-form replies ("小作文"), formatted checklists, or URL shares from distorting short-pill evaluation metrics or coaxing Neon into raising `maxReplyChars`, Phase A separates scope before scoring:

- **`isLongForm(text)`** is true if ANY holds:
  - `trimmed.count > 40`
  - Contains newline (`\n` / `\r`)
  - Contains `http://` or `https://`
- Outcomes (`ReplyOutcome`):
  - **In-Scope Short Replies**:
    - `exactHit`: User clicked a pill and sent it verbatim (or Dice bigram similarity >= 0.88).
    - `editedHit`: User clicked a pill and edited it before sending, OR skipped clicking and manually sent a short reply similar (`>= 0.55`) to a predicted pill.
    - `shortMiss`: User manually sent an in-scope short reply (`<= 40` chars, single-line, no URL) dissimilar (`< 0.55`) to all 3 predicted pills.
    - `explicitDismiss`: User dismissed via Esc/× and sent nothing within 90s.
    - `silentIgnore`: Overlay faded/replaced and user sent nothing within 90s.
  - **Out-of-Scope Long-Form Isolation Bucket**:
    - `assistedSeed`: User clicked a predicted pill as an opening seed and then expanded it into a long-form reply (`isLongForm == true`). Counted positively as a seed assist, **excluded** from `shortMiss`.
    - `longFormOutOfScope`: User wrote a long-form reply without clicking a pill. Tracked only in `longFormCount` / `longFormRatio`, **excluded** from short-reply Hit Rate (`exactHit + editedHit`) / Miss Rate denominators, and **excluded** from Neon's `topShortMisses` examples.

---

## 3. Hot-Reloadable `StrategyPolicy` & Per-Chat Overrides

Stored in `~/.config/lark-predict/policy.json` with immutable history under `~/.config/lark-predict/policy-history/v<N>.json`.

### Global & Per-Chat Parameters
- `version`: Monotonically increasing integer (`v1`, `v2`, ...)
- `updatedAt`, `updatedBy`, `rationale`
- `triggerPolicy`:
  - `cooldownSeconds` (clamped `3...60`, default `8`)
  - `minContextMessages` (clamped `2...15`, default `5`)
  - `maxContextMessages` (clamped `5...30`, default `15`)
  - `suppressInGroupUnlessMentioned` (default `false`)
  - `visualFallbackMode`: `"onMiss" | "always" | "off"` (default `"onMiss"`)
- `promptPolicy`:
  - `maxReplyChars` (hard-clamped `8...35`, default `25`)
  - `toneDirectives` (max 6 short items)
  - `avoidPhrases` (max 12 phrases)
  - `intentPresets` (max 4 2-4 char labels, e.g. `["确认", "追问", "推进"]`)
  - `extraStyleSamples` (max 6 samples, merged with config `styleSamples`)
- `perChatOverrides`: `[String: ChatPolicyOverride]` keyed by `chatId` (supports per-chat `maxReplyChars`, `suppressInGroupUnlessMentioned`, `maxContextMessages`, `toneNote`, `extraAvoidPhrases`).

---

## 4. Phase B — `Gemini 4 Neon` Offline Diagnosis & Approval Flow

### Trigger Cadence
- **Auto-trigger** (when `strategyEvolutionEnabled == true` and `config.mockMode == false`):
  - Either `newReconciledSamples >= evolutionMinSamples` (default `25`),
  - Or local hour `>= evolutionDailyHour` (default `22`:00) with `newReconciledSamples >= 5`,
  - Throttled to at most **1 auto-run every 20 hours**.
- **Manual trigger**:
  - Menu bar **"让 Neon 立刻体检..."** / **"策略进化中心..."** button
  - CLI `lark-predict evolve` (`POST http://127.0.0.1:43912/evolve`)

### Output & Dual Action Channels
`GeminiClient.diagnoseStrategy` sends `thinkingLevel: "HIGH"` + strict `responseSchema` to `gemini-4-neon` (90s timeout), returning:
- `summary`, `diagnosis` (health assessment, root causes, blind spots)
- `policyProposal` (optional Class A patch with allowed fields only, expected lift, confidence)
- `engineeringRequirements` (0–3 Class B items with priority `P0/P1/P2`, target area, problem evidence, suggested design)

Actions on completion:
1. Persist full Markdown report to `docs/strategy-proposals/YYYY-MM-DD-<runId>.md` and deduplicated Class B items to `docs/strategy-proposals/backlog.md`.
2. Record the run in `telemetry.sqlite3` (`evolution_runs`) with pending Class A status (`pending` / `approved` / `dismissed`).
3. Send a concise **privacy-safe Feishu self-DM digest** (`lark-cli im +messages-send --user-id <owner> --as user`, containing ONLY aggregate numbers, change summary, and links to local UI/backlog — ZERO chat excerpts).
4. Surface pending proposal + regression comparison in **策略进化中心**; 1-click **"批准并热更新"** snapshots the previous version, applies sanitized Class A patch immediately, and warns if Hit Rate drops >10% over >=10 subsequent samples so the user can 1-click **"回滚到上一版"**.
