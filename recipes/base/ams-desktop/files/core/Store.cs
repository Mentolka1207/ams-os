using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Ams;

/// <summary>Программа из каталога магазина. Installed это версия на этом компьютере или пустая строка.</summary>
sealed record StoreApp(string Id, string Name, string Summary, string Description, string News, string Icon, string Version, string Needs,
    long Download, long Size, IReadOnlyList<string> Shots, string Installed)
{
    public bool IsInstalled => Installed != "";
    public bool HasUpdate => IsInstalled && Store.Compare(Version, Installed) > 0;
}

/// <summary>
/// Каталог, который загружает и проверяет служба ams-store, и просьбы к ней. Прав root у окна нет,
/// правила службы описаны в пакете ams-store, файлы gate.c и store.
/// </summary>
sealed class Store(string root = "/", string socket = "/run/ams-store.sock")
{
    readonly string catalog = Path.Combine(root, "var/lib/ams-store/catalog");

    /// <summary>Версия AMS из os-release.</summary>
    public string System { get; } = Line(Path.Combine(root, "etc/os-release"), "VERSION_ID=");

    static string Line(string file, string start)
    {
        try { return File.ReadLines(file).FirstOrDefault(line => line.StartsWith(start))?[start.Length..].Trim('"') ?? ""; }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return ""; }
    }

    /// <summary>Пустой список, если каталога ещё нет.</summary>
    public List<StoreApp> Load()
    {
        string text;
        try { text = File.ReadAllText(Path.Combine(catalog, "catalog.json")); }
        catch (Exception error) when (error is FileNotFoundException or DirectoryNotFoundException) { return []; }
        try
        {
            var installed = Installed();
            return JsonNode.Parse(text)!["apps"]!.AsArray().Select(node =>
            {
                string Text(string key) => node![key]!.GetValue<string>();
                return new StoreApp(Text("id"), Text("name"), Text("summary"), Text("description"), Text("news"), Text("icon"), Text("version"), Text("needs"),
                    node!["download"]!.GetValue<long>(), node["size"]!.GetValue<long>(),
                    [.. node["shots"]!.AsArray().Select(shot => Path.Combine(catalog, shot!.GetValue<string>()))],
                    installed.GetValueOrDefault(Text("id"), ""));
            }).ToList();
        }
        catch (Exception error) when (error is JsonException or InvalidOperationException or NullReferenceException or FormatException)
        {
            throw new InvalidDataException("каталог повреждён");
        }
    }

    /// <summary>Имена и версии пакетов из базы pacman: каталоги вида ams-calendar-1-1.</summary>
    Dictionary<string, string> Installed()
    {
        var found = new Dictionary<string, string>();
        try
        {
            foreach (var folder in Directory.EnumerateDirectories(Path.Combine(root, "var/lib/pacman/local")))
            {
                var name = Path.GetFileName(folder);
                var release = name.LastIndexOf('-');
                var version = release > 0 ? name.LastIndexOf('-', release - 1) : -1;
                if (version > 0)
                    found[name[..version]] = name[(version + 1)..];
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        return found;
    }

    /// <summary>Версии из чисел через точку и дефис, других в каталоге не бывает: это проверяет ci/catalog.py.</summary>
    public static int Compare(string a, string b)
    {
        static long[] Parts(string text) => [.. text.Split('.').Select(part => long.TryParse(part, out var number) ? number : 0)];
        var (x, y) = (a.Split('-', 2), b.Split('-', 2));
        var order = Parts(x[0]).AsSpan().SequenceCompareTo(Parts(y[0]));
        return order != 0 || x.Length < 2 || y.Length < 2 ? order : Parts(x[1]).AsSpan().SequenceCompareTo(Parts(y[1]));
    }

    /// <summary>Просит службу и ждёт ответа. null, если всё получилось, иначе причина для человека.</summary>
    public async Task<string?> Ask(string request, Action<string>? progress = null)
    {
        try
        {
            using var connection = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
            await connection.ConnectAsync(new UnixDomainSocketEndPoint(socket));
            await using var stream = new NetworkStream(connection);
            await stream.WriteAsync(Encoding.UTF8.GetBytes(request + "\n"));
            using var reader = new StreamReader(stream);
            while (await reader.ReadLineAsync() is { } line)
            {
                if (line == "ok")
                    return null;
                if (line.StartsWith("error "))
                    return line[6..];
                if (line.StartsWith("progress "))
                    progress?.Invoke(line[9..]);
            }
            return "Служба магазина не ответила. Подробности: journalctl -t ams-store";
        }
        catch (Exception error) when (error is SocketException or IOException)
        {
            return "Служба магазина не отвечает";
        }
    }
}
