namespace Ams;

/// <summary>Программа из меню: файл .desktop. Icon это имя значка или путь к нему.</summary>
sealed record MenuProgram(string Id, string Name, IReadOnlyList<string> Command, string Icon = "");

static class Programs
{
    /// <summary>
    /// Папки данных по порядку важности: сначала свои, потом Flatpak, потом системные. Программы Flatpak попадают сюда
    /// через XDG_DATA_DIRS, эту переменную сеансу задаёт сам flatpak.
    /// </summary>
    public static IReadOnlyList<string> DataFolders
    {
        get
        {
            static string Variable(string name, string other) => Environment.GetEnvironmentVariable(name) is { Length: > 0 } value ? value : other;
            return [Variable("XDG_DATA_HOME", Path.Combine(Places.Home, ".local/share")),
                .. Variable("XDG_DATA_DIRS", "/usr/local/share:/usr/share").Split(':', StringSplitOptions.RemoveEmptyEntries).Select(folder => folder.TrimEnd('/'))];
        }
    }

    static IEnumerable<string> Folders => DataFolders.Select(folder => Path.Combine(folder, "applications"));

    /// <summary>null, если такой программы нет, она скрыта или работает только в терминале.</summary>
    public static MenuProgram? Find(string id)
    {
        // Файл из первой папки закрывает собой остальные, даже если сам он прячет программу.
        var file = Folders.Select(folder => Path.Combine(folder, id + ".desktop")).FirstOrDefault(File.Exists);
        return file == null ? null : Read(file);
    }

    static MenuProgram? Read(string file)
    {
        try
        {
            var (name, icon) = ("", "");
            List<string> command = [];
            var inside = false;
            foreach (var line in File.ReadLines(file))
            {
                if (line.StartsWith('['))
                    inside = line == "[Desktop Entry]";
                else if (!inside)
                    continue;
                else if (line is "NoDisplay=true" or "Hidden=true" or "Terminal=true")
                    return null;
                else if (line.StartsWith("Name=") && name == "" || line.StartsWith("Name[ru]="))
                    name = line[(line.IndexOf('=') + 1)..];
                else if (line.StartsWith("Exec="))
                    command = Split(line[5..]);
                else if (line.StartsWith("Icon="))
                    icon = line[5..];
            }
            return name != "" && command.Count > 0 ? new(Path.GetFileNameWithoutExtension(file), name, command, icon) : null;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return null; }
    }

    static IEnumerable<string> Files(string folder)
    {
        try { return Directory.GetFiles(folder, "*.desktop"); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return []; }
    }

    public static List<MenuProgram> List() =>
        [.. Folders.SelectMany(Files).DistinctBy(Path.GetFileName).Select(Read).OfType<MenuProgram>().OrderBy(program => program.Name, Comparer<string>.Create(Names.Compare))];

    /// <summary>Файл PNG со значком или пустая строка. SVG программы AMS не рисуют.</summary>
    public static string IconFile(string icon)
    {
        if (icon.StartsWith('/'))
            return icon.EndsWith(".png") && File.Exists(icon) ? icon : "";
        if (icon == "" || icon.Contains('/'))
            return "";
        return DataFolders.SelectMany(folder => new[] { 128, 256, 64, 48, 512 }.Select(size => Path.Combine(folder, $"icons/hicolor/{size}x{size}/apps/{icon}.png")))
            .Concat(DataFolders.Select(folder => Path.Combine(folder, $"pixmaps/{icon}.png"))).FirstOrDefault(File.Exists) ?? "";
    }

    /// <summary>Строка Exec: слова, кавычки, обратная черта внутри них. Поля вида %f и %U не нужны, файл не передаём.</summary>
    static List<string> Split(string text)
    {
        List<string> words = [];
        var word = "";
        bool quoted = false, any = false;
        for (var i = 0; i < text.Length; i++)
        {
            var c = text[i];
            if (c == '"')
                (quoted, any) = (!quoted, true);
            else if (quoted && c == '\\' && i + 1 < text.Length)
                word += text[++i];
            else if (c == ' ' && !quoted)
            {
                if (word != "" || any)
                    words.Add(word);
                (word, any) = ("", false);
            }
            else if (c == '%' && i + 1 < text.Length)
                word += text[++i] == '%' ? "%" : "";
            else
                word += c;
        }
        if (word != "" || any)
            words.Add(word);
        return words;
    }
}
