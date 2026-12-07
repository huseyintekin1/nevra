namespace Nevra.Core;

/// Pure Win32 keyboard-hook filtering rules for keyboard cleaning mode, keeping mouse input active.
public static class KeyboardCleanPolicy
{
    public const int WhKeyboardLl = 13;
    public const int WmKeyDown = 0x0100;
    public const int WmKeyUp = 0x0101;
    public const int WmSysKeyDown = 0x0104;
    public const int WmSysKeyUp = 0x0105;

    public static bool ShouldBlockMessage(int message) =>
        message is WmKeyDown or WmKeyUp or WmSysKeyDown or WmSysKeyUp;

    public static bool ShouldCountKeyPress(int message) =>
        message is WmKeyDown or WmSysKeyDown;
}
