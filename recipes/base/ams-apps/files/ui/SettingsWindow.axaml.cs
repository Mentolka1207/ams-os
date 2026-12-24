using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;

namespace Ams;

sealed partial class SettingsWindow : Window
{
    static readonly int[] Minutes = [1, 2, 3, 5, 10, 15, 20, 30, 60, 0];

    readonly ShellConfig config = ShellConfig.User;
    List<int> choices = [];
    bool loading;
    string pickerFolder = "";

    public SettingsWindow()
    {
        InitializeComponent();
        // Файл могли поправить в редакторе или в файловом менеджере.
        Activated += (_, _) => Reload();
        Preview.Finished += broken => PreviewText.Text = broken ? "Картинка не читается" : "";
        // Высота по ширине, как у экрана.
        Frame.SizeChanged += (_, e) => { if (e.WidthChanged) Frame.Height = e.NewSize.Width * 9 / 16; };
        AddHandler(KeyDownEvent, OnKey, RoutingStrategies.Tunnel);
        // Иначе Tab начинал бы с кнопок заголовка. Сама кнопка сразу фокус не берёт: Enter из меню программ нажал бы её.
        Opened += (_, _) => Page.Focus();
        Reload();
    }

    void Reload()
    {
        loading = true;
        try
        {
            var (wallpaper, minutes) = config.Load();
            BrokenCard.IsVisible = false;
            WallpaperCard.IsEnabled = LockCard.IsEnabled = true;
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
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidDataException)
        {
            BrokenText.Text = $"Настройки не читаются: {Native.Explain(error)}.\nПоправь файл {config.Path} или удали его.";
            BrokenCard.IsVisible = true;
            WallpaperCard.IsEnabled = LockCard.IsEnabled = false;
        }
        finally
        {
            loading = false;
        }
    }

    async Task Save(Action change)
    {
        try
        {
            change();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidDataException)
        {
            await Overlay.Tell("Настройка не сохранилась", $"{config.Path}: {Native.Explain(error)}");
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
