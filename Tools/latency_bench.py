#!/usr/bin/env python3
"""
latency_bench.py - measure scrcpy video latency and smoothness on a real phone.

What it does
  * Starts scrcpy's own phone-side server (the same one the scrcpy app uses) with the
    settings you want to test, and reads the video stream through an adb tunnel.
  * Timestamps every video frame when it arrives on the Mac.

What it measures (per configuration)
  * tap->frame  : time from sending a tap to the phone until the first video frame that
                  shows it arrives on the Mac ("Pointer location" is on during the test so
                  the tap is visible). Includes the Mac->phone command, touch handling, rendering,
                  screen capture, encoding and the phone->Mac network. It excludes the Mac's
                  decode + display (~1 frame), which is the same for every configuration.
  * frame delay : while scrolling, how much later than the fastest frame each frame arrived
                  (computed from the phone's capture timestamps). High = stutter/lag spikes.
  * fps, Mbps   : achieved frame rate and bitrate while scrolling.
  * ping        : optional ping round-trip to the phone *while* the video is streaming.

Safety
  * Python standard library only. Mac programs are started with argument lists (no shell).
    The phone-side command is the same one scrcpy itself runs.
  * On the phone it opens the Settings app, scrolls it, taps the status bar, and temporarily
    enables "Pointer location" (restored to its original value at the end, even on error).
    It returns to the home screen when finished.

Usage
  python3 Tools/latency_bench.py -s SERIAL                    # run the default config set
  python3 Tools/latency_bench.py -s SERIAL --only base,lowlat # run some configs
  python3 Tools/latency_bench.py --list                       # show config names
  Add --ping <phone-ip> to also measure ping while streaming (Wi-Fi only).

Picture quality mode (for a phone that Phone Mirror is showing right now)
  python3 Tools/latency_bench.py -s SERIAL --quality --folder DIR [--only h264_800_4,h265_1600_8_op120]
  python3 Tools/latency_bench.py --quality --folder DIR --score      # afterwards, without the phone
  * Uses the app's own adb and scrcpy-server, changes no phone setting and never taps. It opens Settings,
    scrolls its main list, and stops by itself when another app is in front, the phone is locked, the battery
    is at 15 % or 42 °C, or the running mirror or its adb server changed.
  * DIR then holds the video and pictures of the Settings list: delete it when done.
  * --score compares the video with exact screenshots (needs numpy, Pillow and Homebrew's ffmpeg).
  * A setting is codec_size_Mbit, plus _op120 (encoder clock hint) or _vbr if wanted.
"""

import argparse
import glob
import json
import os
import random
import re
import socket
import statistics
import struct
import subprocess
import sys
import threading
import time

ADB_CANDIDATES = ["/opt/homebrew/bin/adb"] + sorted(
    glob.glob("/opt/homebrew/Caskroom/android-platform-tools/*/platform-tools/adb"), reverse=True)
SCRCPY = "/opt/homebrew/bin/scrcpy"
PING = "/sbin/ping"
DEVICE_JAR = "/data/local/tmp/scrcpy-server.jar"

# Every configuration is a set of scrcpy *server* options (the phone side).
BASE = {"video_codec": "h264", "max_size": 1024, "video_bit_rate": 6_000_000, "max_fps": 60}
CONFIGS = {
    # scrcpy defaults except resolution (full size fails on this encoder)
    "default":   {"video_codec": "h264", "max_size": 1024},
    "base":      dict(BASE),
    "prio_lat0": dict(BASE, video_codec_options="priority:int=0,latency:int=0"),
    "prio":      dict(BASE, video_codec_options="priority:int=0"),
    "lat1":      dict(BASE, video_codec_options="latency:int=1"),
    "qti_ll":    dict(BASE, video_codec_options="vendor.qti-ext-enc-low-latency.enable:int=1"),
    "cbr":       dict(BASE, video_codec_options="bitrate-mode:int=2"),
    "intra":     dict(BASE, video_codec_options="intra-refresh-period:int=60"),
    "4M":        dict(BASE, video_bit_rate=4_000_000),
    "8M":        dict(BASE, video_bit_rate=8_000_000),
    "800":       dict(BASE, max_size=800),
    "1280":      dict(BASE, max_size=1280),
    "fps120":    {k: v for k, v in BASE.items() if k != "max_fps"},
    # USB (2026-10-13): what the app's "Best (USB)" gives on this phone (scrcpy falls back to 1088 px,
    # 8 Mbit/s by default), larger pictures, constant bitrate, and H.265.
    "usb_app":   {"video_codec": "h264", "max_size": 1088, "max_fps": 60},
    "usb_1280":  {"video_codec": "h264", "max_size": 1280, "max_fps": 60},
    "usb_1600":  {"video_codec": "h264", "max_size": 1600, "max_fps": 60},
    "usb_1920":  {"video_codec": "h264", "max_size": 1920, "max_fps": 60},
    "usb_cbr":   {"video_codec": "h264", "max_size": 1088, "max_fps": 60, "video_codec_options": "bitrate-mode:int=2"},
    "h265_1088": {"video_codec": "h265", "max_size": 1088, "max_fps": 60},
    "h265_1280": {"video_codec": "h265", "max_size": 1280, "max_fps": 60},
    "usb_cbr_1280": {"video_codec": "h264", "max_size": 1280, "max_fps": 60, "video_codec_options": "bitrate-mode:int=2"},
    "h265_1600": {"video_codec": "h265", "max_size": 1600, "max_fps": 60},
    "h265_1920": {"video_codec": "h265", "max_size": 1920, "max_fps": 60},
    "h265_cbr4_800": dict(BASE, video_codec="h265", video_bit_rate=4_000_000, max_size=800, video_codec_options="bitrate-mode:int=2"),
    "h265_cbr2_800": dict(BASE, video_codec="h265", video_bit_rate=2_000_000, max_size=800, video_codec_options="bitrate-mode:int=2"),
    # constant bitrate (CBR) variants: steadier traffic, fewer bursts on a weak link
    "cbr8":      dict(BASE, video_bit_rate=8_000_000, video_codec_options="bitrate-mode:int=2"),
    "cbr4":      dict(BASE, video_bit_rate=4_000_000, video_codec_options="bitrate-mode:int=2"),
    "cbr3":      dict(BASE, video_bit_rate=3_000_000, video_codec_options="bitrate-mode:int=2"),
    "cbr4_800":  dict(BASE, video_bit_rate=4_000_000, max_size=800, video_codec_options="bitrate-mode:int=2"),
    "cbr4_1280": dict(BASE, video_bit_rate=4_000_000, max_size=1280, video_codec_options="bitrate-mode:int=2"),
    "cbr2_800":  dict(BASE, video_bit_rate=2_000_000, max_size=800, video_codec_options="bitrate-mode:int=2"),
    "cbr4_intra": dict(BASE, video_bit_rate=4_000_000,
                       video_codec_options="bitrate-mode:int=2,intra-refresh-period:int=60"),
    "cbr4_prio": dict(BASE, video_bit_rate=4_000_000,
                      video_codec_options="bitrate-mode:int=2,priority:int=0"),
    "cbr4_lat1": dict(BASE, video_bit_rate=4_000_000,
                      video_codec_options="bitrate-mode:int=2,latency:int=1"),
    "cbr4_pl0":  dict(BASE, video_bit_rate=4_000_000,
                      video_codec_options="bitrate-mode:int=2,priority:int=0,latency:int=0"),
    "cbr4_qti":  dict(BASE, video_bit_rate=4_000_000,
                      video_codec_options="bitrate-mode:int=2,vendor.qti-ext-enc-low-latency.enable:int=1"),
    "cbr4_120":  dict({k: v for k, v in BASE.items() if k != "max_fps"}, video_bit_rate=4_000_000,
                      video_codec_options="bitrate-mode:int=2"),
}
DEFAULT_SET = ["default", "base", "prio_lat0", "prio", "lat1", "qti_ll", "cbr", "intra",
               "4M", "8M", "800", "1280", "fps120"]


APP_ADB = "/Applications/Phone Mirror.app/Contents/Helpers/adb"


def find_adb(use_app_copy=False):
    # --app-adb: use the adb inside the installed Phone Mirror app. Needed for Wi-Fi tests on macOS 15+:
    # only the app has the "Local Network" permission, so the adb server has to be the one the app started
    # (same version as this client, so the client does not restart it).
    if use_app_copy:
        if os.access(APP_ADB, os.X_OK):
            return APP_ADB
        sys.exit("the adb inside /Applications/Phone Mirror.app was not found")
    for path in ADB_CANDIDATES:
        real = os.path.realpath(path)
        if real.startswith("/opt/homebrew/") and os.access(real, os.X_OK):
            return real
    sys.exit("adb not found in /opt/homebrew")


def scrcpy_version_and_server():
    real = os.path.realpath(SCRCPY)
    out = subprocess.run([real, "--version"], capture_output=True, text=True).stdout
    match = re.search(r"scrcpy (\S+)", out)
    if not match:
        sys.exit("could not read scrcpy version")
    server = os.path.join(os.path.dirname(os.path.dirname(real)), "share", "scrcpy", "scrcpy-server")
    return match.group(1), server


def pct(values, p):
    """Nearest-rank percentile (values need not be sorted)."""
    if not values:
        return float("nan")
    s = sorted(values)
    k = max(0, min(len(s) - 1, int(round(p / 100 * len(s) + 0.5)) - 1))
    return s[k]


class Bench:
    def __init__(self, adb, serial, version, server_path, inject_serial=None, debug=False):
        self.adb, self.serial, self.version, self.server_path = adb, serial, version, server_path
        self.inject_serial = inject_serial or serial
        self.debug = debug

    def adb_run(self, *args, serial=None, timeout=20):
        return subprocess.run([self.adb, "-s", serial or self.serial, *args],
                              capture_output=True, text=True, timeout=timeout)

    # ---------- phone preparation (always undone in restore()) ----------
    def prepare_phone(self):
        # "Pointer location" draws crosshairs for injected taps ("Show taps" only shows
        # physical touches), so a tap produces a visible change in the video.
        self.original_pointer_location = self.adb_run("shell", "settings", "get", "system",
                                                      "pointer_location").stdout.strip()
        self.adb_run("shell", "settings", "put", "system", "pointer_location", "1")
        self.adb_run("shell", "am", "start", "-a", "android.settings.SETTINGS")
        time.sleep(1.5)

    def restore_phone(self):
        value = getattr(self, "original_pointer_location", "0")
        if value not in ("0", "1"):
            value = "0"
        self.adb_run("shell", "settings", "put", "system", "pointer_location", value)
        self.adb_run("shell", "input", "keyevent", "KEYCODE_HOME")

    # ---------- one measurement run ----------
    def run_config(self, name, options, taps=12, motion_seconds=8.0, ping_ip=None):
        push = self.adb_run("push", self.server_path, DEVICE_JAR)
        if push.returncode != 0:
            return {"name": name, "error": "push failed: " + push.stderr.strip()}

        scid = "%08x" % random.randrange(1 << 31)
        socket_name = "scrcpy_" + scid
        fwd = self.adb_run("forward", "tcp:0", "localabstract:" + socket_name)
        port = int(fwd.stdout.strip())

        server_args = ["CLASSPATH=" + DEVICE_JAR, "app_process", "/", "com.genymobile.scrcpy.Server",
                       self.version, "scid=" + scid, "log_level=info", "tunnel_forward=true",
                       "audio=false", "control=false", "send_device_meta=false",
                       "send_dummy_byte=false", "send_stream_meta=false",
                       "downsize_on_error=false"]
        server_args += ["%s=%s" % (k, v) for k, v in options.items()]
        server = subprocess.Popen([self.adb, "-s", self.serial, "shell", *server_args],
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        server_log = []
        threading.Thread(target=lambda: [server_log.append(l.rstrip()) for l in server.stdout],
                         daemon=True).start()

        frames = []          # (arrival_time, pts_us, size, is_config)
        stop = threading.Event()
        sock = self._connect(port, server)
        result = {"name": name}
        injector = None
        try:
            if sock is None:
                result["error"] = "could not connect: " + " | ".join(server_log[-5:])
                return result
            reader = threading.Thread(target=self._reader, args=(sock, frames, stop), daemon=True)
            reader.start()

            injector = subprocess.Popen([self.adb, "-s", self.inject_serial, "shell"],
                                        stdin=subprocess.PIPE, stdout=subprocess.DEVNULL,
                                        stderr=subprocess.DEVNULL, text=True)
            # Warm-up: after the first key frame the encoder keeps sending "quality refinement"
            # frames for a few seconds; wait until the stream settles to small idle repeats.
            time.sleep(3.5)
            if not frames:
                result["error"] = "no video: " + " | ".join(server_log[-5:])
                return result

            tap_times = []
            for i in range(taps):
                t0 = time.perf_counter()
                # Alternate positions so the "Pointer location" crosshair visibly moves.
                injector.stdin.write("cmd input tap %d 45\n" % (250 if i % 2 == 0 else 830))
                injector.stdin.flush()
                tap_times.append(t0)
                time.sleep(0.75 + random.random() * 0.25)

            ping_proc = None
            if ping_ip:
                ping_proc = subprocess.Popen([PING, "-c", str(int(motion_seconds / 0.1)), "-i", "0.1",
                                              "-t", str(int(motion_seconds) + 3), ping_ip],
                                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
            motion_start = time.perf_counter()
            direction = 0
            while time.perf_counter() - motion_start < motion_seconds:
                y1, y2 = (1700, 700) if direction == 0 else (700, 1700)
                injector.stdin.write("cmd input swipe 540 %d 540 %d 250\n" % (y1, y2))
                injector.stdin.flush()
                direction ^= 1
                time.sleep(0.6)
            motion_end = time.perf_counter()
            time.sleep(0.5)
            ping_out = ping_proc.communicate(timeout=15)[0] if ping_proc else ""
        finally:
            stop.set()
            if sock:
                sock.close()
            if injector:
                injector.stdin.close()
                injector.terminate()
            server.terminate()
            try:
                server.wait(timeout=5)
            except subprocess.TimeoutExpired:
                server.kill()
            self.adb_run("forward", "--remove", "tcp:%d" % port)

        errors = [l for l in server_log if "ERROR" in l or "Exception" in l]
        if errors:
            result["error"] = " | ".join(errors[:3])

        video = [f for f in frames if not f[3]]
        # "offset" = arrival time on the Mac minus capture time on the phone (different clocks,
        # so only differences between frames are meaningful). The smallest offset in the run is
        # the fastest capture->arrival trip; "excess" is how much slower a frame was.
        offsets = [f[0] - f[1] / 1e6 for f in video]
        base_offset = min(offsets) if offsets else 0

        # --- tap -> frame latency ---
        # A tap redraws the "Pointer location" overlay, so the answering frame is several times
        # bigger than the idle frames just before the tap.
        tap_lat, tap_vid = [], []
        threshold = 0
        for t0 in tap_times:
            before = [f[2] for f in video if t0 - 0.4 <= f[0] <= t0]
            threshold = max(3 * (statistics.median(before) if before else 400), 1500)
            hit = next((f for f in video if f[0] > t0 and f[2] >= threshold), None)
            if hit and hit[0] - t0 < 0.7:
                tap_lat.append((hit[0] - t0) * 1000)
                tap_vid.append((hit[0] - hit[1] / 1e6 - base_offset) * 1000)
            if self.debug:
                near = [(round((f[0] - t0) * 1000), f[2], round((f[0] - f[1] / 1e6 - base_offset) * 1000))
                        for f in video if -0.1 < f[0] - t0 < 0.3]
                print("   tap (ms after tap, bytes, excess ms):", near[:10])

        # --- frame delay while scrolling ---
        motion = [f for f in video if motion_start <= f[0] <= motion_end]
        excess = [(f[0] - f[1] / 1e6 - base_offset) * 1000 for f in motion]
        duration = motion_end - motion_start

        result.update({
            "threshold": threshold,
            "tap_n": len(tap_lat), "taps": taps,
            "tap_med": statistics.median(tap_lat) if tap_lat else float("nan"),
            "tap_min": min(tap_lat) if tap_lat else float("nan"),
            "tap_p90": pct(tap_lat, 90),
            "tap_vid": statistics.median(tap_vid) if tap_vid else float("nan"),
            "fps": len(motion) / duration if duration else 0,
            "mbps": sum(f[2] for f in motion) * 8 / duration / 1e6 if duration else 0,
            "delay_p50": pct(excess, 50), "delay_p95": pct(excess, 95),
            "delay_max": max(excess) if excess else float("nan"),
            "stalls": sum(1 for e in excess if e > 50),
            # raw (clock-offset included) values; only differences between runs of the same
            # session mean anything, see print_pipeline()
            "off_min": min(offsets) if offsets else float("nan"),
            "off_p50": statistics.median([f[0] - f[1] / 1e6 for f in motion]) if motion else float("nan"),
        })
        if ping_out:
            rtts = [float(x) for x in re.findall(r"time=([0-9.]+)", ping_out)]
            if rtts:
                result.update({"ping_med": statistics.median(rtts), "ping_p95": pct(rtts, 95),
                               "ping_loss": 1 - len(rtts) / int(motion_seconds / 0.1)})
        return result

    def _connect(self, port, server, timeout=8.0):
        """adb accepts the TCP connection immediately and closes it if the phone side isn't
        listening yet, so retry until the first video bytes arrive."""
        deadline = time.time() + timeout
        while time.time() < deadline and server.poll() is None:
            try:
                sock = socket.create_connection(("127.0.0.1", port), timeout=2)
                sock.settimeout(2)
                first = sock.recv(12, socket.MSG_PEEK)
                if first:
                    sock.settimeout(None)
                    sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                    return sock
                sock.close()
            except OSError:
                pass
            time.sleep(0.1)
        return None

    @staticmethod
    def _recv_exact(sock, n):
        buf = bytearray(n)
        view = memoryview(buf)
        got = 0
        while got < n:
            k = sock.recv_into(view[got:], n - got)
            if k == 0:
                raise EOFError
            got += k
        return buf

    def _reader(self, sock, frames, stop):
        try:
            while not stop.is_set():
                header = self._recv_exact(sock, 12)
                pts_flags, size = struct.unpack(">QI", header)
                if size > 20_000_000:
                    print("   ! unexpected frame header, stream format differs")
                    return
                payload = self._recv_exact(sock, size)
                now = time.perf_counter()
                # scrcpy 4.x packet header: bit 62 = codec config, bit 61 = key frame,
                # low 61 bits = capture timestamp in microseconds.
                is_config = bool(pts_flags >> 62 & 1)
                if not frames and not (is_config and payload[:4] == b"\x00\x00\x00\x01"):
                    print("   ! first packet is not a codec config packet; format differs")
                frames.append((now, pts_flags & ((1 << 61) - 1), size, is_config))
        except (EOFError, OSError):
            pass


def fmt(r):
    if "tap_med" not in r:
        return "%-10s ERROR %s" % (r["name"], r.get("error", ""))
    line = ("%-10s tap med %5.0f  min %5.0f  p90 %5.0f ms (%d/%d, video part +%.0f) | delay p50 %4.0f p95 %5.0f max %5.0f ms"
            " stalls %2d | %5.1f fps %5.2f Mbps" % (
                r["name"], r["tap_med"], r["tap_min"], r["tap_p90"], r["tap_n"], r["taps"], r["tap_vid"],
                r["delay_p50"], r["delay_p95"], r["delay_max"], r["stalls"], r["fps"], r["mbps"]))
    if "ping_med" in r:
        line += " | ping med %.0f p95 %.0f loss %.0f%%" % (r["ping_med"], r["ping_p95"], r["ping_loss"] * 100)
    if r.get("error"):
        line += "  [server: %s]" % r["error"][:120]
    return line


def print_pipeline(all_runs):
    """Capture->arrival time of each run relative to the fastest frame of the whole session.
    Both clocks are monotonic, so within one session a config that holds frames longer in
    the encoder (or network) shows a higher value."""
    ok = [r for r in all_runs if "off_min" in r]
    if len(ok) < 2:
        return
    ref = min(r["off_min"] for r in ok)
    print("\nPipeline (capture->arrival, ms above the session's fastest frame):")
    by_name = {}
    for r in ok:
        by_name.setdefault(r["name"], []).append(r)
    for name, runs in by_name.items():
        mins = ["%4.0f" % ((r["off_min"] - ref) * 1000) for r in runs]
        meds = ["%4.0f" % ((r["off_p50"] - ref) * 1000) for r in runs]
        print("%-10s fastest frame %s | typical scrolling frame %s" % (name, " ".join(mins), " ".join(meds)))


# ---------- picture quality mode (--quality), December 2026 ----------
# Compares picture settings while the app's own mirror keeps running. It changes no phone setting, taps
# nothing, and uses the app's adb and scrcpy-server. The server file gets its own name on the phone, because
# the running mirror uses DEVICE_JAR.
APP_CONTENTS = "/Applications/Phone Mirror.app/Contents"
APP_SERVER = APP_CONTENTS + "/Resources/Engine/scrcpy-server"
APP_ENGINE_VERSION = APP_CONTENTS + "/Resources/Engine/VERSION"
QUALITY_JAR = "/data/local/tmp/pm-bench-server.jar"
FFMPEG = "/opt/homebrew/bin/ffmpeg"
PHONE_W, PHONE_H = 1080, 2400
# This phone's encoder labels its colours wrongly (YCgCo) and ffmpeg then refuses them. BT.601 fits the screenshots.
COLOURS = "setparams=colorspace=smpte170m:color_primaries=bt709:color_trc=bt709:range=tv"
MATCH = 0.985                    # how well a frame must fit the list to be scored at all
TOP, BOTTOM = 330, 2200          # rows that are compared: without the status bar, title bar and navigation bar
BASELINE = "h264_800_4"
QUALITY_SET = [BASELINE, "h264_1024_4", "h264_1280_6", "h264_1280_8", BASELINE, "h264_1440_8", "h264_1600_8",
               "h264_1600_12", BASELINE, "h264_1920_12", "h265_1280_6", "h265_1600_8", BASELINE,
               "h265_1920_8", "h265_1920_12", BASELINE]
SCROLL_DOWN = "cmd input swipe 540 1700 540 700 250\n"
SCROLL_UP = "cmd input swipe 540 700 540 1700 250\n"


class StopTest(Exception):
    """The phone or the Mac is not in the state the test needs: stop, touch nothing more."""


def quality_options(name):
    """"h264_1600_8", "h265_1920_12_op120", "h264_1600_8_vbr" -> scrcpy server options."""
    parts = name.split("_")
    codec, size, mbit = parts[0], int(parts[1]), float(parts[2])
    codec_options = "bitrate-mode:int=%d,priority:int=0,latency:int=1" % (1 if "vbr" in parts else 2)
    for part in parts[3:]:
        if part.startswith("op"):
            codec_options += ",operating-rate:int=%d" % int(part[2:])
        elif part != "vbr":
            raise ValueError("unknown setting name: " + name)
    return {"video_codec": codec, "max_size": size, "video_bit_rate": int(mbit * 1_000_000), "max_fps": 60,
            "video_encoder": {"h264": "c2.qti.avc.encoder", "h265": "c2.qti.hevc.encoder"}[codec],
            "video_codec_options": codec_options}


def mac_processes():
    out = subprocess.run(["/bin/ps", "-axo", "pid=,args="], capture_output=True, text=True).stdout
    return [line.strip().split(None, 1) for line in out.splitlines() if len(line.split(None, 1)) == 2]


def adb_server_pid():
    return next((pid for pid, args in mac_processes() if args.startswith("adb ") and "fork-server server" in args), None)


def mirror_pid():
    return next((pid for pid, args in mac_processes() if args.startswith(APP_CONTENTS + "/Helpers/scrcpy ")), None)


class QualityBench(Bench):
    def __init__(self, adb, serial, version, server_path, folder):
        super().__init__(adb, serial, version, server_path)
        self.folder = folder
        self.adb_pid, self.mirror = adb_server_pid(), mirror_pid()
        self.pushed = False
        self.opened = False
        self.scids = []

    # ---------- safety ----------
    def adb_run(self, *args, **more):
        # Without its server, any adb command would start a new one from the shell. Never do that.
        if not self.adb_pid or adb_server_pid() != self.adb_pid:
            raise StopTest("the app's adb server is not running (or was restarted)")
        return super().adb_run(*args, **more)

    def check(self, before_opening=False):
        """Read-only. Raises StopTest unless everything is as the test left it."""
        if mirror_pid() != self.mirror:
            raise StopTest("the running mirror ended or was restarted")
        out = self.adb_run("shell", "dumpsys activity activities | grep topResumedActivity; "
                           "dumpsys power | grep mWakefulness=; dumpsys window | grep isKeyguardShowing; "
                           "dumpsys battery | grep -E '^ *(level|temperature):'; "
                           "dumpsys telephony.registry | grep mCallState=").stdout
        if re.search(r"mCallState=[12]", out):
            raise StopTest("the phone is ringing or in a call")
        front = re.search(r"topResumedActivity=\S+ \S+ ([\w.]+)/([\w.$]+)", out)
        level, heat = re.search(r"level: (\d+)", out), re.search(r"temperature: (\d+)", out)
        if not (front and level and heat):
            raise StopTest("could not read the phone's state")
        self.battery, self.heat = int(level.group(1)), int(heat.group(1)) / 10
        if "mWakefulness=Awake" not in out or "isKeyguardShowing=true" in out:
            raise StopTest("the phone is asleep or locked")
        if self.battery <= 15 or self.heat >= 42:
            raise StopTest("battery %d %%, %.1f °C" % (self.battery, self.heat))
        package, activity = front.groups()
        if before_opening:
            if package != "com.android.settings" and not re.search(r"launcher|\.home$", package):
                raise StopTest("another app is in front, so somebody is using the phone")
        elif package != "com.android.settings":
            raise StopTest("Settings is no longer in front, so somebody is using the phone")
        elif not re.search(r"\.(MainSettings|MiuiSettings|Settings)$", activity):
            raise StopTest("Settings is not on its main page (%s)" % activity)

    def open_settings(self):
        self.check(before_opening=True)
        self.adb_run("shell", "am", "start", "-a", "android.settings.SETTINGS")
        self.opened = True
        time.sleep(1.5)
        self.check()
        if self.adb_run("push", self.server_path, QUALITY_JAR).returncode != 0:
            raise StopTest("could not copy the test server to the phone")
        self.pushed = True

    def finish(self):
        """Home screen only if Settings is still in front; the server file always goes."""
        if self.opened:
            try:
                self.check()
                self.adb_run("shell", "input", "keyevent", "KEYCODE_HOME")
            except StopTest as reason:
                print("   not going to the home screen:", reason)
        try:
            if self.pushed:
                self.adb_run("shell", "rm", "-f", QUALITY_JAR)
            running = self.adb_run("shell", "ps", "-A", "-o", "PID,ARGS").stdout
            left = str(sum(1 for s in self.scids if "scid=" + s in running))
        except StopTest as reason:
            left = "unknown (%s)" % reason
        print("test servers still on the phone: %s | mirror pid %s, was %s | adb server pid %s, was %s"
              % (left, mirror_pid(), self.mirror, adb_server_pid(), self.adb_pid))

    # ---------- pictures to compare with ----------
    def swipes(self, commands, pause):
        shell = subprocess.Popen([self.adb, "-s", self.serial, "shell"], stdin=subprocess.PIPE,
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, text=True)
        for command in commands:
            shell.stdin.write(command)
            shell.stdin.flush()
            time.sleep(pause)
        shell.stdin.close()
        shell.wait(timeout=10)

    def save_references(self, count=5):
        """Exact pictures of the Settings list from top to bottom."""
        self.swipes([SCROLL_UP] * 6, 0.45)
        time.sleep(1.0)
        for i in range(count):
            self.check()
            shot = subprocess.run([self.adb, "-s", self.serial, "exec-out", "screencap", "-p"],
                                  capture_output=True, timeout=30).stdout
            if not shot.startswith(b"\x89PNG"):
                raise StopTest("screencap gave no picture")
            with open(os.path.join(self.folder, "reference-%d.png" % i), "wb") as f:
                f.write(shot)
            if i < count - 1:
                self.swipes(["cmd input swipe 540 1700 540 800 1500\n"], 1.7)
                time.sleep(0.8)
        self.swipes([SCROLL_UP] * 8, 0.45)
        time.sleep(0.8)

    # ---------- one run ----------
    def run_quality(self, name, number, motion_seconds=6.0):
        self.check()
        scid = "%08x" % random.randrange(1 << 31)
        self.scids.append(scid)
        port = int(self.adb_run("forward", "tcp:0", "localabstract:scrcpy_" + scid).stdout.strip())
        arguments = ["CLASSPATH=" + QUALITY_JAR, "app_process", "/", "com.genymobile.scrcpy.Server", self.version,
                     "scid=" + scid, "log_level=info", "tunnel_forward=true", "audio=false", "control=false",
                     "cleanup=false", "power_on=false", "send_device_meta=false", "send_dummy_byte=false",
                     "send_stream_meta=false", "downsize_on_error=false"]
        arguments += ["%s=%s" % item for item in quality_options(name).items()]
        server = subprocess.Popen([self.adb, "-s", self.serial, "shell", *arguments],
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        log, packets, stop = [], [], threading.Event()
        threading.Thread(target=lambda: [log.append(line.rstrip()) for line in server.stdout], daemon=True).start()
        path = os.path.join(self.folder, "%02d-%s" % (number, name))
        run = {"name": name, "number": number}
        sock = None
        try:
            sock = self._connect(port, server)
            if sock is None:
                run["error"] = "no connection: " + " | ".join(log[-4:])
                return run
            with open(path + ".stream", "wb") as stream:
                reader = threading.Thread(target=self._save_packets, args=(sock, packets, stream, stop), daemon=True)
                reader.start()
                time.sleep(1.8)
                run["motion_start"] = time.perf_counter()
                pairs = max(1, round(motion_seconds / 1.2))
                self.swipes([SCROLL_DOWN, SCROLL_UP] * pairs, 0.6)
                run["motion_end"] = time.perf_counter()
                self.swipes([SCROLL_UP], 0.6)
                time.sleep(2.0)
                stop.set()
                sock.shutdown(socket.SHUT_RDWR)
                reader.join(timeout=3)
        finally:
            stop.set()
            if sock:
                sock.close()
            try:
                server.wait(timeout=3)      # it ends by itself when the video connection closes
            except subprocess.TimeoutExpired:
                server.terminate()
                server.wait(timeout=5)
            self.adb_run("forward", "--remove", "tcp:%d" % port)
        problems = [line for line in log if ("ERROR" in line or "Exception" in line) and "roken pipe" not in line]
        if problems or len(packets) < 10:
            run["error"] = " | ".join(problems[:3]) or "no video: " + " | ".join(log[-4:])
        run["packets"] = packets
        with open(path + ".json", "w") as f:
            json.dump(run, f)
        return run

    def _save_packets(self, sock, packets, stream, stop):
        """packets: [header arrival, full arrival, phone timestamp in s, bytes, config?, key frame?]"""
        try:
            while not stop.is_set():
                flags, size = struct.unpack(">QI", self._recv_exact(sock, 12))
                begun = time.perf_counter()
                if size > 20_000_000 or flags >> 63:
                    print("   ! unexpected frame header, stream format differs")
                    return
                payload = self._recv_exact(sock, size)
                now = time.perf_counter()
                if not packets and payload[:4] != b"\x00\x00\x00\x01":
                    print("   ! the first packet is no codec config; format differs")
                packets.append([begun, now, (flags & ((1 << 61) - 1)) / 1e6, size, flags >> 62 & 1, flags >> 61 & 1])
                stream.write(payload)
        except (EOFError, OSError):
            pass


def timing(run):
    """Speed numbers of one run. "offset" = arrival on the Mac minus capture on the phone (two clocks)."""
    video = [p for p in run["packets"] if not p[4]]
    moving = [p for p in video if run["motion_start"] <= p[1] <= run["motion_end"]]
    if len(moving) < 10:
        return None
    seconds = run["motion_end"] - run["motion_start"]
    offsets = [p[1] - p[2] for p in moving]
    big = [p[3] * 8 / (p[1] - p[0]) / 1e6 for p in video if p[3] > 60_000 and p[1] - p[0] > 0.002]
    return {"at": run["motion_start"], "fps": len(moving) / seconds,
            "mbps": sum(p[3] for p in moving) * 8 / seconds / 1e6, "offsets": offsets,
            "p50": pct(offsets, 50), "quick": pct(offsets, 5), "fastest": min(offsets),
            "gaps": sum(1 for a, b in zip(moving, moving[1:]) if b[1] - a[1] > 0.05),
            "burst": statistics.median(big) if big else float("nan")}


def baseline_at(points, when):
    """The baseline's offset at a moment, between the baseline runs before and after it (cancels clock drift)."""
    before, after = [p for p in points if p[0] <= when], [p for p in points if p[0] >= when]
    if not before or not after:
        return (before or after)[-1 if before else 0][1]
    (t0, v0), (t1, v1) = before[-1], after[0]
    return v0 if t1 == t0 else v0 + (v1 - v0) * (when - t0) / (t1 - t0)


# ---------- picture scores (needs numpy, Pillow and ffmpeg; the phone is not used) ----------
def grey(rgb):
    import numpy as np
    return (rgb[..., 0] * 0.299 + rgb[..., 1] * 0.587 + rgb[..., 2] * 0.114).astype(np.float32)


def strips(picture):
    """Every row as 12 averages: enough to find how far the list has scrolled."""
    return picture.reshape(picture.shape[0], 12, PHONE_W // 12).mean(2)


def find_offset(part, page):
    """Where in the long page this piece of the list is, and how sure that is (1 = the same)."""
    import numpy as np

    def match(a, b, candidates):
        a = a - a.mean()
        size, found = float((a * a).sum()), []
        for o in candidates:
            c = b[o:o + len(a)]
            c = c - c.mean()
            found.append((float((a * c).sum()) / (size * float((c * c).sum()) + 1e-6) ** 0.5, o))
        return sorted(found, reverse=True)
    small = lambda x: x[:len(x) // 4 * 4].reshape(-1, 4, 12).mean(1)
    last = len(page) - len(part)
    # List rows look alike from far away, so the best few places are all looked at exactly.
    near = match(small(part), small(page), range(last // 4 + 1))[:8]
    exact = {o for _, n in near for o in range(max(0, n * 4 - 5), min(last, n * 4 + 5) + 1)}
    sure, where = match(part, page, exact)[0]
    return where, sure


def build_page(folder):
    """One long exact picture of the list, from the overlapping screenshots."""
    import numpy as np
    from PIL import Image
    page = None
    for path in sorted(glob.glob(os.path.join(folder, "reference-*.png"))):
        shot = grey(np.asarray(Image.open(path).convert("RGB")))[TOP:BOTTOM]
        if page is None:
            page = shot
            continue
        head = shot[:600]
        where, sure = find_offset(strips(head), strips(page))
        if sure < 0.97:
            print("   ! screenshot %s does not fit, left out (%.3f)" % (os.path.basename(path), sure))
            break
        page = np.vstack([page[:where], shot])
    return page


def compare(picture, truth):
    """SSIM over the 8x8 blocks that contain something, PSNR, and the share of fine detail that is left."""
    import numpy as np
    blocks = lambda x: x[:x.shape[0] // 8 * 8, :].reshape(-1, 8, PHONE_W // 8, 8).mean((1, 3))
    ma, mb = blocks(picture), blocks(truth)
    va, vb = blocks(picture ** 2) - ma ** 2, blocks(truth ** 2) - mb ** 2
    cov = blocks(picture * truth) - ma * mb
    ssim = ((2 * ma * mb + 6.5) * (2 * cov + 58.5)) / ((ma ** 2 + mb ** 2 + 6.5) * (va + vb + 58.5))
    busy = vb > 16
    lap = lambda x: 4 * x[1:-1, 1:-1] - x[:-2, 1:-1] - x[2:, 1:-1] - x[1:-1, :-2] - x[1:-1, 2:]
    error = float(((picture - truth) ** 2).mean())
    return (float(ssim[busy].mean()), 10 * float(np.log10(255 ** 2 / max(error, 1e-6))),
            100 * float((lap(picture) ** 2).sum() / (lap(truth) ** 2).sum()))


def decode(path, codec, wanted):
    """The wanted frames (counted from 0), as big as on the phone (bicubic), in grey."""
    import numpy as np
    wanted = set(wanted)
    ffmpeg = subprocess.Popen([FFMPEG, "-v", "error", "-f", {"h264": "h264", "h265": "hevc"}[codec], "-i", path, "-vf",
                               "%s,scale=%d:%d:flags=bicubic" % (COLOURS, PHONE_W, PHONE_H), "-fps_mode",
                               "passthrough", "-frames:v", str(max(wanted) + 1), "-pix_fmt", "rgb24", "-f", "rawvideo", "-"], stdout=subprocess.PIPE)
    size, frames = PHONE_W * PHONE_H * 3, {}
    for n in range(max(wanted) + 1):
        data = ffmpeg.stdout.read(size)
        if len(data) < size:
            break
        if n in wanted:
            frames[n] = grey(np.frombuffer(data, np.uint8).reshape(PHONE_H, PHONE_W, 3))
    ffmpeg.stdout.close()
    ffmpeg.wait()
    return frames


def score(job):
    """Picture numbers of one run: while the list moves, after it stopped, and how long until it is sharp."""
    import numpy as np
    json_path, page_path, samples = job
    with open(json_path) as f:
        run = json.load(f)
    page = np.load(page_path)
    page_strips = strips(page)
    video = [p for p in run["packets"] if not p[4]]
    moving = [i for i, p in enumerate(video) if run["motion_start"] + 0.3 <= p[1] <= run["motion_end"]]
    chosen = moving[:-1:max(1, len(moving) // samples)]
    after = [i for i, p in enumerate(video) if p[1] > run["motion_end"]]
    tail = after[::2][:60] + after[-1:]
    codec = run["name"].split("_")[0]
    frames = decode(json_path[:-5] + ".stream", codec, chosen + [i + 1 for i in chosen] + tail)

    def place(i):
        part = frames[i][TOP:BOTTOM]
        where, sure = find_offset(strips(part), page_strips)
        return part, where, sure

    motion, lost = [], 0
    for i in chosen:
        if i not in frames or i + 1 not in frames:
            continue
        _, first, _ = place(i)
        part, second, sure = place(i + 1)
        if sure < MATCH:
            lost += 1                   # over-scroll bounce, or a banner (a call, a message) over the list
        elif abs(second - first) >= 6:  # really moving
            motion.append(compare(part, page[second:second + len(part)]))
    result = {"moving_frames": len(motion), "unmatched": lost}
    if motion:
        result.update(zip(("m_ssim", "m_psnr", "m_detail"), (float(np.median(c)) for c in zip(*motion))))
        result["m_ssim_low"] = float(np.percentile([m[0] for m in motion], 10))
    settled = []
    for i in tail:
        if i not in frames:
            continue
        part, where, sure = place(i)
        if sure >= MATCH:
            settled.append((video[i][2], where, compare(part, page[where:where + len(part)])))
    if settled:
        end = settled[-1]
        result.update(zip(("s_ssim", "s_psnr", "s_detail"), end[2]))
        resting = len(settled) - 1
        while resting > 0 and settled[resting - 1][1] == end[1]:
            resting -= 1
        good = next(s[0] for s in settled[resting:] if s[2][0] >= end[2][0] - 0.01)
        result["sharp_after"] = (good - settled[resting][0]) * 1000
    return json_path, result


def score_folder(folder, samples=30):
    import concurrent.futures
    import numpy as np
    page = build_page(folder)
    page_path = os.path.join(folder, "page.npy")
    np.save(page_path, page)
    print("exact picture of the list: %d rows" % len(page))
    paths = [p for p in sorted(glob.glob(os.path.join(folder, "[0-9]*.json")))]
    runs = {}
    for path in paths:
        with open(path) as f:
            run = json.load(f)
        numbers = None if run.get("error") else timing(run)
        if numbers is None:
            print("%s: %s" % (os.path.basename(path), run.get("error", "too few frames")))
        else:
            runs[path] = dict(numbers, name=run["name"])
    with concurrent.futures.ProcessPoolExecutor(4) as pool:
        for path, result in pool.map(score, [(p, page_path, samples) for p in runs]):
            runs[path].update(result)
    points = sorted((r["at"], r["quick"]) for r in runs.values() if r["name"] == BASELINE)
    rows = {}
    for run in runs.values():
        zero = baseline_at(points, run["at"]) if points else run["quick"]
        late = [(o - zero) * 1000 for o in run.pop("offsets")]
        run.update(d5=pct(late, 5), d50=pct(late, 50), d95=pct(late, 95), dmax=max(late),
                   late=sum(1 for x in late if x > 50))
        rows.setdefault(run["name"], []).append(run)
    print("\nMedians of all runs. Delay is against the quick frames (5th percentile) of %s at the same moment:"
          "\np5 = phone and encoder on a calm network, p50 and p95 = with the network as it was.\n" % BASELINE)
    print("%-20s runs   fps  Mbit/s | delay p5   p50   p95   max  >50ms gaps | moving: SSIM  low  detail | still: SSIM  PSNR"
          " detail | sharp after | burst" % "setting")
    for name, group in rows.items():
        m = lambda key: statistics.median(r[key] for r in group if key in r) if any(key in r for r in group) else float("nan")
        print("%-20s %3d  %5.1f  %5.1f  | %+7.1f %+5.0f %+5.0f %+5.0f  %4.1f%% %4.1f | %11.3f %5.3f %5.0f%% | %10.3f %5.1f %5.0f%% |"
              " %6.0f ms   | %4.0f" % (name, len(group), m("fps"), m("mbps"), m("d5"), m("d50"), m("d95"), m("dmax"),
                                      100 * statistics.mean(r["late"] / max(1, r["fps"] * 6) for r in group), m("gaps"),
                                      m("m_ssim"), m("m_ssim_low"), m("m_detail"), m("s_ssim"), m("s_psnr"), m("s_detail"),
                                      m("sharp_after"), m("burst")))
    with open(os.path.join(folder, "scores.txt"), "w") as f:
        json.dump(rows, f, indent=1)
    return rows


def quality_main(args):
    folder = os.path.abspath(args.folder)
    os.makedirs(folder, exist_ok=True)
    if args.score:
        score_folder(folder)
        return
    names = args.only.split(",") if args.only else QUALITY_SET
    for name in names:
        quality_options(name)
    if not adb_server_pid():
        sys.exit("No adb server is running. Open Phone Mirror first; this mode never starts one.")
    with open(APP_ENGINE_VERSION) as f:
        version = re.search(r"scrcpy ([\d.]+)", f.read()).group(1)
    bench = QualityBench(find_adb(True), args.serial, version, APP_SERVER, folder)
    number = len(glob.glob(os.path.join(folder, "[0-9]*.json")))
    started = time.time()
    try:
        bench.open_settings()
        if not os.path.exists(os.path.join(folder, "reference-0.png")):
            bench.save_references()
        for _ in range(args.repeat):
            for name in names:
                number += 1
                run = bench.run_quality(name, number, args.motion)
                quick = None if run.get("error") else timing(run)
                print("%02d %-20s %s" % (number, name, run.get("error") or "too few frames" if not quick else
                      "%5.1f fps %5.1f Mbit/s, p50-fastest %3.0f ms, gaps %d | battery %d %%, %.1f °C" % (
                          quick["fps"], quick["mbps"], (quick["p50"] - quick["fastest"]) * 1000, quick["gaps"],
                          bench.battery, bench.heat)), flush=True)
    except StopTest as reason:
        print("STOPPED:", reason)
    finally:
        bench.finish()
        print("phone in use for %.0f s" % (time.time() - started))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("-s", "--serial", help="adb serial (USB serial or ip:port)")
    ap.add_argument("--inject-serial", help="send taps via this adb serial (default: same as -s)")
    ap.add_argument("--only", help="comma-separated config names")
    ap.add_argument("--repeat", type=int, default=1, help="run the whole set N times (interleaved)")
    ap.add_argument("--taps", type=int, default=12)
    ap.add_argument("--motion", type=float, default=8.0, help="seconds of scrolling per config")
    ap.add_argument("--ping", help="phone IP to ping while streaming")
    ap.add_argument("--debug", action="store_true")
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--app-adb", action="store_true", help="use the adb inside the installed Phone Mirror app")
    ap.add_argument("--options", help="extra ad-hoc config as key=value;key=value")
    ap.add_argument("--quality", action="store_true", help="picture quality mode, see above")
    ap.add_argument("--folder", help="where --quality keeps its files")
    ap.add_argument("--score", action="store_true", help="with --quality: only score what is in --folder")
    args = ap.parse_args()

    if args.quality:
        if not args.folder or not (args.serial or args.score):
            ap.error("--quality needs --folder, and -s/--serial unless --score is given")
        quality_main(args)
        return
    if args.list:
        for name in CONFIGS:
            print("%-10s %s" % (name, CONFIGS[name]))
        return
    if not args.serial:
        ap.error("-s/--serial is required")

    names = args.only.split(",") if args.only else DEFAULT_SET
    configs = {n: CONFIGS[n] for n in names if n in CONFIGS}
    if args.options:
        configs["custom"] = dict(kv.split("=", 1) for kv in args.options.split(";"))

    version, server = scrcpy_version_and_server()
    bench = Bench(find_adb(args.app_adb), args.serial, version, server, args.inject_serial, args.debug)
    print("scrcpy server %s, device %s, %d config(s) x %d" % (version, args.serial, len(configs), args.repeat))
    results = {n: [] for n in configs}
    bench.prepare_phone()
    try:
        for rep in range(args.repeat):
            for name, opts in configs.items():
                r = bench.run_config(name, opts, taps=args.taps, motion_seconds=args.motion,
                                     ping_ip=args.ping)
                results[name].append(r)
                print(fmt(r), flush=True)
    finally:
        bench.restore_phone()

    print_pipeline([r for runs in results.values() for r in runs])
    if args.repeat > 1:
        print("\nSummary (median over %d runs):" % args.repeat)
        for name, runs in results.items():
            ok = [r for r in runs if "tap_med" in r]
            if not ok:
                continue
            merged = {"name": name, "taps": sum(r["taps"] for r in ok), "tap_n": sum(r["tap_n"] for r in ok)}
            for key in ("tap_med", "tap_min", "tap_p90", "tap_vid", "delay_p50", "delay_p95", "delay_max", "fps", "mbps"):
                merged[key] = statistics.median(r[key] for r in ok)
            merged["stalls"] = sum(r["stalls"] for r in ok)
            print(fmt(merged))


if __name__ == "__main__":
    main()
