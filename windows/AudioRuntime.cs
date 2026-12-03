using System.Threading.Channels;
using NAudio.CoreAudioApi;
using NAudio.Wave;

namespace DiktatorWindows;

internal sealed record AudioChunk(float[] Samples, int SampleRate);

internal static class AudioSamples
{
    private static readonly Guid PcmGuid = new("00000001-0000-0010-8000-00aa00389b71");
    private static readonly Guid FloatGuid = new("00000003-0000-0010-8000-00aa00389b71");

    public static AudioChunk FromCapture(byte[] buffer, int bytes, WaveFormat format)
    {
        int channels = format.Channels;
        int bits = format.BitsPerSample;
        int bytesPerSample = (bits + 7) / 8;
        if (channels < 1 || channels > 16 || bytesPerSample is < 1 or > 8)
            throw new NotSupportedException("Unsupported microphone channel format.");

        bool floating = format.Encoding == WaveFormatEncoding.IeeeFloat;
        if (format is WaveFormatExtensible extended)
        {
            floating = extended.SubFormat == FloatGuid;
            if (!floating && extended.SubFormat != PcmGuid)
                throw new NotSupportedException("Unsupported microphone sample format.");
        }
        else if (!floating && format.Encoding != WaveFormatEncoding.Pcm)
            throw new NotSupportedException("Unsupported microphone sample format.");

        int frames = bytes / (bytesPerSample * channels);
        float[] mono = new float[frames];
        for (int frame = 0; frame < frames; frame++)
        {
            double sum = 0;
            for (int channel = 0; channel < channels; channel++)
            {
                int offset = (frame * channels + channel) * bytesPerSample;
                sum += floating ? bits switch
                {
                    32 => BitConverter.ToSingle(buffer, offset),
                    64 => BitConverter.ToDouble(buffer, offset),
                    _ => throw new NotSupportedException("Unsupported floating-point microphone format.")
                } : bits switch
                {
                    8 => (buffer[offset] - 128) / 128.0,
                    16 => BitConverter.ToInt16(buffer, offset) / 32768.0,
                    24 => ReadInt24(buffer, offset) / 8388608.0,
                    32 => BitConverter.ToInt32(buffer, offset) / 2147483648.0,
                    _ => throw new NotSupportedException("Unsupported PCM microphone format.")
                };
            }
            mono[frame] = (float)(sum / channels);
        }
        return new AudioChunk(mono, format.SampleRate);
    }

    private static int ReadInt24(byte[] data, int offset)
    {
        int value = data[offset] | (data[offset + 1] << 8) | (data[offset + 2] << 16);
        return (value << 8) >> 8;
    }
}

// Parakeet is an utterance recognizer. Pause detection makes it useful for local dictation.
internal sealed class UtteranceSegmenter
{
    private readonly List<float> _utterance = [];
    private readonly Queue<float> _preRoll = new();
    private int _rate;
    private int _quietSamples;
    private double _noiseFloor = 0.0008;
    private bool _speaking;

    public IEnumerable<float[]> Process(AudioChunk chunk)
    {
        if (_rate == 0) _rate = chunk.SampleRate;
        if (_rate != chunk.SampleRate) throw new InvalidOperationException("Microphone sample rate changed during recording.");
        int frameSize = Math.Max(1, _rate / 50); // 20 ms frames
        for (int start = 0; start < chunk.Samples.Length; start += frameSize)
        {
            int count = Math.Min(frameSize, chunk.Samples.Length - start);
            double energy = 0;
            for (int i = 0; i < count; i++) energy += chunk.Samples[start + i] * chunk.Samples[start + i];
            double rms = Math.Sqrt(energy / count);
            bool active = rms > Math.Max(0.002, _noiseFloor * 2.5);

            if (!_speaking)
            {
                if (!active) _noiseFloor = 0.98 * _noiseFloor + 0.02 * rms;
                for (int i = 0; i < count; i++) _preRoll.Enqueue(chunk.Samples[start + i]);
                while (_preRoll.Count > _rate / 4) _preRoll.Dequeue();
                if (!active) continue;
                _speaking = true;
                _utterance.AddRange(_preRoll);
                _preRoll.Clear();
                _quietSamples = 0;
                continue;
            }

            for (int i = 0; i < count; i++) _utterance.Add(chunk.Samples[start + i]);
            _quietSamples = active ? 0 : _quietSamples + count;
            if (_quietSamples >= _rate * 0.7 || _utterance.Count >= _rate * 30)
            {
                float[]? ready = Finish();
                if (ready is not null) yield return ready;
            }
        }
    }

    public float[]? Finish()
    {
        if (!_speaking) return null;
        int keepTrailingSilence = Math.Min(_quietSamples, _rate / 5);
        int trim = _quietSamples - keepTrailingSilence;
        int length = Math.Max(0, _utterance.Count - trim);
        float[]? result = length >= _rate / 4 ? _utterance.Take(length).ToArray() : null;
        _utterance.Clear();
        _speaking = false;
        _quietSamples = 0;
        _preRoll.Clear();
        return result;
    }
}

internal sealed class MicrophoneSession : IAsyncDisposable
{
    private readonly WasapiCapture _capture = new();
    private readonly SpeechEngine _engine;
    private readonly ModelSpec _model;
    private readonly Action<SpeechResult> _onResult;
    private readonly Channel<AudioChunk> _chunks = Channel.CreateBounded<AudioChunk>(
        new BoundedChannelOptions(600) { SingleReader = true, SingleWriter = true, FullMode = BoundedChannelFullMode.Wait });
    private readonly TaskCompletionSource _recordingStopped = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private readonly Task _worker;
    private bool _stopping;

    public Task Completion => _worker;

    public MicrophoneSession(SpeechEngine engine, ModelSpec model, Action<SpeechResult> onResult)
    {
        _engine = engine;
        _model = model;
        _onResult = onResult;
        _capture.DataAvailable += OnDataAvailable;
        _capture.RecordingStopped += OnRecordingStopped;
        _worker = Task.Run(ProcessAsync);
        _ = _worker.ContinueWith(task =>
        {
            if (!task.IsFaulted) return;
            _chunks.Writer.TryComplete(task.Exception?.GetBaseException());
            try { _capture.StopRecording(); }
            catch { _recordingStopped.TrySetResult(); /* Capture may not have started. */ }
        }, TaskScheduler.Default);
    }

    public void Start()
    {
        try { _capture.StartRecording(); }
        catch
        {
            _stopping = true;
            _chunks.Writer.TryComplete();
            _recordingStopped.TrySetResult();
            _capture.Dispose();
            throw;
        }
    }

    private void OnDataAvailable(object? sender, WaveInEventArgs args)
    {
        if (_stopping) return;
        try
        {
            if (!_chunks.Writer.TryWrite(AudioSamples.FromCapture(args.Buffer, args.BytesRecorded, _capture.WaveFormat)))
                throw new InvalidOperationException("Audio is arriving faster than local transcription can process it. Try a shorter note or file.");
        }
        catch (Exception error)
        {
            _chunks.Writer.TryComplete(error);
            try { _capture.StopRecording(); }
            catch { _recordingStopped.TrySetResult(); }
        }
    }

    private void OnRecordingStopped(object? sender, StoppedEventArgs args)
    {
        _chunks.Writer.TryComplete(args.Exception);
        _recordingStopped.TrySetResult();
    }

    private async Task ProcessAsync()
    {
        if (_model.Streams)
        {
            using SpeechEngine.StreamSession stream = _engine.StartStream(_model);
            await foreach (AudioChunk chunk in _chunks.Reader.ReadAllAsync())
                foreach (SpeechResult result in stream.Push(chunk.Samples, chunk.SampleRate)) _onResult(result);
            foreach (SpeechResult result in stream.Finish()) _onResult(result);
        }
        else
        {
            UtteranceSegmenter segmenter = new();
            int rate = 0;
            await foreach (AudioChunk chunk in _chunks.Reader.ReadAllAsync())
            {
                rate = chunk.SampleRate;
                foreach (float[] utterance in segmenter.Process(chunk))
                    _onResult(_engine.Recognize(_model, utterance, rate));
            }
            float[]? tail = segmenter.Finish();
            if (tail is not null) _onResult(_engine.Recognize(_model, tail, rate));
        }
    }

    public async Task StopAsync()
    {
        if (!_stopping)
        {
            _stopping = true;
            _capture.StopRecording();
        }
        await _recordingStopped.Task.WaitAsync(TimeSpan.FromSeconds(3));
        _chunks.Writer.TryComplete();
        await _worker;
    }

    public async ValueTask DisposeAsync()
    {
        try { await StopAsync(); }
        finally
        {
            _capture.DataAvailable -= OnDataAvailable;
            _capture.RecordingStopped -= OnRecordingStopped;
            _capture.Dispose();
        }
    }
}

internal sealed class FileTranscriber
{
    private readonly SpeechEngine _engine;
    public FileTranscriber(SpeechEngine engine) => _engine = engine;

    public void Transcribe(string path, ModelSpec model, Action<SpeechResult> result,
        Action<double> progress, CancellationToken token)
    {
        using AudioFileReader reader = new(path);
        int channels = reader.WaveFormat.Channels;
        int rate = reader.WaveFormat.SampleRate;
        int chunkSamples = rate * 30;
        float[] interleaved = new float[8192 * channels];
        List<float> mono = new(chunkSamples);
        UtteranceSegmenter? segmenter = model.Streams ? null : new UtteranceSegmenter();
        while (true)
        {
            token.ThrowIfCancellationRequested();
            int read = reader.Read(interleaved.AsSpan());
            if (read == 0) break;
            List<float> decoded = new(read / channels);
            for (int i = 0; i + channels <= read; i += channels)
            {
                float sum = 0;
                for (int c = 0; c < channels; c++) sum += interleaved[i + c];
                decoded.Add(sum / channels);
            }
            if (segmenter is not null)
            {
                foreach (float[] utterance in segmenter.Process(new AudioChunk(decoded.ToArray(), rate)))
                    result(_engine.Recognize(model, utterance, rate));
            }
            else
            {
                mono.AddRange(decoded);
                if (mono.Count >= chunkSamples)
                {
                    result(_engine.Recognize(model, mono.ToArray(), rate));
                    mono.Clear();
                }
            }
            progress((double)reader.Position / Math.Max(1, reader.Length));
        }
        if (segmenter is not null)
        {
            float[]? tail = segmenter.Finish();
            if (tail is not null) result(_engine.Recognize(model, tail, rate));
        }
        else if (mono.Count != 0) result(_engine.Recognize(model, mono.ToArray(), rate));
        progress(1);
    }
}
