using System.Buffers.Binary;
using System.Text;

namespace DiktatorWindows;

internal static class Program
{
    private static async Task<int> Main(string[] args)
    {
        try
        {
            if (args.Length != 1) throw new ArgumentException("Pass a PCM WAV fixture path.");
            using CancellationTokenSource deadline = new(TimeSpan.FromMinutes(15));
            ModelDownloader downloader = new();
            IProgress<double> progress = new Progress<double>();
            foreach (ModelSpec model in new[] { ModelCatalog.Nemotron, ModelCatalog.Diarization })
            {
                if (model.IsInstalled) continue;
                Console.WriteLine($"Downloading and verifying {model.DisplayName}...");
                await downloader.DownloadAsync(model, progress, deadline.Token);
            }

            float[] audio = ReadMonoPcm16(args[0], out int sampleRate);
            List<SpeechResult> results = [];
            using SpeechEngine engine = new();
            using (SpeechEngine.StreamSession stream = engine.StartStream(ModelCatalog.Nemotron, speakerTags: true))
            {
                for (int offset = 0; offset < audio.Length; offset += sampleRate)
                {
                    int count = Math.Min(sampleRate, audio.Length - offset);
                    results.AddRange(stream.Push(audio.AsSpan(offset, count).ToArray(), sampleRate));
                }
                results.AddRange(stream.Finish());
            }

            SpeechResult[] finals = results.Where(result => result.Final && !string.IsNullOrWhiteSpace(result.Text)).ToArray();
            CheckTranscript("stream", finals);
            CheckTranscript("batch", [engine.Recognize(ModelCatalog.Nemotron, audio, sampleRate, speakerTags: true)]);
            return 0;
        }
        catch (Exception error)
        {
            Console.Error.WriteLine(error);
            return 1;
        }
    }

    private static void CheckTranscript(string mode, IReadOnlyList<SpeechResult> results)
    {
        string transcript = string.Join(" ", results.Select(result => result.Text));
        int[] speakers = results.SelectMany(result => result.SpeakerTurns ?? [])
            .Select(turn => turn.Speaker).Where(id => id > 0).Distinct().Order().ToArray();
        Console.WriteLine($"{mode}: {results.Count} final result(s); speakers: {string.Join(", ", speakers)}");
        Console.WriteLine(transcript);

        if (results.Count == 0 || string.IsNullOrWhiteSpace(transcript))
            throw new Exception($"No {mode} transcript was returned.");
        if (!transcript.Any(IsLatin) || !transcript.Any(IsCyrillic))
            throw new Exception($"Expected both English and Bulgarian speech in the {mode} transcript.");
        if (speakers.Length < 2) throw new Exception($"Expected at least two numbered speakers in {mode}.");
    }

    private static bool IsLatin(char value) => value is >= 'A' and <= 'Z' or >= 'a' and <= 'z';
    private static bool IsCyrillic(char value) => value is >= '\u0400' and <= '\u04FF';

    private static float[] ReadMonoPcm16(string path, out int sampleRate)
    {
        using FileStream file = File.OpenRead(path);
        using BinaryReader reader = new(file, Encoding.ASCII);
        if (new string(reader.ReadChars(4)) != "RIFF" || reader.ReadUInt32() < 36 ||
            new string(reader.ReadChars(4)) != "WAVE")
            throw new InvalidDataException("Fixture is not a RIFF WAV file.");

        sampleRate = 0;
        bool formatOk = false;
        byte[]? pcm = null;
        while (file.Position + 8 <= file.Length)
        {
            string chunk = new(reader.ReadChars(4));
            uint size = reader.ReadUInt32();
            long next = file.Position + size + (size & 1);
            if (next > file.Length) throw new InvalidDataException("Invalid WAV chunk size.");
            if (chunk == "fmt ")
            {
                if (size < 16) throw new InvalidDataException("Invalid WAV format chunk.");
                ushort encoding = reader.ReadUInt16();
                ushort channels = reader.ReadUInt16();
                sampleRate = reader.ReadInt32();
                reader.ReadUInt32(); // byte rate
                reader.ReadUInt16(); // block alignment
                ushort bits = reader.ReadUInt16();
                formatOk = encoding == 1 && channels == 1 && bits == 16 && sampleRate == 16_000;
            }
            else if (chunk == "data")
            {
                pcm = reader.ReadBytes(checked((int)size));
            }
            file.Position = next;
        }
        if (!formatOk || pcm is null || pcm.Length == 0 || pcm.Length % 2 != 0)
            throw new InvalidDataException("Expected mono 16 kHz 16-bit PCM audio.");
        float[] samples = new float[pcm.Length / 2];
        for (int index = 0; index < samples.Length; index++)
            samples[index] = BinaryPrimitives.ReadInt16LittleEndian(pcm.AsSpan(index * 2, 2)) / 32768f;
        return samples;
    }
}
