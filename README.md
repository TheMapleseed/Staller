# Staller

Staller is a small **macOS-only** installer that automates the same steps a person would take when installing an app from a **disk image (`.dmg`)**:

1. **Attach** the disk image with **`hdiutil attach`** (read-only, no Finder browse).
2. **Find** the application bundle (`.app`) inside the mounted volume.
3. **Copy** that bundle to the destination using **`ditto`** (preserves bundle structure, extended attributes, and resource forks—preferred over plain `cp -R` for `.app` trees on macOS).
4. **Detach** the volume with **`hdiutil detach`**.

It then writes a **receipt** (JSON) listing what was installed so **`uninstall.sh`** can remove those paths later.

This is **not** the Mac App Store and **not** an Apple Installer **`.pkg`** workflow. It is the command-line equivalent of “open the DMG, drag the app to Applications,” with a manifest so you can repeat it reliably.

---

## Requirements

| Requirement | Notes |
|-------------|--------|
| **macOS** | Scripts call `uname` and refuse to run elsewhere. |
| **Bash** | Used as `/usr/bin/env bash`; macOS ships an older Bash—scripts avoid Bash 4-only features. |
| **Python 3** | Used for JSON manifest parsing, plist output from `hdiutil`, and receipt read/write. The system `python3` on macOS is sufficient. |
| **`hdiutil`** | Part of the OS—used to attach/detach DMGs. |
| **`ditto`** | Part of the OS—used to copy the `.app` bundle. |
| **`find`** | Used to locate `.app` bundles inside the mount (BSD `find` on macOS). |

Optional: **`sudo`** when installing into system-wide locations (see [Install scope](#install-scope)).

---

## Repository layout

```
Staller/
├── install.sh              # Entry point: read manifest, run DMG install, write receipt
├── uninstall.sh          # Remove paths from receipt, delete receipt
├── config/
│   └── manifest.json     # Default manifest (edit for your app)
├── lib/
│   ├── common.sh         # Logging, receipt paths, JSON receipt I/O
│   └── dmg.sh            # hdiutil attach/detach, find .app in mount
├── payload/              # Optional: place DMGs here if src is relative
│   └── MyApp.dmg         # Example (replace with your real image)
└── README.md
```

The **install root** is the directory that contains `install.sh`. Paths in the manifest that are **not** absolute are resolved relative to that root (e.g. `payload/MyApp.dmg` → `<repo>/payload/MyApp.dmg`).

---

## How installation works (internals)

### 1. Manifest

`install.sh` reads a JSON file (default: `config/manifest.json`). It **only** processes items where `"type": "dmg"`. Any other `type` values are ignored.

### 2. Resolving the DMG path (`src`)

- If `src` **starts with `/`**, it is used as an absolute path (e.g. `/Users/you/Downloads/MyApp.dmg`).
- Otherwise, `src` is relative to the install root: `<install_root>/<src>`.

This lets you either ship a DMG inside the project (e.g. under `payload/`) or point at a file the user downloaded elsewhere.

### 3. Resolving the destination (`dst`)

The manifest always expresses the destination as if you were installing for **all users**, typically under **`/Applications/`**, e.g. `/Applications/MyApp.app`.

**User scope** (see below) rewrites **`/Applications/...`** to **`$HOME/Applications/...`** so a non-admin user can install without `sudo`. Other absolute paths (outside `/Applications/`) are left as-is in user scope—use `/Applications/...` for normal app installs.

### 4. Attaching the DMG

`lib/dmg.sh` runs:

```text
hdiutil attach <dmg> -nobrowse -readonly -plist
```

The **plist** output is parsed to find the **mount point** (e.g. `/Volumes/MyApp`). If attach fails, the script exits with an error (stderr from `hdiutil` is shown).

Flags in plain language:

- **`-nobrowse`** — Do not open a Finder window on the volume.
- **`-readonly`** — Mount read-only (enough for copying the app out).
- **`-plist`** — Machine-readable output so the script can find the mount path reliably.

### 5. Finding the `.app` bundle (`app`)

The **`app`** field is optional but **recommended** when the DMG layout is ambiguous.

| Situation | Behavior |
|-----------|----------|
| **`app` is set** (e.g. `"MyApp.app"`) | Looks for that bundle at the volume root, then with `find` up to depth **8** by **directory name**. You can omit the `.app` suffix; it will be added. |
| **`app` is empty** | First tries **exactly one** `*.app` at **maxdepth 1** under the mount. If none, tries **maxdepth 3**. If **zero** matches → error. If **more than one** → error with a hint to set **`app`**. |

Some vendor DMGs put the app in a subfolder or ship multiple apps; in those cases you **must** set **`app`** to the bundle you want.

### 6. Copying with `ditto`

The installer runs:

```text
ditto --noqtn <path/to/Source.app> <dst>
```

`-noqtn` avoids copying quarantine extended attributes in a way that can strip them; the goal is a faithful bundle copy. This matches common practice for copying macOS application bundles from the command line.

### 7. Detaching

On success, **`hdiutil detach`** is called on the mount point. If something fails after attach, a **trap** still runs **detach** so the volume is not left mounted.

### 8. Receipt

After a successful install (not in `--dry-run`), Staller writes **`install-receipt.json`** containing at least:

- **`identifier`** — From manifest, or default `com.staller`.
- **`version`** — From manifest.
- **`installed_at`** — UTC ISO timestamp.
- **`install_root`** — Directory where `install.sh` lives.
- **`manifest_path`** — Path to the manifest file used.
- **`paths`** — Absolute paths that were installed (after **user/system** resolution), used for uninstall.

If a receipt already exists, new **`paths`** are **merged** with the old set (union), and **`previous_version`** may be set—useful when re-running install for upgrades without losing uninstall coverage.

---

## Install scope

Staller distinguishes **system** vs **user** install. You must use the **same** scope for **`uninstall.sh`** as for **`install.sh`**.

### `--system` (default)

- **Destination**: Manifest paths like `/Applications/MyApp.app` install to the real **`/Applications`** (all users).
- **Privileges**:
  - Installing under **`/Applications`** or **`/Library/...`** requires **root** for creating directories and writing the app. Run: `sudo ./install.sh`
  - The receipt is written to:  
    **`/Library/Application Support/Staller/install-receipt.json`**  
    which also requires **root**, so **`sudo`** is required for system install end-to-end.
- **Uninstall**: `sudo ./uninstall.sh` (receipt is under `/Library/...`).

### `--user`

- **Destination**: A manifest path **`/Applications/MyApp.app`** is rewritten to **`$HOME/Applications/MyApp.app`**. macOS supports per-user Applications; the folder is created if needed.
- **Privileges**: No `sudo` for typical home-directory writes.
- **Receipt**:  
  **`$HOME/Library/Application Support/Staller/install-receipt.json`**
- **Uninstall**: `./uninstall.sh --user`

### Choosing a scope

| Goal | Suggested scope |
|------|------------------|
| Machine-wide app in `/Applications` | `--system` + `sudo` |
| Single user, no admin password | `--user` |
| CI or testing | Often `--user` to avoid privilege prompts |

---

## Manifest reference (`config/manifest.json`)

Top-level keys:

| Key | Required | Description |
|-----|----------|-------------|
| **`identifier`** | Recommended | String ID for this product (e.g. `com.vendor.app`). Stored in the receipt. |
| **`version`** | Recommended | Version string stored in the receipt. |
| **`items`** | Required | Array of install steps. Only **`type": "dmg"`** entries are used. |

Each **`items[]`** entry for a DMG:

| Field | Required | Description |
|-------|----------|-------------|
| **`type`** | Yes | Must be **`"dmg"`**. |
| **`src`** | Yes | Path to the `.dmg` file (relative to install root or absolute). |
| **`dst`** | Yes | Full path where the **`.app` bundle** should appear after install (e.g. `/Applications/MyApp.app`). Under `--user`, `/Applications/...` maps to `~/Applications/...`. |
| **`app`** | No | Name of the bundle inside the DMG (e.g. `MyApp.app`). Omit only when the image contains a single discoverable `.app` at the root or shallow path. |

### Example: DMG next to the project

```json
{
  "identifier": "com.example.myapp",
  "version": "1.0.0",
  "items": [
    {
      "type": "dmg",
      "src": "payload/MyApp.dmg",
      "dst": "/Applications/MyApp.app",
      "app": "MyApp.app"
    }
  ]
}
```

### Example: DMG in Downloads (absolute path)

```json
{
  "identifier": "com.example.myapp",
  "version": "1.0.0",
  "items": [
    {
      "type": "dmg",
      "src": "/Users/yourname/Downloads/MyApp-2.0.dmg",
      "dst": "/Applications/MyApp.app",
      "app": "MyApp.app"
    }
  ]
}
```

### Multiple DMGs

You can list several **`dmg`** objects in **`items`**; they are processed in order. The receipt will contain **all** installed destination paths.

---

## Command-line usage

### `install.sh`

```text
./install.sh [options]
```

| Option | Meaning |
|--------|---------|
| **`--manifest PATH`** | Use another JSON file instead of `config/manifest.json`. |
| **`--system`** | System scope (default). Use `sudo` when writing to `/Applications` and system receipt. |
| **`--user`** | User scope: `~/Applications`, user receipt. |
| **`-n` / `--dry-run`** | Do not attach the DMG or write files; print what would happen. Does **not** require the DMG to exist for the printed plan (non-dry-run still checks the file exists). |
| **`-v` / `--verbose`** | Extra messages (mount point, bundle path, receipt path). |
| **`-h` / `--help`** | Show short help. |

**Examples:**

```bash
# Plan only
./install.sh --user --dry-run -v

# Install for current user (no sudo)
./install.sh --user -v

# Install for all users
sudo ./install.sh -v
```

### `uninstall.sh`

```text
./uninstall.sh [options]
```

| Option | Meaning |
|--------|---------|
| **`--system`** | Use the receipt under `/Library/Application Support/Staller/` (default). Requires **`sudo`**. |
| **`--user`** | Use the receipt under `~/Library/Application Support/Staller/`. |
| **`-n` / `--dry-run`** | Print paths that would be removed; do not delete. |
| **`-v` / `--verbose`** | Log each removal. |
| **`-h` / `--help`** | Short help. |

**Examples:**

```bash
./uninstall.sh --user -v
sudo ./uninstall.sh -v
```

**Important:** The scope must match how you installed. If you used **`--user`**, you must pass **`--user`** to uninstall or the receipt will not be found (or the wrong one might apply if you use separate machines—here it is “wrong file path”).

---

## Permissions and security (what Staller does *not* do)

- **Gatekeeper / notarization**: Copying an app with `ditto` does not remove Apple’s code signing. Whether the app runs without warnings depends on the **developer’s signing and notarization**, not on Staller. See Apple’s documentation on [notarizing macOS software](https://developer.apple.com/documentation/security/notarizing_macos_software_before_distribution).
- **Quarantine**: Downloaded files may carry the **`com.apple.quarantine`** attribute. Behavior varies by OS version and app; Staller does not strip quarantine attributes as a policy—you may see first-run prompts from the system.
- **License agreements**: Some DMGs show a **EULA** before mount when opened in the GUI. **`hdiutil attach`** may still succeed or may fail depending on the image; if attach fails, read **`hdiutil`**’s error output and check the vendor’s documentation.
- **SIP and protected locations**: Staller is intended for normal app installs (e.g. `/Applications` or `~/Applications`). Do not point **`dst`** at system directories you are not meant to modify.

---

## Troubleshooting

| Problem | Things to check |
|---------|-------------------|
| **`DMG not found`** | **`src`** path: relative paths are from the **install root** (where `install.sh` lives), not the current working directory. |
| **`hdiutil attach` fails** | Corrupt download, wrong path, or image requires GUI/agreement. Try attaching in Disk Utility or run `hdiutil attach /path/to.dmg` manually. |
| **`multiple .app bundles`** | Set **`app`** in the manifest to the exact bundle name. |
| **`no .app bundle found`** | The DMG may use an unusual layout; set **`app`** or inspect the mounted volume under `/Volumes/...`. |
| **`destination requires administrator rights`** | Use **`sudo ./install.sh`** for system scope, or **`./install.sh --user`**. |
| **`receipt not found` on uninstall** | Use **`--user`** if you installed with **`--user`**. System uninstall needs **`sudo`**. |
| **Uninstall says missing paths** | Paths were already deleted; verbose mode still completes; receipt is removed at the end. |

---

## Design notes

- **Why a receipt?** So uninstall does not guess—it removes exactly the destination **`.app`** paths that were recorded, including the correct **`~/Applications`** paths for user installs.
- **Why `ditto`?** Apple’s tool for copying bundles while preserving metadata important for `.app` packages.
- **Why not `.pkg`?** A **product archive** built with **`productbuild`** is Apple’s common choice for scripted installs; Staller intentionally implements the **DMG + drag-to-Applications** model instead. You can use both in a pipeline (e.g. DMG for downloads, separate pkg for IT) if your organization requires it.

---

## License

No license file is included in this repository by default. Add one if you distribute Staller or bundle it with your product.
