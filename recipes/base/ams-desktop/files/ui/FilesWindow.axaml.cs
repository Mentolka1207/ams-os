using System.Diagnostics;
using System.Text;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Input.Platform;
using Avalonia.Interactivity;
using Avalonia.Media;
using Avalonia.Threading;

namespace Ams;

sealed partial class FilesWindow : Window
{
    enum Column { Name, Size, Date }

    /// <summary>Корзина открывается как папка, но своего пути у неё нет.</summary>
    const string TrashPlace = "Корзина";

    readonly List<string> back = [], forward = [];
    readonly DispatcherTimer changed = new() { Interval = TimeSpan.FromMilliseconds(300) };
    readonly DispatcherTimer progress = new() { Interval = TimeSpan.FromMilliseconds(150) };
    FileSystemWatcher? watcher;
    List<Entry> entries = [];
    string folder = "";
    Column column = Column.Name;
    bool descending, hidden, choosingPlace, closing;
    int listing;
    Transfer? work;
    CancellationTokenSource? stopWork;

    bool InTrash => folder == TrashPlace;
    List<Entry> Selected => List.SelectedItems!.Cast<Entry>().ToList();

    public FilesWindow() : this("") { }

    public FilesWindow(string start)
    {
        InitializeComponent();
        changed.Tick += (_, _) => { changed.Stop(); Refresh(); };
        progress.Tick += (_, _) => ShowProgress();
        // Раньше списка: иначе стрелки и Enter он забрал бы себе.
        AddHandler(KeyDownEvent, OnKey, RoutingStrategies.Tunnel);
        SizeChanged += (_, _) =>
        {
            Body.Classes.Set("narrow", Bounds.Width < 760);
            Body.Classes.Set("small", Bounds.Width < 560);
            Body.Classes.Set("tiny", Bounds.Width < 400);
        };
        Closing += OnClosing;
        Activated += (_, _) => FillPlaces();
        Opened += (_, _) => FocusList();
        Overlay.FocusLost += FocusList;
        SetUpDragging();
        FillPlaces();
        start = start == "" ? Places.Home : Path.GetFullPath(start);
        Go(Directory.Exists(start) ? start : Path.GetDirectoryName(start) is { } parent && Directory.Exists(parent) ? parent : Places.Home,
            File.Exists(start) ? start : null);
    }

    // Переходы

    void FillPlaces()
    {
        List<Place> places = [new("Домой", Places.Home, "home")];
        void Add(string name, string icon, params string[] names)
        {
            if (Places.Known(names) is { } path)
                places.Add(new(name, path, icon));
        }
        Add("Документы", "folder", "Документы", "Documents");
        Add("Загрузки", "folder", "Загрузки", "Downloads");
        if (Places.Pictures is { } pictures)
            places.Add(new("Картинки", pictures, "picture"));
        Add("Музыка", "folder", "Музыка", "Music");
        Add("Видео", "folder", "Видео", "Videos");
        places.AddRange(Places.Drives().Select(path => new Place(Path.GetFileName(path), path, "disk")));
        places.Add(new("Компьютер", "/", "disk"));
        places.Add(new(TrashPlace, TrashPlace, "trash"));
        if (PlacesList.ItemsSource is List<Place> old && old.SequenceEqual(places))
            return;
        choosingPlace = true;
        PlacesList.ItemsSource = places;
        choosingPlace = false;
        MarkPlace();
    }

    void MarkPlace()
    {
        choosingPlace = true;
        PlacesList.SelectedItem = ((List<Place>)PlacesList.ItemsSource!).FirstOrDefault(place => place.Path == folder);
        choosingPlace = false;
    }

    void Go(string path, string? select = null)
    {
        if (path != folder && folder != "")
        {
            back.Add(folder);
            forward.Clear();
        }
        Open(path, select);
    }

    void Open(string path, string? select = null)
    {
        folder = path;
        FilterBox.Text = "";
        FilterBox.IsVisible = false;
        Watch();
        Title = InTrash || folder == "/" ? (InTrash ? TrashPlace : "Компьютер") : Path.GetFileName(folder);
        PathBox.Text = folder;
        BackButton.IsEnabled = back.Count > 0;
        ForwardButton.IsEnabled = forward.Count > 0;
        UpButton.IsEnabled = !InTrash && folder != "/";
        NewFolderButton.IsEnabled = !InTrash;
        MarkPlace();
        entries = [];
        List.ItemsSource = entries;
        Refresh(select == null ? null : [select]);
    }

    void Watch()
    {
        watcher?.Dispose();
        watcher = null;
        if (InTrash)
            return;
        try
        {
            watcher = new(folder) { NotifyFilter = NotifyFilters.FileName | NotifyFilters.DirectoryName | NotifyFilters.Size | NotifyFilters.LastWrite };
            void Later() => Dispatcher.UIThread.Post(() => { if (!changed.IsEnabled) changed.Start(); });
            watcher.Created += (_, _) => Later();
            watcher.Deleted += (_, _) => Later();
            watcher.Renamed += (_, _) => Later();
            watcher.Changed += (_, _) => Later();
            watcher.EnableRaisingEvents = true;
        }
        // Без слежения список обновляет F5.
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException) { }
    }

    /// <summary>Читает папку заново. Выделение остаётся на тех же файлах, select выделяет новые.</summary>
    async void Refresh(IReadOnlyCollection<string>? select = null)
    {
        var number = ++listing;
        var (path, withHidden) = (folder, hidden);
        var clipboard = FileClipboard.Get();
        var cut = clipboard.Move ? clipboard.Paths.ToHashSet() : [];
        List<Entry> found;
        string? problem = null;
        try
        {
            found = await Task.Run(() => path == TrashPlace
                ? Trash.List().Select(Entry.From).ToList()
                : new DirectoryInfo(path).EnumerateFileSystemInfos("*", new EnumerationOptions { AttributesToSkip = 0, IgnoreInaccessible = false })
                    .Where(info => withHidden || !info.Name.StartsWith('.'))
                    .Select(info => Entry.From(info, cut.Contains(info.FullName))).ToList());
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            if (number == listing && error is DirectoryNotFoundException)
            {
                // Папку удалили или отключили диск: показываем ближайшую, которая осталась.
                while (path != "/" && !Directory.Exists(path))
                    path = Path.GetDirectoryName(path)!;
                Open(path);
                return;
            }
            found = [];
            problem = "Не открыть папку: " + Native.Explain(error);
        }
        if (number != listing)
            return;
        entries = found;
        ShowEntries(select, problem);
    }

    void ShowEntries(IReadOnlyCollection<string>? select = null, string? problem = null)
    {
        var filter = FilterBox.Text ?? "";
        var shown = entries.Where(entry => entry.Name.Contains(filter, StringComparison.OrdinalIgnoreCase)).ToList();
        shown.Sort((a, b) =>
        {
            // Папки всегда сверху.
            if (a.IsFolder != b.IsFolder)
                return a.IsFolder ? -1 : 1;
            var order = column switch
            {
                Column.Size => a.Bytes.CompareTo(b.Bytes),
                Column.Date => a.Time.CompareTo(b.Time),
                _ => 0,
            };
            if (order == 0)
                order = Names.Compare(a.Name, b.Name);
            return descending ? -order : order;
        });
        var chosen = (select ?? Selected.Select(entry => entry.Path).ToList()).ToHashSet();
        var focused = List.IsKeyboardFocusWithin || !Overlay.IsVisible && FocusManager?.GetFocusedElement() == null;
        var offset = List.Scroll?.Offset ?? default;
        List.ItemsSource = shown;
        foreach (var entry in shown.Where(entry => chosen.Contains(entry.Path)))
            List.SelectedItems!.Add(entry);
        if (select != null && List.SelectedItem != null)
            List.ScrollIntoView(List.SelectedItem);
        else if (List.Scroll != null)
            List.Scroll.Offset = offset;
        if (focused)
            FocusList();
        EmptyText.Text = problem ?? (shown.Count > 0 ? "" : filter != "" ? "Ничего не нашлось" : InTrash ? "Корзина пуста" : "Папка пуста");
        string Mark(Column which) => which != column ? "" : descending ? " ↓" : " ↑";
        NameColumn.Content = "Имя" + Mark(Column.Name);
        SizeColumn.Content = "Размер" + Mark(Column.Size);
        DateColumn.Content = (InTrash ? "Удалён" : "Изменён") + Mark(Column.Date);
        HiddenIcon.Stroke = App.Brush(hidden ? "Accent" : "Text");
        ShowStatus();
    }

    /// <summary>Фокус на выделенную строку, иначе стрелки начали бы с начала списка.</summary>
    void FocusList()
    {
        UpdateLayout();
        if (List.SelectedItem is { } item && List.ContainerFromItem(item) is { } row)
            row.Focus();
        else
            List.Focus();
    }

    void ShowStatus()
    {
        if (work != null)
            return;
        var selected = Selected;
        var text = selected.Count == 0
            ? Names.Count(((List<Entry>)List.ItemsSource!).Count, "объект", "объекта", "объектов")
            : "Выбрано: " + selected.Count + (selected.Any(entry => !entry.IsFolder) ? ", " + Names.Size(selected.Sum(entry => entry.Bytes)) : "");
        if (!InTrash && selected.Count == 0)
            try { text += ", свободно " + Names.Size(new DriveInfo(folder).AvailableFreeSpace); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException) { }
        StatusText.Text = text;
    }

    void Back()
    {
        if (back.Count == 0)
            return;
        var from = folder;
        forward.Add(folder);
        var to = back[^1];
        back.RemoveAt(back.Count - 1);
        Open(to, from);
    }

    void Forward()
    {
        if (forward.Count == 0)
            return;
        back.Add(folder);
        var to = forward[^1];
        forward.RemoveAt(forward.Count - 1);
        Open(to);
    }

    void Up()
    {
        if (!InTrash && Path.GetDirectoryName(folder) is { } parent)
            Go(parent, folder);
    }

    // Открытие файлов

    async void OpenSelected()
    {
        if (Selected is not [var entry])
            return;
        if (InTrash)
        {
            await Overlay.Tell("Файл в корзине", "Чтобы открыть его, сначала верни на место: правая кнопка, «Вернуть».");
            return;
        }
        if (entry.IsFolder)
            Go(entry.Path);
        else if (Pictures.Is(entry.Path))
            new PictureWindow(entry.Path, ((List<Entry>)List.ItemsSource!).Select(e => e.Path).Where(Pictures.Is).ToList()).Show();
        else if (Native.Stat(Native.Stat(entry.Path).Kind == Native.Kind.Link && File.Exists(entry.Path) ? Native.RealPath(entry.Path) : entry.Path).Kind != Native.Kind.File)
            await Overlay.Tell("Файл не открыть", $"«{entry.Name}»: битая ссылка или не обычный файл.");
        else if (Path.GetExtension(entry.Name).ToLowerInvariant() is ".exe" or ".msi")
            // Без Wine откроется её страница в магазине.
            await (File.Exists("/usr/bin/wine") ? Start(Graphics.Tool, "start", "wine", "start", "/wait", "/unix", entry.Path) : Start("ams-store", "wine"));
        else if (await Task.Run(() => IsText(entry.Path)) is var text && text == null)
            await Overlay.Tell("Файл не открыть", $"«{entry.Name}»: нет прав на чтение.");
        else if (text == true && Path.GetExtension(entry.Name).ToLowerInvariant() is not (".html" or ".htm" or ".xhtml"))
            await Start("kitty", "nano", "--", entry.Path);
        else if (!await OpenDefault(entry.Path))
            await Overlay.Tell("Файл не открыть", $"Для «{entry.Name}» нет программы. Её можно поискать в «Магазине», раздел Flathub.");
    }

    /// <summary>Программа по умолчанию, например поставленная с Flathub. false: такой нет.</summary>
    static async Task<bool> OpenDefault(string path)
    {
        try
        {
            using var process = Process.Start(new ProcessStartInfo("xdg-open", [path]))!;
            await process.WaitForExitAsync();
            return process.ExitCode == 0;
        }
        catch (Exception error) when (error is System.ComponentModel.Win32Exception or IOException) { return false; }
    }

    /// <summary>Текст узнаётся по содержимому, расширение не важно. null: файл не прочитать.</summary>
    static bool? IsText(string path)
    {
        try
        {
            using var file = File.OpenRead(path);
            var buffer = new byte[8192];
            var data = buffer.AsSpan(0, file.ReadAtLeast(buffer, buffer.Length, throwOnEndOfStream: false));
            // Последняя буква могла попасть на границу куска.
            if (data.Length == buffer.Length)
                data = data[..(data.LastIndexOf((byte)'\n') is > 0 and var end ? end : data.Length - 3)];
            return !data.Contains((byte)0) && (System.Text.Unicode.Utf8.IsValid(data) || file.Length > buffer.Length && data.Length == buffer.Length - 3);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            return null;
        }
    }

    async Task Start(string program, params string[] arguments)
    {
        try
        {
            using var process = Process.Start(new ProcessStartInfo(program, arguments) { WorkingDirectory = InTrash ? Places.Home : folder });
        }
        catch (Exception error)
        {
            await Overlay.Tell("Не запустить " + program, error.Message);
        }
    }

    // Действия

    /// <summary>Выполняет действие над каждым файлом и показывает все ошибки разом.</summary>
    async Task Each<T>(string title, IEnumerable<T> items, Func<T, string> name, Action<T> action)
    {
        var list = items.ToList();
        var errors = await Task.Run(() =>
        {
            var wrong = new List<string>();
            foreach (var item in list)
                try { action(item); }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException) { wrong.Add($"{name(item)}: {Native.Explain(error)}"); }
            return wrong;
        });
        Refresh();
        if (errors.Count > 0)
            await Overlay.Tell(title, string.Join('\n', errors));
    }

    async void NewFolder()
    {
        if (InTrash)
            return;
        var answer = await Overlay.Ask("Новая папка", "", ["Создать", "Отмена"], Path.GetFileName(Names.Free(Path.Combine(folder, "Новая папка"))),
            problem: Busy);
        if (answer.Button != 0)
            return;
        var path = Path.Combine(folder, answer.Text);
        try
        {
            Directory.CreateDirectory(path);
            Refresh([path]);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            await Overlay.Tell("Папка не создана", Native.Explain(error));
        }
    }

    string? Busy(string name) => Names.Problem(name) ?? (Native.Stat(Path.Combine(folder, name)).Kind != Native.Kind.Missing ? "Такое имя уже есть" : null);

    async void Rename()
    {
        if (InTrash || Selected is not [var entry])
            return;
        // Выделяется имя без расширения: его меняют чаще.
        var stem = entry.IsFolder ? 0 : Math.Max(0, entry.Name.LastIndexOf('.'));
        var answer = await Overlay.Ask("Новое имя", "", ["Переименовать", "Отмена"], entry.Name, stem, name => name == entry.Name ? null : Busy(name));
        if (answer.Button != 0 || answer.Text == entry.Name)
            return;
        var target = Path.Combine(Path.GetDirectoryName(entry.Path)!, answer.Text);
        var error = Native.Rename(entry.Path, target);
        if (error == 0)
            Refresh([target]);
        else
            await Overlay.Tell("Не переименовать", Native.Explain(Native.Failure(error)));
    }

    async void Delete(bool forever)
    {
        var selected = Selected;
        if (selected.Count == 0)
            return;
        var what = selected.Count == 1 ? $"«{selected[0].Name}»" : Names.Count(selected.Count, "объект", "объекта", "объектов");
        if (InTrash || forever)
        {
            var answer = await Overlay.Ask($"Удалить {what} навсегда?", "Вернуть будет нельзя.", ["Удалить", "Отмена"], danger: true);
            if (answer.Button == 0)
                await Each("Удалено не всё", selected, entry => entry.Name, entry =>
                {
                    if (entry.Deleted != null)
                        Trash.Delete(entry.Deleted);
                    else
                        Trash.DeleteForever(entry.Path);
                });
            return;
        }
        await Each("В корзину попало не всё", selected, entry => entry.Name, entry => Trash.Put(entry.Path));
        // Место удалённого занимает соседний файл, но выделять его сам список не должен.
        FocusList();
    }

    async void EmptyTrash()
    {
        if (entries.Count == 0)
            return;
        var answer = await Overlay.Ask("Очистить корзину?", Names.Count(entries.Count, "объект", "объекта", "объектов") + ". Вернуть будет нельзя.",
            ["Очистить", "Отмена"], danger: true);
        if (answer.Button == 0)
            await Each("Удалено не всё", Trash.List(), item => item.Name, Trash.Delete);
    }

    async void Restore() => await Each("Вернулось не всё", Selected.Where(entry => entry.Deleted != null), entry => entry.Name, entry => Trash.Restore(entry.Deleted!));

    async void Copy(bool move)
    {
        var paths = Selected.Select(entry => entry.Path).ToList();
        if (paths.Count == 0 || InTrash)
            return;
        try
        {
            FileClipboard.Set(move, paths);
            // Обычный буфер получает пути: их можно вставить в терминал.
            if (Clipboard != null)
                await Clipboard.SetTextAsync(string.Join('\n', paths));
            Refresh();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            await Overlay.Tell("Не скопировать", Native.Explain(error));
        }
    }

    async void Paste()
    {
        var (move, paths) = FileClipboard.Get();
        if (InTrash || paths.Length == 0)
            return;
        if (await Bring(move, paths, folder) && move)
            FileClipboard.Clear();
    }

    /// <summary>Копирует или переносит файлы в папку. false, если это прервали или не начали.</summary>
    async Task<bool> Bring(bool move, string[] paths, string target)
    {
        if (work != null)
        {
            await Overlay.Tell("Подожди", "Предыдущее копирование ещё идёт.");
            return false;
        }
        // Выбор «для всех» запоминается отдельно для папок и для файлов.
        Choice? files = null, folders = null;
        Choice Ask(Conflict conflict)
        {
            if ((conflict.Merge ? folders : files) is { } ready)
                return ready;
            var (choice, all) = Dispatcher.UIThread.InvokeAsync(() => AskConflict(conflict)).GetAwaiter().GetResult();
            if (all && conflict.Merge)
                folders = choice;
            else if (all)
                files = choice;
            return choice;
        }
        stopWork = new();
        var transfer = work = new(move, paths, target, Ask, stopWork.Token);
        WorkPanel.IsVisible = true;
        ShowProgress();
        progress.Start();
        string? failure = null;
        try
        {
            await Task.Run(transfer.Run);
        }
        catch (OperationCanceledException) { }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            failure = Native.Explain(error);
        }
        progress.Stop();
        WorkPanel.IsVisible = false;
        work = null;
        var finished = !stopWork.IsCancellationRequested;
        if (closing)
        {
            Close();
            return finished;
        }
        Refresh(folder == target ? transfer.Created : null);
        if (failure != null || transfer.Errors.Count > 0)
            await Overlay.Tell(move ? "Перенесено не всё" : "Скопировано не всё", failure ?? string.Join('\n', transfer.Errors));
        return finished;
    }

    async Task<(Choice Choice, bool All)> AskConflict(Conflict conflict)
    {
        var name = Path.GetFileName(conflict.Target);
        var place = Path.GetDirectoryName(conflict.Target);
        var answer = conflict.Merge
            ? await Overlay.Ask($"Папка «{name}» уже есть", $"Где: {place}\nПри объединении одинаковые файлы не затираются без вопроса.",
                ["Объединить", "Оставить обе", "Пропустить"], check: "Так же для остальных папок")
            : await Overlay.Ask($"«{name}» уже есть", $"Где: {place}\nТам: {Describe(conflict.Target)}\nНовый: {Describe(conflict.Source)}",
                ["Заменить", "Оставить оба", "Пропустить"], check: "Так же для остальных файлов", danger: true);
        return (answer.Button switch { 0 => Choice.Replace, 1 => Choice.KeepBoth, _ => Choice.Skip }, answer.Checked);
    }

    static string Describe(string path)
    {
        var info = new FileInfo(path);
        return info.Exists ? $"{Names.Size(info.Length)}, {info.LastWriteTime:dd.MM.yyyy HH:mm}" : "папка или ссылка";
    }

    void ShowProgress()
    {
        if (work == null)
            return;
        WorkBar.Value = work.Total == 0 ? 0 : (double)work.Done / work.Total;
        StatusText.Text = $"{work.Current}: {Names.Size(work.Done)} из {Names.Size(work.Total)}";
    }

    async void OnClosing(object? sender, WindowClosingEventArgs e)
    {
        if (work == null)
        {
            watcher?.Dispose();
            return;
        }
        e.Cancel = true;
        // Второе закрытие, пока открыт вопрос, ничего не меняет.
        if (closing || Overlay.IsVisible)
            return;
        var answer = await Overlay.Ask("Копирование ещё идёт", "Недописанный файл будет удалён, готовые останутся.", ["Прервать и закрыть", "Продолжить"], danger: true);
        if (answer.Button != 0)
            return;
        if (work == null)
        {
            Close();
            return;
        }
        closing = true;
        stopWork?.Cancel();
    }

    // Мышь и клавиши

    async void OnContext(object? sender, ContextRequestedEventArgs e)
    {
        e.Handled = true;
        // Щелчок по пустому месту снимает выделение: меню относится к папке.
        if (e.TryGetPosition(List, out _) && (e.Source as Visual)?.DataContext is not Entry)
            List.SelectedItems!.Clear();
        var selected = Selected;
        var menu = new ContextMenu();
        void Add(string text, Action action, bool enabled = true, string keys = "") => menu.Items.Add(new MenuItem
        {
            Header = text,
            IsEnabled = enabled,
            InputGesture = keys == "" ? null : KeyGesture.Parse(keys),
            Command = new Command(action),
        });
        void Line() => menu.Items.Add(new Separator());
        var one = selected.Count == 1 ? selected[0] : null;
        if (InTrash)
        {
            Add("Вернуть", Restore, selected.Count > 0);
            Add("Удалить навсегда…", () => Delete(true), selected.Count > 0, "Delete");
            Line();
            Add("Очистить корзину…", EmptyTrash, entries.Count > 0);
        }
        else
        {
            if (one != null)
            {
                Add("Открыть", OpenSelected, true, "Enter");
                if (Pictures.CanBeWallpaper(one.Path))
                    Add("Сделать обоями", async () => await SetWallpaper(Overlay, one.Path));
                Line();
            }
            if (selected.Count > 0)
            {
                Add("Вырезать", () => Copy(true), true, "Ctrl+X");
                Add("Копировать", () => Copy(false), true, "Ctrl+C");
            }
            Add("Вставить", Paste, FileClipboard.Get().Paths.Length > 0, "Ctrl+V");
            Line();
            if (one != null)
                Add("Переименовать…", Rename, true, "F2");
            if (selected.Count > 0)
            {
                Add("В корзину", () => Delete(false), true, "Delete");
                Add("Удалить навсегда…", () => Delete(true), true, "Shift+Delete");
            }
            else
            {
                Add("Новая папка…", NewFolder, true, "Ctrl+Shift+N");
                Add("Открыть терминал здесь", async () => await Start("kitty"));
            }
        }
        menu.Open(List);
        await Task.CompletedTask;
    }

    sealed class Command(Action action) : System.Windows.Input.ICommand
    {
        public event EventHandler? CanExecuteChanged { add { } remove { } }
        public bool CanExecute(object? parameter) => true;
        public void Execute(object? parameter) => action();
    }

    public static async Task SetWallpaper(Overlay overlay, string path)
    {
        try
        {
            ShellConfig.User.SetWallpaper(path);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidDataException)
        {
            await overlay.Tell("Обои не изменились", $"{ShellConfig.User.Path}: {Native.Explain(error)}");
        }
    }

    void OnKey(object? sender, KeyEventArgs e)
    {
        if (Overlay.IsVisible)
            return;
        var control = e.KeyModifiers.HasFlag(KeyModifiers.Control);
        var shift = e.KeyModifiers.HasFlag(KeyModifiers.Shift);
        var alt = e.KeyModifiers.HasFlag(KeyModifiers.Alt);
        var typing = PathBox.IsKeyboardFocusWithin || FilterBox.IsKeyboardFocusWithin;
        // Буквы берутся по месту на клавиатуре: сочетания работают и в русской раскладке.
        Action? action = (e.PhysicalKey, control, shift, alt) switch
        {
            (PhysicalKey.ArrowLeft, false, false, true) => Back,
            (PhysicalKey.ArrowRight, false, false, true) => Forward,
            (PhysicalKey.ArrowUp, false, false, true) => Up,
            (PhysicalKey.F5, _, _, _) => () => Refresh(),
            (PhysicalKey.H, true, false, false) => ToggleHidden,
            (PhysicalKey.L, true, false, false) => () => { PathBox.Focus(); PathBox.SelectAll(); },
            (PhysicalKey.F, true, false, false) => () => { FilterBox.IsVisible = true; FilterBox.Focus(); },
            (PhysicalKey.N, true, true, false) => NewFolder,
            _ when typing => null,
            (PhysicalKey.Enter or PhysicalKey.NumPadEnter, false, false, false) when List.IsKeyboardFocusWithin => OpenSelected,
            (PhysicalKey.Backspace, false, false, false) => Up,
            (PhysicalKey.F2, _, _, _) => Rename,
            (PhysicalKey.Delete, false, _, false) => () => Delete(shift),
            (PhysicalKey.C, true, false, false) => () => Copy(false),
            (PhysicalKey.X, true, false, false) => () => Copy(true),
            (PhysicalKey.V, true, false, false) => Paste,
            (PhysicalKey.A, true, false, false) => List.SelectAll,
            (PhysicalKey.Escape, _, _, _) => () => List.SelectedItems!.Clear(),
            _ => null,
        };
        if (action == null)
            return;
        e.Handled = true;
        action();
    }

    void ToggleHidden()
    {
        hidden = !hidden;
        Refresh();
    }

    void Sort(Column which)
    {
        descending = column == which && !descending;
        column = which;
        ShowEntries();
    }

    void OnBack(object? sender, RoutedEventArgs e) => Back();
    void OnForward(object? sender, RoutedEventArgs e) => Forward();
    void OnUp(object? sender, RoutedEventArgs e) => Up();
    void OnHidden(object? sender, RoutedEventArgs e) => ToggleHidden();
    void OnNewFolder(object? sender, RoutedEventArgs e) => NewFolder();
    void OnCancelWork(object? sender, RoutedEventArgs e) => stopWork?.Cancel();
    void OnSortName(object? sender, RoutedEventArgs e) => Sort(Column.Name);
    void OnSortSize(object? sender, RoutedEventArgs e) => Sort(Column.Size);
    void OnSortDate(object? sender, RoutedEventArgs e) => Sort(Column.Date);
    void OnSelection(object? sender, SelectionChangedEventArgs e) => ShowStatus();
    void OnFilter(object? sender, TextChangedEventArgs e) => ShowEntries();

    void OnDoubleTapped(object? sender, TappedEventArgs e)
    {
        if ((e.Source as Visual)?.DataContext is Entry)
            OpenSelected();
    }

    void OnPlace(object? sender, SelectionChangedEventArgs e)
    {
        if (!choosingPlace && PlacesList.SelectedItem is Place place)
            Go(place.Path);
    }

    void OnFilterKey(object? sender, KeyEventArgs e)
    {
        if (e.Key is not (Key.Escape or Key.Enter or Key.Down))
            return;
        e.Handled = true;
        if (e.Key == Key.Escape)
        {
            FilterBox.Text = "";
            FilterBox.IsVisible = false;
        }
        else if (List.SelectedItem == null && List.ItemCount > 0)
            List.SelectedIndex = 0;
        FocusList();
    }

    async void OnPathKey(object? sender, KeyEventArgs e)
    {
        if (e.Key == Key.Escape)
        {
            PathBox.Text = folder;
            FocusList();
        }
        if (e.Key != Key.Enter)
            return;
        e.Handled = true;
        var text = (PathBox.Text ?? "").Trim();
        if (text == TrashPlace)
        {
            Go(TrashPlace);
            FocusList();
            return;
        }
        if (text == "~" || text.StartsWith("~/"))
            text = Places.Home + text[1..];
        var path = Path.GetFullPath(text, InTrash ? Places.Home : folder);
        if (path.Length > 1)
            path = path.TrimEnd('/');
        if (Directory.Exists(path))
            Go(path);
        else if (File.Exists(path))
            Go(Path.GetDirectoryName(path)!, path);
        else
        {
            await Overlay.Tell("Нет такой папки", path);
            return;
        }
        FocusList();
    }

    void OnPathLeft(object? sender, RoutedEventArgs e)
    {
        if (!Overlay.IsVisible)
            PathBox.Text = folder;
    }
}
