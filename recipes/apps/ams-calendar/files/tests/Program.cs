using Ams;
using static Ams.Test;

Check("календарь: время", () => new (string Text, string? Time)[]
{
    ("", ""), ("9", "09:00"), ("930", "09:30"), ("1530", "15:30"), ("9:30", "09:30"), ("09.30", "09:30"), (" 23 59 ", "23:59"),
    ("99", null), ("24", null), ("9:60", null), ("9:3", null), ("93000", null), ("утро", null), ("-1", null), ("9:-1", null),
}.All(pair => (Events.TryTime(pair.Text, out var time) ? new CalendarEvent(0, default, time, "", 0).TimeText : null) == pair.Time));
Check("календарь: даты", () => Dates.Month(new(2026, 5, 9)) == "Май 2026" && Dates.Long(new(2026, 12, 25)) == "25 декабря, пятница"
    && Dates.Grid(new(2026, 12, 25)) == new DateOnly(2026, 11, 30) && Dates.Grid(new(2027, 2, 1)) == new DateOnly(2027, 2, 1));
Check("календарь: события прежней версии, добавление, изменение, удаление", () =>
{
    var file = Write(At("cal", "calendar.json"), """[{ "id": 4, "date": "2026-12-31", "time": "", "title": "Ёлка", "remind": 1440, "reminded": true, "своё": 1 }]""");
    var events = new Events(file);
    var old = events.Load().Single() == new CalendarEvent(4, new(2026, 12, 31), null, "Ёлка", 1440);
    var added = events.Save(new(0, new(2999, 1, 2), new(9, 5), "Врач", 10));
    events.Save(events.Load()[0] with { Date = new(2999, 1, 1), Title = "Ёлка и гости" });
    var text = File.ReadAllText(file);
    var changed = added.Id == 5 && events.Load().Count == 2 && text.Contains("\"title\": \"Ёлка и гости\"") && text.Contains("\"своё\": 1")
        && text.Contains("\"time\": \"09:05\"") && !text.Contains("\"reminded\": true");
    events.Remove(4);
    var past = events.Save(new(0, new(2020, 1, 1), null, "Прошлое", 0));
    return old && changed && events.Load().Select(item => item.Id).SequenceEqual([5, past.Id]) && File.ReadAllText(file).Contains("\"reminded\": true")
        && new Events(At("cal", "нет.json")).Load().Count == 0;
});
Check("календарь: испорченный файл не перезаписывается", () => new[]
{
    "[{ сломано", "{}", "[1]", "[null]", """[{ "id": 1 }]""", """[{ "id": "1", "date": "2026-12-31", "time": "", "title": "а", "remind": 0 }]""",
    """[{ "id": 1, "date": "2026-02-30", "time": "", "title": "а", "remind": 0 }]""", """[{ "id": 1, "date": "2026-12-31", "time": "25:00", "title": "а", "remind": 0 }]""",
}.All(text =>
{
    var events = new Events(Write(At("cal2", "calendar.json"), text));
    bool Refuses(Action action) { try { action(); return false; } catch (InvalidDataException) { return true; } }
    return Refuses(() => events.Load()) && Refuses(() => events.Save(new(0, new(2026, 1, 1), null, "а", 0))) && Refuses(() => events.Remove(1))
        && File.ReadAllText(events.Path) == text;
}));
return Finish();
