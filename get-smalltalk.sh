#!/bin/sh
# Installs smalltalk with Docker or as a systemd service. Run again, it updates, reinstalls or removes it:
#   curl -fsSL https://github.com/smalltalk-calls/smalltalk/releases/latest/download/get-smalltalk.sh | sudo sh
# Without questions, for scripts:
#   ... | sudo sh -s -- docker|systemd [options of smalltalk, for example: -site talk.example.com]
# An update keeps the settings, makes a backup, and is undone if the new version does not start.
set -eu

# ---- What is seen on the screen ----

fancy=
bold=
dim=
green=
red=
cyan=
plain=
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ] && [ "${TERM:-dumb}" != dumb ]; then
  fancy=yes
  bold=$(printf '\033[1m')
  dim=$(printf '\033[2m')
  green=$(printf '\033[32m')
  red=$(printf '\033[31m')
  cyan=$(printf '\033[36m')
  plain=$(printf '\033[0m')
fi
# The first line comes at once: a silent start looks like a hang.
printf '\n  %s%sSmalltalk%s installer\n\n' "$bold" "$cyan" "$plain"

# Where the data is, when something fails halfway.
rescue=

fail() {
  printf '\n  %s✗ %s%s\n' "$red" "$*" "$plain" >&2
  if [ "$rescue" ]; then printf '    %s\n' "$rescue" >&2; fi
  echo >&2
  exit 1
}

done_line() {
  if [ "$fancy" ]; then printf '\r\033[K'; fi
  printf '  %s✓%s %s\n' "$green" "$plain" "$1"
}

spin() {
  while :; do
    for frame in ⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏; do
      if [ -e "$work/status" ]; then return; fi
      if [ "$fancy" ]; then printf '\r  %s%s%s %s' "$cyan" "$frame" "$plain" "$1"; fi
      sleep 0.1
    done
  done
}

# step <what is being done> <command>...: what the command prints stays in $work/output.
step() {
  title=$1
  shift
  rm -f "$work/status"
  [ "$fancy" ] || printf '  … %s\n' "$title"
  (
    code=0
    "$@" >"$work/output" 2>&1 </dev/null || code=$?
    echo "$code" >"$work/status.new"
    mv "$work/status.new" "$work/status"
  ) &
  running=$!
  spin "$title"
  wait "$running" || true
  running=
  if [ "$(cat "$work/status")" = 0 ]; then
    done_line "$title"
    return 0
  fi
  if [ "$fancy" ]; then printf '\r\033[K'; fi
  printf '  %s✗%s %s\n' "$red" "$plain" "$title"
  return 1
}

# The end of what the last step has printed.
show_output() {
  echo >&2
  tail -n 25 "$work/output" | sed "s/^/    /" >&2
}

row() {
  printf '  %s%-11s%s %s\n' "$dim" "$1" "$plain" "$2"
}

show_line() {
  printf '  %s──────────────────────────────────────────────────────────────%s\n' "$green" "$plain"
}

# show_ready <title>: the last thing on the screen, apart from everything above it.
show_ready() {
  find_address
  printf '\n\n'
  show_line
  printf '\n  %s%s%s\n\n' "$bold" "$1" "$plain"
  row "Open" "$bold$cyan$site_address$plain"
  row "Admin" "$cyan$admin_address$plain"
  row "Login" "admin"
  if [ "$password" ]; then
    row "Password" "$bold$password$plain"
    row "" "${dim}Save it: it will not be shown again$plain"
  else
    row "Password" "not changed. To get a new one:"
    row "" "$password_command"
  fi
  echo
  if [ "$certificate_warning" ]; then row "Note" "the browser may warn about the certificate once"; fi
  row "Settings" "$settings_file"
  row "Log" "$log_command"
  if [ "$backup" ]; then row "Backup" "$backup"; fi
  echo
  show_line
  echo
}

# ---- This computer ----

project=https://github.com/smalltalk-calls/smalltalk
release=$project/releases/latest/download
home=/opt/smalltalk
program=/usr/local/bin/smalltalk
service=/etc/systemd/system/smalltalk.service
service_settings=/etc/smalltalk.env
service_backups=/var/backups/smalltalk

check_system() {
  if [ "$fancy" ]; then printf '  %s…%s Checking the system' "$cyan" "$plain"; fi
  [ "$(uname -s)" = Linux ] || fail "Smalltalk runs only on Linux, this is $(uname -s)"
  case "$(uname -m)" in
  x86_64) arch=amd64 ;;
  aarch64 | arm64) arch=arm64 ;;
  *) fail "The processor $(uname -m) is not supported, only amd64 and arm64" ;;
  esac
  [ "$(id -u)" = 0 ] || fail "Run it as root, with sudo"
  for tool in curl tar sha256sum; do
    command -v "$tool" >/dev/null || fail "$tool is not installed: install it and run this again"
  done
  docker_problem=$(find_docker_problem)
  systemd_problem=$(find_systemd_problem)
  engine=$(docker version --format '{{.Server.Version}}' 2>/dev/null) || engine=
  # Not in /tmp: many servers forbid to run programs from there.
  work=$(mktemp -d /usr/local/smalltalk.XXXXXX)
  running=
  trap 'rm -rf "$work"' EXIT
  trap 'if [ "$running" ]; then kill "$running" 2>/dev/null; fi; fail "Stopped"' INT TERM
  done_line "Linux, $arch${engine:+, Docker $engine}"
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
      fail "The container smalltalk was not started from compose.yaml. How to update it: $project#update"
  elif [ -e "$home/compose.yaml" ]; then
    installed=docker
  fi
}

# The ports of smalltalk itself are free for its next installation.
port_is_taken() {
  command -v ss >/dev/null || return 1
  [ -n "$(ss -Hltn "sport = :$1")" ] || return 1
  [ "$installed" ] || return 0
  if ss -Hltnp "sport = :$1" | grep -q '"smalltalk"'; then return 1; fi
  ! docker port smalltalk 2>/dev/null | grep -q ":$1\$"
}

# download <name>...: files of the last release, checked, into $work.
download() {
  for name in "$@" SHA256SUMS; do
    curl --fail --silent --show-error --location --retry 3 --output "$work/$name" "$release/$name" || {
      echo "$release/$name has not been downloaded"
      return 1
    }
  done
  for name in "$@"; do
    (cd "$work" && grep " $name\$" SHA256SUMS | sha256sum -c >/dev/null 2>&1) || {
      echo "$name has arrived damaged: run this again"
      return 1
    }
  done
}

# ---- Where people will find it ----

# setting <name> [option]: from the settings file, or from the options in it.
setting() {
  value=$(sed -n "s/^$1=//p" "$settings_file" 2>/dev/null | tail -n 1 | tr -d "\"'")
  if [ -z "$value" ] && [ "${2:-}" ]; then
    value=$(sed -n "s/^SMALLTALK_OPTIONS=.*$2[ =]\([^ \"']*\).*/\1/p" "$settings_file" 2>/dev/null | tail -n 1)
  fi
  echo "$value"
}

# The address of this computer in its network. Asks nobody outside.
own_address() {
  found=$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p') || true
  [ "$found" ] || found=$(hostname -I 2>/dev/null | cut -d ' ' -f 1) || true
  echo "${found:-$(hostname)}"
}

find_address() {
  settings_file=$service_settings
  log_command="journalctl -u smalltalk"
  password_command="sudo smalltalk admin reset -data /var/lib/smalltalk"
  outer=$(setting SMALLTALK_LISTEN -listen)
  if [ "$installed" = docker ]; then
    settings_file=$home/.env
    log_command="docker logs smalltalk"
    password_command="docker exec smalltalk /smalltalk admin reset"
    outer=$(setting SMALLTALK_PORT)
  fi
  outer=${outer##*:}
  if [ "${outer:-443}" = 443 ]; then outer=; else outer=:$outer; fi
  certificate_warning=
  site=$(setting SMALLTALK_SITE -site)
  opened=$(sed -n 's/^# Opened at: //p' "$settings_file" 2>/dev/null | tail -n 1)
  case "$site" in *:*:*) site="[$site]" ;; esac
  if [ "$site" ] || [ "$opened" ]; then
    site_address=https://${opened:-$site}
    admin_address=$site_address/admin
  else
    site_address=https://$(own_address)$outer
    admin_address=$site_address/admin
    certificate_warning=yes
    if [ "$(setting SMALLTALK_BEHIND_PROXY)" ]; then site_address="the address of your proxy"; fi
  fi
}

# ---- Questions. The script itself comes through the standard input, so the answers are read from the terminal ----

has_terminal() {
  (: </dev/tty) 2>/dev/null || return 1
  # sudo gives the terminal to a script from a pipe only when the script touches it, and "read" of Alpine waits for
  # that forever. Setting the terminal to what it already is counts as a touch. Not elsewhere: sudo-rs of Ubuntu 26.04
  # hangs because of it, and does well without.
  if [ -e /etc/alpine-release ]; then stty "$(stty -g </dev/tty)" </dev/tty || true; fi
}

# headline <question> <option>...
headline() {
  printf '\n  %s%s%s\n' "$bold" "$1" "$plain" >/dev/tty
  shift
  number=0
  for option in "$@"; do
    number=$((number + 1))
    printf '    %s%s%s  %s\n' "$cyan" "$number" "$plain" "$option" >/dev/tty
  done
}

wrong() {
  printf '  %s%s%s\n' "$red" "$1" "$plain" >/dev/tty
}

# ask <question> [default]: sets answer.
ask() {
  printf '  %s›%s %s%s: ' "$cyan" "$plain" "$1" "${2:+ ${dim}[$2]$plain}" >/dev/tty
  read -r answer </dev/tty || fail "Nothing has been changed"
  answer=${answer:-${2:-}}
}

# yes <question> <y or n by default>
yes() {
  while ask "$1 (y/n)" "$2"; do
    case "$answer" in
    y | Y | yes | Yes) return 0 ;;
    n | N | no | No) return 1 ;;
    *) wrong "Enter y or n" ;;
    esac
  done
}

confirm() {
  yes "$1" "$2" || fail "Nothing has been changed"
}

# ask_number <question> <default> <highest>
ask_number() {
  while ask "$1" "$2"; do
    case "$answer" in
    *[!0-9]* | "" | ??????*) ;;
    *) if [ "$answer" -ge 1 ] && [ "$answer" -le "$3" ]; then return; fi ;;
    esac
    wrong "Enter a number from 1 to $3"
  done
}

ask_port() {
  while ask_number "$1" "$2" 65535; do
    port_is_taken "$answer" || return 0
    wrong "Port $answer is taken by another program"
  done
}

# ask_address <question> [empty]: a domain or an address. With "empty" it may be left out.
ask_address() {
  while ask "$1"; do
    case "$answer" in
    "") if [ "${2:-}" ]; then return; fi ;;
    *[!A-Za-z0-9.:/,-]* | *://*) ;;
    *) return ;;
    esac
    wrong "Enter it without https:// and spaces"
  done
}

ask_method() {
  if [ "$docker_problem" ] && [ "$systemd_problem" ]; then fail "$docker_problem, and $systemd_problem"; fi
  if [ "$docker_problem" ]; then
    printf '\n  %s, so Smalltalk will be a systemd service\n' "$docker_problem" >/dev/tty
    method=systemd
  elif [ "$systemd_problem" ]; then
    method=docker
  else
    headline "How to run Smalltalk?" "Docker" "systemd service"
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
  headline "How will people open it?" "By a domain name" "By a public IP address" \
    "Through a reverse proxy (nginx, Caddy, Traefik)" "In a local network, with a self-signed certificate"
  ask_number "Choose" 1 4
  case "$answer" in
  1 | 2)
    if port_is_taken 443; then fail "A certificate needs port 443, and another program has taken it"; fi
    if [ "$answer" = 1 ]; then ask_address "Domain, for example talk.example.com"; else ask_address "Public IP address"; fi
    set_value SMALLTALK_SITE "$answer"
    ;;
  3) ask_proxy ;;
  4)
    ask_port "Port of the site" 443
    port=$answer
    ;;
  esac
  ask_voice_port
  headline "Ready to install"
  row "Run with" "$method" >/dev/tty
  row "Port" "$port${voice_port:+, voice and video on $voice_port}" >/dev/tty
  printf '%s' "$settings" | sed -n 's/^SMALLTALK_\([A-Z_]*\)=/\1 /p' | while read -r name value; do
    case "$name" in
    SITE) row "Address" "$value" ;;
    BEHIND_PROXY) row "HTTPS" "by the proxy" ;;
    TRUSTED_PROXY) row "Trust" "$value" ;;
    esac
  done >/dev/tty
  if [ "$method" = docker ]; then
    if [ "$port" != 443 ]; then set_value SMALLTALK_PORT "$port"; fi
    if [ "$voice_port" ]; then set_value SMALLTALK_VOICE_PORT "$voice_port"; fi
  else
    if [ "$port" != 443 ]; then set_value SMALLTALK_LISTEN ":$port"; fi
    if [ "$voice_port" ]; then set_value SMALLTALK_VOICE_LISTEN ":$voice_port"; fi
  fi
}

ask_proxy() {
  set_value SMALLTALK_BEHIND_PROXY true
  ask_address "Domain of the site in the proxy (empty: skip)" empty
  if [ "$answer" ]; then
    settings="$settings# Opened at: $answer
"
  fi
  ask_port "Port for the proxy to connect to" 443
  port=$answer
  ask_address "Address of the proxy to trust (empty: decide later in the admin panel)" empty
  if [ "$answer" ]; then set_value SMALLTALK_TRUSTED_PROXY "$answer"; fi
}

ask_voice_port() {
  voice_port=
  headline "Voice and video (WebRTC)"
  printf '  They share port %s with the site. A separate port is useful behind a proxy or a router\n' "$port" >/dev/tty
  yes "Use a separate port?" n || return 0
  while ask_port "Port for voice and video, TCP and UDP" 6565; do
    # Inside the container the site always has port 443.
    if [ "$answer" != "$port" ] && [ "$answer" != 443 ]; then break; fi
    wrong "Port $answer belongs to the site"
  done
  voice_port=$answer
}

# ---- With Docker ----

previous_image=smalltalk-previous:latest

docker_password() {
  password=$(docker logs smalltalk 2>&1 | sed -n 's/.*Admin password: *//p' | tail -n 1)
}

write_docker_files() {
  cp "$work/compose.yaml" compose.yaml
  (umask 077 && printf '%s' "$settings" >.env)
}

get_compose_file() {
  step "Downloading Smalltalk" download compose.yaml || { show_output && fail "Smalltalk has not been downloaded"; }
}

install_docker() {
  case " $*" in
  *" -listen"* | *" -voice-listen"* | *" -data"*) fail "With Docker the ports are set in $home/.env, see $project#configuration" ;;
  *[!A-Za-z0-9\ .,:/_=[\]-]*) fail "Options may have only letters, digits, spaces and . , : / _ = [ ] -" ;;
  esac
  if [ "$*" ]; then set_value SMALLTALK_OPTIONS "\"$*\""; fi
  get_compose_file
  mkdir -p "$home"
  cd "$home"
  write_docker_files
  # An image left by an earlier installation could be an old one.
  if ! step "Downloading the image" docker compose pull; then
    show_output
    rm -f compose.yaml .env
    fail "The image has not been downloaded"
  fi
  if ! step "Starting Smalltalk" docker compose up --detach --wait; then
    docker compose logs --no-log-prefix >>"$work/output" 2>&1 || true
    show_output
    docker compose down >/dev/null 2>&1 || true
    rm -f compose.yaml .env
    fail "Smalltalk has not started, see the reason above. Fix it and run this again"
  fi
  docker_password
}

put_docker_files_back() {
  cp -p "$work/before/compose.yaml" compose.yaml
  rm -f .env
  if [ -e "$work/before/.env" ]; then cp -p "$work/before/.env" .env; fi
}

# The settings, if there are new ones, replace the old. The data stays.
update_docker() {
  cd "$home"
  if [ -z "$settings" ] && grep -qs '^SMALLTALK_IMAGE=.' .env; then
    fail "$home/.env keeps one version in the line SMALLTALK_IMAGE. Remove the line to update"
  fi
  docker container inspect smalltalk >/dev/null 2>&1 ||
    fail "There is no container to update. Start it: cd $home && docker compose up -d"
  image=$(docker container inspect --format '{{.Config.Image}}' smalltalk)
  old=$(docker container inspect --format '{{.Image}}' smalltalk)
  # The download takes the name away from the old image, and Docker may delete an image without a name.
  docker tag "$old" "$previous_image"
  mkdir "$work/before"
  cp -p compose.yaml "$work/before/"
  if [ -e .env ]; then cp -p .env "$work/before/"; fi
  if [ "$settings" ]; then
    get_compose_file
    write_docker_files
  fi
  if ! step "Downloading the image" docker compose pull; then
    put_docker_files_back
    show_output
    forget_previous
    fail "The image has not been downloaded, nothing has been changed"
  fi
  if [ -z "$settings" ] && [ "$(docker image inspect --format '{{.Id}}' "$image")" = "$old" ]; then
    ready_title="Smalltalk is already up to date"
    forget_previous
    return
  fi
  back_up docker
  step "Starting the new version" docker compose up --detach --wait || undo_docker_update
  forget_previous
}

forget_previous() {
  docker image rm "$previous_image" >/dev/null 2>&1 || true
}

undo_docker_update() {
  docker compose logs --no-log-prefix --tail 20 >>"$work/output" 2>&1 || true
  show_output
  put_docker_files_back
  # The new version could have changed the data. The container is made anew, but not started before they are back.
  step "Returning the previous version" return_docker || {
    show_output
    rescue="Your data is in $backup"
    fail "The previous version does not start either: docker logs smalltalk"
  }
  forget_previous
  fail "The new version has not started, see the reason above. The previous one is running again, the data is as it was"
}

return_docker() {
  docker tag "$previous_image" "$image" && docker compose up --no-start --force-recreate && docker cp "$backup" smalltalk:/data/smalltalk.db &&
    docker compose up --detach --wait
}

copy_docker_data() {
  docker stop smalltalk && docker cp smalltalk:/data/smalltalk.db "$backup"
}

restore_docker() {
  docker stop smalltalk && docker cp "$backup" smalltalk:/data/smalltalk.db && docker compose up --detach --wait
}

# remove_docker [data]
remove_docker() {
  cd "$home"
  image=$(docker container inspect --format '{{.Config.Image}}' smalltalk 2>/dev/null) || image=
  if [ "${1:-}" ]; then docker compose down --volumes || return 1; else docker compose down || return 1; fi
  if [ "$image" ]; then docker image rm "$image" || true; fi
  rm -f compose.yaml .env
  cd /
  # Not empty when there are backups or files of the user.
  rmdir "$home" 2>/dev/null || true
}

# ---- As a systemd service ----

# install.sh from the archive does the rest, for an update too: it makes a backup and undoes a bad update.
install_systemd() {
  archive=smalltalk-linux-$arch.tar.gz
  step "Downloading Smalltalk" download "$archive" || { show_output && fail "Smalltalk has not been downloaded"; }
  tar xzf "$work/$archive" -C "$work"
  if [ "$installed" ] && [ -z "$settings$*" ] && [ "$("$work/smalltalk/smalltalk" -version)" = "$("$program" -version)" ]; then
    ready_title="Smalltalk is already up to date"
    return
  fi
  if [ "$settings" ]; then (umask 077 && printf '%s' "$settings" >"$work/smalltalk/smalltalk.env"); fi
  if ! step "Starting Smalltalk" "$work/smalltalk/install.sh" "$@"; then
    show_output
    fail "Smalltalk has not been installed, see the reason above"
  fi
  password=$(sed -n 's/.*Admin password: *//p' "$work/output" | tail -n 1)
  made=$(sed -n 's/^Backup of the data: //p' "$work/output")
  backup=${made:-$backup}
}

update_systemd() {
  install_systemd "$@"
}

copy_systemd_data() {
  systemctl stop smalltalk && cp /var/lib/smalltalk/smalltalk.db "$backup"
}

# Copied over the file, not instead of it: the owner stays the same.
restore_systemd() {
  systemctl stop smalltalk && cat "$backup" >/var/lib/smalltalk/smalltalk.db && systemctl start smalltalk
}

# remove_systemd [data]
remove_systemd() {
  systemctl disable --now smalltalk || return 1
  rm -f "$service" "$program" "$service_settings"
  rm -rf /usr/local/share/doc/smalltalk /var/lib/smalltalk-previous
  if [ "${1:-}" ]; then rm -rf /var/lib/private/smalltalk /var/lib/smalltalk; fi
  systemctl daemon-reload
}

# ---- What to do ----

backups_of() {
  if [ "$1" = docker ]; then echo "$home/backups"; else echo "$service_backups"; fi
}

# back_up <method>: smalltalk is stopped after it.
back_up() {
  directory=$(backups_of "$1")
  mkdir -p "$directory"
  chmod 700 "$directory"
  backup=$directory/smalltalk-$(date +%Y%m%d-%H%M%S).db
  if step "Backing up the data" "copy_$1_data"; then return; fi
  show_output
  if [ "$1" = docker ]; then
    if [ -d "$work/before" ]; then put_docker_files_back; fi
    docker start smalltalk >/dev/null || true
  else
    systemctl start smalltalk || true
  fi
  fail "The backup has not been made, so nothing has been changed"
}

update() {
  ready_title="Smalltalk is updated"
  "update_$installed" "$@"
  show_ready "$ready_title"
}

# Removing a project of Compose would remove everything else that the user has added to it.
refuse_neighbours() {
  # Compose also prints warnings here, and they mean nothing to the person who reads the screen.
  services=$(cd "$home" && docker compose config --services 2>"$work/output") ||
    { show_output && fail "$home/compose.yaml cannot be read"; }
  [ "$services" = smalltalk ] || fail "$home/compose.yaml has other services too. Change it by hand"
}

reinstall() {
  before=$installed
  printf '\n' >/dev/tty
  keep=
  if yes "Keep the data: rooms, accounts and the admin password?" y; then keep=yes; fi
  ask_method
  ask_settings
  if [ -z "$keep" ]; then wrong "The present data will be replaced. A backup will be made"; fi
  confirm "Continue?" y
  echo
  if [ "$keep" ] && [ "$method" = "$before" ]; then
    # An update with new settings: undone in the same way if it does not start.
    "update_$before"
  else
    back_up "$before"
    rescue="Your data is in $backup"
    step "Removing the previous installation" "remove_$before" data || { show_output && fail "It has not been removed"; }
    installed=
    home=/opt/smalltalk
    "install_$method"
    if [ "$keep" ]; then
      step "Returning the data" "restore_$method" || { show_output && fail "The data has not been returned"; }
      password=
    fi
  fi
  installed=$method
  show_ready "Smalltalk is reinstalled"
}

remove() {
  directory=$(backups_of "$installed")
  headline "Remove Smalltalk"
  if yes "Delete the data and the backups too? They cannot be recovered" n; then
    confirm "Remove Smalltalk with all its data?" n
    echo
    step "Removing Smalltalk" "remove_$installed" data || { show_output && fail "It has not been removed"; }
    # Only what the installer has made: the directory of compose.yaml may be the user's own.
    rm -f "$directory"/smalltalk-*.db
    rmdir "$directory" "$home" 2>/dev/null || true
    printf '\n  Smalltalk and its data are removed\n\n'
    return
  fi
  confirm "Remove Smalltalk and keep the data?" y
  echo
  step "Removing Smalltalk" "remove_$installed" || { show_output && fail "It has not been removed"; }
  printf '\n  Smalltalk is removed. The data is kept: install it with %s again, and it will be there\n\n' "$installed"
}

manage() {
  if [ "$method" ] && [ "$method" != "$installed" ]; then fail "Smalltalk is already installed here with $installed"; fi
  require "$installed"
  if [ "$method" ] || ! has_terminal; then
    if [ "$installed" = docker ] && [ "$#" != 0 ]; then fail "Change the options in $home/.env"; fi
    update "$@"
    return
  fi
  headline "Smalltalk is already installed with $installed. What to do?" "Update, with a backup" \
    "Reinstall with other settings" "Remove"
  ask_number "Choose" 1 3
  if [ "$answer" != 1 ] && [ "$installed" = docker ]; then refuse_neighbours; fi
  case "$answer" in
  1) echo && update ;;
  2) reinstall ;;
  3) remove ;;
  esac
}

install_new() {
  if [ -z "$method" ]; then
    has_terminal || fail "There is nobody to ask. Say how to install: sudo sh get-smalltalk.sh docker, or systemd"
    ask_method
    ask_settings
    confirm "Continue?" y
    echo
  fi
  require "$method"
  "install_$method" "$@"
  installed=$method
  show_ready "Smalltalk is ready"
}

# A function is run only when the whole script has arrived: half of it would do harm.
main() {
  method=
  settings=
  password=
  backup=
  case "${1:-}" in
  docker | systemd) method=$1 && shift ;;
  "") ;;
  *) fail "Say docker or systemd before the options" ;;
  esac
  check_system
  find_installed
  if [ "$installed" ]; then manage "$@"; else install_new "$@"; fi
}

main "$@"
