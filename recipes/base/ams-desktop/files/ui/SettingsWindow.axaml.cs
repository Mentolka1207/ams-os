using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;

namespace Ams;

sealed partial class SettingsWindow : Window
{
    static readonly int[] Minutes = [1, 2, 3, 5, 10, 15, 20, 30, 60, 0];

    readonly ShellConfig config = ShellConfig.User;
    readonly Themes themes = Themes.User;
    List<int> choices = [];
    List<ColorTheme> palettes = [];
    readonly Graphics graphics = Graphics.User;
    List<MenuProgram> programs = [];
    bool loading;
    string pickerFolder = "";

    public SettingsWindow()
    {
        InitializeComponent();
        // Файл могли поправить в редакторе или в файловом менеджере.
        Activated += (_, _) => Reload();
        App.SettingsChanged += Reload;
        Editor.Closed += saved =>
        {
            Editor.IsVisible = false;
            Page.IsVisible = true;
            if (saved != null)
                _ = Save(() => themes.Save(saved));
            UpdateLayout();
            ThemeEdit.Focus();
        };
        Preview.Finished += broken => PreviewText.Text = broken ? "Картинка не читается" : "";
        // Высота по ширине, как у экрана.
        Frame.SizeChanged += (_, e) => { if (e.WidthChanged) Frame.Height = e.NewSize.Width * 9 / 16; };
        AddHandler(KeyDownEvent, OnKey, RoutingStrategies.Tunnel);
        // Иначе Tab начинал бы с кнопок заголовка. Сама кнопка сразу фокус не берёт: Enter из меню программ нажал бы её.
        Opened += (_, _) => Page.Focus();
        GraphicsBox.ItemsSource = new[] { "Авто", "Экономная видеокарта", "Мощная видеокарта" };
        ShowGraphics();
        Reload();
    }

    void Reload()
    {
        loading = true;
        try
        {
            var (wallpaper, minutes) = config.Load();
            BrokenCard.IsVisible = false;
            WallpaperCard.IsEnabled = LockCard.IsEnabled = ThemeCard.IsEnabled = true;
            ResetButton.IsEnabled = wallpaper != "";
            WallpaperText.Text = wallpaper == "" ? "Стандартные обои AMS" : wallpaper;
            if (wallpaper == "")
                PreviewText.Text = "Стандартные обои AMS";
            else if (!File.Exists(wallpaper))
                PreviewText.Text = "Такого файла больше нет";
            else if (Preview.File != wallpaper)
                PreviewText.Text = "";
            Preview.File = File.Exists(wallpaper) ? wallpaper : "";
            // Своё число из файла тоже должно быть в списке, иначе окно показало бы неправду.
            List<int> wanted = Minutes.Contains(minutes) ? [.. Minutes] : [.. Minutes.Append(minutes).OrderBy(value => value == 0 ? int.MaxValue : value)];
            // Прежний список не трогаем: он может быть раскрыт.
            if (!wanted.SequenceEqual(choices))
            {
                choices = wanted;
                LockBox.ItemsSource = choices.Select(value => value == 0 ? "Никогда" : "Через " + Names.Count(value, "минуту", "минуты", "минут")).ToList();
            }
            LockBox.SelectedIndex = choices.IndexOf(minutes);
            GlassSwitch.IsChecked = config.LoadGlass();
            ReloadThemes();
            ReloadGraphics();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidDataException)
        {
            BrokenText.Text = $"Настройки не читаются: {Native.Explain(error)}.\nПоправь файл {config.Path} или удали его.";
            BrokenCard.IsVisible = true;
            WallpaperCard.IsEnabled = LockCard.IsEnabled = ThemeCard.IsEnabled = false;
        }
        finally
        {
            loading = false;
        }
    }

    void ReloadThemes()
    {
        var problems = new List<string>();
        var (current, problem) = themes.Current();
        var found = themes.List(problems);
        // Прежний список не трогаем: он может быть раскрыт.
        if (!found.Select(theme => (theme.Id, theme.Name)).SequenceEqual(palettes.Select(theme => (theme.Id, theme.Name))))
            ThemeBox.ItemsSource = found.Select(theme => theme.Name).ToList();
        palettes = found;
        // Выбранная тема не читается: в поле пусто, иначе оно показало бы неправду.
        ThemeBox.SelectedIndex = problem != null ? -1 : palettes.FindIndex(theme => theme.Id == current.Id);
        if (problem != null)
            problems.Insert(0, "Выбранная тема не читается, пока работает тёмная.");
        ThemeProblem.Text = string.Join("\n", problems);
        ThemeProblem.IsVisible = problems.Count > 0;
        ThemeEdit.IsEnabled = ThemeDelete.IsEnabled = problem == null && themes.IsOwn(current.Id) && ThemeBox.SelectedIndex >= 0;
    }

    /// <summary>Раздел есть, только если видеокарт хотя бы две.</summary>
    async void ShowGraphics()
    {
        var cards = await Task.Run(Graphics.Cards);
        if (cards.Find(card => card.Kind == "power") is not { } power || cards.Find(card => card.Kind == "saving") is not { } saving)
            return;
        GraphicsText.Text = $"Экономная: {saving.Name}\nМощная: {power.Name}, расходует больше заряда";
        GraphicsCard.IsVisible = true;
        Reload();
    }

    void ReloadGraphics()
    {
        if (!GraphicsCard.IsVisible)
            return;
        var found = Programs.List();
        // Прежний список не трогаем: он может быть раскрыт.
        if (!found.Select(program => (program.Id, program.Name)).SequenceEqual(programs.Select(program => (program.Id, program.Name))))
        {
            var chosen = GraphicsProgram.SelectedIndex >= 0 ? programs[GraphicsProgram.SelectedIndex].Id : "";
            programs = found;
            GraphicsProgram.ItemsSource = programs.Select(program => program.Name).ToList();
            GraphicsProgram.SelectedIndex = Math.Max(0, programs.FindIndex(program => program.Id == chosen));
        }
        GraphicsBox.SelectedIndex = GraphicsProgram.SelectedIndex >= 0 ? (int)graphics.Load().GetValueOrDefault(programs[GraphicsProgram.SelectedIndex].Id) : -1;
    }

    void OnGraphicsProgram(object? sender, SelectionChangedEventArgs e)
    {
        if (!loading)
            Reload();
    }

    async void OnGraphics(object? sender, SelectionChangedEventArgs e)
    {
        if (loading || GraphicsBox.SelectedIndex < 0 || GraphicsProgram.SelectedIndex < 0)
            return;
        var choice = (GraphicsChoice)GraphicsBox.SelectedIndex;
        await Save(() => graphics.Set(programs[GraphicsProgram.SelectedIndex].Id, choice));
    }

    async Task Save(Action change)
    {
        try
        {
            change();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidDataException)
        {
            await Overlay.Tell("Настройка не сохранилась", $"{Path.GetDirectoryName(config.Path)}: {Native.Explain(error)}");
        }
        Reload();
    }

    async void OnLock(object? sender, SelectionChangedEventArgs e)
    {
        if (!loading && LockBox.SelectedIndex >= 0)
        {
            var minutes = choices[LockBox.SelectedIndex];
            await Save(() => config.SetLockAfterMinutes(minutes));
        }
    }

    async void OnReset(object? sender, RoutedEventArgs e) => await Save(() => config.SetWallpaper(""));

    // Тема

    async void OnTheme(object? sender, SelectionChangedEventArgs e)
    {
        if (!loading && ThemeBox.SelectedIndex >= 0)
        {
            var id = palettes[ThemeBox.SelectedIndex].Id;
            await Save(() => config.SetTheme(id));
        }
    }

    async void OnGlass(object? sender, RoutedEventArgs e)
    {
        if (!loading)
        {
            var glass = GlassSwitch.IsChecked == true;
            await Save(() => config.SetGlass(glass));
        }
    }

    async void OnThemeCopy(object? sender, RoutedEventArgs e)
    {
        var from = themes.Current().Theme;
        var answer = await Overlay.Ask("Своя тема", $"За основу возьму тему «{from.Name}». Как назвать новую?", ["Создать", "Отмена"], "Моя тема",
            problem: name => string.IsNullOrWhiteSpace(name) ? "Нужно имя"
                : palettes.Any(theme => theme.Name == name.Trim()) ? "Тема с таким именем уже есть" : null);
        if (answer.Button != 0)
            return;
        ColorTheme? made = null;
        await Save(() =>
        {
            made = themes.Copy(from, answer.Text.Trim());
            config.SetTheme(made.Id);
        });
        if (made != null)
            Edit(made);
    }

    void OnThemeEdit(object? sender, RoutedEventArgs e)
    {
        if (ThemeBox.SelectedIndex >= 0)
            Edit(palettes[ThemeBox.SelectedIndex]);
    }

    void Edit(ColorTheme theme)
    {
        Page.IsVisible = false;
        Editor.IsVisible = true;
        Editor.Open(theme);
    }

    async void OnThemeDelete(object? sender, RoutedEventArgs e)
    {
        if (ThemeBox.SelectedIndex < 0)
            return;
        var theme = palettes[ThemeBox.SelectedIndex];
        var answer = await Overlay.Ask($"Удалить тему «{theme.Name}»?", "Вернуть её будет нельзя. Вместо неё включится тёмная.", ["Удалить", "Отмена"], danger: true);
        if (answer.Button == 0)
            await Save(() => themes.Delete(theme.Id));
    }

    // Выбор картинки

    void OnChoose(object? sender, RoutedEventArgs e)
    {
        Page.IsVisible = false;
        Picker.IsVisible = true;
        var current = Preview.File;
        OpenPicker(current != "" ? Path.GetDirectoryName(current)! : Places.Pictures ?? Places.Home, current);
    }

    async void OpenPicker(string folder, string select = "")
    {
        pickerFolder = folder;
        PickerPath.Text = folder;
        PickerUp.IsEnabled = folder != "/";
        PickerDone.IsEnabled = false;
        PickerList.ItemsSource = null;
        PickerEmpty.Text = "";
        List<Entry> found = [];
        try
        {
            found = await Task.Run(() => new DirectoryInfo(folder).EnumerateFileSystemInfos()
                .Where(info => !info.Name.StartsWith('.'))
                .Select(info => Entry.From(info, false))
                .Where(entry => entry.IsFolder || Pictures.CanBeWallpaper(entry.Name))
                .OrderByDescending(entry => entry.IsFolder).ThenBy(entry => entry.Name, Comparer<string>.Create(Names.Compare)).ToList());
            if (found.Count == 0)
                PickerEmpty.Text = "Картинок здесь нет.\nПодходят PNG, JPEG и BMP.";
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            PickerEmpty.Text = "Не открыть папку: " + Native.Explain(error);
        }
        if (folder != pickerFolder)
            return;
        PickerList.ItemsSource = found;
        PickerList.SelectedItem = found.FirstOrDefault(entry => entry.Path == select) ?? found.FirstOrDefault();
        UpdateLayout();
        if (PickerList.SelectedItem is { } item && PickerList.ContainerFromItem(item) is { } row)
            row.Focus();
        else
            PickerList.Focus();
    }

    void ClosePicker()
    {
        Picker.IsVisible = false;
        PickerList.ItemsSource = null;
        Page.IsVisible = true;
        UpdateLayout();
        Page.Focus();
    }

    async void Take()
    {
        if (PickerList.SelectedItem is not Entry entry)
            return;
        if (entry.IsFolder)
        {
            OpenPicker(entry.Path);
            return;
        }
        if (await Task.Run(() => Pictures.Load(entry.Path, 64)) is not { } picture)
        {
            await Overlay.Tell("Картинка не читается", $"«{entry.Name}» повреждена или это не картинка.");
            return;
        }
        picture.Picture.Dispose();
        ClosePicker();
        await Save(() => config.SetWallpaper(entry.Path));
    }

    void PickerParent()
    {
        if (Path.GetDirectoryName(pickerFolder) is { } parent)
            OpenPicker(parent, pickerFolder);
    }

    void OnKey(object? sender, KeyEventArgs e)
    {
        if (!Picker.IsVisible || Overlay.IsVisible || e.KeyModifiers != KeyModifiers.None)
            return;
        switch (e.Key)
        {
            case Key.Escape: ClosePicker(); break;
            case Key.Back: PickerParent(); break;
            case Key.Enter when PickerList.IsKeyboardFocusWithin: Take(); break;
            default: return;
        }
        e.Handled = true;
    }

    void OnPickerClose(object? sender, RoutedEventArgs e) => ClosePicker();
    void OnPickerUp(object? sender, RoutedEventArgs e) => PickerParent();
    void OnPickerDone(object? sender, RoutedEventArgs e) => Take();
    void OnPickerSelection(object? sender, SelectionChangedEventArgs e)
    {
        PickerDone.IsEnabled = PickerList.SelectedItem is Entry;
        PickerDone.Content = PickerList.SelectedItem is Entry { IsFolder: true } ? "Открыть папку" : "Сделать обоями";
    }

    void OnPickerDoubleTapped(object? sender, TappedEventArgs e)
    {
        if ((e.Source as Visual)?.DataContext is Entry)
            Take();
    }
}
