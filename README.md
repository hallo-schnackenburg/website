# website

Minimal static demo of schnackenburg.de, generated from the database (`entries.sqlite`) of the data repo.

```sh
bundle install
bin/serve [ref]  # ref: a branch, tag, commit or pull request (pr/12) of the data repo instead of its checkout; builds into _site/, serves http://localhost:4000/, rebuilds on changes
bin/data [ref]   # makes tmp/entries.sqlite from the local data
bin/build        # builds from tmp/entries.sqlite only
bundle exec ruby test/website_test.rb
```

Settings (environment variables):

| Variable         | Default                    | Purpose |
|------------------|----------------------------|---------|
| `CONTENTS_DIR`   | `../database/dev`           | data repo `bin/data` and `bin/serve` read |
| `BASE_URL`       | `https://schnackenburg.de` | canonical URLs, sitemap |
| `FILES_BASE_URL` | – (required) | public base URL of the object storage, `https://<bucket>.<endpoint host>`, e.g. `https://schnackenburg-database-dev.nbg1.your-objectstorage.com`; all images come from there, the build stops without it |
| `DATABASE_FILE`  | `tmp/entries.sqlite` | `entries.sqlite` of the data repo (see below): everything on the site is made of it |
| `NOINDEX`        | –                          | `1`: not for search engines (meta tag, `robots.txt`, `_headers`); the build workflow sets it always, the production data included, until the site replaces the WordPress site at schnackenburg.de (it is at neu.schnackenburg.de until then) |
| `ENVIRONMENT` | `local` | `production`, `staging`, `dev` or `test`: the colour of the icon in the tab; the build workflow sets it (the preview of a submission is `dev`) |
| `WEB_ANALYTICS_TOKEN` | –                     | the token of the site at Cloudflare Web Analytics: the pages count their views (no cookies); the build workflow takes it from the repository variable WEB_ANALYTICS_TOKEN (set by `bin/infra apply`), for the production site only |
| `PORT`           | `4000`                     | local server port |

Calendar: the CI of the data repo makes the database `entries.sqlite` and keeps it on the branch `artifacts`; its table `dates` has all dates of the events from 1 January of the current year to the end of the year after. The build turns it into `/kalender/` (list by month, parts of an event as a table), `kalender.ics` (feed for calendar programs) and the dates on the event pages. The list is cut at the day of the build (today in Berlin), so the site is made again every night.

Build and deployment (`.github/workflows/build.yml`): a client of the data repository, started by its CI when its database changed (the editor's `consumers.yaml`), for a pull request by its job `previews`, every night, or by hand (inputs `source`, the data repository, and `ref`: `main` or `pr/<number>`). It takes `entries.sqlite` from the branch `artifacts` or `previews` and publishes on Cloudflare Pages (project `schnackenburg-website`; the main branch of the project for the production data, `dev` for the dev data, `pr-<number>-dev` for a pull request, with the address in a comment there). Secrets: `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID`, `DISPATCH_APP_ID`, `DISPATCH_APP_PRIVATE_KEY`; variables: optionally `BASE_URL` and `SCHEDULE_SOURCE` (the data repository of the nightly build, the production repository if it is not set).

Locally, `bin/data` makes `tmp/entries.sqlite` from the local data (`EDITOR_DIR`, default `../editor`; needs its `npm install`). With `CONTENTS_REF` it reads a branch, tag, commit or pull request (`pr/12`) of the data repo instead of its checkout, e.g. `bin/serve pr/12` (`bin/serve` and `bin/data` take it as an argument).

Layout:

- `lib/website.rb` – URLs (slugs derived from titles and names, with the end of the id for contents and entries of the directory, so that `assets/moved.js` on the 404 page finds a renamed one; a folder has only its name), markdown, build
- `lib/calendar.rb`, `lib/database.rb` – what is read of the database, the dates, ICS feed
- `templates/` – ERB templates; `layout.html.erb` wraps every page, `_*.html.erb` are partials
- `assets/style.css` – all styling; variables at the top
