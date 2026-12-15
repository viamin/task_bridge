# frozen_string_literal: true

require "rails_helper"

RSpec.describe Outbox::SnapshotDiff do
  let(:base_snapshot) do
    {
      version: 1,
      item_key: "test_service:obs-1",
      entity_type: "task",
      source: { service_type: "test_service", service_instance: "test_service", external_id: "obs-1" },
      sync_collection_id: nil,
      observed_at: Time.zone.parse("2026-10-05T10:00:00Z"),
      title: "Buy milk",
      display_title: "Buy milk",
      status: "open",
      completed: false,
      completed_at: nil,
      is_deleted: false,
      due_at: Time.zone.parse("2026-10-06T17:00:00Z"),
      due_date: nil,
      start_at: nil,
      start_date: nil,
      source_created_at: Time.zone.parse("2026-10-01T09:00:00Z"),
      source_updated_at: Time.zone.parse("2026-10-05T09:00:00Z"),
      flagged: false,
      priority: nil,
      estimated_minutes: nil,
      project: "Errands",
      tags: %w[Home Errands],
      assignee: nil,
      notes_digest: "abc123",
      parent_item_id: nil,
      sub_item_count: 0,
      sub_item_keys: [],
      metadata: { "section" => "Today", "progress" => 0.5 }
    }
  end

  def transition(field)
    described_class.transitions(base_snapshot, yield(base_snapshot.deep_dup))
                   .find { |t| t["field"] == field }
  end

  it "returns no transitions for identical snapshots" do
    expect(described_class.transitions(base_snapshot, base_snapshot.deep_dup)).to eq([])
  end

  it "returns no transitions when either snapshot is blank" do
    expect(described_class.transitions(nil, base_snapshot)).to eq([])
    expect(described_class.transitions(base_snapshot, nil)).to eq([])
  end

  it "detects a title change" do
    expect(transition("title") { |s| s.merge(title: "Buy oat milk") })
      .to eq({ "field" => "title", "from" => "Buy milk", "to" => "Buy oat milk" })
  end

  it "detects completion as status and completed_at transitions" do
    completed_at = Time.zone.parse("2026-10-05T10:05:00Z")
    new_snapshot = base_snapshot.deep_merge(
      status: "completed",
      completed: true,
      completed_at:
    )

    transitions = described_class.transitions(base_snapshot, new_snapshot)

    expect(transitions).to contain_exactly(
      { "field" => "status", "from" => "open", "to" => "completed" },
      { "field" => "completed_at", "from" => nil, "to" => completed_at.utc.iso8601(6) }
    )
  end

  it "detects reopening as the inverse status transition" do
    reopen_snapshot = base_snapshot.deep_merge(status: "completed", completed: true)
    reopened = reopen_snapshot.deep_merge(status: "open", completed: false, completed_at: nil)

    expect(described_class.transitions(reopen_snapshot, reopened))
      .to contain_exactly({ "field" => "status", "from" => "completed", "to" => "open" })
  end

  it "compares timestamps across JSON round-trips without false transitions" do
    round_tripped = base_snapshot.deep_stringify_keys

    expect(described_class.transitions(round_tripped, base_snapshot)).to eq([])
  end

  it "reports due date changes with normalized ISO timestamps" do
    new_due = Time.zone.parse("2026-10-08T12:00:00Z")

    expect(transition("due_at") { |s| s.merge(due_at: new_due) })
      .to eq({ "field" => "due_at", "from" => "2026-10-06T17:00:00.000000Z", "to" => "2026-10-08T12:00:00.000000Z" })
  end

  it "reports tag membership changes order-insensitively" do
    expect(transition("tags") { |s| s.merge(tags: %w[Errands Home Grocery]) })
      .to eq({ "field" => "tags", "from" => %w[Errands Home], "to" => %w[Errands Grocery Home] })
  end

  it "reports changes to containment metadata fields" do
    expect(transition("metadata.section") { |s| s.deep_merge(metadata: { "section" => "Upcoming" }) })
      .to eq({ "field" => "metadata.section", "from" => "Today", "to" => "Upcoming" })
  end

  # The verified owner decision on #222 (comments 7334970352/7334982554)
  # fixed the backfill shape this rule serves: baseline item snapshots
  # only — no `snapshot_seen` rows — marked as baseline rather than
  # presented as historical change events. A persisted-row baseline
  # serializes the payload-read adapter metadata blank, and the backfill
  # must not invent it, so the first live observation is the only path
  # those values reach TaskBridge Web through. That delivery is the owner's
  # request for the eventual recovery of the permitted adapter metadata a
  # baseline serialization leaves blank (PR #256 comment 7626494142).
  # Contract-permitted adapter metadata — every key an adapter's
  # `normalized_metadata` supplies, such as Instapaper's `progress` or
  # Asana's `section_gid` — is therefore an observed field, with one named
  # exclusion: GitHub `comments_count` (see the volatile-count examples
  # below).
  it "reports changes to every adapter metadata key the snapshot carries" do
    expect(transition("metadata.progress") { |s| s.deep_merge(metadata: { "progress" => 0.9 }) })
      .to eq({ "field" => "metadata.progress", "from" => 0.5, "to" => 0.9 })
  end

  it "reports blank-to-observed metadata keys the backfill baseline serialized blank" do
    blank_baseline = base_snapshot.merge(metadata: {})

    transitions = described_class.transitions(blank_baseline, base_snapshot)

    expect(transitions).to contain_exactly(
      { "field" => "metadata.section", "from" => nil, "to" => "Today" },
      { "field" => "metadata.progress", "from" => nil, "to" => 0.5 }
    )
  end

  # The one named exclusion from the adapter-metadata rule: GitHub's
  # `comments_count` is a derived count whose every change the GitHub
  # activity path (`Github::ActivityEmitter`) already publishes as a
  # `comment_added` observation keyed by the stable event ID, so diffing
  # the count would republish the same source fact under a second key
  # shape. Its blank-baseline delivery is omitted for the same reason: the
  # count is activity data, not an undiffed task fact.
  it "ignores changes to the volatile GitHub comments count" do
    counted = base_snapshot.deep_merge(metadata: { "comments_count" => 3 })
    recounted = base_snapshot.deep_merge(metadata: { "comments_count" => 9 })

    expect(described_class.transitions(counted, recounted)).to eq([])
  end

  it "does not deliver the comments count a blank backfill baseline omitted" do
    live = base_snapshot.deep_merge(metadata: { "comments_count" => 3 })

    expect(described_class.transitions(base_snapshot, live)).to eq([])
  end

  it "reports flag, priority, project, notes digest, and parent changes" do
    aggregate_failures do
      expect(transition("flagged") { |s| s.merge(flagged: true) }).to be_present
      expect(transition("priority") { |s| s.merge(priority: "high") }).to be_present
      expect(transition("project") { |s| s.merge(project: "Home") }).to be_present
      expect(transition("notes_digest") { |s| s.merge(notes_digest: "def456") }).to be_present
      expect(transition("parent_item_id") { |s| s.merge(parent_item_id: 7) }).to be_present
      expect(transition("sub_item_count") { |s| s.merge(sub_item_count: 2) }).to be_present
    end
  end

  # Volatile, derived, identity, and provenance-only fields stay excluded so
  # re-observation without a real change emits nothing. Adapter metadata keys
  # are NOT in that set: they carry real source facts, so they diff (see the
  # adapter-metadata examples above) — except the one named volatile
  # exclusion, GitHub `comments_count`, which the GitHub activity path
  # already publishes per event.
  it "ignores volatile, derived, and provenance-only fields" do
    new_snapshot = base_snapshot.deep_merge(
      observed_at: Time.zone.parse("2026-10-05T11:00:00Z"),
      sync_collection_id: 84,
      source_updated_at: Time.zone.parse("2026-10-05T10:59:00Z"),
      source_created_at: Time.zone.parse("2026-09-01T09:00:00Z")
    )

    expect(described_class.transitions(base_snapshot, new_snapshot)).to eq([])
  end

  it "ignores derived display and lifecycle mirror fields" do
    new_snapshot = base_snapshot.deep_merge(display_title: "buy milk", completed: true, status: "open")

    expect(described_class.transitions(base_snapshot, new_snapshot)).to eq([])
  end
end
