#!/usr/bin/python3
"""A tiny ibus engine for the GTK checks. It needs no installed IME.

Letters a to z make a pre-edit (the letters in capitals). Space commits the
text 日本. Return commits the plain letters. Backspace removes a letter.
Escape cancels. Other keys go on to the application.

Usage: ibus_engine.py [ready-file]   (the file is made when the engine is active)
"""
import os
import sys

import gi

gi.require_version("IBus", "1.0")
from gi.repository import GLib, GObject, IBus  # noqa: E402

NAME = "fabrum-test"
LOG = os.environ.get("FABRUM_IBUS_LOG")


class Engine(IBus.Engine):
    __gtype_name__ = "EngineFabrumTest"

    def __init__(self):
        super().__init__()
        self.letters = ""

    def show(self):
        text = IBus.Text.new_from_string(self.letters.upper())
        self.update_preedit_text(text, len(self.letters), bool(self.letters))

    def finish(self, committed):
        self.letters = ""
        self.hide_preedit_text()
        if committed:
            self.commit_text(IBus.Text.new_from_string(committed))
        return False

    def do_process_key_event(self, keyval, keycode, state):
        if LOG:
            print("key", hex(keyval), hex(state), flush=True)
        if state & (IBus.ModifierType.RELEASE_MASK | IBus.ModifierType.CONTROL_MASK | IBus.ModifierType.MOD1_MASK):
            return False
        if ord("a") <= keyval <= ord("z"):
            self.letters += chr(keyval)
            self.show()
            return True
        if not self.letters:
            return False
        # the reply to the key comes first; the commit follows from the main loop
        if keyval == IBus.KEY_space:
            GLib.idle_add(self.finish, "日本")
        elif keyval in (IBus.KEY_Return, IBus.KEY_KP_Enter):
            GLib.idle_add(self.finish, self.letters)
        elif keyval == IBus.KEY_Escape:
            GLib.idle_add(self.finish, "")
        elif keyval == IBus.KEY_BackSpace:
            self.letters = self.letters[:-1]
            self.show()
        else:
            return False
        return True

    def do_focus_out(self):
        self.letters = ""
        self.hide_preedit_text()

    def do_reset(self):
        self.letters = ""
        self.hide_preedit_text()


def main():
    ready = sys.argv[1] if len(sys.argv) > 1 else None
    IBus.init()
    bus = IBus.Bus()
    loop = GLib.MainLoop()
    bus.connect("disconnected", lambda *_: loop.quit())
    factory = IBus.Factory.new(bus.get_connection())
    factory.add_engine(NAME, GObject.type_from_name("EngineFabrumTest"))
    component = IBus.Component.new("org.fabrum.Test", "Fabrum test engine", "1", "MIT", "fabrum", "", "", "fabrum")
    component.add_engine(IBus.EngineDesc.new(NAME, "Fabrum test", "A test engine", "en", "MIT", "fabrum", "", "us"))
    bus.register_component(component)

    def active(bus_, result):
        bus_.set_global_engine_async_finish(result)
        if ready:
            open(ready, "w").write("ready\n")

    bus.set_global_engine_async(NAME, 5000, None, active)
    loop.run()


main()
