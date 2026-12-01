# Releasing Headroom

Releases are signed with Developer ID, notarized, and published by `.github/workflows/release.yml` when a `v*` tag is pushed. Background: `docs/decisions/005-signed-release-github-and-tap.md`.

## One-time owner setup

1. Create the GitHub repositories `hrvojeBencik/headroom` and `hrvojeBencik/homebrew-tap`, and push this project to the first.
2. Add these six secrets under Settings > Secrets and variables > Actions of `hrvojeBencik/headroom`:
   - `DEVELOPER_ID_P12_BASE64`: in Keychain Access export your "Developer ID Application" certificate with its private key as a `.p12`, then run `base64 -i cert.p12 | pbcopy`.
   - `DEVELOPER_ID_P12_PASSWORD`: the password you set when exporting the `.p12`.
   - `DEVELOPMENT_TEAM`: your 10-character Team ID (developer.apple.com > Membership details).
   - `ASC_KEY_ID`: the Key ID of an App Store Connect API key (Users and Access > Integrations > App Store Connect API).
   - `ASC_ISSUER_ID`: the Issuer ID shown on that same page.
   - `ASC_KEY_P8_BASE64`: download the `.p8` key once, then run `base64 -i AuthKey_XXXX.p8 | pbcopy`.
3. Delete the local `.p12` and `.p8` files once the secrets are saved.

## How to cut a release

1. Set `MARKETING_VERSION` in `project.yml` to the new version, e.g. `0.1.0`, and commit it. Bump `CURRENT_PROJECT_VERSION` too.
2. Tag and push: `git tag v0.1.0 && git push origin main v0.1.0`. The workflow fails early if the tag and `MARKETING_VERSION` differ.
3. When the run finishes, open its job summary and copy the filled cask into `homebrew-tap/Casks/headroom.rb`, then commit and push the tap.
4. Check: `brew install --cask hrvojeBencik/tap/headroom`.

To try the DMG layout locally without signing: `make dmg`.
