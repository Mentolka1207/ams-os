using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Layout;
using Avalonia.Media;

namespace Ams;

/// <summary>Дополнительные вопросы программы: галочка или список, если есть варианты.</summary>
sealed class ChoiceFields
{
    readonly List<(string Id, Func<string> Value)> fields = [];

    public ChoiceFields(IReadOnlyList<PortalChoice> choices, StackPanel panel)
    {
        panel.IsVisible = choices.Count > 0;
        foreach (var choice in choices)
            if (choice.Options.Count == 0)
            {
                var box = new CheckBox { Content = choice.Label, IsChecked = choice.Initial == "true" };
                panel.Children.Add(box);
                fields.Add((choice.Id, () => box.IsChecked == true ? "true" : "false"));
            }
            else
            {
                var box = new ComboBox
                {
                    ItemsSource = choice.Options.Select(option => option.Label).ToList(),
                    SelectedIndex = Math.Max(0, choice.Options.ToList().FindIndex(option => option.Id == choice.Initial)),
                };
                panel.Children.Add(new StackPanel
                {
                    Orientation = Orientation.Horizontal, Spacing = 10,
                    Children = { new TextBlock { Text = choice.Label, VerticalAlignment = VerticalAlignment.Center }, box },
                });
                fields.Add((choice.Id, () => choice.Options[Math.Max(0, box.SelectedIndex)].Id));
            }
    }

    public IEnumerable<(string Id, string Value)> Values => fields.Select(one => (one.Id, one.Value()));
}

/// <summary>Окно с ответом для ams-portal. Esc закрывает его без ответа, это отказ.</summary>
abstract class PortalWindow : Window
{
    public string Answer { get; protected set; } = "";

    protected PortalWindow(double width, double height)
    {
        (Width, Height, MinWidth, MinHeight, CanMinimize) = (width, height, 280, 200, false);
        AddHandler(KeyDownEvent, (_, e) =>
        {
            if (e.Key != Key.Escape || e.KeyModifiers != KeyModifiers.None)
                return;
            e.Handled = true;
            Close();
        }, RoutingStrategies.Tunnel);
    }

    protected static StackPanel Buttons(params Button[] buttons)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Spacing = 8, Margin = new(0, 14, 0, 0) };
        row.Children.AddRange(buttons);
        return row;
    }
}

/// <summary>Чем открыть файл. Подходящие программы сверху, остальные ниже.</summary>
sealed class AppsWindow : PortalWindow
{
    sealed record Row(MenuProgram Program, bool Fits);

    readonly ListBox list = new() { Focusable = true };

    public AppsWindow(PortalRequest request) : base(460, 520)
    {
        Title = "Чем открыть";
        var fits = request.Apps.Select(Programs.Find).OfType<MenuProgram>().ToList();
        var rows = fits.Select(program => new Row(program, true))
            .Concat(Programs.List().Where(program => !fits.Any(other => other.Id == program.Id)).Select(program => new Row(program, false))).ToList();
        list.ItemsSource = rows;
        list.SelectedIndex = rows.Count > 0 ? 0 : -1;
        list.ItemTemplate = new Avalonia.Controls.Templates.FuncDataTemplate<Row>((row, _) => new Grid
        {
            ColumnDefinitions = new("Auto,*,Auto"), Height = 36,
            Children =
            {
                new Thumbnail { File = row == null ? "" : Programs.IconFile(row.Program.Icon), Limit = 128, Width = 28, Height = 28 },
                At(1, new TextBlock { Text = row?.Program.Name, Margin = new(12, 0), VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis }),
                At(2, new TextBlock { Text = row?.Fits == true ? "Подходит" : "", Classes = { "muted" }, VerticalAlignment = VerticalAlignment.Center }),
            },
        });
        list.DoubleTapped += (_, e) => { if ((e.Source as Control)?.DataContext is Row) Accept(); };
        AddHandler(KeyDownEvent, (_, e) =>
        {
            if (e.Key != Key.Enter || !list.IsKeyboardFocusWithin)
                return;
            e.Handled = true;
            Accept();
        }, RoutingStrategies.Tunnel);

        var open = new Button { Content = "Открыть", Classes = { "main" }, IsEnabled = rows.Count > 0 };
        open.Click += (_, _) => Accept();
        var cancel = new Button { Content = "Отмена" };
        cancel.Click += (_, _) => Close();
        Content = new Grid
        {
            RowDefinitions = new("Auto,*,Auto"), Margin = new(16),
            Children =
            {
                new TextBlock { Text = request.Name != "" ? $"Чем открыть «{request.Name}»?" : "Чем открыть?", Classes = { "title" }, TextWrapping = TextWrapping.Wrap, Margin = new(0, 0, 0, 12) },
                Down(1, list),
                Down(2, Buttons(cancel, open)),
            },
        };
        Opened += (_, _) => ((Control?)list.ContainerFromIndex(0) ?? list).Focus();
    }

    static T At<T>(int column, T control) where T : Control { Grid.SetColumn(control, column); return control; }
    static T Down<T>(int row, T control) where T : Control { Grid.SetRow(control, row); return control; }

    void Accept()
    {
        if (list.SelectedItem is not Row row)
            return;
        Answer = PortalRequest.Answer(null, -1, [], row.Program.Id);
        Close();
    }
}

/// <summary>Программа просит разрешение, например на камеру.</summary>
sealed class AccessWindow : PortalWindow
{
    public AccessWindow(PortalRequest request) : base(440, double.NaN)
    {
        Title = "Разрешение";
        SizeToContent = SizeToContent.Height;
        var panel = new StackPanel { Spacing = 10, Margin = new(20) };
        panel.Children.Add(new TextBlock { Text = request.Title, Classes = { "title" }, TextWrapping = TextWrapping.Wrap });
        foreach (var text in new[] { request.App != "" ? "Просит программа «" + request.App + "»." : "", request.Subtitle, request.Body }.Where(text => text != ""))
            panel.Children.Add(new TextBlock { Text = text, Classes = { "muted" }, TextWrapping = TextWrapping.Wrap });
        var fields = new StackPanel { Spacing = 6 };
        var choices = new ChoiceFields(request.Choices, fields);
        panel.Children.Add(fields);
        var deny = new Button { Content = request.Deny != "" ? request.Deny : "Запретить" };
        deny.Click += (_, _) => Close();
        var grant = new Button { Content = request.Accept != "" ? request.Accept : "Разрешить", Classes = { "main" } };
        grant.Click += (_, _) =>
        {
            Answer = PortalRequest.Answer(null, -1, choices.Values);
            Close();
        };
        panel.Children.Add(Buttons(deny, grant));
        Content = panel;
        // Случайный Enter ничего не разрешает.
        Opened += (_, _) => deny.Focus(NavigationMethod.Tab);
    }
}
