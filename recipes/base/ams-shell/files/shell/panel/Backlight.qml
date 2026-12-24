pragma Singleton
import QtQuick
import Quickshell

// Яркость встроенного экрана. У внешних мониторов и в виртуальной машине её нет, тогда available ложно.
Singleton {
    id: root
    property bool available: false
    property int percent: 0
    property int reported: 0
    property real scrolled: 0

    function set(value) {
        if (!available)
            return;
        percent = Math.max(1, Math.min(100, Math.round(value)));
        settle.restart();
        helper.send("set " + percent);
    }

    // Тачпад прокручивает долями шага, поэтому они складываются, пока не наберётся целый процент.
    function step(change) {
        if (!available)
            return;
        scrolled += change;
        const whole = Math.trunc(scrolled);
        if (!whole)
            return;
        scrolled -= whole;
        helper.send("step " + whole);
    }

    // Пока ползунок тянут, ответы помощника отстают и дёргали бы его назад.
    Timer {
        id: settle
        interval: 300
        onTriggered: root.percent = root.reported
    }

    Helper {
        id: helper
        name: "ams-backlight"
        onMessage: data => {
            root.available = data !== null;
            if (!data)
                return;
            root.reported = data.percent;
            if (!settle.running)
                root.percent = data.percent;
        }
    }
}
