using System.Runtime.InteropServices;

namespace DiktatorWindows;

internal sealed record SpeakerTurn(int Speaker, string Text);
internal sealed record SpeechResult(string Text, string Language, bool Final,
    IReadOnlyList<SpeakerTurn>? SpeakerTurns = null);

internal static class LanguageDetector
{
    public static string Normalize(string? nativeCode, string text)
    {
        if (!string.IsNullOrWhiteSpace(nativeCode) && nativeCode != "auto")
        {
            if (nativeCode.StartsWith("bg", StringComparison.OrdinalIgnoreCase)) return "Bulgarian";
            if (nativeCode.StartsWith("en", StringComparison.OrdinalIgnoreCase)) return "English";
            return nativeCode;
        }

        // Parakeet automatically chooses a language internally but does not publish
        // a language tag through this SDK. Do not equate script with language.
        return "Automatic · not reported";
    }
}

internal sealed unsafe class SpeechEngine : IDisposable
{
    private readonly object _gate = new();
    private nint _recognizer;
    private SpeechModel? _loadedModel;
    private bool _loadedDiarization;
    private bool _disposed;

    public SpeechResult Recognize(ModelSpec model, float[] samples, int sampleRate,
        bool speakerTags = false)
    {
        if (samples.Length == 0) return new SpeechResult("", "Automatic", true);
        lock (_gate)
        {
            EnsureModel(model, speakerTags);
            using Utf8String language = new("auto");
            Native.RecognitionOptions options = Native.NewOptions(language.Pointer, interim: false);
            options.SpeakerDiarization = speakerTags ? (byte)1 : (byte)0;
            options.WordTimeOffsets = speakerTags ? (byte)1 : (byte)0;
            nint result = 0;
            fixed (float* audio = samples)
            {
                Native.Check(Native.Recognize(_recognizer, &options, audio, (nuint)samples.Length,
                    sampleRate, &result));
            }
            try { return ReadResult(result, true); }
            finally { if (result != 0) Native.ResultDestroy(result); }
        }
    }

    public StreamSession StartStream(ModelSpec model, bool speakerTags = false)
    {
        if (!model.Streams) throw new InvalidOperationException("Parakeet uses completed utterances.");
        lock (_gate)
        {
            EnsureModel(model, speakerTags);
            using Utf8String language = new("auto");
            Native.RecognitionOptions options = Native.NewOptions(language.Pointer, interim: true);
            options.SpeakerDiarization = speakerTags ? (byte)1 : (byte)0;
            options.WordTimeOffsets = speakerTags ? (byte)1 : (byte)0;
            nint stream = 0;
            Native.Check(Native.StreamStart(_recognizer, &options, &stream));
            return new StreamSession(this, stream);
        }
    }

    private void EnsureModel(ModelSpec model, bool speakerTags)
    {
        ObjectDisposedException.ThrowIf(_disposed, this);
        if (speakerTags && !ModelCatalog.Diarization.IsInstalled)
            throw new FileNotFoundException("Download the speaker model first.", ModelCatalog.Diarization.Path);
        if (_recognizer != 0 && _loadedModel == model.Kind && _loadedDiarization == speakerTags) return;
        if (_recognizer != 0)
        {
            Native.Destroy(_recognizer);
            _recognizer = 0;
            _loadedModel = null;
            _loadedDiarization = false;
        }
        if (!model.IsInstalled) throw new FileNotFoundException("Download the selected model first.", model.Path);

        using Utf8String path = new(model.Path);
        using Utf8String? diarPath = speakerTags ? new Utf8String(ModelCatalog.Diarization.Path) : null;
        Native.BackendConfig backend = new() { Size = (nuint)sizeof(Native.BackendConfig), Gpu = -1 };
        Native.ModelConfig source = new() { Size = (nuint)sizeof(Native.ModelConfig), Path = path.Pointer };
        Native.EndpointingConfig endpointing = new()
        {
            Size = (nuint)sizeof(Native.EndpointingConfig), Enable = model.Streams ? (byte)1 : (byte)0
        };
        Native.DiarConfig diar = new()
        {
            Size = (nuint)sizeof(Native.DiarConfig),
            ModelPath = diarPath?.Pointer ?? 0,
            LeftContextFrames = -1
        };
        Native.RecognizerConfig config = new()
        {
            Size = (nuint)sizeof(Native.RecognizerConfig),
            Backend = (nint)(&backend), Model = (nint)(&source), Endpointing = (nint)(&endpointing),
            Diar = speakerTags ? (nint)(&diar) : 0
        };
        nint created = 0;
        Native.Check(Native.Create(&config, &created));
        _recognizer = created;
        _loadedModel = model.Kind;
        _loadedDiarization = speakerTags;
    }

    private static SpeechResult ReadResult(nint result, bool fallbackFinal)
    {
        if (result == 0 || Native.ResultAlternativeCount(result) == 0)
            return new SpeechResult("", "Automatic", fallbackFinal);
        string text = Marshal.PtrToStringUTF8(Native.ResultTranscript(result, 0)) ?? "";
        string? nativeLanguage = null;
        if (Native.ResultLanguageCount(result, 0) != 0)
            nativeLanguage = Marshal.PtrToStringUTF8(Native.ResultLanguageCode(result, 0, 0));
        return new SpeechResult(text, LanguageDetector.Normalize(nativeLanguage, text),
            fallbackFinal || Native.ResultIsFinal(result) != 0, ReadSpeakerTurns(result, text));
    }

    private static IReadOnlyList<SpeakerTurn>? ReadSpeakerTurns(nint result, string transcript)
    {
        nuint count = Native.ResultWordCount(result, 0);
        if (count == 0) return null;
        List<(int Speaker, string Word)> words = [];
        for (nuint index = 0; index < count; index++)
        {
            string word = Marshal.PtrToStringUTF8(Native.ResultWordText(result, 0, index)) ?? "";
            if (word.Length != 0) words.Add((Native.ResultWordSpeakerTag(result, 0, index), word));
        }
        if (!words.Any(word => word.Speaker > 0)) return null;
        if (words.All(word => word.Speaker == words[0].Speaker))
            return [new SpeakerTurn(words[0].Speaker, transcript)];

        List<SpeakerTurn> turns = [];
        int currentSpeaker = words[0].Speaker;
        List<string> currentWords = [];
        foreach (var word in words)
        {
            if (word.Speaker != currentSpeaker && currentWords.Count != 0)
            {
                turns.Add(new SpeakerTurn(currentSpeaker, JoinWords(currentWords)));
                currentWords.Clear();
                currentSpeaker = word.Speaker;
            }
            currentWords.Add(word.Word);
        }
        if (currentWords.Count != 0) turns.Add(new SpeakerTurn(currentSpeaker, JoinWords(currentWords)));
        return turns;
    }

    private static string JoinWords(IEnumerable<string> words)
    {
        string text = string.Join(" ", words).Trim();
        foreach (string mark in new[] { ".", ",", "!", "?", ":", ";" })
            text = text.Replace(" " + mark, mark, StringComparison.Ordinal);
        return text;
    }

    public void Dispose()
    {
        lock (_gate)
        {
            if (_disposed) return;
            _disposed = true;
            if (_recognizer != 0) Native.Destroy(_recognizer);
            _recognizer = 0;
        }
    }

    internal sealed class StreamSession : IDisposable
    {
        private readonly SpeechEngine _owner;
        private nint _stream;

        internal StreamSession(SpeechEngine owner, nint stream) { _owner = owner; _stream = stream; }

        public List<SpeechResult> Push(float[] samples, int sampleRate)
        {
            lock (_owner._gate)
            {
                if (_stream == 0) return [];
                fixed (float* audio = samples)
                    Native.Check(Native.StreamPush(_stream, audio, (nuint)samples.Length, sampleRate));
                return Drain();
            }
        }

        public List<SpeechResult> Finish()
        {
            lock (_owner._gate)
            {
                if (_stream == 0) return [];
                try
                {
                    Native.Check(Native.StreamFinish(_stream));
                    return Drain();
                }
                finally
                {
                    Native.StreamClose(_stream);
                    _stream = 0;
                }
            }
        }

        private List<SpeechResult> Drain()
        {
            List<SpeechResult> events = [];
            while (true)
            {
                nint result = 0;
                Native.Check(Native.StreamNext(_stream, &result));
                if (result == 0) break;
                try { events.Add(ReadResult(result, false)); }
                finally { Native.ResultDestroy(result); }
            }
            return events;
        }

        public void Dispose()
        {
            lock (_owner._gate)
            {
                if (_stream != 0) Native.StreamClose(_stream);
                _stream = 0;
            }
        }
    }

    private sealed class Utf8String : IDisposable
    {
        public nint Pointer { get; }
        public Utf8String(string value) => Pointer = Marshal.StringToCoTaskMemUTF8(value);
        public void Dispose() => Marshal.FreeCoTaskMem(Pointer);
    }
}

internal static unsafe class Native
{
    private const string Dll = "nemo_speech_asr_c.dll";

    [StructLayout(LayoutKind.Sequential)] internal struct BackendConfig
    { public nuint Size; public int Gpu; }
    [StructLayout(LayoutKind.Sequential)] internal struct ModelConfig
    { public nuint Size; public nint Path; public nint Name; }
    [StructLayout(LayoutKind.Sequential)] internal struct EndpointingConfig
    { public nuint Size; public byte Enable, VadBased; public int StopHistoryEouMs; }
    [StructLayout(LayoutKind.Sequential)] internal struct DiarConfig
    {
        public nuint Size;
        public nint ModelPath;
        public int ChunkFrames, RightContextFrames, LeftContextFrames;
        public int FifoFrames, SpeakerCacheFrames, UpdatePeriodFrames;
    }
    [StructLayout(LayoutKind.Sequential)] internal struct RecognizerConfig
    {
        public nuint Size;
        public nint Backend, Model, Streaming, Decoder, Vad, Endpointing, Postproc, Diar, Batching, Salm;
    }
    [StructLayout(LayoutKind.Sequential)] internal struct RecognitionOptions
    {
        public nuint Size;
        public nint RequestId, LanguageCode;
        public byte InterimResults, WordTimeOffsets, AutomaticPunctuation, Verbatim, Profanity;
        public int StopHistoryEouMs;
        public nint SpeechContexts;
        public nuint SpeechContextCount;
        public int MaxAlternatives;
        public byte SpeakerDiarization;
        public int MaxSpeakerCount;
    }

    internal static RecognitionOptions NewOptions(nint languageCode, bool interim) => new()
    {
        Size = (nuint)sizeof(RecognitionOptions), LanguageCode = languageCode,
        InterimResults = interim ? (byte)1 : (byte)0, AutomaticPunctuation = 1
    };

    internal static void Check(int status)
    {
        if (status == 0) return;
        throw new InvalidOperationException($"Local speech engine error {status}: " +
            (Marshal.PtrToStringUTF8(LastError()) ?? "Unknown native error"));
    }

    [DllImport(Dll, EntryPoint = "nemo_speech_asr_last_error", CallingConvention = CallingConvention.Cdecl)]
    private static extern nint LastError();
    [DllImport(Dll, EntryPoint = "nemo_speech_asr_create", CallingConvention = CallingConvention.Cdecl)]
    internal static extern int Create(RecognizerConfig* config, nint* result);
    [DllImport(Dll, EntryPoint = "nemo_speech_asr_destroy", CallingConvention = CallingConvention.Cdecl)]
    internal static extern void Destroy(nint recognizer);
    [DllImport(Dll, EntryPoint = "nemo_speech_asr_recognize_f32", CallingConvention = CallingConvention.Cdecl)]
    internal static extern int Recognize(nint recognizer, RecognitionOptions* options, float* samples,
        nuint count, int sampleRate, nint* result);
    [DllImport(Dll, EntryPoint = "nemo_speech_asr_streaming_recognize", CallingConvention = CallingConvention.Cdecl)]
    internal static extern int StreamStart(nint recognizer, RecognitionOptions* options, nint* stream);
    [DllImport(Dll, EntryPoint = "nemo_speech_asr_stream_push_f32", CallingConvention = CallingConvention.Cdecl)]
    internal static extern int StreamPush(nint stream, float* samples, nuint count, int sampleRate);
    [DllImport(Dll, EntryPoint = "nemo_speech_asr_stream_next", CallingConvention = CallingConvention.Cdecl)]
    internal static extern int StreamNext(nint stream, nint* result);
    [DllImport(Dll, EntryPoint = "nemo_speech_asr_stream_finish", CallingConvention = CallingConvention.Cdecl)]
    internal static extern int StreamFinish(nint stream);
    [DllImport(Dll, EntryPoint = "nemo_speech_asr_stream_close", CallingConvention = CallingConvention.Cdecl)]
    internal static extern void StreamClose(nint stream);
    [DllImport(Dll, EntryPoint = "nemo_speech_asr_result_alternative_count", CallingConvention = CallingConvention.Cdecl)]
    internal static extern nuint ResultAlternativeCount(nint result);
    [DllImport(Dll, EntryPoint = "nemo_speech_asr_result_transcript", CallingConvention = CallingConvention.Cdecl)]
    internal static extern nint ResultTranscript(nint result, nuint alternative);
    [DllImport(Dll, EntryPoint = "nemo_speech_asr_result_word_count", CallingConvention = CallingConvention.Cdecl)]
    internal static extern nuint ResultWordCount(nint result, nuint alternative);
    [DllImport(Dll, EntryPoint = "nemo_speech_asr_result_word_text", CallingConvention = CallingConvention.Cdecl)]
    internal static extern nint ResultWordText(nint result, nuint alternative, nuint index);
    [DllImport(Dll, EntryPoint = "nemo_speech_asr_result_word_speaker_tag", CallingConvention = CallingConvention.Cdecl)]
    internal static extern int ResultWordSpeakerTag(nint result, nuint alternative, nuint index);
    [DllImport(Dll, EntryPoint = "nemo_speech_asr_result_is_final", CallingConvention = CallingConvention.Cdecl)]
    internal static extern byte ResultIsFinal(nint result);
    [DllImport(Dll, EntryPoint = "nemo_speech_asr_result_language_count", CallingConvention = CallingConvention.Cdecl)]
    internal static extern nuint ResultLanguageCount(nint result, nuint alternative);
    [DllImport(Dll, EntryPoint = "nemo_speech_asr_result_language_code", CallingConvention = CallingConvention.Cdecl)]
    internal static extern nint ResultLanguageCode(nint result, nuint alternative, nuint index);
    [DllImport(Dll, EntryPoint = "nemo_speech_asr_result_destroy", CallingConvention = CallingConvention.Cdecl)]
    internal static extern void ResultDestroy(nint result);
}
