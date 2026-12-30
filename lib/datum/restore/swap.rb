require "fileutils"
require "json"
require "pathname"

module Datum
  class Restore
    STAGING = "restore-staging".freeze
    LOST_AND_FOUND = "lost+found".freeze # a disk's own folder, not ours to move

    # Puts what a restore copied in beside the data (incoming) in the data's
    # place, and what was there aside (replaced). Every move is a rename on one
    # disk. Before the first, the names to move are written to a file (RECORD)
    # in the staging folder, removed after the last, so a swap that was stopped
    # part way is known by its record, whatever else lies in those folders.
    # While there is one, datum does not start (Swap.refuse_unfinished, asked
    # as Rails loads) and is not backed up; `bin/datum restore --undo` moves
    # everything back. Plain Ruby: it runs before the gems are loaded.
    class Swap
      # A record that cannot be followed. The message is a sentence for the operator.
      class Broken < StandardError
        def initialize(problem)
          super("#{problem}. Nothing was changed. Keep the whole data folder, and restore your backup into a new, empty data folder")
        end
      end

      RECORD = "swap.json".freeze
      UNFINISHED = "a restore was stopped before it finished, and the data folder holds only part of the data. " \
                   "Run bin/datum restore --undo to put back the data from before it, then restore again".freeze

      # Whether data holds a swap that was stopped part way.
      def self.unfinished?(data) = Pathname.new(data).join(STAGING, RECORD).file?

      def self.refuse_unfinished(data)
        abort "datum: #{UNFINISHED}." if unfinished?(data)
      end

      # The unfinished swap in data, from its record. What the record names is
      # moved and deleted, so all of it is checked before anything is: Broken
      # unless it names two of the restore's own folders and plain names.
      def self.unfinished(data)
        data = Pathname.new(data)
        staging = data.join(STAGING)
        record = JSON.parse(staging.join(RECORD).read)
        folders = %w[incoming replaced].map { |kind| own_folder(staging, kind, record[kind]) } if record.is_a?(Hash)
        lists = record.values_at("leaving", "arriving") if folders&.all?
        unless lists&.all? { |list| list.is_a?(Array) && list.all? { plain?(it) && ![ STAGING, LOST_AND_FOUND ].include?(it.downcase) } }
          raise Broken, "#{staging.join(RECORD)}, the list of what was moved, is damaged"
        end

        new(data, *folders, *lists)
      rescue JSON::ParserError, EncodingError
        raise Broken, "#{staging.join(RECORD)}, the list of what was moved, is damaged"
      end

      # The name of one thing in a folder, never a path to somewhere else.
      def self.plain?(name)
        name.is_a?(String) && name.valid_encoding? && !name.empty? && ![ ".", ".." ].include?(name) && !name.match?(%r{[/\0]})
      end

      def self.own_folder(staging, kind, name)
        return unless plain?(name) && name.start_with?(kind)

        folder = staging.join(name)
        folder if folder.directory? && !folder.symlink? && !staging.symlink?
      end
      private_class_method :plain?, :own_folder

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
      # are, so it can be stopped and run again. What was put in the data
      # folder since (a new upload, the log SQLite keeps beside a database that
      # arrived) is set aside first, before anything old is back beside it.
      def undo
        gone = @leaving.find { it.end_with?(".sqlite3") && !there?(@replaced.join(it)) && (arrived?(it) || !there?(@data.join(it))) }
        raise Broken, "#{gone} from before the restore is missing" if gone

        @data.children.map { it.basename.to_s }.each { set_aside(it) if since?(it) }
        @arriving.each { File.rename(@data.join(it), @incoming.join(it)) if arrived?(it) && there?(@data.join(it)) }
        @leaving.each { File.rename(@replaced.join(it), @data.join(it)) if there?(@replaced.join(it)) }
        File.delete(@record)
      end

      # Where undo puts what it sets aside: named after incoming, so an undo
      # that is run again uses the same one.
      def aside = @incoming.dirname.join(@incoming.basename.to_s.sub("incoming", "set-aside"))

      # What was set aside and where, in a sentence, or nil.
      def aside_notice
        return unless aside.directory?

        "What was put in the data folder after the restore stopped is not part of that data. It is in #{aside}: " \
          "#{aside.children.map { it.basename.to_s }.sort.join(", ")}. Delete that folder if you do not need it."
      end

      private
        def there?(path) = path.exist? || path.symlink?

        # Whether what is in the data folder by that name is the backup's.
        def arrived?(name) = @arriving.include?(name) && !there?(@incoming.join(name))

        # Whether it is neither the backup's nor what was there before. A log
        # beside an old database that has not moved is that database's own.
        def since?(name)
          return false if [ STAGING, LOST_AND_FOUND ].include?(name) || arrived?(name)
          return there?(@replaced.join(name)) if @leaving.include?(name)
          return true if @arriving.include?(name)
          return false if name == Backup::SECRET

          database = name.sub(/-(wal|shm|journal)\z/, "")
          !@leaving.include?(database) || arrived?(database) || there?(@replaced.join(database))
        end

        def set_aside(name)
          FileUtils.mkdir_p(aside, mode: 0o700)
          target = aside.join(name)
          target = aside.join("#{name}.#{(2..).find { !there?(aside.join("#{name}.#{it}")) }}") if there?(target)
          File.rename(@data.join(name), target)
        end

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
