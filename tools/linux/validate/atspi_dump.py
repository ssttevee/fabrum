#!/usr/bin/python3 -I
"""Dumps the AT-SPI tree of the fixture window and checks roles and names.

Usage: atspi_dump.py <window title> <dump file> [expectation ...]
An expectation is ROLE:NAME, for example `push button:Press me`. An empty
NAME only needs the role. The dump lists every node as `role "name"`, indented
by depth. The exit status is 0 when every expectation is met.
"""
import sys
import time

import pyatspi


def find_window(title, seconds=15):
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


def walk(node, depth, lines, nodes):
    try:
        role = node.getRoleName()
        name = node.name or ""
    except Exception:  # a node can vanish while we read it
        return
    lines.append("%s%s \"%s\"" % ("  " * depth, role, name))
    nodes.append((role, name))
    for index in range(node.childCount):
        try:
            child = node.getChildAtIndex(index)
        except Exception:
            continue
        if child is not None:
            walk(child, depth + 1, lines, nodes)


def main():
    title, dump = sys.argv[1], sys.argv[2]
    window = find_window(title)
    if window is None:
        print("AT-SPI: no window named %r on the accessibility bus" % title)
        return 1
    lines, nodes = [], []
    walk(window, 0, lines, nodes)
    with open(dump, "w") as handle:
        handle.write("\n".join(lines) + "\n")
    failed = 0
    for expectation in sys.argv[3:]:
        role, _, name = expectation.partition(":")
        if not any(r == role and (not name or n == name) for r, n in nodes):
            print("AT-SPI: missing %s" % expectation)
            failed += 1
    print("AT-SPI: %d nodes, %d of %d expectations failed" % (len(nodes), failed, len(sys.argv) - 3))
    return 1 if failed else 0


sys.exit(main())
