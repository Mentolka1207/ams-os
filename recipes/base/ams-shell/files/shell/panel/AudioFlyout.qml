import QtQuick
import Quickshell.Services.Pipewire
import qs.common

Flyout {
    Label {
        text: "Звук"
        font { pixelSize: 15; bold: true }
    }

    Label {
        visible: !Audio.available
        text: "Звуковых устройств нет"
        color: Theme.muted
    }

    Row {
        visible: Audio.available
        width: parent.width
        spacing: 10

        PanelButton {
            id: mute
            anchors.verticalCenter: parent.verticalCenter
            icon: Audio.icon
            onClicked: Audio.toggleMute()
        }

        VolumeSlider {
            width: parent.width - mute.width - percent.width - 20
            anchors.verticalCenter: parent.verticalCenter
            value: Audio.volume
            dimmed: Audio.muted
            onMoved: value => Audio.set(value)
            onScrolled: steps => Audio.change(steps * 0.05)
        }

        Label {
            id: percent
            width: 42
            anchors.verticalCenter: parent.verticalCenter
            horizontalAlignment: Text.AlignRight
            text: Audio.percent + "%"
        }
    }

    Repeater {
        model: Audio.outputs

        ListRow {
            required property PwNode modelData
            icon: "volume-high"
            text: Audio.name(modelData)
            active: modelData === Audio.sink
            note: active ? "выбрано" : ""
            onClicked: Pipewire.preferredDefaultAudioSink = modelData
        }
    }

    ListRow {
        visible: Audio.source?.audio ?? false
        readonly property bool muted: Audio.source?.audio?.muted ?? false
        icon: muted ? "mic-off" : "mic"
        text: "Микрофон: " + Audio.name(Audio.source)
        note: muted ? "выключен" : "включён"
        onClicked: Audio.source.audio.muted = !muted
    }
}
