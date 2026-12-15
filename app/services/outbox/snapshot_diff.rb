# frozen_string_literal: true

module Outbox
  # Diffs the previously published normalized snapshot against the newly
  # observed one and yields the single-field transitions the observation
  # contract publishes (RDR #215: one row per transition). Only fields that
  # carry meaningful task facts are compared: identity, provenance-only, and
  # mapping-owned fields are excluded so re-observation never emits noise,
  # and sync-note metadata never leaks into the diff because notes are
  # compared via their metadata-stripped digest.
  class SnapshotDiff
    OBSERVED_FIELDS = %w[
      title
      status
      completed_at
      due_at
      due_date
      start_at
      start_date
      flagged
      priority
      estimated_minutes
      project
      tags
      assignee
      notes_digest
      parent_item_id
      sub_item_count
      sub_item_keys
    ].freeze

    # Adapter metadata is observed as a whole: every key an adapter's
    # `normalized_metadata` supplies is a contract-permitted source fact, so
    # the first live observation after a backfill delivers the values the
    # backfill's payload-blank baseline left out (the owner's request for
    # eventual recovery of permitted adapter metadata, PR #256 comment
    # 7626494142). The named exclusions are volatile counts another
    # publication path already delivers per event, so diffing them would
    # republish the same source fact under a second key shape.
    EXCLUDED_METADATA_FIELDS = %w[comments_count].freeze

    def self.transitions(previous_snapshot, new_snapshot)
      return [] if previous_snapshot.blank? || new_snapshot.blank?

      previous = previous_snapshot.deep_stringify_keys
      current = new_snapshot.deep_stringify_keys
      observed_field_names(previous, current).filter_map do |field|
        from = normalize(field_value(previous, field))
        to = normalize(field_value(current, field))
        next if from == to

        { "field" => field, "from" => from, "to" => to }
      end
    end

    # The observed field names for a pair of snapshots: the common fields plus
    # every metadata key either snapshot carries. The union keeps a key that
    # only one side has observable, so a baseline that serialized the key
    # blank reports it as a transition once the source supplies it.
    def self.observed_field_names(previous_snapshot, new_snapshot)
      OBSERVED_FIELDS + observed_metadata_fields(previous_snapshot, new_snapshot).map { |field| "metadata.#{field}" }
    end

    def self.observed_metadata_fields(previous_snapshot, new_snapshot)
      (metadata_fields(previous_snapshot) | metadata_fields(new_snapshot)) - EXCLUDED_METADATA_FIELDS
    end

    def self.metadata_fields(snapshot)
      metadata = snapshot["metadata"]
      return [] unless metadata.is_a?(Hash)

      metadata.keys.map(&:to_s)
    end

    class << self
      private

      def field_value(snapshot, field)
        return snapshot.dig("metadata", field.delete_prefix("metadata.")) if field.start_with?("metadata.")

        snapshot[field]
      end

      # Values must compare identically whether they were just read from a
      # provider (Time objects) or restored from the stored JSON baseline
      # (ISO 8601 strings), so timestamps normalize to microsecond UTC
      # strings on both sides. Arrays sort for order-insensitive stability.
      def normalize(value)
        return value.map { |element| normalize(element) }.sort if value.is_a?(Array)
        return value.utc.iso8601(6) if value.respond_to?(:utc)

        value
      end
    end
  end
end
