using System.Runtime.InteropServices;

namespace DiktatorWindows;

internal static class TextInjector
{
    private const uint InputKeyboard = 1;
    private const uint KeyEventUnicode = 0x0004;
    private const uint KeyEventKeyUp = 0x0002;

    [StructLayout(LayoutKind.Sequential)]
    private struct KeyboardInput
    {
        public ushort VirtualKey;
        public ushort ScanCode;
        public uint Flags;
        public uint Time;
        public nuint ExtraInfo;
    }

    // Win64 INPUT is 40 bytes: DWORD type, 4 bytes of alignment, 32-byte union.
    [StructLayout(LayoutKind.Explicit, Size = 40)]
    private struct Input
    {
        [FieldOffset(0)] public uint Type;
        [FieldOffset(8)] public KeyboardInput Keyboard;
    }

    public static void Insert(string text, nint targetWindow)
    {
        if (text.Length == 0) return;
        if (targetWindow != 0 && GetForegroundWindow() != targetWindow && !SetForegroundWindow(targetWindow))
            throw new InvalidOperationException("Windows could not focus the original application.");

        Input[] events = new Input[text.Length * 2];
        for (int i = 0; i < text.Length; i++)
        {
            events[i * 2] = new Input
            {
                Type = InputKeyboard,
                Keyboard = new KeyboardInput { ScanCode = text[i], Flags = KeyEventUnicode }
            };
            events[i * 2 + 1] = new Input
            {
                Type = InputKeyboard,
                Keyboard = new KeyboardInput { ScanCode = text[i], Flags = KeyEventUnicode | KeyEventKeyUp }
            };
        }
        uint sent = SendInput((uint)events.Length, events, Marshal.SizeOf<Input>());
        if (sent != events.Length)
            throw new InvalidOperationException("Windows rejected simulated typing. An elevated target app may block it.");
    }

    [DllImport("user32.dll", SetLastError = true)]
    private static extern uint SendInput(uint count, Input[] inputs, int inputSize);
    [DllImport("user32.dll")] private static extern nint GetForegroundWindow();
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(nint window);
}
