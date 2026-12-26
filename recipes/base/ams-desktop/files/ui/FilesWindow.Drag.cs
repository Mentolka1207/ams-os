using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Platform.Storage;
using Avalonia.VisualTree;

namespace Ams;

/// <summary>
/// Перетаскивание файлов мышью: в папку из списка, в место слева и в другое окно.
/// На том же диске файлы переносятся, на другой копируются. Ctrl всегда копирует, Shift всегда переносит.
/// </summary>
sealed partial class FilesWindow
{
    /// <summary>Пути через конец строки, записанные как в адресах: так в имени может быть что угодно.</summary>
    static readonly DataFormat<string> Dragged = DataFormat.CreateStringApplicationFormat("ams-files");

    sealed record Target(string Folder, string Name, Control Mark);

    PointerPressedEventArgs? press;
    Entry? pressed;
    bool collapse;
    string[] incoming = [];
    Target? target;

    void SetUpDragging()
    {
        // Раньше списка: нажатие на одну из выделенных строк сняло бы выделение с остальных.
        List.AddHandler(PointerPressedEvent, OnDragPress, RoutingStrategies.Tunnel);
        List.AddHandler(PointerMovedEvent, OnDragMove, RoutingStrategies.Tunnel);
        List.AddHandler(PointerReleasedEvent, OnDragRelease, RoutingStrategies.Tunnel);
        DragDrop.SetAllowDrop(this, true);
        DragDrop.AddDragEnterHandler(this, (_, e) => { incoming = Incoming(e.DataTransfer); OnDragOver(e); });
        DragDrop.AddDragOverHandler(this, (_, e) => OnDragOver(e));
        DragDrop.AddDragLeaveHandler(this, (_, _) => Aim(null));
        DragDrop.AddDropHandler(this, (_, e) => OnDrop(e));
    }

    void OnDragPress(object? sender, PointerPressedEventArgs e)
    {
        press = null;
        collapse = false;
        if (InTrash || !e.GetCurrentPoint(List).Properties.IsLeftButtonPressed || (e.Source as Visual)?.DataContext is not Entry entry)
            return;
        press = e;
        pressed = entry;
        if (e.KeyModifiers == KeyModifiers.None && List.SelectedItems!.Count > 1 && List.SelectedItems.Contains(entry))
        {
            collapse = e.ClickCount == 1;
            e.Handled = true;
        }
    }

    void OnDragRelease(object? sender, PointerReleasedEventArgs e)
    {
        // Перетаскивания не было, это обычный щелчок по выделенной строке.
        if (press != null && collapse)
        {
            List.SelectedItem = pressed;
            FocusList();
        }
        press = null;
    }

    async void OnDragMove(object? sender, PointerEventArgs e)
    {
        if (press is not { } start || pressed is not { } entry)
            return;
        var way = e.GetPosition(List) - start.GetPosition(List);
        if (Math.Abs(way.X) < 6 && Math.Abs(way.Y) < 6)
            return;
        press = null;
        // С Ctrl нажатие могло снять выделение с самой строки, но тянут всё равно её.
        var paths = Selected.Select(item => item.Path).ToList();
        if (!paths.Contains(entry.Path))
            paths = [entry.Path];
        var item = new DataTransferItem();
        item.Set(Dragged, string.Join('\n', paths.Select(Uri.EscapeDataString)));
        // Другие программы, например терминал, получат пути текстом.
        item.SetText(string.Join('\n', paths));
        var data = new DataTransfer();
        data.Add(item);
        await DragDrop.DoDragDropAsync(start, data, DragDropEffects.Copy | DragDropEffects.Move);
        Aim(null);
    }

    static string[] Incoming(IDataTransfer data) => data.TryGetValue(Dragged) is { Length: > 0 } text
        ? text.Split('\n').Select(Uri.UnescapeDataString).ToArray()
        : data.TryGetFiles()?.Select(file => file.TryGetLocalPath()).OfType<string>().ToArray() ?? [];

    /// <summary>Куда попадут файлы, если отпустить их здесь.</summary>
    Target? Find(DragEventArgs e)
    {
        if (Overlay.IsVisible || work != null || incoming.Length == 0 || e.Source is not Visual over)
            return null;
        var row = over.FindAncestorOfType<ListBoxItem>(includeSelf: true);
        Target? found = row?.DataContext switch
        {
            Place place => new(place.Path, place.Name, row),
            Entry { IsFolder: true } entry when !InTrash => new(entry.Path, entry.Name, row),
            _ when List.IsVisualAncestorOf(over) || over == List => new(folder, Title!, List),
            _ => null,
        };
        // На себя и в свою же папку тащить незачем. Копию рядом делают Ctrl+C и Ctrl+V.
        return found == null || incoming.Any(path => path == found.Folder || found.Folder.StartsWith(path + "/", StringComparison.Ordinal))
            || incoming.All(path => Path.GetDirectoryName(path) == found.Folder) ? null : found;
    }

    bool Moves(string to, KeyModifiers keys)
    {
        if (keys.HasFlag(KeyModifiers.Control))
            return false;
        if (keys.HasFlag(KeyModifiers.Shift))
            return true;
        try
        {
            var disk = Native.Stat(Native.RealPath(to)).Device;
            return incoming.All(path => Native.Stat(path).Device == disk);
        }
        catch (IOException)
        {
            return false;
        }
    }

    void OnDragOver(DragEventArgs e)
    {
        e.Handled = true;
        Aim(Find(e));
        e.DragEffects = DragDropEffects.None;
        if (target != null)
        {
            var trash = target.Folder == TrashPlace;
            var move = trash || Moves(target.Folder, e.KeyModifiers);
            e.DragEffects = move ? DragDropEffects.Move : DragDropEffects.Copy;
            StatusText.Text = trash ? "Убрать в корзину" : (move ? "Перенести в «" : "Скопировать в «") + target.Name + "»";
        }
        // Длинный список прокручивается у края.
        if (List.Scroll is { } scroll && List.IsVisualAncestorOf(e.Source as Visual ?? this))
        {
            var y = e.GetPosition(List).Y;
            var step = y < 24 ? -20 : y > List.Bounds.Height - 24 ? 20 : 0;
            if (step != 0)
                scroll.Offset = scroll.Offset.WithY(Math.Clamp(scroll.Offset.Y + step, 0, Math.Max(0, scroll.Extent.Height - scroll.Viewport.Height)));
        }
    }

    void Aim(Target? next)
    {
        if (target?.Mark != next?.Mark)
        {
            target?.Mark.Classes.Set("drop", false);
            next?.Mark.Classes.Set("drop", true);
        }
        var before = target;
        target = next;
        if (before != null && next == null)
            ShowStatus();
    }

    async void OnDrop(DragEventArgs e)
    {
        OnDragOver(e);
        var (to, paths, move) = (target?.Folder, incoming, e.DragEffects == DragDropEffects.Move);
        Aim(null);
        if (to == TrashPlace)
            await Each("В корзину попало не всё", paths, path => Path.GetFileName(path), Trash.Put);
        else if (to != null)
            await Bring(move, paths, to);
    }
}
