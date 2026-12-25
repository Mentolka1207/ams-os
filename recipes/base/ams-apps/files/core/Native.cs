using System.Buffers.Binary;
using System.ComponentModel;
using System.Runtime.InteropServices;

[assembly: System.Runtime.Versioning.SupportedOSPlatform("linux")]

namespace Ams;

/// <summary>Вызовы Linux, которых нет в .NET: переименование без затирания, тип файла и его раздел.</summary>
static partial class Native
{
    const string C = "libc.so.6";
    const int CurrentFolder = -100, NoFollow = 0x100, NoReplace = 1;
    public const int Exists = 17, OtherDevice = 18;

    [LibraryImport(C, SetLastError = true, StringMarshalling = StringMarshalling.Utf8)]
    private static partial int renameat2(int fromFolder, string from, int toFolder, string to, uint flags);

    [LibraryImport(C, SetLastError = true, StringMarshalling = StringMarshalling.Utf8)]
    private static partial int statx(int folder, string path, int flags, uint mask, Span<byte> buffer);

    [LibraryImport(C, SetLastError = true, StringMarshalling = StringMarshalling.Utf8)]
    private static partial nint realpath(string path, nint buffer);

    [LibraryImport(C)]
    private static partial void free(nint memory);

    [LibraryImport(C)]
    private static partial int ioctl(SafeHandle file, nuint request, nint other);

    [LibraryImport(C)]
    public static partial uint geteuid();

    [LibraryImport(C)]
    private static partial int kill(int process, int signal);

    /// <summary>Сигнал своим процессам с таким именем. Кто его ещё не ждёт, того сигнал завершил бы: такие пропускаем.</summary>
    public static void Signal(string name, int signal)
    {
        foreach (var folder in Directory.GetDirectories("/proc"))
        {
            if (!int.TryParse(System.IO.Path.GetFileName(folder), out var process))
                continue;
            try
            {
                var status = File.ReadAllLines(folder + "/status").Select(line => line.Split(':', 2)).ToDictionary(pair => pair[0], pair => pair[1].Trim());
                var waited = Convert.ToUInt64(status["SigCgt"], 16) | Convert.ToUInt64(status["SigBlk"], 16);
                if (status["Name"] == name && status["Uid"].StartsWith(geteuid() + "\t") && (waited >> signal - 1 & 1) == 1)
                    kill(process, signal);
            }
            // Процесс уже закончился.
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or KeyNotFoundException or IndexOutOfRangeException) { }
        }
    }

    /// <summary>0 или номер ошибки. Без replace существующий файл не затирается.</summary>
    public static int Rename(string from, string to, bool replace = false) =>
        renameat2(CurrentFolder, from, CurrentFolder, to, replace ? 0u : NoReplace) == 0 ? 0 : Marshal.GetLastPInvokeError();

    /// <summary>Мгновенная копия на Btrfs: оба файла делят одни и те же данные.</summary>
    public static bool Clone(SafeHandle from, SafeHandle to) => ioctl(to, 0x40049409, from.DangerousGetHandle()) == 0;

    public enum Kind { Missing, File, Folder, Link, Special }

    public readonly record struct Status(Kind Kind, ulong Device);

    /// <summary>Сам файл, а не то, на что указывает ссылка.</summary>
    public static Status Stat(string path)
    {
        Span<byte> data = stackalloc byte[256];
        if (statx(CurrentFolder, path, NoFollow, 0x7ff, data) != 0)
        {
            var error = Marshal.GetLastPInvokeError();
            return error is 2 or 20 ? default : throw Failure(error);
        }
        var kind = (BinaryPrimitives.ReadUInt16LittleEndian(data[28..]) & 0xf000) switch
        {
            0x8000 => Kind.File,
            0x4000 => Kind.Folder,
            0xa000 => Kind.Link,
            _ => Kind.Special,
        };
        return new(kind, BinaryPrimitives.ReadUInt64LittleEndian(data[136..]));
    }

    public static string RealPath(string path)
    {
        var result = realpath(path, 0);
        if (result == 0)
            throw Failure(Marshal.GetLastPInvokeError());
        try { return Marshal.PtrToStringUTF8(result)!; }
        finally { free(result); }
    }

    public static IOException Failure(int error) => new(new Win32Exception(error).Message, error);

    /// <summary>Причина ошибки по-русски.</summary>
    public static string Explain(Exception error) => error switch
    {
        UnauthorizedAccessException => "нет прав",
        FileNotFoundException or DirectoryNotFoundException => "файл не найден",
        IOException => error.HResult switch
        {
            1 or 13 => "нет прав",
            2 => "файл не найден",
            16 => "занято системой",
            17 => "такое имя уже есть",
            28 => "на диске нет места",
            30 => "диск только для чтения",
            36 => "слишком длинное имя",
            39 => "папка не пуста",
            122 => "исчерпана квота",
            _ => error.Message,
        },
        _ => error.Message,
    };
}
