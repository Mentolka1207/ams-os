using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.VisualTree;

namespace Ams;

/// <summary>Цвета своей темы. Меняется только образец, сама тема меняется после сохранения: опечатка не сделает окно нечитаемым.</summary>
sealed class ThemeEditor : UserControl
{
    static readonly (string Key, string Name)[] Colors =
    [
        ("night", "Фон окон"), ("surface", "Панель и карточки"), ("raised", "Кнопки и поля"), ("hover", "Кнопка под мышью"), ("line", "Линии"),
        ("text", "Текст"), ("muted", "Пояснения"), ("accent", "Главный цвет"), ("warm", "События и важное"), ("danger", "Ошибки и удаление"),
    ];

    readonly Dictionary<string, SolidColorBrush> brushes = Colors.ToDictionary(color => color.Key, _ => new SolidColorBrush());
    readonly Dictionary<string, TextBox> fields = [];
    readonly Dictionary<string, StackPanel> rows = [];
    readonly TextBox name = new() { MaxLength = 60 };
    readonly ComboBox kind = new() { ItemsSource = new[] { "Тёмная", "Светлая" }, MinWidth = 140 };
    readonly TextBlock warning = new() { TextWrapping = TextWrapping.Wrap, Foreground = App.Brush("Danger") };
    readonly Button save = new() { Content = "Сохранить", Classes = { "main" } };
    readonly ScrollViewer page = new();
    readonly StackPanel mixer = new() { Spacing = 2, Margin = new(38, 0, 0, 6) };
    readonly Slider hue = Scale("Тон", 359), saturation = Scale("Насыщенность", 100), brightness = Scale("Яркость", 100);
    ColorTheme theme = ColorTheme.Dark;
    string mixed = "";
    bool loading;

    /// <summary>Новая тема или null, если изменения не нужны.</summary>
    public event Action<ColorTheme?>? Closed;

    static Slider Scale(string name, double top)
    {
        var slider = new Slider { Maximum = top, SmallChange = 1, LargeChange = 10, TickFrequency = 1, IsSnapToTickEnabled = true, VerticalAlignment = VerticalAlignment.Center };
        AutomationProperties.SetName(slider, name);
        return slider;
    }

    public ThemeEditor()
    {
        foreach (var slider in new[] { hue, saturation, brightness })
        {
            var line = new Grid { ColumnDefinitions = new("110,*"), Height = 32 };
            line.Children.Add(new TextBlock { Text = AutomationProperties.GetName(slider), Classes = { "muted" }, VerticalAlignment = VerticalAlignment.Center });
            Grid.SetColumn(slider, 1);
            line.Children.Add(slider);
            mixer.Children.Add(line);
            slider.ValueChanged += (_, _) => Mixed();
        }

        var list = new StackPanel { Spacing = 6 };
        foreach (var (key, title) in Colors)
        {
            var sample = new Border { Width = 28, Height = 22, CornerRadius = new(5), Background = brushes[key], BorderBrush = App.Brush("Muted"), BorderThickness = new(1) };
            var open = new Button { Content = sample, Classes = { "flat" }, Padding = new(0) };
            ToolTip.SetTip(open, "Подобрать цвет");
            AutomationProperties.SetName(open, "Подобрать цвет: " + title);
            open.Click += (_, _) => Mix(mixed == key ? "" : key);
            var field = fields[key] = new TextBox { Width = 110, MaxLength = 7 };
            AutomationProperties.SetName(field, title);
            field.TextChanged += (_, _) => Typed(key);
            var line = new Grid { ColumnDefinitions = new("38,*,Auto") };
            var label = new TextBlock { Text = title, VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis };
            Grid.SetColumn(label, 1);
            Grid.SetColumn(field, 2);
            line.Children.AddRange([open, label, field]);
            rows[key] = new StackPanel { Spacing = 6, Children = { line } };
            list.Children.Add(rows[key]);
        }

        name.TextChanged += (_, _) => Check();
        AutomationProperties.SetName(name, "Имя темы");
        AutomationProperties.SetName(kind, "Вид темы");
        save.Click += (_, _) => Closed?.Invoke(Draft());
        var cancel = new Button { Content = "Отмена" };
        cancel.Click += (_, _) => Closed?.Invoke(null);

        var preview = Sample();
        // В высоком окне образец не прокручивается: он виден, какой бы цвет ни подбирали.
        var top = new Decorator { MaxWidth = 536, Margin = new(12, 12, 12, 0), IsVisible = false };
        var inside = new Decorator { Child = preview };
        SizeChanged += (_, e) =>
        {
            var high = e.NewSize.Height >= 540;
            if (high == top.IsVisible)
                return;
            (high ? inside : top).Child = null;
            (high ? top : inside).Child = preview;
            top.IsVisible = high;
            inside.IsVisible = !high;
        };
        page.Content = new StackPanel
        {
            Spacing = 12, Margin = new(12), MaxWidth = 560,
            Children =
            {
                new TextBlock { Text = "Цвета темы", Classes = { "title" } },
                new WrapPanel { ItemSpacing = 8, LineSpacing = 8, Children = { name, kind } },
                inside,
                warning,
                list,
            },
        };
        name.Width = 240;
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Margin = new(12), HorizontalAlignment = HorizontalAlignment.Right, Children = { save, cancel } };
        Grid.SetRow(page, 1);
        Grid.SetRow(buttons, 2);
        Content = new Grid { RowDefinitions = new("Auto,*,Auto"), Background = App.Brush("Night"), Children = { top, page, buttons } };
    }

    /// <summary>Кусочек панели и окна в новых цветах.</summary>
    Border Sample()
    {
        TextBlock Text(string text, string color, double size = 13) => new() { Text = text, Foreground = brushes[color], FontSize = size, VerticalAlignment = VerticalAlignment.Center };
        Border Box(Control child, string back) => new() { Child = child, Background = brushes[back], CornerRadius = new(8), Padding = new(12, 6) };
        return new Border
        {
            Background = brushes["night"], BorderBrush = brushes["line"], BorderThickness = new(1), CornerRadius = new(12), ClipToBounds = true,
            Child = new StackPanel
            {
                Children =
                {
                    new Border { Background = brushes["surface"], Padding = new(12, 8), Child = new WrapPanel { ItemSpacing = 12, Children = { Text("Панель", "text"), Text("12:30", "text"), Text("Событие", "warm") } } },
                    new StackPanel
                    {
                        Spacing = 8, Margin = new(12),
                        Children =
                        {
                            Text("Заголовок окна", "text", 16), Text("Пояснение к настройке", "muted"),
                            new WrapPanel
                            {
                                ItemSpacing = 8, LineSpacing = 8,
                                Children = { Box(Text("Главная", "night"), "accent"), Box(Text("Кнопка", "text"), "raised"), Box(Text("Под мышью", "accent"), "hover"), Box(Text("Удалить", "night"), "danger") },
                            },
                            Text("Что-то пошло не так", "danger"),
                        },
                    },
                },
            },
        };
    }

    public void Open(ColorTheme edited)
    {
        theme = edited;
        Mix("");
        name.Text = theme.Name;
        kind.SelectedIndex = theme.Light ? 1 : 0;
        foreach (var (key, field) in fields)
            field.Text = theme[key];
        page.Offset = default;
        UpdateLayout();
        name.Focus();
    }

    ColorTheme Draft() => theme with
    {
        Name = name.Text!.Trim(), Light = kind.SelectedIndex == 1,
        Colors = fields.ToDictionary(field => field.Key, field => Hex(field.Key)),
    };

    /// <summary>Решётку можно не набирать.</summary>
    string Hex(string key) => "#" + (fields[key].Text ?? "").Trim().TrimStart('#').ToLowerInvariant();

    void Typed(string key)
    {
        if (ColorTheme.IsColor(Hex(key)))
        {
            brushes[key].Color = Color.Parse(Hex(key));
            if (key == mixed && !loading)
                Scales();
        }
        Check();
    }

    void Check()
    {
        var wrong = fields.Keys.Where(key => !ColorTheme.IsColor(Hex(key))).Select(Title).ToList();
        save.IsEnabled = wrong.Count == 0 && !string.IsNullOrWhiteSpace(name.Text);
        if (wrong.Count > 0)
            warning.Text = $"Цвет пишут так: #1e2a40. Поправь: {string.Join(", ", wrong)}.";
        else if (string.IsNullOrWhiteSpace(name.Text))
            warning.Text = "Нужно имя темы.";
        else
        {
            // Самое нечитаемое сочетание для каждого цвета текста: полный список был бы длиннее самой темы.
            var hard = Draft().Unreadable().DistinctBy(pair => pair.Text).ToList();
            warning.Text = hard.Count == 0 ? "" : "Плохо читается, норма от 4,5:\n" + string.Join("\n", hard.Select(pair =>
                $"«{Title(pair.Text)}» на «{Title(pair.Back)}»: {(Math.Floor(pair.Contrast * 10) / 10).ToString("0.0").Replace('.', ',')}"));
        }
        warning.IsVisible = warning.Text != "";
    }

    static string Title(string key) => Colors.First(color => color.Key == key).Name;

    // Ползунки под строкой, цвет которой подбирают

    void Mix(string key)
    {
        if (mixed != "")
            rows[mixed].Children.Remove(mixer);
        mixed = key;
        if (key == "")
            return;
        rows[key].Children.Add(mixer);
        Scales();
        mixer.UpdateLayout();
        mixer.BringIntoView();
    }

    void Scales()
    {
        loading = true;
        var color = brushes[mixed].Color.ToHsv();
        // У серого нет тона, у чёрного нет и насыщенности: ползунки остаются на месте.
        if (color.V > 0 && color.S > 0)
            hue.Value = Math.Round(color.H);
        if (color.V > 0)
            saturation.Value = Math.Round(color.S * 100);
        brightness.Value = Math.Round(color.V * 100);
        loading = false;
    }

    void Mixed()
    {
        if (loading || mixed == "")
            return;
        loading = true;
        var color = new HsvColor(1, hue.Value, saturation.Value / 100, brightness.Value / 100).ToRgb();
        fields[mixed].Text = $"#{color.R:x2}{color.G:x2}{color.B:x2}";
        loading = false;
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        if (e.Key == Key.Escape && !kind.IsDropDownOpen)
        {
            Closed?.Invoke(null);
            e.Handled = true;
        }
        else if (e.Key == Key.Enter && e.Source is Visual source && source.FindAncestorOfType<TextBox>(includeSelf: true) != null && save.IsEnabled)
        {
            Closed?.Invoke(Draft());
            e.Handled = true;
        }
        base.OnKeyDown(e);
    }
}
