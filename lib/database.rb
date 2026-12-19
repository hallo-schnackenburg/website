require "json"
require "time"

module Website
  # What the website reads of the database of a data repository besides its pages: the dates of the events, from entries.sqlite (editor:
  # core/src/sqlite-rows.ts, the table `dates`: every date of every event of this year and the next, with places and programme).
  class Database
    def initialize(path)
      raise "#{path} does not exist: make it with bin/data (or set DATABASE_FILE)" unless File.exist?(path)
      @path = path
    end

    # The dates in the form `Calendar` takes: {"generated" => ..., "events" => [...]}.
    def calendar_data
      require "sqlite3"
      db = SQLite3::Database.new(@path, readonly: true)
      events = db.execute("SELECT data FROM dates ORDER BY start, title").map { |(json)| JSON.parse(json) }
      generated = db.get_first_value("SELECT value FROM meta WHERE key = 'generated'") || Time.now.utc.iso8601(3)
      { "generated" => generated.to_s, "events" => events }
    ensure
      db&.close
    end
  end
end
