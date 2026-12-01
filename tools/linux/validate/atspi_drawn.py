#!/usr/bin/python3 -I
"""Reads the drawn nodes of the accessibility fixture through AT-SPI.

Usage: atspi_drawn.py <window title> <dump file> <command> [argument ...]

The commands:

  tree             Dumps the tree with the interfaces of each node, then
                   checks the roles, names, interfaces, text, rows and
                   states of the drawn nodes. Prints one line for each
                   failed check.
  do ROLE:NAME ACTION
                   Calls the action named ACTION (`press`, `focus`, ...) of
                   the node, as `doAction` does. ACTION is the name that
                   AT-SPI gives, without the `fabrum.` prefix.
  state ROLE:NAME STATE
                   Succeeds if the node has the AT-SPI state, for example
                   `focused`.
  active           Succeeds if the window has the `active` state. GTK reports a
                   focused node only in an active window.
  value ROLE:NAME  Prints the current value of a node with the Value interface.
  setvalue ROLE:NAME NUMBER
                   Sets the value of the node.

The exit status is 0 when every check passed.
"""
import sys
import time

import pyatspi


def find_window(title, seconds=20):
    deadline = time.time() + seconds
    while time.time() < deadline:
        desktop = pyatspi.Registry.getDesktop(0)
        for app in desktop:
            if app is None:
                continue
            for window in app:
                if window is not None and window.name == title:
                    return window
        time.sleep(0.3)
    return None


def interfaces(node):
    names = []
    for name in ("Action", "Component", "Text", "Value", "Selection", "EditableText"):
        try:
            getattr(node, "query" + name)()
            names.append(name)
        except Exception:
            pass
    return names


def children(node):
    out = []
    try:
        count = node.childCount
    except Exception:
        return out
    for index in range(count):
        try:
            child = node.getChildAtIndex(index)
        except Exception:
            continue
        if child is not None:
            out.append(child)
    return out


def walk(node, depth, lines, nodes):
    try:
        role = node.getRoleName()
        name = node.name or ""
    except Exception:  # a node can vanish while we read it
        return
    lines.append("%s%s \"%s\" [%s]" % ("  " * depth, role, name, ",".join(interfaces(node))))
    nodes.append((role, name, node))
    for child in children(node):
        walk(child, depth + 1, lines, nodes)


def collect(window, wait_for=None, seconds=15):
    """Walks the tree. The first query turns the tree on, so it is read again
    until `wait_for` (a ROLE:NAME) is in it."""
    deadline = time.time() + seconds
    while True:
        lines, nodes = [], []
        walk(window, 0, lines, nodes)
        if wait_for is None or find(nodes, wait_for) is not None or time.time() > deadline:
            return lines, nodes
        time.sleep(0.5)


def find(nodes, spec):
    role, _, name = spec.partition(":")
    for r, n, node in nodes:
        if r == role and (not name or n == name):
            return node
    return None


def action_index(node, wanted):
    actions = node.queryAction()
    for i in range(actions.nActions):
        name = actions.getName(i)
        if name == wanted or name.endswith("." + wanted):
            return actions, i
    return None, None


def tree(window, dump):
    lines, nodes = collect(window, "push button:Press")
    with open(dump, "w") as handle:
        handle.write("\n".join(lines) + "\n")
    failed = []

    def need(ok, what):
        if not ok:
            failed.append(what)

    button = find(nodes, "push button:Press")
    need(button is not None, "no push button 'Press'")
    if button is not None:
        need("Action" in interfaces(button), "the drawn button has no Action interface")
        need("Component" in interfaces(button), "the drawn button has no Component interface")
        actions, index = action_index(button, "press")
        need(index is not None, "the drawn button has no 'press' action")
        state = button.getState()
        need(state.contains(pyatspi.STATE_FOCUSABLE), "the drawn button is not focusable")
        need(state.contains(pyatspi.STATE_SHOWING), "the drawn button is not showing")
        extents = button.queryComponent().getExtents(pyatspi.DESKTOP_COORDS if False else pyatspi.WINDOW_COORDS)
        need(extents.width > 10 and extents.height > 10, "the drawn button has no size: %r" % (extents,))
    need(find(nodes, "check box:I agree") is not None, "no check box 'I agree'")
    box = find(nodes, "check box:I agree")
    if box is not None:
        need("Action" in interfaces(box), "the check box has no Action interface")
    slider = find(nodes, "slider:Volume")
    need(slider is not None, "no slider 'Volume'")
    if slider is not None:
        need("Value" in interfaces(slider), "the slider has no Value interface")
        if "Value" in interfaces(slider):
            value = slider.queryValue()
            need(abs(value.currentValue - 0.5) < 0.01, "the slider value is %r" % value.currentValue)
    need(find(nodes, "heading:Accessibility") is not None, "no heading 'Accessibility'")
    # the rich text paragraph: a text node that says the whole text
    paragraph = None
    for role, name, node in nodes:
        if "Read the docs now" in name or ("Text" in interfaces(node) and "Read" in name and "docs" in name):
            paragraph = node
            break
    need(paragraph is not None, "no text node with 'Read the docs now'")
    if paragraph is not None:
        need("Text" in interfaces(paragraph), "the paragraph has no Text interface")
        if "Text" in interfaces(paragraph):
            text = paragraph.queryText()
            need(text.getText(0, -1) == "Read the docs now", "the paragraph text is %r" % text.getText(0, -1))
            need(text.characterCount == len("Read the docs now"), "the character count is %d" % text.characterCount)
    need(find(nodes, "link:the docs") is not None, "no link 'the docs'")
    # the list and its rows
    names = find(nodes, "list:Names")
    need(names is not None, "no list 'Names'")
    if names is not None:
        rows = [c for c in children(names) if c.getRoleName() == "list item"]
        need(len(rows) > 3, "the list has %d rows" % len(rows))
        need(names.description == "200 items", "the list description is %r" % names.description)
        if rows:
            need(rows[0].description == "1 of 200", "the first row description is %r" % rows[0].description)
    # a native control stays in the tree beside the drawn nodes
    need(find(nodes, "text:") is not None or any(r in ("text", "entry") for r, _, _ in nodes), "the native text field is missing")
    for what in failed:
        print("AT-SPI: FAIL: %s" % what)
    print("AT-SPI: %d nodes, %d checks failed" % (len(nodes), len(failed)))
    return 1 if failed else 0


def main():
    title, dump, command = sys.argv[1], sys.argv[2], sys.argv[3]
    window = find_window(title)
    if window is None:
        print("AT-SPI: no window named %r on the accessibility bus" % title)
        return 1
    if command == "tree":
        return tree(window, dump)
    if command == "active":
        return 0 if window.getState().contains(pyatspi.STATE_ACTIVE) else 1
    _, nodes = collect(window, sys.argv[4])
    node = find(nodes, sys.argv[4])
    if node is None:
        print("AT-SPI: no node %s" % sys.argv[4])
        return 1
    if command == "do":
        actions, index = action_index(node, sys.argv[5])
        if index is None:
            print("AT-SPI: no action %s" % sys.argv[5])
            return 1
        ok = actions.doAction(index)
        print("doAction %s -> %s" % (sys.argv[5], ok))
        return 0 if ok else 1
    if command == "state":
        want = getattr(pyatspi, "STATE_" + sys.argv[5].upper())
        has = node.getState().contains(want)
        print("%s %s: %s" % (sys.argv[4], sys.argv[5], has))
        return 0 if has else 1
    if command == "value":
        print("%.4f" % node.queryValue().currentValue)
        return 0
    if command == "setvalue":
        node.queryValue().currentValue = float(sys.argv[5])
        return 0
    print("AT-SPI: unknown command %s" % command)
    return 2


sys.exit(main())
