#!/bin/sh
# Publishes flutter_api_client_generator from a clean copy of its committed
# files. Publishing from the folder itself fails: pub applies the root
# .pubignore, which keeps the folder out of flutter_api_client's archive, to
# the nested package as well and hides its pubspec. Pass --dry-run to check.
set -eu
root=$(git rev-parse --show-toplevel)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
git -C "$root" archive HEAD flutter_api_client_generator | tar -x -C "$tmp"
cd "$tmp/flutter_api_client_generator"
flutter pub get > /dev/null
if [ -n "$(git -C "$root" status --porcelain -- flutter_api_client_generator)" ]; then
  echo "WARNING: uncommitted changes in flutter_api_client_generator/ are NOT included (HEAD is published)."
fi
echo "Publishing $(grep '^version:' pubspec.yaml) from $(git -C "$root" rev-parse --short HEAD) ($(git -C "$root" rev-parse --abbrev-ref HEAD))"
flutter pub publish "$@"
