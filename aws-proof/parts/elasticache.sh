#!/bin/sh
# Part `elasticache` of the proof on AWS itself, read by aws-proof/run.sh: a token of
# aws.tokens.elasticache_serverless, taken by Amazon ElastiCache as the password of a user
# that signs in with IAM.
#
# The run makes such a user, a group with that user alone and a serverless cache of Valkey
# with a public endpoint, which is what lets the machine of the run reach it: a cache
# without one is reached from inside its VPC only. Then it signs in with the token, and has
# to be refused with one that was changed.
# https://docs.aws.amazon.com/AmazonElastiCache/latest/dg/auth-iam.html
# https://docs.aws.amazon.com/AmazonElastiCache/latest/dg/serverless-public-endpoints-chapter.html
#
# The cache is ready after some minutes, and is billed while it exists: by the hour for
# what it stores, 100 MB at least for Valkey.
# shellcheck shell=sh disable=SC2154  # the variables of aws-proof/lib.sh

CACHE=$NAME
WORK=$OUT/elasticache
mkdir -p "$WORK"
build_programs tokens

cache() {
  # The id and the name of a user that signs in with IAM are the same.
  aws elasticache create-user --user-id "$CACHE" --user-name "$CACHE" --engine valkey \
    --authentication-mode Type=iam --access-string 'on ~* +@all' --query Status --output text
  until_says 120 5 active aws elasticache describe-users --user-id "$CACHE" --query 'Users[0].Status' --output text
  aws elasticache create-user-group --user-group-id "$CACHE" --engine valkey --user-ids "$CACHE" --query Status --output text
  until_says 300 5 active aws elasticache describe-user-groups --user-group-id "$CACHE" --query 'UserGroups[0].Status' --output text
  aws elasticache create-serverless-cache --serverless-cache-name "$CACHE" --engine valkey --major-engine-version 9 \
    --connection-type public --user-group-id "$CACHE" \
    --cache-usage-limits 'DataStorage={Maximum=1,Unit=GB},ECPUPerSecond={Maximum=1000}' \
    --query ServerlessCache.Status --output text
  until_says 1200 15 available aws elasticache describe-serverless-caches --serverless-cache-name "$CACHE" --query 'ServerlessCaches[0].Status' --output text
  aws elasticache describe-serverless-caches --serverless-cache-name "$CACHE" --query 'ServerlessCaches[0]' >"$WORK/cache.json"
  cat "$WORK/cache.json"
  jq -er '.Endpoint.Address' "$WORK/cache.json" >"$STATE/elasticache-host"
  jq -er '.Endpoint.Port' "$WORK/cache.json" >"$STATE/elasticache-port"
}

sign_in() {
  host=$(cat "$STATE/elasticache-host")
  port=$(cat "$STATE/elasticache-port")
  # A user and the policy that lets the role connect as it hold some moments after they
  # were made: the token is made anew for each try.
  retry 6 20 sign_in_once "$host" "$port"
}

sign_in_once() {
  "$BIN/proof-tokens" elasticache-serverless "$CACHE" "$CACHE" >"$WORK/token"
  python3 "$ROOT/aws-proof/redis_probe.py" "$1" "$2" "$CACHE" <"$WORK/token"
}

refused() {
  host=$(cat "$STATE/elasticache-host")
  port=$(cat "$STATE/elasticache-port")
  # The token with the last character of its signature changed.
  "$BIN/proof-tokens" elasticache-serverless "$CACHE" "$CACHE" | sed -e 's/[^0]$/0/' -e t -e 's/0$/1/' >"$WORK/token.changed"
  answer=$(python3 "$ROOT/aws-proof/redis_probe.py" "$host" "$port" "$CACHE" <"$WORK/token.changed") || :
  echo "$answer"
  rm -f "$WORK/token" "$WORK/token.changed"
  [ "$(printf '%s' "$answer" | jq -r .ok)" = false ]
  printf '%s' "$answer" | jq -er '.auth | startswith("-")' >/dev/null
}

check "a user that signs in with IAM, its group, and a serverless cache with a public endpoint" cache
if [ -s "$STATE/elasticache-host" ]; then
  check "the token signs the user in: AUTH, then PING" sign_in
  check "a token that was changed is refused" refused
else
  skip "the token signs the user in: AUTH, then PING" "there is no cache"
  skip "a token that was changed is refused" "there is no cache"
fi
