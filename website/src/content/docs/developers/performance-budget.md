---
title: Performance Budget
description: The idle baseline of an OmniWM session, the counters that track it, and how a performance change reports its numbers.
sidebar:
  order: 5
---

Every performance change reports its numbers against this table. The baseline is one discovery sample of a running OmniWM (v0.8.0 build 89, up 1 h 47 min, one display, workspace bar and OmniShell on). It is a starting point, not a limit: re-measure on the build you compare.

## Idle baseline

| Measure | Baseline | Budget direction |
| --- | --- | --- |
| CPU of one core while idle | 8 to 11 percent | Lower |
| Idle wakeups | 0 | Stay at 0 |
| Memory footprint | 96 MB | Do not grow |
| Log lines in 10 minutes | 11,637 | Lower |
| `SurfaceReconciler.scheduleReconcile` samples (of 8,218 in 10 s) | 774 | Lower |
| `WorkspaceBarManager.apply` samples | 483 | Lower |
| `WorkspaceBarInstance.measuredLength` samples | 396 | Lower |
| `axTitleChangedCallback` samples | 553 | Lower |
| `EventIntake` main-run-loop drain samples | 117 | Lower |

## Measure a build

Run these against the OmniWM process of the build you test. Leave the machine idle and do not touch the display for the 10 s of the sample.

```bash
PID=$(pgrep -x OmniWM)
/usr/bin/sample "$PID" 10 1 -file /tmp/omniwm-idle.sample.txt
for i in 1 2 3 4 5 6 7 8 9 10; do ps -o %cpu= -p "$PID"; sleep 1; done
log show --last 10m --predicate 'process == "OmniWM"' | wc -l
```

The hot stacks in the table are the sample counts of the named frames in the `sample` report.

## Counters

The runtime diagnostics report has a section `Surface Reconcile Passes`. Start and stop a recording under Settings, Diagnostics, Record a Problem, and the saved recording holds the report:

```text
borderOnly=<n> bordersAndBars=<n> fullScene=<n> total=<n>
```

The three numbers count reconcile passes by scope since launch. Save two reports one minute apart and subtract. A title change on a window with no tab rail, native fullscreen placeholder or event subscriber must raise `bordersAndBars` and leave `fullScene` where it was. The narrow pass also redraws the bars and the island. A window whose app has a title rule, an unresolved bundle id or a picture-in-picture title requirement still raises `fullScene`, because the rule engine must evaluate the new title.

`Scripts/interaction-baseline` times focus, raise and workspace-switch interactions. Its README describes the run and the comparison of two runs.

## What a performance change reports

- The rows of the table that the change touches, before and after, from the commands above.
- The counter difference over one minute of the same workload.
- Only numbers that a command measured. A claim with no measurement stays out of the change description.
