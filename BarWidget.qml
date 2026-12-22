import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

BarWidget {
  id: root
  moduleName: "avokad.deepseek"

  // State kept on the root so the preview tool can render every state with
  // --set without making a network request (nothing starts until a bar exists).
  property real nowMs: Date.now()
  property var balances: []
  property bool balanceAvailable: false
  property string keySource: "none"
  property bool fetchBusy: false
  property string fetchError: ""
  property int fetchStatus: 0
  property real lastUpdatedMs: 0
  property bool keyFormOpen: false
  property string keyInput: ""
  property string keyError: ""
  property bool keyBusy: false
  property bool popupOpen: false

  property bool fetchQueued: false
  property bool started: false
  property real lastAttemptMs: 0

  readonly property bool live: root.bar !== null
  readonly property bool autoRefresh: root.setting("autoRefresh", true) !== false
  readonly property int refreshIntervalSec: {
    var value = Number(root.setting("refreshIntervalSec", 900))
    if (!isFinite(value)) return 900
    return Math.max(60, Math.min(3600, Math.round(value)))
  }
  readonly property bool readStoredKeys: root.setting("readStoredKeys", true) !== false
  readonly property string preferredCurrency: {
    var value = String(root.setting("currency", "auto") || "auto").trim().toUpperCase()
    return value === "USD" || value === "CNY" ? value : "auto"
  }
  readonly property var schedule: Model.scheduleAt(root.nowMs)
  readonly property bool isPeak: root.schedule.peak
  readonly property var primaryBalance: Model.selectPrimaryBalance(root.balances, root.preferredCurrency)
  readonly property string helperPath: decodeURIComponent(String(Qt.resolvedUrl("deepseek_balance.py")).replace(/^file:\/\//, ""))

  readonly property string balanceText: {
    if (root.primaryBalance) return Model.formatMoney(root.primaryBalance.total, root.primaryBalance.currency, Commons.I18n.formatNumber)
    if (root.fetchBusy) return strings.t("bar.loading")
    return strings.t("bar.noBalance")
  }
  readonly property string updatedTimeText: {
    if (!root.lastUpdatedMs) return ""
    var locale = Qt.locale(Commons.I18n.formatLocale)
    return locale.toString(new Date(root.lastUpdatedMs), "HH:mm")
  }
  readonly property string fetchErrorText: root.fetchError === "" ? "" : root.errorText(root.fetchError, root.fetchStatus)
  readonly property string keyErrorText: root.keyError === "" ? "" : root.errorText(root.keyError, 0)
  readonly property string tooltipBalanceText: {
    if (root.primaryBalance) return Model.formatMoney(root.primaryBalance.total, root.primaryBalance.currency, Commons.I18n.formatNumber)
    if (root.fetchBusy) return strings.t("tooltip.balanceLoading")
    return strings.t("tooltip.noBalance")
  }
  readonly property string transitionText: {
    var duration = root.formatDuration(Math.max(0, root.schedule.nextChange - root.nowMs))
    return root.isPeak ? strings.t("status.peakEnds").arg(duration) : strings.t("status.nextPeak").arg(duration)
  }
  readonly property string tooltipText: {
    var key = root.isPeak ? "tooltip.peak" : "tooltip.offPeak"
    return strings.t(key).arg(root.tooltipBalanceText).arg(root.transitionText)
  }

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

  function errorText(code, status) {
    switch (String(code || "")) {
      case "no_key": return strings.t("error.noKey")
      case "auth": return strings.t("error.auth")
      case "network": return strings.t("error.network")
      case "http": return strings.t("error.http").arg(Commons.I18n.formatNumber(status > 0 ? status : 0))
      case "rate_limit": return strings.t("error.rateLimit")
      case "invalid_response": return strings.t("error.invalidResponse")
      case "too_large": return strings.t("error.tooLarge")
      case "invalid_key": return strings.t("error.keyInvalid")
      case "save_failed": return strings.t("error.keySave")
      default: return strings.t("error.generic")
    }
  }

  function formatDuration(ms) {
    var parts = Model.durationParts(ms)
    var fmt = Commons.I18n.formatNumber
    if (parts.days > 0) return strings.t("duration.daysHours").arg(fmt(parts.days)).arg(fmt(parts.hours))
    if (parts.hours > 0) return strings.t("duration.hoursMinutes").arg(fmt(parts.hours)).arg(fmt(parts.minutes))
    return strings.t("duration.minutes").arg(fmt(parts.minutes))
  }

  // ------------------------------------------------------------------- timers

  function startIfReady() {
    if (root.started || !root.live) return
    root.started = true
    root.nowMs = Date.now()
    root.fetchBalance(false)
  }

  onBarChanged: root.startIfReady()
  Component.onCompleted: root.startIfReady()

  onReadStoredKeysChanged: {
    if (!root.started) return
    root.lastAttemptMs = 0
    root.fetchBalance(true)
  }

  Timer {
    id: scheduleTimer
    repeat: false
    running: root.live
    interval: Math.max(500, Math.min(1800000, root.schedule.nextChange - root.nowMs + 100))
    onTriggered: {
      root.nowMs = Date.now()
      if (root.live) scheduleTimer.restart()
    }
  }

  Timer {
    id: countdownTimer
    interval: 1000
    repeat: true
    running: root.live && root.popupOpen
    onTriggered: root.nowMs = Date.now()
  }

  Timer {
    id: balanceTimer
    interval: root.refreshIntervalSec * 1000
    repeat: true
    running: root.live && root.autoRefresh
    onTriggered: root.fetchBalance(false)
  }

  Timer {
    id: retryTimer
    interval: 60000
    repeat: false
    onTriggered: if (root.live && root.autoRefresh) root.fetchBalance(false)
  }

  // --------------------------------------------------------------- balance IPC

  function fetchBalance(manual) {
    if (!root.live) return
    if (fetchProc.running) {
      root.fetchQueued = true
      return
    }
    var now = Date.now()
    if (!manual && root.lastAttemptMs > 0 && now - root.lastAttemptMs < 2000) return
    root.fetchBusy = true
    root.lastAttemptMs = now
    fetchProc.result = null
    fetchProc.command = ["/usr/bin/python3", root.helperPath, "balance", root.readStoredKeys ? "1" : "0"]
    fetchProc.running = true
  }

  function refresh() {
    root.fetchBalance(true)
  }

  function finishFetch(parsed) {
    root.fetchBusy = false
    if (parsed && parsed.ok) {
      root.balances = parsed.balances
      root.balanceAvailable = parsed.available
      root.keySource = parsed.keySource
      root.fetchError = ""
      root.fetchStatus = 0
      root.lastUpdatedMs = Date.now()
      retryTimer.stop()
    } else {
      var error = parsed && parsed.error ? parsed.error : "internal"
      root.fetchError = error
      root.fetchStatus = parsed && parsed.status ? parsed.status : 0
      root.keySource = parsed && parsed.keySource ? parsed.keySource : root.keySource
      if (error === "no_key") {
        root.balances = []
        root.balanceAvailable = false
        root.lastUpdatedMs = 0
        if (!root.keyFormOpen) root.openKeyForm()
      } else if (root.live && root.autoRefresh && error === "network" && !retryTimer.running) {
        retryTimer.restart()
      }
    }
    if (root.fetchQueued) {
      root.fetchQueued = false
      Qt.callLater(function() { if (root.live) root.fetchBalance(true) })
    }
  }

  Process {
    id: fetchProc
    property var result: null
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: fetchProc.result = Model.parseBalancePayload(text)
    }
    stderr: StdioCollector { waitForEnd: true }
    onExited: function(exitCode) {
      var parsed = fetchProc.result
      if (exitCode !== 0 && (!parsed || !parsed.ok)) {
        parsed = { ok: false, error: "internal", status: 0, keySource: root.keySource, balances: [] }
      } else if (!parsed) {
        parsed = Model.parseBalancePayload("")
      }
      root.finishFetch(parsed)
    }
  }

  // ------------------------------------------------------------- popup action

  function openPopup() {
    if (root.popupOpen) return
    root.popupOpen = true
    if (root.keyFormOpen) Qt.callLater(function() { popupContent.focusKeyField() })
    if (!root.started || root.lastAttemptMs === 0 || Date.now() - root.lastAttemptMs > 15000)
      root.fetchBalance(false)
  }

  function close() {
    if (!root.popupOpen) return
    root.popupOpen = false
    if (root.bar) root.bar.hideTooltip(button)
  }

  function togglePopup() {
    if (root.popupOpen) root.close()
    else root.openPopup()
  }

  // -------------------------------------------------------------- key actions

  function openKeyForm() {
    root.keyInput = ""
    root.keyError = ""
    root.keyFormOpen = true
    if (root.popupOpen) Qt.callLater(function() { popupContent.focusKeyField() })
  }

  function closeKeyForm() {
    if (root.keyBusy) return
    root.keyFormOpen = false
    root.keyInput = ""
    root.keyError = ""
  }

  function saveKey() {
    if (!root.live || root.keyBusy) return
    var key = String(root.keyInput || "").trim()
    if (key.length < 8 || key.length > 512 || /[^\x21-\x7e]/.test(key)) {
      root.keyError = "invalid_key"
      return
    }
    root.keyError = ""
    root.keyBusy = true
    saveProc.result = null
    saveProc.pendingKey = key
    saveProc.stdinEnabled = true
    saveProc.command = ["/usr/bin/python3", root.helperPath, "save-key"]
    saveProc.running = true
  }

  function forgetKey() {
    if (!root.live || root.keyBusy) return
    root.keyError = ""
    root.keyBusy = true
    forgetProc.result = null
    forgetProc.command = ["/usr/bin/python3", root.helperPath, "forget-key"]
    forgetProc.running = true
  }

  function finishKeyAction(action, exitCode) {
    root.keyBusy = false
    var proc = action === "save" ? saveProc : forgetProc
    var result = proc.result
    if (exitCode !== 0 && (!result || !result.ok)) result = { ok: false, error: "save_failed", removed: false }
    if (!result) result = { ok: false, error: "save_failed", removed: false }
    if (result.ok) {
      root.keyError = ""
      root.keyInput = ""
      root.keyFormOpen = false
      root.keySource = action === "save" ? "saved" : "none"
      root.fetchError = ""
      root.fetchStatus = 0
      root.lastAttemptMs = 0
      root.fetchBalance(true)
    } else {
      root.keyError = result.error === "invalid_key" ? "invalid_key" : "save_failed"
      if (root.popupOpen) Qt.callLater(function() { popupContent.focusKeyField() })
    }
  }

  Process {
    id: saveProc
    property var result: null
    property string pendingKey: ""
    stdinEnabled: true
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: saveProc.result = Model.parseKeyActionPayload(text)
    }
    stderr: StdioCollector { waitForEnd: true }
    onStarted: {
      if (stdinEnabled) {
        write(pendingKey + "\n")
        pendingKey = ""
        stdinEnabled = false
      }
    }
    onExited: function(exitCode) { root.finishKeyAction("save", exitCode) }
  }

  Process {
    id: forgetProc
    property var result: null
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: forgetProc.result = Model.parseKeyActionPayload(text)
    }
    stderr: StdioCollector { waitForEnd: true }
    onExited: function(exitCode) { root.finishKeyAction("forget", exitCode) }
  }

  ShellIpc {
    target: "avokad.deepseek"

    function refresh(): string {
      root.broadcast("refresh")
      return "ok"
    }

    function open(): void { root.broadcast("openPopup") }
    function close(): void { root.broadcast("close") }
    function toggle(): void { root.broadcast("togglePopup") }
  }

  // ---------------------------------------------------------------------- UI

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Component {
    id: logoComponent

    // The whale is brand blue off-peak and red during peak hours, so the logo
    // itself carries the pricing state. The balance label stays in the bar
    // foreground, at the same font size as the clock.
    Image {
      source: root.isPeak ? Qt.resolvedUrl("assets/deepseek-red.svg") : Qt.resolvedUrl("assets/deepseek.svg")
      sourceSize.width: Math.round(Style.bar.iconSize * 2)
      sourceSize.height: Math.round(Style.bar.iconSize * 2)
      width: Style.bar.iconSize
      height: Style.bar.iconSize
      fillMode: Image.PreserveAspectFit
      smooth: true
    }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: ""
    labelText: root.vertical ? "" : root.balanceText
    iconComponent: logoComponent
    // Match the clock's WidgetButton text size (Style.font.body); the default
    // BarIconButton size is the larger icon-font size meant for glyph labels.
    fontSize: root.vertical ? Style.bar.iconFont : Style.font.body
    tooltipText: root.tooltipText

    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) root.refresh()
      else root.togglePopup()
    }
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(368))
    contentHeight: popup.fittedContentHeight(popupContent.implicitHeight)

    PopupContent {
      id: popupContent
      host: root
      width: parent.width
    }
  }
}
