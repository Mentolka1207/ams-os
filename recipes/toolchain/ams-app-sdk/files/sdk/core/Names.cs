using System.Text;

namespace Ams;

/// <summary>Имена файлов: порядок в списке, свободное имя и проверка.</summary>
static class Names
{
    /// <summary>Без учёта регистра, ё рядом с е, числа по величине: «файл 2» раньше, чем «файл 10».</summary>
    public static int Compare(string a, string b)
    {
        int i = 0, j = 0;
        while (i < a.Length && j < b.Length)
        {
            if (char.IsAsciiDigit(a[i]) && char.IsAsciiDigit(b[j]))
            {
                var x = Number(a, ref i);
                var y = Number(b, ref j);
                var order = x.Length != y.Length ? x.Length.CompareTo(y.Length) : x.SequenceCompareTo(y);
                if (order != 0)
                    return order;
                continue;
            }
            var letters = Weight(a[i++]).CompareTo(Weight(b[j++]));
            if (letters != 0)
                return letters;
        }
        var rest = (a.Length - i).CompareTo(b.Length - j);
        return rest != 0 ? rest : string.CompareOrdinal(a, b);
    }

    static ReadOnlySpan<char> Number(string text, ref int at)
    {
        var start = at;
        while (at < text.Length && char.IsAsciiDigit(text[at]))
            at++;
        return text.AsSpan(start, at - start).TrimStart('0');
    }

    static int Weight(char c)
    {
        c = char.ToLowerInvariant(c);
        return c == 'ё' ? 'е' * 2 + 1 : c * 2;
    }

    /// <summary>Свободное имя рядом с занятым: «отчёт (2).txt».</summary>
    public static string Free(string path)
    {
        if (Native.Stat(path).Kind == Native.Kind.Missing)
            return path;
        var folder = Path.GetDirectoryName(path)!;
        var name = Path.GetFileName(path);
        // У скрытых файлов вроде .bashrc точка в начале не отделяет расширение.
        var dot = Native.Stat(path).Kind == Native.Kind.Folder ? -1 : name.LastIndexOf('.');
        if (dot > 4 && name.AsSpan(0, dot).EndsWith(".tar"))
            dot -= 4;
        var (stem, extension) = dot > 0 ? (name[..dot], name[dot..]) : (name, "");
        for (var number = 2; ; number++)
        {
            var next = Path.Combine(folder, $"{stem} ({number}){extension}");
            if (Native.Stat(next).Kind == Native.Kind.Missing)
                return next;
        }
    }

    /// <summary>Что не так с именем, или null.</summary>
    public static string? Problem(string name) => name switch
    {
        "" => "Введи имя",
        "." or ".." => "Это имя занято системой",
        _ when name.Contains('/') || name.Contains('\0') => "В имени не может быть знака /",
        _ when Encoding.UTF8.GetByteCount(name) > 255 => "Слишком длинное имя",
        _ => null,
    };

    static readonly string[] Units = ["Б", "КБ", "МБ", "ГБ", "ТБ"];

    public static string Size(long bytes)
    {
        double value = bytes;
        var unit = 0;
        for (; value >= 1000 && unit < Units.Length - 1; unit++)
            value /= 1024;
        var text = unit == 0 || value >= 100 ? value.ToString("0") : value.ToString("0.#");
        return $"{text.Replace('.', ',')} {Units[unit]}";
    }

    /// <summary>Слово при числе: 1 файл, 2 файла, 5 файлов.</summary>
    public static string Count(int n, string one, string few, string many)
    {
        var word = n % 100 is >= 11 and <= 14 ? many : (n % 10) switch { 1 => one, >= 2 and <= 4 => few, _ => many };
        return $"{n} {word}";
    }
}
