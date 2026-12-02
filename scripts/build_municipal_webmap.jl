#!/usr/bin/env julia
#
# The web-map layer of Portugal's 308 municipalities, 2015-2024, mainland and
# islands, for SpatialAtlas.jl: the columns of the municipal poverty panel
# (municipal_poverty_columns.jl), on boundaries combined from four CAOP2024
# files in three coordinate systems.
#
#     python scripts/caop_gpkg_to_geojson.py Continente_CAOP2024.gpkg cont_municipios caop2024_municipios.json
#     python scripts/caop_gpkg_to_geojson.py ArqAcores_GCentral_GOriental_CAOP2024.gpkg raa_cen_ori_municipios raa_cen_ori.json
#     python scripts/caop_gpkg_to_geojson.py ArqAcores_GOcidental_CAOP2024.gpkg raa_oci_municipios raa_oci.json
#     python scripts/caop_gpkg_to_geojson.py ArqMadeira_CAOP2024.gpkg ram_municipios ram.json
#     julia --project=. scripts/build_municipal_webmap.jl <output-dir> caop2024_municipios.json raa_cen_ori.json raa_oci.json ram.json
#
# The GeoPackages (DGT, CC-BY-4.0):
#   https://geo2.dgterritorio.gov.pt/caop/CAOP_Continente_2024-gpkg.zip   EPSG:3763
#   https://geo2.dgterritorio.gov.pt/caop/CAOP_RAA_2024-gpkg.zip          EPSG:5015 and 5014 (the Azores)
#   https://geo2.dgterritorio.gov.pt/caop/CAOP_RAM_2024-gpkg.zip          EPSG:5016 (Madeira)
#
# Each file is converted to longitude and latitude on its own (to_wgs84, from
# the system the file states), then combined (vcat). Contiguity links only
# units that share a vertex, so the islands are linked within each island and
# never to the mainland. Checked on 2026-12-02: 308 municipalities, 739 mainland
# links and 32 island links, and five municipalities alone on their island.
#
# Written files (the layer format SpatialAtlas.jl reads; see write_webmap):
#
#   portugal_municipalities.topo.json
#   portugal_municipalities.values.json
#   portugal_municipalities.links.json
#   portugal_municipalities_WEBMAP.md
#
# The layer carries the published columns (counts, populations, income,
# inequality, area); the map derives rates from them, as the parish map does.

include("municipal_poverty_columns.jl")

const FILES = [("mainland", 278, 739), ("Azores, central and eastern groups", 16, 14),
               ("Azores, western group", 3, 1), ("Madeira", 11, 17)]
const ALONE = ["3201", "4101", "4401", "4701", "4901"]   # Porto Santo, Vila do Porto, Santa Cruz da Graciosa, Horta, Corvo

function main(args)
    length(args) == 5 || error("usage: build_municipal_webmap.jl <output-dir> <mainland.json> " *
                               "<raa_cen_ori.json> <raa_oci.json> <ram.json>")
    outdir = abspath(args[1]); mkpath(outdir)

    parts = [read_caop_geojson(f; level = :municipality, edition = "CAOP2024") for f in args[2:5]]
    for (b, (what, n, links)) in zip(parts, FILES)
        isempty(b.crs) && error("$(b.source) does not state its coordinate system")
        length(b) == n || error("$(b.source): expected the $n municipalities of the $what, read $(length(b))")
        l = count(!iszero, contiguity(b)) ÷ 2
        l == links || error("$(b.source): expected $links links in the $what, found $l")
        println("  ", rpad(what, 36), length(b), " municipalities, ", l, " links, ", b.crs)
    end
    b = vcat(to_wgs84.(parts)...)

    data, titles = poverty_columns()
    p = join_panel(b, data...; periods = PERIODS)
    show(stdout, MIME("text/plain"), p); println()

    d = dropped(p)
    length(p) == 308 || error("the panel has $(length(p)) municipalities, not 308")
    isempty(d.geometry) || error("$(length(d.geometry)) municipalities lack a row in some indicator or year: $(d.geometry)")
    isempty(d.data) || error("$(length(d.data)) municipalities have values and no boundary: $(d.data)")
    isempty(d.islands) || error("island municipalities were dropped: $(d.islands)")
    nl = count(!iszero, p.adjacency) ÷ 2
    nl == sum(last, FILES) || error("the combined layer has $nl links, not $(sum(last, FILES))")
    alone = sort([p.keys[i] for i in 1:length(p) if iszero(sum(p.adjacency[i, :]))])
    alone == ALONE || error("municipalities with no neighbour: $alone, expected $ALONE")

    # Names: the older series write "Calheta" for both Calheta (Madeira, 3101)
    # and Calheta (Azores, 4501), and "Lagoa" for Lagoa (Azores, 4201) as for
    # Lagoa (Algarve); the current ones add "(R.A.M.)" or "(R.A.A.)". A map
    # needs names that tell units apart, so the layer takes INE's current
    # spelling: that of the newest RSI extract, the last period.
    cur = let s = only(x for x in data if first(x) == :rsi_n) |> last
        v = municipal_values(s.parts[end]; period = PERIODS[end])
        Dict(zip(v.dico, v.name))
    end
    renamed = String[]
    for i in 1:length(p)
        n = get(cur, p.keys[i], nothing)
        n === nothing && error("$(p.keys[i]) has no name in the current RSI extract")
        n == p.names[i] || (push!(renamed, "$(p.keys[i]) $(p.names[i]) -> $n"); p.names[i] = n)
    end
    length(unique(p.names)) == length(p) || error("names still repeat: " *
        join([n for n in unique(p.names) if count(==(n), p.names) > 1], ", "))
    println("  names taken from INE's current spelling: ", isempty(renamed) ? "none changed" : join(renamed, "; "))

    files = write_webmap(outdir, p; name = "portugal_municipalities", tolerance = 20.0)
    open(last(files), "a") do io
        println(io)
        println(io, "## Units and links")
        println(io)
        println(io, "All 308 municipalities: 278 on the mainland, 19 in the Azores, 11 in Madeira.")
        println(io, "Queen contiguity, computed on the exact vertices of each file: ", nl, " links,")
        println(io, "739 on the mainland and 32 on the islands, none between the islands and the")
        println(io, "mainland or between islands. Five municipalities are alone on their island and")
        println(io, "have no link: Porto Santo (3201), Vila do Porto (4101), Santa Cruz da Graciosa")
        println(io, "(4401), Horta (4701) and Corvo (4901).")
        println(io)
        println(io, "## Names")
        println(io)
        println(io, "Names are INE's current spelling (RSI indicator 0013417, ", PERIODS[end], "), which")
        println(io, "tells apart the municipalities that share a name: ", isempty(renamed) ? "none changed" : join(renamed, "; "), ".")
        println(io)
        println(io, "## Indicators")
        println(io)
        println(io, "Titles, as INE states them in Portuguese:")
        println(io)
        for code in sort(collect(keys(titles)))
            println(io, "- **", code, "** - ", titles[code])
        end
        println(io)
        println(io, "The RSI rate is not a column: INE's old and new rates use different population")
        println(io, "denominators. Divide `rsi_n` by `pop` for recipients per resident. From 2021 INE's")
        println(io, "population estimates are built from administrative records, so any per-capita")
        println(io, "figure can move at 2020/2021 for that reason alone.")
        println(io)
        println(io, "Produced by `scripts/build_municipal_webmap.jl` in")
        println(io, "[PortugalINE.jl](https://github.com/randsley/PortugalINE.jl).")
    end
    foreach(f -> println("wrote ", basename(f), "  ", filesize(f) ÷ 1024, " KB"), files)
end

main(ARGS)
