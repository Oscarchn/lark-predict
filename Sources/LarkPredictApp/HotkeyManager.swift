import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import LarkPredictCore

/// Intercepts `⌘1/⌘2/⌘3` (and `⇧⌘1/2/3`), `Esc`, `Tab`, and manual trigger `⌃⌥P` only when Lark is frontmost.
/// Also passively observes plain `Return`/`Enter` in Lark (never swallowing the key) to hide stale overlays and track post-click sends.
final class HotkeyManager {
    var onAdoptIndex: ((Int, Bool) -> Void)?
    var onDismiss: (() -> Void)?
    var onAcceptContinuation: (() -> Void)?
    var onManualTrigger: (() -> Void)?
    var onLarkEnterPressed: (() -> Void)?

    private let lock = NSLock()
    private var enabled: Bool = true
    private var isLarkFrontmost: Bool = false
    private var isOverlayVisible: Bool = false
    private var suggestionCount: Int = 0
    private var isContinuationVisible: Bool = false
    private var plainReturnAt: Date?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var tapRunLoop: CFRunLoop?
    private var tapThread: Thread?

    var isEventTapActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return eventTap != nil
    }

    /// When Return was last pressed in Lark. Readable before `onLarkEnterPressed` arrives on the main queue,
    /// because Lark may already have emptied its input box by then.
    var lastPlainReturnAt: Date? {
        lock.lock()
        defer { lock.unlock() }
        return plainReturnAt
    }

    func updateState(
        enabled: Bool,
        isLarkFrontmost: Bool,
        isOverlayVisible: Bool,
        suggestionCount: Int,
        isContinuationVisible: Bool
    ) {
        lock.lock()
        self.enabled = enabled
        self.isLarkFrontmost = isLarkFrontmost
        self.isOverlayVisible = isOverlayVisible
        self.suggestionCount = suggestionCount
        self.isContinuationVisible = isContinuationVisible
        lock.unlock()
    }

    func startIfTrusted() {
        guard AXIsProcessTrusted() else { return }
        lock.lock()
        let alreadyActive = (eventTap != nil)
        lock.unlock()
        if alreadyActive { return }

        let thread = Thread { [weak self] in
            self?.runTapThread()
        }
        thread.name = "LarkPredict.HotkeyTap"
        thread.qualityOfService = .userInteractive
        lock.lock()
        tapThread = thread
        lock.unlock()
        thread.start()
    }

    func stop() {
        lock.lock()
        let tap = eventTap
        let src = runLoopSource
        let rl = tapRunLoop
        eventTap = nil
        runLoopSource = nil
        tapRunLoop = nil
        tapThread = nil
        lock.unlock()

        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let rl, let src {
            CFRunLoopRemoveSource(rl, src, .commonModes)
        }
        if let rl {
            CFRunLoopStop(rl)
        }
    }

    private func runTapThread() {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let mgr = Unmanaged<HotkeyManager>.fromOpaque(refcon).takeUnretainedValue()
            return mgr.handleEvent(type: type, event: event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: selfPtr
        ) else {
            AppLog.error("Failed to create CGEventTap for HotkeyManager")
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        let rl = CFRunLoopGetCurrent()
        CFRunLoopAddSource(rl, source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        lock.lock()
        eventTap = tap
        runLoopSource = source
        tapRunLoop = rl
        lock.unlock()

        AppLog.info("HotkeyManager CGEventTap started")
        CFRunLoopRun()
    }

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock()
            let tap = eventTap
            lock.unlock()
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        lock.lock()
        let isEnabled = enabled
        let larkFront = isLarkFrontmost
        let visible = isOverlayVisible
        let count = suggestionCount
        let continuation = isContinuationVisible
        lock.unlock()

        guard isEnabled, larkFront else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])

        // Passively observe plain Return / keypad Enter in Lark (NEVER swallow the event).
        if (keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter) && flags.isEmpty {
            lock.lock()
            plainReturnAt = Date()
            lock.unlock()
            DispatchQueue.main.async { [weak self] in
                self?.onLarkEnterPressed?()
            }
            return Unmanaged.passUnretained(event)
        }

        // Manual trigger: Ctrl + Option + P
        if keyCode == kVK_ANSI_P && flags == [.maskControl, .maskAlternate] {
            DispatchQueue.main.async { [weak self] in
                self?.onManualTrigger?()
            }
            return nil
        }

        guard visible else {
            return Unmanaged.passUnretained(event)
        }

        // Escape dismisses visible overlay
        if keyCode == kVK_Escape && flags.isEmpty {
            DispatchQueue.main.async { [weak self] in
                self?.onDismiss?()
            }
            return nil
        }

        // Tab accepts typing continuation when continuation pill is visible
        if keyCode == kVK_Tab && flags.isEmpty && continuation {
            DispatchQueue.main.async { [weak self] in
                self?.onAcceptContinuation?()
            }
            return nil
        }

        // Cmd+1/2/3 or Shift+Cmd+1/2/3 adopts suggestion (Shift toggles fill/send via AdoptPolicy)
        if flags == .maskCommand || flags == [.maskCommand, .maskShift] {
            let idx: Int?
            switch keyCode {
            case kVK_ANSI_1: idx = 0
            case kVK_ANSI_2: idx = 1
            case kVK_ANSI_3: idx = 2
            default: idx = nil
            }
            if let idx, idx < count {
                let shiftHeld = flags.contains(.maskShift)
                DispatchQueue.main.async { [weak self] in
                    self?.onAdoptIndex?(idx, shiftHeld)
                }
                return nil
            }
        }

        return Unmanaged.passUnretained(event)
    }
}
