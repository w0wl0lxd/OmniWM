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
- **Shell app commands.** `app-open` and `app-new-window` are refused, because any web page can open an `omniwm://` link. Use the socket for them.

## Errors

A refused URL or a failed command writes one `ipc` line to the unified log and plays the system alert sound. It changes no state. A command that has no effect, such as a switch to the workspace that is already active, is not an error.

```sh
log show --last 5m --predicate 'process == "OmniWM" && category == "ipc"' | rg 'omniwm://'
```
