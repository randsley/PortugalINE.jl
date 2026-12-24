# PortugalINE.jl

A Julia client for **Statistics Portugal (INE)**, built for spatial work: the
geography codes, the indicator API, and weights matrices from INE's own
geometry.

> **Status: 0.1.0-DEV.** All four layers are implemented and tested, and the
> pipeline runs end to end in Julia.

## Why this exists

[`pyptine`](https://github.com/randsley/pyptine) already covers the attribute
side of INE in Python, and covers it well. It has no geospatial support at all,
and for spatial econometrics the geometry *is* the problem: `y` and `X` come
from the API, but `W` comes from the boundaries. This package is the geometry
half plus enough of the API to join to it.

## Scope

| layer | what | status |
|---|---|---|
| 1. Codes | the geography code hierarchy, DICO parsing, mainland/island | done |
| 2. API | catalogue (`xml_indic.jsp`), indicators (`pindica.jsp`), disk cache | done |
| 3. Geometry | CAOP reader, `W` by queen/rook contiguity and k-nearest, GAL output | done |
| 4. Join | indicators to geometry on DICO, island handling made explicit | done |

Deliberately **out of scope**: plotting, descriptive analytics (year-on-year,
moving averages) and a CLI. `pyptine` carries those because Python users expect
one package to do everything; in Julia each is either someone else's package or
a one-liner, and every one would be a dependency that buys this package nothing.

Geometry needs **no extension and no geometry engine** after all. The original
plan was to put CAOP behind a package extension on ArchGDAL or GEOS; measuring
the data made that unnecessary, and the reasoning is under
[Weights without a geometry engine](#weights-without-a-geometry-engine).

## Scripts

| script | what |
|---|---|
| `build_notebook_dataset.jl` | the dataset SpatialEconometrics.jl's notebooks use: 308 attribute rows, mainland weights, one provenance file |
| `build_parish_panel.jl` | the 2,882 mainland parishes over 2018-2023 on CAOP2024: income, births and area, long CSV, one queen GAL, provenance |
| `build_parish_dataset.jl` | the 2,882 mainland parishes on the 2013 parish map: attributes, queen and rook GAL, centroids, provenance |
| `caop_gpkg_to_geojson.py` | one CAOP GeoPackage layer to the GeoJSON `read_caop_geojson` reads (Python standard library only) |
| `build_dataset.jl` | the general form -- any indicator list, straight through `join_municipal` and `write_dataset` |
| `verify_against_reference.jl` | compares this package's output against a dataset produced some other way, value by value |

`build_notebook_dataset.jl` replaced two earlier scripts: a
[`pyptine`](https://github.com/randsley/pyptine)-based Python extract written
before layer 2 existed, and a separate weights builder that wrote a second
provenance file for the same dataset. Both were removed rather than kept,
because two scripts producing one dataset is how the two halves of it come to
disagree. `verify_against_reference.jl` checked the replacement against the
Python route value by value before the switch; the general layer 3 API
(`read_caop_geojson`, `write_gal`, `centroids`) covers what the weights builder
did, in four calls.

## What layer 1 knows

Every INE indicator that varies by place carries a code whose **length** says
which level it describes, and the codes form a prefix hierarchy:

| length | level | example |
|---|---|---|
| 2 | country, or NUTS II | `PT`, `11` (Norte) |
| 1 | NUTS I | `1` (Continente) |
| 3 | NUTS III | `111` (Alto Minho), `11D` (Douro) |
| 7 | municipality | `1111601` (Arcos de Valdevez), `11D1819` (Tabuaco) |

```julia
using PortugalINE

geolevel("11D1819")     # MUNICIPALITY
nuts3("11D1819")        # "11D"   -- Douro
dico("11A0104")         # "0104"  -- Arouca
district("11A0104")     # 1       -- Aveiro
ismainland("3003106")   # false   -- Porto Moniz, Madeira
```

### Three things that are easy to get wrong

**A municipality code is not seven digits.** Its first three characters are the
NUTS III code, and 14 of the 26 NUTS III codes contain a letter: `11A` to
`11E`, `1A0`, `1B0`, `1C1` to `1D3`. Filtering municipalities with a seven-digit
pattern keeps **147 of the 308** and drops the rest in silence. The test suite
pins that number so the trap stays documented rather than merely fixed.

**The join key is the DICO, not the NUTS prefix.** The last four characters are
the official district-and-municipality code: numeric and unique for all 308.
The NUTS III prefix is neither a district nor unique to one. Arouca is
`11A0104` - the Porto metropolitan region, the Aveiro district - and nothing in
`11A` recovers `Aveiro`.

**The islands have no land neighbours.** 278 municipalities are on the mainland
and 30 are in Madeira and the Azores. In a contiguity `W` over all 308 the
island rows are entirely zero, and row-standardising divides by zero. Choose
mainland-only or a neighbour-count weighting deliberately; `ismainland` is there
so the choice is visible in the code.

## What layer 2 knows

```julia
using PortugalINE

cat = catalogue()                        # 309 indicators (2026-11-26), one 500 kB request
count(ismunicipal, cat)                  # 99 reach municipal level or finer
search_catalogue(cat, "poder de compra"; municipal_only = true)

ind = indicator_metadata("0014580")      # dimensions, and every code they take
d   = indicator_data("0014580"; period = "2023")
m   = municipal_values(d)                # 308 rows, keyed and sorted by DICO
ine_citation(d)                           # the citation INE's terms require
```

`d.table` is a `NamedTuple` of equal-length vectors, which is already a valid
Tables.jl column table, so `DataFrame(d.table)` works without this package
depending on DataFrames or Tables. Responses are cached on disk by URL, and
only once they have parsed: INE reports failure with HTTP 200, so caching first
would store an error message or a maintenance page and return it for ever. A
reset connection, an HTTP 429 or 5xx, or a body of the wrong shape is retried
after 5, 20 and 60 seconds (`PortugalINE.Indicators.RETRY_DELAYS`); an INE
refusal is thrown at once. `cache_response!` seeds the cache from an archived
body, which is how an extract gets frozen so a published number can be
regenerated without the API.

**The cache never expires, by default.** That is what keeps a frozen extract
frozen; INE revises figures, and an expiring cache would silently replace the
archived ones. To follow the revisions instead, set
`ENV["PORTUGALINE_CACHE_MAX_AGE"]` (seconds) or pass `max_age` to any fetching
function: an older response is fetched again, and if INE cannot be reached the
old one is returned with a warning. A response's own date is `d.extracted`.

**A slow answer is waited for, up to INE's own limit.** INE's gateway gives a
request 120 seconds before answering 504, and a large Census response can take
more than curl's default 20 seconds to start, so a transfer may be silent for
120 seconds before it is abandoned. Some requests cannot be served inside that
at all: the Census population 0012295 (sex, five-year age, birthplace) times
out even fully filtered, while 0012276 (sex, life-cycle age) gives the same
totals for every parish in seconds.

### Four things this API does that will catch you

**`valor` is a string, and it is not the one that is displayed.** A row reads
`{"geocod":"3003106","geodsg":"Porto Moniz","ind_string":"61,78","valor":"61.78"}`.
`valor` is the machine form with a decimal point; `ind_string` is the localised
form with a comma, which parses as `61` or fails depending on the locale.

**`Dados` is keyed by the period's label, but `Dim1` takes its code.** The 2022
annual slice of `0008074` is requested with `Dim1=S7A2022` and returned under
the key `"2022"`. Send the label and INE rejects it; look for the code as a key
and nothing is found. `period_code` converts, and `indicator_data` takes either.

**Failure arrives with HTTP 200.** An unknown indicator returns
`{"Sucesso":{"Falso":[{"Msg":"...","Cod":"1"}]}}` with status 200. Every entry
point checks `Sucesso` and throws INE's own message, so a typo is an error
rather than an empty table.

**The group catalogue ignores `lang` for titles.** `opc=3` localises `theme`
and `subtheme` and nothing else: fetching it with `lang=EN` and `lang=PT` gives
326 *identical* titles, all Portuguese, and 326 differing themes. That was
measured by fetching both. So search it in Portuguese, or on the theme; the
single-indicator call `opc=1` honours the language throughout, and is where an
English title comes from.

And one thing it does **not** do, despite a claim made while building this:
the responses are clean UTF-8, declared `charset=UTF-8`. Nothing needs
transcoding. A Windows console that renders `Tabuaço` as `Tabua?o` is the
console's encoding, not the payload's, and the suite asserts the fixtures are
valid UTF-8 carrying real diacritics so the difference stays visible.

## What layer 4 knows

```julia
b  = read_caop_geojson("caop_municipios.json")
pp = indicator_data("0014580"; period = "2023")
de = indicator_data("0013189"; period = "2023")

ds = join_municipal(b, :purchasing_power => pp, :density => de)
W  = spatial_weights(ds)                 # row-standardised, over these units
m  = model_matrix(ds, :purchasing_power, :density)
write_dataset("data", ds)                # CSV + GAL + centroids + provenance
```

### Why the key is the DICO, measured rather than argued

0014580 is published on NUTS 2024 and 0008074 on NUTS 2013. Both carry all 308
municipalities, so every shortfall below is the key failing, not missing data:

| key | matches |
|---|---|
| NUTS code (`geocod`) | **132 of 308** |
| name (`geodsg`) | 305 of 308 |
| DICO | **308 of 308** |

Lisboa is `1A01106` under NUTS 2024 and `1701106` under NUTS 2013, so joining
on the identifier INE returns first loses 57% of the country in silence. The
name is worse than its 305 suggests: the three mismatches are a disambiguating
suffix, and without it `Calheta` names **two** municipalities, 3101 in Madeira
and 4501 in the Azores. The DICO is the last four characters of either code and
is stable because it is the official district-and-municipality number rather
than a statistical grouping. The suite pins all three figures.

When two extracts disagree about a municipality's NUTS code, the dataset says
so and reports how many the alternative join would have matched, so a vintage
difference is a line of output rather than a discovery made later.

### Why the matrix is rebuilt and never sliced

Dropping a unit changes its neighbours' degrees, so a row-standardised `W` from
the full set is wrong for any subset of it. Everything here therefore carries
**binary** adjacency and standardises last: `spatial_weights` on the dataset,
and `model_matrix` again after dropping incomplete cases.

This is a quiet failure, not a loud one. Slicing a standardised matrix leaves
the untouched rows summing to one and breaks only the rows beside what was
dropped, so a "do the rows sum to one?" check passes on the wrong answer. The
suite asserts the rebuilt matrix *differs* from the sliced one, and names the
rows that differ. If dropping incomplete cases leaves a unit with no
neighbours, that is an error naming the unit rather than a division by zero.

### The islands, counted apart

The 30 island municipalities have data and no land neighbours, and CAOP serves
the mainland as its own collection, so the usual join settles on 278 units.
That is the right answer reached the wrong way, so every dropped unit is
recorded and the islands are counted separately from everything else -- the
second kind means the boundary vintage and the indicator's geography disagree
about what exists, and the first does not. Note that the island districts are
`31`, **`32`** (Porto Santo), and `41` to `49`; writing out "Madeira and the
Azores" by hand leaves out the second, which is why the suite pins the set.

## Weights without a geometry engine

Contiguity is computed by hashing vertices and edges rather than by
intersecting polygons, because CAOP is a **clean planar partition**: where two
municipalities share a border, both rings carry the same vertices to the bit.
That was measured, not assumed. Hashing exact `Float64` pairs and hashing
coordinates rounded to six decimals give the *identical* graph over the 278
mainland municipalities, so there is no tolerance to tune and no GEOS, ArchGDAL
or build chain to carry.

```julia
using PortugalINE

b  = read_caop_geojson("caop_municipios.json")   # 278 mainland municipalities
Wq = contiguity(b; criterion = :queen)           # 739 links
Wr = contiguity(b; criterion = :rook)            # 737 links
W  = contiguity(b; criterion = :queen, standardize = true)
C  = centroids(b)                                 # area-weighted, not vertex means
Wk = knn_contiguity(b, 5)                         # every unit gets neighbours
write_gal("portugal_queen.gal", b)                # GeoDa GAL, for SpatialEconometrics.jl
```

Measured on the mainland: mean degree 5.32, minimum 1 (Nazaré), maximum 10, no
isolated unit. **Queen and rook differ by exactly two pairs**, both meeting at a
single point: Mêda with Sernancelhe, and Lisboa with Vila Franca de Xira. The
queen/rook choice is usually presented as consequential; on these boundaries it
moves two links out of 739.

Three things the API refuses rather than guesses: `standardize = true` on a
matrix with an empty row throws and names the units, since an isolated unit
means either dirty topology or islands mixed into the mainland; a feature whose
`dtmn` is not four digits is rejected, because the DICO is the join key; and
`knn_contiguity` documents that it is **not symmetric**, which matters for
estimators that assume otherwise.

`centroids` uses the area-weighted polygon moment, not the mean of the
vertices, because vertices cluster where a border is intricate. The suite pins
Lisboa's centroid against the city's real coordinates, which is how a
factor-of-two error in the moment formula was caught: it had put every centroid
at exactly half its true position, a pair of numbers that still looks plausible
and would have fed a distance weighting without complaint.

## Parishes

Every layer also works one level down, on the parishes (freguesias):
`isparish` and `dicofre` in layer 1, `parish_values` in layer 2,
`read_caop_geojson(path; level = :parish)` in layer 3, and `join_municipal`,
`model_matrix` and `write_dataset` follow the boundaries' level. The key is
the **DICOFRE**, CAOP's `dtmnfr`: the DICO and two more characters.

Four things were found on the data, on 2026-11-25, and are pinned in
`test/test_parishes.jl`:

- **Two parish maps.** INE publishes its parish figures on the map of the 2013
  reform: 3,092 parishes, 2,882 on the mainland, up to the 2024 reference
  period. Law 25-A/2025 restored 302 parishes, and CAOP2024.1 and CAOP2025
  carry the new map (3,049 on the mainland). A join of INE's figures to the
  current CAOP on `dtmnfr` loses the restored parishes and the dissolved
  unions without an error. **CAOP2024** matches INE exactly: all 2,882 codes,
  no name differing, and areas within a median 0.012% of INE's own. DGT's OGC
  API serves only the current CAOP, so the older vintage comes from DGT's
  GeoPackage downloads, through `scripts/caop_gpkg_to_geojson.py`. INE's area
  indicator (0011866) lists both maps at once: 3,184 mainland codes, with no
  value for the 302 restored parishes before 2025.
- **Two code forms.** Most indicators give 9 characters, the NUTS III code and
  the DICOFRE. The Census 2021 indicators give the bare code: 6 characters for
  a parish and 4 for a municipality. `municipal_values` used to drop the bare
  municipal rows and report that the indicator stopped at NUTS III.
- **A DICOFRE is not always numeric.** Barcelos (0302) had more than 99
  parishes and coded its eight 2013 unions `0302FA` to `0302FH`. A six-digit
  check, the first version, dropped them.
- **Suppression varies by indicator.** The median declared income net of tax
  (0012757) has a value for 735 of the 2,882 mainland parishes in 2024; the
  mean gross declared income (0012748) has all of them.

Three more, found on 2026-11-26 surveying every parish-level indicator:

- **Residence abroad looks like a parish.** Live births (0008234) carry
  `000000000` / `000000`, "Estrangeiro". District 00 does not exist, but
  `ismainland` accepted it as a mainland parish; `isparish` and
  `ismunicipality` now reject it.
- **A filter takes `cat_id`, not `categ_cod`.** The metadata gives both, and
  they differ for some dimensions: 0012234's Dim3 total is `H1` against
  `H.1`, and INE refuses `Dim3=H.1`. `DimensionCategory.code` is `cat_id`.
- **INE answers 404 when it is throttling.** A burst of valid requests came
  back 404 and succeeded minutes later, so 404 is retried like a 5xx.

On CAOP2024's parishes the hashing is still exact: rounding every vertex to the
millimetre leaves the graph unchanged, and shapely 2.1 gives the same 8,409
queen and 8,283 rook links, link for link.

## Panels

The same units over several periods, with one `W`. A cross-section cannot
tell a spatial lag from spatially correlated errors; a panel of the same units
can.

```julia
b = read_caop_geojson("caop2024_freguesias.json"; level = :parish, edition = "CAOP2024")
yrs = string.(2018:2023)
inc = indicator_data("0012748"; period = yrs)                          # one request
bir = indicator_data("0008234"; period = yrs, dimensions = Dict(3 => "T"))
p   = join_panel(b, :income => inc, :births => bir; periods = yrs)
m   = panel_matrices(p, :births, :income)    # y, X stacked by period; W is N x N
write_panel("data", p)                       # long CSV + GAL + centroids + provenance
```

`join_panel` keeps the units present in the boundaries and in every indicator
in every period, so one `W` serves them all, and says what it dropped: islands,
units of the other parish map (listed with no value, as the area indicator
lists the 302 parishes restored in 2025), values with no boundary, and
boundaries missing from some period. `panel_matrices` stacks period by period
(the order `kron(I(T), W)` multiplies) over the units complete in every column
and period used, and rebuilds `W` over them.

**An unfiltered request gives only the latest period**, not every period, which
`indicator_data`'s documentation used to claim. Several periods go in one
request as a vector, `period = ["2018", "2019"]`, sent as
`Dim1=S7A2018,S7A2019`, or `period = :all`.

**On 2026-11-26 two parish indicators made a panel.** Surveying all 19
parish-level indicators in the Portuguese catalogue: gross declared income per
taxpayer (0012748, 2018-2024) and live births (0008234, 2014-2023) cover all
2,882 mainland parishes every year on the 2013 map; the area (0011866) is
annual on the same map to 2024. The median net income (0012757) is suppressed
for three quarters of the parishes; rents and sales are published only for the
parishes of large municipalities; the rest are Census 2021 alone, or on the
2025 map. `build_parish_panel.jl` builds 2018-2023: 2,882 x 6, no missing
cell, 8,409 queen links.

**INE's rows include pseudo-units.** Live births carries residence abroad
(`0` ... `000000000`, `YY`), unknown residence (`9` ... `999999999`) and the
total `T` at every level, with the lengths of real levels. `ispseudo`
recognises them, `geolevel` refuses them, and `municipal_values` and
`parish_values` leave them out.

## Web maps

`write_webmap` writes a panel or a dataset as files a browser map draws
(MapLibre, deck.gl, D3): TopoJSON in longitude and latitude, the values by
period and unit, the weights' links with centroids, and provenance.
[SpatialAtlas.jl](https://github.com/randsley/SpatialAtlas.jl) draws them.

```julia
write_webmap("web", p; crs = "EPSG:3763")      # CAOP GeoPackages are EPSG:3763
```

**Simplifying each unit on its own opens slivers between neighbours**, so
borders are simplified once, as shared arcs. A vertex is a junction when it
has other than two distinct neighbours across the rings that use it (where
three units meet, or a border reaches the coast). Between junctions, both
neighbours visit the same vertices, so each border is one arc. On the 2,882
parishes at 20 m, the vertices go from 1.66 million to 174,000 (2.2 MB of
TopoJSON). Decoding with `topojson-client` gives back the exact rook graph,
all 8,283 links. The geometry is still for display only: weights come from the
exact vertices.

`crs` must be given, because the boundaries do not record it. EPSG:3763 is
converted by a pure-Julia inverse transverse Mercator that agrees with PROJ to
1e-9 degrees, so there is no GDAL.

## Geography and provenance

One request returns **every level at once** - 347 rows for 308 municipalities,
26 NUTS III, 9 NUTS II, 3 NUTS I and the country - so levels are filtered
client-side rather than requested. Note also that the geography dimension is
**`Dim2`**; `Dim1` is the reference period.

Municipal coverage is per indicator and must be checked, never assumed -- but
it need not be probed. The catalogue's `geo_lastlevel` states each indicator's
finest geography, so `ismunicipal` answers in one 500 kB request what would
otherwise take one data request per candidate. Of INE's 326 main-group
indicators, 98 reach `Município` and 17 reach `Freguesia`; the latter count
because a freguesia sits inside one municipality and so aggregates up, which
makes **115** usable for a municipal `W`. NUTS III does not aggregate down,
however it is spelled -- and INE spells it both `NUTS III` and `NUTS 3` in the
same document, which is why `ismunicipal` is a function and not a string
comparison at the call site. Those figures are from 2026-11-06, which the test
fixture holds. On 2026-11-26 the group held 309, 83 to `Município` and 16 to
`Freguesia` (99 in all).

**The single lookup localises the level, sometimes.** `catalogue_entry` under
`language = "EN"` gave `geo_lastlevel = "Parish"` for 0012600 and 0012601 on
2026-11-26, and `"Freguesia"` for 0008234; the group listing gives the
Portuguese name under either language. `ismunicipal` accepts the English names
for that reason, and `tools/check_api.jl` fails if a new spelling of a
municipal or parish level appears.

**The main group is not all of INE, though.** `0014581`, the national share of
purchasing power, is published to `Município` and is absent from the group
listing entirely -- found when a build script treated a missing entry as fatal.
So the count is a floor on the municipal indicators, not a census of them, and
`catalogue()` is the cheap first pass rather than the authority. The group also
changes without indicators being withdrawn: between 2026-11-06 and 2026-11-26,
28 indicators left it, 18 of them municipal or parish level, among them
resident population (0008273), the ageing ratio (0008258) and live births by
parish (0008234). All are still served by `catalogue_entry` and the data
endpoint.
`catalogue_entry` serves indicators outside the group and is the fallback both
build scripts use; checking coverage for a known code costs one small request,
not 500 kB.

Probing confirmed the coverage where it was checked: of four indicators pulled
on 2026-11-06, three carry all 308 municipalities (`0014580` per capita
purchasing power, `0014581` its national share, `0013189` population density)
and one stops at NUTS III (`0013351` ageing ratio, 39 rows).

Indicator metadata states the geometry edition the figures were built on -
"CAOP 2020 ... NUTS 2024" - so the boundary vintage is dictated by the data
rather than chosen.

## Licence and attribution

This package is MIT. **The data is not.**

INE data is open for reuse, commercial and non-commercial, under EU Directive
2019/1024. INE retains copyright: it is openly licensed, not public domain, and
reuse carries one condition - **cite the source**.

> Source: Statistics Portugal (INE), [indicator code], extracted [date].
> Geospatial data: Statistics Portugal (INE), Base Geografica de Referenciacao
> da Informacao (BGRI).

Boundaries come from **CAOP**, which Direcao-Geral do Territorio serves
through an OGC API (the current edition, CAOP2025 as of November 2026) and as
GeoPackage downloads (earlier editions; the parish data uses CAOP2024), and
licenses **CC-BY-4.0** with public access unrestricted.
Its own download pages do not state this; the licence is in the SNIG catalogue
record the OGC API links as canonical, which gives `noLimitations` access and
requires this credit for any published use, adapted or not:

> Informacao geografica cedida pela Direcao-Geral do Territorio

`CAOP_ATTRIBUTION` holds that string, so it travels with the code rather than
sitting in a README nobody reads.

The provenance file `write_dataset` writes records what each column was asked
for, not only where it came from: the INE indicator, the period, the dimension
filter sent (`Dim3=T` is "both sexes" in the Census 2021 indicators, and
without it a column does not say what it holds), the language and that
extract's own extraction date. For the boundaries it records the file read,
the SHA-256 of its bytes, and the CAOP edition passed as
`read_caop_geojson(path; edition = "CAOP2024")`. The edition cannot be read
from the file and has to be stated, because INE's parish figures join to
CAOP2024 and not to the current CAOP. INE's **BGRI** remains an alternative, covered
by INE's own terms, and is what layer 3 would read for sub-municipal work.

The anonymised **Public Use Files** are out of scope. They sit behind a separate
click-through agreement, and their spatial identifiers are aggregated upward,
which rules them out for municipal `W` anyway.

## Tests

The suite runs against a captured real INE response - the geography dimension of
indicator `0014580`, pulled 2026-11-06 - rather than hand-written examples.
Counts are pinned to the actual hierarchy (308, 147, 26, 14, 278, 30), so a
parser that handles the easy codes and drops the rest cannot pass.

Layer 2 is tested **offline**, against five response bodies captured from INE
on 2026-11-06 and seeded into a temporary cache with `cache_response!`. Because
that cache is keyed by the request URL, a seeded response is found only if the
code builds exactly the URL it would have fetched -- so the tests exercise the
public entry points end to end, URL construction included, rather than calling
the parsers and leaving the request side unchecked. One test seeds a
deliberately altered title and asserts the alteration comes back, which is the
proof that no request went out; without it a run on a networked machine could
pass by silently fetching the real thing. A live suite is gated behind
`PORTUGALINE_LIVE_TESTS=1`. CI sets it only on its weekly and manual runs, so a
network failure cannot turn a code change red, and INE's dropped connections
are retried in the library.

What INE's API does that a client must know is collected in the manual's page
[INE's API: verified behaviour](https://randsley.github.io/PortugalINE.jl/dev/ine_api/),
the one list shared with [pyptine](https://github.com/randsley/pyptine), the Python client.

**API drift** is checked weekly by `tools/check_api.jl` (workflow
`api-check.yml`). INE publishes no spec, so it reads live responses raw and
checks that every field the parsers read is present with the expected type,
that the documented traps still hold (period code in, label out; failure as
HTTP 200; the bare Census codes; 308 municipalities), and compares keys and
the catalogue against `tools/api_baseline.json`. New keys and catalogue changes
are warnings, accepted with `--update-baseline`; a missing field, or a level
spelling `ismunicipal` would reject, fails the run.

INE blocks some of GitHub's addresses. When it cannot be reached, the API check
and the live suite warn that nothing was checked instead of failing; the API
check fails once that has gone on for three weeks.

Layers 2 and 4 are also checked against a dataset produced some other way.
`scripts/verify_against_reference.jl` compared them value by value with the
extract the pyptine route produced. On 2026-11-06 the two were **identical**:
all five indicators across 308 municipalities matching to the last published
digit, every name agreeing, the 278 mainland DICOs in the same order, and the
same 739 queen links. That is what justified replacing the Python route rather
than keeping both.

Regenerating the dataset through the Julia route afterwards changed exactly one
thing: four district names gained the diacritics they should always have had --
Bragança, Évora, Santarém and Setúbal -- which also removed an internal
inconsistency, since the municipality `Bragança` had been sitting in a district
spelled `Braganca`. No indicator value and no municipality name moved, and the
three geometry files were byte-identical.

That check is not in CI. It needs the network and about 200 MB of CAOP GeoJSON,
and INE revises published figures, so a failure is as likely to be a revision
as a regression -- which is why it pins the reference period rather than taking
the latest available. Two independent routes to the same numbers is the only
real evidence that either is right, and the unit tests cannot supply it: they
run offline against six municipalities.

Layer 4 is tested against the alternatives, not only against itself. The claim
that the DICO is the right key is checked by joining two real extracts on all
three candidate keys and counting the matches, so the figures in the table
above are the figures the suite enforces. The rebuild-not-slice rule is checked
by asserting the two give *different* matrices, because a test that only
checked row sums would pass on either.

Layer 3 is tested twice over. A synthetic 3x3 lattice of unit squares pins the
algorithms against a closed form -- 12 rook links, 20 queen, degrees 2/3/4 and
3/5/8 -- so a wrong implementation cannot pass by agreeing with itself. Then six
real municipalities of the Lisboa district pin them against real topology, which
is the only place node matching either holds or does not. That fixture contains
Lisboa and Vila Franca de Xira precisely because they are one of the two
point-touching pairs in the country, so the queen/rook distinction is exercised
on data rather than on a constructed corner.

```
Test Summary: | Pass  Total
PortugalINE   |  668    668
```

Measured on Julia 1.13.4, 2026-11-26; CI runs 1.10 and the latest release.

The GeoPackage converter has its own tests, standard library only, run in CI
on Linux and Windows: `python -m unittest discover -s test/python`. They build
GeoPackages byte by byte (both byte orders, every envelope size, holes,
MultiPolygons) and check that coordinates survive bit for bit and that a
feature it cannot decode fails the layer rather than vanishing from it.

The manual (`julia --project=docs docs/make.jl`) runs the docstring doctests
and fails on a broken cross-reference.
