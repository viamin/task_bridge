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

require "ostruct"

module Omnifocus
  # A representation of an Omnifocus task
  class Task < Base::SyncItem
    UNAVAILABLE_SCHEDULE_DATE = Object.new.freeze

    # The OmniFocus property that carries each of the dates the task holds
    # itself. The task's own defer date is its `defer_date` property, and
    # its own due date is its `due_date` property.
    EXPLICIT_DATE_PROPERTIES = {
      start_date: :defer_date,
      due_date: :due_date
    }.freeze

    attr_accessor :omnifocus_task
    attr_reader :estimated_minutes, :tags, :project, :sub_item_count, :sub_items

    def read_original(only_modified_dates: false)
      @observed_conflict_dates = nil
      super
      if only_modified_dates
        @sub_items = []
        @sub_item_count = 0
        return self
      end

      containing_project = read_external_attribute(omnifocus_task, :containing_project, only_modified_dates:)
      @project = if containing_project.respond_to?(:get)
        containing_project.name.get
      else
        ""
      end
      @estimated_minutes = read_external_attribute(omnifocus_task, :estimated_minutes, only_modified_dates:)

      @tags = read_external_attribute(omnifocus_task, :tags)
      @tags = @tags.map { |tag| read_external_attribute(tag, :name) } unless @tags.nil?
      apply_date_tags
      @sub_items = read_external_attribute(omnifocus_task, :tasks)&.filter_map do |sub_item|
        external_id = self.class.read_external_attribute(sub_item, self.class.external_attribute_map[:external_id])
        next if external_id.blank?

        task = Task.find_or_initialize_by_source(service_name:, external_id:)
        task.options = Base::Service.build_options(task.options, service_name)
        task.omnifocus_task = sub_item
        task.refresh_from_external!(only_modified_dates:)
      end
      @sub_item_count = @sub_items&.count || 0
      self
    end

    # TODO: remove this?
    def id_
      OpenStruct.new(get: external_id)
    end

    # True when the date tags of this task conflicted for the given field
    # and this task is the primary source. Only the primary source decides
    # the schedule of the services it syncs to, so only it can authorize a
    # downstream service to clear a date.
    def authoritative_conflict_date?(field)
      @observed_conflict_dates&.include?(field) &&
        Base::Service.normalized_service_name(options[:primary]) == service_name
    end

    def external_data
      omnifocus_task
    end

    def provider
      "Omnifocus"
    end

    def personal?
      return false if @tags.nil?

      if options[:uses_personal_tags]
        @tags.intersect?(options[:personal_tags])
      elsif options[:work_tags]&.any?
        !@tags.intersect?(options[:work_tags])
      end
    end

    def flag!
      original_task.flagged.set(to: true)
    end

    def mark_complete
      debug("Called", options[:debug])
      original_task.mark_complete
    end

    def original_task(include_inbox: false)
      task_tags = tags.presence || options[:tags]
      search_tasks = if include_inbox
        service.inbox_tasks + service.tagged_tasks(task_tags)
      else
        service.tagged_tasks(task_tags)
      end
      search_tasks.find { |task| task.id_.get == external_id }
    end

    def containers
      parents = []
      container = original_task.container.get
      container_class = container.class_.get
      # :document is the top level container - anything
      # else is a folder, project, or parent task
      while container_class != :document
        # A quirk of omnifocus seems to be that if a `container` is a project, asking for the `class_` returns `:task` (without a `parent_task`)
        # But if you ask for `containing_project` and ask for its `class_`, it returns `:project`
        # So we need to check for this case
        properties = container.properties_.get
        if properties[:class_] == :task && properties[:parent_class] == :missing_value
          # container is probably actually a :project
          container = container.containing_project.get
          properties = container.properties_.get
        end
        parents << {
          type: properties[:class_],
          name: properties[:name],
          object: container
        }
        container = container.container.get
        container_class = container.class_.get
      end
      parents
    end

    def url
      Task.url(external_id)
    end

    def patch_external_attributes(attributes)
      attributes.each do |key, value|
        mapped_key = attribute_map[key]
        next if mapped_key.nil?

        original_task.send(mapped_key.to_sym).set(value)
      end
    end

    class << self
      def url(external_id)
        "omnifocus:///task/#{external_id}"
      end

      def from_external(external_item, with_sub_items: false)
        omnifocus_properties = {
          name: external_item.try(:friendly_title) || external_item.try(:title),
          note: external_item.try(:external_sync_notes) || external_item.try(:notes),
          flagged: external_item.try(:flagged),
          completion_date: external_item.try(:completed_at) || external_item.try(:completed_on),
          defer_date: external_item.try(:start_at) || external_item.try(:start_date),
          due_date: external_item.try(:due_at) || external_item.try(:due_date),
          estimated_minutes: external_item.try(:estimated_minutes)
        }.compact
        return omnifocus_properties unless with_sub_items

        omnifocus_properties[:sub_items] = external_item.sub_items.map do |sub_item|
          Task.from_external(sub_item, with_sub_items:)
        end
        omnifocus_properties
      end

      # setting some of these as nil so they will be skipped in the superclass initialization
      def attribute_map
        {
          external_id: "id_",
          completed_at: "completion_date",
          # The task's own dates are read by apply_date_tags, which has to
          # know which of them the task carries before it fills the rest in
          # from the date tags. The map decides which attributes may be
          # written back to OmniFocus, and a due date is never written back.
          due_date: nil,
          notes: "note",
          source_created_at: "creation_date",
          # The defer date is written back to OmniFocus, so it stays in the
          # map even though apply_date_tags reads it from the task.
          start_date: "defer_date",
          status: nil,
          tags: nil,
          title: "name",
          last_modified: "modification_date"
        }
      end

      # The defer date is not read through the attribute map: apply_date_tags
      # reads it from the task, so that the dates the task carries itself are
      # read from the task exactly once.
      def external_attribute_map
        super.except(:start_date)
      end
    end

    private

    # Fills in the defer and due dates that the task's date tags resolve to.
    # Explicit OmniFocus dates always win; the tags only fill the fields that
    # are still missing. Date tags that do not overlap are reported and leave
    # both fields to the explicit dates.
    def apply_date_tags
      schedule = DateTagSchedule.new(tags: @tags)
      return keep_explicit_dates(schedule) if schedule.conflict?

      self.start_date = explicit_date(:start_date) || schedule.defer_date
      self.due_date = explicit_date(:due_date) || schedule.due_date
      report_resolved_window(schedule)
    end

    # The date the task carries itself for the given field, or nil when it
    # carries none. The unavailable marker tells a read that failed apart
    # from a date that is simply absent.
    def explicit_date(field, unavailable: nil)
      read_external_attribute(omnifocus_task, EXPLICIT_DATE_PROPERTIES.fetch(field), unavailable:)
    end

    # The window the date tags resolved to, on the debug channel. It is only
    # reported when there is one: a task without date tags has no window.
    def report_resolved_window(schedule)
      window = schedule.window_description
      return if window.nil?

      debug("Resolved the date tags #{schedule.date_tags_description} of #{task_label_for_report} to #{window}", options[:debug])
    end

    # A conflicting tag combination leaves both fields to the dates the task
    # carries itself: the conflict is reported and the task syncs without
    # tag-derived dates.
    def keep_explicit_dates(schedule)
      report_date_tag_conflict(schedule)
      @observed_conflict_dates = []
      self.start_date = conflicting_date(:start_date)
      self.due_date = conflicting_date(:due_date)
    end

    # The date the task carries itself for the given field, and the record of
    # whether that date could be read at all. A date that could not be read
    # does not authorize a downstream clear, so only the fields that were
    # read are recorded as conflicting.
    def conflicting_date(field)
      value = explicit_date(field, unavailable: UNAVAILABLE_SCHEDULE_DATE)
      return if value.equal?(UNAVAILABLE_SCHEDULE_DATE)

      @observed_conflict_dates << field if value.nil? || carries_date?(field, value)
      value
    end

    # True when the value the task carries is a date it really holds. A value
    # that does not cast to a date is not an explicit date, so it must not
    # authorize a downstream clear either.
    def carries_date?(field, value)
      self.class.type_for_attribute(field.to_s).cast(value).present?
    end

    # The conflicting date tags and the ranges they resolve to. The schedule
    # describes the tags, this report only says which task they belong to.
    # The tags are reported together with their ranges, so the report says
    # that they have no window in common: that is what a conflict is, and it
    # stays true however many tags the task carries.
    def report_date_tag_conflict(schedule)
      warn "[Omnifocus] Date tag conflict on task #{task_label_for_report}: " \
           "the date tags #{schedule.conflict_description} have no window in common; " \
           "syncing without tag-derived dates"
    end

    # The title and the external id identify the task the report is about.
    # The title is quoted so that a multi-word title cannot be read as part
    # of the id, and the whitespace is squashed so a title that spans
    # several lines cannot split the report across several log lines.
    def task_label_for_report
      task_title = title.presence&.squish
      task_id = external_id.presence&.squish
      return "unknown task" if task_title.blank? && task_id.blank?

      [task_title&.inspect, task_id].compact.join(" ")
    end
  end
end

# task.properties_.get
# {
#   next_defer_date: :missing_value,
#   flagged: false,
#   should_use_floating_time_zone: true,
#   next_due_date: :missing_value,
#   effectively_dropped: false,
#   modification_date: 2022-09-01 22:44:19 -0700,
#   completion_date: :missing_value,
#   sequential: false,
#   completed: false,
#   repetition_rule: :missing_value,
#   number_of_completed_tasks: 0,
#   containing_document: app("/Applications/OmniFocus.app").default_document,
#   estimated_minutes: :missing_value,
#   number_of_tasks: 0,
#   repetition: :missing_value,
#   container: app("/Applications/OmniFocus.app").default_document.projects.ID("haN858H6IHD").root_task,
#   assigned_container: :missing_value,
#   note: "",
#   creation_date: 2022-09-01 22:44:19 -0700,
#   dropped: false,
#   blocked: false,
#   in_inbox: false,
#   class_: :task,
#   next_: true,
#   number_of_available_tasks: 0,
#   primary_tag: :missing_value,
#   name: "Photocopy of Id for cup",
#   containing_project: app("/Applications/OmniFocus.app").default_document.projects.ID("haN858H6IHD"),
#   effective_due_date: :missing_value,
#   parent_task: app("/Applications/OmniFocus.app").default_document.projects.ID("haN858H6IHD").root_task,
#   completed_by_children: false,
#   effective_defer_date: :missing_value,
#   defer_date: :missing_value,
#   id_: "nXrXR3AGiV2",
#   dropped_date: :missing_value,
#   due_date: :missing_value,
#   effectively_completed: false
# }
