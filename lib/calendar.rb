require "date"
require "json"
require "time"
require "uri"

module Website
  # The calendar of the events: calendar.json as the data repository's CI makes it (core/src/calendar.ts), every date of every event for the
  # current year to the end of the year after, the programme (the parts of an event) under the date it falls into. Dates are local time (Europe/Berlin):
  # "2027-07-16" is a day, "2027-07-16T16:00" a day with a time.
  class Calendar
    Part  = Struct.new(:id, :title, :start, :end, keyword_init: true)
    Entry = Struct.new(:id, :title, :start, :end, :note, :places, :parts, keyword_init: true)

    WEEKDAYS = %w[Sonntag Montag Dienstag Mittwoch Donnerstag Freitag Samstag].freeze
    WEEKDAYS_SHORT = %w[So Mo Di Mi Do Fr Sa].freeze

    attr_reader :generated, :from, :to, :events

    def self.load(path)
      return unless path && File.exist?(path)
      new(JSON.parse(File.read(path)))
    end

    def initialize(json)
      @generated = json["generated"].to_s
      @from = Date.parse(json["from"])
      @to   = Date.parse(json["to"])
      @events = Array(json["events"]).map do |e|
        Entry.new(id: e["id"], title: e["title"], start: e["start"], end: e["end"], note: e["note"], places: Array(e["places"]),
                  parts: Array(e["parts"]).map { |p| Part.new(id: p["id"], title: p["title"], start: p["start"], end: p["end"]) })
      end
    end

    def self.day(text)
      Date.parse(text[0, 10])
    end

    def self.time(text)
      text.to_s[11, 5]
    end

    def self.last_day(entry)
      day(entry.end || entry.start)
    end

    # What is still to come on `today` (a date that goes on today is still to come).
    def upcoming(today)
      events.select { |e| self.class.last_day(e) >= today }
    end

    # The dates still to come, by month: [[Date of the first of the month, [entries]], ...]. A date that began before this month is in this one.
    def months(today)
      this = Date.new(today.year, today.month, 1)
      upcoming(today).group_by { |e| [Date.new(self.class.day(e.start).year, self.class.day(e.start).month, 1), this].max }.sort_by(&:first)
    end

    # The dates of one event still to come.
    def for_event(id, today, limit = 5)
      upcoming(today).select { |e| e.id == id }.first(limit)
    end

    # The dates of a part of an event still to come: [[the date of the event, the part]].
    def for_part(id, today, limit = 5)
      upcoming(today).flat_map { |e| e.parts.select { |p| p.id == id && self.class.day(p.end || p.start) >= today }.map { |p| [e, p] } }.first(limit)
    end

    # The feed for calendar programs (RFC 5545). A date with parts is one date over its days, every part is a date of its own with its time.
    def ics(data, base_url, name)
      host = URI(base_url).host
      stamp = (Time.parse(generated).utc rescue Time.now.utc).strftime("%Y%m%dT%H%M%SZ")
      lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//#{name}//Kalender//DE", "CALSCALE:GREGORIAN", "METHOD:PUBLISH",
               "X-WR-CALNAME:#{escape("#{name}: Veranstaltungen")}", "X-WR-TIMEZONE:Europe/Berlin", "REFRESH-INTERVAL;VALUE=DURATION:PT15M", "X-PUBLISHED-TTL:PT15M", *TIMEZONE]
      events.each do |event|
        record = data[event.id]
        url = record && record["url"] ? "#{base_url}#{record["url"]}" : nil
        uid = "#{event.id}-#{event.start.delete("-:")}@#{host}"
        lines.concat(vevent(uid, stamp, event.title, event.start, event.end, place_text(event.places), event.note, url))
        event.parts.each do |part|
          part_record = data[part.id]
          part_url = part_record && part_record["url"] ? "#{base_url}#{part_record["url"]}" : url
          lines.concat(vevent("#{part.id}-#{part.start.delete("-:")}@#{host}", stamp, "#{part.title} (#{event.title})", part.start, part.end, place_text(event.places), nil, part_url, related: uid))
        end
      end
      lines << "END:VCALENDAR"
      lines.flat_map { |line| fold(line) }.join("\r\n") + "\r\n"
    end

    TIMEZONE = [
      "BEGIN:VTIMEZONE", "TZID:Europe/Berlin",
      "BEGIN:DAYLIGHT", "TZOFFSETFROM:+0100", "TZOFFSETTO:+0200", "TZNAME:CEST", "DTSTART:19700329T020000", "RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU", "END:DAYLIGHT",
      "BEGIN:STANDARD", "TZOFFSETFROM:+0200", "TZOFFSETTO:+0100", "TZNAME:CET", "DTSTART:19701025T030000", "RRULE:FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU", "END:STANDARD",
      "END:VTIMEZONE"
    ].freeze

    private

    def place_text(places)
      places.map { |p| p["name"] }.join(", ")
    end

    def vevent(uid, stamp, summary, start, finish, location, note, url, related: nil)
      lines = ["BEGIN:VEVENT", "UID:#{uid}", "DTSTAMP:#{stamp}", "SUMMARY:#{escape(summary)}"]
      timed = start.include?("T")
      if timed
        lines << "DTSTART;TZID=Europe/Berlin:#{local(start)}"
        # An end that is only a day, for a date with a time: the end of that day.
        lines << "DTEND;TZID=Europe/Berlin:#{finish.include?("T") ? local(finish) : "#{finish.delete("-")}T235900"}" if finish
      else
        lines << "DTSTART;VALUE=DATE:#{start.delete("-")}"
        last = self.class.day(finish || start)
        lines << "DTEND;VALUE=DATE:#{(last + 1).strftime("%Y%m%d")}"
      end
      lines << "LOCATION:#{escape(location)}" unless location.to_s.empty?
      lines << "DESCRIPTION:#{escape(note)}" if note && !note.empty?
      lines << "URL:#{url}" if url
      lines << "RELATED-TO;RELTYPE=PARENT:#{related}" if related
      lines << "END:VEVENT"
    end

    def local(text)
      date, time = text.split("T")
      "#{date.delete("-")}T#{time.delete(":")}00"
    end

    def escape(text)
      text.to_s.gsub("\\") { "\\\\" }.gsub(";") { "\\;" }.gsub(",") { "\\," }.gsub(/\r?\n/) { "\\n" }
    end

    # Lines are at most 75 octets; a longer one goes on in the next line after a space.
    def fold(line)
      return [line] if line.bytesize <= 75
      out = []
      current = +""
      limit = 75
      line.each_char do |char|
        if current.bytesize + char.bytesize > limit
          out << current
          current = +" "
          limit = 75
        end
        current << char
      end
      out << current
    end
  end
end
