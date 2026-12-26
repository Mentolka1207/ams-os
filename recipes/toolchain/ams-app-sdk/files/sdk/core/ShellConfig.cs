using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Ams;

/// <summary>Настройки оболочки ~/.config/ams/shell.json. Панель следит за файлом, изменения видны сразу.</summary>
sealed class ShellConfig(string path)
{
    public const int DefaultLockMinutes = 10;

    public static ShellConfig User { get; } = new(System.IO.Path.Combine(
        Environment.GetEnvironmentVariable("XDG_CONFIG_HOME") is { Length: > 0 } config ? config : System.IO.Path.Combine(Places.Home, ".config"),
        "ams/shell.json"));

    public string Path => path;

    /// <summary>Нет файла: пустые настройки. Файл с ошибкой: исключение, иначе запись стёрла бы чужие строки.</summary>
    JsonObject Read()
    {
        string text;
        try { text = File.ReadAllText(path); }
        catch (Exception error) when (error is FileNotFoundException or DirectoryNotFoundException) { return []; }
        if (string.IsNullOrWhiteSpace(text))
            return [];
        try
        {
            return JsonNode.Parse(text) as JsonObject ?? throw new InvalidDataException("в файле не настройки");
        }
        catch (JsonException error)
        {
            throw new InvalidDataException($"ошибка в строке {error.LineNumber + 1}");
        }
    }

    public (string Wallpaper, int LockAfterMinutes) Load()
    {
        var settings = Read();
        var wallpaper = settings["wallpaper"] is JsonValue text && text.TryGetValue(out string? file) ? file : "";
        var minutes = settings["lockAfterMinutes"] is JsonValue number && number.TryGetValue(out int value) ? value : DefaultLockMinutes;
        return (wallpaper, Math.Max(0, minutes));
    }

    /// <summary>Имя выбранной темы, пустое, если её не выбирали.</summary>
    public string LoadTheme() => Read()["theme"] is JsonValue text && text.TryGetValue(out string? id) ? id : "";

    /// <summary>Стеклянные окна и панель. Пока их не выключили, они есть.</summary>
    public bool LoadGlass() => Read()["glass"] is not JsonValue value || !value.TryGetValue(out bool glass) || glass;

    public void SetGlass(bool glass) => Set("glass", JsonValue.Create(glass));

    public void SetTheme(string id) => Set("theme", JsonValue.Create(id));

    public void SetWallpaper(string file) => Set("wallpaper", JsonValue.Create(file));

    public void SetLockAfterMinutes(int minutes) => Set("lockAfterMinutes", JsonValue.Create(minutes));

    /// <summary>Меняет одну строку, остальные сохраняет.</summary>
    void Set(string key, JsonNode? value)
    {
        var settings = Read();
        settings[key] = value;
        Write(path, settings);
    }

    /// <summary>Файл заменяется целиком: половину записи никто не прочтёт.</summary>
    public static void Write(string path, JsonNode content)
    {
        Directory.CreateDirectory(System.IO.Path.GetDirectoryName(path)!);
        // Если настройки лежат по ссылке, меняется сам файл, а ссылка остаётся.
        var target = Native.Stat(path).Kind == Native.Kind.Missing ? path : Native.RealPath(path);
        var temporary = target + ".new";
        using (var stream = File.Create(temporary))
        using (var writer = new Utf8JsonWriter(stream, new() { Indented = true, Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping }))
            content.WriteTo(writer);
        File.Move(temporary, target, overwrite: true);
    }
}
