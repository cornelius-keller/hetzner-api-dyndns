#!/bin/sh
# DynDNS Script for Hetzner DNS by FarrowStrange
# v2.0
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
  -T  - Record type (Default: A)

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
    API_RESPONSE=$(curl -sS --location \
      --header 'Accept: application/json' \
      --header "Authorization: Bearer ${auth_api_token}" \
      --write-out '\n%{http_code}' \
      "${api_base}${_api_path}") || return 1
  else
    API_RESPONSE=$(curl -sS --location \
      --request "${_api_method}" \
      --header 'Accept: application/json' \
      --header 'Content-Type: application/json' \
      --header "Authorization: Bearer ${auth_api_token}" \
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
  ''|*[!0-9]*)
    logger Error "TTL must be an integer (got '${record_ttl}')."
    exit 1
    ;;
esac

# get all zones
if ! api_request GET "/zones"; then
  logger Error "Could not retrieve zones (curl error)."
  exit 1
fi

if [ "${API_HTTP_CODE}" != "200" ]; then
  logger Error "Could not retrieve zones: HTTP ${API_HTTP_CODE} $(api_error_message)"
  exit 1
fi

# check if either zone_id or zone_name is correct
if [ "$(printf '%s' "${API_RESPONSE}" | jq --raw-output '.zones[] | select(.name=="'"${zone_name}"'") | .id')" = "" ] && \
   [ "$(printf '%s' "${API_RESPONSE}" | jq --raw-output '.zones[] | select((.id|tostring)=="'"${zone_id}"'") | .name')" = "" ]; then
  logger Error "Something went wrong. Could not find Zone ID."
  logger Error "Check your inputs of either -z <Zone ID> or -Z <Zone Name>."
  logger Error "Use -h to display help."
  exit 1
fi

# get zone_id if zone_name is given and in zones
if [ "${zone_id}" = "" ]; then
  zone_id=$(printf '%s' "${API_RESPONSE}" | jq --raw-output '.zones[] | select(.name=="'"${zone_name}"'") | .id')
fi

# get zone_name if zone_id is given and in zones
if [ "${zone_name}" = "" ]; then
  zone_name=$(printf '%s' "${API_RESPONSE}" | jq --raw-output '.zones[] | select((.id|tostring)=="'"${zone_id}"'") | .name')
fi

logger Info "Zone_ID: ${zone_id}"
logger Info "Zone_Name: ${zone_name}"

if [ "${record_name}" = "" ]; then
  logger Error "Missing option for record name: -n <Record Name>"
  logger Error "Use -h to display help."
  exit 1
fi

# record names must be lowercase and must not end with a dot
record_name=$(printf '%s' "${record_name}" | tr '[:upper:]' '[:lower:]')
record_name=$(printf '%s' "${record_name}" | sed 's/\.$//')

# URL-encode the record name for use in API paths (e.g. '@' -> '%40')
record_name_encoded=$(jq --raw-output --arg n "${record_name}" -n '$n | @uri')

# get current public ip address
if [ "${record_type}" = "AAAA" ]; then
  logger Info "Using IPv6, because AAAA was set as record type."
  cur_pub_addr=$(curl -s6 https://ip.hetzner.com | grep -E '^([0-9a-fA-F]{0,4}:){1,7}[0-9a-fA-F]{0,4}$')
  if [ "${cur_pub_addr}" = "" ]; then
    logger Error "It seems you don't have a IPv6 public address."
    exit 1
  else
    logger Info "Current public IP address: ${cur_pub_addr}"
  fi
elif [ "${record_type}" = "A" ]; then
  logger Info "Using IPv4, because A was set as record type."
  cur_pub_addr=$(curl -s4 https://ip.hetzner.com | grep -E '^([0-9]+(\.|$)){4}')
  if [ "${cur_pub_addr}" = "" ]; then
    logger Error "Apparently there is a problem in determining the public ip address."
    exit 1
  else
    logger Info "Current public IP address: ${cur_pub_addr}"
  fi
else
  logger Error "Only record type \"A\" or \"AAAA\" are support for DynDNS."
  exit 1
fi

# get the rrset (the new API manages RRSets, identified by name and type)
if ! api_request GET "/zones/${zone_id}/rrsets?name=${record_name_encoded}"; then
  logger Error "Could not retrieve RRSets (curl error)."
  exit 1
fi

if [ "${API_HTTP_CODE}" != "200" ]; then
  logger Error "Could not retrieve RRSets: HTTP ${API_HTTP_CODE} $(api_error_message)"
  exit 1
fi

rrset_info=$(printf '%s' "${API_RESPONSE}" | jq --compact-output --arg name "${record_name}" --arg type "${record_type}" \
  '.rrsets[] | select(.name == $name and .type == $type)')

logger Info "RRSet: ${record_name}/${record_type}"

if [ "${rrset_info}" = "" ]; then
# create a new rrset
  echo "DNS record \"${record_name}\" does not exist - will be created."
  create_body=$(jq --null-input --arg name "${record_name}" --arg type "${record_type}" \
    --argjson ttl "${record_ttl}" --arg value "${cur_pub_addr}" \
    '{name: $name, type: $type, ttl: $ttl, records: [{value: $value}]}')

  if ! api_request POST "/zones/${zone_id}/rrsets" "${create_body}"; then
    logger Error "Unable to create record: \"${record_name}\" (curl error)."
    exit 1
  fi
  if [ "${API_HTTP_CODE}" != "201" ]; then
    logger Error "Unable to create record: \"${record_name}\": HTTP ${API_HTTP_CODE} $(api_error_message)"
    exit 1
  fi

  action_id=$(printf '%s' "${API_RESPONSE}" | jq --raw-output '.action.id // empty')
  if [ "${action_id}" != "" ] && ! wait_for_action "${action_id}"; then
    exit 1
  fi
  logger Info "DNS record \"${record_name}\" created successfully with ${cur_pub_addr}"
else
# check if update is needed
  cur_dyn_addr=$(printf '%s' "${rrset_info}" | jq --raw-output --arg value "${cur_pub_addr}" \
    '.records[] | select((.value | ascii_downcase) == ($value | ascii_downcase)) | .value' | head -n 1)
  cur_dyn_ttl=$(printf '%s' "${rrset_info}" | jq --raw-output '.ttl // empty')

  if [ "${cur_dyn_addr}" != "" ]; then
    logger Info "Currently set IP address: ${cur_dyn_addr}"
  else
    logger Info "Currently set IP address: $(printf '%s' "${rrset_info}" | jq --raw-output '.records[0].value // "none"')"
  fi
  logger Info "Currently set TTL: ${cur_dyn_ttl:-zone default}"

  if [ "${cur_dyn_addr}" != "" ] && [ "${cur_dyn_ttl}" = "${record_ttl}" ]; then
    logger Info "DNS record \"${record_name}\" is up to date - nothing to do."
    exit 0
  fi

  logger Info "DNS record \"${record_name}\" is no longer valid - updating record"

  # change the TTL first, if needed (the API requires an explicit action for this)
  if [ "${cur_dyn_ttl}" != "${record_ttl}" ]; then
    ttl_body=$(jq --null-input --argjson ttl "${record_ttl}" '{ttl: $ttl}')
    if ! api_request POST "/zones/${zone_id}/rrsets/${record_name_encoded}/${record_type}/actions/change_ttl" "${ttl_body}"; then
      logger Error "Unable to change TTL of record: \"${record_name}\" (curl error)."
      exit 1
    fi
    if [ "${API_HTTP_CODE}" != "201" ]; then
      logger Error "Unable to change TTL of record: \"${record_name}\": HTTP ${API_HTTP_CODE} $(api_error_message)"
      exit 1
    fi
    action_id=$(printf '%s' "${API_RESPONSE}" | jq --raw-output '.action.id // empty')
    if [ "${action_id}" != "" ] && ! wait_for_action "${action_id}"; then
      exit 1
    fi
  fi

  # update the records
  set_body=$(jq --null-input --arg value "${cur_pub_addr}" '{records: [{value: $value}]}')
  if ! api_request POST "/zones/${zone_id}/rrsets/${record_name_encoded}/${record_type}/actions/set_records" "${set_body}"; then
    logger Error "Unable to update record: \"${record_name}\" (curl error)."
    exit 1
  fi
  if [ "${API_HTTP_CODE}" != "201" ]; then
    logger Error "Unable to update record: \"${record_name}\": HTTP ${API_HTTP_CODE} $(api_error_message)"
    exit 1
  fi

  action_id=$(printf '%s' "${API_RESPONSE}" | jq --raw-output '.action.id // empty')
  if [ "${action_id}" != "" ] && ! wait_for_action "${action_id}"; then
    exit 1
  fi

  logger Info "DNS record \"${record_name}\" updated successfully"
fi
