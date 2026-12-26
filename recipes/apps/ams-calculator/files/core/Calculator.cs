using System.Globalization;
using System.Text.RegularExpressions;

namespace Ams;

/// <summary>Калькулятор: строка с выражением и его значение. Дробная часть отделяется запятой, точка тоже подходит.</summary>
sealed partial class Calculator
{
    /// <summary>Посчитанное: выражение и ответ.</summary>
    public sealed record Entry(string Expression, string Answer);

    const int Remembered = 50;
    // Глубже скобок в выражениях не бывает, а рекурсия не должна закончить стек.
    const int Deepest = 200;

    public string Expression { get; private set; } = "";
    /// <summary>Последнее посчитанное выражение, видно над ответом.</summary>
    public string Above { get; private set; } = "";
    public string Error { get; private set; } = "";
    /// <summary>Прошлые вычисления, новые в начале.</summary>
    public List<Entry> History { get; } = [];

    /// <summary>На экране ответ: цифра начнёт новое выражение, знак продолжит с ответом.</summary>
    bool finished;

    public string Preview
    {
        get
        {
            var value = finished || Expression.AsSpan().IndexOfAny("+−×÷%(") < 0 ? double.NaN : Evaluate(Expression);
            return double.IsFinite(value) ? "= " + Format(value) : "";
        }
    }

    public void Press(char key)
    {
        key = key switch { '-' => '−', '*' => '×', '/' => '÷', '.' => ',', _ => key };
        if (!"0123456789,(+−×÷)%=C⌫".Contains(key))
            return;
        Error = "";
        switch (key)
        {
            case '=':
                Finish();
                return;
            case 'C':
                Expression = Above = "";
                break;
            case '⌫':
                Expression = finished || Expression == "" ? "" : Expression[..^1];
                break;
            case '+' or '−' or '×' or '÷':
                // Новый знак заменяет прежний, но минус после × и ÷ означает отрицательное число.
                if (!(key == '−' && Expression.EndsWith('×') || key == '−' && Expression.EndsWith('÷')))
                    Expression = Expression.TrimEnd('+', '−', '×', '÷');
                if (key == '−' || Expression != "" && (char.IsAsciiDigit(Expression[^1]) || ",)%".Contains(Expression[^1])))
                    Expression += key;
                break;
            case ')' or '%':
                Expression += key;
                break;
            default:
                if (finished)
                    Expression = "";
                // Вторая запятая в числе ничего не значит.
                if (key != ',' || !Expression.TrimEnd("0123456789".ToCharArray()).EndsWith(','))
                    Expression += key;
                break;
        }
        finished = false;
    }

    /// <summary>Вставленный текст: берётся только то, что можно набрать.</summary>
    public void Paste(string text)
    {
        foreach (var key in text.Trim().TrimEnd('=').Take(500))
            if ("0123456789.,+-−*×/÷%()".Contains(key))
                Press(key);
    }

    /// <summary>Прошлый ответ на экране, с ним можно считать дальше.</summary>
    public void Recall(Entry entry)
    {
        (Expression, Above, Error, finished) = (entry.Answer, entry.Expression + " =", "", true);
    }

    void Finish()
    {
        if (Expression == "" || finished)
            return;
        var value = Evaluate(Expression);
        if (!double.IsFinite(value))
        {
            Error = double.IsNaN(value) ? "Выражение не закончено" : "На ноль делить нельзя";
            return;
        }
        var entry = new Entry(Expression, Format(value));
        // Одно число само по себе не вычисление.
        if (entry.Expression != entry.Answer)
        {
            History.Insert(0, entry);
            if (History.Count > Remembered)
                History.RemoveAt(Remembered);
        }
        Recall(entry);
    }

    /// <summary>
    /// Число double хранит 15 верных цифр, остальное шум: без округления 0,1 + 0,2 дало бы 0,30000000000000004.
    /// От 1e+21 и меньше 0,000001 число пишется со степенью.
    /// </summary>
    public static string Format(double value)
    {
        if (!double.IsFinite(value))
            return double.IsNaN(value) ? "NaN" : value > 0 ? "Infinity" : "−Infinity";
        var text = Math.Abs(value).ToString("E14", CultureInfo.InvariantCulture);
        var at = text.IndexOf('E');
        var digits = text[..at].Replace(".", "").TrimEnd('0');
        if (digits == "")
            return "0";
        var point = int.Parse(text[(at + 1)..], CultureInfo.InvariantCulture) + 1;
        var number = point switch
        {
            > 21 or <= -6 => (digits.Length > 1 ? digits[..1] + "," + digits[1..] : digits) + "e" + (point > 0 ? "+" : "−") + Math.Abs(point - 1),
            <= 0 => "0," + new string('0', -point) + digits,
            _ when digits.Length <= point => digits.PadRight(point, '0'),
            _ => digits[..point] + "," + digits[point..],
        };
        return value < 0 ? "−" + number : number;
    }

    [GeneratedRegex(@"([0-9]+(,[0-9]*)?|,[0-9]+)(e[+−][0-9]+)?|\S")]
    private static partial Regex Tokens();

    /// <summary>NaN, если выражение неверное, и бесконечность при делении на ноль.</summary>
    public static double Evaluate(string text)
    {
        var tokens = Tokens().Matches(text).Select(match => match.Value).ToArray();
        int at = 0, depth = 0;
        var byZero = false;
        var result = Sum();
        return at < tokens.Length ? double.NaN : byZero ? double.PositiveInfinity : result;

        string Token() => at < tokens.Length ? tokens[at] : "";

        double Sum()
        {
            var left = Product().Value;
            while (Token() is "+" or "−")
            {
                var sign = tokens[at++] == "+" ? 1 : -1;
                var right = Product();
                // 200 + 10% это 220, как на обычном калькуляторе.
                var total = left + sign * (right.Percent ? left * right.Value : right.Value);
                // Разность почти равных чисел: остаток меньше точности double это ноль.
                left = Math.Abs(total) < 1e-15 * Math.Abs(left) ? 0 : total;
            }
            return left;
        }

        (double Value, bool Percent) Product()
        {
            var (value, percent) = Factor();
            for (;;)
            {
                var sign = Token();
                if (sign is "×" or "÷")
                    at++;
                else if (sign != "(")
                    return (value, percent);
                var next = Factor().Value;
                byZero |= sign == "÷" && next == 0;
                value = sign == "÷" ? value / next : value * next;
                percent = false;
            }
        }

        (double Value, bool Percent) Factor()
        {
            if (++depth > Deepest)
            {
                at = tokens.Length;
                depth--;
                return (double.NaN, false);
            }
            var value = double.NaN;
            var percent = false;
            var token = Token();
            at++;
            if (token == "−")
            {
                var inner = Factor();
                depth--;
                return (-inner.Value, inner.Percent);
            }
            if (token == "(")
            {
                value = Sum();
                // Последние скобки можно не закрывать.
                if (at < tokens.Length && tokens[at++] != ")")
                    value = double.NaN;
            }
            else if (token != "" && (char.IsAsciiDigit(token[0]) || token.Length > 1 && token[0] == ','))
            {
                value = double.Parse(token.Replace(',', '.').Replace('−', '-'), NumberStyles.Float, CultureInfo.InvariantCulture);
            }
            for (; Token() == "%"; at++)
            {
                value /= 100;
                percent = true;
            }
            depth--;
            return (value, percent);
        }
    }
}
