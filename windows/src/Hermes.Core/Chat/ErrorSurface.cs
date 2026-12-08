using System.Text.Json.Nodes;

namespace Hermes.Core.Chat;

/// [v1.0.0] Structured `ErrorPayload` (`code`, `error_surface`) and `ErrorSurface` (`billing_url`, `org_id`).
public sealed record ChatErrorSurface(
    string Layer,
    string Code,
    bool Retryable,
    string? Provider = null,
    string? ProviderLabel = null,
    string? Model = null,
    double? ResetsAt = null,
    string? BillingUrl = null,
    string? OrgId = null,
    string? Message = null)
{
    public bool IsFreePlanLimit => Code == "free_plan_limit";
    public bool IsDataPolicyDenied => Code == "data_policy_denied";

    public string? RecoveryNote => Code switch
    {
        "free_plan_limit" => BillingUrl != null
            ? "You reached the free plan limit. Upgrade or add credits on Nous Portal to continue."
            : "You reached the free plan limit.",
        "data_policy_denied" => "Blocked by your provider’s data policy settings.",
        _ => null,
    };

    public static ChatErrorSurface? Parse(JsonNode? surface, string? fallbackCode = null, string? fallbackMessage = null)
    {
        var code = surface.Text("code") ?? (string.IsNullOrWhiteSpace(fallbackCode) ? null : fallbackCode.Trim());
        if (code == null) return null;
        var layer = surface.Text("layer") ?? "provider";
        var retryable = surface.Bool("retryable") ?? false;
        var billing = ValidHttpUrl(surface.Text("billing_url"));
        return new ChatErrorSurface(
            layer,
            code,
            retryable,
            surface.Text("provider"),
            surface.Text("provider_label"),
            surface.Text("model"),
            surface.Num("resets_at"),
            billing,
            surface.Text("org_id"),
            surface.Text("message") ?? fallbackMessage);
    }

    public static ChatErrorSurface? FromErrorPayload(JsonNode? payload) =>
        Parse(payload.Get("error_surface"),
            fallbackCode: payload.Text("code"),
            fallbackMessage: payload.Text("message") ?? payload.Text("error"));

    internal static string? ValidHttpUrl(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        if (!Uri.TryCreate(raw.Trim(), UriKind.Absolute, out var uri)) return null;
        return uri.Scheme is "https" or "http" ? uri.AbsoluteUri : null;
    }
}

/// Decoded `SubscriptionStateResult` fields including Hermes v1.0.0 `paid_plan`.
public sealed record SubscriptionPlanState(
    bool Ok,
    bool LoggedIn,
    bool? PaidPlan,
    string? OrgName,
    string? OrgId,
    string? PortalUrl,
    string? Error)
{
    public static SubscriptionPlanState? Parse(JsonNode? json)
    {
        if (json is not JsonObject) return null;
        return new SubscriptionPlanState(
            json.Bool("ok") ?? false,
            json.Bool("logged_in") ?? false,
            json.Bool("paid_plan"),
            json.Text("org_name"),
            json.Text("org_id"),
            ChatErrorSurface.ValidHttpUrl(json.Text("portal_url")),
            json.Text("error"));
    }
}
