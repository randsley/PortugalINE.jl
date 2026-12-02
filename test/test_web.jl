# Layer 6: web map layers. Runs after test_panel.jl, whose fixtures (PB, INC,
# BIR) it reuses: the ten CAOP2024 parishes of Amadora and Odivelas.
using PortugalINE.Web: _topology, _polygons, _open, _simplify

# Decode a TopoJSON ring (arc refs) back to vertex sequences in the arcs' units.
function _decode(ref, arcs)
    out = NTuple{2, Float64}[]
    for r in ref
        a = r >= 0 ? arcs[r + 1] : reverse(arcs[-r])
        append!(out, isempty(out) ? a : a[2:end])
    end
    return out[1:(end - 1)]                     # open
end
# Equal as rings: the same cyclic sequence, either direction.
function _samering(a, b)
    length(a) == length(b) || return false
    k = findfirst(==(a[1]), b); k === nothing && return false
    rot = [b[k:end]; b[1:(k - 1)]]
    rot == a && return true
    rb = reverse(b); k = findfirst(==(a[1]), rb)
    return [rb[k:end]; rb[1:(k - 1)]] == a
end

@testset "EPSG:3763 to longitude and latitude, against PROJ" begin
    # pyproj 3.8 (PROJ), EPSG:3763 -> EPSG:4326, 2026-11-26.
    ref = [((0.0, 0.0), (-8.1331083333, 39.6682583333)),
           ((-87000.0, -105000.0), (-9.1334539337, 38.7181965658)),     # Lisboa
           ((-25000.0, 280000.0), (-8.4357536818, 42.1891877369)),      # Minho
           ((150000.0, -290000.0), (-6.4470370518, 37.0437427894)),     # past the SE corner
           ((-60000.0, -190000.0), (-8.8158038184, 37.9547497137))]
    for ((x, y), (lon, lat)) in ref
        l1, l2 = ptm06_to_wgs84(x, y)
        @test abs(l1 - lon) < 1e-9 && abs(l2 - lat) < 1e-9
    end
end

@testset "the islands' PTRA08 / UTM to longitude and latitude, against PROJ" begin
    # pyproj 3.8.0 (PROJ 9.8.1), EPSG:5014/5015/5016 -> EPSG:4326, always_xy,
    # 2026-12-02. Points at the zone origin and at the extremes of the island
    # municipalities' centroids in CAOP2024.
    ref = Dict(
        "EPSG:5014" => [((500000.00, 0.00), (-33.0000000000, 0.0000000000)),
                        ((653737.04, 4364202.70), (-31.2141881502, 39.4136487292)),   # Flores
                        ((662394.76, 4396167.56), (-31.1058538982, 39.6999238684)),   # Corvo
                        ((640000.00, 4380000.00), (-31.3703759421, 39.5582741520))],
        "EPSG:5015" => [((500000.00, 0.00), (-27.0000000000, 0.0000000000)),
                        ((351898.12, 4093484.14), (-28.6639217180, 36.9758239567)),
                        ((669181.25, 4323054.39), (-25.0451927314, 39.0401868483)),
                        ((480000.00, 4280000.00), (-27.2298993878, 38.6683577065)),
                        ((640000.00, 4180000.00), (-25.4107083858, 37.7566096646))],   # São Miguel
        "EPSG:5016" => [((500000.00, 0.00), (-15.0000000000, 0.0000000000)),
                        ((295589.23, 3606993.65), (-17.1777369290, 32.5815683868)),
                        ((374558.50, 3659475.85), (-16.3437897875, 33.0666260100)),   # Porto Santo
                        ((320000.00, 3620000.00), (-16.9203104112, 32.7030687672))])  # Madeira island
    for (crs, pts) in ref, ((x, y), (lon, lat)) in pts
        l1, l2 = ptra08_utm_to_wgs84(x, y, crs)
        @test abs(l1 - lon) < 1e-9 && abs(l2 - lat) < 1e-9
        # write_webmap's projector agrees with the exported function.
        @test PortugalINE.Web._projector(crs)((x, y)) == (l1, l2)
    end
    @test_throws r"EPSG:5014, EPSG:5015, EPSG:5016" ptra08_utm_to_wgs84(0, 0, "EPSG:3763")
    @test_throws r"island GeoPackages are" PortugalINE.Web._projector("EPSG:32626")
end

@testset "shared borders become shared arcs, and decode exactly" begin
    flat = [_open(r) for rs in PB.rings for r in rs]
    arcs, refs = _topology(flat)
    @test all(i -> _samering(_decode(refs[i], arcs), flat[i]), eachindex(flat))
    uses = zeros(Int, length(arcs))
    for ref in refs, r in ref; uses[r >= 0 ? r + 1 : -r] += 1; end
    @test maximum(uses) == 2 && count(==(2), uses) > 0      # each border once, two users
    # Every vertex survives in exactly one place: arcs overlap only at junctions.
    interior = [p for a in arcs for p in a[2:(end - 1)]]
    @test length(interior) == length(unique(interior))
    # Simplified, a shared border is still the same vertices on both sides,
    # because it is one arc; and no ring collapses.
    s = _simplify(arcs, refs, 50.0)
    @test sum(length, s) < sum(length, arcs) ÷ 2
    @test all(ref -> length(_decode(ref, s)) >= 3, refs)
    @test all(i -> s[i][1] == arcs[i][1] && s[i][end] == arcs[i][end], eachindex(arcs))
end

@testset "holes by containment, not orientation" begin
    sq(x0, y0, d) = [(x0, y0), (x0 + d, y0), (x0 + d, y0 + d), (x0, y0 + d), (x0, y0)]
    # An outer square, a hole in it (same orientation, so orientation cannot
    # tell), an island in the hole, and a separate square.
    rs = [sq(0.0, 0.0, 10.0), sq(2.0, 2.0, 6.0), sq(4.0, 4.0, 2.0), sq(20.0, 0.0, 3.0)]
    @test sort(sort.(_polygons(rs))) == [[1, 2], [3], [4]]
end

@testset "write_webmap: TopoJSON, values, links, provenance" begin
    p = join_panel(PB, :income => INC, :births => BIR; periods = ["2018", "2019"])
    dir = mktempdir()
    @test_throws ArgumentError write_webmap(dir, p; crs = "EPSG:9999")
    files = write_webmap(dir, p; crs = "EPSG:3763", name = "t", tolerance = 10)
    @test basename.(files) == ["t.topo.json", "t.values.json", "t.links.json", "t_WEBMAP.md"]
    topo = JSON3.read(read(files[1], String))
    g = topo.objects.units.geometries
    @test [String(x.id) for x in g] == p.keys
    @test String(g[1].properties.name) == p.names[1]
    # Longitude and latitude, in Lisbon's northwest.
    x0, y0, x1, y1 = topo.bbox
    @test -9.3 < x0 < x1 < -9.1 && 38.7 < y0 < y1 < 38.85
    v = JSON3.read(read(files[2], String))
    @test collect(v.periods) == ["2018", "2019"] && String(v.key) == "dicofre"
    @test length(v.columns.income.values) == 2 && length(v.columns.income.values[1]) == 10
    @test v.columns.income.values[1][1] == p.columns.income[1, 1]
    @test String(v.columns.births.filter) == "Dim3=T"
    l = JSON3.read(read(files[3], String))
    @test length(l.links) == nnz(p.adjacency) ÷ 2
    @test all(e -> 0 <= e[1] < e[2] < 10, l.links)
    @test length(l.centroids) == 10 && -9.3 < l.centroids[1][1] < -9.1
    md = read(files[4], String)
    @test occursin(CAOP_ATTRIBUTION, md) && occursin("Do not compute weights", md)
    @test count(CAOP_ATTRIBUTION, md) == 1   # once: ine_citation already carries it
    @test occursin(PB.sha256, md)
end

@testset "the recorded coordinate system, to_wgs84 and vcat: mainland with islands" begin
    fx(f) = joinpath(@__DIR__, "fixtures", f)
    # The system comes from the file: the island and parish files state it,
    # DGT's OGC API (lisboa6) does not.
    isl = read_caop_geojson(fx("caop2024_municipios_raa_oci.json"); edition = "CAOP2024")
    lis = read_caop_geojson(fx("caop_lisboa6.json"); edition = "CAOP2024")
    @test isl.crs == "EPSG:5014" && PB.crs == "EPSG:3763" && lis.crs == ""
    @test isl[[1, 2]].crs == "EPSG:5014"

    # The western Azores, CAOP2024: Flores's two municipalities touch, Corvo is alone.
    A = contiguity(isl)
    @test length(isl) == 3 && nnz(A) == 2
    corvo = findfirst(==("4901"), isl.codes)
    @test iszero(sum(A[corvo, :]))

    # Converting keeps every shared vertex shared: the same graphs.
    w = to_wgs84(isl)
    @test w.crs == "EPSG:4326" && w.codes == isl.codes && w.sha256 == isl.sha256
    @test contiguity(w) == A
    wp = to_wgs84(PB)
    @test contiguity(wp) == contiguity(PB) && contiguity(wp; criterion = :rook) == contiguity(PB; criterion = :rook)
    @test wp.rings[1][1][1] == ptm06_to_wgs84(PB.rings[1][1][1]...)
    @test w.rings[1][1][1] == ptra08_utm_to_wgs84(isl.rings[1][1][1]..., "EPSG:5014")
    C = centroids(w)
    @test all(-31.3 .< C[:, 1] .< -31.0) && all(39.3 .< C[:, 2] .< 39.8)   # Flores and Corvo
    # No system recorded: it must be given, and is then used.
    @test_throws r"do not record their coordinate system" to_wgs84(lis)
    @test to_wgs84(lis; crs = "EPSG:4326").rings == lis.rings
    @test_throws r"contradicts the boundaries" to_wgs84(isl; crs = "EPSG:3763")

    # vcat: same system only; then the islands are a separate block of the graph.
    @test_throws r"cannot combine coordinate systems" vcat(lis, isl)
    both = vcat(to_wgs84(lis; crs = "EPSG:4326"), w)
    @test length(both) == 9 && both.crs == "EPSG:4326"
    @test occursin("; ", both.source) && count(==(';'), both.sha256) == 1
    Ab = contiguity(both)
    @test Ab[1:6, 1:6] == contiguity(lis) && Ab[7:9, 7:9] == A && iszero(Ab[1:6, 7:9])
    @test_throws r"share codes: 4801, 4802, 4901" vcat(w, w)
    @test_throws r"CAOP editions" vcat(w, to_wgs84(read_caop_geojson(fx("caop2024_municipios_raa_oci.json"))))
    @test_throws r"cannot combine parish and municipality" vcat(wp, w)

    # write_webmap takes the recorded system, and refuses one that contradicts it.
    p = join_panel(PB, :income => INC; periods = ["2018"])
    @test_throws r"contradicts the boundaries" write_webmap(mktempdir(), p; crs = "EPSG:4326")
    files = write_webmap(mktempdir(), p; name = "r")
    lk = JSON3.read(read(files[3], String))
    @test all(c -> -9.3 < c[1] < -9.1 && 38.7 < c[2] < 38.9, lk.centroids)   # Amadora and Odivelas
end

@testset "write_webmap on combined boundaries and a spliced column" begin
    fx(f) = joinpath(@__DIR__, "fixtures", f)
    old = extract("0008251", [(p, k, Float64(i)) for p in ("2018", "2019") for (i, k) in enumerate(K)])
    new = extract("0013417", [(p, k, Float64(i)) for p in ("2019", "2020") for (i, k) in enumerate(K)])
    p = join_panel(to_wgs84(PB), :x => splice_indicators(old, new; level = :parish); periods = ["2018", "2019", "2020"])
    files = write_webmap(mktempdir(), p; name = "s")
    v = JSON3.read(read(files[2], String))
    @test [(String(s.indicator), String.(s.periods)) for s in v.columns.x.sources] ==
          [("0008251", ["2018"]), ("0013417", ["2019", "2020"])]
    md = read(files[4], String)
    @test occursin("## Spliced columns", md) && occursin("- `x`: 0008251 for 2018, 0013417 for 2019-2020.", md)
    @test occursin("PTRA08 on the islands", md)
    # Two files combined: each named with its own hash.
    isl = to_wgs84(read_caop_geojson(fx("caop2024_municipios_raa_oci.json"); edition = "CAOP2024"))
    lis = to_wgs84(read_caop_geojson(fx("caop_lisboa6.json"); edition = "CAOP2024"); crs = "EPSG:4326")
    b = vcat(lis, isl)
    ds_files = PortugalINE.Web._write(mktempdir(), "c", b, contiguity(b), :queen,
        (name = "c", order = String[], periods = [""], names = b.names), nothing, 20.0, "cite")
    md2 = read(ds_files[4], String)
    @test occursin("combined from 2 files", md2)
    @test occursin("- `caop2024_municipios_raa_oci.json`, SHA-256 `$(isl.sha256)`", md2)
end

@testset "write_layer: any units, the caller's credits" begin
    # Given CAOP's own parishes, the generic writer draws exactly what
    # write_webmap draws: the geometry and links files are byte-identical.
    p = join_panel(PB, :income => INC; periods = ["2018", "2019"])
    d1, d2 = mktempdir(), mktempdir()
    f1 = write_webmap(d1, p; name = "t", tolerance = 10)
    col = (indicator = "0012748", unit = "EUR", values = p.columns[:income])
    f2 = write_layer(d2, "t"; codes = p.keys, names = p.names, rings = p.boundaries.rings,
                     adjacency = p.adjacency, crs = "EPSG:3763", level = "parish", key = "dicofre",
                     periods = p.periods, columns = ["income" => col], tolerance = 10,
                     credits = ["Source: test credit one", "Boundaries: test credit two"],
                     geometry = "CAOP2024 parishes.", provenance = "## Notes\n\nA note.")
    @test basename.(f2) == basename.(f1)
    @test read(f2[1]) == read(f1[1]) && read(f2[3]) == read(f1[3])
    v1 = JSON3.read(read(f1[2], String)); v2 = JSON3.read(read(f2[2], String))
    @test v2.units == v1.units && v2.periods == v1.periods && v2.level == "parish"
    @test v2.columns.income.values == v1.columns.income.values
    @test String(v2.columns.income.unit) == "EUR" && v2.order == ["income"]
    md = read(f2[4], String)
    @test startswith(md, "# t: web map layers\n\n> Source: test credit one\n>\n> Boundaries: test credit two\n")
    @test occursin("Each credit is a condition of reuse", md) && occursin("CAOP2024 parishes.", md)
    @test endswith(md, "## Notes\n\nA note.\n") && !occursin("INE", md)

    # A unit with no neighbour is allowed: Corvo, on CAOP2024's western Azores.
    isl = to_wgs84(read_caop_geojson(joinpath(@__DIR__, "fixtures", "caop2024_municipios_raa_oci.json")))
    A = contiguity(isl)
    f3 = write_layer(mktempdir(), "w"; codes = isl.codes, names = isl.names, rings = isl.rings,
                     adjacency = A, level = "municipality", key = "dico", periods = ["x"],
                     columns = ["one" => (values = ones(3, 1),)], credits = ["c"])
    lk = JSON3.read(read(f3[3], String))
    @test length(lk.links) == 1 && all(c -> -31.3 < c[1] < -31.0 && 39.3 < c[2] < 39.8, lk.centroids)
    @test occursin("The credit is a condition of reuse", read(f3[4], String))

    # Refusals name the cause.
    kw = (codes = isl.codes, names = isl.names, rings = isl.rings, adjacency = A, level = "m",
          key = "k", periods = ["x"], columns = ["one" => (values = ones(3, 1),)], credits = ["c"])
    w(; o...) = write_layer(mktempdir(), "w"; merge(kw, o)...)
    @test_throws r"none \(or an empty one\) was given" w(credits = String[])
    @test_throws r"none \(or an empty one\) was given" w(credits = ["c", " "])
    @test_throws r"codes repeat: 4801" w(codes = ["4801", "4801", "4901"])
    @test_throws r"2 names for 3 codes" w(names = isl.names[1:2])
    @test_throws r"not 3 units × 1 periods" w(columns = ["one" => (values = ones(3, 2),)])
    @test_throws r"not symmetric" w(adjacency = sparse([1], [2], [1.0], 3, 3))
    @test_throws r"units with no ring: 4901" w(rings = [isl.rings[1], isl.rings[2], typeof(isl.rings[3])()])
end
