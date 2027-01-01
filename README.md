# Docker NRPE Container

NRPE (Nagios Remote Plugin Executor) container with additional monitoring plugins. Built on Alpine Linux for minimal footprint and enhanced security.

**Note**: This container is primarily maintained for the author's specific needs and includes several custom monitoring scripts that might not be useful for general purposes. It was originally created in 2017 and has evolved to meet specific monitoring requirements.

## Features

- Based on Alpine Linux for minimal image size
- Includes standard Nagios plugins
- Additional custom checks including Docker, Swarm, backup monitoring, and various system metrics

## Installation

Pull from Docker Hub:
```bash
docker pull mikenowak/nrpe
```

## Usage

### Basic Run Command
```bash
docker run -d --restart unless-stopped \
  -v /:/rootfs:ro \
  -v /var/run:/var/run:rw \
  -v /sys:/sys:ro \
  -v /var/lib/docker/:/var/lib/docker:ro \
  --privileged \
  --net=host \
  --ipc=host \
  --pid=host \
  -e NAGIOS_SERVER="1.2.3.4" \
  mikenowak/nrpe
```

### Required Environment Variables

- `NAGIOS_SERVER`: IP address of your Nagios monitoring server

### Volume Mounts

The container requires several mounts to function properly:
- `/:/rootfs:ro`: Root filesystem (read-only)
- `/var/run:/var/run:rw`: Runtime directory
- `/sys:/sys:ro`: System information
- `/var/lib/docker/:/var/lib/docker:ro`: Docker information (for Docker checks)

### Docker Compose Example

```yaml
version: '3.8'

services:
  nrpe:
    image: mikenowak/nrpe
    environment:
      - NAGIOS_SERVER=1.2.3.4
    volumes:
      - /:/rootfs:ro
      - /var/run:/var/run:rw
      - /sys:/sys:ro
      - /var/lib/docker/:/var/lib/docker:ro
    privileged: true
    network_mode: host
    ipc: host
    pid: host
    restart: unless-stopped
```

### Docker Swarm Example

To run one NRPE instance on every node of a swarm, deploy it as a global service on the host network:

```yaml
services:
  nrpe:
    image: mikenowak/nrpe
    environment:
      - NAGIOS_SERVER=1.2.3.4
    volumes:
      - /:/rootfs:ro
      - /var/run:/var/run:rw
      - /sys:/sys:ro
      - /var/lib/docker/:/var/lib/docker:ro
    networks:
      - host
    deploy:
      mode: global
      restart_policy:
        condition: any

networks:
  host:
    name: host
    external: true
```

```bash
docker stack deploy -c docker-compose.yml nrpe
```

Swarm services do not support `privileged`, `pid: host` or `ipc: host`, so checks that need the host's namespaces do not work in this mode:

- `check_procs` only sees the processes inside the container
- `check_container_updates`, `check_flatcar_updates` and `check_time_sync` fail, because they use `nsenter` to reach the host

If you need those checks, run the container on each node with the Docker Compose example above instead of as a stack. `check_swarm` only returns swarm information on manager nodes.

## Checking images of a private registry

`check_container_updates` looks images up anonymously. For one private registry, mount a file with its login at `/run/secrets/registry-creds` (or name another path in `REGISTRY_CREDS_FILE`): a single line `<registry host> <user>:<token>`. Images of that registry are looked up with the login, all others without, so it never goes to another registry. The registry's CA has to be trusted inside the container, for example by mounting the host's `/etc/ssl/certs/ca-certificates.crt` read-only over the one of the image.

## Health Check

The image has a `HEALTHCHECK` that runs `check_nrpe -H 127.0.0.1` every 30 seconds, so `docker ps` shows whether NRPE is answering:

```
STATUS
Up 6 hours (healthy)
```

The container is marked `unhealthy` after three failed checks in a row. Plain Docker and Compose only report this status, while Swarm replaces an unhealthy task.

## Security Considerations

- Container runs with privileged access
- Host network access required
- Root filesystem mounted read-only
- NRPE configured with minimal permissions
- Uses specific user (nagios) for running checks

## Building from Source

```bash
git clone https://github.com/mikenowak/docker-nrpe.git
cd docker-nrpe
docker build -t local/nrpe .
```

## Testing

`test.sh` starts the image and checks that NRPE boots, answers `check_nrpe`, runs commands (including one through `sudo`), and that every custom plugin loads. It needs a running Docker daemon.

```bash
./test.sh              # build the image from this directory and test it
./test.sh local/nrpe   # test an existing image
```

The same script runs in GitHub Actions before the image is pushed to Docker Hub.

## Attributions

This container includes monitoring scripts from various sources:

- check_oxidized: https://github.com/ytti/oxidized
- check_cpu_stats.sh, check_memory: Originally from Opsview (version unknown)
- check_docker and check_swarm: https://github.com/timdaman/check_docker
- check_backup: Custom script by the container author
- check_time_sync: Custom script by the container author; reads the host's clock state from chrony or systemd-timesyncd

Some scripts included in this container come from sources that can no longer be properly attributed due to the age of the project (originally created in 2017). Apologies to the original authors where proper attribution couldn't be maintained.

## Contributing

Pull requests are welcome. For major changes, please open an issue first to discuss what you would like to change.

## License

[MIT](LICENSE)
