-- Fuel stations from every state price feed, merged. id is "<state>:<feed id>".
-- Opening hours and amenities are not in any government feed; they come from
-- OpenStreetMap, matched to the nearest OSM fuel station each night.
CREATE TABLE IF NOT EXISTS fuel_stations (
  id          TEXT PRIMARY KEY,
  source      TEXT NOT NULL,
  state       TEXT NOT NULL,
  name        TEXT NOT NULL,
  brand       TEXT,
  address     TEXT,
  lat         REAL NOT NULL,
  lon         REAL NOT NULL,
  updated_at  INTEGER NOT NULL,
  osm_hours   TEXT,
  amenities   TEXT
);

CREATE INDEX IF NOT EXISTS idx_fuel_stations_bbox ON fuel_stations (lat, lon);

-- One row per station per fuel type. price is cents per litre.
CREATE TABLE IF NOT EXISTS fuel_prices (
  station_id  TEXT NOT NULL,
  fuel        TEXT NOT NULL,
  price       REAL NOT NULL,
  available   INTEGER NOT NULL DEFAULT 1,
  updated_at  INTEGER NOT NULL,
  seen_at     INTEGER NOT NULL,
  PRIMARY KEY (station_id, fuel)
);

CREATE INDEX IF NOT EXISTS idx_fuel_prices_fuel ON fuel_prices (fuel, price);
