# frozen_string_literal: true

module Omnifocus
  # Builds the calendar ranges that OmniFocus date tags resolve to.
  #
  # Every range is a range of instants in the application's time zone, the
  # zone the calendar is built with. A range starts at 00:00:00 of its first
  # day and ends at the last instant of its last day that the datetime(6)
  # columns can represent.
  class DateTagCalendar
    # One microsecond, the resolution of the datetime(6) columns a
    # scheduling window is stored in.
    ONE_MICROSECOND = Rational(1, 1_000_000)

    # The number of days from the first day of a calendar week to its last.
    # A calendar week runs from Monday to Friday.
    WEEK_LAST_DAY_OFFSET = 4

    # The time zone the ranges are built in.
    attr_reader :zone

    def initialize(zone: Time.zone)
      raise ArgumentError, "a time zone is required to build date tag ranges" if zone.nil?

      @zone = zone
    end

    # The whole calendar day the given date falls on.
    def day(date)
      window(date, date)
    end

    # Monday through Friday of the calendar week the given date falls in.
    # A calendar week starts on Monday and ends on Friday.
    def week_of(date)
      monday = date.beginning_of_week(:monday)
      window(monday, monday + WEEK_LAST_DAY_OFFSET)
    end

    # The whole calendar month the given date falls in.
    def month_of(date)
      window(date.beginning_of_month, date.end_of_month)
    end

    private

    # The range that spans the first and the last of the given days.
    #
    # A day that the zone skips - a calendar day that never happens, like
    # Samoa's 2011-12-30 - has no instants of its own: the zone resolves its
    # midnight to the first instant that follows, which is the start of the
    # next day. The range of such a day would end before it starts, so it
    # collapses to that single instant instead of raising.
    def window(first_date, last_date)
      start = start_of_day(first_date)
      DateTagWindow.new(start, [end_of_day(last_date), start].max)
    end

    def start_of_day(date)
      zone.local(date.year, date.month, date.day)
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
