# frozen_string_literal: true

require "rails_helper"
require "rake"

RSpec.describe "task_bridge:backfill_sync_provenance task", :full_options do
  include ActiveSupport::Testing::TimeHelpers

  before(:all) do
    Rails.application.load_tasks unless Rake::Task.task_defined?("task_bridge:backfill_sync_provenance")
  end

  let(:task) { Rake::Task["task_bridge:backfill_sync_provenance"] }
  let(:test_item_class) do
    stub_const("BackfillSyncTaskItem", Class.new(Base::SyncItem) do
      def self.attribute_map
        {}
      end

      def provider
        "Asana"
      end

      def external_data
        {}
      end
    end)
  end
  let(:other_item_class) do
    stub_const("BackfillSyncTaskOtherItem", Class.new(Base::SyncItem) do
      def self.attribute_map
        {}
      end

      def provider
        "Omnifocus"
      end

      def external_data
        {}
      end
    end)
  end

  before do
    task.reenable
    allow(SyncBackfill::SourceProvenance).to receive(:run!).and_call_original
    test_item_class
    other_item_class
  end

  after do
    Thread.current[:global_options] = nil
  end

  def source_item_class(constant_name, provider_name)
    stub_const(constant_name, Class.new(Base::SyncItem) do
      define_singleton_method(:attribute_map) { {} }

      define_method(:provider) { provider_name }
      define_method(:external_data) { {} }
    end)
  end

  def existing_item(item_class, external_id:, service_name:, collection: nil, title: "Existing #{external_id}")
    item = item_class.create!(
      options: options.merge(service_name:),
      title:,
      external_id:,
      notes: "Existing notes",
      last_modified: Time.zone.parse("2026-09-01T10:00:00Z"),
      sync_collection: collection
    )
    # The row keeps the identity it was configured with — an
    # instance-qualified service name is the only value that separates two
    # accounts of one provider, so the backfill has to retain it — but
    # carries no observation provenance yet: the state an established
    # deployment is in when it never recorded what it observed.
    item.update_columns(
      source_external_id: nil,
      source_url: nil,
      source_created_at: nil,
      source_updated_at: nil,
      first_observed_at: nil,
      last_observed_at: nil,
      source_metadata: nil,
      last_snapshot: nil
    )
    item
  end

  # The documented operator contract (docs/taskbridge-web-backfill.md) is
  # stronger than "no writes": the backfill "only reads local TaskBridge
  # data" and "never calls" an external provider. Provider reads ride the
  # same HTTP verbs as writes (`Github::Service` fetches issues with
  # `HTTParty.get`), so every verb is prohibited — a backfill that fetched
  # the source instead of the persisted row would fail here. Every provider
  # service is guarded on its write entry points as well, so a backfill that
  # pushed a task back to a provider fails no matter which service it used —
  # including the ones that write through AppleScript rather than HTTP.
  def expect_no_external_provider_calls
    provider_write_methods.each do |service_class, methods|
      methods.each do |method|
        expect_any_instance_of(service_class).not_to receive(method)
      end
    end
    expect(HTTParty).not_to receive(:get)
    expect(HTTParty).not_to receive(:post)
    expect(HTTParty).not_to receive(:put)
    expect(HTTParty).not_to receive(:patch)
    expect(HTTParty).not_to receive(:delete)
    # The OmniFocus web client reads the local OmniFocus app over
    # `Net::HTTP` rather than through `HTTParty`, so the transport itself is
    # guarded: the backfill reads the persisted row, never the source.
    expect_any_instance_of(Net::HTTP).not_to receive(:request)
  end

  # The write entry points of every provider service: the ones that create
  # or update a task at its source, and the ones that delete or rewrite a
  # note at its source.
  def provider_write_methods
    {
      Asana::Service => %i[add_item update_item patch_item],
      GoogleKeep::Service => %i[delete_keep_note! delete_replaced_keep_note! rebuild_keep_note!],
      GoogleTasks::Service => %i[add_item update_item patch_item],
      Omnifocus::Service => %i[add_item update_item],
      Reclaim::Service => %i[add_item update_item patch_item],
      Reminders::Service => %i[add_item update_item]
    }
  end

  it "backfills explicit source and mapping provenance idempotently" do
    collection = SyncCollection.create!(title: "Buy milk")
    source_item = test_item_class.create!(
      options: options.merge(service_name: "Asana:work"),
      title: "Buy milk",
      external_id: "asana-123",
      notes: "omnifocus_id: of-456",
      sync_collection: collection
    )
    target_item = other_item_class.create!(
      options: options.merge(service_name: "Omnifocus"),
      title: "Buy milk",
      external_id: "of-456",
      notes: "asana_work_id: asana-123",
      sync_collection: collection
    )

    source_item.update_columns(
      source_service_name: nil,
      source_service_instance: nil,
      source_service_type: nil,
      source_external_id: nil,
      source_url: nil,
      source_created_at: nil,
      source_updated_at: nil,
      first_observed_at: nil,
      last_observed_at: nil,
      source_metadata: nil
    )
    target_item.update_columns(
      source_service_name: nil,
      source_service_instance: nil,
      source_service_type: nil,
      source_external_id: nil,
      source_url: nil,
      source_created_at: nil,
      source_updated_at: nil,
      first_observed_at: nil,
      last_observed_at: nil,
      source_metadata: nil
    )
    collection.update_columns(
      mapping_method: nil,
      mapping_confidence: nil,
      mapping_metadata: nil,
      mapping_established_at: nil,
      mapping_last_observed_at: nil
    )

    task.invoke
    task.reenable
    first_run = {
      source_observed_at: source_item.reload.last_observed_at,
      target_observed_at: target_item.reload.last_observed_at,
      collection_observed_at: collection.reload.mapping_last_observed_at,
      collection_updated_at: collection.updated_at
    }

    task.invoke
    task.reenable

    expect(SyncBackfill::SourceProvenance).to have_received(:run!).twice
    expect(source_item.reload.source_service_name).to eq("Asana:work")
    expect(source_item.source_service_instance).to eq("work")
    expect(source_item.source_external_id).to eq("asana-123")
    expect(source_item.source_created_at).to be_nil
    expect(target_item.reload.source_service_name).to eq("Omnifocus")
    expect(target_item.source_created_at).to be_nil
    expect(collection.reload.mapping_method).to eq("source_sync_id")
    expect(collection.mapping_confidence).to eq("high")
    expect(collection.mapping_metadata).to include("note_key" => "omnifocus_id")
    expect(collection.mapping_established_at).to be_present
    expect(collection.mapping_last_observed_at).to be_present
    expect(source_item.reload.last_observed_at).to eq(first_run[:source_observed_at])
    expect(target_item.reload.last_observed_at).to eq(first_run[:target_observed_at])
    expect(collection.reload.mapping_last_observed_at).to eq(first_run[:collection_observed_at])
    expect(collection.updated_at).to eq(first_run[:collection_updated_at])
  end

  it "seeds idempotent baseline snapshots for persisted OmniFocus, Asana, GitHub, and Google Tasks items" do
    omnifocus = existing_item(
      Omnifocus::Task,
      external_id: "of-1", service_name: "OmniFocus"
    )
    asana = existing_item(Asana::Task,
                          external_id: "asana-1", service_name: "Asana:work")
    github = existing_item(Github::Issue,
                           external_id: "issue-1", service_name: "GitHub:repo-1")
    google_tasks = existing_item(GoogleTasks::Task,
                                 external_id: "google-1", service_name: "Google Tasks")
    expected_metadata = {
      omnifocus.external_id => omnifocus.normalized_metadata.stringify_keys,
      asana.external_id => asana.normalized_metadata.stringify_keys,
      github.external_id => github.normalized_metadata.stringify_keys,
      google_tasks.external_id => google_tasks.normalized_metadata.stringify_keys
    }

    expect_any_instance_of(Omnifocus::Task).to receive(:normalized_metadata).and_call_original
    expect_any_instance_of(Asana::Task).to receive(:normalized_metadata).and_call_original
    expect_any_instance_of(Github::Issue).to receive(:normalized_metadata).and_call_original
    expect_any_instance_of(GoogleTasks::Task).to receive(:normalized_metadata).and_call_original
    expect_no_external_provider_calls

    travel_to(Time.zone.parse("2026-10-01T12:00:00Z")) do
      task.invoke
      task.reenable
    end
    original_baseline_rows = OutboxEntry.where(record_kind: "item").order(:id).pluck(:id, :idempotency_key)

    travel_to(Time.zone.parse("2026-10-02T12:00:00Z")) { task.invoke }

    # Baselines must publish under the identity and item_key the live
    # observation path uses for the same item (#222): TaskBridge Web
    # correlates rows by item_key, so a backfill-only scheme would orphan
    # every baseline and re-introduce each task as brand new on first sync.
    # A configured instance survives the backfill exactly as the live path
    # retains it (`Asana:work` publishes `asana:work`, `GitHub:repo-1`
    # publishes `github:repo-1`): replacing an available configured
    # instance with the default would strip the only value that separates
    # two accounts of one provider. The permanent `<service_type>:default`
    # instance (#222 owner decision) is reserved for unnamed services.
    items_by_external_id = {
      "of-1" => omnifocus, "asana-1" => asana, "issue-1" => github, "google-1" => google_tasks
    }.transform_values(&:reload)
    expect(OutboxEntry.where(record_kind: "item")).to match_array(
      [
        have_attributes(service_type: "omnifocus", service_instance: "omnifocus:default", external_id: omnifocus.external_id),
        have_attributes(service_type: "asana", service_instance: "asana:work", external_id: asana.external_id),
        have_attributes(service_type: "github", service_instance: "github:repo-1", external_id: github.external_id),
        have_attributes(service_type: "google_tasks", service_instance: "google_tasks:default", external_id: google_tasks.external_id)
      ]
    )
    # The configured instance is not only published: the reloaded provenance
    # retains it too — asserted after the rerun above — so a rerun keeps
    # resolving the same identity instead of collapsing the item onto the
    # default instance.
    aggregate_failures do
      expect(asana.reload.source_service_name).to eq("Asana:work")
      expect(asana.source_service_instance).to eq("work")
      expect(github.reload.source_service_name).to eq("GitHub:repo-1")
      expect(github.source_service_instance).to eq("repo-1")
    end
    OutboxEntry.where(record_kind: "item").each do |row|
      item = items_by_external_id.fetch(row.external_id)
      aggregate_failures do
        expect(row.payload.fetch("item_key")).to eq(item.item_key)
        expect(row.payload.fetch("source")).to eq(Outbox::SourceIdentity.for(item).stringify_keys)
        expect(row.payload.fetch("metadata")).to eq(expected_metadata.fetch(row.external_id))
      end
    end
    expect(OutboxEntry.where(record_kind: "observation")).to be_empty
    expect(OutboxEntry.where(record_kind: "sync_run")).to be_empty
    expect(OutboxEntry.where(record_kind: "item").pluck(:idempotency_key)).to all(include(":snapshot:"))
    expect(OutboxEntry.where(record_kind: "item").pluck(:payload)).to all(
      include(
        "provenance" => include("detected_by" => "backfill", "backfilled_at" => "2026-10-01T12:00:00.000000Z")
      )
    )
    expect(OutboxEntry.where(record_kind: "item").count).to eq(4)
    expect(OutboxEntry.where(record_kind: "item").order(:id).pluck(:id, :idempotency_key)).to eq(original_baseline_rows)
  end

  it "correlates backfilled baselines with the rows the live sync flow publishes" do
    item_class = stub_const("BackfillCorrelationItem", Class.new(Base::SyncItem) do
      def self.attribute_map
        {}
      end

      def provider
        "Asana"
      end

      # The payload the provider returns once publication is enabled and the
      # hourly sync refreshes this item.
      def external_data
        {
          "id" => "asana-correlate",
          "title" => "Refreshed by the live sync",
          "notes" => "Existing notes",
          "updated_at" => "2026-10-02T09:00:00Z"
        }
      end
    end)
    item = existing_item(item_class, external_id: "asana-correlate", service_name: "Asana:work")
    travel_to(Time.zone.parse("2026-10-01T12:00:00Z")) { task.invoke }
    baseline = OutboxEntry.find_by(record_kind: "item")
    expect(baseline).to be_present

    travel_to(Time.zone.parse("2026-10-02T10:00:00Z")) { item.reload.refresh_from_external! }

    observation = OutboxEntry.find_by(record_kind: "observation")
    expect(observation).to be_present
    aggregate_failures do
      expect(baseline.payload.fetch("item_key")).to eq(observation.payload.fetch("item_key"))
      expect(baseline.payload.fetch("source")).to eq(observation.payload.fetch("source"))
      expect(baseline).to have_attributes(
        service_type: observation.service_type,
        service_instance: observation.service_instance,
        external_id: observation.external_id
      )
    end
  end

  # The divergence the review verified end to end: for a service configured
  # without an instance name, the backfilled baseline published
  # `service_instance: "asana:default"` with `item_key:
  # "asana:default:asana-123"` while the live observation published
  # `service_instance: "asana"` with `item_key: "asana:asana-123"`. TaskBridge
  # Web correlates rows by item key, so it saw two unrelated items: the
  # baseline was orphaned and every task still arrived as brand new on the
  # first live sync — exactly what #222 is meant to prevent. The permanent
  # default instance qualifies the published identity without forking the
  # published item key, so the baseline and the live row agree on both.
  it "correlates a backfilled baseline with the live observation of an unnamed service" do
    item_class = stub_const("BackfillUnnamedCorrelationItem", Class.new(Base::SyncItem) do
      def self.attribute_map
        {}
      end

      def provider
        "Asana"
      end

      # The payload the provider returns once publication is enabled and the
      # hourly sync refreshes this item.
      def external_data
        {
          "id" => "asana-unnamed",
          "title" => "Refreshed by the live sync",
          "notes" => "Existing notes",
          "updated_at" => "2026-10-02T09:00:00Z"
        }
      end
    end)
    item = existing_item(item_class, external_id: "asana-unnamed", service_name: "Asana")

    travel_to(Time.zone.parse("2026-10-01T12:00:00Z")) { task.invoke }
    baseline = OutboxEntry.find_by(record_kind: "item")
    expect(baseline).to be_present

    travel_to(Time.zone.parse("2026-10-02T10:00:00Z")) { item.reload.refresh_from_external! }

    observation = OutboxEntry.find_by(record_kind: "observation")
    expect(observation).to be_present
    aggregate_failures do
      expect(baseline).to have_attributes(service_type: "asana", service_instance: "asana:default")
      expect(observation).to have_attributes(service_type: "asana", service_instance: "asana:default")
      expect(baseline.payload.fetch("item_key")).to eq("asana:asana-unnamed")
      expect(baseline.payload.fetch("item_key")).to eq(observation.payload.fetch("item_key"))
      expect(baseline.payload.fetch("source")).to eq(observation.payload.fetch("source"))
    end
  end

  # The verified owner decision on #222 (comments 7334970352/7334982554)
  # fixed the backfill shape: baseline item snapshots only — no
  # `snapshot_seen` rows — marked as baseline rather than presented as
  # historical change events. A persisted-row baseline serialization
  # therefore leaves the adapter metadata fields blank (the stored row
  # carries no provider payload), and those contract-permitted values must
  # reach TaskBridge Web through the first real live observation of the
  # item — the owner's request for that eventual recovery of the permitted
  # adapter metadata a baseline leaves blank is PR #256 comment 7626494142. The
  # backfill itself stays a snapshot-only operation: it invents no
  # observations, and it never publishes note content or internal row
  # state.
  it "delivers adapter metadata the blank baseline omitted through the first live observation" do
    payload = JSON.parse(Rails.root.join("spec/fixtures/asana_task.json").read)
    item = nil
    travel_to(Time.zone.parse("2026-09-15T09:30:00Z")) do
      item = Asana::Task.create!(
        options: options.merge(service_name: "Asana", sync_started_at: "2026-10-02T10:00:00.000000Z"),
        title: "Find dog training",
        external_id: "1203526342802924",
        notes: "omnifocus_id: jU466dYHf2o\nprivate note body that must never be published",
        last_modified: Time.zone.parse("2026-09-01T10:00:00Z")
      )
    end
    item.update_columns(
      source_service_name: nil,
      source_service_instance: nil,
      source_service_type: nil,
      source_external_id: nil,
      source_url: nil,
      source_created_at: nil,
      source_updated_at: nil,
      first_observed_at: nil,
      last_observed_at: nil,
      source_metadata: nil,
      last_snapshot: nil
    )

    travel_to(Time.zone.parse("2026-10-01T12:00:00Z")) { task.invoke }
    task.reenable

    baseline = OutboxEntry.find_by(record_kind: "item")
    # The backfill publishes the persisted row's snapshot-only baseline: no
    # synthetic observations, no sync runs, and blank payload-derived
    # metadata, keyed to the row's own recorded observation time.
    aggregate_failures do
      expect(baseline.payload.fetch("metadata")).to eq({})
      expect(OutboxEntry.where(record_kind: "observation")).to be_empty
      expect(OutboxEntry.where(record_kind: "sync_run")).to be_empty
      expect(baseline.observed_at).to eq(Time.zone.parse("2026-09-15T09:30:00Z"))
      expect(baseline.payload.fetch("provenance")).to include("detected_by" => "backfill")
    end

    # Publication is enabled and the hourly sync observes the real provider
    # payload for the first time.
    item.reload
    item.asana_task = payload
    travel_to(Time.zone.parse("2026-10-02T10:00:00Z")) { item.refresh_from_external! }

    changes = OutboxEntry.where(record_kind: "observation")
                         .index_by { |entry| entry.payload.dig("change", "field") }
    # Every contract-permitted metadata key the adapter supplied on the live
    # observation must reach the consumer as a published transition — not
    # only the containment keys (`metadata.section`) the prior contract
    # observed. (Asana supplies none of the named volatile exclusions;
    # GitHub `comments_count` is the one — see the SnapshotDiff spec.)
    aggregate_failures do
      expect(change_to(changes, "metadata.section")).to eq("Bucky")
      expect(change_to(changes, "metadata.section_gid")).to eq("1203152506994884")
      expect(change_to(changes, "metadata.project_gid")).to eq("1203152506994879")
      expect(change_to(changes, "metadata.workspace_gid")).to eq("498346170860")
      expect(change_to(changes, "metadata.workspace_name")).to eq("Personal Projects")
      expect(change_to(changes, "metadata.assignee_name")).to eq("Bart Agapinan")
      expect(changes.keys).to all(match(/\A(metadata\.)?[a-z0-9_]+\z/))
    end
    # Observation-time and provenance distinctions survive: the live rows
    # carry the live observation time and sync-compare provenance, while the
    # baseline keeps its own recorded observation and backfill provenance.
    live_row = changes.values.first
    aggregate_failures do
      expect(live_row.observed_at).to eq(Time.zone.parse("2026-10-02T10:00:00Z"))
      expect(live_row.payload.fetch("observed_at")).to eq("2026-10-02T10:00:00.000000Z")
      expect(live_row.payload["provenance"]).to include(
        "detected_by" => "sync_compare", "sync_run_id" => "sync-run-20261002T100000Z-asana"
      )
      expect(baseline.observed_at).to eq(Time.zone.parse("2026-09-15T09:30:00Z"))
      expect(baseline.payload.fetch("provenance")).to include("detected_by" => "backfill", "backfilled_at" => "2026-10-01T12:00:00.000000Z")
    end
    # Nothing the contract forbids leaves with the metadata: note bodies stay
    # digest-only and no internal row state is published as metadata.
    published = OutboxEntry.all.map { |entry| entry.payload.to_json }.join
    aggregate_failures do
      expect(published).not_to include("private note body that must never be published")
      expect(published).not_to include(Base::SyncItem::DISAPPEARANCE_MARKER_KEY)
    end
  end

  it "seeds blank snapshot baselines without overwriting concurrent ones" do
    item_class = source_item_class("BackfillSnapshotBaselineItem", "OmniFocus")
    blank = existing_item(item_class, external_id: "of-blank", service_name: "OmniFocus")
    concurrent = existing_item(item_class, external_id: "of-concurrent", service_name: "OmniFocus")
    concurrent_baseline = { "version" => 1, "title" => "Concurrent baseline" }
    concurrent.update_column(:last_snapshot, concurrent_baseline)

    task.invoke

    expect(blank.reload.last_snapshot).to include("version" => 1, "entity_type" => "task")
    expect(concurrent.reload.last_snapshot).to eq(concurrent_baseline)
    # A stored baseline means the live flow (or an earlier backfill) already
    # baselined this item, so the backfill must not enqueue a row for it.
    expect(OutboxEntry.where(record_kind: "item").pluck(:external_id)).to eq(["of-blank"])
  end

  it "does not republish a baseline once live syncs have started observing the item" do
    item_class = source_item_class("BackfillRerunAfterLiveDataItem", "OmniFocus")
    item = existing_item(item_class, external_id: "of-rerun", service_name: "Omnifocus")
    travel_to(Time.zone.parse("2026-10-01T12:00:00Z")) { task.invoke }
    task.reenable
    seeded_rows = OutboxEntry.where(record_kind: "item")
    expect(seeded_rows.count).to eq(1)
    seeded_key = seeded_rows.pick(:idempotency_key)

    # Publication is enabled and the hourly sync refreshes the item: the live
    # flow advances last_observed_at (which the item key's observed_at stamp
    # embeds) and stores a richer live-published baseline. A rerun must skip
    # the item rather than mint a fresh idempotency key that replaces richer
    # live-published Web state with the payload-blank baseline.
    item.update_columns(
      last_observed_at: Time.zone.parse("2026-10-02T09:00:00Z"),
      last_snapshot: { "version" => 1, "title" => "Refreshed by the live sync" }
    )
    travel_to(Time.zone.parse("2026-10-02T10:00:00Z")) { task.invoke }

    expect(OutboxEntry.where(record_kind: "item").count).to eq(1)
    expect(OutboxEntry.where(record_kind: "item").pick(:idempotency_key)).to eq(seeded_key)
  end

  it "publishes no baseline snapshot for items without an external ID" do
    item_class = source_item_class("BackfillMissingExternalIdItem", "Omnifocus")
    existing_item(item_class, external_id: "of-identified", service_name: "Omnifocus")
    unidentified = existing_item(item_class, external_id: nil, service_name: "Omnifocus")

    task.invoke

    expect(OutboxEntry.where(record_kind: "item").pluck(:external_id)).to eq(["of-identified"])
    expect(unidentified.reload.last_snapshot).to be_nil
  end

  it "keeps the service instance a legacy double-camel service name still owns" do
    item_class = source_item_class("BackfillLegacyInstanceItem", "Github")
    legacy = item_class.create!(
      options: options.merge(service_name: "GitHub:repo-1"),
      title: "Legacy instance",
      external_id: "issue-legacy",
      notes: "Existing notes"
    )
    legacy.update_columns(
      source_service_name: "GitHub:repo-1",
      source_service_type: "Github",
      source_service_instance: nil,
      source_external_id: nil,
      first_observed_at: Time.zone.parse("2026-09-01T10:00:00Z"),
      last_observed_at: Time.zone.parse("2026-09-01T10:00:00Z"),
      source_metadata: {}
    )

    task.invoke

    expect(legacy.reload.source_service_name).to eq("GitHub:repo-1")
    expect(legacy.source_service_instance).to eq("repo-1")
  end

  it "backfills provenance without consuming a recorded disappearance" do
    item_class = source_item_class("BackfillDisappearanceItem", "Asana")
    item = existing_item(item_class, external_id: "asana-disappeared", service_name: "Asana:work")
    marker = {
      "state" => "source_deleted",
      "observed_at" => "2026-09-01T11:00:00.000000Z",
      "sync_run_id" => "sync-run-20260901T110000Z-asana"
    }
    item.update_columns(source_metadata: { Base::SyncItem::DISAPPEARANCE_MARKER_KEY => marker })

    task.invoke

    expect(item.reload.first_observed_at).to be_present
    expect(item.last_observed_at).to be_present
    expect(item.disappearance_observation).to eq(marker)
  end

  it "does not seed a diff baseline when the outbox write fails" do
    item_class = source_item_class("BackfillFailedWriteItem", "Omnifocus")
    item = existing_item(item_class, external_id: "of-failed", service_name: "Omnifocus")
    allow(OutboxEntry).to receive(:enqueue).and_wrap_original do |original, record_kind:, payload:, **context|
      raise ActiveRecord::ActiveRecordError, "simulated outbox failure" if context[:external_id] == "of-failed"

      original.call(record_kind:, payload:, **context)
    end

    expect { task.invoke }.to output(/dropping baseline snapshot for omnifocus:of-failed/).to_stderr

    expect(OutboxEntry.where(record_kind: "item")).to be_empty
    expect(item.reload.last_snapshot).to be_nil
  end

  it "publishes confirmed and inferred memberships but withholds tentative baseline mappings" do
    confirmed = SyncCollection.create!(title: "Confirmed", mapping_method: "source_sync_id", mapping_confidence: "high")
    inferred = SyncCollection.create!(title: "Inferred", mapping_method: "title_fallback", mapping_confidence: "medium")
    tentative = SyncCollection.create!(title: "Tentative", mapping_method: "title_fallback", mapping_confidence: "low")
    item_class = source_item_class("BackfillMappingItem", "Asana")
    existing_item(item_class, external_id: "confirmed-1", service_name: "Asana:work", collection: confirmed)
    existing_item(item_class, external_id: "inferred-1", service_name: "Asana:work", collection: inferred)
    existing_item(item_class, external_id: "tentative-1", service_name: "Asana:work", collection: tentative)

    task.invoke

    mappings = OutboxEntry.where(record_kind: "mapping").order(:external_id)
    expect(mappings.pluck(:external_id)).to contain_exactly("confirmed-1", "inferred-1")
    expect(mappings.map { |entry| entry.payload.fetch("mapping_confidence") }).to contain_exactly("confirmed", "inferred")
    expect(mappings).to all(have_attributes(event_type: nil))
    # A withheld membership is never published, so TaskBridge Web cannot
    # review it. It stays identifiable locally through its collection's
    # mapping labels, which is where a manual cleanup finds it.
    aggregate_failures do
      expect(tentative.reload.mapping_confidence).to eq("low")
      expect(tentative.mapping_method).to eq("title_fallback")
    end
  end

  # Verified owner decision on #222 (comments 7334970352/7334982554): the
  # dry-run summary must identify withheld low-confidence memberships with
  # counts by confidence while the backfill itself still excludes them from
  # the outbox, so the operator can review what publication will omit.
  it "previews withheld memberships with counts by confidence while the backfill still excludes them" do
    confirmed = SyncCollection.create!(title: "Confirmed", mapping_method: "source_sync_id", mapping_confidence: "high")
    tentative = SyncCollection.create!(title: "Tentative", mapping_method: "title_fallback", mapping_confidence: "low")
    item_class = source_item_class("BackfillWithheldPreviewItem", "Asana")
    existing_item(item_class, external_id: "confirmed-1", service_name: "Asana:work", collection: confirmed)
    existing_item(item_class, external_id: "tentative-1", service_name: "Asana:work", collection: tentative)

    expect { invoke_task("task_bridge:backfill_sync_provenance", "--", "--pretend") }.to output(
      "Backfill dry run: items: asana=2; mappings: confirmed=1; withheld: tentative=1; skipped: none\n"
    ).to_stdout

    task.reenable
    task.invoke

    expect(OutboxEntry.where(record_kind: "mapping").pluck(:external_id)).to eq(["confirmed-1"])
  end

  it "reports the same inferred memberships the backfill publishes for an unlabeled collection" do
    unlabeled = SyncCollection.create!(title: "Unlabeled")
    asana_class = source_item_class("BackfillInferredAsanaItem", "Asana")
    omnifocus_class = source_item_class("BackfillInferredOmnifocusItem", "Omnifocus")
    existing_item(asana_class, external_id: "asana-inferred-1", service_name: "Asana:work",
                               collection: unlabeled, title: "Same title")
    existing_item(omnifocus_class, external_id: "of-inferred-1", service_name: "Omnifocus",
                                   collection: unlabeled, title: "Same title")

    expect { invoke_task("task_bridge:backfill_sync_provenance", "--", "--pretend") }.to output(
      "Backfill dry run: items: asana=1, omnifocus=1; mappings: inferred=2; withheld: none; skipped: none\n"
    ).to_stdout

    task.reenable
    task.invoke

    expect(unlabeled.reload.mapping_confidence).to eq("medium")
    expect(OutboxEntry.where(record_kind: "mapping").order(:external_id).map { |row| row.payload.fetch("mapping_confidence") })
      .to eq(%w[inferred inferred])
  end

  it "completes partial mapping provenance without downgrading a stronger stored label" do
    partial = SyncCollection.create!(title: "Partial")
    partial.update_columns(mapping_method: "created_by_sync", mapping_confidence: "high")
    existing_item(
      source_item_class("BackfillPartialLabelItem", "Asana"),
      external_id: "partial-1", service_name: "Asana:work", collection: partial
    )
    existing_item(
      source_item_class("BackfillPartialPeerItem", "OmniFocus"),
      external_id: "partial-2", service_name: "OmniFocus", collection: partial
    )

    task.invoke
    task.reenable
    first_run = {
      established_at: partial.reload.mapping_established_at,
      observed_at: partial.mapping_last_observed_at
    }

    task.invoke

    expect(partial.reload.mapping_method).to eq("created_by_sync")
    expect(partial.mapping_confidence).to eq("high")
    expect(partial.mapping_metadata).to include("sync_item_ids")
    expect(partial.mapping_established_at).to eq(first_run[:established_at])
    expect(partial.mapping_last_observed_at).to eq(first_run[:observed_at])
    mappings = OutboxEntry.where(record_kind: "mapping")
    expect(mappings.count).to eq(2)
    expect(mappings.map { |row| row.payload.fetch("mapping_confidence") }).to all(eq("confirmed"))
    expect(mappings.map { |row| row.payload.fetch("mapping_source") }).to all(eq("created_by_sync"))
  end

  it "previews and backfills a partially labeled collection at its stored label" do
    partial = SyncCollection.create!(title: "Partial")
    partial.update_columns(mapping_method: "created_by_sync", mapping_confidence: "high")
    existing_item(
      source_item_class("BackfillPartialPreviewItem", "OmniFocus"),
      external_id: "of-partial", service_name: "OmniFocus", collection: partial
    )

    expect { invoke_task("task_bridge:backfill_sync_provenance", "--", "--pretend") }.to output(
      "Backfill dry run: items: omnifocus=1; mappings: confirmed=1; withheld: none; skipped: none\n"
    ).to_stdout
    expect(partial.reload.mapping_last_observed_at).to be_nil

    task.reenable
    task.invoke

    expect(OutboxEntry.where(record_kind: "mapping").map { |row| row.payload.fetch("mapping_confidence") })
      .to all(eq("confirmed"))
  end

  it "previews items that already carry a baseline snapshot as skipped" do
    item_class = source_item_class("BackfillPreviewBaselinedItem", "OmniFocus")
    existing_item(item_class, external_id: "of-preview-fresh", service_name: "Omnifocus")
    baselined = existing_item(item_class, external_id: "of-preview-baselined", service_name: "Omnifocus")
    live_baseline = { "version" => 1, "title" => "Live baseline" }
    baselined.update_column(:last_snapshot, live_baseline)

    # The preview derives its counts from Baseline's eligibility rules, so an
    # item the backfill would skip (its baseline is already stored) must not
    # be reported as backfillable.
    expect { invoke_task("task_bridge:backfill_sync_provenance", "--", "--pretend") }.to output(
      "Backfill dry run: items: omnifocus=1; mappings: none; withheld: none; skipped: omnifocus=1\n"
    ).to_stdout
  end

  # The preview counts and the real backfill must agree: an item the preview
  # reports as skipped is never published, so the dry run never promises a
  # baseline the backfill then withholds (or the reverse).
  it "publishes only the items the preview reports as backfillable" do
    item_class = source_item_class("BackfillPreviewParityItem", "OmniFocus")
    existing_item(item_class, external_id: "of-preview-fresh", service_name: "Omnifocus")
    baselined = existing_item(item_class, external_id: "of-preview-baselined", service_name: "Omnifocus")
    baselined.update_column(:last_snapshot, { "version" => 1, "title" => "Live baseline" })

    expect { invoke_task("task_bridge:backfill_sync_provenance", "--", "--pretend") }.to output(
      "Backfill dry run: items: omnifocus=1; mappings: none; withheld: none; skipped: omnifocus=1\n"
    ).to_stdout

    task.reenable
    task.invoke

    expect(OutboxEntry.where(record_kind: "item").pluck(:external_id)).to eq(["of-preview-fresh"])
  end

  it "runs only the dry-run report for `rake task_bridge:backfill_sync_provenance -- --pretend`" do
    confirmed = SyncCollection.create!(
      title: "Confirmed", mapping_method: "source_sync_id", mapping_confidence: "high"
    )
    inferred = SyncCollection.create!(
      title: "Inferred", mapping_method: "title_fallback", mapping_confidence: "medium"
    )
    complete = existing_item(
      source_item_class("BackfillDryRunItem", "OmniFocus"),
      external_id: "of-dry-run", service_name: "OmniFocus", collection: confirmed
    )
    inferred_item = existing_item(
      source_item_class("BackfillInferredDryRunItem", "Asana"),
      external_id: "asana-dry-run", service_name: "Asana:work", collection: inferred
    )
    incomplete = source_item_class("BackfillIncompleteItem", "Asana").create!(
      options: options.merge(service_name: "Asana"), title: "Incomplete", external_id: nil
    )
    incomplete.update_columns(first_observed_at: nil, last_observed_at: nil)
    item_states = [complete, inferred_item, incomplete].index_with do |item|
      item.attributes.slice(*provenance_and_baseline_attributes)
    end
    collection_states = [confirmed, inferred].index_with do |collection|
      collection.attributes.slice(*mapping_provenance_attributes)
    end

    expect(Thread.current[:global_options]).to be_nil
    # The documented dry run "makes no database or external-source changes",
    # so the preview path must not reach a provider either.
    expect_no_external_provider_calls

    aggregate_failures do
      expect { invoke_task("task_bridge:backfill_sync_provenance", "--", "--pretend") }.to output(
        "Backfill dry run: items: omnifocus=1, asana=1; mappings: confirmed=1, inferred=1; withheld: none; skipped: asana=1\n"
      ).to_stdout
      expect(Thread.current[:global_options]).to be_nil
      item_states.each do |item, state|
        expect(item.reload.attributes.slice(*provenance_and_baseline_attributes)).to eq(state)
      end
      collection_states.each do |collection, state|
        expect(collection.reload.attributes.slice(*mapping_provenance_attributes)).to eq(state)
      end
      expect(OutboxEntry.all).to be_empty
    end
  end

  def change_to(changes, field)
    changes[field]&.payload&.dig("change", "to")
  end

  def provenance_and_baseline_attributes
    %w[
      source_service_name source_service_instance source_service_type source_external_id source_url
      source_created_at source_updated_at first_observed_at last_observed_at source_metadata last_snapshot updated_at
    ]
  end

  def mapping_provenance_attributes
    %w[mapping_method mapping_confidence mapping_metadata mapping_established_at mapping_last_observed_at updated_at]
  end

  def invoke_task(*args)
    original_argv = ARGV.dup
    ARGV.replace(args)
    task.invoke
  ensure
    ARGV.replace(original_argv)
  end
end
