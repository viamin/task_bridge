# frozen_string_literal: true

require "rails_helper"

RSpec.describe SyncBackfill::Baseline do
  include ActiveSupport::Testing::TimeHelpers

  let(:backfilled_at) { Time.zone.parse("2026-10-01T12:00:00Z") }
  # The observation time the persisted item already records (#222): it must
  # reach the baseline row and payload untouched, staying distinct from the
  # backfill run time above.
  let(:observed_at) { Time.zone.parse("2026-09-15T09:30:00Z") }
  let(:item_class) do
    stub_const("SyncBackfillBaselineSpecItem", Class.new(Base::SyncItem) do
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
  # A row written by an older deployment, whose service name still carries
  # the legacy double-camel spelling.
  let(:legacy_item_class) do
    stub_const("SyncBackfillBaselineSpecLegacyItem", Class.new(Base::SyncItem) do
      def self.attribute_map
        {}
      end

      def provider
        "GitHub"
      end

      def external_data
        {}
      end
    end)
  end

  before do
    item_class
    legacy_item_class
  end

  def existing_item(external_id:, service_name: "Asana", klass: item_class)
    # Created under travel so the item carries the observation provenance an
    # established deployment already holds (#222): a recorded
    # first/last_observed_at that predates the backfill run.
    travel_to(observed_at) do
      klass.create!(
        source_service_name: service_name,
        title: "Existing #{external_id}",
        external_id:,
        notes: "Existing notes",
        last_modified: Time.zone.parse("2026-09-01T10:00:00Z")
      )
    end
  end

  describe ".run!" do
    it "seeds a baseline snapshot and publishes it for an item that has none" do
      item = existing_item(external_id: "asana-1")

      described_class.run!(backfilled_at:)

      row = OutboxEntry.find_by(record_kind: "item")
      aggregate_failures do
        # An unnamed service publishes the permanent `<service_type>:default`
        # instance (#222 owner decision), the same identity the live
        # observation path publishes.
        expect(row).to have_attributes(
          service_type: "asana", service_instance: "asana:default", external_id: "asana-1"
        )
        # #222 the required observation timestamp is when the deployment last
        # observed the item — never the backfill run time: the outbox column
        # and the published payload field both carry the observation, while
        # only provenance.backfilled_at records the run that seeded the row.
        expect(row.observed_at).to eq(observed_at)
        expect(row.payload.fetch("observed_at")).to eq("2026-09-15T09:30:00.000000Z")
        expect(row.payload.fetch("observed_at")).not_to eq(row.payload.dig("provenance", "backfilled_at"))
        expect(row.payload.fetch("item_key")).to eq(item.item_key)
        expect(row.payload.fetch("provenance")).to include(
          "detected_by" => "backfill", "backfilled_at" => "2026-10-01T12:00:00.000000Z"
        )
        expect(item.reload.last_snapshot).to include("version" => 1, "entity_type" => "task")
      end
    end

    # #222 baselines must correlate with every live row the publication flow
    # publishes for the same item, so the backfill never mints a backfill-only
    # identity: it publishes exactly what the live path resolves to.
    it "publishes the identity and item_key the live publication flow uses" do
      item = existing_item(external_id: "asana-1", service_name: "Asana:work")

      described_class.run!(backfilled_at:)
      baseline = OutboxEntry.find_by(record_kind: "item")
      Outbox::ObservationEmitter.emit_for_item(item.reload, previous_snapshot: nil)
      observation = OutboxEntry.find_by(record_kind: "observation")

      aggregate_failures do
        expect(baseline).to have_attributes(
          service_type: observation.service_type,
          service_instance: observation.service_instance,
          external_id: observation.external_id
        )
        expect(baseline.payload.fetch("item_key")).to eq(observation.payload.fetch("item_key"))
        expect(baseline.payload.fetch("source")).to eq(observation.payload.fetch("source"))
        expect(baseline.payload.fetch("item_key")).to eq(item.item_key)
      end
    end

    # Rerun safety (#222): an item that already carries a baseline snapshot —
    # seeded by an earlier backfill run or stored by a live sync once
    # publication is enabled — must not be published again. A fresh row would
    # mint a new idempotency key and replace richer live-published state with
    # the backfill's payload-blank baseline.
    it "skips an item that already carries a baseline snapshot" do
      item = existing_item(external_id: "asana-baselined")
      live_baseline = { "version" => 1, "title" => "Refreshed by the live sync" }
      item.update_column(:last_snapshot, live_baseline)

      described_class.run!(backfilled_at:)

      expect(OutboxEntry.where(record_kind: "item")).to be_empty
      expect(item.reload.last_snapshot).to eq(live_baseline)
    end

    it "publishes no baseline for an item without an external ID" do
      existing_item(external_id: "asana-1")
      unidentified = item_class.create!(title: "Unidentified", notes: "Existing notes")

      described_class.run!(backfilled_at:)

      expect(OutboxEntry.where(record_kind: "item").pluck(:external_id)).to eq(["asana-1"])
      expect(unidentified.reload.last_snapshot).to be_nil
    end

    # TaskBridge Web correlates rows by the published item key, so a row
    # stored with a legacy spelling of its service name must publish the
    # canonical key a canonically spelled row publishes — otherwise Web
    # treats the two spellings of one item as unrelated items.
    it "publishes the canonical item key for a row stored with a legacy service spelling" do
      legacy_item = existing_item(external_id: "issue-1", service_name: "GitHub:repo-1", klass: legacy_item_class)

      described_class.run!(backfilled_at:)

      row = OutboxEntry.find_by(record_kind: "item")
      aggregate_failures do
        expect(row.payload.fetch("item_key")).to eq("github_repo_1:issue-1")
        expect(row.payload.fetch("item_key")).to eq(legacy_item.item_key)
        expect(row.service_type).to eq("github")
        expect(row.service_instance).to eq("github:repo-1")
      end
    end

    it "publishes no second baseline when the backfill is rerun" do
      item = existing_item(external_id: "asana-1")

      described_class.run!(backfilled_at:)
      described_class.run!(backfilled_at: backfilled_at + 1.day)

      rows = OutboxEntry.where(record_kind: "item")
      aggregate_failures do
        expect(rows.count).to eq(1)
        expect(rows.pick(:service_instance)).to eq("asana:default")
        expect(rows.pick(:payload)["item_key"]).to eq(item.item_key)
      end
    end
  end
end
