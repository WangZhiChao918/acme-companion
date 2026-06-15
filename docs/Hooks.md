## Pre-Hooks and Post-Hooks

The Pre- and Post-Hooks of [acme.sh](https://github.com/acmesh-official/acme.sh/) are available through the corresponding environment variables. This allows to trigger actions just before and after certificates are issued (see [acme.sh documentation](https://github.com/acmesh-official/acme.sh/wiki/Using-pre-hook-post-hook-renew-hook-reloadcmd)).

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
This command will be run after certificates are issued.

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

#### Injected environment variables

Before issuing or renewing a certificate, **acme-companion** exports a set of `ACME_HOOK_*` environment variables describing the certificate being processed. They are inherited by the `ACME_PRE_HOOK`, `ACME_POST_HOOK` and `ACME_NOTIFY_HOOK` commands, so your hook scripts can read them directly.

| Variable | Description |
|----------|-------------|
| `ACME_HOOK_DOMAINS` | Space-separated list of all the domains (SAN) on the certificate. |
| `ACME_HOOK_BASE_DOMAIN` | The first (base) domain of the certificate. |
| `ACME_HOOK_WILDCARD` | `true` if this is a wildcard certificate, `false` otherwise. |
| `ACME_HOOK_CHALLENGE` | The ACME challenge type used (`HTTP-01` or `DNS-01`). |
| `ACME_HOOK_CA_URI` | Directory URI of the ACME CA used for this certificate. |
| `ACME_HOOK_CERT_DIR` | Absolute path of the certificate directory inside the container. |
| `ACME_HOOK_CERT_FILE` | Absolute path of `cert.pem`. |
| `ACME_HOOK_KEY_FILE` | Absolute path of `key.pem`. |
| `ACME_HOOK_CHAIN_FILE` | Absolute path of `chain.pem`. |
| `ACME_HOOK_FULLCHAIN_FILE` | Absolute path of `fullchain.pem`. |

The variables below describe the **outcome** of the issuance and are only meaningful for the `ACME_NOTIFY_HOOK`, which runs *after* `acme.sh` returns. They are reset to an empty value before each issuance, so the `ACME_PRE_HOOK` and `ACME_POST_HOOK` — which run *before* the outcome is known — will always see them empty.

| Variable | Description |
|----------|-------------|
| `ACME_HOOK_ACTION` | `issued`, `renewed`, `skipped` (renewal not yet due) or `error`. |
| `ACME_HOOK_EXIT_CODE` | The `acme.sh` exit code (`0` success, `2` renewal skipped, anything else is an error). |
| `ACME_HOOK_ERROR` | Empty on success or skip; a short message such as `acme.sh exited with code 1` on error. |

#### Notify-Hook: `ACME_NOTIFY_HOOK`

Unlike the Pre- and Post-Hooks, which are passed to `acme.sh`, the Notify-Hook is run by **acme-companion** itself **after every issuance attempt** — whether the certificate was issued, renewed, skipped (renewal not yet due), or the attempt failed. Because `acme.sh` provides no hook that fires on failure, this is the recommended way to send notifications on success *and* failure (for example to Slack or 企业微信 / WeChat Work).

In addition to the [injected environment variables](#injected-environment-variables) shared with the other hooks, the Notify-Hook also receives the outcome variables `ACME_HOOK_ACTION`, `ACME_HOOK_EXIT_CODE` and `ACME_HOOK_ERROR`.

As with the Pre- and Post-Hooks, a per-container `ACME_NOTIFY_HOOK` takes precedence over a default one set on the **acme-companion** container, and the two aren't combined.

For example, setting a default Notify-Hook on the **acme-companion** container:
```shell
$ docker run --detach \
    --name nginx-proxy-acme \
    --volumes-from nginx-proxy \
    --volume /var/run/docker.sock:/var/run/docker.sock:ro \
    --volume acme:/etc/acme.sh \
    --env "DEFAULT_EMAIL=mail@yourdomain.tld" \
    --env 'ACME_NOTIFY_HOOK=echo "$ACME_HOOK_ACTION $ACME_HOOK_DOMAINS (exit $ACME_HOOK_EXIT_CODE)"' \
    nginxproxy/acme-companion
```

And on a proxied container (setting a per-container Notify-Hook):
```shell
$ docker run --detach \
    --name your-proxyed-app \
    --env "VIRTUAL_HOST=yourdomain.tld" \
    --env "LETSENCRYPT_HOST=yourdomain.tld" \
    --env 'ACME_NOTIFY_HOOK=echo "$ACME_HOOK_ACTION $ACME_HOOK_DOMAINS (exit $ACME_HOOK_EXIT_CODE)"' \
    nginx
```

A Slack-style notification using `curl`. Note the single quotes around the whole command: this keeps the `ACME_HOOK_*` variables from being expanded by your shell when the container is created, so they're expanded at hook run time instead.
```shell
ACME_NOTIFY_HOOK='curl -fsS -X POST -H "Content-Type: application/json" \
  --data "{\"text\":\"acme-companion: $ACME_HOOK_ACTION $ACME_HOOK_DOMAINS (exit code $ACME_HOOK_EXIT_CODE) $ACME_HOOK_ERROR\"}" \
  "$SLACK_WEBHOOK_URL"'
```

#### Verification:
If you want to check wether the hook-command is delivered properly to [acme.sh](https://github.com/acmesh-official/acme.sh/), you should check `/etc/acme.sh/[EMAILADDRESS]/[DOMAIN]/[DOMAIN].conf`.
The variable `Le_PreHook` contains the Pre-Hook-Command base64 encoded.
The variable `Le_PostHook` contains the Post-Hook-Command base64 encoded.

#### Limitations
* The commands that can be used in the hooks are limited to the commands available inside the **acme-companion** container. `curl` and `wget` are available, therefore it is possible to communicate with tools outside the container via HTTP, allowing for complex actions to be implemented outside or in other containers.

#### Use-cases
* Changing some firewall rules just for the ACME authorization, so the ports 80 and/or 443 don't have to be publicly reachable at all time.
* Certificate "post processing" / conversion to another format.
* Monitoring.
