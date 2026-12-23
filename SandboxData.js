.pragma library

// Interactive multi-level sandbox datasets & real softmax/entropy math for Logit.
// Used automatically when no loopback LLM server is running on 127.0.0.1 so
// first-time users can immediately explore live token confidence, multi-level
// branching forks, and A vs B divergence.

var PRESETS = [
  {
    key: "rails",
    shortLabel: "SQLite vs Postgres",
    prompt: "Single-node Rails 8 production app: SQLite or PostgreSQL?",
    prefix: [
      { t: "For", logits: [["For", 4.9], ["On", 2.0], ["With", 1.4], ["In", 1.0], ["If", 0.4]] },
      { t: " Rails 8,", logits: [[" Rails 8,", 5.0], [" Rails,", 2.5], [" web apps,", 1.2], [" Ruby,", 0.7], [" this,", 0.3]] },
      { t: " use", logits: [[" use", 5.1], [" pick", 2.1], [" choose", 1.5], [" run", 1.0], [" start", 0.5]] }
    ],
    rootForkTok: { t: " SQLite", logits: [[" SQLite", 2.95], [" PostgreSQL", 2.86], [" DuckDB", 2.28], [" MariaDB", 1.05], [" MySQL", 0.62]] },
    branches: {
      " SQLite": [
        { t: " in", logits: [[" in", 4.6], [" with", 3.1], [" on", 2.0], [" using", 1.2], [" for", 0.8]] },
        { t: " WAL", logits: [[" WAL", 5.3], [" journal", 1.4], [" write", 0.8], [" strict", 0.5], [" fast", 0.2]] },
        { t: " mode", logits: [[" mode", 5.4], [" enabled", 1.9], [" config", 0.9], [" +", 0.5], [" setup", 0.3]] },
        { t: " to cut", logits: [[" to cut", 4.2], [" to skip", 3.3], [" avoiding", 2.5], [" killing", 1.7], [" with zero", 1.1]] },
        { t: " network", logits: [[" network", 4.6], [" TCP", 2.9], [" socket", 2.1], [" DB", 1.6], [" extra", 1.2]] },
        { t: " hops", logits: [[" hops", 4.4], [" latency", 3.5], [" trips", 2.6], [" cost", 1.9], [" drag", 1.1]] },
        { t: " with", logits: [[" with", 5.1], [" alongside", 1.9], [" under", 1.2], [" via", 0.8], [" plus", 0.5]] },
        { t: " Solid Queue", logits: [[" Solid Queue", 3.8], [" Litestream", 3.25], [" Solid Cache", 2.65], [" Kamal", 1.8], [" ActiveRecord", 1.2]] },
        { t: " + Litestream.", logits: [[" + Litestream.", 4.8], [" + Solid Cache.", 3.1], [" on NVMe.", 2.0], [" + S3.", 1.4], [" + Kamal.", 1.0]] }
      ],
      " PostgreSQL": [
        { t: " for", logits: [[" for", 4.7], [" to get", 3.1], [" when", 2.3], [" with", 1.7], [" if", 1.1]] },
        { t: " concurrent", logits: [[" concurrent", 4.4], [" row-level", 3.4], [" full", 2.5], [" true", 2.0], [" native", 1.5]] },
        { t: " MVCC", logits: [[" MVCC", 4.6], [" writes", 3.5], [" locking", 2.2], [" JSONB", 1.9], [" indexes", 1.3]] },
        { t: " writes,", logits: [[" writes,", 4.7], [" locks,", 2.8], [" queries,", 2.1], [" speed,", 1.6], [" ops,", 1.2]] },
        { t: " JSONB,", logits: [[" JSONB,", 4.1], [" GIN,", 3.4], [" partial,", 2.5], [" trigram,", 2.0], [" full-text,", 1.6]] },
        { t: " and", logits: [[" and", 5.0], [" plus", 2.8], [" with", 2.1], [" or", 1.4], [" over", 1.0]] },
        { t: " pgvector", logits: [[" pgvector", 4.2], [" full-text", 3.2], [" advisory", 2.5], [" GIN", 2.0], [" PostGIS", 1.5]] },
        { t: " locally.", logits: [[" locally.", 4.9], [" on Unix.", 3.3], [" on NVMe.", 2.1], [" zero-hop.", 1.5], [" in-box.", 1.0]] }
      ],
      " DuckDB": [
        { t: " for", logits: [[" for", 4.6], [" on", 3.2], [" with", 2.4], [" only for", 1.9], [" when", 1.3]] },
        { t: " OLAP", logits: [[" OLAP", 4.7], [" analytics", 3.8], [" columnar", 3.0], [" Parquet", 2.1], [" batch", 1.4]] },
        { t: " queries,", logits: [[" queries,", 4.5], [" analytics,", 3.7], [" scans,", 2.4], [" reports,", 1.9], [" not", 1.5]] },
        { t: " not", logits: [[" not", 5.2], [" rather", 1.9], [" instead", 1.2], [" never", 0.9], [" vs", 0.5]] },
        { t: " OLTP", logits: [[" OLTP", 4.9], [" web", 2.8], [" Rails", 2.2], [" row", 1.7], [" write", 1.3]] },
        { t: " writes —", logits: [[" writes —", 4.6], [" apps —", 3.2], [" traffic.", 2.5], [" CRUD.", 1.8], [" rows.", 1.4]] },
        { t: " pair beside", logits: [[" pair beside", 4.2], [" run with", 3.3], [" attach to", 2.5], [" keep near", 1.8], [" sync from", 1.3]] },
        { t: " SQLite.", logits: [[" SQLite.", 4.7], [" Postgres.", 3.6], [" Parquet.", 2.0], [" S3.", 1.4], [" NVMe.", 1.0]] }
      ],
      " Litestream": [
        { t: " streaming", logits: [[" streaming", 4.5], [" replicating", 3.5], [" syncing", 2.8], [" backing", 2.1], [" shipping", 1.5]] },
        { t: " WAL", logits: [[" WAL", 5.1], [" pages", 2.5], [" frames", 2.0], [" deltas", 1.4], [" diffs", 1.0]] },
        { t: " frames", logits: [[" frames", 4.6], [" segments", 3.3], [" logs", 2.5], [" writes", 1.9], [" chunks", 1.4]] },
        { t: " straight", logits: [[" straight", 4.3], [" directly", 3.6], [" live", 2.7], [" continuously", 2.0], [" safely", 1.5]] },
        { t: " to S3.", logits: [[" to S3.", 4.9], [" to R2.", 3.6], [" off-box.", 2.4], [" to object", 1.7], [" every 1s.", 1.3]] }
      ],
      " pgvector,": [
        { t: " advisory", logits: [[" advisory", 4.1], [" partial", 3.4], [" GIN", 2.8], [" full-text", 2.4], [" HNSW", 2.0]] },
        { t: " locks,", logits: [[" locks,", 4.6], [" indexes,", 3.2], [" search,", 2.6], [" queues,", 2.1], [" scans,", 1.5]] },
        { t: " and", logits: [[" and", 5.0], [" plus", 2.7], [" with", 2.1], [" all", 1.5], [" in", 1.0]] },
        { t: " zero", logits: [[" zero", 4.4], [" no", 3.2], [" single", 2.4], [" clean", 1.8], [" native", 1.4]] },
        { t: " rewrite", logits: [[" rewrite", 4.3], [" migration", 3.6], [" lock-in", 2.3], [" drift", 1.7], [" split", 1.3]] },
        { t: " later.", logits: [[" later.", 4.9], [" pain.", 2.8], [" work.", 2.0], [" cost.", 1.4], [" risk.", 1.0]] }
      ]
    }
  },
  {
    key: "daemon",
    shortLabel: "Linux Daemon Lang",
    prompt: "Best systems language for a low-latency Linux Wayland daemon?",
    prefix: [
      { t: "Pick", logits: [["Pick", 4.6], ["Choose", 3.0], ["Use", 2.4], ["Start", 1.7], ["Go", 1.1]] },
      { t: " one:", logits: [[" one:", 4.7], [" cleanly:", 2.5], [" wisely:", 1.9], [" carefully:", 1.4], [" fast:", 0.9]] }
    ],
    rootForkTok: { t: " Rust", logits: [[" Rust", 3.05], [" Zig", 2.85], [" Go", 2.38], [" C++", 1.35], [" C", 0.95]] },
    branches: {
      " Rust": [
        { t: " gives", logits: [[" gives", 4.4], [" delivers", 3.3], [" offers", 2.9], [" brings", 2.2], [" has", 1.7]] },
        { t: " zero", logits: [[" zero", 4.8], [" no", 3.1], [" flat", 2.3], [" strict", 1.8], [" tiny", 1.4]] },
        { t: " GC", logits: [[" GC", 5.1], [" runtime", 2.7], [" pause", 2.1], [" heap", 1.5], [" latency", 1.1]] },
        { t: " pauses", logits: [[" pauses", 5.3], [" jitter", 2.6], [" spikes", 2.2], [" stalls", 1.7], [" cost", 1.2]] },
        { t: " and", logits: [[" and", 5.0], [" plus", 2.6], [" with", 2.1], [",", 1.7], [" via", 1.1]] },
        { t: " mature", logits: [[" mature", 4.2], [" native", 3.4], [" strong", 2.7], [" solid", 2.3], [" fast", 1.9]] },
        { t: " wayland-rs", logits: [[" wayland-rs", 3.85], [" smithay", 3.35], [" tokio", 2.6], [" io_uring", 2.0], [" zbus", 1.5]] },
        { t: " crates", logits: [[" crates", 4.7], [" bindings", 3.3], [" support", 2.5], [" APIs", 1.9], [" libs", 1.3]] },
        { t: " at ~2 MB", logits: [[" at ~2 MB", 4.1], [" in <5 MB", 3.3], [" with tiny", 2.5], [" under 3 MB", 2.0], [" at low", 1.5]] },
        { t: " RSS.", logits: [[" RSS.", 5.0], [" RAM.", 2.4], [" memory.", 2.1], [" footprint.", 1.7], [" size.", 1.3]] }
      ],
      " Zig": [
        { t: " imports", logits: [[" imports", 4.3], [" calls", 3.3], [" links", 2.9], [" binds", 2.2], [" wraps", 1.6]] },
        { t: " libwayland", logits: [[" libwayland", 4.8], [" C headers", 3.6], [" epoll", 2.4], [" DRM", 2.0], [" libc", 1.5]] },
        { t: " directly", logits: [[" directly", 4.7], [" natively", 3.1], [" cleanly", 2.5], [" inline", 1.9], [" fast", 1.4]] },
        { t: " with", logits: [[" with", 5.0], [" using", 2.8], [" via", 2.2], [" zero", 1.7], [" plus", 1.2]] },
        { t: " explicit", logits: [[" explicit", 4.5], [" arena", 3.3], [" custom", 2.9], [" fixed", 2.2], [" tiny", 1.7]] },
        { t: " allocators", logits: [[" allocators", 4.9], [" arenas", 2.8], [" buffers", 2.4], [" pools", 1.9], [" memory", 1.3]] },
        { t: " and", logits: [[" and", 4.9], [",", 2.6], [" plus", 2.1], [" in", 1.5], [" for", 1.2]] },
        { t: " sub-second", logits: [[" sub-second", 4.3], [" instant", 3.2], [" 200ms", 2.3], [" fast", 2.0], [" tiny", 1.6]] },
        { t: " rebuilds.", logits: [[" rebuilds.", 4.7], [" compiles.", 3.7], [" builds.", 2.9], [" binaries.", 2.0], [" loops.", 1.5]] }
      ],
      " Go": [
        { t: " ships", logits: [[" ships", 4.2], [" builds", 3.3], [" wins", 2.7], [" shines", 2.3], [" runs", 1.8]] },
        { t: " fastest", logits: [[" fastest", 4.3], [" cleanly", 3.1], [" quickly", 2.7], [" today", 2.1], [" easily", 1.7]] },
        { t: " with", logits: [[" with", 4.8], [" via", 2.8], [" using", 2.4], [" when", 1.8], [" for", 1.4]] },
        { t: " goroutines", logits: [[" goroutines", 4.9], [" channels", 3.1], [" netpoll", 2.5], [" sockets", 1.7], [" IPC", 1.4]] },
        { t: " making", logits: [[" making", 4.5], [" keeping", 3.1], [" handling", 2.6], [" turning", 2.1], [" wiring", 1.4]] },
        { t: " Unix", logits: [[" Unix", 4.6], [" socket", 3.5], [" D-Bus", 2.7], [" IPC", 2.4], [" event", 1.8]] },
        { t: " socket", logits: [[" socket", 5.0], [" fan-out", 2.8], [" loops", 2.3], [" streams", 1.9], [" RPC", 1.4]] },
        { t: " IPC", logits: [[" IPC", 4.7], [" servers", 3.2], [" listeners", 2.7], [" routing", 2.3], [" code", 1.8]] },
        { t: " trivial.", logits: [[" trivial.", 4.6], [" effortless.", 3.2], [" boring.", 2.8], [" clean.", 2.3], [" fast.", 1.7]] }
      ],
      " smithay": [
        { t: " compositor", logits: [[" compositor", 4.7], [" Wayland", 3.4], [" DRM", 2.7], [" layer-shell", 2.3], [" EGL", 1.7]] },
        { t: " primitives", logits: [[" primitives", 4.4], [" backends", 3.5], [" loops", 2.6], [" traits", 2.1], [" handles", 1.5]] },
        { t: " directly", logits: [[" directly", 4.6], [" natively", 3.1], [" cleanly", 2.4], [" over", 1.8], [" without", 1.4]] },
        { t: " on DRM.", logits: [[" on DRM.", 4.7], [" on KMS.", 3.3], [" on GPU.", 2.2], [" zero-copy.", 1.9], [" in Rust.", 1.3]] }
      ]
    }
  },
  {
    key: "kernel",
    shortLabel: "Hallucination Trap",
    prompt: "Which Linux syscall opens a race-free process handle, and what version added PIDFD_THREAD?",
    prefix: [
      { t: "Use", logits: [["Use", 4.8], ["Call", 2.7], ["Linux", 2.1], ["Open", 1.5], ["Pair", 1.0]] },
      { t: " pidfd_open(2)", logits: [[" pidfd_open(2)", 5.3], [" pidfd_open", 4.2], [" clone3", 1.1], [" /proc", 0.5], [" kill", 0.2]] },
      { t: " — PIDFD_THREAD", logits: [[" — PIDFD_THREAD", 5.0], [" + pidfd_send_signal.", 3.2], [" to stop PID-reuse.", 2.3], [" for race-free PIDs.", 1.6], [" handles.", 1.0]] },
      { t: " landed in", logits: [[" landed in", 5.1], [" shipped in", 2.9], [" arrived in", 2.0], [" entered", 1.3], [" came in", 0.8]] }
    ],
    rootForkTok: { t: " Linux 6.9", logits: [[" Linux 6.9", 2.15], [" Linux 6.8", 2.04], [" Linux 6.6", 1.92], [" Linux 6.10", 1.68], [" Linux 6.7", 1.48]] },
    branches: {
      " Linux 6.9": [
        { t: " and", logits: [[" and", 4.5], [",", 3.4], [" which", 2.7], [" so", 2.0], [" returning", 1.7]] },
        { t: " returns", logits: [[" returns", 4.4], [" yields", 2.9], [" gives", 2.4], [" raises", 2.1], [" reports", 1.7]] },
        { t: " ENOENT", logits: [[" ENOENT", 2.45], [" EINVAL", 2.30], [" ESRCH", 1.95], [" error", 1.3], [" EPERM", 0.9]] },
        { t: " on non-leader", logits: [[" on non-leader", 4.5], [" for worker", 3.1], [" on thread", 2.5], [" if passed", 2.0], [" on a", 1.6]] },
        { t: " TIDs", logits: [[" TIDs", 4.9], [" threads", 3.5], [" tasks", 2.3], [" PIDs", 1.7], [" IDs", 1.2]] },
        { t: " unless", logits: [[" unless", 4.8], [" without", 3.3], [" when", 1.8], [" if", 1.3], [" until", 0.8]] },
        { t: " opted in.", logits: [[" opted in.", 4.5], [" flagged.", 3.1], [" enabled.", 2.7], [" requested.", 2.0], [" set.", 1.6]] }
      ],
      " Linux 6.8": [
        { t: " (off-by-one", logits: [[" (off-by-one", 4.3], [" — wrong", 3.4], [" guess,", 2.6], [" drift,", 2.0], [" trap,", 1.5]] },
        { t: " version", logits: [[" version", 4.7], [" kernel", 3.3], [" release", 2.6], [" minor", 1.9], [" flag", 1.4]] },
        { t: " hallucination", logits: [[" hallucination", 4.6], [" guess", 3.4], [" slip", 2.7], [" drift", 2.1], [" error", 1.6]] },
        { t: " exposed by", logits: [[" exposed by", 4.5], [" flagged via", 3.3], [" caught in", 2.6], [" visible in", 2.0], [" marked by", 1.5]] },
        { t: " rose entropy).", logits: [[" rose entropy).", 4.8], [" low prob).", 3.4], [" red tint).", 2.6], [" logprobs).", 2.0], [" risk bar).", 1.5]] }
      ],
      " Linux 6.6": [
        { t: " LTS,", logits: [[" LTS,", 4.3], [" as", 2.6], [" which", 2.2], [" and", 2.0], [" with", 1.6]] },
        { t: " a classic", logits: [[" a classic", 4.2], [" an exact", 3.2], [" a subtle", 2.6], [" showing", 2.1], [" exposing", 1.7]] },
        { t: " LTS-anchor", logits: [[" LTS-anchor", 4.4], [" version", 3.5], [" kernel", 2.7], [" numeric", 2.0], [" release", 1.5]] },
        { t: " hallucination", logits: [[" hallucination", 4.6], [" guess", 3.4], [" drift", 2.7], [" slip", 2.1], [" error", 1.6]] },
        { t: " caught live.", logits: [[" caught live.", 4.7], [" by Logit.", 3.5], [" in rose.", 2.6], [" at 20%.", 2.0], [" via entropy.", 1.5]] }
      ],
      " EINVAL": [
        { t: " on kernels", logits: [[" on kernels", 4.5], [" before", 3.4], [" in older", 2.8], [" prior to", 2.3], [" under", 1.7]] },
        { t: " before", logits: [[" before", 4.8], [" older than", 3.3], [" prior to", 2.7], [" under", 1.9], [" pre-", 1.4]] },
        { t: " Linux 6.9", logits: [[" Linux 6.9", 4.7], [" 6.9", 3.7], [" PIDFD_THREAD", 2.8], [" 6.8", 2.0], [" mainline", 1.3]] },
        { t: " instead.", logits: [[" instead.", 4.6], [" cleanly.", 3.0], [" by default.", 2.4], [" historically.", 1.9], [" first.", 1.2]] }
      ]
    }
  }
];

function getPreset(key) {
  for (var i = 0; i < PRESETS.length; i++) {
    if (PRESETS[i].key === key) return PRESETS[i];
  }
  return PRESETS[0];
}

function evalToken(tokObj, temperature, quantScale, overrideText) {
  var temp = Math.max(0.1, Number(temperature || 0.7));
  var scale = Number(quantScale || 1.0);
  var invT = scale / temp;
  var raw = tokObj.logits || [[tokObj.t, 4.0]];

  var maxL = -1e9;
  var scaled = [];
  for (var i = 0; i < raw.length; i++) {
    // Subtle quant perturbation at aggressive low scale (<0.7) so A vs B diff shows real flips
    var qNoise = scale < 0.7 ? ((i % 2 === 1) ? 0.56 : -0.34) : 0.0;
    var val = (raw[i][1] + qNoise) * invT;
    if (val > maxL) maxL = val;
    scaled.push({ text: raw[i][0], val: val });
  }

  var sumE = 0.0;
  var exps = [];
  for (var j = 0; j < scaled.length; j++) {
    var e = Math.exp(scaled[j].val - maxL);
    sumE += e;
    exps.push({ text: scaled[j].text, e: e });
  }

  var cands = [];
  for (var k = 0; k < exps.length; k++) {
    var p = sumE > 0 ? (exps[k].e / sumE) : 0.2;
    cands.push({
      text: exps[k].text,
      prob: Math.round(p * 10000) / 10000,
      logprob: Math.round(Math.log(Math.max(1e-9, p)) * 10000) / 10000
    });
  }
  cands.sort(function (a, b) { return b.prob - a.prob; });

  var chosenText = (overrideText !== undefined && overrideText !== null)
    ? String(overrideText)
    : (scale < 0.7 ? cands[0].text : tokObj.t);
  var chosen = cands[0];
  for (var m = 0; m < cands.length; m++) {
    if (cands[m].text === chosenText) { chosen = cands[m]; break; }
  }

  var entropy = 0.0;
  for (var n = 0; n < cands.length; n++) {
    if (cands[n].prob > 1e-9) entropy -= cands[n].prob * (Math.log(cands[n].prob) / Math.LN2);
  }
  var margin = cands.length >= 2 ? Math.max(0, cands[0].prob - cands[1].prob) : 1.0;

  return {
    text: chosen.text,
    prob: chosen.prob,
    logprob: chosen.logprob,
    entropy: Math.round(entropy * 1000) / 1000,
    margin: Math.round(margin * 10000) / 10000,
    hasLogprobs: true,
    cands: cands
  };
}

function buildSandboxSequence(presetKey, branchKey, temperature, quantScale) {
  var p = getPreset(presetKey);
  var out = [];
  for (var i = 0; i < p.prefix.length; i++) {
    out.push(evalToken(p.prefix[i], temperature, quantScale, null));
  }
  var bKey = branchKey || p.rootForkTok.t;
  var forkEv = evalToken(p.rootForkTok, temperature, quantScale, quantScale < 0.7 ? null : bKey);
  out.push(forkEv);

  var tail = p.branches[forkEv.text] || p.branches[bKey] || p.branches[p.rootForkTok.t] || [];
  for (var j = 0; j < tail.length; j++) {
    out.push(evalToken(tail[j], temperature, quantScale, null));
  }
  return out;
}

function buildSandboxForkTail(presetKey, altText, temperature) {
  var p = getPreset(presetKey);
  var tail = p.branches[altText];
  if (!tail) {
    // Graceful contextual fallback continuation for any custom depth-2/3 token fork
    tail = [
      { t: " shifts", logits: [[" shifts", 3.6], [" changes", 3.2], [" steers", 2.9], [" pushes", 2.3], [" moves", 1.8]] },
      { t: " the path", logits: [[" the path", 4.1], [" this branch", 3.5], [" execution", 2.6], [" latency", 2.1], [" context", 1.7]] },
      { t: " cleanly", logits: [[" cleanly", 3.8], [" directly", 3.2], [" forward", 2.6], [" locally", 2.1], [" live", 1.6]] },
      { t: " via cached", logits: [[" via cached", 4.2], [" reusing", 3.6], [" using", 2.8], [" on local", 2.1], [" with zero", 1.6]] },
      { t: " KV prefix.", logits: [[" KV prefix.", 4.8], [" KV-cache.", 4.1], [" context.", 2.6], [" tokens.", 2.0], [" state.", 1.5]] }
    ];
  }
  var out = [];
  for (var i = 0; i < tail.length; i++) {
    out.push(evalToken(tail[i], temperature, 1.0, null));
  }
  return out;
}
