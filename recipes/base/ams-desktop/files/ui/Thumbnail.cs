using Avalonia;
using Avalonia.Controls;
using Avalonia.Media;
using Avalonia.Media.Imaging;

namespace Ams;

/// <summary>Уменьшенная картинка из файла. Читается, только когда строка попала на экран.</summary>
sealed class Thumbnail : Decorator
{
    static readonly SemaphoreSlim Readers = new(2);

    public static readonly StyledProperty<string> FileProperty = AvaloniaProperty.Register<Thumbnail, string>(nameof(File), "");
    public static readonly StyledProperty<int> LimitProperty = AvaloniaProperty.Register<Thumbnail, int>(nameof(Limit), 160);

    readonly Image image = new() { Stretch = Stretch.UniformToFill };
    readonly LayoutTransformControl turned;
    int number;

    public Thumbnail()
    {
        ClipToBounds = true;
        Child = turned = new() { Child = image };
    }

    public string File { get => GetValue(FileProperty); set => SetValue(FileProperty, value); }
    public int Limit { get => GetValue(LimitProperty); set => SetValue(LimitProperty, value); }

    /// <summary>Чтение закончено. true, если картинку прочесть не удалось.</summary>
    public event Action<bool>? Finished;

    protected override void OnPropertyChanged(AvaloniaPropertyChangedEventArgs change)
    {
        base.OnPropertyChanged(change);
        if (change.Property == FileProperty)
            Read();
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        if (image.Source == null)
            Read();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnDetachedFromVisualTree(e);
        number++;
        Replace(null);
    }

    void Replace(Bitmap? picture)
    {
        var old = image.Source as Bitmap;
        image.Source = picture;
        old?.Dispose();
    }

    async void Read()
    {
        var current = ++number;
        var (file, limit) = (File, Limit);
        Replace(null);
        if (file == "")
            return;
        await Readers.WaitAsync();
        (Bitmap Picture, double Turn)? loaded = null;
        try
        {
            if (current == number)
                loaded = await Task.Run(() => Pictures.Load(file, limit));
        }
        finally
        {
            Readers.Release();
        }
        if (current != number)
        {
            loaded?.Picture.Dispose();
            return;
        }
        turned.LayoutTransform = loaded is { Turn: not 0 } ? new RotateTransform(loaded.Value.Turn) : null;
        Replace(loaded?.Picture);
        Finished?.Invoke(loaded == null);
    }
}
