# website

Minimal static demo of schnackenburg.de, generated from the contents data repo.

```sh
bundle install
bin/serve [ref]  # ref: a branch, tag, commit or pull request (pr/12) of the data repo instead of its checkout; builds into _site/, serves http://localhost:4000/, rebuilds on changes
bin/build [ref]  # build only
```

Settings (environment variables):

| Variable         | Default                    | Purpose |
|------------------|----------------------------|---------|
| `CONTENTS_DIR`   | `../database/dev`           | data repo to read |
| `BASE_URL`       | `https://schnackenburg.de` | canonical URLs, sitemap |
| `FILES_BASE_URL` | – (required) | public base URL of the object storage, `https://<bucket>.<endpoint host>`, e.g. `https://schnackenburg-database-dev.nbg1.your-objectstorage.com`; all images come from there, the build stops without it |
| `CALENDAR_FILE`  | `tmp/calendar/calendar.json` | `calendar.json` of the data repo (see below); without the file the build has no calendar |
| `NOINDEX`        | –                          | `1`: not for search engines (meta tag, `robots.txt`, `_headers`); the build workflow sets it for everything but the production data |
| `PORT`           | `4000`                     | local server port |

Calendar: the CI of the data repo makes `calendar.json` (all dates of the events from 1 January of the current year to the end of the year after) and keeps it on the branch `artifacts`, together with the index. The build turns it into `/kalender/` (list by month, parts of an event as a table), `kalender.ics` (feed for calendar programs) and the dates on the event pages. The list is cut at the day of the build (today in Berlin), so the site is made again every night.

Build and deployment (`.github/workflows/build.yml`): a client of the data repository, started by its CI when the index or the calendar changed (the editor's `consumers.yaml`), for a pull request by its job `previews`, every night, or by hand (inputs `source`, the data repository, and `ref`: `main` or `pr/<number>`). It takes the data from the main branch or from the head of the pull request, `calendar.json` from the branch `artifacts` or `previews`, and publishes on Cloudflare Pages (project `schnackenburg-website`; the main branch of the project for the production data, `dev` and `staging` for the others, `pr-<number>-dev` for a pull request, with the address in a comment there). Secrets: `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID`, `DISPATCH_APP_ID`, `DISPATCH_APP_PRIVATE_KEY`; variables: `FILES_BASE_URL`, optionally `BASE_URL` and `SCHEDULE_SOURCE` (the data repository of the nightly build, the production repository if it is not set).

Locally, `bin/calendar` makes `tmp/calendar/calendar.json` from the local data (`EDITOR_DIR`, default `../editor`; needs its `npm install`). With `CONTENTS_REF` it reads a branch, tag, commit or pull request (`pr/12`) of the data repo instead of its checkout, e.g. `bin/serve pr/12`: `bin/serve` and `bin/build` take it as an argument and then read the whole data from that state.

Layout:

- `lib/website.rb` – loading, URLs (slugs derived from titles and names), markdown, build
- `lib/calendar.rb` – calendar.json, ICS feed
- `templates/` – ERB templates; `layout.html.erb` wraps every page, `_*.html.erb` are partials
- `assets/style.css` – all styling; variables at the top
