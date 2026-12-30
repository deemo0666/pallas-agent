#!/bin/sh
# Copies the device engine (built by `python3 Embedded/build.py`) into the app. The simulator has
# no device engine: there the app works with remote hosts only.
set -eu
[ "$PLATFORM_NAME" = iphoneos ] || exit 0
app="$TARGET_BUILD_DIR/$WRAPPER_NAME"
stage="$PROJECT_DIR/Embedded/Build"
[ -f "$stage/ready" ] || { echo "warning: no device engine; run python3 Embedded/build.py for 本机"; exit 0; }
# Embedded/Build is not in git. One made from other sources, such as before an update, stops the build.
stale=$(/usr/bin/python3 "$PROJECT_DIR/Embedded/engine_inputs.py" "$stage") || {
    echo "error: ${stale:-Embedded/engine_inputs.py failed.} Make it again: python3 Embedded/build.py"
    exit 1
}
# The server of the model on the phone is made by itself, with cmake and ninja. Without it the app has no on-device model.
llama="$PROJECT_DIR/Embedded/llama/Build"
if [ -d "$llama" ]; then
    stale=$(/usr/bin/python3 "$PROJECT_DIR/Embedded/engine_inputs.py" "$llama" llama) || {
        echo "error: ${stale:-Embedded/engine_inputs.py failed.} Make it again, with cmake and ninja installed: python3 Embedded/llama.py"
        exit 1
    }
fi
/usr/bin/rsync -a --delete "$stage/DSHEngine/" "$app/DSHEngine/"
/usr/bin/rsync -a "$PROJECT_DIR/Embedded/engine/" "$app/DSHEngine/"
# Existing device builds may have been staged before the video hooks. Patch only the
# bundled copy in that case. A fresh build.py run already applied this diff.
if ! grep -Fq 'dsh.ios.videoInput' "$app/DSHEngine/node_modules/@deepseek-ai/dsh-llm/lib/index.js"; then
    patch --batch --forward --no-backup-if-mismatch -d "$app/DSHEngine" -p1 < "$PROJECT_DIR/Embedded/patches/ios-video-input.diff"
fi
if ! grep -Fq 'dsh.ios.context' "$app/DSHEngine/node_modules/@deepseek-ai/dsh-agent-loop/lib/index.js"; then
    patch --batch --forward --fuzz=0 --no-backup-if-mismatch -d "$app/DSHEngine" -p1 < "$PROJECT_DIR/Embedded/patches/ios-z-context.diff"
fi
# Last, once nothing patches the engine any more: less of its text to keep in memory.
PATH="/opt/homebrew/bin:$PATH" node "$PROJECT_DIR/Embedded/strip_engine.mjs" "$app/DSHEngine"
mkdir -p "$app/Frameworks"
for framework in "$stage"/Frameworks/*.framework "$llama"/Frameworks/*.framework; do
    [ -d "$framework" ] || continue
    target="$app/Frameworks/${framework##*/}"
    /usr/bin/rsync -a --delete --exclude=Headers --exclude=Modules "$framework/" "$target/"
    if [ "${ACTION:-}" = install ]; then
        name=${framework##*/}
        dsym="${framework%/Frameworks/*}/dSYMs/$name.dSYM"
        binary="$target/${name%.framework}"
        dwarf="$dsym/Contents/Resources/DWARF/${name%.framework}"
        [ -f "$dwarf" ] && uuid=$(xcrun dwarfdump --uuid "$binary") && sym_uuid=$(xcrun dwarfdump --uuid "$dwarf") &&
            [ -n "$uuid" ] && [ "${uuid%% (*}" = "${sym_uuid%% (*}" ] || {
                echo "error: Missing or mismatched $name debug symbols. Run python3 Embedded/build.py (LlamaServer: Embedded/llama.py)."
                exit 1
            }
        mkdir -p "$DWARF_DSYM_FOLDER_PATH"
        /usr/bin/rsync -a --delete "$dsym/" "$DWARF_DSYM_FOLDER_PATH/$name.dSYM/"
    fi
    if [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]; then
        /usr/bin/codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" --timestamp=none "$target"
    fi
done
