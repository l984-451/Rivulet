#!/bin/sh
# Xcode Cloud post-clone: write the gitignored Secrets.swift, then run the trait guard.
set -e
cd "${CI_PRIMARY_REPOSITORY_PATH:?CI_PRIMARY_REPOSITORY_PATH is not set}"

mkdir -p RivuletCore/Config
cat > RivuletCore/Config/Secrets.swift <<EOS
import Foundation

enum Secrets {
    static let sentryDSN = "${SENTRY_DSN:-}"
}
EOS
echo "Wrote RivuletCore/Config/Secrets.swift (dsn set: $([ -n "${SENTRY_DSN:-}" ] && echo yes || echo no))"

# No use-profiles here, so nothing drops the traits; this only fails on a bad or self-build-only trait.
if command -v python3 >/dev/null 2>&1; then
    python3 Scripts/restore-package-traits.py
else
    echo "python3 not found, skipping the package trait check."
fi
