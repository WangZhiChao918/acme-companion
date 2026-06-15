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

### Run a preflight configuration check
Before requesting certificates, you can scan the running containers for web frontends whose configuration would prevent certificate issuance (missing `VIRTUAL_HOST`, missing `LETSENCRYPT_HOST`, or a `VIRTUAL_PORT` that does not match one of the container's exposed ports):

```bash
$ docker exec nginx-proxy-acme /app/preflight_check
```

This command only reads container metadata and never modifies any container. It exits with a non-zero status when at least one web frontend container has an incomplete configuration, so it can be used as a preflight gate in scripts.