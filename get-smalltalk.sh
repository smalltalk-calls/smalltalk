#!/bin/sh
# Installs smalltalk with Docker or as a systemd service, or updates it. Asks what it needs to know:
#   curl -fsSL https://github.com/smalltalk-calls/smalltalk/releases/latest/download/get-smalltalk.sh | sudo sh
# Without questions, for scripts:
#   ... | sudo sh -s -- docker|systemd [options of smalltalk, for example: -site talk.example.com]
# An update keeps the settings, makes a backup, and is undone if the new version does not start.
set -eu

project=https://github.com/smalltalk-calls/smalltalk
release=$project/releases/latest/download
home=/opt/smalltalk
service=/etc/systemd/system/smalltalk.service
service_settings=/etc/smalltalk.env

fail() {
  echo "get-smalltalk.sh: $*" >&2
  exit 1
}

# ---- What this computer can do ----

check_system() {
  [ "$(uname -s)" = Linux ] || fail "smalltalk runs only on Linux, this is $(uname -s)"
  case "$(uname -m)" in
  x86_64) arch=amd64 ;;
  aarch64 | arm64) arch=arm64 ;;
  *) fail "the processor $(uname -m) is not supported, only amd64 and arm64" ;;
  esac
  [ "$(id -u)" = 0 ] || fail "run it as root, with sudo"
  for tool in curl tar sha256sum; do
    command -v "$tool" >/dev/null || fail "$tool is not installed: install it and run this again"
  done
  docker_problem=$(find_docker_problem)
  systemd_problem=$(find_systemd_problem)
}

# Prints nothing when Docker can be used.
find_docker_problem() {
  command -v docker >/dev/null || { echo "Docker is not installed" && return; }
  engine=$(docker version --format '{{.Server.Version}}' 2>/dev/null) || { echo "Docker is not running" && return; }
  [ "${engine%%.*}" -ge 25 ] 2>/dev/null || { echo "Docker 25 or newer is needed, this is $engine" && return; }
  docker compose version >/dev/null 2>&1 || echo "Docker has no Compose plugin"
}

# Prints nothing when systemd can be used.
find_systemd_problem() {
  [ -d /run/systemd/system ] || { echo "this system does not run systemd" && return; }
  number=$(systemctl --version | sed -n '1s/^systemd \([0-9]*\).*/\1/p')
  [ "${number:-0}" -ge 235 ] || echo "systemd 235 or newer is needed, this is ${number:-unknown}"
}

require() {
  problem=$docker_problem
  if [ "$1" = systemd ]; then problem=$systemd_problem; fi
  [ -z "$problem" ] || fail "$problem"
}

# Sets installed to docker, systemd or nothing, and home to the directory with compose.yaml.
find_installed() {
  installed=
  if [ -e "$service" ]; then
    installed=systemd
  elif [ -z "$docker_problem" ] && docker container inspect smalltalk >/dev/null 2>&1; then
    installed=docker
    home=$(docker container inspect --format '{{index .Config.Labels "com.docker.compose.project.working_dir"}}' smalltalk)
    [ -e "$home/compose.yaml" ] ||
      fail "the container smalltalk was not started from compose.yaml. How to update it: $project#update"
  elif [ -e "$home/compose.yaml" ]; then
    installed=docker
  fi
}

port_is_taken() {
  command -v ss >/dev/null && [ -n "$(ss -Hltn "sport = :$1")" ]
}

# ---- Questions. The script itself comes through the standard input, so the answers are read from the terminal ----

has_terminal() {
  (: </dev/tty) 2>/dev/null || return 1
  # sudo gives the terminal to a script from a pipe only when the script touches it, and "read" of Alpine waits for
  # that forever. Setting the terminal to what it already is counts as a touch. Not elsewhere: sudo-rs of Ubuntu 26.04
  # hangs because of it, and does well without.
  if [ -e /etc/alpine-release ]; then stty "$(stty -g </dev/tty)" </dev/tty || true; fi
}

# ask <question> [default]: sets answer.
ask() {
  printf '%s%s: ' "$1" "${2:+ [$2]}" >/dev/tty
  read -r answer </dev/tty || fail "nothing has been changed"
  answer=${answer:-${2:-}}
}

confirm() {
  ask "$1 (y/n)" y
  case "$answer" in y | Y | yes | Yes) ;; *) fail "nothing has been changed" ;; esac
}

# ask_number <question> <default> <highest>
ask_number() {
  while ask "$1" "$2"; do
    case "$answer" in
    *[!0-9]* | "" | ??????*) ;;
    *) if [ "$answer" -ge 1 ] && [ "$answer" -le "$3" ]; then return; fi ;;
    esac
    echo "Enter a number from 1 to $3" >/dev/tty
  done
}

ask_port() {
  while ask_number "$1" "$2" 65535; do
    port_is_taken "$answer" || return 0
    echo "Port $answer is taken by another program" >/dev/tty
  done
}

# ask_address <question>: a domain, an address or a network.
ask_address() {
  while ask "$1"; do
    case "$answer" in
    "" | *[!A-Za-z0-9.:/-]* | *://*) echo "Enter it without https:// and spaces" >/dev/tty ;;
    *) return ;;
    esac
  done
}

ask_method() {
  if [ "$docker_problem" ] && [ "$systemd_problem" ]; then fail "$docker_problem, and $systemd_problem"; fi
  if [ "$docker_problem" ]; then
    echo "$docker_problem, so smalltalk will be a systemd service" >/dev/tty
    method=systemd
  elif [ "$systemd_problem" ]; then
    method=docker
  else
    printf '\nHow to run smalltalk?\n  1) Docker\n  2) systemd service\n' >/dev/tty
    ask_number "Choose" 1 2
    method=docker
    if [ "$answer" = 2 ]; then method=systemd; fi
  fi
}

set_value() {
  settings="$settings$1=$2
"
}

ask_settings() {
  # Never empty: the answers replace settings that an earlier installation could leave.
  settings="# All settings: $project#configuration
"
  port=443
  voice_port=
  printf '\nHow will people open it?\n  1) By a domain name\n  2) By a public IP address\n%s\n%s\n' \
    "  3) Through a reverse proxy (nginx, Caddy, Traefik)" "  4) In a local network, with a self-signed certificate" >/dev/tty
  ask_number "Choose" 1 4
  case "$answer" in
  1 | 2)
    if port_is_taken 443; then fail "a certificate needs port 443, and another program has taken it"; fi
    if [ "$answer" = 1 ]; then ask_address "Domain, for example talk.example.com"; else ask_address "Public IP address"; fi
    set_value SMALLTALK_SITE "$answer"
    ;;
  3)
    set_value SMALLTALK_BEHIND_PROXY true
    ask_port "Port for the proxy to connect to" 443
    port=$answer
    ask_proxy_details
    ;;
  4)
    ask_port "Port" 443
    port=$answer
    ;;
  esac
}

ask_proxy_details() {
  ask "Address of the proxy to trust (empty: decide later in the admin panel)"
  case "$answer" in
  *[!A-Za-z0-9.:/,-]*) fail "$answer is not an address" ;;
  ?*) set_value SMALLTALK_TRUSTED_PROXY "$answer" ;;
  esac
  ask "Use a separate port for voice, so that the site stays behind the proxy? (y/n)" n
  case "$answer" in y | Y | yes | Yes) ;; *) return 0 ;; esac
  ask_port "Port for voice" 6565
  # Inside the container the site always has port 443.
  if [ "$answer" = "$port" ] || [ "$answer" = 443 ]; then fail "voice needs a port other than $answer"; fi
  voice_port=$answer
}

# ---- Installation and update ----

# download <name>...: the files of the last release, checked, in the directory new.
download() {
  # Not in /tmp: many servers forbid to run programs from there.
  new=$(mktemp -d /usr/local/smalltalk.XXXXXX)
  trap 'rm -rf "$new"' EXIT
  for name in "$@" SHA256SUMS; do
    echo "Downloading $name"
    curl --fail --silent --show-error --location --retry 3 --output "$new/$name" "$release/$name" ||
      fail "$release/$name has not been downloaded"
  done
  for name in "$@"; do
    (cd "$new" && grep " $name\$" SHA256SUMS | sha256sum -c >/dev/null 2>&1) ||
      fail "$name has arrived damaged: run this again"
  done
}

# install.sh from the archive does the rest: it also makes the backup and undoes a bad update.
put_service() {
  archive=smalltalk-linux-$arch.tar.gz
  download "$archive"
  tar xzf "$new/$archive" -C "$new"
  if [ "$settings" ]; then (umask 077 && printf '%s' "$settings" >"$service_settings"); fi
  "$new/smalltalk/install.sh" "$@"
}

install_service() {
  if [ "$port" != 443 ]; then set_value SMALLTALK_LISTEN ":$port"; fi
  if [ "$voice_port" ]; then set_value SMALLTALK_VOICE_LISTEN ":$voice_port"; fi
  put_service "$@"
  echo "Settings: $service_settings"
}

install_docker() {
  case " $*" in
  *" -listen"* | *" -voice-listen"* | *" -data"*) fail "with Docker the ports are set in $home/.env, see $project#configuration" ;;
  *[!A-Za-z0-9\ .,:/_=[\]-]*) fail "options may have only letters, digits, spaces and . , : / _ = [ ] -" ;;
  esac
  if [ "$port" != 443 ]; then set_value SMALLTALK_PORT "$port"; fi
  if [ "$voice_port" ]; then set_value SMALLTALK_VOICE_PORT "$voice_port"; fi
  if [ "$*" ]; then set_value SMALLTALK_OPTIONS "\"$*\""; fi
  download compose.yaml
  mkdir -p "$home"
  cd "$home"
  cp "$new/compose.yaml" compose.yaml
  (umask 077 && printf '%s' "$settings" >.env)
  if ! docker compose up --detach --wait; then
    docker compose logs --no-log-prefix || true
    docker compose down || true
    rm -f compose.yaml .env
    fail "smalltalk has not started, see the reason above. Fix it and run this again"
  fi
  docker logs smalltalk
  echo "Smalltalk is running. Settings: $home/.env, then: cd $home && docker compose up -d"
}

update_docker() {
  cd "$home"
  if grep -qs '^SMALLTALK_IMAGE=.' .env; then
    fail "$home/.env keeps one version in the line SMALLTALK_IMAGE. Remove the line to update"
  fi
  docker container inspect smalltalk >/dev/null 2>&1 || fail "smalltalk is stopped. Start it first: cd $home && docker compose up -d"
  image=$(docker container inspect --format '{{.Config.Image}}' smalltalk)
  old=$(docker container inspect --format '{{.Image}}' smalltalk)
  docker compose pull
  if [ "$(docker image inspect --format '{{.Id}}' "$image")" = "$old" ]; then
    echo "This is already the last version"
    return
  fi
  mkdir -p backups
  chmod 700 backups
  backup=$home/backups/smalltalk-$(date +%Y%m%d-%H%M%S).db
  docker stop smalltalk >/dev/null
  if ! docker cp smalltalk:/data/smalltalk.db "$backup"; then
    docker start smalltalk >/dev/null
    fail "the backup has not been made, so nothing is updated and the old version runs again"
  fi
  echo "Backup of the data: $backup"
  if ! docker compose up --detach --wait; then undo_docker_update; fi
  echo "Smalltalk is updated and running"
}

undo_docker_update() {
  docker compose logs --no-log-prefix --tail 20 || true
  docker tag "$old" "$image"
  # The new version could have changed the data. The container is made anew, but not started before they are back.
  docker compose up --no-start --force-recreate
  docker cp "$backup" smalltalk:/data/smalltalk.db
  docker compose up --detach --wait || fail "the previous version does not start either: docker logs smalltalk"
  fail "the new version has not started, see the reason above. The previous one is running again, the data is as it was"
}

update() {
  if [ "$method" ] && [ "$method" != "$installed" ]; then fail "smalltalk is already installed here with $installed"; fi
  require "$installed"
  if [ -z "$method" ] && has_terminal; then
    echo "Smalltalk is already installed with $installed"
    confirm "Update it? A backup will be made, calls will be interrupted for a few seconds"
  fi
  if [ "$installed" = systemd ]; then
    put_service "$@"
  else
    [ "$#" = 0 ] || fail "change the options in $home/.env"
    update_docker
  fi
}

install_new() {
  port=443
  voice_port=
  if [ -z "$method" ]; then
    has_terminal || fail "there is nobody to ask. Say how to install: sudo sh get-smalltalk.sh docker, or systemd"
    ask_method
    ask_settings
    printf '\nSmalltalk will be installed with %s, port %s%s\n%s' "$method" "$port" "${voice_port:+, voice on port $voice_port}" "$(printf '%s' "$settings" | grep -v '^#')
" >/dev/tty
    confirm "Continue?"
  fi
  require "$method"
  if [ "$method" = systemd ]; then install_service "$@"; else install_docker "$@"; fi
}

# A function is run only when the whole script has arrived: half of it would do harm.
main() {
  method=
  settings=
  case "${1:-}" in
  docker | systemd) method=$1 && shift ;;
  "") ;;
  *) fail "say docker or systemd before the options" ;;
  esac
  check_system
  find_installed
  if [ "$installed" ]; then update "$@"; else install_new "$@"; fi
}

main "$@"
