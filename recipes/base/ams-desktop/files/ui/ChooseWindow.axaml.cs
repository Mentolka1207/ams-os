using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;

namespace Ams;

/// <summary>Выбор файла или папки для программы в песочнице. Сама она видит только то, что здесь выбрали.</summary>
sealed partial class ChooseWindow : Window
{
    enum Column { Name, Size, Date }

    readonly PortalRequest request;
    readonly IReadOnlyList<FileFilter> filters;
    readonly ChoiceFields choices;
    readonly bool saving, folders;
    List<Entry> entries = [];
    string folder = "";
    Column column = Column.Name;
    bool descending, hidden, choosingPlace;
    int listing;

    /// <summary>Ответ для ams-portal или пустая строка, если окно закрыли.</summary>
    public string Answer { get; private set; } = "";

    public ChooseWindow(PortalRequest request)
    {
        this.request = request;
        filters = [.. request.Filters.Select(filter => filter.Resolve())];
        saving = request.Mode == "save";
        folders = request.Folders || request.Mode == "files";
        InitializeComponent();
        Title = request.Title != "" ? request.Title : saving ? "Сохранить файл" : folders ? "Выбрать папку" : "Открыть файл";
        AcceptButton.Content = request.Accept != "" ? request.Accept : saving || request.Mode == "files" ? "Сохранить" : folders ? "Выбрать" : "Открыть";
        List.SelectionMode = request.Multiple && request.Mode == "open" ? SelectionMode.Multiple : SelectionMode.Single;
        NewFolderButton.IsVisible = saving || folders;
        NameRow.IsVisible = saving;
        NameBox.Text = request.Name;
        NameBox.TextChanged += (_, _) => ShowState();
        choices = new(request.Choices, Choices);
        if (filters.Count > 0)
        {
            FilterBox.ItemsSource = filters.Select(filter => filter.Name).ToList();
            FilterBox.SelectedIndex = Math.Max(0, request.Filter);
            FilterBox.IsVisible = true;
            StatusText.IsVisible = false;
        }
        // Раньше списка: иначе стрелки и Enter он забрал бы себе.
        AddHandler(KeyDownEvent, OnKey, RoutingStrategies.Tunnel);
        SizeChanged += (_, _) =>
        {
            Body.Classes.Set("narrow", Bounds.Width < 700);
            Body.Classes.Set("small", Bounds.Width < 520);
        };
        Overlay.FocusLost += FocusStart;
        Opened += (_, _) => FocusStart();
        FillPlaces();
        var downloads = Places.Known("Загрузки", "Downloads");
        Open(Directory.Exists(request.Folder) ? request.Folder : downloads ?? Places.Home);
    }

    void FillPlaces()
    {
        List<Place> places = [new("Домой", Places.Home, "home")];
        void Add(string name, string? path, string icon = "folder")
        {
            if (path != null)
                places.Add(new(name, path, icon));
        }
        Add("Документы", Places.Known("Документы", "Documents"));
        Add("Загрузки", Places.Known("Загрузки", "Downloads"));
        Add("Картинки", Places.Pictures, "picture");
        Add("Музыка", Places.Known("Музыка", "Music"));
        Add("Видео", Places.Known("Видео", "Videos"));
        foreach (var drive in Places.Drives())
            Add(Path.GetFileName(drive), drive, "disk");
        Add("Компьютер", "/", "disk");
        PlacesList.ItemsSource = places;
    }

    void FocusStart()
    {
        if (saving)
        {
            NameBox.Focus(NavigationMethod.Tab);
            var dot = (NameBox.Text ?? "").LastIndexOf('.');
            NameBox.SelectionStart = 0;
            NameBox.SelectionEnd = dot > 0 ? dot : NameBox.Text?.Length ?? 0;
        }
        else
            FocusList();
    }

    void FocusList()
    {
        UpdateLayout();
        if (List.SelectedItem is { } item && List.ContainerFromItem(item) is { } row)
            row.Focus();
        else
            List.Focus();
    }

    // Список

    async void Open(string path, string? select = null)
    {
        var moved = path != folder;
        folder = path;
        PathBox.Text = path;
        UpButton.IsEnabled = path != "/";
        choosingPlace = true;
        PlacesList.SelectedItem = ((List<Place>)PlacesList.ItemsSource!).FirstOrDefault(place => place.Path == path);
        choosingPlace = false;
        var number = ++listing;
        var withHidden = hidden;
        List<Entry> found = [];
        string? problem = null;
        try
        {
            found = await Task.Run(() => new DirectoryInfo(path).EnumerateFileSystemInfos("*", new EnumerationOptions { AttributesToSkip = 0, IgnoreInaccessible = false })
                .Where(info => withHidden || !info.Name.StartsWith('.')).Select(info => Entry.From(info, false)).ToList());
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { problem = "Не открыть папку: " + Native.Explain(error); }
        if (number != listing)
            return;
        entries = found;
        ShowEntries(select, problem, moved);
    }

    void ShowEntries(string? select = null, string? problem = null, bool moved = false)
    {
        var filter = filters.Count > 0 && FilterBox.SelectedIndex >= 0 ? filters[FilterBox.SelectedIndex] : null;
        var shown = entries.Where(entry => entry.IsFolder || !folders && (filter == null || filter.Matches(entry.Name))).ToList();
        shown.Sort((a, b) =>
        {
            if (a.IsFolder != b.IsFolder)
                return a.IsFolder ? -1 : 1;
            var order = column switch { Column.Size => a.Bytes.CompareTo(b.Bytes), Column.Date => a.Time.CompareTo(b.Time), _ => 0 };
            if (order == 0)
                order = Names.Compare(a.Name, b.Name);
            return descending ? -order : order;
        });
        var focused = List.IsKeyboardFocusWithin;
        select ??= moved ? null : (List.SelectedItem as Entry)?.Path;
        List.ItemsSource = shown;
        List.SelectedItem = shown.FirstOrDefault(entry => entry.Path == select);
        if (List.SelectedItem != null)
            List.ScrollIntoView(List.SelectedItem);
        if (focused)
            FocusList();
        EmptyText.Text = problem ?? (shown.Count > 0 ? "" : entries.Count == 0 ? "Папка пуста" : folders ? "Вложенных папок нет" : "Подходящих файлов нет");
        string Mark(Column which) => which != column ? "" : descending ? " ↓" : " ↑";
        NameColumn.Content = "Имя" + Mark(Column.Name);
        SizeColumn.Content = "Размер" + Mark(Column.Size);
        DateColumn.Content = "Изменён" + Mark(Column.Date);
        HiddenIcon.Stroke = App.Brush(hidden ? "Accent" : "Text");
        ShowState();
    }

    /// <summary>В том порядке, в каком файлы стоят в списке, а не в каком их выделяли.</summary>
    List<Entry> Selected => List.SelectedItems!.Cast<Entry>().OrderBy(entry => ((List<Entry>)List.ItemsSource!).IndexOf(entry)).ToList();

    void ShowState()
    {
        var selected = Selected;
        StatusText.Text = request.Mode == "files" ? "Сохранится сюда: " + Names.Count(request.Files.Count, "файл", "файла", "файлов")
            : folders ? "Папка: " + Path.GetFileName(selected is [{ IsFolder: true } one] ? one.Path : folder) : "";
        AcceptButton.IsEnabled = saving ? Names.Problem(NameBox.Text ?? "") == null : folders || selected.Count > 0;
    }

    // Ответ

    async void Accept()
    {
        var selected = Selected;
        List<string> files;
        if (saving)
        {
            var path = Path.Combine(folder, NameBox.Text ?? "");
            if (Names.Problem(NameBox.Text ?? "") != null)
                return;
            var kind = Native.Stat(path).Kind;
            if (kind == Native.Kind.Folder)
            {
                await Overlay.Tell("Имя занято", $"Здесь уже есть папка «{NameBox.Text}».");
                return;
            }
            if (kind != Native.Kind.Missing && (await Overlay.Ask($"Заменить «{NameBox.Text}»?", "Файл с таким именем уже есть. Прежний файл пропадёт.",
                ["Заменить", "Отмена"], danger: true)).Button != 0)
                return;
            files = [path];
        }
        else if (folders)
        {
            var target = selected is [{ IsFolder: true } one] ? one.Path : folder;
            // Несколько файлов сразу: занятые имена меняем сами, спрашивать о каждом некого.
            files = request.Mode == "files" ? [.. request.Files.Select(name => Names.Free(Path.Combine(target, name)))]
                : selected.Count > 1 ? [.. selected.Select(entry => entry.Path)] : [target];
        }
        else if (selected is [{ IsFolder: true } inside])
        {
            Open(inside.Path);
            return;
        }
        else
            files = [.. selected.Where(entry => !entry.IsFolder).Select(entry => entry.Path)];
        if (files.Count == 0)
            return;
        Answer = PortalRequest.Answer(files, filters.Count > 0 ? FilterBox.SelectedIndex : -1, choices.Values);
        Close();
    }

    void OnAccept(object? sender, RoutedEventArgs e) => Accept();
    void OnCancel(object? sender, RoutedEventArgs e) => Close();

    void OnSelection(object? sender, SelectionChangedEventArgs e)
    {
        if (saving && List.SelectedItem is Entry { IsFolder: false } entry)
            NameBox.Text = entry.Name;
        ShowState();
    }

    void OnDoubleTapped(object? sender, TappedEventArgs e)
    {
        if ((e.Source as Control)?.DataContext is Entry entry)
            Press(entry);
    }

    void Press(Entry entry)
    {
        if (entry.IsFolder)
            Open(entry.Path);
        else
            Accept();
    }

    void OnPlace(object? sender, SelectionChangedEventArgs e)
    {
        if (!choosingPlace && PlacesList.SelectedItem is Place place)
            Open(place.Path);
    }

    void OnFilter(object? sender, SelectionChangedEventArgs e) => ShowEntries();

    void Up()
    {
        if (Path.GetDirectoryName(folder) is { } parent)
            Open(parent, folder);
    }

    void OnUp(object? sender, RoutedEventArgs e) => Up();

    async void OnPathKey(object? sender, KeyEventArgs e)
    {
        if (e.Key != Key.Enter)
            return;
        e.Handled = true;
        var path = (PathBox.Text ?? "").Trim();
        if (path == "~" || path.StartsWith("~/"))
            path = Places.Home + path[1..];
        path = Path.GetFullPath(path == "" ? "/" : path, folder);
        if (Directory.Exists(path))
        {
            Open(path);
            FocusList();
        }
        else if (File.Exists(path) && !folders)
        {
            Open(Path.GetDirectoryName(path)!, path);
            FocusList();
        }
        else
            await Overlay.Tell("Не нашлось", $"«{path}»: такой папки нет.");
    }

    async void OnNewFolder(object? sender, RoutedEventArgs e) => await NewFolder();

    async Task NewFolder()
    {
        var answer = await Overlay.Ask("Новая папка", "", ["Создать", "Отмена"], input: Path.GetFileName(Names.Free(Path.Combine(folder, "Новая папка"))),
            problem: name => Names.Problem(name) ?? (Native.Stat(Path.Combine(folder, name)).Kind == Native.Kind.Missing ? null : "Такое имя уже есть"));
        if (answer.Button != 0)
            return;
        var path = Path.Combine(folder, answer.Text);
        try { Directory.CreateDirectory(path); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            await Overlay.Tell("Папка не создана", Native.Explain(error) + ".");
            return;
        }
        Open(path);
    }

    void OnHidden(object? sender, RoutedEventArgs e)
    {
        hidden = !hidden;
        Open(folder);
    }

    void Sort(Column which)
    {
        // Новые и большие интереснее, поэтому даты и размеры начинаются сверху вниз.
        (descending, column) = (column == which ? !descending : which != Column.Name, which);
        ShowEntries();
    }

    void OnSortName(object? sender, RoutedEventArgs e) => Sort(Column.Name);
    void OnSortSize(object? sender, RoutedEventArgs e) => Sort(Column.Size);
    void OnSortDate(object? sender, RoutedEventArgs e) => Sort(Column.Date);

    async void OnKey(object? sender, KeyEventArgs e)
    {
        if (Overlay.IsVisible || FilterBox.IsDropDownOpen)
            return;
        var typing = FocusManager?.GetFocusedElement() is TextBox;
        switch (e.Key, e.KeyModifiers)
        {
            case (Key.Escape, KeyModifiers.None):
                e.Handled = true;
                Close();
                break;
            case (Key.Enter, KeyModifiers.None) when List.IsKeyboardFocusWithin && List.SelectedItem is Entry entry:
                e.Handled = true;
                Press(entry);
                break;
            case (Key.Enter, KeyModifiers.None) when NameBox.IsKeyboardFocusWithin:
            case (Key.Enter, KeyModifiers.Control):
                e.Handled = true;
                Accept();
                break;
            case (Key.Back, KeyModifiers.None) when !typing:
            case (Key.Up, KeyModifiers.Alt):
                e.Handled = true;
                Up();
                break;
            case (Key.H, KeyModifiers.Control):
                e.Handled = true;
                OnHidden(null, e);
                break;
            case (Key.L, KeyModifiers.Control):
                e.Handled = true;
                PathBox.Focus();
                PathBox.SelectAll();
                break;
            case (Key.N, KeyModifiers.Control | KeyModifiers.Shift) when NewFolderButton.IsVisible:
                e.Handled = true;
                await NewFolder();
                break;
        }
    }
}
