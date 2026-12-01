# Work items

The design is in [../roadmap.md](../roadmap.md). Each item has its own file.

Status values: Planned, In progress, Review, Merged, Blocked.

| Item | Title | Depends on | Status |
|---|---|---|---|
| [FW-001](FW-001-ci-linux-container.md) | CI and a Linux container | none | Merged |
| [FW-002](FW-002-layout-breadth-bench.md) | Layout breadth without a hard limit, and a benchmark | none | Merged |
| [FW-003](FW-003-web-core.md) | Web platform core | none | Merged |
| [FW-004](FW-004-rich-text-layout.md) | Rich text layout | none | Merged |
| [FW-005](FW-005-web-dom-controls.md) | Web DOM controls | FW-003 | Merged |
| [FW-006](FW-006-web-services-pwa.md) | Web services, PWA and browser tests | FW-003 | Merged |
| [FW-007](FW-007-virtual-list.md) | Virtual list | FW-002 | Merged |
| [FW-008](FW-008-gtk-linux-validation.md) | GTK 4 validated on Linux | FW-001 | Merged |
| [FW-009](FW-009-text-selection.md) | Selection and copy across text | FW-004, FW-007 | Merged |
| [FW-010](FW-010-grid-content.md) | Grid content for terminals | FW-003 | Merged |
| [FW-011](FW-011-win32-parity.md) | Win32 beyond initial | FW-001 | Merged |
| [FW-012](FW-012-web-rich-text.md) | Rich text and selection on the web | FW-004, FW-005 | Merged |
| [FW-013](FW-013-touch-text-entry.md) | Inline text entry on touch devices | FW-005, FW-006 | Merged |
| [FW-014](FW-014-a11y-core-web-appkit.md) | Accessibility of drawn content: core, web and AppKit | FW-004, FW-005 | Merged |
| [FW-015](FW-015-web-tasks-interop.md) | Web tasks and app JS imports | FW-003 | Merged |
| [FW-016](FW-016-a11y-gtk-win32.md) | Accessibility of drawn content: GTK and Win32 | FW-014, FW-008, FW-011 | Merged |
| [FW-017](FW-017-release-0-1.md) | Release 0.1 | all other items | Blocked: no tag for now (user) |
| [FW-018](FW-018-rich-text-cache.md) | Rich text layout cache | FW-004, FW-007 | Merged |
| [FW-019](FW-019-host-timed-frames.md) | Timed frames on AppKit and GTK | none | Merged |
| [FW-020](FW-020-windows-ci-tests.md) | Windows desktop tests in CI | FW-011 | Merged |
| [FW-021](FW-021-appkit-drawn-text-input.md) | Keys and IME for drawn content on AppKit | none | Merged |
| [FW-022](FW-022-stream-imports.md) | Stream imports | FW-015 | Merged |
| [FW-023](FW-023-web-inline-text-default.md) | Inline text by default and safe area in the web examples | FW-013 | Merged |
| [FW-024](FW-024-web-tests-linux.md) | Web tests green on Linux CI | FW-006, FW-012, FW-013, FW-023 | Merged |
| [FW-025](FW-025-win32-radio-regression.md) | Win32 radio test fails on trunk | FW-016, FW-022, FW-023 | In progress |
