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

module Asana
  # A representation of an Asana task
  class Task < Base::SyncItem
    include Collectible

    attr_accessor :asana_task, :synced_project_gid
    attr_reader :project, :section, :sub_item_count, :sub_items, :assignee,
                :section_gid, :project_gid, :workspace_gid, :workspace_name, :assignee_name

    def read_original(only_modified_dates: false)
      super
      @sub_item_count = asana_task.fetch("num_subtasks", 0).to_i
      @sub_items = []
      unless only_modified_dates
        assign_container_attributes
        @tags = (@tags + Array(@section) + asana_tag_names).uniq
        @assignee = asana_task.dig("assignee", "gid")
        @assignee_name = asana_task.dig("assignee", "name")
      end
      self
    end

    def chronic_attributes
      %i[completed_at due_date due_at last_modified start_date start_at]
    end

    def external_data
      asana_task
    end

    def provider
      "Asana"
    end

    def completed?
      completed_at.present?
    end

    def open?
      !completed?
    end

    # Asana sections, tag names, workspace/project IDs, and assignee details
    # don't generalize across sources, so they stay in metadata rather than
    # widening the normalized_snapshot schema.
    def normalized_metadata
      {
        section:,
        section_gid:,
        project_gid:,
        workspace_gid:,
        workspace_name:,
        assignee_name:
      }.compact
    end

    # For now, default to true
    def personal?
      true
    end

    # fields required for Asana
    def to_json(*)
      project_gids = serialized_project_gids
      {
        data: {
          completed: completed?,
          due_at: due_at&.iso8601,
          due_on: due_date&.to_date&.iso8601,
          liked: flagged,
          notes: sync_notes,
          name: title,
          start_at: start_at&.iso8601,
          start_on: start_date&.to_date&.iso8601,
          projects: project_gids
        }.compact
      }.to_json
    end

    class << self
      def from_external(external_item, update: false)
        data = {
          completed: external_item.completed?,
          due_at: external_item.due_at&.iso8601,
          due_on: external_item.due_date&.to_date&.iso8601,
          liked: external_item.flagged,
          name: external_item.title,
          notes: external_item.notes_content
          # start_at is a "premium" feature, apparently
          # start_at: external_item.start_date&.iso8601
        }.compact
        # A date the source no longer carries is cleared on the target, but
        # only the date the target holds as a plain date: a target that
        # carries a due date with a time keeps it.
        clears_due_on = update && external_item.respond_to?(:clears_conflict_date?) &&
                        !data.key?(:due_at) && external_item.clears_conflict_date?(:due_date)
        data[:due_on] = nil if clears_due_on
        data
      end

      def requested_fields(only_modified_dates: false)
        # the following hash contains keys that are task attributes
        # the value is whether it is needed when only_modified_dates is true
        fields = {
          gid: true,
          name: true,
          permalink_url: false,
          completed: true,
          completed_at: true,
          created_at: true,
          projects: true,
          due_on: false,
          due_at: false,
          modified_at: true,
          hearted: false,
          notes: false,
          start_on: false,
          start_at: false,
          num_subtasks: true,
          "memberships.project.gid": true,
          "memberships.section.gid": true,
          "memberships.section.name": true,
          "memberships.project.name": true,
          "tags.name": false,
          "assignee.name": false,
          "workspace.gid": false,
          "workspace.name": false,
          subtasks_name: false,
          assignee: false
        }.stringify_keys
        request_fields = only_modified_dates ? fields.select { |_key, value| value } : fields
        request_fields.keys
      end

      def attribute_map
        {
          external_id: "gid",
          title: "name",
          url: "permalink_url",
          source_created_at: "created_at",
          due_date: "due_on",
          flagged: "hearted",
          item_type: "resource_type",
          start_date: "start_on",
          last_modified: "modified_at"
        }
      end
    end

    private

    # Reads the project/section names and gids, plus the workspace identity,
    # from the selected membership.
    def assign_container_attributes
      membership = matching_membership(asana_task) || asana_task["memberships"]&.first
      @project = project_name_from(membership)
      @section = section_name_from(membership)
      @project_gid = membership&.dig("project", "gid")
      @section_gid = membership&.dig("section", "gid")
      @workspace_gid = asana_task.dig("workspace", "gid")
      @workspace_name = asana_task.dig("workspace", "name")
    end

    def project_name_from(membership)
      return fallback_project_name(asana_task) if membership.nil?

      membership.dig("project", "name") || fallback_project_name(asana_task)
    end

    def matching_membership(asana_task)
      target_project_gid = synced_project_gid.presence || asana_task["projects"]&.filter_map { |project| project["gid"] }&.first
      return if target_project_gid.blank?

      asana_task["memberships"]&.find { |membership| membership.dig("project", "gid") == target_project_gid }
    end

    def fallback_project_name(asana_task)
      synced_project = asana_task["projects"]&.find { |project| project["gid"] == synced_project_gid } if synced_project_gid.present?
      synced_project&.dig("name") || asana_task["projects"]&.first&.dig("name")
    end

    def section_name_from(membership)
      return if membership.nil?

      section = membership.dig("section", "name")
      section == "Untitled section" ? nil : section
    end

    def asana_tag_names
      Array(asana_task["tags"]).filter_map { |tag| tag["name"] }
    end

    def serialized_project_gids
      return [project["gid"]] if project.is_a?(Hash)

      asana_task["projects"]&.filter_map { |asana_project| asana_project["gid"] } if asana_task.is_a?(Hash)
    end

    # {
    #   data: {
    #     gid: "1203188830269587",
    #     assignee: {
    #       "gid": "1172102786176655",
    #       "name": "Bart Agapinan",
    #       "resource_type": "user"
    #     },
    #     assignee_status: "upcoming",
    #     completed: false,
    #     completed_at: null,
    #     created_at: "2022-10-18T05:45:35.090Z",
    #     due_at: "2022-10-19T05:30:00.000Z",
    #     due_on: "2022-10-18",
    #     followers: [
    #       {
    #         gid: "1172102786176655",
    #         name: "Bart Agapinan",
    #         resource_type: "user"
    #       }
    #     ],
    #     hearted: false,
    #     hearts: [],
    #     liked: false,
    #     likes: [],
    #     memberships: [
    #       {
    #         project: {
    #           gid: "1203188830269576",
    #           name: "TaskBridge",
    #           resource_type: "project"
    #         },
    #         section: {
    #           gid: "1203188830269577",
    #           name: "Untitled section",
    #           resource_type: "section"
    #         }
    #       }
    #     ],
    #     modified_at: "2022-10-18T05:45:44.967Z",
    #     name: "Due Time Task",
    #     notes: "",
    #     num_hearts: 0,
    #     num_likes: 0,
    #     parent: {
    #       "gid": "1203416874549042",
    #       "name": "Test task with subtasks",
    #       "resource_type": "task",
    #       "resource_subtype": "default_task"
    #     },
    #     num_subtasks: 0,
    #     permalink_url: "https://app.asana.com/0/1203188830269576/1203188830269587",
    #     projects: [
    #       {
    #         gid: "1203188830269576",
    #         name: "TaskBridge",
    #         resource_type: "project"
    #       }
    #     ],
    #     resource_type: "task",
    #     start_at: null,
    #     start_on: null,
    #     tags: [],
    #     resource_subtype: "default_task",
    #     workspace: {
    #       gid: "498346170860",
    #       name: "Personal Projects",
    #       resource_type: "workspace"
    #     }
    #   }
    # }
  end
end
