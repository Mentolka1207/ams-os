using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;

namespace Ams;

/// <summary>Просмотр картинки. Стрелки листают соседние из той же папки.</summary>
sealed class PictureWindow : Window
{
    readonly Image image = new() { Stretch = Stretch.Uniform, StretchDirection = StretchDirection.DownOnly };
    readonly LayoutTransformControl turned;
    readonly TextBlock note = new() { Classes = { "muted" }, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
    readonly Button wallpaper = new() { Content = "Сделать обоями" };
    readonly Overlay overlay = new();
    readonly IReadOnlyList<string> files;
    int index, loading;

    public PictureWindow(string file, IReadOnlyList<string> files)
    {
        this.files = files.Contains(file) ? files : [file];
        index = this.files.ToList().IndexOf(file);
        (Width, Height, CanMinimize) = (900, 640, false);
        turned = new() { Child = image };
        var previous = new Button { Classes = { "flat" }, Content = new Icon { Kind = "back" } };
        var next = new Button { Classes = { "flat" }, Content = new Icon { Kind = "forward" } };
        previous.Click += (_, _) => Step(-1);
        next.Click += (_, _) => Step(1);
        previous.IsVisible = next.IsVisible = this.files.Count > 1;
        wallpaper.Click += async (_, _) => await FilesWindow.SetWallpaper(overlay, this.files[index]);
        var bar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Margin = new(8), HorizontalAlignment = HorizontalAlignment.Center };
        bar.Children.AddRange([previous, wallpaper, next]);
        DockPanel.SetDock(bar, Dock.Bottom);
        Content = new Panel { Children = { new DockPanel { Children = { bar, new Panel { Children = { turned, note } } } }, overlay } };
        AddHandler(KeyDownEvent, OnKey, RoutingStrategies.Tunnel);
        Closed += (_, _) => (image.Source as Bitmap)?.Dispose();
        Show(index);
    }

    void Step(int by) => Show((index + by + files.Count) % files.Count);

    async void Show(int number)
    {
        index = number;
        var turn = ++loading;
        var file = files[index];
        Title = Path.GetFileName(file);
        wallpaper.IsVisible = Pictures.CanBeWallpaper(file);
        var loaded = await Task.Run(() => Pictures.Load(file, 3840));
        if (turn != loading || !IsLoaded && PlatformImpl == null)
        {
            loaded?.Picture.Dispose();
            return;
        }
        var old = image.Source as Bitmap;
        image.Source = loaded?.Picture;
        turned.LayoutTransform = loaded is { Turn: not 0 } ? new RotateTransform(loaded.Value.Turn) : null;
        note.Text = loaded == null ? "Картинка не читается" : "";
        old?.Dispose();
    }

    void OnKey(object? sender, KeyEventArgs e)
    {
        if (overlay.IsVisible || e.KeyModifiers != KeyModifiers.None)
            return;
        switch (e.Key)
        {
            case Key.Left: Step(-1); break;
            case Key.Right: Step(1); break;
            case Key.Escape: Close(); break;
            default: return;
        }
        e.Handled = true;
    }
}
