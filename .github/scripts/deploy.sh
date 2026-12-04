#!/bin/bash

TEMP=$(getopt -o '' --long branch: -- "$@")
if [ $? != 0 ]; then
    echo "Terminating..." >&2
    exit 1
fi

eval set -- "$TEMP"

branch=""
manifest=""
space=""

while true; do
    case "$1" in
        --branch)
            branch=$2; shift 2 ;;
        --)
            shift; break ;;
        *)
            echo "Internal error!" >&2
            exit 1 ;;
    esac
done

if [ -z "$branch" ]; then
    echo "Error: --branch is required." >&2
    exit 1
fi

if [ "$branch" == "upgrade-directus" ]; then
    space="dev"
    manifest="upgrade.manifest.yml"
elif [ "$branch" == "dev" ]; then
    space="dev"
    manifest="dev.manifest.yml"
elif [ "$branch" == "main" ]; then
    space="prod"
    manifest="main.manifest.yml"
else
    space="dev"
    manifest="preview.manifest.yml"
fi

# Install the Cloud Foundry CLI straight from the release tarball. We used to add the CF
# apt repo + signing key, but CF rotated the repo key (apt failed with NO_PUBKEY
# 172B5989FCD21EF8, so cf8-cli wouldn't install). The binary download has no apt/GPG
# dependency and won't break on a key rotation.
curl -fsSL "https://packages.cloudfoundry.org/stable?release=linux64-binary&version=v8&source=github" | sudo tar -zx -C /usr/local/bin
cf version

cf login -u "$CF_USERNAME" -p "$CF_PASSWORD" -a api.fr.cloud.gov -o "$CF_ORG" -s "$space"

cf push --strategy=rolling -f "$manifest"

exit_code=$?

if [ $exit_code -ne 0 ]; then
  echo "Error: cf push failed with exit code $exit_code"
  exit $exit_code
fi

# Stage big, run small: the nodejs buildpack needs ~4G to compile Directus's isolated-vm
# native dep at staging (manifests set memory: 4G; 12.6+ OOMs below that), but the running
# app uses far less. Scale back to 2G after a successful push to keep the space's memory
# quota sane. Non-fatal: a scale failure leaves the app up (just larger), so it must not
# fail the deploy.
case "$manifest" in
  dev.manifest.yml)     app="dev-onrr-cms" ;;
  main.manifest.yml)    app="prod-onrr-cms" ;;
  preview.manifest.yml) app="preview-onrr-cms" ;;
  *)                    app="" ;;
esac
if [ -n "$app" ]; then
  echo "Scaling $app runtime back to 2G after staging..."
  cf scale "$app" -m 2G -f || echo "Warning: scale-down failed; $app remains at staging memory."
fi

echo "manifest $manifest successfully deployed."
exit 0