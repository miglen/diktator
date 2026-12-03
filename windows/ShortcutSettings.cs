using System.Text.Json;
using Microsoft.Win32;
using System.Windows.Forms;

namespace DiktatorWindows;

internal readonly record struct HotkeyChord(uint Modifiers, uint VirtualKey)
{
    public const uint Alt = 0x0001;
    public const uint Control = 0x0002;
    public const uint Shift = 0x0004;
    public const uint NoRepeat = 0x4000;

    public static HotkeyChord Default => new(Control | Shift, (uint)Keys.Space);

    public bool IsValid
    {
        get
        {
            if ((Modifiers & (Alt | Control)) == 0 || (Modifiers & ~(Alt | Control | Shift)) != 0) return false;
            Keys key = (Keys)VirtualKey;
            return key is >= Keys.A and <= Keys.Z or >= Keys.D0 and <= Keys.D9
                or >= Keys.NumPad0 and <= Keys.NumPad9 or >= Keys.F1 and <= Keys.F12
                or Keys.Space;
        }
    }

    public string DisplayName
    {
        get
        {
            List<string> parts = [];
            if ((Modifiers & Control) != 0) parts.Add("Ctrl");
            if ((Modifiers & Alt) != 0) parts.Add("Alt");
            if ((Modifiers & Shift) != 0) parts.Add("Shift");
            Keys key = (Keys)VirtualKey;
            parts.Add(key is >= Keys.D0 and <= Keys.D9 ? ((char)('0' + VirtualKey - (uint)Keys.D0)).ToString()
                : key is >= Keys.NumPad0 and <= Keys.NumPad9 ? "Numpad " + (VirtualKey - (uint)Keys.NumPad0)
                : key.ToString());
            return string.Join(" + ", parts);
        }
    }

    public static HotkeyChord FromKeyEvent(KeyEventArgs e)
    {
        uint modifiers = (e.Control ? Control : 0) | (e.Alt ? Alt : 0) | (e.Shift ? Shift : 0);
        return new HotkeyChord(modifiers, (uint)e.KeyCode);
    }
}

internal sealed class ShortcutSettingsStore
{
    private readonly string _path = Path.Combine(ModelCatalog.DataDirectory, "settings.json");

    public HotkeyChord Load()
    {
        try
        {
            if (!File.Exists(_path)) return HotkeyChord.Default;
            HotkeyChord saved = JsonSerializer.Deserialize<HotkeyChord>(File.ReadAllText(_path));
            return saved.IsValid ? saved : HotkeyChord.Default;
        }
        catch { return HotkeyChord.Default; }
    }

    public void Save(HotkeyChord chord)
    {
        if (!chord.IsValid) throw new ArgumentException("Choose Ctrl or Alt, optionally Shift, with a letter, number, Space, or F1–F12 key.");
        Directory.CreateDirectory(ModelCatalog.DataDirectory);
        string staged = _path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            File.WriteAllText(staged, JsonSerializer.Serialize(chord));
            File.Move(staged, _path, overwrite: true);
        }
        finally
        {
            if (File.Exists(staged)) File.Delete(staged);
        }
    }
}

internal static class LaunchAtSignIn
{
    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string ValueName = "Diktator";

    public static bool IsEnabled()
    {
        using RegistryKey? key = Registry.CurrentUser.OpenSubKey(RunKey);
        return key?.GetValue(ValueName) is string;
    }

    public static void SetEnabled(bool enabled)
    {
        using RegistryKey key = Registry.CurrentUser.CreateSubKey(RunKey, writable: true)
            ?? throw new InvalidOperationException("Windows could not open your sign-in settings.");
        if (enabled)
            key.SetValue(ValueName, "\"" + Application.ExecutablePath + "\" --background", RegistryValueKind.String);
        else
            key.DeleteValue(ValueName, throwOnMissingValue: false);
    }
}

internal sealed class ShortcutSettingsDialog : Form
{
    private readonly Label _shortcutLabel = new();
    private readonly Label _help = new();
    private readonly Button _capture = new();
    private readonly CheckBox _launchAtSignIn = new();
    private bool _capturing;

    public HotkeyChord Shortcut { get; private set; }
    public bool StartAtSignIn => _launchAtSignIn.Checked;

    public ShortcutSettingsDialog(HotkeyChord current, bool startAtSignIn)
    {
        Shortcut = current;
        Text = "Diktator settings";
        Width = 480;
        Height = 290;
        MinimumSize = MaximumSize = Size;
        StartPosition = FormStartPosition.CenterParent;
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        MinimizeBox = false;
        KeyPreview = true;
        Font = new System.Drawing.Font("Segoe UI", 10);
        Padding = new Padding(20);

        TableLayoutPanel layout = new() { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 5 };
        layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 28));
        layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 36));
        layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 44));
        layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 42));
        layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        Controls.Add(layout);

        layout.Controls.Add(new Label { Text = "Global dictation shortcut", AutoSize = true,
            Font = new System.Drawing.Font(Font, System.Drawing.FontStyle.Bold) }, 0, 0);
        _shortcutLabel.Text = current.DisplayName;
        _shortcutLabel.AutoSize = true;
        layout.Controls.Add(_shortcutLabel, 0, 1);

        FlowLayoutPanel buttons = new() { Dock = DockStyle.Fill };
        _capture.Text = "Change shortcut";
        _capture.AutoSize = true;
        _capture.Click += (_, _) => { _capturing = true; _help.Text = "Press a shortcut now…"; _capture.Focus(); };
        Button reset = new() { Text = "Restore default", AutoSize = true };
        reset.Click += (_, _) => { _capturing = false; Shortcut = HotkeyChord.Default;
            _shortcutLabel.Text = Shortcut.DisplayName; _help.Text = "Ctrl + Shift + Space is the default."; };
        buttons.Controls.AddRange([_capture, reset]);
        layout.Controls.Add(buttons, 0, 2);

        _help.Text = "Use Ctrl or Alt (optionally Shift) with a letter, number, Space, or F1–F12.";
        _help.AutoSize = true;
        layout.Controls.Add(_help, 0, 3);

        FlowLayoutPanel footer = new() { Dock = DockStyle.Fill, FlowDirection = FlowDirection.RightToLeft };
        Button save = new() { Text = "Save", DialogResult = DialogResult.OK, Width = 82 };
        Button cancel = new() { Text = "Cancel", DialogResult = DialogResult.Cancel, Width = 82 };
        _launchAtSignIn.Text = "Launch Diktator at sign-in";
        _launchAtSignIn.Checked = startAtSignIn;
        _launchAtSignIn.AutoSize = true;
        _launchAtSignIn.Margin = new Padding(0, 7, 18, 0);
        footer.Controls.AddRange([save, cancel, _launchAtSignIn]);
        layout.Controls.Add(footer, 0, 4);
        AcceptButton = save;
        CancelButton = cancel;
        KeyDown += CaptureKeyDown;
    }

    private void CaptureKeyDown(object? sender, KeyEventArgs e)
    {
        if (!_capturing) return;
        e.Handled = true;
        e.SuppressKeyPress = true;
        HotkeyChord candidate = HotkeyChord.FromKeyEvent(e);
        if (!candidate.IsValid)
        {
            _help.Text = "Add Ctrl or Alt, then press a letter, number, Space, or F1–F12.";
            return;
        }
        _capturing = false;
        Shortcut = candidate;
        _shortcutLabel.Text = candidate.DisplayName;
        _help.Text = "Click Save to use this shortcut from any app.";
    }
}
