import Foundation

/// Pure event filtering rules for keyboard cleaning mode, keeping mouse and trackpad active.
public enum KeyboardCleanPolicy {
    public static let leftMouseDownRawValue: UInt32 = 1
    public static let keyDownRawValue: UInt32 = 10
    public static let keyUpRawValue: UInt32 = 11
    public static let flagsChangedRawValue: UInt32 = 12
    public static let systemDefinedEventTypeRawValue: UInt32 = 14
    public static let tapDisabledByTimeoutRawValue: UInt32 = 0xFFFFFFFE
    public static let tapDisabledByUserInputRawValue: UInt32 = 0xFFFFFFFF

    /// Returns true for physical/system keyboard events so they are swallowed while cleaning.
    public static func shouldBlockEventTypeRawValue(_ rawValue: UInt32) -> Bool {
        rawValue == keyDownRawValue ||
            rawValue == keyUpRawValue ||
            rawValue == flagsChangedRawValue ||
            rawValue == systemDefinedEventTypeRawValue
    }

    /// Counts key-down events (ignoring key-up repeats and modifier-only chatter) for UI reassurance.
    public static func shouldCountKeyPressRawValue(_ rawValue: UInt32) -> Bool {
        rawValue == keyDownRawValue
    }

    /// Identifies NX_SYSDEFINED media/function key-down events (subtype 8, key state 0x0A).
    public static func isSystemMediaKeyDown(subtype: Int16, data1: Int) -> Bool {
        subtype == 8 && ((data1 & 0xFFFF) >> 8) == 0x0A
    }

    public static func shouldReenableTap(rawValue: UInt32) -> Bool {
        rawValue == tapDisabledByTimeoutRawValue || rawValue == tapDisabledByUserInputRawValue
    }
}
