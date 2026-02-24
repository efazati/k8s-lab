#!/usr/bin/env bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-${(%):-%x}}")" && pwd)"
cd "$SCRIPT_DIR"
ENV_FILE="$SCRIPT_DIR/.env"

sourced=0
[ -n "${ZSH_VERSION:-}" ] && [[ ${ZSH_EVAL_CONTEXT:-} =~ :file$ ]] && sourced=1
[ -n "${BASH_VERSION:-}" ] && (return 0 2>/dev/null) && sourced=1

set -eo pipefail

load_env() {
    [ -f "$ENV_FILE" ] || { echo "❌ .env not found. Run '.ee/manage.sh init'"; return 1 2>/dev/null || exit 1; }
    set -a; source "$ENV_FILE"; set +a
}

check_active() {
    load_env
    local status=$(ee describe ws "$WS" --json 2>&1 | jq -r '.status // .state // "unknown"')
    [[ "$status" =~ ^(running|active)$ ]] || { echo "❌ Workspace not active"; exit 1; }
}

cmd_init() {
    echo "🔍 Checking prerequisites..."
    [ -f "./conf.yml" ] || { echo "❌ conf.yml not found"; exit 1; }

    echo "🚀 Creating workspace..."
    response=$(ee create ws --config=./conf.yml --json 2>&1)

    if ! echo "$response" | jq empty 2>/dev/null; then
        echo "❌ Failed to create workspace"
        exit 1
    fi

    ws=$(echo "$response" | jq -r '.uuid // .id')
    echo "✅ Workspace created: $ws"
    echo "WS=$ws" > "$ENV_FILE"

    echo "▶️  Starting workspace..."
    ee start ws "$ws"
    sleep 10

    echo "📦 Extracting box info..."
    ee describe ws "$ws" --json | jq -rc '.boxes[]' | while IFS= read -r box; do
        title=$(echo "$box" | jq -r '.title' | tr '[:lower:]' '[:upper:]' | tr -d ' ' | tr '-' '_')
        id=$(echo "$box" | jq -r '.uuid // .id')
        echo "BOX_$title=$id" >> "$ENV_FILE"
    done

    if command -v yq &>/dev/null; then
        kube_box=$(yq -r '.boxes[] | select(.export_kubeconfig == true) | .title' ./conf.yml 2>/dev/null | head -1)
        if [ -n "${kube_box:-}" ]; then
            kube_var=$(echo "$kube_box" | tr '[:lower:]' '[:upper:]' | tr -d ' ' | tr '-' '_')
            kube_id=$(grep "^BOX_$kube_var=" "$ENV_FILE" | cut -d= -f2)
            echo "BOX_KUBECONFIG=$kube_id" >> "$ENV_FILE"
        fi
    fi

    echo "✅ Done! Next: .ee/manage.sh vpn"
}

cmd_vpn() {
    check_active
    command -v netbird &>/dev/null || { echo "❌ Install NetBird: curl -fsSL https://pkgs.netbird.io/install.sh | sh"; exit 1; }

    echo "🌐 Connecting VPN..."
    netbird down 2>/dev/null || true
    sudo rm -f /var/lib/netbird/config.json
    ee connect ws "$WS"
    sleep 5

    echo "🔧 Configuring NetBird..."
    netbird down 2>/dev/null || true
    netbird up --disable-firewall &>/dev/null || true
    sleep 5

    echo "🔑 Setting up SSH access..."
    sed -i '/^HOSTNAME_/d' "$ENV_FILE" 2>/dev/null || true

    grep "^BOX_" "$ENV_FILE" | while IFS= read -r line; do
        name=$(echo "$line" | cut -d= -f1 | sed 's/BOX_//')
        id=$(echo "$line" | cut -d= -f2)
        [ -z "$id" ] && continue

        echo "Setting up: $name"
        host=$(ee box hostname "$WS" "$id")

        if command -v sshpass &>/dev/null; then
            password=$(ee box password "$WS" "$id" 2>/dev/null)
            ssh_key="${HOME}/.ssh/id_rsa.pub"
            [ -f ~/.ssh/id_ed25519.pub ] && ssh_key=~/.ssh/id_ed25519.pub

            SSHPASS="$password" sshpass -e ssh-copy-id -i "$ssh_key" \
                -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
                "easyenv@$host" 2>&1 | grep -v "Warning"
        else
            ee box ssh-copy-id "$WS" "$id"
        fi

        [[ ! "$host" =~ \.meshnet\.local$ ]] && host="${host}.meshnet.local"
        echo "HOSTNAME_$name=$host" >> "$ENV_FILE"
    done

    echo "✅ VPN connected."
}

cmd_status() {
    if [ -f "$ENV_FILE" ]; then
        load_env
        echo "📊 Workspace: $WS"
        local status=$(ee describe ws "$WS" --json 2>&1 | jq -r '.status // .state // "unknown"')
        echo "   Status: $status"
        echo
        grep "^BOX_" "$ENV_FILE" 2>/dev/null | while IFS= read -r line; do
            name=$(echo "$line" | cut -d= -f1 | sed 's/BOX_//' | tr '[:upper:]' '[:lower:]' | tr '_' '-')
            echo "   - $name"
        done
    else
        echo "❌ Not initialized"
    fi
}

cmd_cleanup() {
    load_env
    echo "🛑 Stopping workspace: $WS"
    ee stop ws "$WS" || true

    read -p "Delete files (.env, kubeconfig)? (y/N): " -n 1 -r; echo
    [[ $REPLY =~ ^[Yy]$ ]] && rm -f "$ENV_FILE" "$SCRIPT_DIR/kubeconfig.yaml"
}

get_first_box() {
    if command -v yq &>/dev/null && [ -f "$SCRIPT_DIR/conf.yml" ]; then
        yq -r '.boxes[0].title' "$SCRIPT_DIR/conf.yml" 2>/dev/null
    else
        grep "^BOX_" "$ENV_FILE" 2>/dev/null | head -1 | cut -d= -f1 | sed 's/BOX_//' | tr '[:upper:]' '[:lower:]' | tr '_' '-'
    fi
}

cmd_ssh() {
    local box_name="${1:-$(get_first_box)}"
    load_env

    local box_var=$(echo "$box_name" | tr '[:lower:]' '[:upper:]' | tr '-' '_')
    local box_id=$(grep "^BOX_$box_var=" "$ENV_FILE" 2>/dev/null | cut -d= -f2)

    if [ -z "$box_id" ]; then
        echo "❌ Box not found: $box_name"
        exit 1
    fi

    shift || true

    # For interactive shell, use ee box ssh (most reliable)
    if [ $# -eq 0 ]; then
        echo "🔌 Connecting via EasyEnv..."
        ee box ssh "$WS" "$box_id"
        return $?
    fi

    # For commands, try direct SSH with timeout, then fallback to ee box exec
    local user="${REMOTE_USER:-easyenv}"
    local hostname=$(ee box hostname "$WS" "$box_id" 2>/dev/null)
    [[ ! "$hostname" =~ \.meshnet\.local$ ]] && hostname="${hostname}.meshnet.local"

    # Try direct connection with timeout
    if timeout 3 bash -c "ssh -o ConnectTimeout=2 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null '$user@$hostname' '$*'" 2>/dev/null; then
        return 0
    fi

    # Try finding a working jump host from any of our boxes
    for potential_jump_var in $(grep "^BOX_" "$ENV_FILE" | cut -d= -f1); do
        local potential_jump_id=$(grep "^${potential_jump_var}=" "$ENV_FILE" | cut -d= -f2)
        [ -z "$potential_jump_id" ] && continue
        [ "$potential_jump_id" = "$box_id" ] && continue  # Skip self

        local jump_hostname=$(ee box hostname "$WS" "$potential_jump_id" 2>/dev/null)
        [[ ! "$jump_hostname" =~ \.meshnet\.local$ ]] && jump_hostname="${jump_hostname}.meshnet.local"

        if timeout 2 ping -c 1 -W 1 "$jump_hostname" &>/dev/null; then
            echo "🔀 Routing through $jump_hostname..."
            if timeout 5 bash -c "ssh -o ConnectTimeout=2 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ProxyJump='$user@$jump_hostname' '$user@$hostname' '$*'" 2>/dev/null; then
                return 0
            fi
        fi
    done

    # Fall back to ee box exec
    echo "⚠️  Direct SSH unavailable, using ee box exec..."
    ee box exec "$WS" "$box_id" "$*"
}

cmd_help() {
    local default_box=$(get_first_box 2>/dev/null || echo "first-box")
    cat <<EOF
Usage: .ee/manage.sh COMMAND

Commands:
  init               Create workspace
  vpn                Connect VPN and setup SSH
  status             Show workspace status
  cleanup            Stop/delete workspace
  ssh [node] [cmd]   SSH to node (default: $default_box)

Workflow:
  .ee/manage.sh init
  .ee/manage.sh vpn
  .ee/manage.sh ssh

Examples:
  .ee/manage.sh ssh
  .ee/manage.sh ssh $default_box "hostname"
EOF
}

case "${1:-}" in
    init)     cmd_init ;;
    vpn)      cmd_vpn ;;
    status)   cmd_status ;;
    cleanup)  cmd_cleanup ;;
    ssh)      shift; cmd_ssh "$@" ;;
    *)        cmd_help; [ -n "${1:-}" ] && exit 1 ;;
esac
