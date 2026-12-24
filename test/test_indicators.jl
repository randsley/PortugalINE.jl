# Layer 2: the indicator API.
#
# Every test here runs offline, against response bodies captured from INE on
# 2026-11-06 and seeded into a temporary cache with `cache_response!`. That
# choice does more than keep CI off the network: because the cache is keyed by
# the request URL, a seeded response is only found if the code builds exactly
# the URL it would have fetched. So these tests exercise the public entry
# points end to end -- URL construction, cache lookup, parsing -- rather than
# calling the parsers directly and leaving the request side unchecked.
#
# One test seeds a deliberately altered body and asserts the altered value
# comes back. That is the proof that no request went out; without it, a run on
# a machine with network access could pass by silently fetching the real thing.

using PortugalINE, Test
import Sockets
include(joinpath(@__DIR__, "..", "tools", "ine_reachable.jl"))
using PortugalINE.Indicators: _cache_file, _fetch, _clean, _parse_catalogue,
                              _meta_url, _data_url, _catalogue_url

const FIX = joinpath(@__DIR__, "fixtures")
const F_META = joinpath(FIX, "ine_meta_0014580.json")
const F_DATA = joinpath(FIX, "ine_data_0014580.json")
const F_D3   = joinpath(FIX, "ine_data_0008074_T2022.json")
const F_CAT1 = joinpath(FIX, "ine_catalogue_0014580.xml")
const F_CATM = joinpath(FIX, "ine_catalogue_main.xml")
const F_FAIL = joinpath(FIX, "ine_unknown_code.json")

# One cache for the whole file, seeded once.
const CACHE = mktempdir()
cache_response!(F_META, :metadata, "0014580"; dir = CACHE)
cache_response!(F_DATA, :data, "0014580"; period = "S7A2023", dir = CACHE)
cache_response!(F_DATA, :data, "0014580"; dir = CACHE)
cache_response!(F_D3, :data, "0008074"; period = "S7A2022",
                dimensions = Dict(3 => "T"), dir = CACHE)
cache_response!(F_CAT1, :catalogue, "0014580"; dir = CACHE)
cache_response!(F_CATM, :catalogue; dir = CACHE)
cache_response!(F_FAIL, :metadata, "9999999"; dir = CACHE)

@testset "the fixtures are UTF-8, not a mangled copy of one" begin
    # Every INE endpoint answers with charset=UTF-8 and the bytes are clean.
    # Portuguese place names are the test: a cp1252 round trip turns "ç" into
    # a replacement character, and a fixture that had been through one would
    # make every name comparison below pass against the wrong string.
    raw = read(F_DATA, String)
    @test isvalid(raw)
    @test occursin("Tabuaço", raw)
    @test !occursin('�', raw)
    @test occursin("Município", read(F_CAT1, String))
end

@testset "metadata" begin
    ind = indicator_metadata("0014580"; cache = CACHE)
    @test ind isa Indicator
    @test ind.varcd == "0014580"
    @test ind.periodicity == "Biennial"
    @test ind.decimals == 2            # arrives as the string "2"
    @test ind.power10 == 0
    @test ind.first_period == "2023" && ind.last_period == "2023"
    @test ind.language == "EN"
    @test startswith(ind.name, "Per capita purchasing power")

    # Dim1 is always the period and Dim2 always geography. The package relies
    # on that, so it is asserted rather than assumed.
    @test length(ind.dimensions) == 2
    @test [d.number for d in ind.dimensions] == [1, 2]
    @test ind.dimensions[1].label == "Data reference period"
    @test occursin("Geographic localization", ind.dimensions[2].label)
    @test occursin("NUTS - 2024", ind.dimensions[2].label)
    @test ind.dimensions[2].version == "05257"

    # The geography dimension lists every unit, at every level: 347 of them,
    # which is the same hierarchy layer 1 is tested against.
    geo = ind.dimensions[2].categories
    @test length(geo) == 347
    @test count(c -> c.level == 5, geo) == 308      # municipalities
    @test count(c -> c.level == 1, geo) == 1        # Portugal
    @test geo[1].code == "PT" && geo[1].label == "Portugal"
    @test "1A01106" in [c.code for c in geo]        # Lisboa
    # Categories come back in INE's own display order, not insertion order.
    @test issorted([c.order for c in geo])

    per = ind.dimensions[1].categories
    @test length(per) == 1
    @test per[1].code == "S7A2023"
    @test per[1].label == "2023"
    @test periods(ind) == ["2023"]
end

@testset "a period label is not a period code" begin
    ind = indicator_metadata("0014580"; cache = CACHE)
    # The trap: the filter wants the code, the response is keyed by the label.
    @test period_code(ind, "2023") == "S7A2023"
    @test period_code(ind, "S7A2023") == "S7A2023"   # idempotent
    err = try; period_code(ind, "2019"); catch e; e; end
    @test err isa ArgumentError
    @test occursin("neither a period code nor a period label", err.msg)
    @test occursin("2023", err.msg)                  # says what is available
end

@testset "data" begin
    d = indicator_data("0014580"; period = "2023", cache = CACHE)
    @test d isa IndicatorData
    @test d.varcd == "0014580"
    @test d.periods == ["2023"]
    @test length(d) == 347
    @test d.extracted == "2026-11-06T23:13:38.218Z"

    t = d.table
    @test keys(t) == (:period, :geocod, :geodsg, :value)
    @test all(c -> length(c) == 347, values(t))
    @test eltype(t.value) == Union{Float64, Missing}
    @test all(==("2023"), t.period)

    # valor is a String with a decimal point; ind_string is the localised form
    # with a comma. Parsing the wrong one loses the fraction.
    i = findfirst(==("3003106"), t.geocod)
    @test t.geodsg[i] == "Porto Moniz"
    @test t.value[i] == 61.78

    j = findfirst(==("1A01106"), t.geocod)
    @test t.geodsg[j] == "Lisboa"
    @test t.value[j] == 181.35

    # Portugal's value is "100" with no decimal point at all, and must parse.
    k = findfirst(==("PT"), t.geocod)
    @test t.value[k] == 100.0
    @test !any(ismissing, t.value)

    # Asking for the code gives the identical result to asking for the label,
    # and by a different URL, so both are seeded and both are exercised.
    d2 = indicator_data("0014580"; period = "S7A2023", cache = CACHE)
    @test d2.table.value == t.value
end

@testset "a dimension beyond period and geography" begin
    d = indicator_data("0008074"; period = "S7A2022",
                       dimensions = Dict(3 => "T"), cache = CACHE)
    @test d.periods == ["2022"]
    @test length(d) == 344
    t = d.table
    # The echoed dimension becomes two columns, and dim_3_t is renamed because
    # "_t" says nothing about what it holds.
    @test keys(t) == (:period, :geocod, :geodsg, :value, :dim_3, :dim_3_label)
    @test all(==("T"), t.dim_3)
    @test all(==("Overall total"), t.dim_3_label)
    i = findfirst(==("3003101"), t.geocod)
    @test t.value[i] == 13.5

    # Dim1 and Dim2 are refused by name, with the reason, rather than being
    # passed through to produce a response this package cannot use.
    e1 = try; indicator_data("0008074"; dimensions = Dict(1 => "S7A2022"),
                             cache = CACHE); catch e; e; end
    @test e1 isa ArgumentError && occursin("reference period", e1.msg)
    e2 = try; indicator_data("0008074"; dimensions = Dict(2 => "PT"),
                             cache = CACHE); catch e; e; end
    @test e2 isa ArgumentError && occursin("geography", e2.msg)
end

@testset "municipal_values keys on DICO and drops the aggregates" begin
    d = indicator_data("0014580"; period = "2023", cache = CACHE)
    m = municipal_values(d)
    @test keys(m) == (:dico, :geocod, :name, :value)
    # The NUTS code is kept because it records the vintage; it is not the key.
    @test m.geocod[findfirst(==("1106"), m.dico)] == "1A01106"

    # 347 rows in, 308 out: the other 39 are Portugal, NUTS I, NUTS II and
    # NUTS III totals. Keeping them would double-count the country four times.
    @test length(m.dico) == 308
    @test length(unique(m.dico)) == 308
    @test all(x -> length(x) == 4 && all(isdigit, x), m.dico)
    @test issorted(m.dico)

    # Lisboa: NUTS code 1A01106, DICO 1106. The NUTS prefix is the part that
    # changes between vintages, which is why the key is the DICO.
    i = findfirst(==("1106"), m.dico)
    @test m.name[i] == "Lisboa"
    @test m.value[i] == 181.35
    @test m.value[findfirst(==("1301"), m.dico)] isa Float64

    # Sorted by DICO is the ordering the GAL weights files use, so the two line
    # up without a join. 1106 is Lisboa in both.
    @test m.dico[1] == "0101"

    # A multi-period extract has to be told which period.
    multi = IndicatorData("x", "x", ["2021", "2023"], "", "", d.table)
    e = try; municipal_values(multi); catch e; e; end
    @test e isa ArgumentError && occursin("pass `period =", e.msg)
end

@testset "an unfiltered third dimension is caught, not averaged" begin
    # Two rows for the same municipality mean a dimension is still open. Left
    # alone that silently gives whichever row sorted last; here it is refused,
    # and the message says why.
    t = (period = ["2023", "2023"], geocod = ["1A01106", "1A01106"],
         geodsg = ["Lisboa", "Lisboa"], value = Union{Float64, Missing}[1.0, 2.0])
    d = IndicatorData("0000001", "two rows per unit", ["2023"], "", "", t)
    e = try; municipal_values(d); catch e; e; end
    @test e isa ArgumentError
    @test occursin("DICO is not unique", e.msg)
    @test occursin("1106", e.msg)
end

@testset "suppressed cells stay missing" begin
    @test parse_value("61.78") == 61.78
    @test parse_value("100") == 100.0
    @test parse_value(nothing) === missing
    @test parse_value("") === missing
    @test parse_value("-") === missing
    @test parse_value("x") === missing
    @test parse_value("not a number") === missing
    @test parse_value(2.5) == 2.5
    # The localised form would parse as 61 under a naive Float64 parse, which
    # is why ind_string is never read.
    @test parse_value("61,78") === missing
end

@testset "failure arrives with HTTP 200 and is thrown anyway" begin
    e = try; indicator_metadata("9999999"; cache = CACHE); catch e; e; end
    @test e isa ArgumentError
    # INE's own message, not a substitute.
    @test occursin("The indicator code does not exist", e.msg)
    @test occursin("Cod 1", e.msg)
end

@testset "bad arguments are refused before a request" begin
    # Leading zeros matter, so a code must be a seven-digit string.
    @test_throws ArgumentError indicator_metadata("14580"; cache = CACHE)
    @test_throws ArgumentError indicator_metadata("00145800"; cache = CACHE)
    @test_throws ArgumentError indicator_metadata("001458X"; cache = CACHE)
    @test_throws ArgumentError indicator_metadata("0014580"; language = "FR",
                                                  cache = CACHE)
    @test_throws ArgumentError cache_response!(F_META, :nonsense, "0014580";
                                               dir = CACHE)
    # An empty body would be cached and then fail to parse on every later call.
    @test_throws ArgumentError cache_response!("", :catalogue; dir = mktempdir())
end

@testset "catalogue: one entry" begin
    e = catalogue_entry("0014580"; cache = CACHE)
    @test e isa CatalogueEntry
    @test e.varcd == "0014580"
    @test e.title == "Per capita purchasing power"
    @test e.theme == "Living conditions and citizenship"
    @test e.subtheme == "Poverty and economic inequality"
    @test e.source == "Statistics Portugal, Study on the local purchasing power"
    @test e.last_period == "S7A2023"
    @test e.last_update == "06-11-2025"
    # The CDATA holds " Biennial" with a leading space; cleaning removes it.
    @test e.periodicity == "Biennial"
    @test "INE" in e.keywords
    @test "Poverty and economic inequality" in e.keywords

    # The field the request is for.
    @test e.geo_lastlevel == "Município"
    @test ismunicipal(e)

    # opc=1 under lang=EN localises geo_lastlevel for some indicators and not
    # others: 0012600 came back "Parish" on 2026-11-26 while 0008234 came back
    # "Freguesia". Both spellings, and the English for Município, must count.
    lvl(l) = CatalogueEntry("0012600", "t", "", "", "", l, "", "", "", "", String[])
    @test all(ismunicipal ∘ lvl, ["Parish", "Freguesia", "Municipality", "Município", "Municipio"])
    @test !any(ismunicipal ∘ lvl, ["NUTS III", "NUTS 3", "Portugal", "Distrito"])
end

@testset "catalogue: the main group, and what it answers" begin
    cat = catalogue(cache = CACHE)
    @test length(cat) == 326
    @test length(unique(c.varcd for c in cat)) == 326
    @test all(c -> occursin(r"^[0-9]{7}$", c.varcd), cat)
    @test all(c -> !isempty(c.title), cat)

    lv = Dict(l => count(c -> c.geo_lastlevel == l, cat)
              for l in unique(c.geo_lastlevel for c in cat))
    @test lv["Município"] == 98
    @test lv["Freguesia"] == 17
    @test lv["Portugal"] == 114

    # Why this is worth a request: the alternative way to learn that 115 of
    # INE's 326 main indicators reach municipal level is 326 data requests of
    # tens of kilobytes each.
    @test count(ismunicipal, cat) == 115
    @test count(ismunicipal, cat) == lv["Município"] + lv["Freguesia"]

    # Freguesia counts because a freguesia sits inside one municipality, so it
    # aggregates up. NUTS III does not, however it is spelled -- and INE
    # spells it both ways in the same document, which is the reason
    # ismunicipal exists.
    @test haskey(lv, "NUTS III") && haskey(lv, "NUTS 3")
    @test lv["NUTS III"] == 17 && lv["NUTS 3"] == 5
    @test !any(ismunicipal, filter(c -> startswith(c.geo_lastlevel, "NUTS"), cat))

    # Every level is accounted for, so a level this package does not recognise
    # cannot hide in the tail.
    @test sum(values(lv)) == 326

    # The group is not all of INE. 0014581 is published to Município and is
    # absent from this listing entirely, so 115 is a floor on the municipal
    # indicators rather than a census of them, and a code missing from here is
    # not an unpublished code. Found when a build script treated a missing
    # entry as fatal.
    @test !any(c -> c.varcd == "0014581", cat)
    @test any(c -> c.varcd == "0014580", cat)
end

@testset "the group catalogue localises the theme and nothing else" begin
    # Measured against INE, not assumed: fetching opc=3 with lang=EN and
    # lang=PT gives 326 identical titles -- all of them Portuguese -- and 326
    # differing themes. So the same indicator reads "Poder de compra per
    # capita" here and "Per capita purchasing power" through opc=1, which
    # honours the language throughout. A search that assumed otherwise would
    # return nothing and look like an absent indicator.
    cat = catalogue(cache = CACHE)
    e = cat[findfirst(c -> c.varcd == "0014580", cat)]
    @test e.title == "Poder de compra per capita"
    @test catalogue_entry("0014580"; cache = CACHE).title ==
          "Per capita purchasing power"
    @test e.theme == "Living conditions and citizenship"     # localised
    @test e.geo_lastlevel == "Município"                     # not localised

    # No description in the group listing is English, and the themes carry no
    # Portuguese diacritic, which is the split stated above.
    @test count(c -> occursin("Geographic localization", c.description), cat) == 0
    @test count(c -> occursin("Localização geográfica", c.description), cat) == 129
    @test all(c -> !occursin(r"[ãçõáéíúâêô]", c.theme), cat)
end

@testset "searching the catalogue" begin
    cat = catalogue(cache = CACHE)
    hits = search_catalogue(cat, "poder de compra")
    @test !isempty(hits)
    @test "0014580" in [h.varcd for h in hits]
    # The English phrase is absent from this listing, by INE's design.
    @test isempty(search_catalogue(cat, "purchasing power"))
    # The theme is localised, so an English theme name does match.
    @test !isempty(search_catalogue(cat, "Living conditions"))

    mun = search_catalogue(cat, "poder de compra"; municipal_only = true)
    @test all(ismunicipal, mun)
    @test length(mun) <= length(hits)

    # Accent- and case-insensitive, because the themes and place names carry
    # accents and nobody types them into a search.
    @test !isempty(search_catalogue(cat, "POPULACAO"))
    @test search_catalogue(cat, "população") == search_catalogue(cat, "populacao")

    @test isempty(search_catalogue(cat, "zzzznotathing"))
    @test_throws ArgumentError search_catalogue(cat, "")
end

@testset "a document that is not a catalogue is refused" begin
    e = try; _parse_catalogue("<html><body>503</body></html>", "u"); catch e; e; end
    @test e isa ArgumentError
    @test occursin("not an INE catalogue document", e.msg)
    # An empty catalogue is a failure too: a silently empty list would read as
    # "INE published nothing", which is never the truth.
    e2 = try; _parse_catalogue("<catalog></catalog>", "u"); catch e; e; end
    @test e2 isa ArgumentError && occursin("no <indicator> entries", e2.msg)
end

@testset "CDATA, entities and indentation are all cleaned" begin
    @test _clean("<![CDATA[Município]]>") == "Município"
    @test _clean("  a\n\t b  ") == "a b"
    @test _clean("A &amp; B") == "A & B"
    @test _clean("<![CDATA[ Biennial]]>") == "Biennial"
    @test _clean("") == ""
end

@testset "the cache is keyed by URL and is actually read" begin
    # The URLs are stable and distinct, which is what makes the key work.
    @test _meta_url("0014580", "EN") != _data_url("0014580", "EN")
    @test _data_url("0014580", "EN"; period = "S7A2023") !=
          _data_url("0014580", "EN")
    @test _catalogue_url("EN") != _catalogue_url("EN"; varcd = "0014580")
    @test _cache_file(_meta_url("0014580", "EN"), "d") !=
          _cache_file(_meta_url("0014580", "PT"), "d")
    @test occursin("meta_", basename(_cache_file(_meta_url("0014580", "EN"), "d")))

    # The proof that nothing is fetched: seed an altered body and read the
    # alteration back. If a request went out, the real title would win.
    tmp = mktempdir()
    altered = replace(read(F_CAT1, String),
                      "Per capita purchasing power" => "A TITLE INE NEVER USED")
    cache_response!(altered, :catalogue, "0014580"; dir = tmp)
    @test catalogue_entry("0014580"; cache = tmp).title == "A TITLE INE NEVER USED"

    # A body too long to be a path is still a body. One 5000-character name is
    # over the limit on Linux as well as macOS, where `isfile` throws for it.
    long = "x"^5000
    out = cache_response!(long, :catalogue, "0014580"; dir = tmp)
    @test read(out, String) == long

    # And clearing it empties the directory.
    @test clear_ine_cache!(dir = tmp) == 1
    @test clear_ine_cache!(dir = tmp) == 0
    @test clear_ine_cache!(dir = joinpath(tmp, "never-created")) == 0
end

@testset "only a body that parses is cached, and bad ones are retried" begin
    I = PortugalINE.Indicators
    # file:// URLs stand in for INE: Downloads fetches them through the same
    # path as https, so retry and caching run for real, with no network.
    furl(p) = "file:///" * lstrip(replace(p, '\\' => '/'), '/')
    src = mktempdir()
    good = joinpath(src, "meta.json"); cp(F_META, good)
    html = joinpath(src, "maint.html"); write(html, "<html><body>Em manutenção</body></html>")
    fail = joinpath(src, "fail.json"); cp(F_FAIL, fail)
    parse_meta(url) = b -> I._parse_metadata(I._json_ok(b, url), url)
    saved = copy(I.RETRY_DELAYS[])
    I.RETRY_DELAYS[] = [0.0, 0.0]
    try
        # A maintenance page served with 200: tried three times, then an
        # ArgumentError, and nothing left in the cache to be returned later.
        c = mktempdir(); u = furl(html)
        e = @test_logs (:warn, r"retrying") (:warn, r"retrying") begin
            try; _fetch(parse_meta(u), u; cache = c, timeout = 10); catch e; e; end
        end
        @test e isa ArgumentError && occursin("not JSON", e.msg) && occursin("3 attempts", e.msg)
        @test isempty(readdir(c))

        # An INE refusal is final: thrown at once, no retry, and not cached.
        c = mktempdir(); u = furl(fail)
        e = @test_logs begin
            try; _fetch(parse_meta(u), u; cache = c, timeout = 10); catch e; e; end
        end
        @test e isa ArgumentError && occursin("does not exist", e.msg)
        @test isempty(readdir(c))

        # A connection failure is retried and then rethrown as itself.
        c = mktempdir(); u = furl(joinpath(src, "absent.json"))
        e = @test_logs (:warn, r"retrying") (:warn, r"retrying") begin
            try; _fetch(parse_meta(u), u; cache = c, timeout = 10); catch e; e; end
        end
        @test e isa I.Downloads.RequestError

        # A good body is parsed, cached, and then served from the cache.
        c = mktempdir(); u = furl(good)
        @test _fetch(parse_meta(u), u; cache = c, timeout = 10).varcd == "0014580"
        @test length(readdir(c)) == 1
        rm(good)
        @test _fetch(parse_meta(u), u; cache = c, timeout = 10).varcd == "0014580"

        # A bad body already in the cache, written before this check existed,
        # is discarded and fetched again rather than returned for ever.
        cp(F_META, good)
        c = mktempdir()
        I._store("<html>stale</html>", u, c)
        @test _fetch(parse_meta(u), u; cache = c, timeout = 10).varcd == "0014580"
        @test read(_cache_file(u, c), String) == read(F_META, String)
    finally
        I.RETRY_DELAYS[] = saved
    end
end

@testset "max_age: stale responses are refetched, and kept if INE is down" begin
    I = PortugalINE.Indicators
    furl(p) = "file:///" * lstrip(replace(p, '\\' => '/'), '/')
    src = mktempdir(); good = joinpath(src, "meta.json"); cp(F_META, good)
    u = furl(good)
    parse_meta(b) = I._parse_metadata(I._json_ok(b, u), u)
    saved = copy(I.RETRY_DELAYS[]); I.RETRY_DELAYS[] = Float64[]
    try
        c = mktempdir()
        # An altered body in the cache stands for an old response.
        old = replace(read(F_META, String), "\"PrimeiroPeriodo\" : \"2023\"" =>
                                            "\"PrimeiroPeriodo\" : \"1999\"")
        I._store(old, u, c)
        # Never expires by default: the cached body wins, however old.
        @test _fetch(parse_meta, u; cache = c, timeout = 10).first_period == "1999"
        # Older than max_age: fetched again, and the cache now holds the new body.
        sleep(0.05)
        @test _fetch(parse_meta, u; cache = c, timeout = 10, max_age = 0).first_period == "2023"
        @test read(_cache_file(u, c), String) == read(F_META, String)
        # Stale and INE unreachable: the stale body, with a warning, not an error.
        I._store(old, u, c); rm(good); sleep(0.05)
        r = @test_logs (:warn, r"returning the cached response") begin
            _fetch(parse_meta, u; cache = c, timeout = 10, max_age = 0)
        end
        @test r.first_period == "1999"
        # The environment sets the default, and a bad value is refused.
        withenv("PORTUGALINE_CACHE_MAX_AGE" => "3600") do
            @test cache_max_age() == 3600.0
        end
        withenv("PORTUGALINE_CACHE_MAX_AGE" => "soon") do
            @test_throws ArgumentError cache_max_age()
        end
        withenv("PORTUGALINE_CACHE_MAX_AGE" => nothing) do
            @test cache_max_age() == Inf
        end
    finally
        I.RETRY_DELAYS[] = saved
    end
end

@testset "an extra dimension stays on its own row when a row lacks it" begin
    # Row B has no dim_3. Padding once per period used to move C's "H" onto B.
    body = """{"IndicadorCod":"0000001","Sucesso":{"Verdadeiro":[]},"Dados":{"2022":[
        {"geocod":"1111601","geodsg":"A","valor":"1","dim_3":"T"},
        {"geocod":"1111602","geodsg":"B","valor":"2"},
        {"geocod":"1111603","geodsg":"C","valor":"3","dim_3":"H"}],
      "2023":[{"geocod":"1111601","geodsg":"A","valor":"4"}]}}"""
    I = PortugalINE.Indicators
    d = I._parse_data(I._json_ok(body, "u"), "u")
    @test d.table.geocod == ["1111601", "1111602", "1111603", "1111601"]
    @test d.table.dim_3 == ["T", "", "H", ""]
end

@testset "a category's code is cat_id, which the filter takes" begin
    # 0012234's Dim3 total is cat_id "H1", categ_cod "H.1"; INE refuses
    # Dim3=H.1 and the data rows carry "H1". Measured 2026-11-26.
    I = PortugalINE.Indicators
    body = """[{"IndicadorCod":"0012234","Sucesso":{"Verdadeiro":[]},"Dimensoes":{
      "Descricao_Dim":[{"dim_num":"1","abrv":"p","versao":"x"},{"dim_num":"2","abrv":"g","versao":"y"},
                       {"dim_num":"3","abrv":"c","versao":"z"}],
      "Categoria_Dim":[{"Dim_Num1_S5A20254":[{"dim_num":"1","cat_id":"S5A20254","categ_cod":"S5A20254","categ_dsg":"4.º Trimestre de 2025","categ_ord":"1","categ_nivel":"1"}],
                        "Dim_Num3_H1":[{"dim_num":"3","cat_id":"H1","categ_cod":"H.1","categ_dsg":"Total","categ_ord":"1","categ_nivel":"1"}],
                        "Dim_Num3_H11":[{"dim_num":"3","cat_id":"H11","categ_cod":"H.1.1","categ_dsg":"Novos","categ_ord":"2","categ_nivel":"2"}]}]}}]"""
    ind = I._parse_metadata(I._json_ok(body, "u"), "u")
    d3 = only(d for d in ind.dimensions if d.number == 3)
    @test [c.code for c in d3.categories] == ["H1", "H11"]
    @test [c.label for c in d3.categories] == ["Total", "Novos"]
end

@testset "a 404 from INE is retried: it answers 404 when throttling" begin
    I = PortugalINE.Indicators
    D = I.Downloads
    err(status) = D.RequestError("https://www.ine.pt/x", 0, "",
                                 D.Response("https", "https://www.ine.pt/x", status, "", Pair{String, String}[]))
    @test I._retryable(err(404)) && I._retryable(err(429)) && I._retryable(err(503))
    @test I._retryable(err(0))
    @test !I._retryable(err(400)) && !I._retryable(err(403))
    @test !I._retryable(ArgumentError("INE refused the request"))
end

# INE drops connections from curl's default agent, which is what Downloads.jl
# sends unless told otherwise. Read off the wire, from a server on this machine.
@testset "every request names this client, not curl" begin
    port, server = Sockets.listenany(Sockets.localhost, 8000)
    body = "ok"
    served = @async begin
        sock = Sockets.accept(server)
        lines = String[]
        while (l = readline(sock)) != ""
            push!(lines, l)
        end
        write(sock, "HTTP/1.1 200 OK\r\nContent-Length: $(ncodeunits(body))\r\n",
              "Connection: close\r\n\r\n", body)
        close(sock)
        lines
    end
    try
        url = "http://127.0.0.1:$(Int(port))/"
        @test PortugalINE.Indicators._fetch(identity, url; cache = nothing, timeout = 10) == body
        agents = filter(l -> startswith(lowercase(l), "user-agent:"), fetch(served))
        version = pkgversion(PortugalINE)
        @test version isa VersionNumber
        @test agents == ["User-Agent: PortugalINE.jl/$version (Julia INE API client)"]
    finally
        close(server)
    end
end

# The checks that need INE first ask whether it answers at all.
@testset "an unreachable INE is told from a changed one" begin
    # One canned answer from a server on this machine.
    function answered(status)
        port, server = Sockets.listenany(Sockets.localhost, 8100)
        @async begin
            sock = Sockets.accept(server)
            while readline(sock) != "" end
            write(sock, "HTTP/1.1 $status\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            close(sock)
        end
        try
            return ine_unreachable("http://127.0.0.1:$(Int(port))/"; attempts = 1, timeout = 10)
        finally
            close(server)
        end
    end
    @test answered("200 OK") === nothing
    @test occursin("403", answered("403 Forbidden"))
    # Any other status is INE answering: for the checks to judge.
    @test answered("404 Not Found") === nothing
    @test answered("503 Service Unavailable") === nothing
    # Nothing listens on a port just closed.
    port, server = Sockets.listenany(Sockets.localhost, 8200)
    close(server)
    @test ine_unreachable("http://127.0.0.1:$(Int(port))/"; attempts = 2, pause = 0, timeout = 10) isa String
end

@testset "several periods in one request" begin
    # An unfiltered request gives only the latest period (INE's default,
    # measured 2026-11-26), so several periods are asked for as one
    # comma-separated Dim1. The fixture is 0008074, both sexes, 2021 and 2022.
    c = mktempdir()
    cache_response!(joinpath(FIX, "ine_data_0008074_T2021_2022.json"), :data, "0008074";
                    period = "S7A2021,S7A2022", dimensions = Dict(3 => "T"), dir = c)
    d = indicator_data("0008074"; period = ["S7A2021", "S7A2022"],
                       dimensions = Dict(3 => "T"), cache = c)
    @test d.periods == ["2021", "2022"]
    @test occursin("&Dim1=S7A2021%2CS7A2022&Dim3=T", d.url)
    @test length(d) == 2 * 344
    @test length(municipal_values(d; period = "2021").dico) == 308
    @test municipal_values(d; period = "2021").value != municipal_values(d; period = "2022").value
    @test_throws ArgumentError municipal_values(d)          # two periods: choose one
    # Refused before any request.
    @test_throws ArgumentError indicator_data("0008074"; period = String[], cache = c)
    @test_throws ArgumentError indicator_data("0008074"; period = ["S7A2021", "S7A2021"], cache = c)
    @test_throws ArgumentError indicator_data("0008074"; period = :latest, cache = c)
end

@testset "the request is recorded with the data" begin
    d = indicator_data("0008074"; period = "S7A2022", dimensions = Dict(3 => "T"),
                       cache = CACHE)
    @test d.language == "EN"
    @test d.dimensions == Dict(3 => "T")
    @test d.url == _data_url("0008074", "EN"; period = "S7A2022",
                             dimensions = Dict(3 => "T"))
    # The record is a copy: changing the caller's Dict later does not rewrite it.
    f = Dict(3 => "T")
    d2 = indicator_data("0008074"; period = "S7A2022", dimensions = f, cache = CACHE)
    f[3] = "H"
    @test d2.dimensions == Dict(3 => "T")
    @test indicator_data("0014580"; period = "S7A2023", cache = CACHE).dimensions ==
          Dict{Int, String}()
end

@testset "the citation INE's terms require" begin
    d = indicator_data("0014580"; period = "2023", cache = CACHE)
    c = ine_citation(d)
    @test occursin("Statistics Portugal (INE)", c)
    @test occursin("indicator 0014580", c)
    @test occursin("reference period 2023", c)
    @test occursin("extracted 2026-11-06", c)   # the date, not the timestamp

    d3 = indicator_data("0008074"; period = "S7A2022",
                        dimensions = Dict(3 => "T"), cache = CACHE)
    c2 = ine_citation(d, d3)
    @test occursin("indicators 0008074, 0014580", c2)   # sorted, pluralised
    @test occursin("reference periods 2022, 2023", c2)
    @test_throws ArgumentError ine_citation()
    # No extraction date: refused, naming the indicator, not cited as "extracted ."
    nodate = PortugalINE.IndicatorData(d.varcd, d.name, d.periods, d.last_update, "", d.table, d.language, d.dimensions, d.url)
    @test_throws r"0014580.*no extraction date" ine_citation(d3, nodate)
    @test occursin("Statistics Portugal (INE)", INE_ATTRIBUTION)
end

# ---------------------------------------------------------------------------
# Live API, off by default.
#
# Set PORTUGALINE_LIVE_TESTS=1 to run these. They are not in CI because INE
# resets connections under load often enough that a green suite would stop
# meaning anything, and because the fixtures above already pin the parsing.
# What they catch is drift: a renamed field or a changed response shape, which
# no offline fixture can see.
# ---------------------------------------------------------------------------
if get(ENV, "PORTUGALINE_LIVE_TESTS", "0") == "1"
    @testset "live: the API still has the shape the fixtures captured" begin
        # INE blocks some of GitHub's addresses. That is not drift: skip, and say so.
        skipped(why) = (println("::warning::live tests skipped: INE unreachable (", why, ")");
                        @test_skip "INE reachable")
        why = ine_unreachable()
        if why !== nothing
            skipped(why)
        else try
            live = mktempdir()
            ind = indicator_metadata("0014580"; cache = live)
            @test ind.varcd == "0014580"
            @test [d.number for d in ind.dimensions] == [1, 2]
            # Geography by its codes; the label's translation is not stable.
            @test any(c -> c.code == "PT", ind.dimensions[2].categories)
            @test !isempty(periods(ind))

            last = ind.dimensions[1].categories[end]
            d = indicator_data("0014580"; period = last.code, cache = live)
            # Keyed by the label, filtered by the code: the trap, live.
            @test d.periods == [last.label]
            m = municipal_values(d)
            @test length(m.dico) == 308
            @test count(!ismissing, m.value) > 300

            e = catalogue_entry("0014580"; cache = live)
            @test ismunicipal(e)
            # The Portuguese record is the stable one.
            ept = catalogue_entry("0014580"; language = "PT", cache = live)
            @test ept.geo_lastlevel == "Município"
            @test ept.title == "Poder de compra per capita"
            @test_throws ArgumentError indicator_metadata("9999999"; cache = live)
        catch e
            ine_no_answer(e) || rethrow()
            why = ine_unreachable()
            why === nothing ? rethrow() : skipped(why)
        end end
    end
end
