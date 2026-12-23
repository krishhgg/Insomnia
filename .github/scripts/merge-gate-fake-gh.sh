#!/usr/bin/env bash
# A stand-in for gh that merge-gate-test.sh puts first on PATH as "gh". It
# never reaches GitHub.
#
#   gh api <path>  answers from $FAKE_GH_DIR/<key>.json, where the key is the
#                  path without the repository prefix and query string, with
#                  "/" turned into "_" (commits_<sha>_statuses). A REST list
#                  that spans pages is <key>.1.json, <key>.2.json and so on;
#                  --paginate reads them all, otherwise only the first.
#                  A commit's combined status (commits_<sha>_status) comes
#                  from its statuses, unless a test gives one.
#                  GraphQL queries read graphql-threads or graphql-comments. As
#                  real gh does, --paginate fetches another GraphQL page only
#                  while the last one says hasNextPage, and only if the query
#                  asks for pageInfo and takes $endCursor.
#                  After each read, a <key>.then.json replaces <key>.json and
#                  a <key>.then.then.json moves up behind it, so a test can
#                  change an answer between reads. A <key>.fail file makes
#                  the read fail.
#   --jq           runs through jq -r once per page, as gh does.
#   -X POST statuses/<sha>
#                  logs the post to $FAKE_GH_DIR/posts and adds the status,
#                  as $FAKE_GH_LOGIN, to the front of that commit's statuses.
#   gh pr ..., gh workflow ...
#                  log their arguments to $FAKE_GH_DIR/calls.
#
# Runs under macOS /bin/bash 3.2; needs jq.

set -euo pipefail

dir=${FAKE_GH_DIR:?}
login=${FAKE_GH_LOGIN:-github-actions[bot]}
derived=''
trap '[ -z "$derived" ] || rm -f "$derived"' EXIT

fail() {
  echo "fake gh: $*" >&2
  exit 1
}

case ${1:-} in
  pr | workflow)
    printf '%s\n' "$*" >>"$dir/calls"
    exit 0
    ;;
  api) shift ;;
  *) fail "unexpected command: $*" ;;
esac

paginate=no method=GET filter='' path='' query='' state='' context='' description='' target_url=''
while [ $# -gt 0 ]; do
  case $1 in
    --paginate)
      paginate=yes
      shift
      ;;
    -X)
      method=$2
      shift 2
      ;;
    --jq)
      filter=$2
      shift 2
      ;;
    -f | -F)
      case $2 in
        query=*) query=${2#query=} ;;
        state=*) state=${2#state=} ;;
        context=*) context=${2#context=} ;;
        description=*) description=${2#description=} ;;
        target_url=*) target_url=${2#target_url=} ;;
      esac
      shift 2
      ;;
    -*) fail "unexpected option: $1" ;;
    *)
      path=$1
      shift
      ;;
  esac
done

path=${path%%\?*}
path=${path#repos/"${GH_REPO:?}"/}
graphql=no
if [ "$path" = graphql ]; then
  graphql=yes
  case $query in
    *reviewThreads*) key='graphql-threads' ;;
    *"comments("*) key='graphql-comments' ;;
    *) fail "unexpected GraphQL query: $query" ;;
  esac
else
  key=${path//\//_}
fi

# Collect the page files for a key, first page first, into page_files.
page_files=()
collect_pages() {
  local n=1
  page_files=()
  if [ -f "$dir/$1.json" ]; then
    page_files=("$dir/$1.json")
    return 0
  fi
  while [ -f "$dir/$1.$n.json" ]; do
    page_files+=("$dir/$1.$n.json")
    n=$((n + 1))
  done
}

if [ "$method" = POST ]; then
  case $path in
    statuses/*) sha=${path#statuses/} ;;
    *) fail "unexpected POST to $path" ;;
  esac
  [ ! -f "$dir/post.fail" ] || fail "post refused"
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$sha" "$login" "$context" "$state" "$description" "$target_url" >>"$dir/posts"
  key=commits_${sha}_statuses
  collect_pages "$key"
  if [ ${#page_files[@]} -eq 0 ]; then
    first=$dir/$key.json
    echo '[]' >"$first"
    page_files=("$first")
  else
    first=${page_files[0]}
  fi
  if [ ${#page_files[@]} -eq 1 ]; then
    jq --arg login "$login" --arg context "$context" --arg state "$state" \
      --arg description "$description" --arg url "$target_url" \
      '([.[].id] | (max // 0) + 1) as $id
       | [{id: $id, context: $context, state: $state, creator: {login: $login}, description: $description,
           target_url: (if $url == "" then null else $url end)}] + .' "$first" >"$first.new"
  else
    next=$(jq -s '[.[][].id] | (max // 0) + 1' "${page_files[@]}")
    jq --argjson id "$next" --arg login "$login" --arg context "$context" --arg state "$state" \
      --arg description "$description" --arg url "$target_url" \
      '[{id: $id, context: $context, state: $state, creator: {login: $login}, description: $description,
         target_url: (if $url == "" then null else $url end)}] + .' "$first" >"$first.new"
  fi
  mv "$first.new" "$first"
  echo '{}'
  exit 0
fi

[ "$method" = GET ] || fail "unexpected method $method"
[ ! -f "$dir/$key.fail" ] || fail "reading $key failed"
collect_pages "$key"
# A commit's combined status holds the newest status for each context
# among the commit's statuses, as GitHub works it out; contexts match in
# any case.
case $key in
  commits_*_status)
    if [ ${#page_files[@]} -eq 0 ]; then
      collect_pages "${key}es"
      derived=$dir/$key.derived.$$
      if [ ${#page_files[@]} -gt 0 ]; then
        jq -s '{statuses: ([.[][]] | group_by(.context | ascii_downcase) | map(max_by(.id)))}' "${page_files[@]}" >"$derived"
      else
        echo '{"statuses":[]}' >"$derived"
      fi
      page_files=("$derived")
    fi
    ;;
esac
[ ${#page_files[@]} -gt 0 ] || fail "no fixture for $key"
if [ "$paginate" = no ]; then
  page_files=("${page_files[0]}")
elif [ "$graphql" = yes ]; then
  case $query in
    *"\$endCursor"*) ;;
    *) fail "a paginated GraphQL query needs \$endCursor" ;;
  esac
  case $query in
    *pageInfo*) ;;
    *) page_files=("${page_files[0]}") ;;
  esac
fi
last=$((${#page_files[@]} - 1))
for idx in "${!page_files[@]}"; do
  p=${page_files[$idx]}
  if [ -n "$filter" ]; then
    jq -r "$filter" "$p" || fail "jq failed on $p"
  else
    cat "$p"
  fi
  if [ "$graphql" = yes ] && [ "$idx" -lt "$last" ] &&
    [ "$(jq '[.. | objects | select(has("hasNextPage")) | .hasNextPage][0] // false' "$p")" != true ]; then
    break
  fi
done

cur=$dir/$key
while [ -f "$cur.then.json" ]; do
  mv "$cur.then.json" "$cur.json"
  cur=$cur.then
done
