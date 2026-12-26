using Avalonia.Media.Imaging;
using SkiaSharp;

namespace Ams;

/// <summary>Чтение картинок. Огромные уменьшаются сразу, чтобы не занимать память.</summary>
static class Pictures
{
    static readonly HashSet<string> Known = new(StringComparer.OrdinalIgnoreCase) { ".png", ".jpg", ".jpeg", ".bmp", ".webp" };

    public static bool Is(string path) => Known.Contains(Path.GetExtension(path));

    /// <summary>Обои рисует Qt, а WebP он в AMS не понимает.</summary>
    public static bool CanBeWallpaper(string path) => Is(path) && !Path.GetExtension(path).Equals(".webp", StringComparison.OrdinalIgnoreCase);

    /// <summary>null, если файл не картинка. Поворот в градусах берётся из отметки фотоаппарата.</summary>
    public static (Bitmap Picture, double Turn)? Load(string path, int limit)
    {
        try
        {
            using var codec = SKCodec.Create(path);
            if (codec == null)
                return null;
            var turn = codec.EncodedOrigin switch
            {
                SKEncodedOrigin.RightTop or SKEncodedOrigin.RightBottom => 90,
                SKEncodedOrigin.BottomRight or SKEncodedOrigin.BottomLeft => 180,
                SKEncodedOrigin.LeftBottom or SKEncodedOrigin.LeftTop => 270,
                _ => 0,
            };
            using var stream = File.OpenRead(path);
            return (codec.Info.Width > limit ? Bitmap.DecodeToWidth(stream, limit) : new Bitmap(stream), turn);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or InvalidOperationException)
        {
            return null;
        }
    }
}
