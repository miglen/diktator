using System.Windows.Forms;
using System.Runtime.InteropServices;

namespace DiktatorWindows;

internal static class Program
{
    [STAThread]
    private static void Main(string[] args)
    {
        bool background = args.Contains("--background", StringComparer.OrdinalIgnoreCase);
        using Mutex singleInstance = new(initiallyOwned: true, name: @"Local\Diktator", out bool firstInstance);
        if (!firstInstance)
        {
            if (!background && !ApplicationWindowSignal.RequestOpen())
                MessageBox.Show("Diktator is already running in the system tray.", "Diktator",
                    MessageBoxButtons.OK, MessageBoxIcon.Information);
            return;
        }
        Application.SetHighDpiMode(HighDpiMode.PerMonitorV2);
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        try { Application.Run(new MainForm(background)); }
        finally { singleInstance.ReleaseMutex(); }
    }
}

internal static class ApplicationWindowSignal
{
    internal static readonly int OpenMessage = unchecked((int)RegisterWindowMessage("Diktator.OpenWindow"));

    internal static bool RequestOpen()
    {
        if (OpenMessage == 0) return false;
        nint window = FindWindow(null, "Diktator");
        return window != 0 && PostMessage(window, (uint)OpenMessage, 0, 0);
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern uint RegisterWindowMessage(string message);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern nint FindWindow(string? className, string windowName);
    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool PostMessage(nint window, uint message, nint wParam, nint lParam);
}
