# Source Capability Matrix

- Issue: #223
- Parent: #214
- Depends on: #217 (`Base::SyncItem#normalized_snapshot`, see
  `docs/normalized-snapshot-field-support.md`)

This matrix records, per source adapter, which productivity-relevant fields
the upstream API exposes and whether TaskBridge currently extracts them into
the normalized snapshot. It exists so downstream consumers (TaskBridge Web)
know what facts are available without each adapter re-answering the question.

Legend:

- **yes** — extracted and published in `normalized_snapshot` (top level or
  under `metadata`)
- **partial** — the source exposes the concept with limitations, or
  TaskBridge publishes a subset of what is available
- **no** — the source does not expose the concept through the interface
  TaskBridge uses (AppleScript dictionary or REST payload)

TaskBridge only publishes observed facts. It never ranks, recommends, or
infers what to work on (#214); mappings below (e.g. the Reminders priority
label) translate the source's own enumerations, not TaskBridge judgments.

## Google Calendar availability (#225)

Google Calendar is a separate, read-only observation source, run with
`bundle exec rake task_bridge:sync_calendar`; it is not part of task sync and
its failures therefore cannot alter task synchronization. Configure the
calendar IDs and privacy mode under `google.calendar` in `config/settings.yml`.
An empty `calendar_ids` list disables it. The default `busy_only` mode emits
calendar identity, event ID/status/cancellation, busy/free availability,
start/end, and source update time. It deliberately omits titles, locations,
and attendee metadata. `event_details` is an explicit per-deployment opt-in
for those fields. Calendar descriptions and attendee identities are never
published.

The "Deletion/archival detection" row summarizes each adapter's
`deletion_detection_strategy` from issue #220; the states, guards, and
per-source rationale are documented in
`docs/source-deletion-detection.md`.

## Matrix

| Capability | OmniFocus | Asana | GitHub | Google Tasks | Reminders | Reclaim | Instapaper | Google Keep |
|---|---|---|---|---|---|---|---|---|
| Due date/time | yes (explicit, or resolved from date tags) | yes (date + time) | no | yes (date only) | yes (all-day date; timed date not extracted) | yes | no | no |
| Defer/start date/time | yes (`defer_date`, or resolved from date tags) | yes (premium field) | no | no | partial (`remind_me_date`, a notification time, maps to `start_date`) | yes (`snoozeUntil`) | no | no |
| Estimated duration | yes (`estimated_minutes`) | no | no | no | no | yes, as 15-minute chunks in `metadata` | yes (computed read time, when full text is fetched) | no |
| Priority/flag | flag yes | flag via `hearted` | no | no | yes (mapped `none`/`low`/`medium`/`high`; raw value in `metadata`) | no (source `priority` not read) | no | no |
| Project/area/list/section | yes (project name) | yes (project + section names and gids, workspace gid/name in `metadata`) | yes (repo short name; full `owner/name` in `metadata`) | yes (list title/id in `metadata`) | yes (list name in `metadata`; `project` via configured list map) | no | yes (folder in `metadata`; configured `project`) | yes (note title; note id + list path in `metadata`) |
| Tags/contexts/labels | yes | yes (tags + section names) | yes (labels) | no | no (not exposed via AppleScript) | no native tags; TaskBridge-applied defaults | yes (static default tag) | no |
| Assignee/owner | no | yes (assignee gid; name in `metadata`) | yes (assignee login; assignees/author in `metadata`) | no | no | no | no | no |
| Completion state/timestamps | yes (`completed`, `completed_at`) | yes (`completed`, `completed_at`) | yes (state; `closed_at` maps to `completed_at`) | yes (status; `completed` timestamp maps to `completed_at`) | yes (`completed`, `completed_on`) | yes (derived from `timeChunksRemaining`) | yes (folder `unread` vs archived) | yes (`checked`) |
| Creation timestamp | yes (`creation_date`) | yes (`created_at`) | yes (`created_at`) | no (API does not expose one) | yes (`creation_date`) | yes (`created`) | yes (`time`) | no (only `update_time` exposed) |
| Modification timestamp | yes (`modification_date`) | yes (`modified_at`) | yes (`updated_at`) | yes (`updated`) | yes (`modification_date`) | yes (`updated`) | yes (`progress_timestamp`) | yes (`update_time`) |
| URL/deep link | yes (`omnifocus:///task/<id>`) | yes (`permalink_url`) | yes (`html_url`) | yes (API `self_link` as `url`; web UI link in `metadata`) | no | no | yes (article URL) | no |
| Notes/description | yes (`note`) | yes (`notes`) | yes (`body`) | yes (`notes`) | yes (`body`) | yes (`notes`) | yes (description; full text fetched on demand) | yes (list item text is the title) |
| Parent/sub-item relationships | yes (nested tasks; `sub_items`, `sub_item_count`) | yes (subtasks; `sub_items`, `sub_item_count`) | no (sub-issues not read) | yes (parent task id in `metadata`) | no (app supports them; AppleScript does not) | no | no | yes (`child_list_items`; `sub_items`, list path in `metadata`) |
| Source activity timestamps | modification date only | modification date only | modification date; `comments_count` in `metadata` | modification date only | modification date only | `time_spent`/`time_remaining` in `metadata`; scheduled instances not published | `progress` (0-1) and `progress_timestamp` | note update time only |
| Deletion/archival detection | partial (`filtered_with_verification`; direct ID lookup distinguishes deleted from tag-miss) | partial (`filtered_with_verification`; direct task GET distinguishes deleted/archived/moved) | no (label/assignee-filtered queries; no tombstones) | no (windowed reads; `deleted`/`hidden` flags not read yet) | partial (full-list absence → `no_longer_visible`) | no (status-filtered query, silent deletes) | no (limit-windowed folder reads) | yes (full-list absence after a successful note read → `source_deleted`) |

## Notes policy

Every "Notes/description" row above describes what the source *exposes*, not
what the snapshot publishes. Raw note bodies, article text, and other
sensitive payloads are deliberately kept out of normalized snapshots: the
publication contract (#215, `docs/rdr-215-taskbridge-observation-publication-contract.md`)
requires note export to be opt-in per source through TaskBridge configuration,
and that setting does not exist yet. When it lands it will surface as
`notes_preview`, never as full `notes`.

## Per-source details

### OmniFocus

- Read over AppleScript (macOS only) or over OmniFocus for the Web.
  Creation, modification, completion, defer, and due dates are all available;
  `estimated_minutes` and the flag are extracted.
- Date tags fill in the defer and due dates the task does not carry itself:
  the supported vocabulary (relative, weekday and month-of-year tags) and the
  range each tag resolves to are specified in `docs/omnifocus-date-tags.md`.
  The tags are read from the OmniFocus task, so they resolve the same way
  over either backend. An explicit defer or due date always wins, and the tag
  fills the other field even when the date the task carries lies outside the
  tag's range; tags outside the supported vocabulary stay ordinary tags. Date
  tags whose ranges do not overlap are reported as a conflict on the standard
  error channel, and the task syncs without the tag-derived dates, keeping the
  dates and the tags it carries.
- The resolved dates are the item's defer and due dates, so the snapshot
  publishes them like the dates the task carries itself. They reach the
  targets that support the corresponding field: Reclaim `snoozeUntil` and
  `due`, Google Tasks `due` (date only), and Asana `due_on` (Asana does not
  write a start date, so it receives the due date only).
- The tags are resolved on the OmniFocus task, so the window travels with it
  to the services that task syncs to. The services that sync one way from the
  primary (Reclaim, Google Tasks) take the primary's item as the source, so
  the window always reaches them when OmniFocus is the primary service. Asana
  syncs both ways and the newer of the two items wins, so the window reaches
  Asana when the OmniFocus task is the newer of the pair. With another primary
  service, OmniFocus receives that service's items and its own date tags do
  not change the schedule; the resolved dates stay on the OmniFocus task, as
  the defer and due dates it carries itself.
- The AppleScript `dropped`/`effectively_dropped` properties exist but are
  not read, so the snapshot status is only ever `open`/`completed`.
- No adapter-specific `metadata` is emitted; all read fields fit the common
  schema.

### Asana

- `created_at` is requested alongside `modified_at` (and in partial,
  date-only reads) so `source_created_at` is always populated.
- Tag names, assignee name, workspace gid/name, and the matched project and
  section gids are published in `metadata`; section names are also folded
  into `tags`.
- `start_on`/`start_at` are premium fields and may be absent on free
  workspaces.

### GitHub

- Issues and PRs arrive from the same endpoint. `number`, the PR flag, PR
  draft state, `repository` (`owner/name`), `author`, `assignees`,
  `milestone` title, and `comments_count` are published in `metadata`.
- `closed_at` maps to the snapshot's `completed_at`; a closed issue's
  `state_reason` (e.g. `not_planned`) is not currently read.

### Google Tasks

- The API exposes no creation timestamp; `updated` is the modification
  timestamp and `completed` is the completion timestamp (now mapped to
  `completed_at`).
- The containing task list is known from the service configuration; its
  title and id are published in `metadata` as `list`/`list_id`, along with
  the read-only `parent` task id and the web UI deep link.
- `deleted`/`hidden` flags exist on the payload but are not published
  (TaskBridge does not yet model deletion; see #214).

### Reminders

- Read over AppleScript. `creation_date` and `modification_date` are
  extracted; completion lands in `completed_on`.
- The AppleScript priority integer (0/1/5/9) is mapped to
  `none`/`low`/`medium`/`high` for the snapshot's `priority`; the raw value
  is kept in `metadata` as `priority_value`. Values outside the documented
  enumeration publish no label rather than a guess.
- Reminders exposes both an all-day and a timed due date; only the all-day
  value is currently mapped (to `due_at`). `remind_me_date` (the
  notification time) maps to `start_date`.
- Sub-reminders and tags are supported by the app but not accessible through
  the AppleScript dictionary TaskBridge uses.

### Reclaim

- Scheduling facts already visible in the payload are published in
  `metadata`: `status` (Reclaim's own `SCHEDULED`/`IN_PROGRESS`/`COMPLETE`
  value, distinct from the snapshot's open/completed/dropped status),
  `event_sub_type`, `at_risk`, and the 15-minute chunk accounting
  (`time_required`, `time_spent`, `time_remaining`, `minimum_chunk_size`,
  `maximum_chunk_size`, `always_private`).
- Scheduled instance windows (`instances`) are not published; they are
  per-event facts, not task state.

### Instapaper

- `folder` (unread vs archive) drives completion; `progress` (0-1) and
  `starred` are published in `metadata`; `progress_timestamp` is the
  modification timestamp.
- `estimated_minutes` is a computed read time (words + image heuristic) and
  is only present after the full article text has been fetched.

### Google Keep

- Keep list items have no stable API ID; TaskBridge embeds one invisibly in
  the item text, and `metadata.stable_external_id_embedded` records whether
  it was found.
- The containing note's id (`note_id`) and the item's position in the nested
  list structure (`list_path`) are published in `metadata`; note
  `update_time` is the modification timestamp. The API exposes no creation
  timestamp and no URL scheme for deep links.
