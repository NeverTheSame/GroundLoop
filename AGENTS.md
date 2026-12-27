# Installing GroundLoop with a coding agent

Use this guide when someone asks you to install or update GroundLoop on their Mac. Reading this file during a coding task does not authorize installation.

## 1. Check the Mac and the checkout

Run these checks in a local macOS terminal on the destination Mac.

```bash
sw_vers -productVersion
uname -m
git --version
swift --version
xcrun --find codesign
```

GroundLoop requires macOS 14 or later and Swift 6 or later. Apple silicon and Intel are supported. If developer tools are missing, have the user complete Apple's Command Line Tools installer (`xcode-select --install`) or install a compatible Xcode, then check Swift again. A source build needs network access for Swift package dependencies.

If already inside the GroundLoop repository, use its root. Otherwise clone into a fresh directory.

```bash
git clone https://github.com/NeverTheSame/GroundLoop.git
cd GroundLoop
```

Check `git remote get-url origin`, `git status --short --branch` and `git rev-parse --short HEAD`. For an update on clean, non-diverged main, run `git pull --ff-only origin main`. Preserve local edits and branches. Use a fresh clone for a stock install if the checkout contains unrelated work. Read the checked-out version of this guide before proceeding.

## 2. Build without interrupting a running app

Work from the repository root. Stop if any command fails. The bundle script rebuilds the generated `.build/GroundLoop.app`. If GroundLoop is running, ask the user to quit it from its menu first. Never kill processes or launch a second copy.

```bash
ps -axo comm= | grep '[G]roundLoop.app/Contents/MacOS/groundloop-menubar$' || true
./Scripts/bundle-menubar.sh
codesign --verify --deep --strict --verbose=2 .build/GroundLoop.app
```

The script uses the existing GroundLoop signing identity when available and otherwise signs ad hoc. Ad-hoc builds may prompt again for Keychain access after updates. They are not notarized. Do not create certificates or change Keychain permissions as a side effect of this install.

Avoid running `Scripts/install-menubar.sh` unattended. It can create a signing identity, stop a running copy, replace the installed bundle and launch the app.

## 3. Install and verify

Use the user's Applications folder for a new install without administrator privileges. First check both `/Applications/GroundLoop.app` and `~/Applications/GroundLoop.app`. If an installation exists, update it in place only when authorized. Do not create a competing copy that could intercept invitation links.

For a **new install**, run this block from the repository root.

```bash
(
  set -eu
  dest="$HOME/Applications/GroundLoop.app"
  for path in "$dest" /Applications/GroundLoop.app; do
    if [ -e "$path" ] || [ -L "$path" ]; then
      echo "Existing installation at $path. Use the update steps."
      exit 1
    fi
  done
  mkdir -p "$HOME/Applications"
  ditto .build/GroundLoop.app "$dest"
  codesign --verify --deep --strict --verbose=2 "$dest"
  test -x "$dest/Contents/MacOS/groundloop-menubar"
  test "$(plutil -extract CFBundleIdentifier raw "$dest/Contents/Info.plist")" = com.groundloop.menubar
  test "$(plutil -extract CFBundleURLTypes.0.CFBundleURLSchemes.0 raw "$dest/Contents/Info.plist")" = groundloop
  echo "Verified $dest"
)
```

For an **update**, confirm the existing bundle is GroundLoop, is not a symlink, and is closed. If both locations exist, resolve which to keep with the user. Move the old app to a unique backup outside Applications, copy the new bundle with `ditto` to the original location and repeat the verification checks above using that destination. If verification fails, move the failed copy aside and restore the backup. If permissions prevent replacement, let the user finish the move in Finder. Never request their password in chat.

## 4. Hand off to the user

Report the installed path, source commit, signing mode and verification result. Distinguish a verified bundle from a tested first launch. Ask the user to open GroundLoop in Finder, then click the menu bar icon. There may be no Dock icon.

- Choose **Discover Now** or **+** to add an account. Let the user review macOS Keychain prompts. Never collect credentials, run discovery as an installation test or copy account data from another Mac.
- For invitations, both Macs need the current build. Open **Friends → Invite friends** and follow the [single-link pairing steps](README.md#invite-a-friend). A friend link grants no quota access.
- If macOS blocks launch, report the exact warning. Do not disable Gatekeeper or strip quarantine attributes.
- For a CLI-only request, use `swift build --product groundloop` and verify with `.build/debug/groundloop --help`. No menu bar installation is needed.
