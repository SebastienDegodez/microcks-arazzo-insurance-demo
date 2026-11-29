using System.Net.Http.Headers;
using DotNet.Testcontainers.Builders;
using DotNet.Testcontainers.Containers;
using Xunit;

namespace UnderwritingOrchestrator.WorkflowTests.Infrastructure;

/// <summary>
/// Microcks for the whole test assembly: a Testcontainers container built from v2/arazzo, or an already
/// running Microcks when MICROCKS_URL is set (the demo stack, contracts imported by scripts/import-contracts.sh).
/// </summary>
public sealed class MicrocksFixture : IAsyncLifetime
{
    /// <summary>Local uber image built from v2/arazzo (distro/uber, see the README of the tests).</summary>
    private const string DefaultImage = "microcks-uber:v2-arazzo";

    private const ushort HttpPort = 8080;

    private static readonly string[] Apis =
    [
        "customer-accounts", "sirene", "bodacc", "georisques", "company-financials", "claims-and-contracts",
        "llm-gateway", "underwriting-cases",
    ];

    /// <summary>The pure API definitions, then the Arazzo documents.</summary>
    private static readonly string[] MainArtifacts =
    [
        .. Apis.Select(api => $"{api}.openapi.yaml"),
        "underwriting.arazzo.yaml", "underwriting-guards.arazzo.yaml", "underwriting-tools.arazzo.yaml",
    ];

    /// <summary>
    /// Microcks-only files: APIMetadata (dispatchers, latency) before APIExamples, so that the examples get their
    /// dispatch criteria; then the ArazzoMetadata (source links), then the ArazzoExamples (expected runs).
    /// </summary>
    private static readonly string[] SecondaryArtifacts =
    [
        .. Apis.Select(api => $"{api}.microcks-metadata.yaml"),
        .. Apis.Select(api => $"{api}.microcks-examples.yaml"),
        "underwriting.arazzo-metadata.yaml", "underwriting-guards.arazzo-metadata.yaml",
        "underwriting-tools.arazzo-metadata.yaml",
        "underwriting.arazzo-examples.yaml", "underwriting-guards.arazzo-examples.yaml",
        "underwriting-tools.arazzo-examples.yaml",
    ];

    private IContainer? _container;

    /// <summary>Base URL of Microcks, ending with a slash.</summary>
    public Uri BaseUrl { get; private set; } = null!;

    /// <summary>True when Microcks runs in a container; false when the tests use MICROCKS_URL.</summary>
    public bool RunsInContainer => _container is not null;

    public async ValueTask InitializeAsync()
    {
        var running = Environment.GetEnvironmentVariable("MICROCKS_URL");
        if (!string.IsNullOrWhiteSpace(running))
        {
            BaseUrl = new Uri(running.TrimEnd('/') + "/");
            return;
        }

        // Microcks 2.0 no longer logs "Started MicrocksApplication", the line Microcks.Testcontainers 0.3.x waits for: the
        // container is started here, ready once /api/health answers, then the contracts are imported through the API.
        // No minion runs here (workflow-minion.url keeps its default): only runs would need it.
        _container = new ContainerBuilder()
            .WithImage(Environment.GetEnvironmentVariable("MICROCKS_IMAGE") ?? DefaultImage)
            .WithPortBinding(HttpPort, true)
            .WithWaitStrategy(Wait.ForUnixContainer()
                .UntilHttpRequestIsSucceeded(request => request.ForPort(HttpPort).ForPath("/api/health")))
            .Build();
        await _container.StartAsync();
        BaseUrl = new Uri($"http://{_container.Hostname}:{_container.GetMappedPublicPort(HttpPort)}/");
        using var microcks = new HttpClient { BaseAddress = BaseUrl };
        foreach (var file in MainArtifacts) await Upload(microcks, file, mainArtifact: true);  // in this order
        foreach (var file in SecondaryArtifacts) await Upload(microcks, file, mainArtifact: false); // in this order
    }

    /// <summary>POST /api/artifact/upload, as scripts/import-contracts.sh does; fails with the reason Microcks gives.</summary>
    private static async Task Upload(HttpClient microcks, string fileName, bool mainArtifact)
    {
        using var form = new MultipartFormDataContent();
        var content = new ByteArrayContent(await File.ReadAllBytesAsync(Contract(fileName)));
        content.Headers.ContentType = MediaTypeHeaderValue.Parse("application/octet-stream");
        form.Add(content, "file", fileName);
        using var response = await microcks.PostAsync($"api/artifact/upload?mainArtifact={(mainArtifact ? "true" : "false")}", form);
        if (!response.IsSuccessStatusCode)
            throw new InvalidOperationException(
                $"{fileName} refused by Microcks ({(int)response.StatusCode}): {await response.Content.ReadAsStringAsync()}");
    }

    public async ValueTask DisposeAsync()
    {
        if (_container is not null) await _container.DisposeAsync();
    }

    /// <summary>
    /// Base URL of the REST mock of an API, ending with a slash, as the orchestrator expects it.
    /// </summary>
    public string RestMock(string apiName) =>
        new Uri(BaseUrl, $"rest/{Uri.EscapeDataString(apiName)}/1.0.0/").AbsoluteUri;

    /// <summary>Microcks' native MCP endpoint of an API (Streamable HTTP, JSON-RPC).</summary>
    public string McpEndpoint(string apiName) => new Uri(BaseUrl, $"mcp/{Uri.EscapeDataString(apiName)}/1.0.0").AbsoluteUri;

    /// <summary>
    /// reShapr gateway of the demo (scripts/start-reshapr.sh), e.g. http://localhost:7778, or null. Only with
    /// MICROCKS_URL: reShapr calls the Microcks mocks of the demo stack.
    /// </summary>
    public static string? ReshaprUrl => Environment.GetEnvironmentVariable("RESHAPR_MCP_URL") is { Length: > 0 } url
        ? url.TrimEnd('/') : null;

    /// <summary>A climate tool: through reShapr (scripts/start-reshapr.sh), or on Microcks' native MCP endpoint.</summary>
    public string ClimateToolEndpoint(string apiName, bool throughReshapr) => throughReshapr
        ? $"{ReshaprUrl ?? throw new InvalidOperationException("RESHAPR_MCP_URL is not set")}/mcp/reshapr/{apiName.ToLowerInvariant()}-1-0-0-default"
        : McpEndpoint(apiName);

    /// <summary>A client for the Microcks API (no authentication: uber image and demo stack run without Keycloak).</summary>
    public ArazzoVerificationClient Arazzo() =>
        new(new HttpClient { BaseAddress = BaseUrl, Timeout = TimeSpan.FromMinutes(2) });

    private static string Contract(string fileName) => Path.Combine(AppContext.BaseDirectory, "contracts", fileName);
}
