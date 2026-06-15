The container provide the following utilities (replace `nginx-proxy-acme` with the name or ID of your **acme-companion** container when executing the commands):

### Force certificates renewal
If needed, you can force a running **acme-companion** container to renew all certificates that are currently in use with the following command:

```bash
$ docker exec nginx-proxy-acme /app/force_renew
```

### Manually trigger the service loop
You can trigger the execution of the service loop before the hourly execution with:

```bash
$ docker exec nginx-proxy-acme /app/signal_le_service
```
Unlike the previous command, this won't force renewal of certificates that don't need to be renewed.

### Show certificates informations
To display informations about your existing certificates, use the following command:

```bash
$ docker exec nginx-proxy-acme /app/cert_status
```

For integration with a monitoring system, pass `--json` to get a machine readable
report instead of the human readable one:

```bash
$ docker exec nginx-proxy-acme /app/cert_status --json
```

This outputs a JSON array with one object per certificate. Each object contains the
certificate `subject`, the full list of `domains` (from the Subject Alternative Name
extension), the `cert_path`, the human readable `expiration` and its Unix
`expiration_timestamp`, the number of `days_remaining` before expiration, the `issuer`,
and a `needs_renewal` boolean. A certificate is flagged as needing renewal once
`days_remaining` drops to or below the renewal threshold (the `ACME_RENEW_AFTER` value,
60 days by default):

```json
[
  {
    "cert_path": "/etc/nginx/certs/example.com/fullchain.pem",
    "subject": "example.com",
    "domains": [
      "example.com",
      "www.example.com"
    ],
    "issuer": "Let's Encrypt R3",
    "expiration": "Sep 23 12:00:00 2026 GMT",
    "expiration_timestamp": 1790164800,
    "days_remaining": 89,
    "needs_renewal": false
  }
]
```