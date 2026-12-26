namespace Ams;

/// <summary>Программа из меню: файл .desktop.</summary>
sealed record MenuProgram(string Id, string Name, IReadOnlyList<string> Command);

static class Programs
{
    public const string Folder = "/usr/share/applications";

    /// <summary>null, если такой программы нет, она скрыта или работает только в терминале.</summary>
    public static MenuProgram? Find(string id, string folder = Folder)
    {
        try
        {
            var name = "";
            List<string> command = [];
            var inside = false;
            foreach (var line in File.ReadLines(Path.Combine(folder, id + ".desktop")))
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
            }
            return name != "" && command.Count > 0 ? new(id, name, command) : null;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return null; }
    }

    public static List<MenuProgram> List(string folder = Folder)
    {
        try
        {
            return [.. Directory.EnumerateFiles(folder, "*.desktop").Select(file => Find(Path.GetFileNameWithoutExtension(file), folder))
                .OfType<MenuProgram>().OrderBy(program => program.Name, Comparer<string>.Create(Names.Compare))];
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return []; }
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
