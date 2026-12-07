using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using Nevra.Core;

namespace Nevra.Windows;

/// Locks global keyboard input via a Win32 low-level keyboard hook while keeping
/// mouse/trackpad active so the user can click Unlock Keyboard on a floating window.
internal sealed class KeyboardCleanController : IDisposable
{
    private delegate IntPtr LowLevelKeyboardProc(int nCode, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr SetWindowsHookEx(int idHook, LowLevelKeyboardProc lpfn, IntPtr hMod, uint dwThreadId);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool UnhookWindowsHookEx(IntPtr hhk);

    [DllImport("user32.dll")]
    private static extern IntPtr CallNextHookEx(IntPtr hhk, int nCode, IntPtr wParam, IntPtr lParam);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr GetModuleHandle(string? lpModuleName);

    private readonly Window owner;
    private readonly Action<string>? onError;
    private IntPtr hookHandle;
    private LowLevelKeyboardProc? hookProc;
    private KeyboardCleanWindow? hudWindow;
    private int blockedCount;

    internal bool IsLocked { get; private set; }

    internal KeyboardCleanController(Window owner, Action<string>? onError = null)
    {
        this.owner = owner;
        this.onError = onError;
    }

    internal void Toggle()
    {
        if (IsLocked) Unlock();
        else Lock();
    }

    internal void Lock()
    {
        if (IsLocked)
        {
            hudWindow?.Show();
            return;
        }

        hookProc = HookCallback;
        var module = GetModuleHandle(null);
        hookHandle = SetWindowsHookEx(KeyboardCleanPolicy.WhKeyboardLl, hookProc, module, 0);
        if (hookHandle == IntPtr.Zero)
        {
            hookProc = null;
            onError?.Invoke("Keyboard lock could not start.");
            return;
        }

        blockedCount = 0;
        IsLocked = true;
        hudWindow = new KeyboardCleanWindow(Unlock);
        hudWindow.UpdateCount(0);
        hudWindow.Show();
    }

    internal void Unlock()
    {
        if (hookHandle != IntPtr.Zero)
        {
            UnhookWindowsHookEx(hookHandle);
            hookHandle = IntPtr.Zero;
        }
        hookProc = null;
        IsLocked = false;

        if (hudWindow is { } window)
        {
            hudWindow = null;
            if (window.IsVisible)
            {
                window.Close();
            }
        }
    }

    private IntPtr HookCallback(int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (nCode >= 0 && IsLocked && KeyboardCleanPolicy.ShouldBlockMessage(wParam.ToInt32()))
        {
            if (KeyboardCleanPolicy.ShouldCountKeyPress(wParam.ToInt32()))
            {
                var next = Interlocked.Increment(ref blockedCount);
                owner.Dispatcher.BeginInvoke(() => hudWindow?.UpdateCount(next));
            }
            return (IntPtr)1;
        }

        return CallNextHookEx(hookHandle, nCode, wParam, lParam);
    }

    public void Dispose() => Unlock();
}

internal sealed class KeyboardCleanWindow : Window
{
    private readonly TextBlock counterLabel = new()
    {
        FontSize = 12,
        FontWeight = FontWeights.SemiBold,
        Margin = new(0, 2, 0, 0)
    };

    public KeyboardCleanWindow(Action unlock)
    {
        Theme.Attach(this);
        Title = "Keyboard Clean Mode · Nevra";
        WindowStyle = WindowStyle.None;
        ResizeMode = ResizeMode.NoResize;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        ShowInTaskbar = false;
        ShowActivated = false;
        Topmost = true;
        SizeToContent = SizeToContent.Height;
        Width = 410;

        var title = L10n.Label(new TextBlock
        {
            Text = "Keyboard locked for cleaning",
            FontSize = 16,
            FontWeight = FontWeights.Bold,
            TextWrapping = TextWrapping.Wrap
        });
        counterLabel.SetResourceReference(TextBlock.ForegroundProperty, "Muted");

        var titleStack = new StackPanel();
        titleStack.Children.Add(title);
        titleStack.Children.Add(counterLabel);

        var closeButton = new Button
        {
            Content = "×",
            Width = 28,
            Height = 28,
            Padding = new(0),
            FontSize = 16,
            FontWeight = FontWeights.Bold,
            ToolTip = "Unlock Keyboard",
            VerticalAlignment = VerticalAlignment.Top,
            HorizontalAlignment = HorizontalAlignment.Right
        };
        closeButton.Click += (_, _) => unlock();

        var header = new Grid();
        header.ColumnDefinitions.Add(new() { Width = new(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        header.Children.Add(titleStack);
        Grid.SetColumn(closeButton, 1);
        header.Children.Add(closeButton);

        var body = L10n.Label(new TextBlock
        {
            Text = "Key presses are ignored while you clean. Mouse and trackpad still work.",
            TextWrapping = TextWrapping.Wrap,
            Margin = new(0, 10, 0, 14)
        });
        body.SetResourceReference(TextBlock.ForegroundProperty, "Muted");

        var unlockButton = MainWindow.Primary("Unlock Keyboard", unlock);
        unlockButton.HorizontalAlignment = HorizontalAlignment.Stretch;
        unlockButton.Padding = new(16, 10, 16, 10);

        var layout = new StackPanel();
        layout.Children.Add(header);
        layout.Children.Add(body);
        layout.Children.Add(unlockButton);

        Content = new Border
        {
            CornerRadius = new(22),
            Background = Theme.Brush("Surface"),
            BorderBrush = Theme.Brush("Line"),
            BorderThickness = new(1),
            Padding = new(20),
            Child = layout
        };

        MouseLeftButtonDown += (_, _) => DragMove();
        Closed += (_, _) => unlock();
        Loaded += (_, _) =>
        {
            var area = SystemParameters.WorkArea;
            Left = Math.Max(area.Left + 8, area.Left + (area.Width - Width) / 2);
            Top = Math.Max(area.Top + 8, area.Top + 28);
        };
    }

    internal void UpdateCount(int count)
    {
        var key = count == 0
            ? "No key presses blocked yet"
            : count == 1
                ? "1 key press blocked"
                : $"{count} key presses blocked";
        L10n.SetText(counterLabel, key);
    }
}
