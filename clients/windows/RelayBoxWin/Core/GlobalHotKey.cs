using System.Runtime.InteropServices;
using System.Windows.Interop;

namespace RelayBoxWin.Core;

/// <summary>
/// Registers a global Win32 hotkey (default: Alt + Shift + Space) to toggle RelayBox from anywhere.
/// </summary>
public sealed class GlobalHotKey : IDisposable
{
    private const int WM_HOTKEY = 0x0312;
    private const uint MOD_ALT = 0x0001;
    private const uint MOD_SHIFT = 0x0004;
    private const uint VK_SPACE = 0x20;
    private const int HOTKEY_ID = 0x5242; // 'RB'

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool UnregisterHotKey(IntPtr hWnd, int id);

    private readonly IntPtr _hwnd;
    private readonly HwndSource _source;
    private readonly Action _onTrigger;

    public GlobalHotKey(IntPtr hwnd, Action onTrigger)
    {
        _hwnd = hwnd;
        _onTrigger = onTrigger;
        _source = HwndSource.FromHwnd(hwnd);
        _source.AddHook(WndProc);
        RegisterHotKey(_hwnd, HOTKEY_ID, MOD_ALT | MOD_SHIFT, VK_SPACE);
    }

    private IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (msg == WM_HOTKEY && wParam.ToInt32() == HOTKEY_ID)
        {
            _onTrigger();
            handled = true;
        }
        return IntPtr.Zero;
    }

    public void Dispose()
    {
        UnregisterHotKey(_hwnd, HOTKEY_ID);
        _source.RemoveHook(WndProc);
    }
}
