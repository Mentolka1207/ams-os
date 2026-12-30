namespace Ams;

/// <summary>Строка списка файлов.</summary>
sealed class Entry
{
    public required string Path { get; init; }
    public required string Name { get; init; }
    public required string Icon { get; init; }
    public bool IsFolder { get; init; }
    public long Bytes { get; init; }
    public DateTime Time { get; init; }
    public Trash.Item? Deleted { get; init; }
    public double Opacity { get; init; } = 1;

    /// <summary>Файл для уменьшенной картинки, у папок его нет.</summary>
    public string Preview => IsFolder ? "" : Path;

    /// <summary>То же, но только для картинок: остальные файлы незачем и открывать.</summary>
    public string Picture => !IsFolder && Pictures.Is(Name) ? Path : "";

    public string Size => IsFolder ? "" : Names.Size(Bytes);
    public string Date => Time == default ? "" : Time.ToString("dd.MM.yyyy HH:mm");

    public static Entry From(FileSystemInfo info, bool pale)
    {
        // Ссылка на папку открывается как папка. У битой ссылки цели нет, она остаётся файлом.
        var link = info.LinkTarget != null;
        var folder = link ? Directory.Exists(info.FullName) : info is DirectoryInfo;
        long bytes = 0;
        DateTime time = default;
        try
        {
            bytes = folder ? 0 : new FileInfo(info.FullName).Length;
            time = info.LastWriteTime;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        return new()
        {
            Path = info.FullName,
            Name = info.Name,
            IsFolder = folder,
            Icon = link ? "link" : folder ? "folder" : Pictures.Is(info.Name) ? "picture" : "file",
            Bytes = bytes,
            Time = time,
            Opacity = pale ? 0.45 : info.Name.StartsWith('.') ? 0.7 : 1,
        };
    }

    public static Entry From(Trash.Item item)
    {
        var folder = Native.Stat(item.File).Kind == Native.Kind.Folder;
        return new()
        {
            Path = item.File,
            Name = item.Name,
            IsFolder = folder,
            Icon = folder ? "folder" : Pictures.Is(item.Name) ? "picture" : "file",
            Bytes = folder ? 0 : new FileInfo(item.File) is { Exists: true } file ? file.Length : 0,
            Time = item.Deleted,
            Deleted = item,
        };
    }
}

/// <summary>Место в боковом списке.</summary>
sealed record Place(string Name, string Path, string Icon);

/// <summary>Скопированные и вырезанные файлы. Лежат в файле сеанса, поэтому вставить их можно и в другом окне.</summary>
static class FileClipboard
{
    static string Store => System.IO.Path.Combine(Environment.GetEnvironmentVariable("XDG_RUNTIME_DIR") is { Length: > 0 } folder
        ? folder : System.IO.Path.GetTempPath(), "ams-files-clipboard");

    public static void Set(bool move, IEnumerable<string> paths) =>
        File.WriteAllLines(Store, [move ? "move" : "copy", .. paths.Select(Uri.EscapeDataString)]);

    public static (bool Move, string[] Paths) Get()
    {
        try
        {
            var lines = File.ReadAllLines(Store);
            return lines.Length == 0 ? (false, []) : (lines[0] == "move", lines[1..].Select(Uri.UnescapeDataString).ToArray());
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            return (false, []);
        }
    }

    public static void Clear() => File.Delete(Store);
}
