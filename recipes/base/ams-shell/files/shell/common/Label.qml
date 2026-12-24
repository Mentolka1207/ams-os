import QtQuick

Text {
    color: Theme.text
    font.family: Theme.font
    font.pixelSize: Theme.textSize
    // Текст приходит и от чужих программ, разметку в нём не выполняем.
    textFormat: Text.PlainText
    elide: Text.ElideRight
}
