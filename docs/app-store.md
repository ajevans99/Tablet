# Submitting to the App Store

Tablet is one App Store app for Mac, iPhone and iPad, and Apple Vision Pro, owned by the Atlas Apps
LLC team (`VSK4YJB7D8`). [app-store/listing.md](app-store/listing.md) has the text for every field.

## Once

1. In [App Store Connect](https://appstoreconnect.apple.com), signed in as the Atlas Apps account,
   accept any pending agreement under Business.
2. Go to **Apps > + > New App**. Select macOS, iOS and visionOS, and enter the name, language, bundle
   ID (`us.atlasapps.apps.tablet`) and SKU from the listing. Building the packages below registers
   the bundle ID, so it's in the menu.
3. Fill in App Information, Pricing and Availability, and App Privacy.

## Each version

1. Set `MARKETING_VERSION` in `Config/Project.xcconfig`. For another build of the same version,
   pass a higher `--build-number`.
2. Build with a release version of Xcode. App Store Connect rejects builds from a beta.

   ```sh
   export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
   Scripts/release/appstore.sh --team VSK4YJB7D8            # packages in .build/release/appstore
   Scripts/release/appstore.sh --team VSK4YJB7D8 --upload   # or send them to App Store Connect
   ```

   Signing is automatic, with the account in Xcode > Settings > Apple Accounts.
   These builds send usage data; see [0019](decisions/0019-usage-data.md). TelemetryDeck marks what
   comes from TestFlight.
3. Try the uploaded builds in TestFlight, above all on a real iPhone and Apple Vision Pro.
4. For each platform, add the screenshots and text, choose the build, and enter the review notes.
5. Click **Add for Review**, then **Submit for Review**.

## Screenshots

With a simulator booted and a Debug build for it:

```sh
Scripts/release/screenshots.sh <simulator ID> <path to Tablet.app> <folder>
```

It opens the sample database in each view. Rotate the iPad simulator to landscape first.
