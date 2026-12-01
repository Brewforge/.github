# Cask policy

What a `brewforge/*` tap accepts, and how to decide on a `新软件` / package
request. One home: the three taps point here rather than restating it.

The order matters — check in this order and stop at the first that answers.

## 1. App Store first: `mas`, not a cask

If the app has a macOS build on the App Store, do not add a cask. Point the
request at `mas` instead, which installs the same app and updates it:

```bash
mas install <app-id>
```

How to check, and what each answer means:

```console
$ curl -s "https://itunes.apple.com/lookup?id=<app-id>&country=cn"
kind=mac-software
    a macOS app: `mas install <app-id>` works
kind=software, supportedDevices contains MacDesktop-*
    an iOS app Apple Silicon Macs can run: `mas install <app-id>` also works
kind=software, no MacDesktop-* device
    iOS only, `mas` does not apply
no result
    not on the App Store at all
```

Also search rather than guessing the id:
`https://itunes.apple.com/search?term=<name>&entity=macSoftware&country=cn`.

## 2. The download has to be automatable

A cask's `url` is a static string: it cannot resolve an address at install time.
So the tap needs one of:

- an unauthenticated direct link (`https://…/Thing-1.2.3.dmg`), or
- a public version manifest a `livecheck` can follow — GitHub releases, a Sparkle
  appcast, `latest-mac.yml`, `latest.json`.

Neither is a "no" for the software, only a "not yet": say so in the issue, with
the evidence (§6), and leave the request for the vendor to change.

## 3. Session-signed URLs are not usable

`auth_key`, `SESSID`, `signature`, `expires`, or a filename under an opaque hash
directory mean the URL is a one-off signed address. It expires, and the artifact
behind it changes, so a pinned `sha256` cannot exist alongside it. Decline, and
say which parameter gave it away.

Site SPAs that answer every path with the same HTML are the same answer: there is
no URL to read, only a login-gated API.

## 4. `sha256` is pinned by default

`version :latest` + `sha256 :no_check` is the exception, for an upstream that
publishes one rolling filename and no manifest. When it is used, the PR says why.
Otherwise: pin the checksum of the artifact actually served.

## 5. Version vs build number

When the asset name carries more precision than the tag (`Shinkai-Desktop-1.1.33.272_…`
under tag `1.1.33`):

- `version` is the build number, so the cask changes when the build changes;
- `url` derives the tag with `version.major_minor_patch` (`version.csv` splits on
  commas, not dots — it will not give you the dotted segments);
- `livecheck` reads the asset names with `:github_releases` **and a block**: the
  bare strategy only reads tags.

## 6. Verify before closing, and say what you checked

A request that has gone quiet gets evidence, not an opinion: the upstream's last
commit or release date, the HTTP status of the link it quotes, and whether the
project is archived. Then either

- close as not planned — the address is gone and the project is dormant, with a
  reopen condition named, or
- keep it open — the project is alive and only the distribution is unusable, or
  the requester can still supply what is missing.

## 7. Arch and minimum OS come from the artifact

Read them off the bundle, do not copy the request:

```bash
hdiutil attach -nobrowse -readonly Thing.dmg -mountpoint /tmp/mnt
plutil -p "/tmp/mnt/Thing.app/Contents/Info.plist" | grep -E 'CFBundleIdentifier|LSMinimumSystemVersion'
file "/tmp/mnt/Thing.app/Contents/MacOS/<executable>"   # arm64 / x86_64 / universal
```

- architecture → `depends_on arch:`, and the `sha256 arm:`/`intel:` keys;
- `LSMinimumSystemVersion` → `depends_on macos:`. `brew style` strips a minimum
  older than Homebrew's own floor, and `brew audit --online` then rejects a cask
  that declares none, so the value has to be the artifact's real one;
- `CFBundleIdentifier` → the paths in `zap trash:`.

`auto_updates true` when the app ships an updater (a Sparkle/Tauri feed); it is
independent of the App Store rule above.
