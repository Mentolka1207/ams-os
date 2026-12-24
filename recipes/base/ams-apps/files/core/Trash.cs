using System.Globalization;

namespace Ams;

/// <summary>Корзина по правилам freedesktop.org: ~/.local/share/Trash, на других дисках .Trash-номер в корне диска.</summary>
static class Trash
{
    public sealed record Item(string Name, string Original, DateTime Deleted, string File, string Info);

    static string Home => Path.Combine(
        Environment.GetEnvironmentVariable("XDG_DATA_HOME") is { Length: > 0 } data ? data : Path.Combine(Places.Home, ".local/share"), "Trash");

    static string OnDisk(string root) => Path.Combine(root, $".Trash-{Native.geteuid()}");

    const UnixFileMode Private = UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute;

    public static void Put(string path)
    {
        // Папка настоящая, а последнее имя нет: ссылка уезжает в корзину сама, а не её цель.
        path = Path.Combine(Native.RealPath(Path.GetDirectoryName(path)!), Path.GetFileName(path));
        if ((Native.RealPath(Places.Home) + "/").StartsWith(path + "/", StringComparison.Ordinal))
            throw new IOException("домашнюю папку удалить нельзя");
        if ((path + "/").StartsWith(Home + "/", StringComparison.Ordinal) || (Home + "/").StartsWith(path + "/", StringComparison.Ordinal))
            throw new IOException("это сама корзина");
        if (Put(path, Home, path) is not Native.OtherDevice and var error)
        {
            if (error != 0)
                throw Native.Failure(error);
            return;
        }
        var root = Places.MountPoint(path);
        error = Put(path, OnDisk(root), Path.GetRelativePath(root, path));
        if (error != 0)
            throw Native.Failure(error);
    }

    static int Put(string path, string trash, string original)
    {
        Directory.CreateDirectory(Path.Combine(trash, "files"), Private);
        Directory.CreateDirectory(Path.Combine(trash, "info"), Private);
        var name = Path.GetFileName(path);
        for (var number = 1; ; number++)
        {
            var stored = number == 1 ? name : $"{number}.{name}";
            // Обрезаем длинное имя, чтобы поместилось окончание .trashinfo. Настоящее имя хранится внутри.
            while (System.Text.Encoding.UTF8.GetByteCount(stored) > 240)
                stored = stored[..^1];
            var info = Path.Combine(trash, "info", stored + ".trashinfo");
            try
            {
                using var stream = new FileStream(info, FileMode.CreateNew);
                using var writer = new StreamWriter(stream);
                var encoded = string.Join('/', original.Split('/').Select(Uri.EscapeDataString));
                writer.Write($"[Trash Info]\nPath={encoded}\nDeletionDate={DateTime.Now:yyyy-MM-ddTHH:mm:ss}\n");
            }
            catch (IOException) when (File.Exists(info))
            {
                continue;
            }
            var error = Native.Rename(path, Path.Combine(trash, "files", stored));
            if (error != 0)
                File.Delete(info);
            if (error != Native.Exists)
                return error;
        }
    }

    public static List<Item> List()
    {
        var items = new List<Item>();
        Read(Home, "/", items);
        foreach (var root in Places.Mounts().Distinct())
            Read(OnDisk(root), root, items);
        return items;
    }

    static void Read(string trash, string root, List<Item> items)
    {
        string[] infos;
        try { infos = Directory.GetFiles(Path.Combine(trash, "info"), "*.trashinfo"); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return; }
        foreach (var info in infos)
        {
            try
            {
                var lines = File.ReadAllLines(info);
                string Value(string key) => lines.FirstOrDefault(line => line.StartsWith(key + "="))?[(key.Length + 1)..] ?? "";
                var original = Path.Combine(root, Uri.UnescapeDataString(Value("Path")));
                var file = Path.Combine(trash, "files", Path.GetFileNameWithoutExtension(info));
                if (Native.Stat(file).Kind == Native.Kind.Missing || Path.GetFileName(original) == "")
                    continue;
                DateTime.TryParse(Value("DeletionDate"), CultureInfo.InvariantCulture, out var deleted);
                items.Add(new(Path.GetFileName(original), original, deleted, file, info));
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        }
    }

    /// <summary>Возвращает на место. Если имя уже занято, рядом появится «имя (2)».</summary>
    public static string Restore(Item item)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(item.Original)!);
        var target = Names.Free(item.Original);
        var error = Native.Rename(item.File, target);
        if (error != 0)
            throw Native.Failure(error);
        File.Delete(item.Info);
        return target;
    }

    public static void Delete(Item item)
    {
        DeleteForever(item.File);
        File.Delete(item.Info);
    }

    /// <summary>Удаляет без корзины. По ссылкам не ходит: удаляется сама ссылка.</summary>
    public static void DeleteForever(string path)
    {
        if (Native.Stat(path).Kind == Native.Kind.Folder)
            Directory.Delete(path, recursive: true);
        else
            File.Delete(path);
    }
}
