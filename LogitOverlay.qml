import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland
import QtQuick
import QtQuick.Effects
import qs.Commons as Commons
import "SandboxData.js" as Sandbox

// LogitOverlay — Live visual token-confidence & branching multiverse debugger
// for local LLMs on Omarchy.
//
// Three live views (1 / 2 / 3):
//   1. Branch Graph  — interactive multi-level glowing probability tree with
//                      clickable ghost runner-up forks
//   2. Stream X-Ray  — flowing confidence-tinted tokens + entropy waveform +
//                      Jump to Riskiest Token
//   3. A vs B Diff   — side-by-side live model/temperature/quant divergence
//
// Strictly loopback-only (127.0.0.1 / ::1) via logit_helper.py (Python stdlib),
// with zero cloud egress, zero temp files, and an interactive Sandbox when no
// local server is running yet.
Item {
  id: root

  property var shell: null
  property var manifest: null

  property bool opened: false
  property string viewMode: "graph"       // "graph" | "stream" | "diff"
  property bool liveServerMode: false
  property bool useSandbox: true

  // Loopback server discovery & silicon telemetry
  property var servers: []
  property var activeServer: null
  property string activeModel: ""
  property string activeModelB: ""
  property string customEndpointError: ""

  property real ramUsedMb: 0
  property real ramTotalMb: 0
  property real gpuVramUsedMb: 0
  property real gpuVramTotalMb: 0
  property real modelVramMb: 0
  property string gpuName: ""
  property real kvFillPct: 0
  property int nCtx: 0
  property var wattsVal: null
  property var tempCVal: null

  // Active inference & branching tree state
  property string presetKey: "rails"
  property string promptInputText: "Single-node Rails 8 production app: SQLite or PostgreSQL?"
  property real temperature: 0.70
  property int branchSeq: 0
  property var branches: []
  property string activeBranchId: ""
  property int selectedTokenIndex: 0
  property bool isStreaming: false
  property real lastTtftMs: 0
  property real lastTps: 0
  property var tpsHistory: [38, 41, 43, 44, 42, 45, 44, 46, 43, 44]
  property bool missingLogprobsNotice: false

  // A vs B Diff state
  property var diffTokensA: []
  property var diffTokensB: []
  property bool diffStreamingA: false
  property bool diffStreamingB: false
  property string diffLabelA: "Q8_0 (sharp)"
  property string diffLabelB: "Q2_K (aggressive)"
  property real diffTpsA: 31.4
  property real diffTpsB: 54.8

  // Sandbox playback queue state
  property var _sbPendingTokens: []
  property string _sbTargetBranchId: ""
  property var _sbDiffQueueA: []
  property var _sbDiffQueueB: []

  // Status toast
  property string statusToast: ""
  property bool toastVisible: false

  property var _activeScreen: Quickshell.screens.length > 0 ? Quickshell.screens[0] : null
  readonly property string stateDir: Quickshell.env("HOME") + "/.local/state/omarchy-logit"
  readonly property string statePath: stateDir + "/state.json"
  readonly property string helperScriptPath: {
    var u = String(Qt.resolvedUrl("logit_helper.py"))
    return u.indexOf("file://") === 0 ? u.substring(7) : u
  }
  readonly property int maxMetaBytes: 262144

  // ---- Reactive user settings from shell.barConfig ----
  readonly property var widgetSettings: {
    var cfg = root.shell && root.shell.barConfig ? root.shell.barConfig : null
    var layout = cfg && cfg.layout ? cfg.layout : null
    var sections = ["left", "center", "right"]
    var targetId = root.manifest && root.manifest.id ? String(root.manifest.id) : "newtorob.logit"
    if (layout) {
      for (var s = 0; s < sections.length; s++) {
        var arr = layout[sections[s]]
        if (!Array.isArray(arr)) continue
        for (var i = 0; i < arr.length; i++) {
          if (arr[i] && String(arr[i].id || "") === targetId) return arr[i]
        }
      }
    }
    return ({})
  }

  readonly property string defaultView: {
    var v = String(widgetSettings.defaultView || "graph")
    return (v === "stream" || v === "diff") ? v : "graph"
  }
  readonly property string customEndpointUrl: String(widgetSettings.endpointUrl || "").trim()
  readonly property real defaultTemp: {
    var n = Number(widgetSettings.temperaturePct)
    return (isFinite(n) && n >= 10 && n <= 140) ? (Math.round(n) / 100.0) : 0.70
  }
  readonly property int maxTokensSetting: {
    var n = Math.floor(Number(widgetSettings.maxTokens))
    return (isFinite(n) && n >= 32) ? Math.min(256, n) : 96
  }

  // ---- All-4-edge bar clearance ----
  readonly property string barPosition: (root.shell && root.shell.bar && root.shell.bar.position)
    ? String(root.shell.bar.position) : "top"
  readonly property real barSize: (root.shell && root.shell.bar && !root.shell.bar.barHidden && root.shell.bar.barSize > 0)
    ? Number(root.shell.bar.barSize) : 0
  readonly property real barTop: barPosition === "top" ? barSize : 0
  readonly property real barBottom: barPosition === "bottom" ? barSize : 0
  readonly property real barLeft: barPosition === "left" ? barSize : 0
  readonly property real barRight: barPosition === "right" ? barSize : 0

  // ---- Adaptive Dark/Light Omarchy Theme Tokens ----
  readonly property color bgColor: Commons.Color.menu.background
  readonly property color fgColor: Commons.Color.menu.text
  readonly property color borderColor: Commons.Color.menu.border
  readonly property color scrimColor: Commons.Color.menu.scrim
  readonly property color accentColor: Commons.Color.accent
  readonly property color urgentColor: Commons.Color.urgent
  readonly property bool isLightTheme: (bgColor.r * 0.299 + bgColor.g * 0.587 + bgColor.b * 0.114) > 0.5
  readonly property color highColor: isLightTheme ? "#15803d" : "#9ece6a"
  readonly property color medColor: isLightTheme ? "#b45309" : "#e0af68"
  readonly property color lowColor: isLightTheme ? "#be123c" : "#f7768e"
  readonly property color forkColor: isLightTheme ? "#7c3aed" : "#bb9af7"
  readonly property color cyanColor: isLightTheme ? "#0284c7" : "#7dcfff"
  readonly property string uiFont: Commons.Style.font.menuFamily

  // ---- Derived Active Branch & Selected Token ----
  readonly property var activeBranch: {
    for (var i = 0; i < root.branches.length; i++) {
      if (root.branches[i].id === root.activeBranchId) return root.branches[i]
    }
    return root.branches.length > 0 ? root.branches[0] : null
  }

  readonly property var activeTokens: root.activeBranch && Array.isArray(root.activeBranch.tokens)
    ? root.activeBranch.tokens : []

  readonly property var selectedToken: {
    var toks = root.activeTokens
    if (toks.length === 0) return null
    var idx = Math.max(0, Math.min(toks.length - 1, root.selectedTokenIndex))
    return toks[idx]
  }

  readonly property real activePerplexity: {
    var toks = root.activeTokens
    if (toks.length === 0) return 0
    var sumNll = 0
    var cnt = 0
    for (var i = 0; i < toks.length; i++) {
      if (toks[i] && toks[i].hasLogprobs !== false) {
        sumNll += -Number(toks[i].logprob || 0)
        cnt++
      }
    }
    return cnt > 0 ? Math.exp(sumNll / cnt) : 1.0
  }

  readonly property int activeRiskCount: {
    var toks = root.activeTokens
    var c = 0
    for (var i = 0; i < toks.length; i++) {
      if (toks[i] && Number(toks[i].prob || 1) < 0.45) c++
    }
    return c
  }

  FileView {
    id: stateWriter
    path: root.statePath
    atomicWrites: true
    printErrors: false
  }

  // -------------------------------------------------------------------------
  // Lifecycle — Omarchy shell overlay contract
  // -------------------------------------------------------------------------

  Component.onCompleted: {
    root.temperature = root.defaultTemp
    root.triggerProbe()
  }

  Component.onDestruction: {
    root.stopAllProcesses()
  }

  function open(payloadJson) {
    var action = "open"
    var requestedView = ""
    var requestedPreset = ""
    var requestedBranch = ""
    var requestedAlt = ""
    if (payloadJson && String(payloadJson).trim() !== "") {
      try {
        var obj = JSON.parse(String(payloadJson))
        if (obj && typeof obj === "object") {
          if (obj.action) action = String(obj.action)
          if (obj.view) requestedView = String(obj.view)
          if (obj.preset) requestedPreset = String(obj.preset)
          if (obj.branchId) requestedBranch = String(obj.branchId)
          if (obj.alt) requestedAlt = String(obj.alt)
        }
      } catch (e) {}
    }

    if (action === "fork") {
      if (root.opened) {
        if (requestedBranch !== "") root.activeBranchId = requestedBranch
        if (requestedAlt !== "") {
          var targetIdx = root.selectedTokenIndex
          var curB = root.activeBranch
          if (curB && Array.isArray(curB.tokens)) {
            for (var fi = 0; fi < curB.tokens.length; fi++) {
              var cs = curB.tokens[fi].cands
              if (!Array.isArray(cs)) continue
              for (var ci = 0; ci < cs.length; ci++) {
                if (cs[ci].text === requestedAlt && curB.tokens[fi].text !== requestedAlt) {
                  targetIdx = fi
                  break
                }
              }
              if (targetIdx === fi) break
            }
          }
          root.forkFromToken(root.activeBranchId, targetIdx, requestedAlt)
        } else {
          root.forkNextRunnerUp()
        }
      }
      return
    }
    if (action === "expandAll") {
      if (root.opened) root.expandSandboxForks()
      return
    }
    if (action === "preset" && requestedPreset !== "") {
      root.loadPreset(requestedPreset)
      return
    }

    if (requestedView === "graph" || requestedView === "stream" || requestedView === "diff") {
      root.viewMode = requestedView
    } else if (!root.opened) {
      root.viewMode = root.defaultView
    }

    root.resolveFocusedScreen()
    root.opened = true
    root.triggerProbe()
    telemetryTimer.restart()

    if (root.branches.length === 0) {
      root.runCurrentPrompt()
    } else if (root.viewMode === "diff" && root.diffTokensA.length === 0) {
      root.runDiffRace()
    }
  }

  function close() {
    root.opened = false
    telemetryTimer.stop()
    root.stopAllProcesses()
    root.syncStateFile()
  }

  function resolveFocusedScreen() {
    var mon = Hyprland.focusedMonitor
    var screens = Quickshell.screens
    if (mon) {
      for (var i = 0; i < screens.length; i++) {
        if (screens[i] && screens[i].name === mon.name) {
          root._activeScreen = screens[i]
          return
        }
      }
    }
    if (screens.length > 0) root._activeScreen = screens[0]
  }

  function showToast(msg) {
    root.statusToast = String(msg || "")
    root.toastVisible = true
    toastTimer.restart()
  }

  Timer {
    id: toastTimer
    interval: 2800
    onTriggered: root.toastVisible = false
  }

  function syncStateFile() {
    stateWriter.setText(JSON.stringify({
      serverOnline: root.liveServerMode && !root.useSandbox,
      backend: root.activeServer ? String(root.activeServer.backend || "").slice(0, 32) : "",
      modelName: String(root.activeModel || "").slice(0, 48),
      lastTps: Math.round(root.lastTps * 10) / 10,
      branchCount: Math.max(1, Math.min(64, root.branches.length)),
      streaming: root.isStreaming
    }))
  }

  function forceKillProcess(proc) {
    if (!proc || !proc.running) return
    if (typeof proc.signal === "function") {
      try { proc.signal(9) } catch (e) {}
    }
    proc.running = false
  }

  // -------------------------------------------------------------------------
  // Loopback Server Probe & Silicon Telemetry (strictly read-only)
  // -------------------------------------------------------------------------

  Timer {
    id: telemetryTimer
    interval: 3500
    running: root.opened
    repeat: true
    onTriggered: root.triggerProbe()
  }

  Timer {
    id: probeWatchdog
    interval: 5500
    onTriggered: {
      if (probeProc.running) {
        probeProc.aborted = true
        probeProc.running = false
        probeForceKill.restart()
      }
    }
  }

  Timer {
    id: probeForceKill
    interval: 500
    onTriggered: root.forceKillProcess(probeProc)
  }

  Timer {
    id: probeRestartTimer
    interval: 20
    onTriggered: {
      if (!probeProc.running && probeProc.queuedStdin !== "" && root.opened) {
        var nextPayload = probeProc.queuedStdin
        probeProc.queuedStdin = ""
        root._launchProbe(nextPayload)
      }
    }
  }

  function _launchProbe(payloadStr) {
    probeRestartTimer.stop()
    probeForceKill.stop()
    probeProc.aborted = false
    probeProc.pendingStdin = payloadStr
    probeProc.command = ["python3", root.helperScriptPath, "probe"]
    probeProc.stdinEnabled = true
    probeWatchdog.restart()
    probeProc.running = true
  }

  function triggerProbe() {
    var payloadStr = JSON.stringify({ endpointUrl: root.customEndpointUrl })
    if (probeProc.running) {
      probeProc.queuedStdin = payloadStr
      return
    }
    root._launchProbe(payloadStr)
  }

  Process {
    id: probeProc
    property string pendingStdin: ""
    property string queuedStdin: ""
    property bool aborted: false
    stdinEnabled: true

    onStarted: {
      if (pendingStdin !== "") {
        write(pendingStdin)
        pendingStdin = ""
      }
      stdinEnabled = false
    }

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (probeProc.aborted) return
        var raw = String(text || "").trim()
        if (raw.length === 0 || raw.length >= root.maxMetaBytes) return
        try {
          var res = JSON.parse(raw)
          if (res && res.ok === true) root.applyProbeResult(res)
        } catch (e) {}
      }
    }

    onExited: {
      probeWatchdog.stop()
      probeForceKill.stop()
      if (probeProc.queuedStdin !== "" && root.opened) {
        probeRestartTimer.restart()
      }
    }
  }

  function applyProbeResult(res) {
    root.customEndpointError = String(res.customError || "")
    if (res.silicon) {
      root.ramUsedMb = Number(res.silicon.ramUsedMb || 0)
      root.ramTotalMb = Number(res.silicon.ramTotalMb || 0)
      root.gpuVramUsedMb = Number(res.silicon.gpuVramUsedMb || 0)
      root.gpuVramTotalMb = Number(res.silicon.gpuVramTotalMb || 0)
      root.modelVramMb = Number(res.silicon.modelVramMb || 0)
      root.gpuName = String(res.silicon.gpuName || "GPU")
      root.kvFillPct = Number(res.silicon.kvFillPct || 0)
      root.nCtx = Number(res.silicon.nCtx || 0)
      root.wattsVal = (res.silicon.watts !== undefined && res.silicon.watts !== null) ? Number(res.silicon.watts) : null
      root.tempCVal = (res.silicon.tempC !== undefined && res.silicon.tempC !== null) ? Number(res.silicon.tempC) : null
    }

    var srvList = Array.isArray(res.servers) ? res.servers : []
    root.servers = srvList
    var wasOnline = root.liveServerMode
    if (srvList.length > 0) {
      root.liveServerMode = true
      var chosen = res.activeServer || srvList[0]
      // Keep user's current server selection if still present
      if (root.activeServer) {
        for (var i = 0; i < srvList.length; i++) {
          if (srvList[i].url === root.activeServer.url) { chosen = srvList[i]; break }
        }
      }
      root.activeServer = chosen
      if (!wasOnline) {
        root.useSandbox = false
        root.showToast("Connected to local " + chosen.backend + " on " + chosen.url)
      }
      var models = Array.isArray(chosen.models) ? chosen.models : []
      if (root.activeModel === "" || models.indexOf(root.activeModel) === -1) {
        root.activeModel = chosen.activeModel || (models.length > 0 ? models[0] : "local-model")
      }
      if (models.length >= 2) {
        root.activeModelB = (models[0] === root.activeModel) ? models[1] : models[0]
      } else {
        root.activeModelB = root.activeModel
      }
    } else {
      root.liveServerMode = false
      root.activeServer = null
      root.useSandbox = true
      if (root.customEndpointError !== "") root.showToast(root.customEndpointError)
    }
    root.syncStateFile()
  }

  function cycleModel() {
    if (!root.activeServer || !Array.isArray(root.activeServer.models) || root.activeServer.models.length < 2) {
      root.toggleSandboxMode()
      return
    }
    var models = root.activeServer.models
    var idx = models.indexOf(root.activeModel)
    var next = models[(idx + 1) % models.length]
    root.activeModel = next
    root.showToast("Model: " + next)
    root.syncStateFile()
  }

  function toggleSandboxMode() {
    if (!root.liveServerMode) {
      root.triggerProbe()
      root.showToast("Scanning 127.0.0.1 for llama-server / Ollama / LM Studio / vLLM…")
      return
    }
    root.useSandbox = !root.useSandbox
    root.showToast(root.useSandbox ? "Switched to Interactive Sandbox" : ("Live mode: " + root.activeServer.backend))
    root.runCurrentPrompt()
  }

  // -------------------------------------------------------------------------
  // Clipboard Grab (wl-paste) & Safe Copy (wl-copy via stdin)
  // -------------------------------------------------------------------------

  Timer {
    id: grabWatchdog
    interval: 3000
    onTriggered: {
      if (grabProc.running) {
        grabProc.aborted = true
        grabProc.running = false
        grabForceKill.restart()
        root.showToast("Clipboard grab timed out")
      }
    }
  }

  Timer {
    id: grabForceKill
    interval: 500
    onTriggered: root.forceKillProcess(grabProc)
  }

  Timer {
    id: grabRestartTimer
    interval: 20
    onTriggered: {
      if (!grabProc.running && grabProc.queuedGrab && root.opened) {
        grabProc.queuedGrab = false
        root._launchGrab()
      }
    }
  }

  function _launchGrab() {
    grabRestartTimer.stop()
    grabForceKill.stop()
    grabProc.queuedGrab = false
    grabProc.aborted = false
    grabProc.command = ["python3", root.helperScriptPath, "grab"]
    grabWatchdog.restart()
    grabProc.running = true
  }

  function grabDesktopSelection() {
    if (grabProc.running) {
      grabProc.queuedGrab = true
      grabProc.aborted = true
      grabProc.running = false
      grabForceKill.restart()
      return
    }
    root._launchGrab()
  }

  Process {
    id: grabProc
    property bool aborted: false
    property bool queuedGrab: false

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (grabProc.aborted) return
        var raw = String(text || "").trim()
        if (raw.length === 0 || raw.length >= 16384) {
          root.showToast("No selection or clipboard text found")
          return
        }
        try {
          var res = JSON.parse(raw)
          var txt = res && res.ok === true ? String(res.text || "").trim() : ""
          if (txt.length > 0) {
            root.promptInputText = txt.slice(0, 4000)
            promptField.text = root.promptInputText
            root.showToast("Grabbed selection (" + root.promptInputText.length + " chars)")
            root.runCurrentPrompt()
            return
          }
        } catch (e) {}
        root.showToast("No selection or clipboard text found")
      }
    }

    onExited: {
      grabWatchdog.stop()
      grabForceKill.stop()
      if (grabProc.queuedGrab && root.opened) {
        grabRestartTimer.restart()
      }
    }
  }

  Timer {
    id: copyWatchdog
    interval: 2500
    onTriggered: {
      if (copyProc.running) {
        copyProc.running = false
        copyForceKill.restart()
      }
    }
  }

  Timer {
    id: copyForceKill
    interval: 500
    onTriggered: root.forceKillProcess(copyProc)
  }

  function _launchCopy(textToCopy) {
    copyForceKill.stop()
    copyProc.pendingStdin = textToCopy
    copyProc.command = ["wl-copy"]
    copyProc.stdinEnabled = true
    copyWatchdog.restart()
    copyProc.running = true
  }

  function copyActiveBranchText() {
    var toks = root.activeTokens
    if (toks.length === 0) {
      root.showToast("Nothing to copy yet")
      return
    }
    var out = ""
    for (var i = 0; i < toks.length; i++) out += String(toks[i].text || "")
    var trimmed = out.trim()
    if (copyProc.running) {
      copyProc.queuedStdin = trimmed
      copyProc.running = false
      copyForceKill.restart()
    } else {
      root._launchCopy(trimmed)
    }
    root.showToast("Copied branch text (" + trimmed.length + " chars)")
  }

  Process {
    id: copyProc
    property string pendingStdin: ""
    property string queuedStdin: ""
    stdinEnabled: true
    onStarted: {
      if (pendingStdin !== "") {
        write(pendingStdin)
        pendingStdin = ""
      }
      stdinEnabled = false
    }
    onExited: {
      copyWatchdog.stop()
      copyForceKill.stop()
      if (copyProc.queuedStdin !== "") {
        var nextText = copyProc.queuedStdin
        copyProc.queuedStdin = ""
        root._launchCopy(nextText)
      }
    }
  }

  // -------------------------------------------------------------------------
  // Tree & Streaming Engine (Live Loopback SSE + Interactive Sandbox)
  // -------------------------------------------------------------------------

  function stopAllStreams() {
    sbStreamTimer.stop()
    sbDiffTimer.stop()
    streamWatchdog.stop()
    streamRestartTimer.stop()
    diffWatchdogA.stop()
    diffRestartTimerA.stop()
    diffWatchdogB.stop()
    diffRestartTimerB.stop()
    root._sbPendingTokens = []
    root._sbDiffQueueA = []
    root._sbDiffQueueB = []
    streamProc.queuedRequest = null
    streamProc.aborted = true
    if (streamProc.running) {
      streamProc.running = false
      streamForceKill.restart()
    }
    diffProcA.queuedStdin = ""
    diffProcA.aborted = true
    if (diffProcA.running) {
      diffProcA.running = false
      diffForceKillA.restart()
    }
    diffProcB.queuedStdin = ""
    diffProcB.aborted = true
    if (diffProcB.running) {
      diffProcB.running = false
      diffForceKillB.restart()
    }
    root.isStreaming = false
    root.diffStreamingA = false
    root.diffStreamingB = false
  }

  function stopAllProcesses() {
    root.stopAllStreams()
    probeWatchdog.stop()
    probeRestartTimer.stop()
    grabWatchdog.stop()
    grabRestartTimer.stop()
    copyWatchdog.stop()
    probeProc.queuedStdin = ""
    probeProc.aborted = true
    if (probeProc.running) {
      probeProc.running = false
      probeForceKill.restart()
    }
    grabProc.queuedGrab = false
    grabProc.aborted = true
    if (grabProc.running) {
      grabProc.running = false
      grabForceKill.restart()
    }
    copyProc.queuedStdin = ""
  }

  function loadPreset(key) {
    var p = Sandbox.getPreset(key)
    root.presetKey = p.key
    root.promptInputText = p.prompt
    if (promptField) promptField.text = p.prompt
    root.runCurrentPrompt()
  }

  function resetTree() {
    root.runCurrentPrompt()
  }

  function branchPrefixUpTo(branchId, exclusiveEndIdx) {
    var b = null
    for (var i = 0; i < root.branches.length; i++) {
      if (root.branches[i].id === branchId) { b = root.branches[i]; break }
    }
    if (!b || !Array.isArray(b.tokens)) return ""
    var out = ""
    var lim = Math.min(b.tokens.length, Math.max(0, exclusiveEndIdx))
    for (var j = 0; j < lim; j++) out += String(b.tokens[j].text || "")
    return out
  }

  function copyTokensSlice(branchId, exclusiveEndIdx) {
    var b = null
    for (var i = 0; i < root.branches.length; i++) {
      if (root.branches[i].id === branchId) { b = root.branches[i]; break }
    }
    if (!b || !Array.isArray(b.tokens)) return []
    return b.tokens.slice(0, Math.min(b.tokens.length, Math.max(0, exclusiveEndIdx)))
  }

  function appendTokenToBranch(branchId, tokObj) {
    var next = root.branches.slice()
    for (var i = 0; i < next.length; i++) {
      if (next[i].id === branchId) {
        if (next[i].tokens.length >= 256) return
        var bCopy = Object.assign({}, next[i])
        var tCopy = bCopy.tokens.slice()
        tCopy.push(tokObj)
        bCopy.tokens = tCopy
        next[i] = bCopy
        break
      }
    }
    root.branches = next
    if (branchGraph) branchGraph.repaint()
    if (waveformCanvas) waveformCanvas.requestPaint()
  }

  function pushTpsSample(val) {
    if (!isFinite(val) || val <= 0) return
    root.lastTps = val
    var arr = root.tpsHistory.slice()
    arr.push(val)
    if (arr.length > 20) arr = arr.slice(arr.length - 20)
    root.tpsHistory = arr
    if (sparkCanvas) sparkCanvas.requestPaint()
  }

  function runCurrentPrompt() {
    root.stopAllStreams()
    root.missingLogprobsNotice = false
    root.branchSeq = 1
    var rootId = "b0"
    var initBranch = {
      id: rootId,
      label: "Main",
      parentId: "",
      forkIndex: 0,
      forkText: "",
      depth: 0,
      tokens: []
    }
    root.branches = [initBranch]
    root.activeBranchId = rootId
    root.selectedTokenIndex = 0
    if (branchGraph) branchGraph.resetPan()

    if (root.liveServerMode && !root.useSandbox && root.activeServer) {
      root.startLiveStream(rootId, root.promptInputText, "", root.temperature)
    } else {
      // Sandbox playback
      var p = Sandbox.getPreset(root.presetKey)
      var seq = Sandbox.buildSandboxSequence(p.key, p.rootForkTok.t, root.temperature, 1.0)
      root._sbTargetBranchId = rootId
      root._sbPendingTokens = seq
      root.isStreaming = true
      root.lastTtftMs = 64
      sbStreamTimer.restart()
    }
    if (root.viewMode === "diff") root.runDiffRace()
    root.syncStateFile()
  }

  function forkFromToken(parentBranchId, tokIdx, altText) {
    // If an identical child fork already exists, just focus it!
    for (var e = 0; e < root.branches.length; e++) {
      var ex = root.branches[e]
      if (ex.parentId === parentBranchId && ex.forkIndex === tokIdx && ex.forkText === altText) {
        root.activeBranchId = ex.id
        root.selectedTokenIndex = tokIdx
        if (branchGraph) branchGraph.repaint()
        return
      }
    }

    if (root.branches.length >= 8) {
      root.showToast("Branch cap reached (8) — click Reset to start fresh")
      return
    }

    root.stopAllStreams()
    var parent = null
    for (var i = 0; i < root.branches.length; i++) {
      if (root.branches[i].id === parentBranchId) { parent = root.branches[i]; break }
    }
    if (!parent || tokIdx < 0 || tokIdx >= parent.tokens.length) return

    var srcTok = parent.tokens[tokIdx]
    var chosenCand = null
    if (srcTok && Array.isArray(srcTok.cands)) {
      for (var c = 0; c < srcTok.cands.length; c++) {
        if (srcTok.cands[c].text === altText) { chosenCand = srcTok.cands[c]; break }
      }
    }

    var prefixTokens = root.copyTokensSlice(parentBranchId, tokIdx)
    var forkedToken = {
      text: altText,
      prob: chosenCand ? chosenCand.prob : 0.25,
      logprob: chosenCand ? chosenCand.logprob : -1.38,
      entropy: srcTok ? srcTok.entropy : 1.0,
      margin: srcTok ? srcTok.margin : 0.1,
      hasLogprobs: srcTok ? srcTok.hasLogprobs : true,
      cands: srcTok && Array.isArray(srcTok.cands) ? srcTok.cands : []
    }
    prefixTokens.push(forkedToken)

    root.branchSeq++
    var newId = "b" + root.branchSeq
    var shortLbl = String(altText || "").trim()
    if (shortLbl === "") shortLbl = "fork-" + root.branchSeq
    if (shortLbl.length > 16) shortLbl = shortLbl.slice(0, 15) + "…"

    var newBranch = {
      id: newId,
      label: shortLbl,
      parentId: parentBranchId,
      forkIndex: tokIdx,
      forkText: altText,
      depth: (parent.depth || 0) + 1,
      tokens: prefixTokens
    }

    var next = root.branches.slice()
    next.push(newBranch)
    root.branches = next
    root.activeBranchId = newId
    root.selectedTokenIndex = tokIdx
    if (branchGraph) branchGraph.repaint()

    if (root.liveServerMode && !root.useSandbox && root.activeServer) {
      var fullPrefix = root.branchPrefixUpTo(parentBranchId, tokIdx) + altText
      root.startLiveStream(newId, root.promptInputText, fullPrefix, root.temperature)
      root.showToast("Forked on \"" + shortLbl + "\" — reusing KV-cache prefix…")
    } else {
      var tail = Sandbox.buildSandboxForkTail(root.presetKey, altText, root.temperature)
      root._sbTargetBranchId = newId
      root._sbPendingTokens = tail
      root.isStreaming = true
      root.lastTtftMs = 14
      sbStreamTimer.restart()
      root.showToast("Forked branch \"" + shortLbl + "\" (KV prefix hit ~14ms)")
    }
    root.syncStateFile()
  }

  function forkNextRunnerUp() {
    var tok = root.selectedToken
    if (!tok || !Array.isArray(tok.cands) || tok.cands.length < 2) {
      root.showToast("No runner-up candidates on this token")
      return
    }
    for (var i = 0; i < tok.cands.length; i++) {
      var candText = tok.cands[i].text
      if (candText === tok.text) continue
      var alreadyExists = false
      for (var j = 0; j < root.branches.length; j++) {
        var b = root.branches[j]
        if (b.parentId === root.activeBranchId && b.forkIndex === root.selectedTokenIndex && b.forkText === candText) {
          alreadyExists = true
          break
        }
      }
      if (!alreadyExists) {
        root.forkFromToken(root.activeBranchId, root.selectedTokenIndex, candText)
        return
      }
    }
    root.showToast("All top runner-ups already forked on this token")
  }

  function expandSandboxForks() {
    var b = root.activeBranch
    if (!b || !Array.isArray(b.tokens) || b.tokens.length === 0) return
    var bestIdx = -1
    var bestP = 2.0
    for (var i = 0; i < b.tokens.length; i++) {
      if (b.tokens[i].cands && b.tokens[i].cands.length >= 2 && b.tokens[i].prob < bestP) {
        bestP = b.tokens[i].prob
        bestIdx = i
      }
    }
    if (bestIdx < 0) return
    var tk = b.tokens[bestIdx]
    var created = 0
    for (var c = 0; c < tk.cands.length && created < 2; c++) {
      if (tk.cands[c].text === tk.text) continue
      if (root.useSandbox || !root.liveServerMode) {
        // Instantly populate top 2 parallel sandbox branches cleanly!
        var alt = tk.cands[c].text
        var exists = false
        for (var j = 0; j < root.branches.length; j++) {
          if (root.branches[j].parentId === b.id && root.branches[j].forkIndex === bestIdx && root.branches[j].forkText === alt) {
            exists = true; break
          }
        }
        if (exists) continue
        var pref = root.copyTokensSlice(b.id, bestIdx)
        pref.push({
          text: alt,
          prob: tk.cands[c].prob,
          logprob: tk.cands[c].logprob,
          entropy: tk.entropy,
          margin: tk.margin,
          hasLogprobs: true,
          cands: tk.cands
        })
        var tail = Sandbox.buildSandboxForkTail(root.presetKey, alt, root.temperature)
        root.branchSeq++
        var nb = {
          id: "b" + root.branchSeq,
          label: alt.trim().slice(0, 15) || ("fork-" + root.branchSeq),
          parentId: b.id,
          forkIndex: bestIdx,
          forkText: alt,
          depth: (b.depth || 0) + 1,
          tokens: pref.concat(tail)
        }
        var next = root.branches.slice()
        next.push(nb)
        root.branches = next
        created++
      } else {
        root.forkFromToken(b.id, bestIdx, tk.cands[c].text)
        return
      }
    }
    if (created > 0) {
      root.selectedTokenIndex = bestIdx
      if (branchGraph) branchGraph.repaint()
      root.showToast("Expanded " + created + " alternate branches from #" + (bestIdx + 1))
      root.syncStateFile()
    }
  }

  function jumpToRiskiestToken() {
    var toks = root.activeTokens
    if (toks.length === 0) return
    var worstIdx = 0
    var worstP = 2.0
    for (var i = 0; i < toks.length; i++) {
      var p = Number(toks[i].prob !== undefined ? toks[i].prob : 1.0)
      if (p < worstP) { worstP = p; worstIdx = i }
    }
    root.selectedTokenIndex = worstIdx
    if (branchGraph) branchGraph.repaint()
    if (waveformCanvas) waveformCanvas.requestPaint()
    root.showToast("Jumped to token #" + (worstIdx + 1) + " (" + Math.round(worstP * 100) + "% certainty)")
  }

  function stepSelectedToken(delta) {
    var toks = root.activeTokens
    if (toks.length === 0) return
    root.selectedTokenIndex = (root.selectedTokenIndex + delta + toks.length) % toks.length
    if (branchGraph) branchGraph.repaint()
    if (waveformCanvas) waveformCanvas.requestPaint()
  }

  // ---- Sandbox Token Stream Timer ----
  Timer {
    id: sbStreamTimer
    interval: 34
    repeat: true
    onTriggered: {
      if (root._sbPendingTokens.length === 0) {
        sbStreamTimer.stop()
        root.isStreaming = false
        // Auto-select the highest-entropy token on the active branch's own generated span
        var actB = root.activeBranch
        var toks = root.activeTokens
        var startI = (actB && actB.parentId) ? Math.min(toks.length - 1, actB.forkIndex + 1) : 0
        var bestI = (actB && actB.parentId) ? actB.forkIndex : 0
        var bestP = 2.0
        for (var i = Math.max(0, startI); i < toks.length; i++) {
          if (toks[i].cands && toks[i].cands.length >= 2 && toks[i].prob < bestP) {
            bestP = toks[i].prob; bestI = i
          }
        }
        root.selectedTokenIndex = bestI
        if (branchGraph) branchGraph.repaint()
        if (waveformCanvas) waveformCanvas.requestPaint()
        root.syncStateFile()
        return
      }
      var nextTok = root._sbPendingTokens[0]
      root._sbPendingTokens = root._sbPendingTokens.slice(1)
      root.appendTokenToBranch(root._sbTargetBranchId, nextTok)
      root.selectedTokenIndex = Math.max(0, root.activeTokens.length - 1)
      root.pushTpsSample(42.0 + (Math.random() - 0.5) * 6.0)
    }
  }

  // ---- Live Loopback Streaming Process (strict stdin JSON + overall deadline recovery) ----
  Timer {
    id: streamWatchdog
    interval: 33000
    onTriggered: {
      if (streamProc.running) {
        streamProc.aborted = true
        streamProc.running = false
        streamForceKill.restart()
      }
      root.isStreaming = false
      root.syncStateFile()
      root.showToast("Request timed out — ready for next prompt")
    }
  }

  Timer {
    id: streamForceKill
    interval: 600
    onTriggered: root.forceKillProcess(streamProc)
  }

  Timer {
    id: streamRestartTimer
    interval: 20
    onTriggered: {
      if (!streamProc.running && streamProc.queuedRequest !== null && root.opened) {
        var nextReq = streamProc.queuedRequest
        streamProc.queuedRequest = null
        root._launchStreamRequest(nextReq)
      }
    }
  }

  function _launchStreamRequest(reqObj) {
    if (!reqObj) return
    streamRestartTimer.stop()
    streamForceKill.stop()
    streamProc.queuedRequest = null
    streamProc.aborted = false
    streamProc.targetBranchId = reqObj.branchId
    streamProc.pendingStdin = reqObj.payload
    streamProc.command = ["python3", root.helperScriptPath, "stream"]
    streamProc.stdinEnabled = true
    root.isStreaming = true
    streamWatchdog.restart()
    streamProc.running = true
  }

  function startLiveStream(targetBranchId, promptStr, prefixStr, tempVal) {
    if (!root.activeServer) return
    var reqObj = {
      branchId: targetBranchId,
      payload: JSON.stringify({
        endpoint: root.activeServer.url,
        backend: root.activeServer.backend,
        model: root.activeModel,
        prompt: promptStr,
        prefix: prefixStr,
        temperature: tempVal,
        maxTokens: root.maxTokensSetting,
        topLogprobs: 5,
        timeoutSec: 30
      })
    }
    if (streamProc.running) {
      streamProc.queuedRequest = reqObj
      streamProc.aborted = true
      streamProc.running = false
      streamForceKill.restart()
      root.isStreaming = true
      return
    }
    root._launchStreamRequest(reqObj)
  }

  Process {
    id: streamProc
    property string targetBranchId: "b0"
    property string pendingStdin: ""
    property bool aborted: false
    property var queuedRequest: null
    stdinEnabled: true

    onStarted: {
      if (pendingStdin !== "") {
        write(pendingStdin)
        pendingStdin = ""
      }
      stdinEnabled = false
    }

    stdout: SplitParser {
      onRead: function (line) {
        if (streamProc.aborted) return
        var trimmed = String(line || "").trim()
        if (trimmed === "" || trimmed.length > 65536) return
        try {
          var ev = JSON.parse(trimmed)
          if (!ev || typeof ev !== "object") return
          if (ev.type === "tok") {
            if (ev.hasLogprobs === false) root.missingLogprobsNotice = true
            if (ev.ttftMs) root.lastTtftMs = Number(ev.ttftMs)
            if (ev.tps && Number(ev.tps) > 0) root.pushTpsSample(Number(ev.tps))
            root.appendTokenToBranch(streamProc.targetBranchId, {
              text: String(ev.text || ""),
              prob: Number(ev.prob !== undefined ? ev.prob : 1.0),
              logprob: Number(ev.logprob || 0),
              entropy: Number(ev.entropy || 0),
              margin: Number(ev.margin || 0),
              hasLogprobs: ev.hasLogprobs !== false,
              cands: Array.isArray(ev.cands) ? ev.cands : []
            })
            root.selectedTokenIndex = Math.max(0, root.activeTokens.length - 1)
          } else if (ev.type === "error") {
            streamWatchdog.stop()
            root.isStreaming = false
            root.syncStateFile()
            root.showToast(ev.timeout ? "Request timed out — ready for next prompt" : ("Server error: " + String(ev.message || "stream failed").slice(0, 80)))
          } else if (ev.type === "done") {
            streamWatchdog.stop()
            root.isStreaming = false
            root.syncStateFile()
          }
        } catch (e) {}
      }
    }

    onExited: {
      streamWatchdog.stop()
      streamForceKill.stop()
      if (streamProc.queuedRequest !== null && root.opened) {
        streamRestartTimer.restart()
        return
      }
      streamProc.queuedRequest = null
      root.isStreaming = false
      root.syncStateFile()
      if (root.opened) root.triggerProbe()
    }
  }

  // -------------------------------------------------------------------------
  // View 3: A vs B Live Divergence Race
  // -------------------------------------------------------------------------

  Timer {
    id: diffWatchdogA
    interval: 33000
    onTriggered: {
      if (diffProcA.running) {
        diffProcA.aborted = true
        diffProcA.running = false
        diffForceKillA.restart()
      }
      root.diffStreamingA = false
      root.showToast("Model A timed out — ready to race again")
    }
  }

  Timer {
    id: diffForceKillA
    interval: 600
    onTriggered: root.forceKillProcess(diffProcA)
  }

  Timer {
    id: diffRestartTimerA
    interval: 20
    onTriggered: {
      if (!diffProcA.running && diffProcA.queuedStdin !== "" && root.opened) {
        var nextA = diffProcA.queuedStdin
        diffProcA.queuedStdin = ""
        root._launchDiffA(nextA)
      }
    }
  }

  Timer {
    id: diffWatchdogB
    interval: 33000
    onTriggered: {
      if (diffProcB.running) {
        diffProcB.aborted = true
        diffProcB.running = false
        diffForceKillB.restart()
      }
      root.diffStreamingB = false
      root.showToast("Model B timed out — ready to race again")
    }
  }

  Timer {
    id: diffForceKillB
    interval: 600
    onTriggered: root.forceKillProcess(diffProcB)
  }

  Timer {
    id: diffRestartTimerB
    interval: 20
    onTriggered: {
      if (!diffProcB.running && diffProcB.queuedStdin !== "" && root.opened) {
        var nextB = diffProcB.queuedStdin
        diffProcB.queuedStdin = ""
        root._launchDiffB(nextB)
      }
    }
  }

  function _launchDiffA(payloadStr) {
    diffRestartTimerA.stop()
    diffForceKillA.stop()
    diffProcA.queuedStdin = ""
    diffProcA.aborted = false
    diffProcA.pendingStdin = payloadStr
    diffProcA.command = ["python3", root.helperScriptPath, "stream"]
    diffProcA.stdinEnabled = true
    root.diffStreamingA = true
    diffWatchdogA.restart()
    diffProcA.running = true
  }

  function _launchDiffB(payloadStr) {
    diffRestartTimerB.stop()
    diffForceKillB.stop()
    diffProcB.queuedStdin = ""
    diffProcB.aborted = false
    diffProcB.pendingStdin = payloadStr
    diffProcB.command = ["python3", root.helperScriptPath, "stream"]
    diffProcB.stdinEnabled = true
    root.diffStreamingB = true
    diffWatchdogB.restart()
    diffProcB.running = true
  }

  function runDiffRace() {
    sbDiffTimer.stop()
    diffWatchdogA.stop()
    diffRestartTimerA.stop()
    diffWatchdogB.stop()
    diffRestartTimerB.stop()
    root.diffTokensA = []
    root.diffTokensB = []

    if (root.liveServerMode && !root.useSandbox && root.activeServer) {
      var twoModels = (root.activeModelB !== "" && root.activeModelB !== root.activeModel)
      var modelA = root.activeModel
      var modelB = twoModels ? root.activeModelB : root.activeModel
      var tempA = twoModels ? root.temperature : 0.20
      var tempB = twoModels ? root.temperature : 1.05
      root.diffLabelA = twoModels ? modelA : (modelA + " · T=0.20")
      root.diffLabelB = twoModels ? modelB : (modelB + " · T=1.05")
      root.diffTpsA = 0
      root.diffTpsB = 0

      var payloadA = JSON.stringify({
        endpoint: root.activeServer.url,
        backend: root.activeServer.backend,
        model: modelA,
        prompt: root.promptInputText,
        prefix: "",
        temperature: tempA,
        maxTokens: Math.min(80, root.maxTokensSetting),
        topLogprobs: 5,
        timeoutSec: 30
      })
      if (diffProcA.running) {
        diffProcA.queuedStdin = payloadA
        diffProcA.aborted = true
        diffProcA.running = false
        diffForceKillA.restart()
        root.diffStreamingA = true
      } else {
        root._launchDiffA(payloadA)
      }

      var payloadB = JSON.stringify({
        endpoint: root.activeServer.url,
        backend: root.activeServer.backend,
        model: modelB,
        prompt: root.promptInputText,
        prefix: "",
        temperature: tempB,
        maxTokens: Math.min(80, root.maxTokensSetting),
        topLogprobs: 5,
        timeoutSec: 30
      })
      if (diffProcB.running) {
        diffProcB.queuedStdin = payloadB
        diffProcB.aborted = true
        diffProcB.running = false
        diffForceKillB.restart()
        root.diffStreamingB = true
      } else {
        root._launchDiffB(payloadB)
      }
    } else {
      diffProcA.queuedStdin = ""
      diffProcA.aborted = true
      if (diffProcA.running) { diffProcA.running = false; diffForceKillA.restart() }
      diffProcB.queuedStdin = ""
      diffProcB.aborted = true
      if (diffProcB.running) { diffProcB.running = false; diffForceKillB.restart() }

      root.diffLabelA = "Qwen3-14B · Q8_0"
      root.diffLabelB = "Qwen3-14B · Q2_K"
      root.diffTpsA = 31.4
      root.diffTpsB = 54.8
      var p = Sandbox.getPreset(root.presetKey)
      root._sbDiffQueueA = Sandbox.buildSandboxSequence(p.key, p.rootForkTok.t, root.temperature, 1.24)
      root._sbDiffQueueB = Sandbox.buildSandboxSequence(p.key, p.rootForkTok.t, root.temperature, 0.56)
      root.diffStreamingA = true
      root.diffStreamingB = true
      sbDiffTimer.restart()
    }
  }

  Timer {
    id: sbDiffTimer
    interval: 42
    repeat: true
    onTriggered: {
      var moved = false
      if (root._sbDiffQueueA.length > 0) {
        var a = root.diffTokensA.slice()
        a.push(root._sbDiffQueueA[0])
        root._sbDiffQueueA = root._sbDiffQueueA.slice(1)
        root.diffTokensA = a
        moved = true
      } else {
        root.diffStreamingA = false
      }
      if (root._sbDiffQueueB.length > 0) {
        var b = root.diffTokensB.slice()
        b.push(root._sbDiffQueueB[0])
        root._sbDiffQueueB = root._sbDiffQueueB.slice(1)
        root.diffTokensB = b
        moved = true
      } else {
        root.diffStreamingB = false
      }
      if (!moved) sbDiffTimer.stop()
    }
  }

  Process {
    id: diffProcA
    property string pendingStdin: ""
    property string queuedStdin: ""
    property bool aborted: false
    stdinEnabled: true
    onStarted: {
      if (pendingStdin !== "") { write(pendingStdin); pendingStdin = "" }
      stdinEnabled = false
    }
    stdout: SplitParser {
      onRead: function (line) {
        if (diffProcA.aborted) return
        var s = String(line || "").trim()
        if (s === "" || s.length > 65536) return
        try {
          var ev = JSON.parse(s)
          if (ev && ev.type === "tok") {
            if (root.diffTokensA.length >= 256) return
            if (ev.tps) root.diffTpsA = Number(ev.tps)
            var a = root.diffTokensA.slice()
            a.push({ text: String(ev.text || ""), prob: Number(ev.prob !== undefined ? ev.prob : 1), logprob: Number(ev.logprob || 0), entropy: Number(ev.entropy || 0) })
            root.diffTokensA = a
          } else if (ev && ev.type === "error") {
            diffWatchdogA.stop()
            root.diffStreamingA = false
            root.showToast(ev.timeout ? "Model A timed out" : ("Model A error: " + String(ev.message || "failed").slice(0, 60)))
          } else if (ev && ev.type === "done") {
            diffWatchdogA.stop()
            root.diffStreamingA = false
          }
        } catch (e) {}
      }
    }
    onExited: {
      diffWatchdogA.stop()
      diffForceKillA.stop()
      if (diffProcA.queuedStdin !== "" && root.opened) {
        diffRestartTimerA.restart()
        return
      }
      diffProcA.queuedStdin = ""
      root.diffStreamingA = false
    }
  }

  Process {
    id: diffProcB
    property string pendingStdin: ""
    property string queuedStdin: ""
    property bool aborted: false
    stdinEnabled: true
    onStarted: {
      if (pendingStdin !== "") { write(pendingStdin); pendingStdin = "" }
      stdinEnabled = false
    }
    stdout: SplitParser {
      onRead: function (line) {
        if (diffProcB.aborted) return
        var s = String(line || "").trim()
        if (s === "" || s.length > 65536) return
        try {
          var ev = JSON.parse(s)
          if (ev && ev.type === "tok") {
            if (root.diffTokensB.length >= 256) return
            if (ev.tps) root.diffTpsB = Number(ev.tps)
            var b = root.diffTokensB.slice()
            b.push({ text: String(ev.text || ""), prob: Number(ev.prob !== undefined ? ev.prob : 1), logprob: Number(ev.logprob || 0), entropy: Number(ev.entropy || 0) })
            root.diffTokensB = b
          } else if (ev && ev.type === "error") {
            diffWatchdogB.stop()
            root.diffStreamingB = false
            root.showToast(ev.timeout ? "Model B timed out" : ("Model B error: " + String(ev.message || "failed").slice(0, 60)))
          } else if (ev && ev.type === "done") {
            diffWatchdogB.stop()
            root.diffStreamingB = false
          }
        } catch (e) {}
      }
    }
    onExited: {
      diffWatchdogB.stop()
      diffForceKillB.stop()
      if (diffProcB.queuedStdin !== "" && root.opened) {
        diffRestartTimerB.restart()
        return
      }
      diffProcB.queuedStdin = ""
      root.diffStreamingB = false
    }
  }

  function diffStats() {
    var a = root.diffTokensA
    var b = root.diffTokensB
    var n = Math.min(a.length, b.length)
    var agree = 0
    var firstDiv = -1
    var entA = 0, entB = 0, nllA = 0, nllB = 0, riskA = 0, riskB = 0
    for (var i = 0; i < a.length; i++) {
      nllA += -Number(a[i].logprob || 0)
      entA += Number(a[i].entropy || 0)
      if (Number(a[i].prob || 1) < 0.45) riskA++
    }
    for (var j = 0; j < b.length; j++) {
      nllB += -Number(b[j].logprob || 0)
      entB += Number(b[j].entropy || 0)
      if (Number(b[j].prob || 1) < 0.45) riskB++
    }
    for (var k = 0; k < n; k++) {
      if (a[k].text === b[k].text) agree++
      else if (firstDiv === -1) firstDiv = k + 1
    }
    return {
      agreePct: n > 0 ? Math.round((agree / n) * 100) : 100,
      firstDiv: firstDiv,
      pplA: a.length > 0 ? Math.exp(nllA / a.length) : 1.0,
      pplB: b.length > 0 ? Math.exp(nllB / b.length) : 1.0,
      riskA: riskA,
      riskB: riskB,
      deltaEnt: (b.length > 0 && a.length > 0) ? ((entB / b.length) - (entA / a.length)) : 0
    }
  }

  function probColor(p) {
    if (p >= 0.80) return root.highColor
    if (p >= 0.45) return root.medColor
    return root.lowColor
  }

  function formatTokDisplay(s) {
    var t = String(s || "").replace(/\r/g, "").replace(/\n/g, "↵")
    return t === "" ? "\"\"" : ("\"" + t + "\"")
  }

  function setView(v) {
    if (root.viewMode === v) return
    root.viewMode = v
    if (v === "diff" && root.diffTokensA.length === 0) root.runDiffRace()
    if (v === "graph" && branchGraph) branchGraph.repaint()
    if (v === "stream" && waveformCanvas) waveformCanvas.requestPaint()
  }

  // -------------------------------------------------------------------------
  // Overlay Window UI
  // -------------------------------------------------------------------------

  PanelWindow {
    id: overlayWin
    screen: root._activeScreen
    visible: root.opened

    WlrLayershell.namespace: "omarchy-logit"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: root.opened ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
    exclusionMode: ExclusionMode.Ignore
    color: "transparent"
    anchors { top: true; bottom: true; left: true; right: true }

    // Click-outside dismiss scrim
    Rectangle {
      anchors.fill: parent
      color: root.scrimColor
      MouseArea {
        anchors.fill: parent
        onClicked: root.close()
      }
    }

    FocusScope {
      id: deckFocus
      anchors.fill: parent
      focus: root.opened

      Keys.onPressed: function (event) {
        if (event.key === Qt.Key_Escape) {
          if (promptField.activeFocus) {
            deckFocus.forceActiveFocus()
          } else {
            root.close()
          }
          event.accepted = true
          return
        }
        // Do not hijack typing keys while the user is editing the prompt input
        if (promptField.activeFocus) return

        if (event.key === Qt.Key_1) {
          root.setView("graph"); event.accepted = true
        } else if (event.key === Qt.Key_2) {
          root.setView("stream"); event.accepted = true
        } else if (event.key === Qt.Key_3) {
          root.setView("diff"); event.accepted = true
        } else if (event.key === Qt.Key_Right || event.key === Qt.Key_Tab) {
          root.stepSelectedToken(1); event.accepted = true
        } else if (event.key === Qt.Key_Left || event.key === Qt.Key_Backtab) {
          root.stepSelectedToken(-1); event.accepted = true
        } else if (event.key === Qt.Key_F) {
          root.forkNextRunnerUp(); event.accepted = true
        } else if (event.key === Qt.Key_R) {
          root.jumpToRiskiestToken(); event.accepted = true
        } else if (event.key === Qt.Key_C) {
          root.copyActiveBranchText(); event.accepted = true
        } else if (event.key === Qt.Key_G) {
          root.grabDesktopSelection(); event.accepted = true
        } else if (event.key === Qt.Key_Slash) {
          promptField.forceActiveFocus(); event.accepted = true
        }
      }

      readonly property real usableW: Math.max(700, parent.width - root.barLeft - root.barRight - 44)
      readonly property real usableH: Math.max(480, parent.height - root.barTop - root.barBottom - 44)
      readonly property real deckW: Math.min(1540, usableW * 0.94)
      readonly property real deckH: Math.min(900, usableH * 0.91)

      Rectangle {
        id: deckShadowCaster
        x: deck.x; y: deck.y; width: deck.width; height: deck.height
        radius: 16
        color: root.bgColor
        layer.enabled: true
        visible: false
      }

      MultiEffect {
        anchors.fill: deckShadowCaster
        source: deckShadowCaster
        shadowEnabled: true
        shadowBlur: 0.9
        shadowVerticalOffset: 14
        shadowOpacity: root.isLightTheme ? 0.25 : 0.65
        shadowColor: "#000000"
      }

      Rectangle {
        id: deck
        x: root.barLeft + (parent.width - root.barLeft - root.barRight - width) / 2
        y: root.barTop + (parent.height - root.barTop - root.barBottom - height) / 2
        width: parent.deckW
        height: parent.deckH
        radius: 16
        color: Qt.rgba(root.bgColor.r, root.bgColor.g, root.bgColor.b, 0.97)
        border.width: 1
        border.color: Qt.rgba(root.borderColor.r, root.borderColor.g, root.borderColor.b, 0.72)

        MouseArea { anchors.fill: parent; onClicked: deckFocus.forceActiveFocus() }

        // ===================================================================
        // HEADER: Brand + Loopback Server Pill + 1/2/3 View Tabs + Close
        // ===================================================================
        Item {
          id: headerBar
          anchors.top: parent.top
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.margins: 16
          anchors.bottomMargin: 0
          height: 36

          Row {
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            spacing: 10

            // 3-bar confidence emblem
            Item {
              width: 18; height: 15
              anchors.verticalCenter: parent.verticalCenter
              Rectangle { x: 0; y: 0; width: 4; height: 15; radius: 2; color: root.highColor }
              Rectangle { x: 7; y: 4; width: 4; height: 11; radius: 2; color: root.medColor }
              Rectangle { x: 14; y: 8; width: 4; height: 7; radius: 2; color: root.lowColor }
            }

            Text {
              anchors.verticalCenter: parent.verticalCenter
              text: "Logit"
              textFormat: Text.PlainText
              color: root.fgColor
              font.family: root.uiFont
              font.pixelSize: 16
              font.weight: Font.Bold
            }

            // Clickable Loopback Server / Sandbox Status Pill
            Rectangle {
              anchors.verticalCenter: parent.verticalCenter
              height: 26
              width: srvRow.implicitWidth + 16
              radius: 7
              color: (root.liveServerMode && !root.useSandbox)
                ? Qt.rgba(root.highColor.r, root.highColor.g, root.highColor.b, 0.14)
                : Qt.rgba(root.forkColor.r, root.forkColor.g, root.forkColor.b, 0.14)
              border.width: 1
              border.color: (root.liveServerMode && !root.useSandbox) ? root.highColor : root.forkColor

              Row {
                id: srvRow
                anchors.centerIn: parent
                spacing: 6
                Rectangle {
                  width: 6; height: 6; radius: 3
                  anchors.verticalCenter: parent.verticalCenter
                  color: (root.liveServerMode && !root.useSandbox) ? root.highColor : root.forkColor
                }
                Text {
                  anchors.verticalCenter: parent.verticalCenter
                  text: (root.liveServerMode && !root.useSandbox && root.activeServer)
                    ? (root.activeServer.backend + " · " + root.activeModel)
                    : (root.liveServerMode ? "Sandbox (click for live)" : "Sandbox · scan 127.0.0.1")
                  textFormat: Text.PlainText
                  color: root.fgColor
                  font.family: root.uiFont
                  font.pixelSize: 11
                  font.weight: Font.Medium
                }
              }

              MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: root.toggleSandboxMode()
              }
            }

            // Model switcher button when live server exposes >= 2 models
            Rectangle {
              visible: root.liveServerMode && !root.useSandbox && root.activeServer && Array.isArray(root.activeServer.models) && root.activeServer.models.length >= 2
              anchors.verticalCenter: parent.verticalCenter
              height: 26
              width: modBtnTxt.implicitWidth + 14
              radius: 7
              color: "transparent"
              border.width: 1
              border.color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.18)
              Text {
                id: modBtnTxt
                anchors.centerIn: parent
                text: "Switch Model"
                textFormat: Text.PlainText
                color: root.fgColor
                font.family: root.uiFont
                font.pixelSize: 11
              }
              MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: root.cycleModel()
              }
            }
          }

          // Right: 3 View Mode Tabs + Close
          Row {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: 6

            ViewTabBtn {
              label: "1  Branch Graph"
              sub: root.branches.length > 1 ? (root.branches.length + " br") : ""
              active: root.viewMode === "graph"
              onTriggered: root.setView("graph")
            }
            ViewTabBtn {
              label: "2  Stream X-Ray"
              sub: root.activeRiskCount > 0 ? (root.activeRiskCount + " risk") : ""
              active: root.viewMode === "stream"
              onTriggered: root.setView("stream")
            }
            ViewTabBtn {
              label: "3  A vs B Diff"
              sub: ""
              active: root.viewMode === "diff"
              onTriggered: root.setView("diff")
            }

            Rectangle {
              height: 30; width: 30; radius: 8
              color: closeMouse.containsMouse ? Qt.rgba(root.urgentColor.r, root.urgentColor.g, root.urgentColor.b, 0.24) : "transparent"
              border.width: 1
              border.color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.18)

              Text {
                anchors.centerIn: parent
                text: "×"
                textFormat: Text.PlainText
                color: closeMouse.containsMouse ? root.urgentColor : root.fgColor
                font.pixelSize: 15
              }
              MouseArea {
                id: closeMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.close()
              }
            }
          }
        }

        // ===================================================================
        // SILICON + INFERENCE HEARTBEAT STRIP (VRAM / KV / tok/s / Watts / PPL)
        // ===================================================================
        Rectangle {
          id: siliconBar
          anchors.top: headerBar.bottom
          anchors.topMargin: 10
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.leftMargin: 16
          anchors.rightMargin: 16
          height: 44
          radius: 10
          color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, root.isLightTheme ? 0.04 : 0.035)
          border.width: 1
          border.color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.11)

          // Left: Proportional GPU VRAM + KV-Cache bar
          Item {
            anchors.left: parent.left
            anchors.leftMargin: 12
            anchors.verticalCenter: parent.verticalCenter
            width: Math.min(390, parent.width * 0.36)
            height: 32

            Row {
              anchors.top: parent.top
              anchors.left: parent.left
              anchors.right: parent.right
              spacing: 8

              Text {
                text: root.gpuName !== "" ? (root.gpuName + " VRAM") : "GPU VRAM"
                textFormat: Text.PlainText
                color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.62)
                font.family: root.uiFont
                font.pixelSize: 10
              }

              Text {
                text: {
                  var uGb = (root.gpuVramUsedMb / 1024.0).toFixed(1)
                  var tGb = root.gpuVramTotalMb > 0 ? (root.gpuVramTotalMb / 1024.0).toFixed(0) : "—"
                  var kv = root.kvFillPct > 0 ? (" · KV " + Math.round(root.kvFillPct) + "%") : (root.useSandbox ? " · KV 12%" : "")
                  return uGb + " / " + tGb + " GB" + kv
                }
                textFormat: Text.PlainText
                color: root.fgColor
                font.family: root.uiFont
                font.pixelSize: 10
                font.weight: Font.DemiBold
              }
            }

            Rectangle {
              anchors.bottom: parent.bottom
              anchors.left: parent.left
              anchors.right: parent.right
              height: 7
              radius: 3
              color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.12)
              clip: true

              readonly property real totMb: Math.max(1024, root.gpuVramTotalMb)
              readonly property real usedFrac: Math.min(0.88, root.gpuVramUsedMb / totMb)
              readonly property real kvFrac: Math.min(0.95 - usedFrac, (root.kvFillPct > 0 ? root.kvFillPct : (root.useSandbox ? 12 : 0)) / 100.0 * 0.35)

              Rectangle {
                id: vramBarSeg
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: Math.max(8, parent.width * parent.usedFrac)
                color: root.accentColor
                Behavior on width { NumberAnimation { duration: 220 } }
              }
              Rectangle {
                anchors.left: vramBarSeg.right
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: Math.max(0, parent.width * parent.kvFrac)
                color: root.forkColor
                Behavior on width { NumberAnimation { duration: 220 } }
              }
            }
          }

          // Right: TTFT, Decode Speed, Power/Eff, Perplexity, Live Sparkline
          Row {
            anchors.right: parent.right
            anchors.rightMargin: 12
            anchors.verticalCenter: parent.verticalCenter
            spacing: 18

            VitalsMini {
              label: "TTFT"
              value: root.lastTtftMs > 0 ? (Math.round(root.lastTtftMs) + "ms") : "—"
              valColor: root.fgColor
            }
            VitalsMini {
              label: "DECODE"
              value: root.lastTps > 0.1 ? (root.lastTps.toFixed(1) + " tok/s") : "—"
              valColor: root.highColor
            }
            VitalsMini {
              visible: root.wattsVal !== null
              label: "POWER"
              value: {
                if (root.wattsVal === null) return "—"
                var eff = (root.lastTps > 0.1 && root.wattsVal > 0.5) ? (" · " + (root.lastTps / root.wattsVal).toFixed(2) + " t/W") : ""
                return root.wattsVal.toFixed(1) + "W" + eff
              }
              valColor: root.cyanColor
            }
            VitalsMini {
              visible: root.wattsVal === null && root.ramTotalMb > 0
              label: "RAM"
              value: (root.ramUsedMb / 1024.0).toFixed(1) + " / " + (root.ramTotalMb / 1024.0).toFixed(0) + "G"
              valColor: root.cyanColor
            }
            VitalsMini {
              label: "PERPLEXITY"
              value: root.activePerplexity > 0 ? root.activePerplexity.toFixed(2) : "—"
              valColor: root.activePerplexity > 1.8 ? root.lowColor : root.fgColor
            }

            // Live tok/s oscilloscope sparkline
            Rectangle {
              width: 88; height: 26; radius: 6
              anchors.verticalCenter: parent.verticalCenter
              color: Qt.rgba(root.bgColor.r, root.bgColor.g, root.bgColor.b, 0.72)
              border.width: 1
              border.color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.14)

              Canvas {
                id: sparkCanvas
                anchors.fill: parent
                anchors.margins: 3
                onPaint: {
                  var ctx = getContext("2d")
                  ctx.reset()
                  var arr = root.tpsHistory || []
                  if (arr.length < 2) return
                  var minV = 9999, maxV = 0
                  for (var i = 0; i < arr.length; i++) {
                    if (arr[i] < minV) minV = arr[i]
                    if (arr[i] > maxV) maxV = arr[i]
                  }
                  minV = Math.max(0, minV - 5)
                  maxV = Math.max(minV + 10, maxV + 5)
                  ctx.beginPath()
                  for (var j = 0; j < arr.length; j++) {
                    var x = (j / (arr.length - 1)) * width
                    var y = height - ((arr[j] - minV) / (maxV - minV)) * height
                    if (j === 0) ctx.moveTo(x, y)
                    else ctx.lineTo(x, y)
                  }
                  ctx.strokeStyle = String(root.highColor)
                  ctx.lineWidth = 1.6
                  ctx.stroke()
                }
              }
            }
          }
        }

        // ===================================================================
        // PROMPT + PRESETS + TEMP + ACTIONS BAR
        // ===================================================================
        Item {
          id: commandBar
          anchors.top: siliconBar.bottom
          anchors.topMargin: 10
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.leftMargin: 16
          anchors.rightMargin: 16
          height: 34

          // Editable prompt input
          Rectangle {
            id: promptBox
            anchors.left: parent.left
            anchors.right: cmdRightRow.left
            anchors.rightMargin: 10
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            radius: 8
            color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, root.isLightTheme ? 0.05 : 0.06)
            border.width: 1
            border.color: promptField.activeFocus ? root.accentColor : Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.16)

            TextInput {
              id: promptField
              anchors.fill: parent
              anchors.leftMargin: 10
              anchors.rightMargin: 10
              verticalAlignment: Text.AlignVCenter
              text: root.promptInputText
              color: root.fgColor
              selectionColor: Qt.rgba(root.accentColor.r, root.accentColor.g, root.accentColor.b, 0.35)
              selectedTextColor: root.fgColor
              font.family: root.uiFont
              font.pixelSize: 12
              clip: true
              onTextEdited: root.promptInputText = text
              onAccepted: {
                root.promptInputText = text
                deckFocus.forceActiveFocus()
                root.runCurrentPrompt()
              }
            }
          }

          Row {
            id: cmdRightRow
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: 6

            // Sandbox preset quick pills
            Repeater {
              model: Sandbox.PRESETS
              delegate: SmallPillBtn {
                required property var modelData
                label: modelData.shortLabel
                active: root.useSandbox && root.presetKey === modelData.key
                onTriggered: root.loadPreset(modelData.key)
              }
            }

            SmallPillBtn {
              label: "Grab"
              active: false
              onTriggered: root.grabDesktopSelection()
            }

            // Temperature stepper pill
            Rectangle {
              height: 30
              width: tempRow.implicitWidth + 12
              radius: 8
              color: "transparent"
              border.width: 1
              border.color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.16)

              Row {
                id: tempRow
                anchors.centerIn: parent
                spacing: 6

                Text {
                  text: "−"
                  textFormat: Text.PlainText
                  color: root.fgColor
                  font.pixelSize: 13
                  font.weight: Font.Bold
                  MouseArea {
                    anchors.fill: parent; anchors.margins: -4
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                      root.temperature = Math.max(0.10, Math.round((root.temperature - 0.15) * 100) / 100)
                      root.runCurrentPrompt()
                    }
                  }
                }
                Text {
                  text: "T " + root.temperature.toFixed(2)
                  textFormat: Text.PlainText
                  color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.85)
                  font.family: root.uiFont
                  font.pixelSize: 11
                  font.weight: Font.Medium
                }
                Text {
                  text: "+"
                  textFormat: Text.PlainText
                  color: root.fgColor
                  font.pixelSize: 13
                  font.weight: Font.Bold
                  MouseArea {
                    anchors.fill: parent; anchors.margins: -4
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                      root.temperature = Math.min(1.40, Math.round((root.temperature + 0.15) * 100) / 100)
                      root.runCurrentPrompt()
                    }
                  }
                }
              }
            }

            // Primary Run / Stop button
            Rectangle {
              height: 30
              width: runBtnTxt.implicitWidth + 20
              radius: 8
              color: root.isStreaming
                ? Qt.rgba(root.urgentColor.r, root.urgentColor.g, root.urgentColor.b, 0.25)
                : Qt.rgba(root.accentColor.r, root.accentColor.g, root.accentColor.b, 0.28)
              border.width: 1
              border.color: root.isStreaming ? root.urgentColor : root.accentColor

              Text {
                id: runBtnTxt
                anchors.centerIn: parent
                text: root.isStreaming ? "■ Stop" : "▶ Stream"
                textFormat: Text.PlainText
                color: root.fgColor
                font.family: root.uiFont
                font.pixelSize: 11
                font.weight: Font.DemiBold
              }
              MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                  if (root.isStreaming) root.stopAllStreams()
                  else root.runCurrentPrompt()
                }
              }
            }
          }
        }

        // ===================================================================
        // BODY AREA: Views 1 (Branch Graph), 2 (Stream X-Ray), 3 (A vs B Diff)
        // ===================================================================
        Item {
          id: bodyArea
          anchors.top: commandBar.bottom
          anchors.topMargin: 12
          anchors.bottom: footerBar.top
          anchors.bottomMargin: 10
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.leftMargin: 16
          anchors.rightMargin: 16

          readonly property real inspectorW: Math.min(390, Math.max(310, width * 0.27))

          // ---- LEFT MAIN STAGE (Views 1 & 2) ----
          Rectangle {
            visible: root.viewMode !== "diff"
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.left: parent.left
            anchors.right: inspectorPanel.left
            anchors.rightMargin: 12
            radius: 12
            color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, root.isLightTheme ? 0.035 : 0.03)
            border.width: 1
            border.color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.12)
            clip: true

            // VIEW 1: HERO INTERACTIVE BRANCH GRAPH
            BranchGraphCanvas {
              id: branchGraph
              visible: root.viewMode === "graph"
              anchors.fill: parent
              branches: root.branches
              promptText: root.promptInputText
              activeBranchId: root.activeBranchId
              selectedTokenIndex: root.selectedTokenIndex
              isLightTheme: root.isLightTheme
              isStreaming: root.isStreaming
              onTokenSelected: function (branchId, tokenIndex) {
                root.activeBranchId = branchId
                root.selectedTokenIndex = tokenIndex
              }
              onForkRequested: function (parentBranchId, tokenIndex, altText) {
                root.forkFromToken(parentBranchId, tokenIndex, altText)
              }
            }

            // VIEW 2: STREAM X-RAY + ENTROPY WAVEFORM
            Item {
              visible: root.viewMode === "stream"
              anchors.fill: parent
              anchors.margins: 14

              Row {
                id: streamSubHead
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                height: 26
                spacing: 12

                Row {
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: 10
                  LegendDot { col: root.highColor; label: "≥80% sure" }
                  LegendDot { col: root.medColor; label: "45–79%" }
                  LegendDot { col: root.lowColor; label: "<45% risk" }
                }

                Item { width: 12; height: 1 }

                Text {
                  visible: root.missingLogprobsNotice
                  anchors.verticalCenter: parent.verticalCenter
                  text: "Server omitted logprobs (upgrade Ollama or use llama-server)"
                  textFormat: Text.PlainText
                  color: root.medColor
                  font.family: root.uiFont
                  font.pixelSize: 11
                }
              }

              // Jump to Riskiest Token pill on top-right
              Rectangle {
                anchors.top: parent.top
                anchors.right: parent.right
                height: 26
                width: riskJumpTxt.implicitWidth + 16
                radius: 7
                color: Qt.rgba(root.lowColor.r, root.lowColor.g, root.lowColor.b, 0.16)
                border.width: 1
                border.color: root.lowColor

                Text {
                  id: riskJumpTxt
                  anchors.centerIn: parent
                  text: "⚡ Riskiest Token (R)"
                  textFormat: Text.PlainText
                  color: root.lowColor
                  font.family: root.uiFont
                  font.pixelSize: 11
                  font.weight: Font.DemiBold
                }
                MouseArea {
                  anchors.fill: parent
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.jumpToRiskiestToken()
                }
              }

              // Flowing probability-shaded tokens
              Flickable {
                anchors.top: streamSubHead.bottom
                anchors.topMargin: 12
                anchors.bottom: waveformBox.top
                anchors.bottomMargin: 12
                anchors.left: parent.left
                anchors.right: parent.right
                contentHeight: tokFlow.implicitHeight + 8
                clip: true

                Flow {
                  id: tokFlow
                  width: parent.width
                  spacing: 3

                  Repeater {
                    model: root.activeTokens
                    delegate: Rectangle {
                      required property var modelData
                      required property int index
                      readonly property color pCol: root.probColor(Number(modelData.prob !== undefined ? modelData.prob : 1))
                      readonly property bool isSel: index === root.selectedTokenIndex
                      height: 30
                      width: tokPillTxt.implicitWidth + 12
                      radius: 6
                      color: Qt.rgba(pCol.r, pCol.g, pCol.b, isSel ? 0.30 : 0.16)
                      border.width: isSel ? 2 : 1
                      border.color: isSel ? root.accentColor : Qt.rgba(pCol.r, pCol.g, pCol.b, 0.45)

                      Text {
                        id: tokPillTxt
                        anchors.centerIn: parent
                        text: String(modelData.text || "").replace(/\r/g, "").replace(/\n/g, "↵")
                        textFormat: Text.PlainText
                        color: root.fgColor
                        font.family: root.uiFont
                        font.pixelSize: 14
                        font.weight: isSel ? Font.Bold : Font.Normal
                      }

                      MouseArea {
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onEntered: {
                          root.selectedTokenIndex = index
                          waveformCanvas.requestPaint()
                        }
                        onClicked: {
                          root.selectedTokenIndex = index
                          waveformCanvas.requestPaint()
                        }
                      }
                    }
                  }
                }
              }

              // Bottom Confidence & Entropy Waveform Timeline
              Rectangle {
                id: waveformBox
                anchors.bottom: parent.bottom
                anchors.left: parent.left
                anchors.right: parent.right
                height: 68
                radius: 9
                color: Qt.rgba(root.bgColor.r, root.bgColor.g, root.bgColor.b, 0.72)
                border.width: 1
                border.color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.14)

                Text {
                  anchors.top: parent.top
                  anchors.left: parent.left
                  anchors.topMargin: 5
                  anchors.leftMargin: 10
                  text: "CONFIDENCE WAVEFORM (CLICK BAR TO JUMP)"
                  textFormat: Text.PlainText
                  color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.50)
                  font.family: root.uiFont
                  font.pixelSize: 9
                  font.weight: Font.DemiBold
                }

                Canvas {
                  id: waveformCanvas
                  anchors.fill: parent
                  anchors.topMargin: 18
                  anchors.leftMargin: 8
                  anchors.rightMargin: 8
                  anchors.bottomMargin: 6
                  onWidthChanged: requestPaint()
                  onHeightChanged: requestPaint()
                  onPaint: {
                    var ctx = getContext("2d")
                    ctx.reset()
                    var toks = root.activeTokens
                    if (toks.length === 0 || width <= 4 || height <= 4) return
                    var gap = 2
                    var bw = Math.max(3, (width - gap * (toks.length - 1)) / toks.length)
                    for (var i = 0; i < toks.length; i++) {
                      var p = Math.max(0.05, Math.min(1.0, Number(toks[i].prob !== undefined ? toks[i].prob : 1)))
                      var bh = Math.max(4, Math.round(p * height))
                      var x = i * (bw + gap)
                      var y = height - bh
                      ctx.fillStyle = String(root.probColor(p))
                      ctx.globalAlpha = (i === root.selectedTokenIndex) ? 1.0 : 0.62
                      ctx.fillRect(x, y, bw, bh)
                      if (i === root.selectedTokenIndex) {
                        ctx.globalAlpha = 1.0
                        ctx.strokeStyle = String(root.accentColor)
                        ctx.lineWidth = 1.5
                        ctx.strokeRect(x - 0.5, y - 0.5, bw + 1, bh + 1)
                      }
                    }
                    ctx.globalAlpha = 1.0
                  }

                  MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: function (mouse) {
                      var toks = root.activeTokens
                      if (toks.length === 0) return
                      var frac = Math.max(0, Math.min(0.999, mouse.x / Math.max(1, parent.width)))
                      root.selectedTokenIndex = Math.floor(frac * toks.length)
                      waveformCanvas.requestPaint()
                    }
                  }
                }
              }
            }
          }

          // ---- RIGHT LOGIT INSPECTOR (Views 1 & 2) ----
          Rectangle {
            id: inspectorPanel
            visible: root.viewMode !== "diff"
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.right: parent.right
            width: bodyArea.inspectorW
            radius: 12
            color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, root.isLightTheme ? 0.045 : 0.035)
            border.width: 1
            border.color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.12)

            Item {
              anchors.fill: parent
              anchors.margins: 14

              // Selected Token Header
              Item {
                id: inspHead
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                height: 46

                Column {
                  anchors.left: parent.left
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: 3
                  Text {
                    text: "SELECTED TOKEN  #" + (root.selectedTokenIndex + 1)
                    textFormat: Text.PlainText
                    color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.50)
                    font.family: root.uiFont
                    font.pixelSize: 10
                    font.weight: Font.DemiBold
                  }
                  Text {
                    text: root.selectedToken ? root.formatTokDisplay(root.selectedToken.text) : "—"
                    textFormat: Text.PlainText
                    color: root.fgColor
                    font.family: root.uiFont
                    font.pixelSize: 15
                    font.weight: Font.Bold
                  }
                }

                Column {
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: 2
                  Text {
                    anchors.right: parent.right
                    text: root.selectedToken ? ((Number(root.selectedToken.prob || 0) * 100).toFixed(1) + "%") : "—"
                    textFormat: Text.PlainText
                    color: root.selectedToken ? root.probColor(Number(root.selectedToken.prob || 1)) : root.fgColor
                    font.family: root.uiFont
                    font.pixelSize: 17
                    font.weight: Font.Bold
                  }
                  Text {
                    anchors.right: parent.right
                    text: root.selectedToken ? ("logp " + Number(root.selectedToken.logprob || 0).toFixed(2)) : ""
                    textFormat: Text.PlainText
                    color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.55)
                    font.family: root.uiFont
                    font.pixelSize: 10
                  }
                }
              }

              // Entropy / Margin / Risk mini grid
              Row {
                id: inspMetrics
                anchors.top: inspHead.bottom
                anchors.topMargin: 10
                anchors.left: parent.left
                anchors.right: parent.right
                height: 46
                spacing: 6
                readonly property real cellW: (width - 12) / 3

                MiniStatCard {
                  width: inspMetrics.cellW
                  label: "ENTROPY"
                  value: root.selectedToken ? (Number(root.selectedToken.entropy || 0).toFixed(2) + " b") : "—"
                  valColor: root.fgColor
                }
                MiniStatCard {
                  width: inspMetrics.cellW
                  label: "MARGIN"
                  value: root.selectedToken ? ((Number(root.selectedToken.margin || 0) * 100).toFixed(0) + "%") : "—"
                  valColor: root.fgColor
                }
                MiniStatCard {
                  width: inspMetrics.cellW
                  label: "RISK"
                  readonly property real p: root.selectedToken ? Number(root.selectedToken.prob || 1) : 1
                  value: p >= 0.80 ? "LOW" : (p >= 0.45 ? "MED" : "HIGH")
                  valColor: root.probColor(p)
                }
              }

              // Top-5 Clickable Runner-Up Distribution
              Column {
                id: top5Col
                anchors.top: inspMetrics.bottom
                anchors.topMargin: 12
                anchors.left: parent.left
                anchors.right: parent.right
                spacing: 6

                Item {
                  width: parent.width; height: 16
                  Text {
                    anchors.left: parent.left
                    text: "TOP-5 RUNNER-UPS"
                    textFormat: Text.PlainText
                    color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.52)
                    font.family: root.uiFont
                    font.pixelSize: 10
                    font.weight: Font.DemiBold
                  }
                  Text {
                    anchors.right: parent.right
                    text: "Click row to fork"
                    textFormat: Text.PlainText
                    color: root.forkColor
                    font.family: root.uiFont
                    font.pixelSize: 10
                    font.weight: Font.Medium
                  }
                }

                Repeater {
                  model: (root.selectedToken && Array.isArray(root.selectedToken.cands)) ? root.selectedToken.cands : []
                  delegate: Rectangle {
                    required property var modelData
                    required property int index
                    readonly property bool isChosen: root.selectedToken !== null && modelData.text === root.selectedToken.text
                    readonly property color barCol: isChosen ? root.probColor(Number(modelData.prob || 0)) : root.accentColor
                    width: top5Col.width
                    height: 40
                    radius: 8
                    color: isChosen
                      ? Qt.rgba(barCol.r, barCol.g, barCol.b, 0.14)
                      : (candMouse.containsMouse ? Qt.rgba(root.forkColor.r, root.forkColor.g, root.forkColor.b, 0.14) : Qt.rgba(root.bgColor.r, root.bgColor.g, root.bgColor.b, 0.62))
                    border.width: 1
                    border.color: isChosen ? barCol : (candMouse.containsMouse ? root.forkColor : Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.12))

                    Item {
                      anchors.fill: parent
                      anchors.margins: 7

                      Text {
                        anchors.top: parent.top
                        anchors.left: parent.left
                        anchors.right: candPctTxt.left
                        anchors.rightMargin: 6
                        text: (index + 1) + ". " + root.formatTokDisplay(modelData.text)
                        textFormat: Text.PlainText
                        color: root.fgColor
                        font.family: root.uiFont
                        font.pixelSize: 11
                        font.weight: Font.DemiBold
                        elide: Text.ElideRight
                      }

                      Text {
                        id: candPctTxt
                        anchors.top: parent.top
                        anchors.right: parent.right
                        text: (isChosen ? "chosen · " : "+ fork · ") + (Number(modelData.prob || 0) * 100).toFixed(1) + "%"
                        textFormat: Text.PlainText
                        color: isChosen ? barCol : root.forkColor
                        font.family: root.uiFont
                        font.pixelSize: 10
                        font.weight: Font.DemiBold
                      }

                      Rectangle {
                        anchors.bottom: parent.bottom
                        anchors.left: parent.left
                        anchors.right: parent.right
                        height: 4
                        radius: 2
                        color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.12)

                        Rectangle {
                          anchors.left: parent.left
                          anchors.top: parent.top
                          anchors.bottom: parent.bottom
                          width: Math.max(4, parent.width * Math.max(0.02, Math.min(1.0, Number(modelData.prob || 0))))
                          radius: 2
                          color: barCol
                        }
                      }
                    }

                    MouseArea {
                      id: candMouse
                      anchors.fill: parent
                      hoverEnabled: true
                      cursorShape: isChosen ? Qt.ArrowCursor : Qt.PointingHandCursor
                      onClicked: {
                        if (!isChosen) {
                          root.forkFromToken(root.activeBranchId, root.selectedTokenIndex, modelData.text)
                        }
                      }
                    }
                  }
                }
              }

              // Active Branches Strip
              Column {
                anchors.top: top5Col.bottom
                anchors.topMargin: 12
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: inspActionRow.top
                anchors.bottomMargin: 10
                spacing: 6
                clip: true

                Text {
                  text: "BRANCHES (" + root.branches.length + ")"
                  textFormat: Text.PlainText
                  color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.50)
                  font.family: root.uiFont
                  font.pixelSize: 10
                  font.weight: Font.DemiBold
                }

                Flow {
                  width: parent.width
                  spacing: 6
                  Repeater {
                    model: root.branches
                    delegate: Rectangle {
                      required property var modelData
                      readonly property bool act: modelData.id === root.activeBranchId
                      height: 24
                      width: brPillTxt.implicitWidth + 14
                      radius: 6
                      color: act ? Qt.rgba(root.forkColor.r, root.forkColor.g, root.forkColor.b, 0.22) : Qt.rgba(root.bgColor.r, root.bgColor.g, root.bgColor.b, 0.55)
                      border.width: 1
                      border.color: act ? root.forkColor : Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.16)

                      Text {
                        id: brPillTxt
                        anchors.centerIn: parent
                        text: (modelData.parentId ? "+ " : "● ") + modelData.label
                        textFormat: Text.PlainText
                        color: act ? root.forkColor : root.fgColor
                        font.family: root.uiFont
                        font.pixelSize: 10
                        font.weight: act ? Font.DemiBold : Font.Normal
                      }
                      MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                          root.activeBranchId = modelData.id
                          root.selectedTokenIndex = Math.min(modelData.forkIndex, Math.max(0, modelData.tokens.length - 1))
                        }
                      }
                    }
                  }
                }
              }

              // Bottom 3 Inspector Action Buttons: Expand Forks / Copy / Reset
              Row {
                id: inspActionRow
                anchors.bottom: parent.bottom
                anchors.left: parent.left
                anchors.right: parent.right
                height: 32
                spacing: 6
                readonly property real bw: (width - 12) / 3

                ActionBtn {
                  width: inspActionRow.bw
                  label: "+ Expand"
                  accent: root.forkColor
                  onTriggered: root.expandSandboxForks()
                }
                ActionBtn {
                  width: inspActionRow.bw
                  label: "Copy"
                  accent: root.accentColor
                  onTriggered: root.copyActiveBranchText()
                }
                ActionBtn {
                  width: inspActionRow.bw
                  label: "Reset"
                  accent: root.fgColor
                  onTriggered: root.resetTree()
                }
              }
            }
          }

          // ---- VIEW 3: A vs B LIVE DIVERGENCE DIFF ----
          Rectangle {
            id: diffContainer
            visible: root.viewMode === "diff"
            anchors.fill: parent
            radius: 12
            color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, root.isLightTheme ? 0.035 : 0.03)
            border.width: 1
            border.color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.12)

            readonly property var st: root.diffStats()

            Item {
              anchors.fill: parent
              anchors.margins: 16

              // Top diff metrics header
              Item {
                id: diffHead
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                height: 32

                Row {
                  anchors.left: parent.left
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: 12

                  Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: "A vs B Divergence Race"
                    textFormat: Text.PlainText
                    color: root.fgColor
                    font.family: root.uiFont
                    font.pixelSize: 14
                    font.weight: Font.Bold
                  }

                  Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    height: 24
                    width: divTxt.implicitWidth + 14
                    radius: 6
                    color: Qt.rgba(root.lowColor.r, root.lowColor.g, root.lowColor.b, 0.16)
                    border.width: 1
                    border.color: root.lowColor
                    Text {
                      id: divTxt
                      anchors.centerIn: parent
                      text: diffContainer.st.firstDiv > 0
                        ? ("First diverges at token #" + diffContainer.st.firstDiv)
                        : "100% token agreement"
                      textFormat: Text.PlainText
                      color: root.lowColor
                      font.family: root.uiFont
                      font.pixelSize: 11
                      font.weight: Font.DemiBold
                    }
                  }
                }

                Row {
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: 14

                  Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: "Agreement: " + diffContainer.st.agreePct + "%  ·  Δ Entropy: "
                      + (diffContainer.st.deltaEnt >= 0 ? "+" : "")
                      + diffContainer.st.deltaEnt.toFixed(2) + " bits"
                    textFormat: Text.PlainText
                    color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.78)
                    font.family: root.uiFont
                    font.pixelSize: 12
                  }

                  Rectangle {
                    height: 28
                    width: raceBtnTxt.implicitWidth + 18
                    radius: 7
                    color: Qt.rgba(root.accentColor.r, root.accentColor.g, root.accentColor.b, 0.24)
                    border.width: 1
                    border.color: root.accentColor
                    Text {
                      id: raceBtnTxt
                      anchors.centerIn: parent
                      text: "▶ Race Both"
                      textFormat: Text.PlainText
                      color: root.fgColor
                      font.family: root.uiFont
                      font.pixelSize: 11
                      font.weight: Font.DemiBold
                    }
                    MouseArea {
                      anchors.fill: parent
                      cursorShape: Qt.PointingHandCursor
                      onClicked: root.runDiffRace()
                    }
                  }
                }
              }

              // Two side-by-side stream panes
              Row {
                anchors.top: diffHead.bottom
                anchors.topMargin: 12
                anchors.bottom: parent.bottom
                anchors.left: parent.left
                anchors.right: parent.right
                spacing: 14
                readonly property real paneW: (width - 14) / 2

                DiffPane {
                  width: parent.paneW
                  height: parent.height
                  tag: "MODEL A"
                  tagColor: root.accentColor
                  title: root.diffLabelA
                  tokens: root.diffTokensA
                  peerTokens: root.diffTokensB
                  tps: root.diffTpsA
                  ppl: diffContainer.st.pplA
                  riskCount: diffContainer.st.riskA
                }

                DiffPane {
                  width: parent.paneW
                  height: parent.height
                  tag: "MODEL B"
                  tagColor: root.forkColor
                  title: root.diffLabelB
                  tokens: root.diffTokensB
                  peerTokens: root.diffTokensA
                  tps: root.diffTpsB
                  ppl: diffContainer.st.pplB
                  riskCount: diffContainer.st.riskB
                }
              }
            }
          }
        }

        // ===================================================================
        // FOOTER: Keyboard Legend + Toast
        // ===================================================================
        Item {
          id: footerBar
          anchors.bottom: parent.bottom
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.leftMargin: 16
          anchors.rightMargin: 16
          anchors.bottomMargin: 12
          height: 22

          Text {
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            text: "1-3 view  ·  Arrows step token  ·  F fork runner-up  ·  R riskiest  ·  G grab selection  ·  C copy  ·  / prompt  ·  Esc close"
            textFormat: Text.PlainText
            color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.50)
            font.family: root.uiFont
            font.pixelSize: 11
          }

          Text {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            visible: root.toastVisible && root.statusToast !== ""
            text: root.statusToast
            textFormat: Text.PlainText
            color: root.accentColor
            font.family: root.uiFont
            font.pixelSize: 11
            font.weight: Font.Medium
          }
        }
      }
    }
  }

  // -------------------------------------------------------------------------
  // Reusable Helper UI Components
  // -------------------------------------------------------------------------

  component ViewTabBtn: Rectangle {
    id: tabBtn
    property string label: ""
    property string sub: ""
    property bool active: false
    signal triggered()

    height: 30
    width: tabRow.implicitWidth + 18
    radius: 8
    color: active
      ? Qt.rgba(root.accentColor.r, root.accentColor.g, root.accentColor.b, 0.24)
      : (tabMouse.containsMouse ? Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.08) : "transparent")
    border.width: 1
    border.color: active ? root.accentColor : Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.16)

    Row {
      id: tabRow
      anchors.centerIn: parent
      spacing: 6
      Text {
        anchors.verticalCenter: parent.verticalCenter
        text: tabBtn.label
        textFormat: Text.PlainText
        color: tabBtn.active ? root.fgColor : Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.72)
        font.family: root.uiFont
        font.pixelSize: 11
        font.weight: tabBtn.active ? Font.DemiBold : Font.Medium
      }
      Text {
        visible: tabBtn.sub !== ""
        anchors.verticalCenter: parent.verticalCenter
        text: tabBtn.sub
        textFormat: Text.PlainText
        color: tabBtn.active ? root.forkColor : root.lowColor
        font.family: root.uiFont
        font.pixelSize: 10
        font.weight: Font.DemiBold
      }
    }

    MouseArea {
      id: tabMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: tabBtn.triggered()
    }
  }

  component SmallPillBtn: Rectangle {
    id: spBtn
    property string label: ""
    property bool active: false
    signal triggered()

    height: 30
    width: spTxt.implicitWidth + 14
    radius: 8
    color: active
      ? Qt.rgba(root.accentColor.r, root.accentColor.g, root.accentColor.b, 0.20)
      : (spMouse.containsMouse ? Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.08) : "transparent")
    border.width: 1
    border.color: active ? root.accentColor : Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.16)

    Text {
      id: spTxt
      anchors.centerIn: parent
      text: spBtn.label
      textFormat: Text.PlainText
      color: spBtn.active ? root.fgColor : Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.78)
      font.family: root.uiFont
      font.pixelSize: 11
      font.weight: spBtn.active ? Font.DemiBold : Font.Normal
    }
    MouseArea {
      id: spMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: spBtn.triggered()
    }
  }

  component VitalsMini: Column {
    property string label: ""
    property string value: ""
    property color valColor: root.fgColor
    spacing: 1
    Text {
      text: label
      textFormat: Text.PlainText
      color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.48)
      font.family: root.uiFont
      font.pixelSize: 9
      font.weight: Font.DemiBold
    }
    Text {
      text: value
      textFormat: Text.PlainText
      color: valColor
      font.family: root.uiFont
      font.pixelSize: 12
      font.weight: Font.DemiBold
    }
  }

  component MiniStatCard: Rectangle {
    property string label: ""
    property string value: ""
    property color valColor: root.fgColor
    height: 46
    radius: 8
    color: Qt.rgba(root.bgColor.r, root.bgColor.g, root.bgColor.b, 0.65)
    border.width: 1
    border.color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.12)

    Column {
      anchors.centerIn: parent
      spacing: 2
      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        text: label
        textFormat: Text.PlainText
        color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.50)
        font.family: root.uiFont
        font.pixelSize: 9
        font.weight: Font.DemiBold
      }
      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        text: value
        textFormat: Text.PlainText
        color: valColor
        font.family: root.uiFont
        font.pixelSize: 12
        font.weight: Font.Bold
      }
    }
  }

  component LegendDot: Row {
    property color col: root.highColor
    property string label: ""
    spacing: 5
    Rectangle {
      width: 8; height: 8; radius: 2
      anchors.verticalCenter: parent.verticalCenter
      color: Qt.rgba(col.r, col.g, col.b, 0.38)
      border.width: 1
      border.color: col
    }
    Text {
      anchors.verticalCenter: parent.verticalCenter
      text: label
      textFormat: Text.PlainText
      color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.62)
      font.family: root.uiFont
      font.pixelSize: 10
    }
  }

  component ActionBtn: Rectangle {
    id: aBtn
    property string label: ""
    property color accent: root.accentColor
    signal triggered()
    height: 32
    radius: 8
    color: aMouse.containsMouse
      ? Qt.rgba(accent.r, accent.g, accent.b, 0.24)
      : Qt.rgba(accent.r, accent.g, accent.b, 0.12)
    border.width: 1
    border.color: Qt.rgba(accent.r, accent.g, accent.b, 0.55)

    Text {
      anchors.centerIn: parent
      text: aBtn.label
      textFormat: Text.PlainText
      color: root.fgColor
      font.family: root.uiFont
      font.pixelSize: 11
      font.weight: Font.DemiBold
    }
    MouseArea {
      id: aMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: aBtn.triggered()
    }
  }

  component DiffPane: Rectangle {
    id: dPane
    property string tag: "MODEL A"
    property color tagColor: root.accentColor
    property string title: ""
    property var tokens: []
    property var peerTokens: []
    property real tps: 0
    property real ppl: 1.0
    property int riskCount: 0

    radius: 10
    color: Qt.rgba(root.bgColor.r, root.bgColor.g, root.bgColor.b, 0.72)
    border.width: 1
    border.color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.14)

    Item {
      anchors.fill: parent
      anchors.margins: 12

      Item {
        id: dpHead
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: 26

        Row {
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          spacing: 8
          Rectangle {
            height: 20; width: dpTagTxt.implicitWidth + 10; radius: 5
            color: Qt.rgba(dPane.tagColor.r, dPane.tagColor.g, dPane.tagColor.b, 0.20)
            Text {
              id: dpTagTxt
              anchors.centerIn: parent
              text: dPane.tag
              textFormat: Text.PlainText
              color: dPane.tagColor
              font.family: root.uiFont
              font.pixelSize: 10
              font.weight: Font.Bold
            }
          }
          Text {
            anchors.verticalCenter: parent.verticalCenter
            text: dPane.title
            textFormat: Text.PlainText
            color: root.fgColor
            font.family: root.uiFont
            font.pixelSize: 12
            font.weight: Font.DemiBold
          }
        }

        Text {
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          text: dPane.tps > 0.1 ? (dPane.tps.toFixed(1) + " tok/s") : "streaming…"
          textFormat: Text.PlainText
          color: Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.65)
          font.family: root.uiFont
          font.pixelSize: 11
        }
      }

      Flickable {
        anchors.top: dpHead.bottom
        anchors.topMargin: 10
        anchors.bottom: dpFoot.top
        anchors.bottomMargin: 10
        anchors.left: parent.left
        anchors.right: parent.right
        contentHeight: dpFlow.implicitHeight + 8
        clip: true

        Flow {
          id: dpFlow
          width: parent.width
          spacing: 3
          Repeater {
            model: dPane.tokens
            delegate: Rectangle {
              required property var modelData
              required property int index
              readonly property color pCol: root.probColor(Number(modelData.prob !== undefined ? modelData.prob : 1))
              readonly property bool diverged: index < dPane.peerTokens.length && dPane.peerTokens[index].text !== modelData.text
              height: 29
              width: dpTokTxt.implicitWidth + 12
              radius: 5
              color: Qt.rgba(pCol.r, pCol.g, pCol.b, 0.16)
              border.width: 1
              border.color: Qt.rgba(pCol.r, pCol.g, pCol.b, 0.42)

              Text {
                id: dpTokTxt
                anchors.centerIn: parent
                text: String(modelData.text || "").replace(/\r/g, "").replace(/\n/g, "↵")
                textFormat: Text.PlainText
                color: root.fgColor
                font.family: root.uiFont
                font.pixelSize: 13
              }

              // Vivid underline on divergent tokens
              Rectangle {
                visible: diverged
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 2
                color: root.lowColor
              }
            }
          }
        }
      }

      Row {
        id: dpFoot
        anchors.bottom: parent.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        height: 24
        spacing: 18

        Text {
          text: "Perplexity: " + dPane.ppl.toFixed(2)
          textFormat: Text.PlainText
          color: dPane.ppl > 1.7 ? root.lowColor : root.highColor
          font.family: root.uiFont
          font.pixelSize: 11
          font.weight: Font.DemiBold
        }
        Text {
          text: "Risk tokens: " + dPane.riskCount
          textFormat: Text.PlainText
          color: dPane.riskCount > 0 ? root.lowColor : Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.72)
          font.family: root.uiFont
          font.pixelSize: 11
        }
      }
    }
  }
}
