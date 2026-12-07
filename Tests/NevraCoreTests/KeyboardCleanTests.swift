import XCTest
@testable import NevraCore

final class KeyboardCleanTests: XCTestCase {
    func testOnlyKeyboardAndMediaKeyEventsAreBlockedWhileMouseAndGesturesStayFree() {
        XCTAssertTrue(KeyboardCleanPolicy.shouldBlockEventTypeRawValue(KeyboardCleanPolicy.keyDownRawValue))
        XCTAssertTrue(KeyboardCleanPolicy.shouldBlockEventTypeRawValue(KeyboardCleanPolicy.keyUpRawValue))
        XCTAssertTrue(KeyboardCleanPolicy.shouldBlockEventTypeRawValue(KeyboardCleanPolicy.flagsChangedRawValue))
        XCTAssertTrue(KeyboardCleanPolicy.shouldBlockEventTypeRawValue(KeyboardCleanPolicy.systemDefinedEventTypeRawValue))

        for mouseOrGestureRawValue: UInt32 in [1, 2, 3, 4, 5, 6, 7, 22, 25, 26, 27, 29, 30] {
            XCTAssertFalse(
                KeyboardCleanPolicy.shouldBlockEventTypeRawValue(mouseOrGestureRawValue),
                "Mouse or trackpad event \(mouseOrGestureRawValue) must not be blocked"
            )
        }
    }

    func testKeyPressCountingAndTapReenableRules() {
        XCTAssertTrue(KeyboardCleanPolicy.shouldCountKeyPressRawValue(KeyboardCleanPolicy.keyDownRawValue))
        XCTAssertFalse(KeyboardCleanPolicy.shouldCountKeyPressRawValue(KeyboardCleanPolicy.keyUpRawValue))
        XCTAssertFalse(KeyboardCleanPolicy.shouldCountKeyPressRawValue(KeyboardCleanPolicy.flagsChangedRawValue))

        XCTAssertTrue(KeyboardCleanPolicy.isSystemMediaKeyDown(subtype: 8, data1: 0x0A00))
        XCTAssertFalse(KeyboardCleanPolicy.isSystemMediaKeyDown(subtype: 8, data1: 0x0B00))
        XCTAssertFalse(KeyboardCleanPolicy.isSystemMediaKeyDown(subtype: 7, data1: 0x0A00))

        XCTAssertTrue(KeyboardCleanPolicy.shouldReenableTap(rawValue: KeyboardCleanPolicy.tapDisabledByTimeoutRawValue))
        XCTAssertTrue(KeyboardCleanPolicy.shouldReenableTap(rawValue: KeyboardCleanPolicy.tapDisabledByUserInputRawValue))
        XCTAssertFalse(KeyboardCleanPolicy.shouldReenableTap(rawValue: KeyboardCleanPolicy.keyDownRawValue))
    }

    func testKeyboardCleanCopyHasTurkishTranslations() {
        let keys = [
            "Lock Keyboard",
            "Unlock Keyboard",
            "Keyboard Clean Mode",
            "Keyboard locked for cleaning",
            "Key presses are ignored while you clean. Mouse and trackpad still work.",
            "No key presses blocked yet",
            "1 key press blocked",
            "5 key presses blocked",
            "Close"
        ]
        for key in keys {
            XCTAssertNotEqual(AppLocalization.text(key, language: "tr"), key, "Missing Turkish copy for \(key)")
        }
    }
}
