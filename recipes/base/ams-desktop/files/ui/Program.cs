namespace Ams;

static class Program
{
    /// <summary>Одна программа на все окна: ams-desktop files [папка], settings и store [программа].</summary>
    [STAThread]
    static int Main(string[] args)
    {
        var program = args.FirstOrDefault() ?? "";
        var argument = args.Skip(1).FirstOrDefault() ?? "";
        switch (program)
        {
            case "theme": return ChooseTheme(argument);
            case "files": return App.Run("ams-files", () => new FilesWindow(argument));
            case "settings": return App.Run("ams-settings", () => new SettingsWindow());
            case "store": return App.Run("ams-store", () => new StoreWindow(argument));
        }
        Console.Error.WriteLine("Использование: ams-files [папка], ams-settings, ams-store [программа] или ams-theme [тема]");
        return 2;
    }

    /// <summary>
    /// ams-theme показывает список, ams-theme ИМЯ выбирает тему.
    /// ams-theme --apply вызывает панель: niri и fuzzel получают цвета темы, которую уже выбрали.
    /// </summary>
    static int ChooseTheme(string id)
    {
        try
        {
            var themes = Themes.User;
            if (id == "")
            {
                var problems = new List<string>();
                var (current, problem) = themes.Current();
                foreach (var theme in themes.List(problems))
                    Console.WriteLine($"{(theme.Id == current.Id ? '*' : ' ')} {theme.Id}  {theme.Name}");
                if (problem != null)
                    Console.Error.WriteLine($"Выбранная тема не читается: {problem}");
                foreach (var line in problems)
                    Console.Error.WriteLine(line);
                return 0;
            }
            if (id != "--apply")
            {
                themes.Load(id);
                ShellConfig.User.SetTheme(id);
            }
            themes.Generate();
            return 0;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidDataException)
        {
            Console.Error.WriteLine($"Тема не поменялась: {Native.Explain(error)}");
            return 1;
        }
    }
}
