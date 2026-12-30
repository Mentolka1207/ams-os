using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Ams;

/// <summary>Какие файлы показывать: шаблоны имён и типы вроде image/*.</summary>
sealed record FileFilter(string Name, IReadOnlyList<string> Globs, IReadOnlyList<string> Types)
{
    static readonly Lazy<ILookup<string, string>> Known = new(() => LoadTypes("/usr/share/mime/globs2"));

    /// <summary>Шаблоны имён для каждого типа из общей базы. Строка файла: «50:image/png:*.png».</summary>
    static ILookup<string, string> LoadTypes(string file)
    {
        try
        {
            return File.ReadLines(file).Where(line => !line.StartsWith('#')).Select(line => line.Split(':')).Where(parts => parts.Length >= 3)
                .ToLookup(parts => parts[1], parts => parts[2]);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return Array.Empty<string>().ToLookup(name => name); }
    }

    /// <summary>Готовит фильтр: дальше имя сверяется только с шаблонами.</summary>
    public FileFilter Resolve(ILookup<string, string>? known = null) => Types.Count == 0 ? this : this with
    {
        Globs = [.. Globs, .. Types.SelectMany(type => type is "*/*" or "*" or "application/octet-stream" ? ["*"]
            : type.EndsWith("/*") ? (known ?? Known.Value).Where(group => group.Key.StartsWith(type[..^1])).SelectMany(group => group)
            : (known ?? Known.Value)[type])],
        Types = [],
    };

    public bool Matches(string name) => Globs.Any(glob => Match(glob, name));

    /// <summary>Шаблон как в оболочке: *, ? и набор букв в скобках. Регистр не важен.</summary>
    public static bool Match(ReadOnlySpan<char> glob, ReadOnlySpan<char> name)
    {
        while (glob.Length > 0)
        {
            if (glob[0] == '*')
            {
                glob = glob.TrimStart('*');
                if (glob.Length == 0)
                    return true;
                for (var i = 0; i <= name.Length; i++)
                    if (Match(glob, name[i..]))
                        return true;
                return false;
            }
            if (name.Length == 0)
                return false;
            var end = glob[0] == '[' && glob.Length > 2 ? glob[2..].IndexOf(']') + 2 : 0;
            if (end > 1)
            {
                var set = glob[1..end];
                var no = set[0] is '!' or '^';
                if (no)
                    set = set[1..];
                var found = false;
                for (var i = 0; i < set.Length; i++)
                    if (i + 2 < set.Length && set[i + 1] == '-')
                    {
                        found |= name[0] >= set[i] && name[0] <= set[i + 2];
                        i += 2;
                    }
                    else
                        found |= char.ToLowerInvariant(set[i]) == char.ToLowerInvariant(name[0]);
                if (found == no)
                    return false;
                glob = glob[(end + 1)..];
            }
            else if (glob[0] == '?' || char.ToLowerInvariant(glob[0]) == char.ToLowerInvariant(name[0]))
                glob = glob[1..];
            else
                return false;
            name = name[1..];
        }
        return name.Length == 0;
    }
}

/// <summary>Дополнительный вопрос программы. Без вариантов это галочка со значением true или false.</summary>
sealed record PortalChoice(string Id, string Label, IReadOnlyList<(string Id, string Label)> Options, string Initial);

/// <summary>Просьба программы из песочницы. Её передаёт /usr/lib/ams-portal/ams-portal, см. описания org.freedesktop.impl.portal.</summary>
sealed record PortalRequest(string Mode, string App, string Title, string Subtitle, string Body, string Accept, string Deny, bool Multiple, bool Folders,
    IReadOnlyList<FileFilter> Filters, int Filter, IReadOnlyList<PortalChoice> Choices, string Folder, string Name, IReadOnlyList<string> Files, IReadOnlyList<string> Apps)
{
    public static PortalRequest Parse(string text)
    {
        var root = JsonNode.Parse(text) as JsonObject ?? throw new InvalidDataException("просьба не разобрана");
        var options = root["options"] as JsonObject ?? [];
        string Text(JsonObject from, string key) => from[key] is JsonValue value && value.TryGetValue<string>(out var found) ? found : "";
        bool Flag(string key) => options[key] is JsonValue value && value.TryGetValue<bool>(out var found) && found;
        // Пути приходят массивом байтов с нулём в конце: имя файла в Linux не обязано быть текстом.
        static string Bytes(JsonNode? node) => node is JsonArray list ? Encoding.UTF8.GetString([.. list.Select(item => (byte)item!.GetValue<long>())]).TrimEnd('\0') : "";
        static string Item(JsonNode? node, int index) => node![index]!.GetValue<string>();
        static FileFilter Filter(JsonNode? node)
        {
            var rules = node![1]!.AsArray().Select(rule => (Kind: rule![0]!.GetValue<long>(), Text: Item(rule, 1))).ToList();
            return new(Item(node, 0), [.. rules.Where(rule => rule.Kind == 0).Select(rule => rule.Text)], [.. rules.Where(rule => rule.Kind == 1).Select(rule => rule.Text)]);
        }

        var filters = (options["filters"] as JsonArray ?? []).Select(Filter).ToList();
        var chosen = filters.Count > 0 ? 0 : -1;
        if (options["current_filter"] is JsonArray current)
        {
            var filter = Filter(current);
            chosen = filters.FindIndex(other => other.Name == filter.Name && other.Globs.SequenceEqual(filter.Globs) && other.Types.SequenceEqual(filter.Types));
            // Его нет в списке: тогда он идёт последним, ams-portal об этом знает.
            if (chosen < 0)
            {
                chosen = filters.Count;
                filters.Add(filter);
            }
        }
        var file = Bytes(options["current_file"]);
        return new(Text(root, "mode"), Text(root, "app"), Text(root, "title"), Text(root, "subtitle"), Text(root, "body"),
            Plain(Text(options, "accept_label") is { Length: > 0 } accept ? accept : Text(options, "grant_label")), Plain(Text(options, "deny_label")),
            Flag("multiple"), Flag("directory"), filters, chosen,
            [.. (options["choices"] as JsonArray ?? []).Select(node => new PortalChoice(Item(node, 0), Item(node, 1),
                [.. node![2]!.AsArray().Select(option => (Item(option, 0), Item(option, 1)))], Item(node, 3)))],
            file != "" ? Path.GetDirectoryName(file) ?? "" : Bytes(options["current_folder"]),
            file != "" ? Path.GetFileName(file) : Path.GetFileName(Text(options, root["mode"]?.GetValue<string>() == "app" ? "filename" : "current_name")),
            [.. (options["files"] as JsonArray ?? []).Select(node => Path.GetFileName(Bytes(node))).Where(name => name != "")],
            [.. (root["apps"] as JsonArray ?? []).Select(node => node!.GetValue<string>())]);
    }

    /// <summary>Подпись кнопки без отметки горячей клавиши: «_Open» это Open, «__» это одна черта.</summary>
    static string Plain(string label) => label.Replace("__", "\0").Replace("_", "").Replace('\0', '_');

    /// <summary>Адрес файла: каждая часть пути кодируется отдельно, поэтому годятся и пробелы, и решётка, и процент.</summary>
    public static string Address(string path) => "file://" + string.Join('/', path.Split('/').Select(Uri.EscapeDataString));

    public static string Answer(IEnumerable<string>? files, int filter, IEnumerable<(string Id, string Value)> choices, string? app = null)
    {
        using var stream = new MemoryStream();
        using (var json = new Utf8JsonWriter(stream))
        {
            json.WriteStartObject();
            if (files != null)
            {
                json.WriteStartArray("uris");
                foreach (var file in files)
                    json.WriteStringValue(Address(file));
                json.WriteEndArray();
            }
            if (filter >= 0)
                json.WriteNumber("filter", filter);
            json.WriteStartArray("choices");
            foreach (var (id, value) in choices)
            {
                json.WriteStartArray();
                json.WriteStringValue(id);
                json.WriteStringValue(value);
                json.WriteEndArray();
            }
            json.WriteEndArray();
            if (app != null)
                json.WriteString("app", app);
            json.WriteEndObject();
        }
        return Encoding.UTF8.GetString(stream.ToArray());
    }

    /// <summary>Светлая тема или тёмная и её главный цвет для программ в песочнице. Файл читает ams-portal.</summary>
    public static void WriteTheme(ColorTheme theme, string folder)
    {
        var file = Path.Combine(folder, "portal");
        var text = $"scheme={(theme.Light ? "light" : "dark")}\naccent={theme["accent"]}\n";
        if (File.Exists(file) && File.ReadAllText(file) == text)
            return;
        Directory.CreateDirectory(folder);
        File.WriteAllText(file + ".new", text);
        File.Move(file + ".new", file, overwrite: true);
    }
}
