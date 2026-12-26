using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Input.Platform;
using Avalonia.Interactivity;
using Avalonia.Media;

namespace Ams;

/// <summary>Строка списка прошлых вычислений.</summary>
sealed record CalculatorEntry(Calculator.Entry Source)
{
    public string Expression => Source.Expression + " =";
    public string Answer => Source.Answer;
}

/// <summary>Небольшое окно поверх остальных, см. правило в ams.kdl из ams-shell.</summary>
sealed partial class CalculatorWindow : Window
{
    readonly Calculator calculator = new();

    public CalculatorWindow()
    {
        InitializeComponent();
        const string keys = "C()⌫789÷456×123−0,%+=";
        for (var i = 0; i < keys.Length; i++)
        {
            var key = keys[i];
            var button = new Button { Content = key.ToString(), Classes = { "key" } };
            if (char.IsAsciiDigit(key) || key == ',')
                button.Classes.Add("digit");
            if (key == '=')
            {
                button.Classes.Add("main");
                Grid.SetColumnSpan(button, 4);
            }
            Grid.SetRow(button, i / 4);
            Grid.SetColumn(button, i % 4);
            button.Click += (_, _) => Press(key);
            Keys.Children.Add(button);
        }
        AddHandler(KeyDownEvent, OnKey, RoutingStrategies.Tunnel);
        TextInput += (_, e) =>
        {
            foreach (var key in e.Text ?? "")
                // Буквы и служебные знаки калькулятор пропускает сам, а «C» здесь это буква, не кнопка.
                if (key is not ('C' or '⌫'))
                    Press(key);
            e.Handled = true;
        };
        HistoryList.Tapped += (_, _) => Recall();
        SizeChanged += (_, _) => Refresh();
        Opened += (_, _) => Page.Focus();
        Refresh();
    }

    void Press(char key)
    {
        ShowHistory(false);
        calculator.Press(key);
        Refresh();
    }

    void Refresh()
    {
        Above.Text = calculator.Above;
        Shown.Text = calculator.Expression == "" ? "0" : calculator.Expression;
        // Буквы шрифта примерно в 0,64 раза уже своей высоты.
        var room = Math.Max(1, (Bounds.Width > 0 ? Bounds.Width : Width) - 26);
        Shown.FontSize = Math.Clamp(room / (Shown.Text.Length * 0.64), 16, 32);
        Shown.LineHeight = Shown.Height;
        Below.Text = calculator.Error != "" ? calculator.Error : calculator.Preview;
        Below.Foreground = App.Brush(calculator.Error != "" ? "Danger" : "Muted");
    }

    void ShowHistory(bool show)
    {
        if (HistoryList.IsVisible == show && !show && !HistoryEmpty.IsVisible)
            return;
        var entries = calculator.History.Select(entry => new CalculatorEntry(entry)).ToList();
        HistoryList.ItemsSource = entries;
        HistoryList.IsVisible = show && entries.Count > 0;
        HistoryEmpty.IsVisible = show && entries.Count == 0;
        Keys.IsVisible = !show;
        if (HistoryList.IsVisible)
        {
            HistoryList.SelectedIndex = 0;
            UpdateLayout();
            HistoryList.ContainerFromIndex(0)?.Focus();
        }
        else
        {
            Page.Focus();
        }
    }

    void OnHistory(object? sender, RoutedEventArgs e) => ShowHistory(Keys.IsVisible);

    void Recall()
    {
        if (HistoryList.SelectedItem is not CalculatorEntry entry)
            return;
        calculator.Recall(entry.Source);
        ShowHistory(false);
        Refresh();
    }

    async void OnKey(object? sender, KeyEventArgs e)
    {
        var control = e.KeyModifiers.HasFlag(KeyModifiers.Control);
        if (e.KeyModifiers.HasFlag(KeyModifiers.Alt) || e.KeyModifiers.HasFlag(KeyModifiers.Meta))
            return;
        // PhysicalKey: в русской раскладке на этих клавишах другие буквы.
        if (control)
        {
            e.Handled = true;
            if (e.PhysicalKey == PhysicalKey.H)
                ShowHistory(Keys.IsVisible);
            else if (e.PhysicalKey == PhysicalKey.C && Clipboard != null && calculator.Expression != "")
                await Clipboard.SetTextAsync(calculator.Expression.Replace('−', '-'));
            else if (e.PhysicalKey == PhysicalKey.V && Clipboard != null)
            {
                calculator.Paste(await Clipboard.TryGetTextAsync() ?? "");
                ShowHistory(false);
                Refresh();
            }
            return;
        }
        e.Handled = true;
        if (e.Key == Key.Escape && !Keys.IsVisible)
            ShowHistory(false);
        else if (e.Key == Key.Escape)
            Close();
        else if (e.Key == Key.Enter && HistoryList.IsVisible)
            Recall();
        else if (e.Key == Key.Enter)
            Press('=');
        else if (e.Key == Key.Back)
            Press('⌫');
        else if (e.Key == Key.Delete)
            Press('C');
        else
            e.Handled = false;
    }
}
