# What Rebrab sends over the network

Rebrab sends no analytics or usage reports. Automatic update checks, widget web
requests, weather and album cover searches are **off by default**. Each has its own
switch. You can check for updates and download a release manually.

## Switch it all off

1. Right-click Rebrab’s icon, choose **Settings…** and click **All Settings** if needed.
2. Under **Privacy → Network access**, turn off **Check for updates automatically**,
   **Let widgets make web requests**, **Weather** and **Now Playing**. Cancel any manual
   transfer in **Software Update**.
3. If you set up [Sync between Macs](FILE_LOCATIONS.md#sync-between-macs), choose
   **Profiles → Sync between Macs → Disconnect** on each Mac. The shared files remain in your chosen folder.

These switches stop future requests by those features. A server may already have received
an earlier request. Your file provider, macOS services such as AirDrop and Gatekeeper,
links you open in other apps and [programs you run](PERMISSIONS.md#automatic-scripts)
have their own network access.

## What a server sees

Rebrab uses HTTPS GET requests. The server sees your IP address, the path and query,
the requested response type and normal connection headers. macOS may include your
preferred languages. The User-Agent is `Rebrab` except during an album search or image
request, which includes Rebrab’s version and project URL (`https://rebrab.app/`). Rebrab adds no cookies,
account credentials, device identifier or request body. The network sessions use no
persistent response cache.

## Software updates

**Check for Updates…** in About’s **More** menu and **Check Now** in Software Update
request the public release list from
`https://api.github.com/repos/amanthanvi/rebrab/releases?per_page=100`. The same request
runs automatically if enabled, at launch when due and then about every 24 hours on power
or 48 hours on battery. The interval starts at the last attempt. Rebrab refuses redirects
and responses over 2 MiB.

Rebrab compares versions on your Mac. It keeps the selected channel (**Stable** by
default, or **Include previews**), automatic check preference, last attempt, last
confirmation that the installed version is current and any known newer version in local
settings. Update requests include neither your installed version nor your channel.
Software Update displays release notes from GitHub as text. **What’s New** reads the
installed app’s notes.

Reporting a problem can show an available version or offer a check if Rebrab hasn’t
confirmed your version is current in the past six hours. **Continue to GitHub** opens
the issue tracker directly. Only **Check for Updates…** starts a manual check.

**Download and Verify…** requests the selected disk image from
`github.com/amanthanvi/rebrab/releases/download/` after you choose a new file. This
reveals which version you requested. Only this transfer may follow an HTTPS redirect to
`release-assets.githubusercontent.com/github-production-release-asset/`. Rebrab
[verifies the download](VERIFYING_RELEASES.md) and leaves installation to you.

## Widgets

**Let widgets make web requests** also appears in **Settings → Widgets**. It covers
both built-in network sources. Each checks the switch and address on requests and
redirects. Redirects must keep HTTPS, the same host and the same port. Requests time out
after 10 seconds and stop reading past 64 KiB.

- **Web page** requests the address you enter every five minutes by default, with a
  minimum interval of 30 seconds. Keep secrets out of the URL. Rebrab rejects embedded
  usernames or passwords, localhost, loopback and link-local addresses as written. A
  hostname can still resolve to this Mac. Other local addresses and `.local` names are
  allowed and may trigger a macOS Local Network prompt.

  When a fetch gets no answer, for example because the network is down, Rebrab may make
  extra fetches between the regular ones. The shortest wait before an extra fetch is 30
  seconds at first and doubles after each fetch that gets no answer. Rebrab skips an extra
  fetch that would start less than about 30 seconds before a regular one. An answer,
  including an error status, ends the extra fetches. The wait then starts over, as it does
  after you change the address, turn the switch or widget off and on, or hide and show the
  items.

  Two fetches of the same Web page step start at least 30 seconds apart by your Mac’s
  clock, whatever you change. Quitting Rebrab Widgets or setting the clock back can shorten
  that. Apart from that minimum, extra fetches don’t delay the regular ones. One fetch can
  make several requests, because macOS follows redirects and sometimes repeats a request.
- **Weather** sends your manually entered latitude and longitude, rounded to two decimal
  places, to `api.open-meteo.com/v1/forecast`. It requests current temperature, apparent
  temperature, condition, daylight, humidity, precipitation and UV index when the connected
  widget starts and every 30 minutes. It uses no Location Services grant. Turning off the
  separate notch Weather switch leaves this source available.

## Notch suite

### Missing album covers

Now Playing works offline. To look up a missing cover, open **Settings → Notch →
Now Playing → Missing album covers**. Turn on **Allow network access for Now Playing**
and **Look up missing album covers online**, then choose individual players. No player
is selected by default. **Now Playing** in **Privacy → Network access** controls the
same network permission. Turning either switch off cancels requests and clears the
in-memory cache.

Rebrab waits two seconds for the player’s own image. While an eligible track is
playing, the session is unlocked and a cover can be shown, it can make these requests.

| Destination | What goes there |
|---|---|
| `musicbrainz.org` | Artist and album from the player. Rebrab asks for release groups and accepts one unambiguous match. |
| `coverartarchive.org` | The matched release-group ID and a request for a front cover thumbnail. |
| `archive.org` and its numbered storage hosts | The archive’s release ID and image filename from the approved redirect. |

Rebrab sets the requested language to English. It doesn’t send a separate song title,
file path or player name. **A web page can choose the artist and album**, even for a
private tab or local file. Those fields can reveal what you’re listening to. Each
service sees your IP address. [MetaBrainz](https://metabrainz.org/privacy) keeps
request logs with no stated time limit. See the [Internet Archive terms](https://archive.org/about/terms.php).

Rebrab allows up to 30 searches and 60 thumbnail requests per hour while it runs.
It waits at least 1.1 seconds between searches. A lookup has a 20-second deadline.
Responses are limited to 512 KiB for the search and 256 KiB for each JPEG. The
in-memory cache holds up to 64 covers within 1 MiB, plus up to 64 recent misses.
Stopping the module discards the cache. Player choices and consent stay on this Mac.

### Weather

Enable **Settings → Notch → Weather** and **Privacy → Network access → Weather** to
go online. The module checks access during the request and on redirects. It allows only
HTTPS to the two hosts below, times out after 10 seconds and caps responses at 512 KiB.

| Destination | What goes there | When |
|---|---|---|
| `geocoding-api.open-meteo.com/v1/search` | Up to 80 characters of your city search, requesting up to eight results in English | When you press Search or Return, at most once a second |
| `api.open-meteo.com/v1/forecast` | Latitude and longitude rounded to two decimal places, requested readings including sea-level pressure, 10 days, 48 hours, automatic time zone and Unix timestamps | At startup and every 30 minutes, on a place change or refresh, when enabled, and on waking if stale or the last request failed |

**Use my location** takes a one-time [Location](PERMISSIONS.md#notch-suite) reading.
You can search for a city instead. Even rounded coordinates can identify your neighborhood.
Rebrab saves the selected places locally and converts units on your Mac. Failed forecasts
retry after 5, 10, 20 and then 30 minutes, with one earlier retry after a wake. Rebrab
derives rain, snow and ice alerts locally from the forecast. For official warnings,
consult your local weather authority.

Weather data for both features comes from [Open-Meteo](https://open-meteo.com/) under
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The free service has
[non-commercial use and request limits](https://open-meteo.com/en/terms).
