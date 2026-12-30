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
            case "portal": return AnswerPortal();
            case "theme": return ChooseTheme(argument);
            case "files": return App.Run("ams-files", () => new FilesWindow(argument));
            case "settings": return App.Run("ams-settings", () => new SettingsWindow());
            case "store" when argument is "refresh" or "install" or "remove": return AskStore(string.Join(' ', args.Skip(1))).Result;
            case "store": return App.Run("ams-store", () => new StoreWindow(argument, args.Skip(2).FirstOrDefault() ?? ""));
        }
        Console.Error.WriteLine("Использование: ams-files [папка], ams-settings, ams-store [программа], ams-store flathub [программа] или ams-theme [тема]\n"
            + "Без окна: ams-store refresh, ams-store install программа, ams-store remove программа");
        return 2;
    }

    /// <summary>Окно для программы в песочнице: просьба из stdin, ответ в stdout. Вызывает его ams-portal. Без ответа это отказ.</summary>
    static int AnswerPortal()
    {
        PortalRequest request;
        try { request = PortalRequest.Parse(Console.In.ReadToEnd()); }
        catch (Exception error) when (error is System.Text.Json.JsonException or InvalidDataException or InvalidOperationException or NullReferenceException
            or FormatException or ArgumentException)
        {
            Console.Error.WriteLine("Просьба портала не разобрана: " + error.Message);
            return 2;
        }
        var answer = () => "";
        var code = App.Run("ams-portal", () =>
        {
            switch (request.Mode)
            {
                case "app": { var window = new AppsWindow(request); answer = () => window.Answer; return window; }
                case "access": { var window = new AccessWindow(request); answer = () => window.Answer; return window; }
                default: { var window = new ChooseWindow(request); answer = () => window.Answer; return window; }
            }
        });
        Console.WriteLine(answer());
        return code;
    }

    /// <summary>Та же просьба к службе, что и у окна, ответ в терминал.</summary>
    static async Task<int> AskStore(string request)
    {
        var problem = await new Store().Ask(request, line => Console.WriteLine(line + "…"));
        if (problem != null)
            Console.Error.WriteLine(problem);
        return problem == null ? 0 : 1;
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
            PortalRequest.WriteTheme(themes.Current().Theme, Themes.Generated);
            return 0;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidDataException)
        {
            Console.Error.WriteLine($"Тема не поменялась: {Native.Explain(error)}");
            return 1;
        }
    }
}
