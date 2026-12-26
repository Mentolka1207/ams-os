using Avalonia;
using Avalonia.Controls;
using Avalonia.Media;

namespace Ams;

/// <summary>Значок из линий на поле 24 на 24, как в оболочке.</summary>
sealed class Icon : Control
{
    static readonly Dictionary<string, Geometry> Shapes = new Dictionary<string, string>
    {
        ["back"] = "M15 5l-7 7 7 7",
        ["forward"] = "M9 5l7 7-7 7",
        ["up"] = "M12 20V5M5.5 11L12 4.5 18.5 11",
        ["home"] = "M4 11l8-7 8 7M6 9.5V20h12V9.5",
        ["folder"] = "M3 6h6l2 2.5h10V19H3z",
        ["folder-new"] = "M3 6h6l2 2.5h10V19H3zM12 11v5M9.5 13.5h5",
        ["file"] = "M6 3h8l4 4v14H6zM14 3v4h4",
        ["text"] = "M6 3h8l4 4v14H6zM9 11h6M9 14h6M9 17h4",
        ["picture"] = "M4 5h16v14H4zM4 16l5-5 4 4 2-2 5 5M15.5 9h.01",
        ["link"] = "M10 14l4-4M9 7l2-2a4 4 0 0 1 6 6l-2 2M15 17l-2 2a4 4 0 0 1-6-6l2-2",
        ["disk"] = "M4 5h16v14H4zM4 14h16M16 16.5h.01",
        ["trash"] = "M4 7h16M9 7V4h6v3M6 7l1 13h10l1-13M10 11v5M14 11v5",
        ["eye"] = "M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12zM12 9.5a2.5 2.5 0 1 0 0 5 2.5 2.5 0 0 0 0-5",
        ["palette"] = "M12 3.5a8.5 8.5 0 1 0 0 17c1.6 0 1.9-1.1 1.4-2.2-.6-1.4 .2-2.6 1.6-2.6h2.2a3.3 3.3 0 0 0 3.3-3.3c0-5-3.8-8.9-8.5-8.9zM7.5 12.5h.01M9.5 8h.01M14.5 8h.01",
        ["history"] = "M4 12a8 8 0 1 0 2.5-5.8L4 8.5M4 4v4.5h4.5M12 7.5V12l3 2",
        ["bell"] = "M6 17V11a6 6 0 0 1 12 0v6M4 17h16M10.5 20.5h3",
        ["chip"] = "M7 7h10v10H7zM10 10h4v4h-4zM9.5 7V4M14.5 7V4M9.5 20v-3M14.5 20v-3M7 9.5H4M7 14.5H4M20 9.5h-3M20 14.5h-3",
        ["lock"] = "M6 11h12v9H6zM8.5 11V8a3.5 3.5 0 0 1 7 0v3",
    }.ToDictionary(pair => pair.Key, pair => (Geometry)StreamGeometry.Parse(pair.Value));

    public static readonly StyledProperty<string> KindProperty = AvaloniaProperty.Register<Icon, string>(nameof(Kind), "file");
    public static readonly StyledProperty<IBrush?> StrokeProperty = AvaloniaProperty.Register<Icon, IBrush?>(nameof(Stroke));

    static Icon() => AffectsRender<Icon>(KindProperty, StrokeProperty);

    public string Kind { get => GetValue(KindProperty); set => SetValue(KindProperty, value); }
    public IBrush? Stroke { get => GetValue(StrokeProperty); set => SetValue(StrokeProperty, value); }

    public override void Render(DrawingContext context)
    {
        var pen = new Pen(Stroke, 1.8, lineCap: PenLineCap.Round, lineJoin: PenLineJoin.Round);
        using (context.PushTransform(Matrix.CreateScale(Bounds.Width / 24, Bounds.Height / 24)))
            context.DrawGeometry(null, pen, Shapes[Kind]);
    }
}
