require "json"
require "time"

module Website
  # What the website reads of the database of a data repository, entries.sqlite (editor: core/src/sqlite-rows.ts): the entries its pages are made of, and the
  # dates of the events (the table `dates`: every date of every event of this year and the next, with places and programme). A database without entries gives
  # a site without entries.
  class Database
    # The form of entries.sqlite this reads (core/scripts/sqlite-write.ts, SQLITE_VERSION): another one is an error, not a guess.
    VERSION = 3

    def initialize(path)
      raise "#{path} does not exist: make it with bin/data (or set DATABASE_FILE)" unless File.exist?(path)
      @path = path
    end

    # The entries as they are in their files. `type` is the type alone ("place", also for a "place:locality:city").
    def records
      open do |db|
        db.execute("SELECT type, data FROM entries ORDER BY id").map { |type, json| JSON.parse(json).merge("type" => type) }
      end
    end

    # The dates in the form `Calendar` takes: {"generated" => ..., "events" => [...]}.
    def calendar_data
      open do |db|
        events = db.execute("SELECT data FROM dates ORDER BY start, title").map { |(json)| JSON.parse(json) }
        generated = db.get_first_value("SELECT value FROM meta WHERE key = 'generated'") || Time.now.utc.iso8601(3)
        { "generated" => generated.to_s, "events" => events }
      end
    end

    private

    def open
      require "sqlite3"
      db = SQLite3::Database.new(@path, readonly: true)
      version = db.get_first_value("PRAGMA user_version")
      raise "#{@path} has version #{version}, this reads version #{VERSION}: make it again with the editor of the same state (gh workflow run validate.yml in the data repository)" unless version == VERSION
      yield db
    ensure
      db&.close
    end
  end
end
