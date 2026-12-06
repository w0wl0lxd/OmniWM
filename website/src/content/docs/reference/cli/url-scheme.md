---
title: URL Scheme
description: Run OmniWM commands from Shortcuts, Raycast, Karabiner, or a link with omniwm:// URLs.
sidebar:
  order: 8
---

OmniWM registers the `omniwm://` URL scheme. A URL runs one command through the same validation as `omniwmctl command`. The scheme works only while the `ipcEnabled` setting is on (off by default).

```sh
open -g 'omniwm://command/focus-workspace?name=2'
open -g 'omniwm://command/switch-workspace/3'
open -g 'omniwm://command/focus/left'
```

## Grammar

```text
omniwm://command/<word>[/<word>...][?<key>=<value>...]
```

- The path words and the query values, in order, form the same word list that `omniwmctl command` takes. `omniwm://command/switch-workspace/3` and `omniwm://command/switch-workspace?id=3` both run `switch-workspace 3`.
- Query keys are labels only. OmniWM reads the values in the order that they appear.
- `focus-workspace?name=<name>` is the one special form. It focuses a workspace by raw workspace ID or by an unambiguous display name, like `omniwmctl workspace focus-name`.
- A URL is at most 64 KiB. A command has at most 16 words of 256 bytes each, and no control characters.

## What a URL cannot do

- **Queries.** A URL has no reply channel, so `omniwm://query/...` is refused. Use `omniwmctl query`.
- **Anything but navigation.** Any web page can open an `omniwm://` link, and a URL skips the socket checks (socket mode, peer UID, token). So a URL runs only focus, the `switch-workspace` commands, monitor focus, the command palette, the window switcher, Menu Anywhere, and the floating-window raise and focus toggles. `close-focused-window`, the `move-to-workspace` and `move-to-monitor` commands, window state, fullscreen, media, keyboard mode, `app-open` and `app-new-window` are refused. Use the socket for them.
- **Start-up and IPC off.** A URL that arrives before OmniWM finishes start-up, or while `ipcEnabled` is off, is dropped with the alert sound. OmniWM does not retry it.
- **Forks.** A fork build with another bundle ID claims the same scheme as an upstream install on the same Mac. Run one of them.

## Errors

A refused URL or a failed command writes one `ipc` line to the unified log and plays the system alert sound. It changes no state. A command that has no effect, such as a switch to the workspace that is already active, is not an error.

```sh
log show --last 5m --predicate 'process == "OmniWM" && category == "ipc"' | rg 'omniwm://'
```
