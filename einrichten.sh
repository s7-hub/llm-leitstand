#!/usr/bin/env bash
# einrichten.sh - sets up a machine for LLM-Leitstand.
#
# Supported: Ubuntu 24.04 or newer, Debian 13 or newer (amd64, arm64).
# The script first checks everything, shows what it would do, then asks once.
# It can be run any number of times: whatever already fits is left untouched. Another
# run also fetches a newer binary from the GitHub releases.
#
#   ./einrichten.sh             set up (shows the plan first, then asks)
#   ./einrichten.sh --pruefen   only check and show the plan, change nothing
#   ./einrichten.sh --hilfe     alle Optionen
#
# What is set up: packages (rootless Podman, bubblewrap, Poppler …), optionally
# and if present the NVIDIA GPU for containers (NVIDIA Container Toolkit), the
# binary (GitHub release, checksum verified), the Ollama image, an entry in the
# application menu and the language models (matching the available memory).
set -Eeuo pipefail
export LC_NUMERIC=C # Dezimalpunkt in awk/printf
AUFRUF="$*"

DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
BIN="$DIR/bin/llm-leitstand"
RELEASE_DATEI="$DIR/bin/RELEASE"
DATEN="$DIR/daten"

# GitHub repository with the releases (OWNER/NAME). Empty: determined from "git remote".
STANDARD_REPO="s7-hub/llm-leitstand"

# Package source of the NVIDIA Container Toolkit. The key is accepted only with exactly this
# Fingerabdruck angenommen (siehe docs.nvidia.com/datacenter/cloud-native/container-toolkit).
NV_SCHLUESSEL_URL="https://nvidia.github.io/libnvidia-container/gpgkey"
NV_FINGERABDRUCK="C95B321B61E88C1809C4F759DDCAE044F796ECB0"
NV_SCHLUESSELBUND="/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg"
NV_QUELLE="/etc/apt/sources.list.d/nvidia-container-toolkit.list"
# apt substitutes $(ARCH) itself; deliberately not evaluated by the shell here.
# shellcheck disable=SC2016
NV_ZEILE='deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://nvidia.github.io/libnvidia-container/stable/deb/$(ARCH) /'

# Models: INSTANCE/MODEL. From 13 GiB RAM the full set, below that the small one.
MODELLE_VOLL="gemma/gemma4:12b gemma/gemma4:e4b qwen/qwen3.5:9b einbettung/embeddinggemma"
MODELLE_KLEIN="gemma/gemma4:e4b einbettung/embeddinggemma"
declare -A MODELL_GB=([gemma4:12b]=8.0 [gemma4:e4b]=6.6 [qwen3.5:9b]=6.6 [embeddinggemma]=0.6)
IMAGE_GB=5.2

# ---------- Options ----------

PRUEFEN=0 JA=0 OHNE_GPU=0 TREIBER=0 OHNE_MODELLE=0
MODELLE_WAHL="" REPO="" VERSION_WAHL=""

hilfe() {
	cat <<'EOF'
Usage: ./einrichten.sh [options]

  --pruefen            only check and show what would be done; changes nothing
  -j, --ja             run without asking (security settings such as the
                       AppArmor profile are then not changed)
  --ohne-gpu           do not set up the NVIDIA GPU (models run on the CPU)
  --treiber            install a missing NVIDIA driver (Ubuntu only,
                       via ubuntu-drivers; reboot afterwards)
  --modelle LIST       instead of the automatic selection, e.g.
                       --modelle gemma/gemma4:e4b,einbettung/embeddinggemma
                       (instances: qwen, gemma, einbettung)
  --ohne-modelle       do not download any models
  --version vX.Y.Z     download this release version instead of the latest
  --repo OWNER/NAME    GitHub repository of the releases (default: git remote)
  -h, --hilfe          this help

Log of a run: daten/einrichten.log
EOF
}

while (($#)); do
	case $1 in
	--pruefen) PRUEFEN=1 ;;
	-j | --ja) JA=1 ;;
	--ohne-gpu) OHNE_GPU=1 ;;
	--treiber) TREIBER=1 ;;
	--ohne-modelle) OHNE_MODELLE=1 ;;
	--modelle | --version | --repo)
		[[ $# -ge 2 && -n $2 ]] || { echo "$1 braucht einen Wert (siehe --hilfe)" >&2; exit 64; }
		case $1 in
		--modelle) MODELLE_WAHL=${2//,/ } ;;
		--version) VERSION_WAHL=$2 ;;
		--repo) REPO=$2 ;;
		esac
		shift
		;;
	-h | --hilfe | --help) hilfe; exit 0 ;;
	*) echo "Unbekannte Option: $1 (siehe --hilfe)" >&2; exit 64 ;;
	esac
	shift
done
for m in $MODELLE_WAHL; do
	[[ $m =~ ^[a-z0-9_-]+/[A-Za-z0-9._:/-]+$ ]] || { echo "invalid entry in --modelle: $m (form: instance/model)" >&2; exit 64; }
done
if [[ -n $VERSION_WAHL && ! $VERSION_WAHL =~ ^v?[0-9][0-9A-Za-z.+-]*$ ]]; then
	echo "invalid version: $VERSION_WAHL" >&2
	exit 64
fi
if [[ -n $REPO && ! $REPO =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
	echo "invalid repository: $REPO (form: owner/name)" >&2
	exit 64
fi

# ---------- Output ----------

TERMINAL=0
[[ -t 1 ]] && TERMINAL=1 # record before output is redirected into the log
if ((TERMINAL)); then
	FETT=$'\e[1m' GRUEN=$'\e[32m' GELB=$'\e[33m' ROT=$'\e[31m' BLAU=$'\e[34m' AUS=$'\e[0m'
else
	FETT="" GRUEN="" GELB="" ROT="" BLAU="" AUS=""
fi
KOMPAKT=0 # show only warnings and open items (final check)
WARNUNGEN=0
titel() { ((KOMPAKT)) || printf '\n%s== %s ==%s\n' "$FETT" "$*" "$AUS"; }
ok() { ((KOMPAKT)) || printf '  %s✓%s %s\n' "$GRUEN" "$AUS" "$*"; }
info() { ((KOMPAKT)) || printf '  %s•%s %s\n' "$BLAU" "$AUS" "$*"; }
warn() {
	WARNUNGEN=$((WARNUNGEN + 1))
	printf '  %s!%s %s\n' "$GELB" "$AUS" "$*"
}
fehler() { printf '  %s✗ %s%s\n' "$ROT" "$*" "$AUS" >&2; }
stopp() {
	fehler "$*"
	exit 1
}
fehlgeschlagen() {
	local rc=$1 zeile=$2 befehl=$3
	fehler "aborted: \"$befehl\" (line $zeile) reported error $rc."
	fehler "Nothing else changed. After fixing it, just run the script again."
	exit "$rc"
}
trap 'fehlgeschlagen $? $LINENO "$BASH_COMMAND"' ERR

frage() { # frage TEXT → 0 bei Ja
	((JA)) && return 0
	[[ -t 0 ]] || stopp "No input possible. Run with --ja to proceed without prompts."
	local a
	read -r -p "  $1 [y/N] " a
	[[ $a == [jJyY]* ]]
}

# ---------- Plan and execution ----------
#
# Each step checks the state. If something is missing it calls "aktion": in the plan the
# action is only recorded, during execution it runs. So --pruefen shows exactly
# what a real run would do.

MODUS=plan
GEPLANT=()
SUDO_NOETIG=0
aktion() { # aktion [-s] TEXT BEFEHL [ARG …]; -s: braucht sudo
	local sudo=0
	[[ $1 == -s ]] && { sudo=1; shift; }
	local text=$1
	shift
	if [[ $MODUS == plan ]]; then
		GEPLANT+=("$text")
		((sudo)) && SUDO_NOETIG=1
		printf '  %s→%s %s\n' "$GELB" "$AUS" "$text"
	else
		printf '  %s→%s %s\n' "$BLAU" "$AUS" "$text"
		"$@"
	fi
}

hat() { command -v "$1" >/dev/null 2>&1; }
paket_da() { [[ $(dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null) == installed ]]; }
version_ab() { # version_ab ACTUAL MIN → 0 if ACTUAL ≥ MIN
	[[ $(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n1) == "$2" ]]
}
konfig_wert() { # konfig_wert KEY DEFAULT: value from daten/config.json
	local w=""
	if [[ -f $DATEN/config.json ]] && hat python3; then
		w=$(python3 -I -c 'import json,sys
try: print(json.load(open(sys.argv[1])).get(sys.argv[2]) or "")
except Exception: print("")' "$DATEN/config.json" "$1" 2>/dev/null) || w=""
	fi
	printf '%s' "${w:-$2}"
}
gb_frei() { # free space in GB on PATH's filesystem (nearest existing folder)
	local p=$1
	while [[ ! -e $p ]]; do p=$(dirname "$p"); done
	df -P -B1 "$p" | awk 'NR==2 {printf "%.1f", $4/1e9}'
}
geraet() { # device number of PATH's filesystem
	local p=$1
	while [[ ! -e $p ]]; do p=$(dirname "$p"); done
	stat -c %d "$p"
}

APT_AKTUELL=0
apt_aktualisieren() {
	((APT_AKTUELL)) && return 0
	sudo apt-get update
	APT_AKTUELL=1
}
apt_installieren() {
	apt_aktualisieren
	sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y "$@"
}

# ---------- 1. System ----------

OS_ID="" OS_LIKE="" OS_VER="" OS_NAME="" ARCH="" RAM_GIB=0
system_pruefen() {
	titel "System"
	((EUID != 0)) || stopp "Please run as a normal user, not with sudo. The script asks for the password itself when needed."
	[[ -r /etc/os-release ]] || stopp "/etc/os-release fehlt: unbekanntes System."
	OS_ID=$(. /etc/os-release && echo "${ID:-}")
	OS_LIKE=$(. /etc/os-release && echo "${ID_LIKE:-}")
	OS_VER=$(. /etc/os-release && echo "${VERSION_ID:-}")
	OS_NAME=$(. /etc/os-release && echo "${PRETTY_NAME:-$OS_ID}")
	hat apt-get && hat dpkg-query || stopp "No apt found. Supported: Ubuntu 24.04+ and Debian 13+."
	case $OS_ID in
	ubuntu) version_ab "${OS_VER:-0}" 24.04 || stopp "$OS_NAME ist zu alt: Ubuntu 24.04 oder neuer wird gebraucht." ;;
	debian)
		if [[ -z $OS_VER ]]; then
			warn "$OS_NAME (testing/unstable) is untested."
		else
			version_ab "$OS_VER" 13 || stopp "$OS_NAME ist zu alt: Debian 13 oder neuer wird gebraucht."
		fi
		;;
	*)
		if [[ " $OS_LIKE " == *" ubuntu "* || " $OS_LIKE " == *" debian "* ]]; then
			warn "$OS_NAME derives from Ubuntu/Debian but is untested."
		else
			stopp "$OS_NAME is not supported (only Ubuntu 24.04+ and Debian 13+)."
		fi
		;;
	esac
	ARCH=$(dpkg --print-architecture)
	[[ $ARCH == amd64 || $ARCH == arm64 ]] || stopp "architecture $ARCH is not supported (only amd64 and arm64)."
	hat sudo || stopp "sudo fehlt. Als root installieren: apt install sudo; usermod -aG sudo $USER (danach neu anmelden)."
	RAM_GIB=$(awk '/^MemTotal:/ {printf "%.1f", $2/1048576}' /proc/meminfo)
	ok "$OS_NAME · $ARCH · ${RAM_GIB} GiB RAM · $(nproc) CPU threads"
	if awk -v r="$RAM_GIB" 'BEGIN {exit !(r < 8)}'; then
		warn "Less than 8 GiB RAM: even small models get tight."
	fi
	if [[ -z ${XDG_RUNTIME_DIR:-} || ! -d ${XDG_RUNTIME_DIR:-/nonexistent} ]]; then
		warn "No normal user session (XDG_RUNTIME_DIR missing). Rootless Podman needs a real login, not su or sudo -i."
	fi
	if [[ $DIR == *[[:space:]\"\$\`\\]* ]]; then
		warn "The path $DIR contains spaces or special characters; the menu entry may not work with it."
	fi
}

# ---------- 2. Packages ----------

PAKETE=(podman passt uidmap bubblewrap poppler-utils util-linux git curl ca-certificates gnupg python3 xdg-utils desktop-file-utils)
pakete() {
	titel "Packages"
	local pakete=("${PAKETE[@]}") fehlend=() p v
	# Podman before 5.0 (Ubuntu 24.04) uses slirp4netns instead of pasta for rootless networking.
	v=$(dpkg-query -W -f='${Version}' podman 2>/dev/null || true)
	[[ -n $v ]] || v=$(apt-cache policy podman 2>/dev/null | awk '/Candidate:/ {print $2}')
	v=${v#*:}
	if [[ -n $v && $v != "(none)" ]] && ! version_ab "$v" 5; then pakete+=(slirp4netns); fi
	for p in "${pakete[@]}"; do paket_da "$p" || fehlend+=("$p"); done
	if ((${#fehlend[@]} == 0)); then
		ok "all ${#pakete[@]} packages installed (Podman ${v:-?})"
	else
		aktion -s "install packages: ${fehlend[*]}" apt_installieren "${fehlend[@]}"
	fi
}

# ---------- 3. Podman (rootless) ----------

PODMAN_OK=0
subids_da() {
	grep -qE "^($USER|$(id -u)):" /etc/subuid 2>/dev/null && grep -qE "^($USER|$(id -u)):" /etc/subgid 2>/dev/null
}
subids_anlegen() {
	# freien Bereich hinter allen vergebenen suchen
	local start
	start=$(cat /etc/subuid /etc/subgid 2>/dev/null | awk -F: '{e = $2 + $3; if (e > m) m = e} END {print (m > 100000 ? m : 100000)}')
	sudo usermod --add-subuids "$start-$((start + 65535))" --add-subgids "$start-$((start + 65535))" "$USER"
	if hat podman; then podman system migrate; fi
}
DELEGATION_DATEI=/etc/systemd/system/user@.service.d/llm-leitstand-delegate.conf
delegation_einrichten() {
	sudo mkdir -p "$(dirname "$DELEGATION_DATEI")"
	printf '# From LLM-Leitstand (einrichten.sh): RAM and CPU limits for rootless containers\n[Service]\nDelegate=cpu cpuset io memory pids\n' |
		sudo tee "$DELEGATION_DATEI" >/dev/null
	sudo systemctl daemon-reload
	NEU_ANMELDEN=1
}
NEU_ANMELDEN=0
podman_pruefen() {
	titel "Podman (rootless)"
	if subids_da; then
		ok "Subordinate UIDs/GIDs for $USER present"
	else
		aktion -s "create subordinate UIDs/GIDs for $USER (/etc/subuid, /etc/subgid)" subids_anlegen
	fi
	local ctrl="/sys/fs/cgroup/user.slice/user-$(id -u).slice/user@$(id -u).service/cgroup.controllers" fehlt="" c
	if [[ -r $ctrl ]]; then
		for c in cpu memory; do grep -qw "$c" "$ctrl" || fehlt+=" $c"; done
		if [[ -z $fehlt ]]; then
			ok "cgroup controllers cpu and memory delegated to the user"
		elif [[ -f $DELEGATION_DATEI ]]; then
			warn "cgroup delegation is set up but takes effect only after logging out and in."
		else
			aktion -s "delegate cgroup controllers$fehlt to the user (for the containers' RAM/CPU limits; takes effect after logging out and in)" delegation_einrichten
		fi
	else
		warn "cgroup v2 of the user session not found: the containers' RAM/CPU limits may not apply."
	fi
	if ! hat podman; then
		info "functional test follows after package installation"
		return 0
	fi
	local aus
	if aus=$(podman info --format '{{.Host.Security.Rootless}} {{.Version.Version}}' 2>&1) && [[ $aus == true* ]]; then
		ok "rootless Podman works (version ${aus#true })"
		PODMAN_OK=1
	elif [[ $MODUS == plan ]] && ! subids_da; then
		info "functional test follows after creating the UIDs/GIDs"
	else
		warn "rootless Podman is not running: $(tail -n1 <<<"$aus")"
		warn "Without Podman, the image and models cannot be downloaded. Help: README, section \"Troubleshooting\"."
	fi
}

# ---------- 4. PDF sandbox (bubblewrap) ----------

APPARMOR_DATEI=/etc/apparmor.d/llm-leitstand-bwrap
sandbox_test() {
	bwrap --ro-bind /usr /usr --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin \
		--proc /proc --dev /dev --tmpfs /tmp --unshare-all --die-with-parent --new-session \
		--clearenv --setenv PATH /usr/bin /usr/bin/pdftotext -v >/dev/null 2>&1
}
apparmor_bwrap() {
	echo "  Ubuntu allows unprivileged user namespaces only for programs with an AppArmor profile."
	echo "  The profile $APPARMOR_DATEI grants them to bubblewrap (/usr/bin/bwrap),"
	echo "  as was the default for all programs before Ubuntu 23.10. To remove: delete the file,"
	echo "  then sudo systemctl reload apparmor."
	if ((JA)); then
		warn "With --ja this security setting is not changed. PDFs stay blocked until the script runs without --ja."
		return 0
	fi
	if ! frage "Create the AppArmor profile for bubblewrap?"; then
		warn "Not changed: PDFs cannot be indexed."
		return 0
	fi
	printf '%s\n' 'abi <abi/4.0>,' 'include <tunables/global>' '' \
		'# Vom LLM-Leitstand (einrichten.sh) angelegt: erlaubt bubblewrap unprivilegierte' \
		'# User namespaces for the PDF sandbox. To remove: delete the file and' \
		'# then run sudo systemctl reload apparmor.' \
		'profile llm-leitstand-bwrap /usr/bin/bwrap flags=(unconfined) {' '  userns,' '}' |
		sudo tee "$APPARMOR_DATEI" >/dev/null
	sudo apparmor_parser -r "$APPARMOR_DATEI"
}
sandbox_pruefen() {
	titel "PDF sandbox (bubblewrap)"
	if ! hat bwrap || ! hat pdftotext; then
		info "functional test follows after package installation"
		return 0
	fi
	if sandbox_test; then
		ok "bubblewrap sandbox works: PDFs are read"
		return 0
	fi
	if [[ $(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2>/dev/null) == 1 && ! -e $APPARMOR_DATEI ]] && hat apparmor_parser &&
		! grep -lqsE '^[[:space:]]*profile[[:space:]]+[^[:space:]]+[[:space:]]+/usr/bin/bwrap' /etc/apparmor.d/* 2>/dev/null; then
		aktion -s "create the AppArmor profile for bubblewrap (security setting, asked separately)" apparmor_bwrap
	else
		warn "bubblewrap cannot create a sandbox. LLM-Leitstand runs but does not read PDFs."
		warn "Test: bwrap --ro-bind /usr /usr --symlink usr/lib /lib --symlink usr/lib64 /lib64 --unshare-all /usr/bin/true"
	fi
}

# ---------- 5. NVIDIA GPU ----------

NEUSTART=0
nvidia_gpu_da() {
	local d
	for d in /sys/bus/pci/devices/*; do
		[[ $(cat "$d/vendor" 2>/dev/null) == 0x10de && $(cat "$d/class" 2>/dev/null) == 0x03* ]] && return 0
	done
	return 1
}
cdi_da() { [[ -s /var/run/cdi/nvidia.yaml || -s /etc/cdi/nvidia.yaml ]]; }
fingerabdruck() { # first (primary) key of a key file
	local heim rc=0
	heim=$(mktemp -d)
	GNUPGHOME=$heim gpg --batch --with-colons --show-keys "$1" 2>/dev/null | awk -F: '$1 == "fpr" {print $10; exit}' || rc=$?
	rm -rf "$heim"
	return "$rc"
}
nv_quelle_ok() {
	[[ -f $NV_QUELLE && -f $NV_SCHLUESSELBUND ]] || return 1
	grep -q 'nvidia.github.io/libnvidia-container' "$NV_QUELLE" || return 1
	[[ $(fingerabdruck "$NV_SCHLUESSELBUND") == "$NV_FINGERABDRUCK" ]]
}
nv_quelle_einrichten() {
	local tmp fp rc=0
	tmp=$(mktemp -d)
	curl -fsSL --proto '=https' --tlsv1.2 -o "$tmp/schluessel.asc" "$NV_SCHLUESSEL_URL" || rc=$?
	if ((rc == 0)); then
		fp=$(fingerabdruck "$tmp/schluessel.asc")
		if [[ $fp != "$NV_FINGERABDRUCK" ]]; then
			fehler "the NVIDIA key has fingerprint ${fp:-?} instead of $NV_FINGERABDRUCK: not accepted."
			rc=1
		fi
	fi
	if ((rc == 0)); then
		GNUPGHOME=$tmp gpg --batch --yes --dearmor -o "$tmp/schluessel.gpg" "$tmp/schluessel.asc" &&
			sudo install -m 644 "$tmp/schluessel.gpg" "$NV_SCHLUESSELBUND" &&
			printf '%s\n' "$NV_ZEILE" | sudo tee "$NV_QUELLE" >/dev/null || rc=$?
	fi
	rm -rf "$tmp"
	APT_AKTUELL=0
	return "$rc"
}
cdi_erzeugen() {
	# The toolkit ships (from 1.17) a systemd unit that rewrites the description on
	# every start and after driver updates (/var/run/cdi/nvidia.yaml).
	if systemctl cat nvidia-cdi-refresh.path >/dev/null 2>&1; then
		sudo systemctl enable --now nvidia-cdi-refresh.path
		sudo systemctl start nvidia-cdi-refresh.service || true
	fi
	if ! cdi_da; then
		sudo nvidia-ctk cdi generate --output=/etc/cdi/nvidia.yaml
		warn "CDI description is in /etc/cdi/nvidia.yaml: after a driver update regenerate it with"
		warn "sudo nvidia-ctk cdi generate --output=/etc/cdi/nvidia.yaml"
	fi
	cdi_da
}
treiber_installieren() {
	apt_installieren ubuntu-drivers-common
	sudo ubuntu-drivers install
	NEUSTART=1
}
nvidia_pruefen() {
	titel "NVIDIA-GPU"
	if ((OHNE_GPU)); then
		info "skipped (--ohne-gpu): models run on the CPU"
		return 0
	fi
	if ! nvidia_gpu_da; then
		info "no NVIDIA GPU found: models run on the CPU"
		return 0
	fi
	if ! nvidia-smi -L >/dev/null 2>&1; then
		if ((TREIBER)) && [[ $OS_ID == ubuntu ]]; then
			aktion -s "install the NVIDIA driver (ubuntu-drivers); then reboot and run the script again" treiber_installieren
		else
			warn "NVIDIA GPU found, but the driver is not running (nvidia-smi). Until then the models run on the CPU."
			if [[ $OS_ID == ubuntu ]]; then
				warn "Install the driver: ./einrichten.sh --treiber (or sudo ubuntu-drivers install), then reboot."
			else
				warn "Install the driver: see https://wiki.debian.org/NvidiaGraphicsDrivers, then reboot."
			fi
		fi
		return 0
	fi
	ok "Treiber: $(nvidia-smi --query-gpu=name,driver_version,memory.total --format=csv,noheader 2>/dev/null | head -n1)"
	if nv_quelle_ok; then
		ok "NVIDIA Container Toolkit package source set up (key verified)"
	else
		aktion -s "set up the NVIDIA Container Toolkit package source (key ${NV_FINGERABDRUCK: -16} is verified)" nv_quelle_einrichten
	fi
	if paket_da nvidia-container-toolkit; then
		ok "nvidia-container-toolkit $(dpkg-query -W -f='${Version}' nvidia-container-toolkit)"
	else
		aktion -s "install nvidia-container-toolkit" apt_installieren nvidia-container-toolkit
	fi
	if cdi_da; then
		ok "GPU CDI description present: containers get the GPU"
	else
		aktion -s "generate the GPU CDI description (nvidia-cdi-refresh)" cdi_erzeugen
	fi
}

# ---------- 6. Program ----------

repo_bestimmen() {
	[[ -n $REPO ]] && return 0
	if [[ -n $STANDARD_REPO ]]; then
		REPO=$STANDARD_REPO
		return 0
	fi
	local url
	url=$(git -C "$DIR" remote get-url origin 2>/dev/null || true)
	if [[ $url =~ github\.com[:/]([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)$ ]]; then
		REPO="${BASH_REMATCH[1]}/${BASH_REMATCH[2]%.git}"
	fi
	[[ -n $REPO ]]
}
# Source of the prebuilt binary. LLM_LEITSTAND_DOWNLOAD (folder URL with the
# release files) replaces GitHub, e.g. for a mirror or for testing.
ASSET="" BASIS="" TAG="" SOLL_SHA="" PROTO='=https'
release_bestimmen() {
	ASSET="llm-leitstand-linux-$ARCH"
	if [[ -n ${LLM_LEITSTAND_DOWNLOAD:-} ]]; then
		BASIS=${LLM_LEITSTAND_DOWNLOAD%/}
		TAG=${VERSION_WAHL:-lokal}
		if [[ $BASIS =~ ^http://(127\.0\.0\.1|localhost)([:/]|$) ]]; then PROTO='=http,https'; fi
	else
		repo_bestimmen || return 2
		if [[ -n $VERSION_WAHL ]]; then
			TAG=$VERSION_WAHL
		else
			# /releases/latest leitet auf /releases/tag/<version> weiter
			local ziel
			ziel=$(curl -fsSI --proto '=https' -m 20 -o /dev/null -w '%{redirect_url}' "https://github.com/$REPO/releases/latest") || return 3
			[[ $ziel == */releases/tag/* ]] || return 4
			TAG=${ziel##*/}
		fi
		BASIS="https://github.com/$REPO/releases/download/$TAG"
	fi
	local summen
	summen=$(curl -fsSL --proto "$PROTO" -m 30 "$BASIS/SHA256SUMS") || return 5
	SOLL_SHA=$(awk -v f="$ASSET" '$2 == f || $2 == "*" f {print $1; exit}' <<<"$summen")
	[[ $SOLL_SHA =~ ^[0-9a-f]{64}$ ]] || return 6
}
programm_laden() {
	mkdir -p "$DIR/bin"
	local tmp
	tmp=$(mktemp "$DIR/bin/.laden.XXXXXX")
	local anzeige=-sS
	((TERMINAL)) && anzeige=--progress-bar
	if ! curl -fL "$anzeige" --proto "$PROTO" --tlsv1.2 --retry 3 -o "$tmp" "$BASIS/$ASSET"; then
		rm -f "$tmp"
		return 1
	fi
	if ! sha256sum -c --status <<<"$SOLL_SHA  $tmp"; then
		rm -f "$tmp"
		fehler "checksum of the downloaded file does not match SHA256SUMS: discarded."
		return 1
	fi
	chmod 755 "$tmp"
	mv -f "$tmp" "$BIN"
	printf '%s\n' "$TAG" >"$RELEASE_DATEI"
	ok "binary $TAG installed ($("$BIN" -version 2>/dev/null || echo ?)), checksum matches"
}
programm_pruefen() {
	titel "Program"
	if ! hat curl; then
		# Fresh system: curl comes with the packages first, then the release is determined.
		[[ $MODUS == plan ]] || stopp "curl fehlt: Die Paketinstallation ist offenbar gescheitert."
		aktion "download the binary from the ${VERSION_WAHL:-latest} release (after package installation; checksum is verified)" true
		return 0
	fi
	local rc=0 grund=""
	release_bestimmen || rc=$?
	case $rc in
	0) ;;
	2) grund="GitHub repository unknown (no \"git remote\"). Specify it with --repo OWNER/NAME." ;;
	3) grund="GitHub unreachable (https://github.com/$REPO). Check the internet connection." ;;
	4) grund="There is no release for $REPO yet (expected version ${VERSION_WAHL:-latest})." ;;
	5) grund="SHA256SUMS von $BASIS nicht abrufbar (Version ${TAG:-?} vorhanden?)." ;;
	*) grund="In SHA256SUMS von $TAG fehlt $ASSET (Architektur $ARCH wird von diesem Release nicht angeboten)." ;;
	esac
	if [[ -n $grund ]]; then
		((PRUEFEN)) || stopp "$grund"
		warn "$grund"
		return 0
	fi
	if [[ -x $BIN ]] && sha256sum -c --status <<<"$SOLL_SHA  $BIN"; then
		ok "binary $TAG is up to date (checksum matches)"
	elif [[ -x $BIN ]]; then
		aktion "update the binary to $TAG (from $BASIS, checksum is verified)" programm_laden
	else
		aktion "download the binary $TAG (from $BASIS, checksum is verified)" programm_laden
	fi
}

# ---------- 7. Ollama image ----------

IMAGE="" BEDARF_IMAGE_GB=0
image_name() {
	# During execution the program asks itself (taking daten/config.json into account).
	if [[ $MODUS != plan && -x $BIN ]] && hat podman; then
		"$BIN" -daten "$DATEN" -image 2>/dev/null && return 0
	fi
	local i
	i=$(konfig_wert image "")
	[[ -n $i ]] || i=$(grep -oE 'docker\.io/ollama/ollama:[0-9][0-9A-Za-z.+-]*' "$DIR/konfig.go" 2>/dev/null | head -n1 || true)
	printf '%s' "${i:-docker.io/ollama/ollama:latest}"
}
gpu_im_container() {
	local aus
	if aus=$(podman run --rm --device nvidia.com/gpu=all --entrypoint nvidia-smi "$IMAGE" -L 2>&1); then
		ok "GPU visible in the container: $(head -n1 <<<"$aus")"
	else
		warn "GPU not visible in the container: $(tail -n1 <<<"$aus"). The models then run on the CPU."
	fi
}
image_pruefen() {
	titel "Ollama runtime (container image)"
	IMAGE=$(image_name)
	if ! hat podman || ((PODMAN_OK == 0)) && [[ $MODUS != plan ]]; then
		warn "Podman is not running: $IMAGE cannot be pulled."
		return 0
	fi
	if hat podman && podman image exists "$IMAGE" 2>/dev/null; then
		ok "$IMAGE present"
	else
		BEDARF_IMAGE_GB=$IMAGE_GB
		aktion "pull $IMAGE (approx. ${IMAGE_GB} GB)" podman pull "$IMAGE"
	fi
	if [[ $MODUS != plan ]] && ((OHNE_GPU == 0)) && cdi_da && podman image exists "$IMAGE" 2>/dev/null; then
		gpu_im_container
	fi
}

# ---------- 8. Menu entry ----------

# LLM_LEITSTAND_MENUE: a different place for the menu entry (for tests; XDG_DATA_HOME
# is not suitable because rootless Podman also stores its images there).
MENUE_DATEI="${LLM_LEITSTAND_MENUE:-${XDG_DATA_HOME:-$HOME/.local/share}/applications/local.llm-leitstand.desktop}"
menue_inhalt() {
	local exec="$DIR/run.sh"
	if [[ $exec == *[[:space:]\"\$\`\\]* ]]; then
		exec=${exec//\\/\\\\\\\\}
		exec=${exec//\"/\\\\\"}
		exec=${exec//\$/\\\\\$}
		exec=${exec//\`/\\\\\`}
		exec="\"$exec\""
	fi
	cat <<EOF
[Desktop Entry]
Type=Application
Name=LLM-Leitstand
Comment=Lokale LLMs (Qwen, Gemma) in Podman starten, chatten, Dateien austauschen
Exec=$exec
Icon=$DIR/web/icon.svg
Terminal=false
Categories=Development;
Keywords=LLM;KI;Ollama;Qwen;Gemma;Chat;
StartupNotify=false
EOF
}
menue_anlegen() {
	mkdir -p "$(dirname "$MENUE_DATEI")"
	menue_inhalt >"$MENUE_DATEI"
	chmod 644 "$MENUE_DATEI"
	if hat update-desktop-database; then update-desktop-database -q "$(dirname "$MENUE_DATEI")" || true; fi
}
menue_pruefen() {
	titel "Start"
	if [[ -x $DIR/run.sh ]]; then
		ok "run.sh executable"
	else
		aktion "make run.sh executable" chmod +x "$DIR/run.sh"
	fi
	if [[ -f $MENUE_DATEI && $(cat "$MENUE_DATEI") == "$(menue_inhalt)" ]]; then
		ok "\"LLM-Leitstand\" entry in the application menu"
	elif [[ -f $MENUE_DATEI ]]; then
		aktion "update the application menu entry (points to $DIR)" menue_anlegen
	else
		aktion "create the \"LLM-Leitstand\" entry in the application menu" menue_anlegen
	fi
}

# ---------- 9. Models ----------

LISTEN="" URL="" SERVER_PID="" SERVER_GESTARTET=0 VORHER_LAUFEND=""
# Ollama 0.40+ also writes manifests-v2/ (registry there is "ollama.com", entries
# are symlinks to the manifest blob); models created via create or the GGUF import
# live only there.
modell_da() { # modell_da INSTANCE NAME: manifest in the instance's data folder?
	local n=$2 tag=latest pfad m
	if [[ ${n##*/} == *:* ]]; then
		tag=${n##*:}
		n=${n%:*}
	fi
	if [[ $n == */* && ${n%%/*} == *.* ]]; then
		pfad=$n # with registry, e.g. hf.co/user/repo
	elif [[ $n == */* ]]; then
		pfad=registry.ollama.ai/$n
	else
		pfad=registry.ollama.ai/library/$n
	fi
	m=$DATEN/$1/models
	[[ -f $m/manifests/$pfad/$tag || -f $m/manifests-v2/${pfad/#registry.ollama.ai\//ollama.com/}/$tag ]]
}
api() { # api METHOD PATH [JSON] → response, return value 0 on HTTP 2xx
	local antwort code
	antwort=$(curl -sS -m 30 -X "$1" -H 'X-Leitstand: 1' -H 'Content-Type: application/json' \
		${3:+--data "$3"} -w $'\n%{http_code}' "$URL$2") || return 1
	code=${antwort##*$'\n'}
	printf '%s' "${antwort%$'\n'*}"
	[[ $code == 2?? ]]
}
json() { # json EXPR < JSON: evaluates EXPR with d = data
	python3 -I -c 'import json,sys
d = json.load(sys.stdin)
print(eval(sys.argv[1]))' "$1"
}
json_text() { python3 -I -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$1"; }
server_laeuft() { curl -fsS -m 2 "$URL/api/ping" >/dev/null 2>&1; }
server_sicherstellen() {
	server_laeuft && return 0
	mkdir -p "$DATEN"
	VORHER_LAUFEND=$(podman ps --format '{{.Names}}' 2>/dev/null || true)
	setsid "$BIN" -daten "$DATEN" >>"$DATEN/leitstand.log" 2>&1 </dev/null &
	SERVER_PID=$!
	SERVER_GESTARTET=1
	local i
	for i in $(seq 1 40); do
		server_laeuft && return 0
		kill -0 "$SERVER_PID" 2>/dev/null || break
		sleep 0.5
	done
	fehler "LLM-Leitstand does not start. Last lines from daten/leitstand.log:"
	tail -n 5 "$DATEN/leitstand.log" >&2 || true
	return 1
}
server_beenden() {
	((SERVER_GESTARTET)) || return 0
	SERVER_GESTARTET=0
	# If LLM-Leitstand containers were already running, they stay up; otherwise stop all.
	if [[ $VORHER_LAUFEND == *llm-* ]] || ! api POST /api/beenden '{"container_stoppen":true}' >/dev/null 2>&1; then
		api POST /api/beenden '{}' >/dev/null 2>&1 || kill "$SERVER_PID" 2>/dev/null || true
		# only stop containers that were not running before
		local n
		while read -r n; do
			[[ -n $n && $n == llm-* && $'\n'$VORHER_LAUFEND$'\n' != *$'\n'$n$'\n'* ]] && podman stop -t 10 "$n" >/dev/null 2>&1 || true
		done < <(podman ps --format '{{.Names}}' 2>/dev/null || true)
	fi
	local i
	for i in $(seq 1 20); do
		kill -0 "$SERVER_PID" 2>/dev/null || return 0
		sleep 0.5
	done
}
modell_holen() { # modell_holen INSTANZ NAME
	local antwort id stand fertig fehl prozent status letzte=""
	if ! antwort=$(api POST "/api/instanz/$1/holen" "{\"modell\":$(json_text "$2")}"); then
		fehler "$2: $(json 'd.get("fehler", d)' <<<"$antwort" 2>/dev/null || echo "$antwort")"
		return 1
	fi
	id=$(json 'd["id"]' <<<"$antwort")
	while sleep 2; do
		stand=$(curl -fsS -m 10 "$URL/api/jobs" | python3 -I -c 'import json,sys
for j in json.load(sys.stdin) or []:
    if j.get("id") == sys.argv[1]:
        print("\x1f".join([str(int(bool(j.get("fertig")))), (j.get("fehler") or "").replace("\n", " "),
                           str(int(j.get("prozent") or 0)), (j.get("status") or "").replace("\n", " ")]))
        break
else:
    print("x")' "$id") || stand=x
		[[ $stand == x ]] && break
		IFS=$'\x1f' read -r fertig fehl prozent status <<<"$stand"
		if ((TERMINAL)); then
			printf '\r\e[K    %s: %s %% · %s' "$2" "$prozent" "${status:0:60}"
		elif [[ $status != "$letzte" ]]; then
			printf '    %s: %s\n' "$2" "$status"
			letzte=$status
		fi
		[[ $fertig == 1 ]] && break
	done
	if ((TERMINAL)); then printf '\r\e[K'; fi
	if [[ -n ${fehl:-} ]]; then
		fehler "$2: $fehl"
		return 1
	fi
	if modell_da "$1" "$2"; then
		ok "$2 downloaded"
	else
		fehler "$2: download not finished"
		return 1
	fi
}
MODELL_FEHLER=()
modelle_laden() {
	server_sicherstellen
	local m
	for m in "$@"; do
		modell_holen "${m%%/*}" "${m#*/}" || MODELL_FEHLER+=("$m")
	done
}
standard_setzen() { # standard_setzen INSTANZ MODELL
	server_sicherstellen
	api POST "/api/instanz/$1/standard" "{\"modell\":$(json_text "$2")}" >/dev/null
}
aktueller_standard() { # aktueller_standard INSTANZ: Standardmodell laut daten/config.json
	local s=""
	if [[ -f $DATEN/config.json ]]; then
		s=$(python3 -I -c 'import json,sys
for i in json.load(open(sys.argv[1])).get("instanzen") or []:
    if i.get("id") == sys.argv[2]: print(i.get("standard") or "")' "$DATEN/config.json" "$1" 2>/dev/null) || s=""
	fi
	printf '%s' "$s"
}
instanz_da() { # instanz_da INSTANCE: does the instance (still) exist? Without config.json the default instances apply.
	[[ $1 == einbettung || ! -f $DATEN/config.json ]] && return 0
	python3 -I -c 'import json,sys
sys.exit(0 if any(i.get("id") == sys.argv[2] for i in json.load(open(sys.argv[1])).get("instanzen") or []) else 1)' "$DATEN/config.json" "$1" 2>/dev/null
}
modelle_pruefen() {
	titel "Models"
	if ((OHNE_MODELLE)); then
		info "skipped (--ohne-modelle): models can be downloaded later under \"Models & Updates\""
		return 0
	fi
	local liste=$MODELLE_WAHL standard=""
	if [[ -z $liste ]]; then
		if awk -v r="$RAM_GIB" 'BEGIN {exit !(r >= 13)}'; then
			liste=$MODELLE_VOLL
		else
			liste=$MODELLE_KLEIN
			standard="gemma/gemma4:e4b"
			info "${RAM_GIB} GiB RAM: small model set (Gemma 12B and Qwen 9B need about 13 GiB or more)"
		fi
	fi
	local fehlend=() m gb summe=0 unbekannt=0
	for m in $liste; do
		if ! instanz_da "${m%%/*}"; then
			info "${m#*/}: instance ${m%%/*} no longer exists – skipped"
			[[ $standard == "$m" ]] && standard=""
			continue
		fi
		if modell_da "${m%%/*}" "${m#*/}"; then
			ok "${m#*/} (${m%%/*}) present"
		else
			fehlend+=("$m")
			gb=${MODELL_GB[${m#*/}]:-}
			if [[ -n $gb ]]; then summe=$(awk -v a="$summe" -v b="$gb" 'BEGIN {print a + b}'); else unbekannt=1; fi
		fi
	done
	if ((${#fehlend[@]})); then
		local bedarf frei text="download models: ${fehlend[*]#*/} (together approx. ${summe} GB"
		((unbekannt)) && text+=" und mehr"
		text+=")"
		# Disk space: models in daten/, the image in Podman's store
		bedarf=$summe
		if [[ $(geraet "$DATEN") == $(geraet "${PODMAN_SPEICHER:-$HOME/.local/share/containers}") ]]; then
			bedarf=$(awk -v a="$bedarf" -v b="$BEDARF_IMAGE_GB" 'BEGIN {print a + b}')
		fi
		frei=$(gb_frei "$DATEN")
		if awk -v f="$frei" -v b="$bedarf" 'BEGIN {exit !(f < b + 2)}'; then
			warn "Not enough disk space: free ${frei} GB, needed approx. ${bedarf} GB plus 2 GB reserve. Models are not downloaded."
			return 0
		fi
		aktion "$text" modelle_laden "${fehlend[@]}"
	fi
	if [[ -n $standard && $(aktueller_standard "${standard%%/*}") != "${standard#*/}" ]]; then
		aktion "set the default model of instance ${standard%%/*} to ${standard#*/}" standard_setzen "${standard%%/*}" "${standard#*/}"
	fi
}

# ---------- Flow ----------

schritte() {
	system_pruefen
	pakete
	podman_pruefen
	sandbox_pruefen
	nvidia_pruefen
	programm_pruefen
	image_pruefen
	menue_pruefen
	modelle_pruefen
}

aufraeumen() {
	local rc=$?
	server_beenden || true
	exit "$rc"
}
trap aufraeumen EXIT
trap 'echo; fehler "Aborted."; exit 130' INT TERM

LISTEN=$(konfig_wert listen 127.0.0.1:8765)
URL="http://$LISTEN"
PODMAN_SPEICHER=""
if hat podman; then PODMAN_SPEICHER=$(podman info --format '{{.Store.GraphRoot}}' 2>/dev/null || true); fi

printf '%sLLM-Leitstand setup%s (%s)\n' "$FETT" "$AUS" "$DIR"
((PRUEFEN)) && printf 'Check only: nothing is changed.\n'
MODUS=plan
schritte

if ((${#GEPLANT[@]} == 0)); then
	printf '\n%s✓ Everything is set up.%s Start: application menu → "LLM-Leitstand" or %s/run.sh\n' "$GRUEN" "$AUS" "$DIR"
	exit 0
fi
printf '\n%sTo do (%d):%s\n' "$FETT" "${#GEPLANT[@]}" "$AUS"
for g in "${GEPLANT[@]}"; do printf '  • %s\n' "$g"; done
if ((PRUEFEN)); then
	printf '\nRun with: %s/einrichten.sh\n' "$DIR"
	exit 2
fi
((SUDO_NOETIG)) && printf '\nThis needs sudo (password prompt).\n'
echo
frage "Run now?" || { echo "Nothing changed."; exit 1; }

mkdir -p "$DATEN"
exec > >(tee -a "$DATEN/einrichten.log") 2>&1
printf '\n===== %s · einrichten.sh %s\n' "$(date '+%F %T')" "$AUFRUF"
((SUDO_NOETIG)) && sudo -v
MODUS=ausfuehren
GEPLANT=()
schritte

# Final check: check everything once more, show only what is open
MODUS=plan KOMPAKT=1 GEPLANT=() WARNUNGEN=0
printf '\n%s== Check ==%s\n' "$FETT" "$AUS"
schritte
if ((${#MODELL_FEHLER[@]})); then warn "Not downloaded: ${MODELL_FEHLER[*]} (get again later under \"Models & Updates\")"; fi
if ((${#GEPLANT[@]} == 0 && WARNUNGEN == 0)); then
	printf '  %s✓ Everything set up.%s\n' "$GRUEN" "$AUS"
fi
((NEU_ANMELDEN)) && printf '\n%sPlease log out and back in once%s so the container limits take effect.\n' "$GELB" "$AUS"
((NEUSTART)) && printf '\n%sPlease reboot the machine%s and then run ./einrichten.sh again (to set up the GPU).\n' "$GELB" "$AUS"
printf '\nStart: application menu → "LLM-Leitstand" or %s/run.sh\n' "$DIR"
