#!/usr/bin/env bash
# Ubuntu scope job. Pin the tool independently of the workflow being linted.
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
curl -fsSL --retry 3 https://github.com/rhysd/actionlint/releases/download/v1.7.12/actionlint_1.7.12_linux_amd64.tar.gz -o "$tmp/lint.tar.gz"
echo "8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8  $tmp/lint.tar.gz" | sha256sum -c -
tar -xzf "$tmp/lint.tar.gz" -C "$tmp" actionlint
# actionlint 1.7.12 does not yet list GitHub's xcode-27 runner.
# The pinned linter also predates jobs.<id>.concurrency.queue. Limit this
# exception to ci.yml. test_public_scheduling checks each complete mapping.
for workflow in .github/workflows/*.yml .github/workflows/*.yaml; do
  [[ -f $workflow ]] || continue
  extra=(-ignore 'label "xcode-27" is unknown')
  if [[ $workflow == .github/workflows/ci.yml ]]; then
    extra+=(-ignore '^unexpected key "queue" for "concurrency" section[.]')
  fi
  "$tmp/actionlint" -shellcheck= -pyflakes= "${extra[@]}" "$workflow"
done
ruby -ryaml -e 'YAML.safe_load(File.read(".github/dependabot.yml"))'
for script in scripts/ci/*.sh; do bash -n "$script"; done
python3 -m compileall -q scripts/ci
python3 -m unittest discover -s scripts/ci
node --test scripts/ci/xcode-cloud-usage.test.mjs
