# The columns of the municipal poverty panel, 2015-2024, shared by
# build_municipal_poverty_panel_2024.jl (the mainland extract for
# SpatialEconometrics.jl) and build_municipal_webmap.jl (the 308-municipality
# layer for SpatialAtlas.jl). What was checked, and why each splice is sound,
# is in the header of build_municipal_poverty_panel_2024.jl.
#
# `poverty_columns()` checks every indicator (municipal level, every year, the
# same filter categories and titles across a splice), fetches and splices
# them, and returns `(data, titles)`: the `join_panel` specs and each
# indicator's Portuguese title.

using PortugalINE
using Printf

const PERIODS = string.(2015:2024)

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

function poverty_columns()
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
    return data, titles
end
