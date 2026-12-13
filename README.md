# Hetzner API DynDNS

A small script to dynamically update DNS records using the Hetzner Cloud DNS-API. Feel free to propose changes.

**Heads up:** Hetzner shut down the old DNS Console & API (`dns.hetzner.com`) in May 2026 and moved DNS into the Hetzner Console. This script (v2.1) targets the new Hetzner Cloud DNS API.

**Hetzner Cloud DNS API Doc:**

https://docs.hetzner.cloud/reference/cloud#zones

# Preparations

## Install tools

- [`curl`](https://curl.se/)
- [`jq`](https://jqlang.github.io/jq/): [install](https://jqlang.github.io/jq/download/)

## Generate Access Token

First, a new access token must be created in the [Hetzner Console](https://console.hetzner.com/) (Project → Security → API Tokens). It needs **Read & Write** permissions, and the DNS zone must be located in the same project as the token. This should be copied immediately, because for security reasons it will not be possible to display the token later. But you can generate as many tokens as you like.

> **Note:** Tokens created in the old DNS Console (dns.hetzner.com) do not work with the new API. Make sure your zone has been migrated to the Hetzner Console.

# Usage
You store your Access Token either in the script or set it as an OS environment variable. To store it in the script replace `<your-hetzner-dns-api-token>` in the following line in the script.

```
...
auth_api_token=${HETZNER_AUTH_API_TOKEN:-'<your-hetzner-dns-api-token>'}
...
```

As soon as the token is deposited, the script can be called with the appropriate parameters. This allows several DynDNS records to be created in different zones. Optionally, the TTL and the record type can be specified. It is advisable to keep the TTL as low as possible, so that changed records are used as soon as possible.

Since v2.1 the script is dual-stack capable: one run updates (or creates) both the A record (IPv4) and the AAAA record (IPv6) for the same record name, both with the same TTL. The `-T` parameter selects the primary record type; the other address family is updated as well whenever a public address for it is available. With `-T A` (the default) a public IPv4 address is mandatory — if none can be determined the script exits with an error — while a missing IPv6 address only skips the AAAA record. With `-T AAAA` it is the other way around: the IPv6 address is mandatory, the A record is updated best-effort.

**Upgrading from earlier versions:**
- If you previously ran two separate cronjobs for the same record (`-T A` and `-T AAAA`), collapse them into a single cronjob. Because each run now updates both families, two concurrent runs will race on the same RRSets.
- An AAAA record is now created automatically whenever outbound IPv6 connectivity is available. Make sure your firewall permits inbound IPv6 traffic before relying on that record, and keep in mind that the script publishes the host's outbound IPv6 source address, which on systems with IPv6 privacy extensions enabled may be a temporary address that rotates periodically.

> **Note:** The old `-r <Record ID>` parameter was removed. In the new API, records (RRSets) are identified by their name and type instead of an ID. If a record does not exist yet, it is created automatically.

```
./dyndns.sh [ -z <Zone ID> | -Z <Zone Name> ] -n <Record Name> [-t <TTL>] [-T <Record Type>]
```

To keep your DynDNS Records up to date, you have to create a cronjob that calls the script periodically.

**Examples:**
You have several possibilities to call the script. In these examples it is called periodically every 5 minutes and updates the DNS entry if necessary.

In the first example only the API token is passed as environment variable and the remaining information as parameters. This allows for example to set multiple DynDNS entries in different zones when the script is called multiple times with different parameters.
```
HETZNER_AUTH_API_TOKEN='<your-hetzner-dns-api-token>'

*/5 * * * * /usr/bin/dyndns.sh -Z example.com -n dyn
```

You can also pass all information as an environment variables to create a DynDNS entry.
```
HETZNER_AUTH_API_TOKEN='<your-hetzner-dns-api-token>'
HETZNER_ZONE_NAME='example.com'
HETZNER_RECORD_NAME='dyn'

*/5 * * * * /usr/bin/dyndns.sh
```

# OS Environment Variables

You can use the following enviroment variables.

|NAME                   | Value                            | Description                                                     |
|:----------------------|----------------------------------|:----------------------------------------------------------------|
|HETZNER_AUTH_API_TOKEN | 925bf046408b55c313740eef2bc18b1e | Your Hetzner API access token (Hetzner Console, Read & Write)   |
|HETZNER_ZONE_NAME      | example.com                      | The zone name                                                   |
|HETZNER_ZONE_ID        | 816467                           | The zone ID. Use either the zone name or the zone ID. Not both. |
|HETZNER_RECORD_NAME    | dyn                              | The record name. '@' to set the record for the zone itself.     |
|HETZNER_RECORD_TTL     | 120                              | The TTL of the record. Default(60)                              |
|HETZNER_RECORD_TYPE    | AAAA                             | The primary record type. The other family (A/AAAA) is updated as well when an address is available. Default(A) |
|HETZNER_API            | https://api.hetzner.cloud/v1     | API base URL. Override only for testing.                        |

# Help
Type `-h` to display help page.
```
./dyndns.sh -h
```
```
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
```
# Additional stuff
## Get all Zones
If you want to get all zones in your account and check the desired zone ID.
```
curl -H "Authorization: Bearer ${apitoken}" "https://api.hetzner.cloud/v1/zones" | jq
```
## Get an RRSet (record)
In the new API, records are grouped into RRSets, identified by name and type.
```
curl -s --location \
    --request GET "https://api.hetzner.cloud/v1/zones/${zone_id}/rrsets?name=${record_name}" \
    --header "Authorization: Bearer ${apitoken}" | \
    jq '.rrsets[] | select(.type == "'"${record_type}"'")'
```
## Add Record manually
Use the zone ID to create an RRSet with a single record. Note that the API returns an asynchronous action which must complete before the change is applied.
```
curl -X "POST" "https://api.hetzner.cloud/v1/zones/${zone_id}/rrsets" \
     -H 'Content-Type: application/json' \
     -H "Authorization: Bearer ${apitoken}" \
     -d '{
  "name": "dyn",
  "type": "A",
  "ttl": 60,
  "records": [
    { "value": "'"${yourpublicip}"'" }
  ]
}'
```
