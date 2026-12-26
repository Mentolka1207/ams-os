namespace Ams;

static class Program
{
    [STAThread]
    static int Main(string[] args) => App.Run("ams-calculator", () => new CalculatorWindow());
}
