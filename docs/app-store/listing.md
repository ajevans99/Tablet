# App Store listing

What to enter in App Store Connect. The Mac, iPhone and iPad, and Apple Vision Pro versions share
one app record. [docs/app-store.md](../app-store.md) has the steps.

Draft translations for five other locales are in [localizations](localizations/README.md).

| Field | Value |
|---|---|
| Name | Tablet: SQLite Browser |
| Subtitle | See what’s in your database |
| Bundle ID | `us.atlasapps.apps.tablet` |
| SKU | `tablet` |
| Primary language | English (U.S.) |
| Category | Developer Tools; secondary: Productivity |
| Price | Free |
| Copyright | 2026 Atlas Apps LLC |
| Privacy policy | https://ajevans.dev/tablet/privacy/ |
| Support URL | https://ajevans.dev/tablet/support/ |
| Marketing URL | https://ajevans.dev/tablet/ |
| License | Apple’s standard license agreement |

## Promotional text

Open a SQLite database and see what’s inside. Browse millions of rows, follow foreign keys, and write SQL in a free, native app.

## Keywords

sql,sqlite3,db,viewer,query,table,schema,core data,swiftdata,developer,csv,json,data,wal,reader

## Description

The same for every platform, except the last section, which is for the Mac only.

```text
Tablet shows you what’s in a SQLite database. Browse huge tables, follow the connections between them, and answer questions with SQL, all in a native app.

BROWSE
• Scroll through tables with millions of rows.
• Sort by any column, or filter with conditions such as amount > 100.
• Tell numbers, text, NULLs, and binary data apart at a glance.
• Read JSON, images, property lists, and dates in the inspector.

FOLLOW THE CONNECTIONS
• Jump from a foreign key to the row it refers to, and back.
• See which rows refer to the one you’re on.
• Lay out every table and its keys in a diagram.

ASK QUESTIONS
• Describe the rows you want, and Apple Intelligence writes the SQL on your device.
• Write your own SQL with syntax coloring and name completion.
• Sort, filter, and export the results like any table.
• See a column’s range, average, most common values, and a histogram.

MADE FOR DEVELOPERS
• Core Data and SwiftData stores show your entity and attribute names, with readable dates.
• Compare two databases to check a migration.
• Watch rows update as another app changes them.
• Export to CSV, TSV, or JSON.
• Count, query, and export from Shortcuts.

PRIVATE
Your databases never leave your device unless you share them. Tablet has no accounts or ads, and it’s open source. It shares basic usage data that doesn’t identify you, and you can turn that off in Settings.

Tablet can’t edit databases or open encrypted ones.
```

Add on the Mac:

```text
ON THE MAC
• Open databases from your apps in the iOS Simulator.
• Preview a database in Finder with Quick Look.
• Let an AI assistant on your Mac read the databases you have open. This is off until you turn it on.
```

## What’s New

The first version needs none.

## App privacy

Answer **Yes, we collect data from this app**, for the usage data in
[0019](../decisions/0019-usage-data.md), then add two types:

| Data type | Purpose | Linked to the user | Used for tracking |
|---|---|---|---|
| Identifiers > Device ID | Analytics | No | No |
| Usage Data > Product Interaction | Analytics | No | No |

## Age rating

Answer No or None to everything. Tablet shows only the user’s own files.

## Export compliance

The builds set `ITSAppUsesNonExemptEncryption` to `NO`, so App Store Connect doesn’t ask. Tablet
uses only hashing and an access token, plus the HTTPS the system provides.

## Review notes

Use a contact name and phone number you can answer. No sign-in is needed.

```text
Tablet is a viewer for SQLite database files. No account is needed.

PURPOSE AND AUDIENCE
Tablet is for software developers, and for anyone who works with data in SQLite files. Many apps store their data in SQLite, but the files can’t be read without a tool. Tablet shows what’s in one: people browse and filter its tables, follow the links between them, run SQL queries, and export rows. It opens files read-only, so looking at a database can’t change it.

HOW TO TRY IT
A sample database is built in, so no files or sign-in are needed.
• Mac, iPhone, iPad: choose Open Sample Database when Tablet opens.
• Apple Vision Pro: in the document browser, open Bookshop in On My Apple Vision Pro > Tablet.

Then:
1. Choose the books table to see its rows. Type in the filter field to narrow them.
2. Select a value in the author_id column and choose the arrow beside it to go to that author.
3. Open the inspector (the info button) to see the selected row’s values.
4. Switch between Data, Structure and Diagram in the toolbar. On iPhone, they’re in the More menu.
5. Choose New Query, enter SELECT * FROM best_sellers; and choose Run.
6. To save rows as CSV, TSV or JSON, choose Export Rows: in the File menu on Mac, or the More menu elsewhere.

You can also open any SQLite file of your own from Files or Finder.

EXTERNAL SERVICES
• TelemetryDeck (nom.telemetrydeck.com) receives usage data, such as which features are used. It’s the only service Tablet sends data to. To turn it off, use Share Usage Data in Settings. Nothing from a database is sent.
• Apple Intelligence can write a query from a description, using Apple’s on-device model. It’s optional, and needs a device with Apple Intelligence turned on.
• There are no sign-in, payment or advertising services, and no other AI services.

Mac only: the com.apple.security.network.server entitlement is for an optional Model Context Protocol server, which lets AI assistants on the same Mac read the databases that are open. It is off by default (Settings > MCP Server), listens only on 127.0.0.1, and requires an access token.

Mac only: File > Open from Simulator lists databases in the iOS Simulator’s folder. The user grants access to that folder in an open panel. It is empty on a Mac without Xcode.

REGIONS
Tablet has the same features and content in every region. Only Apple Intelligence varies, because Apple decides where and in which languages it’s available.

REGULATED INDUSTRIES AND THIRD-PARTY MATERIAL
Tablet isn’t for a regulated industry, and contains no protected third-party material. The sample database lists the titles and authors of real books, but none of their text, with invented customers and orders. Tablet’s open-source components and their licenses are listed in the app: in About Tablet on Mac, or Settings > Acknowledgements elsewhere.

PURCHASES
Tablet is free. It has no In-App Purchases, subscriptions or paid content.
```

## Screenshots

`Scripts/release/screenshots.sh` takes them for iPhone, iPad and Apple Vision Pro.

| Platform | Size |
|---|---|
| Mac | 2880 × 1800 |
| iPhone 6.9-inch | 1320 × 2868 |
| iPad 13-inch | 2752 × 2064 |
| Apple Vision Pro | 3840 × 2160 |

In this order: data, inspector, query, describe, diagram, statistics, structure.
