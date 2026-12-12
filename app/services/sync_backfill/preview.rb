# frozen_string_literal: true

module SyncBackfill
  # Read-only dry run for the baseline backfill (#222): reports planned item
  # snapshots, published mappings, withheld mappings, and skipped items per
  # service and confidence without writing outbox rows or provenance. Counts
  # are derived from Baseline's eligibility rules, the provenance inference,
  # and the emitter's label mapping so the report cannot drift from the real
  # backfill.
  class Preview
    def self.run!
      new.run!
    end

    def run!
      counts = item_counts
      mappings, withheld = mapping_counts
      puts "Backfill dry run: items: #{format_counts(counts.fetch(:items))}; " \
           "mappings: #{format_counts(mappings)}; withheld: #{format_counts(withheld)}; " \
           "skipped: #{format_counts(counts.fetch(:skipped))}"
    end

    private

    def item_counts
      Base::SyncItem.find_each.with_object(items: Hash.new(0), skipped: Hash.new(0)) do |item, counts|
        bucket = SyncBackfill::Baseline.backfillable?(item) ? :items : :skipped
        service_type = Outbox::SourceIdentity.for(item).fetch(:service_type)
        counts.fetch(bucket)[service_type] += 1
      end
    end

    # Counts the members a real run would publish per collection at the
    # confidence it would publish them — including the label the provenance
    # backfill is about to infer for collections without complete mapping
    # provenance — so the report can never drift from what the backfill
    # publishes. Memberships the backfill withholds are reported separately,
    # by the same confidence vocabulary, so an operator can review what
    # publication will omit (the owner's decision on #222).
    def mapping_counts
      published = Hash.new(0)
      withheld = Hash.new(0)

      each_collection_confidence do |confidence, member_count|
        next if member_count.zero?
        next if confidence.blank?

        label = published_confidence(confidence)
        if SyncBackfill::Baseline::ELIGIBLE_MAPPING_CONFIDENCES.include?(confidence)
          published[label] += member_count
        else
          withheld[label] += member_count
        end
      end

      [published, withheld]
    end

    # The confidence and publishable member count of every collection, in the
    # order inference sees them.
    def each_collection_confidence
      SyncCollection.includes(:sync_items).find_each do |collection|
        members = SyncBackfill::SourceProvenance.members_in_inference_order(collection)
        confidence = SyncBackfill::SourceProvenance.effective_mapping_confidence(
          collection, peer_notes: peer_notes_for(members)
        )
        member_count = members.count { |item| item.external_id.present? }

        yield(confidence, member_count)
      end
    end

    # The contract's vocabulary for an internal confidence. Unknown values
    # pass through unchanged, exactly as the emitter publishes them.
    def published_confidence(confidence)
      Outbox::MappingEmitter::CONFIDENCE.fetch(confidence, confidence)
    end

    def peer_notes_for(items)
      items.group_by(&:sync_collection_id).transform_values do |members|
        members.map { |member| [member.id, member.notes] }
      end
    end

    def format_counts(entries)
      return "none" if entries.empty?

      entries.map { |name, count| "#{name}=#{count}" }.join(", ")
    end
  end
end
