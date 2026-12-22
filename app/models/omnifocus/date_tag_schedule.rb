# frozen_string_literal: true

module Omnifocus
  # The scheduling window that the date tags of a task resolve to.
  #
  # A task can carry several supported date tags. Each of them resolves to a
  # range of instants (see DateTagResolver), and the window of the task is
  # the part all of those ranges agree on. The window is the defer date and
  # the due date the task should carry. Tags outside the supported
  # vocabulary are ordinary tags: they never produce a scheduling window and
  # never trigger a conflict.
  class DateTagSchedule
    def initialize(tags:, resolver: DateTagResolver.new)
      @resolver = resolver
      @tag_windows = resolve_tag_windows(tags)
      @window = resolve_window
    end

    # The defer date the date tags resolve to, or nil when the task has no
    # supported date tag or its date tags do not resolve to a single window.
    # It is the first instant of the scheduling window.
    def defer_date
      window&.starts_at
    end

    # The due date the date tags resolve to, or nil when there is no window.
    # It is the last instant of the scheduling window, which is the last
    # instant the datetime(6) columns can represent, so it never falls back
    # to nanosecond precision.
    def due_date
      window&.ends_at
    end

    # True when the supported date tags do not overlap. The task then syncs
    # without tag-derived dates and the conflict is reported.
    def conflict?
      tag_windows.size > 1 && window.nil?
    end

    # The resolved scheduling window as a readable range, e.g.
    # "2026-04-13 00:00:00.000000 UTC..2026-04-17 23:59:59.999999 UTC".
    # It is nil when the task has no supported date tag or its date tags do
    # not resolve to a single window.
    def window_description
      window&.to_s
    end

    # The supported date tags the schedule resolved, as a readable list, e.g.
    # "Next Week and This Month". It is empty when the task carries no
    # supported date tag. The list is written as a sentence so that a task
    # with more than two date tags still reads as a list.
    def date_tags_description
      tag_windows.keys.to_sentence
    end

    # The description of the date tags and the ranges they resolve to, used
    # in the conflict report, e.g.
    # "Today (2026-04-08 00:00:00.000000 UTC..2026-04-08 23:59:59.999999 UTC)
    # and Next Week (2026-04-13 00:00:00.000000 UTC..2026-04-17 23:59:59.999999 UTC)".
    # The list is written as a sentence so that a task with more than two
    # conflicting tags still reads as a list.
    def conflict_description
      range_descriptions.to_sentence
    end

    private

    attr_reader :resolver, :tag_windows, :window

    # The range each supported date tag resolves to, keyed by the tag. The
    # keys are the supported date tags the task carries, in the order they
    # appear and without duplicates; a tag outside the supported vocabulary
    # is an ordinary tag and is left out.
    def resolve_tag_windows(tags)
      date_tags = Array(tags).select { |tag| resolver.supported?(tag) }.uniq
      date_tags.to_h { |tag| [tag, resolver.window_for(tag)] }.freeze
    end

    # The intersection of the ranges of all supported date tags, or nil when
    # they do not overlap.
    def resolve_window
      tag_windows.values.reduce { |combined, next_window| combined&.intersect(next_window) }
    end

    # The range each supported date tag resolves to, e.g.
    # "Today (2026-04-08 00:00:00.000000 UTC..2026-04-08 23:59:59.999999 UTC)".
    def range_descriptions
      tag_windows.map { |tag, tag_window| "#{tag} (#{tag_window})" }
    end
  end
end
