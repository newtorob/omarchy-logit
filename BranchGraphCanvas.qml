import QtQuick
import qs.Commons as Commons

// BranchGraphCanvas — Interactive multi-level glowing token probability tree.
//
// Renders the active branch tree left-to-right:
//   - Solid confidence-colored nodes (emerald >= 80%, amber 45–79%, rose < 45%)
//   - Curved Bezier probability ribbons whose thickness reflects token certainty
//   - Auto-sprouting dashed ghost runner-up forks at uncertain tokens (< 72%)
//   - Click any token node to inspect its Top-5 distribution
//   - Click any dashed ghost fork node to grow a new parallel branch live
//   - Drag anywhere on the background to pan wide/deep trees
Item {
  id: graphRoot

  // Array of branch objects:
  // { id, label, parentId, forkIndex, forkText, depth, tokens: [{text, prob, logprob, entropy, margin, cands}] }
  property var branches: []
  property string promptText: ""
  property string activeBranchId: "b0"
  property int selectedTokenIndex: 0
  property bool isLightTheme: false
  property bool isStreaming: false

  signal tokenSelected(string branchId, int tokenIndex)
  signal forkRequested(string parentBranchId, int tokenIndex, string altText)

  readonly property color bgColor: Commons.Color.menu.background
  readonly property color fgColor: Commons.Color.menu.text
  readonly property color accentColor: Commons.Color.accent
  readonly property color highColor: isLightTheme ? "#15803d" : "#9ece6a"
  readonly property color medColor: isLightTheme ? "#b45309" : "#e0af68"
  readonly property color lowColor: isLightTheme ? "#be123c" : "#f7768e"
  readonly property color forkColor: isLightTheme ? "#7c3aed" : "#bb9af7"
  readonly property string uiFont: Commons.Style.font.menuFamily

  property real panX: 0
  property real panY: 0
  property var _hitNodes: []
  property var _hitGhosts: []
  property string _hoverTag: ""

  onBranchesChanged: graphCanvas.requestPaint()
  onActiveBranchIdChanged: graphCanvas.requestPaint()
  onSelectedTokenIndexChanged: graphCanvas.requestPaint()
  onIsLightThemeChanged: graphCanvas.requestPaint()
  onPanXChanged: graphCanvas.requestPaint()
  onPanYChanged: graphCanvas.requestPaint()

  function resetPan() {
    graphRoot.panX = 0
    graphRoot.panY = 0
    graphCanvas.requestPaint()
  }

  function repaint() {
    graphCanvas.requestPaint()
  }

  function probColorHex(p) {
    if (p >= 0.80) return graphRoot.isLightTheme ? "#15803d" : "#9ece6a"
    if (p >= 0.45) return graphRoot.isLightTheme ? "#b45309" : "#e0af68"
    return graphRoot.isLightTheme ? "#be123c" : "#f7768e"
  }

  function probFillRgba(p) {
    if (p >= 0.80) return graphRoot.isLightTheme ? "rgba(21,128,61,0.14)" : "rgba(158,206,106,0.16)"
    if (p >= 0.45) return graphRoot.isLightTheme ? "rgba(180,83,9,0.15)" : "rgba(224,175,104,0.18)"
    return graphRoot.isLightTheme ? "rgba(190,18,60,0.16)" : "rgba(247,118,142,0.22)"
  }

  function cleanLabel(s) {
    var t = String(s || "").replace(/\r/g, "").replace(/\n/g, "↵")
    var trimmed = t.trim()
    if (trimmed === "") return "␣"
    return trimmed.length > 18 ? (trimmed.slice(0, 17) + "…") : trimmed
  }

  function drawRoundedRect(ctx, x, y, w, h, r) {
    var rr = Math.min(r, w / 2, h / 2)
    ctx.beginPath()
    ctx.moveTo(x + rr, y)
    ctx.arcTo(x + w, y, x + w, y + h, rr)
    ctx.arcTo(x + w, y + h, x, y + h, rr)
    ctx.arcTo(x, y + h, x, y, rr)
    ctx.arcTo(x, y, x + w, y, rr)
    ctx.closePath()
  }

  function findBranch(id) {
    for (var i = 0; i < graphRoot.branches.length; i++) {
      if (graphRoot.branches[i].id === id) return graphRoot.branches[i]
    }
    return null
  }

  function hasExistingChildFork(parentId, tokIdx, altText) {
    for (var i = 0; i < graphRoot.branches.length; i++) {
      var b = graphRoot.branches[i]
      if (b.parentId === parentId && b.forkIndex === tokIdx && b.forkText === altText) return true
    }
    return false
  }

  function hasExistingSiblingOrParentChoice(branchObj, tokIdx, altText) {
    if (!branchObj) return false
    // Already exists as a child fork off this branch at tokIdx
    if (graphRoot.hasExistingChildFork(branchObj.id, tokIdx, altText)) return true
    // If tokIdx is this child branch's own forkIndex, avoid suggesting parent's or sibling's token
    if (branchObj.parentId && tokIdx === branchObj.forkIndex) {
      var parent = graphRoot.findBranch(branchObj.parentId)
      if (parent && parent.tokens && parent.tokens[tokIdx] && parent.tokens[tokIdx].text === altText) return true
      if (graphRoot.hasExistingChildFork(branchObj.parentId, tokIdx, altText)) return true
    }
    return false
  }

  Canvas {
    id: graphCanvas
    anchors.fill: parent
    onWidthChanged: requestPaint()
    onHeightChanged: requestPaint()

    onPaint: {
      var ctx = getContext("2d")
      var W = width
      var H = height
      if (W <= 10 || H <= 10) return

      ctx.reset()
      ctx.clearRect(0, 0, W, H)

      // Subtle architectural blueprint dot-grid background
      ctx.fillStyle = graphRoot.isLightTheme ? "rgba(15,23,42,0.03)" : "rgba(10,12,20,0.35)"
      ctx.fillRect(0, 0, W, H)
      ctx.fillStyle = graphRoot.isLightTheme ? "rgba(15,23,42,0.08)" : "rgba(122,162,247,0.11)"
      var gridStep = 28
      var ox = ((graphRoot.panX % gridStep) + gridStep) % gridStep
      var oy = ((graphRoot.panY % gridStep) + gridStep) % gridStep
      for (var gx = ox; gx < W; gx += gridStep) {
        for (var gy = oy; gy < H; gy += gridStep) {
          ctx.fillRect(gx, gy, 1.5, 1.5)
        }
      }

      var branches = graphRoot.branches || []
      var hitNodes = []
      var hitGhosts = []

      if (branches.length === 0) {
        graphRoot._hitNodes = []
        graphRoot._hitGhosts = []
        ctx.fillStyle = graphRoot.isLightTheme ? "rgba(15,23,42,0.55)" : "rgba(192,202,245,0.55)"
        ctx.font = "13px \"" + graphRoot.uiFont + "\", monospace"
        ctx.textAlign = "center"
        ctx.fillText("Enter a prompt or pick a preset above to stream the live Branch Graph", W / 2, H / 2)
        ctx.textAlign = "start"
        return
      }

      ctx.save()
      ctx.translate(graphRoot.panX, graphRoot.panY)

      // Step 1: Collect ghost forks per branch (auto-sprout off uncertain tokens + selected token)
      var ghostRows = [] // { parentId, tokIdx, text, prob, parentRowIdx }
      var rowByBranch = ({})
      var rows = [] // each row is either { type:"branch", branch } or { type:"ghost", parentId, tokIdx, text, prob }

      // Build depth-first visual ordering so child branches & ghosts appear neatly beneath their parent!
      function collectSubtree(branchId) {
        var b = graphRoot.findBranch(branchId)
        if (!b) return
        rowByBranch[b.id] = rows.length
        rows.push({ type: "branch", branch: b })

        // Collect child branches grouped by forkIndex
        var childBranches = []
        for (var ci = 0; ci < branches.length; ci++) {
          if (branches[ci].parentId === b.id) childBranches.push(branches[ci])
        }
        childBranches.sort(function (a, c) { return a.forkIndex - c.forkIndex })

        for (var cb = 0; cb < childBranches.length; cb++) {
          collectSubtree(childBranches[cb].id)
        }

        // Auto-sprout up to 2 highest-probability unexplored ghost forks for the active branch
        // (prioritizing the selected token if uncertain, otherwise the top uncertain fork point)
        if (b.id === graphRoot.activeBranchId || branches.length === 1) {
          var toks = b.tokens || []
          var minScan = b.parentId ? (b.forkIndex + 1) : 0
          var bestIdx = -1
          var bestScore = 999
          // If the user explicitly selected a token with >=2 candidates on this branch's own span, offer ghosts on it
          if (b.id === graphRoot.activeBranchId && graphRoot.selectedTokenIndex >= minScan && graphRoot.selectedTokenIndex < toks.length) {
            var selTok = toks[graphRoot.selectedTokenIndex]
            if (selTok && selTok.cands && selTok.cands.length >= 2 && selTok.prob < 0.82) {
              bestIdx = graphRoot.selectedTokenIndex
            }
          }
          if (bestIdx === -1) {
            for (var ti = minScan; ti < toks.length; ti++) {
              var tk = toks[ti]
              if (tk && tk.cands && tk.cands.length >= 2 && tk.prob < 0.72 && tk.prob < bestScore) {
                bestScore = tk.prob
                bestIdx = ti
              }
            }
          }
          if (bestIdx >= 0) {
            var forkTok = toks[bestIdx]
            var added = 0
            for (var k = 0; k < forkTok.cands.length && added < 2; k++) {
              var cand = forkTok.cands[k]
              if (!cand || cand.text === forkTok.text) continue
              if (cand.prob < 0.08) continue
              if (graphRoot.hasExistingSiblingOrParentChoice(b, bestIdx, cand.text)) continue
              rows.push({
                type: "ghost",
                parentId: b.id,
                tokIdx: bestIdx,
                text: cand.text,
                prob: cand.prob
              })
              added++
            }
          }
        }
      }

      collectSubtree(branches[0].id)

      // Step 2: Compute Y coordinates for every row (centered comfortably inside canvas height)
      var rowGap = Math.max(64, Math.min(86, (H - 72) / Math.max(2, rows.length)))
      var totalH = (rows.length - 1) * rowGap
      var startY = Math.max(64, (H - totalH) / 2)

      // Root prompt anchor card on the far left
      var rootX = 20
      var rootY = startY
      var rootW = 148
      var rootH = 48

      // Track each token's rendered (x, y, w) by branchId so children/ghosts anchor cleanly!
      var nodePosByBranch = ({})
      function resolveTokenPos(brId, tokIdx) {
        var curId = brId
        var guard = 0
        while (curId && guard < 12) {
          var arr = nodePosByBranch[curId]
          if (arr && arr[tokIdx]) return arr[tokIdx]
          var bRec = graphRoot.findBranch(curId)
          curId = bRec ? bRec.parentId : ""
          guard++
        }
        return null
      }

      // Step 3: Measure & place token nodes for each branch row
      ctx.font = "600 13px \"" + graphRoot.uiFont + "\", monospace"
      for (var r = 0; r < rows.length; r++) {
        if (rows[r].type !== "branch") continue
        var br = rows[r].branch
        var ry = startY + r * rowGap
        var positions = []

        var curX = rootX + rootW + 26
        if (br.parentId && nodePosByBranch[br.parentId]) {
          var pPos = nodePosByBranch[br.parentId]
          var anchorIdx = Math.max(0, Math.min(pPos.length - 1, br.forkIndex - 1))
          if (br.forkIndex === 0) {
            curX = rootX + rootW + 44
          } else if (pPos[anchorIdx]) {
            curX = pPos[anchorIdx].x + pPos[anchorIdx].w + 40
          }
        }

        var bToks = br.tokens || []
        var startTok = br.parentId ? Math.max(0, br.forkIndex) : 0
        for (var t = startTok; t < bToks.length; t++) {
          var tok = bToks[t]
          var lbl = graphRoot.cleanLabel(tok.text)
          var tw = Math.max(32, Math.min(146, ctx.measureText(lbl).width + 16))
          positions[t] = { x: curX, y: ry, w: tw, h: 34, tok: tok, idx: t }
          curX += tw + 8
        }
        nodePosByBranch[br.id] = positions
      }

      // Step 4: Draw Root Prompt Spine Node
      graphRoot.drawRoundedRect(ctx, rootX, rootY - rootH / 2, rootW, rootH, 10)
      ctx.fillStyle = graphRoot.isLightTheme ? "#ffffff" : "#1a1b26"
      ctx.fill()
      ctx.lineWidth = 1.6
      ctx.strokeStyle = graphRoot.isLightTheme ? "#2563eb" : "#7aa2f7"
      ctx.stroke()

      ctx.fillStyle = graphRoot.isLightTheme ? "#64748b" : "#7aa2f7"
      ctx.font = "700 10px \"" + graphRoot.uiFont + "\", monospace"
      ctx.fillText("PROMPT · KV PREFIX", rootX + 10, rootY - 6)

      ctx.fillStyle = graphRoot.isLightTheme ? "#0f172a" : "#c0caf5"
      ctx.font = "600 12px \"" + graphRoot.uiFont + "\", monospace"
      var pDisp = String(graphRoot.promptText || "Sandbox prompt").trim()
      if (pDisp.length > 17) pDisp = pDisp.slice(0, 16) + "…"
      ctx.fillText(pDisp, rootX + 10, rootY + 12)

      // Step 5: Draw Curved Bezier Probability Ribbons & Nodes for every row
      for (var ri = 0; ri < rows.length; ri++) {
        var row = rows[ri]
        var y = startY + ri * rowGap

        if (row.type === "branch") {
          var bObj = row.branch
          var isAct = (bObj.id === graphRoot.activeBranchId)
          var bPos = nodePosByBranch[bObj.id] || []
          var sIdx = bObj.parentId ? Math.max(0, bObj.forkIndex) : 0
          var firstNode = bPos[sIdx]

          // Connector from root or parent junction to first token of this branch
          if (firstNode) {
            var srcX = rootX + rootW
            var srcY = rootY
            if (bObj.parentId && nodePosByBranch[bObj.parentId]) {
              var pp = nodePosByBranch[bObj.parentId]
              if (bObj.forkIndex > 0 && pp[bObj.forkIndex - 1]) {
                srcX = pp[bObj.forkIndex - 1].x + pp[bObj.forkIndex - 1].w
                srcY = pp[bObj.forkIndex - 1].y
              } else {
                var pRow = rowByBranch[bObj.parentId]
                srcY = pRow !== undefined ? (startY + pRow * rowGap) : rootY
              }
            }

            var fProb = firstNode.tok ? Number(firstNode.tok.prob || 0.5) : 0.5
            var ribbonW = Math.max(2.2, Math.min(8.5, fProb * 10.5))
            var ribColor = bObj.parentId
              ? (isAct ? String(graphRoot.forkColor) : graphRoot.probColorHex(fProb))
              : graphRoot.probColorHex(fProb)
            ctx.save()
            ctx.beginPath()
            ctx.moveTo(srcX, srcY)
            var mid = (srcX + firstNode.x) / 2
            ctx.bezierCurveTo(mid, srcY, mid, y, firstNode.x, y)
            // Soft luminous halo behind curved fork ribbons
            if (bObj.parentId) {
              ctx.strokeStyle = ribColor
              ctx.globalAlpha = isAct ? 0.22 : 0.14
              ctx.lineWidth = ribbonW + 7
              ctx.stroke()
            }
            ctx.globalAlpha = isAct ? 0.96 : 0.72
            ctx.strokeStyle = ribColor
            ctx.lineWidth = bObj.parentId ? ribbonW : 2.5
            ctx.stroke()

            // Glowing fork junction dot on parent branch
            if (bObj.parentId) {
              ctx.globalAlpha = 0.28
              ctx.beginPath()
              ctx.arc(srcX, srcY, 8.5, 0, Math.PI * 2)
              ctx.fillStyle = String(graphRoot.forkColor)
              ctx.fill()
              ctx.globalAlpha = 1.0
              ctx.beginPath()
              ctx.arc(srcX, srcY, 4.2, 0, Math.PI * 2)
              ctx.fillStyle = String(graphRoot.forkColor)
              ctx.fill()
            }
            ctx.restore()
          }

          // Branch label tag above first token of child branch
          if (bObj.parentId && firstNode) {
            ctx.fillStyle = isAct ? String(graphRoot.forkColor) : (graphRoot.isLightTheme ? "#475569" : "#9aa5ce")
            ctx.font = "700 10px \"" + graphRoot.uiFont + "\", monospace"
            var pctTxt = firstNode.tok ? (" · " + Math.round(firstNode.tok.prob * 100) + "%") : ""
            ctx.fillText("FORK · " + bObj.label + pctTxt, firstNode.x, y - 22)
          }

          // Draw token nodes along this branch
          var prevNode = null
          for (var tkIdx = sIdx; tkIdx < bPos.length; tkIdx++) {
            var np = bPos[tkIdx]
            if (!np) continue

            // Horizontal ribbon between sequential tokens
            if (prevNode) {
              ctx.beginPath()
              ctx.moveTo(prevNode.x + prevNode.w, prevNode.y)
              ctx.lineTo(np.x, np.y)
              ctx.strokeStyle = isAct
                ? (graphRoot.isLightTheme ? "rgba(15,23,42,0.24)" : "rgba(192,202,245,0.32)")
                : (graphRoot.isLightTheme ? "rgba(15,23,42,0.16)" : "rgba(192,202,245,0.20)")
              ctx.lineWidth = Math.max(1.2, Math.min(3.5, Number(np.tok.prob || 0.5) * 3.5))
              ctx.stroke()
            }

            var isSel = isAct && (tkIdx === graphRoot.selectedTokenIndex)
            var isForkHead = (bObj.parentId && tkIdx === sIdx)
            var tag = "n:" + bObj.id + ":" + tkIdx
            var isHov = (graphRoot._hoverTag === tag)
            var pCol = graphRoot.probColorHex(np.tok.prob)

            ctx.save()
            ctx.globalAlpha = isAct ? 1.0 : 0.84
            graphRoot.drawRoundedRect(ctx, np.x, np.y - np.h / 2, np.w, np.h, 7)
            ctx.fillStyle = graphRoot.probFillRgba(np.tok.prob)
            ctx.fill()
            ctx.lineWidth = isSel ? 2.2 : (isHov || isForkHead ? 1.6 : 1.0)
            ctx.strokeStyle = isSel
              ? String(graphRoot.accentColor)
              : (isForkHead ? String(graphRoot.forkColor) : pCol)
            ctx.stroke()

            // Bottom certainty meter bar inside node
            var barW = Math.max(4, (np.w - 8) * Math.max(0.04, Math.min(1.0, Number(np.tok.prob || 0))))
            ctx.fillStyle = pCol
            ctx.fillRect(np.x + 4, np.y + np.h / 2 - 3.5, barW, 2.2)

            // Token text
            ctx.fillStyle = graphRoot.isLightTheme ? "#0f172a" : "#e2e8f0"
            ctx.font = (isSel || isForkHead ? "700 " : "600 ") + "13px \"" + graphRoot.uiFont + "\", monospace"
            ctx.textBaseline = "middle"
            ctx.fillText(graphRoot.cleanLabel(np.tok.text), np.x + 8, np.y - 1)
            ctx.textBaseline = "alphabetic"
            ctx.restore()

            hitNodes.push({
              tag: tag,
              branchId: bObj.id,
              tokIdx: tkIdx,
              x: np.x + graphRoot.panX,
              y: np.y - np.h / 2 + graphRoot.panY,
              w: np.w,
              h: np.h
            })
            prevNode = np
          }
        } else if (row.type === "ghost") {
          // Dashed glowing runner-up ghost fork node — click to grow live!
          var gSrcX = rootX + rootW
          var gSrcY = rootY
          var anchorNode = row.tokIdx > 0 ? resolveTokenPos(row.parentId, row.tokIdx - 1) : null
          if (anchorNode) {
            gSrcX = anchorNode.x + anchorNode.w
            gSrcY = anchorNode.y
          } else if (rowByBranch[row.parentId] !== undefined) {
            gSrcY = startY + rowByBranch[row.parentId] * rowGap
          }

          var gx = gSrcX + 44
          var gLbl = "+ " + graphRoot.cleanLabel(row.text) + "  " + Math.round(row.prob * 100) + "%"
          ctx.font = "600 12px \"" + graphRoot.uiFont + "\", monospace"
          var gw = Math.max(122, Math.min(220, ctx.measureText(gLbl).width + 24))
          var gh = 34
          var gTag = "g:" + row.parentId + ":" + row.tokIdx + ":" + row.text
          var gHov = (graphRoot._hoverTag === gTag)
          var gCol = graphRoot.probColorHex(row.prob)

          // Curved dashed probability ribbon
          ctx.save()
          ctx.beginPath()
          ctx.moveTo(gSrcX, gSrcY)
          var gMid = (gSrcX + gx) / 2
          ctx.bezierCurveTo(gMid, gSrcY, gMid, y, gx, y)
          ctx.setLineDash([5, 4])
          ctx.strokeStyle = gHov ? String(graphRoot.forkColor) : gCol
          ctx.globalAlpha = gHov ? 0.95 : 0.55
          ctx.lineWidth = Math.max(1.8, Math.min(7.5, row.prob * 9.5))
          ctx.stroke()

          // Anchor dot
          ctx.setLineDash([])
          ctx.beginPath()
          ctx.arc(gSrcX, gSrcY, 3.5, 0, Math.PI * 2)
          ctx.fillStyle = String(graphRoot.forkColor)
          ctx.fill()

          // Dashed ghost pill
          graphRoot.drawRoundedRect(ctx, gx, y - gh / 2, gw, gh, 8)
          ctx.fillStyle = gHov
            ? (graphRoot.isLightTheme ? "rgba(124,58,237,0.14)" : "rgba(187,154,247,0.22)")
            : (graphRoot.isLightTheme ? "rgba(255,255,255,0.8)" : "rgba(22,24,38,0.82)")
          ctx.fill()
          ctx.setLineDash([4, 3])
          ctx.lineWidth = gHov ? 1.8 : 1.2
          ctx.strokeStyle = gHov ? String(graphRoot.forkColor) : gCol
          ctx.globalAlpha = gHov ? 1.0 : 0.78
          ctx.stroke()

          ctx.setLineDash([])
          ctx.fillStyle = gHov ? (graphRoot.isLightTheme ? "#5b21b6" : "#e9d5ff") : (graphRoot.isLightTheme ? "#334155" : "#c0caf5")
          ctx.textBaseline = "middle"
          ctx.fillText(gLbl, gx + 10, y)
          ctx.textBaseline = "alphabetic"

          // Hint label to the right of ghost pill
          ctx.fillStyle = graphRoot.isLightTheme ? "rgba(100,116,139,0.75)" : "rgba(169,177,214,0.55)"
          ctx.font = "11px \"" + graphRoot.uiFont + "\", monospace"
          ctx.textBaseline = "middle"
          ctx.fillText("click to fork live →", gx + gw + 10, y)
          ctx.textBaseline = "alphabetic"
          ctx.restore()

          hitGhosts.push({
            tag: gTag,
            parentId: row.parentId,
            tokIdx: row.tokIdx,
            text: row.text,
            x: gx + graphRoot.panX,
            y: y - gh / 2 + graphRoot.panY,
            w: gw + 115,
            h: gh
          })
        }
      }

      ctx.restore()
      graphRoot._hitNodes = hitNodes
      graphRoot._hitGhosts = hitGhosts
    }
  }

  MouseArea {
    id: graphMouse
    anchors.fill: parent
    hoverEnabled: true
    property bool dragging: false
    property real pressX: 0
    property real pressY: 0
    property real startPanX: 0
    property real startPanY: 0
    property bool moved: false

    cursorShape: dragging ? Qt.ClosedHandCursor : (graphRoot._hoverTag !== "" ? Qt.PointingHandCursor : Qt.OpenHandCursor)

    function findHit(mx, my) {
      for (var g = 0; g < graphRoot._hitGhosts.length; g++) {
        var gh = graphRoot._hitGhosts[g]
        if (mx >= gh.x && mx <= gh.x + gh.w && my >= gh.y && my <= gh.y + gh.h) {
          return { kind: "ghost", item: gh }
        }
      }
      for (var n = 0; n < graphRoot._hitNodes.length; n++) {
        var nd = graphRoot._hitNodes[n]
        if (mx >= nd.x && mx <= nd.x + nd.w && my >= nd.y && my <= nd.y + nd.h) {
          return { kind: "node", item: nd }
        }
      }
      return null
    }

    onPressed: function (mouse) {
      dragging = true
      moved = false
      pressX = mouse.x
      pressY = mouse.y
      startPanX = graphRoot.panX
      startPanY = graphRoot.panY
    }

    onPositionChanged: function (mouse) {
      if (dragging) {
        var dx = mouse.x - pressX
        var dy = mouse.y - pressY
        if (Math.abs(dx) > 4 || Math.abs(dy) > 4) moved = true
        if (moved) {
          graphRoot.panX = Math.max(-2400, Math.min(200, startPanX + dx))
          graphRoot.panY = Math.max(-600, Math.min(300, startPanY + dy))
        }
        return
      }
      var h = findHit(mouse.x, mouse.y)
      var nextTag = h ? h.item.tag : ""
      if (nextTag !== graphRoot._hoverTag) {
        graphRoot._hoverTag = nextTag
        graphCanvas.requestPaint()
      }
    }

    onReleased: function (mouse) {
      dragging = false
      if (!moved) {
        var h = findHit(mouse.x, mouse.y)
        if (h) {
          if (h.kind === "ghost") {
            graphRoot.forkRequested(h.item.parentId, h.item.tokIdx, h.item.text)
          } else if (h.kind === "node") {
            graphRoot.tokenSelected(h.item.branchId, h.item.tokIdx)
          }
        }
      }
    }

    onExited: {
      if (graphRoot._hoverTag !== "") {
        graphRoot._hoverTag = ""
        graphCanvas.requestPaint()
      }
    }

    onWheel: function (wheel) {
      var delta = (wheel.angleDelta.x !== 0 ? wheel.angleDelta.x : wheel.angleDelta.y) * 0.55
      graphRoot.panX = Math.max(-2400, Math.min(200, graphRoot.panX + delta))
      wheel.accepted = true
    }
  }

  // Bottom-left subtle canvas legend overlay
  Rectangle {
    anchors.left: parent.left
    anchors.bottom: parent.bottom
    anchors.margins: 10
    height: 24
    width: legendTxt.implicitWidth + 16
    radius: 6
    color: Qt.rgba(graphRoot.bgColor.r, graphRoot.bgColor.g, graphRoot.bgColor.b, 0.86)
    border.width: 1
    border.color: Qt.rgba(graphRoot.fgColor.r, graphRoot.fgColor.g, graphRoot.fgColor.b, 0.14)

    Text {
      id: legendTxt
      anchors.centerIn: parent
      text: "Ribbon width = certainty  ·  Click any dashed + ghost node to fork live  ·  Drag or scroll to pan"
      textFormat: Text.PlainText
      color: Qt.rgba(graphRoot.fgColor.r, graphRoot.fgColor.g, graphRoot.fgColor.b, 0.68)
      font.family: graphRoot.uiFont
      font.pixelSize: 11
    }
  }

  // Bottom-right Reset Pan button (visible only when panned)
  Rectangle {
    visible: Math.abs(graphRoot.panX) > 4 || Math.abs(graphRoot.panY) > 4
    anchors.right: parent.right
    anchors.bottom: parent.bottom
    anchors.margins: 10
    height: 24
    width: resetPanTxt.implicitWidth + 16
    radius: 6
    color: Qt.rgba(graphRoot.accentColor.r, graphRoot.accentColor.g, graphRoot.accentColor.b, 0.22)
    border.width: 1
    border.color: graphRoot.accentColor

    Text {
      id: resetPanTxt
      anchors.centerIn: parent
      text: "Center Graph"
      textFormat: Text.PlainText
      color: graphRoot.fgColor
      font.family: graphRoot.uiFont
      font.pixelSize: 10
      font.weight: Font.Medium
    }

    MouseArea {
      anchors.fill: parent
      cursorShape: Qt.PointingHandCursor
      onClicked: graphRoot.resetPan()
    }
  }
}
