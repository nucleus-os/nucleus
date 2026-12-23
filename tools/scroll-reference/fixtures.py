#!/usr/bin/env python3
"""Turn recordings into the fixtures the scroll engine's tests read.

fixtures.py TOUCH_DIRECTORY MAC_DIRECTORY > ScrollRecordings.swift

The directories hold what record.sh and record-mac.sh wrote. Times become
milliseconds from the first event, and still frames are left out.
"""
import pathlib
import sys


def number(value):
    return f"{value:.2f}".rstrip("0").rstrip(".")


def moving(frames):
    """The frames around every change of offset."""
    kept = [
        i
        for i in range(len(frames))
        if any(
            frames[j][1] != frames[i][1]
            for j in range(max(0, i - 2), min(len(frames), i + 3))
        )
    ]
    return [frames[i] for i in kept]


def row(name, values):
    return name + " " + " ".join(":".join(number(v) for v in value) for value in values)


def recording(path, is_touch):
    setup, inputs, ends, frames = None, [], [], []
    for line in path.read_text().splitlines():
        kind, *rest = line.split(",")
        values = [float(v) for v in rest]
        if kind == "setup":
            setup = values
        elif kind == "touch":
            inputs.append((values[0], values[1], values[2]))
        elif kind == "event":
            inputs.append(tuple(values))
        elif kind == "end":
            ends.append((values[0], values[1], values[2] * 1000))
        elif kind == "frame":
            # A touch frame is compared at the time it is shown for.
            frames.append((values[1], values[2]) if is_touch else (values[0], values[2]))
    start = inputs[0][0]

    def relative(rows):
        return [((r[0] - start) * 1000, *r[1:]) for r in rows]

    rate = setup[3] if is_touch else 0
    lines = [
        row(path.stem, [(setup[0], setup[1], setup[2], rate * 1000)]),
        row("in", relative(inputs)),
        row("end", relative(ends)),
        row("at", moving(relative(frames))),
    ]
    return "\n".join(line.strip() for line in lines)


def main():
    print("// Written by tools/scroll-reference/fixtures.py from recordings of")
    print("// UIScrollView on iOS 27.0 and NSScrollView on macOS 27. Do not edit.")
    print("// swift-format-ignore-file")
    for name, directory, is_touch in (
        ("touch", sys.argv[1], True),
        ("trackpad", sys.argv[2], False),
    ):
        print(f'\nlet {name}Recordings = """')
        for path in sorted(pathlib.Path(directory).glob("*.csv")):
            print(recording(path, is_touch))
        print('"""')


main()
