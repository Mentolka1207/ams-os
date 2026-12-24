using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;

namespace Ams;

/// <summary>Вопрос поверх окна. Отдельные окна niri поставил бы в ряд с остальными.</summary>
sealed class Overlay : Panel
{
    public sealed record Answer(int Button, string Text, bool Checked);

    readonly SemaphoreSlim turn = new(1);
    TaskCompletionSource<int>? answer;

    /// <summary>Вопрос закрыт, а прежнего места фокуса уже нет: окно само решает, куда его вернуть.</summary>
    public event Action? FocusLost;

    public Overlay()
    {
        IsVisible = false;
        Background = new SolidColorBrush(Color.Parse("#b30b1220"));
        KeyboardNavigation.SetTabNavigation(this, KeyboardNavigationMode.Cycle);
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        if (e.Key == Key.Escape)
        {
            answer?.TrySetResult(-1);
            e.Handled = true;
        }
        base.OnKeyDown(e);
    }

    /// <summary>Номер кнопки или -1, если нажата Esc. Первая кнопка главная, danger красит её в красный.</summary>
    public async Task<Answer> Ask(string title, string text, string[] buttons, string? input = null, int select = 0,
        Func<string, string?>? problem = null, string? check = null, bool danger = false)
    {
        await turn.WaitAsync();
        var before = TopLevel.GetTopLevel(this)?.FocusManager?.GetFocusedElement();
        var waiting = answer = new();
        try
        {
            var body = new StackPanel { Spacing = 12 };
            body.Children.Add(new TextBlock { Text = title, Classes = { "title" }, TextWrapping = TextWrapping.Wrap });
            if (text != "")
                body.Children.Add(new ScrollViewer { MaxHeight = 220, Content = new TextBlock { Text = text, Classes = { "muted" }, TextWrapping = TextWrapping.Wrap } });
            var row = new WrapPanel { HorizontalAlignment = HorizontalAlignment.Right, ItemSpacing = 8, LineSpacing = 8 };
            for (var i = 0; i < buttons.Length; i++)
            {
                var number = i;
                var button = new Button { Content = buttons[i] };
                if (i == 0)
                    button.Classes.Add(danger ? "danger" : "main");
                button.Click += (_, _) => waiting.TrySetResult(number);
                row.Children.Add(button);
            }
            var main = (Button)row.Children[0];
            Control focus = danger ? (Button)row.Children[^1] : main;
            TextBox? box = null;
            if (input != null)
            {
                box = new TextBox { Text = input };
                var hint = new TextBlock { Foreground = Find("Danger"), IsVisible = false };
                void Test()
                {
                    var wrong = problem?.Invoke(box.Text ?? "");
                    main.IsEnabled = wrong == null;
                    hint.Text = wrong;
                    hint.IsVisible = wrong != null && !string.IsNullOrEmpty(box.Text);
                }
                box.TextChanged += (_, _) => Test();
                box.KeyDown += (_, e) =>
                {
                    if (e.Key != Key.Enter)
                        return;
                    e.Handled = true;
                    if (main.IsEnabled)
                        waiting.TrySetResult(0);
                };
                Test();
                body.Children.Add(box);
                body.Children.Add(hint);
                focus = box;
            }
            var all = check == null ? null : new CheckBox { Content = check };
            if (all != null)
                body.Children.Add(all);
            body.Children.Add(row);
            Children.Add(new Border
            {
                Child = body,
                Background = Find("Surface"),
                BorderBrush = Find("Line"),
                BorderThickness = new(1),
                CornerRadius = new(12),
                Padding = new(20),
                Margin = new(16),
                MaxWidth = 460,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
            });
            Blocked(true);
            IsVisible = true;
            // Поле только что добавлено, фокус примет после раскладки.
            UpdateLayout();
            focus.Focus(NavigationMethod.Tab);
            if (box != null)
            {
                box.SelectionStart = 0;
                box.SelectionEnd = select > 0 ? select : box.Text!.Length;
            }
            var number2 = await waiting.Task;
            return new(number2, box?.Text ?? "", all?.IsChecked == true);
        }
        finally
        {
            Children.Clear();
            IsVisible = false;
            Blocked(false);
            if (before is not Visual { IsEffectivelyVisible: true } || !before.Focus())
                FocusLost?.Invoke();
            turn.Release();
        }
    }

    public Task Tell(string title, string text) => Ask(title, text, ["Понятно"]);

    /// <summary>Пока вопрос открыт, соседи по окну не принимают ни мышь, ни клавиши.</summary>
    void Blocked(bool blocked)
    {
        foreach (var neighbour in ((Panel)Parent!).Children)
            if (neighbour != this)
                neighbour.IsEnabled = !blocked;
    }

    static IBrush? Find(string name) => (IBrush?)Application.Current!.Resources[name];
}
