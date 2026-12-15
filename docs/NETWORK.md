# What Rebrab sends over the network

Rebrab collects no analytics or usage data. Rebrab 1.0.0 uses [manual updates](VERSIONS.md)
and reads What’s New from the app bundle. It doesn’t contact an update server or download
release notes.

The release build can fetch a **Web page** for a widget if you allow it. Debug builds also
offer optional Weather requests. Both are off by default.

## Switch it all off

1. Right-click Rebrab’s icon and choose **Settings…**. If you see a single page, click
   **All Settings**.
2. Open **Privacy → Network access** and turn off **Let widgets make web requests**.
   In Debug builds, turn off **Weather** there too.

The switches block new requests by those features. Other programs have their own network
access. For example, opening a link in your browser, running a script or launching a program
from a widget can still contact a server. Only run [programs you trust](PERMISSIONS.md#widgets).

## Widgets

**Let widgets make web requests** controls the built-in **Web page** source. The same
switch is available under **Settings → Widgets** and **Privacy → Network access**. A
[program you select](PERMISSIONS.md#automatic-scripts) can use the network independently.

A web server sees your IP address and the path and query in the URL. Avoid putting sensitive
information such as access tokens in the address.

Each Web page step sends an HTTPS GET to the address you entered, every five minutes by
default and at most once every 30 seconds. The request times out after 10 seconds. Rebrab
stops reading a response that exceeds 64 KiB.

- **Headers.** Rebrab sends `Accept` and `User-Agent: Rebrab`. macOS adds normal connection
  headers such as `Host` and `Accept-Encoding`, and may include your preferred languages in
  `Accept-Language`. Rebrab adds no cookies, credentials, body or device identifier and keeps
  no response cache.
- **Addresses.** Rebrab rejects URLs with a username or password, `localhost`, loopback
  addresses such as `127.0.0.1` and `::1`, and link-local addresses. It checks the address
  as written. It cannot detect a name that DNS resolves to this Mac. Other local network
  addresses and `.local` names are allowed and may trigger macOS’s Local Network prompt.
- **Redirects.** Rebrab rechecks the switch and address for each request and redirect.
  Redirects must keep HTTPS, the host and the port.

## Notch suite

The notch modules are available for development in Debug builds. Weather is the only one that makes network requests.

When a module does, every request goes through one gate. The gate allows only https to the hosts the module declares, and only while that module's switch under **Network access** is on. A redirect is checked the same way and isn't followed to any other host. Requests keep no cookies, cache or credentials.

### Weather

Weather is the one notch module that calls a server. It goes online only while Weather is switched on **and** its switch under **Network access** (in Privacy) is on, which is off until you turn it on. Both are checked again for every request, so turning the switch off stops the next one, and a request already on its way is dropped. With the switch off Weather makes no request at all, not for a refresh, a wake, a search or a change of place.

| Call | Goes to | What it carries | When |
|---|---|---|---|
| Forecast | `api.open-meteo.com`, path `/v1/forecast` | Your place as a latitude and longitude **rounded to 2 decimal places** (about a kilometre, never the exact spot), the names of the weather values it wants (including sea-level pressure, `pressure_msl`), `forecast_days=10` and `forecast_hours=48`, `timezone=auto` (Open-Meteo works out the time zone from the position) and `timeformat=unixtime`. Values come back in metric units and are converted on your Mac, so changing the unit makes no request | When Weather starts, every 30 minutes, when the Mac wakes and the last forecast is more than 10 minutes old or the last read failed (at the earliest a minute after the last request; if that read fails it is tried once more 30 seconds later, and then the 5, 10, 20 and 30-minute waits start again), when you change the place, press Refresh or switch between Home and Away (no more than one request a minute, counted from the last one, failed ones included) or turn the switch on. After a failure it tries again after 5, 10, 20 and then every 30 minutes. |
| City search | `geocoding-api.open-meteo.com`, path `/v1/search` | **What you typed** in the city box, at most 80 characters, with `count=8`, `language=en` and `format=json` | Only when you press Search or Return in that box, and no more than one a second (a newer search replaces one still waiting) |

Each request is a plain https GET. It sends the header `User-Agent: Rebrab` (no version and no name of your Mac) and `Accept: application/json`; macOS's networking adds the usual connection headers, such as `Host` and `Accept-Encoding`, and may add `Accept-Language`. No cookies, credentials, body or identifier are sent, and none are kept, nor is any cache (the session keeps no cookie jar, no credential store and no cache; the connections and TLS sessions it opens are reused in memory for the app's life, which is transport state, not cookies or a cache). Open-Meteo sees your Mac's IP address, as any server does. A redirect is followed only to one of these two hosts. A request gives up after 10 seconds, and an answer larger than 512 KiB is thrown away (that size is checked once the answer has arrived; capping it while it downloads is a follow-up in the shared gate). Nothing is written to disk except the places you chose, rounded to 2 decimals, in Rebrab's own settings.

A searched city is the default way to choose a place. **Use my location** is optional: only when you press it does Rebrab ask macOS for Location, and the position it reads is rounded to 2 decimals before anything uses or stores it. The alerts for rain, snow and ice are worked out on your Mac from the forecast it fetched and are labelled forecast-based: Open-Meteo has no official weather warnings, and none are fetched.

The data is Open-Meteo's, under CC BY 4.0, and is credited in Weather's tray page and in About. Open-Meteo's free service is for non-commercial use, at under 10,000 calls a day; Weather makes about 50 a day.
