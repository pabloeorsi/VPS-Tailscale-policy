#!/usr/bin/env bash
# Bootstrap mínimo de vps0101. Usar solo desde la consola del proveedor
# inmediatamente después de un rebuild limpio de Ubuntu 22.04.

set -Eeuo pipefail
umask 022

HOST_NAME='vps0101'
TAILSCALE_TAG='tag:vps0101'
TAILSCALE_BASE='https://pkgs.tailscale.com/stable/ubuntu'

fail() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

[[ ${1:-} == '--fresh-rebuild' ]] || fail 'uso: bash bootstrap_tailscale.sh --fresh-rebuild'
[[ $(id -u) -eq 0 ]] || fail 'ejecutar como root desde la consola del proveedor'
[[ -r /etc/os-release ]] || fail 'no se pudo identificar el sistema'

# shellcheck disable=SC1091
. /etc/os-release
[[ ${ID:-} == 'ubuntu' && ${VERSION_CODENAME:-} == 'jammy' ]] || \
  fail 'este script requiere Ubuntu 22.04 Jammy'
[[ $(uname -m) == 'x86_64' ]] || fail 'este script requiere arquitectura x86_64'

printf '%s\n' '1/7 Cerrando OpenSSH convencional...'
systemctl disable --now ssh.socket ssh.service 2>/dev/null || true
if command -v cloud-init >/dev/null 2>&1; then
  cloud-init status --wait
fi

printf '%s\n' '2/7 Configurando identidad básica...'
hostnamectl set-hostname "$HOST_NAME"
timedatectl set-timezone UTC
timedatectl set-ntp true

if grep -q '^127\.0\.1\.1[[:space:]]' /etc/hosts; then
  sed -i "s/^127\\.0\\.1\\.1.*/127.0.1.1 $HOST_NAME/" /etc/hosts
else
  printf '127.0.1.1 %s\n' "$HOST_NAME" >> /etc/hosts
fi

if command -v cloud-init >/dev/null 2>&1; then
  install -d -m 0755 /etc/cloud/cloud.cfg.d
  printf 'preserve_hostname: true\n' > /etc/cloud/cloud.cfg.d/99-preserve-hostname.cfg
fi

printf '%s\n' '3/7 Instalando la base y activando el firewall...'
export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a
apt-get update
apt-get install -y ca-certificates curl ufw unattended-upgrades

if grep -q '^IPV6=' /etc/default/ufw; then
  sed -i 's/^IPV6=.*/IPV6=yes/' /etc/default/ufw
else
  printf '\nIPV6=yes\n' >> /etc/default/ufw
fi
ufw --force reset
ufw default deny incoming
ufw default deny routed
ufw default allow outgoing
ufw allow in on tailscale0
ufw logging low
ufw --force enable
systemctl enable ufw.service

printf '%s\n' '4/7 Actualizando Ubuntu...'
apt-get -y full-upgrade
printf '%s\n' \
  'APT::Periodic::Update-Package-Lists "1";' \
  'APT::Periodic::Unattended-Upgrade "1";' \
  > /etc/apt/apt.conf.d/20auto-upgrades
systemctl enable --now apt-daily.timer apt-daily-upgrade.timer
systemctl disable --now ssh.socket ssh.service 2>/dev/null || true

printf '%s\n' '5/7 Instalando Tailscale desde su repositorio firmado...'
install -d -m 0755 /usr/share/keyrings
KEY_TMP=$(mktemp)
LIST_TMP=$(mktemp)
trap 'rm -f "${KEY_TMP:-}" "${LIST_TMP:-}"' EXIT
curl -fsSL "$TAILSCALE_BASE/jammy.noarmor.gpg" -o "$KEY_TMP"
curl -fsSL "$TAILSCALE_BASE/jammy.tailscale-keyring.list" -o "$LIST_TMP"
grep -q 'https://pkgs\.tailscale\.com/stable/ubuntu jammy main' "$LIST_TMP" || \
  fail 'el repositorio Tailscale descargado no es el esperado'
install -o root -g root -m 0644 "$KEY_TMP" /usr/share/keyrings/tailscale-archive-keyring.gpg
install -o root -g root -m 0644 "$LIST_TMP" /etc/apt/sources.list.d/tailscale.list
apt-get update
apt-get install -y tailscale
systemctl enable --now tailscaled.service

printf '%s\n' '6/7 Registrando el VPS en Tailscale...'
printf '%s\n' \
  'Abrí únicamente en tu navegador local la URL que aparecerá.' \
  'Si Device Approval está activo, aprobá después este dispositivo.'
tailscale up --hostname="$HOST_NAME" --advertise-tags="$TAILSCALE_TAG" --ssh
tailscale set --auto-update=true || printf '%s\n' 'AVISO: auto-update de Tailscale no se pudo habilitar; verificar en admin console'

printf '%s\n' '7/7 Impidiendo el arranque de OpenSSH convencional...'
systemctl disable --now ssh.socket ssh.service 2>/dev/null || true
systemctl mask ssh.socket ssh.service

printf '\n%s\n' '=== VALIDACIÓN LOCAL DEL VPS ==='
printf 'Hostname: '; hostnamectl --static
printf 'Tailscale: '; tailscale version | head -n 1
tailscale status
tailscale ip -4
ufw status verbose
printf 'ssh.service: '; systemctl is-enabled ssh.service 2>&1 || true
printf 'ssh.socket: '; systemctl is-enabled ssh.socket 2>&1 || true
printf '%s\n' 'Listeners actuales:'
ss -lntup

if [[ -f /var/run/reboot-required ]]; then
  printf '%s\n' 'AVISO: hay un reinicio pendiente; hacerlo solo después de probar Tailscale SSH.'
else
  printf '%s\n' 'No hay reinicio pendiente.'
fi

printf '%s\n' \
  'OK: preparación local terminada.' \
  'Falta validar desde otra terminal: ssh root@vps0101 y el escaneo de la IP pública.'
