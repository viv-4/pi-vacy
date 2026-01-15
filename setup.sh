#! /usr/bin/env bash

# This script sets up a Raspberry Pi to run private DNS and Ad / Tracker blocking
# using Pi-hole and Unbound. It is intended to be run on a fresh install of
# Raspberry Pi OS Lite.

# Exit on any error
set -e

# Resolve script directory early for consistent relative paths
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET_USER="${SUDO_USER:-$USER}"

# Set timezone to Sydney
echo "Setting timezone to Australia/Sydney..."
sudo timedatectl set-timezone Australia/Sydney

# Update and upgrade the system
echo "Updating and upgrading the system..."
sudo apt-get update
sudo apt-get -y upgrade

# Enable automatic security updates
echo "Setting up automatic security updates..."
sudo apt-get install -y unattended-upgrades
sudo dpkg-reconfigure -plow unattended-upgrades

# Create data directories (relative to repo)
echo "Creating data directories for Pi-hole and Unbound..."
mkdir -p "$SCRIPT_DIR/data/etc-pihole" "$SCRIPT_DIR/data/etc-dnsmasq.d"

# Install docker
echo "Installing Docker..."
curl -fsSL https://get.docker.com -o get-docker.sh
sudo sh get-docker.sh
sudo usermod -aG docker "$TARGET_USER"
rm get-docker.sh

# Ensure docker compose plugin is available
echo "Installing Docker Compose plugin..."
sudo apt-get install -y docker-compose-plugin

# Enable and start Docker service
echo "Enabling and starting Docker service..."
sudo systemctl enable docker
sudo systemctl start docker

# Ensure .env contains a Pi-hole password
ENV_FILE="$SCRIPT_DIR/.env"
echo "Ensuring .env has PIHOLE_PASSWORD..."
if [ ! -f "$ENV_FILE" ]; then
  touch "$ENV_FILE"
fi
if ! grep -q '^PIHOLE_PASSWORD=' "$ENV_FILE"; then
  PASS=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 12)
  echo "PIHOLE_PASSWORD=$PASS" >> "$ENV_FILE"
  sudo chown "$TARGET_USER":"$TARGET_USER" "$ENV_FILE"
  echo "Created PIHOLE_PASSWORD in .env"
else
  echo "PIHOLE_PASSWORD already present in .env"
fi

# Ensure .env contains timezone setting
if ! grep -q '^TZ=' "$ENV_FILE"; then
  echo "TZ=Australia/Sydney" >> "$ENV_FILE"
  sudo chown "$TARGET_USER":"$TARGET_USER" "$ENV_FILE"
  echo "Added TZ to .env"
else
  echo "TZ already present in .env"
fi


# Ensure required files are present (download if missing)
COMPOSE_PATH="$SCRIPT_DIR/docker-compose.yml"
SECCOMP_PATH="$SCRIPT_DIR/pihole-docker-seccomp.json"
COMPOSE_URL="${COMPOSE_URL:-https://raw.githubusercontent.com/viv-4/pi-vacy/refs/heads/main/docker-compose.yml}"
SECCOMP_URL="${SECCOMP_URL:-https://raw.githubusercontent.com/viv-4/pi-vacy/refs/heads/main/pihole-docker-seccomp.json}"

if [ ! -f "$COMPOSE_PATH" ]; then
  echo "docker-compose.yml not found, downloading..."
  if ! curl -fSL "$COMPOSE_URL" -o "$COMPOSE_PATH"; then
    echo "Failed to download docker-compose.yml from $COMPOSE_URL"
    exit 1
  fi
  sudo chown "$TARGET_USER":"$TARGET_USER" "$COMPOSE_PATH"
fi

if [ ! -f "$SECCOMP_PATH" ]; then
  echo "Seccomp profile not found, downloading..."
  if ! curl -fSL "$SECCOMP_URL" -o "$SECCOMP_PATH"; then
    echo "Failed to download seccomp profile from $SECCOMP_URL"
    exit 1
  fi
  sudo chown "$TARGET_USER":"$TARGET_USER" "$SECCOMP_PATH"
fi

# Run the services
echo "Starting DNS & Ad Blocking services..."
cd "$SCRIPT_DIR"
sudo -u "$TARGET_USER" docker compose up -d

# Wait for containers to be healthy
echo "Waiting for services to be healthy..."
max_attempts=60
attempt=0

while [ $attempt -lt $max_attempts ]; do
  pihole_health=$(docker inspect --format='{{.State.Health.Status}}' pihole 2>/dev/null || echo "none")
  unbound_health=$(docker inspect --format='{{.State.Health.Status}}' unbound 2>/dev/null || echo "none")
  
  if [ "$pihole_health" = "healthy" ] && [ "$unbound_health" = "healthy" ]; then
    echo "✓ Services are healthy!"
    break
  fi
  
  echo "  Pihole: $pihole_health | Unbound: $unbound_health (attempt $((attempt + 1))/$max_attempts)"
  sleep 2
  attempt=$((attempt + 1))
done

if [ $attempt -ge $max_attempts ]; then
  echo "⚠ Warning: Services did not reach healthy status within timeout"
else
  echo "Setup complete!"
  PIHOLE_PASS=$(grep '^PIHOLE_PASSWORD=' "$ENV_FILE" | cut -d '=' -f2-)
  # Determine LAN IP, prefer Ethernet (eth0), fallback to default route iface
  get_ip_for_iface() {
    ip -o -4 addr show dev "$1" 2>/dev/null | awk '{split($4,a,"/"); print a[1]}' | head -n1
  }
  LAN_IP=$(get_ip_for_iface eth0)
  if [ -z "$LAN_IP" ]; then
    DEF_IF=$(ip route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++){if($i=="dev"){print $(i+1); exit}}}')
    if [ -n "$DEF_IF" ]; then
      LAN_IP=$(get_ip_for_iface "$DEF_IF")
    fi
  fi
  if [ -z "$LAN_IP" ]; then
    LAN_IP="<pi-ip-address>"
  fi
  echo "Access Pi-hole Web Interface at: http://$LAN_IP:8085/admin"
  echo "Admin Password: $PIHOLE_PASS"
fi
