// [provider-logos] Real brand marks for every Hermes model provider (ModelNames.hermesProviderNames), drawn from the
// vector LobeHub Icons in Assets.xcassets/ProviderLogos (scripts/import-provider-logos.py, docs/third-party/lobe-icons.md)
// for the chat header pill, top-pill native menu, + sheet favorite pills, and Mac + menu. Brands without an official
// mark at pill size (Xiaomi, Mixture of Agents, custom) fall back to the 24-unit SVG path specs below.

import SwiftUI
import UIKit

nonisolated enum ProviderBrand: String, CaseIterable, Sendable, Hashable {
    case anthropic
    case openai
    case google
    case xai
    case deepseek
    case openrouter
    case nous
    case copilot
    case ollama
    case qwen
    case kimi
    case minimax
    case fireworks
    case bedrock
    case azure
    case vercel
    case nvidia
    case huggingface
    case lmstudio
    case novita
    case zai
    case stepfun
    case xiaomi
    case tencent
    case arcee
    case gmi
    case kilocode
    case opencode
    case moa
    case custom

    /// Resolves a Hermes provider slug (and optional model id as fallback when the provider is empty or custom) to its
    /// proper brand mark.
    static func resolve(provider: String, modelId: String = "") -> ProviderBrand {
        let slug = provider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch slug {
        case "anthropic", "claude", "claude-code", "claude-subscription": return .anthropic
        case "openai", "openai-api", "openai-codex", "chatgpt": return .openai
        case "gemini", "vertex", "vertex-ai", "vertex_ai", "google", "google-ai-studio": return .google
        case "xai", "xai-oauth", "grok": return .xai
        case "deepseek": return .deepseek
        case "openrouter": return .openrouter
        case "nous", "nous-portal": return .nous
        case "copilot", "copilot-acp", "github-copilot": return .copilot
        case "ollama", "ollama-cloud": return .ollama
        case "alibaba", "qwen", "qwen-oauth", "dashscope": return .qwen
        case "kimi", "kimi-coding", "kimi-coding-cn", "moonshot": return .kimi
        case "minimax", "minimax-oauth", "minimax-cn": return .minimax
        case "fireworks", "fireworks-ai": return .fireworks
        case "bedrock", "aws-bedrock": return .bedrock
        case "azure", "azure-foundry", "azure-openai": return .azure
        case "ai-gateway", "vercel", "vercel-ai-gateway": return .vercel
        case "nvidia", "nvidia-nim": return .nvidia
        case "huggingface", "hugging-face": return .huggingface
        case "lmstudio", "lm-studio": return .lmstudio
        case "novita", "novita-ai": return .novita
        case "zai", "zhipu", "glm": return .zai
        case "stepfun": return .stepfun
        case "xiaomi", "mimo": return .xiaomi
        case "tencent-tokenhub", "tencent-tokenplan", "tencent": return .tencent
        case "arcee": return .arcee
        case "gmi": return .gmi
        case "kilocode", "kilo-code": return .kilocode
        case "opencode-zen", "opencode-go", "opencode": return .opencode
        case "moa": return .moa
        default: break
        }

        // Prefix/substring match for variant slugs (e.g. "anthropic-oauth", "openai-enterprise", "google-vertex").
        if slug.contains("anthropic") || slug.contains("claude") { return .anthropic }
        if slug.contains("openai") || slug.contains("codex") || slug.contains("chatgpt") { return .openai }
        if slug.contains("gemini") || slug.contains("vertex") || slug.contains("google") { return .google }
        if slug.contains("xai") || slug.contains("grok") { return .xai }
        if slug.contains("deepseek") { return .deepseek }
        if slug.contains("openrouter") { return .openrouter }
        if slug.contains("nous") { return .nous }
        if slug.contains("copilot") { return .copilot }
        if slug.contains("ollama") { return .ollama }
        if slug.contains("qwen") || slug.contains("alibaba") { return .qwen }
        if slug.contains("kimi") || slug.contains("moonshot") { return .kimi }
        if slug.contains("minimax") { return .minimax }
        if slug.contains("fireworks") { return .fireworks }
        if slug.contains("bedrock") { return .bedrock }
        if slug.contains("azure") { return .azure }
        if slug.contains("vercel") { return .vercel }
        if slug.contains("nvidia") { return .nvidia }
        if slug.contains("hugging") { return .huggingface }
        if slug.contains("lmstudio") { return .lmstudio }
        if slug.contains("novita") { return .novita }
        if slug.contains("zai") || slug.contains("zhipu") { return .zai }
        if slug.contains("stepfun") { return .stepfun }
        if slug.contains("xiaomi") { return .xiaomi }
        if slug.contains("tencent") { return .tencent }
        if slug.contains("arcee") { return .arcee }
        if slug.contains("kilo") { return .kilocode }
        if slug.contains("opencode") { return .opencode }

        // Only infer from model id when no provider slug was given.
        guard slug.isEmpty else { return .custom }
        let model = modelId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if model.contains("claude") || model.contains("opus") || model.contains("sonnet") || model.contains("haiku") { return .anthropic }
        if model.hasPrefix("gpt") || model.hasPrefix("o1") || model.hasPrefix("o3") || model.hasPrefix("o4") || model.contains("codex") { return .openai }
        if model.contains("gemini") { return .google }
        if model.contains("grok") { return .xai }
        if model.contains("deepseek") { return .deepseek }
        if model.contains("qwen") { return .qwen }
        if model.contains("kimi") || model.contains("moonshot") { return .kimi }
        if model.contains("minimax") { return .minimax }
        if model.contains("hermes") { return .nous }
        return .custom
    }

    /// Vector asset in Assets.xcassets/ProviderLogos, or nil to draw `spec`.
    var assetName: String? {
        switch self {
        // No usable square mark: LobeHub has only a MiMo wordmark, illegible at pill size.
        case .xiaomi, .moa, .custom: nil
        default: rawValue
        }
    }

    struct VectorSpec: Sendable {
        var fillPaths: [String] = []
        var strokePaths: [String] = []
        var lineWidth: CGFloat = 2
        /// Brand RGB in 0...1; nil uses adaptive primary label ink (Light dark / Dark white).
        var rgb: (r: CGFloat, g: CGFloat, b: CGFloat)?
    }

    var spec: VectorSpec {
        switch self {
        case .anthropic:
            // Claude signature 12-ray rounded sunburst in warm terracotta (#D97757)
            return VectorSpec(
                fillPaths: ["M14.5 12a2.5 2.5 0 1 1-5 0a2.5 2.5 0 1 1 5 0Z"],
                strokePaths: [
                    "M12 2.4V21.6",
                    "M3.7 7.2L20.3 16.8",
                    "M20.3 7.2L3.7 16.8",
                    "M7.8 4.7L16.2 19.3",
                    "M16.2 4.7L7.8 19.3",
                    "M3.6 12H20.4",
                ],
                lineWidth: 2.15,
                rgb: (0.851, 0.467, 0.341)
            )
        case .openai:
            // OpenAI interlocking 6-petal blossom knot (#10A37F)
            return VectorSpec(
                strokePaths: [
                    "M12.00 8.93L16.59 11.58A3.06 3.06 0 1 0 16.59 6.28L13.93 7.82",
                    "M14.66 10.46L14.66 15.76A3.06 3.06 0 1 0 19.25 13.11L16.59 11.58",
                    "M14.66 13.54L10.07 16.18A3.06 3.06 0 1 0 14.66 18.83L14.66 15.76",
                    "M12.00 15.07L7.41 12.42A3.06 3.06 0 1 0 7.41 17.72L10.07 16.18",
                    "M9.34 13.54L9.34 8.24A3.06 3.06 0 1 0 4.75 10.89L7.41 12.42",
                    "M9.34 10.46L13.93 7.82A3.06 3.06 0 1 0 9.34 5.17L9.34 8.24",
                ],
                lineWidth: 1.85,
                rgb: (0.063, 0.639, 0.498)
            )
        case .google:
            // Gemini 4-point curved star (#4285F4)
            return VectorSpec(
                fillPaths: ["M12 2C12 8.2 15.8 12 22 12C15.8 12 12 15.8 12 22C12 15.8 8.2 12 2 12C8.2 12 12 8.2 12 2Z"],
                rgb: (0.259, 0.522, 0.957)
            )
        case .xai:
            // xAI Grok slash eclipse (adaptive monochrome ink)
            return VectorSpec(
                strokePaths: [
                    "M18.5 7.5A8 8 0 1 0 19.6 14",
                    "M4.5 19.5L19.5 4.5",
                ],
                lineWidth: 2.3,
                rgb: nil
            )
        case .deepseek:
            // DeepSeek stylized whale with curved fluke tail (#4D6BFE)
            return VectorSpec(
                fillPaths: ["M21.2 12.2C20.9 8.2 17.5 5.4 13.4 5.4C10.1 5.4 7.5 7.4 6.5 10.2C5.2 9.9 4.2 8.9 3.7 7.4C2.4 8.7 2.2 10.8 3.2 12.1C2.3 12.6 1.8 13.6 2.1 14.7C3.4 14.8 4.8 14.3 5.7 13.5C6.4 16.9 9.5 19.2 13.5 19.2C18.1 19.2 21.4 16.2 21.2 12.2Z"],
                rgb: (0.302, 0.420, 0.996)
            )
        case .openrouter:
            // OpenRouter branching routing arrows (#6467F2)
            return VectorSpec(
                strokePaths: [
                    "M3 12H9L14 6H20",
                    "M17 3L20 6L17 9",
                    "M9 12L14 18H20",
                    "M17 15L20 18L17 21",
                ],
                lineWidth: 2.1,
                rgb: (0.392, 0.404, 0.949)
            )
        case .nous:
            // Nous diamond portal (#C8A46B)
            return VectorSpec(
                fillPaths: ["M15 12a3 3 0 1 1-6 0a3 3 0 1 1 6 0Z"],
                strokePaths: ["M12 2.5L21.5 12L12 21.5L2.5 12Z"],
                lineWidth: 2,
                rgb: (0.784, 0.643, 0.420)
            )
        case .copilot:
            // GitHub Copilot headset arch & visor goggles (#6E7681)
            return VectorSpec(
                fillPaths: [
                    "M8.4 13.2a1.5 1.5 0 1 1 3 0a1.5 1.5 0 1 1-3 0Z",
                    "M12.6 13.2a1.5 1.5 0 1 1 3 0a1.5 1.5 0 1 1-3 0Z",
                ],
                strokePaths: [
                    "M5.5 9.5A6.5 6.5 0 0 1 18.5 9.5",
                    "M6.5 9.5H17.5A3.5 3.5 0 0 1 21 13V14A3.5 3.5 0 0 1 17.5 17.5H6.5A3.5 3.5 0 0 1 3 14V13A3.5 3.5 0 0 1 6.5 9.5Z",
                ],
                lineWidth: 1.9,
                rgb: (0.431, 0.463, 0.506)
            )
        case .ollama:
            // Ollama llama silhouette (adaptive monochrome ink)
            return VectorSpec(
                fillPaths: [
                    "M11 13.6a1 1 0 1 1-2 0a1 1 0 1 1 2 0Z",
                    "M15 13.6a1 1 0 1 1-2 0a1 1 0 1 1 2 0Z",
                ],
                strokePaths: ["M8 9V4.5A1.5 1.5 0 0 1 11 4.5V7H13V4.5A1.5 1.5 0 0 1 16 4.5V9A6 6 0 1 1 8 9Z"],
                lineWidth: 1.9,
                rgb: nil
            )
        case .qwen:
            // Qwen hex crystal (#615CED)
            return VectorSpec(
                strokePaths: [
                    "M12 2.5L20 7V17L12 21.5L4 17V7Z",
                    "M12 7V17M7.5 9.5L16.5 14.5M16.5 9.5L7.5 14.5",
                ],
                lineWidth: 1.8,
                rgb: (0.380, 0.361, 0.929)
            )
        case .kimi:
            // Kimi crescent moon + star (#3B82F6)
            return VectorSpec(
                fillPaths: [
                    "M19.5 14.5A8 8 0 0 1 9.5 4.5A8.5 8.5 0 1 0 19.5 14.5Z",
                    "M19.3 6.5a1.8 1.8 0 1 1-3.6 0a1.8 1.8 0 1 1 3.6 0Z",
                ],
                rgb: (0.231, 0.510, 0.965)
            )
        case .minimax:
            // MiniMax wave bars (#E84D67)
            return VectorSpec(
                strokePaths: ["M4 15V9M8 18V6M12 20V4M16 17V7M20 14V10"],
                lineWidth: 2.4,
                rgb: (0.910, 0.302, 0.404)
            )
        case .fireworks:
            // Fireworks burst (#8B5CF6)
            return VectorSpec(
                strokePaths: ["M12 3V8M12 16V21M3 12H8M16 12H21M5.6 5.6L9.2 9.2M14.8 14.8L18.4 18.4M18.4 5.6L14.8 9.2M9.2 14.8L5.6 18.4"],
                lineWidth: 2.1,
                rgb: (0.545, 0.361, 0.965)
            )
        case .bedrock:
            // AWS Bedrock isometric cube (#FF9900)
            return VectorSpec(
                strokePaths: [
                    "M12 3L20.5 7.8V16.2L12 21L3.5 16.2V7.8Z",
                    "M3.5 7.8L12 12.5L20.5 7.8",
                    "M12 12.5V21",
                ],
                lineWidth: 2,
                rgb: (1.0, 0.600, 0.0)
            )
        case .azure:
            // Azure folded peak (#0078D4)
            return VectorSpec(
                fillPaths: ["M10.8 4L3.5 19.5H9.2L13.4 10.6L10.8 4ZM12.7 13L9.8 19.5H20.5L14.3 6.5L12.7 13Z"],
                rgb: (0.0, 0.471, 0.831)
            )
        case .vercel:
            // Vercel triangle (adaptive monochrome ink)
            return VectorSpec(
                fillPaths: ["M12 4L21 19.5H3Z"],
                rgb: nil
            )
        case .nvidia:
            // NVIDIA spiral eye (#76B900)
            return VectorSpec(
                strokePaths: [
                    "M3 12C5.5 7.8 9 6 13 6C17.2 6 20 8.6 21 12C19.2 16 16 18 12 18C7.8 18 5 15.6 3 12Z",
                    "M8.5 12A3.5 3.5 0 1 1 15.5 12A3.5 3.5 0 1 1 8.5 12Z",
                ],
                lineWidth: 2,
                rgb: (0.463, 0.725, 0.0)
            )
        case .huggingface:
            // Hugging Face smile emblem (#E5A900)
            return VectorSpec(
                fillPaths: [
                    "M10.3 10.5a1.3 1.3 0 1 1-2.6 0a1.3 1.3 0 1 1 2.6 0Z",
                    "M16.3 10.5a1.3 1.3 0 1 1-2.6 0a1.3 1.3 0 1 1 2.6 0Z",
                ],
                strokePaths: [
                    "M21 12a9 9 0 1 1-18 0a9 9 0 1 1 18 0Z",
                    "M8.5 14.2C9.5 15.8 11 16.5 12 16.5C13 16.5 14.5 15.8 15.5 14.2",
                ],
                lineWidth: 1.9,
                rgb: (0.898, 0.663, 0.0)
            )
        case .lmstudio:
            // LM Studio terminal brackets (#7C3AED)
            return VectorSpec(
                strokePaths: ["M7 7L3 12L7 17M17 7L21 12L17 17M14 5L10 19"],
                lineWidth: 2.1,
                rgb: (0.486, 0.227, 0.929)
            )
        case .novita:
            // Novita layered chevron (#6366F1)
            return VectorSpec(
                strokePaths: ["M5 17V7L19 17V7"],
                lineWidth: 2.3,
                rgb: (0.388, 0.400, 0.945)
            )
        case .zai:
            // Z.AI prism Z (#2563EB)
            return VectorSpec(
                strokePaths: ["M5 6H19L5 18H19"],
                lineWidth: 2.4,
                rgb: (0.145, 0.388, 0.922)
            )
        case .stepfun:
            // StepFun ascending steps (#0EA5E9)
            return VectorSpec(
                strokePaths: ["M4 18H9V13H14V8H20"],
                lineWidth: 2.4,
                rgb: (0.055, 0.647, 0.914)
            )
        case .xiaomi:
            // Xiaomi rounded M (#FF6900)
            return VectorSpec(
                strokePaths: ["M5 18V7H12.5A3.5 3.5 0 0 1 16 10.5V18M10.5 18V11.5M19.5 18V7"],
                lineWidth: 2.1,
                rgb: (1.0, 0.412, 0.0)
            )
        case .tencent:
            // Tencent Cloud silhouette (#0052D9)
            return VectorSpec(
                strokePaths: [
                    "M6.5 17.5H17A4 4 0 0 0 17.5 9.6A5.2 5.2 0 0 0 7.6 8.3A4.2 4.2 0 0 0 6.5 17.5Z",
                    "M9 13.5L12 10.5L15 13.5",
                ],
                lineWidth: 2,
                rgb: (0.0, 0.322, 0.851)
            )
        case .arcee:
            // Arcee arch (#14B8A6)
            return VectorSpec(
                strokePaths: ["M5 19L12 5L19 19M8 14H16"],
                lineWidth: 2.2,
                rgb: (0.078, 0.722, 0.651)
            )
        case .gmi:
            // GMI hex nodes (#06B6D4)
            return VectorSpec(
                strokePaths: ["M12 3L20 7.5V16.5L12 21L4 16.5V7.5Z", "M15 12a3 3 0 1 1-6 0a3 3 0 1 1 6 0Z"],
                lineWidth: 2,
                rgb: (0.024, 0.714, 0.831)
            )
        case .kilocode:
            // Kilo Code K-bolt (#F59E0B)
            return VectorSpec(
                strokePaths: ["M7 5V19M17 5L9.5 12L17 19"],
                lineWidth: 2.4,
                rgb: (0.961, 0.620, 0.043)
            )
        case .opencode:
            // OpenCode code brackets (#10B981)
            return VectorSpec(
                strokePaths: ["M9 7L4 12L9 17M15 7L20 12L15 17"],
                lineWidth: 2.3,
                rgb: (0.063, 0.725, 0.506)
            )
        case .moa:
            // Mixture of Agents triad (#A855F7)
            return VectorSpec(
                fillPaths: [
                    "M14.2 6.2a2.2 2.2 0 1 1-4.4 0a2.2 2.2 0 1 1 4.4 0Z",
                    "M8.2 17.8a2.2 2.2 0 1 1-4.4 0a2.2 2.2 0 1 1 4.4 0Z",
                    "M20.2 17.8a2.2 2.2 0 1 1-4.4 0a2.2 2.2 0 1 1 4.4 0Z",
                ],
                strokePaths: ["M12 6.2L6.8 15.8M12 6.2L17.2 15.8M8.2 17.8H15.8"],
                lineWidth: 1.7,
                rgb: (0.659, 0.333, 0.969)
            )
        case .custom:
            // Clean spark mark (adaptive label ink)
            return VectorSpec(
                strokePaths: ["M12 3V21M5 12H19M7.2 7.2L16.8 16.8M16.8 7.2L7.2 16.8"],
                lineWidth: 2,
                rgb: nil
            )
        }
    }
}

@MainActor enum ProviderLogo {
    private struct CacheKey: Hashable {
        var brand: ProviderBrand
        var sizeTenths: Int
        var dark: Bool
        var monochrome: Bool
    }
    private static var cache: [CacheKey: UIImage] = [:]

    /// Renders a crisp vector `UIImage` for `provider` (with `modelId` fallback) at `size` points.
    /// Brand-colored logos use `.alwaysOriginal` so UIMenu and NSTextAttachment preserve their brand color; black-ink
    /// marks (OpenAI, Grok, Ollama, Vercel, …) pick their Light or Dark asset from `traits` for contrast in both modes.
    static func image(provider: String, modelId: String = "", size: CGFloat,
                      traits: UITraitCollection = UITraitCollection.current,
                      monochrome: Bool = false) -> UIImage {
        image(provider: provider, modelId: modelId, size: size,
              dark: traits.userInterfaceStyle == .dark,
              displayScale: traits.displayScale,
              monochrome: monochrome)
    }

    static func image(provider: String, modelId: String = "", size: CGFloat,
                      dark: Bool, displayScale: CGFloat = 3,
                      monochrome: Bool = false) -> UIImage {
        let brand = ProviderBrand.resolve(provider: provider, modelId: modelId)
        let key = CacheKey(brand: brand, sizeTenths: Int((size * 10).rounded()), dark: dark, monochrome: monochrome)
        if let hit = cache[key] { return hit }

        if let asset = brand.assetName,
           let mark = UIImage(named: "ProviderLogos/\(asset)", in: .main,
                              compatibleWith: UITraitCollection(userInterfaceStyle: dark ? .dark : .light)) {
            let format = UIGraphicsImageRendererFormat()
            format.scale = max(2, displayScale)
            format.opaque = false
            let rendered = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format).image { _ in
                mark.draw(in: CGRect(x: 0, y: 0, width: size, height: size))
            }.withRenderingMode(monochrome ? .alwaysTemplate : .alwaysOriginal)
            if cache.count >= 256 { cache.removeAll(keepingCapacity: true) }
            cache[key] = rendered
            return rendered
        }

        let spec = brand.spec
        let color: UIColor = if monochrome || spec.rgb == nil {
            dark ? UIColor.white : UIColor(red: 0.067, green: 0.067, blue: 0.075, alpha: 1)
        } else if let rgb = spec.rgb {
            UIColor(red: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
        } else {
            dark ? UIColor.white : UIColor(red: 0.067, green: 0.067, blue: 0.075, alpha: 1)
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = max(2, displayScale)
        format.opaque = false
        let canvas = CGSize(width: size, height: size)
        let scale = size / 24
        let rendered = UIGraphicsImageRenderer(size: canvas, format: format).image { ctx in
            let cg = ctx.cgContext
            cg.scaleBy(x: scale, y: scale)
            if !spec.fillPaths.isEmpty {
                cg.setFillColor(color.cgColor)
                for d in spec.fillPaths {
                    cg.addPath(SVGPath.parse(d))
                    cg.fillPath()
                }
            }
            if !spec.strokePaths.isEmpty {
                cg.setStrokeColor(color.cgColor)
                cg.setLineWidth(spec.lineWidth)
                cg.setLineCap(.round)
                cg.setLineJoin(.round)
                for d in spec.strokePaths {
                    cg.addPath(SVGPath.parse(d))
                    cg.strokePath()
                }
            }
        }.withRenderingMode(monochrome ? .alwaysTemplate : .alwaysOriginal)

        if cache.count >= 256 { cache.removeAll(keepingCapacity: true) }
        cache[key] = rendered
        return rendered
    }
}

/// SwiftUI view rendering a crisp vector provider logo that refreshes automatically on Light/Dark switches.
struct ProviderLogoView: View {
    var provider: String
    var modelId: String = ""
    var size: CGFloat = dp(14)
    var monochrome: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Image(uiImage: ProviderLogo.image(provider: provider, modelId: modelId, size: size,
                                          dark: colorScheme == .dark, displayScale: displayScale,
                                          monochrome: monochrome))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
