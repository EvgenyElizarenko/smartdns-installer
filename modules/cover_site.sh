#!/usr/bin/env bash
# SMARTDNS_MODULE_NAME=cover_site
# SMARTDNS_MODULE_API=1
# SMARTDNS_MODULE_VERSION=5.0.0-stealth
# Procedural Cover Site generator and web-auth page builder

sync_cover_site_domain_metadata() {
    local target_dir="${1:-${WEB_ROOT}}"
    [[ -d "${target_dir}" ]] || return 0

    cat > "${target_dir}/robots.txt" <<EOF
User-agent: *
Allow: /
Sitemap: https://${ROOT_DOMAIN}/sitemap.xml
EOF

    cat > "${target_dir}/sitemap.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
  <url>
    <loc>https://${ROOT_DOMAIN}/</loc>
    <changefreq>monthly</changefreq>
    <priority>1.0</priority>
  </url>
</urlset>
EOF
    chmod 0644 "${target_dir}/robots.txt" "${target_dir}/sitemap.xml"
}

validate_generated_cover_site() {
    local stage_dir="$1"
    local prev_hash="${2:-}"

    for req_file in index.html 404.html favicon.svg robots.txt sitemap.xml assets/style.css assets/app.js; do
        if [[ ! -s "${stage_dir}/${req_file}" ]]; then
            log_error_tr "installation.log" "M_0130" "${req_file}"
            return 1
        fi
    done

    local html_content
    html_content="$(cat "${stage_dir}/index.html")"

    for req_tag in "<!DOCTYPE html>" "<html" "<head>" "<title>" "<body>" "<header" "<main" "<footer" "</html>"; do
        if ! grep -Fq "${req_tag}" <<<"${html_content}"; then
            log_error_tr "installation.log" "M_0131" "${req_tag}"
            return 1
        fi
    done

    local section_count
    section_count="$(grep -c '<section ' <<<"${html_content}" || echo 0)"
    if [[ "${section_count}" -lt 3 ]]; then
        log_error_tr "installation.log" "M_0132" "${section_count}"
        return 1
    fi

    # Проверка отсутствия утечек технических терминов и внутренних адресов
    if grep -Eiq '(xray|nginx|caddy|oxidns|adguard|adguardhome|telemt|smartdns|dokodemo|ipset|iptables|127\.0\.0\.1)' "${stage_dir}/index.html" "${stage_dir}/404.html" "${stage_dir}/assets/style.css" "${stage_dir}/assets/app.js"; then
        log_error_tr "installation.log" "M_0133"
        return 1
    fi

    if [[ -n "${SERVER_IPV4:-}" ]] && grep -Fq "${SERVER_IPV4}" "${stage_dir}/index.html" "${stage_dir}/404.html"; then
        log_error_tr "installation.log" "M_0134"
        return 1
    fi

    local new_hash
    new_hash="$(sha256sum "${stage_dir}/index.html" | awk '{print $1}')"
    if [[ -n "${prev_hash}" && "${new_hash}" == "${prev_hash}" ]]; then
        log_warn_tr "installation.log" "M_0135"
        return 2
    fi

    return 0
}

render_procedural_cover_attempt() {
    local stage_dir="$1"
    install -d -m 0755 "${stage_dir}/assets"

    local seed_hex
    seed_hex="$(od -An -tx4 -N16 /dev/urandom | tr -d ' 
')"

    # 1. Процедурная генерация цветовой палитры (HSL) и контрастов
    local hue_base harmony_mode hue_accent hue_secondary bg_mode
    hue_base="$(rand_range 0 359)"
    harmony_mode="$(rand_range 0 3)"
    case "${harmony_mode}" in
        0) hue_accent="${hue_base}"; hue_secondary="$(((hue_base + 18) % 360))" ;;
        1) hue_accent="$(((hue_base + 150) % 360))"; hue_secondary="$(((hue_base + 210) % 360))" ;;
        2) hue_accent="$(((hue_base + 180) % 360))"; hue_secondary="$(((hue_base + 30) % 360))" ;;
        *) hue_accent="$(((hue_base + 35) % 360))"; hue_secondary="$(((hue_base + 325) % 360))" ;;
    esac

    bg_mode="$(rand_range 0 3)"
    local col_bg col_surface col_surface_alt col_text col_muted col_accent col_accent_soft col_border
    case "${bg_mode}" in
        0) # Warm editorial paper
            col_bg="hsl(${hue_base}, 18%, 96%)"
            col_surface="hsl(${hue_base}, 20%, 99%)"
            col_surface_alt="hsl(${hue_base}, 15%, 92%)"
            col_text="hsl(${hue_base}, 24%, 13%)"
            col_muted="hsl(${hue_base}, 12%, 40%)"
            col_accent="hsl(${hue_accent}, 48%, 31%)"
            col_accent_soft="hsla(${hue_accent}, 48%, 31%, 0.11)"
            col_border="hsl(${hue_base}, 14%, 84%)"
            ;;
        1) # Cool architectural stone
            col_bg="hsl(${hue_base}, 14%, 95%)"
            col_surface="#ffffff"
            col_surface_alt="hsl(${hue_base}, 16%, 90%)"
            col_text="hsl(${hue_base}, 28%, 12%)"
            col_muted="hsl(${hue_base}, 14%, 38%)"
            col_accent="hsl(${hue_accent}, 55%, 34%)"
            col_accent_soft="hsla(${hue_accent}, 55%, 34%, 0.10)"
            col_border="hsl(${hue_base}, 15%, 83%)"
            ;;
        2) # Deep Nordic slate (dark editorial theme)
            col_bg="hsl(${hue_base}, 22%, 11%)"
            col_surface="hsl(${hue_base}, 20%, 15%)"
            col_surface_alt="hsl(${hue_base}, 18%, 19%)"
            col_text="hsl(${hue_base}, 15%, 93%)"
            col_muted="hsl(${hue_base}, 10%, 68%)"
            col_accent="hsl(${hue_accent}, 68%, 62%)"
            col_accent_soft="hsla(${hue_accent}, 68%, 62%, 0.15)"
            col_border="hsl(${hue_base}, 16%, 26%)"
            ;;
        *) # High-contrast gallery white
            col_bg="#fafaf9"
            col_surface="#ffffff"
            col_surface_alt="hsl(${hue_secondary}, 22%, 94%)"
            col_text="#18181b"
            col_muted="#52525b"
            col_accent="hsl(${hue_accent}, 52%, 33%)"
            col_accent_soft="hsla(${hue_accent}, 52%, 33%, 0.10)"
            col_border="#e4e4e7"
            ;;
    esac

    # 2. Типографика, пропорции, радиусы и стилистика оформления
    local font_choice font_heading font_body
    font_choice="$(rand_range 0 3)"
    case "${font_choice}" in
        0)
            font_heading='ui-serif, Georgia, Cambria, "Times New Roman", serif'
            font_body='system-ui, -apple-system, "Segoe UI", Roboto, sans-serif'
            ;;
        1)
            font_heading='system-ui, -apple-system, "Segoe UI", Roboto, sans-serif'
            font_body='system-ui, -apple-system, "Segoe UI", Roboto, sans-serif'
            ;;
        2)
            font_heading='"Trebuchet MS", "Segoe UI", system-ui, sans-serif'
            font_body='ui-serif, Georgia, "Times New Roman", serif'
            ;;
        *)
            font_heading='system-ui, -apple-system, "Segoe UI", sans-serif'
            font_body='"Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif'
            ;;
    esac

    local container_w radius_px card_style hero_layout header_layout deco_type
    container_w="$(rand_range 1040 1260)"
    local -a radii=(0 3 6 10 16)
    radius_px="${radii[$(rand_range 0 4)]}"
    card_style="$(rand_range 0 3)"
    hero_layout="$(rand_range 0 2)"
    header_layout="$(rand_range 0 2)"
    deco_type="$(rand_range 0 3)"

    # 3. Комбинаторный генератор предметной области и осмысленного контента
    local -a brand_p1=("Vespera" "Krono" "Aether" "Solvik" "Lumen" "Boreal" "Tecton" "Orbis" "Halcyon" "Meridian" "Cairn" "Alba" "Norden" "Strata" "Kestrel" "Veritas")
    local -a brand_p2=("Spatial" "Form" "Civic" "Acoustic" "Material" "Urban" "Ecological" "Heritage" "Structural" "Systems" "Horizon" "Atelier" "Grid" "Field" "Timber" "Metric")
    local -a brand_p3=("Group" "Studio" "Practice" "Lab" "Associates" "Collective" "Works" "Institute" "Partners" "Bureau")

    local b1="${brand_p1[$(rand_range 0 $((${#brand_p1[@]} - 1)))]}"
    local b2="${brand_p2[$(rand_range 0 $((${#brand_p2[@]} - 1)))]}"
    local b3="${brand_p3[$(rand_range 0 $((${#brand_p3[@]} - 1)))]}"
    local brand_name="${b1} ${b2} ${b3}"
    local brand_initials="${b1:0:1}${b2:0:1}"
    local brand_slug
    brand_slug="$(printf '%s%s' "${b1,,}" "${b2,,}")"

    local domain_idx
    domain_idx="$(rand_range 0 4)"
    local site_tagline hero_title hero_lead mission_title mission_body
    local -a svc_titles=() svc_bodies=()
    local -a proj_titles=() proj_meta=() proj_bodies=()
    local -a step_titles=() step_bodies=()
    local -a faq_q=() faq_a=()

    case "${domain_idx}" in
        0) # Sustainable Architecture & Adaptive Reuse
            site_tagline="Contemporary Architecture, Mass-Timber Engineering & Adaptive Reuse"
            hero_title="Tactile Minimalism and Climate-Resilient Civic Environments"
            hero_lead="${brand_name} is an independent architectural and structural engineering practice focused on low-carbon timber construction, daylight optimization, and adaptive heritage reuse."
            mission_title="Environmental Lifecycle Approach"
            mission_body="Every commission begins with micro-climate modeling, embodied carbon budgeting, and regionally sourced structural timber, natural stone, and lime plaster."
            svc_titles=("Civic & Cultural Architecture" "Adaptive Heritage Reuse" "Passive-House Masterplanning" "Structural Timber Consulting")
            svc_bodies=(
                "Full-cycle architectural design from feasibility studies to construction administration for libraries, pavilions, and public workspaces."
                "Structural retrofitting of post-industrial brick and masonry landmarks into energy-positive cultural and educational hubs."
                "Transit-oriented neighborhood frameworks integrating geothermal storage, rainwater retention, and pedestrian greenways."
                "Cross-laminated timber span optimization, acoustic isolation detailing, and prefabricated modular assembly."
            )
            proj_titles=("Fjord Acoustic Hall" "Kallio Foundry Archive" "Linden Courtyard Housing" "Vltava Timber Footbridge")
            proj_meta=("Oslo — 2024" "Helsinki — 2025" "Copenhagen — 2025" "Prague — 2026")
            proj_bodies=(
                "Cantilevered spruce-timber chamber engineered for natural reverberation and passive coastal ventilation."
                "Transformation of a 1928 maritime workshop into a daylight-lit municipal archive and public reading room."
                "Forty-two modular cross-laminated timber residences organized around a shared geothermal winter garden."
                "Lightweight pedestrian and cycle span fabricated from locally harvested glulam beams with weathering steel joints."
            )
            step_titles=("Site & Micro-Climate Audit" "Parametric Massing & Daylight" "Material & Carbon Ledger" "Prefabricated Assembly")
            step_bodies=(
                "Topographic laser scanning, wind-rose simulation, and soil thermal conductivity testing prior to concept sketches."
                "Iterative solar-gain balancing to minimize summer cooling loads while maximizing winter passive heating."
                "Component-level lifecycle assessment verifying net-negative embodied carbon across structural assemblies."
                "Off-site CNC timber milling for quiet, rapid on-site installation with minimal neighborhood disruption."
            )
            faq_q=("How do you evaluate embodied carbon in renovation projects?" "Do you collaborate with municipal planning boards?" "What scale of commissions does the practice undertake?")
            faq_a=(
                "We perform a full cradle-to-site structural audit comparing foundation retention against new-build alternatives before finalizing schematics."
                "Yes, our urbanism team regularly prepares public-realm impact studies, daylight envelopes, and accessibility briefs for civic review."
                "Our portfolio spans bespoke cultural pavilions from 400 square meters up to multi-hectare mixed-use district masterplans."
            )
            ;;
        1) # Acoustic Engineering & Spatial Sound Design
            site_tagline="Architectural Acoustics, Electro-Acoustic Modeling & Quiet Urbanism"
            hero_title="Precision Soundscapes for Cultural and Civic Spaces"
            hero_lead="${brand_name} designs acoustic geometries, vibration-isolated structures, and calm interior environments for concert halls, museums, and modern workspaces."
            mission_title="Physics-Driven Spatial Clarity"
            mission_body="By pairing ray-tracing acoustic simulation with custom micro-perforated timber and mineral wool diffusers, we shape speech intelligibility and musical warmth."
            svc_titles=("Auditorium & Hall Acoustics" "Structural Vibration Isolation" "Workplace Soundscaping" "Environmental Noise Mapping")
            svc_bodies=(
                "3D impulse-response modeling, variable reverberation canopies, and custom reflector geometry for performance venues."
                "Floating slab engineering and elastomeric bearing specification to isolate studios from rail and street vibration."
                "Acoustic zoning, speech-privacy baffling, and reverberation control for open research laboratories and libraries."
                "Outdoor facade attenuation studies and urban sound-barrier design compliant with strict municipal decibel thresholds."
            )
            proj_titles=("Malmo Chamber Auditorium" "Bergen Maritime Museum" "Aarhus Research Atrium" "Zurich Broadcast Wing")
            proj_meta=("Malmo — 2024" "Bergen — 2025" "Aarhus — 2025" "Zurich — 2026")
            proj_bodies=(
                "Variable-volume birch acoustic panels tuned to switch seamlessly between spoken-word symposia and chamber ensembles."
                "Floating glass-and-timber exhibition galleries decoupled from adjacent harbor freight rail vibrations."
                "Suspended felt baffles and micro-slotted ash ceilings reducing ambient reverberation time to 0.45 seconds."
                "Box-in-box recording suites achieving NC-15 background noise ratings within a dense city-center building."
            )
            step_titles=("Impulse & Noise Baseline" "3D Ray-Tracing Simulation" "Prototype Panel Testing" "Commissioning & Tuning")
            step_bodies=(
                "On-site omnidirectional source measurements capturing existing reverberation decay and structural flanking paths."
                "Frequency-band wave modeling from 63 Hz to 8 kHz to eliminate flutter echoes and focal hot spots."
                "Laboratory impedance-tube verification of custom perforated wood and recycled textile absorbers."
                "Post-construction acoustic calibration with calibrated condenser arrays and final spatial tuning."
            )
            faq_q=("When should acoustic consultants join a building project?" "Can historic interiors be treated without visual alteration?" "How do you address low-frequency mechanical noise?")
            faq_a=(
                "Engaging during early massing allows room proportions to prevent standing waves naturally, reducing the need for heavy corrective absorbers."
                "We utilize micro-perforated lime plasters and concealed bass traps behind existing historic paneling to preserve visual authenticity."
                "Our mechanical engineers specify low-velocity ductwork, acoustic plenums, and spring-isolated plant rooms from day one."
            )
            ;;
        2) # Industrial Design & Sustainable Materials Lab
            site_tagline="Circular Industrial Design, Bio-Composites & Tactile Hardware"
            hero_title="Enduring Objects Engineered for Repairability and Circularity"
            hero_lead="${brand_name} develops modular furniture, architectural hardware, and bio-based material systems built for multi-decade service life and clean disassembly."
            mission_title="Mono-Material Engineering"
            mission_body="We eliminate permanent adhesives and mixed-polymer laminates in favor of mechanical fasteners, anodized aluminum, and regenerative mycelium or flax composites."
            svc_titles=("Circular Product Architecture" "Bio-Composite Formulation" "Architectural Hardware Systems" "Design for Disassembly Audits")
            svc_bodies=(
                "End-to-end industrial design of modular seating, lighting fixtures, and workspace tools with replaceable wear components."
                "Testing and tooling of compressed hemp-fiber, cork, and mineral-bound surface panels for interior fit-outs."
                "Precision-milled brass and stainless-steel door furniture, hinges, and modular shelving connectors."
                "Component teardown analysis and digital material-passport documentation for European circular procurement."
            )
            proj_titles=("Kvadrat Modular Task Lamp" "Viken Recycled Aluminium Bench" "Talinn Flax-Core Partition" "Ghent Repairable Transit Seat")
            proj_meta=("Copenhagen — 2024" "Gothenburg — 2025" "Tallinn — 2025" "Ghent — 2026")
            proj_bodies=(
                "Tool-free LED luminaire engineered with a replaceable driver cartridge and spun post-consumer aluminum shade."
                "Public seating system cast from 94% remelted marine alloy with replaceable ash timber slats."
                "Lightweight acoustic room divider pressed from regional flax fibers and natural starch binders."
                "High-durability commuter seating allowing cushion and armrest replacement in under ninety seconds."
            )
            step_titles=("Lifecycle & Use-Case Study" "Mechanical Prototyping" "Accelerated Wear Testing" "Tooling & Material Passport")
            step_bodies=(
                "Field observation of maintenance workflows and failure points across high-traffic public installations."
                "CNC aluminum and 3D-printed functional assemblies tested for ergonomics, tolerances, and repair speed."
                "100,000-cycle mechanical load and surface abrasion verification in our physical testing workshop."
                "Full bill-of-materials registry specifying alloy grades, fastener standards, and end-of-life recovery streams."
            )
            faq_q=("Do you support small-batch architectural production?" "How are bio-composites tested for fire and wear standards?" "Can existing product lines be redesigned for circularity?")
            faq_a=(
                "Yes, we maintain relationships with regional European foundries and CNC workshops capable of runs from 50 to 10,000 units."
                "All surface panels undergo accredited EN 13501 fire-reaction and Taber abrasion testing prior to commercial specification."
                "We frequently re-engineer legacy housings to replace glued joints with standardized Torx fasteners and modular sub-assemblies."
            )
            ;;
        3) # Landscape Ecology & Urban Hydrology
            site_tagline="Landscape Ecology, Sponge-City Hydrology & Botanical Restoration"
            hero_title="Restoring Urban Watersheds and Resilient Public Landscapes"
            hero_lead="${brand_name} plans bio-diverse parklands, stormwater bioswales, and coastal wetland buffers that cool dense cities and protect infrastructure."
            mission_title="Living Hydrological Infrastructure"
            mission_body="We replace impermeable concrete drainage with layered soil bio-retention, native perennial meadows, and seasonal floodable plazas."
            svc_titles=("Sponge-City Stormwater Design" "Coastal & Riparian Restoration" "Urban Heat-Island Mitigation" "Native Seed & Soil Engineering")
            svc_bodies=(
                "Detention basins, permeable stone paving, and vegetated bioswales engineered to capture 1-in-100-year cloudburst events."
                "Salt-tolerant marshland terracing and soft-edge riverbanks that stabilize shorelines while expanding bird habitats."
                "Multi-canopy street tree corridors and reflective mineral surfaces lowering peak summer temperatures by up to 4 degrees."
                "Site-specific mycorrhizal soil blending and regional wildflower meadow establishment for low-irrigation upkeep."
            )
            proj_titles=("Rotterdam Tidal Canal Park" "Uppsala Cloudburst Meadow" "Gdansk Dune Promenade" "Ljubljana Riverfront Arboretum")
            proj_meta=("Rotterdam — 2024" "Uppsala — 2025" "Gdansk — 2025" "Ljubljana — 2026")
            proj_bodies=(
                "Stepped estuarine boardwalk and reed-bed filtration gardens absorbing tidal surges along a former dockyard."
                "Six-hectare sunken botanical park storing 18,000 cubic meters of rainwater while serving as a neighborhood commons."
                "Elevated larch walkways protecting fragile Baltic coastal dunes and native marram grass ecosystems."
                "Continuous riparian forest corridor linking seven urban districts with shaded cycling paths and pollinator habitats."
            )
            step_titles=("Watershed & Soil Survey" "Hydrological Runoff Modeling" "Botanical Palette Selection" "Seasonal Stewardship Plan")
            step_bodies=(
                "Percolation bore-hole testing, groundwater mapping, and existing biodiversity inventory across the site."
                "Dynamic rainfall-runoff simulation sizing retention swales and underground cisterns for extreme weather."
                "Selection of drought-hardy, non-invasive native perennials, sedges, and deep-rooting canopy trees."
                "Three-year ecological establishment protocol guiding municipal gardeners through seasonal pruning and monitoring."
            )
            faq_q=("How quickly do constructed bioswales reach full filtration capacity?" "Are sponge-city parks safe during heavy storm events?" "How do you minimize long-term irrigation costs?")
            faq_a=(
                "Engineered sandy-loam filter media operates from day one, while root-zone microbial filtration matures over two growing seasons."
                "All floodable basins feature gentle 1:6 graded slopes, clear high-water signage, and dry upper promenades for safe public access."
                "By matching deep-rooted native species to local rainfall patterns, established landscapes require zero supplemental watering."
            )
            ;;
        *) # Museum Conservation, Archival Lighting & Exhibition Design
            site_tagline="Museum Exhibition Design, Archival Conservation & Daylight Control"
            hero_title="Preserving Cultural Artifacts Through Precision Light and Climate"
            hero_lead="${brand_name} creates micro-climate display vitrines, low-UV museum lighting systems, and clear spatial narratives for galleries and archives."
            mission_title="Conservation-First Exhibition Craft"
            mission_body="Every gallery environment balances visitor visual comfort with strict lux-hour budgets, passive humidity buffering, and non-offgassing materials."
            svc_titles=("Exhibition Spatial Architecture" "Archival Lighting & Lux Control" "Micro-Climate Vitrine Engineering" "Wayfinding & Graphic Systems")
            svc_bodies=(
                "Modular gallery walls, intuitive visitor flow planning, and tactile exhibition plinths built from archival-grade boards."
                "High-CRI tunable LED luminaires and automated skylight louvers protecting sensitive textiles and works on paper."
                "Airtight low-iron glass display cases with concealed silica-gel cassettes maintaining 50% relative humidity."
                "Bilingual typographic hierarchy, tactile bronze maps, and high-contrast signage designed for universal accessibility."
            )
            proj_titles=("Antwerp Print Cabinet" "Tartu Ethnographic Gallery" "Basel Horology Pavilion" "Trondheim Cathedral Treasury")
            proj_meta=("Antwerp — 2024" "Tartu — 2025" "Basel — 2025" "Trondheim — 2026")
            proj_bodies=(
                "North-lit study room and automated shutter system limiting cumulative annual exposure on 16th-century engravings."
                "Reconfigurable ash-and-linen gallery system hosting rotating textile and ceramic collections without construction waste."
                "Anti-reflective fiber-optic lit vitrines showcasing intricate mechanical timepieces at 50 lux with zero heat gain."
                "Passive humidity-stabilized stone vault and bronze lectern system for medieval manuscripts and liturgical metalwork."
            )
            step_titles=("Curatorial & Conservation Brief" "Lux-Hour & Climate Modeling" "Full-Scale Mockup Review" "Installation & Calibration")
            step_bodies=(
                "Cataloging object sensitivity classes, sightline requirements, and curator narrative sequences."
                "Photometric ray-tracing and air-exchange calculations ensuring zero UV exposure and stable dew points."
                "Physical 1:1 lighting and material sample testing with conservators prior to workshop fabrication."
                "White-glove installation, spectrometer color-rendering verification, and wireless data-logger handover."
            )
            faq_q=("What materials are approved for sealed archival vitrines?" "How do you combine natural daylight with sensitive artifacts?" "Can exhibition walls be reused across multiple shows?")
            faq_a=(
                "We use powder-coated aluminum, low-iron laminated glass, inert silicone gaskets, and Oddy-tested archival textiles."
                "Motorized external louvers linked to roof photosensors modulate incoming daylight while keeping gallery illumination within 50–150 lux."
                "Our bolted aluminum-frame wall modules are engineered for ten or more reconfiguration cycles with minimal surface refinishing."
            )
            ;;
    esac

    # 4. Города и контактные данные на базе ROOT_DOMAIN
    local -a cities=("Stockholm" "Copenhagen" "Oslo" "Helsinki" "Zurich" "Vienna" "Amsterdam" "Prague")
    local -a streets=("Skeppsbron 14" "Bredgade 42" "Karl Johans gate 19" "Esplanadi 31" "Limmatquai 88" "Ringstrasse 12" "Herengracht 210" "Masarykovo nabrezi 26")
    local loc_idx
    loc_idx="$(rand_range 0 $((${#cities[@]} - 1)))"
    local office_city="${cities[${loc_idx}]}"
    local office_street="${streets[${loc_idx}]}"
    local contact_email="info@${ROOT_DOMAIN}"
    local press_email="archive@${ROOT_DOMAIN}"

    # 5. Генерация уникального геометрического favicon.svg
    local svg_shape
    svg_shape="$(rand_range 0 3)"
    local svg_inner=""
    case "${svg_shape}" in
        0)
            svg_inner="<rect x=\"4\" y=\"4\" width=\"56\" height=\"56\" rx=\"${radius_px}\" fill=\"${col_accent}\"/><text x=\"32\" y=\"40\" text-anchor=\"middle\" font-family=\"sans-serif\" font-size=\"24\" font-weight=\"700\" fill=\"#ffffff\">${brand_initials}</text>"
            ;;
        1)
            svg_inner="<circle cx=\"32\" cy=\"32\" r=\"28\" fill=\"${col_accent}\"/><circle cx=\"32\" cy=\"32\" r=\"21\" fill=\"none\" stroke=\"#ffffff\" stroke-width=\"2\"/><text x=\"32\" y=\"39\" text-anchor=\"middle\" font-family=\"serif\" font-size=\"22\" font-weight=\"700\" fill=\"#ffffff\">${brand_initials}</text>"
            ;;
        2)
            svg_inner="<polygon points=\"32,3 59,18 59,46 32,61 5,46 5,18\" fill=\"${col_accent}\"/><text x=\"32\" y=\"39\" text-anchor=\"middle\" font-family=\"sans-serif\" font-size=\"21\" font-weight=\"700\" fill=\"#ffffff\">${brand_initials}</text>"
            ;;
        *)
            svg_inner="<rect x=\"4\" y=\"4\" width=\"56\" height=\"56\" rx=\"${radius_px}\" fill=\"${col_surface}\" stroke=\"${col_accent}\" stroke-width=\"4\"/><rect x=\"12\" y=\"12\" width=\"16\" height=\"16\" fill=\"${col_accent}\"/><text x=\"41\" y=\"46\" text-anchor=\"middle\" font-family=\"sans-serif\" font-size=\"20\" font-weight=\"700\" fill=\"${col_text}\">${brand_initials}</text>"
            ;;
    esac

    cat > "${stage_dir}/favicon.svg" <<EOF
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64">
  ${svg_inner}
</svg>
EOF

    # 6. Генерация вариативного CSS (assets/style.css)
    local card_css=""
    case "${card_style}" in
        0) card_css="background: var(--surface); border: 1px solid var(--border); border-top: 3px solid var(--accent);" ;;
        1) card_css="background: var(--surface); border: 1px solid var(--border); border-left: 4px solid var(--accent);" ;;
        2) card_css="background: var(--surface-alt); border: 1px solid transparent;" ;;
        *) card_css="background: var(--surface); border: 1px solid var(--border); box-shadow: 0 6px 22px rgba(0, 0, 0, 0.04);" ;;
    esac

    local deco_css=""
    case "${deco_type}" in
        0) deco_css="background-image: radial-gradient(var(--accent) 1px, transparent 1px); background-size: 18px 18px;" ;;
        1) deco_css="background-image: linear-gradient(to right, var(--border) 1px, transparent 1px), linear-gradient(to bottom, var(--border) 1px, transparent 1px); background-size: 28px 28px;" ;;
        2) deco_css="background: linear-gradient(135deg, var(--accent-soft) 0%, var(--surface-alt) 100%);" ;;
        *) deco_css="background: repeating-linear-gradient(-45deg, var(--surface), var(--surface) 12px, var(--surface-alt) 12px, var(--surface-alt) 24px);" ;;
    esac

    local hero_grid_css=""
    case "${hero_layout}" in
        0) hero_grid_css="grid-template-columns: 1.3fr 0.7fr;" ;;
        1) hero_grid_css="grid-template-columns: 0.75fr 1.25fr;" ;;
        *) hero_grid_css="grid-template-columns: 1fr;" ;;
    esac

    local header_css=""
    case "${header_layout}" in
        0) header_css="display: flex; justify-content: space-between; align-items: center; gap: 1.5rem;" ;;
        1) header_css="display: flex; flex-direction: column; align-items: center; text-align: center; gap: 0.9rem;" ;;
        *) header_css="display: flex; justify-content: space-between; align-items: center; border-left: 4px solid var(--accent); padding-left: 1rem;" ;;
    esac

    local grid_cols_svc grid_cols_proj
    grid_cols_svc="$(rand_range 2 4)"
    grid_cols_proj="$(rand_range 2 3)"

    cat > "${stage_dir}/assets/style.css" <<EOF
:root {
  --bg: ${col_bg};
  --surface: ${col_surface};
  --surface-alt: ${col_surface_alt};
  --text: ${col_text};
  --muted: ${col_muted};
  --accent: ${col_accent};
  --accent-soft: ${col_accent_soft};
  --border: ${col_border};
  --radius: ${radius_px}px;
  --container: ${container_w}px;
  --font-head: ${font_heading};
  --font-body: ${font_body};
}

* { box-sizing: border-box; margin: 0; padding: 0; }

html { scroll-behavior: smooth; }

body {
  background-color: var(--bg);
  color: var(--text);
  font-family: var(--font-body);
  font-size: 16px;
  line-height: 1.65;
  -webkit-font-smoothing: antialiased;
}

.wrap {
  max-width: var(--container);
  margin: 0 auto;
  padding: 0 1.75rem;
}

.site-header {
  background: var(--surface);
  border-bottom: 1px solid var(--border);
  padding: 1.25rem 0;
}

.header-inner {
  ${header_css}
}

.brand-mark {
  display: inline-flex;
  align-items: center;
  gap: 0.75rem;
  text-decoration: none;
  color: var(--text);
  font-family: var(--font-head);
  font-weight: 700;
  font-size: 1.15rem;
  letter-spacing: 0.04em;
}

.brand-badge {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 2.1rem;
  height: 2.1rem;
  background: var(--accent);
  color: #ffffff;
  border-radius: var(--radius);
  font-size: 0.85rem;
  font-weight: 700;
}

.nav-links {
  display: flex;
  flex-wrap: wrap;
  gap: 1.5rem;
}

.nav-links a {
  color: var(--muted);
  text-decoration: none;
  font-size: 0.94rem;
  font-weight: 500;
  transition: color 0.18s ease;
}

.nav-links a:hover {
  color: var(--accent);
}

.hero-block {
  padding: 4.25rem 0 3.25rem;
  border-bottom: 1px solid var(--border);
}

.hero-grid {
  display: grid;
  ${hero_grid_css}
  gap: 2.5rem;
  align-items: stretch;
}

.eyebrow {
  display: inline-block;
  font-size: 0.8rem;
  font-weight: 600;
  letter-spacing: 0.1em;
  text-transform: uppercase;
  color: var(--accent);
  background: var(--accent-soft);
  padding: 0.28rem 0.65rem;
  border-radius: var(--radius);
  margin-bottom: 1rem;
}

.hero-title {
  font-family: var(--font-head);
  font-size: clamp(1.95rem, 3.6vw, 2.95rem);
  line-height: 1.16;
  font-weight: 700;
  margin-bottom: 1.15rem;
}

.hero-lead {
  color: var(--muted);
  font-size: 1.08rem;
  max-width: 64ch;
}

.hero-aside {
  ${card_css}
  border-radius: var(--radius);
  padding: 1.75rem;
  display: flex;
  flex-direction: column;
  justify-content: space-between;
  gap: 1.25rem;
}

.deco-strip {
  height: 64px;
  border-radius: var(--radius);
  border: 1px solid var(--border);
  ${deco_css}
}

.content-section {
  padding: 3.5rem 0;
  border-bottom: 1px solid var(--border);
}

.section-head {
  display: flex;
  justify-content: space-between;
  align-items: baseline;
  flex-wrap: wrap;
  gap: 0.75rem;
  margin-bottom: 1.85rem;
}

.section-title {
  font-family: var(--font-head);
  font-size: 1.55rem;
  font-weight: 700;
}

.section-sub {
  color: var(--muted);
  font-size: 0.92rem;
}

.grid-svc {
  display: grid;
  grid-template-columns: repeat(${grid_cols_svc}, minmax(0, 1fr));
  gap: 1.4rem;
}

.grid-proj {
  display: grid;
  grid-template-columns: repeat(${grid_cols_proj}, minmax(0, 1fr));
  gap: 1.5rem;
}

.grid-2 {
  display: grid;
  grid-template-columns: repeat(2, minmax(0, 1fr));
  gap: 1.5rem;
}

.card {
  ${card_css}
  border-radius: var(--radius);
  padding: 1.55rem;
}

.card-kicker {
  font-size: 0.78rem;
  font-weight: 600;
  text-transform: uppercase;
  letter-spacing: 0.08em;
  color: var(--accent);
  margin-bottom: 0.45rem;
}

.card h3 {
  font-family: var(--font-head);
  font-size: 1.14rem;
  margin-bottom: 0.6rem;
}

.card p {
  color: var(--muted);
  font-size: 0.94rem;
}

.faq-list {
  display: grid;
  gap: 0.85rem;
}

.faq-item {
  ${card_css}
  border-radius: var(--radius);
  padding: 1.1rem 1.35rem;
}

.faq-item summary {
  cursor: pointer;
  font-weight: 600;
  font-family: var(--font-head);
  list-style: none;
}

.faq-item summary::-webkit-details-marker { display: none; }

.faq-item p {
  margin-top: 0.75rem;
  color: var(--muted);
  font-size: 0.94rem;
}

.btn-link {
  display: inline-block;
  margin-top: 1.25rem;
  padding: 0.65rem 1.25rem;
  background: var(--accent);
  color: #ffffff;
  text-decoration: none;
  border-radius: var(--radius);
  font-size: 0.9rem;
  font-weight: 600;
}

.site-footer {
  padding: 2.5rem 0;
  color: var(--muted);
  font-size: 0.88rem;
}

.footer-inner {
  display: flex;
  justify-content: space-between;
  flex-wrap: wrap;
  gap: 1rem;
}

@media (max-width: 960px) {
  .hero-grid, .grid-svc, .grid-proj { grid-template-columns: repeat(2, minmax(0, 1fr)); }
}

@media (max-width: 640px) {
  .hero-grid, .grid-svc, .grid-proj, .grid-2 { grid-template-columns: 1fr; }
  .header-inner { flex-direction: column; align-items: flex-start; }
}
EOF

    # 7. Минимальный прогрессивный JS (безопасный, без внешних запросов и eval)
    cat > "${stage_dir}/assets/app.js" <<'EOF'
document.addEventListener("DOMContentLoaded", function () {
  var items = document.querySelectorAll("details.faq-item");
  items.forEach(function (target) {
    target.addEventListener("toggle", function () {
      if (target.open) {
        items.forEach(function (other) {
          if (other !== target) {
            other.removeAttribute("open");
          }
        });
      }
    });
  });
});
EOF

    # 8. Алгоритмическая сборка вариативных секций и их перемешивание
    local esc_brand esc_tagline esc_hero_t esc_hero_l esc_mis_t esc_mis_b esc_city esc_street esc_email esc_press
    esc_brand="$(html_escape "${brand_name}")"
    esc_tagline="$(html_escape "${site_tagline}")"
    esc_hero_t="$(html_escape "${hero_title}")"
    esc_hero_l="$(html_escape "${hero_lead}")"
    esc_mis_t="$(html_escape "${mission_title}")"
    esc_mis_b="$(html_escape "${mission_body}")"
    esc_city="$(html_escape "${office_city}")"
    esc_street="$(html_escape "${office_street}")"
    esc_email="$(html_escape "${contact_email}")"
    esc_press="$(html_escape "${press_email}")"

    local sec_services=""
    sec_services+="<section id=\"services\" class=\"content-section\"><div class=\"wrap\">"
    sec_services+="<div class=\"section-head\"><h2 class=\"section-title\">Core Capabilities</h2><span class=\"section-sub\">Advisory &amp; Technical Disciplines</span></div>"
    sec_services+="<div class=\"grid-svc\">"
    local idx
    for idx in 0 1 2 3; do
        sec_services+="<article class=\"card\"><div class=\"card-kicker\">0$((idx + 1))</div><h3>$(html_escape "${svc_titles[${idx}]}")</h3><p>$(html_escape "${svc_bodies[${idx}]}")</p></article>"
    done
    sec_services+="</div></div></section>"

    local sec_projects=""
    sec_projects+="<section id=\"work\" class=\"content-section\"><div class=\"wrap\">"
    sec_projects+="<div class=\"section-head\"><h2 class=\"section-title\">Selected Commissions</h2><span class=\"section-sub\">Recent European Case Studies</span></div>"
    sec_projects+="<div class=\"grid-proj\">"
    local proj_limit
    proj_limit="$(rand_range 3 4)"
    for ((idx = 0; idx < proj_limit; idx++)); do
        sec_projects+="<article class=\"card\"><div class=\"card-kicker\">$(html_escape "${proj_meta[${idx}]}")</div><h3>$(html_escape "${proj_titles[${idx}]}")</h3><p>$(html_escape "${proj_bodies[${idx}]}")</p></article>"
    done
    sec_projects+="</div></div></section>"

    local sec_method=""
    sec_method+="<section id=\"methodology\" class=\"content-section\"><div class=\"wrap\">"
    sec_method+="<div class=\"section-head\"><h2 class=\"section-title\">Workflow &amp; Methodology</h2><span class=\"section-sub\">Four-Stage Delivery Framework</span></div>"
    sec_method+="<div class=\"grid-2\">"
    for idx in 0 1 2 3; do
        sec_method+="<article class=\"card\"><div class=\"card-kicker\">Phase 0$((idx + 1))</div><h3>$(html_escape "${step_titles[${idx}]}")</h3><p>$(html_escape "${step_bodies[${idx}]}")</p></article>"
    done
    sec_method+="</div></div></section>"

    local sec_faq=""
    sec_faq+="<section id=\"faq\" class=\"content-section\"><div class=\"wrap\">"
    sec_faq+="<div class=\"section-head\"><h2 class=\"section-title\">Technical &amp; Commissioning Notes</h2><span class=\"section-sub\">Frequently Asked Questions</span></div>"
    sec_faq+="<div class=\"faq-list\">"
    for idx in 0 1 2; do
        local open_attr=""
        [[ "${idx}" -eq 0 ]] && open_attr=" open"
        sec_faq+="<details class=\"faq-item\"${open_attr}><summary>$(html_escape "${faq_q[${idx}]}")</summary><p>$(html_escape "${faq_a[${idx}]}")</p></details>"
    done
    sec_faq+="</div></div></section>"

    local sec_contact=""
    sec_contact+="<section id=\"contact\" class=\"content-section\"><div class=\"wrap\">"
    sec_contact+="<div class=\"section-head\"><h2 class=\"section-title\">Office &amp; Inquiries</h2><span class=\"section-sub\">${esc_city} Practice</span></div>"
    sec_contact+="<div class=\"grid-2\">"
    sec_contact+="<div class=\"card\"><div class=\"card-kicker\">Studio Location</div><h3>${esc_city} Office</h3><p>${esc_street}, ${esc_city}<br>Monday – Friday, 09:00 – 18:00 CET</p></div>"
    sec_contact+="<div class=\"card\"><div class=\"card-kicker\">Direct Correspondence</div><h3>New Commissions &amp; Archive</h3><p>General: ${esc_email}<br>Research &amp; Press: ${esc_press}</p></div>"
    sec_contact+="</div></div></section>"

    # Перемешиваем 4 тематические секции и выбираем 3 или 4 из них + фиксируем секцию контактов
    local -a pool_sections=("${sec_services}" "${sec_projects}" "${sec_method}" "${sec_faq}")
    local -a pool_nav=("<a href=\"#services\">Capabilities</a>" "<a href=\"#work\">Commissions</a>" "<a href=\"#methodology\">Methodology</a>" "<a href=\"#faq\">Notes</a>")
    local keep_count
    keep_count="$(rand_range 3 4)"
    local shuffled_order
    shuffled_order="$(shuffle_indices 4)"

    local rendered_sections=""
    local rendered_nav=""
    local picked=0
    local s_idx
    for s_idx in ${shuffled_order}; do
        if [[ "${picked}" -lt "${keep_count}" ]]; then
            rendered_sections+="${pool_sections[${s_idx}]}"$'
'
            rendered_nav+="${pool_nav[${s_idx}]}"
            picked=$((picked + 1))
        fi
    done
    rendered_sections+="${sec_contact}"$'
'
    rendered_nav+="<a href=\"#contact\">Contact</a>"

    local hero_aside_html=""
    if [[ "${hero_layout}" -ne 2 ]]; then
        hero_aside_html="<aside class=\"hero-aside\"><div><div class=\"card-kicker\">Practice Standard</div><h3>${esc_mis_t}</h3><p>${esc_mis_b}</p></div><div class=\"deco-strip\" aria-hidden=\"true\"></div></aside>"
    fi

    cat > "${stage_dir}/index.html" <<EOF
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <meta name="description" content="${esc_brand} — ${esc_tagline}">
  <meta name="generator" content="procedural-static-${seed_hex:0:12}">
  <title>${esc_brand} — ${esc_tagline}</title>
  <link rel="icon" type="image/svg+xml" href="/favicon.svg">
  <link rel="stylesheet" href="/assets/style.css">
</head>
<body>
  <header class="site-header">
    <div class="wrap header-inner">
      <a href="/" class="brand-mark"><span class="brand-badge">${brand_initials}</span><span>${esc_brand}</span></a>
      <nav class="nav-links" aria-label="Primary Navigation">
        ${rendered_nav}
      </nav>
    </div>
  </header>

  <main>
    <section class="hero-block">
      <div class="wrap hero-grid">
        <div>
          <span class="eyebrow">${esc_tagline}</span>
          <h1 class="hero-title">${esc_hero_t}</h1>
          <p class="hero-lead">${esc_hero_l}</p>
        </div>
        ${hero_aside_html}
      </div>
    </section>

    ${rendered_sections}
  </main>

  <footer class="site-footer">
    <div class="wrap footer-inner">
      <span>&copy; 2026 ${esc_brand}. All rights reserved.</span>
      <span>${esc_city} &bull; ${brand_slug}</span>
    </div>
  </footer>
  <script src="/assets/app.js" defer></script>
</body>
</html>
EOF

    cat > "${stage_dir}/404.html" <<EOF
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>404 — Page Not Found | ${esc_brand}</title>
  <link rel="icon" type="image/svg+xml" href="/favicon.svg">
  <link rel="stylesheet" href="/assets/style.css">
</head>
<body>
  <header class="site-header">
    <div class="wrap header-inner">
      <a href="/" class="brand-mark"><span class="brand-badge">${brand_initials}</span><span>${esc_brand}</span></a>
      <nav class="nav-links"><a href="/">Overview</a><a href="/#contact">Contact</a></nav>
    </div>
  </header>
  <main>
    <section class="content-section">
      <div class="wrap">
        <div class="card">
          <div class="card-kicker">Error 404</div>
          <h3>Requested Archive Page Not Found</h3>
          <p>The document or project reference you followed is not available in the public index of ${esc_brand}.</p>
          <a href="/" class="btn-link">Return to Overview</a>
        </div>
      </div>
    </section>
  </main>
  <footer class="site-footer">
    <div class="wrap footer-inner"><span>&copy; 2026 ${esc_brand}.</span><span>${esc_city}</span></div>
  </footer>
</body>
</html>
EOF

    write_web_auth_caddy_snippet "${esc_brand}" "${brand_initials}" "${esc_city}" "${stage_dir}/.web-auth-snippet.tmp"
    sync_cover_site_domain_metadata "${stage_dir}"
}

write_web_auth_caddy_snippet() {
    local raw_brand="${1:-Client Portal}"
    local raw_initials="${2:-CP}"
    local raw_city="${3:-${ROOT_DOMAIN:-Portal}}"
    local out_file="${4:-${WEB_AUTH_SNIPPET_FILE}}"

    local bt='`' ob='{' cb='}'
    local safe_brand="${raw_brand//$'\r'/}"
    safe_brand="${safe_brand//$'\n'/ }"
    safe_brand="${safe_brand//"${bt}"/&#96;}"
    safe_brand="${safe_brand//"${ob}"/&#123;}"
    safe_brand="${safe_brand//"${cb}"/&#125;}"

    local safe_initials="${raw_initials//$'\r'/}"
    safe_initials="${safe_initials//$'\n'/ }"
    safe_initials="${safe_initials//"${bt}"/&#96;}"
    safe_initials="${safe_initials//"${ob}"/&#123;}"
    safe_initials="${safe_initials//"${cb}"/&#125;}"

    local safe_city="${raw_city//$'\r'/}"
    safe_city="${safe_city//$'\n'/ }"
    safe_city="${safe_city//"${bt}"/&#96;}"
    safe_city="${safe_city//"${ob}"/&#123;}"
    safe_city="${safe_city//"${cb}"/&#125;}"

    install -d -m 0755 "$(dirname "${out_file}")" 2>/dev/null || mkdir -p "$(dirname "${out_file}")"
    cat > "${out_file}" <<EOF_AUTH_SNIP
respond \`<!DOCTYPE html><html lang="en"><head><meta charset="UTF-8"><meta name="viewport" content="width=device-width, initial-scale=1.0"><title>Client Session Active | ${safe_brand}</title><link rel="icon" type="image/svg+xml" href="/favicon.svg"><link rel="stylesheet" href="/assets/style.css"></head><body><header class="site-header"><div class="wrap header-inner"><a href="/" class="brand-mark"><span class="brand-badge">${safe_initials}</span><span>${safe_brand}</span></a><nav class="nav-links"><a href="/">Overview</a><a href="/#contact">Contact</a></nav></div></header><main><section class="content-section"><div class="wrap"><div class="card"><div class="card-kicker">Client Portal</div><h3>Client Portal / Session Synchronized</h3><p>Network endpoint <strong>{remote_host}</strong> is verified for active workspace access (24h lease).</p><a href="/" class="btn-link">Return to Overview</a></div></div></section></main><footer class="site-footer"><div class="wrap footer-inner"><span>&copy; 2026 ${safe_brand}.</span><span>${safe_city}</span></div></footer></body></html>\` 200
EOF_AUTH_SNIP
    chmod 0644 "${out_file}" 2>/dev/null || true
}

ensure_web_auth_caddy_snippet() {
    local target_dir="${1:-${WEB_ROOT}}"
    local out_file="${2:-${WEB_AUTH_SNIPPET_FILE}}"

    if [[ -s "${out_file}" ]]; then
        return 0
    fi

    local brand="" initials="" city=""
    if [[ -s "${target_dir}/404.html" ]]; then
        initials="$(sed -nE 's#.*<span class="brand-badge">([^<]+)</span>.*#\1#p' "${target_dir}/404.html" | head -n1 || true)"
        brand="$(sed -nE 's#.*<span class="brand-badge">[^<]+</span><span>([^<]+)</span>.*#\1#p' "${target_dir}/404.html" | head -n1 || true)"
        city="$(sed -nE 's#.*<div class="wrap footer-inner"><span>[^<]+</span><span>([^<]+)</span>.*#\1#p' "${target_dir}/404.html" | head -n1 || true)"
    fi

    brand="${brand:-${ROOT_DOMAIN:-Client Portal}}"
    initials="${initials:-CP}"
    city="${city:-${ROOT_DOMAIN:-Portal}}"
    write_web_auth_caddy_snippet "${brand}" "${initials}" "${city}" "${out_file}"
}

generate_procedural_cover_site() {
    local target_dir="${1:-${WEB_ROOT}}"
    local force_regen="${2:-0}"

    if [[ "${force_regen}" != "1" && -s "${target_dir}/index.html" && -s "${target_dir}/assets/style.css" ]]; then
        ensure_web_auth_caddy_snippet "${target_dir}" "${WEB_AUTH_SNIPPET_FILE}"
        log_info_tr "installation.log" "M_0136" "${target_dir}"
        return 0
    fi

    log_info_tr "installation.log" "M_0137" "${target_dir}"
    local prev_hash=""
    if [[ -f "${target_dir}/index.html" ]]; then
        prev_hash="$(sha256sum "${target_dir}/index.html" | awk '{print $1}')"
    elif [[ -f "${STATE_DIR}/cover-site.sha256" ]]; then
        prev_hash="$(cat "${STATE_DIR}/cover-site.sha256" 2>/dev/null || true)"
    fi

    local stage_dir
    stage_dir="$(mktemp -d /tmp/cover-site-gen.XXXXXX)"
    chmod 0755 "${stage_dir}"

    local attempt=1
    local valid_ok=0
    while [[ "${attempt}" -le 5 ]]; do
        rm -rf "${stage_dir:?}/"*
        render_procedural_cover_attempt "${stage_dir}"
        local rc=0
        validate_generated_cover_site "${stage_dir}" "${prev_hash}" || rc=$?
        if [[ "${rc}" -eq 0 ]]; then
            valid_ok=1
            break
        fi
        attempt=$((attempt + 1))
    done

    if [[ "${valid_ok}" -ne 1 ]]; then
        rm -rf "${stage_dir}"
        log_error_tr "installation.log" "M_0138"
        return 1
    fi

    install -d -m 0755 -o root -g root "${target_dir}" "${target_dir}/assets"
    chmod 0755 "${stage_dir}" "${stage_dir}/assets"
    chmod 0644 "${stage_dir}/index.html" "${stage_dir}/404.html" "${stage_dir}/favicon.svg" \
               "${stage_dir}/robots.txt" "${stage_dir}/sitemap.xml" \
               "${stage_dir}/assets/style.css" "${stage_dir}/assets/app.js"
    chown -R root:root "${stage_dir}"

    if [[ -s "${stage_dir}/.web-auth-snippet.tmp" ]]; then
        install -d -m 0755 "$(dirname "${WEB_AUTH_SNIPPET_FILE}")" 2>/dev/null || mkdir -p "$(dirname "${WEB_AUTH_SNIPPET_FILE}")"
        mv -f "${stage_dir}/.web-auth-snippet.tmp" "${WEB_AUTH_SNIPPET_FILE}"
        chmod 0644 "${WEB_AUTH_SNIPPET_FILE}" 2>/dev/null || true
    fi
    cp -a "${stage_dir}/." "${target_dir}/"
    rm -rf "${stage_dir}"

    local final_hash
    final_hash="$(sha256sum "${target_dir}/index.html" | awk '{print $1}')"
    if [[ -d "${STATE_DIR}" ]]; then
        printf '%s
' "${final_hash}" > "${STATE_DIR}/cover-site.sha256"
        chmod 0600 "${STATE_DIR}/cover-site.sha256"
    fi
    log_info_tr "installation.log" "M_0139" "${final_hash:0:16}"
}
