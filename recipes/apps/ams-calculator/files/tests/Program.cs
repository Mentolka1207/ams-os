using Ams;
using static Ams.Test;

Check("калькулятор: счёт", () => new (string Text, string Answer)[]
{
    ("0,1+0,2", "0,3"), ("0,3−0,1×3", "0"), ("2+2×2", "6"), ("(2+2)×2", "8"), ("2(3+4", "14"), ("8÷2÷2", "2"), ("10−4−3", "3"),
    ("−5×−2", "10"), ("200+10%", "220"), ("200−10%", "180"), ("50×10%", "5"), ("1÷3", "0,333333333333333"),
    ("123456789×1000000", "123456789000000"), ("1,5e+21×2", "3e+21"), ("5÷0", "Infinity"), ("1÷(5÷0)", "Infinity"),
    ("2+", "NaN"), ("2)", "NaN"), ("1,2,3", "NaN"), ("", "NaN"), (",", "NaN"), (",5+5,", "5,5"), ("1÷1000000", "0,000001"),
    ("1÷10000000", "1e−7"), ("1e−7×2", "2e−7"), ("10000000000×10000000000", "100000000000000000000"),
    ("2−5", "−3"), (new string('(', 100000) + "1", "NaN"), (new string('−', 100000) + "1", "NaN"),
}.All(pair =>
{
    var got = Calculator.Format(Calculator.Evaluate(pair.Text));
    if (got != pair.Answer) Console.WriteLine($"{pair.Text[..Math.Min(40, pair.Text.Length)]} = {got}, а не {pair.Answer}");
    return got == pair.Answer;
}));
Check("калькулятор: кнопки", () => new (string Keys, string Shown)[]
{
    ("7/2", "7÷2"), ("7/2=", "3,5"), ("7/2=1", "1"), ("7/2=+1=", "4,5"), ("1..5", "1,5"), ("1+*2", "1×2"), ("2*-3=", "−6"), ("2*-+3", "2+3"),
    ("*5", "5"), ("-5", "−5"), ("12⌫", "1"), ("7/2=⌫", ""), ("12C", ""), ("(1+2)*3=", "9"), ("я7", "7"), ("=", ""),
}.All(pair =>
{
    var calculator = new Calculator();
    foreach (var key in pair.Keys) calculator.Press(key);
    if (calculator.Expression != pair.Shown) Console.WriteLine($"{pair.Keys}: {calculator.Expression}, а не {pair.Shown}");
    return calculator.Expression == pair.Shown;
}));
Check("калькулятор: ошибки, подсказка и прошлые вычисления", () =>
{
    var calculator = new Calculator();
    calculator.Paste(" 5 / 0 =");
    calculator.Press('=');
    var zero = calculator.Error.StartsWith("На ноль") && calculator.Expression == "5÷0" && calculator.History.Count == 0;
    calculator.Press('C');
    calculator.Paste("1 200,5 * 2");
    var preview = calculator.Preview == "= 2401" && calculator.Error == "";
    calculator.Press('=');
    calculator.Press('=');
    calculator.Press('8');
    calculator.Press('=');
    var history = calculator.History.SequenceEqual([new("1200,5×2", "2401")]);
    calculator.Recall(calculator.History[0]);
    calculator.Press('+');
    return zero && preview && history && calculator.Expression == "2401+" && calculator.Above == "1200,5×2 =";
});
return Finish();
