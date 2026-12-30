import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts
import org.kde.kirigami as Kirigami

Kirigami.FormLayout {
    id: page

    property alias cfg_refreshMinutes: refreshSpin.value
    property alias cfg_showLabel: showLabelCheck.checked
    property alias cfg_animateSteve: animateSteveCheck.checked
    property alias cfg_voiceSteve: voiceSteveCheck.checked
    property alias cfg_notifyRefill: notifyRefillCheck.checked
    property alias cfg_soundFeedback: soundFeedbackCheck.checked
    property alias cfg_showPctText: showPctTextCheck.checked
    property string cfg_compactMode: "today"
    property string cfg_theme: "black"
    property string cfg_petMode: "auto"
    property string cfg_swarmLevel: "normal"
    property alias cfg_glassIntensity: glassSlider.value

    QQC2.SpinBox {
        id: refreshSpin
        Kirigami.FormData.label: i18n("更新間隔（分鐘）:")
        from: 1
        to: 120
    }

    QQC2.ComboBox {
        id: compactCombo
        Kirigami.FormData.label: i18n("Panel 顯示:")
        textRole: "text"
        valueRole: "value"
        model: [
            { text: i18n("今天總 token"), value: "today" },
            { text: i18n("Codex 額度百分比"), value: "codexLimit" },
            { text: i18n("近 30 天總 token"), value: "month" }
        ]
        Component.onCompleted: currentIndex = indexOfValue(page.cfg_compactMode)
        onActivated: page.cfg_compactMode = currentValue
    }

    QQC2.ComboBox {
        id: themeCombo
        Kirigami.FormData.label: i18n("面板主題:")
        textRole: "text"
        valueRole: "value"
        model: [
            { text: i18n("Tokamak（預設）"), value: "black" },
            { text: i18n("Liquid Glass（舊）"), value: "glass" },
            { text: i18n("深藍儀表板"), value: "navy" },
            { text: i18n("深色亮橘"), value: "orange" },
            { text: i18n("Apple 淺色"), value: "light" }
        ]
        Component.onCompleted: currentIndex = indexOfValue(page.cfg_theme)
        onActivated: page.cfg_theme = currentValue
    }

    QQC2.Slider {
        id: glassSlider
        Kirigami.FormData.label: i18n("Tokamak Frost / Glaze 反光強度:")
        from: 0
        to: 100
        stepSize: 5
    }

    QQC2.ComboBox {
        id: petCombo
        Kirigami.FormData.label: i18n("面板 Pet:")
        textRole: "text"
        valueRole: "value"
        model: [
            { text: i18n("自動（依供應商）"), value: "auto" },
            { text: i18n("Claw 龍蝦"), value: "claw" },
            { text: i18n("Steve"), value: "steve" },
            { text: i18n("關閉"), value: "off" }
        ]
        Component.onCompleted: currentIndex = indexOfValue(page.cfg_petMode)
        onActivated: page.cfg_petMode = currentValue
    }

    QQC2.ComboBox {
        id: swarmCombo
        Kirigami.FormData.label: i18n("SWARM IT 檔位:")
        textRole: "text"
        valueRole: "value"
        model: [
            { text: i18n("關閉"), value: "off" },
            { text: i18n("正常（1 則）"), value: "normal" },
            { text: i18n("SWARM（5 則）"), value: "swarm" },
            { text: i18n("瘋狂（20 則）"), value: "insane" }
        ]
        Component.onCompleted: currentIndex = indexOfValue(page.cfg_swarmLevel)
        onActivated: page.cfg_swarmLevel = currentValue
    }

    QQC2.CheckBox {
        id: showLabelCheck
        Kirigami.FormData.label: i18n("Panel 文字:")
        text: i18n("在圖示旁顯示數字")
    }

    QQC2.CheckBox {
        id: animateSteveCheck
        Kirigami.FormData.label: i18n("Steve 動畫:")
        text: i18n("讓 Steve 在 panel 動起來")
    }

    QQC2.CheckBox {
        id: voiceSteveCheck
        Kirigami.FormData.label: i18n("Steve 說話:")
        text: i18n("點 Steve 時唸出用量（需 speech-dispatcher）")
    }

    QQC2.CheckBox {
        id: notifyRefillCheck
        Kirigami.FormData.label: i18n("額度通知:")
        text: i18n("5 小時額度重置時推送 SWARM IT")
    }

    QQC2.Label {
        Kirigami.FormData.label: i18n("API key:")
        text: i18n("執行 tokensteve --init-config 後編輯\n~/.config/tokensteve/config.json")
        wrapMode: Text.WordWrap
    }

    QQC2.CheckBox {
        id: showPctTextCheck
        Kirigami.FormData.label: i18n("膠囊百分比數字:")
        text: i18n("顯示 % 數字（關閉只留圓環）")
    }
    QQC2.CheckBox {
        id: soundFeedbackCheck
        Kirigami.FormData.label: i18n("按鍵聲音回饋:")
        text: i18n("點擊播放提示音")
    }
}
