using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Markup.Xaml;
using Avalonia.Media;

namespace Ams;

sealed class App : Application
{
    public override void Initialize() => AvaloniaXamlLoader.Load(this);

    public override void OnFrameworkInitializationCompleted()
    {
        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop)
        {
            // Win+Пробел меняет раскладку, а выделенная кнопка приняла бы его за обычный пробел и нажалась.
            InputElement.KeyDownEvent.AddClassHandler<InputElement>((_, e) =>
                e.Handled |= e.Key == Key.Space && e.KeyModifiers.HasFlag(KeyModifiers.Meta), RoutingStrategies.Tunnel);
            desktop.MainWindow = Program.Create();
        }
        base.OnFrameworkInitializationCompleted();
    }
}

static class Program
{
    static string program = "", argument = "";

    /// <summary>Одна программа на оба окна: ams-apps files [папка] и ams-apps settings.</summary>
    [STAThread]
    static int Main(string[] args)
    {
        program = args.FirstOrDefault() ?? "";
        argument = args.Skip(1).FirstOrDefault() ?? "";
        if (program is not ("files" or "settings"))
        {
            Console.Error.WriteLine("Использование: ams-files [папка] или ams-settings");
            return 2;
        }
        if (string.IsNullOrEmpty(Environment.GetEnvironmentVariable("WAYLAND_DISPLAY")))
        {
            Console.Error.WriteLine("Программа работает только на рабочем столе: Wayland не запущен.");
            return 1;
        }
        return AppBuilder.Configure<App>()
            .UseWayland()
            .UseSkia()
            .UseHarfBuzz()
            .With(new WaylandPlatformOptions { AppId = "ams-" + program })
            .With(new FontManagerOptions { DefaultFamilyName = "DejaVu Sans" })
            .LogToTextWriter(Console.Error)
            .StartWithClassicDesktopLifetime([]);
    }

    public static Window Create() => program == "settings" ? new SettingsWindow() : new FilesWindow(argument);
}
