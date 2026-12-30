using System.Diagnostics;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Media;
using Avalonia.Media.Imaging;

namespace Ams;

/// <summary>Строка списка программ.</summary>
sealed record StoreRow(StoreApp App)
{
    public string State => App.HasUpdate ? "Есть обновление" : App.IsInstalled ? "Установлена" : "";
}

/// <summary>Значок программы из каталога: путь SVG на поле 24 на 24.</summary>
sealed class AppIcon : Control
{
    public static readonly StyledProperty<string> PathProperty = AvaloniaProperty.Register<AppIcon, string>(nameof(Path), "");
    Geometry? shape;

    static AppIcon() => AffectsRender<AppIcon>(PathProperty);

    public string Path { get => GetValue(PathProperty); set => SetValue(PathProperty, value); }

    protected override void OnPropertyChanged(AvaloniaPropertyChangedEventArgs change)
    {
        base.OnPropertyChanged(change);
        if (change.Property != PathProperty)
            return;
        try { shape = Path == "" ? null : StreamGeometry.Parse(Path); }
        // Без значка программа всё равно видна.
        catch (Exception error) when (error is FormatException or InvalidDataException or ArgumentException) { shape = null; }
    }

    public override void Render(DrawingContext context)
    {
        context.DrawRectangle(App.Brush("Raised"), null, new Rect(Bounds.Size), Bounds.Width / 4, Bounds.Width / 4);
        if (shape == null)
            return;
        var pen = new Pen(App.Brush("Accent"), 1.6, lineCap: PenLineCap.Round, lineJoin: PenLineJoin.Round);
        var scale = Bounds.Width * 0.64 / 24;
        using (context.PushTransform(Matrix.CreateScale(scale, scale) * Matrix.CreateTranslation(Bounds.Width * 0.18, Bounds.Height * 0.18)))
            context.DrawGeometry(null, pen, shape);
    }
}

/// <summary>Раздел AMS: список программ и страница одной из них, ставит и удаляет служба ams-store. Раздел Flathub: FlathubView.</summary>
sealed partial class StoreWindow : Window
{
    readonly Store store = new();
    List<StoreApp> apps = [];
    StoreApp? shown;
    // Программа, которую открыли из панели: её страница появится, как только загрузится каталог.
    string wanted;
    bool working, refreshing, closing;
    bool InFlathub => Flathub.IsVisible;

    /// <summary>flathub открывает раздел Flathub, а id в нём страницу программы.</summary>
    public StoreWindow(string argument, string id = "")
    {
        var flathub = argument == "flathub";
        wanted = flathub ? "" : argument;
        InitializeComponent();
        Flathub.Overlay = Overlay;
        Flathub.Changed += ShowHeader;
        AddHandler(KeyDownEvent, OnKey, RoutingStrategies.Tunnel);
        Apps.Tapped += (_, e) => { if ((e.Source as Visual)?.DataContext is StoreRow row) Open(row.App); };
        Overlay.FocusLost += () => { if (InFlathub) Flathub.TakeFocus(); else Page.Focus(); };
        Closing += OnClosing;
        // Программу могли поставить или удалить в терминале.
        Activated += (_, _) =>
        {
            if (InFlathub)
                Flathub.Recheck();
            else if (!working)
                Reload();
        };
        Opened += (_, _) =>
        {
            Refresh();
            // Страница могла открыться раньше самого окна, фокус тогда теряется.
            if (InFlathub)
                Flathub.TakeFocus();
            else if (shown != null)
                Page.Focus();
        };
        Reload();
        if (flathub)
            ShowSection(true, id);
        else
            ShowHeader();
    }

    void ShowSection(bool flathub, string id = "")
    {
        if (working && flathub)
            return;
        Flathub.IsVisible = flathub;
        Trouble.IsVisible = !flathub && !string.IsNullOrEmpty(TroubleText.Text);
        if (flathub)
        {
            Apps.IsVisible = Page.IsVisible = Empty.IsVisible = false;
            Flathub.Start(id);
            ShowHeader();
            UpdateLayout();
            Flathub.TakeFocus();
        }
        else
        {
            ShowList();
            Apps.Focus();
        }
    }

    void ShowHeader()
    {
        var heading = InFlathub ? Flathub.Heading : shown?.Name;
        Heading.Text = heading;
        Heading.IsVisible = BackButton.IsVisible = heading != null;
        Sections.IsVisible = heading == null;
        OwnButton.Classes.Set("now", !InFlathub);
        FlathubButton.Classes.Set("now", InFlathub);
        Loading.IsVisible = InFlathub ? Flathub.Loading : refreshing;
    }

    void OnOwn(object? sender, RoutedEventArgs e) => ShowSection(false);
    void OnFlathub(object? sender, RoutedEventArgs e) => ShowSection(true);

    /// <summary>Установка с Flathub живёт вместе с окном. Служба AMS доделает своё и без него.</summary>
    async void OnClosing(object? sender, WindowClosingEventArgs e)
    {
        if (!Flathub.Working || closing)
            return;
        e.Cancel = true;
        var answer = await Overlay.Ask("Остановить установку?", "Программа с Flathub ещё ставится. Скачанное не пропадёт, в следующий раз загрузка продолжится.", ["Остановить", "Подождать"], danger: true);
        if (answer.Button != 0)
            return;
        Flathub.Cancel();
        closing = true;
        Close();
    }

    void Reload()
    {
        try
        {
            apps = store.Load();
            Empty.Text = refreshing ? "Загружаю каталог…" : "Каталог пуст";
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidDataException)
        {
            apps = [];
            Empty.Text = "Каталог не читается: " + Native.Explain(error);
        }
        var chosen = (Apps.SelectedItem as StoreRow)?.App.Id;
        var rows = apps.Select(app => new StoreRow(app)).ToList();
        // Прежний список не трогаем: вместе с ним пропал бы фокус.
        if (Apps.ItemsSource is not List<StoreRow> old || !old.Select(row => (row.App.Id, row.App.Version, row.State)).SequenceEqual(rows.Select(row => (row.App.Id, row.App.Version, row.State))))
        {
            Apps.ItemsSource = rows;
            Apps.SelectedItem = rows.FirstOrDefault(row => row.App.Id == chosen) ?? rows.FirstOrDefault();
        }
        if (InFlathub)
            return;
        if (shown != null && apps.FirstOrDefault(app => app.Id == shown.Id) is { } fresh)
            Fill(fresh);
        else if (wanted != "" && apps.FirstOrDefault(app => app.Id == wanted) is { } asked)
            Open(asked);
        else
            ShowList();
    }

    async void Refresh()
    {
        if (refreshing)
            return;
        refreshing = true;
        TroubleText.Text = "";
        Trouble.IsVisible = false;
        ShowHeader();
        Reload();
        var problem = await store.Ask("refresh");
        refreshing = false;
        ShowHeader();
        TroubleText.Text = problem + (problem != null && apps.Count > 0 ? ".\nПоказан каталог, загруженный раньше." : "");
        Trouble.IsVisible = problem != null && !InFlathub;
        if (!working)
            Reload();
        if (problem != null && apps.Count == 0)
            Empty.Text = "";
    }

    void ShowList()
    {
        var leaving = shown != null;
        shown = null;
        Page.IsVisible = false;
        Apps.IsVisible = true;
        Empty.IsVisible = apps.Count == 0;
        ShowHeader();
        UpdateLayout();
        if (leaving || !IsKeyboardFocusWithin)
        {
            if (Apps.SelectedItem is { } item && Apps.ContainerFromItem(item) is { } row)
                row.Focus();
            else
                Apps.Focus();
        }
    }

    void Open(StoreApp app)
    {
        wanted = "";
        Problem.IsVisible = false;
        Apps.SelectedItem = (Apps.ItemsSource as List<StoreRow>)?.FirstOrDefault(row => row.App.Id == app.Id);
        Apps.IsVisible = Empty.IsVisible = false;
        Page.IsVisible = true;
        Shots.Children.Clear();
        Fill(app);
        foreach (var file in app.Shots)
            AddShot(app, file);
        Page.Offset = default;
        UpdateLayout();
        // Сама кнопка сразу фокус не берёт: Enter из списка тут же нажал бы её.
        Page.Focus();
    }

    async void AddShot(StoreApp app, string file)
    {
        if (await Task.Run(() => Pictures.Load(file, 1600)) is not { } loaded)
            return;
        if (shown?.Id == app.Id)
            Shots.Children.Add(new Border
            {
                CornerRadius = new(12), ClipToBounds = true, HorizontalAlignment = Avalonia.Layout.HorizontalAlignment.Center,
                Child = new Image { Source = loaded.Picture, Stretch = Stretch.Uniform, StretchDirection = StretchDirection.DownOnly, MaxHeight = 420 },
            });
        else
            loaded.Picture.Dispose();
    }

    void Fill(StoreApp app)
    {
        shown = app;
        var old = Store.Compare(store.System, app.Needs) < 0;
        ShowHeader();
        PageIcon.Path = app.Icon;
        PageSummary.Text = app.Summary;
        var version = app.Version.Split('-')[0];
        PageFacts.Text = app.HasUpdate ? $"Стоит версия {app.Installed.Split('-')[0]}, новая {version}, загрузить {Names.Size(app.Download)}"
            : app.IsInstalled ? $"Версия {version}, на диске {Names.Size(app.Size)}"
            : $"Версия {version}, загрузить {Names.Size(app.Download)}, на диске {Names.Size(app.Size)}";
        PageText.Text = app.Description;
        NewsTitle.Text = "Что нового в версии " + version;
        PageNews.Text = app.News;
        OpenButton.IsVisible = app.IsInstalled && Programs.Find(app.Id) != null;
        InstallButton.IsVisible = !app.IsInstalled || app.HasUpdate;
        InstallButton.Content = app.IsInstalled ? "Обновить" : "Установить";
        InstallButton.IsEnabled = !old;
        RemoveButton.IsVisible = app.IsInstalled;
        if (old && InstallButton.IsVisible)
            Tell($"Нужна AMS {app.Needs}, а здесь {store.System}. Сначала обнови систему командой sudo ams-update.");
    }

    void Tell(string problem)
    {
        Problem.Text = problem;
        Problem.IsVisible = problem != "";
    }

    async Task Do(string request, string text)
    {
        if (working || shown is not { } app)
            return;
        working = true;
        Tell("");
        Actions.IsEnabled = false;
        Work.IsVisible = true;
        WorkText.Text = text;
        var problem = await store.Ask($"{request} {app.Id}", line => WorkText.Text = line + "…");
        working = Work.IsVisible = false;
        Actions.IsEnabled = true;
        Reload();
        // Пока шла установка, могли открыть страницу другой программы.
        if (problem != null)
            await Overlay.Tell(app.Name, problem + ".");
        else if (shown?.Id == app.Id)
            Page.Focus();
    }

    async void OnInstall(object? sender, RoutedEventArgs e) => await Do("install", "Проверяю…");

    async void OnRemove(object? sender, RoutedEventArgs e)
    {
        if (shown is not { } app)
            return;
        var answer = await Overlay.Ask($"Удалить программу «{app.Name}»?", "Её файлы в домашней папке останутся. Поставить её снова можно здесь же.", ["Удалить", "Отмена"], danger: true);
        if (answer.Button == 0)
            await Do("remove", "Удаляю…");
    }

    async void OnOpen(object? sender, RoutedEventArgs e)
    {
        if (shown is not { } app || Programs.Find(app.Id) is not { } program)
            return;
        try
        {
            using var started = Process.Start(Graphics.Launch(program));
        }
        catch (Exception error) when (error is System.ComponentModel.Win32Exception or IOException)
        {
            await Overlay.Tell("Программа не открылась", error.Message);
        }
    }

    void OnBack(object? sender, RoutedEventArgs e) => Back();

    void Back()
    {
        if (InFlathub)
            Flathub.Back();
        else
            ShowList();
    }

    void OnRetry(object? sender, RoutedEventArgs e) => Refresh();

    void OnKey(object? sender, KeyEventArgs e)
    {
        if (Overlay.IsVisible)
            return;
        if (e.KeyModifiers == KeyModifiers.Control && e.Key is Key.D1 or Key.D2 && Sections.IsVisible)
        {
            ShowSection(e.Key == Key.D2);
            e.Handled = true;
            return;
        }
        if (e.KeyModifiers != KeyModifiers.None)
            return;
        if (e.Key == Key.Escape && Heading.IsVisible)
            Back();
        else if (e.Key == Key.Enter && Apps.IsVisible && Apps.IsKeyboardFocusWithin && Apps.SelectedItem is StoreRow row)
            Open(row.App);
        else
            return;
        e.Handled = true;
    }
}
