#!/usr/bin/env julia
#
# Build a panel of the 278 mainland Portuguese municipalities over 2015-2021
# for a regional-poverty model in the spirit of Zelinsky (2014), Economy of
# Region 2014(2), 62-69: a poverty measure, income, unemployment and density.
#
#     python scripts/caop_gpkg_to_geojson.py Continente_CAOP2024.gpkg cont_municipios caop2024_municipios.json
#     julia --project=. scripts/build_municipal_poverty_panel.jl <output-dir> caop2024_municipios.json
#
# The GeoPackage is https://geo2.dgterritorio.gov.pt/caop/CAOP_Continente_2024-gpkg.zip
# (DGT, CC-BY-4.0). The municipal map has not changed since 1998, so any
# recent CAOP gives the same 278 municipalities.
#
# Written files:
#
#   portugal_municipalities_panel.csv             278 x 7 rows, long: dico, name, period, columns
#   portugal_municipalities_panel_queen.gal       one per unit
#   portugal_municipalities_panel_centroids.csv   area-weighted, EPSG:3763 metres
#   portugal_municipalities_panel_PROVENANCE.md   citations, columns, what the join dropped
#
# Why these indicators and these years (checked 2026-12-02 against INE's full
# catalogue, xml_indic.jsp?opc=2, 13,297 indicators). INE publishes no poverty
# rate below NUTS II. The municipal measures that are annual are:
#   - beneficiaries of the minimum income (rendimento social de insercao, RSI)
#     per 1000 working-age residents, 0008339, 2011-2022, every municipality;
#   - beneficiaries of unemployment benefits, 0010278, 2014-2022 (counts);
#   - the IRS income statistics (median, Gini, P80/P20), 0009934 to 0009954,
#     2015-2021, about 272 municipalities (the rest suppressed).
# Each has a successor series from 2018 or 2023 (0013420, 0013383,
# 0012712-0012762); the income successors agree exactly with these on
# 2018-2021. A PanelDataset column holds one indicator, and 2015-2021 is the
# longest span every variable covers with ONE indicator, so no series is
# spliced. Resident population by age (0008272) gives the working-age
# denominator for the unemployment benefits; the area (0011866) gives density.
# Education is Census only (2011, 2021) and is not a panel variable.
#
# Missing cells (the suppressed income figures) stay missing; the panel keeps
# every municipality and `panel_matrices` chooses the complete ones.

using PortugalINE
using Printf

const PERIODS = string.(2015:2021)
const NMAIN = 278

# Column name, INE indicator, dimension filter, unit.
const COLUMNS = [
    (:rsi,       "0008339", Dict{Int, String}(),        "minimum-income (RSI) beneficiaries per 1000 residents aged 15-64 (per mille)"),
    (:ub,        "0010278", Dict(3 => "T"),             "unemployment-benefit beneficiaries, both sexes (count)"),
    (:income,    "0009934", Dict{Int, String}(),        "median gross declared income per taxpayer (EUR)"),
    (:gini,      "0009942", Dict{Int, String}(),        "Gini of gross declared income net of IRS, per tax household (%)"),
    (:p80p20,    "0009947", Dict{Int, String}(),        "P80/P20 of gross declared income, tax households (ratio)"),
    (:pop,       "0008272", Dict(3 => "T", 4 => "T"),   "resident population, both sexes, all ages (count)"),
    (:pop15_24,  "0008272", Dict(3 => "T", 4 => "2"),   "resident population aged 15-24 (count)"),
    (:pop25_64,  "0008272", Dict(3 => "T", 4 => "3"),   "resident population aged 25-64 (count)"),
    (:area_km2,  "0011866", Dict{Int, String}(),        "km2"),
]

function main(args)
    length(args) == 2 || error("usage: build_municipal_poverty_panel.jl <output-dir> <caop2024_municipios.json>")
    outdir = abspath(args[1]); mkpath(outdir)

    # Coverage first, from the Portuguese records (INE's English is inconsistent).
    @info "checking municipal coverage"
    titles = Dict{String, String}()
    for (_, code, _, _) in COLUMNS
        haskey(titles, code) && continue
        e = catalogue_entry(code; language = "PT")
        ismunicipal(e) || error("indicator $code is published to $(e.geo_lastlevel), not to municipal level")
        titles[code] = e.title
        ps = periods(indicator_metadata(code; language = "PT"))
        missing_p = setdiff(PERIODS, ps)
        isempty(missing_p) || error("indicator $code has no period(s) $(join(missing_p, ", "))")
    end

    @info "fetching indicators"
    data = [nm => indicator_data(code; period = PERIODS, dimensions = dims, timeout = 600)
            for (nm, code, dims, _) in COLUMNS]

    b = read_caop_geojson(args[2]; level = :municipality, edition = "CAOP2024")
    length(b) == NMAIN || error("expected the $NMAIN mainland municipalities, read $(length(b))")

    p = join_panel(b, data...; periods = PERIODS)
    show(stdout, MIME("text/plain"), p); println()

    d = dropped(p)
    length(p) == NMAIN || error("the panel has $(length(p)) municipalities, not $NMAIN")
    isempty(d.geometry) || error("$(length(d.geometry)) municipalities lack a row in some indicator or year")
    isempty(d.data) || error("$(length(d.data)) mainland municipalities have values and no boundary")
    deg = vec(sum(p.adjacency; dims = 2))
    any(iszero, deg) && error("$(count(iszero, deg)) municipalities have no neighbours")
    nmiss = Dict(k => count(ismissing, M) for (k, M) in pairs(p.columns))
    for (k, n) in sort(collect(nmiss))
        @printf("  %-9s missing cells %d\n", k, n)
    end
    incomplete = [p.keys[i] for i in 1:length(p) if any(ismissing, p.columns.income[i, :])]

    files = write_panel(outdir, p; name = "portugal_municipalities_panel",
                        coordinate_names = ("x_m", "y_m"))

    open(last(files), "a") do io
        println(io)
        println(io, "## The columns")
        println(io)
        println(io, "| column | INE indicator | filter | unit | missing cells (of ", NMAIN * length(PERIODS), ") |")
        println(io, "|---|---|---|---|---|")
        for (nm, code, dims, unit) in COLUMNS
            ft = isempty(dims) ? "none" : join(["Dim$k=$v" for (k, v) in sort(collect(dims))], ", ")
            println(io, "| `", nm, "` | ", code, " | ", ft, " | ", unit, " | ", nmiss[nm], " |")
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
        println(io, "**There is no municipal poverty rate.** INE publishes the at-risk-of-poverty")
        println(io, "rate only down to NUTS II. `rsi` counts beneficiaries of the means-tested")
        println(io, "minimum income, so it measures poverty through take-up of a benefit, and")
        println(io, "national changes to the benefit's rules move every municipality at once.")
        println(io, "`ub` counts unemployment-benefit beneficiaries, not the unemployed: it")
        println(io, "covers insured unemployment only. Divide by `pop15_24 + pop25_64` for a rate.")
        println(io)
        println(io, "**Income is suppressed for some municipalities.** INE does not publish the")
        println(io, "IRS statistics where the number of taxpayers is small. Municipalities with")
        println(io, "a missing income in some year: ", isempty(incomplete) ? "none" : join(incomplete, ", "), ".")
        println(io)
        println(io, "**Why 2015-2021.** It is the longest span each variable covers with a")
        println(io, "single INE indicator. The successor series (0013420 for `rsi`, 0013383")
        println(io, "for `ub`, 0012712-0012762 for income) continue to 2024 or 2025; the income")
        println(io, "successors equal these series on 2018-2021, value for value.")
        println(io)
        println(io, "Produced by `scripts/build_municipal_poverty_panel.jl` in")
        println(io, "[PortugalINE.jl](https://github.com/randsley/PortugalINE.jl). It fails")
        println(io, "rather than writes if an indicator is not at municipal level, lacks a year,")
        println(io, "or leaves the panel short of $NMAIN municipalities, or if a municipality")
        println(io, "has no neighbours.")
    end
    foreach(f -> println("wrote ", basename(f)), files)
end

main(ARGS)
