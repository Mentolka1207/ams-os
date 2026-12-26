namespace Ams;

static class Program
{
    [STAThread]
    static int Main(string[] args) => App.Run("ams-calendar", () => new CalendarWindow(args.FirstOrDefault() ?? ""));
}
