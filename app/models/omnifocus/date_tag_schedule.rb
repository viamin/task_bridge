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
  #
  # The vocabulary and the rules that resolve it live in one class on purpose:
  # a supported tag and the window it resolves to must not be able to drift
  # apart. The class therefore exceeds the usual size target.
  class DateTagSchedule
    # The relative date tags, mapped to the window they resolve to. The
    # mapping lives with the vocabulary so that every supported tag is
    # resolvable and no supported tag can fall through to an unknown one.
    RELATIVE_TAGS = {
      "Today" => :today_window,
      "Tomorrow" => :tomorrow_window,
      "This Week" => :this_week_window,
      "Next Week" => :next_week_window,
      "This Month" => :this_month_window,
      "Next Month" => :next_month_window
    }.freeze
    # The weekday tags, mapped to the day of the week used by Date#wday.
    WEEKDAY_TAGS = {
      "Monday" => 1,
      "Tuesday" => 2,
      "Wednesday" => 3,
      "Thursday" => 4,
      "Friday" => 5,
      "Saturday" => 6,
      "Sunday" => 0
    }.freeze
    # The month-of-year tags, mapped to their month number.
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
    SUPPORTED_TAGS = (RELATIVE_TAGS.keys + WEEKDAY_TAGS.keys + MONTH_OF_YEAR_TAGS.keys).freeze

    # One microsecond, the resolution of the datetime(6) columns the
    # scheduling window is stored in.
    ONE_MICROSECOND = Rational(1, 1_000_000)

    # The supported date tags found on the task, in the order they appear.
    attr_reader :date_tags

    # The range each supported date tag resolves to, keyed by tag.
    attr_reader :windows

    def initialize(tags:, now: Time.current)
      @date_tags = (Array(tags) & SUPPORTED_TAGS).freeze
      @now = now
      @windows = date_tags.to_h { |tag| [tag, window_for(tag)] }.freeze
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

    # The range each supported date tag resolves to, described for the
    # conflict report, e.g.
    # "Today (2026-04-08 00:00:00.000000 UTC..2026-04-08 23:59:59.999999 UTC)".
    def range_descriptions
      windows.map { |tag, tag_window| "#{tag} (#{tag_window})" }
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

      # The window as a readable range, e.g.
      # "2026-04-13 00:00:00.000000 UTC..2026-04-17 23:59:59.999999 UTC".
      # The time zone is part of the range: the window is a range of
      # instants, and without the zone the report cannot be read.
      def to_s
        time_format = "%F %T.%6N %Z"
        "#{start.strftime(time_format)}..#{finish.strftime(time_format)}"
      end
    end

    private

    attr_reader :now, :window

    # The current calendar day in the application's time zone.
    def today
      @today ||= now.in_time_zone.to_date
    end

    # The intersection of the ranges of all supported date tags, or nil when
    # they do not overlap.
    def resolve_window
      windows.values.reduce { |combined, next_window| combined&.intersect(next_window) }
    end

    # The window of a single supported date tag.
    def window_for(tag)
      relative_window = RELATIVE_TAGS[tag]
      return send(relative_window) if relative_window

      named_window(tag)
    end

    # The window of a weekday tag or of a month-of-year tag.
    def named_window(tag)
      if WEEKDAY_TAGS.key?(tag)
        weekday_window(tag)
      else
        month_of_year_window(tag)
      end
    end

    def today_window
      day_window(today)
    end

    def tomorrow_window
      day_window(today + 1)
    end

    def this_week_window
      week_window(0)
    end

    def next_week_window
      week_window(7)
    end

    def this_month_window
      month_window(Date.new(today.year, today.month, 1))
    end

    def next_month_window
      month_window(Date.new(today.year, today.month, 1) >> 1)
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
      year = if month_number >= today.month
        today.year
      else
        today.year + 1
      end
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
    # represent. It is one microsecond before the start of the next day, so
    # that it stays inside the calendar day even in the time zones where the
    # wall clock 23:59:59.999999 does not exist or is ambiguous. Wherever that
    # wall clock exists, this is exactly 23:59:59.999999.
    def end_of_day(date)
      start_of_day(date + 1) - ONE_MICROSECOND
    end
  end
end
