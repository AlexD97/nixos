"""Wayland brightness popup with one responsive slider per display."""

from concurrent.futures import ThreadPoolExecutor
import json
import subprocess
import sys
import time

import gi

gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
gi.require_version("GtkLayerShell", "0.1")
from gi.repository import Gdk, Gio, GLib, Gtk, GtkLayerShell

from backend import LatestValueWriter, backlights, external_displays


CSS = b"""
window { background: transparent; border: none; box-shadow: none; }
.brightness-panel { background: #21262e; color: #d6dce5; border: 1px solid #485263;
                    border-radius: 12px; font-family: sans-serif; font-size: 13px; }
.title { font-size: 17px; font-weight: bold; }
.device-name { font-weight: bold; }
.muted { color: #a0aab8; font-size: 11px; }
.error { color: #eeb3b5; }
.pending { color: #74bee9; }
button { background: transparent; color: #d6dce5; border: none;
         box-shadow: none; padding: 4px 8px; }
button:hover { background: #353e4a; }
spinbutton { background: #171b20; color: #d6dce5; border: 1px solid #485263;
             border-radius: 5px; }
spinbutton entry { padding: 4px; background: transparent; color: #d6dce5; }
spinbutton button { padding: 3px; }
scale { padding: 12px 0; }
scale trough { min-height: 5px; background: #485263; border-radius: 3px; }
scale highlight { background: #74bee9; border-radius: 3px; }
scale slider { min-width: 14px; min-height: 14px; background: #d6dce5;
               border: none; border-radius: 7px; box-shadow: none; }
"""


def label(text, css=None):
    widget = Gtk.Label(label=text, xalign=0)
    if css:
        widget.get_style_context().add_class(css)
    return widget


def layer_window(app, namespace, keyboard_mode):
    """Create a transparent layer without reserving desktop space."""
    window = Gtk.ApplicationWindow(application=app, title="Bildschirmhelligkeit")
    window.set_decorated(False)
    visual = window.get_screen().get_rgba_visual()
    if visual:
        window.set_visual(visual)
    GtkLayerShell.init_for_window(window)
    GtkLayerShell.set_namespace(window, namespace)
    GtkLayerShell.set_layer(window, GtkLayerShell.Layer.OVERLAY)
    for edge in (GtkLayerShell.Edge.TOP, GtkLayerShell.Edge.RIGHT,
                 GtkLayerShell.Edge.BOTTOM, GtkLayerShell.Edge.LEFT):
        GtkLayerShell.set_anchor(window, edge, True)
    GtkLayerShell.set_keyboard_mode(window, keyboard_mode)
    GtkLayerShell.set_exclusive_zone(window, 0)
    return window


class DisplayRow(Gtk.Box):
    def __init__(self, app, device):
        super().__init__(orientation=Gtk.Orientation.VERTICAL, spacing=2)
        self.app, self.device = app, device
        self.generation = 0
        self.confirmed = None
        self.requested = None
        self.reading = False
        self.changed_at = 0
        top = Gtk.Box(spacing=12)
        top.pack_start(label(device.name, "device-name"), True, True, 0)
        minimum = 5 if device.kind == "backlight" else 0
        self.value = Gtk.SpinButton.new_with_range(minimum, 100, 1)
        self.value.set_increments(1, 1)
        self.value.set_digits(0)
        self.value.set_numeric(True)
        self.value.set_snap_to_ticks(True)
        self.value.set_width_chars(3)
        self.value.set_max_width_chars(3)
        self.value.set_alignment(1)
        self.value.set_sensitive(False)
        self.value.set_tooltip_text("Helligkeit in Prozent · Zahl eingeben und Enter drücken")
        top.pack_end(label("%"), False, False, 0)
        top.pack_end(self.value, False, False, 0)
        self.pack_start(top, False, False, 0)
        self.scale = Gtk.Scale.new_with_range(Gtk.Orientation.HORIZONTAL,
                                             minimum, 100, 1)
        # Gtk's default page increment is ten times the step increment.
        self.scale.set_increments(1, 1)
        self.scale.set_round_digits(0)
        self.scale.set_draw_value(False)
        self.scale.set_sensitive(False)
        self.handler = self.scale.connect("value-changed", self.changed)
        self.value_handler = self.value.connect("value-changed", self.number_changed)
        self.value.connect("activate", lambda spin: spin.update())
        self.pack_start(self.scale, False, False, 0)
        self.status = label("Wird geladen …", "muted")
        self.pack_start(self.status, False, False, 0)
        self.writer = LatestValueWriter(
            device, lambda *args: GLib.idle_add(self.written, *args))
        self.refresh()

    def refresh(self):
        if (self.reading or self.value.has_focus() or not self.writer.idle()
                or time.monotonic() - self.changed_at < 2):
            return
        self.reading = True
        generation = self.generation

        def read():
            try:
                value, error = self.device.read(), None
            except (OSError, ValueError, subprocess.SubprocessError) as exc:
                value, error = None, str(exc)
            GLib.idle_add(self.read_done, generation, value, error)

        self.app.pool.submit(read)

    def read_done(self, generation, value, error):
        self.reading = False
        if generation != self.generation:
            return GLib.SOURCE_REMOVE
        if error:
            print(f"{self.device.name}: {error}", file=sys.stderr, flush=True)
            self.status.set_text("Nicht erreichbar · Aktualisieren zum erneuten Versuch")
            self.status.set_tooltip_text(error)
            return GLib.SOURCE_REMOVE
        self.confirmed = value
        self.requested = value
        if self.value.has_focus():
            return GLib.SOURCE_REMOVE
        self.set_controls(value)
        self.scale.set_sensitive(True)
        self.value.set_sensitive(True)
        self.status.set_text("")
        return GLib.SOURCE_REMOVE

    def changed(self, scale):
        self.apply_value(round(scale.get_value()))

    def number_changed(self, spin):
        self.apply_value(spin.get_value_as_int())

    def set_controls(self, value):
        self.scale.handler_block(self.handler)
        self.value.handler_block(self.value_handler)
        self.scale.set_value(value)
        self.value.set_value(value)
        self.value.handler_unblock(self.value_handler)
        self.scale.handler_unblock(self.handler)

    def apply_value(self, value):
        self.set_controls(value)
        if value == self.requested:
            return
        self.requested = value
        self.generation += 1
        self.changed_at = time.monotonic()
        self.value.get_style_context().add_class("pending")
        self.status.set_text("Wird eingestellt …")
        self.writer.submit(value, self.generation)

    def written(self, value, generation, error):
        if not error:
            self.confirmed = value
        if generation != self.generation:
            return GLib.SOURCE_REMOVE
        self.value.get_style_context().remove_class("pending")
        self.status.set_text("Einstellung fehlgeschlagen · erneut versuchen" if error else "")
        self.status.set_tooltip_text(error)
        if error and self.confirmed is not None:
            self.requested = self.confirmed
            self.set_controls(self.confirmed)
        return GLib.SOURCE_REMOVE


class BrightnessApp(Gtk.Application):
    def __init__(self):
        super().__init__(application_id="org.local.WaybarBrightness",
                         flags=Gio.ApplicationFlags.FLAGS_NONE)
        self.pool = ThreadPoolExecutor(max_workers=6)
        self.rows = {}
        self.discovering = False
        self.dismiss_windows = []

    def do_startup(self):
        Gtk.Application.do_startup(self)
        self.hold()  # Keep discovery results and device workers between clicks.
        provider = Gtk.CssProvider()
        provider.load_from_data(CSS)
        Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), provider,
                                                Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
        self.window = layer_window(self, "waybar-brightness",
                                   GtkLayerShell.KeyboardMode.EXCLUSIVE)
        self.window.connect("delete-event", self.hide)
        self.window.connect("key-press-event", self.keypress)
        overlay = Gtk.Overlay()
        self.window.add(overlay)
        overlay.add(self.outside_area())
        panel = Gtk.EventBox()
        panel.get_style_context().add_class("brightness-panel")
        panel.set_halign(Gtk.Align.END)
        panel.set_valign(Gtk.Align.START)
        panel.set_margin_top(30)
        panel.set_margin_end(10)
        panel.set_size_request(360, -1)
        overlay.add_overlay(panel)
        content = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=14)
        content.set_border_width(18)
        panel.add(content)
        top = Gtk.Box(spacing=8)
        top.pack_start(label("Bildschirmhelligkeit", "title"), True, True, 0)
        close = Gtk.Button(label="×")
        close.set_tooltip_text("Schließen (Esc)")
        close.connect("clicked", self.hide)
        top.pack_end(close, False, False, 0)
        content.pack_start(top, False, False, 0)
        self.list = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=14)
        content.pack_start(self.list, False, False, 0)
        self.discovery_label = label("Bildschirme werden gesucht …", "muted")
        content.pack_start(self.discovery_label, False, False, 0)
        refresh = Gtk.Button(label="Bildschirme aktualisieren")
        refresh.connect("clicked", lambda *_: self.discover())
        content.pack_start(refresh, False, False, 0)
        for device in backlights():
            self.add_device(device)
        self.discover()
        GLib.timeout_add_seconds(5, self.poll)

    def do_activate(self):
        if self.window.get_visible():
            self.hide()
            return
        monitor = self.place_on_focused_output()
        # Dismiss on other monitors too. These transparent input surfaces
        # exist only while the popup is visible and never reserve bar space.
        for window in self.dismiss_windows:
            window.destroy()
        self.dismiss_windows = []
        display = Gdk.Display.get_default()
        for index in range(display.get_n_monitors()):
            other = display.get_monitor(index)
            if other != monitor:
                window = layer_window(self, "waybar-brightness-dismiss",
                                      GtkLayerShell.KeyboardMode.NONE)
                GtkLayerShell.set_monitor(window, other)
                window.add(self.outside_area())
                self.dismiss_windows.append(window)
                window.show_all()
        self.window.show_all()
        self.window.present()
        self.poll()

    def place_on_focused_output(self):
        display = Gdk.Display.get_default()
        chosen = display.get_primary_monitor() or display.get_monitor(0)
        try:
            output = json.loads(subprocess.check_output(
                ["niri", "msg", "--json", "focused-output"],
                timeout=0.25, stderr=subprocess.DEVNULL))
            logical = output["logical"]
            for index in range(display.get_n_monitors()):
                monitor = display.get_monitor(index)
                geometry = monitor.get_geometry()
                if (geometry.x, geometry.y) == (logical["x"], logical["y"]):
                    chosen = monitor
                    break
        except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError):
            pass
        GtkLayerShell.set_monitor(self.window, chosen)
        return chosen

    def outside_area(self):
        area = Gtk.EventBox()
        area.set_visible_window(False)
        area.set_hexpand(True)
        area.set_vexpand(True)
        area.connect("button-press-event", self.hide)
        return area

    def add_device(self, device):
        if device.key in self.rows and self.rows[device.key].device.name != device.name:
            old = self.rows.pop(device.key)
            old.writer.stop()
            self.list.remove(old)
        if device.key not in self.rows:
            row = DisplayRow(self, device)
            self.rows[device.key] = row
            self.list.pack_start(row, False, False, 0)
            if self.window.get_visible():
                row.show_all()

    def discover(self):
        if self.discovering:
            return
        self.discovering = True
        self.discovery_label.set_text("Bildschirme werden gesucht …")

        def work():
            try:
                devices, error = external_displays(), None
            except (OSError, ValueError, subprocess.SubprocessError) as exc:
                devices, error = [], str(exc)
            GLib.idle_add(self.discovered, devices, error)

        self.pool.submit(work)

    def discovered(self, devices, error):
        self.discovering = False
        if not error:
            keys = {d.key for d in devices}
            for key in list(self.rows):
                row = self.rows[key]
                if row.device.kind == "ddc" and key not in keys:
                    row.writer.stop()
                    self.list.remove(row)
                    del self.rows[key]
            for device in devices:
                self.add_device(device)
        self.discovery_label.set_text("Externe Bildschirme nicht erreichbar" if error else "")
        self.discovery_label.set_tooltip_text(error)
        # A failed device read may be transient after hotplug. Existing rows
        # stay in place and are retried without another discovery pass.
        for row in self.rows.values():
            row.refresh()
        return GLib.SOURCE_REMOVE

    def poll(self):
        if self.window.get_visible():
            for row in self.rows.values():
                row.refresh()
        return GLib.SOURCE_CONTINUE

    def hide(self, *_):
        self.window.hide()
        for window in self.dismiss_windows:
            window.hide()
        return True

    def keypress(self, _window, event):
        return self.hide() if event.keyval == Gdk.KEY_Escape else False

if __name__ == "__main__":
    raise SystemExit(BrightnessApp().run(sys.argv))
