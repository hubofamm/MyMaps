# MyMaps (iPhone)

Your own navigation app for the bike dash, built on OpenStreetMap:
search a place, ride, and the dash shows a live moving map with the route, plus the turn banner.

- Search and routes: openrouteservice.org (your free key)
- Map around you: OpenFreeMap vector tiles (OpenStreetMap data, free, no key), sent to the dash in 400 m squares
- Map on the dash while MyMaps is open (before a ride too); drag/pinch it on the dash and MyMaps sends that area
- Closes the call pill on the dash when a call ends on the iPhone
- Works with the phone locked
- **Demo ride**: pick a place and press *Demo ride* to watch the dash follow the route at home, no riding needed
- **Test**: sends each turn arrow to the dash once
- **Dash settings** in the app (gear): the same 8 settings as on the dash, kept in step both ways
- **Offline maps**: download an area or the roads along a route; the dash map then works with no signal.
  Each map deletes itself 3 days after download. Search and new routes still need internet.

Dash settings in the app need the dash firmware from 6 Dec 2026 or newer (settings characteristic 6E5A0005).
With older firmware you still get the turn card, just no map.

## 1. Put it on GitHub (no Mac needed)
1. Create a new repository called **MyMaps** on github.com.
2. Upload everything in this folder. The `.github/workflows/build-ios.yml` file must end up at that exact path.
   Windows hides folders that start with a dot, so if `.github` does not upload:
   on GitHub press **Add file > Create new file**, type `.github/workflows/build-ios.yml` as the name and paste the file's content.
3. Add your key as a secret (so it is not visible in the code):
   **Settings > Secrets and variables > Actions > New repository secret**
   Name: `ORS_API_KEY`  Value: your OpenRouteService key > **Add secret**.

## 2. Build
**Actions** tab > *Build MyMaps iPhone app* > **Run workflow** (it also runs after every upload).
When it turns green (about 5 minutes), open the run and download **MyMaps-ipa** (a zip with `MyMaps.ipa`).
If it turns red, open the failed step and send me the error lines.

## 3. Install (Windows, same as before)
1. Sideloadly + iTunes, iPhone on USB, tap **Trust**.
2. Drag `MyMaps.ipa` into Sideloadly, enter your Apple ID, **Start**.
3. iPhone: Settings > General > VPN & Device Management > your Apple ID > **Trust**.
With a free Apple ID, reinstall it the same way every 7 days.

Delete the old Bike Dash app, so only one app sends directions to the dash.

## 4. First start
- Allow **Location** (choose *Allow While Using*, later *Change to Always Allow* when iOS asks) and **Bluetooth**.
- The dot turns green when the dash is found (the dash must be paired with the iPhone, as for calls and music).
- No key built in? Tap the gear and paste it under App > Routing key.

## Use
Search > tap a result > **Ride** (or **Demo**). The first map squares take a few seconds to load.
Lock the phone and ride. Stop navigation with **Stop**; it also stops by itself 20 s after you arrive.

Map data © OpenStreetMap contributors. Routing and search by openrouteservice.org.
