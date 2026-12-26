namespace Ams;

enum Choice { Replace, Skip, KeepBoth }

/// <summary>Имя занято. Merge: обе стороны папки, их содержимое можно объединить.</summary>
sealed record Conflict(string Source, string Target, bool Merge);

/// <summary>
/// Копирование и перенос. Файл сначала пишется под временным именем, поэтому отмена или ошибка не оставляют
/// половину файла и не портят прежний. При переносе исходник удаляется, только когда копия готова.
/// </summary>
sealed class Transfer(bool move, IReadOnlyList<string> sources, string folder, Func<Conflict, Choice> ask, CancellationToken stop)
{
    public List<string> Errors { get; } = [];
    public List<string> Created { get; } = [];
    public string Current { get; private set; } = "";
    public long Total { get; private set; }
    public long Done => Interlocked.Read(ref done);
    long done;

    public void Run()
    {
        var real = Native.RealPath(folder);
        foreach (var source in sources)
            Try(source, () => { Total += Measure(source); return true; });
        Errors.Clear();
        foreach (var source in sources)
            Try(source, () => Start(source, real));
    }

    bool Start(string source, string realFolder)
    {
        var status = Native.Stat(source);
        if (status.Kind == Native.Kind.Missing)
            throw Native.Failure(2);
        var parent = Native.RealPath(Path.GetDirectoryName(source) ?? "/");
        var realSource = Path.Combine(parent, Path.GetFileName(source));
        if (status.Kind == Native.Kind.Folder && (realFolder + "/").StartsWith(realSource + "/", StringComparison.Ordinal))
            throw new IOException("папку нельзя поместить в неё саму");
        var target = Path.Combine(folder, Path.GetFileName(source));
        if (parent == realFolder)
        {
            if (move)
                return true;
            target = Names.Free(target);
        }
        return Place(source, target, top: true);
    }

    bool Try(string source, Func<bool> action)
    {
        try
        {
            return action();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            Errors.Add($"{Path.GetFileName(source)}: {Native.Explain(error)}");
            return false;
        }
    }

    long Measure(string path)
    {
        stop.ThrowIfCancellationRequested();
        return Native.Stat(path).Kind switch
        {
            Native.Kind.File => new FileInfo(path).Length,
            Native.Kind.Folder => Directory.EnumerateFileSystemEntries(path).Sum(Measure),
            _ => 0,
        };
    }

    /// <summary>true, если источник перенесён целиком: только тогда папку-исходник можно удалить.</summary>
    bool Place(string source, string target, bool top = false)
    {
        stop.ThrowIfCancellationRequested();
        Current = Path.GetFileName(source);
        var from = Native.Stat(source).Kind;
        var to = Native.Stat(target).Kind;
        bool replace = false, merge = false;
        if (to != Native.Kind.Missing)
        {
            var folders = from == Native.Kind.Folder && to == Native.Kind.Folder;
            switch (ask(new(source, target, folders)))
            {
                case Choice.Skip:
                    return false;
                case Choice.KeepBoth:
                    target = Names.Free(target);
                    break;
                case Choice.Replace when folders:
                    merge = true;
                    break;
                case Choice.Replace when from == Native.Kind.Folder || to == Native.Kind.Folder:
                    throw new IOException("папка и файл не заменяют друг друга");
                default:
                    replace = true;
                    break;
            }
        }
        if (move && !merge)
        {
            var size = from == Native.Kind.File ? new FileInfo(source).Length : 0;
            var error = Native.Rename(source, target, replace);
            if (error == 0)
            {
                Interlocked.Add(ref done, size);
                if (top)
                    Created.Add(target);
                return true;
            }
            if (error != Native.OtherDevice)
                throw Native.Failure(error);
        }
        var whole = from switch
        {
            Native.Kind.Folder => CopyFolder(source, target, merge),
            Native.Kind.Link => CopyLink(source, target, replace),
            Native.Kind.File => CopyFile(source, target, replace),
            _ => throw new IOException("это не обычный файл"),
        };
        if (top)
            Created.Add(target);
        if (move && whole)
        {
            if (from == Native.Kind.Folder)
                Directory.Delete(source);
            else
                File.Delete(source);
        }
        return whole;
    }

    bool CopyFolder(string source, string target, bool merge)
    {
        var whole = true;
        if (!merge)
            Directory.CreateDirectory(target);
        foreach (var child in Directory.GetFileSystemEntries(source))
            whole &= Try(child, () => Place(child, Path.Combine(target, Path.GetFileName(child))));
        if (!merge)
        {
            // В конце: папка без права записи не приняла бы свои же файлы.
            Directory.SetLastWriteTimeUtc(target, Directory.GetLastWriteTimeUtc(source));
            File.SetUnixFileMode(target, File.GetUnixFileMode(source));
        }
        return whole;
    }

    static string Temporary(string target) => Path.Combine(Path.GetDirectoryName(target)!, $".ams-{Guid.NewGuid():N}");

    static bool Finish(string temporary, string target, bool replace)
    {
        var error = Native.Rename(temporary, target, replace);
        if (error != 0)
            throw Native.Failure(error);
        return true;
    }

    static bool CopyLink(string source, string target, bool replace)
    {
        var temporary = Temporary(target);
        File.CreateSymbolicLink(temporary, new FileInfo(source).LinkTarget!);
        try
        {
            return Finish(temporary, target, replace);
        }
        catch
        {
            File.Delete(temporary);
            throw;
        }
    }

    bool CopyFile(string source, string target, bool replace)
    {
        var temporary = Temporary(target);
        try
        {
            using (var input = new FileStream(source, FileMode.Open, FileAccess.Read, FileShare.ReadWrite, 0))
            using (var output = new FileStream(temporary, new FileStreamOptions
            {
                Mode = FileMode.CreateNew,
                Access = FileAccess.Write,
                BufferSize = 0,
                // Пока копия не готова, её видит только владелец.
                UnixCreateMode = UnixFileMode.UserRead | UnixFileMode.UserWrite,
            }))
            {
                if (Native.Clone(input.SafeFileHandle, output.SafeFileHandle))
                    Interlocked.Add(ref done, input.Length);
                else
                    CopyData(input, output);
            }
            File.SetLastWriteTimeUtc(temporary, File.GetLastWriteTimeUtc(source));
            File.SetUnixFileMode(temporary, File.GetUnixFileMode(source));
            return Finish(temporary, target, replace);
        }
        catch
        {
            File.Delete(temporary);
            throw;
        }
    }

    void CopyData(FileStream input, FileStream output)
    {
        var buffer = new byte[1 << 20];
        int count;
        while ((count = input.Read(buffer)) > 0)
        {
            stop.ThrowIfCancellationRequested();
            output.Write(buffer, 0, count);
            Interlocked.Add(ref done, count);
        }
    }
}
