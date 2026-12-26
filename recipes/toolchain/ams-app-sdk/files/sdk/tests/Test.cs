namespace Ams;

/// <summary>Проверки программ. Запускаются при каждой сборке пакета, в систему не попадают.</summary>
static class Test
{
    static int failed;

    /// <summary>Временная папка, она же домашняя: настройки того, кто собирает, проверки не трогают.</summary>
    public static string Root { get; } = Directory.CreateTempSubdirectory("ams-tests-").FullName;

    static Test()
    {
        Environment.SetEnvironmentVariable("HOME", Root);
        Environment.SetEnvironmentVariable("XDG_DATA_HOME", null);
        Environment.SetEnvironmentVariable("XDG_CONFIG_HOME", null);
    }

    public static string At(params string[] parts) => Path.Combine([Root, .. parts]);

    public static string Write(string path, string text = "текст")
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, text);
        return path;
    }

    public static void Check(string name, Func<bool> test)
    {
        bool ok;
        try { ok = test(); }
        catch (Exception error) { ok = false; Console.WriteLine(error); }
        Console.WriteLine($"{(ok ? "ok" : "ОШИБКА")}: {name}");
        if (!ok) failed++;
    }

    public static int Finish()
    {
        Directory.Delete(Root, recursive: true);
        Console.WriteLine(failed == 0 ? "Все проверки прошли" : $"Ошибок: {failed}");
        return failed == 0 ? 0 : 1;
    }
}
