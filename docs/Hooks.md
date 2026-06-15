## Pre-Hooks and Post-Hooks

The Pre- and Post-Hooks are available through the corresponding environment variables. This allows to trigger actions just before and after certificates are issued or renewed.

If you set `ACME_PRE_HOOK` and/or `ACME_POST_HOOK` on the **acme-companion** container, **the actions for all certificates will be the same**. If you want specific actions to be run for specific certificates, set the `ACME_PRE_HOOK` / `ACME_POST_HOOK` environment variable(s) on the proxied container(s) instead. Default (on the **acme-companion** container) and per-container `ACME_PRE_HOOK` / `ACME_POST_HOOK` environment variables aren't combined : if both default and per-container variables are set for a given proxied container, the per-container variables will take precedence over the default.

If you want to run the same default hooks for most containers but not for some of them, you can set the `ACME_PRE_HOOK` / `ACME_POST_HOOK` environment variables to the Bash noop operator (ie, `ACME_PRE_HOOK=:`) on those containers.

#### Pre-Hook: `ACME_PRE_HOOK`
This command will be run before certificates are issued.

For example `echo 'start'` on the **acme-companion** container (setting a default Pre-Hook):
```shell
$ docker run --detach \
    --name nginx-proxy-acme \
    --volumes-from nginx-proxy \
    --volume /var/run/docker.sock:/var/run/docker.sock:ro \
    --volume acme:/etc/acme.sh \
    --env "DEFAULT_EMAIL=mail@yourdomain.tld" \
    --env "ACME_PRE_HOOK=echo 'start'" \
    nginxproxy/acme-companion
```

And on a proxied container (setting a per-container Pre-Hook):
```shell
$ docker run --detach \
    --name your-proxyed-app \
    --env "VIRTUAL_HOST=yourdomain.tld" \
    --env "LETSENCRYPT_HOST=yourdomain.tld" \
    --env "ACME_PRE_HOOK=echo 'start'" \
    nginx
```

#### Post-Hook: `ACME_POST_HOOK`
This command will be run after certificates are issued or renewed, regardless of whether the issuance succeeded or failed. Use the `ACME_EXIT_CODE` environment variable (see below) to determine the outcome.

For example `echo 'end'` on the **acme-companion** container (setting a default Post-Hook):
```shell
$ docker run --detach \
    --name nginx-proxy-acme \
    --volumes-from nginx-proxy \
    --volume /var/run/docker.sock:/var/run/docker.sock:ro \
    --volume acme:/etc/acme.sh \
    --env "DEFAULT_EMAIL=mail@yourdomain.tld" \
    --env "ACME_POST_HOOK=echo 'end'" \
    nginxproxy/acme-companion
```

And on a proxied container (setting a per-container Post-Hook):
```shell
$ docker run --detach \
    --name your-proxyed-app \
    --env "VIRTUAL_HOST=yourdomain.tld" \
    --env "LETSENCRYPT_HOST=yourdomain.tld" \
    --env "ACME_POST_HOOK=echo 'start'" \
    nginx
```

#### Environment Variables

When a hook command is executed, the following environment variables are automatically exported by **acme-companion** and can be used inside the hook command:

| Variable | Description | Pre-Hook | Post-Hook |
|---|---|---|---|
| `ACME_DOMAINS` | Comma-separated list of domains on the certificate | `example.com,www.example.com` | `example.com,www.example.com` |
| `ACME_BASE_DOMAIN` | The primary (base) domain of the certificate | `example.com` | `example.com` |
| `ACME_CERT_PATH` | Absolute path to the certificate directory | `/etc/nginx/certs/example.com` | `/etc/nginx/certs/example.com` |
| `ACME_CA_URI` | The ACME CA directory URL being used | `https://acme-v02.api.letsencrypt.org/directory` | `https://acme-v02.api.letsencrypt.org/directory` |
| `ACME_RENEW_ACTION` | The action being performed | `issue`, `renew`, or `force-renew` | `issue`, `renew`, or `force-renew` |
| `ACME_EXIT_CODE` | Exit code from the ACME client | *(empty)* | `0` on success, non-zero on failure |
| `ACME_ERROR_REASON` | Human-readable error description | *(empty)* | *(empty)* on success, error description on failure |

The `ACME_RENEW_ACTION` values are:
* `issue` — a new certificate is being obtained for the first time
* `renew` — an existing certificate is being renewed
* `force-renew` — a renewal was explicitly forced (e.g. via the `/app/force_renew` utility)

The `ACME_EXIT_CODE` and `ACME_ERROR_REASON` variables are only meaningful in the **post-hook**. In the pre-hook, they are always empty.

#### Notification Examples

##### Slack notification on certificate renewal

```shell
ACME_POST_HOOK='if [ "$ACME_EXIT_CODE" -eq 0 ]; then
  curl -s -X POST "https://hooks.slack.com/services/XXX/YYY/ZZZ" \
    -H "Content-Type: application/json" \
    -d "{\"text\": \"Certificate renewed for $ACME_DOMAINS (action: $ACME_ACTION)\"}";
else
  curl -s -X POST "https://hooks.slack.com/services/XXX/YYY/ZZZ" \
    -H "Content-Type: application/json" \
    -d "{\"text\": \"Certificate FAILED for $ACME_DOMAINS: $ACME_ERROR_REASON (exit code: $ACME_EXIT_CODE)\"}";
fi'
```

##### WeCom (Enterprise WeChat) notification

```shell
ACME_POST_HOOK='if [ "$ACME_EXIT_CODE" -eq 0 ]; then
  curl -s -X POST "https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=YOUR_KEY" \
    -H "Content-Type: application/json" \
    -d "{\"msgtype\": \"text\", \"text\": {\"content\": \"Certificate renewed: $ACME_DOMAINS\"}}";
else
  curl -s -X POST "https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=YOUR_KEY" \
    -H "Content-Type: application/json" \
    -d "{\"msgtype\": \"text\", \"text\": {\"content\": \"Certificate FAILED: $ACME_DOMAINS — $ACME_ERROR_REASON\"}}";
fi'
```

#### Limitations
* The commands that can be used in the hooks are limited to the commands available inside the **acme-companion** container. `curl` and `wget` are available, therefore it is possible to communicate with tools outside the container via HTTP, allowing for complex actions to be implemented outside or in other containers.
* Hooks are executed by **acme-companion** during its own certificate management loop. They are not stored in the ACME client configuration and will not fire if the ACME client is invoked independently outside of the companion.

#### Use-cases
* Changing some firewall rules just for the ACME authorization, so the ports 80 and/or 443 don't have to be publicly reachable at all time.
* Certificate "post processing" / conversion to another format.
* Sending success/failure notifications to Slack, WeCom, PagerDuty, or other monitoring platforms using the injected environment variables.
* Monitoring.
