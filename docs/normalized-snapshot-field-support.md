# Normalized Snapshot Field Support

- Issue: #217 (enriched by #223 — see `docs/source-capability-matrix.md` for
  the full per-source capability audit)
- Depends on: #215 (contract shape, see
  `docs/rdr-215-taskbridge-observation-publication-contract.md`), #216 (source
  identity/provenance columns)

`Base::SyncItem#normalized_snapshot` (implemented by `Base::SnapshotSerializer`)
produces a versioned, deterministic hash of an item's current state without
branching on the source service. Fields common to several adapters are
promoted to the top level; everything else is source-specific and lives
under `metadata`, supplied per adapter via `normalized_metadata`.

This table records what each adapter currently populates for the top-level
fields, and which source-specific facts live in `metadata`. "no" means the
source does not expose the concept today, not that it never could.

| Field              | OmniFocus | Asana | GitHub | Google Tasks | Reminders | Reclaim | Instapaper | Google Keep |
|--------------------|-----------|-------|--------|---------------|-----------|---------|------------|-------------|
| title              | yes       | yes   | yes    | yes           | yes       | yes     | yes        | yes         |
| status/completed   | yes       | yes   | yes    | yes           | yes       | yes     | yes        | yes         |
| completed_at       | yes       | yes   | yes (closed_at) | yes (completed) | yes (completed_on) | no  | no        | no          |
| due_at / due_date  | yes       | yes   | no     | yes (date)    | yes       | yes     | no         | no          |
| start_at / start_date | yes    | yes   | no     | no            | yes       | yes     | no         | no          |
| flagged            | yes       | yes   | no     | no            | no        | no      | no         | no          |
| priority           | no        | no    | no     | no            | yes (mapped label) | no | no        | no          |
| estimated_minutes  | yes       | no    | no     | no            | no        | no      | yes (computed) | no      |
| project            | yes       | yes   | yes (repo) | no        | yes (mapped list) | no | yes (configured) | yes (note title) |
| tags               | yes       | yes   | yes (labels) | no      | no        | yes     | yes (static) | no        |
| assignee           | no        | yes   | yes (login) | no       | no        | no      | no         | no         |
| sub_item_count / sub_item_keys | yes | yes | no  | no            | no        | no      | no         | yes         |
| source_url         | yes       | yes   | yes    | yes           | no        | no      | yes        | no          |
| source_created_at  | yes       | yes   | yes    | no            | yes       | yes     | yes        | no          |
| source_updated_at  | yes       | yes   | yes    | yes           | yes       | yes     | yes        | yes         |

## Source-specific `metadata`

- **Asana**: `section` (Asana section name), `section_gid`, `project_gid`
  (the matched membership's identifiers), `workspace_gid`, `workspace_name`,
  `assignee_name`.
- **GitHub**: `number` (issue/PR number), `pull_request` (PR flag), `draft`
  (PR draft state, PRs only), `repository` (`owner/name`), `author` (issue
  author login), `assignees` (assignee logins), `milestone` (title),
  `comments_count` (published in the snapshot but excluded from the
  observation diff — see Observation emission).
- **Google Tasks**: `list`, `list_id` (containing task list identity, when
  known from the service), `parent` (parent task id), `web_view_link` (web
  UI deep link).
- **Reminders**: `list` (containing Reminders list name), `priority_value`
  (raw AppleScript priority integer; the mapped `none`/`low`/`medium`/
  `high` label is published as the top-level `priority`).
- **Reclaim**: `category` (`PERSONAL`/`WORK`), `status` (Reclaim's own
  scheduling status, e.g. `SCHEDULED`/`IN_PROGRESS`/`COMPLETE` — distinct
  from the snapshot's open/completed/dropped status), `event_sub_type`,
  `at_risk`, `time_required`, `time_spent`, `time_remaining`,
  `minimum_chunk_size`, `maximum_chunk_size`, `always_private` — Reclaim's
  chunk-based scheduling model doesn't reduce to a single
  `estimated_minutes` value.
- **Instapaper**: `folder` (reading-list folder, distinct from `project`,
  which is a fixed configured value for all articles), `progress` (0-1
  reading progress), `starred`.
- **Google Keep**: `stable_external_id_embedded` (whether the external ID
  came from Keep's embedded marker vs. a freshly generated UUID),
  `note_id` (containing note identity), `list_path` (position in the nested
  list structure).
- **OmniFocus**: no adapter-specific metadata today; all currently-read
  fields fit the common schema.

## Known gaps

- The #223 enrichment pass only *added* top-level optional fields
  (`completed_at` for GitHub/Google Tasks, `assignee` for GitHub) and new
  keys under `metadata`. The one value change is Reminders `priority`, which
  now carries the mapped `none`/`low`/`medium`/`high` label instead of the
  raw AppleScript integer (kept in `metadata.priority_value`); no snapshot
  carrying the old value has ever been published. `VERSION` stays `1` under
  the payload versioning scheme: consumers must tolerate new keys within a
  version.
- `notes_preview` is intentionally **not** emitted by any adapter today. The
  publication contract (#215) requires note export to be opt-in per source via
  TaskBridge configuration, and that setting does not exist yet. Until it
  lands, omitting notes keeps full source note bodies from leaking through
  the snapshot. When the setting is added, the field should be exposed as
  `notes_preview` (matching the contract) rather than `notes`.
  `notes_digest` — a keyed SHA-256 digest (HMAC-SHA256, keyed by the
  deployment's `task_bridge.digest_key` setting, falling back to the app's
  `secret_key_base`) of the metadata-stripped notes content — *is* emitted
  so change detection (#219) and consumers can observe note edits without
  the text ever leaving TaskBridge. It is one-way: comparing digests shows
  whether notes are identical or different, nothing more. Because it is
  keyed, a published digest cannot be matched against offline guesses of
  note text; digests are only comparable within one deployment, and
  rotating the key only re-baselines the digest.
- `status` only ever resolves to `open` or `completed`. No adapter currently
  exposes an explicit "dropped"/abandoned state (OmniFocus models this via
  AppleScript's `dropped`/`effectively_dropped` properties, but TaskBridge
  does not read them today).
- `is_deleted` is always `false`. `Base::SyncItem` does not yet model
  deletion; tombstone/deletion semantics are left for the publication work
  under #214.

## `source` identity format

`source.service_type` carries the stable adapter-family identifier from the
publication contract (#215), not the display name returned by
`Base::SyncItem#provider`. `Outbox::SourceIdentity` derives it from
`Base::Service.service_identifier_for(provider)` and canonicalizes legacy
class-name spellings, so values include `asana`, `google_tasks`, `omnifocus`,
`github`, `instapaper`, `reminders`, `reclaim`, and `google_keep`.

`source.service_instance` is **always** populated — including for a
freshly constructed item that has not gone through
`capture_source_identity` — so consumers must not code for a nilable
value. `Outbox::SourceIdentity` embeds the canonical `service_type`
followed by the captured instance segment when one exists (`asana:work`),
and the permanent `<service_type>:default` instance otherwise
(`asana:default`, `omnifocus:default` — the minimum shape RDR #215 shows),
never the bare `service_type`. That default is the verified owner decision
on #222 (comments 7334970352/7334982554): the owner-selected stable,
non-null default instance, published by an unnamed service in every path
that publishes identity — live items, observations, mappings, sync-run
summaries, deletion tombstones, GitHub activity rows
(`Github::ActivityEmitter`), and the baseline backfill — so
`service_instance` is always populated and those keys stay stable across
runs. The GitHub activity path belongs in that enumeration because its
observation keys embed the instance as well: an unnamed GitHub service
publishes `github:default` there, with keys like
`tb:v1:obs:github:default:123:activity:456`. The default is a
placeholder, not a discriminator: it does not separate
unnamed deployments of the same provider, because every one of them
publishes the same `<service_type>:default` value. Distinguishing two
accounts of one provider requires configuring a distinct instance name
for each (`asana:work`, `asana:personal`); the identity shape alone
provides no such separation. The per-instance component therefore belongs
only in `source.service_instance`, never in `source.service_type`. Like
`item_key` and idempotency keys, `service_instance` is opaque: consumers
must not parse it by splitting on `:` because segments may themselves
contain colons.

`item_key` is published under the same canonical spelling: it carries the
canonical service identifier — the `source.service_type` plus the
underscored instance qualifier when the service has one — and the
external ID. An unnamed service has no instance qualifier, so its item key
stays `asana:<external_id>`: the default instance qualifies
`source.service_instance` (and the idempotency keys that embed it) but
never forks the item key, keeping live and backfill keys identical. A row
stored with a legacy spelling of its service name (`OmniFocus`, `GitHub`)
therefore publishes the key a canonically spelled row publishes, so
TaskBridge Web correlates the two instead of treating them as unrelated
items.

## Observation emission (#219)

Sync flows emit normalized observation and mapping rows into the local
outbox (#218) by diffing snapshots. Emission is write-only bookkeeping: it
runs after a refresh has already been observed and never changes sync
semantics, return values, or error handling. `--pretend` runs never write
outbox rows or advance the diff baseline.

- **Baseline**: the last published snapshot per item is stored in
  `sync_items.last_snapshot` (timestamps rendered as ISO 8601 UTC so JSON
  round-trips stay diff-stable). Both the sync flow
  (`Outbox::ObservationEmitter`) and the #222 backfill
  (`SyncBackfill::Baseline`) render it through
  `Base::SnapshotSerializer.published`, so a re-observation of an unchanged
  task diffs to nothing instead of drifting on timestamp rendering. A
  backfilled baseline is built from the persisted row, which carries no live
  provider payload, so the fields an adapter reads from its payload (`tags`,
  `project`, `sub_item_count`, and the observed `metadata` entries) are blank
  in it. The first sync after a backfill therefore reports each of them once
  as a real transition; that is how those values first reach TaskBridge Web,
  and the backfill must not invent them. Because every contract-permitted
  metadata key is diffed except the one named volatile exclusion (see
  **Source observations**), that delivery covers the documented
  per-adapter metadata set minus the excluded keys, and the live rows
  keep their own observation time and `sync_compare` provenance so the
  consumer can distinguish them from the backfill's snapshot-only
  baseline.
- **Source observations** (`Outbox::ObservationEmitter`, hooked into
  `Base::SyncItem#refresh_from_external!`): a first observation emits
  `snapshot_seen` (with the full snapshot embedded); later refreshes emit
  one `source_changed` row per field transition via `Outbox::SnapshotDiff`.
  The diffed fields are `SnapshotDiff::OBSERVED_FIELDS` plus **every
  contract-permitted metadata key the adapter's `normalized_metadata`
  supplies** (`metadata.section`, `metadata.section_gid`,
  `metadata.project_gid`, `metadata.progress`, …) — not only the
  containment keys. The diff observes the union of the metadata keys both
  snapshots carry, so a key only one of them has stays observable (a
  baseline that serialized the key blank reports it once the source
  supplies it). The verified owner decision on #222 (comments
  7334970352/7334982554) fixed the backfill shape that forces this: the
  backfill publishes baseline item snapshots only — no `snapshot_seen`
  rows — marked as baseline rather than presented as historical change
  events. A persisted-row baseline serializes the payload-read metadata
  keys blank and the backfill must not invent them, so the first live
  observation is the only path those values reach TaskBridge Web through:
  no documented metadata key may be silently undiffed. That delivery is
  the owner's request for the eventual recovery of the permitted adapter
  metadata a baseline serialization leaves blank (PR #256 comment
  7626494142). The exclusion list within `metadata` holds exactly one
  documented key: GitHub `comments_count` is a derived count whose every
  change the GitHub activity path (`Github::ActivityEmitter`) already
  publishes as a `comment_added` observation keyed by the stable event ID,
  so diffing the count would republish the same source fact under a second
  key shape. Every other documented adapter metadata key is diffed. The
  top-level snapshot fields that stay out of the diff are the identity,
  provenance-only, and mapping-owned ones the observed-field list does not
  name, so re-observation without a real change emits nothing.
- **Created representations** (`Base::Service#persist_created_sync_data_for`):
  a cross-service representation created by sync emits its `snapshot_seen`
  row with `provenance.detected_by: created_by_sync` unless its own refresh
  already published the discovery.
- **Mappings** (`Outbox::MappingEmitter`, hooked into
  `Base::Service#persist_sync_collection_for`): a `representation_membership`
  row is published for each item that joins a `SyncCollection`, and for
  every member when the collection's mapping provenance meaningfully
  changes (for example `title_fallback` upgrading to `source_sync_id`).
  Internal confidence values map to the contract's vocabulary
  (high → `confirmed`; medium → `inferred`; low → `tentative`).
- **Key uniqueness**: when one observation yields several field transitions,
  each row's idempotency key carries a sequence segment
  (`Outbox::IdempotencyKey`), per the RDR #215 rule for colliding observed
  timestamps. The baseline is only advanced after every row is enqueued, so
  a failed enqueue can re-detect a transition (at-least-once) but never
  silently swallows one.

## Backfilling an existing deployment (#222)

Deployments that enabled publication after years of syncing hold no
baseline rows, so their first hours of publication would report every task
as brand new. `task_bridge:backfill_sync_provenance` seeds the outbox with
current-state baselines first — preview it with `-- --pretend`, then run it
for real; `docs/taskbridge-web-backfill.md` covers both steps.
