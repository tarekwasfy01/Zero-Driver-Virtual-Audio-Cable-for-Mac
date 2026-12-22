# Developer ID release procedure

This procedure makes the direct-distribution package published in GitHub Releases. It is not a Mac App Store upload procedure.

## Prerequisites

- macOS 14.2 or later and Xcode Command Line Tools.
- Go 1.23 or later.
- An unlocked keychain containing valid **Developer ID Application** and **Developer ID Installer** identities for the team.
- A local App Store Connect API key authorized for Apple Notary Service.
- Network access to Apple’s notary service and GitHub.

Keep the private signing key, API key, keychain, and any local password material outside this repository. Do not pass credentials as command-line literals, commit them, or paste their contents into logs or chat.

## Build and notarize

From the project directory:

```sh
./build.sh
./sign-notarize-pkg.sh
```

If Go is not on `PATH`, provide it for the build:

```sh
GO=/absolute/path/to/go ./build.sh
./sign-notarize-pkg.sh
```

The build produces a universal development app with ad-hoc signatures. The release script replaces those signatures with Developer ID signatures, verifies nested code, creates a component package for `/Applications`, signs the installer package, uploads it to Apple Notary Service, waits for an `Accepted` result, staples the ticket, and validates it.

The signing identity and local notary configuration have safe project defaults. Override them through environment variables if the local credential setup differs:

```text
DEVELOPER_ID_APPLICATION_IDENTITY
DEVELOPER_ID_INSTALLER_IDENTITY
SIGNING_KEYCHAIN
NOTARY_API_KEY_PATH
NOTARY_API_KEY_ID
NOTARY_ISSUER_ID
```

Do not set these to secret contents. `NOTARY_API_KEY_PATH` is a filesystem path; API key bytes remain in the protected key file.

## Verify the output

The release script already runs the following checks. They can also be used independently:

```sh
codesign --verify --deep --strict --all-architectures --verbose=2 \
  "build/Zero-Driver Virtual Audio Cable for Mac.app"
pkgutil --check-signature \
  "build/Zero-Driver Virtual Audio Cable for Mac-0.1.0.pkg"
xcrun stapler validate \
  "build/Zero-Driver Virtual Audio Cable for Mac-0.1.0.pkg"
```

Confirm the notary submission status is `Accepted` before publishing. Do not publish a package if notarization is rejected or if any signature/ticket validation fails.

## Publish a GitHub release

Create a version tag matching the package version and upload the `.pkg` asset. The release notes should state that the package is Developer ID signed and Apple-notarized, link to this README, and remind users that macOS System Audio Recording permission is required.

Example with GitHub CLI after the repository has a remote and the source commit is pushed:

```sh
gh release create v0.1.0 \
  "build/Zero-Driver Virtual Audio Cable for Mac-0.1.0.pkg" \
  --title "Zero-Driver Virtual Audio Cable for Mac 0.1.0" \
  --notes-file release-notes-v0.1.0.md
```

The package is a generated binary release asset and should not be committed into the source tree. Keep the BSD license and source notices in the repository. Publish the exact package that passed notarization and stapler validation; do not rebuild or modify it after validation.

## App Store distinction

Developer ID signing and notarization support direct distribution. They do not create an App Store provisioning profile, satisfy App Store entitlement review, or submit the app to App Store Connect. App Store distribution would need its own sandbox review, signing identity, provisioning configuration where applicable, and a separate submission flow.
