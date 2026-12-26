using System.Globalization;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;

namespace Ams;

/// <summary>Строка списка событий.</summary>
sealed record CalendarRow(CalendarEvent Event)
{
    public string Time => Event.Time == null ? "весь день" : Event.TimeText;
    public string Title => Event.Title;
    public bool Remind => Event.Remind >= 0;
}

/// <summary>Месяц и события выбранного дня. Напоминает о них панель, окно для этого не нужно.</summary>
sealed partial class CalendarWindow : Window
{
    static readonly (int Minutes, string Text)[] Reminders =
        [(-1, "Не напоминать"), (0, "Напомнить в начале"), (10, "Напомнить за 10 минут"), (60, "Напомнить за час"), (1440, "Напомнить за день")];

    readonly Events store = Events.User;
    // Полночь может наступить при открытом окне.
    readonly DispatcherTimer clock = new() { Interval = TimeSpan.FromSeconds(20) };
    List<CalendarEvent> events = [];
    List<int> choices = [];
    DateOnly today = DateOnly.FromDateTime(DateTime.Now), day;
    CalendarEvent? edited;
    bool readable, loading;
    bool? wide;

    public CalendarWindow(string argument)
    {
        InitializeComponent();
        day = DateOnly.TryParseExact(argument, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var wanted) ? wanted : today;
        foreach (var name in new[] { "пн", "вт", "ср", "чт", "пт", "сб", "вс" })
            Weekdays.Children.Add(new TextBlock { Text = name, Classes = { "muted" }, HorizontalAlignment = HorizontalAlignment.Center, Margin = new(0, 0, 0, 4) });
        SizeChanged += (_, _) => Arrange();
        Activated += (_, _) => Reload();
        App.SettingsChanged += Reload;
        clock.Tick += (_, _) =>
        {
            var now = DateOnly.FromDateTime(DateTime.Now);
            if (now == today)
                return;
            if (day == today)
                day = now;
            today = now;
            ShowMonth();
            ShowDay();
        };
        clock.Start();
        TimeBox.KeyDown += OnFormKey;
        TitleBox.KeyDown += OnFormKey;
        // Tab приходит на строку, но не выбирает её, а стрелке в списке из одной строки идти некуда.
        List.AddHandler(KeyDownEvent, (_, e) =>
        {
            if (List.SelectedIndex >= 0 || e.KeyModifiers != KeyModifiers.None || e.Key is not (Key.Up or Key.Down or Key.Enter or Key.Space)
                || e.Source is not Control { DataContext: CalendarRow row })
                return;
            List.SelectedItem = row;
            e.Handled = true;
        }, RoutingStrategies.Tunnel);
        MonthPart.PointerWheelChanged += (_, e) =>
        {
            // Узкое окно колесом прокручивается.
            if (wide != true || e.Delta.Y == 0)
                return;
            Turn(e.Delta.Y > 0 ? -1 : 1);
            e.Handled = true;
        };
        AddHandler(KeyDownEvent, OnKey, RoutingStrategies.Bubble);
        Opened += (_, _) => MonthPart.Focus();
        Arrange();
        Reload();
        Edit(null);
    }

    /// <summary>В широком окне день справа от месяца, в узком под ним.</summary>
    void Arrange()
    {
        var now = (Bounds.Width > 0 ? Bounds.Width : Width) >= 640;
        if (now == wide)
            return;
        wide = now;
        Page.ColumnDefinitions = new(now ? "3*,12,2*" : "*");
        Page.RowDefinitions = new(now ? "*" : "Auto,12,Auto");
        Grid.SetColumn(DayPart, now ? 2 : 0);
        Grid.SetRow(DayPart, now ? 0 : 2);
        Scroll.VerticalScrollBarVisibility = now ? Avalonia.Controls.Primitives.ScrollBarVisibility.Disabled : Avalonia.Controls.Primitives.ScrollBarVisibility.Auto;
    }

    void Reload()
    {
        try
        {
            events = store.Load();
            readable = true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidDataException)
        {
            events = [];
            readable = false;
            Tell($"События не читаются: {Native.Explain(error)}. Поправь файл {store.Path} или удали его.");
        }
        if (readable && !Form.IsEnabled)
            Tell("");
        Form.IsEnabled = readable;
        ShowMonth();
        ShowDay();
        // Событие, которое сейчас меняют, могли удалить в другом окне. Набранное не пропадёт: станет новым.
        if (edited != null && readable && events.All(item => item.Id != edited.Id))
        {
            edited = null;
            ShowForm();
        }
    }

    void Tell(string problem)
    {
        Problem.Text = problem;
        Problem.IsVisible = problem != "";
    }

    void ShowMonth()
    {
        MonthTitle.Text = Dates.Month(day);
        var busy = events.Select(item => item.Date).ToHashSet();
        Days.Children.Clear();
        var first = Dates.Grid(day);
        for (var i = 0; i < 42; i++)
        {
            var date = first.AddDays(i);
            var weekend = date.DayOfWeek is DayOfWeek.Saturday or DayOfWeek.Sunday;
            var content = new Panel();
            content.Children.Add(new TextBlock
            {
                Text = date.Day.ToString(CultureInfo.InvariantCulture),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
                Foreground = App.Brush(date == today ? "Accent" : weekend ? "Warm" : "Text"),
            });
            // Точка под числом: в этот день что-то есть.
            if (busy.Contains(date))
                content.Children.Add(new Border
                {
                    Width = 5, Height = 5, CornerRadius = new(3), Margin = new(0, 0, 0, 3), Background = App.Brush("Accent"),
                    HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Bottom,
                });
            var button = new Button { Content = content, Classes = { "day" }, Opacity = date.Month == day.Month ? 1 : 0.4 };
            button.Classes.Set("today", date == today);
            button.Classes.Set("picked", date == day);
            button.Click += (_, _) =>
            {
                Pick(date);
                MonthPart.Focus();
            };
            Days.Children.Add(button);
        }
    }

    void ShowDay()
    {
        DayTitle.Text = (day == today ? "Сегодня, " : "") + Dates.Long(day);
        var rows = events.Where(item => item.Date == day).OrderBy(item => item.TimeText, StringComparer.Ordinal).ThenBy(item => item.Id)
            .Select(item => new CalendarRow(item)).ToList();
        loading = true;
        // Прежний список не трогаем: в нём может быть фокус.
        if (List.ItemsSource is not List<CalendarRow> old || !old.SequenceEqual(rows))
            List.ItemsSource = rows;
        List.SelectedIndex = edited == null ? -1 : rows.FindIndex(row => row.Event.Id == edited.Id);
        loading = false;
        Empty.IsVisible = rows.Count == 0;
    }

    void Pick(DateOnly date)
    {
        day = date;
        Edit(null);
        ShowMonth();
        ShowDay();
    }

    /// <summary>Листание выбирает сегодня или первое число.</summary>
    void Turn(int months)
    {
        var first = new DateOnly(day.Year, day.Month, 1);
        if (months < 0 ? first <= new DateOnly(1, 2, 1) : first >= new DateOnly(9999, 11, 1))
            return;
        first = first.AddMonths(months);
        Pick(first.Year == today.Year && first.Month == today.Month ? today : first);
    }

    /// <summary>null: форма для нового события.</summary>
    void Edit(CalendarEvent? item)
    {
        edited = item;
        TimeBox.Text = item?.TimeText ?? "";
        TitleBox.Text = item?.Title ?? "";
        // Своё число минут из файла тоже должно быть в списке.
        var own = item == null || Reminders.Any(choice => choice.Minutes == item.Remind) ? Reminders
            : [.. Reminders, (item.Remind, "Напомнить за " + Names.Count(item.Remind, "минуту", "минуты", "минут"))];
        choices = [.. own.Select(choice => choice.Minutes)];
        RemindBox.ItemsSource = own.Select(choice => choice.Text).ToList();
        RemindBox.SelectedIndex = choices.IndexOf(item?.Remind ?? 10);
        ShowForm();
        if (readable)
            Tell("");
    }

    void ShowForm()
    {
        FormTitle.Text = edited == null ? "Новое событие" : "Изменить событие";
        SaveButton.Content = edited == null ? "Добавить" : "Сохранить";
        DeleteButton.IsVisible = CancelButton.IsVisible = edited != null;
    }

    void OnSelection(object? sender, SelectionChangedEventArgs e)
    {
        if (!loading && List.SelectedItem is CalendarRow row)
            Edit(row.Event);
    }

    void Submit()
    {
        if (!Events.TryTime(TimeBox.Text ?? "", out var time))
        {
            Tell("Время пишут так: 15:30");
            TimeBox.Focus();
            return;
        }
        var title = (TitleBox.Text ?? "").Trim();
        if (title == "")
        {
            Tell("Напиши название события");
            TitleBox.Focus();
            return;
        }
        var item = new CalendarEvent(edited?.Id ?? 0, day, time, title, choices[Math.Max(0, RemindBox.SelectedIndex)]);
        if (Change(() => store.Save(item)))
            TimeBox.Focus();
    }

    /// <summary>Не сохранилось: набранное остаётся в полях.</summary>
    bool Change(Action action)
    {
        try
        {
            action();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidDataException)
        {
            Tell("Событие не сохранилось: " + Native.Explain(error));
            return false;
        }
        Edit(null);
        Reload();
        return true;
    }

    async Task Delete()
    {
        if (edited is not { } item || (await Overlay.Ask("Удалить событие?", item.Title, ["Удалить", "Отмена"], danger: true)).Button != 0)
            return;
        if (Change(() => store.Remove(item.Id)))
            MonthPart.Focus();
    }

    void OnSave(object? sender, RoutedEventArgs e) => Submit();
    async void OnDelete(object? sender, RoutedEventArgs e) => await Delete();
    void OnPrevious(object? sender, RoutedEventArgs e) => Turn(-1);
    void OnNext(object? sender, RoutedEventArgs e) => Turn(1);
    void OnToday(object? sender, RoutedEventArgs e) => Pick(today);

    void OnCancel(object? sender, RoutedEventArgs e)
    {
        Edit(null);
        ShowDay();
        MonthPart.Focus();
    }

    void OnFormKey(object? sender, KeyEventArgs e)
    {
        if (e.Key != Key.Enter)
            return;
        e.Handled = true;
        Submit();
    }

    async void OnKey(object? sender, KeyEventArgs e)
    {
        if (e.Handled || Overlay.IsVisible)
            return;
        var typing = e.Source is TextBox or ComboBox or ComboBoxItem;
        e.Handled = true;
        if (e.KeyModifiers == KeyModifiers.Control && e.PhysicalKey == PhysicalKey.N)
        {
            Edit(null);
            ShowDay();
            TimeBox.Focus();
        }
        else if (e.KeyModifiers != KeyModifiers.None)
            e.Handled = false;
        else if (e.Key is Key.PageUp or Key.PageDown)
            Turn(e.Key == Key.PageUp ? -1 : 1);
        else if (e.Key == Key.Escape && (edited != null || !MonthPart.IsFocused))
            OnCancel(null, new());
        else if (e.Key == Key.Delete && !typing && edited != null)
            await Delete();
        else if (MonthPart.IsFocused && e.Key is (Key.Left or Key.Right or Key.Up or Key.Down))
            Step(e.Key switch { Key.Left => -1, Key.Right => 1, Key.Up => -7, _ => 7 });
        else if (MonthPart.IsFocused && e.Key == Key.Home)
            Pick(today);
        else if (MonthPart.IsFocused && e.Key == Key.Enter)
            TimeBox.Focus();
        else
            e.Handled = false;
    }

    void Step(int days)
    {
        var number = day.DayNumber + days;
        if (number >= DateOnly.MinValue.DayNumber + 60 && number <= DateOnly.MaxValue.DayNumber - 60)
            Pick(DateOnly.FromDayNumber(number));
    }
}
