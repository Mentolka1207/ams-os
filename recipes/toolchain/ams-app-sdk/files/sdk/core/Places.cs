using System.Text.RegularExpressions;

namespace Ams;

/// <summary>Папки пользователя и подключённые диски.</summary>
static partial class Places
{
    public static string Home { get; } = Environment.GetEnvironmentVariable("HOME") is { Length: > 0 } home ? home.TrimEnd('/') : "/";

    [GeneratedRegex(@"\\([0-7]{3})")]
    private static partial Regex Octal();

    /// <summary>Точки монтирования из /proc/self/mounts. Пробел там записан как \040.</summary>
    public static IEnumerable<string> Mounts() => File.ReadLines("/proc/self/mounts")
        .Select(line => line.Split(' '))
        .Where(fields => fields.Length > 2 && (fields[0].StartsWith("/dev/") || fields[2] is "tmpfs" or "nfs" or "nfs4" or "cifs" or "9p" or "virtiofs"))
        .Select(fields => Octal().Replace(fields[1], match => ((char)Convert.ToInt32(match.Groups[1].Value, 8)).ToString()));

    /// <summary>Флешки и диски, которые пользователь подключил сам.</summary>
    public static IEnumerable<string> Drives() => Mounts()
        .Where(path => path.StartsWith("/run/media/") || path.StartsWith("/media/") || path.StartsWith("/mnt/") || path == "/mnt")
        .Distinct().Order(StringComparer.Ordinal);

    public static string MountPoint(string path) => Mounts()
        .Where(root => root == "/" || path.StartsWith(root + "/", StringComparison.Ordinal))
        .MaxBy(root => root.Length) ?? "/";

    /// <summary>Обычные папки: названия по-русски, как их создаёт человек, или по-английски.</summary>
    public static string? Known(params string[] names) =>
        names.Select(name => Path.Combine(Home, name)).FirstOrDefault(Directory.Exists);

    public static string? Pictures => Known("Картинки", "Изображения", "Pictures");
}
