# Setting up an iPhone or iPad with ios-setup

`ios-setup` brings a new or wiped iPhone or iPad back to your setup from a
Mac, over a USB cable. You describe what the device should have in a JSON file,
the manifest. A run sends your configuration profiles, signs and installs your
own apps, writes the Home Screen layout, sets per-app notification and Mail
options, and lists what is left for you to do by hand.

The command is:

```sh
ios-setup
```

To see what it would do without changing any setting on the device:

```sh
ios-setup --dry-run
```

A dry run still reads the device over USB. It does not start WebDriverAgent:
for notifications and Mail it says how many apps or options it would look at.
To read what each of those would change, which opens pages in Settings (and
Mail on the Mac, to list your accounts), ask for that stage:
`ios-setup notifications apply --dry-run` or `ios-setup mail --dry-run`.

`ios-setup` is on your `PATH` on a Mac that runs fleet with the toggle on. From
a plain clone of the repository, use `python3 scripts/ios-setup.py` wherever
this page says `ios-setup` (see [Using it without
fleet](#using-it-without-fleet)).

## What it can and cannot do

| Part | What ios-setup does | What it cannot do, and why |
| --- | --- | --- |
| Your own apps (`.ipa` files) | Signs them with your developer certificate and installs them over USB | Needs a certificate and a provisioning profile that names the device |
| App Store apps | Lists the missing ones with links, or installs them with `ipatool` if you opt in | No Apple tool installs them by script on a personal, unsupervised device. A backup restore also brings them back |
| Home Screen pages, Dock, folders | Captured to a file and written back | Gaps between icons and hidden pages are not part of what the device reads or writes |
| Home Screen widgets | A widget already on the device is moved to its place | A write does not create a widget: nobody has shown that it works |
| Today View, Lock Screen | Nothing | The device does not hand them over. Only a backup restores them |
| Configuration profiles | Sent to the device | You approve each one on the device. iOS allows no other way without supervision |
| Backup and restore | Encrypted backup packed into a folder you choose, and restore | A restore needs Find My off and replaces the data on the device |
| Per-app notification and background settings | Set through WebDriverAgent | Without WebDriverAgent you set them by hand. An app that has never asked to notify has no settings yet |
| Mail options | Set through WebDriverAgent | Swipe actions are not in Settings on iOS 27.4, so they stay manual |
| Mail accounts | Sent as a profile holding addresses and server names | Passwords are never carried. The device asks for each |
| Everything else | A checklist saying what to set, where and why | Face ID, Wallet cards, eSIM and most of Settings have no interface a tool can use |

## The files you create

What `ios-setup` declares lives in one folder of yours, the setup folder, and
the same folder serves every reset and every new device: connect the device,
trust the Mac and run `ios-setup` with it.

| File or folder | Required | Who writes it | Holds |
| --- | --- | --- | --- |
| The setup folder | Yes | You, or `capture` | The manifest and the layout files |
| `manifest.json` | Yes | `ios-setup capture`, then you | The apps, and every option |
| `layout-iphone.json`, `layout-ipad.json` | For the layout stage | `ios-setup capture` | One Home Screen |
| `.mobileconfig` profiles | No | Whoever issues them | Wi-Fi, VPN and similar |
| A folder of `.ipa` files | For your own apps | You | The apps to sign and install |
| A certificates folder | To sign apps | You | `.mobileprovision` files, and a `.p12` |
| A backup folder | For backup and restore | `ios-setup backup` | Encrypted backups |

[Where the manifest lives](#where-the-manifest-lives) says which folder is
used, and [The manifest](#the-manifest) and
[Home Screen layout](#home-screen-layout) give the two formats.

The certificates folder is `signing.certificates_dir`. On fleet, when the
manifest names none, it is `Documents/[90] System/Certificates` in iCloud
Drive, and `signing-import` loads the `.p12` from it.

```
Certificates/
  developer.p12                 the certificate and its key
  my-devices.mobileprovision    lists the device's UDID
Apps/
  FieldNotes.ipa
```

Two shipped files you do not edit: [`ios-setup.json`](../ios-setup.json) holds
the defaults your manifest is layered over, and
[`ios-checklist.json`](../ios-checklist.json) the settings checklist
(`settings.skip` and `settings.extra` change it).

## First run

Before you start:

1. Install the tools. On a fleet Mac the toggle does this; otherwise see
   [Using it without fleet](#using-it-without-fleet).
2. Connect the device by cable, unlock it and tap Trust.
3. Check the connection and the tools:

```sh
ios-setup doctor
```

### Capture the device you want to copy

```sh
ios-setup capture
```

This writes two files into the setup folder:

- `manifest.json`, with one entry for every app you installed. App Store apps
  are marked `appstore`, TestFlight builds `manual`, and everything else
  `custom`.
- `layout-iphone.json` or `layout-ipad.json`, the Home Screen.

Running `capture` again adds apps the manifest does not have yet, and removes or
replaces none. It identifies an app by `bundle_id`. If an entry of yours has no
`bundle_id` but has the same name as an app on the device, yours is kept and the
other is not added. The layout file is overwritten every time, hand edits
included. Before you capture a second device of the same kind, rename the first
layout file and point `layout` at it.

### Where the manifest lives

The first of these that is set wins:

1. `--dir <folder>` on the command line.
2. The `IOS_SETUP_DIR` environment variable.
3. `SC_IOS_SETUP_DIR` in `/etc/system-config/paths.env`, which fleet declares.
4. `~/.config/ios-setup`.

`ios-setup doctor` prints the folder in use. The manifest names what you have
on your phone, so keep it out of public repositories.

### Edit the manifest

Open `manifest.json` and:

- Remove apps a fresh device should not get.
- Give each `custom` app a `path`, or make sure an entry in `sources` or a
  folder in `ipa_dirs` provides it.
- Add `signing.certificates_dir` if you have any app to sign. `capture` does
  not add it. Without it, `IOS_SETUP_CERTIFICATES_DIR` is used, and on fleet
  the folder `signing-import` reads:

```json
{
  "signing": {
    "certificates_dir": "${ICLOUD}/Certificates"
  }
}
```

That block is a key to merge into your manifest, not a whole manifest. On a
fleet Mac the value can be `"${SC_SIGNING_CERTIFICATES_DIR}"`.

### Run it on the new device

```sh
ios-setup --dry-run
ios-setup
```

Stages run in this order: `profiles`, `apps`, `eider`, `layout`, `settings`,
`mail`. A stage that fails is reported and the later ones still run. Fix the
problem and run again: what is already in place is not done twice.

Before the first stage a run says what it can see is missing: Developer Mode
off, no WebDriverAgent, an Eider too old to read the hand-over, or apps of
yours that no source and no folder has an `.ipa` for. It ends with one list,
"Still to do by hand".

The exit status is 0, 1, or 130 when you stop it. It is 1 when something
failed, and also when a real run left something you asked for undone: Eider did
not confirm the hand-over or is not there, an app of yours has no install file,
or an app did not get its notification settings. A dry run does not count these.

A layout can only place apps that are installed. After you install the listed
App Store apps by hand, write the layout again with `ios-setup --only layout`.

A run does not make a backup. `ios-setup backup` does.

### On a freshly erased iPhone

This order follows from what the code does. It has never been run from start to
end, on an erased phone or any other.

1. Before erasing: `ios-setup backup`, and move your eSIM or note how your
   carrier reissues it.
2. Set the phone up, connect it, tap Trust, turn on Developer Mode, and install
   [WebDriverAgent](#webdriveragent).
3. `ios-setup --fresh --dry-run`, and read what it says is missing. Then
   `ios-setup --fresh`, and answer yes to the Home Screen write.
4. Install the App Store and TestFlight apps it lists, add the widgets, then
   `ios-setup --only layout`.
5. Open the apps so that they ask to notify, then
   `ios-setup notifications apply`. Add `--turn-on --app NAME` for one you
   refused and want after all.
6. If no accounts profile arrived: `ios-setup mail send`.
7. `ios-setup checklist --walk`. If Eider did not answer, give it your sources
   and certificate by hand.

What has been run against a real phone (iOS 27.4, not erased): `status`,
`capture`, dry runs, starting WebDriverAgent, the notification settings, and
`notifications undo` for one app; and on an iPad (iPadOS 27.3), the
[Eider hand-over](#eider-hand-over) to an Eider that already had the
certificate. Never run against a device: signing and installing an `.ipa`,
writing the Home Screen, sending a profile, changing Mail options, backup and
restore, a first certificate import into an empty Eider, `ipatool`, the mark
described below, and anything else on an iPad.

#### Records of earlier runs

`~/.local/state/ios-setup/<udid>/` remembers which apps already have their
notification profile, what each was before, and which checklist items you
answered. An erase keeps the UDID, and no value the device reports is documented
to change with it, so `ios-setup` leaves an empty file, `ios-setup-mark-...`, in
the device's media folder.

The records are read by the settings stage of a full run, `notifications apply`
and `undo`, `checklist` and `status`. Before that they are set aside, and the
run says so, when:

- they have a mark and the device no longer has that file; or
- there is no mark to look for (or the folder cannot be listed), at least five
  apps are recorded and more than half of them are not on the device; or
- you pass `--fresh`.

Otherwise they are used, since the usual case is the phone you use every day. A
missing app or WebDriverAgent alone changes nothing. Records that no mark proves
are used too, and every such run says so and names `--fresh`. A mark is left
only when the run could mark everything it had written, so records from before
the mark existed never get one. If you put your apps back before the first run
after an erase, or fewer than five apps are recorded, only `--fresh` tells the
tool.

Set aside means renamed with a `.before-<time>` ending, never deleted; `status`
and a dry run rename nothing. A device restored from a backup may lose the file
as well: its apps are then visited again, which changes only what differs, and
`undo` starts over.

### Commands

| Command | Effect |
| --- | --- |
| `ios-setup` or `ios-setup apply` | The full run |
| `ios-setup capture` | Write a manifest and a layout from the connected device |
| `ios-setup status` or `ios-setup doctor` | Tools, manifest and what a run would do |
| `ios-setup add <what>` | Add an app: an App Store link, an `.ipa` path or address, or a bundle identifier |
| `ios-setup backup` | Make an encrypted backup and pack it into the backup folder |
| `ios-setup restore [--from <folder>]` | Restore a backup set |
| `ios-setup layout capture` | Save the Home Screen layout only |
| `ios-setup layout apply [<file>]` | Write a layout |
| `ios-setup layout restore <snapshot>` | Put back the layout saved before a write |
| `ios-setup notifications plan` | Show which profile each app gets and why |
| `ios-setup notifications apply` | Set them. `--all` revisits apps already set, `--app <id or name>` limits it, `--turn-on` also switches on an app that is off |
| `ios-setup notifications undo` | Put back what `apply` changed, for every app or for `--app` |
| `ios-setup checklist` | Show what is left. `--walk`, `--done`, `--skip-item`, `--reopen` |
| `ios-setup mail` | Carry over the Mac's Mail accounts and options |
| `ios-setup mail send` | Send the accounts profile even if the device already shows accounts |

| Option | Effect |
| --- | --- |
| `--dir <folder>` | Use the manifest in this folder |
| `--device <which>` | A UDID, the end of one, or a device name, when more than one device is connected |
| `-n`, `--dry-run` | Say what would happen instead of doing it |
| `-y`, `--yes` | Skip the question before a layout write and the App Store check after the first install |
| `--only <stage>` | Run only this stage. Repeatable. For `apply` |
| `--skip <stage>` | Leave this stage out. Repeatable. For `apply` |
| `--update` | Also update your own apps that have a newer version. For `apply` |
| `--fresh` | The device was erased: do not use the [records of earlier runs](#records-of-earlier-runs). For `apply` |

`--yes` does not answer two questions: a restore asks you to type the device's
name, and turning on backup encryption asks for a yes. Without a terminal,
every question is answered no.

With `--dry-run`, the `checklist` command records nothing.

Adding apps without editing the file:

```sh
ios-setup add "https://apps.apple.com/app/id123456789"
ios-setup add ~/Downloads/Example.ipa --name "Example" --devices iphone
ios-setup add com.example.player
```

An `.ipa` under iCloud Drive, the setup folder or your home folder is stored as
`${ICLOUD}`, `${SETUP_DIR}` or `${HOME}` plus the rest of the path. Adding a
name that already exists replaces that entry.

## The manifest

### Layers

Three layers are merged, each over the one before:

1. `ios-setup.json`, shipped with the repository.
2. Your `manifest.json`.
3. The one `devices.<label>` block that matches the connected device.

Objects merge key by key. A list or a single value replaces what was there, so
a `profiles`, `settings.skip` or `settings.extra` list in a device block
replaces yours rather than adding to it.

`null` removes a key inside an object, for example an app or a category rule.
It does not work on a top-level key: `"layout": null` is refused. It removes
the key rather than restoring a built-in value, so do not use it to reset a
number such as `backup.part_size_mb`.

Any key that starts with `_` is a comment and is dropped.

An unknown key at the top level, in a device block or in an app entry is an
error. A misspelled key inside `backup`, `signing`, `eider`, `settings`,
`mail` or `appstore` is ignored without a message.

### Top-level keys

| Key | Type | Default | Holds |
| --- | --- | --- | --- |
| `version` | number | `1` | The format version. Only 1 is read |
| `apps` | object | `{}` | Name to app entry |
| `appstore` | object | see below | How App Store apps are handled |
| `sources` | list of `https` addresses | `[]` | AltStore-format sources |
| `ipa_dirs` | list of folders | `[]` | Folders searched for `.ipa` files |
| `signing` | object | see below | Certificate and profiles |
| `eider` | object | see below | Hand-over to Eider |
| `layout` | object | `{}` | Device label or class to layout file |
| `layout_options` | object | see below | Layout writing |
| `profiles` | list | `[]` | Configuration profiles to install |
| `backup` | object | see below | Backup folder and retention |
| `settings` | object | see below | Checklist, notifications, WebDriverAgent |
| `mail` | object | see below | Mail accounts and options |
| `devices` | object | `{}` | Per-device blocks |

### apps

Each entry is an object, or a string as shorthand:

| String | Read as |
| --- | --- |
| `https://apps.apple.com/.../id123456789` | `source: appstore` with that `id` |
| `https://example.com/App.ipa` | `source: url` |
| `${ICLOUD}/Apps/App.ipa` or any other path ending `.ipa` | `source: ipa` |
| `com.example.app` | `source: custom` with that `bundle_id` |

A `url` entry without a `bundle_id` is downloaded on every run, because only
the file itself says which app it is; it is then installed if the device does
not have that version. Give it a `bundle_id` (the object form) and a run that
finds the app installed downloads nothing.

| Field | Meaning | Default |
| --- | --- | --- |
| `source` | `appstore`, `ipa`, `url`, `source`, `custom` or `manual` | From the other fields: `path` means `ipa`, `url` means `url`, `id` means `appstore`, otherwise `custom` |
| `bundle_id` | The app's identifier. Required for `source` and `custom` | Read from the file for `ipa`, looked up for `appstore` |
| `id` | The App Store number, as a number. `appstore` needs `id` or `bundle_id` | None |
| `path` | The `.ipa` file. Required for `ipa` | None |
| `url` | An `https` address. Required for `url` | None |
| `sha256` | 64 hexadecimal characters, checked against a download. A local file is not checked | None |
| `devices` | List of `iphone`, `ipad` or device labels | Every device |
| `sign` | `"auto"`, `true` (always sign) or `false` (never) | `"auto"` |
| `listed_as` | For `source` and `custom`: which build to take when a source lists several under one identifier. Dotted versions in the name are ignored, so `"Tube (Plus 1.1)"` also takes `Tube (Plus 1.2)` | Any name |
| `source_url` | For `source` and `custom`: take it from this one of your `sources` only | Any source |
| `notify` | A notification profile name. Needs `bundle_id` in the same entry, or it is ignored | None |
| `note` | Shown for a `manual` app | `installed by hand` |
| `name` | Name used in messages | The entry's key |

What each source means:

| Source | Where the app comes from |
| --- | --- |
| `appstore` | The App Store (see [App Store apps](#app-store-apps)) |
| `ipa` | The file at `path` |
| `url` | The file at `url` |
| `source` | The newest version listed in `sources`; the first listed where several have it |
| `custom` | The newest of what `sources` list and what `ipa_dirs` hold. A source wins a tie |
| `manual` | Nowhere. It is listed for you to install |

### appstore

| Field | Default | Meaning |
| --- | --- | --- |
| `method` | `"none"` | `"none"` or `"ipatool"` |
| `country` | `"us"` | Storefront used to look apps up, including their category |
| `canary` | `true` | Install one app first and ask whether it opened |
| `parallel` | `3` | Downloads at once |

### signing

| Field | Default | Meaning |
| --- | --- | --- |
| `certificates_dir` | `IOS_SETUP_CERTIFICATES_DIR`, then fleet's `SC_SIGNING_CERTIFICATES_DIR` | Folder of `.mobileprovision` files (and the `.p12` for Eider) |
| `identity` | none | Limit signing to one identity: its SHA-1, or its exact name in the keychain |
| `profile` | none | Use this one profile file instead of searching the folder |
| `extensions` | `"keep-covered"` | Keep app extensions a profile covers, or `"remove"` to remove all, including a watch app |

### eider

| Field | Default | Meaning |
| --- | --- | --- |
| `handover` | `false` | Hand the setup to Eider |
| `bundle_id` | `"io.github.ayush5harma.EideriOS"` | Eider's identifier on your device |
| `pairing_file` | none | A pairing file to include |
| `certificate` | `{}` | `p12` and `provision` paths, when the folder does not decide them |

### layout and layout_options

`layout` maps a device label, or `iphone` or `ipad`, to a layout file. A
relative path is relative to the setup folder. A label wins over a class.

```json
{
  "layout": {
    "iphone": "layout-iphone.json",
    "ipad": "layout-ipad.json"
  }
}
```

| `layout_options` field | Default | Meaning |
| --- | --- | --- |
| `create_widgets` | `false` | Try to create a widget the device does not have. Untested: leave it off |

### backup

| Field | Default | Meaning |
| --- | --- | --- |
| `dir` | none | Backup folder. Falls back to `IOS_SETUP_BACKUP_DIR`, then `SC_IOS_BACKUP_DIR` |
| `keep` | `1` | Finished backups kept per device. At least 1 |
| `keep_local` | `false` | Keep the staged copy on the Mac, so the next backup is incremental |
| `part_size_mb` | `2048` | Size of each packed part |
| `system` | `true` | Restore system files |
| `settings` | `true` | Restore settings |

### settings

| Field | Default | Meaning |
| --- | --- | --- |
| `builtin_checklist` | `true` | Include the shipped checklist |
| `checklists` | `[]` | More checklist files |
| `extra` | `[]` | More checklist items |
| `skip` | `[]` | Item or group ids to leave out |
| `notifications` | off | See [Notification profiles](#notification-profiles) |
| `automation.wda_bundle_id` | `com.facebook.WebDriverAgentRunner.xctrunner` | The installed WebDriverAgent runner |
| `automation.labels` | `{}` | Settings labels for another language |

### mail

| Field | Default | Meaning |
| --- | --- | --- |
| `enabled` | `false` | Run the mail stage in a full run. `ios-setup mail` runs either way |
| `accounts` | `true` | Build the accounts profile |
| `mirror` | `true` | Copy the Mac's explicit Mail preferences |
| `skip` | `[]` | Addresses to leave out |
| `settings` | `{}` | Switch label to `true` or `false` |
| `choices` | `{}` | Row label to the value to pick |

### devices

Each block has a label of your choice, a `match`, and any top-level key except
`version` and `devices`.

```json
{
  "devices": {
    "daily": {
      "match": { "udid": "00000000-0000000000000001" },
      "backup": { "keep": 2 }
    },
    "spare": {
      "match": { "name": "My iPhone" }
    },
    "tablet": {
      "match": { "class": "ipad" }
    }
  }
}
```

A `udid` match beats a `name` match, which beats a `class` match, and only one
block applies. Two matching blocks of the same kind are an error. When a `match`
has a `udid`, its other fields are not looked at.

`pymobiledevice3 usbmux list` prints the full UDID and name of a connected
device.

### Paths and variables

Paths may use `${NAME}` and a leading `~`. A relative path is relative to the
setup folder.

| Variable | Value |
| --- | --- |
| `${HOME}` | Your home folder |
| `${ICLOUD}` | The root of iCloud Drive on this Mac |
| `${SETUP_DIR}` | The folder the manifest is in |
| `${SC_...}` | Any value fleet declares in `/etc/system-config/paths.env` |

Your shell's other environment variables are not available. A name that is not
declared is an error, never an empty string. For an app's `path`, that app is
listed as yours to install with the reason; elsewhere the stage fails.

Variables work in app `path`, `ipa_dirs`, `signing.certificates_dir` and
`signing.profile`, `eider.certificate` and `eider.pairing_file`, `layout`
files, `profiles`, `backup.dir` and `settings.checklists`. They do not work in
addresses.

### A complete example

Every name and path here is made up. Change them to yours.

```json
{
  "version": 1,
  "apps": {
    "Example Reader": "https://apps.apple.com/app/id123456789",
    "Example Bank": {
      "source": "appstore",
      "bundle_id": "com.example.bank",
      "notify": "alerts"
    },
    "Field Notes": "${ICLOUD}/Apps/FieldNotes.ipa",
    "Example Player": {
      "source": "source",
      "bundle_id": "com.example.player",
      "devices": ["iphone"]
    }
  },
  "sources": ["https://example.com/apps.json"],
  "signing": {
    "certificates_dir": "${ICLOUD}/Certificates"
  },
  "layout": {
    "iphone": "layout-iphone.json",
    "ipad": "layout-ipad.json"
  },
  "profiles": ["${SETUP_DIR}/wifi.mobileconfig"],
  "backup": {
    "dir": "${ICLOUD}/iOS Backups",
    "keep": 2
  },
  "settings": {
    "notifications": {
      "enabled": true,
      "apps": {
        "com.example.chat": "alerts"
      },
      "categories": {
        "News": "quiet"
      }
    }
  },
  "mail": {
    "enabled": true,
    "skip": ["old-account@example.com"],
    "settings": {
      "Ask Before Deleting": true
    },
    "choices": {
      "Undo Send Delay": "30 Seconds"
    }
  },
  "devices": {
    "tablet": {
      "match": { "class": "ipad" },
      "apps": {
        "Sketch Pad": "${ICLOUD}/Apps/SketchPad.ipa",
        "Field Notes": null
      },
      "settings": {
        "notifications": {
          "default": "off"
        }
      }
    }
  }
}
```

### Configuration profiles

`profiles` takes `.mobileconfig` files, signed or not. An entry is a path, or
an object that limits it to some devices:

```json
{
  "profiles": [
    "${SETUP_DIR}/wifi.mobileconfig",
    { "path": "${SETUP_DIR}/vpn.mobileconfig", "devices": ["iphone"] }
  ]
}
```

A profile whose `PayloadIdentifier` is already on the device is left alone, even
if the file has changed. To replace it, remove it on the device first.

For each missing profile, open Settings > General > VPN & Device Management >
Downloaded Profile > Install. iOS holds one pending profile at a time and
forgets one that is not approved within eight minutes, so `ios-setup` sends one,
waits for you, then sends the next. If you do not approve in time, the rest are
left for the next run. An unattended run sends the first missing profile and
does not wait.

## Apps

An app already on the device, matched by identifier, is left alone. `--update`
installs a newer version from an `ipa` file or a source. It does not check
`url` entries or update App Store apps.

### Where your own apps come from

A source is a JSON file in the AltStore format, served over `https`, at most
64 MB. When a source publishes a SHA-256 for a download, the file must match it
or it is not installed. When it publishes none, the file is not checked.

`ipa_dirs` are searched up to three folders deep, and only `custom` apps use
them.

Downloads are kept in `~/.cache/ios-setup/ipas`. A download with no `sha256` is
reused for the same address; delete the folder to fetch it again.

### Signing

You need two things from your Apple developer account:

- A signing certificate with its private key in your login keychain. Without
  fleet, double-click the `.p12` to import it. On fleet, `signing-import` loads
  it from the certificates folder, and `ios-setup` calls it if it cannot find
  the identity.
- A provisioning profile (`.mobileprovision`) in `signing.certificates_dir`, or
  named in `signing.profile`, that includes the device's UDID.

With `"sign": "auto"`, an app whose embedded profile already covers this device
and has not expired is installed as it is. Any other app is re-signed with a
profile that has not expired, names this device, covers the app's identifier
and was issued for a certificate in your keychain. An exact identifier beats a
wildcard, then the latest expiry wins. If no profile fits, the error says why
for each one.

App extensions that no profile covers are removed, with a warning, because iOS
refuses the whole install otherwise.

The signature lasts as long as the profile. `ios-setup` does not re-sign an app
that is already installed when its profile expires: it counts the app as
present.

### Installing

Your own apps are installed with the first of these that works:
`pymobiledevice3`, `ideviceinstaller`, `go-ios`, then Apple's `devicectl`. App
Store downloads try `ideviceinstaller`, `pymobiledevice3`, then `go-ios`. After
each attempt `ios-setup` asks the device what is installed. A tool that reports
success is not taken as proof.

Development-signed apps need Developer Mode on the device: Settings > Privacy &
Security > Developer Mode.

## App Store apps

By default `ios-setup` does not install them. It lists each missing one with its
App Store link. If you restore a backup, iOS downloads them itself.

You can opt in to `ipatool`, a third-party command line client for the App
Store. It signs in with your Apple Account, downloads each app as an `.ipa`, and
`ios-setup` installs it over USB.

It is off by default because it is a third party driving Apple's store with
your account's password, and some of its users report their account being
disabled afterwards
([ipatool issue 584](https://github.com/majd/ipatool/issues/584),
[issue 627](https://github.com/majd/ipatool/issues/627); cause unproven, read
2026-12-25). Decide with that in mind.

To turn it on, add this to your manifest:

```json
{
  "appstore": { "method": "ipatool", "country": "us" }
}
```

Sign in once:

```sh
ipatool auth login --email owner@example.com
```

Then run `ios-setup --only apps`. An app your account does not have yet is
requested for it as part of the download.

Whether an installed app opens depends on the device being signed in to the
same Apple Account in the App Store, and only opening it shows that. So the
first run installs one app and asks whether it opened without asking for your
password. Say yes and the rest follow, and later runs for that device do not
ask. Say no, or run without a terminal, and it stops after the one app.

Why other routes do not replace this on a personal phone:

- `cfgutil install-app`, from Apple Configurator, takes the path of an app you
  already have. It has no command that downloads from the App Store. The Apple
  Configurator window can add apps you own after you sign in, but you do that
  by hand.
- Device management (MDM) on an unsupervised device still asks you to accept
  each install, and needs a management service that your phone is enrolled in.
  Installing without the prompt needs supervision, which Apple describes setting
  up on a new or erased device.

## Eider hand-over

[Eider](https://github.com/ayush5harma/eider) installs and updates sideloaded
apps on the device itself. After the Mac has installed your apps, `ios-setup`
can give Eider what it needs to carry on alone.

```json
{
  "apps": {
    "Eider": "${ICLOUD}/Apps/Eider.ipa"
  },
  "sources": ["https://example.com/apps.json"],
  "eider": { "handover": true }
}
```

Eider must be installed, so list it in `apps`. It is installed first. What is
handed over:

- Your `sources`.
- The signing certificate (`.p12`), its password and a provisioning profile.
- The pairing file, if `eider.pairing_file` is set.
- Which installed app came from which source, so Eider follows its updates.

The `.p12` is `eider.certificate.p12`, or the only `.p12` in the certificates
folder. The profile is `eider.certificate.provision`, or an unexpired one that
names the device, preferring a wildcard. The password is found as described
under [Passwords](#passwords). If any of these is missing, the rest is still
handed over and the reason is printed.

It all travels in one file, `EiderSetup.json`, copied into Eider's Documents
over USB. The file holds your certificate and its password. On the Mac it
exists only in a private temporary folder for the seconds the copy takes. On
the device it stays until Eider next launches, which deletes it whether or not
the import worked. `ios-setup` then starts Eider, ending a copy that is already
open so that it reads the file, and waits up to two minutes for the answer,
`EiderSetup.result.json`, which holds no secret. Eider answers after it has
fetched the sources, so the wait depends on the network. If no answer arrives,
open Eider yourself.

Eider 0.2.3 reads this file; releases up to 0.2.2 do not. A build of Eider's
main branch made before 0.2.3 reads it under the number 0.2.2, so for that
number `ios-setup` says which version it saw and hands the file over anyway.

Run on 29 December 2026 against an iPad (iPadOS 27.3) with Eider 0.2.3:
`ios-setup --only eider` added 6 sources, found 6 already there and the
certificate already there, and was answered within 12 seconds. A first
certificate import into an empty Eider has not been run on a device.

Three things Eider needs for its Updates tab to follow an app: the source's
address written exactly as in `sources`, the app's bundle identifier unchanged
by signing, and the installed version. `ios-setup` passes all three, with the
name the source lists the app under. Add Eider's own source to `sources` if you
want Eider to update itself. Handing over a pairing file does not change
Eider's install method: choose Pairing in Eider's settings if you want updates
to install that way.

Every app on the device that one of your `sources` lists is handed over, also
when it was installed from an `.ipa` of your own. `ios-setup --only eider` does
the same for apps that are already there, so it can be run again at any time.

## Home Screen layout

Capture the layout, edit the file if you like, and write it to a device:

```sh
ios-setup layout capture
ios-setup layout apply --dry-run
ios-setup layout apply
```

A layout file lists the Dock and then each page. An item is an app identifier,
a folder, a widget or a stack:

```json
{
  "format": "ios-setup-layout",
  "version": 1,
  "dock": [
    "com.apple.mobilephone",
    "com.apple.mobilesafari",
    { "folder": "Chat", "pages": [["com.example.chat"]] }
  ],
  "pages": [
    [
      {
        "widget": {
          "app": "com.example.weather",
          "extension": "com.example.weather.widget",
          "kind": "Forecast",
          "size": "medium"
        }
      },
      "com.apple.mobilecal",
      { "folder": "Work", "pages": [["com.example.notes", "com.example.player"]] }
    ]
  ]
}
```

`capture` also writes web clips as `other` items. Keep them as they are.

### What a write does

A careless layout write can rearrange a phone badly, so `ios-setup` follows
fixed rules:

- It never sends back the list it read. A list write, even of an unchanged
  layout, moved 33 App Library apps onto one phone's Home Screen.
- Every installed app that the file does not place stays in the App Library.
- An app in the file that is not installed is left out and named. A folder left
  empty by this is not created.
- A widget is only moved. It matches when app, extension, kind and size are all
  the same. A missing one is listed for you to add by hand.
- A widget on the device that the file does not name is kept, on an extra page
  at the end, because leaving it out of a write deletes it with its
  configuration.
- The write is refused if an app is placed twice, an iPhone Dock holds more
  than four items, or there are more than 15 pages.
- The layout as it was is saved first.
- After the write the layout is read back and compared.

It asks before writing. `--yes` skips the question, and an unattended run
without `--yes` writes nothing.

### Put a layout back

Each write prints the path of its snapshot, under
`~/.local/state/ios-setup/<udid>/layout-snapshots`.

```sh
ios-setup layout restore ~/.local/state/ios-setup/00000000-0000000000000001/layout-snapshots/20261226-090000.json
```

The same rules apply, so a widget that has been deleted since is not recreated.

## Backup and restore

A backup is the only thing that returns app data, most of Settings, the Home
Screen with its gaps and hidden pages, the Today View and widget
configurations.

### Make one

Set `backup.dir` (or, on fleet, `SC_IOS_BACKUP_DIR` is declared for you), then:

```sh
ios-setup backup
```

The backup is made on the Mac's own disk first, in `~/.cache/ios-setup/backup`,
then packed into parts in `<backup folder>/<udid>/<date-time>/`. A cloud folder
is a poor place for a live backup, which is tens of thousands of small files
that a sync client uploads one by one and may refuse to read while it does. A
few large parts avoid that.

Each part has a SHA-256, and each is read back after it is written. The index,
`backup.json`, is written last. A folder without it is an unfinished copy, is
never restored from, and is not removed for you.

The Mac needs free space for the staged backup and for the parts. The parent of
the backup folder must already exist. Let your cloud client finish uploading
before relying on the copy from another Mac.

Once a new set is verified, older ones beyond `keep` are removed. With
`keep_local: false` the staged copy is deleted too, so the next backup is a full
one again.

Only encrypted backups are copied, because they hold the keychain, Health data
and every app's files. If encryption is off on the device, `ios-setup` asks
before turning it on with your stored password, and the device asks for its
passcode.

### Passwords

Two passwords may be needed:

| Name | What it is | Needed for |
| --- | --- | --- |
| `IOS_BACKUP_PASSWORD` | The device's backup encryption password | Turning encryption on, and every restore |
| `SIGNING_P12_PASSWORD` | The password of your `.p12` | The Eider hand-over |

Each is looked for in this order: an environment variable of that name, fleet's
encrypted secrets, the login keychain, then a prompt at the terminal. To store
one in the keychain (the command asks for the value):

```sh
security add-generic-password -s ios-setup -a IOS_BACKUP_PASSWORD -w
```

On a fleet Mac, to store one in fleet's secrets instead:

```sh
read -rs PW && printf '%s\n' "$PW" | secrets-edit --set-stdin IOS_BACKUP_PASSWORD; unset PW
```

If encryption was already on before you used `ios-setup`, store the password
you set then. Never put either password in the manifest.

### Restore

```sh
ios-setup restore --dry-run
ios-setup restore
```

This takes the newest set made from this device. If there is none, which is the
case for a new phone, it takes the newest set of any device. To choose one:

```sh
ios-setup restore --from "/Users/owner/Backups/iOS Devices/00000000-0000000000000001/20261226-090000"
```

A restore needs:

- Find My turned off on the device.
- The device unlocked, trusted and on iOS at least as new as the backup.
- The backup password.
- Free space on the Mac to unpack the set.
- You at a terminal, to type the device's name.

It replaces the data and settings on the device. The device restarts, then
downloads its App Store apps. An eSIM is never part of a backup.

## Settings

Settings are handled three ways:

1. What the device reports over USB is checked and stated: backup encryption,
   free storage, and whether it is backed up (iCloud Backup on, or a computer
   backup under 30 days old).
2. Per-app notification and background settings are set through
   [WebDriverAgent](#webdriveragent).
3. Everything else is a checklist.

### Notification profiles

Turn them on with `settings.notifications.enabled`. See the plan before you
apply it:

```sh
ios-setup notifications plan
ios-setup notifications apply --dry-run
ios-setup notifications apply
ios-setup notifications undo
```

`plan` only reads. `apply` works whether or not `enabled` is set. `undo` puts
back what `apply` changed.

The shipped profiles. An empty cell is a control the profile does not name,
and so does not touch:

| Profile | Allowed | Lock screen | Notification Center | Banners | Sounds | Badges |
| --- | --- | --- | --- | --- | --- | --- |
| `alerts` | yes | | | | | |
| `badges` | yes | no | no | no | no | yes |
| `quiet` | yes | no | | no | no | no |
| `off` | no | | | | | |

So the shipped profiles only quieten: `alerts` marks an app you rely on and
changes nothing about how it alerts, and `quiet` leaves the Notification
Center as it is. The one control they switch on is the badge of a `badges` app.
`keep` is built in and means leave the app alone. A call that arrives through
the system call screen (WhatsApp, FaceTime, Teams) rings whatever its app's
profile says.

#### An app that is off stays off

Notifications that are off for an app on the device are a choice somebody
made, so `apply` leaves that app off whatever its profile says, counts it, and
names it:

```
  3 changed, 40 already right, 28 off on the device and left off, ...
  left off, alerts: Example Bank, Example Air
  left off, quiet: 26 app(s)
```

Read the first of those lines: these are apps of a kind you may not want to
miss. To switch one on and give it its profile:

```sh
ios-setup notifications apply --turn-on --app "Example Bank"
```

`"turn_on": true` under `settings.notifications` does the same for every run.
The delivery of an app (immediate, or the scheduled summary) is never changed.

The first rule that applies decides an app's profile:

1. `notify` on the app's entry in `apps`.
2. `settings.notifications.apps`, by identifier.
3. `dock_folders`, for an app in a folder in the Dock. Shipped value: `badges`.
4. `categories`, by the app's App Store category.
5. `default`. Shipped value: `quiet`.

Apps that come with iOS are touched only when rule 1, 2 or 3 names them.

The shipped category rules:

| Profile | Categories |
| --- | --- |
| `alerts` | Finance, Food & Drink, Medical, Navigation, Travel |
| `badges` | Social Networking |
| `quiet` | Business, Developer Tools, Education, Health & Fitness, Lifestyle, Productivity, Shopping, Utilities, Weather |
| `off` | Books, Entertainment, Games, Graphics & Design, Magazines & Newspapers, Music, News, Photo & Video, Reference, Sports, Stickers |

The shipped file also names some apps whose category says the wrong thing: chat
and mail apps get `badges`, authenticators and Zoom get `alerts`. See
[`ios-setup.json`](../ios-setup.json).

To change the rules, or add a profile:

```json
{
  "settings": {
    "notifications": {
      "enabled": true,
      "default": "keep",
      "dock_folders": null,
      "profiles": {
        "deliveries": {
          "allow": true,
          "lock_screen": true,
          "notification_center": true,
          "banners": true,
          "sounds": false,
          "badges": false
        },
        "alerts": { "background_refresh": true }
      },
      "categories": {
        "News": "quiet",
        "Shopping": null
      },
      "apps": {
        "com.example.parcels": "deliveries",
        "com.google.Gmail": "keep"
      }
    }
  }
}
```

Here `"dock_folders": null` turns that rule off, and `"Shopping": null` lets
shopping apps fall to `default`.

A profile sets only the keys it has:

| Profile key | Switch in Settings |
| --- | --- |
| `allow` | Allow Notifications |
| `lock_screen` | Allow on Lock Screen |
| `notification_center` | Allow in Notification Center |
| `banners` | Allow as Banner |
| `sounds` | Sounds |
| `badges` | Badges |
| `show_on_mac` | Show on Mac |
| `background_refresh` | Background App Refresh |
| `live_activities` | Live Activities |

An app that has never asked to notify has no Notifications page yet. It is
counted, not recorded as done, and picked up by a later run after you have used
it. Apps already set are skipped unless their profile changes; `--all` checks
them again. After an erase the [records of earlier
runs](#records-of-earlier-runs) are not used. To redo one app:

```sh
ios-setup notifications apply --all --app com.example.parcels
```

An app does not have every control: one that never asked to play sounds has no
Sounds switch. A missing control is passed over. A pane with none of the
controls above is reported, because that means the labels are in another
language.

Leave the device alone while this runs, and keep it from locking: about seven
seconds an app. If it stops (the device locked, the cable moved), run the same
command again; it goes on from where it stopped.

#### Undo

Each control `apply` changes is recorded with the value it had, in
`~/.local/state/ios-setup/<udid>/notifications.json`. `undo` puts those values
back and forgets them:

```sh
ios-setup notifications undo --dry-run
ios-setup notifications undo --app Example
ios-setup notifications undo
```

The record holds the value from before the first change, so applying twice and
undoing once returns an app to how you had it. It lives on this Mac only.

#### Other languages

The labels above are what iOS 27.4 shows in English. If your device uses
another language, give its labels:

```json
{
  "settings": {
    "automation": {
      "labels": {
        "notifications_row": "Mitteilungen",
        "allow": "Mitteilungen erlauben",
        "badges": "Kennzeichen"
      }
    }
  }
}
```

The keys are the profile keys plus `notifications_row`. Copy each label exactly
from your own device; the German ones here only show the shape.

These cover the per-app pages. The Mail stage has some English labels that are
not configurable (see [Mail](#mail)).

### The checklist

```sh
ios-setup checklist
ios-setup checklist --walk
ios-setup checklist --done face-id wallet-cards
ios-setup checklist --skip-item standby
ios-setup checklist --reopen standby
```

Each item prints with its id in brackets, where to find it and why. `--walk`
asks about each in turn: done, skip or later. Answers are remembered per device
in `~/.local/state/ios-setup/<udid>/checklist.json`. Check the spelling of ids:
an unknown one is accepted and does nothing.

A few items are answered by the device itself (backup encryption, a current
backup, free storage). Such an item stays open while the device says it is not set,
whatever you recorded.

The shipped list is [`ios-checklist.json`](../ios-checklist.json), in these
groups: `recover`, `security`, `notifications`, `home`, `input`, `continuity`,
`icloud`, `shortcuts`, `performance`, `privacy`, `watch`, `ipad`.

To drop items or groups and add your own:

```json
{
  "settings": {
    "skip": ["watch", "standby"],
    "extra": [
      {
        "id": "focus-filters",
        "group": "notifications",
        "title": "Give the Work Focus its Mail and Calendar filters",
        "where": "Settings > Focus > Work > Focus Filters",
        "why": "A filter hides the other accounts while the Focus is on",
        "devices": ["iphone"]
      }
    ],
    "checklists": ["${SETUP_DIR}/my-checklist.json"]
  }
}
```

`builtin_checklist: false` leaves out the shipped list altogether.

A checklist file looks like this:

```json
{
  "format": "ios-setup-checklist",
  "version": 1,
  "groups": [
    { "id": "home-network", "title": "Home network" }
  ],
  "items": [
    {
      "id": "printer",
      "group": "home-network",
      "title": "Add the printer",
      "where": "Share sheet > Print",
      "why": "It is found only on the home network"
    }
  ]
}
```

| Item field | Meaning |
| --- | --- |
| `id` | Required. The first item with an id wins |
| `title` | Required |
| `group` | A group id |
| `where` | Where to find the setting |
| `why` | Why it matters |
| `devices` | `iphone` or `ipad`. Device labels do not work here |
| `probe` | `backup_encrypted`, `backed_up`, `icloud_backup` or `storage_headroom`, to let the device answer |

A file listed in `checklists` that does not exist is skipped without a message,
so check its path.

## Mail

```sh
ios-setup mail --dry-run
ios-setup mail
```

Set `mail.enabled` to include this in a full run.

### Accounts

The enabled accounts are read from Mail on the Mac. macOS asks once to let your
terminal control Mail. Each account is classified:

| Account | What the device gets |
| --- | --- |
| iCloud | Nothing. It arrives with the Apple Account |
| Gmail or Google Workspace | Google sign-in |
| Microsoft 365, Outlook.com, Hotmail, Live | Exchange with modern sign-in |
| Other IMAP | Server names and ports. The device asks for the password |
| POP, or anything else | Add it by hand |

Google and Microsoft accounts are recognised from the server or the address, so
check the classification printed for each account before approving.

The accounts go into one profile, "Mail accounts", holding addresses and server
names and no password. When you approve it, the device asks for each password or
opens the provider's sign-in page.

The device cannot be asked over USB which accounts it has, and sending a profile
to a phone whose accounts you added by hand would add each twice. So the profile
is sent automatically only when all of these hold:

- WebDriverAgent can read the number of accounts in Settings.
- The device shows fewer accounts than the Mac has.
- The profile is not already on the device.

Otherwise it says why, and `ios-setup mail send` sends it anyway. Without
WebDriverAgent you always need `mail send`. The same applies after you add an
account on the Mac, since the profile is already there.

The profile holds every account it can, not only the missing ones. If you added
some by hand, list their addresses in `mail.skip` first.

### Options

With `mail.mirror` on, a preference you have explicitly set on the Mac is copied
to the matching switch:

| Mac preference | Switch on the device |
| --- | --- |
| Organise by conversation | Organize by Thread |
| Newest message on top in a conversation | Most Recent Message on Top |
| Block remote content | Load Remote Images, inverted |

Set other rows yourself, keyed by the label shown in Settings > Apps > Mail.
`settings` is for switches, `choices` for rows that open a list:

```json
{
  "mail": {
    "enabled": true,
    "settings": {
      "Ask Before Deleting": true,
      "Load Remote Images": false
    },
    "choices": {
      "Undo Send Delay": "30 Seconds"
    }
  }
}
```

Copy labels and values exactly as the device shows them. Your `settings` win over
mirrored values.

The labels are those of iOS 27.4 in English. In another language you can give
your own labels in `settings` and `choices`, but the account count and the
mirrored switches use fixed English names, so set `mirror` to `false` and use
`mail send`.

Swipe actions have no row in Mail's settings on iOS 27.4. Set them by hand; the
shipped checklist has the item `mail-swipe` for it.

## WebDriverAgent

Three things were learned from the first runs on a real phone (iOS 27.4,
2026-12-26), and the code and its tests now hold them:

- A row with a switch is itself a switch as wide as the row. A tap on its
  middle lands on the label and changes nothing, so the nameless switch inside
  it is tapped.
- An alert-style button that is off reports no value, so its selected state is
  read.
- An app's page shows its title before its rows, so a missing row is believed
  only once the page has stopped growing.

Every control is read, tapped at most once in a run, and read again.
`test/ios-setup/wda.sh` runs all of it against a Settings app that does not
exist.

[WebDriverAgent](https://github.com/appium/WebDriverAgent) is the open-source
test runner that Appium uses to drive iPhones. `ios-setup` uses it to read and
set switches in Settings. It does not build or sign it: you install it once per
device with your own certificate.

1. On the device, turn on Settings > Privacy & Security > Developer Mode and
   restart.
2. On the Mac, clone it and open the project in Xcode:

   ```sh
   git clone https://github.com/appium/WebDriverAgent.git
   open WebDriverAgent/WebDriverAgent.xcodeproj
   ```

3. For the targets `WebDriverAgentLib` and `WebDriverAgentRunner`, choose your
   team under Signing & Capabilities. Give `WebDriverAgentRunner` a bundle
   identifier of your own, for example `com.example.WebDriverAgentRunner`.
4. Choose the `WebDriverAgentRunner` scheme and your device, then Product >
   Test. Stop it once it is running. It stays installed.
5. If iOS asks, trust your developer certificate under Settings > General >
   VPN & Device Management. Turn on Settings > Developer > Enable UI
   Automation.
6. Put the installed identifier, which ends in `.xctrunner`, in your manifest:

   ```json
   {
     "settings": {
       "automation": {
         "wda_bundle_id": "com.example.WebDriverAgentRunner.xctrunner"
       }
     }
   }
   ```

When needed, `ios-setup` forwards a port over USB and starts the runner with
Apple's `devicectl`. If that fails it tries `pymobiledevice3`, then `go-ios`,
both of which need a developer tunnel on iOS 17 and later. It stops the runner
when it has finished. The log is `~/.local/state/ios-setup/<udid>/wda.log`.

It never taps a screen position and never assumes which page is open. It finds a
control by type and label, reads it, taps only if the value is wrong, and reads
it again. A label it cannot find is reported, not guessed.

Without WebDriverAgent, or with the device locked, nothing in Settings is
changed. The run prints how many apps need notification settings (`ios-setup
notifications plan` lists them) and which Mail options to set by hand. These are
not added to `ios-setup checklist`, and the accounts profile is not sent unless
you use `ios-setup mail send`.

## Using it without fleet

You need a clone and Python 3. The `python3` from Apple's Command Line Tools
works.

```sh
git clone https://github.com/ayush5harma/fleet.git
python3 fleet/scripts/ios-setup.py doctor
```

To type `ios-setup`, add an alias to your shell's startup file, with the path of
your clone:

```sh
alias ios-setup='python3 "$HOME/fleet/scripts/ios-setup.py"'
```

| Tool | Needed for | Install |
| --- | --- | --- |
| `pymobiledevice3` | Required: everything that reads or writes the device | `uv tool install pymobiledevice3` or `pipx install pymobiledevice3` |
| `codesign`, `security`, `ditto`, `zip`, `tar`, `osascript`, `defaults` | Signing, profiles, backups, Mail | Part of macOS |
| `ideviceinstaller` | Second install tool | `brew install ideviceinstaller` |
| `ios` (go-ios) | Third install tool, and a way to start WebDriverAgent | From the go-ios project |
| `ipatool` | App Store apps, if you opt in | `brew install ipatool` |
| `iproxy` | Spare way to forward a port | `brew install libusbmuxd` |
| `xcrun devicectl` | Starting WebDriverAgent and Eider | Install Xcode |

Each tool is looked for in this order:

1. `IOS_SETUP_<NAME>`, a path to that one tool, for example
   `IOS_SETUP_PYMOBILEDEVICE3`. If it is set and not executable, the tool counts
   as missing.
2. The folders in `IOS_SETUP_TOOL_PATH`.
3. `PATH`.

Layout writes and backups also need the Python that `pymobiledevice3` is
installed in. It is read from the first line of the `pymobiledevice3` script,
which works for `uv tool` and `pipx`. Otherwise set `IOS_SETUP_PMD3_PYTHON`.

Without fleet there are no `SC_` paths, so set `backup.dir` and
`signing.certificates_dir` in the manifest. Passwords come from the environment,
the keychain or a prompt.

## Using it with fleet

Turn on the toggle in your host's file and switch:

```nix
{
  sc.features.iosSetup = true;
}
```

The shipped `personal` role turns it on already. It puts `ios-setup` in
`~/.local/bin` and installs `libimobiledevice`, `libusbmuxd`,
`ideviceinstaller`, `go-ios` and `ipatool`. With `toolsUpdate` on,
`pymobiledevice3` is installed too; otherwise install it yourself.

Two options move the folders:

```nix
{
  sc.iosSetup.dir = "/Users/owner/Documents/iOS Setup";
  sc.iosSetup.backupDir = "/Users/owner/Backups/iOS Devices";
}
```

| Option | Declared as | Default when unset |
| --- | --- | --- |
| `sc.iosSetup.dir` | `SC_IOS_SETUP_DIR` | `Documents/[90] System/iOS Setup` in iCloud Drive |
| `sc.iosSetup.backupDir` | `SC_IOS_BACKUP_DIR` | `[05] Backups/[02] iOS Devices` in this Mac's Google Drive. No default on a Mac whose Drive is the work account's |

Fleet also declares `SC_SIGNING_CERTIFICATES_DIR`, the folder `signing-import`
reads. `ios-setup` uses it when the manifest has no `signing.certificates_dir`,
so on fleet there is nothing to add.

## Environment variables

| Variable | Effect |
| --- | --- |
| `IOS_SETUP_DIR` | The setup folder, when `--dir` is not given |
| `IOS_SETUP_DEVICE` | The device to use, when `--device` is not given |
| `IOS_SETUP_BACKUP_DIR` | Backup folder, when the manifest has no `backup.dir` |
| `IOS_SETUP_CERTIFICATES_DIR` | Folder of the signing certificate and profiles, when the manifest has no `signing.certificates_dir` |
| `IOS_SETUP_BASE` | Another base file instead of the shipped `ios-setup.json` |
| `IOS_SETUP_STATE_DIR` | State: snapshots, answers, logs. Default `~/.local/state/ios-setup` |
| `IOS_SETUP_CACHE_DIR` | Downloads and staged backups. Default `~/.cache/ios-setup` |
| `IOS_SETUP_TOOL_PATH` | Folders searched for tools before `PATH` |
| `IOS_SETUP_<NAME>` | Path of one tool, for example `IOS_SETUP_IPATOOL`, or `IOS_SETUP_IOS` for go-ios |
| `IOS_SETUP_PMD3_PYTHON` | The Python that `pymobiledevice3` runs in |
| `IOS_SETUP_WDA_URL` | A WebDriverAgent that is already running, as `http://127.0.0.1:<port>`. It is used as it is, and neither started nor shut down |
| `IOS_SETUP_CLOUD_WAIT` | Seconds to wait for a file a cloud client has not put on this Mac yet. Default: from the file's size |
| `IOS_SETUP_OFFLINE` | `1` stops source reads and App Store lookups. Cached lookups are still used |
| `IOS_SETUP_NO_SECRET_STORES` | `1` skips fleet's secrets and the keychain |
| `IOS_SETUP_ALLOW_FILE_URLS` | `1` allows `file:` addresses in downloads. For the test suite |
| `IOS_BACKUP_PASSWORD`, `SIGNING_P12_PASSWORD` | A password for one run |
| `SC_PATHS_ENV` | Another file instead of `/etc/system-config/paths.env` |
| `SC_IOS_SETUP_DIR` | Setup folder, read from `paths.env` |
| `SC_IOS_BACKUP_DIR` | Backup folder, read from `paths.env` |
| `SC_SIGNING_CERTIFICATES_DIR` | Passed to `signing-import`; usable as `${...}` in the manifest |
| `SSL_CERT_FILE`, `NIX_SSL_CERT_FILE` | Certificate bundle for a Python that has none |

## Troubleshooting

### No device found

Use a cable that carries data, unlock the device, and run `ios-setup doctor`.
`pymobiledevice3 usbmux list` shows what the Mac sees. With more than one device
connected, name one with `--device`. A device paired for Wi-Fi sync can be
listed without a cable; use the cable anyway, since large installs and restores
stall over the network.

### Trust dialog

Unlock the device, tap Trust and enter the passcode. If the dialog does not
appear, unplug and plug in again.

### Locked device

Keep it unlocked during installs, backups and Settings changes. Setting
Auto-Lock to a longer time for the run helps. If it locks during the
notification stage, unlock it and run `ios-setup notifications apply` again.

### Developer Mode

`ios-setup doctor` reports it. Turn it on in Settings > Privacy & Security >
Developer Mode and restart. It is needed for development-signed apps and for
WebDriverAgent.

### A profile was not approved in eight minutes

iOS has discarded it. Run `ios-setup --only profiles` again with the device in
your hand.

### The layout differs after a write

| Message | Meaning |
| --- | --- |
| `after the write: the Dock differs` or `page N differs` | The device did not keep what was asked. Run again, or restore the snapshot named in the output |
| `the Home Screen changed while the write was being prepared` | Nothing was sent. Run again and leave the device alone |
| `placed more than once` | Fix the layout file |
| `the Dock holds 4 items` | Move items out of the Dock in the file |
| `add this widget by hand` | Add it on the device, then run again to move it into place |
| `cannot find the Python that pymobiledevice3 runs in` | Set `IOS_SETUP_PMD3_PYTHON` |

### A file in a cloud folder that is not on this Mac

iCloud Drive and Google Drive keep a file as a placeholder until something
asks for it: every file on a Mac that was just set up, and any file the client
later removes to free disk space. That includes the manifest, the layout, an
`.ipa`, a profile and the certificates. `ios-setup` asks for such a file before
it opens it and waits for it: two minutes for a small file, longer for a large
one (its size at 400 kB a second, up to half an hour). `IOS_SETUP_CLOUD_WAIT`
sets another number of seconds. A file that does not arrive is reported as
`did not arrive on this Mac`: open its folder in Finder, download it there and
run the command again. An `.ipa` that does not arrive is named in a warning
and left out, and the rest of the folder is still read.

Every `.ipa` in `ipa_dirs` is read to learn which app it is, so the first run
on a new Mac downloads all of them.

### Read errors in a cloud folder

A sync client can refuse a read while it is busy with a file. `ios-setup` tries
four times with growing pauses, then reports `cannot read back`. That set has no
`backup.json`, so it is ignored: wait for the client to settle, delete the
folder and run the backup again. If a restore fails this way, open the folder in
Finder and download it fully first.

## Sources

The measured behaviour above comes from notes in the code:

- App Store accounts and `ipatool`: issues
  [584](https://github.com/majd/ipatool/issues/584) and
  [627](https://github.com/majd/ipatool/issues/627) of `majd/ipatool`, read
  2026-12-25. Cause unproven.
- Profiles, one pending at a time and dropped after eight minutes: Apple's
  "Install a configuration profile" support page, read 2026-12-25.
- Layout writes: measurements other projects made on real devices, read
  2026-12-25. A list write of an unchanged layout moved 33 App Library apps
  onto the Home Screen
  ([kats1123/homescreen-mcp](https://github.com/kats1123/homescreen-mcp)); the
  dictionary form, the complete `ignored` list, the 15-page cap on iOS 27.2 and
  the rule that widgets are moved and not created
  ([YakupEmreYerli/IconShuffle](https://github.com/YakupEmreYerli/IconShuffle),
  [rejig-app/rejig](https://github.com/rejig-app/rejig)); an iPhone on iOS
  27.2.1 that kept its old layout when sent XML
  ([Jubstaaa/iconstate, pull request 138](https://github.com/Jubstaaa/iconstate/pull/138)).
  None of this has been written to a device by this tool's author yet: the
  layout code here has only read, and compared, a real layout.
- Settings pages: read on an English iPhone with iOS 27.4, 2026-12-25. Mail
  rows: iOS 27.4, 2026-12-26.
- Cloud folder read errors: measured with one sync client, 2026-12-25.
- Checklist paths: read on iOS 26 and 27, December 2026.
- Eider: [github.com/ayush5harma/eider](https://github.com/ayush5harma/eider).
