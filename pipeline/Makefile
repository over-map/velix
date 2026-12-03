# Velix region pack. Run from the repo root: make -C pipeline pack [REGION=lombardy]
# Needs Docker (Colima or Docker Desktop locally; ubuntu-latest in CI).
REGION ?= lombardy
ROOT := $(abspath ..)
OUT := out/$(REGION)
TOOLS_IMAGE := velix-pipeline-tools
# Shared settings live in config/_base.yml (read with a regex: the host may not have PyYAML).
base = $(shell python3 -c "import re;print(re.search(r'\n$(1):\n(?:  .*\n)*?  $(2): (\S+)', open('config/_base.yml').read()).group(1))")
VALHALLA_IMAGE := $(call base,valhalla,image)
DOCKER_RUN := docker run --rm -e REGION=$(REGION) -e REGIONS -e SLICE_BATCH -v "$(ROOT):/work" -w /work/pipeline
TOOLS := $(DOCKER_RUN) $(TOOLS_IMAGE)
VALHALLA := $(DOCKER_RUN) $(VALHALLA_IMAGE)
PLANETILER_IMAGE := $(call base,basemap,image)
BASEMAP_ZOOM := $(call base,basemap,maxzoom)
REGION_BOUNDS = $(shell python3 stages/bounds.py $(OUT)/region.geojson)
# ghcr.io sometimes fails a runner's pull for minutes ("failed to resolve reference", 1–2 Dec 2026, planetiler and
# gdal): try a pull or image build up to 6 times, 30 s → 2.5 min apart (≈ 7.5 min), then fail.
retry = for i in 1 2 3 4 5 6; do $(1) && break; [ $$i = 6 ] && exit 1; echo "[docker] retry $$i: $(2)" >&2; sleep $$((i * 30)); done
pull = $(call retry,docker pull -q $(1) >/dev/null,$(1))

.PHONY: test pack tools slice extract elevation prepare tiles hazards routes basemap overlays package validate smoke clean

pack: extract elevation prepare tiles hazards routes basemap overlays package validate smoke

test: tools
	$(TOOLS) python -m unittest discover -s tests -v

tools:
	@$(call retry,docker build -q -t $(TOOLS_IMAGE) -f Dockerfile.tools .,$(TOOLS_IMAGE))

# Download Geofabrik leaves once and cut them for the run's regions (REGIONS="id …", default all): the Region pack
# workflow's slice jobs. extract then merges slices/<region>/*.osm.pbf instead of downloading. LEAVES="alsace lorraine"
slice: tools
	$(TOOLS) python stages/slice.py $(SLICE_FLAGS) $(LEAVES)

extract: tools
	$(TOOLS) bash stages/extract.sh

elevation: tools
	$(TOOLS) python stages/elevation.py

prepare: tools
	$(TOOLS) python stages/prepare_routing.py

tiles:
	@$(call pull,$(VALHALLA_IMAGE))
	$(VALHALLA) bash stages/tiles.sh

hazards: tools
	$(TOOLS) python stages/hazards.py

routes: tools
	$(TOOLS) python stages/routes.py

# OpenMapTiles basemap. Tiles are stored uncompressed: the pack's xz then compresses across tiles (151 MB instead of
# 203 MB with per-tile gzip, measured 16 Oct 2026); MapLibre reads uncompressed PMTiles tiles directly.
# Planetiler's temp files stay inside the container (it runs as root: the host couldn't delete them on Linux).
# Its other sources (water polygons, Natural Earth, lake centerlines) are fetched first by stages/planetiler_sources.py:
# from the cache, else their own servers, else Velix's mirror (Release `pipeline-sources`). Planetiler never downloads:
# with --download it asks each server for the file's size, and osmdata.openstreetmap.de down on 9–10 Nov 2026 failed
# every region.
basemap: tools
	$(TOOLS) python stages/planetiler_sources.py
	@$(call pull,$(PLANETILER_IMAGE))
	docker run --rm -v "$(ROOT)/pipeline/out:/out" -v "$(ROOT)/pipeline/cache:/cache" $(PLANETILER_IMAGE) \
	  --osm-path=/out/$(REGION)/map.osm.pbf --download-dir=/cache/planetiler \
	  --water_polygons_path=/cache/planetiler/water-polygons-split-3857.zip \
	  --natural_earth_path=/cache/planetiler/natural_earth_vector.sqlite.zip \
	  --lake_centerlines_path=/cache/planetiler/lake_centerline.shp.zip \
	  --tmpdir=/tmp/planetiler --bounds=$(REGION_BOUNDS) --maxzoom=$(BASEMAP_ZOOM) \
	  --tile-compression=none --output-layerstats --output=/out/$(REGION)/basemap.pmtiles --force
	$(TOOLS) python stages/basemap_meta.py

overlays: tools
	$(TOOLS) python stages/overlays.py

package: tools
	$(TOOLS) python stages/package.py

validate: tools
	$(TOOLS) python stages/validate.py

smoke: tools
	$(TOOLS) python stages/smoke_trips.py
	@$(call pull,$(VALHALLA_IMAGE))
	$(VALHALLA) bash stages/smoke_routes.sh
	$(TOOLS) python stages/smoke.py

clean:
	rm -rf $(OUT)
