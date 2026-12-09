using System.Diagnostics;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Windows.Forms;

namespace DiktatorWindows;

internal sealed record MeetingCandidate(nint Window, string App, string Title);

// There is no cross-application meeting-start API. Only visible windows with
// recognizable meeting or call titles are suggested; the user decides to record.
internal static class MeetingDetector
{
    public static IReadOnlyList<MeetingCandidate> FindCandidates()
    {
        List<MeetingCandidate> matches = [];
        EnumWindows((window, _) =>
        {
            if (!IsWindowVisible(window)) return true;
            int length = GetWindowTextLength(window);
            if (length is < 4 or > 1024) return true;
            StringBuilder buffer = new(length + 1);
            if (GetWindowText(window, buffer, buffer.Capacity) == 0) return true;
            string title = buffer.ToString().Trim();
            if (title.Length < 4) return true;
            GetWindowThreadProcessId(window, out uint processId);
            if (processId == 0 || processId == Environment.ProcessId) return true;
            string process;
            try
            {
                using Process target = Process.GetProcessById((int)processId);
                process = target.ProcessName;
            }
            catch { return true; }
            string? app = Recognize(process, title);
            if (app is not null) matches.Add(new MeetingCandidate(window, app, title));
            return true;
        }, 0);
        return matches;
    }

    private static string? Recognize(string process, string title)
    {
        string p = process.ToLowerInvariant();
        string t = title.ToLowerInvariant();
        bool meeting = t.Contains("meeting") || t.Contains("webinar") || t.Contains(" call") ||
                       t.StartsWith("call ") || t.Contains("huddle");
        if (p.Contains("zoom") && meeting) return "Zoom";
        if ((p == "ms-teams" || p == "teams") && meeting) return "Teams";
        if (p.Contains("webex") && meeting) return "Webex";
        if (p == "slack" && t.Contains("huddle")) return "Slack";
        if (p is "chrome" or "msedge" or "firefox" or "brave" or "opera")
        {
            // Browser home and help pages also contain "Google Meet" in their title.
            if (t.StartsWith("meet - ") || t.StartsWith("meet – ") ||
                t.StartsWith("meet — ") || t.Contains("meet.google.com")) return "Google Meet";
            if (t.Contains("jitsi meet")) return "Jitsi Meet";
            if (t.Contains("zoom") && meeting) return "Zoom";
            if (t.Contains("microsoft teams") && meeting) return "Teams";
            if (t.Contains("webex") && meeting) return "Webex";
        }
        return null;
    }

    private delegate bool EnumWindowsProc(nint window, nint parameter);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool EnumWindows(EnumWindowsProc callback, nint parameter);
    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool IsWindowVisible(nint window);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetWindowTextLength(nint window);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetWindowText(nint window, StringBuilder text, int length);
    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(nint window, out uint processId);
}

internal sealed record MeetingPromptPreferences(bool Enabled);

internal sealed class MeetingPromptSettingsStore
{
    private readonly string _path = Path.Combine(ModelCatalog.DataDirectory, "meeting-prompts.json");

    public bool Load()
    {
        try
        {
            return !File.Exists(_path) ||
                   JsonSerializer.Deserialize<MeetingPromptPreferences>(File.ReadAllText(_path))?.Enabled != false;
        }
        catch { return true; }
    }

    public void Save(bool enabled)
    {
        Directory.CreateDirectory(ModelCatalog.DataDirectory);
        string staged = _path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            File.WriteAllText(staged, JsonSerializer.Serialize(new MeetingPromptPreferences(enabled)));
            File.Move(staged, _path, overwrite: true);
        }
        finally
        {
            if (File.Exists(staged)) File.Delete(staged);
        }
    }
}

internal sealed class MeetingPromptForm : Form
{
    public event Action? StartRequested;

    public MeetingPromptForm(MeetingCandidate candidate, bool modelInstalled)
    {
        Text = "Diktator meeting notes";
        FormBorderStyle = FormBorderStyle.FixedToolWindow;
        StartPosition = FormStartPosition.Manual;
        ShowInTaskbar = false;
        TopMost = true;
        Size = new Size(440, 265);
        BackColor = Color.White;
        Font = new Font("Segoe UI", 10);

        Label heading = new()
        {
            Text = candidate.App == "Meeting" ? "Take meeting notes?" : $"Meeting detected in {candidate.App}",
            Font = new Font("Segoe UI", 13, FontStyle.Bold),
            AutoSize = false, Location = new Point(20, 17), Size = new Size(390, 28)
        };
        Label description = new()
        {
            Text = "Diktator can transcribe your microphone and the default computer output locally. Computer audio includes anything playing through that output, not just the meeting. Audio is not saved.",
            AutoSize = false, Location = new Point(20, 54), Size = new Size(390, 105)
        };
        Label modelHint = new()
        {
            Text = modelInstalled ? "Notes label you and computer audio separately." : "Install an offline model in Diktator before taking notes.",
            AutoSize = false, Location = new Point(20, 166), Size = new Size(390, 25),
            ForeColor = Color.FromArgb(91, 105, 127)
        };
        Button start = new()
        {
            Text = modelInstalled ? "Start notes" : "Open Diktator",
            Size = new Size(140, 34), Location = new Point(128, 198)
        };
        start.Click += (_, _) => { StartRequested?.Invoke(); Close(); };
        Button dismiss = new()
        {
            Text = "Not now", Size = new Size(120, 34), Location = new Point(278, 198)
        };
        dismiss.Click += (_, _) => Close();
        Controls.AddRange([heading, description, modelHint, start, dismiss]);
        AcceptButton = start;
        CancelButton = dismiss;

        Rectangle area = candidate.Window != 0
            ? Screen.FromHandle(candidate.Window).WorkingArea
            : Screen.FromPoint(Cursor.Position).WorkingArea;
        Location = new Point(area.Right - Width - 20, area.Bottom - Height - 20);
    }
}
