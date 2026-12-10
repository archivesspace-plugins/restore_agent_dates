#!/usr/bin/env bash
# Tests the plugin against ArchivesSpace releases, with data that migration 143 really lost:
# 2.8.1 data (seed.rb) -> backup (pre_upgrade) -> copy upgraded by each release -> plugin jobs (check.rb).
#   ./run.sh [VERSION...]   test, default: 3.0.0 3.0.2 3.5.1 4.2.1 5.0.0-RC1
#   ./run.sh try VERSION    upgrade a fresh copy with VERSION and leave it running, to try the plugin by hand
#   ./run.sh down           stop everything and delete the test data
set -euo pipefail
cd "$(dirname "$0")"

DC=(docker compose)
sql() { "${DC[@]}" exec -T db mysql -uroot -p123456 -N "$@" 2>/dev/null; }

wait_for() { # service, url, label
  printf 'Waiting for %s ' "$3"
  local deadline=$((SECONDS + 1800))
  until "${DC[@]}" exec -T "$1" wget -q -O /dev/null "$2" 2>/dev/null; do
    if [[ -z $("${DC[@]}" --profile old --profile app ps -q --status running "$1") ]]; then
      echo " $1 stopped:"; "${DC[@]}" --profile old --profile app logs --tail 40 "$1"; return 1
    fi
    if ((SECONDS > deadline)); then
      echo " timed out:"; "${DC[@]}" --profile old --profile app logs --tail 40 "$1"; return 1
    fi
    printf .; sleep 5
  done
  echo ' up'
}

prepare_data() {
  "${DC[@]}" up -d db
  until sql -e 'select 1' >/dev/null; do sleep 2; done
  sql -e "GRANT ALL ON *.* TO 'as'@'%'"

  if [[ $(sql aspace281 -e 'select count(*) from agent_person' || echo 0) -lt 500 ]]; then
    echo "== 2.8.1 test data"
    "${DC[@]}" --profile old up -d old
    wait_for old http://localhost:8089/ "ArchivesSpace 2.8.1"
    "${DC[@]}" --profile old run --rm seed
    "${DC[@]}" --profile old stop old
  fi

  "${DC[@]}" exec -T db mysqldump -uroot -p123456 --single-transaction aspace281 2>/dev/null > aspace281.sql
  sql -e "DROP DATABASE IF EXISTS pre_upgrade; CREATE DATABASE pre_upgrade CHARACTER SET utf8mb4"
  "${DC[@]}" exec -T db mysql -uroot -p123456 pre_upgrade < aspace281.sql 2>/dev/null
}

# Upgrades a fresh copy of the 2.8.1 data with the release and starts it with the plugin
start_version() {
  local version=$1 db_name="upgraded_${1//[.-]/_}"
  sql -e "DROP DATABASE IF EXISTS $db_name; CREATE DATABASE $db_name CHARACTER SET utf8mb4"
  "${DC[@]}" exec -T db mysql -uroot -p123456 "$db_name" < aspace281.sql 2>/dev/null

  "${DC[@]}" --profile app --profile solr rm -sf app solr >/dev/null 2>&1 || true
  local profiles=(--profile app)
  if [[ $version == 3.0.* ]]; then
    export SOLR_URL=http://localhost:8090 # embedded Solr
  else
    export SOLR_URL=http://solr:8983/solr/archivesspace SOLR_VERSION=$version
    profiles+=(--profile solr)
    "${DC[@]}" "${profiles[@]}" up -d solr
  fi
  ASPACE_VERSION=$version DB_NAME=$db_name "${DC[@]}" "${profiles[@]}" up -d app
  wait_for app http://localhost:8089/ "the upgrade and ArchivesSpace $version"
}

case ${1:-} in
  down)
    "${DC[@]}" --profile old --profile solr --profile app down -v
    ;;
  try)
    [[ -n ${2:-} ]] || { echo "Usage: $0 try VERSION, for example $0 try 3.0.0"; exit 1; }
    prepare_data
    start_version "$2"
    wait_for app http://localhost:8080/ "the staff interface"
    echo
    echo "ArchivesSpace $2 with the plugin: http://localhost:8080 (admin / admin)"
    echo "Repository ANW3179, then Create > Background Job > Restore Agent Dates. Steps: MANUAL_TESTING.md"
    echo "Another version: $0 try VERSION (starts over from a fresh copy). Stop: $0 down"
    ;;
  *)
    versions=("${@:-3.0.0 3.0.2 3.5.1 4.2.1 5.0.0-RC1}")
    read -r -a versions <<< "${versions[*]}"
    prepare_data

    results=()
    for version in "${versions[@]}"; do
      echo; echo "== ArchivesSpace $version"
      if start_version "$version" &&
         docker run --rm --network host -v "$PWD/check.rb:/check.rb:ro" ruby:3.3-alpine ruby /check.rb; then
        results+=("$version: passed")
      else
        results+=("$version: FAILED")
      fi
    done

    "${DC[@]}" --profile app --profile solr stop app solr >/dev/null 2>&1 || true
    echo; printf '%s\n' "${results[@]}"
    [[ "${results[*]}" != *FAILED* ]]
    ;;
esac
