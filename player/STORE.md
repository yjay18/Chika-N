# Store engine

Chika-N's store is filled on the device from the add-ons the user installed. AniList supplies
the info about each series (cover, summary, genres, other names) and is the key that joins the
same series across sites. Nothing is hosted. This file is the contract between the Rust engine
(`src/store.rs`, `src/anilist.rs`) and the apps.

All functions return a `malloc`ed UTF-8 JSON string (free it with `chika_string_free`) or NULL
with `*error` set, like the source functions in `include/chika_player.h`.

```c
char *chika_store_build(const char *input_json, char **error);
char *chika_anilist_lookup(const char *cache_path, const char *titles_json, char **error); // network, blocking
char *chika_store_match(const char *names_json, const char *page_json, char **error);
```

## chika_store_build

Pure: no network. It reads the AniList cache file when one is named.

Input:

```json
{
  "mode": "home",
  "allow_adult": false,
  "anilist_cache": "/path/to/anilist.json",
  "sites": [
    {
      "id": "en.weebcentral", "name": "Weeb Central", "adult": false,
      "home": { "components": [] },
      "lists": [ { "title": "Popular", "entries": [ { "key": "…", "title": "…" } ] } ]
    }
  ]
}
```

- `mode` is `"home"`, `"search"` or `"site"`. `anilist_cache` is optional.
- `home` is a site's `HomeLayout` exactly as `chika_source_home` returns it, or null.
- `lists` holds plain rows of `Manga` (a listing page, or search results in search mode). It may be
  empty. A list can include an optional `listing` JSON value.
- `adult` is true for an add-on rated 18+ in its source list.
- `genre` (optional, home mode) asks for one category page instead of the shelves: the output then
  has a single shelf `{"id": "genre", "title": "<genre>", "items": […]}` holding every series in
  that genre (matched case-insensitively), sorted by popular score, then AniList popularity, at most
  200.

Output:

```json
{
  "shelves": [ { "id": "popular", "title": "Popular", "items": [ <Series> ] } ],
  "lookup": [ "raw site title", "…" ],
  "categories": [ { "name": "Action", "count": 42 } ]
}
```

`categories` lists every genre in the catalogue after the adult filter (AniList genres, else site
tags title-cased, merged case-insensitively), most series first, then by name. It is empty in search
and site modes. The apps show it as a row of chips; a chip opens that genre's page.

`lookup` lists the site titles of series that have no AniList cache entry yet, most important first
(the order of the shelves), at most 60. The app passes them to `chika_anilist_lookup`, then builds
again.

A `Series`:

```json
{
  "id": "al:87216",
  "title": "Demon Slayer: Kimetsu no Yaiba",
  "names": ["Demon Slayer: Kimetsu no Yaiba", "Kimetsu no Yaiba", "鬼滅の刃", "KnY"],
  "cover": { "url": "https://…", "site": null },
  "description": "…",
  "genres": ["Action", "Drama"],
  "status": "Completed",
  "score": 82,
  "popularity": 213232,
  "year": 2016,
  "anilist_id": 87216,
  "adult": false,
  "subtitle": "Ch. 205",
  "sources": [
    { "site": "en.weebcentral", "site_name": "Weeb Central",
      "manga_json": "{…the site's Manga…}", "chapter_json": null, "subtitle": "Ch. 205" }
  ]
}
```

- `id` is `"al:<AniList id>"` when the series matched AniList, else `"t:<normalised title>"`.
- `cover.site` is null for an AniList cover, which loads directly. Otherwise it names the add-on to
  load the cover through, since sites often need their own headers.
- `manga_json` and `chapter_json` are strings, so the app can hand them back to the add-on unchanged.
- There is one source per site, the first time the site lists the series.
- `status` is one of `Ongoing`, `Completed`, `Hiatus`, `Cancelled`, `Upcoming`, `Unknown`.
- `score` is AniList's average score (0 to 100). `score`, `popularity`, `year`, `anilist_id` and
  `description` may be null.

### Rows into shelves

A home row is a `HomeComponent`. `Filters` and `Links` rows are ignored. A row's entries are its
`Manga` values: `BigScroller` entries, `Link`s whose value is `Manga` (their `image_url` stands in
for a missing cover), and `MangaWithChapter` (which carries a chapter: subtitle `Ch. <number>`).
A `Link`'s own `subtitle` is the entry's subtitle when there is no chapter.

Each row is classed by the first rule that matches its title, case-insensitively, by whole words
(or by substring for Japanese):

1. contains `novel`: the row is skipped.
2. **latest**: `latest`, `update`, `updates`, `updated`, `new chapter`, `new release`.
3. **new**: `new`, `added`, `arrival`, `arrivals`, `season`, `seasonal`, `fresh`.
4. **popular**: `popular`, `trending`, `trend`, `top`, `most`, `rank`, `ranking`, `ランキング`,
   `best`, `hot`, `rising`, `weekly`, `monthly`.
5. **featured**: `featured`, `pick`, `picks`, `recommend`, `recommended`, `recommendations`,
   `spotlight`, `gem`, `gems`, `editor`, `staff`, `binge`.
6. Otherwise, by kind: a `MangaList` with `ranking: true` is popular, a `MangaChapterList` is latest,
   and anything else is "other".

`ImageScroller` and `BigScroller` rows also feed **featured**, whatever their class. "Other" rows
still put their series in the catalogue, for genre shelves.

These row titles from real add-ons must class this way:

| Class | Titles |
| --- | --- |
| popular | "Trending Comics", "Popular This Week", "Top Rated", "Most Bookmarked This Week", "Popular Today", "POPULAR MANGA", "Most Read", "Top Weekly Ranking", "今日のランキング", "総合ランキング", "Most Tracked", "Rising" |
| latest | "Latest Updates", "Recently Updated", "Hot Updates", "Latest Comics", "LATEST MANGA UPDATES", "Latest Chapter Updates" |
| new | "New Series", "Recently Added", "Recently Added Titles", "Hot Arrivals", "This Season", "Seasonal: Fall 2026", "Popular New Titles" |
| featured | "Featured", "Staff Picks", "Editor Picks", "Recommended", "Titles Recommended", "Spotlight: Mystery", "Hidden Gems", "Binge-Worthy" |
| skipped | "Novels", "Most Popular Novels", "Latest Novels" |
| other | "Completed Series", "Self-Published", "無料キャンペーン・復刻連載" |

In search mode every list is a results row and the output is one shelf, `{"id": "results",
"title": "Results"}`. It is ordered by the number of sites carrying the series (most first), then
the best position on any site, then AniList popularity.

In site mode, home rows come first, followed by lists. Each row makes a shelf with its own
trimmed title. Blank titles become "Featured" for image and big scrollers and the site name
otherwise. Shelf IDs are `row:<index>`, numbered from zero after excluding ignored rows and
before dropping empty shelves. Items keep their row order and subtitle. Repeats within a row
keep the first entry, adult filtering still applies, and there is no item cap.

A site shelf has a `listing` field. It is the JSON string for the backing listing from a
Scroller, MangaList, MangaChapterList or plain list, or null if none is present.

### Merging

A series key is `al:<id>` when the cache holds a match for the series' normalised site title, else
`t:<normalised title>`. Entries with an empty normalised title, or marked "(Novel)" or "[Novel]", are skipped. Entries with the same key merge into one
series. That is how "Demon Slayer"
from one site and "Kimetsu no Yaiba" from another become one card.

The merged series takes its fields in this order:
- **Title:** AniList English, then the first site's title, then romaji. Sites in English give
  the English title that AniList lacks for many manhwa.
- **Names:** AniList English, romaji, native and synonyms, then the site titles, de-duplicated.
- **Cover:** AniList `extraLarge`, then the first site's cover.
- **Description:** AniList's description with HTML stripped (`<br>` becomes a newline, entities
  decoded), then the longest site description.
- **Genres:** AniList's genres, then the first site's tags (at most 8).
- **Status:** AniList's, then the site's.

### Shelves, in this order (empty ones dropped)

- **featured** "Featured": round robin over featured rows by position, skipping repeats, at most 12.
- **popular** "Popular": score = the sum over popular rows of 1 / (1 + position). Sort by score,
  then AniList popularity. At most 40.
- **latest** "New chapters": round robin over latest rows, at most 40. The subtitle is the entry's
  chapter.
- **new** "New series": round robin over new rows, at most 40.
- **genre:<name>** "<Name>": the 6 genres with the most series (at least 6 each), counted over the
  whole catalogue. Sorted by popular score, then AniList popularity. At most 30.

Adult series are dropped unless `allow_adult` is true. A series is adult when AniList says
`isAdult`, when any source's `content_rating` is `NSFW`, or when it only comes from an adult site.

### Normalised titles

1. Lowercase, and fold Latin accents (é → e, ß → ss, æ → ae and so on).
2. Remove `(…)`, `[…]`, `{…}` and `【…】`, unless nothing would be left.
3. `&` becomes ` and `. Remove apostrophes and quote marks.
4. Anything not a letter or digit (Unicode, so CJK stays) becomes a space. Collapse spaces and trim.
5. Drop a leading `the `.

Two names match when their normalised forms are equal, or their Levenshtein ratio
(1 − distance / longer length, in characters) is at least 0.9.

## chika_anilist_lookup

Input `titles_json` is `["raw site title", …]`. Output:

```json
{ "found": { "<normalised title>": <Media or null> }, "remaining": ["title not looked up yet"] }
```

`found` covers every title answered from the cache or the network on this call. Null means
AniList has no match.

- **Request:** POST `https://graphql.anilist.co` with a JSON body `{query, variables}`, the header
  `Content-Type: application/json` and the user agent `Chika-N`. Send up to 5 titles per request as
  aliases `q0`…`q4`, each `Page(perPage: 6) { media(search: $sN, type: MANGA, sort: SEARCH_MATCH)
  { … } }`.
- **Fields:** `id format status chapters averageScore popularity isAdult countryOfOrigin genres
  synonyms title { romaji english native } coverImage { extraLarge color } description(asHtml:
  false) startDate { year }`.
- **Matching:** skip candidates whose `format` is `NOVEL`. Score each candidate by its best-matching
  name. The names are English, romaji, native and synonyms, plus each name's part before the first
  `:`, ` - ` or ` – ` when that part is at least 3 characters. Accept the best score of at least 0.9,
  ties going to higher popularity. Otherwise the title has no match.
- **Limits:** AniList allows 30 requests a minute right now (90 normally) and has a burst limiter.
  Send at most 20 requests in any 60 seconds, process-wide, and leave at least 2.5 seconds between
  two requests: a quick run of requests trips the burst limiter and gets a 429.
  - On HTTP 429, store `retry_after` = now + the `Retry-After` header (60 when missing) and stop.
  - On a network error, stop and return what is done.
  - A GraphQL error on a batch retries its titles one at a time, within the limit. An error is
    never cached as "no match".
- **Cache file:** written atomically (a temporary file, then a rename).

  ```json
  { "version": 1, "retry_after": null, "entries": { "<normalised title>": { "at": 1764300000, "media": { … } } } }
  ```

  An entry stays fresh for 30 days with a match and 7 days without. The file keeps the newest
  5000 entries.
- **Terms:** AniList forbids hoarding and using it as a data store. Only titles the user actually
  came across get looked up, and nothing is fetched in bulk.

## chika_store_match

For the source switcher. When the user opens a series, the app searches each other installed site
for its names. `names_json` is the series' `names`. `page_json` is the site's search result (a
`MangaPageResult`). Output: `{"matches": ["<Manga JSON string>", …]}`, the entries whose title
matches any name (rule above), best first.
