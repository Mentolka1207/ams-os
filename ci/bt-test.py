#!/usr/bin/env python3
"""Проверка ams-bt без адаптера: подставной BlueZ на отдельной шине D-Bus.

Запуск: dbus-run-session -- python3 ci/bt-test.py <путь к ams-bt> [обёртка...]
"""
import json
import os
import queue
import subprocess
import sys
import threading
import time

import dbus
import dbus.mainloop.glib
import dbus.service
from gi.repository import GLib

BLUEZ = "org.bluez"
ADAPTER = "/org/bluez/hci0"
HEADSET, KEYBOARD, PHONE, BEACON = (f"{ADAPTER}/dev_00_00_00_00_00_0{i}" for i in range(1, 5))
PROPERTIES = "org.freedesktop.DBus.Properties"

dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
bus = dbus.SessionBus()
log = []
agents = []
objects = {
    ADAPTER: {"Address": "00:00:00:00:00:00", "Alias": 'Ноутбук "AMS"', "Powered": True, "Discovering": False},
    HEADSET: {"Alias": "Наушники", "Name": "Наушники", "Icon": "audio-headset", "Paired": True, "Connected": False},
    KEYBOARD: {"Alias": "Клавиатура", "Name": "Клавиатура", "Icon": "input-keyboard", "Paired": False, "Connected": False},
    PHONE: {"Alias": "Телефон", "Name": "Телефон", "Icon": "phone", "Paired": False, "Connected": False,
            "RSSI": dbus.Int16(-60)},
    BEACON: {"Alias": "00-00-00-00-00-04", "Paired": False, "Connected": False},
}


def fail(name):
    return dbus.DBusException("нет", name=f"{BLUEZ}.Error.{name}")


class Root(dbus.service.Object):
    @dbus.service.method("org.freedesktop.DBus.ObjectManager", out_signature="a{oa{sa{sv}}}")
    def GetManagedObjects(self):
        result = {}
        for path, values in objects.items():
            if path == ADAPTER:
                result[path] = {BLUEZ + ".Adapter1": values}
            else:
                result[path] = {BLUEZ + ".Device1": dict(values, Adapter=dbus.ObjectPath(ADAPTER), Address=path[-17:].replace("_", ":"))}
                if path == HEADSET and values["Connected"]:
                    result[path][BLUEZ + ".Battery1"] = {"Percentage": dbus.Byte(70)}
        return result


class Manager(dbus.service.Object):
    @dbus.service.method(BLUEZ + ".AgentManager1", in_signature="os", sender_keyword="sender")
    def RegisterAgent(self, path, capability, sender=None):
        assert capability == "KeyboardDisplay", capability
        agents.append(dbus.Interface(bus.get_object(sender, path, introspect=False), BLUEZ + ".Agent1"))


class Item(dbus.service.Object):
    @dbus.service.signal(PROPERTIES, signature="sa{sv}as")
    def PropertiesChanged(self, interface, changed, invalidated):
        pass

    @dbus.service.method(PROPERTIES, in_signature="ssv")
    def Set(self, interface, name, value):
        log.append(f"{name}={bool(value)}")
        self.change(interface, name, value)

    def change(self, interface, name, value):
        objects[self._object_path][name] = value
        self.PropertiesChanged(interface, {name: value}, [])


class Adapter(Item):
    @dbus.service.method(BLUEZ + ".Adapter1")
    def StartDiscovery(self):
        self.change(BLUEZ + ".Adapter1", "Discovering", True)

    @dbus.service.method(BLUEZ + ".Adapter1")
    def StopDiscovery(self):
        self.change(BLUEZ + ".Adapter1", "Discovering", False)

    @dbus.service.method(BLUEZ + ".Adapter1", in_signature="o")
    def RemoveDevice(self, path):
        del objects[path]
        self.PropertiesChanged(BLUEZ + ".Adapter1", {}, [])


class Device(Item):
    @dbus.service.method(BLUEZ + ".Device1", async_callbacks=("done", "failed"))
    def Pair(self, done, failed):
        log.append("Pair")
        path = dbus.ObjectPath(self._object_path)
        self.failed = failed

        def paired(*answer):
            log.append(f"ответ {answer[0]}" if answer else "ответ")
            self.change(BLUEZ + ".Device1", "Paired", True)
            done()

        def refused(error):
            failed(fail("AuthenticationCanceled" if error.get_dbus_name().endswith("Canceled") else "AuthenticationRejected"))
        if path == KEYBOARD and ask_pin:
            agents[-1].RequestPinCode(path, reply_handler=paired, error_handler=refused)
        elif path == KEYBOARD:
            agents[-1].DisplayPasskey(path, dbus.UInt32(4321), dbus.UInt16(0), reply_handler=lambda: None, error_handler=refused)
        else:
            agents[-1].RequestConfirmation(path, dbus.UInt32(42), reply_handler=paired, error_handler=refused)

    @dbus.service.method(BLUEZ + ".Device1")
    def CancelPairing(self):
        log.append("CancelPairing")
        self.failed(fail("AuthenticationCanceled"))

    @dbus.service.method(BLUEZ + ".Device1")
    def Connect(self):
        if self._object_path == PHONE:
            raise fail("NotAvailable")
        self.change(BLUEZ + ".Device1", "Connected", True)

    @dbus.service.method(BLUEZ + ".Device1")
    def Disconnect(self):
        self.change(BLUEZ + ".Device1", "Connected", False)


ask_pin = False
root, manager, adapter = Root(bus, "/"), Manager(bus, "/org/bluez"), Adapter(bus, ADAPTER)
items = [Device(bus, path) for path in (HEADSET, KEYBOARD, PHONE)]
threading.Thread(target=GLib.MainLoop().run, daemon=True).start()

env = dict(os.environ, DBUS_SYSTEM_BUS_ADDRESS=os.environ["DBUS_SESSION_BUS_ADDRESS"])
helper = subprocess.Popen(sys.argv[2:] + [sys.argv[1]], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=env)
lines = queue.Queue()
threading.Thread(target=lambda: [lines.put(json.loads(l)) for l in helper.stdout], daemon=True).start()


def send(line):
    helper.stdin.write(line + "\n")
    helper.stdin.flush()


current = {"type": "none"}


def expect(what, test):
    global current
    # Одно и то же состояние помощник второй раз не пишет, поэтому подходит и последнее известное.
    if test(current):
        print("  ok:", what)
        return current
    while True:
        try:
            message = lines.get(timeout=10)
        except queue.Empty:
            helper.kill()
            sys.exit(f"ОШИБКА: не дождались: {what}")
        if message["type"] == "state":
            current = message
        if test(message):
            print("  ok:", what)
            return message


def state(test):
    return lambda m: m["type"] == "state" and test(m["adapter"])


def device(path, **want):
    return state(lambda a: a and any(d["path"] == path and all(d[k] == v for k, v in want.items()) for d in a["devices"]))


def result(action, name, error=""):
    return lambda m: m == {"type": "result", "action": action, "device": name, "error": error and f"{BLUEZ}.Error.{error}"}


expect("bluetoothd ещё не запущен", state(lambda a: a is None))
name = dbus.service.BusName(BLUEZ, bus)
first = expect("адаптер появился после запуска службы", state(lambda a: a))["adapter"]
assert first["name"] == 'Ноутбук "AMS"' and [d["path"] for d in first["devices"]] == [HEADSET, KEYBOARD, PHONE], first
while not agents:
    threading.Event().wait(0.05)
send("scan on")
expect("поиск начат", state(lambda a: a["scanning"]))
time.sleep(0.5)
while not lines.empty():
    message = lines.get()
    current = message if message["type"] == "state" else current
for level in range(-90, -50, 4):
    items[2].change(BLUEZ + ".Device1", "RSSI", dbus.Int16(level))
    time.sleep(0.05)
time.sleep(0.5)
assert lines.empty(), "скачки сигнала дошли до панели: " + str(lines.get())
print("  ok: скачки сигнала панель не беспокоят")
send("connect " + HEADSET)
expect("подключение", result("connect", "Наушники"))
expect("наушники подключены, заряд виден", device(HEADSET, connected=True, battery=70))
send("disconnect " + HEADSET)
expect("отключение", device(HEADSET, connected=False, battery=None))

send("pair " + PHONE)
expect("код для сверки дополнен нулями", lambda m: m == {"type": "ask", "kind": "confirm", "device": "Телефон", "code": "000042"})
send("cancel")
expect("отказ от кода", result("pair", "Телефон", "AuthenticationCanceled"))
send("pair " + PHONE)
expect("код ещё раз", lambda m: m["type"] == "ask")
send("answer")
expect("код подтверждён", result("pair", "Телефон"))
expect("сопряжено, но не подключилось", result("connect", "Телефон", "NotAvailable"))
assert "Trusted=True" in log, log

send("pair " + KEYBOARD)
expect("код, который надо набрать", lambda m: m == {"type": "show", "device": "Клавиатура", "code": "004321"})
send("cancel")
expect("сопряжение прервано", result("pair", "Клавиатура", "AuthenticationCanceled"))
assert "CancelPairing" in log, log
ask_pin = True
send("pair " + KEYBOARD)
expect("старое устройство просит код", lambda m: m["type"] == "ask" and m["kind"] == "pin")
send("answer 0000")
expect("код отправлен", result("pair", "Клавиатура"))
assert "ответ 0000" in log, log
expect("клавиатура подключена", device(KEYBOARD, paired=True, connected=True))

refused = queue.Queue()
agents[-1].RequestConfirmation(dbus.ObjectPath(HEADSET), dbus.UInt32(1), reply_handler=lambda: refused.put("принято"),
                               error_handler=lambda e: refused.put(e.get_dbus_name()))
assert refused.get(timeout=10) == BLUEZ + ".Error.Rejected"
print("  ok: чужому устройству отказано")
send("forget " + HEADSET)
expect("устройство забыто", result("forget", "Наушники"))
expect("его нет в списке", state(lambda a: all(d["path"] != HEADSET for d in a["devices"])))
send("power off")
expect("адаптер выключен", state(lambda a: not a["powered"]))
seen = len(agents)
bus.release_name(BLUEZ)
expect("служба остановлена", state(lambda a: a is None))
bus.request_name(BLUEZ)
expect("служба вернулась", state(lambda a: a))
for _ in range(100):
    if len(agents) > seen:
        break
    threading.Event().wait(0.05)
assert len(agents) > seen, "агент не зарегистрирован заново"
helper.stdin.close()
assert helper.wait(timeout=5) == 0, "ams-bt не завершился вместе с панелью"
print("  ok: завершается вместе с панелью")
