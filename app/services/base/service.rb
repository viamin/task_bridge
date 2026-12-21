# frozen_string_literal: true

module Base
  class Service
    prepend MemoWise
    include Debug
    include GlobalOptions

    def initialize(options: nil)
      self.options = options if options
      @last_sync_data = sync_state&.to_log_hash || self.options[:logger]&.sync_data_for(service_name) || {}
    end

    class << self
      def parse_service_name(service_name)
        normalized_name = service_name.to_s.strip
        class_name, instance_name = normalized_name.split(/[:.]/, 2)

        {
          class_name:,
          instance_name: instance_name.presence,
          service_name: [class_name, instance_name.presence].compact.join(":")
        }
      end

      def class_name_for(service_name)
        parse_service_name(service_name)[:class_name]
      end

      def instance_name_for(service_name)
        parse_service_name(service_name)[:instance_name]
      end

      def normalized_service_name(service_name)
        parse_service_name(service_name)[:service_name]
      end

      def service_identifier_for(service_name)
        parsed_service = parse_service_name(service_name)

        [
          parsed_service[:class_name].underscore.tr(" ", "_"),
          parsed_service[:instance_name]&.underscore&.tr(" ", "_")
        ].compact.join("_")
      end

      def resolve_service_class(service_name)
        "#{class_name_for(service_name)}::Service".safe_constantize
      end

      def build_options(options, service_name)
        options.merge(
          service_name: normalized_service_name(service_name),
          instance_name: instance_name_for(service_name)
        )
      end
    end

    def item_class
      raise "not implemented in #{self.class.name}"
    end

    def friendly_name
      raise "not implemented in #{self.class.name}"
    end

    def service_name
      default_service_name = friendly_name.presence || self.class.name&.deconstantize
      self.class.normalized_service_name(options[:service_name].presence || default_service_name)
    end

    def instance_name
      self.class.instance_name_for(service_name)
    end

    # This method returns a list of strategies that the service supports. There are 3 strategies:
    # * :two_way - the service supports syncing items in both directions using the `sync_with_primary` method
    # * :from_primary - the service supports syncing items from the primary service to the service using the `sync_from_primary` method
    # * :to_primary - the service supports syncing items from the service to the primary service using the `sync_to_primary` method
    def sync_strategies
      raise "not implemented in #{self.class.name}"
    end

    # Implements the :two_way sync strategy
    # Steps for a two way sync:
    # 1. Check if enough time has passed since the previous sync attempt
    # 2. Gather the list of items for the current service and the primary service for comparison
    # 3. Pair up matching items in the primary and current services
    # 3a. First try to match items using their sync_id
    # 3b. If no match is found, try to match items using their title (and notes if necessary)
    # 4. With items paired by sync_id, check which item is newer and sync it to the other service
    # 5. For items grouped by title, check how many items are in the group
    # 5a. If there is only a single item, sync it to the other service as a new item
    # 5b. If there are 2 items, sync the newer item to the other service - also update the sync_ids
    # 5c. If there are more than 2 items, match as many attributes as possible between items and treat them as a pair adding sync_ids. (TODO: It might be better to just treat each side as a new item and create duplicates? Maybe there should be a setting for this)
    # 6. Update the sync_log and return results
    def sync_with_primary(primary_service, service_items: nil)
      return @last_sync_data unless should_sync?

      sync_errors = []
      touched_collection_ids = []
      if (unavailable_error = service_unavailable_error(primary_service))
        warn_sync_errors([unavailable_error])
        return sync_result(0, touched_collection_ids:, errors: [unavailable_error])
      end

      primary_items = primary_service.items_to_sync(tags: [service_name])
      service_items ||= items_to_sync(tags: options[:tags])

      item_pairs = paired_items(primary_items, service_items)
      unmatched_primary_items = primary_items - item_pairs.to_a.flatten
      unmatched_service_items = service_items - item_pairs.to_a.flatten
      item_count = item_pairs.length + unmatched_primary_items.length + unmatched_service_items.length
      unless options[:quiet]
        progressbar = ProgressBar.create(
          format: "%t: %c/%C |%w>%i| %e ",
          total: item_count,
          title: "#{primary_service.class.name} syncing with #{service_name}"
        )
      end
      item_pairs.each do |pair|
        older_item, newer_item = pair
        output = if newer_item.instance_of?(primary_service.item_class)
          update_item(older_item, newer_item)
        else
          track_sync_error!(sync_errors, reconcile_primary_schedule(older_item, newer_item))
          primary_service.update_item(older_item, newer_item)
        end
        track_sync_error!(sync_errors, output)
        track_touched_collection!(touched_collection_ids, output) do
          persist_sync_collection_for(*pair)&.id
        end
        progressbar.increment unless options[:quiet]
      end
      unmatched_primary_items.each do |primary_item|
        unless primary_service.skip_create?(primary_item)
          added_item = add_item(primary_item)
          track_sync_error!(sync_errors, added_item)
          persist_created_sync_data_for(primary_item.service_name, primary_item, self, added_item)
          track_touched_collection!(touched_collection_ids, added_item) do
            persist_created_sync_collection_for(primary_item, self, added_item)&.id
          end
        end
        progressbar.increment unless options[:quiet]
      end
      unmatched_service_items.each do |service_item|
        unless skip_create?(service_item)
          added_item = primary_service.add_item(service_item)
          track_sync_error!(sync_errors, added_item)
          persist_created_sync_data_for(service_item.service_name, service_item, primary_service, added_item)
          track_touched_collection!(touched_collection_ids, added_item) do
            persist_created_sync_collection_for(service_item, primary_service, added_item)&.id
          end
        end
        progressbar.increment unless options[:quiet]
      end
      warn_sync_errors(sync_errors)
      puts "Synced #{item_count} #{options[:primary]} and #{service_name} items" unless options[:quiet]
      sync_result(item_count, touched_collection_ids:, errors: sync_errors)
    end

    # implements the :to_primary sync strategy
    def sync_to_primary(primary_service, service_items: nil)
      return @last_sync_data unless should_sync?

      sync_errors = []
      touched_collection_ids = []
      if (unavailable_error = service_unavailable_error(primary_service))
        warn_sync_errors([unavailable_error])
        return sync_result(0, touched_collection_ids:, errors: [unavailable_error])
      end
      service_items ||= items_to_sync(tags: options[:tags], only_modified_dates: true)
      if service_items.empty?
        puts "Synced 0 #{service_name} items to #{service_display_name(primary_service)}" unless options[:quiet]
        return sync_result(0, touched_collection_ids:, errors: sync_errors)
      end

      existing_primary_items = existing_items_for(primary_service, service_items)
      unless options[:quiet]
        progressbar = ProgressBar.create(
          format: "%t: %c/%C |%w>%i| %e ",
          total: service_items.length,
          title: "#{service_name} syncing to #{service_display_name(primary_service)}"
        )
      end
      service_items.each do |service_item|
        output = if (existing_item = service_item.find_matching_item_in(existing_primary_items))
          if should_sync?(sync_timestamp_for(service_item))
            primary_service.update_item(existing_item, service_item).tap do |result|
              track_sync_error!(sync_errors, result)
              track_touched_collection!(touched_collection_ids, result) do
                persist_sync_collection_for(existing_item, service_item)&.id
              end
            end
          else
            persist_sync_collection_for(existing_item, service_item) unless options[:pretend]
            debug("Skipping sync of #{service_item.title} (should_sync? == false)", options[:debug])
          end
        elsif !service_item.completed?
          primary_service.add_item(service_item).tap do |added_item|
            track_sync_error!(sync_errors, added_item)
            persist_created_sync_data_for(service_item.service_name, service_item, primary_service, added_item)
            track_touched_collection!(touched_collection_ids, added_item) do
              persist_created_sync_collection_for(service_item, primary_service, added_item)&.id
            end
          end
        end
        progressbar.log "#{self.class}##{__method__}: #{output}" if !output.blank? && ((options[:pretend] && options[:verbose] && !options[:quiet]) || options[:debug])
        progressbar.increment unless options[:quiet]
      end
      warn_sync_errors(sync_errors)
      puts "Synced #{service_items.length} #{service_name} items to #{options[:primary]}" unless options[:quiet]
      sync_result(service_items.length, touched_collection_ids:, errors: sync_errors)
    end

    # implements the :from_primary sync strategy
    def sync_from_primary(primary_service, service_items: nil)
      return @last_sync_data unless should_sync?

      sync_errors = []
      touched_collection_ids = []
      if (unavailable_error = service_unavailable_error(primary_service))
        warn_sync_errors([unavailable_error])
        return sync_result(0, touched_collection_ids:, errors: [unavailable_error])
      end

      primary_items = primary_service.items_to_sync(tags: [service_name])
      service_items ||= items_to_sync(tags: options[:tags])
      unless options[:quiet]
        progressbar = ProgressBar.create(
          format: "%t: %c/%C |%w>%i| %e ",
          total: primary_items.length,
          title: "#{service_name} syncing from #{service_display_name(primary_service)}"
        )
      end
      primary_items.each do |primary_item|
        output = if (existing_item = primary_item.find_matching_item_in(service_items))
          update_item(existing_item, primary_item).tap do |result|
            track_sync_error!(sync_errors, result)
            track_touched_collection!(touched_collection_ids, result) do
              persist_sync_collection_for(existing_item, primary_item)&.id
            end
          end
        elsif !primary_item.completed?
          add_item(primary_item).tap do |added_item|
            track_sync_error!(sync_errors, added_item)
            persist_created_sync_data_for(primary_item.service_name, primary_item, self, added_item)
            track_touched_collection!(touched_collection_ids, added_item) do
              persist_created_sync_collection_for(primary_item, self, added_item)&.id
            end
          end
        end
        progressbar.log "#{self.class}##{__method__}: #{output}" if !output.blank? && ((options[:pretend] && options[:verbose] && !options[:quiet]) || options[:debug])
        progressbar.increment unless options[:quiet]
      end
      warn_sync_errors(sync_errors)
      puts "Synced #{primary_items.length} #{options[:primary]} items to #{service_name}" unless options[:quiet]
      sync_result(primary_items.length, touched_collection_ids:, errors: sync_errors)
    end

    def should_sync?(item_updated_at = nil)
      last_successful_at = sync_state&.last_successful_at
      if last_successful_at.nil?
        return true if options[:force]
        return last_synced_before?(item_updated_at) if item_updated_at.present?

        last_sync_interval = options[:logger]&.last_synced(service_name, interval: true)
        return true if last_sync_interval.nil?

        return last_sync_interval > min_sync_interval
      end

      return true if options[:force]

      if item_updated_at.present?
        last_successful_at < item_updated_at
      else
        Time.current - last_successful_at > min_sync_interval
      end
    end

    def update_sync_data(existing_item, sync_id, sync_url = nil)
      update_sync_data_for(service_name, existing_item, sync_id, sync_url)
    end

    def update_sync_data_for(service_name, existing_item, sync_id, sync_url = nil)
      service_identifier = service_identifier_for(service_name)
      existing_item.instance_variable_set(:"@#{service_identifier}_id", sync_id) if sync_id
      existing_item.instance_variable_set(:"@#{service_identifier}_url", sync_url) if sync_url
      define_sync_note_accessors(existing_item, service_identifier)
      existing_item.patch_external_attributes(notes: existing_item.sync_notes)
    end

    def existing_items(service)
      service.items_to_sync(tags: [service_name], inbox: true)
    end

    def existing_items_for(service, service_items)
      return service.matching_items_for(service_items, tag: service_name) if service.respond_to?(:matching_items_for)

      existing_items(service)
    end

    def items_to_sync(*, **)
      raise "not implemented in #{self.class.name}"
    end

    # Defines the conditions under which a task should be not be created,
    # either in the primary_service or in the current service
    def skip_create?(item)
      # Never create new completed items
      return true if item.completed?

      false
    end

    # -- Source disappearance detection (#220) ------------------------------
    # These hooks power Disappearance::Detector; each adapter's strategy,
    # confidence, and rationale are documented in
    # docs/source-deletion-detection.md.

    # How this adapter may infer that a previously observed item disappeared
    # from its source. Disabled by default: only adapters whose fetch
    # semantics make absence meaningful override this.
    def deletion_detection_strategy
      Disappearance::Strategy.disabled
    end

    # Whether the scope a detection run covers was fully readable. Returning
    # false suppresses tombstones for the whole run (e.g. the Google Keep
    # note or a configured Reminders list was not found, so absence carries
    # no information about the items).
    def deletion_detection_scope_available?
      true
    end

    # Whether a persisted item missing from the fetch should be considered
    # for detection at all (e.g. Asana tasks completed long ago are expected
    # to be absent from the completion-windowed query).
    def disappearance_candidate?(_item)
      true
    end

    # Verifies a missing candidate directly against the source for
    # filtered_with_verification strategies. Returns a
    # Disappearance::Finding, or nil when verification is inconclusive
    # (outage, auth failure, or an expected absence) and no tombstone may be
    # emitted.
    def verify_missing_item(_item)
      raise "not implemented in #{self.class.name} (strategy: #{deletion_detection_strategy.mode})"
    end

    # Entry point adapters call at the end of their canonical fetch with the
    # items that fetch returned. Partial fetches (only_modified_dates) never
    # produce tombstones: absence from a partial sync proves nothing.
    # `sync_started_at` threads the run's deterministic timestamp into the
    # sync-run id (RDR #215) so tombstones from the same run correlate with
    # the matching item observations and sync-run summary.
    def record_source_disappearances!(observed_items, only_modified_dates:, sync_started_at: nil)
      effective_sync_started_at = sync_started_at.nil? ? configured_sync_started_at : sync_started_at
      Disappearance::Detector.record!(
        service: self,
        observed_items:,
        complete_fetch: !only_modified_dates,
        sync_started_at: effective_sync_started_at
      )
    end

    private

    # Reconciles the schedule of the target item with the schedule of the
    # primary item when the primary reports a date conflict. The services
    # that hold no schedule of their own leave it alone.
    def reconcile_primary_schedule(_primary_item, _target_item); end

    def configured_sync_started_at
      value = options[:sync_started_at]
      return value unless value.nil?

      options["sync_started_at"]
    end

    def last_synced_before?(item_updated_at)
      last_sync_time = options[:logger]&.last_synced(service_name)
      return true if last_sync_time.nil?

      last_sync_time < item_updated_at
    end

    def last_successful_sync_at
      sync_state&.last_successful_at || options[:logger]&.last_synced(service_name)
    end

    def sync_state
      SyncServiceState.find_by(service_name:)
    rescue ActiveRecord::NoDatabaseError, ActiveRecord::StatementInvalid
      nil
    end

    def service_unavailable_error(service)
      return unless service.respond_to?(:authorized) && service.authorized == false

      "Failed to sync with #{service_display_name(service)}: service is not authorized"
    end

    # find all paired items
    def paired_items(primary_items, service_items)
      paired_items = Set.new
      primary_items.each do |primary_item|
        matching_item = primary_item.find_matching_item_in(service_items)
        paired_items.add([primary_item, matching_item].sort_by { |item| sync_timestamp_for(item) }) if matching_item
      end
      service_items.each do |service_item|
        matching_item = service_item.find_matching_item_in(primary_items)
        paired_items.add([service_item, matching_item].sort_by { |item| sync_timestamp_for(item) }) if matching_item
      end
      paired_items
    end

    def sync_timestamp_for(item)
      item.last_modified || item.updated_at || Time.zone.at(0)
    end

    def persist_sync_collection_for(*items, provenance: nil)
      collection_items = items.compact.select do |item|
        item.respond_to?(:sync_collection_id) && item.respond_to?(:sync_collection_id=)
      end
      return if collection_items.length < 2

      existing_collection_ids = collection_items.filter_map(&:sync_collection_id).uniq
      if existing_collection_ids.many?
        debug("Skipping sync collection persistence because items are already linked to different collections: #{existing_collection_ids.join(', ')}")
        return
      end

      collection = if existing_collection_ids.one?
        SyncCollection.find_by(id: existing_collection_ids.first)
      else
        SyncCollection.create!(title: collection_items.filter_map(&:title).first)
      end
      return unless collection

      newly_linked_items = []
      collection_items.each do |item|
        persisted_item = persisted_sync_item_for(item)
        next if persisted_item.nil?
        next if persisted_item.sync_collection_id == collection.id

        persisted_item.sync_collection_id = collection.id
        persisted_item.observe_source! if persisted_item.respond_to?(:save!)
        newly_linked_items << persisted_item
      end

      resolved_provenance = provenance || mapping_provenance_for(collection_items)
      prior_method = collection.mapping_method
      prior_confidence = collection.mapping_confidence
      collection.update_mapping_provenance!(**resolved_provenance, observed_at: Time.current)
      provenance_changed = collection.mapping_method != prior_method || collection.mapping_confidence != prior_confidence
      emit_mapping_observations(collection, newly_linked_items:, provenance_changed:)
      collection
    end

    def persist_created_sync_collection_for(source_item, target_service, created_item)
      target_item = persisted_sync_target_for(target_service, source_item, created_item)
      persist_sync_collection_for(
        source_item,
        target_item,
        provenance: created_by_sync_provenance(source_item, target_service, target_item)
      )
    end

    def persist_created_sync_data_for(source_service_name, source_item, target_service, created_item)
      return if options[:pretend] || !sync_operation_successful?(created_item) || source_item.external_id.blank?

      target_item = persisted_sync_target_for(target_service, source_item, created_item)
      return unless target_item.is_a?(Base::SyncItem)

      prepare_target_item_for_sync_patch!(target_item, target_service, source_service_name)

      source_service_key = service_identifier_for(source_service_name)
      existing_sync_id = sync_note_value(target_item, :"#{source_service_key}_id")
      existing_sync_url = sync_note_value(target_item, :"#{source_service_key}_url")
      return if existing_sync_id == source_item.external_id && existing_sync_url == source_item.try(:url)

      update_sync_data_for(source_service_name, target_item, source_item.external_id, source_item.try(:url))
      emit_created_representation_observation_for(target_item)
    end

    def persisted_sync_target_for(target_service, source_item, created_item)
      return created_item if created_item.is_a?(Base::SyncItem)

      item_class = target_service.item_class
      return unless item_class.is_a?(Class) && item_class <= Base::SyncItem

      target_service_key = service_identifier_for(service_display_name(target_service))
      external_id = sync_note_value(source_item, :"#{target_service_key}_id")
      return if external_id.blank?

      target_service_name = service_display_name(target_service)
      item_class.find_or_initialize_by_source(service_name: target_service_name, external_id:).tap do |target_item|
        target_item.title ||= source_item.title if source_item.respond_to?(:title)
        target_item.completed = source_item.completed? if source_item.respond_to?(:completed?)
        target_item.last_modified ||= sync_timestamp_for(source_item)
        target_item.url ||= sync_note_value(source_item, :"#{target_service_key}_url")
        # Seed notes from the source content so a later `update_sync_data_for`
        # patch (which only carries IDs and URLs) does not clobber the
        # human-readable content that the provider's `add_item` just stored.
        target_item.notes ||= source_item.notes_content if source_item.respond_to?(:notes_content)
        target_item.options = self.class.build_options(target_item.options, target_service_name)
        target_item.save! if target_item.new_record? || target_item.changed?
      end
    end

    def prepare_target_item_for_sync_patch!(target_item, target_service, source_service_name)
      target_item.options = target_item.options.merge(
        primary: target_item.service_name,
        primary_service: target_service,
        services: (Array(target_item.options[:services]) + Array(options[:services]) + [source_service_name]).map do |name|
          self.class.normalized_service_name(name)
        end.uniq
      )
    end

    def sync_note_value(item, key)
      return item.sync_note_value_for(key) if item.respond_to?(:sync_note_value_for)
      return item.public_send(key) if item.respond_to?(key)

      instance_variable = :"@#{key}"
      item.instance_variable_get(instance_variable) if item.instance_variable_defined?(instance_variable)
    end

    def sync_result(items_synced, touched_collection_ids:, errors: [])
      result = {
        service: service_name,
        last_attempted: options[:sync_started_at],
        items_synced:,
        touched_collection_ids: touched_collection_ids.compact.uniq
      }

      if errors.any?
        result.merge!(
          status: "failed",
          last_failed: Time.current.utc.iso8601(6),
          error_class: "ProviderError",
          error_message: errors.uniq.join("; ")
        )
      else
        result[:last_successful] = options[:sync_started_at]
      end

      result.stringify_keys
    end

    def service_identifier_for(service_name)
      self.class.service_identifier_for(service_name)
    end

    def service_display_name(service)
      return service.service_name if service.respond_to?(:service_name)

      service.friendly_name
    end

    def persisted_sync_item_for(item)
      return item unless item.is_a?(Base::SyncItem)
      return if item.new_record?

      item
    end

    def define_sync_note_accessors(item, service_identifier)
      return unless item.is_a?(Base::SyncItem)

      item.define_note_component_accessors("#{service_identifier}_id")
      item.define_note_component_accessors("#{service_identifier}_url")
    end

    def sync_operation_successful?(result)
      !sync_error?(result)
    end

    def mapping_provenance_for(items)
      SyncMappingProvenance.preferred_for(items)
    end

    # Mapping observations (#219): a membership row is published whenever an
    # item becomes a member of a SyncCollection, or the collection's mapping
    # provenance meaningfully changed (e.g. confidence upgraded from a title
    # match to a sync-id match). Write-only bookkeeping — never changes sync
    # semantics, and --pretend is enforced inside OutboxEntry.enqueue.
    def emit_mapping_observations(collection, newly_linked_items:, provenance_changed:)
      members = newly_linked_items
      members = (members + collection.sync_items.to_a).uniq if provenance_changed
      Outbox::MappingEmitter.emit_for_members(collection, members:)
    end

    # First observation for a cross-service representation TaskBridge just
    # created: emits `snapshot_seen` with created-by-sync provenance unless
    # the representation was already observed (e.g. its own refresh already
    # published the discovery), keeping discovery exactly-once per item.
    def emit_created_representation_observation_for(target_item)
      return if options[:pretend]
      return unless target_item.persisted? && target_item.last_snapshot.blank?

      Outbox::ObservationEmitter.emit_for_item(target_item, previous_snapshot: nil,
                                                            discovery_detected_by: "created_by_sync")
    end

    def created_by_sync_provenance(source_item, target_service, target_item)
      return if target_item.nil?

      {
        method: "created_by_sync",
        confidence: "high",
        metadata: {
          source_service_name: source_item.service_name,
          source_external_id: source_item.external_id,
          target_service_name: service_display_name(target_service),
          target_external_id: target_item.external_id
        }
      }
    end

    def sync_error?(result)
      result.is_a?(String) && result.start_with?("Failed")
    end

    def track_sync_error!(sync_errors, result)
      sync_errors << result if sync_error?(result)
    end

    def warn_sync_errors(sync_errors)
      return if sync_errors.empty? || options[:quiet]

      warn "[#{service_name}] #{sync_errors.length} sync errors:"
      sync_errors.uniq.each { |error| warn "  #{error}" }
    end

    def track_touched_collection!(touched_collection_ids, result)
      return if options[:pretend] || !sync_operation_successful?(result)

      touched_collection_ids << yield
    end

    # the default minimum time we should wait between syncing items
    def min_sync_interval
      raise "not implemented in #{self.class.name}"
    end
  end
end
