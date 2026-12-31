# Releasing Watcher

This document outlines the process for building, signing, notarizing, and releasing a new version of Watcher for macOS.

## Versioning Scheme

Watcher follows [Semantic Versioning](https://semver.org/):
- **Major:** Breaking changes or significant architectural shifts.
- **Minor:** New features and major UI improvements.
- **Patch:** Bug fixes and maintenance.

Versions are tracked in `pubspec.yaml` and managed automatically by Release Please.

## Automated Releases (GitHub Actions & Release Please)

Watcher uses [Release Please](https://github.com/googleapis/release-please-action) to automate versioning, changelog generation, and GitHub Release creation based on [Conventional Commits](https://www.conventionalcommits.org/en/v1.0.0/).

1. **Merge to Main:** Every push to `main` runs `Release Watcher`.
2. **Release PR:** Release Please parses Conventional Commits (`feat:`, `fix:`, `feat!:`) and opens/updates a Release PR drafting `CHANGELOG.md` and bumping `pubspec.yaml`.
3. **Approve & Merge:** Review the Release PR (ensuring CI is green) and merge it into `main`.
4. **Automatic macOS Packaging & Upload:** Merging the Release PR creates the Git Tag and GitHub Release, triggering `build-macos`:
   - Compiles `daemon/watcher-daemon` and `flutter build macos --release` (Flutter `stable`).
   - Runs [`packaging/package_macos.sh`](../packaging/package_macos.sh) to embed `watcher-daemon` into `Contents/Helpers/`, bundle Homebrew `libicu*.dylib` into `Contents/Frameworks/` with `install_name_tool` + an `otool -L` portability gate, and sign **inside-out** (never `codesign --deep`).
   - When Apple Developer ID signing secrets (`APPLE_CERTIFICATE_P12_BASE64`, `APPLE_CERTIFICATE_PASSWORD`, `APPLE_API_KEY_P8_BASE64`, `APPLE_API_KEY_ID`, `APPLE_API_ISSUER_ID`) are configured in GitHub Secrets, CI signs with Hardened Runtime (`--options runtime --timestamp`), notarizes and staples both `Watcher.app` and `dist/Watcher-macOS.dmg`, and uploads `Watcher-macOS.dmg` to the GitHub Release.
   - Without Apple secrets, CI falls back to portable ad-hoc inside-out packaging and uploads `Watcher-macOS.dmg` and `Watcher-macOS.zip`.

## Local Packaging, Signing & Notarization

### Fast Local Dev Build (Ad-Hoc)

Builds the release `.app` with bundled portable `icu4c` dylibs and inside-out ad-hoc signing (no Apple upload):

```bash
make build
# Or build and symlink into /Applications for local development
make install
```

### Signed, Notarized & Stapled `.dmg` (Direct Distribution)

Pass your `Developer ID Application` identity (prefer the 40-char SHA-1 hash when multiple certs exist in Keychain) and your `notarytool` Keychain profile:

```bash
MACOS_SIGN_ID="<DEVELOPER_ID_SHA1_OR_CN>" \
NOTARY_PROFILE="AC_NOTARY_PROFILE" \
  make release-macos
```

This produces `dist/Watcher-macOS.dmg` — signed inside-out with Hardened Runtime (`macos/Runner/Release.entitlements` + `packaging/helper.entitlements`), notarized and stapled on both `Watcher.app` and `Watcher-macOS.dmg`, and verified via `codesign --verify --deep --strict` and `spctl --assess`.

To upload a locally notarized `.dmg` to an existing GitHub Release (e.g., if GitHub `macos-latest` runners time out):

```bash
gh release upload "<TAG>" dist/Watcher-macOS.dmg --clobber
```

## Updating Embedded `beads`

To update the embedded `beads` dependency in `daemon/go.mod`:

```bash
make update-bd
```

Then run Go tests (`cd daemon && go test -v ./...`) and verify schema compatibility with your installed `bd` CLI.
