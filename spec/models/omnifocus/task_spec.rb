# frozen_string_literal: true

# == Schema Information
#
# Table name: sync_items
#
#  id                 :integer          not null, primary key
#  completed          :boolean
#  completed_at       :datetime
#  completed_on       :datetime
#  due_at             :datetime
#  due_date           :datetime
#  flagged            :boolean
#  item_type          :string
#  last_modified      :datetime
#  notes              :string
#  start_at           :datetime
#  start_date         :datetime
#  status             :string
#  title              :string
#  type               :string
#  url                :string
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  external_id        :string
#  parent_item_id     :integer
#  sync_collection_id :integer
#
# Indexes
#
#  index_sync_items_on_parent_item_id      (parent_item_id)
#  index_sync_items_on_sync_collection_id  (sync_collection_id)
#
# Foreign Keys
#
#  parent_item_id      (parent_item_id => sync_items.id)
#  sync_collection_id  (sync_collection_id => sync_collections.id)
#
require "rails_helper"

RSpec.describe "Omnifocus::Task" do
  include ActiveSupport::Testing::TimeHelpers

  let(:service) { Omnifocus::Service.new }
  let(:task) { Omnifocus::Task.new(omnifocus_task: properties) }
  let(:id) { SecureRandom.alphanumeric(11) }
  let(:name) { Faker::Lorem.sentence }
  let(:notes) { "notes" }
  let(:completed) { [true, false].sample }
  let(:containing_project) { "Folder:Project" }
  let(:tasks) { [] }
  let(:tags) { [] }
  let(:defer_date) { nil }
  let(:due_date) { nil }
  let(:defer_initial_read) { false }
  let(:properties) do
    OpenStruct.new({
      id_: id,
      name:,
      completed:,
      note: notes,
      containing_project:,
      defer_date:,
      due_date:,
      tags: tags.map { |tag| OpenStruct.new({ name: tag }) },
      tasks:
    }.compact)
  end

  before do
    task.read_original unless defer_initial_read
  end

  it_behaves_like "sync_item" do
    let(:item) { task }
  end

  it_behaves_like "normalized_snapshot" do
    let(:item) { task }
  end

  context "with time-related tags" do
    around do |example|
      travel_to(Time.zone.local(2026, 4, 8, 10, 30)) { example.run }
    end

    shared_examples "a calendar range" do |start_date, end_date|
      it "uses the tag range for missing defer and due dates" do
        expect(task.start_date).to eq(start_date.call)
        expect(task.due_date).to eq(end_date.call.change(usec: 999_999))
      end
    end

    {
      "Today" => ["2026-04-08 00:00:00", "2026-04-08 23:59:59"],
      "Tomorrow" => ["2026-04-09 00:00:00", "2026-04-09 23:59:59"],
      "This Week" => ["2026-04-06 00:00:00", "2026-04-10 23:59:59"],
      "Next Week" => ["2026-04-13 00:00:00", "2026-04-17 23:59:59"],
      "This Month" => ["2026-04-01 00:00:00", "2026-04-30 23:59:59"],
      "Next Month" => ["2026-05-01 00:00:00", "2026-05-31 23:59:59"]
    }.each do |tag, (start_time, end_time)|
      context "with the #{tag.inspect} tag" do
        let(:tags) { [tag] }

        include_examples "a calendar range", -> { Time.zone.parse(start_time) }, -> { Time.zone.parse(end_time).end_of_day }
      end
    end

    context "with a weekday tag" do
      let(:tags) { ["Wednesday"] }

      include_examples "a calendar range", -> { Time.zone.parse("2026-04-08 00:00:00") }, -> { Time.zone.parse("2026-04-08").end_of_day }
    end

    context "with a weekday tag after its occurrence this week" do
      let(:tags) { ["Monday"] }

      include_examples "a calendar range", -> { Time.zone.parse("2026-04-13 00:00:00") }, -> { Time.zone.parse("2026-04-13").end_of_day }
    end

    context "with a weekend weekday tag" do
      let(:tags) { ["Saturday"] }

      include_examples "a calendar range", -> { Time.zone.parse("2026-04-11 00:00:00") }, -> { Time.zone.parse("2026-04-11").end_of_day }
    end

    context "with both weekend weekday tags" do
      let(:tags) { %w[Saturday Sunday] }
      let(:defer_initial_read) { true }

      it "warns about the conflict and discards the tag-derived dates" do
        expect { task.read_original }.to output(/conflict/i).to_stderr

        expect(task.start_date).to be_nil
        expect(task.due_date).to be_nil
        expect(task.tags).to eq(tags)
      end
    end

    context "with the current month tag" do
      let(:tags) { ["04 - April"] }

      include_examples "a calendar range", -> { Time.zone.parse("2026-04-01 00:00:00") }, -> { Time.zone.parse("2026-04-30").end_of_day }
    end

    context "with an elapsed month tag" do
      let(:tags) { ["01 - January"] }

      include_examples "a calendar range", -> { Time.zone.parse("2027-01-01 00:00:00") }, -> { Time.zone.parse("2027-01-31").end_of_day }
    end

    context "with a month tag later in the current year" do
      let(:tags) { ["12 - December"] }

      include_examples "a calendar range", -> { Time.zone.parse("2026-12-01 00:00:00") }, -> { Time.zone.parse("2026-12-31").end_of_day }
    end

    # Tags documented by the scheduling article behind #107 but excluded from
    # the supported vocabulary by the owner decisions recorded on that issue.
    # They must never produce a scheduling window.
    ["This Weekend", "This Quarter", "Next Quarter", "Q1", "Q2", "Q3", "Q4", "Q1 2026", "This Year", "Next Year", "Someday"].each do |tag|
      context "with the #{tag.inspect} tag outside the supported vocabulary" do
        let(:tags) { [tag] }

        it "derives no scheduling window and retains the tag" do
          expect(task.start_date).to be_nil
          expect(task.due_date).to be_nil
          expect(task.tags).to eq(tags)
        end
      end
    end

    context "with a supported date tag and the unsupported This Weekend tag" do
      let(:tags) { ["Next Week", "This Weekend"] }

      it "applies only the supported tag range" do
        expect(task.start_date).to eq(Time.zone.parse("2026-04-13 00:00:00"))
        expect(task.due_date).to eq(Time.zone.parse("2026-04-17").end_of_day.change(usec: 999_999))
        expect(task.tags).to eq(tags)
      end
    end

    context "with compatible date tags" do
      let(:tags) { ["Next Week", "This Month"] }

      include_examples "a calendar range", -> { Time.zone.parse("2026-04-13 00:00:00") }, -> { Time.zone.parse("2026-04-17").end_of_day }
    end

    context "with explicit dates and a date tag" do
      let(:tags) { ["Next Week"] }
      let(:defer_date) { Time.zone.parse("2026-04-14 09:00:00") }
      let(:due_date) { Time.zone.parse("2026-04-16 17:00:00") }

      it "preserves each explicit date" do
        expect(task.start_date).to eq(defer_date)
        expect(task.due_date).to eq(due_date)
      end
    end

    context "with an explicit defer date and a date tag" do
      let(:tags) { ["Next Week"] }
      let(:defer_date) { Time.zone.parse("2026-04-14 09:00:00") }

      it "uses the tag only for the missing due date" do
        expect(task.start_date).to eq(defer_date)
        expect(task.due_date).to eq(Time.zone.parse("2026-04-17").end_of_day.change(usec: 999_999))
      end
    end

    context "with an explicit due date and a date tag" do
      let(:tags) { ["Next Week"] }
      let(:due_date) { Time.zone.parse("2026-04-16 17:00:00") }

      it "uses the tag only for the missing defer date" do
        expect(task.start_date).to eq(Time.zone.parse("2026-04-13 00:00:00"))
        expect(task.due_date).to eq(due_date)
      end
    end

    context "when syncing a date-tagged task to configured targets" do
      let(:tags) { ["Next Week"] }

      it "preserves each derived field in targets that support it" do
        expect(Asana::Task.from_external(task)).to include(due_on: "2026-04-17")
        expect(Reclaim::Task.from_external(task)).to include(
          due: Time.zone.parse("2026-04-17").end_of_day.change(usec: 999_999).iso8601,
          snoozeUntil: Time.zone.parse("2026-04-13 00:00:00").iso8601
        )
      end
    end

    context "when a previously synced date becomes ambiguous because tags conflict" do
      let(:tags) { ["Today"] }

      before { task.options = { primary: "Omnifocus" } }

      def read_conflicting_dates(defer_date: nil, due_date: nil)
        properties.tags = ["Today", "Next Week"].map { |name| OpenStruct.new(name:) }
        properties.defer_date = defer_date
        properties.due_date = due_date
        expect { task.read_original }.to output(/conflict/i).to_stderr
      end

      it "sends explicit clears on the second sync after sending derived dates on the first" do
        expect(Asana::Task.from_external(task, update: true)).to include(due_on: "2026-04-08")
        expect(Reclaim::Task.from_external(task, update: true)).to include(due: a_kind_of(String), snoozeUntil: a_kind_of(String))
        expect(GoogleTasks::Task.from_external(task, update: true)).to include(due: Date.new(2026, 4, 8).rfc3339)

        read_conflicting_dates

        expect(Asana::Task.from_external(task, update: true)).to include(due_on: nil)
        expect(Reclaim::Task.from_external(task, update: true)).to include(due: nil, snoozeUntil: nil)
        expect(GoogleTasks::Task.from_external(task, update: true)).to include(due: nil)
        expect(Asana::Task.from_external(task)).not_to have_key(:due_on)
      end

      it "keeps an explicit primary due date while clearing the absent defer date" do
        explicit_due = Time.zone.local(2026, 4, 10, 17)
        read_conflicting_dates(due_date: explicit_due)

        expect(Reclaim::Task.from_external(task, update: true)).to include(due: explicit_due.iso8601, snoozeUntil: nil)
        expect(Asana::Task.from_external(task, update: true)).to include(due_on: "2026-04-10")
      end

      it "omits the field when the primary due date was unavailable" do
        read_conflicting_dates
        allow(properties).to receive(:due_date).and_raise(make_stale_reference_error)
        expect { task.read_original }.to output(/conflict/i).to_stderr

        expect(Asana::Task.from_external(task, update: true)).not_to have_key(:due_on)
        expect(Reclaim::Task.from_external(task, update: true)).not_to have_key(:due)
      end

      it "does not clear dates when OmniFocus is secondary" do
        task.options = { primary: "Asana" }
        read_conflicting_dates

        expect(Asana::Task.from_external(task, update: true)).not_to have_key(:due_on)
      end
    end

    context "with conflicting date tags" do
      let(:tags) { ["Today", "Next Week"] }
      let(:defer_initial_read) { true }

      it "warns about the conflict and discards the tag-derived dates" do
        expect { task.read_original }.to output(/conflict/i).to_stderr

        expect(task.start_date).to be_nil
        expect(task.due_date).to be_nil
        expect(task.tags).to eq(tags)
      end
    end

    context "with conflicting date tags and an explicit defer date" do
      let(:tags) { ["Today", "Next Week"] }
      let(:defer_date) { Time.zone.parse("2026-04-09 09:00:00") }
      let(:defer_initial_read) { true }

      it "keeps the explicit defer date and discards the tag-derived due date" do
        expect { task.read_original }.to output(/conflict/i).to_stderr

        expect(task.start_date).to eq(defer_date)
        expect(task.due_date).to be_nil
        expect(task.tags).to eq(tags)
      end
    end

    context "with conflicting date tags and an explicit due date" do
      let(:tags) { ["Today", "Next Week"] }
      let(:due_date) { Time.zone.parse("2026-04-09 17:00:00") }
      let(:defer_initial_read) { true }

      it "keeps the explicit due date and discards the tag-derived defer date" do
        expect { task.read_original }.to output(/conflict/i).to_stderr

        expect(task.start_date).to be_nil
        expect(task.due_date).to eq(due_date)
        expect(task.tags).to eq(tags)
      end
    end

    context "with conflicting date tags and explicit dates" do
      let(:tags) { ["Today", "Next Week"] }
      let(:defer_date) { Time.zone.parse("2026-04-09 09:00:00") }
      let(:due_date) { Time.zone.parse("2026-04-09 17:00:00") }
      let(:defer_initial_read) { true }

      it "preserves each explicit date while discarding the tag-derived range" do
        expect { task.read_original }.to output(/conflict/i).to_stderr

        expect(task.start_date).to eq(defer_date)
        expect(task.due_date).to eq(due_date)
        expect(task.tags).to eq(tags)
      end
    end
  end

  context "when tags are nil" do
    let(:tags) { [] }
    let(:task_with_nil_tags) { Omnifocus::Task.new(omnifocus_task: properties) }

    before do
      task_with_nil_tags.instance_variable_set(:@tags, nil)
      allow(task_with_nil_tags).to receive(:options).and_return({ uses_personal_tags: true, personal_tags: ["Personal"] })
    end

    it "personal? returns false without raising" do
      expect { task_with_nil_tags.personal? }.not_to raise_error
      expect(task_with_nil_tags.personal?).to be false
    end
  end

  context "when sub_items is nil" do
    let(:tasks) { nil }
    let(:nil_sub_task) { Omnifocus::Task.new(omnifocus_task: OpenStruct.new({ id_: "sub_nil", name: "SubNil", completed: false, note: "", tasks: nil })) }

    it "sub_item_count defaults to 0 instead of nil" do
      nil_sub_task.read_original
      expect(nil_sub_task.sub_item_count).to eq(0)
    end
  end

  context "when a sub_item reference goes stale while reading the id" do
    let(:stale_id) do
      double("StaleSubItemId").tap do |id|
        allow(id).to receive(:get).and_raise(make_stale_reference_error(command: "id_.get"))
      end
    end
    let(:stale_sub_item) { OpenStruct.new(id_: stale_id) }
    let(:valid_sub_item) do
      OpenStruct.new(
        id_: "sub_ok",
        name: "Sub task",
        completed: false,
        note: "",
        containing_project: "",
        tags: [],
        tasks: [],
        modification_date: Time.current
      )
    end
    let(:tasks) { [stale_sub_item, valid_sub_item] }

    it "skips the stale sub_item" do
      expect(task.sub_items.map(&:external_id)).to eq(["sub_ok"])
      expect(task.sub_item_count).to eq(1)
    end
  end

  context "with metadata-only reads" do
    let(:metadata_task_data) do
      double(
        "OmnifocusMetadataTask",
        id_: "metadata-task",
        name: "Metadata task",
        completed: false,
        completion_date: nil,
        modification_date: Time.current,
        note: ""
      )
    end
    let(:metadata_task) { Omnifocus::Task.new(omnifocus_task: metadata_task_data) }

    it "does not read project, tags, due date, or sub-items" do
      metadata_task.read_original(only_modified_dates: true)

      expect(metadata_task.external_id).to eq("metadata-task")
      expect(metadata_task.title).to eq("Metadata task")
      expect(metadata_task.sub_items).to eq([])
      expect(metadata_task.sub_item_count).to eq(0)
    end
  end

  describe "#patch_external_attributes" do
    let(:transport) { instance_double(Omnifocus::Web::Client::Transport, update_item: true) }
    let(:reference) do
      Omnifocus::Web::Client::Reference.new(
        {
          id_: id,
          name: name,
          note: notes,
          defer_date: nil,
          completed: completed,
          modification_date: Time.current
        },
        transport:
      )
    end

    before do
      allow(task).to receive(:original_task).and_return(reference)
    end

    it "writes sync metadata through the web reference setters" do
      start_date = Time.zone.parse("2026-07-30 12:00:00 UTC")

      task.patch_external_attributes(notes: "Updated note", title: "Updated title", start_date:)

      expect(transport).to have_received(:update_item).with(reference:, attributes: { note: "Updated note" })
      expect(transport).to have_received(:update_item).with(reference:, attributes: { name: "Updated title" })
      expect(transport).to have_received(:update_item).with(reference:, attributes: { defer_date: start_date })
    end
  end

  describe "#original_task" do
    let(:task_ref) { double("TaskRef", id_: double(get: id)) }
    let(:task_service) { instance_double(Omnifocus::Service) }

    before do
      allow(task).to receive(:service).and_return(task_service)
      allow(task).to receive(:options).and_return({ tags: ["TaskBridge"] })
      task.instance_variable_set(:@tags, nil)
    end

    it "falls back to configured sync tags when persisted tags are not hydrated yet" do
      expect(task_service).to receive(:tagged_tasks).with(["TaskBridge"]).and_return([task_ref])

      expect(task.original_task).to eq(task_ref)
    end
  end
end
