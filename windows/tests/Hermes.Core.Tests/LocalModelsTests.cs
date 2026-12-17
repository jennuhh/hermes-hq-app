using Hermes.Core.LocalModels;
using Xunit;

namespace Hermes.Core.Tests;

public sealed class LocalModelsTests
{
    [Fact]
    public void LocalLlamaArgs_PreservesTunedHybridArgs_NeverUsesFullGpuOffload()
    {
        var args = LocalLlamaArgs.BuildArgumentList(@"E:\limen-lab\GLM-4.7-Flash-UD-Q4_K_XL.gguf");
        var cmd = LocalLlamaArgs.BuildCommandLine(@"E:\limen-lab\GLM-4.7-Flash-UD-Q4_K_XL.gguf");

        Assert.Contains("-ngl", args);
        Assert.Equal("99", args[args.ToList().IndexOf("-ngl") + 1]);
        Assert.Contains("--n-cpu-moe", args);
        Assert.Equal("999", args[args.ToList().IndexOf("--n-cpu-moe") + 1]);
        Assert.Contains("-fa", args);
        Assert.Equal("1", args[args.ToList().IndexOf("-fa") + 1]);
        Assert.Contains("127.0.0.1", args);
        Assert.Contains("8080", args);
        Assert.DoesNotContain("-ngl 999", cmd);
    }

    [Fact]
    public void LocalModelsScanner_ParsesQuantTagsAndEvaluates8GbVramFit()
    {
        Assert.Equal("UD-Q4_K_XL", LocalModelsScanner.ExtractQuantTag("GLM-4.7-Flash-UD-Q4_K_XL.gguf"));
        Assert.Equal("Q4_K_M", LocalModelsScanner.ExtractQuantTag("qwen-7b-q4_k_m.gguf"));
        Assert.Equal("IQ4_XS", LocalModelsScanner.ExtractQuantTag("model-IQ4_XS.gguf"));
        Assert.Equal("GGUF", LocalModelsScanner.ExtractQuantTag("plain-model.gguf"));

        var fits = LocalModelsScanner.EvaluateVramFit(4L * 1024 * 1024 * 1024);
        Assert.Equal(VramFitStatus.FitsVram, fits.Status);

        var hybrid = LocalModelsScanner.EvaluateVramFit(16L * 1024 * 1024 * 1024);
        Assert.Equal(VramFitStatus.HybridOffload, hybrid.Status);

        var heavy = LocalModelsScanner.EvaluateVramFit(32L * 1024 * 1024 * 1024);
        Assert.Equal(VramFitStatus.HeavyOffload, heavy.Status);
    }

    [Fact]
    public void LocalModelsScanner_ScansOnlyGgufFilesOnDiskAndAttachesBenchSpeed()
    {
        var dir = Path.Combine(Path.GetTempPath(), $"hq-local-models-{Guid.NewGuid():N}");
        Directory.CreateDirectory(dir);
        try
        {
            File.WriteAllBytes(Path.Combine(dir, "GLM-4.7-Flash-UD-Q4_K_XL.gguf"), new byte[1024]);
            File.WriteAllText(Path.Combine(dir, "readme.txt"), "ignore me");

            var benches = new Dictionary<string, double>(StringComparer.OrdinalIgnoreCase)
            {
                ["GLM-4.7-Flash-UD-Q4_K_XL.gguf"] = 21.5,
            };

            var found = LocalModelsScanner.ScanDirectory(dir, benches);
            Assert.Single(found);
            Assert.Equal("GLM-4.7-Flash-UD-Q4_K_XL.gguf", found[0].FileName);
            Assert.Equal("UD-Q4_K_XL", found[0].QuantTag);
            Assert.Equal(21.5, found[0].LastBenchTokPerSec);
        }
        finally
        {
            Directory.Delete(dir, recursive: true);
        }
    }

    [Fact]
    public void LocalBenchStore_PersistsTokPerSecAcrossReload()
    {
        var path = Path.Combine(Path.GetTempPath(), $"hq-bench-{Guid.NewGuid():N}.json");
        try
        {
            var store = new LocalBenchStore(path);
            store.Record("GLM-4.7-Flash-UD-Q4_K_XL.gguf", 21.54);

            var reloaded = new LocalBenchStore(path).Snapshot();
            Assert.Equal(21.5, reloaded["GLM-4.7-Flash-UD-Q4_K_XL.gguf"]);
        }
        finally
        {
            if (File.Exists(path)) File.Delete(path);
        }
    }

    [Fact]
    public void LocalChatSseParser_ParsesOpenAiChunksTimingsHealthAndSlots()
    {
        var chunk = LocalChatSseParser.ParseLine(
            """data: {"choices":[{"delta":{"content":"hello"}}],"timings":{"predicted_per_second":21.5,"predicted_n":42,"prompt_n":120}}""");
        Assert.NotNull(chunk);
        Assert.Equal("hello", chunk!.Content);
        Assert.False(chunk.Done);
        Assert.Equal(21.5, chunk.PredictedPerSecond);
        Assert.Equal(42, chunk.PredictedTokens);
        Assert.Equal(120, chunk.PromptTokens);

        var done = LocalChatSseParser.ParseLine("data: [DONE]");
        Assert.NotNull(done);
        Assert.True(done!.Done);

        Assert.True(LocalChatSseParser.ParseHealth("""{"status":"ok"}""", 200).Ready);
        Assert.True(LocalChatSseParser.ParseHealth("""{"status":"loading model"}""", 503).Loading);

        var slots = LocalChatSseParser.ParseSlots("""[{"n_ctx":8192,"n_past":512}]""");
        Assert.NotNull(slots);
        Assert.Equal(512, slots!.ContextUsed);
        Assert.Equal(8192, slots.ContextMax);
    }
}
