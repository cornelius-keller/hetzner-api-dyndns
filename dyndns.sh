#!/bin/sh
# DynDNS Script for Hetzner DNS by FarrowStrange
# v2.1
#
# Updated for the new Hetzner Cloud DNS API (https://api.hetzner.cloud/v1),
# because the old DNS API (dns.hetzner.com/api/v1) was shut down in May 2026.
# Requires an API token created in the Hetzner Console (with read & write
# permissions). API reference: https://docs.hetzner.cloud/reference/cloud#zones

# get OS environment variables
auth_api_token=${HETZNER_AUTH_API_TOKEN:-''}

zone_name=${HETZNER_ZONE_NAME:-''}
zone_id=${HETZNER_ZONE_ID:-''}

record_name=${HETZNER_RECORD_NAME:-''}
record_ttl=${HETZNER_RECORD_TTL:-'60'}
record_type=${HETZNER_RECORD_TYPE:-'A'}

# API base URL (override only for testing)
api_base=${HETZNER_API:-'https://api.hetzner.cloud/v1'}

display_help() {
  cat <<EOF

exec: ./dyndns.sh [ -z <Zone ID> | -Z <Zone Name> ] -n <Record Name>

parameters:
  -z  - Zone ID
  -Z  - Zone name
  -n  - Record name ('@' for the zone apex)

optional parameters:
  -t  - TTL (Default: 60)
  -T  - Primary record type (Default: A) - the other family (A/AAAA) is updated as well, if an address is available.

help:
  -h  - Show Help

requirements:
  curl
  jq

example:
  .exec: ./dyndns.sh -Z example.com -n dyn
  .exec: ./dyndns.sh -z 816467 -n dyn -T AAAA

EOF
  exit 1
}

logger() {
  printf '%s: Record_Name: %s : %s\n' "${1}" "${record_name}" "${2}"
}

# All API calls go through this helper.
# Sets API_HTTP_CODE and API_RESPONSE.
api_request() {
  _api_method=$1
  _api_path=$2
  _api_body=$3

  if [ "${_api_method}" = "GET" ]; then
    API_RESPONSE=$(printf 'header = "Authorization: Bearer %s"\n' "${auth_api_token}" | curl -sS --config - --location \
      --connect-timeout 10 --max-time 30 \
      --header 'Accept: application/json' \
      --write-out '\n%{http_code}' \
      "${api_base}${_api_path}") || return 1
  else
    API_RESPONSE=$(printf 'header = "Authorization: Bearer %s"\n' "${auth_api_token}" | curl -sS --config - --location \
      --connect-timeout 10 --max-time 30 \
      --request "${_api_method}" \
      --header 'Accept: application/json' \
      --header 'Content-Type: application/json' \
      --write-out '\n%{http_code}' \
      --data "${_api_body}" \
      "${api_base}${_api_path}") || return 1
  fi

  API_HTTP_CODE=$(printf '%s\n' "${API_RESPONSE}" | tail -n 1)
  API_RESPONSE=$(printf '%s\n' "${API_RESPONSE}" | sed '$d')
  return 0
}

# Prints the API error message of the current API_RESPONSE, if any.
api_error_message() {
  printf '%s' "${API_RESPONSE}" | jq --raw-output '.error.message // empty' 2>/dev/null
}

# Waits until the action with the given ID succeeds or fails.
wait_for_action() {
  _wfa_id=$1
  _wfa_tries=0
  while :; do
    if ! api_request GET "/actions/${_wfa_id}"; then
      logger Error "Could not query status of action ${_wfa_id} (curl error)."
      return 1
    fi
    if [ "${API_HTTP_CODE}" != "200" ]; then
      logger Error "Could not query status of action ${_wfa_id}: HTTP ${API_HTTP_CODE} $(api_error_message)"
      return 1
    fi

    _wfa_status=$(printf '%s' "${API_RESPONSE}" | jq --raw-output '.action.status // empty')
    case "${_wfa_status}" in
      success)
        return 0
        ;;
      error)
        logger Error "Action ${_wfa_id} failed: $(printf '%s' "${API_RESPONSE}" | jq --raw-output '.action.error.message // "unknown error"')"
        return 1
        ;;
      running)
        _wfa_tries=$((_wfa_tries + 1))
        if [ "${_wfa_tries}" -ge 30 ]; then
          logger Error "Action ${_wfa_id} did not complete after 30 seconds."
          return 1
        fi
        sleep 1
        ;;
      *)
        logger Error "Action ${_wfa_id} has unknown status: '${_wfa_status}'"
        return 1
        ;;
    esac
  done
}

# Creates or updates a single RRSet (type = A or AAAA) using the shared rrsets_json.
update_rrset() {
  _ur_type=$1
  _ur_addr=$2

  logger Info "Checking ${_ur_type} record with ${_ur_addr}"

  _ur_rrset=$(printf '%s' "${rrsets_json}" | jq --compact-output --arg name "${record_name}" --arg type "${_ur_type}" \
    '.rrsets[] | select(.name == $name and .type == $type)')

  logger Info "RRSet: ${record_name}/${_ur_type}"

  if [ "${_ur_rrset}" = "" ]; then
    # create a new rrset
    echo "DNS record \"${record_name}\" does not exist - will be created."
    _ur_body=$(jq --null-input --arg name "${record_name}" --arg type "${_ur_type}" \
      --argjson ttl "${record_ttl}" --arg value "${_ur_addr}" \
      '{name: $name, type: $type, ttl: $ttl, records: [{value: $value}]}')

    if ! api_request POST "/zones/${zone_id}/rrsets" "${_ur_body}"; then
      logger Error "Unable to create record: \"${record_name}/${_ur_type}\" (curl error)."
      return 1
    fi
    if [ "${API_HTTP_CODE}" != "201" ]; then
      logger Error "Unable to create record: \"${record_name}/${_ur_type}\": HTTP ${API_HTTP_CODE} $(api_error_message)"
      return 1
    fi

    _ur_action_id=$(printf '%s' "${API_RESPONSE}" | jq --raw-output '.action.id // empty')
    if [ "${_ur_action_id}" != "" ] && ! wait_for_action "${_ur_action_id}"; then
      return 1
    fi
    logger Info "DNS record \"${record_name}/${_ur_type}\" created successfully with ${_ur_addr}"
  else
    # check if update is needed
    _ur_val_match=$(printf '%s' "${_ur_rrset}" | jq --raw-output --arg value "${_ur_addr}" \
      'if ((.records // []) | length) == 1 and ((.records[0].value | ascii_downcase) == ($value | ascii_downcase)) then "yes" else "no" end')
    _ur_dyn_ttl=$(printf '%s' "${_ur_rrset}" | jq --raw-output '.ttl // empty')
    _ur_rec_count=$(printf '%s' "${_ur_rrset}" | jq --raw-output '(.records // []) | length')

    if [ "${_ur_rec_count}" -gt 1 ]; then
      logger Info "Currently set IP address: multiple"
    else
      logger Info "Currently set IP address: $(printf '%s' "${_ur_rrset}" | jq --raw-output '.records[0].value // "none"')"
    fi
    logger Info "Currently set TTL: ${_ur_dyn_ttl:-zone default}"

    if [ "${_ur_val_match}" = "yes" ] && [ "${_ur_dyn_ttl}" = "${record_ttl}" ]; then
      logger Info "DNS record \"${record_name}\" is up to date - nothing to do."
      return 0
    fi

    logger Info "DNS record \"${record_name}\" is no longer valid - updating record"

    # change the TTL first, if needed (the API requires an explicit action for this)
    if [ "${_ur_dyn_ttl}" != "${record_ttl}" ]; then
      _ur_body=$(jq --null-input --argjson ttl "${record_ttl}" '{ttl: $ttl}')
      if ! api_request POST "/zones/${zone_id}/rrsets/${record_name_encoded}/${_ur_type}/actions/change_ttl" "${_ur_body}"; then
        logger Error "Unable to change TTL of record: \"${record_name}/${_ur_type}\" (curl error)."
        return 1
      fi
      if [ "${API_HTTP_CODE}" != "201" ]; then
        logger Error "Unable to change TTL of record: \"${record_name}/${_ur_type}\": HTTP ${API_HTTP_CODE} $(api_error_message)"
        return 1
      fi
      _ur_action_id=$(printf '%s' "${API_RESPONSE}" | jq --raw-output '.action.id // empty')
      if [ "${_ur_action_id}" != "" ] && ! wait_for_action "${_ur_action_id}"; then
        return 1
      fi
    fi

    # update the records only if the value differs (or RRSet does not hold a single record)
    if [ "${_ur_val_match}" != "yes" ]; then
      _ur_body=$(jq --null-input --arg value "${_ur_addr}" '{records: [{value: $value}]}')
      if ! api_request POST "/zones/${zone_id}/rrsets/${record_name_encoded}/${_ur_type}/actions/set_records" "${_ur_body}"; then
        logger Error "Unable to update record: \"${record_name}/${_ur_type}\" (curl error)."
        return 1
      fi
      if [ "${API_HTTP_CODE}" != "201" ]; then
        logger Error "Unable to update record: \"${record_name}/${_ur_type}\": HTTP ${API_HTTP_CODE} $(api_error_message)"
        return 1
      fi

      _ur_action_id=$(printf '%s' "${API_RESPONSE}" | jq --raw-output '.action.id // empty')
      if [ "${_ur_action_id}" != "" ] && ! wait_for_action "${_ur_action_id}"; then
        return 1
      fi
    fi

    logger Info "DNS record \"${record_name}/${_ur_type}\" updated successfully"
  fi

  return 0
}

while getopts ":z:Z:n:t:T:h" opt; do
  case "$opt" in
    z  ) zone_id="${OPTARG}";;
    Z  ) zone_name="${OPTARG}";;
    n  ) record_name="${OPTARG}";;
    t  ) record_ttl="${OPTARG}";;
    T  ) record_type="${OPTARG}";;
    h  ) display_help;;
    \? ) echo "Invalid option: -$OPTARG" >&2; exit 1;;
    :  ) echo "Missing option argument for -$OPTARG" >&2; exit 1;;
    *  ) echo "Unimplemented option: -$OPTARG" >&2; exit 1;;
  esac
done

# Check if tools are installed
for cmd in curl jq; do
  if ! command -v "${cmd}" > /dev/null 2>&1; then
    logger Error "To run the script '${cmd}' is needed, but it seems not to be installed."
    logger Error "Please check 'https://github.com/FarrowStrange/hetzner-api-dyndns#install-tools' for more informations and try again."
    exit 1
  fi
done

# Check if api token is set
if [ "${auth_api_token}" = "" ]; then
  logger Error "No Auth API Token specified."
  exit 1
fi

# Check TTL is numeric (the API only accepts integers >= 60)
case "${record_ttl}" in
  ''|*[!0-9]*|0[0-9]*)
    logger Error "TTL must be an integer (got '${record_ttl}')."
    exit 1
    ;;
esac

# Validate required zone, record name, and record type before making any API call
if [ "${zone_id}" = "" ] && [ "${zone_name}" = "" ]; then
  logger Error "Something went wrong. Could not find Zone ID."
  logger Error "Check your inputs of either -z <Zone ID> or -Z <Zone Name>."
  logger Error "Use -h to display help."
  exit 1
fi

if [ "${record_name}" = "" ]; then
  logger Error "Missing option for record name: -n <Record Name>"
  logger Error "Use -h to display help."
  exit 1
fi

# record names must be lowercase and must not end with a dot
record_name=$(printf '%s' "${record_name}" | tr '[:upper:]' '[:lower:]')
record_name=$(printf '%s' "${record_name}" | sed 's/\.$//')

if [ "${record_name}" = "" ]; then
  logger Error "Missing option for record name: -n <Record Name>"
  logger Error "Use -h to display help."
  exit 1
fi

case "${record_type}" in
  A|AAAA) ;;
  *)
    logger Error "Only record type \"A\" or \"AAAA\" are support for DynDNS."
    exit 1
    ;;
esac

# resolve zone via direct id_or_name lookup (avoids pagination)
if [ "${zone_id}" != "" ]; then
  zone_lookup=$(jq -rn --arg n "${zone_id}" '$n | @uri')
else
  zone_lookup=$(jq -rn --arg n "${zone_name}" '$n | @uri')
fi

if ! api_request GET "/zones/${zone_lookup}"; then
  logger Error "Could not retrieve zone (curl error)."
  exit 1
fi

if [ "${API_HTTP_CODE}" != "200" ]; then
  logger Error "Something went wrong. Could not find Zone ID: HTTP ${API_HTTP_CODE} $(api_error_message)"
  logger Error "Check your inputs of either -z <Zone ID> or -Z <Zone Name>."
  logger Error "Use -h to display help."
  exit 1
fi

resolved_zone_id=$(printf '%s' "${API_RESPONSE}" | jq --raw-output '.zone.id // empty')
resolved_zone_name=$(printf '%s' "${API_RESPONSE}" | jq --raw-output '.zone.name // empty')

if [ "${zone_id}" != "" ] && [ "${zone_name}" != "" ]; then
  if [ "${resolved_zone_name}" != "${zone_name}" ]; then
    logger Error "Something went wrong. Could not find Zone ID."
    logger Error "Check your inputs of either -z <Zone ID> or -Z <Zone Name>."
    logger Error "Use -h to display help."
    exit 1
  fi
  zone_id="${resolved_zone_id}"
elif [ "${zone_id}" != "" ]; then
  zone_id="${resolved_zone_id}"
  zone_name="${resolved_zone_name}"
else
  zone_id="${resolved_zone_id}"
fi

if [ "${zone_id}" = "" ] || [ "${zone_name}" = "" ]; then
  logger Error "Something went wrong. Could not find Zone ID."
  logger Error "Check your inputs of either -z <Zone ID> or -Z <Zone Name>."
  logger Error "Use -h to display help."
  exit 1
fi

logger Info "Zone_ID: ${zone_id}"
logger Info "Zone_Name: ${zone_name}"

# URL-encode the record name for use in API paths (e.g. '@' -> '%40')
record_name_encoded=$(jq --raw-output --arg n "${record_name}" -n '$n | @uri')

# map primary record type to mandatory / best-effort pair
case "${record_type}" in
  A)
    primary_type="A"
    secondary_type="AAAA"
    primary_missing_msg="Apparently there is a problem in determining the public ip address."
    ;;
  AAAA)
    primary_type="AAAA"
    secondary_type="A"
    primary_missing_msg="It seems you don't have a IPv6 public address."
    ;;
  *)
    logger Error "Only record type \"A\" or \"AAAA\" are support for DynDNS."
    exit 1
    ;;
esac

# get current public IPv4 and IPv6 addresses
ipv4_addr=$(curl -s4 --connect-timeout 5 --max-time 15 https://ip.hetzner.com | grep -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$')
ipv6_addr=$(curl -s6 --connect-timeout 5 --max-time 15 https://ip.hetzner.com | grep -E '^[0-9a-fA-F]{1,4}(:[0-9a-fA-F]{0,4}){2,7}$')

if [ "${primary_type}" = "A" ]; then
  primary_addr="${ipv4_addr}"
  secondary_addr="${ipv6_addr}"
else
  primary_addr="${ipv6_addr}"
  secondary_addr="${ipv4_addr}"
fi

if [ "${primary_addr}" = "" ]; then
  logger Error "${primary_missing_msg}"
  exit 1
fi

# get all rrsets for this record name once (shared by A and AAAA)
if ! api_request GET "/zones/${zone_id}/rrsets?name=${record_name_encoded}"; then
  logger Error "Could not retrieve RRSets (curl error)."
  exit 1
fi

if [ "${API_HTTP_CODE}" != "200" ]; then
  logger Error "Could not retrieve RRSets: HTTP ${API_HTTP_CODE} $(api_error_message)"
  exit 1
fi

rrsets_json="${API_RESPONSE}"

exit_code=0

if ! update_rrset "${primary_type}" "${primary_addr}"; then
  exit_code=1
fi

if [ "${secondary_addr}" != "" ]; then
  if ! update_rrset "${secondary_type}" "${secondary_addr}"; then
    exit_code=1
  fi
else
  logger Info "No public address available for ${secondary_type} record - skipping."
fi

exit "${exit_code}"
