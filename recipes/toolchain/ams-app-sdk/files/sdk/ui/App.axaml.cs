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

namespace Ams;

sealed class App : Application
{
    readonly List<FileSystemWatcher> watchers = [];
    readonly DispatcherTimer settle = new() { Interval = TimeSpan.FromMilliseconds(100) };
    static Func<Window> create = null!;
    ColorTheme? shown;

    /// <summary>В папке настроек что-то изменилось: выбрана другая тема, исправлен файл.</summary>
    public static event Action? SettingsChanged;

    public override void Initialize()
    {
        AvaloniaXamlLoader.Load(this);
        Show(Themes.User.Current().Theme);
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

    void Refresh() => Show(Themes.User.Current().Theme);

    void Show(ColorTheme theme)
    {
        if (shown != null && shown.Light == theme.Light && ColorTheme.Keys.All(key => shown[key] == theme[key]))
            return;
        shown = theme;
        void Set(string name, string color) => ((SolidColorBrush)Resources[name]!).Color = Color.Parse(color);
        foreach (var key in new[] { "night", "surface", "raised", "hover", "line", "text", "muted", "accent", "warm", "danger" })
            Set(char.ToUpperInvariant(key[0]) + key[1..], theme[key]);
        // На этих кнопках текст цвета фона, поэтому под мышью они от фона только удаляются.
        var away = theme.Light ? "#000000" : "#ffffff";
        Set("AccentHover", ColorTheme.Mix(theme["accent"], away, 0.3));
        Set("DangerHover", ColorTheme.Mix(theme["danger"], away, 0.3));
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
