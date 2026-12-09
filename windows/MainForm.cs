using System.Collections.Concurrent;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Windows.Forms;

namespace DiktatorWindows;

internal sealed class MainForm : Form
{
    private const int HotkeyId = 0xD17A;
    private const int WmHotkey = 0x0312;

    private static readonly Color Ink = Color.FromArgb(24, 35, 55);
    private static readonly Color Muted = Color.FromArgb(91, 105, 127);
    private static readonly Color Accent = Color.FromArgb(54, 105, 220);
    private static readonly Color Background = Color.FromArgb(247, 249, 253);

    private readonly SpeechEngine _engine = new();
    private readonly HistoryStore _historyStore = new();
    private readonly ShortcutSettingsStore _shortcutSettings = new();
    private readonly MeetingPromptSettingsStore _meetingPromptSettings = new();
    private readonly ModelDownloader _downloader = new();
    private readonly List<TranscriptItem> _history = [];
    private readonly ConcurrentQueue<SpeechResult> _pendingResults = new();
    private readonly List<string> _sessionFinals = [];
    private readonly ConcurrentQueue<(string Source, SpeechResult Result)> _pendingMeetingResults = new();
    private readonly List<(DateTimeOffset At, string Source, string Text)> _meetingLines = [];
    private readonly HashSet<string> _meetingLanguages = [];

    private readonly ComboBox _modelPicker = new();
    private readonly Label _modelState = new();
    private readonly Label _status = new();
    private readonly Label _shortcut = new();
    private readonly Button _shortcutSettingsButton = new();
    private readonly Button _downloadButton = new();
    private readonly Button _speakerDownloadButton = new();
    private readonly Button _retryMeetingSaveButton = new();
    private readonly Button _copyMeetingNotesButton = new();
    private readonly Button _noteButton = new();
    private readonly Button _meetingButton = new();
    private readonly Button _dictateButton = new();
    private readonly Button _fileButton = new();
    private readonly Button _stopButton = new();
    private readonly ProgressBar _progress = new();
    private readonly TextBox _liveText = new();
    private readonly TextBox _search = new();
    private readonly ListBox _historyList = new();
    private readonly TextBox _detailText = new();
    private readonly Label _detailMeta = new();
    private readonly Button _copyButton = new();
    private readonly Button _deleteButton = new();
    private readonly CheckBox _meetingPrompts = new();
    private readonly System.Windows.Forms.Timer _meetingTimer = new();
    private readonly HashSet<string> _seenMeetingWindows = [];
    private readonly bool _startHidden;
    private NotifyIcon? _trayIcon;
    private ContextMenuStrip? _trayMenu;
    private Icon? _trayImage;

    private MicrophoneSession? _session;
    private MicrophoneSession? _meetingMic;
    private MicrophoneSession? _meetingSystem;
    private SpeechEngine? _meetingRemoteEngine;
    private MeetingPromptForm? _meetingPrompt;
    private CancellationTokenSource? _downloadCancellation;
    private ModelSpec? _activeDownloadModel;
    private TranscriptItem? _unsavedMeeting;
    private string? _lastSaveError;
    private CancellationTokenSource? _fileCancellation;
    private bool _stoppingSession;
    private bool _stoppingMeeting;
    private bool _fileBusy;
    private bool _hotkeyRegistered;
    private bool _editingShortcut;
    private bool _quitRequested;
    private HotkeyChord _hotkey;
    private bool _dictation;
    private nint _dictationTarget;
    private nint _lastExternalWindow;
    private string _sessionLanguage = "Automatic · not reported";
    private string _partial = "";
    private string _sessionSource = "Voice note";
    private string _meetingSource = "Meeting";
    private SpeechModel _meetingModel = SpeechModel.Nemotron;

    private ModelSpec SelectedModel => (ModelSpec?)_modelPicker.SelectedItem ?? ModelCatalog.Nemotron;

    public MainForm(bool startHidden = false)
    {
        _startHidden = startHidden;
        _hotkey = _shortcutSettings.Load();
        _meetingPrompts.Checked = _meetingPromptSettings.Load();
        Text = "Diktator";
        MinimumSize = new Size(920, 680);
        Size = new Size(1120, 780);
        StartPosition = FormStartPosition.CenterScreen;
        BackColor = Background;
        ForeColor = Ink;
        Font = new Font("Segoe UI", 10);

        BuildInterface();
        ConfigureTray();
        _meetingTimer.Interval = 5000;
        _meetingTimer.Tick += (_, _) => CheckForMeetings();
        Shown += (_, _) => _meetingTimer.Start();
        if (_startHidden) Shown += (_, _) => Hide();
        string? historyError = null;
        try { _history.AddRange(_historyStore.Load()); }
        catch (Exception error) { historyError = error.Message; }
        _modelPicker.Items.AddRange([ModelCatalog.Nemotron, ModelCatalog.Parakeet]);
        _modelPicker.SelectedIndex = 0;
        RefreshHistory();
        RefreshModelState();
        RefreshButtons();
        if (historyError is not null) SetStatus($"Could not open saved history: {historyError}", true);
    }

    private void BuildInterface()
    {
        TableLayoutPanel page = new()
        {
            Dock = DockStyle.Fill,
            BackColor = Background,
            Padding = new Padding(24, 20, 24, 20),
            ColumnCount = 1,
            RowCount = 3
        };
        page.RowStyles.Add(new RowStyle(SizeType.Absolute, 72));
        page.RowStyles.Add(new RowStyle(SizeType.Absolute, 258));
        page.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        Controls.Add(page);

        Panel header = new() { Dock = DockStyle.Fill, BackColor = Background };
        Label title = new()
        {
            Text = "Diktator", Font = new Font("Segoe UI", 23, FontStyle.Bold),
            ForeColor = Ink, AutoSize = true, Location = new Point(0, 0)
        };
        Label subtitle = new()
        {
            Text = "Your words stay on this computer", Font = new Font("Segoe UI", 10),
            ForeColor = Muted, AutoSize = true, Location = new Point(3, 43)
        };
        header.Controls.AddRange([title, subtitle]);
        page.Controls.Add(header, 0, 0);

        TableLayoutPanel controlCard = Card();
        controlCard.Padding = new Padding(17, 12, 17, 12);
        controlCard.RowCount = 5;
        controlCard.RowStyles.Add(new RowStyle(SizeType.Absolute, 44));
        controlCard.RowStyles.Add(new RowStyle(SizeType.Absolute, 52));
        controlCard.RowStyles.Add(new RowStyle(SizeType.Absolute, 48));
        controlCard.RowStyles.Add(new RowStyle(SizeType.Absolute, 30));
        controlCard.RowStyles.Add(new RowStyle(SizeType.Absolute, 18));
        page.Controls.Add(controlCard, 0, 1);

        FlowLayoutPanel modelRow = Row();
        Label modelLabel = SmallLabel("MODEL");
        modelLabel.Margin = new Padding(0, 8, 12, 0);
        _modelPicker.DropDownStyle = ComboBoxStyle.DropDownList;
        _modelPicker.Width = 292;
        _modelPicker.Height = 34;
        _modelPicker.Margin = new Padding(0, 2, 12, 0);
        _modelPicker.SelectedIndexChanged += (_, _) => RefreshModelState();
        _modelState.AutoSize = true;
        _modelState.ForeColor = Muted;
        _modelState.Margin = new Padding(0, 9, 14, 0);
        _downloadButton.Text = "Download model";
        _downloadButton.AutoSize = true;
        _downloadButton.Click += async (_, _) => await DownloadModelAsync();
        StyleButton(_downloadButton, false);
        modelRow.Controls.AddRange([modelLabel, _modelPicker, _modelState, _downloadButton]);
        controlCard.Controls.Add(modelRow, 0, 0);

        FlowLayoutPanel actionRow = Row();
        _noteButton.Text = "●  Record note";
        _noteButton.Click += (_, _) => StartRecording(false);
        _meetingButton.Text = "◉  Meeting notes";
        _meetingButton.Click += (_, _) => ShowMeetingPrompt(new MeetingCandidate(0, "Meeting", "Meeting"));
        _dictateButton.Text = "⌨  Dictate";
        _dictateButton.Click += (_, _) => StartRecording(true);
        _fileButton.Text = "↑  Transcribe file";
        _fileButton.Click += async (_, _) => await TranscribeFileAsync();
        _stopButton.Text = "■  Stop";
        _stopButton.Click += async (_, _) =>
        {
            if (_fileBusy) _fileCancellation?.Cancel();
            else if (_meetingMic is not null) await StopMeetingAsync();
            else await StopRecordingAsync();
        };
        foreach (Button button in new[] { _noteButton, _meetingButton, _dictateButton, _fileButton, _stopButton })
        {
            button.Height = 36;
            button.Margin = new Padding(0, 4, 10, 0);
            StyleButton(button, button == _noteButton);
            actionRow.Controls.Add(button);
        }
        controlCard.Controls.Add(actionRow, 0, 1);

        FlowLayoutPanel statusRow = Row();
        _status.AutoSize = true;
        _status.ForeColor = Muted;
        _status.Text = "Choose a model to begin.";
        _status.Margin = new Padding(0, 7, 18, 0);
        _shortcut.AutoSize = true;
        _shortcut.ForeColor = Muted;
        _shortcut.Text = $"{_hotkey.DisplayName} toggles dictation";
        _shortcut.Margin = new Padding(0, 7, 0, 0);
        _shortcutSettingsButton.Text = "Shortcut settings…";
        _shortcutSettingsButton.AutoSize = true;
        _shortcutSettingsButton.Height = 30;
        _shortcutSettingsButton.Margin = new Padding(12, 1, 0, 0);
        _shortcutSettingsButton.Click += (_, _) => ConfigureShortcut();
        StyleButton(_shortcutSettingsButton, false);
        statusRow.Controls.AddRange([_status, _shortcut, _shortcutSettingsButton]);
        controlCard.Controls.Add(statusRow, 0, 2);

        FlowLayoutPanel meetingOptions = Row();
        _meetingPrompts.Text = "Suggest notes when a meeting window appears";
        _meetingPrompts.AutoSize = true;
        _meetingPrompts.Margin = new Padding(0, 5, 15, 0);
        _meetingPrompts.CheckedChanged += (_, _) =>
        {
            try { _meetingPromptSettings.Save(_meetingPrompts.Checked); }
            catch (Exception error) { SetStatus($"Could not save meeting prompt setting: {error.Message}", true); }
            if (!_meetingPrompts.Checked) { _meetingPrompt?.Close(); _seenMeetingWindows.Clear(); }
        };
        _speakerDownloadButton.Text = "Download speaker model · 107 MB";
        _speakerDownloadButton.Height = 27;
        _speakerDownloadButton.Margin = new Padding(0);
        _speakerDownloadButton.Click += async (_, _) => await DownloadModelAsync(ModelCatalog.Diarization);
        StyleButton(_speakerDownloadButton, false);
        _retryMeetingSaveButton.Text = "Retry save";
        _retryMeetingSaveButton.Height = 27;
        _retryMeetingSaveButton.Margin = new Padding(12, 0, 0, 0);
        _retryMeetingSaveButton.Click += (_, _) => RetryMeetingSave();
        StyleButton(_retryMeetingSaveButton, false);
        _copyMeetingNotesButton.Text = "Copy notes";
        _copyMeetingNotesButton.Height = 27;
        _copyMeetingNotesButton.Margin = new Padding(8, 0, 0, 0);
        _copyMeetingNotesButton.Click += (_, _) => CopyUnsavedMeeting();
        StyleButton(_copyMeetingNotesButton, false);
        meetingOptions.Controls.AddRange([
            _meetingPrompts, _speakerDownloadButton, _retryMeetingSaveButton, _copyMeetingNotesButton
        ]);
        controlCard.Controls.Add(meetingOptions, 0, 3);

        _progress.Dock = DockStyle.Fill;
        _progress.Style = ProgressBarStyle.Continuous;
        _progress.Visible = false;
        _progress.Margin = new Padding(0, 8, 0, 0);
        controlCard.Controls.Add(_progress, 0, 4);

        SplitContainer split = new()
        {
            Dock = DockStyle.Fill,
            Orientation = Orientation.Vertical,
            SplitterWidth = 12,
            BackColor = Background,
            Margin = new Padding(0, 14, 0, 0)
        };
        page.Controls.Add(split, 0, 2);
        Shown += (_, _) => split.SplitterDistance = Math.Min(354, Math.Max(240, split.Width / 3));
        BuildHistoryPane(split.Panel1);
        BuildTranscriptionPane(split.Panel2);
    }

    private void ConfigureTray()
    {
        _trayMenu = new ContextMenuStrip();
        _trayMenu.Items.Add("Open Diktator", null, (_, _) => ShowWindow());
        _trayMenu.Items.Add("Quit Diktator", null, (_, _) => { _quitRequested = true; Close(); });
        _trayImage = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
        _trayIcon = new NotifyIcon
        {
            Icon = _trayImage ?? SystemIcons.Application,
            Text = "Diktator · local dictation",
            ContextMenuStrip = _trayMenu,
            Visible = true
        };
        _trayIcon.DoubleClick += (_, _) => ShowWindow();
    }

    private void ShowWindow()
    {
        Show();
        WindowState = FormWindowState.Normal;
        Activate();
    }

    private void BuildHistoryPane(Control parent)
    {
        TableLayoutPanel pane = Card();
        pane.Padding = new Padding(16);
        pane.RowCount = 4;
        pane.RowStyles.Add(new RowStyle(SizeType.Absolute, 32));
        pane.RowStyles.Add(new RowStyle(SizeType.Absolute, 45));
        pane.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        pane.RowStyles.Add(new RowStyle(SizeType.Absolute, 40));
        parent.Controls.Add(pane);

        Label heading = SectionLabel("Saved transcripts");
        pane.Controls.Add(heading, 0, 0);
        _search.Dock = DockStyle.Fill;
        _search.PlaceholderText = "Search transcripts";
        _search.BorderStyle = BorderStyle.FixedSingle;
        _search.TextChanged += (_, _) => RefreshHistory();
        pane.Controls.Add(_search, 0, 1);

        _historyList.Dock = DockStyle.Fill;
        _historyList.BorderStyle = BorderStyle.None;
        _historyList.IntegralHeight = false;
        _historyList.Font = new Font("Segoe UI", 10);
        _historyList.SelectedIndexChanged += (_, _) => ShowSelectedHistory();
        pane.Controls.Add(_historyList, 0, 2);

        FlowLayoutPanel actions = Row();
        _copyButton.Text = "Copy";
        _copyButton.Click += (_, _) => CopySelected();
        _deleteButton.Text = "Delete";
        _deleteButton.Click += (_, _) => DeleteSelected();
        foreach (Button button in new[] { _copyButton, _deleteButton })
        {
            button.Height = 30;
            button.Width = 82;
            button.Margin = new Padding(0, 2, 8, 0);
            StyleButton(button, false);
            actions.Controls.Add(button);
        }
        pane.Controls.Add(actions, 0, 3);
    }

    private void BuildTranscriptionPane(Control parent)
    {
        TableLayoutPanel pane = Card();
        pane.Padding = new Padding(17);
        pane.RowCount = 6;
        pane.RowStyles.Add(new RowStyle(SizeType.Absolute, 30));
        pane.RowStyles.Add(new RowStyle(SizeType.Absolute, 155));
        pane.RowStyles.Add(new RowStyle(SizeType.Absolute, 20));
        pane.RowStyles.Add(new RowStyle(SizeType.Absolute, 30));
        pane.RowStyles.Add(new RowStyle(SizeType.Absolute, 25));
        pane.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        parent.Controls.Add(pane);

        pane.Controls.Add(SectionLabel("Current transcription"), 0, 0);
        _liveText.Dock = DockStyle.Fill;
        _liveText.Multiline = true;
        _liveText.ReadOnly = true;
        _liveText.ScrollBars = ScrollBars.Vertical;
        _liveText.BackColor = Color.FromArgb(251, 252, 255);
        _liveText.BorderStyle = BorderStyle.FixedSingle;
        _liveText.Font = new Font("Segoe UI", 11);
        pane.Controls.Add(_liveText, 0, 1);

        Panel spacer = new() { Dock = DockStyle.Fill };
        pane.Controls.Add(spacer, 0, 2);
        pane.Controls.Add(SectionLabel("Selected transcript"), 0, 3);
        _detailMeta.Dock = DockStyle.Fill;
        _detailMeta.ForeColor = Muted;
        _detailMeta.Text = "Select a transcript from the list.";
        pane.Controls.Add(_detailMeta, 0, 4);
        _detailText.Dock = DockStyle.Fill;
        _detailText.Multiline = true;
        _detailText.ReadOnly = true;
        _detailText.ScrollBars = ScrollBars.Vertical;
        _detailText.BorderStyle = BorderStyle.None;
        _detailText.Font = new Font("Segoe UI", 10.5f);
        pane.Controls.Add(_detailText, 0, 5);
    }

    private static TableLayoutPanel Card() => new()
    {
        Dock = DockStyle.Fill,
        BackColor = Color.White,
        ColumnCount = 1,
        Margin = new Padding(0),
        CellBorderStyle = TableLayoutPanelCellBorderStyle.None
    };

    private static FlowLayoutPanel Row() => new()
    {
        Dock = DockStyle.Fill,
        FlowDirection = FlowDirection.LeftToRight,
        WrapContents = false,
        BackColor = Color.White
    };

    private static Label SmallLabel(string text) => new()
    {
        Text = text,
        Font = new Font("Segoe UI", 9, FontStyle.Bold),
        ForeColor = Muted,
        AutoSize = true
    };

    private static Label SectionLabel(string text) => new()
    {
        Text = text,
        Font = new Font("Segoe UI", 11, FontStyle.Bold),
        ForeColor = Ink,
        Dock = DockStyle.Fill
    };

    private static void StyleButton(Button button, bool primary)
    {
        button.FlatStyle = FlatStyle.Flat;
        button.FlatAppearance.BorderSize = primary ? 0 : 1;
        button.FlatAppearance.BorderColor = Color.FromArgb(207, 216, 232);
        button.BackColor = primary ? Accent : Color.White;
        button.ForeColor = primary ? Color.White : Ink;
        button.Font = new Font("Segoe UI", 9.5f, FontStyle.Bold);
        button.Cursor = Cursors.Hand;
        button.AutoSize = button.Width == 75;
    }

    private void SetStatus(string text, bool error = false)
    {
        _status.Text = text;
        _status.ForeColor = error ? Color.FromArgb(174, 53, 56) : Muted;
    }

    private void RefreshModelState(bool updateStatus = true)
    {
        ModelSpec model = SelectedModel;
        _modelState.Text = model.IsInstalled ? "●  Installed" : $"○  {model.Bytes / 1_000_000} MB";
        _modelState.ForeColor = model.IsInstalled ? Color.FromArgb(31, 137, 92) : Muted;
        _downloadButton.Visible = !model.IsInstalled ||
            (_downloadCancellation is not null && _activeDownloadModel == model);
        _downloadButton.Text = _downloadCancellation is not null && _activeDownloadModel == model
            ? "Cancel download" : "Download model";
        _speakerDownloadButton.Text = ModelCatalog.Diarization.IsInstalled ? "Speaker labels ready" :
            _downloadCancellation is not null && _activeDownloadModel == ModelCatalog.Diarization
                ? "Cancel speaker download" : "Download speaker model · 107 MB";
        if (updateStatus && _session is null && _meetingMic is null && _unsavedMeeting is null &&
            !_fileBusy && _downloadCancellation is null)
            SetStatus(model.IsInstalled ? "Ready · automatic language detection" : "Download this model once to use it offline.");
        RefreshButtons();
    }

    private void RefreshButtons()
    {
        bool busy = _session is not null || _meetingMic is not null || _unsavedMeeting is not null ||
                    _fileBusy || _downloadCancellation is not null;
        bool ready = SelectedModel.IsInstalled;
        _modelPicker.Enabled = !busy;
        _downloadButton.Enabled = _session is null && _meetingMic is null && _unsavedMeeting is null && !_fileBusy &&
            (_downloadCancellation is null || _activeDownloadModel == SelectedModel);
        _noteButton.Enabled = !busy && ready;
        _meetingButton.Enabled = !busy;
        _speakerDownloadButton.Enabled = !ModelCatalog.Diarization.IsInstalled &&
            (_downloadCancellation is null || _activeDownloadModel == ModelCatalog.Diarization) &&
            _session is null && _meetingMic is null && _unsavedMeeting is null && !_fileBusy;
        _retryMeetingSaveButton.Visible = _unsavedMeeting is not null;
        _copyMeetingNotesButton.Visible = _unsavedMeeting is not null;
        _dictateButton.Enabled = !busy && ready;
        _fileButton.Enabled = !busy && ready;
        _shortcutSettingsButton.Enabled = !busy;
        _stopButton.Enabled = (_session is not null && !_stoppingSession) ||
                              (_meetingMic is not null && !_stoppingMeeting) || _fileBusy;
        _stopButton.Text = _fileBusy ? "■  Cancel file" : "■  Stop";
        _copyButton.Enabled = _historyList.SelectedItem is HistoryRow;
        _deleteButton.Enabled = _historyList.SelectedItem is HistoryRow;
    }

    private Task DownloadModelAsync() => DownloadModelAsync(SelectedModel);

    private async Task DownloadModelAsync(ModelSpec model)
    {
        if (_session is not null || _meetingMic is not null || _unsavedMeeting is not null || _fileBusy) return;
        if (_downloadCancellation is not null)
        {
            if (_activeDownloadModel == model) _downloadCancellation.Cancel();
            return;
        }
        _downloadCancellation = new CancellationTokenSource();
        _activeDownloadModel = model;
        CancellationToken token = _downloadCancellation.Token;
        _progress.Value = 0;
        _progress.Visible = true;
        RefreshModelState();
        SetStatus($"Downloading {model.Kind} from Hugging Face…");
        try
        {
            IProgress<double> progress = new Progress<double>(value =>
            {
                if (IsDisposed) return;
                _progress.Value = Math.Clamp((int)(value * 100), 0, 100);
                SetStatus($"Downloading {model.Kind}: {_progress.Value}%");
            });
            await _downloader.DownloadAsync(model, progress, token);
            SetStatus($"{model.Kind} installed and verified. Ready offline.");
        }
        catch (OperationCanceledException) { SetStatus("Model download canceled."); }
        catch (Exception error) { SetStatus($"Download failed: {error.Message}", true); }
        finally
        {
            _downloadCancellation.Dispose();
            _downloadCancellation = null;
            _activeDownloadModel = null;
            _progress.Visible = false;
            RefreshModelState(updateStatus: false);
        }
    }

    private void CheckForMeetings()
    {
        if (!_meetingPrompts.Checked) return;
        IReadOnlyList<MeetingCandidate> candidates;
        try { candidates = MeetingDetector.FindCandidates(); }
        catch { return; }
        _seenMeetingWindows.IntersectWith(candidates.Select(MeetingKey));
        if (_meetingPrompt is not null || _session is not null || _meetingMic is not null ||
            _unsavedMeeting is not null ||
            _fileBusy || _downloadCancellation is not null) return;
        MeetingCandidate? first = candidates.FirstOrDefault(candidate => !_seenMeetingWindows.Contains(MeetingKey(candidate)));
        if (first is null) return;
        foreach (MeetingCandidate candidate in candidates) _seenMeetingWindows.Add(MeetingKey(candidate));
        ShowMeetingPrompt(first);
    }

    private static string MeetingKey(MeetingCandidate candidate) =>
        $"{candidate.Window}:{candidate.Title.Trim().ToLowerInvariant()}";

    private void ShowMeetingPrompt(MeetingCandidate candidate)
    {
        if (_meetingPrompt is not null)
        {
            _meetingPrompt.Activate();
            return;
        }
        if (_session is not null || _meetingMic is not null || _unsavedMeeting is not null ||
            _fileBusy || _downloadCancellation is not null) return;
        MeetingPromptForm prompt = new(candidate, SelectedModel.IsInstalled);
        _meetingPrompt = prompt;
        prompt.FormClosed += (_, _) => { if (_meetingPrompt == prompt) _meetingPrompt = null; };
        prompt.StartRequested += () =>
        {
            if (!SelectedModel.IsInstalled)
            {
                ShowWindow();
                RefreshModelState();
                return;
            }
            StartMeetingNotes(candidate.App);
        };
        prompt.Show();
        prompt.Activate();
    }

    private void StartMeetingNotes(string app)
    {
        if (_session is not null || _meetingMic is not null || _unsavedMeeting is not null ||
            _fileBusy || _downloadCancellation is not null) return;
        ModelSpec model = SelectedModel;
        if (!model.IsInstalled) { ShowWindow(); RefreshModelState(); return; }
        _meetingLines.Clear();
        while (_pendingMeetingResults.TryDequeue(out _)) { }
        _meetingLanguages.Clear();
        _meetingModel = model.Kind;
        _meetingSource = app == "Meeting" ? "Meeting" : $"Meeting · {app}";
        _liveText.Clear();
        MicrophoneSession? mic = null;
        MicrophoneSession? system = null;
        SpeechEngine? remoteEngine = null;
        try
        {
            remoteEngine = new SpeechEngine();
            mic = new MicrophoneSession(_engine, model, result => OnMeetingResult("You", result),
                useStreaming: false);
            system = new MicrophoneSession(remoteEngine, model,
                result => OnMeetingResult("Computer audio", result), loopback: true,
                useStreaming: model.Streams, speakerTags: ModelCatalog.Diarization.IsInstalled);
            _meetingMic = mic;
            _meetingSystem = system;
            _meetingRemoteEngine = remoteEngine;
            mic.Start();
            system.Start();
            _ = ObserveMeetingSourceAsync(mic);
            _ = ObserveMeetingSourceAsync(system);
            SetStatus("Meeting notes · microphone and computer audio · press Stop to save");
        }
        catch (Exception error)
        {
            _meetingMic = mic;
            _meetingSystem = system;
            _meetingRemoteEngine = remoteEngine;
            _stoppingMeeting = true;
            _ = CleanUpFailedMeetingStartAsync(mic, system, remoteEngine, error);
        }
        RefreshButtons();
    }

    private async Task CleanUpFailedMeetingStartAsync(MicrophoneSession? mic,
        MicrophoneSession? system, SpeechEngine? remoteEngine, Exception originalError)
    {
        try
        {
            if (mic is not null) { try { await mic.DisposeAsync(); } catch { } }
            if (system is not null) { try { await system.DisposeAsync(); } catch { } }
        }
        finally
        {
            remoteEngine?.Dispose();
            _meetingMic = null;
            _meetingSystem = null;
            _meetingRemoteEngine = null;
            _stoppingMeeting = false;
            SetStatus($"Could not start meeting notes: {originalError.Message}", true);
            RefreshButtons();
        }
    }

    private async Task ObserveMeetingSourceAsync(MicrophoneSession session)
    {
        Exception? failure = null;
        try { await session.Completion; }
        catch (Exception error) { failure = error; }
        if (!IsDisposed && IsHandleCreated)
            BeginInvoke(() =>
            {
                if (_meetingMic is not null && !_stoppingMeeting) _ = StopMeetingAsync(failure);
            });
    }

    private void OnMeetingResult(string source, SpeechResult result)
    {
        if (!result.Final) return;
        _pendingMeetingResults.Enqueue((source, result));
        if (!IsDisposed && IsHandleCreated) BeginInvoke(DrainMeetingResults);
    }

    private void DrainMeetingResults()
    {
        while (_pendingMeetingResults.TryDequeue(out var entry))
        {
            SpeechResult result = entry.Result;
            if (!string.IsNullOrWhiteSpace(result.Language) && result.Language != "Automatic · not reported")
                _meetingLanguages.Add(result.Language);
            if (!result.Final || string.IsNullOrWhiteSpace(result.Text)) continue;
            DateTimeOffset at = DateTimeOffset.Now;
            if (entry.Source == "Computer audio" && result.SpeakerTurns is { Count: > 0 })
            {
                foreach (SpeakerTurn turn in result.SpeakerTurns)
                {
                    string source = turn.Speaker > 0
                        ? _meetingModel == SpeechModel.Nemotron
                            ? $"Computer audio · Speaker {turn.Speaker}"
                            : $"Computer audio · Speaker {turn.Speaker} (segment)"
                        : "Computer audio";
                    if (!string.IsNullOrWhiteSpace(turn.Text))
                        _meetingLines.Add((at, source, turn.Text.Trim()));
                }
            }
            else _meetingLines.Add((at, entry.Source, result.Text.Trim()));
        }
        _liveText.Text = FormatMeetingLines();
        _liveText.SelectionStart = _liveText.TextLength;
        _liveText.ScrollToCaret();
    }

    private string FormatMeetingLines() => string.Join(Environment.NewLine,
        _meetingLines.OrderBy(line => line.At).Select(line =>
            $"[{line.At.LocalDateTime:HH:mm:ss}] {line.Source}: {line.Text}"));

    private async Task StopMeetingAsync(Exception? failure = null)
    {
        if (_meetingMic is null || _meetingSystem is null || _stoppingMeeting) return;
        MicrophoneSession mic = _meetingMic;
        MicrophoneSession system = _meetingSystem;
        _stoppingMeeting = true;
        RefreshButtons();
        SetStatus("Finishing meeting transcription…");
        try { await Task.WhenAll(mic.DisposeAsync().AsTask(), system.DisposeAsync().AsTask()); }
        catch (Exception error) { failure ??= error; }
        DrainMeetingResults();
        _meetingRemoteEngine?.Dispose();
        _meetingRemoteEngine = null;
        _meetingMic = null;
        _meetingSystem = null;
        _stoppingMeeting = false;
        string text = FormatMeetingLines();
        string language = _meetingLanguages.Count > 1 ? "Mixed languages" :
            _meetingLanguages.FirstOrDefault() ?? "Automatic · not reported";
        TranscriptItem? item = text.Length == 0 ? null : new TranscriptItem(
            Guid.NewGuid(), DateTimeOffset.Now, _meetingModel, language, _meetingSource, text);
        bool saved = item is null || SaveTranscript(item);
        if (!saved && item is not null)
        {
            _unsavedMeeting = item;
            _liveText.Text = item.Text;
            ShowWindow();
            SetStatus("Meeting notes not saved. Retry save or Copy notes.", true);
            MessageBox.Show(this,
                $"Meeting notes could not be saved: {_lastSaveError}\n\nThe transcript is still visible. Retry save or Copy notes before quitting.",
                "Diktator · unsaved meeting notes", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
        else if (failure is not null) SetStatus($"Meeting notes stopped: {failure.Message}", true);
        else if (!system.HasCapturedAudio)
            SetStatus("No computer audio was captured. Check the meeting app's output device. Any recognized notes were kept.", true);
        else SetStatus(text.Length != 0 ? "Meeting notes saved on this computer." : "No speech was detected.");
        RefreshButtons();
    }

    private void StartRecording(bool dictate)
    {
        if (_session is not null || _meetingMic is not null || _unsavedMeeting is not null ||
            _fileBusy || _downloadCancellation is not null) return;
        ModelSpec model = SelectedModel;
        if (!model.IsInstalled) { RefreshModelState(); return; }
        _dictation = dictate;
        _sessionSource = dictate ? "Dictation" : "Voice note";
        _dictationTarget = dictate ? CurrentExternalWindow() : 0;
        if (dictate && _dictationTarget == 0)
        {
            SetStatus($"Open the target app, then press {_hotkey.DisplayName} to start dictation.", true);
            return;
        }
        _sessionFinals.Clear();
        _sessionLanguage = "Automatic · not reported";
        _partial = "";
        _liveText.Clear();
        MicrophoneSession? started = null;
        try
        {
            started = new MicrophoneSession(_engine, model, OnSpeechResult);
            _session = started;
            started.Start();
            _ = ObserveSessionAsync(started);
            SetStatus(dictate ? $"Dictating · press {_hotkey.DisplayName} to stop" : "Recording note · press Stop when finished");
        }
        catch (Exception error)
        {
            _session = null;
            if (started is not null) _ = CleanUpFailedStartAsync(started);
            SetStatus($"Microphone failed: {error.Message}", true);
        }
        RefreshButtons();
    }

    private static async Task CleanUpFailedStartAsync(MicrophoneSession session)
    {
        try { await session.DisposeAsync(); }
        catch { /* The original microphone error is shown to the user. */ }
    }

    private async Task ObserveSessionAsync(MicrophoneSession session)
    {
        try { await session.Completion; }
        catch (Exception error)
        {
            if (!IsDisposed && IsHandleCreated)
                BeginInvoke(() => { if (_session == session && !_stoppingSession) _ = StopRecordingAsync(error); });
            return;
        }
        if (!IsDisposed && IsHandleCreated)
            BeginInvoke(() => { if (_session == session && !_stoppingSession) _ = StopRecordingAsync(); });
    }

    private void OnSpeechResult(SpeechResult result)
    {
        _pendingResults.Enqueue(result);
        if (!IsDisposed && IsHandleCreated) BeginInvoke(DrainResults);
    }

    private void DrainResults()
    {
        while (_pendingResults.TryDequeue(out SpeechResult? result))
        {
            if (!string.IsNullOrWhiteSpace(result.Language) && result.Language != "Automatic · not reported")
                _sessionLanguage = result.Language;
            if (string.IsNullOrWhiteSpace(result.Text)) continue;
            if (result.Final)
            {
                string text = result.Text.Trim();
                _sessionFinals.Add(text);
                _partial = "";
                if (_dictation && _dictationTarget != 0)
                {
                    try { TextInjector.Insert(text + " ", _dictationTarget); }
                    catch (Exception error) { SetStatus($"Could not type into target app: {error.Message}", true); }
                }
            }
            else _partial = result.Text.Trim();
        }
        string full = string.Join(" ", _sessionFinals);
        _liveText.Text = string.IsNullOrEmpty(_partial) ? full : string.IsNullOrEmpty(full) ? _partial : full + " " + _partial;
        _liveText.SelectionStart = _liveText.TextLength;
        _liveText.ScrollToCaret();
    }

    private async Task StopRecordingAsync(Exception? failure = null)
    {
        if (_session is null || _stoppingSession) return;
        MicrophoneSession session = _session;
        _stoppingSession = true;
        RefreshButtons();
        SetStatus("Finishing transcription…");
        try { await session.StopAsync(); }
        catch (Exception error) { failure ??= error; }
        try { await session.DisposeAsync(); }
        catch (Exception error) { failure ??= error; }
        DrainResults();
        _session = null;
        _stoppingSession = false;
        _dictationTarget = 0;
        _partial = "";
        string text = string.Join(" ", _sessionFinals).Trim();
        bool saved = text.Length == 0 || SaveTranscript(text, _sessionLanguage, _sessionSource, SelectedModel.Kind);
        if (failure is not null) SetStatus($"Recording stopped: {failure.Message}", true);
        else if (saved) SetStatus(text.Length != 0 ? "Transcript saved on this computer." : "No speech was detected.");
        RefreshButtons();
    }

    private async Task TranscribeFileAsync()
    {
        if (_session is not null || _meetingMic is not null || _unsavedMeeting is not null ||
            _fileBusy || _downloadCancellation is not null) return;
        using OpenFileDialog picker = new()
        {
            Title = "Choose audio to transcribe",
            Filter = "Audio files|*.wav;*.mp3;*.m4a;*.wma;*.aiff;*.flac|All files|*.*"
        };
        if (picker.ShowDialog(this) != DialogResult.OK) return;
        ModelSpec model = SelectedModel;
        string path = picker.FileName;
        _fileBusy = true;
        _fileCancellation = new CancellationTokenSource();
        CancellationToken token = _fileCancellation.Token;
        _progress.Value = 0;
        _progress.Visible = true;
        _liveText.Clear();
        RefreshButtons();
        SetStatus($"Transcribing {Path.GetFileName(path)}…");
        List<SpeechResult> results = [];
        try
        {
            IProgress<double> progress = new Progress<double>(value =>
            {
                if (IsDisposed) return;
                _progress.Value = Math.Clamp((int)(value * 100), 0, 100);
            });
            await Task.Run(() => new FileTranscriber(_engine).Transcribe(path, model,
                result => results.Add(result), value => progress.Report(value), token), token);
            string text = string.Join(" ", results.Where(r => r.Final && !string.IsNullOrWhiteSpace(r.Text)).Select(r => r.Text.Trim()));
            string language = results.Select(r => r.Language).LastOrDefault(value =>
                !string.IsNullOrWhiteSpace(value) && value != "Automatic · not reported") ?? "Automatic · not reported";
            _liveText.Text = text;
            bool saved = text.Length == 0 || SaveTranscript(text, language, Path.GetFileName(path), model.Kind);
            if (saved) SetStatus(text.Length != 0 ? "File transcript saved on this computer." : "No speech was detected in this file.");
        }
        catch (OperationCanceledException) { SetStatus("File transcription canceled."); }
        catch (Exception error) { SetStatus($"File transcription failed: {error.Message}", true); }
        finally
        {
            _fileCancellation.Dispose();
            _fileCancellation = null;
            _fileBusy = false;
            _progress.Visible = false;
            RefreshButtons();
        }
    }

    private bool SaveTranscript(string text, string language, string source, SpeechModel model)
    {
        return SaveTranscript(new TranscriptItem(Guid.NewGuid(), DateTimeOffset.Now, model, language, source, text));
    }

    private bool SaveTranscript(TranscriptItem item)
    {
        _lastSaveError = null;
        _history.Insert(0, item);
        try { _historyStore.Save(_history); }
        catch (Exception error)
        {
            _history.Remove(item);
            _lastSaveError = error.Message;
            SetStatus($"Could not save transcript: {error.Message}", true);
            return false;
        }
        RefreshHistory(item.Id);
        return true;
    }

    private bool RetryMeetingSave()
    {
        if (_unsavedMeeting is not TranscriptItem item) return true;
        if (!SaveTranscript(item))
        {
            SetStatus("Meeting notes not saved. Retry save or Copy notes.", true);
            return false;
        }
        _unsavedMeeting = null;
        SetStatus("Meeting notes saved on this computer.");
        RefreshButtons();
        return true;
    }

    private void CopyUnsavedMeeting()
    {
        if (_unsavedMeeting is not TranscriptItem item) return;
        try
        {
            Clipboard.SetText(item.Text);
            SetStatus("Unsaved meeting notes copied. Retry save to add them to history.");
        }
        catch (Exception error) { SetStatus($"Could not copy meeting notes: {error.Message}", true); }
    }

    private void RefreshHistory(Guid? selectId = null)
    {
        if (selectId is null && _historyList.SelectedItem is HistoryRow selected) selectId = selected.Item.Id;
        string filter = _search.Text.Trim();
        _historyList.BeginUpdate();
        _historyList.Items.Clear();
        foreach (TranscriptItem item in _history.OrderByDescending(item => item.CreatedAt))
        {
            if (filter.Length != 0 && !item.Text.Contains(filter, StringComparison.OrdinalIgnoreCase) &&
                !item.Source.Contains(filter, StringComparison.OrdinalIgnoreCase)) continue;
            _historyList.Items.Add(new HistoryRow(item));
        }
        _historyList.EndUpdate();
        if (selectId is Guid id)
        {
            for (int i = 0; i < _historyList.Items.Count; i++)
            {
                if (((HistoryRow)_historyList.Items[i]!).Item.Id != id) continue;
                _historyList.SelectedIndex = i;
                break;
            }
        }
        if (_historyList.SelectedIndex < 0 && _historyList.Items.Count != 0) _historyList.SelectedIndex = 0;
        ShowSelectedHistory();
    }

    private void ShowSelectedHistory()
    {
        if (_historyList.SelectedItem is HistoryRow row)
        {
            TranscriptItem item = row.Item;
            _detailMeta.Text = $"{item.CreatedAt.LocalDateTime:g} · {item.Model} · {item.Language} · {item.Source}";
            _detailText.Text = item.Text;
        }
        else
        {
            _detailMeta.Text = "Select a transcript from the list.";
            _detailText.Clear();
        }
        RefreshButtons();
    }

    private void CopySelected()
    {
        if (_historyList.SelectedItem is not HistoryRow row) return;
        try { Clipboard.SetText(row.Item.Text); SetStatus("Transcript copied."); }
        catch (Exception error) { SetStatus($"Copy failed: {error.Message}", true); }
    }

    private void DeleteSelected()
    {
        if (_historyList.SelectedItem is not HistoryRow row) return;
        if (MessageBox.Show(this, "Delete this saved transcript?", "Diktator",
            MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
        int index = _history.FindIndex(item => item.Id == row.Item.Id);
        if (index < 0) return;
        _history.RemoveAt(index);
        try { _historyStore.Save(_history); RefreshHistory(); SetStatus("Transcript deleted."); }
        catch (Exception error)
        {
            _history.Insert(index, row.Item);
            SetStatus($"Could not delete transcript: {error.Message}", true);
        }
    }

    private bool RegisterShortcut(HotkeyChord chord)
    {
        _hotkeyRegistered = IsHandleCreated && RegisterHotKey(
            Handle, HotkeyId, chord.Modifiers | HotkeyChord.NoRepeat, chord.VirtualKey);
        _shortcut.Text = _hotkeyRegistered
            ? $"{chord.DisplayName} toggles dictation"
            : $"{chord.DisplayName} unavailable · choose another shortcut";
        return _hotkeyRegistered;
    }

    private void ConfigureShortcut()
    {
        if (_session is not null || _meetingMic is not null || _unsavedMeeting is not null ||
            _fileBusy || _downloadCancellation is not null) return;
        HotkeyChord previous = _hotkey;
        bool previousSignIn;
        try { previousSignIn = LaunchAtSignIn.IsEnabled(); }
        catch (Exception error) { SetStatus($"Could not read sign-in settings: {error.Message}", true); return; }

        // A registered global hotkey would intercept the same keys while the
        // settings window is trying to capture them.
        if (_hotkeyRegistered) UnregisterHotKey(Handle, HotkeyId);
        _hotkeyRegistered = false;
        _editingShortcut = true;
        try
        {
            using ShortcutSettingsDialog dialog = new(previous, previousSignIn);
            if (dialog.ShowDialog(this) != DialogResult.OK) return;

            HotkeyChord requested = dialog.Shortcut;
            if (!RegisterShortcut(requested))
            {
                SetStatus($"{requested.DisplayName} is already in use. Your previous shortcut is unchanged.", true);
                return;
            }

            try
            {
                _shortcutSettings.Save(requested);
                LaunchAtSignIn.SetEnabled(dialog.StartAtSignIn);
                _hotkey = requested;
                SetStatus($"Shortcut set to {requested.DisplayName}.");
            }
            catch (Exception error)
            {
                UnregisterHotKey(Handle, HotkeyId);
                _hotkeyRegistered = false;
                try { _shortcutSettings.Save(previous); } catch { }
                try { LaunchAtSignIn.SetEnabled(previousSignIn); } catch { }
                SetStatus($"Could not save settings: {error.Message}", true);
            }
        }
        finally
        {
            _editingShortcut = false;
            if (!_hotkeyRegistered) RegisterShortcut(previous);
        }
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        RegisterShortcut(_hotkey);
    }

    protected override void OnHandleDestroyed(EventArgs e)
    {
        if (_hotkeyRegistered) UnregisterHotKey(Handle, HotkeyId);
        _hotkeyRegistered = false;
        base.OnHandleDestroyed(e);
    }

    protected override void OnDeactivate(EventArgs e)
    {
        base.OnDeactivate(e);
        nint foreground = GetForegroundWindow();
        if (IsExternalWindow(foreground)) _lastExternalWindow = foreground;
    }

    protected override void WndProc(ref Message message)
    {
        if (ApplicationWindowSignal.OpenMessage != 0 && message.Msg == ApplicationWindowSignal.OpenMessage)
        {
            ShowWindow();
            return;
        }
        if (message.Msg == WmHotkey && message.WParam == HotkeyId)
        {
            if (_editingShortcut) return;
            if (_unsavedMeeting is not null) { ShowWindow(); SetStatus("Save or copy the unsaved meeting notes first.", true); return; }
            if (_meetingMic is not null) return;
            if (_session is not null) _ = StopRecordingAsync();
            else
            {
                nint foreground = GetForegroundWindow();
                if (IsExternalWindow(foreground)) _lastExternalWindow = foreground;
                StartRecording(true);
            }
            return;
        }
        base.WndProc(ref message);
    }

    private nint CurrentExternalWindow()
    {
        nint foreground = GetForegroundWindow();
        if (IsExternalWindow(foreground)) return foreground;
        return IsExternalWindow(_lastExternalWindow) ? _lastExternalWindow : 0;
    }

    private static bool IsExternalWindow(nint window)
    {
        if (window == 0) return false;
        GetWindowThreadProcessId(window, out uint processId);
        return processId != 0 && processId != (uint)Environment.ProcessId;
    }

    protected override void OnResize(EventArgs e)
    {
        base.OnResize(e);
        if (WindowState == FormWindowState.Minimized && _trayIcon?.Visible == true) Hide();
    }

    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        if (_unsavedMeeting is not null)
        {
            if (!_quitRequested && e.CloseReason == CloseReason.UserClosing)
            {
                e.Cancel = true;
                ShowWindow();
                SetStatus("Meeting notes not saved. Retry save or Copy notes before closing.", true);
                return;
            }
            if (!RetryMeetingSave())
            {
                DialogResult discard = MessageBox.Show(this,
                    "Meeting notes could not be saved and will be lost if Diktator quits.\n\n" +
                    "Choose No to keep the notes open, then Retry save or Copy notes. Quit and discard them?",
                    "Diktator · unsaved meeting notes", MessageBoxButtons.YesNo,
                    MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2);
                if (discard != DialogResult.Yes)
                {
                    e.Cancel = true;
                    _quitRequested = false;
                    ShowWindow();
                    SetStatus("Meeting notes not saved. Retry save or Copy notes.", true);
                    return;
                }
            }
        }
        if (!_quitRequested && e.CloseReason == CloseReason.UserClosing)
        {
            e.Cancel = true;
            Hide();
            return;
        }
        if (e.CloseReason != CloseReason.WindowsShutDown &&
            (_session is not null || _meetingMic is not null || _downloadCancellation is not null || _fileBusy))
        {
            e.Cancel = true;
            _quitRequested = false;
            ShowWindow();
            SetStatus("Finish the active task before closing Diktator.");
            return;
        }
        base.OnFormClosing(e);
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            _meetingTimer.Stop();
            _meetingTimer.Dispose();
            _meetingPrompt?.Close();
            _downloadCancellation?.Cancel();
            _fileCancellation?.Cancel();
            _engine.Dispose();
            if (_trayIcon is not null) { _trayIcon.Visible = false; _trayIcon.Dispose(); }
            _trayMenu?.Dispose();
            _trayImage?.Dispose();
        }
        base.Dispose(disposing);
    }

    private sealed record HistoryRow(TranscriptItem Item)
    {
        public override string ToString()
        {
            string summary = Item.Text.Replace('\r', ' ').Replace('\n', ' ').Trim();
            if (summary.Length > 54) summary = summary[..51] + "…";
            return $"{Item.CreatedAt.LocalDateTime:MMM d, HH:mm}  ·  {summary}";
        }
    }

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool RegisterHotKey(nint window, int id, uint modifiers, uint key);
    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool UnregisterHotKey(nint window, int id);
    [DllImport("user32.dll")]
    private static extern nint GetForegroundWindow();
    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(nint window, out uint processId);
}
