
#!/usr/bin/env bash

set -Eeuo pipefail

# Resolve repository root from this script's location.
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
HOMELAB_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"

# Compose project directories.
INFRA_DIR="${HOMELAB_ROOT}/compose/infrastructure"
MEDIA_DIR="${HOMELAB_ROOT}/compose/media"
PROXY_DIR="${HOMELAB_ROOT}/compose/proxy"

# External Docker networks required by the projects.
NETWORKS=(
    "frontend"
    "monitoring"
    "homelab-proxy-network"
)

usage() {
    cat <<EOF
Usage: $(basename "$0") <command>

Commands:
  up       Create required networks and start all projects.
  restart  Stop and start all projects.
  check    Validate startup prerequisites without starting or stopping services.
  stop     Stop all projects in reverse dependency order.
  status   Show the status of all projects.
  help     Display this help message.
EOF
}

# Run Compose using the correct project directory.
compose() {
    local project_dir="$1"
    shift

    docker compose \
        --project-directory "$project_dir" \
        -f "${project_dir}/compose.yaml" \
        "$@"
}

# Verify Docker and all required project files.
check_requirements() {
    if ! command -v docker >/dev/null 2>&1; then
        echo "ERROR: Docker is not installed or not in PATH."
        exit 1
    fi

    if ! docker info >/dev/null 2>&1; then
        echo "ERROR: Docker daemon is not running or is inaccessible."
        exit 1
    fi

    for dir in "$INFRA_DIR" "$MEDIA_DIR" "$PROXY_DIR"; do
        if [[ ! -f "${dir}/compose.yaml" ]]; then
            echo "ERROR: Missing ${dir}/compose.yaml"
            exit 1
        fi

        if [[ ! -f "${dir}/.env" ]]; then
            echo "ERROR: Missing ${dir}/.env"
            exit 1
        fi
    done
}

read_storage_root() {
    local env_file="$1"
    local value

    value="$(sed -n 's/^HOMELAB_ROOT=//p' "$env_file" | head -n 1)"
    value="${value%$'\r'}"

    # Accept simple unquoted or quoted absolute paths.
    value="${value#\"}"
    value="${value%\"}"
    value="${value#\'}"
    value="${value%\'}"

    if [[ -z "$value" || "$value" != /* ]]; then
        echo "ERROR: HOMELAB_ROOT is missing or is not an absolute path in $env_file"
        return 1
    fi

    printf '%s' "$value"
}

check_storage_requirements() {
    local infra_storage_root
    local media_storage_root
    local storage_root
    local path

    echo
    echo "Checking storage prerequisites..."

    infra_storage_root="$(read_storage_root "${INFRA_DIR}/.env")" || return 1
    media_storage_root="$(read_storage_root "${MEDIA_DIR}/.env")" || return 1

    if [[ "$infra_storage_root" != "$media_storage_root" ]]; then
        echo "ERROR: HOMELAB_ROOT differs between infrastructure and media .env files."
        echo "  Infrastructure: $infra_storage_root"
        echo "  Media:          $media_storage_root"
        return 1
    fi

    storage_root="$infra_storage_root"

    # The current development environment uses the Windows E: drive.
    # Do not apply this WSL-specific check to a future Linux deployment.
    if [[ "$storage_root" == /mnt/e/* ]]; then
        if ! mountpoint -q /mnt/e; then
            echo "ERROR: Windows E: drive is not mounted at /mnt/e."
            echo "       Homelab startup aborted."
            return 1
        fi
    fi

    if [[ ! -d "$storage_root" ]]; then
        echo "ERROR: Homelab storage root does not exist: $storage_root"
        return 1
    fi

    local required_directories=(
        appdata
        appdata/homepage
        appdata/uptime-kuma
        appdata/gluetun
        appdata/qbittorrent
        appdata/prowlarr
        appdata/sonarr
        appdata/radarr
        appdata/lidarr
        appdata/bazarr
        appdata/jellyfin
        data
        data/downloads
        data/downloads/qbittorrent
        data/downloads/qbittorrent/complete
        data/downloads/qbittorrent/incomplete
        data/downloads/sabnzbd
        data/downloads/sabnzbd/complete
        data/downloads/sabnzbd/incomplete
        data/media
        data/media/movies
        data/media/tv
        data/media/music
        data/media/books
        data/media/music-videos
    )

    for path in "${required_directories[@]}"; do
        if [[ ! -d "${storage_root}/${path}" ]]; then
            echo "ERROR: Required storage directory is missing:"
            echo "       ${storage_root}/${path}"
            return 1
        fi
    done

    echo "  [OK] Storage root: $storage_root"
    echo "  [OK] Required application and media directories exist."

    local required_files=(
        "${PROXY_DIR}/caddy/Caddyfile"
        "${PROXY_DIR}/caddy/Caddyfile.private"
    )

    for path in "${required_files[@]}"; do
        if [[ ! -f "$path" || ! -r "$path" ]]; then
            echo "ERROR: Required Caddy configuration is missing or unreadable:"
            echo "       $path"
            return 1
        fi
    done

    echo "  [OK] Caddy configuration files exist and are readable."
}

validate_compose_projects() {
    local project_dir

    echo
    echo "Validating Docker Compose configurations..."

    for project_dir in "$INFRA_DIR" "$MEDIA_DIR" "$PROXY_DIR"; do
        echo "  Checking $(basename "$project_dir")..."

        if ! compose "$project_dir" config --quiet; then
            echo "ERROR: Compose configuration validation failed:"
            echo "       $project_dir"
            return 1
        fi
    done

    echo "  [OK] All Compose configurations are valid."
}

check_start_requirements() {
    check_requirements || return 1
    check_storage_requirements || return 1
    validate_compose_projects || return 1
}


# Create external networks only when they do not exist.
create_networks() {
    echo
    echo "Checking required Docker networks..."

    for network in "${NETWORKS[@]}"; do
        if docker network inspect "$network" >/dev/null 2>&1; then
            echo "  [EXISTS] $network"
        else
            echo "  [CREATE] $network"
            docker network create "$network"
        fi
    done
}

start_projects() {
    echo
    echo "Starting infrastructure..."
    compose "$INFRA_DIR" up -d

    echo
    echo "Starting media services..."
    compose "$MEDIA_DIR" up -d

    echo
    echo "Starting reverse proxy..."
    compose "$PROXY_DIR" up -d

    echo
    echo "All Homelab projects started."
}

stop_projects() {
    echo
    echo "Stopping reverse proxy..."
    compose "$PROXY_DIR" stop

    echo
    echo "Stopping media services..."
    compose "$MEDIA_DIR" stop

    echo
    echo "Stopping infrastructure..."
    compose "$INFRA_DIR" stop

    echo
    echo "All Homelab projects stopped."
}

show_status() {
    echo
    echo "===== Infrastructure ====="
    compose "$INFRA_DIR" ps

    echo
    echo "===== Media ====="
    compose "$MEDIA_DIR" ps

    echo
    echo "===== Proxy ====="
    compose "$PROXY_DIR" ps
}

main() {
    local command="${1:-help}"

    case "$command" in
        up)
            check_start_requirements
            create_networks
            start_projects
            ;;
        restart)
            check_start_requirements
            stop_projects
            create_networks
            start_projects
            ;;
        check)
            check_start_requirements
            echo
            echo "All startup prerequisites passed."
            ;;
        stop)
            check_requirements
            stop_projects
            ;;
        status)
            check_requirements
            show_status
            ;;
        help|-h|--help)
            usage
            ;;
        *)
            echo "ERROR: Unknown command: $command"
            usage
            exit 1
            ;;
    esac
}

main "$@"
