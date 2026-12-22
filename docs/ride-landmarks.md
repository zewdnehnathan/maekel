# Ride destination landmarks

The Ride destination catalog includes a curated set of Addis Ababa landmarks,
neighborhoods, hotels, markets, and transport destinations. Coordinates for the
initial curated entries were looked up from OpenStreetMap's Nominatim service
on 2026-12-22.

OpenStreetMap data is © OpenStreetMap contributors and is available under the
[Open Database License (ODbL)](https://opendatacommons.org/licenses/odbl/).
The Ride map displays the required OpenStreetMap attribution.

The backend also imports 1,132 high-confidence named place records from the
Overture Maps Places dataset. The extract identified 6,837 named records in
Maekel Ride's service-area bounding box (west 38.62, south 8.83, east 39.00,
north 9.15); the 1,132-record production subset uses Overture confidence >=
0.8. This service area includes locations outside Addis Ababa's administrative
boundary, so the dataset is not an exact city-boundary extract. Overture place
records and their attributes can have errors or duplicate real-world places.
The imported data is available under the
[Community Data License Agreement – Permissive 2.0](https://cdla.dev/permissive-2-0/).
See [Overture Maps](https://overturemaps.org/) for source details.

This is a searchable place catalog, not a complete address database. Users can
still tap the map to select a pickup or drop-off point that is not in the list.
