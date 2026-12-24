pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Services.UPower

// Батарея ноутбука по данным UPower. Если батарей две, UPower складывает их в одну.
Singleton {
    id: root
    readonly property UPowerDevice device: UPower.displayDevice
    readonly property bool available: device.ready && device.isLaptopBattery && device.isPresent
    readonly property int percent: Math.round(device.percentage * 100)
    readonly property bool charging: device.state === UPowerDeviceState.Charging
    readonly property bool discharging: device.state === UPowerDeviceState.Discharging
    readonly property string icon: charging ? "battery-charging" : percent <= 5 ? "battery-0" : percent <= 20 ? "battery-1"
        : percent <= 50 ? "battery-2" : percent <= 80 ? "battery-3" : "battery-4"

    readonly property string status: {
        switch (device.state) {
        case UPowerDeviceState.Charging:
            return "Заряжается";
        case UPowerDeviceState.Discharging:
            return "Работает от батареи";
        case UPowerDeviceState.Empty:
            return "Разряжена";
        case UPowerDeviceState.FullyCharged:
            return "Заряжена полностью";
        // Так бывает, когда ноутбук сам ограничивает заряд, чтобы беречь батарею.
        case UPowerDeviceState.PendingCharge:
            return "От сети, не заряжается";
        case UPowerDeviceState.PendingDischarge:
            return "От сети";
        default:
            return "Состояние неизвестно";
        }
    }

    // UPower отдаёт 0, пока не знает скорость: первые минуты после включения или зарядки.
    readonly property string estimate: {
        const seconds = charging ? device.timeToFull : discharging ? device.timeToEmpty : -1;
        if (seconds < 0)
            return "";
        if (seconds < 60)
            return "Время ещё считается";
        return (charging ? "До полного заряда " : "Хватит на ") + duration(seconds);
    }

    function duration(seconds) {
        const minutes = Math.round(seconds / 60);
        const hours = Math.floor(minutes / 60);
        return [hours ? hours + " ч" : "", minutes % 60 ? minutes % 60 + " мин" : ""].filter(part => part).join(" ");
    }

    // 1: пора искать розетку, 2: вот-вот выключится. При 2% компьютер выключает сама UPower, см. UPower.conf.
    readonly property int danger: !available || !discharging ? 0 : percent <= 5 ? 2 : percent <= 20 ? 1 : 0
    property int warned: 0
    // Не сразу: остальные свойства из того же сообщения UPower к этому мигу ещё старые.
    onDangerChanged: Qt.callLater(warn)

    function warn() {
        if (danger > warned)
            Quickshell.execDetached(["busctl", "--user", "--", "call", "org.freedesktop.Notifications", "/org/freedesktop/Notifications",
                "org.freedesktop.Notifications", "Notify", "susssasa{sv}i", "Батарея", "0", "", "Осталось " + percent + "%",
                danger === 2 ? "Подключи зарядку. При 2% компьютер выключится сам." : device.timeToEmpty >= 60 ? estimate : "Подключи зарядку.", "0",
                "1", "urgency", "y", danger === 2 ? "2" : "1", danger === 2 ? "0" : "15000"]);
        warned = danger;
    }
}
