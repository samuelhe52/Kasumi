# 002.039 — Mermaid Gantt charts

A pair of overlapping recordings uses `dateFormat X` and `axisFormat %Ss` to
compare two runs on the same 15-second axis. Treating `X` as milliseconds
would collapse the labels to `00s`. Interpret `X` as Unix seconds and `x` as
milliseconds. Calendar dates and clock times use Gregorian UTC so opening or
exporting a document in another time zone cannot move a task. Clock-only
inputs share the Unix epoch date.

Resolve starts and finishes separately. `after` takes the latest referenced
finish, `until` the earliest start. A task with only a duration follows the
preceding task. The first task needs a start or a dependency. Missing IDs,
cycles and reversed ranges fall back to the source rather than inventing dates.
Duration-based work and dependent starts skip excluded days before other
tasks can reference them. A weekend inside a task extends the bar. At its
end the weekend leaves a gap before the next task. Explicit end dates and
explicitly dated zero-duration milestones stay fixed.

Section rows share one time scale. A separate label column keeps short bars
and milestones readable without covering the next task. The reader and PDF
use the same selectable vector scene as [other diagrams](027-diagram-interactions.md).

## Limits

The supported [Gantt syntax](https://mermaid.js.org/syntax/gantt.html) includes
common year, month, day and 24-hour clock fields, durations from milliseconds
to years (whole months and years), explicit ticks, `excludes`, `weekend`,
`inclusiveEndDates`, and the `done`, `active`, `crit` and `milestone` tags.
This is a static schedule: no live today line, vertical markers, compact mode,
click actions or custom CSS. Input time zones and the full Day.js and D3
format languages are outside this subset. Limit a chart to 256 tasks, 512
ticks and 65,536 day steps when applying exclusions.
