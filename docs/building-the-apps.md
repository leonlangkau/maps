# Building the apps

The iPhone app is compiled and its engine tests run on a Mac in CI on every
push. The Android app has not been compiled yet: it was written in a Linux
container with no Android SDK, so its first build may turn up small things,
such as a missing import or an API that moved between library versions. Its
Kotlin engines have tests that run without a device.

Cameras, live hazards, reports and fuel prices need the backend. See
[cloudflare-setup.md](cloudflare-setup.md).

## Android

**Needs:** Android Studio, and a device or emulator on API 26+.

Open `android/` in Android Studio. The `:app` module only appears once an
Android SDK is visible — `settings.gradle.kts` skips it otherwise, so the core
tests can run on machines and CI boxes with no SDK.

Put your backend details in `android/local.properties`, which is gitignored:

    radarBaseUrl=https://radar-au.<your-subdomain>.workers.dev
    radarAppToken=<the APP_TOKEN you set in the Worker>

Then Run. Grant location "while using the app" when asked.

To run just the engine tests, from `android/`:

    gradle :core:test

That works with no SDK and no emulator, which is the point of keeping the engine
in a plain JVM module.

### Things to expect

- MapLibre's Android artifact is `org.maplibre.gl:android-sdk:11.5.1`. If the
  class names in `MapScreen.kt` do not resolve, the package moved between
  versions — check their release notes rather than guessing.
- `RadarApplication` must run `MapLibre.getInstance()` before any MapView is
  inflated. It does; if you restructure, keep that ordering.
- There is no launcher icon yet, so `@mipmap/ic_launcher` will fail to resolve
  until you add one via **File → New → Image Asset**.

## iOS — step by step

The iPhone app is SwiftUI on Apple Maps (MapKit): map, search, live traffic
and turn-by-turn directions are Apple's, and cameras, hazards, reports and
fuel prices come from the Radar AU Worker. It needs iOS 17 or later. Every push
to `ios/` is compiled on a Mac in GitHub Actions (`.github/workflows/ios.yml`),
which also runs the RadarKit tests and takes simulator screenshots of the main
screens.

**Needs:** a Mac, Xcode, an Apple ID, an iPhone on iOS 17 or later, and a cable
for the first connection.

### 1. Install the tools

- **Xcode**, from the Mac App Store. It is free and large (allow half an hour).
  Open it once, accept the licence, and let it install the iOS platform when it
  asks. Xcode 26 gives you real Liquid Glass; Xcode 15 or 16 builds the app
  and falls back to a frosted material.
- **Homebrew**, if you do not have it: the one-line installer at
  <https://brew.sh>.
- **XcodeGen**: `brew install xcodegen`. The Xcode project is generated from
  `project.yml` rather than checked in, because `.xcodeproj` files are
  merge-conflict machines.

### 2. Get the code

    git clone https://github.com/leonlangkau/maps.git
    cd maps

### 3. Run the engine tests first

    cd ios/RadarKit
    swift test

This runs the alert engine, the route tracker, the turn-by-turn guidance and
the fuel helpers without touching Xcode or a phone.

### 4. Tell it where the backend is (optional)

    cd ../App
    cp Local.xcconfig.example Local.xcconfig

Edit `Local.xcconfig` with your Worker URL and the `APP_TOKEN` you set in
Cloudflare. It is gitignored, and `Config.xcconfig` picks it up when it is
there. You can also skip this and type the address and token into the app
later: **Settings → Data → Radar AU server**.

Without a server the app still does a lot: the map, search, routes, live
traffic, spoken directions, the speedometer and the test camera all work.
Cameras, live hazards, reports and fuel prices wait for the server.

### 5. Generate and open the project

    xcodegen generate
    open RadarAU.xcodeproj

### 6. Sign it

Free Apple ID is enough for your own phone.

1. **Xcode → Settings → Accounts → +** and sign in with your Apple ID.
2. Select the **RadarAU** project in the sidebar, then the **RadarAU** target,
   then **Signing & Capabilities**.
3. Tick **Automatically manage signing** and choose your name under **Team**
   (it will say "Personal Team").
4. If Xcode complains the bundle identifier is taken, change it to something
   unique, such as `au.radar.app.yourname`, in the same pane.

A free Personal Team has two limits worth knowing: the app stops launching
after **seven days** and has to be re-run from Xcode, and you can have at most
three such apps installed. The paid Developer Program (US$99 a year) removes
both and unlocks TestFlight for handing it to friends.

### 7. Put the phone in Developer Mode

On the iPhone: **Settings → Privacy & Security → Developer Mode → on**, then
restart it when asked. Plug it into the Mac and tap **Trust** on the phone.

### 8. Run it

In Xcode's toolbar, click the device picker and choose your iPhone. Press
**⌘R**. The phone will refuse to open it once: **Settings → General → VPN &
Device Management → your Apple ID → Trust**. Then launch Radar AU and allow
location **While Using the App**. That is enough for warnings with the screen
off and under Waze: the app keeps a background location session while it runs,
shown by the blue location pill.

### 9. Try it without driving

**Settings → Try it out → Simulate a drive to the airport** drives a pretend
car from the middle of Melbourne to the airport along a real Apple Maps route,
with a camera, a police report and roadworks on the way. You get the spoken
directions, the warnings, the banner and the flash, all from the real code.
With a route on screen, the same button drives that route instead.

**Place a test camera 600 m ahead** does what it says, for a real drive.

The simulator can do the same from the command line: launch with `-demo` and
`-demoStage navigate|preview|fuel|search|settings` to open straight onto that
screen. CI uses this for its screenshots.

### Things to expect

- The location purpose strings in `project.yml` say plainly what location is
  for. Keep them that way; vague purpose strings get apps rejected.
- Background location and spoken warnings need the `location` and `audio`
  background modes, which are already in `project.yml`. Apple asks what they
  are for at review time; "warning drivers about hazards ahead while the screen
  is off" is a legitimate answer.
- CarPlay is not built, and cannot be until Apple grants the navigation
  entitlement. See below.

## Getting it onto other phones

**Android:** build a release APK and send it. Sideloading needs no Play account
and no review. For more than a couple of people, a Play Console account ($25
once) and an internal testing track is tidier.

**iOS:** TestFlight, which needs the $99/year Apple Developer account. Internal
testing is up to 100 devices and does not need App Review. This is where the
Waze layer's risk stays acceptable — TestFlight builds are not on the store.

## What is not built yet

- **CarPlay.** Not an oversight and not something that can simply be written:
  a CarPlay *navigation* app needs the `com.apple.developer.carplay-maps`
  entitlement, which Apple grants only on request. Until they grant it the app
  will not build against the CarPlay templates at all.
- **Android Auto.** Feasible — it needs a `CarAppService` and the Car App
  Library — but it is a large surface that cannot be verified without a device
  and the Desktop Head Unit, so it is deliberately left out rather than shipped
  untested.
- **On-device import of a licensed camera set.** See
  [data-sources.md](data-sources.md).
