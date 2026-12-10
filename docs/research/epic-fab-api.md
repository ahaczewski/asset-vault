# Epic / Fab API research

Reference for talking to Epic and Fab from the app: login, listing the owned library, downloading a build for one engine version, and installing it. Collected 2026-12-09 from the source of the projects below. Anything not confirmed in source is marked UNVERIFIED.

Repo shorthand used in references:

| Short | Repo | Lang | License | Last push | Notes |
|---|---|---|---|---|---|
| `egs-rs` | AchetaGames/egs-api-rs | Rust | MIT | 2026-02 | Fab library + manifest client. Port freely. |
| `eam` | AchetaGames/Epic-Asset-Manager | Rust | MIT | 2026-03 | GTK app on egs-rs. `docs/api-map.md` is a mitmproxy capture of EGL + fab.com traffic. |
| `fabdl` | Fobal/fab-downloader | Python | GPL-3.0-only | 2026-11 | Smallest complete Fab pipeline: auth, library, manifest, chunks, install. Read only; do not copy code. |
| `unvault` | skxdoom/UnVaultLauncher | C# | GPL-3.0 | 2026-10 | Full EGL replacement: vault cache in EGL layout, engine/project plugin installs, LauncherInstalled.dat. Read only. |
| `rehoarder` | AMP-ita/ReHoarder | TypeScript | MIT | 2026-10 | Electron library manager; Fab + legacy launcher vault sync, manifest/chunk parser. Port freely. |
| `legendary` | derrod/legendary (now legendary-gl/legendary) | Python | GPL-3.0 | 2026-11 | Canonical manifest/chunk format reference incl. v22+ (ChunksV5, encryption). Read only. |
| `egldoc` | Zyhloh/Unofficial-EGL-Documentation | docs | none (all rights reserved by default) | 2026-11 | Reverse-engineered docs of the new EGL (0.95-0.115, released Oct 2026). Facts only, no copying of text. |
| `epicmp` | NotOfficer/EpicManifestParser | C# | MIT | 2026-11 | Not cloned; MIT alternative manifest parser if a second reference is wanted. |
| `heroic` | Heroic-Games-Launcher/HeroicGamesLauncher | TS | GPL-3.0 | 2026-12 | Games only, shells out to legendary. Nothing for UE assets. |

Also found, lower value: phoenixlzx/mochimochi (MIT, JS, 2025-09, same endpoints), StarksLabs/epic-fab (MIT, TS, AI-written research doc with several speculative claims), LaurentOngaro/UEVaultManager (GPL-3.0, Python, 2026-05) and LaurentOngaro/egs-api-py (MIT, 2025-06, port of egs-rs).

Licensing consequence: write our own Dart from the format description. MIT sources (`egs-rs`, `rehoarder`, `epicmp`) may be ported directly with attribution; GPL sources (`legendary`, `fabdl`, `unvault`, `heroic`) are only for reading.

## 1. Auth

Launcher client `launcherAppClient2`:
- client id `34a02cf8f4414e29b15921876da36f9a`, secret `daafbccc737745039dffe53d94fc76cf` (public, compiled into EGL; still the EOS/refresh client of the Oct 2026 EGL per `egldoc` `Launcher/Auth/Clients.md`).
- Grants allowed: `authorization_code`, `exchange_code`, `refresh_token`, `client_credentials`. No device code.

### 1.1 Get an authorization code (browser)

Open:
```
https://www.epicgames.com/id/login?redirectUrl=https%3A%2F%2Fwww.epicgames.com%2Fid%2Fapi%2Fredirect%3FclientId%3D34a02cf8f4414e29b15921876da36f9a%26responseType%3Dcode
```
After login the browser shows JSON from `GET https://www.epicgames.com/id/api/redirect?clientId=...&responseType=code`:
```json
{"warning": "...", "redirectUrl": "...", "authorizationCode": "<32 hex>", "exchangeCode": null, "sid": null}
```
Take `authorizationCode`. Single use, short-lived (minutes, UNVERIFIED exact TTL).
Refs: `legendary` `legendary/api/egs.py` `get_auth_url`; `fabdl` `fabdl/auth.py` (`LOGIN_URL`, `parse_authorization_code` accepts the bare code or the whole JSON page).

Options for a desktop app:
- Paste flow (legendary, fabdl, egs-rs): open system browser, user pastes the code or the JSON.
- Embedded webview: load the login URL, wait until the URL is `/id/api/redirect...`, read the JSON body. `legendary` `utils/webview_login.py` does a variant (injects `window.ue` handlers and gets an exchange code via `sid`).
- Multiple Epic accounts: the browser keeps the epicgames.com session, so the second login silently returns the first account. Log out first: `https://www.epicgames.com/id/logout?productName=epic-games&redirectUrl=<login url>` (`legendary` `utils/webview_login.py` line 25). In a webview, a fresh cookie store per login also works.

### 1.2 Token request

```
POST https://account-public-service-prod03.ol.epicgames.com/account/api/oauth/token
Authorization: basic base64("34a02cf8f4414e29b15921876da36f9a:daafbccc737745039dffe53d94fc76cf")
Content-Type: application/x-www-form-urlencoded
User-Agent: UELauncher/17.0.1-37584233+++Portal+Release-Live Windows/10.0.19043.1.0.64bit
```
Bodies (always add `token_type=eg1`):
- code: `grant_type=authorization_code&code=<code>&token_type=eg1`
- refresh: `grant_type=refresh_token&refresh_token=<refresh_token>&token_type=eg1`
- exchange code: `grant_type=exchange_code&exchange_code=<code>&token_type=eg1`

Refs: `egs-rs` `src/api/login.rs` `start_session`; `legendary` `api/egs.py` `start_session`; `fabdl` `fabdl/auth.py` `_token_request`.

Response (fields used by `egs-rs` `src/api/types/account.rs` `UserData`):
```json
{
  "access_token": "eg1~...", "expires_in": 28800, "expires_at": "2026-...Z",
  "token_type": "bearer",
  "refresh_token": "eg1~...", "refresh_expires": 0, "refresh_expires_at": "2026-...Z",
  "account_id": "<32 hex>", "client_id": "34a02cf8...", "internal_client": true,
  "client_service": "launcher", "displayName": "...", "app": "launcher",
  "in_app_id": "...", "device_id": "..."
}
```
Errors come as 4xx with `errorCode`, `errorMessage`, sometimes `continuationUrl` + `correctiveAction` (`errors.com.epicgames.oauth.corrective_action_required`: user must accept something on the web, open `continuationUrl`). Refs: `legendary` `api/egs.py` lines 126-136, `fabdl` `auth.py` `_epic_error_message`.

Rules:
- Store the whole response per account; the refresh call returns a new refresh token, always persist it.
- Refresh when `expires_at - now < 10 min` (`legendary` `core.py` ~line 246, `fabdl` `_REFRESH_MARGIN`). On refresh failure the user must log in again.
- Use `expires_at` / `refresh_expires_at` from the response, do not hard-code TTLs. Seen live (2026-12-09, `authorization_code` grant): `expires_in` 129600 (36 h), `refresh_expires_at` one year out. Other sources: `egs-rs` test fixture shows `expiresIn` 28800 (8 h); `eam` `docs/api-map.md` reports 14400 s for client_credentials, 129600 s for refresh_token grants and ~1 year refresh TTL; `egldoc` example values are placeholders.
- Verify / resume: `GET .../account/api/oauth/verify` with `Authorization: bearer <access_token>` (`egs-rs` `login.rs` `resume_session`).
- Logout: `DELETE .../account/api/oauth/sessions/kill/<access_token>` with the bearer header (`fabdl` `auth.py` `logout`).
- Exchange code (only needed to hand a session to a web page or game): `GET .../account/api/oauth/exchange` with bearer, returns `{code, ...}` (`legendary` `api/egs.py` `get_game_token`). Not needed for this app.
- Header case: sources send `bearer` (legendary, egs-rs, rehoarder) and `Bearer` (fabdl); both work.

User-Agent: send a launcher UA on every Epic and Fab request. Working values in source: `UELauncher/17.0.1-37584233+++Portal+Release-Live Windows/10.0.19043.1.0.64bit` (`egs-rs` `src/api/mod.rs`, `fabdl` `net.py`), `UELauncher/11.0.1-14907503+++Portal+Release-Live Windows/10.0.19041.1.256.64bit` (`legendary`, `unvault` `Epic/EpicEndpoints.cs`). `rehoarder` `vault/user-agent.ts` notes the legacy `assets/v2/...` download endpoint returns 403 `missing_permission` with a stub UA. `egs-rs` also sends a fixed `X-Epic-Correlation-ID`; nobody else does, so it is optional.

New EGL (Oct 2026) changes, from `egldoc`, do not affect us yet:
- Browser login now uses client `egs-desktop` (`c85f4c6238b04d3399bc0080e83b83fc`) with PKCE + loopback redirect + `token_type=eas`, then exchanges to EG1.
- DPoP (ES256 proof JWT in a `DPoP` header) on token requests only, never on resource requests, and optional (`egldoc` `Launcher/Auth/DPoP.md`). `fabdl` (Nov 2026) and `unvault` log in with the plain launcher client without DPoP.
- Risk: Epic may later require DPoP or retire the paste flow. Keep auth behind one interface.

## 2. Fab owned library

```
GET https://www.fab.com/e/accounts/{accountId}/ue/library?count=100[&cursor=<cursors.next>]
Authorization: bearer <access_token>
User-Agent: <launcher UA>
Accept: application/json
```
- Bearer launcher token only. No fab.com cookies, no CSRF (`egs-rs` `src/api/fab.rs` `fab_library_items`, `fabdl` `fabdl/fab.py` `list_library`, `unvault` `Epic/EpicAPIClient.Fab.cs` "no fab.com cookies").
- Cloudflare: none of the `/e/` callers do anything for Cloudflare. Cloudflare challenges hit the browser paths (`/social/login/...`, `/i/...`): `rehoarder` `cloudflare/cf-warmup.ts` warms `cf_clearance` in a hidden browser window for those. Avoid `/i/` endpoints.
- Pagination: repeat with `cursor=cursors.next` until it is null or empty. `cursors.next` is base64 of per-source offsets such as `emp=2&fab=2&ues=1` (`egldoc` `EpicGames/Web/Fab/Library/GetLibrary.md`). Guard against a repeated cursor (`unvault` throws). `count` up to 1000 works (`unvault` `FabLibraryPageSize = 1000`); others use 100.
- Optional `Accept-Language` header localizes text (`egldoc`).
- On 403 retry with backoff: `unvault` retries 403/429/5xx with exponential delay (`EpicAPIClient.cs` `RetryWait`).

Response (union of `egs-rs` `src/api/types/fab_library.rs`, `egldoc` GetLibrary.md, `unvault` `Tests/Core/FabTests.cs`):
```json
{
  "cursors": {"next": "ZW1wPTI3..." },
  "results": [{
    "assetId": "26757664d35f47088139090bd7f73a81",
    "assetNamespace": "89efe5924d3d467c839449ab6ab52e7f",
    "title": "Military Weapons Dark",
    "description": "Military Weapons Dark",
    "listingType": "3D",
    "seller": "Adia Entertainment",
    "distributionMethod": "ASSET_PACK",
    "categories": [{"id": "923f0caf-...", "name": "Weapons & Combat"}],
    "images": [{"md5": null, "type": "Featured", "url": "https://media.fab.com/...jpg",
                "width": "320", "height": "165", "uploadedDate": "2024-10-17T10:32:58.854420Z"}],
    "projectVersions": [{
      "artifactId": "MilitaryWeapDark",
      "engineVersions": ["UE_4.4", "UE_4.27"],
      "targetPlatforms": ["Windows", "Mac"],
      "buildVersions": [{"buildVersion": "4.21.0-6954822+++depot+UE4-UserContent-Windows", "platform": "Windows"}]
    }],
    "source": "fab",
    "url": "https://www.fab.com/listings/480fc7b6-4b4b-42b4-829a-9690b16dcff2",
    "customAttributes": [{"ListingIdentifier": "480fc7b6-..."}],
    "legacyItemId": "0dd1b879a8404e76bcbab8d50eb2acf5"
  }]
}
```
Parsing notes:
- `89efe5924d3d467c839449ab6ab52e7f` is the Fab namespace for all Fab content (`unvault` `Fab/FabKinds.cs`).
- Nullable everywhere: `categories`, `images`, `projectVersions`, `customAttributes` can be null (`egs-rs` uses `DefaultOnNull`). `width`/`height` are strings. `customAttributes` shows up both as an array of maps (`egldoc`, `egs-rs`) and as a map (`unvault` fixture); accept both.
- Image `type` values seen: `Featured`, `Thumbnail`. `unvault` picks the narrowest image at least 300 px wide for the card thumbnail. `rehoarder` notes the library can serve stale image URLs for hours after a seller edits a listing.
- Fab listing UID (for `https://www.fab.com/listings/<uid>`): from `url` or `customAttributes.ListingIdentifier`.
- Duplicates: the library lists licenses, so one asset can appear twice (re-granted after the Fab move, re-listed plugin). `unvault` merges by `assetNamespace/assetId`, keeps the entry with the newest image `uploadedDate` and unions the `projectVersions` (`EpicAPIClient.Fab.cs` `MergeDuplicateEntries`).
- Engines can be in the list: `distributionMethod: "ENGINE"`, `source: "uem"`, `assetNamespace: "ue"`, `listingType: "Legacy"`, `artifactId` like `UE_5.8` or `UE_4.27Chaos`. Filter them out of the asset library (`unvault` `FabKinds.IsEngine`). Not seen live in two accounts (2026-12-09): there the only `source: "uem"` / `assetNamespace: "ue"` / `listingType: "Legacy"` entries were Epic's own plugins (Quixel Bridge, Fab UE Plugin) as `CODE_PLUGIN`, one artifact per engine version (`QuixelBridge_5.4`, `FabPlugin_5.6`).
- Values seen live (1119 + 142 results): `distributionMethod` `ASSET_PACK`, `CODE_PLUGIN`, `COMPLETE_PROJECT`; `source` `fab`, `uem`; `listingType` `3D`, `Tools & Plugins`, `VFX`, `Game Templates`, `Game Systems`, `Tutorials & Examples`, `Material & Textures`, `Audio`, `Animations`, `UI`, `Legacy`. 7 duplicate keys in the 1119-result library, none in the other.
- `legacyItemId` is the old Marketplace catalog item id for migrated assets; do not use it for downloads (gives 500, `egldoc`).

Other `/e/` and `/p/egl/` endpoints, not needed for v1:
- `GET https://www.fab.com/p/egl/listings/{listingUid}/asset-formats/{format}/files/{fileId}/download-info` returns a signed zip URL for non-UE formats (FBX etc.) (`egs-rs` `fab.rs` `fab_file_download_info`, `eam` api-map).

## 3. Download manifest for one asset version

```
POST https://www.fab.com/e/artifacts/{artifactId}/manifest
Authorization: bearer <access_token>
Content-Type: application/json
User-Agent: <launcher UA>

{"item_id": "<assetId>", "namespace": "<assetNamespace>", "platform": "Windows"}
```
- `artifactId` = `projectVersions[].artifactId` of the version chosen for the target engine.
- `platform`: `Windows` or `Mac` (match `targetPlatforms`). Send the OS the plugin binaries are needed for.
- Body key: `egs-rs`, `fabdl`, `unvault` send `item_id`; `egldoc` captured EGL sending `itemId` and the validation error names `itemId`. `item_id` confirmed working live (2026-12-09); the app sends it. UNVERIFIED which one Fab will keep.
- 403 = temporary throttle, not an auth error. `egs-rs` maps it to `FabTimeout`; `fabdl` tells the user to wait a minute; `unvault` retries with backoff.
- Refs: `egs-rs` `src/api/fab.rs` `fab_asset_manifest`; `fabdl` `fab.py` `request_build`; `unvault` `EpicAPIClient.Fab.cs` `GetFabDownloadInfoAsync`; `egldoc` `EpicGames/Web/Fab/Artifacts/GetManifest.md`.

Response:
```json
{
  "downloadInfo": [{
    "type": "manifest",
    "assetFormat": "asset-format/game-engine/unreal-engine",
    "artifactId": "MilitaryWeapDark",
    "buildVersion": "4.21.0-6954822+++depot+UE4-UserContent-Windows",
    "manifestHash": "08eca889a2fe9222766de7449e8725c29af3b92c",
    "metadata": {},
    "distributionPoints": [
      {"manifestUrl": "https://egdownload.fastly-edge.com/Builds/Rocket/Automated/MilitaryWeapDark/CloudDir/MilitaryWeapDark4.21.0-6954822%2B%2B%2Bdepot%2BUE4-UserContent-Windows.manifest?f_token=...",
       "signatureExpiration": "2026-10-15T12:42:07.906Z"},
      {"manifestUrl": "https://epicgames-download1.akamaized.net/...manifest?ak_token=exp=...~hmac=...", "signatureExpiration": "..."},
      {"manifestUrl": "https://egs-cloudfront-chunks.epicgamescdn.com/...manifest?cf_token=...", "signatureExpiration": "..."}
    ],
    "distributionPointBaseUrls": [
      "https://egs-cloudfront-chunks.epicgamescdn.com/Builds/Rocket/Automated/MilitaryWeapDark/CloudDir",
      "https://epicgames-download1.akamaized.net/Builds/Rocket/Automated/MilitaryWeapDark/CloudDir",
      "https://egdownload.fastly-edge.com/Builds/Rocket/Automated/MilitaryWeapDark/CloudDir"
    ]
  }]
}
```
Algorithm:
1. Pick the `downloadInfo` entry whose `artifactId` matches, else the first (`fabdl` `request_build`).
2. Drop distribution points whose `signatureExpiration` is under ~1 min away (`unvault` `DownloadFabManifestAsync`). Signed URLs live about 5 minutes (`egldoc`), so fetch the manifest right away and request a fresh `downloadInfo` for retries later.
3. GET each `manifestUrl` in turn (no auth header needed) until one returns 2xx and `SHA1(body).hex == manifestHash` (case-insensitive) (`rehoarder` `download/manifest-client.ts` `downloadManifestBlob`, `unvault`).
4. Chunk base per CDN = `manifestUrl` without query and without the last path segment, i.e. the matching `distributionPointBaseUrls` entry. Pair base and manifest URL by prefix (`fabdl` `pair_sources`).
5. Chunk query string: `rehoarder` and `unvault` append the manifest URL's query (`f_token=...`) to every chunk URL of that CDN; `fabdl` sends none. `egldoc` tested chunks on all three CDNs with and without the token: both work for builds with `useSignedUrl: false`. Append it; it costs nothing and covers signed builds. Do not send the Epic bearer token to CDNs.
6. Keep the raw manifest bytes: the EGL vault layout stores them (section 6).

## 4. Manifest and chunk format

Clearest references: `fabdl` `fabdl/manifest.py` (300 lines, everything needed, GPL so read only), `legendary` `legendary/models/manifest.py` + `chunk.py` + `json_manifest.py` (complete incl. writing and v22 encryption), `egs-rs` `src/api/types/download_manifest.rs` + `chunk.rs` (MIT, port-safe; see caveat below), `rehoarder` `src/main/download/parse-*.ts` (MIT, TS, with tests).

All integers little-endian. Detect format: first 4 bytes == `0x44BEC00C` (bytes `0C C0 BE 44`) is binary, otherwise JSON (`legendary` `core.py` `load_manifest` checks for a leading `{`; `fabdl` checks the magic; decode JSON as UTF-8 with optional BOM).

### 4.1 FString
`int32 len`; `len > 0`: `len` bytes ASCII incl. trailing NUL; `len < 0`: `-len` UTF-16LE code units incl. trailing NUL (`-len*2` bytes); `len == 0`: empty.

### 4.2 Binary manifest

Header:
| Field | Type | Notes |
|---|---|---|
| magic | u32 | `0x44BEC00C` |
| headerSize | u32 | 41 normally; 73 when version >= 22 (derived from the field list, not seen live) |
| sizeUncompressed | u32 | |
| sizeCompressed | u32 | |
| sha1 | 20 bytes | SHA-1 of the uncompressed body |
| storedAs | u8 | bit0 zlib compressed, bit1 encrypted |
| version | u32 | serialization version |
| (v >= 22) secretGuid | 4 x u32 | |
| (v >= 22) encryptionTag | 16 bytes | |

Body starts at `headerSize` (seek there, do not trust your own read count). If compressed, zlib-inflate (RFC 1950 zlib stream: Dart `ZLibDecoder()` from `dart:io`, not raw deflate) and check SHA-1 equals header `sha1`. Encrypted manifests need per-build secrets (games only); reject them, Fab content is not encrypted in any source seen.

Body = four sections, each starting with `u32 size` (bytes incl. the size field) + `u8 version`. After parsing a section, seek to `start + size` so unknown newer fields are skipped (`fabdl` `end_section`, `legendary` warns and seeks).

Meta:
```
u32 size, u8 dataVersion, u32 featureLevel, u8 isFileData, u32 appId,
FString appName, FString buildVersion, FString launchExe, FString launchCommand,
u32 prereqCount, FString prereqIds[count], FString prereqName, FString prereqPath, FString prereqArgs,
if dataVersion >= 1: FString buildId
if dataVersion >= 2: FString uninstallActionPath, FString uninstallActionArgs
```
`featureLevel` (not header `version`) drives the chunk directory.

Chunk data list (column-major: one field for all chunks, then the next):
```
u32 size, u8 version, u32 count,
guid[count] (4 x u32 each), u64 rollingHash[count], sha1[count] (20 B),
u8 groupNum[count], u32 windowSize[count] (uncompressed size, 1 MiB usually),
i64 fileSize[count] (compressed chunk file size, use for progress),
if featureLevel >= 22: secretGuid[count] (16 B), u32 windowSizeCompressed[count], encryptionTag[count] (16 B)
```

File manifest list (column-major):
```
u32 size, u8 version, u32 count,
FString filename[count], FString symlinkTarget[count], sha1[count] (20 B),
u8 flags[count] (bit0 read-only, bit1 compressed, bit2 unix executable),
for each file: u32 n, FString installTags[n]
for each file: u32 n, then n chunk parts:
    u32 partSize, guid (16 B), u32 offset, u32 size   // seek to partStart + partSize after reading
if version >= 1: for each file: u32 hasMd5, md5 (16 B) if hasMd5 != 0; then FString mimeType[count]
if version >= 2: sha256[count] (32 B)
```
File size = sum of its parts' `size`. Part `offset` is into the chunk's uncompressed data. Filenames use `/`.

Custom fields: `u32 size, u8 version, u32 count, FString keys[count], FString values[count]`. Not needed for Fab (`egs-rs` stores the chosen CDN under `SourceURL` here; ignore).

Caveat on `egs-rs`: its `download_links` only knows `Chunks`..`ChunksV4` (no V5) and its chunk parser ignores `headerSize`. Fix both if porting it.

### 4.3 JSON manifest

Older builds. Still served live (2026-12-09) for UE4-era UserContent builds (feature level 13, e.g. 4.18/4.21 packs) and Epic's 4.0 samples (feature level 7); a 5.x build was binary at level 21. Numbers are "blobs": strings of 3-digit decimal bytes, little-endian. Decode: `value += int(s[i:i+3]) << (8 * (i/3))` (`legendary` `json_manifest.py` `blob_to_num`, `fabdl` `_blob_to_int`).

Keys:
- `ManifestFileVersion` (blob, default `"013000000000"`) = feature level; `bIsFileData`, `AppID` (blob), `AppNameString`, `BuildVersionString`, `LaunchExeString`, `LaunchCommand`, `PrereqIds`, `PrereqName`, `PrereqPath`, `PrereqArgs`.
- Chunks, maps keyed by GUID as 32 hex chars: `ChunkFilesizeList` (blob), `ChunkHashList` (blob, rolling hash), `ChunkShaList` (hex string), `DataGroupList` (blob). Window size is 1 MiB. Feature level 7 manifests have only `ChunkHashList` and `DataGroupList` (no SHA-1, no sizes): chunk SHA-1 cannot be checked there, only the file SHA-1.
- `FileManifestList[]`: `Filename`, `FileHash` (blob, 20 bytes little-endian -> SHA-1 bytes), `bIsReadOnly`, `bIsCompressed`, `bIsUnixExecutable`, `InstallTags`, `FileChunkParts[]` of `{Guid, Offset (blob), Size (blob)}`.
- `CustomFields` map.
- JSON GUID string -> 4 x u32 by reading the 16 bytes big-endian (`struct.unpack('>IIII', bytes.fromhex(s))`). The resulting 4 u32 are the same numbers as the binary format's 4 LE u32.

### 4.4 Chunk URL

```
{base}/{chunkDir}/{group:02d}/{hash:016X}_{guid}.chunk[?{query of the manifest URL}]
```
- `chunkDir` by `meta.featureLevel`: `< 3` `Chunks`, `< 6` `ChunksV2`, `< 15` `ChunksV3`, `< 22` `ChunksV4`, `>= 22` `ChunksV5`.
- `group` = `groupNum` from the manifest, 2 digits zero-padded (legacy fallback when absent: `crc32(guid as 16 LE bytes) % 100`, `legendary` `ChunkInfo.group_num`; matches the `89` of the example URL below).
- `hash` = rolling hash u64 as 16 upper-case hex digits.
- `guid` = the 4 u32 each as 8 upper-case hex digits, concatenated (32 chars).
- `featureLevel >= 22`: `{base}/ChunksV5/{secret}/{group:02d}/{b64(hash as 8 LE bytes)}_{b64(guid as 16 LE bytes)}.chunk` where `b64` is URL-safe base64 without `=` and `secret` is `plain` when the chunk's secret GUID is zero, else `b64(secretGuid)` (`legendary` `ChunkInfo.path`, `fabdl` `chunk_path`). `egldoc` saw levels 13, 17, 21 live; V5 is not seen for Fab yet.
- Example: `https://egdownload.fastly-edge.com/Builds/.../CloudDir/ChunksV4/89/C9696E33277B9DC3_ACBE9DB02D394A01A1001B4832998900.chunk` (`egldoc` `ArtifactDeliveryService/Builds/Chunk.md`).

### 4.5 Chunk file

| Offset | Type | Field | Since header v |
|---|---|---|---|
| 0 | u32 | magic `0xB1FE3AA2` | 1 |
| 4 | u32 | headerVersion | 1 |
| 8 | u32 | headerSize (41 v1, 62 v2, 66 v3, 98 v4) | 1 |
| 12 | u32 | dataSize as stored | 1 |
| 16 | 4 x u32 | guid | 1 |
| 32 | u64 | rolling hash | 1 |
| 40 | u8 | storedAs: bit0 zlib, bit1 encrypted | 1 |
| 41 | 20 B | SHA-1 of uncompressed data | 2 |
| 61 | u8 | hashType (1 rolling, 2 sha1, 3 both) | 2 |
| 62 | u32 | uncompressed size | 3 |
| 66 | 16 B + 16 B | secret guid, encryption tag | 4 |

Payload = bytes from `headerSize` to end. If bit0, zlib-inflate. Reject bit1 (encrypted) for now.
Refs: `legendary` `models/chunk.py` `Chunk.read`, `fabdl` `manifest.py` `decode_chunk`, `egldoc` Chunk.md.

### 4.6 Verification and assembly

1. Manifest: SHA-1 of the downloaded bytes == `manifestHash`; binary body SHA-1 == header sha1.
2. Chunk: chunk header GUID == requested GUID (`fabdl` checks); SHA-1 of the inflated payload == manifest chunk `sha1` (EGL does this, `egldoc` Chunk.md; ChunkShaList in JSON manifests). The rolling hash is only part of the URL; no need to compute it.
3. File: concatenate `payload[offset:offset+size]` of each part in order, hash with SHA-1 while writing, compare with the file's `sha1`. On mismatch drop that file's chunks and refetch.
4. Reject unsafe filenames: absolute, containing `..`, empty segments or `:` (`fabdl` `download.py` `safe_relative_path`).
5. Download each unique chunk once (parts across files share chunks); keep chunks on disk until all files pass, so interrupted downloads resume (`fabdl` `download.py`, EGL keeps `.egstore/chunk_cache`).
6. CDN failover: try bases in server order, move a base down on error, about 4 attempts per chunk with exponential backoff, 24-64 parallel requests in EGL (`egldoc` Chunk.md "CDN selection"); `fabdl` uses 8 workers and delays 2, 5, 15 s.
7. Write to a staging dir and move into place only after everything verifies (`fabdl`).

Updates: diff the old and new manifests by filename + SHA-1; download only new/changed files, delete files the new build dropped (`unvault` `FabWorkflow.Diff`). Version check: compare stored `buildVersion` with the library's `projectVersions[].buildVersions[].buildVersion` or a fresh manifest request (`fabdl` `.fabdl.json` record, `unvault` `PluginRecord`).

## 5. Legacy Marketplace assets

- Fab migrated the old Marketplace. Migrated items appear in the Fab library with `assetNamespace` = Fab namespace, `artifactId` = old app name (e.g. `MilitaryWeapDark`), old build strings (`...+++depot+UE4-UserContent-Windows`), and download through the same `/e/artifacts/{artifactId}/manifest` call (`egldoc` example is exactly such an item). `fabdl` and `unvault` use only the Fab library for all content.
- The Fab library does NOT list everything owned (verified live 2026-12-10 on two accounts). Launcher assets in namespace `ue` grouped by `catalogItemId`: 195 of 880 items on one account have no app name among the Fab artifacts at all (delisted packs, Megascans collections, old plugins such as `CarSim_4.19..4.27`), 24 more lack some older app names (`InteractionSystemPlugin_5.1`, `PaperZD_4.16..`); 1 + 1 on the other account. Every partial item's present app names belong to exactly one Fab asset, so the missing ones can be attached to it.
- `legacyItemId` does not help: it is null on all but 7 of 1119 results and matched none of the missing or partly missing catalog items.
- The launcher also lists 18 app names in the Fab namespace that the Fab library lacks; not handled.

Endpoints (bearer + launcher UA, verified live 2026-12-10):
- List: `GET https://launcher-public-service-prod06.ol.epicgames.com/launcher/api/public/assets/Windows?label=Live` -> JSON array of `{appName, assetId (= appName), buildVersion, catalogItemId, labelName: "Live-Windows", namespace}`, 5662 entries on a large account: games and Fab-namespace content too. Marketplace content has `namespace: "ue"`; engines are `appName` `UE_*`. `assets/Mac` returns a strict subset (2426 of 2762 `ue` app names, no Mac-only ones; same apps with `...-Mac` build strings), so the Windows list is enough to know what is owned; Mac availability comes from `releaseInfo.platform` and the manifest call.
- Metadata: `POST https://catalog-public-service-prod06.ol.epicgames.com/catalog/api/shared/bulk/items?includeDLCDetails=false&includeMainGameDetails=false&country=US&locale=en`, form body `id=<catalogItemId>&id=...` (50 per request worked), -> map `catalogItemId -> item`. Item fields: `title`, `description`, `longDescription` (HTML), `developer` (seller name), `status` (`ACTIVE` or `SUNSET` for delisted), `categories[{path}]` (`assets`, `assets/megascans`, `plugins`, `plugins/engine`, `projects`, `projects/completeprojects`, `hidden`, ...), `keyImages[{type, url, width, height, uploadedDate}]` (types `Thumbnail` 284x284, `Featured` 894x488, many `Screenshot`/`Snapshot`), `releaseInfo[{appId, compatibleApps: ["UE_4.27", ...], platform: ["Windows", "Win32", "Mac", "iOS", ...], dateAdded, versionTitle}]`. `releaseInfo` can list app names the account does not own (older engine builds), so only owned ones are offered. `compatibleApps` can hold odd values like `UE_5.0EA`.
- Manifest: `GET https://launcher-public-service-prod06.ol.epicgames.com/launcher/api/public/assets/v2/platform/{Windows|Mac}/namespace/ue/catalogItem/{catalogItemId}/app/{appName}/label/Live` -> `{elements: [{appName, buildVersion, hash, labelName, useSignedUrl, manifests: [{uri, queryParams: [{name, value}]}]}]}`. `hash` is the SHA-1 of the manifest file. Manifest URL = `uri?name=value`; the three CDNs (cloudfront, akamai, fastly; sometimes `google.epicgamescdn.com`) each carry their own token param; chunk base = `uri` minus the file name, same chunk format as section 4. Builds that do not exist for the platform answer 404 `errors.com.epicgames.launcher.download_info_not_found` (also for app names the account does not own). 403 `missing_permission` is reported by `rehoarder` for stub user agents; not seen live with the launcher UA.
- Downloadability: 16 of 16 sampled legacy-only items (packs, plugins, complete projects, both `ACTIVE` and `SUNSET`) returned a manifest that verified and parsed; `UINavigation_5.2`, `CarSim_4.27`, Megascans packs up to 23 GB.
- Library service (games-oriented, cursor `responseMetadata.nextCursor`): `GET https://library-service.live.use1a.on.epicgames.com/library/api/public/items?includeMetadata=true` (`egs-rs` `egs.rs` `library_items`). Not used.

## 6. Engine versions, kinds, installation

### Engine version selection
- `projectVersions[]`: each entry is one downloadable artifact covering a set of engine versions. Pick the entry whose `engineVersions` contains `UE_<major>.<minor>` (`fabdl` `LibraryItem.version_for`). Normalize user input `5.3` / `UE5.3` / `UE_5.3` to `UE_5.3` (`fabdl` `normalize_engine_version`).
- Versions list: union of all `engineVersions`, sorted numerically by (major, minor) not lexically.
- Asset packs usually have one artifact spanning many versions (packs are forward compatible; `rehoarder` lets a project use a pack whose version <= the project's engine). Code plugins have one artifact per engine version because binaries differ.
- `targetPlatforms` lists `Windows`/`Mac`; pass the matching `platform` in the manifest request.
- `buildVersion` prefix gives the engine the build was made for: `5.7.0-48201490...` -> `UE_5.7` (`unvault` `FabKinds.EngineAppFromBuild`).

### Kind detection
- `distributionMethod` values seen: `ASSET_PACK`, `CODE_PLUGIN`, `COMPLETE_PROJECT`, `ENGINE` (`unvault` `Fab/FabKinds.cs`, `rehoarder` `fab/fab-client.ts`). `egldoc` reports lower-case `code_plugin`, `complete_project` strings in the EGL binary; the browser `/i/` API uses lower-case `asset_pack` (`eam` api-map). There is no `ENGINE_PLUGIN`. Match case-insensitively by substring (`plugin`, `project`, `asset`), fall back to category names (`unvault` `FabKinds.FromLibrary`).
- Authoritative kind from the manifest file list (`unvault` `FabKinds.FromManifest`):
  - any file under `Engine/Plugins/` -> plugin (typically `Engine/Plugins/Marketplace/<Name>/<Name>.uplugin`)
  - a top-level `*.uproject` -> complete project
  - files under `Content/` -> asset pack
  - Path kind and `distributionMethod` can disagree: Epic's old samples listed as `ASSET_PACK` (e.g. `BlueprintExamples_4.0`) ship a top-level `.uproject`.
  - Path shapes seen live: plugin `Engine/Plugins/Marketplace/<Folder>/...` where `<Folder>` may carry the engine suffix (`CustomizableInteractionPlugin_5.4`), with `Binaries/Win64/*.dll` + large `*.pdb`; complete project `<Name>.uproject`, `Config/...`, `Content/<Name>/...` at the top level; asset pack `Content/<PackName>/...` only.

### Vault layout (EGL compatible)
`{VaultCache}/{artifactId}/data/<manifest files>`, plus `manifest` (raw binary manifest bytes, written last as the completion marker), `manifest.json`, `vault.json` (`{assetId: artifactId, id: catalogItemId, title, version, build, size, thumbnail, categories: "|cat|kind|", path, description, addedDate, modifiedDate, createdDate, flags: 1, vaultJSONVersion: 1}`) (`unvault` `Vault/VaultCache.cs`, `eam` pushes `data/` too). EGL default VaultCache on Windows: `C:\ProgramData\Epic\EpicGamesLauncher\VaultCache` (`rehoarder` CHANGELOG). Using the same layout lets EGL and this app share downloads. Validate `artifactId` as a plain folder name before using it in a path (`unvault` `EnginePlugins.ArtifactFolderName`).

### Install actions (how EGL does it, mirrored by unvault/fabdl/rehoarder)
- Code plugin into an engine: write the manifest files relative to the engine root, so they land in `<Engine root>/Engine/Plugins/Marketplace/<Name>/...` (`unvault` `FabWorkflow.InstallPluginAsync`, `EnginePlugins.cs`). A few Epic plugins (Bridge, Fab) go to `Engine/Plugins/<Name>`. Refuse files outside `Engine/Plugins/` and refuse to replace built-in engine plugins (`fabdl` `install.py`). EGL records engine plugin installs in `%ProgramData%\Epic\UnrealEngineLauncher\LauncherInstalled.dat` (`InstallationList[]` of `{InstallLocation, NamespaceId, ItemId, ArtifactId, AppVersion, AppName}`) (`unvault` `EGL/EGLModels.cs`, `EGL/EGLInstallations.cs`). Engine plugins load only if their `.uplugin` has `EnabledByDefault: true`; otherwise the user enables them per project (`fabdl` `install.is_enabled`).
- Code plugin into a project: copy the plugin folder (the one with the `.uplugin`) to `<Project>/Plugins/<uplugin name>/`, skipping `Intermediate/` (and `HostProject/`) (`unvault` `Fab/ProjectPlugins.cs`, `fabdl` `install.install_plugin`, `rehoarder` CHANGELOG #7). Project plugins load unless `EnabledByDefault: false` or the `.uproject` disables them. For source-built engines delete prebuilt `Binaries/` and `Intermediate/` so UBT rebuilds; keep them when `Engine/Build/InstalledBuild.txt` exists (`fabdl` `PluginTarget.strip_binaries`).
- Asset pack: merge the manifest's `Content/` tree into `<Project>/Content/` so `/Game/...` paths stay valid; back up overwritten files; files outside `Content/` are not copied (`fabdl` `install.add_content`, `unvault` `FabWorkflow.AddToProjectAsync`). Refuse for engines.
- Complete project: copy the whole `data/` tree into a new folder; the `.uproject` is at the top level (`unvault` `FabWorkflow.CreateProjectAsync`). EGL also renames the project; UNVERIFIED how.
- Plugin/pack files may be locked by a running editor on Windows; move the old copy aside first and roll back on failure (`fabdl`).

Engine discovery (for the install target picker), per `fabdl` docs `docs/how-it-works.md`: Windows `%ProgramData%\Epic\UnrealEngineLauncher\LauncherInstalled.dat` + registry `HKCU\Software\Epic Games\Unreal Engine\Builds`; macOS `~/Library/Application Support/Epic/UnrealEngineLauncher/LauncherInstalled.dat` + `~/Library/Application Support/Epic/UnrealEngine/Install.ini` `[Installations]`.

## 7. Dart / Flutter packages

None usable (pub.dev search 2026-12-09):
- `legendary` 0.1.5 (2023): wraps the legendary CLI process, games only.
- `unified_game_services_epic`: EOS SDK via FFI, game services, unrelated.
- No pub package parses Epic manifests or calls Fab.

Dart source exists in apps (not packages): `momo5502/sogen` `app/lib/src/epic/epic_manifest.dart` (GPL-2.0) and `cipherfps/ATLAS-Link` `atlas_link_flutter/lib/fortnite_downloader.dart` (no license = all rights reserved). Do not copy either. Write our own: `dart:io` `ZLibDecoder` + `package:crypto` `sha1` + `ByteData` little-endian reads cover everything.

## 8. Licenses

| Repo | License | Use |
|---|---|---|
| AchetaGames/egs-api-rs | MIT | Port with attribution |
| AchetaGames/Epic-Asset-Manager | MIT | Port with attribution |
| AMP-ita/ReHoarder | MIT | Port with attribution |
| NotOfficer/EpicManifestParser | MIT | Port with attribution |
| phoenixlzx/mochimochi | MIT | Port with attribution |
| LaurentOngaro/egs-api-py | MIT | Port with attribution |
| derrod/legendary (legendary-gl) | GPL-3.0 | Read only |
| Fobal/fab-downloader | GPL-3.0-only | Read only |
| skxdoom/UnVaultLauncher | GPL-3.0 | Read only |
| LaurentOngaro/UEVaultManager | GPL-3.0 | Read only |
| Heroic-Games-Launcher | GPL-3.0 | Read only |
| momo5502/sogen | GPL-2.0 | Read only |
| Zyhloh/Unofficial-EGL-Documentation | none | Facts only |

The binary format itself is not copyrightable; reimplementing from this description is fine. The launcher client id/secret are Epic's; every project above ships them.

## Open questions (UNVERIFIED)

- Whether `/e/` endpoints ever get Cloudflare challenges for non-browser clients; no current source handles it.
- Manifest request body key `itemId` vs `item_id` long-term (`item_id` works today).
- Meaning of cursor sources `emp` / `ues`, and whether `ENGINE` entries still appear (none seen live).
- When Epic will require DPoP or the `egs-desktop` PKCE client for new logins.
- How EGL renames a complete project on create, and whether EGL still writes `LauncherInstalled.dat` entries for engine plugins in the Oct 2026 launcher.
