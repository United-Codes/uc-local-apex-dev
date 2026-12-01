---
title: Upgrade APEX
description: Guide on how to upgrade any APEX version in the containerized UC Local APEX Dev
sidebar:
  order: 1
---

You don't depend on any changes to this project to upgrade APEX. As soon as an update is available, you can follow these steps to upgrade APEX in your local environment.

## Before you start

The upgrade needs free space. Run `shrink-space` first to reclaim unused space in the tablespaces:

```sh
./local-26ai.sh shrink-space
```

## Versions >= 26.2: use the upgrade script

Starting with version 26.2, this project ships a `scripts/upgrade-apex.sh` script that automates downloading the latest APEX, running the installer, copying the images, and reapplying the `INTERNAL` workspace settings (extended session timeout, ACLs, etc.).

```sh
./scripts/upgrade-apex.sh
```

### Choose the APEX version

Use `--apex` to choose the source. The value is `latest` (the default), a release number like `24.2`, a local `.zip` file, or a folder with an unzipped APEX.

```sh
./local-26ai.sh upgrade-apex --apex 24.2
```

The script checks the download before it changes anything. If the version does not exist, it stops.
The script refuses a downgrade. APEX cannot go back to an older release in place.

After a successful install, the script saves the value as `APEX_VERSION` in `.env`. A `rebuild` installs the same version again.
If you do not use `--apex`, the script uses `APEX_VERSION` from `.env`. If the key does not exist, it uses `latest`.

### Install APEX on a database without APEX

If you installed with `install.sh --apex none`, run `upgrade-apex --apex <value>`. This first install also sets the `ADMIN` password of the `INTERNAL` workspace to the `ORACLE_PASSWORD` value.
Then restart ORDS, so that it serves APEX:

```sh
./local-26ai.sh restart
```

The value `none` is valid only for `install.sh`. `upgrade-apex --apex none` stops with an error.

## Versions < 26.2: manual upgrade

### Download and unzip latest APEX version

```sh
# Using curl (pre-installed on macOS):
curl -fLO https://download.oracle.com/otn_software/apex/apex-latest.zip

# Or using wget:
wget https://download.oracle.com/otn_software/apex/apex-latest.zip

unzip apex-latest.zip
rm apex-latest.zip
rm -rf ./META-INF || true
```

### Perform the upgrade

```sh
cd apex
sql -name local-26ai-sys @apexins.sql TBS_APEX TBS_APEX TEMP /i/
exit;
```

(If you are still on 23ai use `SYSAUX` instead)

```sh
cd apex
sql -name local-23ai-sys @apexins.sql SYSAUX SYSAUX TEMP /i/
# (the connection is named local-23ai-sys on old 23ai installs)
exit;
```

### Update the images

```sh
cd ..
rm -rf ./apex-images || true
cp -r ./apex/images ./apex-images
```

If you get a popup error saying your files are outdated, you need to clear your browser cache.
