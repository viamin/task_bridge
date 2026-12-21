# OmniFocus Date Tag Scheduling

- Issue: #107 (owner decisions recorded in the issue comments)
- Test contract: `spec/models/omnifocus/task_spec.rb`

An OmniFocus task can carry a date tag that TaskBridge resolves into a
scheduling window — a start (defer) date and a due date — for downstream
services. The vocabulary below is fixed by the owner decisions on #107; it
is not configurable, and tags outside it are not date tags.

## Supported tags

| Group          | Tags                                      | Resolved range                                                        |
| -------------- | ----------------------------------------- | --------------------------------------------------------------------- |
| Day            | `Today`, `Tomorrow`                       | the entire respective calendar day                                     |
| Week           | `This Week`, `Next Week`                  | Monday through Friday of the respective calendar week                  |
| Month          | `This Month`, `Next Month`                | first through last calendar day of the respective month, incl. weekends |
| Weekday        | `Monday` … `Sunday`                       | the next occurrence of that weekday, including today                   |
| Month of year  | `01 - January` … `12 - December`          | that calendar month in the current year, or the following year once elapsed |

## Explicitly excluded tags

The scheduling approach this feature follows
([colterreed.com](https://colterreed.com/a-more-powerful-way-to-schedule-tasks-in-omnifocus/))
also documents `This Weekend`, `This Quarter`, `Next Quarter`, quarter tags
(`Q1`–`Q4`, with or without a year), `This Year`, `Next Year`, and `Someday`.
These tags are out of scope for date-tag scheduling:

- They must not produce a scheduling window: a task carrying only
  unsupported tags gets no tag-derived defer or due date.
- They must not trigger a date-tag conflict: combined with a supported tag,
  only the supported tag's range applies.
- They are still ordinary tags — they are retained on the task and sync as
  tags.

`This Weekend` is the clearest case: the article documents it, but the owner
decision limited relative tags to the six listed above, so a `This Weekend`
tag must never resolve to a Saturday–Sunday (or any other) window. Adding
weekend, quarter, year, or `Someday` support is a vocabulary change that
requires a new owner decision, not an implementation detail.

## Resolution rules

- Ranges use the application's existing time zone. A range starts at
  `00:00:00`; its due endpoint is the last representable `datetime(6)` instant
  of the calendar day, `23:59:59.999999`. This preserves calendar boundaries
  without relying on nanosecond `end_of_day` values that the persisted column
  cannot retain.
- Explicit OmniFocus defer and due dates take precedence independently; tags
  fill only the corresponding missing fields.
- Multiple supported date tags resolve to the intersection of their ranges.
  If the ranges do not overlap, the conflict is reported and the task syncs
  without tag-derived dates, preserving explicit dates and tags.
- Date tags are retained on the OmniFocus task after translation.
- Resolved dates propagate to every configured target that supports the
  corresponding field (Reclaim `snoozeUntil`/`due`; Asana `due_on` — Asana
  does not map a start date on creation today).

### Previously synced dates after a conflict

When OmniFocus is primary and supported date tags conflict, the next update
clears a downstream scheduling field if the corresponding explicit primary
date was successfully read and is absent. Successfully read explicit dates
still take precedence independently. A failed or incomplete read does not
authorize a clear. When OmniFocus is secondary, its tag conflict does not
clear dates on the primary service. Clear only the fields each target supports.
