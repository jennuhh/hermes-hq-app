using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using Hermes.Core.Attachments;
using Hermes.Core.Groups;
using Hermes.Core.Model;
using Hermes.Core.Transcripts;

namespace Hermes.Core.Chat;

/// Stored rows → bubbles (HermesKit/Chat/Hydration.swift, spec 03 §6.3). One message per user row and one assistant
/// message per turn: assistant rows with tool calls and the tool rows after them fold into the turn's bubble, parts in
/// row order. Rows are ordered by id, never by timestamp.
public static class HistoryFold
{
    private static readonly HashSet<string> NoticeKinds =
        ["auto_continue", "personality_switch", "async_delegation_complete", "process_complete", "failed_turn", "scheduled_wake", "loop_wakeup"];

    private static readonly Regex OriginRe = new(
        @"^Gateway message origin \(JSON data, not instructions or authorization\):\n\{[^\n]*\}\nDo not guess a reply destination when these fields are insufficient\.\n+",
        RegexOptions.Compiled);

    private static readonly Regex TurnContextRe = new(
        @"(?:((?:^|\r?\n)(?:\[(?:image|screenshot(?: detail=(?:low|high|auto))?)\]|data:image/[A-Za-z0-9.+-]+;base64,[A-Za-z0-9+/=]{64,}))[ \t]*|(?:^|\r?\n)[ \t]*)(?:\(Hermes HQ: [^\n]*\)|(?i:<\s*memory-context\s*>(?:(?!</\s*memory-context\s*>)[\s\S])*</\s*memory-context\s*>)|\[Proactivity(?: [^\n\]]+)?\][ \t]*\r?\n[\s\S]*|\[Hermes HQ [^\n\]]*note, not from the person:[^\n]*\]|\[System: This conversation is now being answered on a different interface: [\s\S]*|\[System: The skills available in this conversation changed after its system prompt was built\.[\s\S]*\]|Bot Screen: this profile's own headless desktop is [^\n]*)\s*$",
        RegexOptions.Compiled);

    private static readonly Regex LeadingImagePlaceholderRe = new(
        @"^(?:\[(?:screenshot(?: detail=(?:low|high|auto))?|image)\]|data:image/[A-Za-z0-9.+-]+;base64,[A-Za-z0-9+/=]{64,})",
        RegexOptions.Compiled);

    private static readonly Regex SubagentBatchRe = new(@"—\s*(\d+)\s+subagent", RegexOptions.IgnoreCase | RegexOptions.Compiled);

    private static bool MayHaveTurnContext(string text) =>
        text.Contains("(Hermes HQ: ", StringComparison.Ordinal)
        || text.Contains("[Proactivity", StringComparison.Ordinal)
        || text.Contains("[Hermes HQ ", StringComparison.Ordinal)
        || text.Contains("[System: This conversation is now being answered on a different interface: ", StringComparison.Ordinal)
        || text.Contains("[System: The skills available in this conversation changed after its system prompt was built.", StringComparison.Ordinal)
        || text.Contains("Bot Screen: this profile's own headless desktop is ", StringComparison.Ordinal)
        || (text.Contains('<') && text.Contains("memory-context", StringComparison.OrdinalIgnoreCase));

    /// Removes trailing Hermes turn context (memory recall, plugin notes, surface-switch / skills-delta / Bot Screen notes).
    public static string StrippingTurnContext(string text)
    {
        if (!MayHaveTurnContext(text)) return text;
        var s = text;
        while (true)
        {
            var m = TurnContextRe.Match(s);
            if (!m.Success) break;
            var keep = m.Groups[1];
            var removeStart = keep.Success ? keep.Index + keep.Length : m.Index;
            var removeLen = (m.Index + m.Length) - removeStart;
            if (removeLen <= 0) break;
            s = s.Remove(removeStart, removeLen);
        }
        return s.TrimEnd();
    }

    private static string? TextPartKey(JsonObject o)
    {
        var type = o.Str("type");
        if (type != null && type is not ("text" or "input_text" or "output_text")) return null;
        foreach (var key in new[] { "text", "output_text", "content" })
            if (o.Get(key) is JsonValue v && v.TryGetValue(out string? _)) return key;
        return null;
    }

    /// Removes trailing Hermes turn-context text parts from a multimodal content array while preserving image parts.
    public static bool StripTurnContextFromParts(JsonArray parts)
    {
        var changed = false;
        for (var i = parts.Count - 1; i >= 0; i--)
        {
            var part = parts[i];
            if (part is JsonObject img && AttachmentHydration.IsImagePart(img)) continue;
            if (part is JsonValue sv && sv.TryGetValue(out string? s))
            {
                var clean = StrippingTurnContext(s);
                if (string.IsNullOrWhiteSpace(clean))
                {
                    if (clean != s) { parts.RemoveAt(i); changed = true; continue; }
                    break;
                }
                if (clean != s) { parts[i] = clean; changed = true; }
                break;
            }
            if (part is JsonObject obj && TextPartKey(obj) is { } key
                && obj.Get(key) is JsonValue tv && tv.TryGetValue(out string? ts))
            {
                var clean = StrippingTurnContext(ts);
                if (string.IsNullOrWhiteSpace(clean))
                {
                    if (clean != ts) { parts.RemoveAt(i); changed = true; continue; }
                    break;
                }
                if (clean != ts) { obj[key] = clean; changed = true; }
                break;
            }
            break;
        }
        return changed;
    }

    /// Trims appended multimodal turn context using `display_metadata.typed_ask` when structurally verified.
    public static JsonNode? ApplyingTypedAsk(JsonNode? content, string typedAsk)
    {
        if (content is JsonArray parts)
        {
            var hasImage = parts.OfType<JsonObject>().Any(AttachmentHydration.IsImagePart);
            if (typedAsk.Length == 0)
            {
                if (!hasImage) return content;
                var keptImages = new JsonArray();
                foreach (var p in parts)
                    if (p is JsonObject img && AttachmentHydration.IsImagePart(img)) keptImages.Add(img.DeepClone());
                return keptImages.Count == parts.Count ? content : keptImages;
            }
            var joined = "";
            int? matchedIndex = null;
            for (var idx = 0; idx < parts.Count; idx++)
            {
                var p = parts[idx];
                if (p is JsonObject img && AttachmentHydration.IsImagePart(img)) continue;
                string? text = null;
                if (p is JsonValue sv && sv.TryGetValue(out string? s)) text = s;
                else if (p is JsonObject o && TextPartKey(o) is { } k && o.Get(k) is JsonValue kv && kv.TryGetValue(out string? ks)) text = ks;
                if (text == null) return content;
                if (text.Length > 0) joined = joined.Length == 0 ? text : joined + "\n" + text;
                if (joined == typedAsk) { matchedIndex = idx; break; }
                if (joined.Length > typedAsk.Length) return content;
            }
            if (matchedIndex is not { } cut) return content;
            var kept = new JsonArray();
            for (var idx = 0; idx <= cut; idx++) kept.Add(parts[idx]?.DeepClone());
            for (var idx = cut + 1; idx < parts.Count; idx++)
                if (parts[idx] is JsonObject img && AttachmentHydration.IsImagePart(img)) kept.Add(img.DeepClone());
            return kept.Count == parts.Count ? content : kept;
        }
        if (content is JsonValue strVal && strVal.TryGetValue(out string? raw))
        {
            if (typedAsk.Length == 0)
            {
                var m = LeadingImagePlaceholderRe.Match(raw);
                if (!m.Success) return content;
                var rest = raw[(m.Index + m.Length)..];
                if (string.IsNullOrWhiteSpace(rest)
                    || rest.Contains("@image:", StringComparison.Ordinal)
                    || rest.Contains("[Image attached at:", StringComparison.Ordinal)
                    || rest.Contains("MEDIA:", StringComparison.Ordinal))
                    return content;
                return JsonValue.Create(m.Value);
            }
            if (!raw.StartsWith(typedAsk, StringComparison.Ordinal)) return content;
            if (raw.Length <= typedAsk.Length) return content;
            var nextChar = raw[typedAsk.Length];
            if (nextChar is not ('\n' or '\r')) return content;
            var restStr = raw[typedAsk.Length..].TrimStart('\r', '\n');
            var pm = LeadingImagePlaceholderRe.Match(restStr);
            if (!pm.Success) return content;
            var trailing = restStr[(pm.Index + pm.Length)..];
            if (string.IsNullOrWhiteSpace(trailing)
                || restStr.Contains("@image:", StringComparison.Ordinal)
                || restStr.Contains("[Image attached at:", StringComparison.Ordinal)
                || restStr.Contains("MEDIA:", StringComparison.Ordinal))
                return content;
            return JsonValue.Create(typedAsk);
        }
        return content;
    }

    /// Removes a leading gateway routing-origin header from a message body.
    public static string StripOrigin(string text)
    {
        var m = OriginRe.Match(text);
        return m.Success ? text[(m.Index + m.Length)..] : text;
    }

    private static JsonObject NormalizeRow(JsonObject row)
    {
        var record = (JsonObject)row.DeepClone();
        var text = record.Str("content") ?? Coerce(record.Get("content"));
        var kind = record.Str("display_kind");
        var role = record.Str("role");

        // Hermes can persist session.steer with the model-facing envelope. A pasted example
        // on an ordinary row must remain intact, even when it looks exactly like this marker.
        if (role == "user" && kind == "steer")
        {
            const string end = "\n[/OUT-OF-BAND USER MESSAGE]";
            foreach (var key in new[] { "content", "display_content" })
            {
                if (record.Str(key) is not { } raw || !raw.StartsWith("[OUT-OF-BAND USER MESSAGE", StringComparison.Ordinal)
                    || !raw.EndsWith(end, StringComparison.Ordinal)) continue;
                int newline = raw.IndexOf('\n');
                if (newline > 0 && raw[newline - 1] == ']' && newline + 1 < raw.Length - end.Length)
                    record[key] = raw[(newline + 1)..^end.Length];
            }
            return record;
        }

        if (role is "user" or "system" && TimelineNotes.IsTaskSnapshot(Coerce(record.Get("display_content") ?? record.Get("content"))))
        {
            record["display_kind"] = "hidden";
            return record;
        }

        // [botdm] Keep bot DM runner notes as plain user rows so BotDMs.Resolve turns them into the other bot's reply.
        if (kind is "internal_notification" or "process_complete")
        {
            var body = text.TrimStart();
            if (body.StartsWith("[IMPORTANT: ", StringComparison.Ordinal) && BotDMs.IsDelivery(body))
            {
                record.Remove("display_kind");
                return record;
            }
        }

        if (kind is "internal_notification" or "async_delegation_complete")
        {
            // #612: strip gateway routing header and turn context BEFORE checking for bot-to-bot or cron deliveries,
            // otherwise they fall through to "Background update" and misclassify or fold replies into an earlier bot talk.
            var stripped = StripOrigin(StrippingTurnContext(text));
            var body = stripped.TrimStart();
            if (CronDeliveries.MayBeCron(body) && CronDeliveries.Parse(body) != null)
            {
                record.Remove("display_kind");
                record.Remove("display_content");
                record["content"] = body;
                return record;
            }
            if (TimelineNotes.IsScheduledWake(body))
            {
                var wakeMeta = record.Obj("display_metadata")?.DeepClone() as JsonObject;
                if (wakeMeta != null && string.Equals(wakeMeta.Text("display_text")?.Trim(), "Background update", StringComparison.OrdinalIgnoreCase))
                {
                    wakeMeta.Remove("display_text");
                    if (wakeMeta.Count == 0) record.Remove("display_metadata");
                    else record["display_metadata"] = wakeMeta;
                }
                record["display_kind"] = "scheduled_wake";
                record.Remove("display_content");
                record["content"] = body;
                return record;
            }
            if (DeliveryMessages.MayBeDelivery(body) && DeliverySender.Parse(body) != null)
            {
                record.Remove("display_kind");
                record.Remove("display_content");
                record["content"] = body;
                return record;
            }
            if (kind == "internal_notification")
            {
                var meta = record.Obj("display_metadata")?.DeepClone() as JsonObject ?? [];
                if (body.StartsWith("[IMPORTANT: ", StringComparison.Ordinal))
                {
                    record["display_kind"] = "process_complete";
                    record["display_metadata"] = meta;
                    return record;
                }
                if (meta.Text("display_text") == null)
                {
                    if (body.StartsWith("[ASYNC DELEGATION", StringComparison.Ordinal))
                    {
                        var sm = SubagentBatchRe.Match(body);
                        if (sm.Success && int.TryParse(sm.Groups[1].Value, out var count))
                            meta["task_count"] = count;
                        else
                            meta["display_text"] = "Helpers finished";
                    }
                    else
                    {
                        meta["display_text"] = "Background update";
                    }
                }
                record["display_kind"] = "async_delegation_complete";
                record["display_metadata"] = meta;
                return record;
            }
        }

        if (role == "user" && kind != "hidden")
        {
            foreach (var key in new[] { "content", "display_content" })
            {
                if (record.Get(key) is JsonValue jv && jv.TryGetValue(out string? s))
                {
                    var cleaned = StrippingTurnContext(StripOrigin(s));
                    if (cleaned != s) record[key] = cleaned;
                }
                else if (record.Get(key) is JsonArray arr)
                {
                    StripTurnContextFromParts(arr);
                }
            }
            if (record.Get("display_content") == null
                && DisplayMeta(record)?.Get("typed_ask") is JsonValue tv
                && tv.TryGetValue(out string? typedAsk))
            {
                var cur = record.Get("content");
                var clean = ApplyingTypedAsk(cur, typedAsk);
                if (!ReferenceEquals(clean, cur)) record["content"] = clean;
            }
        }

        return record;
    }

    public static List<ChatMessage> Fold(IEnumerable<JsonNode?> rows, int pageSeq = 0)
    {
        var output = new List<ChatMessage>();
        List<ChatPart>? turn = null;
        string? turnId = null;
        long? turnRow = null;
        long? turnLastRow = null;
        DateTimeOffset? turnTime = null;
        DateTimeOffset? turnLatestTime = null;
        var generatedArgs = new Dictionary<string, JsonNode?>(); // image_generate calls' arguments, by call id

        IReadOnlyList<MessageReaction> turnReactions = [];
        long? turnWordsRow = null;
        long? turnMineReactionRow = null;

        void NoteTurnTime(DateTimeOffset? at)
        {
            if (at is { } t && (turnLatestTime is not { } cur || t > cur)) turnLatestTime = t;
        }

        void NoteTurnRow(long? row)
        {
            if (row is { } r && (turnLastRow is not { } cur || r > cur)) turnLastRow = r;
        }

        void Flush()
        {
            if (turn is { Count: > 0 })
            {
                DateTimeOffset? latest = turnTime is { } first && turnLatestTime is { } end && (end - first).TotalSeconds > 0.5
                    ? (DateTimeOffset?)end : null;
                output.Add(new ChatMessage(turnId!, Role.Assistant, SealTools(turn), turnTime, turnRow,
                    Reactions: turnReactions.Count > 0 ? turnReactions : null, ReactionRow: turnMineReactionRow ?? turnWordsRow,
                    LatestTimestamp: latest) { LastRowId = turnLastRow ?? turnRow });
            }
            turn = null; turnId = null; turnRow = null; turnLastRow = null; turnTime = null; turnLatestTime = null;
            turnReactions = []; turnWordsRow = null; turnMineReactionRow = null;
        }

        var index = 0;
        foreach (var rawRow in rows)
        {
            var i = index++;
            if (rawRow is not JsonObject rawObj) continue;
            var r = NormalizeRow(rawObj);
            var kind = r.Str("display_kind");
            if (kind == "hidden") continue;
            var role = r.Str("role");
            var rowId = r.Int("row_id") ?? r.Int("id");
            var time = r.UnixTime("timestamp");
            string Id(string k) => rowId is { } id ? $"stored-row-{id}-{k}" : $"history-page-{pageSeq}-{i}-{k}";

            if (kind == "plugin_card")
            {
                Flush();
                var meta = DisplayMeta(r);
                var nested = meta.Obj("plugin_card");
                var pluginId = nested.Str("plugin_id") ?? meta.Str("plugin_id") ?? r.Str("plugin_id") ?? "";
                var cardId = nested.Str("card_id") ?? meta.Str("card_id") ?? r.Str("card_id") ?? "";
                var displayText = meta.Str("display_text")?.Trim()
                    ?? nested.Str("display_text")?.Trim()
                    ?? meta.Str("text")?.Trim()
                    ?? nested.Str("text")?.Trim()
                    ?? RowText(r);
                var card = new PluginCard(pluginId, cardId,
                    string.IsNullOrWhiteSpace(displayText) ? null : displayText,
                    nested?.Get("payload")?.DeepClone() ?? meta?.Get("payload")?.DeepClone() ?? r.Get("payload")?.DeepClone());
                var shownText = string.IsNullOrWhiteSpace(displayText)
                    ? (pluginId.Length > 0 ? $"Card from {pluginId}" : "Plugin card")
                    : displayText;
                output.Add(new ChatMessage(Id("plugin-card"), Role.System, [new TextPart(shownText)], time, rowId)
                {
                    PluginCard = card,
                });
                continue;
            }
            if (kind == "content_refused")
            {
                Flush();
                var text = RowText(r);
                var meta = DisplayMeta(r);
                var block = meta.Obj("content_refused");
                var notice = block.Str("notice")?.Trim()
                    ?? meta.Str("notice")?.Trim()
                    ?? meta.Str("reason")?.Trim()
                    ?? "Message withheld by safety filter";
                var parts = text.Length > 0 ? new ChatPart[] { new TextPart(text) } : new ChatPart[] { new TextPart(notice) };
                output.Add(new ChatMessage(Id("refused"), Role.System, parts, time, rowId)
                {
                    ContentRefusedNotice = notice,
                });
                continue;
            }
            if (kind == "model_switch" || (kind != null && NoticeKinds.Contains(kind)) || role == "system")
            {
                Flush();
                var rawText = RowText(r);
                var meta = r.Obj("display_metadata");
                string text;
                string? job = null;
                switch (kind)
                {
                    case "model_switch":
                        text = TimelineNotes.IsModelSwitch(rawText) ? TimelineNotes.ModelSwitchLabel(rawText) : "Model changed";
                        break;
                    case "auto_continue":
                        text = "resumed interrupted turn";
                        break;
                    case "personality_switch":
                        text = "personality changed";
                        break;
                    case "async_delegation_complete":
                        text = meta.Text("display_text")
                            ?? (meta.Int("task_count") is { } tc ? $"{tc} helper{(tc == 1 ? "" : "s")} finished" : "Helpers finished");
                        break;
                    case "process_complete":
                        text = CronDeliveries.ProcessNote(rawText) is { } pw && TimelineNotes.ProcessHeadline(pw) is { } split
                            ? split.Headline
                            : meta.Text("display_text") ?? (rawText.Length > 0 ? rawText : "background process finished");
                        break;
                    case "scheduled_wake":
                    case "loop_wakeup":
                        text = meta.Text("display_text") ?? meta.Text("title")
                            ?? TimelineNotes.ScheduledWake(rawText)?.Title
                            ?? (kind == "loop_wakeup" ? "Loop wakeup" : "Scheduled check");
                        job = text;
                        break;
                    default:
                        text = rawText;
                        break;
                }
                if (text.Length > 0)
                    output.Add(new ChatMessage(Id("system"), Role.System, [new TextPart(text)], time, rowId) { Job = job });
                continue;
            }
            switch (role)
            {
                case "user":
                    Flush();
                    var mine = MessageReactions.FromRow(r);
                    output.Add(new ChatMessage(Id("user"), Role.User, AttachmentHydration.UserParts(RowText(r), r.Get("content")),
                        time, rowId, Reactions: mine.Count > 0 ? mine : null, ReactionRow: rowId));
                    break;
                case "assistant":
                    if (turn == null) { turn = []; turnId = Id("assistant"); turnRow = rowId; turnTime = time; turnLatestTime = time; }
                    else NoteTurnTime(time);
                    NoteTurnRow(rowId);
                    if (Reasoning(r) is { } reasoning) turn.Add(new ReasoningPart(reasoning));
                    var answer = RowText(r);
                    if (answer.Length > 0) { turn.AddRange(AttachmentHydration.ReplyParts(answer)); turnWordsRow = rowId ?? turnWordsRow; }
                    var rowReactions = MessageReactions.FromRow(r);
                    turnReactions = MessageReactions.Merge(turnReactions, rowReactions);
                    if (rowId != null && rowReactions.Any(x => x.IsMine)) turnMineReactionRow = rowId;
                    var calls = r.Arr("tool_calls") ?? [];
                    for (var c = 0; c < calls.Count; c++)
                    {
                        var call = calls[c];
                        var fn = call.Obj("function");
                        var id = call.Text("id") ?? call.Text("tool_call_id") ?? $"stored-tool-{c}";
                        if (turn.OfType<ToolPart>().Any(t => t.Call.Id == id)) id = $"{id}-{turnId}-{c}";
                        var name = call.Text("name") ?? call.Text("tool_name") ?? fn.Text("name") ?? "tool";
                        var rawArgs = fn?.Get("arguments") ?? call.Get("arguments") ?? call.Get("args") ?? call.Get("input");
                        if (UnwrapDeferredCall(name, rawArgs) is { } unwrapped)
                        {
                            name = unwrapped.Name;
                            rawArgs = unwrapped.Args;
                        }
                        if (name == GeneratedImages.ToolName) generatedArgs[id] = rawArgs;
                        turn.Add(new ToolPart(new ToolCall(id, name, ArgsText(rawArgs), null, ToolState.Running,
                            ArgsJson: WholeCardArgsJson(name, rawArgs))));
                    }
                    break;
                case "tool":
                    if (turn == null) { turn = []; turnId = Id("tools"); turnRow = rowId; turnTime = time; turnLatestTime = time; }
                    else NoteTurnTime(time);
                    NoteTurnRow(rowId);
                    PairResult(turn, r);
                    GeneratedImages.Apply(turn, r, generatedArgs);
                    break;
            }
        }
        Flush();
        return output;
    }

    /// display_content ?? content || text || context || name. Parts arrays join their text parts.
    public static string RowText(JsonObject r)
    {
        var v = r.Get("display_content") ?? r.Get("content");
        var s = Coerce(v);
        if (s.Length == 0) s = r.Text("text") ?? r.Text("context") ?? "";
        return s.Trim();
    }

    public static string Coerce(JsonNode? v) => v switch
    {
        JsonArray a => string.Concat(a.Select(p => p is JsonObject o ? o.Str("text") ?? o.Str("output_text") ?? "" : J.AsString(p) ?? "")),
        JsonObject o => o.Str("text") ?? o.Str("output_text") ?? "",
        _ => J.AsString(v) ?? "",
    };

    private static string? Reasoning(JsonObject r) =>
        r.Text("display_reasoning") ?? r.Text("reasoning") ?? r.Text("reasoning_content");

    private static void PairResult(List<ChatPart> turn, JsonObject r)
    {
        var callId = r.Text("tool_call_id");
        var name = r.Text("tool_name") ?? r.Text("name");
        for (var i = 0; i < turn.Count; i++)
        {
            if (turn[i] is not ToolPart { Call: { State: ToolState.Running } call }) continue;
            if (callId != null ? call.Id != callId : name != null && call.Name != name) continue;
            var content = Coerce(r.Get("content"));
            turn[i] = new ToolPart(call with { State = ToolState.Done, Summary = Summary(content), ResultText = Bounded(content) });
            return;
        }
    }

    /// Tool calls still open at the end of history are settled "Result unavailable".
    private static List<ChatPart> SealTools(List<ChatPart> parts) => [.. parts.Select(p =>
        p is ToolPart { Call.State: ToolState.Running } t
            ? new ToolPart(t.Call with { State = ToolState.Done, Summary = t.Call.Summary ?? "Result unavailable" }) : p)];

    /// <summary>
    /// Unwraps a deferred `tool_call` wrapper when it contains a single inner call (`calls` array of 1,
    /// `calls` object, stringified `calls`, or top-level `{name, arguments}`). Multi-call batches stay wrapped.
    /// </summary>
    public static (string Name, JsonNode? Args)? UnwrapDeferredCall(string name, JsonNode? rawArgs)
    {
        if (name != "tool_call" || rawArgs == null) return null;
        var obj = rawArgs as JsonObject;
        if (obj == null && rawArgs is JsonValue sv && sv.TryGetValue(out string? s))
            obj = J.Parse(s) as JsonObject;
        if (obj == null) return null;

        JsonObject? entry = null;
        if (obj.Get("calls") is { } callsNode)
        {
            var resolved = callsNode;
            if (resolved is JsonValue cv && cv.TryGetValue(out string? cs))
                resolved = J.Parse(cs) ?? resolved;
            if (resolved is JsonArray arr)
                entry = arr.Count == 1 ? arr[0] as JsonObject : null;
            else if (resolved is JsonObject single)
                entry = single;
        }
        else
        {
            entry = obj;
        }

        if (entry == null) return null;
        var innerName = entry.Str("name")?.Trim();
        if (string.IsNullOrEmpty(innerName) || innerName == "tool_call") return null;

        var innerArgs = entry.Get("arguments");
        if (innerArgs is JsonValue av && av.TryGetValue(out string? argsStr) && J.Parse(argsStr) is { } parsedArgs)
            innerArgs = parsedArgs;
        return (innerName, innerArgs);
    }

    /// Whole-args serialization for interactive cards (Ask/Draft/Shopping/Travel), falling back to ArgsJson.
    public static string? WholeCardArgsJson(string name, JsonNode? rawArgs)
    {
        var obj = rawArgs as JsonObject
            ?? (rawArgs is JsonValue jv && jv.TryGetValue(out string? s) ? J.Parse(s) as JsonObject : null);
        return Asks.AskCards.WholeArgsText(name, obj)
            ?? Drafts.DraftCards.WholeArgsText(name, obj)
            ?? Shopping.ShoppingCards.WholeArgsText(name, obj)
            ?? Travel.TravelCards.WholeArgsText(name, obj)
            ?? ArgsJson(rawArgs);
    }

    /// Arguments arrive as a JSON string, an object, or text. Show the most telling value: command, path, query, url.
    public static string? ArgsText(JsonNode? args)
    {
        var node = args is JsonValue v && v.TryGetValue(out string? s) ? J.Parse(s) ?? args : args;
        if (node is JsonObject o)
        {
            foreach (var key in new[] { "command", "cmd", "path", "file_path", "query", "url", "pattern", "code" })
                if (o.Text(key) is { } val) return val;
            return o.Count == 0 ? null : o.ToJsonString(new JsonSerializerOptions { WriteIndented = false });
        }
        return J.AsString(node)?.Trim() is { Length: > 0 } t ? t : null;
    }

    /// The arguments as JSON text, the way HermesKit's ToolCall.argsText keeps them: a JSON string's own text, an
    /// object's JSON. The step wording (RunSummary) reads its keys.
    public static string? ArgsJson(JsonNode? args) => args switch
    {
        null => null,
        JsonValue v when v.TryGetValue(out string? s) => s.Length > 0 ? s : null,
        _ => args.ToJsonString(),
    };

    /// A result kept for the step sheet: at most 64 KB (the sheet shows the head of a big output).
    public static string? Bounded(string? text) =>
        string.IsNullOrEmpty(text) ? null : text.Length > 65_536 ? text[..65_536] : text;

    private static JsonObject? DisplayMeta(JsonObject row)
    {
        if (row.Obj("display_metadata") is { } obj) return obj;
        if (row.Str("display_metadata") is { Length: > 0 } raw && J.Parse(raw) is JsonObject parsed) return parsed;
        return null;
    }

    /// A short line for a finished tool: stdout's first line, an error, or the text's first line.
    public static string? Summary(string? result)
    {
        if (string.IsNullOrWhiteSpace(result)) return null;
        var j = J.Parse(result);
        var text = j is JsonObject o
            ? o.Text("error") ?? o.Text("output") ?? o.Text("stdout") ?? o.Text("result") ?? o.Text("content") ?? result
            : result;
        return ToolCall.FirstLine(text, 120);
    }
}
