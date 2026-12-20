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
      "Today" => :today_window,
      "Tomorrow" => :tomorrow_window,
      "This Week" => :this_week_window,
      "Next Week" => :next_week_window,
      "This Month" => :this_month_window,
      "Next Month" => :next_month_window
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
      return send(RELATIVE_TAG_RULES.fetch(tag)) if RELATIVE_TAG_RULES.key?(tag)
      return weekday_window(tag) if WEEKDAY_NUMBERS.key?(tag)
      return month_of_year_window(tag) if MONTH_NUMBERS.key?(tag)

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

    def today_window
      calendar.day(today)
    end

    def tomorrow_window
      calendar.day(today + 1)
    end

    def this_week_window
      calendar.week_of(today)
    end

    def next_week_window
      calendar.week_of(today + 1.week)
    end

    def this_month_window
      calendar.month_of(today)
    end

    def next_month_window
      calendar.month_of(Date.new(today.year, today.month, 1) >> 1)
    end

    # The next occurrence of the named weekday, today included.
    def weekday_window(tag)
      days_ahead = (WEEKDAY_NUMBERS.fetch(tag) - today.wday) % 7
      calendar.day(today + days_ahead)
    end

    # The named month in the current year, or in the following year once that
    # month has ended.
    def month_of_year_window(tag)
      month_number = MONTH_NUMBERS.fetch(tag)
      year = if month_number >= today.month
        today.year
      else
        today.year + 1
      end
      calendar.month_of(Date.new(year, month_number, 1))
    end
  end
end
