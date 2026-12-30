using Ams;
using static Ams.Test;

// Другой раздел для проверки переноса между дисками передаёт первый параметр.
var root = Test.Root;
var other = args.Length > 0 ? Directory.CreateDirectory(Path.Combine(args[0], Path.GetFileName(root))).FullName : null;

bool Missing(string path) => Native.Stat(path).Kind == Native.Kind.Missing;
Transfer Run(bool move, string folder, Choice choice, params string[] sources)
{
    var transfer = new Transfer(move, sources, folder, _ => choice, default);
    transfer.Run();
    return transfer;
}

Check("порядок имён", () => new[] { "файл 10", "Ёж", "файл 2", "дом", "еда", "Арбуз" }.Order(Comparer<string>.Create(Names.Compare))
    .SequenceEqual(["Арбуз", "дом", "еда", "Ёж", "файл 2", "файл 10"]));
Check("размеры и числа", () => Names.Size(0) == "0 Б" && Names.Size(1536) == "1,5 КБ" && Names.Size(5L << 30) == "5 ГБ"
    && Names.Count(21, "файл", "файла", "файлов") == "21 файл" && Names.Count(12, "файл", "файла", "файлов") == "12 файлов");
Check("имена с ошибкой", () => Names.Problem("а/б") != null && Names.Problem("..") != null && Names.Problem(new string('я', 128)) != null && Names.Problem("ок.txt") == null);

Check("копия файла: текст, права, время", () =>
{
    var file = Write(At("a", "скрипт.sh"));
    File.SetUnixFileMode(file, (UnixFileMode)0b111_101_000);
    File.SetLastWriteTimeUtc(file, new DateTime(2020, 1, 2, 3, 4, 5, DateTimeKind.Utc));
    Directory.CreateDirectory(At("b"));
    var result = Run(false, At("b"), Choice.Skip, file);
    var copy = At("b", "скрипт.sh");
    return result.Errors.Count == 0 && File.ReadAllText(copy) == "текст" && File.Exists(file) && result.Done == result.Total
        && File.GetUnixFileMode(copy) == (UnixFileMode)0b111_101_000 && File.GetLastWriteTimeUtc(copy).Year == 2020;
});
Check("копия в ту же папку получает новое имя", () =>
{
    var file = Write(At("same", "архив.tar.gz"));
    Run(false, At("same"), Choice.Replace, file);
    return File.Exists(At("same", "архив (2).tar.gz"));
});
Check("занятое имя: пропустить, оставить оба, заменить", () =>
{
    var file = Write(At("n1", "f"), "новый");
    Write(At("n2", "f"), "старый");
    Run(false, At("n2"), Choice.Skip, file);
    var skipped = File.ReadAllText(At("n2", "f")) == "старый";
    Run(false, At("n2"), Choice.KeepBoth, file);
    var both = File.ReadAllText(At("n2", "f (2)")) == "новый" && File.ReadAllText(At("n2", "f")) == "старый";
    Run(true, At("n2"), Choice.Replace, file);
    return skipped && both && File.ReadAllText(At("n2", "f")) == "новый" && Missing(file);
});
Check("папка в саму себя, в том числе по ссылке", () =>
{
    Write(At("self", "in", "f"));
    File.CreateSymbolicLink(At("loop"), At("self", "in"));
    return Run(false, At("self", "in"), Choice.Replace, At("self")).Errors.Count == 1
        && Run(true, At("loop"), Choice.Replace, At("self")).Errors.Count == 1 && File.Exists(At("self", "in", "f"));
});
Check("ссылки копируются как ссылки", () =>
{
    Write(At("links", "цель"));
    File.CreateSymbolicLink(At("links", "ссылка"), "цель");
    File.CreateSymbolicLink(At("links", "битая"), "нет");
    Directory.CreateDirectory(At("links2"));
    var result = Run(false, At("links2"), Choice.Skip, At("links"));
    return result.Errors.Count == 0 && new FileInfo(At("links2", "links", "ссылка")).LinkTarget == "цель"
        && new FileInfo(At("links2", "links", "битая")).LinkTarget == "нет";
});
Check("объединение папок при переносе", () =>
{
    Write(At("m1", "p", "общий"), "новый");
    Write(At("m1", "p", "только тут"));
    Write(At("m2", "p", "общий"), "старый");
    Write(At("m2", "p", "остаётся"));
    Run(true, At("m2"), Choice.Replace, At("m1", "p"));
    return Missing(At("m1", "p")) && File.ReadAllText(At("m2", "p", "общий")) == "новый" && File.Exists(At("m2", "p", "остаётся")) && File.Exists(At("m2", "p", "только тут"));
});
Check("пропущенный файл остаётся в исходной папке", () =>
{
    Write(At("k1", "p", "общий"), "новый");
    Write(At("k2", "p", "общий"), "старый");
    var transfer = new Transfer(true, [At("k1", "p")], At("k2"), conflict => conflict.Merge ? Choice.Replace : Choice.Skip, default);
    transfer.Run();
    return File.ReadAllText(At("k1", "p", "общий")) == "новый" && File.ReadAllText(At("k2", "p", "общий")) == "старый";
});
Check("файл не заменяет папку", () =>
{
    Write(At("t1", "x"));
    Write(At("t2", "x", "внутри"));
    return Run(false, At("t2"), Choice.Replace, At("t1", "x")).Errors.Count == 1 && File.Exists(At("t2", "x", "внутри"));
});
Check("отмена не оставляет следов", () =>
{
    var file = Write(At("c1", "большой"), new string('x', 5 << 20));
    Directory.CreateDirectory(At("c2"));
    using var stop = new CancellationTokenSource();
    stop.Cancel();
    try { new Transfer(true, [file], At("c2"), _ => Choice.Skip, stop.Token).Run(); return false; }
    catch (OperationCanceledException) { return File.Exists(file) && Directory.GetFileSystemEntries(At("c2")).Length == 0; }
});
if (Native.geteuid() != 0)
    Check("нет прав: ошибка понятна, прежние файлы целы", () =>
    {
        var file = Write(At("r1", "f"));
        Directory.CreateDirectory(At("r2"), UnixFileMode.UserRead | UnixFileMode.UserExecute);
        var result = Run(true, At("r2"), Choice.Replace, file);
        return result.Errors is ["f: нет прав"] && File.Exists(file);
    });
if (other != null)
{
    Check("перенос на другой диск", () =>
    {
        Write(At("d", "вложенная", "f"));
        File.CreateSymbolicLink(At("d", "ссылка"), "вложенная");
        var result = Run(true, other, Choice.Skip, At("d"));
        return result.Errors.Count == 0 && Missing(At("d")) && File.ReadAllText(Path.Combine(other, "d", "вложенная", "f")) == "текст"
            && new FileInfo(Path.Combine(other, "d", "ссылка")).LinkTarget == "вложенная";
    });
    Check("замена на другом диске не оставляет временных файлов", () =>
    {
        Write(Path.Combine(other, "z", "f"), "старый");
        Run(true, Path.Combine(other, "z"), Choice.Replace, Write(At("z", "f"), "новый"));
        return File.ReadAllText(Path.Combine(other, "z", "f")) == "новый" && Directory.GetFileSystemEntries(Path.Combine(other, "z")).Length == 1;
    });
}

Check("корзина: удалить, увидеть, вернуть", () =>
{
    var file = Write(At("bin", "отчёт 100%.txt"), "важно");
    Trash.Put(file);
    var item = Trash.List().Single(i => i.Original == file);
    var gone = Missing(file) && item.Name == "отчёт 100%.txt" && (DateTime.Now - item.Deleted).TotalMinutes < 2;
    Write(file, "другой");
    var back = Trash.Restore(item);
    return gone && back == At("bin", "отчёт 100% (2).txt") && File.ReadAllText(back) == "важно" && Trash.List().All(i => i.Original != file);
});
Check("корзина: одинаковые имена и длинное имя", () =>
{
    var file = At("bin", new string('ы', 120));
    for (var i = 0; i < 2; i++)
        Trash.Put(Write(file, i.ToString()));
    var items = Trash.List().Where(i => i.Original == file).ToList();
    items.ForEach(Trash.Delete);
    return items.Count == 2 && Trash.List().All(i => i.Original != file);
});
Check("в корзину уходит ссылка, а не её цель", () =>
{
    Write(At("keep", "f"));
    File.CreateSymbolicLink(At("bin", "ссылка"), At("keep"));
    Trash.Put(At("bin", "ссылка"));
    Trash.List().Where(i => i.Name == "ссылка").ToList().ForEach(Trash.Delete);
    return File.Exists(At("keep", "f"));
});
Check("домашнюю папку и саму корзину удалить нельзя", () =>
{
    foreach (var path in new[] { root, At(".local"), At(".local", "share", "Trash", "files") })
        try { Trash.Put(path); return false; }
        catch (IOException) { }
    return Directory.Exists(root);
});

Check("настройки: чужие строки целы", () =>
{
    var config = new ShellConfig(Write(At("cfg", "shell.json"), """{ "своё": [1, 2], "lockAfterMinutes": 5 }"""));
    config.SetWallpaper("/home/имя/обои \"1\".jpg");
    config.SetLockAfterMinutes(0);
    var text = File.ReadAllText(config.Path);
    return config.Load() == ("/home/имя/обои \"1\".jpg", 0) && text.Contains("своё") && text.Contains("обои");
});
Check("настройки: нет файла", () =>
{
    var config = new ShellConfig(At("cfg2", "ams", "shell.json"));
    var before = config.Load() == ("", 10);
    config.SetLockAfterMinutes(15);
    return before && config.Load() == ("", 15);
});
Check("настройки: файл с ошибкой не затирается", () =>
{
    var config = new ShellConfig(Write(At("cfg3", "shell.json"), "{ \"wallpaper\": "));
    try { config.SetLockAfterMinutes(1); return false; }
    catch (InvalidDataException) { return File.ReadAllText(config.Path) == "{ \"wallpaper\": "; }
});
Check("настройки: файл по ссылке", () =>
{
    Write(At("cfg4", "real.json"), "{}");
    File.CreateSymbolicLink(At("cfg4", "shell.json"), "real.json");
    new ShellConfig(At("cfg4", "shell.json")).SetLockAfterMinutes(3);
    return new FileInfo(At("cfg4", "shell.json")).LinkTarget == "real.json" && File.ReadAllText(At("cfg4", "real.json")).Contains('3');
});

var themesFolder = args.Length > 1 ? args[1] : "themes";
Themes Fresh(string name, string settings = "{}") => new(new ShellConfig(Write(At(name, "shell.json"), settings)), themesFolder);
Check("темы: готовые читаются, тёмная совпадает со встроенной, текст контрастный", () =>
{
    var ready = Fresh("th0").List();
    return ready.Select(theme => theme.Id).SequenceEqual(["dark", "light"]) && ready.All(theme => !theme.Unreadable().Any())
        && ready[0].Name == ColorTheme.Dark.Name && ColorTheme.Keys.All(key => ready[0][key] == ColorTheme.Dark[key]) && ready[1].Light;
});
Check("темы: копия, правка, удаление", () =>
{
    var themes = Fresh("th1", """{ "своё": 1 }""");
    var config = new ShellConfig(At("th1", "shell.json"));
    var copy = themes.Copy(themes.Load("light"), "Моя / тема");
    var second = themes.Copy(copy, "Моя / тема");
    var taken = themes.Copy(copy, "Dark");
    themes.Save(copy with { Colors = new Dictionary<string, string>(copy.Colors) { ["accent"] = "#aa0055" } });
    config.SetTheme(copy.Id);
    var (current, problem) = themes.Current();
    var changed = problem == null && current.Name == "Моя / тема" && current["accent"] == "#aa0055" && current.Light;
    themes.Delete(copy.Id);
    return changed && second.Id != copy.Id && taken.Id == "dark-2" && config.LoadTheme() == "dark" && themes.List().Count == 4
        && File.ReadAllText(config.Path).Contains("своё");
});
Check("стекло: надписи читаются на любых обоях", () => new[] { ColorTheme.Dark, Fresh("gl1").Load("light") }.All(theme =>
{
    var (sheet, text) = theme.Glass();
    // Считается отдельно от самой темы: все слои на белых, серых и чёрных обоях.
    return sheet is >= 0.7 and < 0.8 && text["text"] == theme["text"] && new[] { "#000000", "#808080", "#ffffff" }.All(behind =>
    {
        var window = ColorTheme.Mix(behind, theme["night"], sheet);
        var card = ColorTheme.Mix(window, theme["surface"], ColorTheme.CardShare);
        return new[] { window, card }.All(under => new[] { under, ColorTheme.Mix(under, theme["raised"], ColorTheme.RaisedShare), ColorTheme.Mix(under, theme["hover"], ColorTheme.HoverShare) }
            .All(back => text.Values.All(color => ColorTheme.Contrast(color, back) >= 4.5)));
    });
}));
Check("стекло: бледная тема становится плотной, выключатель запоминается", () =>
{
    var pale = ColorTheme.Dark with { Colors = new Dictionary<string, string>(ColorTheme.Dark.Colors) { ["text"] = "#808890", ["muted"] = "#606870" } };
    var config = new ShellConfig(At("gl2", "shell.json"));
    var before = config.LoadGlass();
    config.SetGlass(false);
    return pale.Glass().Sheet > ColorTheme.Dark.Glass().Sheet && before && !config.LoadGlass();
});
Check("темы: готовую не изменить и не удалить", () =>
{
    var themes = Fresh("th2");
    var refused = 0;
    foreach (var action in new Action[] { () => themes.Save(ColorTheme.Dark), () => themes.Delete("light"), () => themes.Load("../shell"), () => themes.Load(".x") })
        try { action(); }
        catch (InvalidDataException) { refused++; }
    // Файл с именем готовой темы её не подменяет.
    Write(At("th2", "themes", "dark.json"), "{}");
    return refused == 4 && themes.Load("dark")["night"] == ColorTheme.Dark["night"];
});
Check("темы: файл с ошибкой заменяет тёмная", () =>
{
    var good = ColorTheme.Dark.ToJson().ToJsonString();
    var broken = new[]
    {
        "", "{", "[]", "{}", good.Replace("\"dark\"", "\"blue\""), good.Replace("#7fc8ff", "#7fc8ff80"), good.Replace("#7fc8ff", "red"),
        good.Replace("\"#7fc8ff\"", "7"), good.Replace("accent", "acent"), good.Replace("#7fc8ff", "#7fc8f\\\""), good.Replace("\"warm\"", "\"accent\""),
    };
    var themes = Fresh("th3", """{ "theme": "bad" }""");
    return broken.All(text =>
    {
        Write(At("th3", "themes", "bad.json"), text);
        var (theme, problem) = themes.Current();
        var ok = theme == ColorTheme.Dark && problem != null && themes.List().Count == 2;
        if (!ok) Console.WriteLine("принято: " + text);
        return ok;
    }) && Fresh("th4", """{ "theme": "нет" }""").Current().Problem != null && Fresh("th5").Current() == (ColorTheme.Dark, null)
        && Fresh("th7", "{").Current().Problem != null;
});
Check("темы: цвета для niri, fuzzel и Kitty", () =>
{
    var themes = Fresh("th6", """{ "theme": "light" }""");
    var config = new ShellConfig(At("th6", "shell.json"));
    var colors = At("th6", "colors");
    themes.Generate(colors);
    var made = File.ReadAllText(At("th6", "colors", "niri.kdl")).Contains("active-color \"#0b62a8\"") && File.ReadAllText(At("th6", "colors", "fuzzel.ini")).Contains("background=f6f8fbff")
        && File.ReadAllText(At("th6", "colors", "kitty.conf")) is var kitty && kitty.Contains("\nbackground #f6f8fb\n") && kitty.Contains("\ncolor15 #");
    config.SetTheme("нет такой");
    themes.Generate(colors);
    return made && Directory.GetFileSystemEntries(colors).Length == 0;
});
Check("темы: цветной текст в терминале читается", () => new[] { ColorTheme.Dark, Fresh("th8").Load("light") }.All(theme =>
    Enumerable.Range(1, 15).All(i => i == 8 || ColorTheme.Contrast(theme["night"], theme.Kitty().Split('\n').First(line => line.StartsWith($"color{i} "))[^7..]) >= 4.5)));
Check("темы: смесь и контраст", () => ColorTheme.Mix("#000000", "#ff8040", 0.5) == "#804020" && Math.Abs(ColorTheme.Contrast("#ffffff", "#000000") - 21) < 0.001
    && ColorTheme.Dark.Unreadable().Any() == false && (ColorTheme.Dark with { Colors = new Dictionary<string, string>(ColorTheme.Dark.Colors) { ["text"] = "#0b1220" } }).Unreadable().First().Text == "text");

Check("магазин: версии", () => Store.Compare("1.10-1", "1.9-3") > 0 && Store.Compare("2-1", "2-2") < 0 && Store.Compare("0.15", "0.15") == 0
    && Store.Compare("0.15.1", "0.15") > 0 && Store.Compare("0.9", "0.15") < 0 && Store.Compare("11.0-1", "9.21-4") > 0);
Check("магазин: каталог и установленные программы", () =>
{
    string App(string id, string version) => $$"""{"id":"{{id}}","name":"{{id}}","summary":"а","description":"б","news":"в","icon":"M1 1","version":"{{version}}","needs":"0.15","download":10,"size":20,"shots":["{{id}}/1.png"]}""";
    Write(At("store", "etc", "os-release"), "NAME=AMS\nVERSION_ID=0.15\n");
    Write(At("store", "var", "lib", "pacman", "local", "ams-one-1.2-1", "desc"));
    Write(At("store", "var", "lib", "pacman", "local", "ams-two-3-1", "desc"));
    var store = new Store(At("store"));
    var none = store.Load().Count == 0;
    var file = Write(At("store", "var", "lib", "ams-store", "catalog", "catalog.json"), $$"""{"apps":[{{App("ams-one", "1.10-1")}},{{App("ams-two", "3-1")}},{{App("ams", "1-1")}}]}""");
    var apps = store.Load();
    File.WriteAllText(file, """{"apps":[{"id":1}]}""");
    try { store.Load(); return false; }
    catch (InvalidDataException) { }
    return none && store.System == "0.15" && apps[0].HasUpdate && apps[1] is { IsInstalled: true, HasUpdate: false } && !apps[2].IsInstalled
        && apps[0].Shots.Single().EndsWith("/catalog/ams-one/1.png");
});
Check("магазин: службы нет", () => new Store(At("store"), At("store", "нет.sock")).Ask("refresh").Result == "Служба магазина не отвечает");
Check("меню программ: строка Exec", () =>
{
    Write(At("menu", "applications", "one.desktop"), "[Desktop Entry]\nName=One\nName[ru]=Один\nExec=env A=1 \"/opt/my \\\"app\\\"\" %U --all\n[Desktop Action x]\nName=Иное\nExec=иное\n");
    Write(At("menu", "applications", "two.desktop"), "[Desktop Entry]\nName=Two\nExec=two\nNoDisplay=true\n");
    Environment.SetEnvironmentVariable("XDG_DATA_DIRS", At("menu"));
    return Programs.List() is [{ Id: "one", Name: "Один" } one] && one.Command.SequenceEqual(["env", "A=1", "/opt/my \"app\"", "--all"]);
});
Check("меню программ: Flatpak рядом с системными, первая папка важнее", () =>
{
    Write(At("flatpak", "applications", "org.example.App.desktop"), "[Desktop Entry]\nName=App\nIcon=org.example.App\nExec=/usr/bin/flatpak run --command=app --file-forwarding org.example.App @@u %U @@\n");
    Write(At("flatpak", "applications", "one.desktop"), "[Desktop Entry]\nName=Чужая\nExec=one\nHidden=true\n");
    var icon = Write(At("flatpak", "icons", "hicolor", "64x64", "apps", "org.example.App.png"));
    Environment.SetEnvironmentVariable("XDG_DATA_DIRS", At("flatpak") + "/:" + At("menu") + ":" + At("нет такой"));
    return Programs.List() is [{ Id: "org.example.App" } app] && Programs.IconFile(app.Icon) == icon && Programs.Find("one") == null && Programs.Find("two") == null
        && Programs.IconFile("../../secret") == "" && app.Command.SequenceEqual(["/usr/bin/flatpak", "run", "--command=app", "--file-forwarding", "org.example.App", "@@u", "@@"]);
});
Check("портал: шаблоны имён", () => FileFilter.Match("*.png", "Снимок.PNG") && FileFilter.Match("*.[jJ][pP]?g", "a.JPeg") && !FileFilter.Match("*.[jJ][pP]?g", "a.jpg")
    && FileFilter.Match("*.[jJ][pP][gG]", "a.jPg") && FileFilter.Match("a*b*c", "aXXbYYc") && !FileFilter.Match("a*b*c", "aXXbYY") && FileFilter.Match("[a-c]?", "b1") && !FileFilter.Match("[!a-c]", "b")
    && FileFilter.Match("*", "") && !FileFilter.Match("*.tar.gz", "a.gz") && FileFilter.Match("[", "["));
Check("портал: типы файлов", () =>
{
    var known = new[] { ("image/png", "*.png"), ("image/jpeg", "*.jpg"), ("image/jpeg", "*.jpeg"), ("text/plain", "*.txt") }.ToLookup(pair => pair.Item1, pair => pair.Item2);
    var pictures = new FileFilter("Картинки", ["*.xcf"], ["image/*"]).Resolve(known);
    return pictures.Globs.SequenceEqual(["*.xcf", "*.png", "*.jpg", "*.jpeg"]) && !pictures.Matches("a.txt")
        && new FileFilter("Текст", [], ["text/plain", "нет/такого"]).Resolve(known).Globs.SequenceEqual(["*.txt"]) && new FileFilter("Все", [], ["*/*"]).Resolve(known).Matches("a");
});
Check("портал: просьба и ответ", () =>
{
    var open = PortalRequest.Parse("""{"mode":"open","app":"Brave","title":"Открыть","options":{"multiple":true,"accept_label":"_Open__1","filters":[["Все",[[0,"*"]]],["PNG",[[0,"*.png"],[1,"image/png"]]]],"current_filter":["PNG",[[0,"*.png"],[1,"image/png"]]],"choices":[["enc","Кодировка",[["utf8","UTF-8"],["cp","1251"]],"cp"],["ro","Только чтение",[],"true"]],"current_folder":[47,116,109,112,0]}}""");
    var save = PortalRequest.Parse("""{"mode":"save","app":"","title":"","options":{"current_name":"../отчёт.pdf","current_filter":["PDF",[[0,"*.pdf"]]]}}""");
    var files = PortalRequest.Parse("""{"mode":"files","app":"","title":"","options":{"files":[[97,0],[47,98,0],[100,46,100,0]]}}""");
    var bare = PortalRequest.Parse("""{"mode":"app","apps":["a","b"]}""");
    return open is { Multiple: true, Folders: false, Filter: 1, Folder: "/tmp", Accept: "Open_1" } && open.Filters[1].Types.Single() == "image/png"
        && open.Choices is [{ Id: "enc", Initial: "cp", Options.Count: 2 }, { Id: "ro", Options.Count: 0 }]
        && save is { Name: "отчёт.pdf", Filter: 0 } && files.Files.SequenceEqual(["a", "b", "d.d"]) && bare.Apps.SequenceEqual(["a", "b"]) && bare.Filter == -1
        && PortalRequest.Answer(["/tmp/a b#1%.txt"], 1, [("ro", "true")]) == """{"uris":["file:///tmp/a%20b%231%25.txt"],"filter":1,"choices":[["ro","true"]]}"""
        && PortalRequest.Answer(null, -1, [], "org.example.App") == """{"choices":[],"app":"org.example.App"}""";
});
Check("портал: тема", () =>
{
    PortalRequest.WriteTheme(ColorTheme.Dark, At("portal"));
    return File.ReadAllText(At("portal", "portal")) == "scheme=dark\naccent=#7fc8ff\n";
});
Check("Flathub: каталог", () =>
{
    const string xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <components version="0.8" origin="flatpak">
          <component type="runtime"><id>org.example.Platform</id><bundle type="flatpak">runtime/org.example.Platform/x86_64/1</bundle></component>
          <component type="desktop-application">
            <id>org.example.App.desktop</id><name>App</name><name xml:lang="ru">Программа</name><name xml:lang="de">Programm</name>
            <summary>Does things</summary><summary xml:lang="ru">Делает дела</summary>
            <description><p>First &amp; second</p><p xml:lang="ru">Первый
               абзац</p><ul><li xml:lang="ru">раз <em>два</em></li><li>one</li></ul></description>
            <developer id="x"><name>Example</name></developer><project_license>MIT</project_license>
            <launchable type="desktop-id">org.example.App.desktop</launchable>
            <icon type="cached" width="64" height="64">org.example.App.png</icon><icon type="cached" width="128" height="128" scale="2">org.example.App.png</icon>
            <icon type="cached" width="128" height="128">../../org.example.App.png</icon><icon type="remote" width="128" height="128">https://example.org/x.png</icon>
            <url type="homepage">https://example.org</url><url type="help">https://example.org/help</url>
            <categories><category>Network</category></categories><keywords xml:lang="ru"><keyword>почта</keyword></keywords>
            <screenshots><screenshot type="default"><caption>a</caption><image type="source" width="2000">https://dl.flathub.org/a.png</image><image type="thumbnail" width="224">https://dl.flathub.org/a1.png</image><image type="thumbnail" width="1248">https://dl.flathub.org/a2.png</image></screenshot>
              <screenshot><image type="source">https://dl.flathub.org/b.png</image></screenshot></screenshots>
            <releases><release timestamp="100" version="1.0"/><release timestamp="1767225600" version="2.0"><description><p>News</p></description></release></releases>
            <custom><value key="flathub::verification::method">website</value><value key="flathub::verification::verified">true</value></custom>
            <bundle type="flatpak" runtime="org.example.Platform/x86_64/1">app/org.example.App/x86_64/stable</bundle>
          </component>
          <component type="desktop-application"/>
          <component type="desktop"><id>bad</id><name>Bad</name><bundle type="flatpak">app/--help/x86_64/stable</bundle></component>
          <component type="console-application"><id>org.example.Tool</id><name>Tool</name><summary>x</summary><bundle type="flatpak">app/org.example.Tool/x86_64/stable</bundle></component>
        </components>
        """;
    var apps = Flathub.Read(new MemoryStream(System.Text.Encoding.UTF8.GetBytes(xml)), "/icons");
    return apps is [{ Id: "org.example.App", Name: "Программа", Summary: "Делает дела", Developer: "Example", License: "MIT", Site: "https://example.org", Version: "2.0", News: "News", Verified: true,
            Launcher: "org.example.App", Icon: "/icons/128x128/org.example.App.png" } app, { Id: "org.example.Tool", Launcher: "org.example.Tool", Icon: "" }]
        && app.Released == new DateOnly(2026, 1, 1) && app.Description == "Первый абзац\n\n•  раз два" && app.Shots.SequenceEqual(["https://dl.flathub.org/a2.png", "https://dl.flathub.org/b.png"])
        && app.Categories.Single() == "Network" && app.Rank(["app"]) > 0 && app.Rank(["прог"]) > app.Rank(["почта"]) && app.Rank(["почта", "example"]) > 0 && app.Rank(["почта", "нет"]) == 0;
});
Check("Flathub: каталог с диска", () =>
{
    var none = new Flathub(At("flat"));
    var empty = none.Load().Count == 0 && none.Stale && none.Edition == "";
    var folder = At("flat", "flatpak", "appstream", "flathub", "x86_64");
    Directory.CreateDirectory(Path.Combine(folder, "abc"));
    Directory.CreateSymbolicLink(Path.Combine(folder, "active"), "abc");
    Write(Path.Combine(folder, ".timestamp"));
    var file = Path.Combine(folder, "abc", "appstream.xml.gz");
    using (var stream = new System.IO.Compression.GZipStream(File.Create(file), System.IO.Compression.CompressionMode.Compress))
        stream.Write("""<components><component type="desktop"><name>A</name><bundle type="flatpak">app/a.b.C/x86_64/stable</bundle></component></components>"""u8);
    var good = none.Load() is [{ Id: "a.b.C" }] && !none.Stale && none.Edition == "abc";
    File.WriteAllText(file, "не архив");
    try { none.Load(); return false; }
    catch (InvalidDataException) { return empty && good; }
});
Check("Flathub: имена программ", () => Flathub.IsRef("app/org.example.App/x86_64/stable") && !Flathub.IsRef("runtime/a/x86_64/1") && !Flathub.IsRef("app/a b/x86_64/1") && !Flathub.IsRef("app/-a/x86_64/1")
    && !Flathub.IsRef("app/a/x86_64/") && !Flathub.IsRef("app/a/x86_64/1/2") && !Flathub.IsRef("") && Flathub.IsShot("https://dl.flathub.org/media/a.png")
    && !Flathub.IsShot("https://dl.flathub.org.example.org/a.png") && !Flathub.IsShot("http://dl.flathub.org/a.png") && !Flathub.IsShot("https://dl.flathub.org/a b"));
Check("Flathub: разрешения словами", () =>
{
    List<FlatPermission> Of(string text) => Flathub.Describe([.. text.Split('|', StringSplitOptions.RemoveEmptyEntries).Select(line => line.Split('=')).Select(pair => (pair[0].Contains('.') ? "Session Bus Policy" : "Context", pair[0], pair[1]))]);
    var brave = Of("shared=network;ipc;|sockets=x11;wayland;pulseaudio;fallback-x11;|devices=all;|filesystems=xdg-download;host-etc;/run/.x;~/.config/dconf:ro;!home;|org.freedesktop.Notifications=talk");
    var broad = Of("filesystems=xdg-music;host:ro;~/.themes;|devices=dri;|org.freedesktop.Flatpak=talk|sockets=x11;");
    return brave.Select(line => line.Text).SequenceEqual(["Все устройства: камера, геймпады, USB", "Папка «Загрузки»", "Настройки и файлы системы, только чтение", "Ещё 1 папка: настройки и данные других программ", "Интернет и локальная сеть", "Звук и микрофон"])
        && broad.Count(line => line.Broad) == 2 && broad[1].Text == "Все файлы на компьютере, кроме системных, только чтение" && broad.Count == 4 && Of("sockets=wayland;").Count == 0;
});
Check("Flathub: ответы помощника", () =>
{
    var tool = Write(At("tool"), """
        #!/usr/bin/bash
        case $1 in
            list) printf 'app\tapp/a.b.C/x86_64/stable\tabc\t2048\t1.5\napp\truntime/a.b.P/x86_64/1\tabc\t1\t\nok\n' ;;
            updates) printf 'update\truntime/a.b.P/x86_64/1\n'; echo "error Нет связи с Flathub"; exit 1 ;;
            info) printf 'size\t100\t200\nneeds\ta.b.P/x86_64/1\nperm\tContext\tshared\tnetwork;\nok\n' ;;
            install) trap 'echo "error Отменено"; exit 1' TERM; echo "progress 5"; echo "progress 40"; for i in {1..100}; do sleep 0.1; done ;;
            state) printf 'busy\tapp/a.b.C/x86_64/stable\t7\nok\n' ;;
        esac
        """);
    File.SetUnixFileMode(tool, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
    var flathub = new Flathub(At("flat"), tool);
    var installed = flathub.Installed().Result;
    var updates = flathub.Updates().Result;
    var details = flathub.Details("app/a.b.C/x86_64/stable").Result;
    var stop = new CancellationTokenSource();
    var last = 0;
    var cancelled = flathub.Ask(["install", "x"], percent => { last = percent; if (percent == 40) stop.Cancel(); }, stop.Token).Result;
    return installed is { Problem: null, Apps.Count: 1 } && installed.Apps["app/a.b.C/x86_64/stable"] is { Size: 2048, Version: "1.5" } && updates.Problem == "Нет связи с Flathub" && updates.Refs.Count == 1
        && details.Details is { Download: 100, Size: 200, Permissions: [{ Text: "Интернет и локальная сеть" }] } && cancelled.Problem == "Отменено" && last == 40
        && flathub.Busy().Result == ("app/a.b.C/x86_64/stable", 7) && new Flathub(At("flat"), At("нет")).Installed().Result.Problem == "Помощник Flatpak не запускается";
});
Check("графика: выбор для программы", () =>
{
    var graphics = new Graphics(At("graphics", "ams", "graphics"));
    var empty = graphics.Load().Count == 0;
    graphics.Set("Мой App", GraphicsChoice.Power);
    graphics.Set("game", GraphicsChoice.Saving);
    var both = File.ReadAllText(At("graphics", "ams", "graphics")) == "saving game\npower Мой App\n";
    graphics.Set("game", GraphicsChoice.Auto);
    return empty && both && graphics.Load() is { Count: 1 } left && left["Мой App"] == GraphicsChoice.Power;
});
Check("графика: список видеокарт", () => Graphics.Parse("0000:00:02.0\tsaving\ti915\tIntel\n0000:01:00.0\tpower\tnvidia\tNVIDIA GeForce RTX 5050\n") is [{ Kind: "saving" }, { Name: "NVIDIA GeForce RTX 5050" }]
    && Graphics.Parse("").Count == 0);

if (Directory.Exists(At("r2")))
    File.SetUnixFileMode(At("r2"), UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
if (other != null)
    Directory.Delete(other, recursive: true);
return Finish();
