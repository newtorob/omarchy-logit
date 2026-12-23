#!/usr/bin/env python3
"""Loopback-only local LLM logprobs streamer & Linux silicon telemetry helper for Logit.

Strict security invariants:
- Python 3 standard library only (zero third-party packages).
- Zero remote network egress: ONLY connects to verified loopback addresses
  (127.0.0.1 / ::1) over HTTP using http.client directly (never follows 3xx
  redirects, never performs external DNS lookups).
- Prompts, prefixes, and parameters are read strictly from stdin (never argv).
- Read-only Linux telemetry from /proc, /sys/class/drm, /sys/class/hwmon,
  /sys/class/power_supply, and optional read-only nvidia-smi when present.
- Zero temporary files, zero /tmp writes, zero privilege escalation, zero
  process signaling.
"""

import glob
import http.client
import io
import ipaddress
import json
import math
import os
import re
import select
import shutil
import signal
import socket
import stat
import subprocess
import sys
import time
import urllib.parse

MAX_STDIN_BYTES = 65536
MAX_META_BYTES = 262144
MAX_META_WIRE_BYTES = MAX_META_BYTES + 16384
MAX_SSE_LINE_BYTES = 65536
MAX_STREAM_WIRE_BYTES = 4 * 1024 * 1024
MAX_TOKENS_CAP = 256
MAX_TOP_LOGPROBS = 5
PROBE_REQ_TIMEOUT_SEC = 0.45
PROBE_HTTP_BUDGET_SEC = 2.5
PROBE_HARD_CAP_SEC = 5.0
STREAM_DEFAULT_DEADLINE_SEC = 30.0
STREAM_MIN_DEADLINE_SEC = 0.5
STREAM_MAX_DEADLINE_SEC = 60.0
GRAB_HARD_CAP_SEC = 2.5

DRM_MEM_RE = re.compile(r'^drm-(?:resident|memory)-[^:]+:\s*([0-9.]+)\s*(KiB|MiB|GiB|B)?', re.I)
DRM_CID_RE = re.compile(r'^drm-client-id:\s*(\S+)', re.I)

DEFAULT_ENDPOINTS = (
    ("llama-server", "http://127.0.0.1:8080"),
    ("ollama", "http://127.0.0.1:11434"),
    ("lm-studio", "http://127.0.0.1:1234"),
    ("vllm", "http://127.0.0.1:8000"),
)


def state_dir_path():
    home = os.environ.get("HOME") or os.path.expanduser("~")
    return os.path.join(home, ".local", "state", "omarchy-logit")


def ensure_private_state_dir():
    """Ensure ~/.local/state/omarchy-logit exists as a real 0700 user-owned directory (O_NOFOLLOW)."""
    sdir = state_dir_path()
    my_uid = os.getuid()
    os.makedirs(sdir, mode=0o700, exist_ok=True)
    flags = os.O_RDONLY | os.O_DIRECTORY | getattr(os, "O_NOFOLLOW", 0)
    fd = os.open(sdir, flags)
    try:
        st = os.fstat(fd)
        if not stat.S_ISDIR(st.st_mode):
            raise RuntimeError("Logit state directory is not a regular directory")
        if st.st_uid != my_uid:
            raise RuntimeError("Logit state directory is not owned by current user")
        if (stat.S_IMODE(st.st_mode) & 0o077) != 0:
            os.fchmod(fd, 0o700)
    finally:
        os.close(fd)
    return sdir


def read_text(path, limit=8192):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            return f.read(limit)
    except OSError:
        return ""


def parse_loopback_endpoint(url_str):
    """Validate and resolve a local server URL strictly to a loopback IP + port.

    Rejects non-http schemes, embedded credentials, non-loopback hosts, and
    invalid ports so Logit can never touch LAN or external internet hosts.
    """
    if not isinstance(url_str, str):
        return None
    raw = url_str.strip()
    if not raw or len(raw) > 256:
        return None
    try:
        parsed = urllib.parse.urlsplit(raw)
        port = parsed.port
    except ValueError:
        return None
    if parsed.scheme != "http":
        return None
    if parsed.username or parsed.password:
        return None
    if parsed.query or parsed.fragment:
        return None
    if parsed.path not in ("", "/", "/v1", "/v1/"):
        return None
    host = (parsed.hostname or "").strip().lower()
    if not host:
        return None

    if host == "localhost":
        ip_str = "127.0.0.1"
    else:
        try:
            addr = ipaddress.ip_address(host)
        except ValueError:
            return None
        if isinstance(addr, ipaddress.IPv6Address) and addr.ipv4_mapped is not None:
            return None
        if not addr.is_loopback:
            return None
        ip_str = str(addr)

    if port is None:
        port = 80
    if not isinstance(port, int) or port < 1 or port > 65535:
        return None

    # Normalize canonical loopback URL without path/query/fragment
    disp_host = f"[{ip_str}]" if ":" in ip_str else ip_str
    return {
        "ip": ip_str,
        "port": port,
        "url": f"http://{disp_host}:{port}",
    }


def arm_hard_deadline(seconds, emit_stream_error=False):
    """Install a kernel-level SIGALRM safety net so the helper never outlives its budget."""
    def _on_alarm(_signum, _frame):
        if emit_stream_error:
            try:
                os.write(1, b'{"type":"error","timeout":true,"message":"Request deadline exceeded"}\n')
            except OSError:
                pass
        os._exit(124)

    signal.signal(signal.SIGALRM, _on_alarm)
    signal.setitimer(signal.ITIMER_REAL, max(0.2, float(seconds)))


def disarm_hard_deadline():
    try:
        signal.setitimer(signal.ITIMER_REAL, 0.0)
    except Exception:
        pass


def read_stdin_bounded(max_bytes, timeout_sec=2.0):
    """Read up to max_bytes from stdin within a strict wall-clock deadline."""
    if sys.stdin.isatty():
        return ""
    try:
        fd = sys.stdin.fileno()
    except Exception:
        return ""
    chunks = []
    total = 0
    deadline = time.monotonic() + timeout_sec
    while total < max_bytes:
        rem = deadline - time.monotonic()
        if rem <= 0:
            break
        try:
            ready, _, _ = select.select([fd], [], [], rem)
        except Exception:
            break
        if not ready:
            break
        try:
            buf = os.read(fd, max_bytes - total)
        except OSError:
            break
        if not buf:
            break
        chunks.append(buf)
        total += len(buf)
    return b"".join(chunks).decode("utf-8", errors="replace")


def run_bounded_stdout(args, max_bytes=4096, timeout_sec=1.0):
    """Run a read-only subprocess and read at most max_bytes within a wall-clock deadline."""
    proc = None
    try:
        proc = subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        chunks = []
        total = 0
        deadline = time.monotonic() + timeout_sec
        fd = proc.stdout.fileno() if proc.stdout else -1
        while fd >= 0 and total < max_bytes:
            rem = deadline - time.monotonic()
            if rem <= 0:
                break
            ready, _, _ = select.select([fd], [], [], rem)
            if not ready:
                break
            buf = os.read(fd, max_bytes - total)
            if not buf:
                break
            chunks.append(buf)
            total += len(buf)
        try:
            proc.terminate()
            proc.wait(timeout=0.35)
        except Exception:
            try:
                proc.kill()
            except Exception:
                pass
        return b"".join(chunks).decode("utf-8", errors="replace")
    except Exception:
        if proc is not None:
            try:
                proc.kill()
            except Exception:
                pass
        return ""


class _DeadlineRawIO(io.RawIOBase):
    """Raw socket reader enforcing a single wall-clock deadline and byte ceiling."""

    def __init__(self, raw_io, sock, deadline, max_bytes=None):
        self._raw = raw_io
        self._sock = sock
        self._deadline = deadline
        self._max_bytes = max_bytes
        self._total = 0

    def readable(self):
        return True

    def readinto(self, b):
        if self._max_bytes is not None and self._total >= self._max_bytes:
            raise ValueError("Response size limit exceeded")
        rem = self._deadline - time.monotonic()
        if rem <= 0:
            raise TimeoutError("Request deadline exceeded")
        self._sock.settimeout(rem)
        try:
            n = self._raw.readinto(b)
        except socket.timeout as exc:
            raise TimeoutError("Request deadline exceeded") from exc
        if n is None:
            return None
        if n > 0:
            self._total += n
            if self._max_bytes is not None and self._total > self._max_bytes:
                raise ValueError("Response size limit exceeded")
        return n

    def close(self):
        if not self.closed:
            try:
                self._raw.close()
            finally:
                super().close()


class _DeadlineSocket:
    """Socket wrapper enforcing an overall wall-clock deadline on send, recv, and makefile."""

    def __init__(self, sock, deadline, max_bytes=None):
        self._sock = sock
        self._deadline = deadline
        self._max_bytes = max_bytes

    def _apply_timeout(self):
        rem = self._deadline - time.monotonic()
        if rem <= 0:
            raise TimeoutError("Request deadline exceeded")
        self._sock.settimeout(rem)
        return rem

    def sendall(self, data, flags=0):
        view = memoryview(data)
        sent = 0
        while sent < len(view):
            self._apply_timeout()
            try:
                n = self._sock.send(view[sent:], flags)
            except socket.timeout as exc:
                raise TimeoutError("Request deadline exceeded") from exc
            if n == 0:
                raise ConnectionResetError("Socket connection broken")
            sent += n

    def send(self, data, flags=0):
        self._apply_timeout()
        try:
            return self._sock.send(data, flags)
        except socket.timeout as exc:
            raise TimeoutError("Request deadline exceeded") from exc

    def recv(self, bufsize, flags=0):
        self._apply_timeout()
        try:
            return self._sock.recv(bufsize, flags)
        except socket.timeout as exc:
            raise TimeoutError("Request deadline exceeded") from exc

    def recv_into(self, buffer, nbytes=0, flags=0):
        self._apply_timeout()
        try:
            return self._sock.recv_into(buffer, nbytes, flags)
        except socket.timeout as exc:
            raise TimeoutError("Request deadline exceeded") from exc

    def makefile(self, mode="r", buffering=None, *args, **kwargs):
        raw_io = self._sock.makefile("rb", buffering=0)
        wrapped = _DeadlineRawIO(raw_io, self._sock, self._deadline, max_bytes=self._max_bytes)
        if buffering == 0:
            return wrapped
        bsize = buffering if (isinstance(buffering, int) and buffering > 0) else io.DEFAULT_BUFFER_SIZE
        return io.BufferedReader(wrapped, buffer_size=bsize)

    def close(self):
        return self._sock.close()

    def __getattr__(self, name):
        return getattr(self._sock, name)


class _DeadlineHTTPConnection(http.client.HTTPConnection):
    """HTTPConnection whose connect, request, header, and body reads obey one overall deadline."""

    def __init__(self, host, port, deadline, max_bytes=None):
        rem = max(0.001, deadline - time.monotonic())
        super().__init__(host, port, timeout=rem)
        self._deadline = deadline
        self._max_bytes = max_bytes

    def connect(self):
        rem = self._deadline - time.monotonic()
        if rem <= 0:
            raise TimeoutError("Request deadline exceeded")
        try:
            raw = socket.create_connection((self.host, self.port), timeout=rem)
        except socket.timeout as exc:
            raise TimeoutError("Request deadline exceeded") from exc
        self.sock = _DeadlineSocket(raw, self._deadline, max_bytes=self._max_bytes)


def loopback_get_json(ep, path, timeout=PROBE_REQ_TIMEOUT_SEC, overall_deadline=None):
    """Perform a bounded GET strictly on a validated loopback endpoint within an overall deadline."""
    now = time.monotonic()
    deadline = now + timeout
    if overall_deadline is not None:
        deadline = min(deadline, overall_deadline)
    if deadline <= now:
        return None
    conn = None
    resp = None
    try:
        conn = _DeadlineHTTPConnection(ep["ip"], ep["port"], deadline=deadline, max_bytes=MAX_META_WIRE_BYTES)
        conn.request("GET", path, headers={"Accept": "application/json", "Connection": "close"})
        resp = conn.getresponse()
        if resp.status != 200:
            return None
        raw = resp.read(MAX_META_BYTES + 1)
        if len(raw) > MAX_META_BYTES:
            return None
        return json.loads(raw.decode("utf-8", errors="replace"))
    except Exception:
        return None
    finally:
        if resp is not None:
            try:
                resp.close()
            except Exception:
                pass
        if conn is not None:
            try:
                conn.close()
            except Exception:
                pass


# ---------------------------------------------------------------------------
# Read-only Linux Silicon Telemetry (RAM, GPU VRAM, Watts, Temp)
# ---------------------------------------------------------------------------

def read_meminfo():
    txt = read_text("/proc/meminfo", 8192)
    vals = {}
    for line in txt.splitlines():
        parts = line.split()
        if len(parts) >= 2:
            key = parts[0].rstrip(":")
            if parts[1].isdigit():
                vals[key] = int(parts[1])
    total_kb = vals.get("MemTotal", 0)
    avail_kb = vals.get("MemAvailable", vals.get("MemFree", 0))
    used_kb = max(0, total_kb - avail_kb)
    return round(used_kb / 1024.0, 1), round(total_kb / 1024.0, 1)


def read_gpu_vram(deadline=None):
    """Read GPU VRAM used/total MB without root (NVIDIA -> AMD sysfs -> DRM fdinfo)."""
    # 1. Optional read-only nvidia-smi when NVIDIA driver is loaded
    if os.path.exists("/proc/driver/nvidia") and shutil.which("nvidia-smi"):
        try:
            rem = min(1.0, max(0.1, deadline - time.monotonic())) if deadline is not None else 1.0
            out = run_bounded_stdout(
                ["nvidia-smi", "--query-gpu=memory.used,memory.total,power.draw,temperature.gpu,name",
                 "--format=csv,noheader,nounits"],
                max_bytes=4096,
                timeout_sec=rem,
            )
            first = out.strip().splitlines()[0] if out.strip() else ""
            cols = [c.strip() for c in first.split(",")]
            if len(cols) >= 5:
                used = float(cols[0])
                total = float(cols[1])
                watts = float(cols[2]) if cols[2] not in ("", "[N/A]", "N/A") else None
                temp = float(cols[3]) if cols[3] not in ("", "[N/A]", "N/A") else None
                return {
                    "gpuName": cols[4][:40],
                    "usedMb": round(used, 1),
                    "totalMb": round(total, 1),
                    "watts": round(watts, 1) if watts is not None else None,
                    "tempC": round(temp, 1) if temp is not None else None,
                    "source": "nvidia",
                }
        except Exception:
            pass

    # 2. Dedicated AMD GPU sysfs VRAM counters
    for card in sorted(glob.glob("/sys/class/drm/card[0-9]*/device")):
        used_s = read_text(os.path.join(card, "mem_info_vram_used"), 64).strip()
        tot_s = read_text(os.path.join(card, "mem_info_vram_total"), 64).strip()
        if used_s.isdigit() and tot_s.isdigit() and int(tot_s) > 0:
            return {
                "gpuName": "AMD GPU",
                "usedMb": round(int(used_s) / (1024.0 * 1024.0), 1),
                "totalMb": round(int(tot_s) / (1024.0 * 1024.0), 1),
                "watts": None,
                "tempC": None,
                "source": "amd-sysfs",
            }

    # 3. Intel / AMD integrated GPU deduplicated DRM fdinfo across own processes
    my_uid = os.getuid()
    total_kb = 0.0
    fd_deadline = min(time.monotonic() + 0.6, deadline) if deadline is not None else (time.monotonic() + 0.6)
    try:
        entries = os.listdir("/proc")
    except OSError:
        entries = []
    for entry in entries:
        if time.monotonic() >= fd_deadline:
            break
        if not entry.isdigit():
            continue
        pid = int(entry)
        # Check ownership quickly via stat on /proc/<pid>
        try:
            if os.stat(f"/proc/{pid}").st_uid != my_uid:
                continue
        except OSError:
            continue
        fdinfo_dir = f"/proc/{pid}/fdinfo"
        try:
            fds = os.listdir(fdinfo_dir)
        except OSError:
            continue
        seen_cids = set()
        for name in fds[:96]:
            txt = read_text(os.path.join(fdinfo_dir, name), 2048)
            if "drm-" not in txt:
                continue
            cid = None
            fd_mem = 0.0
            for line in txt.splitlines():
                m_cid = DRM_CID_RE.match(line)
                if m_cid:
                    cid = m_cid.group(1)
                    continue
                m_mem = DRM_MEM_RE.match(line)
                if m_mem:
                    val = float(m_mem.group(1))
                    unit = (m_mem.group(2) or "B").lower()
                    if unit == "gib":
                        fd_mem += val * 1024.0 * 1024.0
                    elif unit == "mib":
                        fd_mem += val * 1024.0
                    elif unit == "kib":
                        fd_mem += val
                    else:
                        fd_mem += val / 1024.0
            if cid is not None:
                if cid in seen_cids:
                    continue
                seen_cids.add(cid)
            total_kb += fd_mem

    return {
        "gpuName": "Integrated GPU",
        "usedMb": round(total_kb / 1024.0, 1),
        "totalMb": 0.0,
        "watts": None,
        "tempC": None,
        "source": "drm-fdinfo",
    }


def read_system_watts():
    # Battery discharge power
    for bat in sorted(glob.glob("/sys/class/power_supply/BAT*")):
        p_now = read_text(os.path.join(bat, "power_now"), 64).strip()
        if p_now.isdigit():
            w = int(p_now) / 1_000_000.0
            if w > 0.1:
                return round(w, 1)
        c_now = read_text(os.path.join(bat, "current_now"), 64).strip()
        v_now = read_text(os.path.join(bat, "voltage_now"), 64).strip()
        if c_now.isdigit() and v_now.isdigit():
            w = (int(c_now) * int(v_now)) / 1_000_000_000_000.0
            if w > 0.1:
                return round(w, 1)
    # hwmon power_average (e.g. amdgpu / intel / zenpower)
    for hw in sorted(glob.glob("/sys/class/hwmon/hwmon*")):
        for pf in sorted(glob.glob(os.path.join(hw, "power*_average"))):
            raw = read_text(pf, 32).strip()
            if raw.isdigit():
                w = int(raw) / 1_000_000.0
                if 0.5 <= w <= 800.0:
                    return round(w, 1)
    return None


def read_system_temp():
    preferred = ("amdgpu", "coretemp", "k10temp", "zenpower", "cpu_thermal", "acpitz")
    found = {}
    for hw in sorted(glob.glob("/sys/class/hwmon/hwmon*")):
        name = read_text(os.path.join(hw, "name"), 64).strip()
        if name not in preferred:
            continue
        vals = []
        for tf in sorted(glob.glob(os.path.join(hw, "temp*_input"))):
            raw = read_text(tf, 32).strip()
            try:
                c = int(raw) / 1000.0
                if 5.0 <= c <= 125.0:
                    vals.append(c)
            except ValueError:
                pass
        if vals:
            found[name] = round(max(vals), 1)
    for pref in preferred:
        if pref in found:
            return found[pref]
    return None


# ---------------------------------------------------------------------------
# Local Loopback Server Discovery
# ---------------------------------------------------------------------------

def inspect_loopback_server(ep, hint_backend="", overall_deadline=None):
    """Inspect a single validated loopback endpoint for llama-server/Ollama/vLLM/LM Studio."""
    if overall_deadline is not None and time.monotonic() >= overall_deadline:
        return None
    # Check Ollama first if hinted or port 11434
    if hint_backend == "ollama" or ep["port"] == 11434:
        tags = loopback_get_json(ep, "/api/tags", timeout=PROBE_REQ_TIMEOUT_SEC, overall_deadline=overall_deadline)
        if isinstance(tags, dict) and isinstance(tags.get("models"), list):
            models = [str(m.get("name") or "")[:80] for m in tags["models"] if m and m.get("name")]
            ps = loopback_get_json(ep, "/api/ps", timeout=PROBE_REQ_TIMEOUT_SEC, overall_deadline=overall_deadline)
            loaded_vram_mb = 0.0
            active_model = models[0] if models else ""
            if isinstance(ps, dict) and isinstance(ps.get("models"), list) and ps["models"]:
                top = ps["models"][0]
                if top.get("name"):
                    active_model = str(top["name"])[:80]
                for m in ps["models"]:
                    if isinstance(m.get("size_vram"), (int, float)):
                        loaded_vram_mb += float(m["size_vram"]) / (1024.0 * 1024.0)
            return {
                "backend": "ollama",
                "url": ep["url"],
                "models": models[:24],
                "activeModel": active_model,
                "modelVramMb": round(loaded_vram_mb, 1),
                "nCtx": 0,
                "kvFillPct": 0.0,
            }

    # Check OpenAI-compatible /v1/models (llama-server, vLLM, LM Studio)
    mdata = loopback_get_json(ep, "/v1/models", timeout=PROBE_REQ_TIMEOUT_SEC, overall_deadline=overall_deadline)
    if isinstance(mdata, dict) and isinstance(mdata.get("data"), list):
        models = [str(m.get("id") or "")[:96] for m in mdata["data"] if m and m.get("id")]
        backend = hint_backend or "openai-local"
        n_ctx = 0
        kv_fill_pct = 0.0

        # Probe llama-server /props and /slots when available for real KV-cache fill %
        props = loopback_get_json(ep, "/props", timeout=0.35, overall_deadline=overall_deadline)
        if isinstance(props, dict) and ("default_generation_settings" in props or "total_slots" in props):
            backend = "llama-server"
            dgs = props.get("default_generation_settings") or {}
            if isinstance(dgs.get("n_ctx"), int):
                n_ctx = dgs["n_ctx"]
            slots = loopback_get_json(ep, "/slots", timeout=0.35, overall_deadline=overall_deadline)
            if isinstance(slots, list) and slots:
                s0 = slots[0] if isinstance(slots[0], dict) else {}
                s_ctx = int(s0.get("n_ctx") or n_ctx or 0)
                n_past = int(s0.get("n_past") or s0.get("n_decoded") or 0)
                if s_ctx > 0:
                    n_ctx = s_ctx
                    kv_fill_pct = round(min(100.0, (n_past / float(s_ctx)) * 100.0), 1)
        elif ep["port"] == 1234:
            backend = "lm-studio"
        elif ep["port"] == 8000:
            backend = "vllm"

        return {
            "backend": backend,
            "url": ep["url"],
            "models": models[:24],
            "activeModel": models[0] if models else "local-model",
            "modelVramMb": 0.0,
            "nCtx": n_ctx,
            "kvFillPct": kv_fill_pct,
        }

    # Also allow Ollama on a custom non-11434 port
    if ep["port"] != 11434:
        tags = loopback_get_json(ep, "/api/tags", timeout=PROBE_REQ_TIMEOUT_SEC, overall_deadline=overall_deadline)
        if isinstance(tags, dict) and isinstance(tags.get("models"), list):
            models = [str(m.get("name") or "")[:80] for m in tags["models"] if m and m.get("name")]
            return {
                "backend": "ollama",
                "url": ep["url"],
                "models": models[:24],
                "activeModel": models[0] if models else "",
                "modelVramMb": 0.0,
                "nCtx": 0,
                "kvFillPct": 0.0,
            }

    return None


def probe_command():
    arm_hard_deadline(PROBE_HARD_CAP_SEC, emit_stream_error=False)
    try:
        try:
            ensure_private_state_dir()
        except Exception:
            pass

        req = {}
        raw_in = read_stdin_bounded(MAX_STDIN_BYTES, timeout_sec=1.0).strip()
        if raw_in:
            try:
                parsed = json.loads(raw_in)
                if isinstance(parsed, dict):
                    req = parsed
            except ValueError:
                pass

        custom_url = str(req.get("endpointUrl") or "").strip()
        custom_error = ""
        candidates = []
        seen_urls = set()

        if custom_url:
            ep = parse_loopback_endpoint(custom_url)
            if ep is None:
                custom_error = "Custom endpoint rejected: only http://127.0.0.1, http://localhost, or http://[::1] is allowed."
            else:
                candidates.append(("", ep))
                seen_urls.add(ep["url"])

        for hint, url in DEFAULT_ENDPOINTS:
            ep = parse_loopback_endpoint(url)
            if ep and ep["url"] not in seen_urls:
                candidates.append((hint, ep))
                seen_urls.add(ep["url"])

        probe_http_deadline = time.monotonic() + PROBE_HTTP_BUDGET_SEC
        servers = []
        for hint, ep in candidates:
            if time.monotonic() >= probe_http_deadline:
                break
            info = inspect_loopback_server(ep, hint_backend=hint, overall_deadline=probe_http_deadline)
            if info is not None:
                servers.append(info)

        ram_used_mb, ram_total_mb = read_meminfo()
        gpu = read_gpu_vram(deadline=time.monotonic() + 1.0)
        watts = gpu["watts"] if gpu["watts"] is not None else read_system_watts()
        temp_c = gpu["tempC"] if gpu["tempC"] is not None else read_system_temp()

        active = servers[0] if servers else None
        vram_total_mb = gpu["totalMb"] if gpu["totalMb"] > 0 else round(ram_total_mb * 0.5, 1)
        model_vram_mb = active["modelVramMb"] if active else 0.0

        payload = {
            "ok": True,
            "customError": custom_error,
            "servers": servers,
            "activeServer": active,
            "silicon": {
                "ramUsedMb": ram_used_mb,
                "ramTotalMb": ram_total_mb,
                "gpuName": gpu["gpuName"],
                "gpuSource": gpu["source"],
                "gpuVramUsedMb": gpu["usedMb"],
                "gpuVramTotalMb": vram_total_mb,
                "modelVramMb": model_vram_mb,
                "kvFillPct": active["kvFillPct"] if active else 0.0,
                "nCtx": active["nCtx"] if active else 0,
                "watts": watts,
                "tempC": temp_c,
            },
        }
        sys.stdout.write(json.dumps(payload, separators=(",", ":")))
        sys.stdout.flush()
    finally:
        disarm_hard_deadline()


# ---------------------------------------------------------------------------
# Streaming Token + Top-5 Logprobs Inference over Loopback HTTP
# ---------------------------------------------------------------------------

def emit_event(obj):
    sys.stdout.write(json.dumps(obj, separators=(",", ":")) + "\n")
    sys.stdout.flush()


def build_token_metrics(tok_text, logprob, raw_cands):
    """Normalize chosen token probability, top-5 candidate bars, entropy, and margin."""
    cands = []
    seen = set()
    if isinstance(raw_cands, list):
        for item in raw_cands:
            if not isinstance(item, dict):
                continue
            ct = str(item.get("token") if "token" in item else item.get("tok_str", ""))
            if not ct or ct in seen:
                continue
            seen.add(ct)
            if "logprob" in item and isinstance(item["logprob"], (int, float)) and math.isfinite(item["logprob"]):
                lp = float(item["logprob"])
                p = min(1.0, max(0.0, math.exp(lp)))
            elif "prob" in item and isinstance(item["prob"], (int, float)) and math.isfinite(item["prob"]):
                p = min(1.0, max(0.0, float(item["prob"])))
                lp = math.log(max(1e-9, p))
            else:
                continue
            cands.append({"text": ct, "prob": round(p, 4), "logprob": round(lp, 4)})

    has_logprobs = (logprob is not None) or (len(cands) > 0)
    if logprob is not None and math.isfinite(logprob):
        chosen_lp = float(logprob)
        chosen_p = min(1.0, max(0.0, math.exp(chosen_lp)))
    elif cands:
        matched = next((c for c in cands if c["text"] == tok_text), cands[0])
        chosen_p = matched["prob"]
        chosen_lp = matched["logprob"]
    else:
        chosen_p = 1.0
        chosen_lp = 0.0

    if tok_text and tok_text not in seen and has_logprobs:
        cands.append({"text": tok_text, "prob": round(chosen_p, 4), "logprob": round(chosen_lp, 4)})

    cands.sort(key=lambda c: c["prob"], reverse=True)
    cands = cands[:MAX_TOP_LOGPROBS]

    entropy = 0.0
    if cands:
        total_p = sum(c["prob"] for c in cands)
        rem_p = max(0.0, 1.0 - total_p)
        for c in cands:
            if c["prob"] > 1e-9:
                entropy -= c["prob"] * math.log2(c["prob"])
        if rem_p > 1e-6:
            entropy -= rem_p * math.log2(rem_p)

    margin = (cands[0]["prob"] - cands[1]["prob"]) if len(cands) >= 2 else (1.0 if has_logprobs else 0.0)
    return {
        "text": tok_text,
        "prob": round(chosen_p, 4),
        "logprob": round(chosen_lp, 4),
        "entropy": round(entropy, 3),
        "margin": round(max(0.0, margin), 4),
        "hasLogprobs": has_logprobs,
        "cands": cands,
    }


def stream_openai_chat(ep, model, prompt, prefix, temperature, max_tokens, top_k, deadline_sec=STREAM_DEFAULT_DEADLINE_SEC):
    """Stream /v1/chat/completions with logprobs=true & top_logprobs=5 within one overall deadline."""
    t0 = time.monotonic()
    deadline = t0 + deadline_sec

    def open_stream(include_continue_flags):
        messages = [{"role": "user", "content": prompt}]
        body = {
            "model": model,
            "messages": messages,
            "stream": True,
            "temperature": temperature,
            "max_tokens": max_tokens,
            "logprobs": True,
            "top_logprobs": top_k,
        }
        if prefix:
            messages.append({"role": "assistant", "content": prefix})
            if include_continue_flags:
                body["continue_final_message"] = True
                body["add_generation_prompt"] = False
        payload = json.dumps(body).encode("utf-8")
        c = _DeadlineHTTPConnection(ep["ip"], ep["port"], deadline=deadline, max_bytes=MAX_STREAM_WIRE_BYTES)
        c.request(
            "POST",
            "/v1/chat/completions",
            body=payload,
            headers={
                "Content-Type": "application/json",
                "Accept": "text/event-stream",
                "Connection": "close",
            },
        )
        return c, c.getresponse()

    first_tok_ms = None
    tok_count = 0

    conn = None
    resp = None
    try:
        conn, resp = open_stream(bool(prefix))
        if prefix and resp.status in (400, 422):
            try:
                resp.read(512)
            except TimeoutError:
                raise
            except Exception:
                pass
            try:
                resp.close()
            except Exception:
                pass
            conn.close()
            resp = None
            conn = None
            conn, resp = open_stream(False)

        if resp.status != 200:
            err_body = resp.read(512).decode("utf-8", errors="replace").strip()
            emit_event({"type": "error", "status": resp.status, "message": err_body or f"HTTP {resp.status}"})
            return

        max_lines = max_tokens * 64 + 1024
        lines_seen = 0
        while tok_count < max_tokens and lines_seen < max_lines:
            if time.monotonic() >= deadline:
                raise TimeoutError("Request deadline exceeded")
            lines_seen += 1
            raw_line = resp.readline(MAX_SSE_LINE_BYTES)
            if not raw_line:
                break
            line = raw_line.decode("utf-8", errors="replace").strip()
            if not line or not line.startswith("data:"):
                continue
            data_str = line[5:].strip()
            if data_str == "[DONE]":
                break
            try:
                chunk = json.loads(data_str)
            except ValueError:
                continue

            choices = chunk.get("choices")
            if not isinstance(choices, list) or not choices:
                continue
            c0 = choices[0] or {}
            delta = c0.get("delta") or {}
            lp_obj = c0.get("logprobs") or {}
            lp_content = lp_obj.get("content")

            now = time.monotonic()
            if isinstance(lp_content, list) and lp_content:
                for entry in lp_content:
                    if tok_count >= max_tokens:
                        break
                    if not isinstance(entry, dict):
                        continue
                    txt = str(entry.get("token") or "")
                    if txt == "":
                        continue
                    if first_tok_ms is None:
                        first_tok_ms = round((now - t0) * 1000.0, 1)
                    tok_count += 1
                    elapsed = max(0.001, now - t0 - (first_tok_ms / 1000.0))
                    tps = round(tok_count / elapsed, 1) if tok_count > 1 else 0.0
                    ev = build_token_metrics(txt, entry.get("logprob"), entry.get("top_logprobs"))
                    ev.update({"type": "tok", "ttftMs": first_tok_ms, "tps": tps})
                    emit_event(ev)
            else:
                txt = delta.get("content")
                if isinstance(txt, str) and txt != "":
                    if first_tok_ms is None:
                        first_tok_ms = round((now - t0) * 1000.0, 1)
                    tok_count += 1
                    elapsed = max(0.001, now - t0 - (first_tok_ms / 1000.0))
                    tps = round(tok_count / elapsed, 1) if tok_count > 1 else 0.0
                    ev = build_token_metrics(txt, None, [])
                    ev.update({"type": "tok", "ttftMs": first_tok_ms, "tps": tps})
                    emit_event(ev)

        total_ms = round((time.monotonic() - t0) * 1000.0, 1)
        emit_event({"type": "done", "tokens": tok_count, "ttftMs": first_tok_ms or total_ms, "totalMs": total_ms})
    except TimeoutError:
        emit_event({"type": "error", "timeout": True, "message": "Request deadline exceeded"})
    except Exception as exc:
        emit_event({"type": "error", "message": str(exc)[:200]})
    finally:
        if resp is not None:
            try:
                resp.close()
            except Exception:
                pass
        if conn is not None:
            try:
                conn.close()
            except Exception:
                pass


def stream_ollama_chat(ep, model, prompt, prefix, temperature, max_tokens, top_k, deadline_sec=STREAM_DEFAULT_DEADLINE_SEC):
    """Stream Ollama /api/chat with logprobs=true & top_logprobs=5 within one overall deadline."""
    messages = [{"role": "user", "content": prompt}]
    if prefix:
        messages.append({"role": "assistant", "content": prefix})

    body = {
        "model": model,
        "messages": messages,
        "stream": True,
        "logprobs": True,
        "top_logprobs": top_k,
        "options": {
            "temperature": temperature,
            "num_predict": max_tokens,
        },
    }
    payload = json.dumps(body).encode("utf-8")
    t0 = time.monotonic()
    deadline = t0 + deadline_sec
    first_tok_ms = None
    tok_count = 0

    conn = None
    resp = None
    try:
        conn = _DeadlineHTTPConnection(ep["ip"], ep["port"], deadline=deadline, max_bytes=MAX_STREAM_WIRE_BYTES)
        conn.request(
            "POST",
            "/api/chat",
            body=payload,
            headers={"Content-Type": "application/json", "Connection": "close"},
        )
        resp = conn.getresponse()
        if resp.status != 200:
            err_body = resp.read(512).decode("utf-8", errors="replace").strip()
            emit_event({"type": "error", "status": resp.status, "message": err_body or f"HTTP {resp.status}"})
            return

        max_lines = max_tokens * 64 + 1024
        lines_seen = 0
        while tok_count < max_tokens and lines_seen < max_lines:
            if time.monotonic() >= deadline:
                raise TimeoutError("Request deadline exceeded")
            lines_seen += 1
            raw_line = resp.readline(MAX_SSE_LINE_BYTES)
            if not raw_line:
                break
            line = raw_line.decode("utf-8", errors="replace").strip()
            if not line:
                continue
            try:
                chunk = json.loads(line)
            except ValueError:
                continue

            now = time.monotonic()
            lp_list = chunk.get("logprobs")
            if isinstance(lp_list, list) and lp_list:
                for entry in lp_list:
                    if tok_count >= max_tokens:
                        break
                    if not isinstance(entry, dict):
                        continue
                    txt = str(entry.get("token") or "")
                    if txt == "":
                        continue
                    if first_tok_ms is None:
                        first_tok_ms = round((now - t0) * 1000.0, 1)
                    tok_count += 1
                    elapsed = max(0.001, now - t0 - (first_tok_ms / 1000.0))
                    tps = round(tok_count / elapsed, 1) if tok_count > 1 else 0.0
                    ev = build_token_metrics(txt, entry.get("logprob"), entry.get("top_logprobs"))
                    ev.update({"type": "tok", "ttftMs": first_tok_ms, "tps": tps})
                    emit_event(ev)
            else:
                msg = chunk.get("message") or {}
                txt = msg.get("content")
                if isinstance(txt, str) and txt != "":
                    if first_tok_ms is None:
                        first_tok_ms = round((now - t0) * 1000.0, 1)
                    tok_count += 1
                    elapsed = max(0.001, now - t0 - (first_tok_ms / 1000.0))
                    tps = round(tok_count / elapsed, 1) if tok_count > 1 else 0.0
                    ev = build_token_metrics(txt, None, [])
                    ev.update({"type": "tok", "ttftMs": first_tok_ms, "tps": tps})
                    emit_event(ev)

            if chunk.get("done") is True:
                break

        total_ms = round((time.monotonic() - t0) * 1000.0, 1)
        emit_event({"type": "done", "tokens": tok_count, "ttftMs": first_tok_ms or total_ms, "totalMs": total_ms})
    except TimeoutError:
        emit_event({"type": "error", "timeout": True, "message": "Request deadline exceeded"})
    except Exception as exc:
        emit_event({"type": "error", "message": str(exc)[:200]})
    finally:
        if resp is not None:
            try:
                resp.close()
            except Exception:
                pass
        if conn is not None:
            try:
                conn.close()
            except Exception:
                pass


def stream_command():
    arm_hard_deadline(3.5, emit_stream_error=True)
    try:
        raw_in = read_stdin_bounded(MAX_STDIN_BYTES, timeout_sec=2.0)
        try:
            req = json.loads(raw_in)
        except ValueError:
            emit_event({"type": "error", "message": "Invalid JSON request on stdin"})
            return
        if not isinstance(req, dict):
            emit_event({"type": "error", "message": "Invalid request payload"})
            return

        ep = parse_loopback_endpoint(str(req.get("endpoint") or ""))
        if ep is None:
            emit_event({"type": "error", "message": "Endpoint must be a local loopback HTTP URL (127.0.0.1 / localhost / ::1)"})
            return

        backend = str(req.get("backend") or "openai-local")
        model = str(req.get("model") or "")[:128]
        prompt = str(req.get("prompt") or "")[:8192]
        prefix = str(req.get("prefix") or "")[:8192]
        if not prompt.strip():
            emit_event({"type": "error", "message": "Prompt is empty"})
            return

        try:
            temperature = max(0.0, min(2.0, float(req.get("temperature", 0.7))))
        except (TypeError, ValueError):
            temperature = 0.7
        try:
            max_tokens = max(8, min(MAX_TOKENS_CAP, int(req.get("maxTokens", 96))))
        except (TypeError, ValueError):
            max_tokens = 96
        try:
            deadline_sec = max(
                STREAM_MIN_DEADLINE_SEC,
                min(STREAM_MAX_DEADLINE_SEC, float(req.get("timeoutSec", STREAM_DEFAULT_DEADLINE_SEC))),
            )
        except (TypeError, ValueError):
            deadline_sec = STREAM_DEFAULT_DEADLINE_SEC
        top_k = MAX_TOP_LOGPROBS

        arm_hard_deadline(deadline_sec + 1.5, emit_stream_error=True)
        if backend == "ollama":
            stream_ollama_chat(ep, model, prompt, prefix, temperature, max_tokens, top_k, deadline_sec=deadline_sec)
        else:
            stream_openai_chat(ep, model, prompt, prefix, temperature, max_tokens, top_k, deadline_sec=deadline_sec)
    finally:
        disarm_hard_deadline()


def grab_selection_command():
    """Read at most 4096 bytes of plain-text Wayland selection/clipboard with a strict deadline."""
    arm_hard_deadline(GRAB_HARD_CAP_SEC, emit_stream_error=False)
    try:
        if not shutil.which("wl-paste"):
            sys.stdout.write(json.dumps({"ok": False, "text": ""}, separators=(",", ":")))
            return
        for args in (
            ["wl-paste", "--primary", "--no-newline", "--type", "text/plain"],
            ["wl-paste", "--no-newline", "--type", "text/plain"],
        ):
            txt = run_bounded_stdout(args, max_bytes=4096, timeout_sec=0.9).strip()
            if txt:
                sys.stdout.write(json.dumps({"ok": True, "text": txt}, separators=(",", ":")))
                return
        sys.stdout.write(json.dumps({"ok": False, "text": ""}, separators=(",", ":")))
    finally:
        disarm_hard_deadline()


def main():
    if len(sys.argv) < 2:
        sys.exit(2)
    cmd = sys.argv[1]
    if cmd == "probe":
        probe_command()
    elif cmd == "stream":
        stream_command()
    elif cmd == "grab":
        grab_selection_command()
    else:
        sys.exit(2)


if __name__ == "__main__":
    main()
