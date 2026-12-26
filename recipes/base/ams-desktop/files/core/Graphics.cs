using System.Diagnostics;

namespace Ams;

enum GraphicsChoice { Auto, Saving, Power }

/// <summary>Видеокарта из ответа graphics cards. Kind: saving, power или other.</summary>
sealed record GraphicsCard(string Address, string Kind, string Driver, string Name);

/// <summary>
/// На какой видеокарте работает программа из меню. Выбор читает /usr/lib/ams/graphics, через него программы запускает fuzzel.
/// В строке файла saving или power и имя файла .desktop без окончания. Нет строки: авто.
/// </summary>
sealed class Graphics(string path)
{
    public const string Tool = "/usr/lib/ams/graphics";
    static readonly (GraphicsChoice Choice, string Word)[] Words = [(GraphicsChoice.Saving, "saving"), (GraphicsChoice.Power, "power")];

    public static Graphics User { get; } = new(Path.Combine(Path.GetDirectoryName(ShellConfig.User.Path)!, "graphics"));

    /// <summary>Видеокарты, на которых можно рисовать. Выбирать есть из чего, если их две.</summary>
    public static List<GraphicsCard> Cards()
    {
        try
        {
            using var process = Process.Start(new ProcessStartInfo(Tool, ["cards"]) { RedirectStandardOutput = true })!;
            return Parse(process.StandardOutput.ReadToEnd());
        }
        catch (Exception error) when (error is System.ComponentModel.Win32Exception or IOException) { return []; }
    }

    public static List<GraphicsCard> Parse(string text) =>
        [.. text.Split('\n').Select(line => line.Split('\t')).Where(parts => parts.Length == 4).Select(parts => new GraphicsCard(parts[0], parts[1], parts[2], parts[3]))];

    /// <summary>Запуск программы, такой же, как из меню. С setsid она не закроется вместе с нашим окном.</summary>
    public static ProcessStartInfo Launch(MenuProgram program)
    {
        string[] tool = File.Exists(Tool) ? [Tool, "start"] : [];
        return new("/usr/bin/setsid", ["--fork", .. tool, .. program.Command]) { WorkingDirectory = Places.Home, Environment = { ["FUZZEL_DESKTOP_FILE_ID"] = program.Id + ".desktop" } };
    }

    public Dictionary<string, GraphicsChoice> Load()
    {
        string[] lines;
        try { lines = File.ReadAllLines(path); }
        catch (Exception error) when (error is FileNotFoundException or DirectoryNotFoundException) { return []; }
        var found = new Dictionary<string, GraphicsChoice>();
        foreach (var line in lines)
            foreach (var (choice, word) in Words)
                if (line.StartsWith(word + " "))
                    // Действует первая строка, как и в самом скрипте.
                    found.TryAdd(line[(word.Length + 1)..].Trim(), choice);
        return found;
    }

    public void Set(string program, GraphicsChoice choice)
    {
        var all = Load();
        all.Remove(program);
        if (choice != GraphicsChoice.Auto)
            all[program] = choice;
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllLines(path + ".new", all.OrderBy(pair => pair.Key, StringComparer.Ordinal).Select(pair => $"{Words.First(word => word.Choice == pair.Value).Word} {pair.Key}"));
        File.Move(path + ".new", path, overwrite: true);
    }
}
