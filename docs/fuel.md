# Cheapest fuel on the way

Tap the fuel pump. With a route on screen you get the servos along it, from
where you are to the end; with no route, the cheapest near you. Tap a servo
and it goes to Waze, Google Maps, or this app's own navigation, whichever you
picked.

## How a servo is ranked

Not by pump price. A servo 6 km off the motorway that is 4 c/L cheaper costs
more than it saves once you count the fuel and the minutes to get there. Each
one is scored on what the stop costs in total:

    fill (litres x price) + fuel burnt on the detour + detour time x $/hour

The detour is estimated rather than routed: twice the straight-line distance
off the route, times 1.4 for road circuity, at 40 km/h. That is good to a few
hundred metres for anything inside the max-detour filter, and it costs no
routing calls. A servo within 60 m of the line counts as on the road.

"Saves $X" is against the median pump price of everything that passed your
filters along this route, after the detour.

Defaults suit a 3.0 flat-six on premium: P98, a 50 L fill, 10.5 L/100 km,
3 km max detour, time not counted. All of it is in the fuel settings, saved on
the phone.

## Filters and preferences

| Filter | Where it comes from |
|---|---|
| Fuel type (91, E10, 95, 98, diesel, premium diesel, LPG, E85) | price feeds |
| Max detour (1 / 3 / 5 / 10 km) | ranking |
| Brand: only this one, or never this one | price feeds |
| Open now | OpenStreetMap `opening_hours` |
| Toilets, shop, food, car wash, air, ATM, EV | OpenStreetMap tags |
| Hide stale prices (72 h by default) | price feeds |
| Avoid tolls / motorways / ferries | `/v1/route?avoid=` |

**Open now and amenities are only as good as OpenStreetMap.** No government
feed says whether a servo is open or has a toilet. A servo with no hours in OSM
is never hidden by "open now"; it just shows no badge. Amenity filters do hide
servos with no OSM data, because "has toilets" can't be assumed. Improving the
OSM entry for a servo you use fixes it for the next nightly match.

Avoid preferences apply to every route the app builds, not just fuel. Mapbox
gets `exclude=toll,motorway,ferry`; Valhalla gets `use_tolls/use_highways/use_ferry = 0`.

## Hand-off to Waze and Google Maps

- **Waze** takes one destination and nothing else, so the servo becomes the
  destination. Set the real destination again from the servo.
- **Google Maps** keeps the trip: the real destination, with the servo as a
  waypoint. On Android with no destination, the `google.navigation:` intent
  is used instead, which also carries the avoid flags.
- **Radar** (in-app) re-routes the current trip through the servo with
  `/v1/route?via=`. The stop drops off once you are within 150 m of it.

All links are https universal links, so they open the app if it is installed
and the web page if not. No Info.plist or manifest changes.

## Data sources

All official government schemes. PetrolSpy has no public API, and scraping it
would break its terms, so it is not used.

| State | Feed | Key | Freshness | Calls |
|---|---|---|---|---|
| VIC | Service Victoria Fair Fuel Open Data API (Servo Saver) | Consumer id, free, apply | **24 h delayed by design** | 2 an hour (limit 10/min) |
| NSW + TAS | NSW FuelCheck v2, api.nsw.gov.au | Key + secret, free | Live | ~750/month (free plan 2,500) |
| QLD | Fuel Price Reporting data-consumer API | Subscriber token, free | Live | 3 an hour |
| WA | FuelWatch RSS | None | Today's fixed prices | 7 an hour |

Victoria is the one to know about: the government publishes retailer prices a
day late, on purpose. The app labels every price with its age and says so under
the list. For live Victorian prices there is no lawful public source today.

The Worker pulls every enabled feed hourly (cron `23 * * * *`) into D1, and
matches OpenStreetMap hours and amenities nightly. `/v1/health` lists each
fuel feed with its last success and count, the same as the hazard feeds.

### Getting the keys

1. **Victoria:** apply for the Servo Saver Public API on service.vic.gov.au
   (search "Servo Saver Public API"). You get a consumer id. Set it as the
   Worker secret `VIC_FUEL_CONSUMER_ID`.
2. **NSW (and Tasmania):** sign up at api.nsw.gov.au, create an app, subscribe
   it to the Fuel API. Set `NSW_FUEL_API_KEY` and `NSW_FUEL_API_SECRET`.
   This is a different product from the Live Traffic key already used for
   hazards.
3. **Queensland:** register as a data consumer on the Fuel Price Reporting
   site linked from data.qld.gov.au ("Fuel price reporting 2026"). Set
   `QLD_FUEL_TOKEN`.
4. **WA:** nothing to do. `WA_FUEL_REGIONS` adds country regions beyond Perth.

Each state switches on by itself once its secret is present. Then apply the
migration and kick the first poll:

    npx wrangler d1 migrations apply radar-au --remote
    curl -X POST -H "authorization: Bearer $APP_TOKEN" \
      "https://<worker>/v1/admin/fuel?amenities=1"

### Licence conditions

- Victoria: credit Service Victoria, don't imply endorsement, don't alter the
  data. The app shows the feed names under the list and shows prices as given.
- OpenStreetMap: ODbL, credited under the list.

## What has not been checked against a live feed

The four parsers are tested against the documented shapes, not live responses,
because no keys were available when this was written. When a key arrives,
watch `/v1/health` after the first poll. The likely spots to adjust:

- **QLD** field names (`S`, `N`, `Lat`, `Lng`) and fuel ids come from the
  scheme's API guide as used by other projects, not from the guide itself.
- **WA** FuelWatch could not be reached from the build environment. The RSS
  item shape is long-standing, but region ids beyond Perth are not verified.
- **NSW** v2 is assumed to return a `state` on each station and price.

## API

    POST /v1/fuel/route   { geometry (polyline6) | from + to, fuel, maxDetourKm,
                            fillLitres, litresPer100km, valuePerHour, withinKm,
                            brands, excludeBrands, openNow, amenities,
                            maxAgeHours, avoid, limit }
    GET  /v1/fuel/near    ?lat&lon&radiusKm&fuel&...same filters
    GET  /v1/fuel/brands
    GET  /v1/route        ...&avoid=tolls,motorways&via=lon,lat;lon,lat
    POST /v1/admin/fuel   [?amenities=1]
