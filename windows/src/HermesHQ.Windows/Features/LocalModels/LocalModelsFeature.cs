using HermesHQ.Services;
using HermesHQ.Shell;

namespace HermesHQ.Features.LocalModels;

public static class LocalModelsFeature
{
    public const string PlaceId = "local-models";

    internal static LocalLlamaServerController Controller { get; } =
        new(Path.Combine(AppPaths.Root, "local-models-bench.json"));

    public static void Register()
    {
        Places.Register(PlaceId, typeof(LocalModelsPage));
    }

    public static void StopForQuit()
    {
        Controller.Stop();
    }
}
