using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Ams;

/// <summary>
/// Тема: десять цветов в файле JSON. Те же правила проверяет панель, см. ams-shell, common/Theme.qml.
/// Файл с любой ошибкой не принимается целиком, вместо него работает тёмная тема.
/// </summary>
sealed record ColorTheme(string Id, string Name, bool Light, IReadOnlyDictionary<string, string> Colors)
{
    public static readonly string[] Keys = ["night", "surface", "raised", "hover", "line", "text", "muted", "accent", "warm", "danger"];

    /// <summary>Работает и тогда, когда файлов тем нет совсем.</summary>
    public static ColorTheme Dark { get; } = new("dark", "Тёмная", false, new Dictionary<string, string>
    {
        ["night"] = "#0b1220", ["surface"] = "#121b2c", ["raised"] = "#1e2a40", ["hover"] = "#2a3a57", ["line"] = "#2b3b58",
        ["text"] = "#e8eef7", ["muted"] = "#9fb0c8", ["accent"] = "#7fc8ff", ["warm"] = "#ffb86b", ["danger"] = "#ff8b8b",
    });

    public string this[string key] => Colors[key];

    /// <summary>Только #RRGGBB: запись с прозрачностью niri, Qt и Avalonia понимают по-разному.</summary>
    public static bool IsColor(string? text) => text is { Length: 7 } && text[0] == '#' && text.Skip(1).All(char.IsAsciiHexDigit);

    /// <summary>Имя файла без .json. Путь в настройках не принимаем.</summary>
    public static bool IsId(string id) => id != "" && id[0] != '.' && !id.Contains('/') && !id.Contains('\0');

    public static ColorTheme Parse(string id, string text)
    {
        static InvalidDataException Wrong(string what) => new(what);
        static string? Text(JsonElement parent, string key) =>
            parent.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() : null;
        try
        {
            using var file = JsonDocument.Parse(text);
            var root = file.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
                throw Wrong("это не тема");
            var light = Text(root, "base") switch { "light" => true, "dark" => false, _ => throw Wrong("base должно быть light или dark") };
            if (!root.TryGetProperty("colors", out var colors) || colors.ValueKind != JsonValueKind.Object)
                throw Wrong("нет списка colors");
            var name = Text(root, "name")?.Trim();
            return new(id, string.IsNullOrEmpty(name) ? id : name, light, Keys.ToDictionary(key => key, key =>
                Text(colors, key) is { } color && IsColor(color) ? color.ToLowerInvariant() : throw Wrong($"цвет {key} должен быть вида #1e2a40")));
        }
        catch (JsonException error) { throw Wrong($"ошибка в строке {error.LineNumber + 1}"); }
        // Половина суррогатной пары в строке.
        catch (InvalidOperationException) { throw Wrong("в файле испорченный текст"); }
    }

    public JsonObject ToJson()
    {
        var colors = new JsonObject();
        foreach (var key in Keys)
            colors[key] = Colors[key];
        return new() { ["name"] = Name, ["base"] = Light ? "light" : "dark", ["colors"] = colors };
    }

    // Цвета

    static int[] Parts(string color) => [.. Enumerable.Range(0, 3).Select(i => int.Parse(color.AsSpan(1 + i * 2, 2), NumberStyles.HexNumber))];

    /// <summary>Смесь двух цветов: 0 это первый, 1 второй.</summary>
    public static string Mix(string from, string to, double share) =>
        "#" + string.Concat(Parts(from).Zip(Parts(to), (a, b) => ((int)Math.Round(a + (b - a) * share)).ToString("x2")));

    /// <summary>Контраст по WCAG 2.2, от 1 до 21.</summary>
    public static double Contrast(string one, string two)
    {
        static double Light(string color)
        {
            var linear = Parts(color).Select(part => part / 255.0).Select(c => c <= 0.04045 ? c / 12.92 : Math.Pow((c + 0.055) / 1.055, 2.4)).ToArray();
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2];
        }
        var (a, b) = (Light(one), Light(two));
        return (Math.Max(a, b) + 0.05) / (Math.Min(a, b) + 0.05);
    }

    /// <summary>Пары текста и фона, которые трудно прочесть: меньше 4,5 к 1.</summary>
    public IEnumerable<(string Text, string Back, double Contrast)> Unreadable() =>
        from text in new[] { "text", "muted", "accent", "warm", "danger" }
        from back in new[] { "night", "surface", "raised", "hover" }
        let contrast = Contrast(Colors[text], Colors[back])
        where contrast < 4.5
        orderby contrast
        select (text, back, contrast);

    // Стекло. Панель считает так же, см. ams-shell, common/Theme.qml.

    /// <summary>Плотность слоёв, которые лежат на стеклянном окне: карточка, кнопка, то, что под мышью или выбрано.</summary>
    public const double CardShare = 0.5, RaisedShare = 0.6, HoverShare = 0.7;

    /// <summary>
    /// Плотность стеклянного окна и цвета надписей на нём. За стеклом могут быть любые обои, поэтому надписи сверяются с белыми и чёрными:
    /// цвет, которому не хватает контраста 4,5 к 1, сдвигается к цвету текста. Не хватает самому тексту: стекло становится плотнее.
    /// </summary>
    public (double Sheet, IReadOnlyDictionary<string, string> Text) Glass()
    {
        string[] Backs(double sheet) => [..
            from behind in new[] { "#000000", "#ffffff" }
            let window = Mix(behind, this["night"], sheet)
            from under in new[] { window, Mix(window, this["surface"], CardShare) }
            from back in new[] { under, Mix(under, this["raised"], RaisedShare), Mix(under, this["hover"], HoverShare) }
            select back];
        static double Worst(string color, string[] backs) => backs.Min(back => Contrast(color, back));
        var enough = Math.Min(4.5, Worst(this["text"], Backs(1)));
        var step = 37;
        while (step < 50 && Worst(this["text"], Backs(step / 50.0)) < enough)
            step++;
        var worst = Backs(step / 50.0);
        return (step / 50.0, new[] { "text", "muted", "accent", "warm", "danger" }.ToDictionary(key => key, key =>
            Enumerable.Range(0, 50).Select(i => Mix(this[key], this["text"], i / 50.0)).FirstOrDefault(color => Worst(color, worst) >= 4.5) ?? this["text"]));
    }

    // Файлы для программ, которые JSON не читают

    /// <summary>Рамки окон. Кроме цветов, ничего не меняет: выключенная рамка не включится.</summary>
    public string Niri() => $$"""
        // Создаёт ams-theme, правки пропадут. Тему выбирают в «Настройках».
        layout {
            focus-ring {
                active-color "{{this["accent"]}}"
                inactive-color "{{this["line"]}}"
                urgent-color "{{this["danger"]}}"
            }
            border {
                active-color "{{this["accent"]}}"
                inactive-color "{{this["line"]}}"
                urgent-color "{{this["danger"]}}"
            }
        }

        """;

    public string Fuzzel()
    {
        var text = new StringBuilder("# Создаёт ams-theme, правки пропадут. Тему выбирают в «Настройках».\n[colors]\n");
        foreach (var (key, color) in new[]
        {
            ("background", "night"), ("border", "line"), ("text", "text"), ("prompt", "muted"), ("placeholder", "muted"), ("input", "text"),
            ("match", "accent"), ("selection", "hover"), ("selection-text", "text"), ("selection-match", "accent"), ("counter", "muted"),
        })
            text.Append($"{key}={this[color][1..]}ff\n");
        return text.ToString();
    }

    /// <summary>Цвета Kitty. Шестнадцать цветов терминала: чего нет в теме, то подобрано под светлый или тёмный фон.</summary>
    public string Kitty()
    {
        var (green, purple, cyan) = Light ? ("#2b6e2f", "#7a3e9d", "#0b6b75") : ("#8fd694", "#cfa8ff", "#7fe0e0");
        // Чёрный и белый: на них пишут и ими пишут, поэтому оба видны на фоне темы.
        var black = Light ? this["text"] : this["line"];
        var text = new StringBuilder("# Создаёт ams-theme, правки пропадут. Тему выбирают в «Настройках».\n");
        foreach (var (key, color) in new[]
        {
            ("foreground", this["text"]), ("background", this["night"]), ("cursor", this["accent"]), ("cursor_text_color", this["night"]),
            ("selection_foreground", this["text"]), ("selection_background", this["hover"]), ("url_color", this["accent"]),
            ("wayland_titlebar_color", this["surface"]), ("active_border_color", this["accent"]), ("inactive_border_color", this["line"]),
            ("active_tab_foreground", this["text"]), ("active_tab_background", this["hover"]),
            ("inactive_tab_foreground", this["muted"]), ("inactive_tab_background", this["surface"]),
        })
            text.Append($"{key} {color}\n");
        string[] colors = [black, this["danger"], green, this["warm"], this["accent"], purple, cyan, this["muted"]];
        for (var i = 0; i < 16; i++)
            text.Append($"color{i} {(i == 8 ? Mix(this["muted"], this["night"], 0.25) : i == 15 ? this["text"] : colors[i % 8])}\n");
        return text.ToString();
    }
}

/// <summary>Готовые темы из /usr/share/ams/themes и свои из ~/.config/ams/themes.</summary>
sealed class Themes(ShellConfig config, string system = "/usr/share/ams/themes")
{
    public static Themes User { get; } = new(ShellConfig.User);

    /// <summary>Файлы для niri, fuzzel и Kitty. Они понимают только путь от домашней папки, XDG_CONFIG_HOME здесь не действует.</summary>
    public static string Generated => Path.Combine(Places.Home, ".config/ams/colors");

    public string Folder => Path.Combine(Path.GetDirectoryName(config.Path)!, "themes");

    string FileOf(string id) => Path.Combine(IsOwn(id) ? Folder : system, id + ".json");

    /// <summary>Свою тему можно менять. Имя готовой темы занято: файл с таким же именем в своей папке не действует.</summary>
    public bool IsOwn(string id) => !File.Exists(Path.Combine(system, id + ".json"));

    public ColorTheme Load(string id) => ColorTheme.IsId(id) ? ColorTheme.Parse(id, File.ReadAllText(FileOf(id))) : throw new InvalidDataException("неверное имя темы");

    static bool IsFileProblem(Exception error) => error is IOException or UnauthorizedAccessException or InvalidDataException;

    /// <summary>Все темы, сначала готовые. Файлы с ошибкой в список не входят, причины попадают в problems.</summary>
    public List<ColorTheme> List(List<string>? problems = null)
    {
        IEnumerable<ColorTheme> From(string folder, bool own)
        {
            if (!Directory.Exists(folder))
                yield break;
            foreach (var id in Directory.GetFiles(folder, "*.json").Select(file => Path.GetFileNameWithoutExtension(file)).Where(ColorTheme.IsId).Order(StringComparer.Ordinal))
            {
                ColorTheme? theme = null;
                try { theme = IsOwn(id) == own ? Load(id) : null; }
                catch (Exception error) when (IsFileProblem(error)) { problems?.Add($"{id}.json: {Native.Explain(error)}"); }
                if (theme != null)
                    yield return theme;
            }
        }
        var ready = From(system, false).ToList();
        if (ready.Count == 0)
            ready.Add(ColorTheme.Dark);
        return [.. ready, .. From(Folder, true).OrderBy(theme => theme.Name, Comparer<string>.Create(Names.Compare))];
    }

    /// <summary>Действующая тема. Если выбранная не читается, это тёмная, а в Problem написано почему.</summary>
    public (ColorTheme Theme, string? Problem) Current()
    {
        try { return (config.LoadTheme() is { Length: > 0 } id ? Load(id) : ColorTheme.Dark, null); }
        catch (Exception error) when (IsFileProblem(error)) { return (ColorTheme.Dark, Native.Explain(error)); }
    }

    public void Save(ColorTheme theme)
    {
        if (!ColorTheme.IsId(theme.Id) || !IsOwn(theme.Id))
            throw new InvalidDataException("готовую тему изменить нельзя");
        ShellConfig.Write(FileOf(theme.Id), theme.ToJson());
    }

    /// <summary>Копия под свободным именем, её уже можно менять.</summary>
    public ColorTheme Copy(ColorTheme theme, string name)
    {
        var word = new string([.. name.ToLowerInvariant().Select(c => char.IsLetterOrDigit(c) ? c : '-')]).Trim('-');
        // Имя файла в Linux не длиннее 255 байт, русская буква занимает два.
        word = word == "" ? "theme" : word[..Math.Min(word.Length, 60)];
        var id = word;
        for (var i = 2; !IsOwn(id) || Native.Stat(FileOf(id)).Kind != Native.Kind.Missing; i++)
            id = $"{word}-{i}";
        var copy = theme with { Id = id, Name = name };
        Save(copy);
        return copy;
    }

    /// <summary>Удаляемую тему сначала сменяет тёмная, чтобы настройки не указывали в пустоту.</summary>
    public void Delete(string id)
    {
        if (!ColorTheme.IsId(id) || !IsOwn(id))
            throw new InvalidDataException("готовую тему удалить нельзя");
        if (config.LoadTheme() == id)
            config.SetTheme(ColorTheme.Dark.Id);
        File.Delete(FileOf(id));
    }

    /// <summary>Цвета рамок niri, меню fuzzel и терминала Kitty. Пока тему не выбирали, файлов нет и действуют настройки самих программ.</summary>
    public void Generate(string? folder = null)
    {
        folder ??= Generated;
        var (theme, problem) = Current();
        var kitty = false;
        var chosen = problem == null && config.LoadTheme() != "";
        foreach (var (name, text) in new[] { ("niri.kdl", theme.Niri()), ("fuzzel.ini", theme.Fuzzel()), ("kitty.conf", theme.Kitty()) })
        {
            var file = Path.Combine(folder, name);
            if (!chosen)
            {
                if (File.Exists(file))
                {
                    File.Delete(file);
                    kitty |= name == "kitty.conf";
                }
                continue;
            }
            if (File.Exists(file) && File.ReadAllText(file) == text)
                continue;
            Directory.CreateDirectory(folder);
            File.WriteAllText(file + ".new", text);
            File.Move(file + ".new", file, overwrite: true);
            kitty |= name == "kitty.conf";
        }
        // niri и fuzzel замечают новый файл сами, а Kitty перечитывает настройки по сигналу.
        if (kitty && folder == Generated)
            Native.Signal("kitty", 10);
    }
}
