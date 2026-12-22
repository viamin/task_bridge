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

module GoogleTasks
  # A representation of an Google task
  class Task < Base::SyncItem
    attr_accessor :google_task, :google_tasklist
    attr_reader :parent_id, :web_view_link, :tasklist_title, :tasklist_id

    def read_original(only_modified_dates: false)
      super
      @parent_id = read_external_attribute(google_task, "parent", only_modified_dates:)
      @web_view_link = read_external_attribute(google_task, "web_view_link", only_modified_dates:)
      @tasklist_title = read_external_attribute(google_tasklist, "title")
      @tasklist_id = read_external_attribute(google_tasklist, "id")
      self
    end

    def external_data
      google_task
    end

    def chronic_attributes
      %i[last_modified due_date completed_at]
    end

    def provider
      "GoogleTasks"
    end

    # The containing tasklist and parent task identity come from the service's
    # target list and the payload's read-only parent field; they don't
    # generalize across sources so they stay in metadata.
    def normalized_metadata
      {
        list: tasklist_title,
        list_id: tasklist_id,
        parent: parent_id,
        web_view_link:
      }.compact
    end

    class << self
      def attribute_map
        {
          url: "self_link",
          due_date: "due",
          completed_at: "completed",
          item_type: "kind",
          last_modified: "updated"
        }
      end

      # https://github.com/googleapis/google-api-ruby-client/blob/main/google-api-client/generated/google/apis/tasks_v1/classes.rb#L26
      def from_external(external_task, skip_reclaim: false, update: false)
        data = {
          completed: external_task.completed_at&.to_date&.rfc3339,
          due: external_task.due_date&.to_date&.rfc3339,
          notes: external_task.notes_content,
          status: external_task.completed? ? "completed" : "needsAction",
          title: external_task.title + Reclaim::Task.title_addon(external_task, skip: skip_reclaim).to_s
        }.compact
        if update && external_task.respond_to?(:authoritative_conflict_date?)
          data[:due] = nil if external_task.due_date.nil? && external_task.authoritative_conflict_date?(:due_date)
        end
        data
      end
    end
  end
end
