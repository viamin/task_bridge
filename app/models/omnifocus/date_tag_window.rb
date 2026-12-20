# frozen_string_literal: true

module Omnifocus
  # A range of instants: the scheduling window a date tag resolves to.
  #
  # The window is a range of instants, not a pair of wall-clock times, so it
  # always carries a time zone with it.
  class DateTagWindow
    # The first instant of the window.
    attr_reader :start

    # The last instant of the window.
    attr_reader :finish

    def initialize(start, finish)
      # A window covers a non-empty range of instants. An inverted window
      # would silently schedule a task before it can start, so it is a bug
      # that has to stop here rather than reach a target service.
      raise ArgumentError, "a window cannot end before it starts" if start > finish

      @start = start
      @finish = finish
    end

    # The overlapping part of two windows, or nil when they do not overlap.
    def intersect(other)
      overlapping_start = [start, other.start].max
      overlapping_finish = [finish, other.finish].min
      return if overlapping_start > overlapping_finish

      self.class.new(overlapping_start, overlapping_finish)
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
end
