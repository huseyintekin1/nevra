import AppKit
import ApplicationServices
import Carbon
import NevraCore
import SwiftUI

extension Notification.Name {
    static let nevraKeyboardLockShortcutChanged = Notification.Name("NevraKeyboardLockShortcutChanged")
}

private func keyboardCleanTapCallback(
    proxy _: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let controller = Unmanaged<KeyboardCleanController>.fromOpaque(userInfo).takeUnretainedValue()

    if KeyboardCleanPolicy.shouldReenableTap(rawValue: type.rawValue) {
        MainActor.assumeIsolated { controller.reenableTap() }
        return Unmanaged.passUnretained(event)
    }

    guard KeyboardCleanPolicy.shouldBlockEventTypeRawValue(type.rawValue) else {
        return Unmanaged.passUnretained(event)
    }

    if type.rawValue == KeyboardCleanPolicy.systemDefinedEventTypeRawValue {
        guard let nsEvent = NSEvent(cgEvent: event), nsEvent.subtype.rawValue == 8 else {
            return Unmanaged.passUnretained(event)
        }
        if KeyboardCleanPolicy.isSystemMediaKeyDown(subtype: Int16(nsEvent.subtype.rawValue), data1: nsEvent.data1) {
            MainActor.assumeIsolated { controller.recordBlockedPress() }
        }
        return nil
    }

    if KeyboardCleanPolicy.shouldCountKeyPressRawValue(type.rawValue) {
        MainActor.assumeIsolated { controller.recordBlockedPress() }
    }
    return nil
}

/// Locks keyboard input globally via CGEventTap while leaving mouse/trackpad clicks free
/// so users can clean their keyboard and click Unlock Keyboard on the floating HUD.
@MainActor final class KeyboardCleanController: ObservableObject {
    @Published private(set) var isLocked = false
    @Published private(set) var blockedKeyCount = 0

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var hudPanel: NSPanel?

    func toggle() {
        if isLocked { unlock() } else { lock() }
    }

    func lock() {
        if isLocked {
            hudPanel?.orderFrontRegardless()
            return
        }

        guard AXIsProcessTrusted() else {
            presentPermissionPrompt()
            return
        }

        let mask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << KeyboardCleanPolicy.systemDefinedEventTypeRawValue)

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: keyboardCleanTapCallback,
            userInfo: selfPtr
        ) else {
            presentTapFailureAlert()
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        eventTap = tap
        runLoopSource = source
        blockedKeyCount = 0
        isLocked = true
        showHUD()
    }

    func unlock() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        let panel = hudPanel
        hudPanel = nil
        panel?.orderOut(nil)
        panel?.close()
        isLocked = false
    }

    fileprivate func reenableTap() {
        guard isLocked, let tap = eventTap else { return }
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    fileprivate func recordBlockedPress() {
        guard isLocked else { return }
        blockedKeyCount += 1
    }

    private func showHUD() {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width: CGFloat = 410
        let height: CGFloat = 192
        let frame = NSRect(
            x: visible.midX - width / 2,
            y: visible.maxY - height - 28,
            width: width,
            height: height
        )

        let panel = KeyboardCleanHUDPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = L10n.text("Keyboard Clean Mode")
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        let root = KeyboardCleanLockView(controller: self, onUnlock: { [weak self] in
            self?.unlock()
        })
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tint(Color.nevra)
        .nevraLanguage()

        let host = NSHostingView(rootView: root)
        host.wantsLayer = true
        host.layer?.cornerRadius = 22
        host.layer?.masksToBounds = true
        panel.contentView = host
        hudPanel = panel
        panel.orderFrontRegardless()
    }

    private func presentPermissionPrompt() {
        let alert = NSAlert()
        alert.messageText = L10n.text("Keyboard Clean Mode")
        alert.informativeText = L10n.text("Allow {0} once so Nevra can block key presses while you clean your keyboard.")
            .replacingOccurrences(of: "{0}", with: L10n.text(WindowManagementController.permissionName))
        alert.addButton(withTitle: L10n.text("Open permission settings…"))
        alert.addButton(withTitle: L10n.text("Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            WindowManagementController.requestAccess()
        }
    }

    private func presentTapFailureAlert() {
        let alert = NSAlert()
        alert.messageText = L10n.text("Keyboard Clean Mode")
        alert.informativeText = L10n.text("Keyboard lock could not start. Check {0} permission in System Settings.")
            .replacingOccurrences(of: "{0}", with: L10n.text(WindowManagementController.permissionName))
        alert.addButton(withTitle: L10n.text("Open permission settings…"))
        alert.addButton(withTitle: L10n.text("Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            WindowManagementController.requestAccess()
        }
    }
}

private final class KeyboardCleanHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct KeyboardCleanLockView: View {
    @ObservedObject var controller: KeyboardCleanController
    let onUnlock: () -> Void
    @AppStorage("appLanguage") private var language = L10n.defaultLanguage

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(NevraPalette.sage)
                        .frame(width: 34, height: 34)
                    Image(systemName: "keyboard.badge.eye")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(NevraPalette.forest)
                }

                VStack(alignment: .leading, spacing: 2) {
                    LText("Keyboard locked for cleaning")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.primary)
                    Text(verbatim: blockedSummary)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(NevraPalette.forest)
                }

                Spacer()

                Button(action: onUnlock) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(NevraPalette.inset))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: L10n.text("Close")))
                .help(L10n.text("Unlock Keyboard"))
            }

            LText("Key presses are ignored while you clean. Mouse and trackpad still work.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button(action: onUnlock) {
                HStack(spacing: 8) {
                    Image(systemName: "lock.open.fill")
                        .font(.system(size: 13, weight: .semibold))
                    LText("Unlock Keyboard")
                        .font(.system(size: 13.5, weight: .semibold))
                }
                .foregroundStyle(NevraPalette.buttonInk)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.nevra)
                )
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(NevraPalette.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(NevraPalette.border, lineWidth: 1)
        )
    }

    private var blockedSummary: String {
        let lang = AppLocalization.normalizedLanguage(language)
        if controller.blockedKeyCount == 0 {
            return AppLocalization.text("No key presses blocked yet", language: lang)
        }
        if controller.blockedKeyCount == 1 {
            return AppLocalization.text("1 key press blocked", language: lang)
        }
        return AppLocalization.text("\(controller.blockedKeyCount) key presses blocked", language: lang)
    }
}
