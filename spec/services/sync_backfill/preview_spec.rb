# frozen_string_literal: true

require "rails_helper"

RSpec.describe SyncBackfill::Preview do
  let(:item_class) do
    stub_const("SyncBackfillPreviewSpecItem", Class.new(Base::SyncItem) do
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
    stub_const("SyncBackfillPreviewSpecOmnifocusItem", Class.new(Base::SyncItem) do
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
    item_class
    other_item_class
  end

  def existing_item(external_id:)
    item_class.create!(
      title: "Existing #{external_id}",
      external_id:,
      notes: "Existing notes",
      last_modified: Time.zone.parse("2026-09-01T10:00:00Z")
    )
  end

  describe ".run!" do
    it "counts backfillable items per service" do
      existing_item(external_id: "asana-1")
      other_item_class.create!(title: "Existing of-1", external_id: "of-1", notes: "Existing notes")

      expect { described_class.run! }.to output(
        "Backfill dry run: items: asana=1, omnifocus=1; mappings: none; skipped: none\n"
      ).to_stdout
    end

    it "reports an item without an external ID as skipped" do
      existing_item(external_id: "asana-1")
      item_class.create!(title: "Unidentified", notes: "Existing notes")

      expect { described_class.run! }.to output(
        "Backfill dry run: items: asana=1; mappings: none; skipped: asana=1\n"
      ).to_stdout
    end

    # The preview derives its counts from Baseline's eligibility rules, so an
    # item the backfill would skip (its baseline is already stored) must not
    # be reported as backfillable.
    it "reports an item that already carries a baseline snapshot as skipped" do
      baselined = existing_item(external_id: "asana-baselined")
      baselined.update_column(:last_snapshot, { "version" => 1, "title" => "Live baseline" })

      expect { described_class.run! }.to output(
        "Backfill dry run: items: none; mappings: none; skipped: asana=1\n"
      ).to_stdout
    end

    it "keeps the backfillable and skipped counts apart for the same service" do
      backfillable = existing_item(external_id: "asana-1")
      baselined = existing_item(external_id: "asana-baselined")
      baselined.update_column(:last_snapshot, { "version" => 1, "title" => "Live baseline" })

      expect { described_class.run! }.to output(
        "Backfill dry run: items: asana=1; mappings: none; skipped: asana=1\n"
      ).to_stdout
      expect(backfillable.reload.last_snapshot).to be_nil
    end
  end
end
