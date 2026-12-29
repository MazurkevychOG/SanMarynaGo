# Encrypted routing backups and restore verification

This package backs up the private Gateway registry, completed immutable OSRM graph versions and the server configuration needed to bring routing back after host loss. It uses Restic so backups are encrypted, deduplicated and incremental. No backup storage provider or paid service is hard-coded.

## What is included

- Private routing registry (including active backend metadata and graph versions).
- Every completed OSRM version directory with a valid manifest and matching primary `.osrm` graph file, including rollback versions.
- Caddy routing configuration and regional proxy snippets, when present.
- Gateway, road-enrichment and OSRM-monitor environment files, when present. These can contain secrets; they are included only inside Restic's encrypted repository.
- PBF source downloads, MD5 sidecars and lock files are excluded. They can be downloaded again and are not needed to run an already-built graph.

Before creating a snapshot, the script validates the Gateway registry and confirms every enabled backend's graph version has a completed graph directory. It refuses to report success if an active graph is missing. Incomplete staging folders are not treated as completed backups.

## Storage and security

Use a separate remote repository (S3-compatible object storage or SFTP) or a physically separate backup host. A repository on the same disk as the router does not protect against disk or host failure. Storage provider fees, quotas and egress policies depend on the selected provider; Restic itself is open source.

Restic encrypts and authenticates repository contents. The repository password is essential: if it is lost, the backup cannot be decrypted. Keep a separate offline copy of the password and remote-storage recovery credentials. Do not put real credentials, repository URLs containing credentials, or the password in Git.

On the server, create the private configuration:

~~~bash
sudo install -d -m 0700 /etc/sanmarynago
sudo install -o root -g root -m 0600 routing/backup/routing-backup.env.example /etc/sanmarynago/routing-backup.env
sudo nano /etc/sanmarynago/routing-backup.env
sudo sh -c 'umask 077; openssl rand -base64 48 > /etc/sanmarynago/restic-password'
sudo chmod 0600 /etc/sanmarynago/restic-password
~~~

Set `RESTIC_REPOSITORY` and the appropriate provider credentials in the private environment file. The first initialization is performed once:

~~~bash
sudo bash -c 'set -a; . /etc/sanmarynago/routing-backup.env; set +a; restic init'
~~~

If the repository is S3-compatible, configure the provider's access key, secret key and region in that private file. For SFTP, configure root's SSH key and known_hosts separately. The example repository URL is deliberately a placeholder.

## Install and enable schedules

The Ubuntu host bootstrap installs Restic and copies the systemd units, but leaves the backup timers disabled until a remote repository and password have been configured. On an existing deployment, install them manually:

~~~bash
sudo cp routing/backup/systemd/*.service routing/backup/systemd/*.timer /etc/systemd/system/
sudo systemctl daemon-reload
~~~

After initializing the repository and verifying credentials, configure an optional private alert webhook in `/etc/sanmarynago/routing-backup.env` (`ROUTING_BACKUP_ALERT_WEBHOOK_URL`). The endpoint receives JSON POST events; an optional bearer token can be set with `ROUTING_BACKUP_ALERT_BEARER_TOKEN`. Keep the URL/token private. Without a webhook, events are still written to the systemd journal.\n\nThen enable daily backup, weekly restore verification, daily freshness monitoring and (after configuring its separate environment file) storage monitoring:

~~~bash
sudo systemctl enable --now sanmarynago-routing-backup.timer
sudo systemctl enable --now sanmarynago-routing-backup-verify.timer
sudo systemctl start sanmarynago-routing-backup.service
sudo systemctl status sanmarynago-routing-backup.timer sanmarynago-routing-backup-verify.timer sanmarynago-storage-monitor.timer
~~~

Daily backup retention is seven daily, four weekly and six monthly snapshots. A backup snapshot is confirmed before old snapshots are pruned. The freshness monitor runs daily at 05:00 and alerts if the newest successful snapshot is older than 36 hours (configurable with ROUTING_BACKUP_MAX_AGE_SECONDS). While stale, repeat alerts are limited to once per 24 hours by default (ROUTING_BACKUP_STALE_REPEAT_SECONDS). The separate storage monitor runs daily at 05:30; see routing/osrm/README for disk thresholds and growth forecasting. Configure its private environment file before enabling it.

## Manual operations

~~~bash
sudo systemctl start sanmarynago-routing-backup.service
sudo journalctl -u sanmarynago-routing-backup.service -n 100 --no-pager
sudo systemctl start sanmarynago-routing-backup-verify.service
sudo journalctl -u sanmarynago-routing-backup-verify.service -n 150 --no-pager\nsudo systemctl start sanmarynago-routing-backup-freshness.service\nsudo journalctl -u sanmarynago-routing-backup-freshness.service -n 100 --no-pager
~~~

The weekly verification restores the latest registry and each active OSRM graph into a temporary directory, validates the restored registry and graph manifests, then runs a Restic repository metadata/integrity check. The active graph files are read during the actual restore, so this verifies the data needed to serve current routes without forcing a full reread of every historical graph each week. The temporary restore is removed after success. Set `OSRM_BACKUP_KEEP_RESTORE=true` to retain it for inspection. This is a real restore test, not just a snapshot listing. It deliberately restores active graphs rather than all historical versions to limit network and disk use; historical versions remain encrypted in the repository.

If the active registry points to a graph that is missing from the host's version store, the backup job fails closed. Resolve the missing graph before treating backup status as healthy.

\n## Administrator notifications\n\nThe backup and restore jobs are run through `run-backup-job.sh`. A successful first run and recovery after a failed state generate a success event; a failed backup or restore verification generates a failure event. Repeated healthy runs do not send success messages. The freshness monitor sends a stale event when no recent snapshot exists and a recovery event after a fresh snapshot is available. Stale alerts are deduplicated and repeated only after the configured interval.\n\nWebhook event names: `backup_succeeded`, `backup_failed`, `restore_verification_succeeded`, `restore_verification_failed`, `backup_stale`, and `backup_fresh`. Payloads include the event, short detail and ISO timestamp; repository credentials, graph coordinates and backup contents are never sent. Delivery failures are written to the journal and do not hide the original backup/verification result.\n\nInspect recent events with `journalctl -u sanmarynago-routing-backup.service -u sanmarynago-routing-backup-verify.service -u sanmarynago-routing-backup-freshness.service`.\n\n## Recovery outline

1. Provision a replacement Linux host and install Docker, Node.js, Restic and the repository checkout.
2. Recover the Restic password and remote-storage credentials from the separate offline copy.
3. Restore the latest snapshot to a staging directory; do not immediately overwrite a running configuration.
4. Copy the restored OSRM version directories and private registry/configuration to their intended paths with restrictive ownership and permissions.
5. Run strict registry validation, verify each active graph manifest and start the regional OSRM containers.
6. Restore the Gateway and reverse-proxy services, then test local nearest and route endpoints before enabling public traffic.
7. Keep the old host or its disk untouched until the replacement is verified.

The restore-verification script provides a safe staging restore for the registry and currently active graphs. Full disaster recovery should be rehearsed on a separate host before production use.

## Current status

This is repository automation and CI-tested shell logic. No remote repository, credentials, password, storage bucket or Linux host has been configured yet. No real backup has been created. Select a storage destination and configure credentials before enabling the timers.


## Restore verification: graph bytes and OSRM image identity

The weekly restore test validates more than Restic's encrypted repository metadata. For every graph referenced by the restored active registry it now:

1. Restores the complete version directory, including its manifest and all OSRM component files, into the isolated restore target.
2. Checks the graph version in the restored manifest against the restored registry.
3. Runs `routing/osrm/verify-built-graph.sh` against the restored directory. This validates the exact component inventory, required MLD files, file sizes and SHA-256 hashes.
4. Runs `routing/osrm/verify-osrm-image.sh` against the restored manifest. The replacement host must have the exact recorded Docker image ID locally, and the recorded repository digest must match when one was captured.
5. Runs `restic check` to validate repository integrity.

A successful restore therefore proves that the restored active graph bytes match their manifest and that the exact OSRM runtime image required by that graph is available on the host. If a graph file was corrupted in the backup, or the local image tag now resolves to a different image, verification fails and the job reports failure. It does not silently pull or substitute a new image during a restore check.

CI simulates the restore with a complete graph fixture and Docker/Restic test doubles. It tests the successful path, a corrupted restored graph and a mismatched local OSRM image. This is automated regression coverage, not a claim that a real remote backup has already been restored. A real restore drill still requires the configured Restic repository, credentials and Linux host.


## Optional full OSRM runtime drill after restore

The weekly restore verification can also start each restored active graph in a temporary, loopback-only Docker container and run the representative route suite stored in its immutable manifest. Enable this explicitly in the private service environment with `OSRM_BACKUP_RUNTIME_TEST=true`. The drill starts the exact immutable image ID already verified against the manifest, mounts the restored graph read-only, waits for an OSRM nearest-point response, then runs all stored urban, rural and inter-settlement route tests (including turn-by-turn steps and endpoint snap-distance checks). The temporary container is removed whether the test succeeds or fails. It never changes the active Gateway registry or replaces a live router. Because this temporarily loads another copy of each active graph, enable it only on a host with sufficient spare RAM and CPU; leave it disabled if the weekly integrity-only restore is preferable. CI uses a local HTTP fixture and Docker test double, not a real OSRM graph.
