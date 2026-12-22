# frozen_string_literal: true

module Omnifocus
  # A range of instants: the scheduling window a date tag resolves to.
  #
  # The window is a range of instants, not a pair of wall-clock times, so it
  # always carries a time zone with it.
  class DateTagWindow
    # The format a window is reported in: the date, the time with
    # microseconds, and the time zone.
    REPORT_FORMAT = "%F %T.%6N %Z"

    # The first instant of the window.
    attr_reader :starts_at

    # The last instant of the window.
    attr_reader :ends_at

    def initialize(starts_at, ends_at)
      # A window covers a non-empty range of instants, and both of its
      # bounds have to be there: a missing bound is a bug that has to stop
      # here rather than reach a target service.
      raise ArgumentError, "a window needs a start and an end" if starts_at.nil? || ends_at.nil?
      # An inverted window would silently schedule a task before it can
      # start, so it is a bug that has to stop here as well.
      raise ArgumentError, "a window cannot end before it starts" if starts_at > ends_at

      @starts_at = starts_at
      @ends_at = ends_at
      # A window is a value: the bounds it was built with never change, so
      # it can be shared without a caller changing it underneath another.
      freeze
    end

    # The overlapping part of two windows, or nil when they do not overlap.
    def intersect(other)
      overlapping_start = [starts_at, other.starts_at].max
      overlapping_finish = [ends_at, other.ends_at].min
      return if overlapping_start > overlapping_finish

      self.class.new(overlapping_start, overlapping_finish)
    end

    # The window as a readable range, e.g.
    # "2026-04-13 00:00:00.000000 UTC..2026-04-17 23:59:59.999999 UTC".
    # The time zone is part of the range: the window is a range of
    # instants, and without the zone the report cannot be read.
    def to_s
      "#{starts_at.strftime(REPORT_FORMAT)}..#{ends_at.strftime(REPORT_FORMAT)}"
    end
  end
end
