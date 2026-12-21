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
  let(:third_item_class) do
    stub_const("SyncBackfillPreviewSpecTestServiceItem", Class.new(Base::SyncItem) do
      def self.attribute_map
        {}
      end

      def provider
        "TestService"
      end

      def external_data
        {}
      end
    end)
  end

  before do
    item_class
    other_item_class
    third_item_class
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
        "Backfill dry run: items: asana=1, omnifocus=1; mappings: none; withheld: none; skipped: none\n"
      ).to_stdout
    end

    it "reports an item without an external ID as skipped" do
      existing_item(external_id: "asana-1")
      item_class.create!(title: "Unidentified", notes: "Existing notes")

      expect { described_class.run! }.to output(
        "Backfill dry run: items: asana=1; mappings: none; withheld: none; skipped: asana=1\n"
      ).to_stdout
    end

    # The preview derives its counts from Baseline's eligibility rules, so an
    # item the backfill would skip (its baseline is already stored) must not
    # be reported as backfillable.
    it "reports an item that already carries a baseline snapshot as skipped" do
      baselined = existing_item(external_id: "asana-baselined")
      baselined.update_column(:last_snapshot, { "version" => 1, "title" => "Live baseline" })

      expect { described_class.run! }.to output(
        "Backfill dry run: items: none; mappings: none; withheld: none; skipped: asana=1\n"
      ).to_stdout
    end

    it "keeps the backfillable and skipped counts apart for the same service" do
      backfillable = existing_item(external_id: "asana-1")
      baselined = existing_item(external_id: "asana-baselined")
      baselined.update_column(:last_snapshot, { "version" => 1, "title" => "Live baseline" })

      expect { described_class.run! }.to output(
        "Backfill dry run: items: asana=1; mappings: none; withheld: none; skipped: asana=1\n"
      ).to_stdout
      expect(backfillable.reload.last_snapshot).to be_nil
    end

    def member_in(collection, external_id:)
      item_class.create!(
        title: "Member #{external_id}",
        external_id:,
        notes: "Existing notes",
        sync_collection: collection
      )
    end

    # Verified owner decision on #222 (comments 7334970352/7334982554):
    # low-confidence (tentative) memberships are withheld from publication,
    # but the dry-run summary must identify them with counts by confidence so
    # the operator can see what the backfill will omit before running it.
    # A collection holds at most one member per source service (partial unique
    # index on sync_collection_id and source_service_name), so the two
    # withheld memberships live in separate low-confidence collections.
    it "identifies withheld low-confidence memberships with counts by confidence" do
      first = SyncCollection.create!(title: "Tentative", mapping_method: "title_fallback", mapping_confidence: "low")
      second = SyncCollection.create!(title: "Tentative too", mapping_method: "title_fallback", mapping_confidence: "low")
      member_in(first, external_id: "asana-1")
      member_in(second, external_id: "asana-2")

      expect { described_class.run! }.to output(
        "Backfill dry run: items: asana=2; mappings: none; withheld: tentative=2; skipped: none\n"
      ).to_stdout
    end

    it "reports eligible and withheld mappings together with counts by confidence" do
      confirmed = SyncCollection.create!(title: "Confirmed", mapping_method: "source_sync_id", mapping_confidence: "high")
      tentative = SyncCollection.create!(title: "Tentative", mapping_method: "title_fallback", mapping_confidence: "low")
      member_in(confirmed, external_id: "asana-1")
      member_in(tentative, external_id: "asana-2")

      expect { described_class.run! }.to output(
        "Backfill dry run: items: asana=2; mappings: confirmed=1; withheld: tentative=1; skipped: none\n"
      ).to_stdout
    end

    # The operator-facing example the backfill guide documents
    # (docs/taskbridge-web-backfill.md): one confirmed mapping and two
    # withheld tentative memberships preview as `mappings: confirmed=1;
    # withheld: tentative=2`. The guide quotes that report, so the example
    # it quotes has to be the report the preview actually prints.
    it "previews the documented confirmed-and-withheld example" do
      confirmed = SyncCollection.create!(title: "Confirmed", mapping_method: "source_sync_id", mapping_confidence: "high")
      first_tentative = SyncCollection.create!(title: "First tentative", mapping_method: "title_fallback", mapping_confidence: "low")
      second_tentative = SyncCollection.create!(title: "Second tentative", mapping_method: "title_fallback", mapping_confidence: "low")
      member_in(confirmed, external_id: "asana-1")
      member_in(first_tentative, external_id: "asana-2")
      member_in(second_tentative, external_id: "asana-3")

      expect { described_class.run! }.to output(
        "Backfill dry run: items: asana=3; mappings: confirmed=1; withheld: tentative=2; skipped: none\n"
      ).to_stdout
    end

    # A collection whose confidence the provenance backfill is about to infer
    # as `low` (one member, no stored label) is withheld too, and the preview
    # must report it exactly as the backfill will treat it.
    it "reports a collection inferred to low confidence as withheld" do
      unlabeled = SyncCollection.create!(title: "Unlabeled")
      member_in(unlabeled, external_id: "asana-1")

      expect { described_class.run! }.to output(
        "Backfill dry run: items: asana=1; mappings: none; withheld: tentative=1; skipped: none\n"
      ).to_stdout
    end

    # The preview receives the association in a different order than the
    # backfill's database query below. Both must still choose the oldest
    # peer's unqualified Asana key, so an operator's dry run describes the
    # same source identity and publishable mapping the backfill records.
    it "matches the backfill when a collection's members are returned in reverse order" do
      collection = SyncCollection.create!(title: "Conflicting Asana instances")
      asana = member_in(collection, external_id: "asana-456")
      omnifocus = other_item_class.create!(
        title: "OmniFocus peer",
        external_id: "of-456",
        notes: "asana_id: asana-456",
        sync_collection: collection
      )
      test_service = third_item_class.create!(
        title: "TestService peer",
        external_id: "test-456",
        notes: "asana_work_id: asana-456",
        sync_collection: collection
      )
      asana.update_columns(
        source_service_name: nil,
        source_service_instance: nil,
        source_service_type: nil,
        source_external_id: nil,
        source_metadata: nil
      )
      allow_any_instance_of(SyncCollection).to receive(:sync_items).and_wrap_original do |original|
        original.call.order(id: :desc).to_a
      end

      preview_members = SyncBackfill::SourceProvenance.members_in_inference_order(collection)
      preview_peer_notes = preview_members.map { |member| [member.id, member.notes] }
      expect(preview_members).to eq([asana, omnifocus, test_service])
      expect(Base::SyncItem.inferred_service_name_for(asana, peer_notes: preview_peer_notes)).to eq("Asana")

      expect { described_class.run! }.to output(
        "Backfill dry run: items: asana=1, omnifocus=1, test_service=1; mappings: confirmed=3; withheld: none; skipped: none\n"
      ).to_stdout

      SyncBackfill::SourceProvenance.run!

      aggregate_failures do
        expect(asana.reload.source_service_name).to eq("Asana")
        expect(collection.reload.mapping_confidence).to eq("high")
      end
    end

    # Withholding is a confidence decision about publishable members, so the
    # withheld counts mirror the eligible counts' member rule: a member
    # without an external ID is not publishable at any confidence and is
    # never counted as withheld. The unidentified member comes from a second
    # service because a collection holds at most one member per source
    # service (partial unique index on sync_collection_id and
    # source_service_name).
    it "does not count an unidentified member as withheld" do
      tentative = SyncCollection.create!(title: "Tentative", mapping_method: "title_fallback", mapping_confidence: "low")
      member_in(tentative, external_id: "asana-1")
      other_item_class.create!(title: "Unidentified member", notes: "Existing notes", sync_collection: tentative)

      expect { described_class.run! }.to output(
        "Backfill dry run: items: asana=1; mappings: none; withheld: tentative=1; skipped: omnifocus=1\n"
      ).to_stdout
    end
  end
end
