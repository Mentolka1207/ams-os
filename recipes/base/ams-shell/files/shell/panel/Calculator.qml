pragma Singleton
import QtQuick
import Quickshell

// Калькулятор: строка с выражением и его значение. Дробная часть отделяется запятой, точка тоже подходит.
Singleton {
    id: root
    property bool visible: false
    property string expression: ""
    // Последнее посчитанное выражение, видно над ответом.
    property string history: ""
    property string error: ""
    // На экране ответ: цифра начнёт новое выражение, знак продолжит с ответом.
    property bool finished: false
    readonly property string preview: {
        const value = finished || !/[+−×÷%(]/.test(expression) ? NaN : evaluate(expression);
        return isFinite(value) ? "= " + format(value) : "";
    }

    readonly property var signs: ({ "-": "−", "*": "×", "/": "÷", ".": "," })

    function press(key) {
        key = signs[key] ?? key;
        error = "";
        if (key === "=")
            return finish();
        if (key === "C") {
            expression = history = "";
        } else if (key === "⌫") {
            expression = finished ? "" : expression.slice(0, -1);
        } else if ("0123456789,(".includes(key)) {
            if (finished)
                expression = "";
            // Вторая запятая в числе ничего не значит.
            if (key !== "," || !/,\d*$/.test(expression))
                expression += key;
        } else if ("+−×÷".includes(key)) {
            // Новый знак заменяет прежний, но минус после × и ÷ означает отрицательное число.
            if (!(key === "−" && /[×÷]$/.test(expression)))
                expression = expression.replace(/[+−×÷]+$/, "");
            if (key === "−" || /[\d,)%]$/.test(expression))
                expression += key;
        } else if (")%".includes(key)) {
            expression += key;
        } else {
            return;
        }
        finished = false;
    }

    function finish() {
        if (!expression || finished)
            return;
        const value = evaluate(expression);
        if (isFinite(value)) {
            history = expression + " =";
            expression = format(value);
            finished = true;
        } else {
            error = isNaN(value) ? "Выражение не закончено" : "На ноль делить нельзя";
        }
    }

    // Число double хранит 15 верных цифр, остальное шум: без округления 0,1 + 0,2 дало бы 0,30000000000000004.
    function format(value) {
        return String(Number(value.toPrecision(15))).replace(".", ",").replace(/-/g, "−");
    }

    // Возвращает NaN, если выражение неверное, и бесконечность при делении на ноль.
    function evaluate(text) {
        const tokens = text.match(/(\d+(,\d*)?|,\d+)(e[+−]\d+)?|\S/g) ?? [];
        let at = 0;
        let byZero = false;

        function sum() {
            let left = product().value;
            while (tokens[at] === "+" || tokens[at] === "−") {
                const sign = tokens[at++] === "+" ? 1 : -1;
                const right = product();
                // 200 + 10% это 220, как на обычном калькуляторе.
                const term = sign * (right.percent ? left * right.value : right.value);
                const total = left + term;
                // Разность почти равных чисел: остаток меньше точности double это ноль.
                left = Math.abs(total) < 1e-15 * Math.abs(left) ? 0 : total;
            }
            return left;
        }

        function product() {
            let { value, percent } = factor();
            for (;;) {
                const sign = tokens[at];
                if (sign === "×" || sign === "÷")
                    at++;
                else if (sign !== "(")
                    return { value, percent };
                const next = factor().value;
                byZero = byZero || (sign === "÷" && next === 0);
                value = sign === "÷" ? value / next : value * next;
                percent = false;
            }
        }

        function factor() {
            if (tokens[at] === "−") {
                at++;
                const inner = factor();
                return { value: -inner.value, percent: inner.percent };
            }
            let value = NaN;
            const token = tokens[at++];
            if (token === "(") {
                value = sum();
                // Последние скобки можно не закрывать.
                if (at < tokens.length && tokens[at++] !== ")")
                    value = NaN;
            } else if (/^[\d,]/.test(token ?? "")) {
                value = Number(token.replace(",", ".").replace("−", "-"));
            }
            let percent = false;
            while (tokens[at] === "%") {
                at++;
                value /= 100;
                percent = true;
            }
            return { value, percent };
        }

        const result = sum();
        return at < tokens.length ? NaN : byZero ? Infinity : result;
    }
}
