# Changelog

All notable changes to PortugalINE.jl. The package is unreleased; the version
is `0.1.0-DEV`. Dates are those of the commits.

## Unreleased

### Added
- **`write_layer`**: the four web-map files from any units (codes, names,
  rings, adjacency, columns), with the caller's credits, geometry note and
  provenance, for layers built outside this package, such as Europe's NUTS 2
  regions for SpatialAtlas.jl. It shares `write_webmap`'s code, which still
  writes the same bytes (the municipalities layer rebuilt identical); given
  CAOP's parishes it writes `write_webmap`'s geometry and links exactly.
  Units with no neighbour are allowed. (2026-12-02)
- **Mainland and islands in one layer**: `MunicipalBoundaries` records its
  coordinate system (`crs`, read from the GeoJSON's `crs` member, `""` when the
  file states none, never assumed). `to_wgs84(b)` converts the vertices from
  it; `vcat(b1, b2, ...)` combines boundary sets of the same level, edition
  and system and refuses otherwise. `write_webmap` takes the recorded system
  (refusing a `crs` that contradicts it), names every file of combined
  boundaries with its hash, carries a spliced column's indicators per period
  (`sources`) and its checks into the layer. New script
  `build_municipal_webmap.jl` (with the shared `municipal_poverty_columns.jl`):
  the 308 municipalities, 2015-2024, 771 links (739 mainland, 32 islands).
  (2026-12-02)
- **The islands' coordinate systems**: `ptra08_utm_to_wgs84` and `write_webmap`
  accept EPSG:5014 and 5015 (the Azores) and 5016 (Madeira), the PTRA08 / UTM
  systems of CAOP's island GeoPackages, through the same transverse Mercator
  inverse as `ptm06_to_wgs84`; checked against PROJ 9.8.1 to 1e-9 degrees.
  (2026-12-02)

- **Spliced panel columns**: `splice_indicators` joins an INE indicator to its
  successor (the municipal series that moved to the NUTS 2024 map in 2023
  under new codes) into one `join_panel` column. It refuses on a different
  filter or language, on any disagreement where the series overlap (beyond
  `atol`), and on series with no common period unless given a `reason`, which
  the provenance file records. `PanelDataset` gains `column_sources` (which
  indicator serves which periods) and `splices`; the citation lists every
  indicator used. New script `build_municipal_poverty_panel_2024.jl`, and a
  "Successor series" section in the INE behaviour page. (2026-12-02)
- **INE's API: verified behaviour**, a manual page (`docs/src/ine_api.md`): the one
  list of what INE's API does that a client must know (refusals as HTTP 200,
  period labels and codes, throttling 404s, geographic levels and districts,
  catalogue quirks), shared with pyptine, the Python client. (2026-11-27)
- **Web map layers** (layer 6): `write_webmap` writes TopoJSON in longitude and
  latitude, with each shared border one arc simplified once (so neighbours
  stay flush), plus values and the weights' links. `ptm06_to_wgs84` is pure
  Julia and agrees with PROJ to 1e-9 degrees. On the 2,882 parishes,
  topojson-client recovers the exact rook graph from the shared arcs. The
  panel build writes the layer, for SpatialAtlas.jl. (2026-11-27)
- **Panels** (layer 5): `join_panel`, `panel_matrices` (stacked period by
  period, `W` rebuilt over the units kept) and `write_panel` (long CSV, GAL,
  centroids, provenance). `scripts/build_parish_panel.jl` builds the 2,882
  mainland parishes over 2018-2023. (2026-11-26)
- `indicator_data(...; period)` takes a vector of labels or codes, sent as
  one comma-separated `Dim1`, or `:all`. (2026-11-26)
- `ispseudo`: INE's rows that are not places (abroad, unknown residence, the
  total), at every level. (2026-11-26)
- `cache_max_age` and `max_age` on every fetching function, from
  `PORTUGALINE_CACHE_MAX_AGE`; a stale response that cannot be refreshed is
  returned with a warning. The default stays "never expire". (2026-11-26)
- `dropped(ds).empty` in `join_municipal`: units listed with no value and no
  boundary (another parish map), as `join_panel` already had. (2026-11-26)
- A weekly API-drift check, `tools/check_api.jl`, with a baseline; weekly live
  tests in CI. (2026-11-26)
- Provenance: per column the indicator, period, dimension filter, language and
  extraction date; for the boundaries the file, its SHA-256 and the stated
  CAOP edition. (2026-11-26)
- Tests for `scripts/caop_gpkg_to_geojson.py` (`test/python`, standard
  library), run in CI on Linux and Windows. (2026-11-26)
- A documentation build (Documenter) that runs the doctests. (2026-11-26)
- Parishes: DICOFRE codes in both INE forms, `parish_values`, parish
  boundaries and join, the CAOP GeoPackage converter, and the 2,882-parish
  build on CAOP2024. (2026-11-25)
- Layers 1-4, the notebook-dataset script, and a check against the extract
  the Python route produced. (2026-11-06 to 2026-11-07)

### Changed
- Decisions (coverage, level, which dimension is geography) are made from
  codes or the Portuguese record, never from INE's English text alone; English
  stays the default `language`. (2026-11-26)
- Dimension filters use `cat_id`, not `categ_cod` (INE refuses the latter
  where they differ). (2026-11-26)
- Whole numbers are written as INE publishes them (`26`, not `26.0`).
  (2026-11-26)
- A transfer may be silent for 120 s, INE's own gateway limit, before it is
  abandoned; it was curl's 20 s. (2026-11-26)
- `build_parish_dataset.jl` joins through `join_municipal`, fetches each
  indicator once for all its periods, and takes the Census population from
  0012276 (identical totals for all 2,882 parishes) instead of 0012295, which
  INE cannot serve within its gateway's 120 s. Its data files are unchanged,
  byte for byte. (2026-11-26)
- Compat entries for every dependency, the standard libraries included.
  (2026-11-26)

### Fixed
- **An unreachable INE no longer fails the weekly checks.** INE blocks some of
  GitHub's addresses. `tools/check_api.jl` and the live tests now ask first
  whether INE answers, and otherwise report "not checked" as a warning; the API
  check fails once INE has gone unchecked for three weeks
  (`tools/last_checked.sh`). (2026-12-24)
- **`cache_response!` accepts a long response body on macOS.** It asked whether
  the text was a file, and macOS throws for a string longer than any path. CI
  now has a macOS job. (2026-12-23)
- **Requests name this package** (`PortugalINE.jl/<version> (Julia INE API client)`).
  Julia's default agent starts with `curl/`, which INE began to refuse in December 2026:
  it dropped the connection and then blocked the address, so every download failed.
  (2026-12-23)
- **The islands do have neighbours.** The docs and error texts said the 30
  island municipalities have no land neighbours. They have none on the
  mainland, but queen contiguity within each island file gives 32 links; only
  five are alone on their island (Vila do Porto, Santa Cruz da Graciosa,
  Horta, Corvo, Porto Santo). (2026-12-02)
- `_WEBMAP.md` printed DGT's credit twice: `write_webmap` appended it to a
  citation that already ends with it. (2026-11-28)
- `ine_citation` refuses, naming the column or indicator, when an extract has
  no extraction date. Before, the panel's citation silently left the date out
  and the others printed "extracted ." (2026-11-28)
- `ine_citation(panel)` threw a MethodError: Panel defined a function of its
  own instead of extending the exported one. (2026-11-27)
- A failed or malformed response was cached and served again; a body is now
  cached only once it parses. (2026-11-26)
- Retries live in the library: a reset connection, HTTP 429/5xx, a malformed
  body, and the 404s INE answers for valid codes when throttling. (2026-11-26)
- An extra dimension's values could land on the wrong rows. (2026-11-26)
- `write_gal` wrote names GAL cannot hold (whitespace, repeats); it refuses
  them. (2026-11-26)
- Residence abroad (`000000000`) and unknown residence (`999999999`) were
  taken for mainland parishes. (2026-11-26)
- `indicator_data`'s docstring said an unfiltered request returns every period;
  it returns the latest. (2026-11-26)
- The GeoPackage converter left its SQLite connection open, which on Windows
  keeps the file locked. (2026-11-26)
