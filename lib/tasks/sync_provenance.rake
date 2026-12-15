# frozen_string_literal: true

require "optparse"

namespace :task_bridge do
  desc "backfill sync provenance and TaskBridge Web baseline records"
  task backfill_sync_provenance: :environment do
    extend GlobalOptions

    previous_options = Thread.current[:global_options]
    overrides = options.dup
    # Task options only arrive after rake's `--` separator; rake itself rejects
    # unknown options before it. Without a separator there is nothing to parse —
    # ARGV belongs to the host process (e.g. rspec's own options when this task
    # is invoked programmatically).
    separator_index = ARGV.index("--")
    arguments = separator_index ? ARGV[(separator_index + 1)..] : []
    pretend = false
    OptionParser.new do |parser|
      parser.on("-x", "--pretend", "Preview the backfill without making changes") { pretend = true }
    end.parse!(arguments)
    # This task's own flag decides whether it previews. An ambient `pretend`
    # option inherited from another task in the same process must neither
    # turn the backfill into a silent no-op (every outbox row would be
    # skipped) nor make it preview when the operator asked for the backfill.
    overrides[:pretend] = pretend
    self.options = overrides
    if pretend
      SyncBackfill::Preview.run!
    else
      SyncBackfill::SourceProvenance.run!
      SyncBackfill::Baseline.run!
    end
  ensure
    Thread.current[:global_options] = previous_options
  end
end
