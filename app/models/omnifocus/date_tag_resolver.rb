# frozen_string_literal: true

module Omnifocus
  # Resolves a single supported OmniFocus date tag into the range of
  # instants that tag covers.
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
  # The vocabulary and the rules that resolve it live in one class on
  # purpose: a supported tag and the window it resolves to must not be able
  # to drift apart. Turning calendar dates into ranges of instants is a
  # separate concern and lives in DateTagCalendar. Combining the ranges of
  # the tags a task carries is a third concern and lives in
  # DateTagSchedule.
  class DateTagResolver
    # The relative date tags, mapped to the rule that resolves them. The
    # mapping lives with the vocabulary so that every supported tag is
    # resolvable and no supported tag can fall through to an unknown one.
    RELATIVE_TAG_RULES = {
      "Today" => ->(calendar, today) { calendar.day(today) },
      "Tomorrow" => ->(calendar, today) { calendar.day(today + 1) },
      "This Week" => ->(calendar, today) { calendar.week_of(today) },
      "Next Week" => ->(calendar, today) { calendar.week_of(today + 1.week) },
      "This Month" => ->(calendar, today) { calendar.month_of(today) },
      "Next Month" => ->(calendar, today) { calendar.month_of(today.beginning_of_month.next_month) }
    }.freeze
    # The weekday tags, mapped to the day of the week used by Date#wday.
    WEEKDAY_NUMBERS = {
      "Monday" => 1,
      "Tuesday" => 2,
      "Wednesday" => 3,
      "Thursday" => 4,
      "Friday" => 5,
      "Saturday" => 6,
      "Sunday" => 0
    }.freeze
    # The month-of-year tags, mapped to their month number.
    MONTH_NUMBERS = {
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
    # Every tag of the supported vocabulary. It is derived from the groups
    # above, so a tag that cannot be resolved cannot be supported either.
    SUPPORTED_TAGS = (RELATIVE_TAG_RULES.keys + WEEKDAY_NUMBERS.keys + MONTH_NUMBERS.keys).freeze

    def initialize(now: Time.current, calendar: DateTagCalendar.new)
      @now = now
      @calendar = calendar
    end

    # True when the tag belongs to the supported vocabulary. A tag outside
    # it is an ordinary tag: it never resolves to a window.
    def supported?(tag)
      SUPPORTED_TAGS.include?(tag)
    end

    # The range of instants the tag covers.
    def window_for(tag)
      window = relative_window(tag) || weekday_window(tag) || month_of_year_window(tag)
      return window if window

      raise ArgumentError, "#{tag.inspect} is not a supported OmniFocus date tag"
    end

    private

    attr_reader :now, :calendar

    # The current calendar day in the time zone the ranges are built in. The
    # calendar owns the zone, so the day the tags resolve against and the
    # day the ranges are built in can never disagree.
    def today
      @today ||= now.in_time_zone(calendar.zone).to_date
    end

    # The range a relative tag covers, or nil when the tag is not a
    # relative one.
    def relative_window(tag)
      rule = RELATIVE_TAG_RULES[tag]
      rule&.call(calendar, today)
    end

    # The range a weekday tag covers, or nil when the tag is not a weekday.
    # It is the next occurrence of that weekday, today included.
    def weekday_window(tag)
      weekday = WEEKDAY_NUMBERS[tag]
      return if weekday.nil?

      days_ahead = (weekday - today.wday) % 7
      calendar.day(today + days_ahead)
    end

    # The range a month-of-year tag covers, or nil when the tag is not a
    # month of the year.
    def month_of_year_window(tag)
      month = MONTH_NUMBERS[tag]
      return if month.nil?

      calendar.month_of(month_date(month))
    end

    # The first day of the named month, in the year the month belongs to:
    # the current year, or the following year once that month has ended.
    def month_date(month_number)
      year = if month_number >= today.month
        today.year
      else
        today.year + 1
      end
      Date.new(year, month_number, 1)
    end
  end
end
