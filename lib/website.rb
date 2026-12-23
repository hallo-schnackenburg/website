require "cgi"
require "date"
require "erb"
require "fileutils"
require "json"
require "set"
require "time"
require "kramdown"
require "kramdown-parser-gfm"
require_relative "calendar"

module Website
  # The day in Berlin, whatever time zone the machine has (the runners are on UTC): the calendar is cut at it.
  def self.berlin_today
    zone = ENV["TZ"]
    ENV["TZ"] = "Europe/Berlin"
    Date.parse(Time.now.strftime("%Y-%m-%d"))
  ensure
    zone ? ENV["TZ"] = zone : ENV.delete("TZ")
  end

  ROOT = File.expand_path("..", __dir__)

  # What an id looks like: one that leads nowhere is not taken for a name.
  ID = /\A[0-9a-hjkmnp-tv-z]{26}\z/

  MONTHS = %w[Januar Februar März April Mai Juni Juli August September Oktober November Dezember].freeze

  # Entity types: URL segment, singular label, plural label, schema.org type.
  ENTITY_TYPES = {
    "place"        => { path: "orte",            one: "Ort",            many: "Orte",            schema: "Place" },
    "person"       => { path: "personen",        one: "Person",         many: "Personen",        schema: "Person" },
    "organization" => { path: "organisationen",  one: "Organisation",   many: "Organisationen",  schema: "Organization" },
    "event"        => { path: "veranstaltungen", one: "Veranstaltung",  many: "Veranstaltungen", schema: "Event" },
    "thing"        => { path: "dinge",           one: "Ding",           many: "Dinge",           schema: "Thing" }
  }.freeze

  DIRECTORY_PATH = "verzeichnis".freeze

  class Config
    attr_reader :out_dir, :base_url, :files_base_url, :site_name, :database_file, :noindex, :icon, :analytics_token

    def initialize(env = ENV)
      @out_dir        = File.join(ROOT, "_site")
      @base_url       = env.fetch("BASE_URL", "https://schnackenburg.de").chomp("/")
      files_base_url = env["FILES_BASE_URL"].to_s.strip
      abort "FILES_BASE_URL is not set: the public base URL of the object storage (https://<bucket>.<endpoint host>). Images are only taken from there." if files_base_url.empty?
      @files_base_url = files_base_url.chomp("/")
      @site_name      = env.fetch("SITE_NAME", "Schnackenburg")
      # entries.sqlite of the branch `artifacts` of the data repo (bin/data makes one from the local data): everything on the site is made of it.
      @database_file  = File.expand_path(env.fetch("DATABASE_FILE", File.join("tmp", "entries.sqlite")), ROOT)
      @noindex        = env["NOINDEX"] == "1" # test deployments: not for search engines
      # Where the site runs: production, dev or test (the build workflow says it); nothing said is the own machine. It has its own colour of icon.
      environment = env.fetch("ENVIRONMENT", "local")
      abort "ENVIRONMENT is #{environment}, but must be local, dev, staging, test or production." unless %w[local dev staging test production].include?(environment)
      @icon = environment == "production" ? "website" : "website-#{environment}"
      @analytics_token = env["WEB_ANALYTICS_TOKEN"].to_s[/\A\h{32}\z/] # Cloudflare Web Analytics (no cookies); none: nothing is counted
    end
  end

  module Slug
    TRANSLIT = { "ä" => "ae", "ö" => "oe", "ü" => "ue", "Ä" => "ae", "Ö" => "oe", "Ü" => "ue", "ß" => "ss" }.freeze

    def self.call(text)
      s = text.to_s.gsub(/[äöüÄÖÜß]/, TRANSLIT).gsub("&", " und ")
      s = s.unicode_normalize(:nfkd).gsub(/\p{Mn}/, "")
      s.downcase.gsub(/[^a-z0-9]+/, "-").gsub(/\A-+|-+\z/, "")
    end
  end

  # Takes the entries of the database and derives everything the views need:
  # URLs, backlinks, excerpts, image URLs. Nothing here is stored back.
  class Data
    attr_reader :config, :folders, :contents, :entities, :objects
    attr_accessor :calendar

    def initialize(config, records, now: Time.now)
      @config = config
      @by_id = records.to_h { |record| [record["id"], record.merge("backlinks" => [])] }
      @used_paths = Set.new([DIRECTORY_PATH, "assets", "kalender"])
      sort_records(now)
      assign_urls
      link_backlinks
    end

    def [](id)
      @by_id[id]
    end

    def entities_of(type)
      entities.select { |e| e["type"] == type }.sort_by { |e| e["name"].to_s.downcase }
    end

    def contents_in(folder)
      contents.select { |c| c["parent"] == folder["id"] }
    end

    def latest(n)
      contents.first(n)
    end

    # The public URL of the picture of an object, from the object storage. `preview: true` takes the small preview where the
    # file has one (for lists and cards); without it, or without a preview, the main file.
    def image_url(object, preview: false)
      return unless object
      files = Array(object["files"])
      file  = files.find { |f| f["role"] == "main" } || files.first
      return unless file && file["path"]
      path = (Array(file["variants"]).find { |v| v["kind"] == "preview" } || {})["path"] if preview
      "#{config.files_base_url}/#{path || file["path"]}"
    end

    def first_object(content)
      id = content.dig("text", "body").to_s[/\]\(object:([0-9a-z]+)\)/, 1] || Array(content["objects"]).first
      self[id]
    end

    def excerpt(content, length = 180)
      text = content.dig("text", "teaser") || content.dig("text", "summary") || content.dig("text", "body").to_s
      plain = text.lines
                  .reject { |l| l =~ /\A\s*(#|!\[|\||-{3,})/ }
                  .join(" ")
                  .gsub(/!\[[^\]]*\]\([^)]*\)/, "")
                  .gsub(/\[([^\]]*)\]\([^)]*\)/, '\1')
                  .gsub(/[*_`>]+|~~/, "")
                  .gsub(/\s+/, " ").strip
      return plain if plain.length <= length
      plain[0, length].sub(/\s+\S*\z/, "") + " …"
    end

    def label(record)
      record["title"] || record["name"] || record["id"]
    end

    def public_tags(content)
      Array(content["tags"]).reject { |t| t.start_with?("_") }
    end

    private

    def sort_records(now)
      all = @by_id.values
      @folders  = all.select { |r| r["type"] == "folder" && r["of"] == "content" }
      # A content is on the site from the moment it is published.
      @contents = all.select { |r| r["type"] == "content" && (at = moment(r["published_at"])) && at <= now && r["published"] = Date.parse(r["published_at"][0, 10]) }
                     .sort_by { |c| [moment(c["published_at"]), c["title"].to_s] }.reverse
      @entities = all.select { |r| ENTITY_TYPES.key?(r["type"]) }
      @objects  = all.select { |r| r["type"] == "object" }

      @folders.select! { |f| contents_in(f).any? }
      @folders.sort_by! { |f| f["name"].to_s.downcase }
    end

    def moment(text)
      Time.iso8601(text.to_s)
    rescue ArgumentError
      nil
    end

    def assign_urls
      folders.each do |folder|
        folder["path"] = unique_path(nil, folder["name"], folder["id"])
        folder["url"]  = "/#{folder["path"]}/"
      end

      contents.each do |content|
        folder = self[content["parent"]]
        prefix = folder && folder["path"] ? folder["path"] : "inhalte"
        content["folder"] = folder if folder && folder["url"]
        content["path"]   = "#{prefix}/#{lasting_slug(content["title"], content["id"])}"
        content["url"]    = "/#{content["path"]}/"
      end

      entities.each do |entity|
        prefix = "#{DIRECTORY_PATH}/#{ENTITY_TYPES[entity["type"]][:path]}"
        entity["path"] = "#{prefix}/#{lasting_slug(entity["name"], entity["id"])}"
        entity["url"]  = "/#{entity["path"]}/"
      end
    end

    # The name for people, and the end of the id: with it the old address of an entry that was renamed or moved is found again (assets/moved.js).
    def lasting_slug(text, id)
      slug = Slug.call(text)
      slug.empty? ? id : "#{slug}-#{id.chars.last(6).join}"
    end

    def unique_path(prefix, text, id)
      slug = Slug.call(text)
      slug = id if slug.empty?
      path = [prefix, slug].compact.join("/")
      path = [prefix, "#{slug}-#{id[-6..]}"].compact.join("/") if @used_paths.include?(path)
      @used_paths << path
      path
    end

    def link_backlinks
      contents.each do |content|
        content["about_records"] = Array(content["about"]).filter_map { |id| self[id] }.select { |r| r["url"] }
        content["about_records"].each { |target| target["backlinks"] << content }
      end
    end
  end

  # Renders markdown and turns object references into figures.
  class Markdown
    IMG = /<img\b[^>]*>/
    OBJECT_IMG_PARAGRAPH = %r{<p>((?:\s*<img\b[^>]*src="object:[0-9a-z]+"[^>]*>\s*)+)</p>}

    def initialize(data)
      @data = data
    end

    BARE_URL = %r{(?<!\]\()(?<![<\["'=/\w])https?://[^\s<>"]+}

    # Markdown has no links for bare addresses: they get angle brackets (not the ones that already are in a link; trailing punctuation stays outside).
    def autolink(text)
      text.to_s.gsub(BARE_URL) do |url|
        tail = url[/[.,;:!?)\]]+\z/].to_s
        keep = tail.start_with?(")") && url.count("(") >= url.count(")") ? 1 : 0
        cut = tail.length - keep
        url, rest = cut.positive? ? [url[0...-cut], url[-cut..]] : [url, ""]
        "<#{url}>#{rest}"
      end
    end

    def call(text)
      html = Kramdown::Document.new(autolink(text), input: "GFM", hard_wrap: false, auto_ids: true).to_html
      html = html.gsub(OBJECT_IMG_PARAGRAPH) do
        images = Regexp.last_match(1).scan(IMG)
        images.size == 2 ? compare(*images) : images.map { |img| figure(img) }.join("\n")
      end
      html = html.gsub(/(src|href)="object:([0-9a-z]+)"/) { %(#{$1}="#{CGI.escapeHTML(@data.image_url(@data[$2]).to_s)}") }
      html.gsub(%r{<a href="(https?://)}, '<a rel="noopener" href="\1')
    end

    private

    def figure(img)
      id     = img[/src="object:([0-9a-z]+)"/, 1]
      object = @data[id]
      url    = @data.image_url(object)
      return "" unless url

      inline_alt = CGI.unescapeHTML(img[/alt="([^"]*)"/, 1].to_s)
      alt        = object["alt"] || inline_alt
      caption    = object["caption"]
      credit     = credit_of(object) || (inline_alt unless inline_alt.empty? || inline_alt == caption)

      parts = []
      parts << %(<figure class="figure">)
      parts << %(<img src="#{h url}" alt="#{h alt}" loading="lazy">)
      if caption || credit
        parts << "<figcaption>"
        parts << h(caption) if caption
        parts << %(<span class="credit">#{h credit}</span>) if credit
        parts << "</figcaption>"
      end
      parts << "</figure>"
      parts.join
    end

    # Who made the picture, by the entry or only by name.
    def credit_of(object)
      makers = Array(object["made_by"]).filter_map { |who| (entry = @data[who]) ? @data.label(entry) : (who unless who.match?(ID)) }
      "Foto: #{makers.join(", ")}" if makers.any?
    end

    # Two pictures in one paragraph (then and now): stacked, the second one revealed by a slider.
    def compare(first, second)
      before, after = [first, second].map { |img| @data[img[/src="object:([0-9a-z]+)"/, 1]] }
      urls = [before, after].map { |object| @data.image_url(object) }
      return [figure(first), figure(second)].join("\n") unless urls.all?

      years  = [before, after].map { |object| object["date"].to_s[/\A\d{4}/] }
      label  = years.all? ? "Vergleich #{years[0]} und #{years[1]}" : "Vergleich"
      credit = [before, after].filter_map { |object| credit_of(object) }.uniq

      parts = []
      parts << %(<figure class="figure compare" style="--pos: 50%">)
      parts << %(<div class="compare-frame">)
      parts << %(<img src="#{h urls[0]}" alt="#{h before["alt"] || before["title"]}" loading="lazy">)
      parts << %(<img class="compare-after" src="#{h urls[1]}" alt="#{h after["alt"] || after["title"]}" loading="lazy">)
      parts << %(<span class="compare-label compare-before">#{h years[0]}</span>) if years[0]
      parts << %(<span class="compare-label compare-now">#{h years[1]}</span>) if years[1]
      parts << %(<input type="range" min="0" max="100" value="50" step="0.5" aria-label="#{h label}">)
      parts << "</div>"
      if before["caption"] || credit.any?
        parts << "<figcaption>"
        parts << h(before["caption"]) if before["caption"]
        credit.each { |line| parts << %(<span class="credit">#{h line}</span>) }
        parts << "</figcaption>"
      end
      parts << "</figure>"
      parts.join
    end

    def h(text)
      CGI.escapeHTML(text.to_s)
    end
  end

  # Template context: helpers available inside every .erb file.
  class View
    attr_reader :data, :config, :page

    def initialize(data, page)
      @data   = data
      @config = data.config
      @page   = page
      @markdown = Markdown.new(data)
    end

    def render(name, locals = {})
      template = ERB.new(File.read(File.join(ROOT, "templates", "#{name}.html.erb")), trim_mode: "-")
      b = binding
      locals.each { |k, v| b.local_variable_set(k, v) }
      template.result(b)
    end

    def h(text)
      CGI.escapeHTML(text.to_s)
    end

    def markdown(text)
      @markdown.call(text)
    end

    def date_de(date)
      return "" unless date
      "#{date.day}. #{MONTHS[date.month - 1]} #{date.year}"
    end

    # A date of the data (EDTF) for people: "14. Juli 1888", "Juli 1888", "um 1888" (1888~), "vermutlich 1888" (1888?), "1880er" (188X),
    # "18. Jahrhundert" (17XX), "1960–1969" (1960/1969). What cannot be read is shown as it is.
    def edtf_de(text)
      ends = text.to_s.split("/").map { |part| edtf_moment(part) }
      return text.to_s if ends.empty? || ends.size > 2 || ends.include?(nil)
      ends.join(ends.any? { |part| part.include?(" ") } ? " – " : "–")
    end

    def edtf_moment(text)
      year, month, day, mark = text.match(/\A(\d{4}|\d{3}X|\d{2}XX)(?:-(\d\d|XX)(?:-(\d\d|XX))?)?([?~%])?\z/)&.captures
      return unless year
      words = year.end_with?("XX") ? "#{year[0, 2].to_i + 1}. Jahrhundert" : year.sub(/X\z/, "0er")
      if month && month != "XX" && (name = MONTHS[month.to_i - 1])
        words = "#{name} #{words}"
        words = "#{day.to_i}. #{words}" if day && day != "XX"
      end
      "#{{ "~" => "um ", "?" => "vermutlich ", "%" => "vermutlich um " }[mark]}#{words}"
    end

    # When an entry was: the life of a person with its places, and the dates of an event of which the day is not known (those with a day are in the calendar). Pairs of a label and [date, place].
    def moments(entity)
      case entity["type"]
      when "person" then { "Geboren" => [entity["born"], data[entity["born_in"]]], "Gestorben" => [entity["died"], data[entity["died_in"]]] }
      when "event"
        dates = Array(entity["dates"]).reject { |date| date["cancelled"] || date["start"].to_s.match?(/\A\d{4}-\d\d-\d\d(T|\z)/) }
        dates.map { |date| ["Datum", [date.values_at("start", "end").compact.join("/"), nil]] }
      else {}
      end.select { |_, parts| parts.any? }
    end

    # "Fr., 17. Juli", "Fr., 17. – So., 19. Juli", "Do., 30. Juli – So., 2. August": the days of a date of the calendar.
    def days_de(entry)
      first = Calendar.day(entry.start)
      last  = Calendar.last_day(entry)
      short = ->(d) { "#{Calendar::WEEKDAYS_SHORT[d.wday]}., #{d.day}." }
      return "#{short.(first)} #{MONTHS[first.month - 1]}" if first == last
      return "#{short.(first)} – #{short.(last)} #{MONTHS[last.month - 1]}" if first.month == last.month && first.year == last.year
      "#{short.(first)} #{MONTHS[first.month - 1]} – #{short.(last)} #{MONTHS[last.month - 1]}"
    end

    # "16:00 Uhr", "16:00–18:00 Uhr", or nothing for a date without a time.
    def times_de(start, finish)
      from = Calendar.time(start)
      return unless from
      to = Calendar.time(finish)
      to = nil if to && Calendar.day(start) != Calendar.day(finish)
      "#{from}#{"–#{to}" if to} Uhr"
    end

    def weekday_de(text)
      Calendar::WEEKDAYS[Calendar.day(text).wday]
    end

    def absolute(url)
      "#{config.base_url}#{url}"
    end

    def asset(name)
      path = File.join(ROOT, "assets", name)
      "/assets/#{name}?v=#{File.mtime(path).to_i}"
    end

    def type_label(record, plural: false)
      t = ENTITY_TYPES[record["type"]]
      return "Beitrag" unless t
      plural ? t[:many] : t[:one]
    end

    def json_ld(object)
      %(<script type="application/ld+json">#{JSON.generate(object).gsub("</", "<\\/")}</script>)
    end

    def schema_ref(record)
      type = ENTITY_TYPES.dig(record["type"], :schema) || "Article"
      { "@type" => type, "name" => data.label(record), "url" => absolute(record["url"]) }
    end
  end

  class Builder
    def initialize(config = Config.new)
      @config = config
    end

    def call
      started = Time.now
      database = Database.new(@config.database_file)
      @data = Data.new(@config, database.records)
      @data.calendar = Calendar.new(database.calendar_data)
      @tmp  = "#{@config.out_dir}.tmp"
      FileUtils.rm_rf(@tmp)
      FileUtils.mkdir_p(@tmp)

      @pages = []
      page("/", "index", title: nil, description: "#{@config.site_name} an der Elbe: Ort, Menschen, Natur, Kultur und Veranstaltungen.")
      @data.folders.each do |folder|
        page(folder["url"], "folder", title: folder["name"], folder: folder,
             description: "#{folder["name"]} in #{@config.site_name}: #{@data.contents_in(folder).size} Beiträge.")
      end
      @data.contents.each do |content|
        page(content["url"], "content", title: content["title"], content: content,
             description: @data.excerpt(content, 155), image: @data.image_url(@data.first_object(content)))
      end
      page("/#{DIRECTORY_PATH}/", "directory", title: "Verzeichnis",
           description: "Orte, Personen, Organisationen und Veranstaltungen in #{@config.site_name}.")
      ENTITY_TYPES.each do |type, t|
        entities = @data.entities_of(type)
        next if entities.empty?
        page("/#{DIRECTORY_PATH}/#{t[:path]}/", "entity_list", title: t[:many], type: type, entities: entities,
             description: "#{t[:many]} in #{@config.site_name}.")
      end
      @data.entities.each do |entity|
        page(entity["url"], "entity", title: entity["name"], entity: entity,
             description: "#{entity["name"]} (#{ENTITY_TYPES[entity["type"]][:one]}) in #{@config.site_name}.")
      end
      page("/kalender/", "calendar", title: "Kalender", today: Website.berlin_today,
           description: "Veranstaltungen in #{@config.site_name}: die nächsten Termine.")
      write("kalender.ics", @data.calendar.ics(@data, @config.base_url, @config.site_name))
      write("addresses.json", JSON.generate((@data.contents + @data.entities).to_h { |record| [record["id"], record["url"]] }))
      page("/404.html", "not_found", title: "Seite nicht gefunden", file: "404.html", sitemap: false)

      write("sitemap.xml", sitemap)
      write("robots.txt", @config.noindex ? "User-agent: *\nDisallow: /\n" : "User-agent: *\nAllow: /\nSitemap: #{@config.base_url}/sitemap.xml\n")
      write("_headers", "/*\n  X-Robots-Tag: noindex, nofollow\n") if @config.noindex
      FileUtils.cp_r(File.join(ROOT, "assets"), File.join(@tmp, "assets"))

      FileUtils.rm_rf(@config.out_dir)
      FileUtils.mv(@tmp, @config.out_dir)
      puts format("Built %d pages from %s in %.2fs", @pages.size, @config.database_file, Time.now - started)
    end

    private

    def page(url, template, title:, description: nil, image: nil, file: nil, sitemap: true, **locals)
      meta = { url: url, title: title, description: description, image: image, template: template }
      view = View.new(@data, meta)
      body = view.render(template, locals)
      html = view.render("layout", body: body)
      write(file || File.join(url.delete_prefix("/"), "index.html"), html)
      @pages << url if sitemap
    end

    def write(rel, content)
      path = File.join(@tmp, rel)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, content)
    end

    def sitemap
      urls = @pages.map { |u| "  <url><loc>#{CGI.escapeHTML(@config.base_url + u)}</loc></url>" }
      %(<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n#{urls.join("\n")}\n</urlset>\n)
    end
  end
end
