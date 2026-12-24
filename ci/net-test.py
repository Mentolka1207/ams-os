#!/usr/bin/env python3
"""Проверка ams-net без адаптера Wi-Fi: подставные iwd и networkd на отдельной шине D-Bus.

Запуск: dbus-run-session -- python3 ci/net-test.py <путь к ams-net> [обёртка...]
"""
import json
import os
import queue
import subprocess
import sys
import threading

import dbus
import dbus.mainloop.glib
import dbus.service
from gi.repository import GLib

IWD = "net.connman.iwd"
STATION = "/net/connman/iwd/0/3"
HOME, CAFE = STATION + "/home_psk", STATION + "/cafe_open"
PASSWORD = "пароль с пробелом"

dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
bus = dbus.SessionBus()
names = [dbus.service.BusName(n, bus) for n in (IWD, "org.freedesktop.network1")]
state = {"connected": None, "agent": None, "scans": 0}


class Root(dbus.service.Object):
    @dbus.service.method("org.freedesktop.DBus.ObjectManager", out_signature="a{oa{sa{sv}}}")
    def GetManagedObjects(self):
        def network(name, kind, path):
            return {IWD + ".Network": {"Name": name, "Type": kind, "Device": dbus.ObjectPath(STATION),
                                       "Connected": state["connected"] == path}}
        return {
            STATION: {IWD + ".Device": {"Name": "wlan0", "Powered": True, "Mode": "station"},
                      IWD + ".Station": {"State": "connected" if state["connected"] else "disconnected",
                                         "Scanning": False}},
            HOME: network('Дом "5G"', "psk", HOME),
            CAFE: network("Кафе", "open", CAFE),
        }


class Agents(dbus.service.Object):
    @dbus.service.method(IWD + ".AgentManager", in_signature="o", sender_keyword="sender")
    def RegisterAgent(self, path, sender=None):
        state["agent"] = dbus.Interface(bus.get_object(sender, path, introspect=False), IWD + ".Agent")


class Station(dbus.service.Object):
    @dbus.service.method(IWD + ".Station", out_signature="a(on)")
    def GetOrderedNetworks(self):
        return [(dbus.ObjectPath(HOME), dbus.Int16(-5200)), (dbus.ObjectPath(CAFE), dbus.Int16(-7100))]

    @dbus.service.method(IWD + ".Station")
    def Scan(self):
        state["scans"] += 1

    @dbus.service.method(IWD + ".Station")
    def Disconnect(self):
        state["connected"] = None

    @dbus.service.signal("org.freedesktop.DBus.Properties", signature="sa{sv}as")
    def PropertiesChanged(self, interface, changed, invalidated):
        pass


class Network(dbus.service.Object):
    @dbus.service.method("org.freedesktop.DBus.Properties", in_signature="ss", out_signature="v")
    def Get(self, interface, name):
        return 'Дом "5G"'

    @dbus.service.method(IWD + ".Network", async_callbacks=("done", "failed"))
    def Connect(self, done, failed):
        def answered(password):
            if password != PASSWORD:
                return refused(None)
            state["connected"] = HOME
            station.PropertiesChanged(IWD + ".Station", {"State": "connected"}, [])
            done()

        def refused(error):
            failed(dbus.DBusException("Operation failed", name=IWD + ".Failed"))
        state["agent"].RequestPassphrase(dbus.ObjectPath(HOME), reply_handler=answered, error_handler=refused)


class Networkd(dbus.service.Object):
    @dbus.service.method("org.freedesktop.network1.Manager", out_signature="s")
    def Describe(self):
        return json.dumps({"Interfaces": [{"Name": "eth0", "Type": "ether", "OperationalState": "routable"}]})


root, agents = Root(bus, "/"), Agents(bus, "/net/connman/iwd")
station, home = Station(bus, STATION), Network(bus, HOME)
networkd = Networkd(bus, "/org/freedesktop/network1")
threading.Thread(target=GLib.MainLoop().run, daemon=True).start()

env = dict(os.environ, DBUS_SYSTEM_BUS_ADDRESS=os.environ["DBUS_SESSION_BUS_ADDRESS"])
helper = subprocess.Popen(sys.argv[2:] + [sys.argv[1]], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=env)
lines = queue.Queue()
threading.Thread(target=lambda: [lines.put(json.loads(l)) for l in helper.stdout], daemon=True).start()


def send(line):
    helper.stdin.write(line + "\n")
    helper.stdin.flush()


def expect(what, test):
    while True:
        try:
            message = lines.get(timeout=10)
        except queue.Empty:
            helper.kill()
            sys.exit(f"ОШИБКА: не дождались: {what}")
        if test(message):
            print("  ok:", what)
            return message


def wifi(test):
    return lambda m: m["type"] == "wifi" and m["device"] and test(m["device"])


expect("проводная сеть", lambda m: m["type"] == "links" and m["data"]["Interfaces"][0]["Name"] == "eth0")
first = expect("список сетей Wi-Fi", wifi(lambda d: len(d["networks"]) == 2))["device"]
assert [n["ssid"] for n in first["networks"]] == ['Дом "5G"', "Кафе"] and first["networks"][0]["signal"] == -52, first
while state["agent"] is None:
    threading.Event().wait(0.05)
for password, ok in (("неверный пароль", False), (PASSWORD, True)):
    send("connect " + HOME)
    expect("iwd просит пароль", lambda m: m["type"] == "ask" and m["ssid"] == 'Дом "5G"')
    send("password " + password)
    expect("верный пароль принят" if ok else "неверный пароль отвергнут", lambda m: m == {"type": "result", "ok": ok})
expect("сеть подключена", wifi(lambda d: d["networks"][0]["connected"]))
send("connect " + HOME)
expect("iwd просит пароль ещё раз", lambda m: m["type"] == "ask")
send("cancel")
expect("отмена", lambda m: m == {"type": "result", "ok": False})
send("scan")
send("disconnect")
expect("сеть отключена", wifi(lambda d: not d["networks"][0]["connected"]))
assert state["scans"] == 1
helper.stdin.close()
assert helper.wait(timeout=5) == 0, "ams-net не завершился вместе с панелью"
print("  ok: завершается вместе с панелью")
