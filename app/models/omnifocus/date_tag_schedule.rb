# frozen_string_literal: true

module Omnifocus
  # Resolves the supported OmniFocus date tags into a scheduling window.
  #
  # The vocabulary and the resolution rules come from the owner decisions
  # recorded on issue #107 (see docs/omnifocus-date-tags.md):
  #
  #   * Today / Tomorrow         - the entire calendar day
  #   * This Week / Next Week    - Monday through Friday of that week
  #   * This Month / Next Month  - the entire calendar month
  #   * Monday .. Sunday         - the next occurrence of that weekday
  #   * "01 - January" .. "12 - December" - that month, this year or the next
  #
  # Tags outside that vocabulary are ordinary tags: they never produce a
  # scheduling window and never trigger a conflict.
  class DateTagSchedule
    DAY_TAGS = %w[Today Tomorrow].freeze
    WEEK_TAGS = ["This Week", "Next Week"].freeze
    MONTH_TAGS = ["This Month", "Next Month"].freeze
    # Weekday names mapped to the day-of-week numbers used by Date#wday.
    WEEKDAY_TAGS = {
      "Monday" => 1,
      "Tuesday" => 2,
      "Wednesday" => 3,
      "Thursday" => 4,
      "Friday" => 5,
      "Saturday" => 6,
      "Sunday" => 0
    }.freeze
    # Month-of-year tag names mapped to their month number.
    MONTH_OF_YEAR_TAGS = {
      "01 - January" => 1,
      "02 - February" => 2,
      "03 - March" => 3,
      "04 - April" => 4,
      "05 - May" => 5,
      "06 - June" => 6,
      "07 - July" => 7,
      "08 - August" => 8,
      "09 - September" => 9,
      "10 - October" => 10,
      "11 - November" => 11,
      "12 - December" => 12
    }.freeze
    SUPPORTED_TAGS = (DAY_TAGS + WEEK_TAGS + MONTH_TAGS + WEEKDAY_TAGS.keys + MONTH_OF_YEAR_TAGS.keys).freeze

    # The supported date tags found on the task, in the order they appear.
    attr_reader :date_tags

    def initialize(tags:, now: Time.current)
      @date_tags = Array(tags) & SUPPORTED_TAGS
      @now = now
      @window = resolve_window
    end

    # The first instant of the scheduling window, or nil when the task has no
    # supported date tag or its date tags do not resolve to a single window.
    def start
      window&.start
    end

    # The last instant of the scheduling window, or nil when there is no
    # window. The value is the last instant the datetime(6) columns can
    # represent, so it never falls back to nanosecond precision.
    def finish
      window&.finish
    end

    # True when the supported date tags do not overlap. The task then syncs
    # without tag-derived dates and the conflict is reported.
    def conflict?
      window.nil? && date_tags.size > 1
    end

    # The first and last instant of a scheduling window.
    class Window
      attr_reader :start, :finish

      def initialize(start, finish)
        @start = start
        @finish = finish
      end

      # The overlapping part of two windows, or nil when they do not overlap.
      def intersect(other)
        overlapping_start = [start, other.start].max
        overlapping_finish = [finish, other.finish].min
        return if overlapping_start > overlapping_finish

        Window.new(overlapping_start, overlapping_finish)
      end
    end

    private

    attr_reader :now, :window

    def today
      now.to_date
    end

    # The intersection of the ranges of all supported date tags, or nil when
    # they do not overlap.
    def resolve_window
      date_tags.map { |tag| window_for(tag) }.reduce { |combined, window| combined&.intersect(window) }
    end

    def window_for(tag)
      case tag
      when "Today" then day_window(today)
      when "Tomorrow" then day_window(today + 1)
      when "This Week" then week_window(0)
      when "Next Week" then week_window(7)
      when "This Month" then month_window(Date.new(today.year, today.month, 1))
      when "Next Month" then month_window(Date.new(today.year, today.month, 1) >> 1)
      else named_window(tag)
      end
    end

    def named_window(tag)
      if WEEKDAY_TAGS.key?(tag)
        weekday_window(tag)
      else
        month_of_year_window(tag)
      end
    end

    # The next occurrence of the named weekday, today included.
    def weekday_window(tag)
      days_ahead = (WEEKDAY_TAGS.fetch(tag) - today.wday) % 7
      day_window(today + days_ahead)
    end

    # The named month in the current year, or in the following year once that
    # month has ended.
    def month_of_year_window(tag)
      month_number = MONTH_OF_YEAR_TAGS.fetch(tag)
      year = month_number >= today.month ? today.year : today.year + 1
      month_window(Date.new(year, month_number, 1))
    end

    def day_window(date)
      Window.new(start_of_day(date), end_of_day(date))
    end

    # Monday through Friday of the current week, or of the week that starts
    # `offset_days` later.
    def week_window(offset_days)
      monday = today.beginning_of_week(:monday) + offset_days
      Window.new(start_of_day(monday), end_of_day(monday + 4))
    end

    def month_window(month_start)
      Window.new(start_of_day(month_start), end_of_day(month_start.end_of_month))
    end

    def start_of_day(date)
      Time.zone.local(date.year, date.month, date.day)
    end

    # The last instant of the calendar day that the datetime(6) columns can
    # represent: 23:59:59.999999 in the application time zone.
    def end_of_day(date)
      Time.zone.local(date.year, date.month, date.day, 23, 59, 59, 999_999)
    end
  end
end
