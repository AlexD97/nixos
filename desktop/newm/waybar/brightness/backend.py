"""Device access and a bounded queue shared by the brightness popup."""

from dataclasses import dataclass
from pathlib import Path
import os
import re
import subprocess
import threading
import time

import ddc


def command(*args, timeout=5):
    result = subprocess.run(args, capture_output=True, text=True, timeout=timeout,
                            check=False, env=dict(os.environ, LC_ALL="C"))
    if result.returncode:
        raise OSError((result.stderr + result.stdout).strip() or "Gerätezugriff fehlgeschlagen")
    return result.stdout


@dataclass
class Device:
    key: str
    name: str
    kind: str
    address: str
    maximum: int = 100

    def __post_init__(self):
        self.lock = threading.Lock()

    def read(self):
        with self.lock:
            if self.kind == "backlight":
                base = Path("/sys/class/backlight") / self.address
                self.maximum = int((base / "max_brightness").read_text())
                current = int((base / "brightness").read_text())
            else:
                current, self.maximum = ddc.read(self.address)
            if self.maximum <= 0:
                raise ValueError("Ungültiger Helligkeitsbereich")
            return round(current * 100 / self.maximum)

    def write(self, percent):
        with self.lock:
            if self.kind == "backlight":
                command("brightnessctl", "--device", self.address,
                        "set", f"{max(5, percent)}%")
            else:
                raw = round(percent * self.maximum / 100)
                ddc.write(self.address, raw)


def backlights():
    return [Device(f"backlight:{p.name}", "Notebook", "backlight", p.name)
            for p in sorted(Path("/sys/class/backlight").glob("*"))]


def external_displays():
    text = command("ddcutil", "detect", "--brief", timeout=12)
    ddc.redetect_if_loaded()
    devices = []
    valid, bus = False, None
    for line in text.splitlines():
        if re.match(r"^Display \d+", line):
            valid, bus = True, None
        elif line.startswith("Invalid display"):
            valid, bus = False, None
        elif valid and "I2C bus:" in line:
            match = re.search(r"/dev/i2c-(\d+)", line)
            bus = match.group(1) if match else None
        elif valid and bus and "Monitor:" in line:
            label = line.split("Monitor:", 1)[1].strip()
            parts = label.split(":")
            name = parts[1] if len(parts) > 1 and parts[1] else label
            devices.append(Device(f"ddc:{bus}", name, "ddc", bus))
    return devices


class LatestValueWriter:
    """Keep at most one in-flight write and one replacement per monitor.

    submit returns immediately.  A short fixed batching window allows live
    dragging while avoiding a queue of obsolete DDC/CI requests.
    """

    def __init__(self, device, finished, interval=0.06):
        self.device, self.finished, self.interval = device, finished, interval
        self.condition = threading.Condition()
        self.pending = None
        self.busy = False
        self.stopped = False
        self.thread = threading.Thread(target=self._run, daemon=True)
        self.thread.start()

    def submit(self, value, generation):
        with self.condition:
            self.pending = (value, generation)
            self.condition.notify()

    def stop(self):
        with self.condition:
            self.stopped = True
            self.condition.notify()

    def idle(self):
        with self.condition:
            return self.pending is None and not self.busy

    def _run(self):
        while True:
            with self.condition:
                self.condition.wait_for(lambda: self.pending is not None or self.stopped)
                if self.stopped:
                    return
                deadline = time.monotonic() + self.interval
                while not self.stopped and (remaining := deadline - time.monotonic()) > 0:
                    self.condition.wait(remaining)
                if self.stopped:
                    return
                value, generation = self.pending
                self.pending, self.busy = None, True
            error = None
            try:
                self.device.write(value)
            except (OSError, ValueError, subprocess.SubprocessError) as exc:
                error = str(exc)
            with self.condition:
                self.busy = False
            self.finished(value, generation, error)
