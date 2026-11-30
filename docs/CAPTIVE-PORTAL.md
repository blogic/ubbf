# Captive portal

The module `modules/captiveportal` (`ubbf-mod-captiveportal`) gives `Device.CaptivePortal`. It configures uspot and uspotfilter from the `packages` feed and serves the portal pages itself.

## Parts

| Part | File | Task |
|---|---|---|
| Data model | `handler.uc`, `schema.uc` | `Device.CaptivePortal`, the client table, the firewall hook |
| Render | `render.uc` | The UCI package `uspot` and the fw4 sections |
| Init script | `files/etc/init.d/ubbf-captiveportal` | The uwsd configuration; restarts uspot and uspotfilter when `uspot` changes |
| Pages | `files/usr/share/ucode/ubbf/captiveportal/uwsd-handler.uc` | uwsd `run-script` backend on port 80 of the captive device |

uspot keeps the sessions (ubus object `uspot`). uspotfilter keeps the fw4 set `uspot` with the MAC address of each authenticated client (ubus object `uspotfilter`). The module uses neither uhttpd nor the pages of the uspot package; the feed copy of the uspot package does not pull uhttpd. Both daemons read the device of the captive network from `network.<name>.device`, which `templates/ip.uc` writes.

## Data model

`Device.CaptivePortal.`

| Parameter | Access | Content |
|---|---|---|
| `Enable` | W | Runs the portal |
| `Status` | R | `Disabled`, `Enabled`, `Error_URLEmpty` for UAM without a `URL`, or `Error` when `X_UBBF_Interface` or a RADIUS setting is missing or uspot does not answer |
| `AllowedList` | W | IP addresses and prefixes that every client reaches without a session |
| `URL` | W | The remote login server of UAM. Not used in the other modes |
| `X_UBBF_Interface` | W | The `Device.IP.Interface` row of the captive network |
| `X_UBBF_AuthMode` | W | `ClickToContinue`, `RADIUS` for a local login form whose user name and password a RADIUS server checks, or `UAM` for a remote login server |
| `X_UBBF_IdleTimeout` | W | Seconds without traffic after which uspot ends a session |
| `X_UBBF_SessionTimeout` | W | Maximum seconds of a session, 0 for no limit |
| `X_UBBF_RADIUS.` | W | `ServerAddress`, `ServerPort` (1812), `Secret`, `AccountingServerAddress`, `AccountingServerPort` (1813), `AccountingSecret`, `NASIdentifier`. The secrets read back empty over CWMP and USP |
| `X_UBBF_UAM.` | W | `Port` (3990), the port of the logon requests on the captive network, and `Secret`, shared with the login server |
| `X_UBBF_Client.{i}.` | R | One row per authenticated client: `MACAddress`, `IPAddress`, `UserName`, `SessionID`, `Duration`, `SecondsRemaining`, and the command `Disconnect()` |

RADIUS mode:

- Without `ServerAddress` and `Secret` the portal does not run and `Status` is `Error`: uspot refuses its whole configuration without them.
- Accounting runs when `AccountingServerAddress` and `AccountingSecret` are set.
- An empty `NASIdentifier` gives the OUI and the serial number of the device. `Called-Station-Id` is the same value as a MAC address, the one of the WAN port.
- The password goes to the server as PAP. The `Session-Timeout` and `Idle-Timeout` of the Access-Accept replace `X_UBBF_SessionTimeout` and `X_UBBF_IdleTimeout` for that session.
- `radius-client` reads `/etc/radcli/dictionary`, which the feed copy of the uspot package installs.

UAM mode:

- A client without a session that asks for `/hotspot` gets a redirect to `URL` with the parameters of the UAM convention: `res`, `uamip`, `uamport`, `challenge`, `mac`, `ip`, `called`, `nasid`, `sessionid`, and where they apply `timeleft`, `userurl`, `reply` and `reason`. With a `Secret` the URL ends in `md`, the MD5 of the URL and the secret.
- The login server sends the client to `http://<uamip>:<uamport>/logon` with `username` and either `response` (CHAP) or `password` (hidden with the MD5 of the challenge and the secret). The device asks the RADIUS server of `X_UBBF_RADIUS` and sends the client back to `URL` with `res=success`, `reject` or `failed`. `/logoff` ends the session.
- The client must reach the login server without a session, so its address belongs in `AllowedList`. The server cannot use HTTP port 80, which the redirect to the portal page takes.
- The firewall hook claims the UAM port on the captive interface as well.
- The challenge of a client is the MD5 of the device identity (OUI and serial number) and the MAC address of the client.

Differences from TR-181:

- `AllowedList` takes IP addresses and prefixes only; a host name is refused. A client without a session reaches these destinations on every protocol and port except TCP port 80, which the redirect to the portal page takes first.
- With `ClickToContinue` and `RADIUS` the portal page is local, so an empty `URL` is not `Error_URLEmpty`.
- The portal holds back all traffic of a client that is not authenticated, not only HTTP on port 80.

## Firewall

The captive network keeps its zone and its forwardings. The render adds:

- the set `uspot` (`match src_mac`);
- a redirect of TCP port 80 from the zone to the device, for a source that is not in the set;
- for `AllowedList`, per address family a set `uspot_allow4` or `uspot_allow6` (`match dest_net`) and a rule that accepts forwarded traffic from the zone to it, as the uspot documentation describes;
- a rule that rejects forwarded traffic from the zone for a source that is not in the set. fw4 evaluates rules before zone forwardings, so the rule applies whatever the forwardings allow.

The firewall hook claims a `Device.Firewall.Service` row for TCP port 80 on the captive interface (`cpe-captiveportal-http-<name>`).

A `Device.Firewall.Chain.{i}.Rule` that fw4 renders as a rule, not as a forwarding, comes before the reject rule and lets its traffic pass.

## Pages

- A request for any other host or path gets `302` to `http://<device>/hotspot?redir=<original URL>`.
- `GET /hotspot` shows the terms, or the connected page for an authenticated client.
- `POST /hotspot` with `action=click&accept_terms=clicked` calls `uspot client_auth` and `client_enable`.
- In RADIUS mode `GET /hotspot` shows a login form, and `POST /hotspot` with `action=radius&username=...&password=...` passes both to `uspot client_auth`. A login that the server refuses or does not answer shows the form again.

The handler finds the MAC address of a client through `uspotfilter peer_lookup`, then `/proc/net/arp`. The portal serves IPv4 clients only, as uspotfilter does.

## Tests

`tests/captiveportal.uc` covers the handler, the render and the pages on the host. `tests/lib/uam.uc` stands in for the `uam` module of the uspot package.
