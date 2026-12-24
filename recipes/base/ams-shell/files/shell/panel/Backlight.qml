pragma Singleton
import Quickshell

// Яркость встроенного экрана. У внешних мониторов и в виртуальной машине её нет, тогда available ложно.
Singleton {
    id: root
    property bool available: false
    property int percent: 0

    function set(value) {
        if (!available)
            return;
        percent = Math.max(1, Math.min(100, Math.round(value)));
        helper.send("set " + percent);
    }

    Helper {
        id: helper
        name: "ams-backlight"
        onMessage: data => {
            root.available = data !== null;
            if (data)
                root.percent = data.percent;
        }
    }
}
