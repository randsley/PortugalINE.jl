#!/usr/bin/env julia
#
# The municipal poverty panel of build_municipal_poverty_panel.jl, extended to
# 2015-2024 by splicing each series to its successor on the NUTS 2024 map.
#
#     python scripts/caop_gpkg_to_geojson.py Continente_CAOP2024.gpkg cont_municipios caop2024_municipios.json
#     julia --project=. scripts/build_municipal_poverty_panel_2024.jl <output-dir> caop2024_municipios.json
#
# Written files (separate from the 2015-2021 panel, which stays reproducible):
#
#   portugal_municipalities_panel_2024.csv             278 x 10 rows, long
#   portugal_municipalities_panel_2024_queen.gal
#   portugal_municipalities_panel_2024_centroids.csv   EPSG:3763 metres
#   portugal_municipalities_panel_2024_PROVENANCE.md
#
# What was checked on 2026-12-02 before writing this:
#
# - Income (median, Gini, P80/P20): the old series (0009934, 0009942, 0009947,
#   2015-2021) and the new (0012749, 0012744, 0012716, 2018-2024) overlap on
#   2018-2021. Gini and P80/P20 are equal for every municipality; the median
#   is equal except two municipalities in 2019 that differ by 1 euro
#   (rounding), hence atol = 1 for that column only. splice_indicators
#   re-checks all of this on every run.
# - Population (0008272, 2011-2023, and 0012917, 2021-2025): equal on
#   2021-2023 for every municipality, by age group.
# - RSI and unemployment-benefit beneficiaries: the old series end in 2022 and
#   the new begin in 2023, so there is no overlap to compare. The definition
#   notes are word for word the same, and the source is the same (Instituto de
#   Informatica of the social security). The sum over the 308 municipalities is
#   99.90-99.94% of the national RSI total (0005982) and within 0.2% of the
#   national unemployment-benefit total (0004348) in every year 2015-2025, on
#   both sides of the break. Across municipalities, the spread of the 2022-2023
#   log change (sd 0.114 RSI, 0.092 benefits) is within the range of the
#   other years (0.10-0.14, 0.07-0.12).
# - The RSI RATE is not spliced. Its successor (0013420) was revised on
#   2026-06-22 to the new population estimates and the old rate (0008339) was
#   not, so the two rates have different denominators; and the old rate cannot
#   be rebuilt from the published counts (the count per 1000 residents aged
#   15-64 is about 13 per mille above INE's rate, so INE's numerator is a
#   subset of beneficiaries the published age bands do not isolate). The panel
#   carries the COUNT; divide by a population column for a rate.
#
# One break no splice can remove: from 2021 INE's resident-population
# estimates are built from administrative records (the note on 0008272 and
# 0012917). Every per-capita figure moves at 2020/2021 for that reason too.

using PortugalINE
using Printf

const PERIODS = string.(2015:2024)
const NMAIN = 278

break_reason(nat) = "the old and new indicators carry the same definition note, word for word, " *
    "and the same source (Instituto de Informática, social security); municipalities are the " *
    "same on the NUTS 2013 and NUTS 2024 maps; the sum over the 308 municipalities stays at the " *
    "same share of INE's national total ($nat) in every year 2015-2025, on both sides of the break; " *
    "and the spread of municipal changes from 2022 to 2023 is within the range of the other years"

# Column name, then (indicator, periods) parts in time order, filter, unit, atol.
const COLUMNS = [
    (:rsi_n,    [("0008251", 2015:2022), ("0013417", 2023:2024)], Dict{Int, String}(),
     "minimum-income (RSI) beneficiaries, all ages (count)", 0.0, break_reason("0005982")),
    (:ub,       [("0010278", 2015:2022), ("0013383", 2023:2024)], Dict(3 => "T"),
     "unemployment-benefit beneficiaries, both sexes (count)", 0.0, break_reason("0004348")),
    (:income,   [("0009934", 2015:2021), ("0012749", 2018:2024)], Dict{Int, String}(),
     "median gross declared income per taxpayer (EUR)", 1.0, ""),
    (:gini,     [("0009942", 2015:2021), ("0012744", 2018:2024)], Dict{Int, String}(),
     "Gini of gross declared income net of IRS, per tax household (%)", 0.0, ""),
    (:p80p20,   [("0009947", 2015:2021), ("0012716", 2018:2024)], Dict{Int, String}(),
     "P80/P20 of gross declared income, tax households (ratio)", 0.0, ""),
    (:pop,      [("0008272", 2015:2023), ("0012917", 2021:2024)], Dict(3 => "T", 4 => "T"),
     "resident population, both sexes, all ages (count)", 0.0, ""),
    (:pop15_24, [("0008272", 2015:2023), ("0012917", 2021:2024)], Dict(3 => "T", 4 => "2"),
     "resident population aged 15-24 (count)", 0.0, ""),
    (:pop25_64, [("0008272", 2015:2023), ("0012917", 2021:2024)], Dict(3 => "T", 4 => "3"),
     "resident population aged 25-64 (count)", 0.0, ""),
    (:area_km2, [("0011866", 2015:2024)], Dict{Int, String}(), "km2", 0.0, ""),
]

# The label a filter code stands for, per dimension, in Portuguese.
function filter_labels(code, dims)
    m = indicator_metadata(code; language = "PT")
    out = Dict{Int, String}()
    for (k, v) in dims
        d = only(filter(x -> x.number == k, m.dimensions))
        c = findfirst(x -> x.code == v, d.categories)
        c === nothing && error("indicator $code has no category $v in dimension $k ($(d.label))")
        out[k] = d.label * " = " * d.categories[c].label
    end
    return out
end

function main(args)
    length(args) == 2 || error("usage: build_municipal_poverty_panel_2024.jl <output-dir> <caop2024_municipios.json>")
    outdir = abspath(args[1]); mkpath(outdir)

    @info "checking coverage and filters"
    titles = Dict{String, String}()
    for (nm, parts, dims, _, _, _) in COLUMNS
        labs = nothing
        for (code, yrs) in parts
            e = catalogue_entry(code; language = "PT")
            ismunicipal(e) || error("indicator $code is published to $(e.geo_lastlevel), not to municipal level")
            titles[code] = e.title
            missing_p = setdiff(string.(yrs), periods(indicator_metadata(code; language = "PT")))
            isempty(missing_p) || error("indicator $code has no period(s) $(join(missing_p, ", "))")
            l = filter_labels(code, dims)
            labs === nothing ? (labs = l) : (l == labs || error(
                "$nm: filter $(dims) means $(labs) in $(parts[1][1]) but $(l) in $code"))
        end
        # Titles compared on letters and digits: INE punctuates the same title
        # differently across series ("(P80/P20) ( N.º)" against "(P80/P20 - N.º)").
        squash(t) = lowercase(filter(c -> isletter(c) || isdigit(c), t))
        length(unique(squash(titles[c]) for (c, _) in parts)) == 1 || error(
            "$nm: the parts have different titles: " * join([titles[c] for (c, _) in parts], " | "))
        length(parts) > 1 && println("  ", nm, ": ", join([titles[c] for (c, _) in parts], " | "))
    end

    @info "fetching and splicing"
    data = Pair{Symbol, Any}[]
    for (nm, parts, dims, _, atol, reason) in COLUMNS
        ext = [indicator_data(code; period = string.(yrs), dimensions = dims, language = "PT", timeout = 600)
               for (code, yrs) in parts]
        push!(data, nm => (length(ext) == 1 ? only(ext) :
                           splice_indicators(ext...; level = :municipality, atol, reason)))
    end
    foreach(d -> last(d) isa SplicedIndicator && println("  ", first(d), ": ", last(d)), data)

    b = read_caop_geojson(args[2]; level = :municipality, edition = "CAOP2024")
    length(b) == NMAIN || error("expected the $NMAIN mainland municipalities, read $(length(b))")
    p = join_panel(b, data...; periods = PERIODS)
    show(stdout, MIME("text/plain"), p); println()

    d = dropped(p)
    length(p) == NMAIN || error("the panel has $(length(p)) municipalities, not $NMAIN")
    isempty(d.geometry) || error("$(length(d.geometry)) municipalities lack a row in some indicator or year")
    isempty(d.data) || error("$(length(d.data)) mainland municipalities have values and no boundary")
    any(iszero, vec(sum(p.adjacency; dims = 2))) && error("a municipality has no neighbours")
    nmiss = Dict(k => count(ismissing, M) for (k, M) in pairs(p.columns))
    incomplete = [p.keys[i] for i in 1:length(p) if any(ismissing, p.columns.income[i, :])]

    files = write_panel(outdir, p; name = "portugal_municipalities_panel_2024",
                        coordinate_names = ("x_m", "y_m"))
    open(last(files), "a") do io
        println(io)
        println(io, "## The columns")
        println(io)
        println(io, "| column | unit | missing cells (of ", NMAIN * length(PERIODS), ") |")
        println(io, "|---|---|---|")
        for (nm, _, _, unit, _, _) in COLUMNS
            println(io, "| `", nm, "` | ", unit, " | ", nmiss[nm], " |")
        end
        println(io)
        println(io, "Titles, as INE states them in Portuguese:")
        println(io)
        for code in sort(collect(keys(titles)))
            println(io, "- **", code, "** - ", titles[code])
        end
        println(io)
        println(io, "## Things to know before modelling")
        println(io)
        println(io, "**There is no municipal poverty rate, and here no RSI rate either.** INE")
        println(io, "publishes the at-risk-of-poverty rate only down to NUTS II. Its RSI rate")
        println(io, "per 1000 residents aged 15-64 changed denominator between the old")
        println(io, "indicator (0008339, to 2022) and the new (0013420, from 2023, revised to")
        println(io, "the population estimates of June 2026), and it cannot be rebuilt from the")
        println(io, "published counts. So this panel carries `rsi_n`, the count of all")
        println(io, "beneficiaries (children included); divide it by `pop` for a rate. That rate")
        println(io, "is not the one in `portugal_municipalities_panel.csv`.")
        println(io)
        println(io, "**Population estimates change method in 2021.** From 2021 INE builds them")
        println(io, "from administrative records (the note on 0008272 and 0012917), so every")
        println(io, "per-capita figure can move at 2020/2021 for that reason alone.")
        println(io)
        println(io, "**Income is suppressed for some municipalities.** Municipalities with a")
        println(io, "missing income in some year: ", isempty(incomplete) ? "none" : join(incomplete, ", "), ".")
        println(io)
        println(io, "Produced by `scripts/build_municipal_poverty_panel_2024.jl` in")
        println(io, "[PortugalINE.jl](https://github.com/randsley/PortugalINE.jl). It refuses to")
        println(io, "write if an indicator is not at municipal level or lacks a year, if a filter")
        println(io, "code means different categories in two parts of a column, if spliced series")
        println(io, "disagree where they overlap, or if the panel falls short of $NMAIN municipalities.")
    end
    foreach(f -> println("wrote ", basename(f)), files)
end

main(ARGS)
