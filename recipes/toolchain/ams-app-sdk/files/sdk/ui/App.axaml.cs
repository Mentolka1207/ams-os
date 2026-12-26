using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Markup.Xaml;
using Avalonia.Media;
using Avalonia.Styling;
using Avalonia.Themes.Fluent;
using Avalonia.Threading;
using Avalonia.VisualTree;

namespace Ams;

sealed class App : Application
{
    readonly List<FileSystemWatcher> watchers = [];
    readonly DispatcherTimer settle = new() { Interval = TimeSpan.FromMilliseconds(100) };
    static Func<Window> create = null!;
    ColorTheme? shown;
    bool shownGlass;
    /// <summary>Прозрачного окна может не получиться, тогда оно плотное, а не чёрное.</summary>
    bool opaque;

    /// <summary>В папке настроек что-то изменилось: выбрана другая тема, исправлен файл.</summary>
    public static event Action? SettingsChanged;

    public override void Initialize()
    {
        AvaloniaXamlLoader.Load(this);
        // Заголовок окна рисует Avalonia, цвета он берёт отсюда.
        foreach (var (name, brush) in new[]
        {
            ("TitleBarBackgroundBrush", "Sheet"), ("CaptionButtonForeground", "Text"), ("CaptionButtonBackground", "Hover"), ("CaptionButtonBorderBrush", "Raised"),
            ("CaptionButtonCloseBackground", "Hover"), ("CaptionButtonCloseBorderBrush", "Raised"),
            ("TextControlBackground", "Field"), ("TextControlBackgroundPointerOver", "Field"), ("TextControlBackgroundFocused", "Field"),
            ("TextControlForeground", "Text"), ("TextControlForegroundPointerOver", "Text"), ("TextControlForegroundFocused", "Text"),
            ("TextControlPlaceholderForeground", "Muted"), ("TextControlPlaceholderForegroundPointerOver", "Muted"), ("TextControlPlaceholderForegroundFocused", "Muted"),
            ("ComboBoxBackground", "Field"), ("ComboBoxBackgroundPointerOver", "Raised"), ("ComboBoxBackgroundPressed", "Raised"), ("ComboBoxForeground", "Text"),
        })
            Resources[name] = Resources[brush];
        // Сами подсказки в полях Fluent рисует ещё и полупрозрачными, на стекле их не прочесть.
        Resources["TextControlPlaceholderOpacity"] = 1.0;
        Refresh();
    }

    public override void OnFrameworkInitializationCompleted()
    {
        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop)
        {
            // Win+Пробел меняет раскладку, а выделенная кнопка приняла бы его за обычный пробел и нажалась.
            InputElement.KeyDownEvent.AddClassHandler<InputElement>((_, e) =>
                e.Handled |= e.Key == Key.Space && e.KeyModifiers.HasFlag(KeyModifiers.Meta), RoutingStrategies.Tunnel);
            settle.Tick += (_, _) =>
            {
                settle.Stop();
                Refresh();
                SettingsChanged?.Invoke();
            };
            Watch(Path.GetDirectoryName(ShellConfig.User.Path)!);
            Watch(Themes.User.Folder);
            desktop.MainWindow = create();
            desktop.MainWindow.Opened += (sender, _) =>
            {
                // Субпиксельное сглаживание на прозрачном даёт цветную кайму. Заголовок окна лежит рядом с окном, в общем родителе.
                for (var visual = (Visual?)sender; visual != null; visual = visual.GetVisualParent())
                    TextOptions.SetTextRenderingMode(visual, TextRenderingMode.Antialias);
                opaque = ((Window)sender!).ActualTransparencyLevel != WindowTransparencyLevel.Transparent;
                Refresh();
            };
            // Настройки по ссылке могут лежать в другой папке, за ней не следим.
            desktop.MainWindow.Activated += (_, _) => Refresh();
        }
        base.OnFrameworkInitializationCompleted();
    }

    /// <summary>Файлы заменяются целиком, поэтому следим за папками.</summary>
    void Watch(string folder)
    {
        try
        {
            Directory.CreateDirectory(folder);
            var watcher = new FileSystemWatcher(folder, "*.json") { NotifyFilter = NotifyFilters.FileName | NotifyFilters.LastWrite };
            void Later(object sender, EventArgs e) => Dispatcher.UIThread.Post(() => { settle.Stop(); settle.Start(); });
            watcher.Created += Later;
            watcher.Changed += Later;
            watcher.Deleted += Later;
            watcher.Renamed += Later;
            watcher.EnableRaisingEvents = true;
            watchers.Add(watcher);
        }
        // Без слежения тема сменится, когда окно снова станет активным.
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }

    void Refresh()
    {
        bool glass;
        try { glass = ShellConfig.User.LoadGlass(); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidDataException) { glass = true; }
        Show(Themes.User.Current().Theme, glass && !opaque);
    }

    void Show(ColorTheme theme, bool glass)
    {
        if (shown != null && shownGlass == glass && shown.Light == theme.Light && ColorTheme.Keys.All(key => shown[key] == theme[key]))
            return;
        (shown, shownGlass) = (theme, glass);
        void Set(string name, string color) => ((SolidColorBrush)Resources[name]!).Color = Color.Parse(color);
        // Доля непрозрачности: на обычном окне все слои плотные.
        void Layer(string name, string color, double share) => Set(name, $"#{(int)Math.Round((glass ? share : 1) * 255):x2}{color[1..]}");
        var (sheet, text) = glass ? theme.Glass() : (1, theme.Colors);
        Set("Night", theme["night"]);
        Set("Surface", theme["surface"]);
        Layer("Sheet", theme["night"], sheet);
        Layer("Card", theme["surface"], ColorTheme.CardShare);
        Layer("Field", theme["surface"], ColorTheme.CardShare);
        Layer("Raised", theme["raised"], ColorTheme.RaisedShare);
        Layer("Hover", theme["hover"], ColorTheme.HoverShare);
        Layer("Line", theme["line"], ColorTheme.HoverShare);
        foreach (var key in new[] { "text", "muted", "accent", "warm", "danger" })
            Set(char.ToUpperInvariant(key[0]) + key[1..], text[key]);
        // Светлый край и тень карточек есть только у стекла.
        Set("Edge", !glass ? "#00000000" : theme.Light ? "#b3ffffff" : "#33ffffff");
        Resources["CardShadow"] = glass ? BoxShadows.Parse(theme.Light ? "0 3 12 0 #1f101828" : "0 3 12 0 #33000000") : default(BoxShadows);
        // На этих кнопках текст цвета фона, поэтому под мышью они от фона только удаляются.
        var away = theme.Light ? "#000000" : "#ffffff";
        Set("AccentHover", ColorTheme.Mix(text["accent"], away, 0.3));
        Set("DangerHover", ColorTheme.Mix(text["danger"], away, 0.3));
        Set("Shade", theme.Light ? "#80101828" : "#b3" + theme["night"][1..]);

        // Стандартные поля, списки и полосы прокрутки берут цвета отсюда.
        var variant = theme.Light ? ThemeVariant.Light : ThemeVariant.Dark;
        var fluent = Styles.OfType<FluentTheme>().First();
        fluent.Palettes[variant] = new ColorPaletteResources
        {
            Accent = Color.Parse(theme.Light ? theme["accent"] : ColorTheme.Mix(theme["accent"], theme["night"], 0.35)),
            RegionColor = Color.Parse(theme["night"]),
        };
        RequestedThemeVariant = variant;
    }

    public static IBrush? Brush(string name) => (IBrush?)Current!.Resources[name];

    /// <summary>Показывает окно и ждёт, пока его закроют. id это имя окна для niri и панели.</summary>
    public static int Run(string id, Func<Window> window)
    {
        if (string.IsNullOrEmpty(Environment.GetEnvironmentVariable("WAYLAND_DISPLAY")))
        {
            Console.Error.WriteLine("Программа работает только на рабочем столе: Wayland не запущен.");
            return 1;
        }
        create = window;
        return AppBuilder.Configure<App>()
            .UseWayland()
            .UseSkia()
            .UseHarfBuzz()
            .With(new WaylandPlatformOptions { AppId = id })
            .With(new FontManagerOptions { DefaultFamilyName = "DejaVu Sans" })
            .LogToTextWriter(Console.Error)
            .StartWithClassicDesktopLifetime([]);
    }
}
