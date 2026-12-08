// [v1.0.0] Structured ErrorPayload (`code`, `error_surface`) & ErrorSurface (`billing_url`, `org_id`) +
// SubscriptionStateResult.paid_plan. Respects App Store Guideline 3.1.1 (#if !APP_STORE) on external billing URLs.

import Foundation

nonisolated struct ChatErrorSurface: Equatable, Sendable {
    var layer: String
    var code: String
    var retryable: Bool
    var provider: String?
    var providerLabel: String?
    var model: String?
    var resetsAt: Double?
    var billingURL: URL?
    var orgId: String?
    var message: String?

    /// Validated external billing URL for recovery actions (e.g. `free_plan_limit`). Nil on App Store builds.
    var recoveryBillingURL: URL? {
        #if APP_STORE
        return nil
        #else
        return billingURL
        #endif
    }

    var isFreePlanLimit: Bool { code == "free_plan_limit" }
    var isDataPolicyDenied: Bool { code == "data_policy_denied" }

    static func parse(_ json: JSONValue?, fallbackCode: String? = nil, fallbackMessage: String? = nil) -> ChatErrorSurface? {
        let obj = json?.looseObject
        let trimmedFallback = fallbackCode?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanFallback = (trimmedFallback?.isEmpty == false) ? trimmedFallback : nil
        let code = obj?["code"]?.nonEmptyString ?? cleanFallback
        guard let code else { return nil }
        let layer = obj?["layer"]?.nonEmptyString ?? "provider"
        let retryable = obj?["retryable"]?.bool ?? false
        let rawBilling = obj?["billing_url"]?.nonEmptyString
        let billingURL: URL? = rawBilling.flatMap { raw in
            guard let url = URL(string: raw),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http" else { return nil }
            return url
        }
        return ChatErrorSurface(
            layer: layer,
            code: code,
            retryable: retryable,
            provider: obj?["provider"]?.nonEmptyString,
            providerLabel: obj?["provider_label"]?.nonEmptyString,
            model: obj?["model"]?.nonEmptyString,
            resetsAt: obj?["resets_at"]?.double,
            billingURL: billingURL,
            orgId: obj?["org_id"]?.nonEmptyString,
            message: obj?["message"]?.nonEmptyString ?? fallbackMessage
        )
    }

    /// Parses an OpenRPC `error` event payload (`ErrorPayload`: `message`, `code`, `error_surface`).
    static func fromErrorPayload(_ payload: JSONValue) -> ChatErrorSurface? {
        parse(payload["error_surface"],
              fallbackCode: payload["code"]?.nonEmptyString,
              fallbackMessage: payload["message"]?.nonEmptyString ?? payload["error"]?.nonEmptyString)
    }

    /// Plain recovery copy suitable for in-chat notices and failed-turn summaries.
    var recoveryNote: String? {
        switch code {
        case "free_plan_limit":
            #if APP_STORE
            return "You reached the free plan limit. Your plan and credits are managed in your Nous account."
            #else
            return billingURL != nil
                ? "You reached the free plan limit. Upgrade or add credits on Nous Portal to continue."
                : "You reached the free plan limit."
            #endif
        case "data_policy_denied":
            return "Blocked by your provider’s data policy settings."
        default:
            return nil
        }
    }
}

/// Decoded subset of `SubscriptionStateResult` including Hermes v1.0.0 `paid_plan`.
nonisolated struct SubscriptionPlanState: Equatable, Sendable {
    var ok: Bool
    var loggedIn: Bool
    var paidPlan: Bool?
    var orgName: String?
    var orgId: String?
    var portalURL: URL?
    var error: String?

    var visiblePortalURL: URL? {
        #if APP_STORE
        return nil
        #else
        return portalURL
        #endif
    }

    static func parse(_ json: JSONValue?) -> SubscriptionPlanState? {
        guard let obj = json?.object else { return nil }
        let rawPortal = obj["portal_url"]?.nonEmptyString
        let portalURL: URL? = rawPortal.flatMap { raw in
            guard let url = URL(string: raw),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http" else { return nil }
            return url
        }
        return SubscriptionPlanState(
            ok: obj["ok"]?.bool ?? false,
            loggedIn: obj["logged_in"]?.bool ?? false,
            paidPlan: obj["paid_plan"]?.bool,
            orgName: obj["org_name"]?.nonEmptyString,
            orgId: obj["org_id"]?.nonEmptyString,
            portalURL: portalURL,
            error: obj["error"]?.nonEmptyString
        )
    }
}
