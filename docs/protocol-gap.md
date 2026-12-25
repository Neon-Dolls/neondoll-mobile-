# Wire-contract gap and minimal Core change

References inspected:

- Mobile baseline: `c055321`
- Core and reference Shell Body: `5bba63d3db384ac1ea3d5b15fed33e4aa6ccb459`
- Canonical sources: `DollNetwork/enrollment.go`, `DollNetwork/enrollment_signing.go`, `DollLink/Authentication/types.go`, `DollLink/Execution/types.go`, `DollLink/SessionControl/types.go`, and `Body/pairing_client.go`

## Android tunnel provisioning

Canonical enrollment returns only a membership reference. Android additionally needs the Body/Core overlay addresses, Core WG public key, explicit direct UDP endpoint, narrow allowed prefixes, and Doll Link overlay port. Legacy `/v1/pair` is not authenticated enrollment; its bootstrap URLs are not WG UDP endpoints. Mobile refuses to guess.

Smallest compatible change: successful redeem returns the existing `receipt` plus an independently Core-signed `network` object. Use the existing length-prefixed transcript:

```text
type: enrollment.network
fields: core_id, body_id, membership_reference, body_address, core_address,
        core_wg_public_key (raw 32 bytes), core_udp_endpoint,
        doll_link_port (base-10 string), allowed_ips (comma-joined canonical strings)
```

```json
{"receipt":{"...":"existing EnrollmentReceipt"},"network":{"body_addresses":["fdxx::2/128"],"core_addresses":["fdxx::1"],"core_wg_public_key":"standard-base64-32-bytes","core_udp_endpoint":"vpn.example.test:51820","doll_link_port":8081,"allowed_ips":["fdxx::/64"],"signature":"unpadded-base64url-ed25519"}}
```

The UDP endpoint must come from deployment configuration, never the enrollment URL.

## Authenticated geo observations

No sensor-observation/ack envelope exists. Add `body.sensor.observation` and `body.sensor.ack` on an authenticated Doll Link. Core should uniquely persist `(body_id, deduplication_id)`, replay the same ack for retries, and reject unauthenticated frames.

The proposed app frame carries stable place and deduplication IDs, local name, enter/exit, measured coordinates, observation time, accuracy, and separately labelled saved-place center. It sends transitions only—no fake chat or continuous upload. Durable retry remains disabled until Core implements acknowledgement; inventing success would lose events.
