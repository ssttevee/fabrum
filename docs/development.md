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
| `zig build web` | Build the web examples into `zig-out/web` (with the PWA files) | no |
| `zig build test-web-node` | Run the web modules in Node, on a fake page | no |
| `zig build test-web` | Run the web examples in Chromium, Firefox and WebKit | no (headless browsers) |
| `zig build test-web-desktop` | Test inline text entry on a desktop profile (mouse and keyboard, three engines) | no (headless browsers) |
| `zig build test-web-touch` | Test inline text entry with touch profiles (Pixel 7 in Chromium, iPhone 15 in WebKit) | no (headless browsers) |
| `zig build test-web-setup` | Install Playwright and its browsers into `.tools/web-test` | no |

Use `zig build -h` to list all steps. The manual checks that no test can do
(Safari.app, a real input method, real phones, screen readers, Windows) are in
the [release checklist](release-checklist.md). A "requires a desktop" step opens real
windows. Do not run it over SSH or in a locked session.

## The web tests

`zig build test-web-node` needs `node`. `zig build test-web` also needs
`npm`. The first `test-web` run downloads Playwright and the three browsers
(about 1 GB) into `.tools/web-test`, which git ignores. Later runs reuse them.
Use `FABRUM_WEB_ENGINES=chromium zig build test-web` to run one engine. On
Linux, run `node test/web/setup.mjs --with-deps` once to install the system
libraries of the browsers (it needs `sudo`). To change the Playwright version,
edit `test/web/package.json`, run `npm install --package-lock-only` in
`test/web`, and commit the lock file. The tests and the checks of each engine
are in [the web platform](platforms.md#tests).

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
- Node.js 22 and the system libraries of Playwright, for the web tests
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

### Run the web tests on Linux

The container has Node and the libraries of the three browsers. It does not
have the browsers. `tools/linux/run.sh` mounts `.tools/web-test-linux` over
`.tools/web-test` in the container, so the Linux browsers stay apart from the
ones of the host. Install them once, then run the tests:

```sh
tools/linux/run.sh node test/web/setup.mjs
tools/linux/run.sh zig build test-web
```

The container has the CPU of your host (arm64 on Apple silicon). The CI job
uses x86_64. The browsers differ a little between the two.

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
| `web` | `ubuntu-24.04` | `zig build web`, `test-web-node`, and `test-web` in Chromium, Firefox and WebKit (Playwright, with its system libraries) |
| `macos` | `macos-latest` | `zig build`, `zig build test` |
| `windows` | `windows-latest` | `zig build`, `zig build test`, the Win32 checks without a desktop, compile of all `build-win32-*` tests, and the desktop tests that are listed below |
| `windows-desktop` | `windows-latest` | `test-windows` (all native window tests), `test-win32-services` and `test-win32-a11y` |

The `linux-input` and `windows-desktop` jobs have `continue-on-error`, so a failure does not fail
the run. Hosted Windows runners have a desktop session, but focus and timing
tests can be flaky there. When a step passes on many runs, move it into the
`windows` job.

The workflow `.github/workflows/pages.yml` runs on each push to `trunk`. It builds
`zig build web -Doptimize=ReleaseSmall` and deploys `zig-out/web` to GitHub Pages
(see [the web platform](platforms.md#github-pages)).

### Windows desktop tests

The `windows` job runs these steps one by one, so each log is separate:

- `test-single-window`
- `test-win32-text`
- `test-win32-rendering`
- `test-win32-capture`
- `test-win32-scrolling`
- `test-win32-drawn-scroll`
- `test-overlays`
- `test-win32-theme`
- `test-win32-metrics`
- `test-win32-controls`
- `test-win32-widgets`

The `windows-desktop` job runs `test-windows` and `test-win32-services`. Both stay there until they pass on
three runs in a row.

The real COM file dialog case (`native_file_select` in `test-win32-services`) needs a real
desktop. The test skips it when the environment variable `CI` is set, and it prints the reason. Set
`FABRUM_WIN32_REAL_FILE_DIALOG` to run it on a runner. On failure, the test prints the received path and the expected path.

The rendering test injects device loss on purpose. The layer logs the expected canvas failures at debug
level. A failure that no test injected still logs at error level.

To check the workflows before you push, run `actionlint` on them.
