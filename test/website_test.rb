require "minitest/autorun"
require "sqlite3"
require "stringio"
require "tmpdir"
require_relative "../lib/website"

class WebsiteTest < Minitest::Test
  NOW = Time.iso8601("2026-12-20T12:00:00+01:00")
  FOLDER  = { "id" => "f1", "type" => "folder", "of" => "content", "name" => "Natur" }.freeze
  CONTENT = { "id" => "c1", "type" => "content", "title" => "Die Elbe", "parent" => "f1", "published_at" => "2026-05-03T00:00:00+02:00", "about" => ["p1"], "text" => { "body" => "Ein *Fluss*." } }.freeze
  PLACE   = { "id" => "p1", "type" => "place", "kind" => "locality", "subtype" => "city", "name" => "Schnackenburg" }.freeze

  def config(dir, database = "entries.sqlite")
    config = Website::Config.new("FILES_BASE_URL" => "https://files.test", "DATABASE_FILE" => File.join(dir, database))
    config.instance_variable_set(:@out_dir, File.join(dir, "_site"))
    config
  end

  def database(dir, records, version: 4)
    path = File.join(dir, "entries.sqlite")
    db = SQLite3::Database.new(path)
    db.execute_batch("CREATE TABLE entries (id TEXT, type TEXT, data TEXT); CREATE TABLE dates (title TEXT, start TEXT, data TEXT); CREATE TABLE meta (key TEXT, value TEXT); PRAGMA user_version = #{version};")
    records.each { |record| db.execute("INSERT INTO entries VALUES (?, ?, ?)", [record["id"], record["type"].split(":").first, JSON.generate(record)]) }
    db.close
  end

  # The pages of a site made of these entries: path to HTML.
  def site(records)
    Dir.mktmpdir do |dir|
      database(dir, records)
      capture_io { Website::Builder.new(config(dir)).call }
      Dir[File.join(dir, "_site", "**", "*.html")].to_h { |file| [file.delete_prefix(File.join(dir, "_site")), File.read(file)] }
    end
  end

  def data(records) = Website::Data.new(config("/tmp"), records, now: NOW)

  def test_a_database_without_entries_gives_a_site_without_entries
    pages = site([])
    assert_equal %w[/404.html /index.html /kalender/index.html /verzeichnis/index.html], pages.keys.sort
    refute_includes pages["/index.html"], "<h2>"
    assert_includes pages["/verzeichnis/index.html"], "Keine Einträge."
  end

  def test_the_pages_of_a_content_its_folder_and_what_it_is_about
    pages = site([FOLDER, CONTENT, PLACE])
    assert_includes pages["/natur/die-elbe-c1/index.html"], "Ein <em>Fluss</em>."
    assert_includes pages["/natur/die-elbe-c1/index.html"], "3. Mai 2026"
    assert_includes pages["/verzeichnis/orte/schnackenburg-p1/index.html"], "Die Elbe"
  end

  def test_a_picture_says_who_made_it_by_the_entry_or_only_by_name
    otto = { "id" => "o1", "type" => "person", "name" => "Otto Kiehn" }
    picture = ->(id, by) { { "id" => id, "type" => "object", "kind" => "image", "title" => id, "made_by" => by, "files" => [{ "role" => "main", "path" => "files/#{id}.jpg" }] } }
    show = ->(body) { site([FOLDER, CONTENT.merge("text" => { "body" => body }), PLACE, otto, picture["b1", ["o1"]], picture["b2", ["VSB", "01zzzzzzzzzzzzzzzzzzzzzzzz"]], picture["b3", []]])["/natur/die-elbe-c1/index.html"] }
    assert_includes show["![](object:b1)"], %(<span class="credit">Foto: Otto Kiehn</span>)
    assert_includes show["![](object:b2)"], %(<span class="credit">Foto: VSB</span>)
    refute_includes show["![](object:b3)"], "Foto:"
    both = show["![](object:b1)\n![](object:b2)"]
    assert_includes both, %(Foto: Otto Kiehn</span><span class="credit">Foto: VSB)
  end

  def test_an_entry_with_a_subtype_is_there_by_its_type
    Dir.mktmpdir do |dir|
      database(dir, [PLACE.merge("type" => "place:locality:city")])
      assert_equal %w[place], Website::Database.new(File.join(dir, "entries.sqlite")).records.map { |r| r["type"] }
    end
  end

  def test_a_content_is_there_from_the_moment_it_is_published_the_newest_first
    at = ->(id, moment) { CONTENT.merge("id" => id, "title" => id, "published_at" => moment) }
    contents = data([at.("old", "2026-12-20T10:00:00+01:00"), at.("later", "2026-12-20T12:00:01+01:00"), at.("new", "2026-12-20T12:00:00+01:00"), at.("none", nil), at.("odd", "bald")]).contents
    assert_equal %w[new old], contents.map { |c| c["id"] }
  end

  def test_an_excerpt_has_no_marks_of_the_text
    content = CONTENT.merge("text" => { "body" => "Nicht um ~~17:00 Uhr~~, sondern um **18:00 Uhr**, siehe [hier](https://x.de)." })
    assert_equal "Nicht um 17:00 Uhr, sondern um 18:00 Uhr, siehe hier.", data([]).excerpt(content)
  end

  def test_another_version_of_the_database_is_an_error
    Dir.mktmpdir do |dir|
      database(dir, [], version: 2)
      error = assert_raises(RuntimeError) { Website::Builder.new(config(dir)).call }
      assert_includes error.message, "version 4"
    end
  end
  def test_page_views_are_counted_only_with_a_token
    pages = Dir.mktmpdir do |dir|
      database(dir, [])
      config = Website::Config.new("FILES_BASE_URL" => "https://files.test", "DATABASE_FILE" => File.join(dir, "entries.sqlite"), "WEB_ANALYTICS_TOKEN" => "0123456789abcdef0123456789abcdef")
      config.instance_variable_set(:@out_dir, File.join(dir, "_site"))
      capture_io { Website::Builder.new(config).call }
      Dir[File.join(dir, "_site", "**", "*.html")].to_h { |file| [file.delete_prefix(File.join(dir, "_site")), File.read(file)] }
    end
    assert_includes pages["/index.html"], %(data-cf-beacon='{"token": "0123456789abcdef0123456789abcdef"}')
    refute_includes site([])["/index.html"], "cloudflareinsights"
  end

  def test_favicon_has_the_colour_of_the_environment
    { {} => "website-local", { "ENVIRONMENT" => "dev" } => "website-dev", { "ENVIRONMENT" => "production" } => "website" }.each do |env, icon|
      page = Dir.mktmpdir do |dir|
        database(dir, [])
        config = Website::Config.new({ "FILES_BASE_URL" => "https://files.test", "DATABASE_FILE" => File.join(dir, "entries.sqlite") }.merge(env))
        config.instance_variable_set(:@out_dir, File.join(dir, "_site"))
        capture_io { Website::Builder.new(config).call }
        File.read(File.join(dir, "_site", "index.html"))
      end
      assert_match %r{<link rel="icon" type="image/svg\+xml" href="/assets/shared/icons/#{icon}\.svg\?v=\d+">}, page
    end
  end

  def test_an_unknown_environment_is_an_error
    assert_raises(SystemExit) { capture_io { Website::Config.new("FILES_BASE_URL" => "https://files.test", "ENVIRONMENT" => "prod") } }
  end

  def test_the_address_of_an_entry_ends_with_its_id_and_the_404_page_finds_it_after_a_new_name
    natur   = { "id" => "01m8yrf2vb077ahsk470pdsht0", "type" => "folder", "of" => "content", "name" => "Natur" }
    content = CONTENT.merge("id" => "01m8yrf2vb0r3jpzpcsqqzkcj0", "parent" => natur["id"])
    place   = PLACE.merge("id" => "01m8yrf2vaamnzbwgg7qd9dxkd")
    pages = site([natur, content, place])
    assert_includes pages.keys, "/natur/index.html"
    assert_includes pages.keys, "/natur/die-elbe-qzkcj0/index.html"
    assert_includes pages.keys, "/verzeichnis/orte/schnackenburg-d9dxkd/index.html"
    renamed = site([natur, content.merge("title" => "Der Strom"), place])
    assert_includes renamed.keys, "/natur/der-strom-qzkcj0/index.html"
    assert_match %r{<script type="module" src="/assets/moved\.js\?v=\d+">}, renamed["/404.html"]
  end

  def test_a_person_shows_the_dates_of_the_life_and_an_event_its_inexact_date
    person = { "id" => "a1", "type" => "person", "name" => "Anna", "born" => "1888~", "born_in" => "p1", "died" => "1963-07-14", "died_in" => "weg" }
    event  = { "id" => "e1", "type" => "event", "name" => "Brand", "dates" => [{ "start" => "17XX" }, { "start" => "1939", "end" => "1945" }, { "start" => "2026-04-04T19:00" }, { "start" => "1950", "cancelled" => true }] }
    pages  = site([PLACE, person, person.merge("id" => "a2", "name" => "Berta", "born" => nil, "died" => nil, "died_in" => nil), event, event.merge("id" => "e2", "name" => "Fest", "dates" => [{ "start" => "2026-04-04" }])])
    facts  = ->(path) { pages.fetch(path)[%r{<dl class="facts">.*?</dl>}m]&.gsub(/<[^>]+>/, " ")&.split&.join(" ") }
    assert_equal "Geboren um 1888, Schnackenburg Gestorben 14. Juli 1963", facts.("/verzeichnis/personen/anna-a1/index.html")
    assert_includes pages["/verzeichnis/personen/anna-a1/index.html"], '<a href="/verzeichnis/orte/schnackenburg-p1/">Schnackenburg</a>'
    assert_equal "Geboren Schnackenburg", facts.("/verzeichnis/personen/berta-a2/index.html")
    assert_equal "Datum 18. Jahrhundert Datum 1939–1945", facts.(pages.keys.find { |path| path.include?("/brand-") })
    assert_nil facts.(pages.keys.find { |path| path.include?("/fest-") })
  end

  def test_the_dates_of_the_data_are_written_for_people
    view = Website::View.new(data([]), {})
    { "1963" => "1963", "1963-07" => "Juli 1963", "1963-07-14" => "14. Juli 1963", "188X" => "1880er", "1888?" => "vermutlich 1888", "1888%" => "vermutlich um 1888", "1888-XX-XX" => "1888",
      "1960/1969" => "1960–1969", "1960-05/1969" => "Mai 1960 – 1969", "bald" => "bald" }.each { |date, words| assert_equal words, view.edtf_de(date) }
  end
end
