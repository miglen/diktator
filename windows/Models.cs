using System.Security.Cryptography;
using System.Text.Json;

namespace DiktatorWindows;

internal enum SpeechModel { Nemotron, Parakeet, Diarization }

internal sealed record ModelSpec(
    SpeechModel Kind, string DisplayName, string Repository, string Revision,
    string FileName, long Bytes, string Sha256, bool Streams)
{
    public Uri CreateDownloadUrl() => new($"https://huggingface.co/{Repository}/resolve/{Revision}/{FileName}");
    public string Path => System.IO.Path.Combine(ModelCatalog.ModelDirectory, FileName);
    public bool IsInstalled => File.Exists(Path) && new FileInfo(Path).Length == Bytes;
    public override string ToString() => DisplayName;
}

internal static class ModelCatalog
{
    public static readonly string DataDirectory = System.IO.Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Diktator");
    public static readonly string ModelDirectory = System.IO.Path.Combine(DataDirectory, "Models");

    public static readonly ModelSpec Nemotron = new(
        SpeechModel.Nemotron, "Nemotron 3.5 · live", "nvidia/nemotron-3.5-asr-streaming-0.6b",
        "ea30d66debe3740a08b573244286791d423d6b3e",
        "nemotron-3.5-asr-streaming-0.6b.q8_0.gguf", 742_090_464,
        "3fc991d3badad7277c11030a7519832cddaf2057aafed6d4b25147e953a070b1", true);

    public static readonly ModelSpec Parakeet = new(
        SpeechModel.Parakeet, "Parakeet TDT v3 · accuracy", "nvidia/parakeet-tdt-0.6b-v3",
        "541d1f99c6b0c3cd0b11a95167540bb8edefd82b",
        "parakeet-tdt-0.6b-v3.q8_0.gguf", 713_975_456,
        "e3880d0aaaaf2c308ea2c35016b2b895c423eb3fda924c1b463d1c19b7f4d32e", false);

    public static readonly ModelSpec Diarization = new(
        SpeechModel.Diarization, "Nemotron 3 Diarization · speakers", "nvidia/Nemotron-3-Diarization",
        "52a432672732425e4c19765b9fec9b5810e6f4ba",
        "Nemotron-3-Diarization.q8_0.gguf", 107_012_128,
        "08456d9e22cd9a323c0364d98375f3746d6e68507ebb705cd46438c534c7a3a1", false);

    public static ModelSpec Get(SpeechModel model) => model switch
    {
        SpeechModel.Nemotron => Nemotron,
        SpeechModel.Parakeet => Parakeet,
        SpeechModel.Diarization => Diarization,
        _ => throw new ArgumentOutOfRangeException(nameof(model))
    };
}

internal sealed record TranscriptItem(
    Guid Id, DateTimeOffset CreatedAt, SpeechModel Model,
    string Language, string Source, string Text);

internal sealed class HistoryStore
{
    private readonly string _path = System.IO.Path.Combine(ModelCatalog.DataDirectory, "history.json");
    private static readonly JsonSerializerOptions Options = new() { WriteIndented = true };

    public List<TranscriptItem> Load()
    {
        if (!File.Exists(_path)) return [];
        return JsonSerializer.Deserialize<List<TranscriptItem>>(File.ReadAllText(_path), Options) ?? [];
    }

    public void Save(IReadOnlyCollection<TranscriptItem> items)
    {
        Directory.CreateDirectory(ModelCatalog.DataDirectory);
        string staged = _path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            File.WriteAllText(staged, JsonSerializer.Serialize(items, Options));
            File.Move(staged, _path, overwrite: true);
        }
        finally
        {
            if (File.Exists(staged)) File.Delete(staged);
        }
    }
}

internal sealed class ModelDownloader
{
    private static readonly HttpClient Client = new(new HttpClientHandler
    {
        AllowAutoRedirect = false,
        UseCookies = false
    }) { Timeout = Timeout.InfiniteTimeSpan };

    public async Task DownloadAsync(ModelSpec model, IProgress<double> progress, CancellationToken token)
    {
        Directory.CreateDirectory(ModelCatalog.ModelDirectory);
        string staged = model.Path + "." + Guid.NewGuid().ToString("N") + ".download";
        try
        {
            Uri next = model.CreateDownloadUrl();
            using HttpResponseMessage response = await GetTrustedResponse(next, token);
            response.EnsureSuccessStatusCode();
            await using Stream input = await response.Content.ReadAsStreamAsync(token);
            using IncrementalHash hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            byte[] buffer = new byte[1 << 20];
            long total = 0;
            await using (FileStream output = new(staged, FileMode.CreateNew, FileAccess.Write, FileShare.None,
                bufferSize: 1 << 20, options: FileOptions.Asynchronous | FileOptions.SequentialScan))
            {
                while (true)
                {
                    int count = await input.ReadAsync(buffer, token);
                    if (count == 0) break;
                    total += count;
                    if (total > model.Bytes) throw new InvalidDataException("The model download is larger than expected.");
                    await output.WriteAsync(buffer.AsMemory(0, count), token);
                    hash.AppendData(buffer, 0, count);
                    progress.Report((double)total / model.Bytes);
                }
                await output.FlushAsync(token);
            }
            if (total != model.Bytes) throw new InvalidDataException("The model download has an unexpected size.");
            string actual = Convert.ToHexString(hash.GetHashAndReset()).ToLowerInvariant();
            if (!string.Equals(actual, model.Sha256, StringComparison.Ordinal))
                throw new InvalidDataException("The model failed SHA-256 verification.");
            File.Move(staged, model.Path, overwrite: true);
            progress.Report(1);
        }
        finally
        {
            if (File.Exists(staged)) File.Delete(staged);
        }
    }

    private static async Task<HttpResponseMessage> GetTrustedResponse(Uri url, CancellationToken token)
    {
        for (int redirect = 0; redirect < 6; redirect++)
        {
            if (url.Scheme != Uri.UriSchemeHttps ||
                !(url.Host == "huggingface.co" || url.Host.EndsWith(".hf.co", StringComparison.OrdinalIgnoreCase)))
                throw new InvalidDataException("The model URL redirected outside Hugging Face.");
            using HttpRequestMessage request = new(HttpMethod.Get, url);
            HttpResponseMessage response = await Client.SendAsync(request,
                HttpCompletionOption.ResponseHeadersRead, token);
            if ((int)response.StatusCode is >= 300 and < 400)
            {
                Uri? location = response.Headers.Location;
                response.Dispose();
                if (location is null) throw new InvalidDataException("The model server sent an empty redirect.");
                url = location.IsAbsoluteUri ? location : new Uri(url, location);
                continue;
            }
            return response;
        }
        throw new InvalidDataException("Too many model download redirects.");
    }
}
