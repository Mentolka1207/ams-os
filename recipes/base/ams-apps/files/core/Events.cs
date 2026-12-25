using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Ams;

/// <summary>Событие календаря. Time пустое у события на весь день, Remind это минуты до начала, -1 без напоминания.</summary>
sealed record CalendarEvent(int Id, DateOnly Date, TimeOnly? Time, string Title, int Remind)
{
    public string TimeText => Time?.ToString("HH:mm", CultureInfo.InvariantCulture) ?? "";

    /// <summary>Событие без времени для напоминаний начинается в 9:00.</summary>
    public DateTime Start => Date.ToDateTime(Time ?? new TimeOnly(9, 0));
}

/// <summary>
/// События в ~/.config/ams/calendar.json, вид файла тот же, что в AMS 0.12:
/// [{ "id": 1, "date": "2026-12-31", "time": "15:30", "title": "Врач", "remind": 10, "reminded": false }]
/// Напоминает панель и этот файл только читает, свои отметки она хранит в reminders.json.
/// </summary>
sealed class Events(string path)
{
    public static Events User { get; } = new(System.IO.Path.Combine(System.IO.Path.GetDirectoryName(ShellConfig.User.Path)!, "calendar.json"));

    public string Path => path;

    /// <summary>Нет файла: событий нет. Файл с ошибкой: исключение, иначе запись стёрла бы события.</summary>
    public List<CalendarEvent> Load() => [.. Read().Select(node => Parse((JsonObject)node!))];

    JsonArray Read()
    {
        string text;
        try { text = File.ReadAllText(path); }
        catch (Exception error) when (error is FileNotFoundException or DirectoryNotFoundException) { return []; }
        if (string.IsNullOrWhiteSpace(text))
            return [];
        try
        {
            var events = JsonNode.Parse(text) as JsonArray ?? throw new InvalidDataException("в файле не список событий");
            foreach (var node in events)
                Parse(node as JsonObject ?? throw new InvalidDataException("в списке не событие"));
            return events;
        }
        catch (JsonException error)
        {
            throw new InvalidDataException($"ошибка в строке {error.LineNumber + 1}");
        }
        // Одно и то же имя записано в событии дважды.
        catch (ArgumentException)
        {
            throw new InvalidDataException("повторяются имена полей");
        }
    }

    static CalendarEvent Parse(JsonObject node)
    {
        T Get<T>(string name) => node[name] is JsonValue value && value.TryGetValue(out T? found) && found != null
            ? found : throw new InvalidDataException($"в событии нет поля {name} или оно неверное");
        var time = Get<string>("time");
        TimeOnly parsed = default;
        if (!DateOnly.TryParseExact(Get<string>("date"), "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var date)
            || time != "" && !TimeOnly.TryParseExact(time, "HH:mm", CultureInfo.InvariantCulture, DateTimeStyles.None, out parsed))
            throw new InvalidDataException("неверная дата или время события");
        return new(Get<int>("id"), date, time == "" ? null : parsed, Get<string>("title"), Get<int>("remind"));
    }

    /// <summary>Id 0: новое событие. Возвращает его уже с номером.</summary>
    public CalendarEvent Save(CalendarEvent item)
    {
        var events = Read();
        var old = events.OfType<JsonObject>().FirstOrDefault(node => item.Id != 0 && Parse(node).Id == item.Id);
        if (old == null)
        {
            item = item with { Id = events.OfType<JsonObject>().Select(node => Parse(node).Id).Append(0).Max() + 1 };
            events.Add((JsonNode)(old = []));
        }
        old["id"] = item.Id;
        old["date"] = item.Date.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
        old["time"] = item.TimeText;
        old["title"] = item.Title;
        old["remind"] = item.Remind;
        // О том, что уже прошло, напоминать поздно.
        old["reminded"] = item.Start < DateTime.Now;
        ShellConfig.Write(path, events);
        return item;
    }

    public void Remove(int id)
    {
        var events = Read();
        foreach (var node in events.OfType<JsonObject>().Where(node => Parse(node).Id == id).ToList())
            events.Remove(node);
        ShellConfig.Write(path, events);
    }

    /// <summary>«9», «930», «9:30» и «09.30» это время. Пустая строка: весь день.</summary>
    public static bool TryTime(string text, out TimeOnly? time)
    {
        time = null;
        text = text.Trim();
        if (text == "")
            return true;
        var digits = text.TakeWhile(char.IsAsciiDigit).Count();
        // «930»: минуты это последние две цифры.
        var (hour, minute) = digits switch
        {
            3 or 4 when digits == text.Length => (text[..^2], text[^2..]),
            1 or 2 when digits == text.Length => (text, "0"),
            1 or 2 when text.Length == digits + 3 && ":., -".Contains(text[digits]) => (text[..digits], text[(digits + 1)..]),
            _ => ("", ""),
        };
        if (!int.TryParse(hour, NumberStyles.None, CultureInfo.InvariantCulture, out var h)
            || !int.TryParse(minute, NumberStyles.None, CultureInfo.InvariantCulture, out var m) || h > 23 || m > 59)
            return false;
        time = new TimeOnly(h, m);
        return true;
    }
}

/// <summary>Даты по-русски: данных ICU в AMS нет.</summary>
static class Dates
{
    static readonly string[] Months = ["Январь", "Февраль", "Март", "Апрель", "Май", "Июнь", "Июль", "Август", "Сентябрь", "Октябрь", "Ноябрь", "Декабрь"];
    static readonly string[] OfMonths = ["января", "февраля", "марта", "апреля", "мая", "июня", "июля", "августа", "сентября", "октября", "ноября", "декабря"];
    static readonly string[] Weekdays = ["воскресенье", "понедельник", "вторник", "среда", "четверг", "пятница", "суббота"];

    public static string Month(DateOnly day) => $"{Months[day.Month - 1]} {day.Year}";
    public static string Long(DateOnly day) => $"{day.Day} {OfMonths[day.Month - 1]}, {Weekdays[(int)day.DayOfWeek]}";

    /// <summary>Шесть недель с понедельника, в которых лежит месяц.</summary>
    public static DateOnly Grid(DateOnly day)
    {
        var first = new DateOnly(day.Year, day.Month, 1);
        return first.AddDays(-(((int)first.DayOfWeek + 6) % 7));
    }
}
