import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons as Commons

// Logit bar widget.
//
// Displays a custom 3-bar confidence glyph (emerald / amber / rose) and live
// local-LLM status when active. Supports horizontal and vertical bars.
//
//   Left-click    toggle the interactive Logit Branch Graph overlay
//   Right-click   open Stream X-Ray view
//   Middle-click  open A vs B Diff view
Item {
  id: root

  property var bar: null
  property string moduleName: "newtorob.logit"
  property var settings: ({})

  readonly property bool isVertical: !!(bar && bar.vertical)
  readonly property bool showLabel: (settings && settings.showLabel !== undefined)
    ? settings.showLabel === true
    : true
  readonly property bool wantText: showLabel && !isVertical

  readonly property color fg: bar ? bar.foreground : Commons.Color.foreground
  readonly property color accentColor: Commons.Color.accent
  readonly property color bgColor: Commons.Color.menu.background
  readonly property bool isLightTheme: (bgColor.r * 0.299 + bgColor.g * 0.587 + bgColor.b * 0.114) > 0.5
  readonly property color highColor: isLightTheme ? "#15803d" : "#9ece6a"
  readonly property color medColor: isLightTheme ? "#b45309" : "#e0af68"
  readonly property color lowColor: isLightTheme ? "#be123c" : "#f7768e"
  readonly property color forkColor: isLightTheme ? "#7c3aed" : "#bb9af7"

  readonly property string statePath: Quickshell.env("HOME") + "/.local/state/omarchy-logit/state.json"
  readonly property int maxStateBytes: 4096

  property bool serverOnline: false
  property string backend: ""
  property string modelName: ""
  property real lastTps: 0
  property int branchCount: 1
  property bool streaming: false

  implicitWidth: isVertical ? (bar ? bar.barSize : 28) : Math.max(26, hRow.implicitWidth + 12)
  implicitHeight: isVertical ? Math.max(28, vCol.implicitHeight + 8) : (bar ? bar.barSize : 26)

  function clampInt(v, lo, hi) {
    var n = Math.floor(Number(v))
    if (!isFinite(n)) return lo
    return Math.max(lo, Math.min(hi, n))
  }

  function clampReal(v, lo, hi) {
    var n = Number(v)
    if (!isFinite(n)) return lo
    return Math.max(lo, Math.min(hi, n))
  }

  function parseState(raw) {
    var text = String(raw || "")
    if (text.length === 0 || text.length >= root.maxStateBytes) return
    try {
      var obj = JSON.parse(text)
      if (!obj || typeof obj !== "object") return
      root.serverOnline = obj.serverOnline === true
      root.backend = String(obj.backend || "").slice(0, 32)
      root.modelName = String(obj.modelName || "").slice(0, 48)
      root.lastTps = root.clampReal(obj.lastTps, 0, 9999)
      root.branchCount = root.clampInt(obj.branchCount, 1, 64)
      root.streaming = obj.streaming === true
    } catch (e) {}
  }

  FileView {
    id: stateFile
    path: root.statePath
    watchChanges: true
    printErrors: false
    onLoaded: root.parseState(text())
    onFileChanged: reload()
  }

  Timer {
    interval: 4000
    running: true
    repeat: true
    onTriggered: stateFile.reload()
  }

  function summonPayload(action, view) {
    var rawId = root.moduleName !== "" ? String(root.moduleName) : "newtorob.logit"
    var id = rawId.replace(/[^A-Za-z0-9._-]/g, "")
    if (id === "") id = "newtorob.logit"
    if (!root.bar) return
    if (action === "toggle") {
      root.bar.run("omarchy-shell shell toggle " + id)
      return
    }
    var payload = view ? ('{"action":"' + action + '","view":"' + view + '"}') : ('{"action":"' + action + '"}')
    root.bar.run("omarchy-shell shell summon " + id + " '" + payload + "'")
  }

  function tooltipText() {
    var lines = ["Logit — Local LLM Confidence & Branch Graph"]
    if (root.serverOnline) {
      lines.push("Connected: " + root.backend + (root.modelName !== "" ? (" · " + root.modelName) : ""))
    } else {
      lines.push("Loopback auto-detect (127.0.0.1) + Interactive Sandbox")
    }
    if (root.lastTps > 0.1) {
      lines.push("Last decode: " + root.lastTps.toFixed(1) + " tok/s  ·  " + root.branchCount + (root.branchCount === 1 ? " branch" : " branches"))
    }
    lines.push("Left-click: Branch Graph  ·  Right-click: Stream X-Ray  ·  Middle: A vs B Diff")
    return lines.join("\n")
  }

  // Custom 3-bar token-probability glyph (zero icon font required)
  component LogitGlyph: Item {
    width: 14
    height: 12

    Rectangle {
      x: 0; y: 0; width: 3.5; height: 12; radius: 1.5
      color: root.highColor
      opacity: root.serverOnline || root.streaming ? 1.0 : 0.88
    }
    Rectangle {
      x: 5; y: 3; width: 3.5; height: 9; radius: 1.5
      color: root.medColor
      opacity: root.serverOnline || root.streaming ? 1.0 : 0.85
    }
    Rectangle {
      x: 10; y: 6.5; width: 3.5; height: 5.5; radius: 1.5
      color: root.streaming ? root.forkColor : root.lowColor
      opacity: 0.92
    }
  }

  Row {
    id: hRow
    visible: !root.isVertical
    anchors.centerIn: parent
    spacing: root.wantText ? 6 : 0

    LogitGlyph {
      anchors.verticalCenter: parent.verticalCenter
    }

    Text {
      visible: root.wantText
      anchors.verticalCenter: parent.verticalCenter
      text: {
        if (root.streaming) return "Logit · live"
        if (root.serverOnline && root.lastTps >= 1) return "Logit · " + Math.round(root.lastTps) + " t/s"
        if (root.branchCount > 1) return "Logit · " + root.branchCount + " br"
        return "Logit"
      }
      textFormat: Text.PlainText
      color: root.streaming ? root.forkColor : (root.serverOnline ? root.highColor : root.fg)
      opacity: (root.serverOnline || root.streaming || root.branchCount > 1) ? 1.0 : 0.88
      font.family: bar ? bar.fontFamily : Commons.Style.font.menuFamily
      font.pixelSize: 12
      font.weight: (root.streaming || root.serverOnline) ? Font.Medium : Font.Normal
    }
  }

  Column {
    id: vCol
    visible: root.isVertical
    anchors.centerIn: parent
    spacing: 2

    LogitGlyph {
      anchors.horizontalCenter: parent.horizontalCenter
    }

    Text {
      visible: root.branchCount > 1 || root.streaming
      anchors.horizontalCenter: parent.horizontalCenter
      text: root.streaming ? "live" : (root.branchCount + "br")
      textFormat: Text.PlainText
      color: root.forkColor
      font.family: bar ? bar.fontFamily : Commons.Style.font.menuFamily
      font.pixelSize: 9
      font.weight: Font.DemiBold
    }
  }

  MouseArea {
    anchors.fill: parent
    hoverEnabled: true
    acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton

    onEntered: if (root.bar) root.bar.showTooltip(root, root.tooltipText())
    onExited: if (root.bar) root.bar.hideTooltip(root)

    onClicked: function (mouse) {
      if (mouse.button === Qt.MiddleButton) {
        root.summonPayload("open", "diff")
        return
      }
      if (mouse.button === Qt.RightButton) {
        root.summonPayload("open", "stream")
        return
      }
      root.summonPayload("toggle", "")
    }
  }
}
