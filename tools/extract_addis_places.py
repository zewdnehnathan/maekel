"""Extract research records; does not alter Maekel's production catalog.

Install requests, osmium and overturemaps in an isolated virtual environment.
Run with --source osm or --source overture, then --source summarize.
The bounding box is Maekel Ride's service area, not the administrative boundary.
"""
import argparse
import collections
import csv
import datetime
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'build' / 'ride-research'
BBOX = (38.62, 8.83, 39.0, 9.15)
KEYS = ('amenity', 'shop', 'tourism', 'leisure', 'office', 'healthcare',
        'historic', 'public_transport', 'railway', 'aeroway', 'place', 'building')


def save(name, data):
    (OUT / name).write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding='utf-8')


def inside(lon, lat):
    return BBOX[0] <= lon <= BBOX[2] and BBOX[1] <= lat <= BBOX[3]


def normalize_osm(elements):
    rows = []
    seen = set()
    for e in elements:
        tags = e.get('tags', {})
        name = tags.get('name') or tags.get('name:en') or tags.get('name:am')
        if not name:
            continue
        center = e.get('center', e)
        lon, lat = center.get('lon'), center.get('lat')
        if lon is None or lat is None or not inside(lon, lat):
            continue
        rid = f"{e['type']}/{e['id']}"
        if rid in seen:
            continue
        seen.add(rid)
        category = next((f'{k}:{tags[k]}' for k in KEYS if k in tags), None)
        if category is None and tags.get('highway') in ('bus_stop', 'services', 'rest_area'):
            category = 'highway:' + tags['highway']
        if category is None:
            continue
        rows.append({'id': rid, 'name': name, 'name_en': tags.get('name:en'),
                     'name_am': tags.get('name:am'), 'category': category,
                     'lat': lat, 'lon': lon, 'source': 'OpenStreetMap',
                     'coordinate_kind': e.get('coordinate_kind', 'object_center' if 'center' in e else 'node'),
                     'source_url': 'https://www.openstreetmap.org/' + rid,
                     'tags': tags})
    save('osm-places.json', rows)
    return rows


def osm():
    import urllib.request
    import urllib.parse
    query = '[out:json][timeout:90];nwr(8.83,38.62,9.15,39.00)[~"^name(:.*)?$"~"."];out center tags;'
    endpoints = ['https://overpass-api.de/api/interpreter',
                 'https://overpass.private.coffee/api/interpreter']
    for endpoint in endpoints:
        print('Requesting', endpoint, flush=True)
        try:
            request = urllib.request.Request(endpoint + '?' + urllib.parse.urlencode({'data': query}),
                         headers={'User-Agent': 'Maekel-Addis-Research/1.0'})
            with urllib.request.urlopen(request, timeout=110) as response:
                data = json.load(response)
            if data.get('remark'):
                raise ValueError(data['remark'])
            if not data.get('elements'):
                raise ValueError('Empty extract')
            save('osm-raw.json', data)
            save('osm-provenance.json', {'endpoint': endpoint, 'query': query,
                 'retrieved_utc': datetime.datetime.now(datetime.timezone.utc).isoformat(),
                 'database_timestamp': data.get('osm3s', {}).get('timestamp_osm_base'),
                 'license': 'ODbL-1.0', 'bbox_wsen': BBOX})
            print('OSM named destination records:', len(normalize_osm(data['elements'])), flush=True)
            return
        except Exception as exc:
            print(type(exc).__name__, str(exc)[:400], flush=True)
    raise RuntimeError('Overpass extraction failed; use --source pbf when download completes')


def pbf():
    import osmium
    elements = []
    class Handler(osmium.SimpleHandler):
        def node(self, obj):
            tags = dict(obj.tags)
            if not any(tags.get(k) for k in ('name', 'name:en', 'name:am')):
                return
            if obj.location.valid() and inside(obj.location.lon, obj.location.lat):
                elements.append({'type': 'node', 'id': obj.id, 'tags': tags,
                                 'lon': obj.location.lon, 'lat': obj.location.lat})

        def area(self, obj):
            from shapely import wkb
            tags = dict(obj.tags)
            if not any(tags.get(k) for k in ('name', 'name:en', 'name:am')):
                return
            try:
                geom = wkb.loads(osmium.geom.WKBFactory().create_multipolygon(obj), hex=True)
                pt = geom.representative_point()
                if inside(pt.x, pt.y):
                    elements.append({'type': 'way' if obj.from_way() else 'relation',
                                     'id': obj.orig_id(), 'tags': tags, 'lon': pt.x, 'lat': pt.y,
                                     'coordinate_kind': 'polygon_representative_point'})
            except RuntimeError:
                pass
    Handler().apply_file(str(OUT / 'ethiopia.osm.pbf'), locations=True)
    save('osm-raw.json', {'elements': elements})
    save('osm-provenance.json', {'source': 'https://download.geofabrik.de/africa/ethiopia-latest.osm.pbf',
         'retrieved_utc': datetime.datetime.now(datetime.timezone.utc).isoformat(),
         'license': 'ODbL-1.0', 'bbox_wsen': BBOX,
         'method': 'Named nodes and polygons; unclosed linear ways excluded'})
    print('OSM named destination records:', len(normalize_osm(elements)), flush=True)


def overture():
    subprocess.run([sys.executable, '-m', 'overturemaps', 'download',
                    '--bbox=' + ','.join(map(str, BBOX)), '--type=place',
                    '-f', 'geojson', '-o', str(OUT / 'overture-raw.geojson')], check=True)


def summarize():
    report = {'bbox_wsen': BBOX, 'scope': 'Maekel Ride service area, not administrative Addis boundary',
              'generated_utc': datetime.datetime.now(datetime.timezone.utc).isoformat(), 'sources': {}}
    rows = []
    if (OUT / 'osm-places.json').exists():
        rows += json.loads((OUT / 'osm-places.json').read_text(encoding='utf-8'))
    if (OUT / 'overture-raw.geojson').exists():
        data = json.loads((OUT / 'overture-raw.geojson').read_text(encoding='utf-8'))
        features = data['features']
        report['overture_raw_count'] = len(features)
        for f in features:
            p = f['properties']
            name = (p.get('names') or {}).get('primary')
            lon, lat = f['geometry']['coordinates'][:2]
            if not name or not inside(lon, lat):
                continue
            rows.append({'id': p.get('id') or f['id'], 'source': 'Overture', 'name': name, 'lat': lat, 'lon': lon,
                         'category': (p.get('taxonomy') or p.get('categories') or {}).get('primary', p.get('basic_category', 'unknown')),
                         'confidence': p.get('confidence'), 'operating_status': p.get('operating_status'),
                         'source_metadata': p.get('sources'), 'coordinate_kind': 'provider_point'})
        overture_rows = [r for r in rows if r['source'] == 'Overture']
        save('overture-places.json', overture_rows)
        # Compact, checked-in import format; source IDs are namespaced so they
        # cannot collide with the hand-curated Ride places.
        ride_rows = [{'id': 'ov-' + r['id'], 'name': r['name'],
                      'subcity': 'Addis Ababa', 'lat': r['lat'], 'lng': r['lon'],
                      'category': r['category'], 'confidence': r.get('confidence')}
                     for r in overture_rows if r.get('confidence', 0) >= .8]
        save('ride-destinations.json', ride_rows)
        report['overture_importable_confidence_0_8'] = len(ride_rows)
    if not rows:
        raise RuntimeError('No records extracted')
    for source in sorted({r['source'] for r in rows}):
        subset = [r for r in rows if r['source'] == source]
        report['sources'][source] = {'named_records': len(subset),
            'distinct_ids': len({r['id'] for r in subset}),
            'categories': dict(collections.Counter(r['category'] for r in subset).most_common()),
            'with_amharic_characters': sum(any('\u1200' <= c <= '\u137f' for c in r['name']) for r in subset)}
        if source == 'Overture':
            report['sources'][source]['confidence_at_least_0_8'] = sum((r.get('confidence') or 0) >= .8 for r in subset)
            report['sources'][source]['operating_status'] = dict(collections.Counter(str(r.get('operating_status')) for r in subset))
    report['combined_source_records_not_deduplicated'] = len(rows)
    save('counts.json', report)
    columns = ['source', 'id', 'name', 'name_en', 'name_am', 'category', 'lat', 'lon', 'coordinate_kind', 'confidence', 'operating_status', 'source_url']
    with (OUT / 'addis-places.csv').open('w', encoding='utf-8-sig', newline='') as handle:
        writer = csv.DictWriter(handle, fieldnames=columns, extrasaction='ignore')
        writer.writeheader()
        writer.writerows(rows)
    print(json.dumps(report, ensure_ascii=False, indent=2))


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--source', choices=['osm', 'pbf', 'overture', 'summarize'], required=True)
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    globals()[args.source]()
