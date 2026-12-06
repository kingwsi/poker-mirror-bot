#!/bin/zsh
set -eu
project="${0:A:h}"
if [[ "${1:-}" == "--strategy" ]]; then
    exec /usr/bin/python3 "$project/strategy.py"
fi
build="$project/.build"
mkdir -p "$build/module-cache"
binary="$build/poker-mirror"
source_file="$project/PokerMirror.swift"
if [[ ! -x "$binary" || "$source_file" -nt "$binary" || "$project/History.swift" -nt "$binary" ]]; then
    ln -sf "$source_file" "$build/main.swift"
    /usr/bin/xcrun swiftc -O -module-cache-path "$build/module-cache" "$build/main.swift" "$project/History.swift" -o "$binary"
fi
if [[ "${1:-}" == "--image" && -n "${2:-}" ]]; then
    image_path="${2:A}"
    shift 2
    set -- --image "$image_path" "$@"
fi
cd "$project"
exec "$binary" "$@"
