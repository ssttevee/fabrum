# Development

This page tells how to build and test fabrum. It covers the local test
commands, the Linux container and the CI jobs.

You need Zig 0.17.0. The `platform` build option picks the host. On macOS it
is AppKit, on Linux it is GTK 4 and on Windows it is Win32.

## Run the tests

| Command | What it does | Needs a desktop |
|---|---|---|
| `zig build test` | Unit tests, compile-error tests and example builds | no |
| `zig build test-windows` | Native multi-window tests | yes |
| `zig build test-overlays` | Native overlay tests | yes |
| `zig build test-win32-palette` | Win32 color policy | no |
| `zig build test-win32-fonts` | GDI font lifetime (Windows only) | no |
| `zig build check-win32-policies` | Win32 policy types compile | no |
| `zig build build-win32-<name>` | Compile one Win32 regression test | no |
| `zig build test-win32-<name>` | Run one Win32 regression test | yes |
| `zig build test -Dcoverage` | Unit tests under `kcov` | no |

Use `zig build -h` to list all steps. A "requires a desktop" step opens real
windows. Do not run it over SSH or in a locked session.

## The Linux container

The container lets you run the GTK platform on Linux from macOS. The image
`fabrum-linux-dev` has these parts:

- Ubuntu 24.04 with GTK 4 development packages and `pkg-config`
- Xvfb, `xdotool` and `xwd` for X11
- Weston with the headless back end for Wayland (no input device)
- sway (the headless wlroots back end), `wtype` and `grim` for Wayland with
  real input
- `ibus`, `at-spi2-core` and `python3-pyatspi` for input method and
  accessibility checks
- Zig 0.17.0, with the SHA-256 of the tarball checked

The image builds on `aarch64` and `x86_64`. It downloads the Zig tarball for
the CPU of the image. Docker must be installed and running.

Run a command in the container with `tools/linux/run.sh`:

```sh
tools/linux/run.sh zig build test
tools/linux/run.sh zig build test -Dplatform=gtk
tools/linux/run.sh --xvfb zig build test-windows
tools/linux/run.sh --weston zig build test-overlays
tools/linux/run.sh                # an interactive shell
```

The script builds the image when it is missing. Use `--build` to rebuild it.
The options are:

| Option | Effect |
|---|---|
| `--xvfb` | Start Xvfb on `:99`. Set `DISPLAY` and `GDK_BACKEND=x11`. |
| `--weston` | Start a headless Weston. Set `WAYLAND_DISPLAY` and `GDK_BACKEND=wayland`. |
| `--build` | Build the image first. |
| `--no-prefix` | Do not move `zig build` install output (see below). |

The script mounts the repository at `/work`. It runs the container as your
user, so the files keep your owner. Each run starts a private D-Bus session
bus, and stops the display server when the command ends. The exit status of
your command is the exit status of the script. `GSK_RENDERER=cairo` and
`LIBGL_ALWAYS_SOFTWARE=1` are set, so no GPU is needed.

The container keeps its Zig caches in `.tools/linux-cache/`. They stay apart
from the `.zig-cache` of the macOS build. For `zig build`, the script adds
`--prefix /work/.tools/linux-cache/out`, so the Linux install does not
replace `zig-out`. The `.tools/` directory is ignored by git.

### Check the GTK platform on Linux

`tools/linux/validate.sh` runs one set of checks on X11, on Wayland in sway
and on Wayland in Weston, at scale 1 and 2. It checks real input, an ibus
pre-edit, HiDPI and AT-SPI. The script builds the fixture program, runs each
combination in the container, and prints one table. It exits 0 when no check
fails. A check that cannot run (Weston has no input device) is `SKIP`.

```sh
tools/linux/validate.sh                       # all backends, both scales
tools/linux/validate.sh --backend x11 --scale 2
tools/linux/validate.sh --no-build            # use the fixture that exists
```

Snapshots, screen captures, logs and `results.tsv` go to
`.tools/validate/<backend>-x<scale>/`. The results and the method are in
[platforms.md](platforms.md#gtk-4-on-linux-what-is-checked). Use `--local` to
run on a Linux host that has the tools of the image.

### `failed command` in the test output

`zig build test` can print a line that starts with `failed command:` and
exits 0. The line is not a failure. The Zig build runner prints the command of
a run step when the step writes to standard error. Some unit tests write
`[default] (warn)` lines on purpose (a frame over its budget in a debug
build, a `ui.open` with a missing key), so the runner prints the command
after them. A compile error prints the same line.

Set `FABRUM_LINUX_IMAGE` to use another image name. The container tests can
run on the other CPU if you build with `docker build --platform linux/amd64`.
Emulation is slow.

## Continuous integration

The workflow is `.github/workflows/ci.yml`. It runs on each push and pull
request. Each job installs Zig 0.17.0 from the official tarball and checks the
SHA-256. The jobs cache the compiler, and the Zig build cache.

| Job | Runner | Steps |
|---|---|---|
| `linux` | `ubuntu-24.04` | `zig build`, `zig build test`, then `test-windows` and `test-overlays` with GTK under Xvfb |
| `linux-input` | `ubuntu-24.04` | `tools/linux/validate.sh --local --backend x11`: real input, ibus, HiDPI and AT-SPI under Xvfb |
| `macos` | `macos-latest` | `zig build`, `zig build test` |
| `windows` | `windows-latest` | `zig build`, `zig build test`, the Win32 checks without a desktop, and compile of all `build-win32-*` tests |
| `windows-desktop` | `windows-latest` | `test-windows`, `test-overlays` and the `test-win32-*` tests that need a desktop |

The `linux-input` and `windows-desktop` jobs have `continue-on-error`, so a failure does not fail
the run. Hosted Windows runners have a desktop session, but focus and timing
tests can be flaky there. When a step passes on many runs, move it into the
`windows` job.

To check the workflow before you push, run `actionlint` on it.
