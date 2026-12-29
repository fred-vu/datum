require "fileutils"
require "json"
require "pathname"

module Datum
  class Restore
    STAGING = "restore-staging".freeze

    # Puts what a restore copied in beside the data (incoming) in the data's
    # place, and what was there aside (replaced). Every move is a rename on one
    # disk. Before the first, the names to move are written to a file (RECORD)
    # in the staging folder, removed after the last, so a swap that was stopped
    # part way is known by its record, whatever else lies in those folders.
    # While there is one, datum does not start (Swap.refuse_unfinished, asked
    # as Rails loads) and is not backed up; `bin/datum restore --undo` moves
    # everything back. Plain Ruby: it runs before the gems are loaded.
    class Swap
      RECORD = "swap.json".freeze
      UNFINISHED = "a restore was stopped before it finished, and the data folder holds only part of the data. " \
                   "Run bin/datum restore --undo to put back the data from before it, then restore again".freeze

      # Whether data holds a swap that was stopped part way.
      def self.unfinished?(data) = Pathname.new(data).join(STAGING, RECORD).file?

      def self.refuse_unfinished(data)
        abort "datum: #{UNFINISHED}." if unfinished?(data)
      end

      # The unfinished swap in data, from its record.
      def self.unfinished(data)
        staging = Pathname.new(data).join(STAGING)
        record = JSON.parse(staging.join(RECORD).read)
        new(Pathname.new(data), staging.join(record.fetch("incoming")), staging.join(record.fetch("replaced")), record.fetch("leaving"), record.fetch("arriving"))
      end

      attr_reader :incoming, :replaced

      # leaving and arriving: the names moved out of data, and into it.
      def initialize(data, incoming, replaced, leaving, arriving)
        @data, @incoming, @replaced, @leaving, @arriving = data, incoming, replaced, leaving, arriving
        @record = data.join(STAGING, RECORD)
      end

      # Whatever stops it (an error, an interrupt), the moves made are undone.
      def run
        write_record
        @leaving.each { File.rename(@data.join(it), @replaced.join(it)) }
        @arriving.each { File.rename(@incoming.join(it), @data.join(it)) }
        File.delete(@record)
      rescue Exception
        @record.exist? ? undo : FileUtils.rm_f(beside)
        raise
      end

      # Moves everything back. Which moves were made is read from where things
      # are, so it can be stopped and run again.
      def undo
        @arriving.each { File.rename(@data.join(it), @incoming.join(it)) unless there?(@incoming.join(it)) }
        @leaving.each { File.rename(@replaced.join(it), @data.join(it)) if there?(@replaced.join(it)) }
        File.delete(@record)
      end

      private
        def there?(path) = path.exist? || path.symlink?

        def beside = "#{@record}.new"

        # Whole on the disk before anything moves: written beside, then renamed.
        def write_record
          File.open(beside, "w", 0o600) do |file|
            file.write(JSON.generate("incoming" => @incoming.basename.to_s, "replaced" => @replaced.basename.to_s, "leaving" => @leaving, "arriving" => @arriving))
            file.fsync
          end
          File.rename(beside, @record)
        end
    end
  end
end
