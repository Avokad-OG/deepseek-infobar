import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// Everything inside the widget's PopupCard. `host` is the BarWidget root; it
// owns the network/helper state and implements fetchBalance(), openKeyForm(),
// closeKeyForm(), saveKey(), forgetKey(), and close().
Column {
  id: root

  property var host: null

  readonly property color foreground: Commons.Color.popups.text
  readonly property color accent: Commons.Color.accent
  readonly property color urgent: Commons.Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.5)

  readonly property var schedule: host ? host.schedule : ({})
  readonly property bool peak: schedule ? schedule.peak === true : false
  readonly property bool peakDay: schedule ? schedule.peakDay === true : false
  readonly property string reason: schedule && schedule.reason ? String(schedule.reason) : "outside_hours"
  readonly property string holiday: schedule && schedule.holiday ? String(schedule.holiday) : ""
  readonly property double nowMs: host ? host.nowMs : Date.now()

  readonly property var balances: host && Array.isArray(host.balances) ? host.balances : []
  readonly property bool balanceAvailable: host ? host.balanceAvailable === true : false
  readonly property string keySource: host ? String(host.keySource || "none") : "none"
  readonly property bool fetchBusy: host ? host.fetchBusy === true : false
  readonly property string fetchErrorText: host ? String(host.fetchErrorText || "") : ""
  readonly property double lastUpdatedMs: host ? Number(host.lastUpdatedMs || 0) : 0
  readonly property string updatedTimeText: host ? String(host.updatedTimeText || "") : ""
  readonly property bool keyFormOpen: host ? host.keyFormOpen === true : false
  readonly property string keyInput: host ? String(host.keyInput || "") : ""
  readonly property string keyErrorText: host ? String(host.keyErrorText || "") : ""
  readonly property bool keyBusy: host ? host.keyBusy === true : false
  readonly property bool storedLookupOn: host ? host.readStoredKeys !== false : true
  readonly property color stateColor: root.peak ? root.urgent : root.accent

  spacing: Style.space(12)

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  function sourceLabel(source) {
    switch (String(source || "none")) {
      case "saved": return strings.t("key.source.saved")
      case "env": return strings.t("key.source.env")
      case "opencode": return strings.t("key.source.opencode")
      case "pi": return strings.t("key.source.pi")
      case "omp": return strings.t("key.source.omp")
      case "dsh": return strings.t("key.source.dsh")
      default: return strings.t("key.source.none")
    }
  }

  function formatDuration(ms) {
    var parts = Model.durationParts(ms)
    var fmt = Commons.I18n.formatNumber
    if (parts.days > 0) return strings.t("duration.daysHours").arg(fmt(parts.days)).arg(fmt(parts.hours))
    if (parts.hours > 0) return strings.t("duration.hoursMinutes").arg(fmt(parts.hours)).arg(fmt(parts.minutes))
    return strings.t("duration.minutes").arg(fmt(parts.minutes))
  }

  readonly property string transitionText: {
    if (!schedule || schedule.nextChange === undefined) return ""
    var duration = formatDuration(Math.max(0, schedule.nextChange - nowMs))
    return root.peak ? strings.t("status.peakEnds").arg(duration) : strings.t("status.nextPeak").arg(duration)
  }

  readonly property string statusDetail: {
    if (root.peak) return strings.t("status.peakDetail")
    if (root.reason === "holiday") return strings.t("status.holidayDetail").arg(strings.t("holiday." + root.holiday))
    if (root.reason === "weekend") return strings.t("status.weekendDetail")
    return strings.t("status.offPeakDetail")
  }

  readonly property string keySourceText: sourceLabel(root.keySource).length > 0 ? sourceLabel(root.keySource) : ""
  readonly property string setupHint: {
    if (root.keySource !== "none" && root.keySource !== "saved" && root.storedLookupOn)
      return strings.t("key.externalHint").arg(root.keySourceText)
    return strings.t("key.setupHint")
  }

  function focusKeyField() {
    if (keyFormOpen) keyField.forceActiveFocus()
  }

  onKeyFormOpenChanged: {
    if (keyFormOpen) Qt.callLater(function() { keyField.forceActiveFocus() })
  }

  Keys.onEscapePressed: function(event) {
    if (!root.host) return
    if (root.keyFormOpen) root.host.closeKeyForm()
    else root.host.close()
    event.accepted = true
  }

  // ------------------------------------------------------------------ header

  Item {
    width: parent.width
    implicitHeight: Math.max(logo.height, titleColumn.implicitHeight, refreshButton.implicitHeight)

    Image {
      id: logo
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(30)
      height: Style.space(30)
      source: root.peak ? Qt.resolvedUrl("assets/deepseek-red.svg") : Qt.resolvedUrl("assets/deepseek.svg")
      sourceSize.width: Style.space(60)
      sourceSize.height: Style.space(60)
      fillMode: Image.PreserveAspectFit
      smooth: true
    }

    Column {
      id: titleColumn
      anchors.left: logo.right
      anchors.leftMargin: Style.space(10)
      anchors.right: refreshButton.left
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(1)

      Text {
        textFormat: Text.PlainText
        text: strings.t("title")
        color: root.foreground
        font.family: Style.font.family
        font.pixelSize: Style.font.subtitle
        font.bold: true
        elide: Text.ElideRight
        width: parent.width
      }

      Text {
        textFormat: Text.PlainText
        text: strings.t("subtitle")
        color: root.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
        width: parent.width
      }
    }

    Button {
      id: refreshButton
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      foreground: root.foreground
      accent: root.accent
      iconText: "󰑐"
      iconSpinning: root.fetchBusy
      tooltipText: strings.t("action.refresh")
      horizontalPadding: Style.spacing.controlPaddingX
      verticalPadding: Style.spacing.controlPaddingY
      enabled: !root.fetchBusy
      onClicked: if (root.host) root.host.fetchBalance(true)
    }
  }

  // ------------------------------------------------------------ pricing card

  BorderSurface {
    id: statusCard
    width: parent.width
    height: statusRow.implicitHeight + statusCard.contentTopInset + statusCard.contentBottomInset
    padding: Style.space(12)
    radius: Style.cornerRadius
    color: Util.alpha(root.stateColor, 0.10)
    borderSpec: Border.flat(Util.alpha(root.stateColor, 0.35), Math.max(1, Style.space(1)))

    RowLayout {
      id: statusRow
      x: statusCard.contentLeftInset
      y: statusCard.contentTopInset
      width: statusCard.width - statusCard.contentLeftInset - statusCard.contentRightInset
      spacing: Style.space(10)

      Text {
        textFormat: Text.PlainText
        text: root.peak ? "󰈸" : "󰌪"
        color: root.stateColor
        font.family: Style.font.family
        font.pixelSize: Style.font.heading
        Layout.alignment: Qt.AlignVCenter
      }

      ColumnLayout {
        Layout.fillWidth: true
        spacing: Style.space(2)

        RowLayout {
          Layout.fillWidth: true
          spacing: Style.space(8)

          Text {
            textFormat: Text.PlainText
            text: root.peak ? strings.t("status.peak") : strings.t("status.offPeak")
            color: root.foreground
            font.family: Style.font.family
            font.pixelSize: Style.font.subtitle
            font.bold: true
            Layout.fillWidth: true
            elide: Text.ElideRight
          }

          Text {
            textFormat: Text.PlainText
            text: root.transitionText
            color: root.stateColor
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
            Layout.alignment: Qt.AlignVCenter
          }
        }

        Text {
          textFormat: Text.PlainText
          text: root.statusDetail
          color: root.dim
          font.family: Style.font.family
          font.pixelSize: Style.font.bodySmall
          Layout.fillWidth: true
          elide: Text.ElideRight
        }
      }
    }
  }

  // ------------------------------------------------------------- balance card

  PanelSeparator {
    width: parent.width
    foreground: root.foreground
  }

  Column {
    width: parent.width
    spacing: Style.space(8)

    RowLayout {
      width: parent.width

      PanelSectionHeader {
        text: strings.t("balance.title")
        foreground: root.foreground
        fontFamily: Style.font.family
        Layout.fillWidth: true
        Layout.alignment: Qt.AlignVCenter
      }

      Text {
        visible: root.balances.length > 0
        textFormat: Text.PlainText
        text: root.balanceAvailable ? strings.t("balance.available") : strings.t("balance.unavailable")
        color: root.balanceAvailable ? root.accent : root.urgent
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        font.bold: true
        Layout.alignment: Qt.AlignVCenter
      }
    }

    Repeater {
      model: root.balances

      Column {
        required property var modelData
        width: parent.width
        spacing: Style.space(2)

        RowLayout {
          width: parent.width

          Text {
            textFormat: Text.PlainText
            text: String(modelData.currency || "")
            color: root.dim
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            font.bold: true
            Layout.alignment: Qt.AlignVCenter
          }

          Item { Layout.fillWidth: true }

          Text {
            textFormat: Text.PlainText
            text: Model.formatMoney(modelData.total, modelData.currency, Commons.I18n.formatNumber)
            color: root.foreground
            font.family: Style.font.family
            font.pixelSize: Style.font.heading
            font.bold: true
            Layout.alignment: Qt.AlignVCenter
          }
        }

        Text {
          textFormat: Text.PlainText
          text: strings.t("balance.breakdown")
            .arg(Model.formatMoney(modelData.granted, modelData.currency, Commons.I18n.formatNumber))
            .arg(Model.formatMoney(modelData.toppedUp, modelData.currency, Commons.I18n.formatNumber))
          color: root.dim
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          width: parent.width
          elide: Text.ElideRight
        }
      }
    }

    Text {
      visible: root.balances.length === 0
      textFormat: Text.PlainText
      width: parent.width
      wrapMode: Text.WordWrap
      text: root.fetchBusy ? strings.t("balance.loading")
        : (root.fetchErrorText !== "" ? root.fetchErrorText : strings.t("balance.none"))
      color: root.fetchErrorText !== "" && !root.fetchBusy ? root.urgent : root.dim
      font.family: Style.font.family
      font.pixelSize: Style.font.bodySmall
    }

    Text {
      visible: root.balances.length > 0 && root.fetchErrorText !== ""
      textFormat: Text.PlainText
      width: parent.width
      wrapMode: Text.WordWrap
      text: root.fetchErrorText
      color: root.urgent
      font.family: Style.font.family
      font.pixelSize: Style.font.bodySmall
    }

    Text {
      visible: root.lastUpdatedMs > 0
      textFormat: Text.PlainText
      width: parent.width
      text: root.fetchBusy ? strings.t("balance.loading")
        : strings.t("updated.at").arg(root.updatedTimeText)
      color: root.dim
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
      elide: Text.ElideRight
    }
  }

  // ---------------------------------------------------------------- key card

  PanelSeparator {
    width: parent.width
    foreground: root.foreground
  }

  Column {
    width: parent.width
    spacing: Style.space(8)

    RowLayout {
      width: parent.width
      spacing: Style.space(6)

      ColumnLayout {
        Layout.fillWidth: true
        spacing: 0

        Text {
          textFormat: Text.PlainText
          text: strings.t("key.label")
          color: root.dim
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          font.bold: true
        }

        Text {
          textFormat: Text.PlainText
          text: strings.t("key.source").arg(root.sourceLabel(root.keySource))
          color: root.foreground
          font.family: Style.font.family
          font.pixelSize: Style.font.bodySmall
          Layout.fillWidth: true
          elide: Text.ElideRight
        }
      }

      Button {
        visible: !root.keyFormOpen && !root.keyBusy
        text: root.keySource === "none" ? strings.t("key.add") : strings.t("key.change")
        iconText: "󰌋"
        foreground: root.foreground
        accent: root.accent
        fontSize: Style.font.bodySmall
        iconSize: Style.font.bodySmall
        horizontalPadding: Style.spacing.controlPaddingX
        verticalPadding: Style.spacing.controlPaddingY
        Layout.alignment: Qt.AlignVCenter
        onClicked: if (root.host) root.host.openKeyForm()
      }

      Button {
        visible: !root.keyFormOpen && !root.keyBusy && root.keySource === "saved"
        text: strings.t("key.forget")
        foreground: root.foreground
        accent: root.urgent
        fontSize: Style.font.bodySmall
        horizontalPadding: Style.spacing.controlPaddingX
        verticalPadding: Style.spacing.controlPaddingY
        Layout.alignment: Qt.AlignVCenter
        onClicked: if (root.host) root.host.forgetKey()
      }
    }

    Column {
      visible: root.keyFormOpen
      width: parent.width
      spacing: Style.space(8)

      Text {
        textFormat: Text.PlainText
        width: parent.width
        wrapMode: Text.WordWrap
        text: root.setupHint
        color: root.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }

      Text {
        visible: root.keySource === "none" && !root.storedLookupOn
        textFormat: Text.PlainText
        width: parent.width
        wrapMode: Text.WordWrap
        text: strings.t("key.sourceSettingOff")
        color: root.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }

      RowLayout {
        width: parent.width
        spacing: Style.space(8)

        TextField {
          id: keyField
          Layout.fillWidth: true
          foreground: root.foreground
          accent: root.accent
          password: true
          placeholderText: strings.t("key.placeholder")
          text: root.keyInput
          enabled: !root.keyBusy
          inputMethodHints: Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase | Qt.ImhSensitiveData
          onTextEdited: if (root.host) root.host.keyInput = text
          onAccepted: if (root.host) root.host.saveKey()
        }

        Button {
          text: root.keyBusy ? strings.t("key.saving") : strings.t("key.save")
          foreground: root.foreground
          accent: root.accent
          fontSize: Style.font.bodySmall
          horizontalPadding: Style.spacing.controlPaddingX
          verticalPadding: Style.spacing.controlPaddingY
          Layout.alignment: Qt.AlignVCenter
          enabled: !root.keyBusy && root.keyInput.trim().length > 0
          onClicked: if (root.host) root.host.saveKey()
        }

        PanelActionButton {
          iconText: "󰅖"
          foreground: root.foreground
          tooltipText: strings.t("key.cancel")
          fontFamily: Style.font.family
          enabled: !root.keyBusy
          Layout.alignment: Qt.AlignVCenter
          onClicked: if (root.host) root.host.closeKeyForm()
        }
      }

      Text {
        visible: root.keyErrorText !== ""
        textFormat: Text.PlainText
        width: parent.width
        wrapMode: Text.WordWrap
        text: root.keyErrorText
        color: root.urgent
        font.family: Style.font.family
        font.pixelSize: Style.font.bodySmall
      }
    }
  }

  // ----------------------------------------------------------- schedule card

  PanelSeparator {
    width: parent.width
    foreground: root.foreground
  }

  Column {
    width: parent.width
    spacing: Style.space(8)

    RowLayout {
      width: parent.width

      PanelSectionHeader {
        text: strings.t("schedule.title")
        foreground: root.foreground
        fontFamily: Style.font.family
        Layout.fillWidth: true
        Layout.alignment: Qt.AlignVCenter
      }

      Text {
        textFormat: Text.PlainText
        text: strings.t("schedule.now").arg(Model.formatUtcTime(root.nowMs, Commons.I18n.formatNumber))
        color: root.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        Layout.alignment: Qt.AlignVCenter
      }
    }

    Item {
      id: timeline
      width: parent.width
      height: Style.space(10)

      Rectangle {
        id: timelineTrack
        anchors.fill: parent
        radius: height / 2
        color: Util.alpha(root.foreground, 0.12)
        clip: true

        Row {
          anchors.fill: parent

          Repeater {
            model: Model.daySegments(root.peakDay)

            Rectangle {
              required property var modelData
              width: timelineTrack.width * modelData.fraction
              height: timelineTrack.height
              color: modelData.peak ? root.urgent : root.accent
              opacity: modelData.peak ? 0.9 : 0.55
            }
          }
        }

        Rectangle {
          width: Math.max(2, Style.space(2))
          height: parent.height
          radius: width / 2
          color: root.foreground
          x: Math.max(0, Math.min(parent.width - width, parent.width * Model.utcFractionOfDay(root.nowMs) - width / 2))
        }
      }
    }

    RowLayout {
      width: parent.width
      spacing: Style.space(12)

      Row {
        spacing: Style.space(5)

        Rectangle {
          width: Style.space(8)
          height: Style.space(8)
          radius: Style.space(2)
          color: root.urgent
          opacity: 0.9
          anchors.verticalCenter: parent.verticalCenter
        }

        Text {
          textFormat: Text.PlainText
          text: strings.t("schedule.legendPeak")
          color: root.dim
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }
      }

      Row {
        spacing: Style.space(5)

        Rectangle {
          width: Style.space(8)
          height: Style.space(8)
          radius: Style.space(2)
          color: root.accent
          opacity: 0.55
          anchors.verticalCenter: parent.verticalCenter
        }

        Text {
          textFormat: Text.PlainText
          text: strings.t("schedule.legendOffPeak")
          color: root.dim
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }
      }

      Item { Layout.fillWidth: true }
    }

    Text {
      textFormat: Text.PlainText
      width: parent.width
      wrapMode: Text.WordWrap
      text: strings.t("schedule.hours")
      color: root.foreground
      font.family: Style.font.family
      font.pixelSize: Style.font.bodySmall
      font.bold: true
    }

    Text {
      textFormat: Text.PlainText
      width: parent.width
      wrapMode: Text.WordWrap
      text: strings.t("schedule.days")
      color: root.dim
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
    }

    Text {
      textFormat: Text.PlainText
      width: parent.width
      wrapMode: Text.WordWrap
      text: strings.t("schedule.note")
      color: root.dim
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
    }
  }
}
