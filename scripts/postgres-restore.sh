#!/usr/bin/env bash
# Restores a Postgres backup produced by manifests/backup/cronjob.yaml from
# Backblaze B2 into a target database. Run this from a machine with
# `rclone` and `psql` installed and network access to both B2 and the
# target Postgres instance (e.g. `kubectl port-forward svc/postgres 5432:5432`
# to reach the in-cluster instance from outside).
#
# Required env vars:
#   B2_BUCKET               bucket backups are shipped to (matches the
#                            `whatisgoing-backup` secret's `bucket` key)
#   RCLONE_CONFIG_B2_ACCOUNT B2 key ID  (secret's `b2-key-id`)
#   RCLONE_CONFIG_B2_KEY     B2 application key (secret's `b2-application-key`)
#   DATABASE_URL             target Postgres to restore INTO — this is
#                            destroyed and replaced, so double check it's
#                            not pointed at anything you care about
#
# Optional:
#   BACKUP_FILE   exact object name to restore (default: most recent)
#   CONFIRM=yes   skip the interactive confirmation prompt
set -euo pipefail

: "${B2_BUCKET:?set B2_BUCKET}"
: "${RCLONE_CONFIG_B2_ACCOUNT:?set RCLONE_CONFIG_B2_ACCOUNT}"
: "${RCLONE_CONFIG_B2_KEY:?set RCLONE_CONFIG_B2_KEY}"
: "${DATABASE_URL:?set DATABASE_URL}"
export RCLONE_CONFIG_B2_TYPE=b2

if [ -z "${BACKUP_FILE:-}" ]; then
  # object names are `whatisgoing-<UTC timestamp>.sql.gz` — lexicographic
  # sort matches chronological order, so the last line is the newest.
  BACKUP_FILE=$(rclone lsf "b2:${B2_BUCKET}" --files-only | sort | tail -n1)
fi
if [ -z "$BACKUP_FILE" ]; then
  echo "no backups found in b2:${B2_BUCKET}" >&2
  exit 1
fi

echo "About to restore b2:${B2_BUCKET}/${BACKUP_FILE}"
echo "into: ${DATABASE_URL}"
echo "This REPLACES data in the target database."
if [ "${CONFIRM:-}" != "yes" ]; then
  read -r -p "Type 'yes' to continue: " reply
  [ "$reply" = "yes" ] || { echo "aborted"; exit 1; }
fi

tmpfile=$(mktemp)
trap 'rm -f "$tmpfile"' EXIT
rclone cat "b2:${B2_BUCKET}/${BACKUP_FILE}" > "$tmpfile"
gunzip -c "$tmpfile" | psql "$DATABASE_URL"

echo "restored ${BACKUP_FILE} into ${DATABASE_URL}"
