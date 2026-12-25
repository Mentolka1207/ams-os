#!/usr/bin/env python3
"""Клавиатура и снимки экрана для проверок в QEMU.

Проверка внутри AMS пишет команды в последовательный порт, здесь они выполняются снаружи:
нажатия идут в виртуальную клавиатуру, снимок берётся с экрана, на котором QEMU рисует своё окно.
Так экран входа и блокировка проверяются так же, как ими пользуется человек.

  keys meta_l+spc     сочетание клавиш, имена как в QEMU (qcode)
  type abc            строка в английской раскладке
  click 16000 900     щелчок левой кнопкой, координаты от 0 до 32767 на весь экран
  double 16000 900    двойной щелчок
  drag 1 2 3 4 имя ctrl
                      перетащить из точки 1 2 в 3 4 с этой клавишей или «-», перед отпусканием снимок
  rclick 16000 900    щелчок правой кнопкой
  mclick 16000 900    щелчок средней кнопкой
  scroll 16000 900 down
                      один шаг колеса мыши вниз или вверх (up)
  shot имя            снимок в out/logs/<имя>.png
  sees ff8b8b 200     на экране не меньше 200 точек этого цвета
  colors 1000         на экране не меньше 1000 разных цветов, то есть картинка, а не ровный фон

Запуск: screen.py <сокет порта> <сокет QMP> <файл экрана Xvfb> <каталог снимков>
"""
import collections
import json
import socket
import struct
import sys
import time
import zlib

SPECIAL = {" ": "spc", "-": "minus", "=": "equal", ".": "dot", ",": "comma", "/": "slash", ";": "semicolon"}


def connect(path):
    for _ in range(600):
        try:
            s = socket.socket(socket.AF_UNIX)
            s.connect(path)
            return s.makefile("rwb")
        except OSError:
            time.sleep(0.1)
    sys.exit(f"нет соединения с {path}")


class Qmp:
    def __init__(self, path):
        self.stream = connect(path)
        self.stream.readline()
        self.run("qmp_capabilities")

    def run(self, command, **arguments):
        self.stream.write(json.dumps({"execute": command, "arguments": arguments}).encode() + b"\n")
        self.stream.flush()
        while True:
            reply = json.loads(self.stream.readline())
            if "error" in reply:
                raise RuntimeError(reply["error"]["desc"])
            if "return" in reply:
                return reply["return"]

    def press(self, *names):
        self.run("send-key", keys=[{"type": "qcode", "data": n} for n in names], **{"hold-time": 40})
        time.sleep(0.1)

    def click(self, x, y, button="left", times=1):
        def send(*events):
            self.run("input-send-event", events=[{"type": kind, "data": data} for kind, data in events])
            time.sleep(0.15 if times == 1 else 0.05)
        send(("abs", {"axis": "x", "value": x}), ("abs", {"axis": "y", "value": y}))
        for _ in range(times):
            send(("btn", {"button": button, "down": True}))
            send(("btn", {"button": button, "down": False}))

    def drag(self, x, y, to_x, to_y, key=None, shot=None):
        """Кнопка отпускается не сразу: по дороге программа успевает подсветить цель."""
        def send(kind, **data):
            self.run("input-send-event", events=[{"type": kind, "data": data}])
        def move(x, y):
            self.run("input-send-event", events=[{"type": "abs", "data": {"axis": a, "value": int(v)}} for a, v in (("x", x), ("y", y))])
            time.sleep(0.04)
        def hold(down):
            if key:
                send("key", key={"type": "qcode", "data": key}, down=down)
                time.sleep(0.15)
        move(x, y)
        time.sleep(0.15)
        send("btn", button="left", down=True)
        time.sleep(0.15)
        for step in range(1, 11):
            move(x + (to_x - x) * step / 10, y + (to_y - y) * step / 10)
            if step == 5:
                hold(True)
        move(to_x + 30, to_y)
        time.sleep(0.5)
        if shot:
            shot()
        send("btn", button="left", down=False)
        time.sleep(0.15)
        hold(False)


def pixels(source):
    """Xvfb держит экран в файле формата XWD: заголовок, палитра, точки BGRX."""
    data = open(source, "rb").read()
    head = struct.unpack(">25I", data[:100])
    size, width, height, stride, colors = head[0], head[4], head[5], head[12], head[19]
    start = size + colors * 12
    lines = []
    for y in range(height):
        line = data[start + y * stride : start + y * stride + width * 4]
        rgb = bytearray(width * 3)
        rgb[0::3], rgb[1::3], rgb[2::3] = line[2::4], line[1::4], line[0::4]
        lines.append(bytes(rgb))
    return width, height, lines


def count_colors(source):
    _, _, lines = pixels(source)
    return collections.Counter(line[i : i + 3] for line in lines for i in range(0, len(line), 3))


def screenshot(source, target):
    width, height, lines = pixels(source)

    def chunk(kind, body):
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))
    with open(target, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
                + chunk(b"IDAT", zlib.compress(b"".join(b"\0" + line for line in lines), 6)) + chunk(b"IEND", b""))
    # Пустой экран состоит почти из одного цвета.
    if len({byte for line in lines for byte in line[::97]}) < 32:
        raise RuntimeError("экран пустой")


def main():
    port, qmp, framebuffer, folder = sys.argv[1:]
    port, qmp = connect(port), Qmp(qmp)
    for raw in port:
        command, _, argument = raw.decode(errors="replace").strip().partition(" ")
        try:
            if command == "keys":
                qmp.press(*argument.split("+"))
            elif command == "type":
                for char in argument:
                    qmp.press(SPECIAL.get(char, char))
            elif command == "click":
                qmp.click(*map(int, argument.split()))
            elif command == "double":
                qmp.click(*map(int, argument.split()), times=2)
            elif command == "drag":
                *points, name, key = argument.split()
                qmp.drag(*map(int, points), key=None if key == "-" else key, shot=lambda: screenshot(framebuffer, f"{folder}/{name}.png"))
            elif command == "rclick":
                qmp.click(*map(int, argument.split()), button="right")
            elif command == "mclick":
                qmp.click(*map(int, argument.split()), button="middle")
            elif command == "scroll":
                x, y, way = argument.split()
                qmp.click(int(x), int(y), button="wheel-" + way)
            elif command == "shot":
                screenshot(framebuffer, f"{folder}/{argument}.png")
            elif command == "sees":
                color, least = argument.split()
                found = count_colors(framebuffer)[bytes.fromhex(color)]
                if found < int(least):
                    raise RuntimeError(f"точек {found}")
            elif command == "colors":
                found = len(count_colors(framebuffer))
                if found < int(argument):
                    raise RuntimeError(f"цветов {found}")
            else:
                raise RuntimeError(f"неизвестная команда {command!r}")
            reply = "ok"
        except (RuntimeError, OSError, struct.error) as error:
            reply = f"ошибка: {error}"
        port.write(reply.encode() + b"\n")
        port.flush()


main()
