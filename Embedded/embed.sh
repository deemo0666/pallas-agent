#!/bin/sh
# Copies the device engine (built by `python3 Embedded/build.py`) into the app. The simulator has
# no device engine: there the app works with remote hosts only.
set -eu
[ "$PLATFORM_NAME" = iphoneos ] || exit 0
app="$TARGET_BUILD_DIR/$WRAPPER_NAME"
stage="$PROJECT_DIR/Embedded/Build"
[ -f "$stage/ready" ] || { echo "warning: no device engine; run python3 Embedded/build.py for 本机"; exit 0; }
/usr/bin/rsync -a --delete "$stage/DSHEngine/" "$app/DSHEngine/"
/usr/bin/rsync -a "$PROJECT_DIR/Embedded/engine/" "$app/DSHEngine/"
mkdir -p "$app/Frameworks"
for framework in "$stage"/Frameworks/*.framework; do
    target="$app/Frameworks/${framework##*/}"
    /usr/bin/rsync -a --delete --exclude=Headers --exclude=Modules "$framework/" "$target/"
    if [ "${ACTION:-}" = install ]; then
        name=${framework##*/}
        dsym="$stage/dSYMs/$name.dSYM"
        binary="$target/${name%.framework}"
        dwarf="$dsym/Contents/Resources/DWARF/${name%.framework}"
        [ -f "$dwarf" ] && uuid=$(xcrun dwarfdump --uuid "$binary") && sym_uuid=$(xcrun dwarfdump --uuid "$dwarf") &&
            [ -n "$uuid" ] && [ "${uuid%% (*}" = "${sym_uuid%% (*}" ] || {
                echo "error: Missing or mismatched $name debug symbols. Run python3 Embedded/build.py."
                exit 1
            }
        mkdir -p "$DWARF_DSYM_FOLDER_PATH"
        /usr/bin/rsync -a --delete "$dsym/" "$DWARF_DSYM_FOLDER_PATH/$name.dSYM/"
    fi
    if [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]; then
        /usr/bin/codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" --timestamp=none "$target"
    fi
done
