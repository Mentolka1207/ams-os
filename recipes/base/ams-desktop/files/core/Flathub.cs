using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO.Compression;
using System.Runtime.InteropServices;
using System.Text;
using System.Xml;

namespace Ams;

/// <summary>Программа из каталога Flathub. Тексты по-русски, если автор их перевёл.</summary>
sealed record FlatApp(string Ref, string Id, string Name, string Summary, string Description, string Developer, string License, string Site, string Version,
    DateOnly Released, string News, bool Verified, string Launcher, string Icon, IReadOnlyList<string> Categories, IReadOnlyList<string> Shots, string Words)
{
    /// <summary>Насколько программа подходит к запросу. Ноль: не подходит. Каждое слово должно где-то встретиться.</summary>
    public int Rank(string[] query)
    {
        var total = 0;
        foreach (var word in query)
        {
            var at = Name.IndexOf(word, StringComparison.OrdinalIgnoreCase);
            var rank = at == 0 ? Name.Length == word.Length ? 100 : 60 : at > 0 && !char.IsLetterOrDigit(Name[at - 1]) ? 40 : at > 0 ? 25
                : Words.Contains(word, StringComparison.OrdinalIgnoreCase) ? 10 : Summary.Contains(word, StringComparison.OrdinalIgnoreCase) ? 6
                : Id.Contains(word, StringComparison.OrdinalIgnoreCase) || Developer.Contains(word, StringComparison.OrdinalIgnoreCase) ? 4 : 0;
            if (rank == 0)
                return 0;
            total += rank;
        }
        return total;
    }
}

/// <summary>Что стоит у пользователя.</summary>
sealed record FlatInstalled(string Ref, long Size, string Version);

/// <summary>Разрешение программы словами. Broad: с ним песочница почти ничего не ограничивает.</summary>
sealed record FlatPermission(string Text, bool Broad);

/// <summary>Ответ помощника о программе: сколько скачать, сколько займёт и что ей разрешено.</summary>
sealed record FlatDetails(long Download, long Size, IReadOnlyList<FlatPermission> Permissions);

/// <summary>
/// Каталог Flathub. Скачивает его и сверяет подпись сам flatpak, здесь файл только читается. Ставит и удаляет
/// /usr/lib/ams-flatpak/ams-flatpak от имени пользователя, без root, его ответы описаны в ams-flatpak.c.
/// </summary>
sealed partial class Flathub(string? data = null, string tool = "/usr/lib/ams-flatpak/ams-flatpak")
{
    readonly string appstream = Path.Combine(data ?? Programs.DataFolders[0], "flatpak/appstream/flathub/x86_64");

    string Catalog => Path.Combine(appstream, "active", "appstream.xml.gz");

    /// <summary>Каталога нет или он старше суток.</summary>
    public bool Stale => !File.Exists(Catalog) || DateTime.UtcNow - File.GetLastWriteTimeUtc(Path.Combine(appstream, ".timestamp")) > TimeSpan.FromDays(1);

    /// <summary>Метка каталога: по ней видно, что загрузили новый.</summary>
    public string Edition
    {
        get
        {
            try { return File.Exists(Catalog) ? new DirectoryInfo(Path.Combine(appstream, "active")).ResolveLinkTarget(true)?.Name ?? "" : ""; }
            catch (IOException) { return ""; }
        }
    }

    /// <summary>Пустой список, если каталог ещё не загружен. Файл большой, в распакованном виде больше 50 МБ, поэтому читается не в потоке окна.</summary>
    public List<FlatApp> Load()
    {
        try
        {
            using var file = File.OpenRead(Catalog);
            using var text = new GZipStream(file, CompressionMode.Decompress);
            return Read(text, Path.Combine(appstream, "active", "icons"));
        }
        catch (Exception error) when (error is FileNotFoundException or DirectoryNotFoundException) { return []; }
        catch (Exception error) when (error is XmlException or InvalidDataException) { throw new InvalidDataException("каталог Flathub повреждён"); }
    }

    static readonly string[] Kinds = ["desktop-application", "desktop", "console-application"];

    public static List<FlatApp> Read(Stream stream, string icons)
    {
        using var xml = XmlReader.Create(stream, new() { IgnoreComments = true, IgnoreWhitespace = true, IgnoreProcessingInstructions = true, DtdProcessing = DtdProcessing.Prohibit });
        var apps = new Dictionary<string, FlatApp>();
        xml.MoveToContent();
        xml.Read();
        while (!xml.EOF)
        {
            if (xml.NodeType != XmlNodeType.Element || xml.Name != "component" || !Kinds.Contains(xml.GetAttribute("type")))
            {
                if (xml.NodeType == XmlNodeType.Element) xml.Skip(); else xml.Read();
                continue;
            }
            if (Component(xml, icons) is { } app)
                apps.TryAdd(app.Ref, app);
        }
        return [.. apps.Values];
    }

    /// <summary>Перевод на русский важнее текста без языка, остальные языки не нужны.</summary>
    sealed class Translated
    {
        string plain = "", russian = "";
        public string Text => russian != "" ? russian : plain;
        public string Both => plain + " " + russian;

        public void Add(string language, string text)
        {
            if (language == "")
                plain += text;
            else if (language == "ru")
                russian += text;
        }
    }

    static FlatApp? Component(XmlReader xml, string icons)
    {
        Translated name = new(), summary = new(), description = new(), developer = new(), words = new();
        var (id, license, site, reference, launcher, version, icon) = ("", "", "", "", "", "", "");
        var (released, news, verified, newest) = (default(DateOnly), "", false, long.MinValue);
        List<string> categories = [], shots = [];
        if (xml.IsEmptyElement)
        {
            xml.Read();
            return null;
        }
        var end = xml.Depth;
        xml.Read();
        while (xml.Depth > end)
        {
            if (xml.NodeType != XmlNodeType.Element)
            {
                xml.Read();
                continue;
            }
            var language = xml.XmlLang;
            switch (xml.Name)
            {
                case "id": id = xml.ReadElementContentAsString().Trim(); break;
                case "name": name.Add(language, xml.ReadElementContentAsString().Trim()); break;
                case "summary": summary.Add(language, Flat(xml.ReadElementContentAsString())); break;
                case "description": Prose(xml, description); break;
                case "project_license": license = xml.ReadElementContentAsString().Trim(); break;
                case "launchable" when xml.GetAttribute("type") == "desktop-id": launcher = xml.ReadElementContentAsString().Trim(); break;
                case "url" when xml.GetAttribute("type") == "homepage": site = xml.ReadElementContentAsString().Trim(); break;
                case "icon" when xml.GetAttribute("type") == "cached" && xml.GetAttribute("scale") is null or "1":
                    var width = xml.GetAttribute("width") ?? "64";
                    var file = Path.GetFileName(xml.ReadElementContentAsString().Trim());
                    // 128 точек хватает и списку, и странице.
                    if (icon == "" || width == "128")
                        icon = Path.Combine(icons, width + "x" + width, file);
                    break;
                case "bundle" when xml.GetAttribute("type") == "flatpak": reference = xml.ReadElementContentAsString().Trim(); break;
                case "developer": Each(xml, "name", inner => developer.Add(inner.XmlLang, inner.ReadElementContentAsString().Trim())); break;
                case "categories": Each(xml, "category", inner => categories.Add(inner.ReadElementContentAsString().Trim())); break;
                case "keywords": Each(xml, "keyword", inner => words.Add(inner.XmlLang, inner.ReadElementContentAsString().Trim() + " ")); break;
                case "custom":
                    Each(xml, "value", inner =>
                    {
                        var key = inner.GetAttribute("key");
                        verified |= inner.ReadElementContentAsString() == "true" && key == "flathub::verification::verified";
                    });
                    break;
                case "screenshots": Each(xml, "screenshot", inner => { if (Shot(inner) is { Length: > 0 } shot) shots.Add(shot); }); break;
                case "releases":
                    Each(xml, "release", inner =>
                    {
                        _ = long.TryParse(inner.GetAttribute("timestamp"), NumberStyles.None, CultureInfo.InvariantCulture, out var time);
                        var number = inner.GetAttribute("version") ?? "";
                        var text = new Translated();
                        Each(inner, "description", about => Prose(about, text));
                        if (time <= newest)
                            return;
                        (newest, version, news) = (time, number, text.Text.Trim());
                        released = time > 0 ? DateOnly.FromDateTime(DateTimeOffset.FromUnixTimeSeconds(Math.Min(time, 253402300799)).UtcDateTime) : default;
                    });
                    break;
                default: xml.Skip(); break;
            }
        }
        if (xml.NodeType == XmlNodeType.EndElement)
            xml.Read();
        // Старые описания называют себя «имя.desktop», а в адресе программы этого окончания нет.
        if (!IsRef(reference) || name.Text == "")
            return null;
        id = reference.Split('/')[1];
        return new(reference, id, name.Text, summary.Text, description.Text.Trim(), developer.Text, license, site, version, released, news, verified,
            launcher.EndsWith(".desktop") ? launcher[..^8] : id, icon, categories, shots, name.Both + " " + words.Both);
    }

    /// <summary>Только программы: app/имя/архитектура/ветка. Строка уходит в командную строку помощника.</summary>
    public static bool IsRef(string text) => text.Split('/') is ["app", { Length: > 0 } id, "x86_64", { Length: > 0 } branch] && !id.StartsWith('-')
        && (id + branch).All(c => char.IsAsciiLetterOrDigit(c) || c is '.' or '_' or '-');

    /// <summary>Вызывает read для каждого вложенного элемента с этим именем. Остальные пропускает.</summary>
    static void Each(XmlReader xml, string name, Action<XmlReader> read)
    {
        if (xml.IsEmptyElement)
        {
            xml.Read();
            return;
        }
        var end = xml.Depth;
        xml.Read();
        while (xml.Depth > end)
            if (xml.NodeType != XmlNodeType.Element)
                xml.Read();
            else if (xml.Name == name)
                read(xml);
            else
                xml.Skip();
        if (xml.NodeType == XmlNodeType.EndElement)
            xml.Read();
    }

    static string Flat(string text) => string.Join(' ', text.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));

    /// <summary>Абзацы и списки обычным текстом. Язык бывает указан и у всего описания, и у каждого абзаца.</summary>
    static void Prose(XmlReader xml, Translated result)
    {
        if (xml.IsEmptyElement)
        {
            xml.Read();
            return;
        }
        var end = xml.Depth;
        var (text, language, item) = (new StringBuilder(), "", false);
        void Flush()
        {
            if (Flat(text.ToString()) is { Length: > 0 } line)
                result.Add(language, item ? "•  " + line + "\n" : line + "\n\n");
            text.Clear();
        }
        xml.Read();
        while (xml.Depth > end)
        {
            switch (xml.NodeType)
            {
                case XmlNodeType.Element when xml.Name is "p" or "li":
                    Flush();
                    (language, item) = (xml.XmlLang, xml.Name == "li");
                    break;
                case XmlNodeType.EndElement when xml.Name is "p" or "li": Flush(); break;
                case XmlNodeType.EndElement when xml.Name is "ul" or "ol": result.Add(xml.XmlLang, "\n"); break;
                case XmlNodeType.Text or XmlNodeType.CDATA or XmlNodeType.SignificantWhitespace: text.Append(xml.Value); break;
            }
            xml.Read();
        }
        Flush();
        if (xml.NodeType == XmlNodeType.EndElement)
            xml.Read();
    }

    /// <summary>Самая большая из уменьшенных картинок, а без них сам снимок.</summary>
    static string Shot(XmlReader xml)
    {
        var (best, size, source) = ("", 0, "");
        Each(xml, "image", inner =>
        {
            var small = inner.GetAttribute("type") == "thumbnail";
            var foreign = inner.XmlLang is not ("" or "ru");
            _ = int.TryParse(inner.GetAttribute("width"), out var width);
            var address = inner.ReadElementContentAsString().Trim();
            if (foreign)
                return;
            if (!small && source == "")
                source = address;
            else if (small && width > size)
                (best, size) = (address, width);
        });
        return best != "" ? best : source;
    }

    // Просьбы к помощнику

    [LibraryImport("libc.so.6")]
    private static partial int kill(int process, int signal);

    /// <summary>Ответ помощника. Problem: причина для человека или null, если всё получилось.</summary>
    public async Task<(string? Problem, List<string[]> Lines)> Ask(string[] request, Action<int>? progress = null, CancellationToken stop = default)
    {
        List<string[]> lines = [];
        try
        {
            using var process = Process.Start(new ProcessStartInfo(tool, request) { RedirectStandardOutput = true })!;
            // SIGTERM: помощник сам прекратит загрузку и ничего не оставит наполовину.
            using var stopping = stop.Register(() => { if (!process.HasExited) _ = kill(process.Id, 15); });
            string? problem = "Помощник Flatpak не ответил. Подробности: journalctl --user";
            while (await process.StandardOutput.ReadLineAsync(CancellationToken.None) is { } line)
                if (line == "ok")
                    problem = null;
                else if (line.StartsWith("error "))
                    problem = line[6..];
                else if (line.StartsWith("progress ") && int.TryParse(line.AsSpan(9), out var percent))
                    progress?.Invoke(percent);
                else
                    lines.Add(line.Split('\t'));
            await process.WaitForExitAsync(CancellationToken.None);
            return (problem, lines);
        }
        catch (Exception error) when (error is Win32Exception or IOException or InvalidOperationException) { return ("Помощник Flatpak не запускается", lines); }
    }

    public async Task<(string? Problem, Dictionary<string, FlatInstalled> Apps)> Installed()
    {
        var (problem, lines) = await Ask(["list"]);
        return (problem, lines.Where(line => line is ["app", var name, _, _, _] && IsRef(name))
            .ToDictionary(line => line[1], line => new FlatInstalled(line[1], long.TryParse(line[3], out var size) ? size : 0, line[4])));
    }

    /// <summary>Чему есть обновление. Вместе со средами, поэтому здесь бывают и имена, которых в каталоге нет.</summary>
    public async Task<(string? Problem, HashSet<string> Refs)> Updates()
    {
        var (problem, lines) = await Ask(["updates"]);
        return (problem, [.. lines.Where(line => line is ["update", _]).Select(line => line[1])]);
    }

    public async Task<(string? Problem, FlatDetails? Details)> Details(string reference)
    {
        var (problem, lines) = await Ask(["info", reference]);
        return problem != null ? (problem, null) : (null, Parse(lines));
    }

    /// <summary>Чем сейчас занят помощник, которого запустили не мы: например, ставится браузер.</summary>
    public async Task<(string Ref, int Percent)?> Busy() =>
        (await Ask(["state"])).Lines.FirstOrDefault(line => line is ["busy", _, _]) is { } line && int.TryParse(line[2], out var percent) ? (line[1], percent) : null;

    public static FlatDetails Parse(List<string[]> lines)
    {
        var size = lines.FirstOrDefault(line => line is ["size", _, _]);
        long Number(int at) => size != null && long.TryParse(size[at], out var number) ? number : 0;
        return new(Number(1), Number(2), Describe([.. lines.Where(line => line is ["perm", _, _, _]).Select(line => (line[1], line[2], line[3]))]));
    }

    // Разрешения. Названия полей описаны в flatpak-metadata(5).

    public static List<FlatPermission> Describe(IReadOnlyList<(string Group, string Key, string Value)> metadata)
    {
        List<FlatPermission> found = [];
        void Add(string text, bool broad = false)
        {
            if (!found.Any(other => other.Text == text))
                found.Add(new(text, broad));
        }
        string[] List(string key) => [.. metadata.Where(line => line.Group == "Context" && line.Key == key).SelectMany(line => line.Value.Split(';', StringSplitOptions.RemoveEmptyEntries)).Where(word => !word.StartsWith('!'))];

        var (sockets, devices, files) = (List("sockets"), List("devices"), List("filesystems"));
        var buses = metadata.Where(line => line.Group.EndsWith("Bus Policy") && line.Value is "talk" or "own").ToList();
        if (buses.Any(line => line.Key is "org.freedesktop.Flatpak" or "org.freedesktop.systemd1"))
            Add("Любые команды вне песочницы, то есть всё, что можешь ты", true);
        foreach (var file in files)
        {
            var (path, mode) = file.LastIndexOf(':') is > 0 and var colon ? (file[..colon], file[(colon + 1)..]) : (file, "");
            var only = mode == "ro" ? ", только чтение" : "";
            if (path is "host" or "/")
                Add("Все файлы на компьютере, кроме системных" + only, true);
            else if (path is "home" or "~" or "~/")
                Add("Все файлы в домашней папке" + only, true);
        }
        var all = found.Any(permission => permission.Broad && permission.Text.StartsWith("Все файлы"));
        var others = 0;
        foreach (var file in files)
        {
            var (path, mode) = file.LastIndexOf(':') is > 0 and var colon ? (file[..colon], file[(colon + 1)..]) : (file, "");
            var only = mode == "ro" ? ", только чтение" : "";
            var place = path.Split('/')[0];
            string? known = place switch
            {
                "xdg-download" => "Загрузки", "xdg-documents" => "Документы", "xdg-pictures" => "Картинки", "xdg-music" => "Музыка", "xdg-videos" => "Видео",
                "xdg-desktop" => "Рабочий стол", "xdg-public-share" => "Общая папка", "xdg-templates" => "Шаблоны", _ => null,
            };
            if (path is "host" or "/" or "home" or "~" or "~/")
                continue;
            if (path is "host-os" or "host-etc" or "host-root" or "/etc" or "/usr")
                Add("Настройки и файлы системы, только чтение");
            else if (path.StartsWith("/media") || path.StartsWith("/run/media") || path.StartsWith("/mnt"))
                Add("Флешки и другие диски" + only);
            else if (path.StartsWith("xdg-run/pipewire"))
                Add("Звук, микрофон и камера");
            else if (known != null && !all)
                Add($"Папка «{known}»" + only);
            else if (known == null && !path.StartsWith("xdg-run") && !path.StartsWith("/run") && !all)
                others++;
        }
        if (others > 0)
            Add("Ещё " + Names.Count(others, "папка", "папки", "папок") + ": настройки и данные других программ");
        if (List("shared").Contains("network"))
            Add("Интернет и локальная сеть");
        if (sockets.Contains("session-bus") || sockets.Contains("system-bus"))
            Add("Управление всеми программами и службами", true);
        if (devices.Contains("all"))
            Add("Все устройства: камера, геймпады, USB", true);
        if (devices.Contains("input"))
            Add("Геймпады и другие устройства ввода");
        if (devices.Contains("kvm"))
            Add("Виртуальные машины");
        if (devices.Contains("dri") && !devices.Contains("all"))
            Add("Видеокарта");
        if (sockets.Contains("pulseaudio"))
            Add("Звук и микрофон");
        // fallback-x11 действует, только когда Wayland нет, а в AMS он есть всегда.
        if (sockets.Contains("x11") && !sockets.Contains("fallback-x11"))
            Add("Окна X11: другие программы X11 видны ей вместе с нажатиями клавиш");
        if (sockets.Contains("cups"))
            Add("Печать");
        if (sockets.Contains("pcsc"))
            Add("Смарт-карты");
        if (sockets.Contains("ssh-auth"))
            Add("Ключи SSH");
        if (sockets.Contains("gpg-agent"))
            Add("Ключи GnuPG");
        if (List("features").Contains("bluetooth") || buses.Any(line => line.Key.StartsWith("org.bluez")))
            Add("Bluetooth");
        if (buses.Any(line => line.Key == "org.freedesktop.secrets" || line.Key.StartsWith("org.kde.kwallet")))
            Add("Хранилище паролей");
        if (buses.Any(line => line.Key.StartsWith("org.freedesktop.NetworkManager")))
            Add("Настройки сети");
        return [.. found.OrderByDescending(permission => permission.Broad)];
    }

    // Снимки. Картинки по чужим адресам не загружаем: их владелец узнал бы, кто и что смотрит.

    public static bool IsShot(string address) => address.StartsWith("https://dl.flathub.org/", StringComparison.Ordinal) && Uri.IsWellFormedUriString(address, UriKind.Absolute);

    static string Cache => Path.Combine(Environment.GetEnvironmentVariable("XDG_CACHE_HOME") is { Length: > 0 } folder ? folder : Path.Combine(Places.Home, ".cache"), "ams/flathub");

    /// <summary>Файл со снимком или null. Скачанное лежит в ~/.cache месяц.</summary>
    public static async Task<string?> Fetch(string address)
    {
        if (!IsShot(address))
            return null;
        try
        {
            Directory.CreateDirectory(Cache);
            var file = Path.Combine(Cache, Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(Encoding.UTF8.GetBytes(address)))[..32]);
            if (File.Exists(file))
                return file;
            var part = file + "." + Environment.ProcessId;
            using var curl = Process.Start(new ProcessStartInfo("curl", ["--silent", "--fail", "--proto", "=https", "--max-time", "30", "--max-filesize", "10M", "--output", part, "--", address]))!;
            await curl.WaitForExitAsync();
            if (curl.ExitCode != 0)
            {
                File.Delete(part);
                return null;
            }
            File.Move(part, file, overwrite: true);
            return file;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or Win32Exception) { return null; }
    }

    public static void CleanCache()
    {
        try
        {
            foreach (var file in new DirectoryInfo(Cache).EnumerateFiles().Where(file => DateTime.UtcNow - file.LastWriteTimeUtc > TimeSpan.FromDays(30)))
                file.Delete();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }
}
