[![owncast](https://snapcraft.io/owncast/badge.svg)](https://snapcraft.io/owncast) [![📦 Publish Snap](https://github.com/kz6fittycent/owncast/actions/workflows/publish-snap.yml/badge.svg)](https://github.com/kz6fittycent/owncast/actions/workflows/publish-snap.yml)

# Owncast Snap

Snap packaging for [Owncast](https://owncast.online), a self-hosted live video and web chat server.
The snap builds Owncast from source at the newest upstream release and ships ffmpeg with it.

## Install

```
sudo snap install owncast
```

Owncast runs as a background service and starts on its own.

## First run

1. Open http://localhost:8080/admin (or your server's address).
2. Log in as `admin` with the password `abc123`. **Change it right away** on the admin page.
3. In OBS (or similar), stream to `rtmp://<server>:1935/live` with the stream key from the admin page.
4. Viewers watch at http://localhost:8080.

## Settings

Ports and the listen address can be set from the admin page, or from the command line
(handy if port 8080 is already taken and you can't reach the admin page):

```
sudo snap set owncast webserver-port=8081
sudo snap set owncast webserver-ip=0.0.0.0
sudo snap set owncast rtmp-port=1935
```

Setting one restarts the service. A value set this way is reapplied every time the service starts,
so it wins over the admin page. To hand it back to the admin page:

```
sudo snap unset owncast webserver-port
```

## Service and data

```
sudo snap logs owncast -n 50     # recent log output
sudo snap restart owncast
sudo snap stop owncast
```

Everything Owncast stores (database, logs, backups, uploaded files, HLS segments) is in
`/var/snap/owncast/common/data`.

## Hardware encoding (GPU)

Pick the encoder on the admin page: **Video → Codec**. Owncast lists every encoder ffmpeg offers:

| Encoder | Hardware | What the snap needs |
| --- | --- | --- |
| x264 | CPU (default) | nothing |
| NVENC | NVIDIA | the NVIDIA driver on the host |
| VA-API | Intel / AMD | nothing extra |
| QuickSync | Intel (Tiger Lake and newer) | nothing extra |
| V4L2 M2M | Raspberry Pi | `sudo snap connect owncast:camera` |

The GPU libraries come from the `mesa-2404` snap, which is installed and connected
automatically. If it ever isn't:

```
sudo snap install mesa-2404
sudo snap connect owncast:gpu-2404 mesa-2404
sudo snap restart owncast
```

## Docs

- [Owncast documentation](https://owncast.online/docs/)
- [Snap issues](https://github.com/kz6fittycent/owncast/issues)
