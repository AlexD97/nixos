"""Persistent libddcutil context; no rediscovery or process startup per drag."""

from contextlib import contextmanager
import ctypes as C
import json
import os
import select
import subprocess
import sys
import threading


class Value(C.Structure):
    _fields_ = [(name, C.c_uint8) for name in ("mh", "ml", "sh", "sl")]


class Library:
    def __init__(self):
        self.api = C.CDLL(os.environ.get("WAYBAR_DDCUTIL_LIBRARY", "libddcutil.so.5"))
        self.lock = threading.RLock()
        self.references = {}
        signatures = {
            "ddca_init2": ([C.c_char_p, C.c_int, C.c_int, C.c_void_p], C.c_int),
            "ddca_rc_desc": ([C.c_int], C.c_char_p),
            "ddca_create_busno_display_identifier": ([C.c_int, C.POINTER(C.c_void_p)], C.c_int),
            "ddca_free_display_identifier": ([C.c_void_p], None),
            "ddca_get_display_ref": ([C.c_void_p, C.POINTER(C.c_void_p)], C.c_int),
            "ddca_open_display2": ([C.c_void_p, C.c_bool, C.POINTER(C.c_void_p)], C.c_int),
            "ddca_close_display": ([C.c_void_p], C.c_int),
            "ddca_get_non_table_vcp_value": ([C.c_void_p, C.c_uint8, C.POINTER(Value)], C.c_int),
            "ddca_set_non_table_vcp_value2": ([C.c_void_p, C.c_uint8, C.c_uint8, C.c_uint8], C.c_int),
            "ddca_redetect_displays": ([], C.c_int),
        }
        for name, (args, result) in signatures.items():
            function = getattr(self.api, name)
            function.argtypes, function.restype = args, result
        self.check(self.api.ddca_init2(None, 0, 0, None))

    def check(self, status):
        if status:
            message = self.api.ddca_rc_desc(status)
            raise OSError(message.decode(errors="replace") if message else str(status))

    @contextmanager
    def display(self, bus):
        # Handles are opened, used and closed by the same thread. Serializing
        # the short library calls also makes explicit hotplug redetection safe.
        with self.lock:
            if bus not in self.references:
                identifier, reference = C.c_void_p(), C.c_void_p()
                self.check(self.api.ddca_create_busno_display_identifier(int(bus), C.byref(identifier)))
                try:
                    self.check(self.api.ddca_get_display_ref(identifier, C.byref(reference)))
                    self.references[bus] = reference
                finally:
                    self.api.ddca_free_display_identifier(identifier)
            handle = C.c_void_p()
            self.check(self.api.ddca_open_display2(self.references[bus], False, C.byref(handle)))
            try:
                yield handle
            finally:
                self.api.ddca_close_display(handle)

    def read(self, bus):
        with self.display(bus) as handle:
            value = Value()
            self.check(self.api.ddca_get_non_table_vcp_value(handle, 0x10, C.byref(value)))
            return (value.sh << 8) | value.sl, (value.mh << 8) | value.ml

    def write(self, bus, value):
        with self.display(bus) as handle:
            self.check(self.api.ddca_set_non_table_vcp_value2(
                handle, 0x10, (value >> 8) & 0xff, value & 0xff))

    def redetect(self):
        with self.lock:
            self.references.clear()
            self.check(self.api.ddca_redetect_displays())


class Proxy:
    """Keep libddcutil's GLib/DBus threads outside GTK's event loop."""

    def __init__(self):
        self.lock = threading.Lock()
        self.process = None

    def request(self, operation, *args):
        with self.lock:
            if self.process is None or self.process.poll() is not None:
                self.process = subprocess.Popen(
                    [sys.executable, __file__, "--worker"],
                    stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                    text=True, bufsize=1)
            try:
                self.process.stdin.write(json.dumps([operation, args]) + "\n")
                self.process.stdin.flush()
                if not select.select([self.process.stdout], [], [], 15)[0]:
                    raise OSError("Zeitüberschreitung beim Monitorzugriff")
                response = self.process.stdout.readline()
                if not response:
                    raise OSError("DDC-Dienst wurde beendet")
                status, result = json.loads(response)
            except (OSError, ValueError):
                self.process.terminate()
                self.process.wait()
                raise
            if status != "ok":
                raise OSError(result)
            return result

    def read(self, bus):
        return self.request("read", bus)

    def write(self, bus, value):
        self.request("write", bus, value)

    def redetect(self):
        self.request("redetect")


_library = None
_lock = threading.Lock()


def library():
    global _library
    with _lock:
        if _library is None:
            _library = Proxy()
        return _library


def read(bus):
    return library().read(bus)


def write(bus, value):
    library().write(bus, value)


def redetect_if_loaded():
    with _lock:
        if _library is not None:
            _library.redetect()


def serve():
    # libddcutil writes diagnostics using C stdout. Keep the protocol on its
    # original pipe and route diagnostics into the service journal instead.
    protocol = os.fdopen(os.dup(sys.stdout.fileno()), "w", buffering=1)
    os.dup2(sys.stderr.fileno(), sys.stdout.fileno())
    api = Library()
    for line in sys.stdin:
        try:
            operation, args = json.loads(line)
            if operation not in ("read", "write", "redetect"):
                raise ValueError("Ungültiger Geräteaufruf")
            response = ["ok", getattr(api, operation)(*args)]
        except (OSError, ValueError) as exc:
            response = ["error", str(exc)]
        protocol.write(json.dumps(response) + "\n")


if __name__ == "__main__":
    serve()
