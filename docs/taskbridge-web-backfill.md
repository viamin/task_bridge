# TaskBridge Web baseline backfill

Before enabling TaskBridge Web publication for an existing TaskBridge deployment, preview the local outbox backfill first. It makes no database or external-source changes. Its report groups planned item snapshots and skipped items (those without an external ID, or already carrying a baseline snapshot) by service, eligible mappings by their `confirmed` or `inferred` confidence — including mappings whose confidence the provenance backfill is about to infer for collections that do not carry mapping labels yet — and the memberships the backfill will withhold (those held at `low` confidence, published as `tentative`) as withheld counts by confidence:

```sh
bundle exec rake task_bridge:backfill_sync_provenance -- --pretend
```

For example, a deployment with one `confirmed` mapping and two withheld `tentative` memberships previews as `mappings: confirmed=1; withheld: tentative=2`. The withheld section is the verified owner decision on #222 (comments 7334970352/7334982554): low-confidence memberships stay out of the outbox, but the dry-run summary must identify them with counts by confidence so the operator can review what publication will omit before running the backfill. Withheld counts mirror the eligible counts' member rule: a member without an external ID is not publishable at any confidence and is counted as skipped, never as withheld.

After reviewing the preview, seed the local outbox with its current synchronized state:

```sh
bundle exec rake task_bridge:backfill_sync_provenance
```

The backfill records each eligible existing `sync_item` — one that carries an external ID and no baseline snapshot yet — as one current-state `item` snapshot with `provenance.detected_by: backfill` and a `backfilled_at` timestamp. Every baseline is published under the same source identity and `item_key` the live publication flow uses, so TaskBridge Web correlates it with each subsequent live row for the same item. It deliberately does not create historical `observation` events, synthetic `sync_run` rows, or deletion tombstones: disappearances are detected and published by `Disappearance::Detector` during a live sync, and re-seeding local rows is not a new observation of the source. Any disappearance already recorded in `sync_item.source_metadata` is preserved rather than consumed, so the next detection does not re-publish the same tombstone as a new fact.

A baseline is built from the persisted row, which carries no live provider payload, so the values an adapter reads from that payload — the provider's `tags`, `project`, `sub_item_count`, and the adapter's `metadata` entries — are missing from it. The backfill does not invent them: the first live sync after the backfill publishes each of them once, as a real transition, so the blank baseline never permanently hides them from TaskBridge Web. The one documented exception is GitHub's `comments_count`, which the GitHub activity path already publishes per event and which therefore stays out of the observation diff (see `docs/normalized-snapshot-field-support.md`).

Membership mappings based on high-confidence sync IDs are published as `confirmed`; medium-confidence mappings, including title-derived matches, are published as `inferred`. Low-confidence mappings are withheld from the outbox, so they are never published and cannot be reviewed Web-side, but the dry-run summary reports them as withheld counts by confidence (see above). They stay identifiable locally through their collection's mapping labels (`mapping_confidence` and `mapping_method`), which is where a manual cleanup finds them.

The operation only reads local TaskBridge data and writes local provenance, baseline, and outbox records. It never calls or mutates an external provider. It is safe to rerun: an item that already carries a baseline snapshot — whether seeded by an earlier backfill run or stored by a live sync once publication is enabled — is skipped entirely, so a rerun never mints a fresh idempotency key that would replace richer live-published state with the backfill's payload-blank baseline.

After reviewing the dry-run output and completing the backfill, enable normal publication and run the publisher:

```sh
bundle exec rake task_bridge:outbox:publish
```
