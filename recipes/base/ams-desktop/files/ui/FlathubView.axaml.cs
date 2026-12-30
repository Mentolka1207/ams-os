using System.Diagnostics;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;

namespace Ams;

/// <summary>Строка списка Flathub.</summary>
sealed record FlatRow(FlatApp App, string State);

/// <summary>
/// Раздел Flathub в «Магазине»: поиск, страница программы, установка. Ставит всё помощник ams-flatpak от имени
/// пользователя, служба ams-store и права root здесь ни при чём.
/// </summary>
sealed partial class FlathubView : UserControl
{
    /// <summary>С них начинается список, пока ничего не ищут. Дальше остальные по алфавиту.</summary>
    static readonly string[] First =
    [
        "com.brave.Browser", "org.telegram.desktop", "org.libreoffice.LibreOffice", "org.videolan.VLC", "com.valvesoftware.Steam", "com.discordapp.Discord",
        "org.gimp.GIMP", "com.obsproject.Studio", "org.inkscape.Inkscape", "org.blender.Blender", "org.kde.kdenlive", "org.mozilla.firefox", "org.mozilla.Thunderbird",
        "org.qbittorrent.qBittorrent", "org.audacityteam.Audacity", "com.spotify.Client", "md.obsidian.Obsidian", "org.kde.krita", "com.visualstudio.code", "org.prismlauncher.PrismLauncher",
    ];

    const string Mine = "Установленные";
    static readonly (string Name, string[] Categories)[] Groups =
    [
        ("Все программы", []), (Mine, []), ("Интернет", ["Network"]), ("Игры", ["Game"]), ("Звук и видео", ["AudioVideo", "Audio", "Video"]), ("Графика", ["Graphics"]),
        ("Офис", ["Office"]), ("Разработка", ["Development"]), ("Учёба и наука", ["Education", "Science"]), ("Система", ["System", "Utility", "Settings"]),
    ];

    readonly Flathub flathub = new();
    readonly DispatcherTimer typing = new() { Interval = TimeSpan.FromMilliseconds(150) };
    readonly DispatcherTimer watching = new() { Interval = TimeSpan.FromSeconds(1) };
    List<FlatApp> apps = [];
    Dictionary<string, FlatInstalled> installed = [];
    HashSet<string> updates = [];
    FlatApp? shown;
    FlatDetails? details;
    string wanted = "", edition = "", problem = "";
    /// <summary>Что сейчас ставится или удаляется отсюда. Звёздочка: обновляется всё.</summary>
    string working = "";
    CancellationTokenSource? stop;
    bool started, loading, failed;
    int page;

    /// <summary>Вопросы показывает окно.</summary>
    public Overlay Overlay { get; set; } = null!;

    /// <summary>Открыта другая страница или что-то загружается: заголовок окна меняется.</summary>
    public event Action? Changed;

    public string? Heading => shown?.Name;
    public bool Loading => loading;
    public bool Working => working != "";

    public FlathubView()
    {
        InitializeComponent();
        GroupBox.ItemsSource = Groups.Select(group => group.Name).ToList();
        GroupBox.SelectedIndex = 0;
        GroupBox.SelectionChanged += (_, _) => ShowRows(top: true);
        typing.Tick += (_, _) => { typing.Stop(); ShowRows(top: true); };
        SearchBox.TextChanged += (_, _) => { typing.Stop(); typing.Start(); };
        watching.Tick += (_, _) => Watch();
        Apps.Tapped += (_, e) => { if ((e.Source as Visual)?.DataContext is FlatRow row) Open(row.App); };
        // Раньше списка: иначе Enter и стрелки забрал бы он.
        AddHandler(KeyDownEvent, OnKey, RoutingStrategies.Tunnel);
    }

    // Каталог

    /// <summary>Первый показ раздела. id открывает страницу программы, как только загрузится каталог.</summary>
    public async void Start(string id = "")
    {
        if (id != "")
            wanted = id;
        if (started)
        {
            OpenWanted();
            return;
        }
        started = true;
        _ = Task.Run(Flathub.CleanCache);
        await Load();
        if (flathub.Stale)
            await Refresh();
        else
            await CheckUpdates();
    }

    async Task Load()
    {
        SetLoading(true);
        if (apps.Count == 0)
            ShowRows();
        await LoadInstalled();
        try
        {
            var fresh = flathub.Edition;
            if (fresh != edition || apps.Count == 0)
            {
                apps = await Task.Run(flathub.Load);
                var order = First.Select((id, place) => (id, place)).ToDictionary(pair => pair.id, pair => pair.place);
                apps = await Task.Run(() => apps.OrderBy(app => order.GetValueOrDefault(app.Id, First.Length)).ThenBy(app => app.Name, Comparer<string>.Create(Names.Compare)).ToList());
                edition = fresh;
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidDataException) { problem = "Каталог не читается: " + Native.Explain(error); }
        SetLoading(false);
        ShowRows();
        if (shown != null && apps.FirstOrDefault(app => app.Ref == shown.Ref) is { } same)
            shown = same;
        OpenWanted();
    }

    /// <summary>Программу могли поставить или удалить в терминале.</summary>
    public async void Recheck()
    {
        if (!started || loading || working != "")
            return;
        await LoadInstalled();
        ShowRows();
        Fill();
    }

    async Task LoadInstalled()
    {
        var (trouble, found) = await flathub.Installed();
        if (trouble == null)
            installed = found;
        else
            problem = trouble;
    }

    async Task Refresh()
    {
        SetLoading(true);
        problem = "";
        failed = false;
        ShowRows();
        var (trouble, _) = await flathub.Ask(["refresh"]);
        failed = trouble != null;
        problem = trouble ?? "";
        await Load();
        if (trouble == null)
            await CheckUpdates();
    }

    /// <summary>Нет связи: молчим, об этом скажет сама установка.</summary>
    async Task CheckUpdates()
    {
        if (installed.Count == 0)
            return;
        var (trouble, found) = await flathub.Updates();
        if (trouble != null)
            return;
        updates = found;
        ShowRows();
        if (shown != null)
            Fill();
    }

    void SetLoading(bool value)
    {
        loading = value;
        Changed?.Invoke();
    }

    // Список

    string State(FlatApp app) => working == app.Ref ? "Ставится" : updates.Contains(app.Ref) ? "Есть обновление" : installed.ContainsKey(app.Ref) ? "Установлена" : "";

    void ShowRows(bool top = false)
    {
        var query = (SearchBox.Text ?? "").Split(' ', StringSplitOptions.RemoveEmptyEntries);
        var (group, categories) = Groups[Math.Max(0, GroupBox.SelectedIndex)];
        var found = apps.Where(app => group == Mine ? installed.ContainsKey(app.Ref) : categories.Length == 0 || app.Categories.Any(categories.Contains));
        if (query.Length > 0)
            found = found.Select(app => (App: app, Rank: app.Rank(query))).Where(pair => pair.Rank > 0).OrderByDescending(pair => pair.Rank).Select(pair => pair.App);
        var rows = found.Select(app => new FlatRow(app, State(app))).ToList();
        // Прежний список не трогаем: вместе с ним пропали бы фокус и место.
        if (Apps.ItemsSource is not List<FlatRow> old || !old.SequenceEqual(rows))
        {
            var chosen = top ? null : (Apps.SelectedItem as FlatRow)?.App.Ref;
            var focused = Apps.IsKeyboardFocusWithin;
            Apps.ItemsSource = rows;
            Apps.SelectedItem = rows.FirstOrDefault(row => row.App.Ref == chosen) ?? rows.FirstOrDefault();
            if (Apps.SelectedItem != null)
                Apps.ScrollIntoView(Apps.SelectedItem);
            if (focused)
                FocusRow();
        }
        Empty.IsVisible = rows.Count == 0;
        Empty.Text = apps.Count == 0 ? loading ? "Загружаю каталог Flathub…" : problem != "" ? "" : "Каталог пуст" : group == Mine && query.Length == 0 ? "Отсюда ещё ничего не поставлено" : "Ничего не нашлось";

        var count = updates.Count(installed.ContainsKey);
        News.IsVisible = problem != "" || updates.Count > 0 && query.Length == 0;
        NewsText.Text = problem != "" ? problem + (apps.Count > 0 && failed ? ".\nПоказан каталог, загруженный раньше." : ".")
            : count > 0 ? "Есть обновления: " + Names.Count(count, "программа", "программы", "программ") : "Есть обновления для общих частей программ";
        NewsText.Foreground = App.Brush(problem != "" ? "Danger" : "Text");
        NewsButton.Content = problem != "" ? "Повторить" : "Обновить всё";
        NewsButton.IsEnabled = working == "" && !loading;
        if (working == "*")
        {
            NewsText.Text = WorkText.Text;
            NewsButton.Content = "Отмена";
            NewsButton.IsEnabled = CancelButton.IsEnabled;
        }
    }

    void FocusRow()
    {
        UpdateLayout();
        if (Apps.SelectedItem is { } item && Apps.ContainerFromItem(item) is { } row)
            row.Focus();
        else
            Apps.Focus();
    }

    public void TakeFocus()
    {
        if (shown != null)
            Page.Focus();
        else
            SearchBox.Focus();
    }

    async void OnNews(object? sender, RoutedEventArgs e)
    {
        if (working == "*")
            Cancel();
        else if (problem != "")
            await Refresh();
        else
            await Do("*", ["update"], "Обновляю всё");
    }

    // Страница

    void OpenWanted()
    {
        if (wanted == "" || apps.Count == 0)
            return;
        var id = wanted;
        wanted = "";
        if (apps.FirstOrDefault(app => app.Id == id) is { } app)
            Open(app);
        else
            SearchBox.Text = id;
    }

    void Open(FlatApp app)
    {
        shown = app;
        details = null;
        var number = ++page;
        Front.IsVisible = false;
        Page.IsVisible = true;
        Shots.Children.Clear();
        Shots.IsVisible = false;
        PageIcon.File = app.Icon;
        PageSummary.Text = app.Summary;
        PageMaker.Text = (app.Developer != "" ? app.Developer.TrimEnd('.') + (app.Verified ? ", автор подтверждён" : "") : app.Verified ? "Автор подтверждён" : "Автор не указан")
            + (app.License.StartsWith("LicenseRef-proprietary") ? ". Закрытая программа" : app.License != "" && !app.License.StartsWith("LicenseRef") ? ". Лицензия " + app.License : "");
        PageText.Text = app.Description;
        TextCard.IsVisible = app.Description != "";
        NewsTitle.Text = "Что нового в версии " + app.Version;
        PageNews.Text = app.News;
        NewsCard.IsVisible = app.News != "" && app.Version != "";
        Fill();
        Page.Offset = default;
        UpdateLayout();
        // Сама кнопка сразу фокус не берёт: Enter из списка тут же нажал бы её.
        Page.Focus();
        Changed?.Invoke();
        LoadDetails(app, number);
        LoadShots(app, number);
        Watch();
        watching.Start();
    }

    /// <summary>true, если было откуда возвращаться.</summary>
    public bool Back()
    {
        if (shown == null)
            return false;
        shown = null;
        page++;
        watching.Stop();
        Page.IsVisible = false;
        Front.IsVisible = true;
        Shots.Children.Clear();
        ShowRows();
        FocusRow();
        Changed?.Invoke();
        return true;
    }

    void Fill()
    {
        if (shown is not { } app)
            return;
        var here = installed.GetValueOrDefault(app.Ref);
        var update = updates.Contains(app.Ref);
        List<string> facts = [];
        if (app.Version != "")
            facts.Add(here != null && update && here.Version != "" && here.Version != app.Version ? $"Стоит версия {here.Version}, новая {app.Version}" : "Версия " + (here is { Version.Length: > 0 } ? here.Version : app.Version));
        if (app.Released != default && here == null && facts.Count > 0)
            facts[^1] += " от " + app.Released.ToString("dd.MM.yyyy");
        if (here != null)
            facts.Add("на диске " + Names.Size(here.Size));
        else if (details != null)
            facts.Add($"скачать до {Names.Size(details.Download)}, на диске {Names.Size(details.Size)} вместе с общими частями");
        PageFacts.Text = string.Join(", ", facts);

        OpenButton.IsVisible = here != null && Programs.Find(app.Launcher) != null;
        InstallButton.IsVisible = here == null || update;
        InstallButton.Content = here == null ? "Установить" : "Обновить";
        // Сначала человек видит, что программе разрешено, потом ставит её.
        InstallButton.IsEnabled = here != null || details != null;
        RemoveButton.IsVisible = here != null;
        Actions.IsEnabled = working == "" && !Work.IsVisible;
    }

    async void LoadDetails(FlatApp app, int number)
    {
        Permissions.Children.Clear();
        Permissions.Children.Add(new TextBlock { Text = "Узнаю размер и разрешения…", Classes = { "muted" } });
        var (trouble, found) = await flathub.Details(app.Ref);
        if (number != page)
            return;
        details = found;
        Permissions.Children.Clear();
        if (found == null)
        {
            var again = new Button { Content = "Повторить", HorizontalAlignment = HorizontalAlignment.Left };
            again.Click += (_, _) => LoadDetails(app, page);
            Permissions.Children.Add(new TextBlock { Text = trouble + ". Пока это неизвестно, поставить программу нельзя.", Foreground = App.Brush("Danger"), TextWrapping = TextWrapping.Wrap });
            Permissions.Children.Add(again);
        }
        else
        {
            foreach (var permission in found.Permissions)
                Permissions.Children.Add(new TextBlock { Text = "•  " + permission.Text, Foreground = App.Brush(permission.Broad ? "Warm" : "Text"), TextWrapping = TextWrapping.Wrap });
            Permissions.Children.Add(new TextBlock
            {
                Text = found.Permissions.Count == 0 ? "Ничего особенного. Файлы она видит только те, которые ты сам в ней откроешь."
                    : found.Permissions.Any(permission => permission.Broad) ? "Оранжевым отмечены широкие разрешения: песочница с ними защищает слабо." : "Остальные твои файлы она не видит, пока ты сам их в ней не откроешь.",
                Classes = { "muted" }, TextWrapping = TextWrapping.Wrap,
            });
        }
        Fill();
    }

    async void LoadShots(FlatApp app, int number)
    {
        foreach (var address in app.Shots.Take(5))
        {
            if (await Flathub.Fetch(address) is not { } file || await Task.Run(() => Pictures.Load(file, 1600)) is not { } loaded)
                continue;
            if (number != page)
            {
                loaded.Picture.Dispose();
                return;
            }
            Shots.IsVisible = true;
            Shots.Children.Add(new Border
            {
                CornerRadius = new(12), ClipToBounds = true, HorizontalAlignment = HorizontalAlignment.Center,
                Child = new Image { Source = loaded.Picture, Stretch = Stretch.Uniform, StretchDirection = StretchDirection.DownOnly, MaxHeight = 420 },
            });
        }
    }

    // Установка

    void ShowWork(string text, int percent, bool ours)
    {
        Work.IsVisible = true;
        WorkText.Text = text;
        WorkBar.IsIndeterminate = percent <= 0;
        WorkBar.Value = percent;
        CancelButton.IsVisible = ours;
    }

    async Task Do(string subject, string[] request, string text)
    {
        if (working != "")
            return;
        working = subject;
        using var source = stop = new();
        CancelButton.IsEnabled = true;
        ShowWork(text + "…", 0, true);
        Fill();
        ShowRows();
        // Помощник пишет не из потока окна.
        var (trouble, _) = await flathub.Ask(request, percent => Dispatcher.UIThread.Post(() =>
        {
            if (working != subject || source.IsCancellationRequested)
                return;
            ShowWork($"{text}: {percent} %", percent, true);
            if (subject == "*")
                ShowRows();
        }), source.Token);
        var cancelled = source.IsCancellationRequested;
        working = "";
        stop = null;
        Work.IsVisible = false;
        await LoadInstalled();
        if (trouble == null)
            updates.RemoveWhere(name => subject == "*" || name == subject);
        ShowRows();
        Fill();
        if (trouble != null && !cancelled)
            await Overlay.Tell(subject == "*" ? "Обновилось не всё" : apps.FirstOrDefault(app => app.Ref == subject)?.Name ?? "Flathub", trouble + ".");
        else if (shown != null)
            Page.Focus();
        // Вместе с программой могли смениться общие части.
        await CheckUpdates();
    }

    /// <summary>То же самое могла начать служба: Brave ставится при первом входе без нас.</summary>
    async void Watch()
    {
        if (working != "" || shown is not { } app)
            return;
        var busy = await flathub.Busy();
        if (working != "" || shown?.Ref != app.Ref)
            return;
        if (busy is { } other && other.Ref == app.Ref)
        {
            ShowWork($"Уже ставится: {other.Percent} %", other.Percent, false);
            Actions.IsEnabled = false;
        }
        else if (Work.IsVisible)
        {
            Work.IsVisible = false;
            await LoadInstalled();
            Fill();
        }
    }

    async void OnInstall(object? sender, RoutedEventArgs e)
    {
        if (shown is { } app)
            await Do(app.Ref, [installed.ContainsKey(app.Ref) ? "update" : "install", app.Ref], (installed.ContainsKey(app.Ref) ? "Обновляю" : "Ставлю") + $" «{app.Name}»");
    }

    async void OnRemove(object? sender, RoutedEventArgs e)
    {
        if (shown is not { } app)
            return;
        var answer = await Overlay.Ask($"Удалить программу «{app.Name}»?", "Общие части, которые больше никому не нужны, удалятся вместе с ней.", ["Удалить", "Отмена"],
            check: "Удалить и её настройки и данные", danger: true);
        if (answer.Button == 0)
            await Do(app.Ref, answer.Checked ? ["remove", app.Ref, "data"] : ["remove", app.Ref], $"Удаляю «{app.Name}»");
    }

    void OnCancel(object? sender, RoutedEventArgs e) => Cancel();

    public void Cancel()
    {
        CancelButton.IsEnabled = false;
        WorkText.Text = "Останавливаю…";
        stop?.Cancel();
        ShowRows();
    }

    async void OnOpen(object? sender, RoutedEventArgs e)
    {
        if (shown is not { } app || Programs.Find(app.Launcher) is not { } program)
            return;
        try
        {
            using var process = Process.Start(Graphics.Launch(program));
        }
        catch (Exception error) when (error is System.ComponentModel.Win32Exception or IOException)
        {
            await Overlay.Tell("Программа не открылась", error.Message);
        }
    }

    void OnKey(object? sender, KeyEventArgs e)
    {
        if (e.KeyModifiers != KeyModifiers.None || GroupBox.IsDropDownOpen)
            return;
        if (e.Key == Key.Enter && Apps.IsEffectivelyVisible && (Apps.IsKeyboardFocusWithin || SearchBox.IsKeyboardFocusWithin) && Apps.SelectedItem is FlatRow row)
        {
            // Enter сразу после набора: список ещё не успел обновиться.
            if (typing.IsEnabled)
            {
                typing.Stop();
                ShowRows(top: true);
                row = (Apps.SelectedItem as FlatRow)!;
            }
            if (row != null)
                Open(row.App);
        }
        else if (e.Key == Key.Down && SearchBox.IsKeyboardFocusWithin)
            FocusRow();
        else if (e.Key == Key.Escape && Apps.IsEffectivelyVisible && !string.IsNullOrEmpty(SearchBox.Text))
        {
            SearchBox.Text = "";
            SearchBox.Focus();
        }
        else
            return;
        e.Handled = true;
    }
}
